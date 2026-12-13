import { Theme } from '../common/Theme';
import { WatchLink } from '../service/WatchLink';
import { Store } from '../service/Store';

@Component
export struct DiagPage {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @State text: string = '';

  aboutToAppear(): void {
    this.refreshText();
  }

  private refreshText(): void {
    const l = WatchLink.I;
    let s = '后端类型：ArkTS 原生实现（无 dex 加载）\n';
    s += '就绪：' + l.ready + '\n';
    s += l.diag();
    s += '地址：' + l.addr + '\n';
    s += '名称：' + l.name + '\n';
    s += '序列号：' + l.serial + '\n';
    s += '型号：' + l.model + '\n';
    s += 'UDID：' + l.udid + '\n';
    s += '电量：' + l.battery + '\n';
    s += '应用数：' + l.appCount + '\n';
    s += '表盘数：' + l.faceCount + '\n';
    s += '错误：' + l.lastError + '\n\n';
    s += '===== 已读应用 ' + l.apps.length + ' =====\n';
    for (let i = 0; i < l.apps.length && i < 30; i++) {
      const it = l.apps[i];
      s += '  - ' + it.title + ' v' + it.version + '\n';
    }
    s += '\n===== 已读表盘 ' + l.faces.length + ' =====\n';
    for (let i = 0; i < l.faces.length && i < 30; i++) {
      const it = l.faces[i];
      s += '  - ' + it.identifier + ' v' + it.version + (it.current ? ' [当前]' : '') + '\n';
    }
    s += '\n设备记录：' + Store.devices().length + ' 台\n';
    this.text = s;
  }

  build() {
    NavDestination() {
      Scroll() {
        Column() {
          Text('诊断信息').fontSize(24).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
            .width('100%')
          Text(this.text).fontSize(11).fontColor(Theme.tx()).lineHeight(16)
            .width('100%').margin({ top: 12 })
          Text('刷新').fontSize(14).fontColor(Theme.blue()).margin({ top: 16 })
            .onClick(() => this.refreshText())
        }.width('100%').padding(16)
      }.width('100%').height('100%').backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    .hideTitleBar(true)
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}
