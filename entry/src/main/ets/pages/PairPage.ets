import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { Theme } from '../common/Theme';
import { WatchLink } from '../service/WatchLink';
import { Store } from '../service/Store';
import { HuaweiIdArg, ScanRow } from '../common/Models';
import { AccountDialog } from '../view/Dialogs';

/** 获取页返回后等退场动画结束再弹，不然弹窗会压在正要消失的网页上 */
const REOPEN_DELAY: number = 420;

@Component
export struct PairPage {
  @Consume('navStack') stack: NavPathStack;
  private sc: Scroller = new Scroller();
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  @State rows: ScanRow[] = [];
  @State scanning: boolean = false;
  @State hint: string = '选择设备开始连接，长按可修改华为账号。';
  private accDlg: CustomDialogController | undefined = undefined;
  private targetAddr: string = '';
  private targetName: string = '';

  aboutToAppear(): void {
    WatchLink.I.init(getContext(this));
    WatchLink.I.onState = (s: string) => {
      this.hint = s;
    };
    this.restore();
    this.startScan();
  }

  aboutToDisappear(): void {
    WatchLink.I.stopScan();
  }

  private restore(): void {
    const known = Store.knownDevices();
    const arr: ScanRow[] = [];
    known.forEach((name: string, mac: string) => {
      // 只列「真用过的」和「像手表的」：早先扫描顺手记下的耳机 / 车机名字不再出现在列表里
      if (Store.usedDevice(mac) || WatchLink.watchLike(mac, name)) {
        arr.push(new ScanRow(name, mac, 0, 12));
      }
    });
    this.rows = arr;
  }

  private startScan(): void {
    this.scanning = true;
    WatchLink.I.startScan((n: string, a: string, r: number, p?: boolean) => {
      this.onFound(n, a, r, p === true);
    });
  }

  /**
   * paired：来自系统已配对列表（这类设备不再广播可发现，只能这么补进来）。
   * 但已配对列表里耳机、车机、电脑一大堆，所以同样要过 watchLike，
   * 只有真存过华为账号 / 鉴权密钥的设备才免过滤；无名设备除已用过的一律不列。
   */
  private onFound(name: string, addr: string, rssi: number, paired: boolean = false): void {
    const nm = name.trim();
    const used = Store.usedDevice(addr);
    if (nm.length === 0 && !used && !paired) {
      return;
    }
    const show = nm.length === 0 ? 'HUAWEI Watch' : nm;
    if (!used && !WatchLink.watchLike(addr, nm)) {
      return;
    }
    const out: ScanRow[] = [];
    let hit = false;
    for (const r of this.rows) {
      if (PairPage.same(r.addr, addr)) {
        r.name = show;
        r.rssi = rssi;
        if (paired) {
          r.bond = 12;
        }
        hit = true;
      }
      out.push(r);
    }
    if (!hit) {
      out.push(new ScanRow(show, addr, rssi, paired ? 12 : 10));
      Store.putKnown(addr, show);
    }
    this.rows = out;
  }

  /** 存储里是 12 位无冒号地址，扫描回调给的是冒号形式，同一台表得按同一个 key 认 */
  private static same(a: string, b: string): boolean {
    const k = (s: string): string => s.replaceAll(':', '').replaceAll('-', '').toUpperCase();
    return k(a) === k(b);
  }

  private click(r: ScanRow): void {
    const acc = Store.account(r.addr);
    if (acc.length === 0) {
      this.openAccount(r.addr, r.name);
      return;
    }
    this.connect(r.addr, r.name);
  }

  private async connect(addr: string, name: string): Promise<void> {
    Store.putKnown(addr, name);
    Store.setLastDevice(addr, name);
    this.hint = '正在连接 ' + name + '...';
    WatchLink.I.stopScan();
    this.scanning = false;
    const ok = await WatchLink.I.connect(addr, name);
    if (ok) {
      setTimeout(() => this.stack.pop(), 800);
    } else {
      this.hint = WatchLink.I.lastError;
    }
  }

  /** 关闭当前账号弹窗（跳网页前必须先关，否则弹窗会一直叠在 WebView 上面） */
  private closeAccount(): void {
    if (this.accDlg !== undefined) {
      this.accDlg.close();
      this.accDlg = undefined;
    }
  }

