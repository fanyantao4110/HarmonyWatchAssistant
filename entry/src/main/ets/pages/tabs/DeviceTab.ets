import { common } from '@kit.AbilityKit';
import { WatchLink } from '../../service/WatchLink';
import { Store } from '../../service/Store';
import { Theme } from '../../common/Theme';
import { HuaweiIdArg, ScanRow } from '../../common/Models';
import { AccountDialog } from '../../view/Dialogs';

/** 获取页返回后等退场动画结束再弹，不然弹窗会压在正要消失的网页上 */
const REOPEN_DELAY: number = 420;

@Component
export struct DeviceTab {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  /** 滚动控制器由 Index 传入并 bindToScrollable，标题栏的模糊效果才跟着滚动联动 */
  sc: Scroller = new Scroller();
  @State rows: ScanRow[] = [];
  @State scanning: boolean = false;
  @State connected: boolean = false;
  @State devName: string = '';
  @State devAddr: string = '';
  @State battery: string = '--';
  @State mem: string = '--';
  @State counts: string = '';
  @State account: string = '';
  @State status: string = '当前还没有可管理的手表，请先前往配对页面连接设备。';
  @State showDev: boolean = false;
  @State acc: string = '';
  private timer: number = -1;
  private targetAddr: string = '';
  private targetName: string = '';
  private accDlg: CustomDialogController | undefined = undefined;

  aboutToAppear(): void {
    const link = WatchLink.I;
    link.init(getContext(this));
    link.onState = (s: string) => {
      this.status = s;
    };
    link.onBattery = (n: number) => {
      this.battery = n + '%';
      this.connected = true;
    };
    link.onLists = () => {
      this.counts = link.apps.length + ' 个应用 · ' + link.faces.length + ' 个表盘';
      this.connected = true;
    };
    link.onAuthRequired = (why: string) => {
      this.status = '需要鉴权：' + why;
    };
    this.restore();
    this.timer = setInterval(() => {
      this.poll();
    }, 1500);
  }

