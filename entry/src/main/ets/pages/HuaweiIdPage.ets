import { webview } from '@kit.ArkWeb';
import { Theme } from '../common/Theme';

const TARGET: string = 'https://developer.huawei.com/consumer/cn/service/josp/agc/index.html#/myProject';

@Component
export struct HuaweiIdPage {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @State hint: string = '请先完成登录，然后点击底部“已完成登录”。';
  private controller: webview.WebviewController = new webview.WebviewController();

  private extract(cookie: string): string {
    if (cookie.length === 0) {
      return '';
    }
    const grey = /(?:^|;\s*)x-hd-grey=([^;]+)/g;
    const team = /agcTeamId-(\d+)/;
    let m = grey.exec(cookie);
    while (m !== null) {
      let v = m[1];
      try {
        v = decodeURIComponent(v);
      } catch (e) {
        // ignore
      }
      const t = team.exec(v);
      if (t !== null) {
        return t[1];
      }
      m = grey.exec(cookie);
    }
    const t2 = team.exec(cookie);
    return t2 === null ? '' : t2[1];
  }

  private finish(): void {
    let cookie = '';
    try {
      cookie = webview.WebCookieManager.fetchCookieSync(TARGET);
    } catch (e) {
      // ignore
    }
    let id = this.extract(cookie);
    if (id.length === 0) {
      try {
        cookie = webview.WebCookieManager.fetchCookieSync('https://developer.huawei.com/');
        id = this.extract(cookie);
      } catch (e) {
        // ignore
      }
    }
    if (id.length === 0) {
      this.hint = '没有读取到华为 ID，请确认已登录后再试。';
      return;
    }
    AppStorage.setOrCreate('huawei_id', id);
    this.stack.pop();
  }

  build() {
    NavDestination() {
      Column() {
        Text('获取华为 ID').fontSize(22).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
          .width('100%')
        Text(this.hint).fontSize(13).fontColor(Theme.tx2()).width('100%').margin({ top: 6 })
        Web({ src: TARGET, controller: this.controller })
          .width('100%').layoutWeight(1).margin({ top: 14 })
          .backgroundColor(Color.White)
          .darkMode(WebDarkMode.Off)
          .onErrorReceive(() => {
            this.hint = '页面加载失败，请检查网络后重试。';
          })
        Text('已完成登录').width('100%').height(52).textAlign(TextAlign.Center)
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
          .backgroundColor(Theme.blue()).borderRadius(20).margin({ top: 14 })
          .onClick(() => this.finish())
      }
      .width('100%').height('100%').padding(16).backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    .hideTitleBar(true)
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}