  /** 获取到华为 ID 后重新弹窗，新 ID 直接填进输入框 */
  private openAccount(addr: string, name: string, preset: string = ''): void {
    this.targetAddr = addr;
    this.targetName = name;
    this.accDlg = new CustomDialogController({
      builder: AccountDialog({
        value: preset.length > 0 ? preset : Store.account(addr),
        tip: preset.length > 0 ? '已从网页读取并填入新的华为 ID，确认后点“保存”。' : '',
        onSave: (id: string) => {
          Store.putAccount(this.targetAddr, id);
          Store.putKnown(this.targetAddr, this.targetName);
          this.connect(this.targetAddr, this.targetName);
        },
        onGet: () => {
          this.closeAccount();
          this.stack.pushPathByName('huaweiId', new HuaweiIdArg((id: string) => {
            setTimeout(() => this.openAccount(this.targetAddr, this.targetName, id), REOPEN_DELAY);
          }));
        }
      }),
      autoCancel: true,
      customStyle: true,
      alignment: DialogAlignment.Center
    });
    this.accDlg.open();
  }

  /** 蓝牙通道建不起来时，直接跳到系统蓝牙设置让用户配对/取消已失效的旧配对 */
  private openBtSettings(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      ctx.startAbility({
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'bluetooth'
      }).catch((e: BusinessError) => {
        this.hint = '打开设置失败（' + e.message + '），请手动进入 设置 > 蓝牙 配对后再试。';
      });
    } catch (e) {
      this.hint = '请手动进入 设置 > 蓝牙 配对后再试。';
    }
  }

  build() {
    HdsNavDestination() {
      Column() {
        Text(this.hint).fontSize(13).fontColor(Theme.tx2()).width('100%')
        if (this.hint.indexOf('配对') >= 0 || this.hint.indexOf('通道') >= 0) {
          Text('打开系统蓝牙设置').fontSize(13).fontColor(Theme.blue()).width('100%').margin({ top: 4 })
            .onClick(() => this.openBtSettings())
        }

        Row() {
          Text(this.scanning ? '停止扫描' : '开始扫描')
            .fontSize(14).fontWeight(FontWeight.Bold).fontColor(Theme.blue())
            .height(40).padding({ left: 20, right: 20 }).borderRadius(12)
            .backgroundColor(Theme.seg()).textAlign(TextAlign.Center)
            .onClick(() => {
              if (this.scanning) {
                WatchLink.I.stopScan();
                this.scanning = false;
              } else {
                this.startScan();
              }
            })
          if (this.scanning) {
            LoadingProgress().width(24).height(24).color(Theme.blue()).margin({ left: 10 })
          }
        }.width('100%').margin({ top: 12 })

        List({ space: 8, scroller: this.sc }) {
          ForEach(this.rows, (r: ScanRow) => {
            ListItem() {
              Row() {
                Image($r('app.media.ic_watch')).width(42).height(42)
                Column() {
                  Text(r.name).fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                  Text(r.addr + '  信号 ' + r.rssi + 'dBm\n' +
                    (Store.account(r.addr).length === 0 ? '未设置华为账号' : '华为账号: ' + mask(Store.account(r.addr))))
                    .fontSize(12).fontColor(Theme.tx2()).margin({ top: 3 }).lineHeight(17)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start).margin({ left: 12 })
                Text(r.bond === 12 ? '已配对' : '连接').fontSize(11).fontColor(Theme.tx2())
                  .height(26).padding({ left: 10, right: 10 }).borderRadius(8)
                  .backgroundColor(Theme.seg())
              }
              .width('100%').padding(14).backgroundColor(Theme.card()).borderRadius(16)
              .onClick(() => this.click(r))
              .gesture(LongPressGesture().onAction(() => {
                this.openAccount(r.addr, r.name);
              }))
            }
          }, (r: ScanRow) => r.addr)
        }.layoutWeight(1).margin({ top: 12 }).scrollBar(BarState.Off)
      }
      .width('100%').height('100%').padding({ left: 20, right: 20, top: 24 + Theme.BAR_H(), bottom: 16 })
      .backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    // 标题栏交给 HdsNavDestination（Theme.hdsBar）：沉浸式渐变模糊 + 沉浸光感材质 + 中大号标题；
    // 背板铺到屏幕最上沿靠页面本体的 ignoreLayoutSafeArea 扩到状态栏区域；标题栏内容带的状态栏避让在 Theme.hdsBar 里（avoidLayoutSafeArea: true）。
    .titleBar(Theme.hdsBar('搜索附近设备'))
    .bindToScrollable([this.sc])
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}

function mask(s: string): string {
  if (s.length <= 6) {
    return s;
  }
  return s.substring(0, 3) + '...' + s.substring(s.length - 3);
}
