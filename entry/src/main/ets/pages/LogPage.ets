import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { BusinessError, deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { Theme } from '../common/Theme';
import { Dir } from '../common/Dir';
import { L } from '../common/Log';
import { U } from '../common/Util';
import { Store } from '../service/Store';
import { WatchLink } from '../service/WatchLink';
import { TipDialog } from '../view/Dialogs';

/**
 * 运行日志页：把设备返回的每一个字节摊开给人看，并且能导出成 txt。
 * 界面只渲染最近 VIEW_LINES 行（几 MB 文本直接塞 Text 会卡），全量走导出。
 */
const VIEW_LINES: number = 1500;
/** 界面一次最多渲染多少字符：一条大报文就可能几十 KB，必须按字数兜底 */
const VIEW_CHARS: number = 150000;
/** 剪贴板别塞太狠，超过这个长度就只给导出 */
const CLIP_CAP: number = 200000;

@Component
export struct LogPage {
  @Consume('navStack') stack: NavPathStack;
  private sc: Scroller = new Scroller();
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  @State text: string = '';
  @State info: string = '';
  @State verbose: boolean = true;
  private busy: boolean = false;
  private dlg: CustomDialogController | undefined = undefined;

  aboutToAppear(): void {
    this.verbose = L.verbose;
    this.refresh();
  }

  private refresh(): void {
    this.text = L.tail(VIEW_LINES, VIEW_CHARS);
    this.info = L.stats();
  }

  /** 导出正文：环境 + 当前设备 + 全量缓冲 */
  private logText(): string {
    const l = WatchLink.I;
    let s = '===== 鸿蒙手表助手 运行日志 =====\n';
    s += '导出时间：' + new Date().toLocaleString() + '\n';
    s += '手机：' + deviceInfo.marketName + '（' + deviceInfo.productModel + '）\n';
    s += '系统：' + deviceInfo.osFullName + '，API ' + deviceInfo.sdkApiVersion + '\n\n';
    s += '----- 连接与鉴权 -----\n';
    s += l.diag();
    s += '地址：' + l.addr + '\n';
    s += '名称：' + l.name + '\n';
    s += '序列号：' + l.serial + '\n';
    s += '型号：' + l.model + '\n';
    s += 'UDID：' + l.udid + '\n';
    s += '电量：' + l.battery + '\n';
    s += '应用数：' + l.appCount + '  表盘数：' + l.faceCount + '\n';
    s += '错误：' + l.lastError + '\n';
    s += '本地设备记录：' + Store.devices().length + ' 台\n';
    s += '全量报文：' + (L.verbose ? '开' : '关') + '，缓冲 ' + L.stats() + '\n';
    s += '\n----- 日志 -----\n' + L.dump() + '\n';
    return s;
  }

  /** 先安静地落一份到应用沙箱，保存框弹不出来也不至于白干一场 */
  private writeSandbox(name: string, text: string): string {
    const ctx = getContext(this) as common.UIAbilityContext;
    const dir = ctx.filesDir + '/logs';
    Dir.ensure(dir);
    const path = dir + '/' + name;
    const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(f.fd, U.arr2buf(U.utf8(text)));
    } finally {
      fs.closeSync(f);
    }
    return path;
  }

  private async writeUri(uri: string, text: string): Promise<void> {
    const f = fs.openSync(uri, fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(f.fd, U.arr2buf(U.utf8(text)));
    } finally {
      fs.closeSync(f);
    }
  }

  private async exportLog(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    const text = this.logText();
    const name = 'wl-log-' + L.stamp() + '.txt';
    let sandbox = '';
    try {
      sandbox = this.writeSandbox(name, text);
      L.i('日志已写沙箱 ' + sandbox + '（' + text.length + ' 字符）');
    } catch (e) {
      L.w('日志写沙箱失败：' + (e as Error).message);
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = new picker.DocumentViewPicker(ctx);
      const opt = new picker.DocumentSaveOptions();
      opt.newFileNames = [name];
      opt.fileSuffixChoices = ['文本文件|.txt'];
      const uris = await p.save(opt);
      this.busy = false;
      if (uris.length === 0) {
        this.tip('已取消', '没选保存位置。日志已经在应用沙箱里：\n' + sandbox);
        return;
      }
      await this.writeUri(uris[0], text);
      L.i('日志导出成功 ' + uris[0]);
      this.refresh();
      this.tip('已导出', name + '（' + (text.length / 1024).toFixed(1) + 'KB）\n\n沙箱备份：' + sandbox);
    } catch (e) {
      const err = e as BusinessError;
      this.busy = false;
      L.w('日志导出失败 code=' + err.code + ' msg=' + err.message);
      this.tip('保存框没弹出来', '错误码 ' + err.code + '：' + err.message +
        '\n\n日志已经在应用沙箱里：\n' + sandbox + '\n可以用「复制」把全文拷走。', '复制全文', () => {
        this.copyAll();
      });
      this.refresh();
    }
  }

  private copyAll(): void {
    const text = this.logText();
    const cut = text.length > CLIP_CAP ? text.substring(text.length - CLIP_CAP) : text;
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, cut);
      pasteboard.getSystemPasteboard().setDataSync(data);
      this.tip('已复制', '已复制最近 ' + cut.length + ' 个字符到剪贴板' +
        (text.length > CLIP_CAP ? '（全文更长，导出才完整）' : '') + '，直接粘贴到聊天窗口或备忘录即可。');
    } catch (e) {
      this.tip('复制失败', (e as Error).message);
    }
  }

  private clearLog(): void {
    this.tip('清空日志', '只清内存里的这一份，hilog 里的还在。导出前请先导出。', '清空', () => {
      L.clear();
      this.refresh();
    });
  }

  private tip(title: string, message: string, ok?: string, then?: () => void): void {
    this.dlg = new CustomDialogController({
      builder: TipDialog({
        title: title,
        message: message,
        okText: ok === undefined ? '知道了' : ok,
        onOk: () => {
          if (then !== undefined) {
            then();
          }
        }
      }),
      customStyle: true,
      alignment: DialogAlignment.Center
    });
    this.dlg.open();
  }

  @Builder
  action(label: string, primary: boolean, then: () => void) {
    Text(label).fontSize(14).fontWeight(FontWeight.Bold)
      .fontColor(primary ? '#FFFFFF' : Theme.blue())
      .backgroundColor(primary ? Theme.blue() : Theme.seg())
      .borderRadius(12).height(40).textAlign(TextAlign.Center)
      .padding({ left: 14, right: 14 })
      .onClick(() => then())
  }

  build() {
    HdsNavDestination() {
      Column() {
        Text('记录手表返回的完整报文与 TLV 字段，出问题点「导出」发出来即可。')
          .fontSize(12).fontColor(Theme.tx2()).width('100%')
        Text(this.info).fontSize(11).fontColor(Theme.tx2()).width('100%').margin({ top: 4 })

        Row() {
          Text('全量报文').fontSize(14).fontColor(Theme.tx())
          Toggle({ type: ToggleType.Switch, isOn: this.verbose })
            .selectedColor(Theme.blue())
            .margin({ left: 8 })
            .onChange((on: boolean) => {
              this.verbose = on;
              L.verbose = on;
              L.mark('全量报文：' + (on ? '开' : '关'));
              this.refresh();
            })
          Text('界面只显示最近 ' + VIEW_LINES + ' 行，导出是全部').fontSize(11).fontColor(Theme.tx2())
            .layoutWeight(1).textAlign(TextAlign.End)
        }.width('100%').margin({ top: 10 })

        Scroll(this.sc) {
          Text(this.text).fontSize(10).fontColor(Theme.tx()).lineHeight(14)
            .fontFamily('monospace').width('100%').textAlign(TextAlign.Start)
        }
        .layoutWeight(1).width('100%').margin({ top: 10 })
        .scrollBar(BarState.Auto).align(Alignment.TopStart)

        Row({ space: 8 }) {
          this.action('刷新', false, () => this.refresh())
          this.action('导出', true, () => this.exportLog())
          this.action('复制', false, () => this.copyAll())
          this.action('清空', false, () => this.clearLog())
        }.width('100%').margin({ top: 12 }).justifyContent(FlexAlign.SpaceBetween)
      }.width('100%').height('100%').padding({ left: 20, right: 20, top: 20 + Theme.BAR_H(), bottom: 20 })
      .backgroundColor(this.dark ? '#000000' : '#F2F2F7')
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    // 标题栏交给 HdsNavDestination（Theme.hdsBar）：沉浸式渐变模糊 + 沉浸光感材质 + 中大号标题；
    // 背板铺到屏幕最上沿靠页面本体的 ignoreLayoutSafeArea 扩到状态栏区域；标题栏内容带的状态栏避让在 Theme.hdsBar 里（avoidLayoutSafeArea: true）。
    .titleBar(Theme.hdsBar('运行日志'))
    .bindToScrollable([this.sc])
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}