  aboutToDisappear(): void {
    WatchLink.I.stopScan();
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private restore(): void {
    const known = Store.knownDevices();
    const arr: ScanRow[] = [];
    known.forEach((name: string, mac: string) => {
      arr.push(new ScanRow(name, mac, 0, 12));
    });
    this.rows = arr;
    const last = Store.lastDevice();
    if (last.length > 0) {
      this.devAddr = last;
      this.devName = Store.knownName(last).length > 0 ? Store.knownName(last) : Store.lastDeviceName();
      this.account = Store.account(last);
      this.showDev = true;
      this.status = '未连接 ' + this.devName + '，正在自动重连…';
      this.connect(last, this.devName, false);
    }
  }

  private poll(): void {
    const link = WatchLink.I;
    if (link.connected && link.ready) {
      this.connected = true;
      this.showDev = true;
      this.devAddr = link.addr;
      if (link.name.length > 0) {
        this.devName = link.name;
      }
      if (link.battery >= 0) {
        this.battery = link.battery + '%';
      }
      if (link.spaceMb > 0) {
        this.mem = link.spaceMb < 1024 ? link.spaceMb + ' MB' : (link.spaceMb / 1024).toFixed(2) + ' GB';
      }
      if (link.appCount >= 0) {
        this.counts = link.apps.length + ' 个应用 · ' + link.faces.length + ' 个表盘';
      }
      this.account = Store.account(link.addr);
      this.status = '已连接 ' + this.devName + '（华为协议原实现）';
    } else if (this.connected) {
      this.connected = false;
      this.status = link.lastError.length > 0 ? link.lastError : '连接已断开';
    }
  }

  private async connect(addr: string, name: string, manual: boolean): Promise<void> {
    const link = WatchLink.I;
    const acc = Store.account(addr);
    if (acc.length === 0 && manual) {
      this.openAccount(addr, name);
      return;
    }
    Store.putKnown(addr, name);
    Store.setLastDevice(addr, name);
    this.devAddr = addr;
    this.devName = name;
    this.showDev = true;
    this.status = '正在连接 ' + name + '…';
    const ok = await link.connect(addr, name);
    if (!ok) {
      this.status = link.lastError;
    }
  }

  /** 关闭当前账号弹窗（跳网页前必须先关，否则弹窗会一直叠在 WebView 上面） */
  private closeAccount(): void {
    if (this.accDlg !== undefined) {
      this.accDlg.close();
      this.accDlg = undefined;
    }
  }

  /**
   * 打开账号弹窗。preset 非空时直接填进输入框（网页刚取回来的新 ID）。
   */
  private openAccount(addr: string, name: string, preset: string = ''): void {
    this.targetAddr = addr;
    this.targetName = name;
    this.acc = preset.length > 0 ? preset : Store.account(addr);
    this.accDlg = new CustomDialogController({
      builder: AccountDialog({
        value: this.acc,
        tip: preset.length > 0 ? '已从网页读取并填入新的华为 ID，确认后点“保存”。' : '',
        onSave: (id: string) => {
          Store.putAccount(this.targetAddr, id);
          Store.putKnown(this.targetAddr, this.targetName);
          this.account = id;
          this.connect(this.targetAddr, this.targetName, true);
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

  private onFound(name: string, addr: string, rssi: number): void {
    const nm = name.trim();
    const known = Store.isKnown(addr);
    if (nm.length === 0 && !known) {
      return;
    }
    const show = nm.length === 0 ? 'HUAWEI Watch' : nm;
    if (!known && !this.looksLikeHuawei(show)) {
      return;
    }
    let hit = false;
    const out: ScanRow[] = [];
    for (const r of this.rows) {
      if (r.addr === addr) {
        r.name = show;
        r.rssi = rssi;
        r.bond = 10;
        hit = true;
      }
      out.push(r);
    }
    if (!hit) {
      out.push(new ScanRow(show, addr, rssi, 10));
      Store.putKnown(addr, show);
    }
    this.rows = out;
  }

  private looksLikeHuawei(n: string): boolean {
    const u = n.toUpperCase();
    return u.includes('HUAWEI') || u.includes('HONOR') || u.includes('WATCH') || u.includes('BAND') ||
      u.includes('GT') || u.includes('FIT');
  }

  @Builder
  devRow(r: ScanRow) {
    Row() {
      Image($r('app.media.ic_watch')).width(42).height(42)
      Column() {
        Text(r.name).fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.tx()).maxLines(1)
        Text(r.addr + '\n' + (Store.account(r.addr).length === 0 ? '未设置华为账号' :
          '华为账号: ' + maskAcc(Store.account(r.addr))))
          .fontSize(12).fontColor(Theme.tx2()).margin({ top: 3 }).lineHeight(17)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start).margin({ left: 12 })
      Text(r.bond === 12 ? '已配对' : (r.bond === 11 ? '配对中' : '连接'))
        .fontSize(11).fontColor(Theme.tx2())
        .height(26).padding({ left: 10, right: 10 }).borderRadius(8)
        .backgroundColor(Theme.seg()).textAlign(TextAlign.Center)
    }
    .width('100%').padding(14)
    .backgroundColor(Theme.card()).borderRadius(16)
    .shadow({ radius: 4, color: '#10000000', offsetY: 1 })
    .margin({ top: 8 })
    .onClick(() => {
      this.connect(r.addr, r.name, true);
    })
    .gesture(LongPressGesture().onAction(() => {
      this.openAccount(r.addr, r.name);
    }))
  }

  build() {
    Stack() {
      Scroll(this.sc) {
        Column() {
          Text('配对完成后会直接回到这里进行设备管理。').fontSize(14).fontColor(Theme.tx2())
            .width('100%')

          if (!this.connected) {
            Text(this.status).fontSize(14).fontColor(Theme.tx2()).lineHeight(20)
              .width('100%').padding(16).backgroundColor(Theme.card()).borderRadius(16)
              .margin({ top: 18 })
            Text('前往连接').width('100%').height(52).textAlign(TextAlign.Center)
              .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
              .backgroundColor(Theme.blue()).borderRadius(20).margin({ top: 16 })
              .onClick(() => {
                this.stack.pushPathByName('pair', '');
              })
          }

          if (this.showDev) {
            Column() {
              Image($r('app.media.ic_watch')).width(96).height(96)
              Text(this.devName.length > 0 ? this.devName : 'HUAWEI Watch')
                .fontSize(22).fontWeight(FontWeight.Bold).fontColor(Theme.tx()).margin({ top: 12 })
              Text(this.devAddr).fontSize(13).fontColor(Theme.tx2()).margin({ top: 6 })
              Row() {
                Column() {
                  Text('剩余电量').fontSize(12).fontColor(Theme.tx2())
                  Text(this.battery).fontSize(22).fontWeight(FontWeight.Bold).fontColor(Theme.tx()).margin({ top: 6 })
                }.layoutWeight(1)
                Column() {
                  Text('剩余内存').fontSize(12).fontColor(Theme.tx2())
                  Text(this.mem).fontSize(20).fontWeight(FontWeight.Bold).fontColor(Theme.blue()).margin({ top: 6 })
                }.layoutWeight(1)
              }.width('100%').margin({ top: 16 })
              Text(this.counts).fontSize(13).fontColor(Theme.tx2()).margin({ top: 12 })
              Row() {
                Text(this.account.length === 0 ? '华为账号：未设置' : '华为账号：' + maskAcc(this.account))
                  .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                  .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                Text('修改').fontSize(14).fontWeight(FontWeight.Bold).fontColor(Theme.blue())
                  .padding({ left: 10 }).onClick(() => {
                    this.openAccount(this.devAddr, this.devName);
                  })
              }
              .width('100%').height(56).padding({ left: 18, right: 18 })
              .backgroundColor(Theme.seg()).borderRadius(12).margin({ top: 16 })

              this.actionRow('查看已安装应用', '管理', () => {
                this.stack.pushPathByName('apps', [this.devAddr, '1']);
              })
              this.actionRow('查看已安装表盘', '管理', () => {
                this.stack.pushPathByName('apps', [this.devAddr, '2']);
              })
              Text('断开设备').width('100%').height(64).textAlign(TextAlign.Center)
                .fontSize(16).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                .backgroundColor(Theme.card()).borderRadius(16).margin({ top: 12 })
                .onClick(() => {
                  WatchLink.I.disconnect();
                  this.connected = false;
                  // 断开后要把设备卡片收起来，回到「未连接 + 前往连接」的状态，
                  // 否则卡片还挂在那儿、按钮点了没反应，跟原版表现不一致。
                  this.showDev = false;
                  this.battery = '--';
                  this.mem = '--';
                  this.counts = '';
                  this.status = '已断开与 ' + this.devName + ' 的连接，点“前往连接”可重新连接。';
                })
            }
            .width('100%').padding(20).backgroundColor(Theme.card()).borderRadius(16)
            .margin({ top: 18 })
          }

          Column().height(110)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 24 + Theme.BAR_H() })
      }
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%').height('100%')
    }
    .width('100%').height('100%').backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  actionRow(title: string, btn: string, action: () => void) {
    Row() {
      Text(title).fontSize(16).fontWeight(FontWeight.Bold).fontColor(Theme.tx()).layoutWeight(1)
      Text(btn).fontSize(14).fontColor(Theme.tx2()).onClick(action)
    }
    .width('100%').height(64).padding({ left: 18, right: 18 })
    .backgroundColor(Theme.card()).borderRadius(16).margin({ top: 12 })
  }
}

function maskAcc(s: string): string {
  if (s.length <= 6) {
    return s;
  }
  return s.substring(0, 3) + '...' + s.substring(s.length - 3);
}
