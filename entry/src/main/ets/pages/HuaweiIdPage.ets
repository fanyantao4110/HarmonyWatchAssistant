import { webview } from '@kit.ArkWeb';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { Theme } from '../common/Theme';
import { HuaweiIdArg } from '../common/Models';

/** 开发者控制台：登录后 Cookie 里的 agcTeamId 就是华为 ID */
const TARGET: string = 'https://developer.huawei.com/consumer/cn/console';

/**
 * 读 Cookie 的地址列表。x-hd-grey 由开发者站按路径下发，
 * 老版 AGC 入口和站点根域都可能是唯一的落点，所以逐个试一遍。
 */
const COOKIE_SITES: string[] = [
  TARGET,
  'https://developer.huawei.com/consumer/cn/service/josp/agc/index.html',
  'https://developer.huawei.com/'
];

/** 桌面版 UA：手机 UA 下控制台只出精简页，既不渲染也拿不到目标 Cookie */
const DESKTOP_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

/** 登录后 Cookie 是异步落地的，光靠 onPageEnd 会漏，定时兜一轮 */
const POLL_MS: number = 1500;

@Component
export struct HuaweiIdPage {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  @State hint: string = '正在打开华为开发者控制台，请完成华为账号登录，登录后自动返回。';
  @State loading: boolean = true;
  @State failed: boolean = false;
  /** 上一页传进来的结果回调 */
  arg: HuaweiIdArg = new HuaweiIdArg((id: string) => {});
  private controller: webview.WebviewController = new webview.WebviewController();
  private poll: number = -1;
  private handed: boolean = false;

  aboutToAppear(): void {
    // 华为登录是跨域跳转，默认不收第三方 Cookie，收不到就永远登不进、页面一直空白
    try {
      webview.WebCookieManager.putAcceptThirdPartyCookieEnabled(true);
    } catch (e) {
      // 不支持就算了
    }
    this.poll = setInterval(() => {
      this.read(false);
    }, POLL_MS);
  }

  aboutToDisappear(): void {
    this.stop();
    // 任何退出路径（含系统返回、被上层直接 pop）都要把结果交回去，否则弹窗不会重新出现
    if (!this.handed) {
      this.handed = true;
      this.arg.onResult('');
    }
  }

  private stop(): void {
    if (this.poll !== -1) {
      clearInterval(this.poll);
      this.poll = -1;
    }
  }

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
        // 不是 URI 编码，按原样匹配
      }
      const t = team.exec(v);
      if (t !== null) {
        return t[1];
      }
      m = grey.exec(cookie);
    }
    const t2 = team.exec(cookie);
    if (t2 !== null) {
      return t2[1];
    }
    // 新版控制台把团队 id 直接挂在地址上
    const t3 = /[?&]teamId=(\d+)/.exec(cookie);
    return t3 === null ? '' : t3[1];
  }

  private find(): string {
    for (let i = 0; i < COOKIE_SITES.length; i++) {
      let cookie = '';
      try {
        cookie = webview.WebCookieManager.fetchCookieSync(COOKIE_SITES[i]);
      } catch (e) {
        cookie = '';
      }
      const id = this.extract(cookie);
      if (id.length > 0) {
        return id;
      }
    }
    let url = '';
    try {
      url = this.controller.getUrl();
    } catch (e) {
      url = '';
    }
    return this.extract(url);
  }

  /** 读到 ID 就自动带回上一页；manual 为 true 时（用户点按钮）失败要给提示 */
  private read(manual: boolean): void {
    if (this.handed) {
      return;
    }
    const id = this.find();
    if (id.length === 0) {
      if (manual) {
        this.hint = '没有读取到华为 ID，请先在内嵌页面完成华为账号登录，然后再点一次。';
      }
      return;
    }
    this.stop();
    this.handed = true;
    this.hint = '已获取华为 ID：' + id;
    this.arg.onResult(id);
    this.stack.pop();
  }

  private giveUp(): void {
    this.stop();
    if (!this.handed) {
      this.handed = true;
      this.arg.onResult('');
    }
    this.stack.pop();
  }

  private reload(): void {
    this.failed = false;
    this.loading = true;
    this.hint = '正在重新加载页面…';
    try {
      this.controller.refresh();
    } catch (e) {
      // 控制器还没绑定时忽略，用户再点一次即可
    }
  }

  build() {
    HdsNavDestination() {
      Column() {
        Row() {
          Text(this.hint).fontSize(13).fontColor(Theme.tx2()).layoutWeight(1).lineHeight(19)
          if (this.loading) {
            LoadingProgress().width(20).height(20).color(Theme.blue()).margin({ left: 8 })
          }
        }.width('100%')

        Web({ src: TARGET, controller: this.controller })
          .width('100%').layoutWeight(1).margin({ top: 12 })
          .backgroundColor(Color.White)
          .darkMode(WebDarkMode.Off)
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .databaseAccess(true)
          .mixedMode(MixedMode.All)
          .userAgent(DESKTOP_UA)
          .onControllerAttached(() => {
            try {
              this.controller.setCustomUserAgent(DESKTOP_UA);
            } catch (e) {
              // 老版本不支持时忽略，Web 属性那份 UA 仍然生效
            }
          })
          .onPageBegin(() => {
            this.loading = true;
            this.failed = false;
          })
          .onPageEnd(() => {
            this.loading = false;
            this.read(false);
          })
          .onErrorReceive(() => {
            this.loading = false;
            this.failed = true;
            this.hint = '页面加载失败，请检查网络后点“重新加载”。';
          })

        Text('已完成登录，立即读取')
          .width('100%').height(52).textAlign(TextAlign.Center)
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
          .backgroundColor(Theme.blue()).borderRadius(20).margin({ top: 14 })
          .onClick(() => this.read(true))

        if (this.failed) {
          Text('重新加载').width('100%').height(44).textAlign(TextAlign.Center)
            .fontSize(14).fontColor(Theme.blue()).margin({ top: 4 })
            .onClick(() => this.reload())
        }
      }
      .width('100%').height('100%').padding({ left: 16, right: 16, top: 16 + Theme.BAR_H(), bottom: 16 })
      .backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    // 标题栏交给 HdsNavDestination（Theme.hdsBar）：沉浸式渐变模糊 + 沉浸光感材质 + 中大号标题；
    // 背板铺到屏幕最上沿靠页面本体的 ignoreLayoutSafeArea 扩到状态栏区域；标题栏内容带的状态栏避让在 Theme.hdsBar 里（avoidLayoutSafeArea: true）。
    .titleBar(Theme.hdsBar('获取华为 ID'))
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onBackPressed(() => {
      this.giveUp();
      return true;
    })
  }
}
