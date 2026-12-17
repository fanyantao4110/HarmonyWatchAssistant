import { webview } from '@kit.ArkWeb';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { Theme } from '../common/Theme';
import { DevEcoAuth } from '../service/DevEcoAuth';

/** 桌面版 UA：华为开发者站按 UA 分流，手机 UA 会进精简页导致拿不到回调 */
const DESKTOP_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

/**
 * 登录 DevEco（华为开发者）账号。
 *
 * 全自动：页面打开即起本地回调服务，内嵌 WebView 直接加载授权页，
 * 授权完成后的回调打到 127.0.0.1:<port>，换票成功后自动返回上一页。
 * 不需要用户手工复制任何 token。
 */
@Component
export struct DevEcoLoginPage {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  @State url: string = '';
  @State hint: string = '正在准备登录环境…';
  @State done: boolean = false;
  @State manual: string = '';
  private controller: webview.WebviewController = new webview.WebviewController();
  private poll: number = -1;

  aboutToAppear(): void {
    this.start();
    this.poll = setInterval(() => {
      if (DevEcoAuth.isLoggedIn()) {
        this.onSuccess();
      } else if (DevEcoAuth.lastError.length > 0) {
        this.hint = DevEcoAuth.lastError;
      }
    }, 900);
  }

  aboutToDisappear(): void {
    if (this.poll !== -1) {
      clearInterval(this.poll);
      this.poll = -1;
    }
  }

  private onSuccess(): void {
    if (this.done) {
      return;
    }
    this.done = true;
    if (this.poll !== -1) {
      clearInterval(this.poll);
      this.poll = -1;
    }
    this.hint = '登录成功：' + DevEcoAuth.label();
    setTimeout(() => this.stack.pop(), 700);
  }

  private async start(): Promise<void> {
    const u = await DevEcoAuth.begin();
    if (u.length === 0) {
      this.hint = DevEcoAuth.lastError.length > 0 ? DevEcoAuth.lastError : '无法开始登录';
      return;
    }
    this.url = u;
    this.hint = '请在内嵌页面完成华为账号登录，完成后会自动返回';
  }

  build() {
    HdsNavDestination() {
      Column() {
        Text(this.done ? '登录已完成' : '登录中…')
          .fontSize(12).fontColor(this.done ? Theme.blue() : Theme.tx2())
          .width('100%').padding({ left: 16, right: 16, top: Theme.BAR_H(), bottom: 2 })

        Text(this.hint).fontSize(12).fontColor(Theme.tx2())
          .width('100%').padding({ left: 16, right: 16, top: 6, bottom: 6 })

        if (this.url.length > 0) {
          Web({ src: this.url, controller: this.controller })
            .width('100%').layoutWeight(1)
            .backgroundColor(Color.White)
            .darkMode(WebDarkMode.Off)
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .mixedMode(MixedMode.All)
            .userAgent(DESKTOP_UA)
            .onControllerAttached(() => {
              try {
                this.controller.setCustomUserAgent(DESKTOP_UA);
              } catch (e) {
                // 老版本不支持时忽略，Web 属性那份 UA 仍然生效
              }
            })
            .onPageEnd(() => {
              if (DevEcoAuth.isLoggedIn()) {
                this.onSuccess();
              }
            })
        } else {
          Column() {
            Text('准备中…').fontSize(13).fontColor(Theme.tx2())
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        }

        Row() {
          TextInput({ text: this.manual, placeholder: '兜底：粘贴授权码（一般不需要）' })
            .fontSize(12).height(38).layoutWeight(1).backgroundColor(Theme.seg())
            .onChange((v: string) => { this.manual = v; })
          Text('提交').fontSize(13).fontColor(Theme.blue()).margin({ left: 10 })
            .onClick(async () => {
              if (this.manual.trim().length === 0) {
                return;
              }
              this.hint = '正在校验授权码…';
              await DevEcoAuth.submitTempToken(this.manual);
              if (DevEcoAuth.isLoggedIn()) {
                this.onSuccess();
              }
            })
        }.width('100%').padding({ left: 16, right: 16, top: 6, bottom: 12 })
      }
      .width('100%').height('100%').backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    // 标题栏交给 HdsNavDestination（Theme.hdsBar）：沉浸式渐变模糊 + 沉浸光感材质 + 中大号标题；
    // 背板铺到屏幕最上沿靠页面本体的 ignoreLayoutSafeArea 扩到状态栏区域；标题栏内容带的状态栏避让在 Theme.hdsBar 里（avoidLayoutSafeArea: true）。
    .titleBar(Theme.hdsBar('登录 DevEco 账号'))
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}
