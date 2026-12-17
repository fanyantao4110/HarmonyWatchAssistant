import { HdsTabs, HdsTabsController, hdsMaterial, HdsNavigation, HdsNavigationTitleMode } from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { Theme } from '../common/Theme';
import { K } from '../common/Const';
import { HuaweiIdArg } from '../common/Models';
import { StoreTab } from './tabs/StoreTab';
import { DeviceTab } from './tabs/DeviceTab';
import { MeTab } from './tabs/MeTab';
import { DetailPage } from './DetailPage';
import { AppManagerPage } from './AppManagerPage';
import { PairPage } from './PairPage';
import { DevicesPage } from './DevicesPage';
import { HuaweiIdPage } from './HuaweiIdPage';
import { LogPage } from './LogPage';
import { InstallCheckPage } from './InstallCheckPage';
import { DevEcoLoginPage } from './DevEcoLoginPage';
import { WatchLink } from '../service/WatchLink';
import { Store } from '../service/Store';
import { L } from '../common/Log';

@Entry
@Component
struct Index {
  @Provide('navStack') stack: NavPathStack = new NavPathStack();
  @StorageLink('dark') dark: boolean = false;
  @StorageLink('statusH') statusH: number = 0;
  @StorageLink('navIndH') navIndH: number = 0;
  @State selected: number = 0;
  private tabs: HdsTabsController = new HdsTabsController();
  /**
   * 三个 tab 各自滚动容器的控制器，交给 HdsNavigation.bindToScrollable，
   * 标题栏的沉浸式渐变模糊才会跟着内容滚动联动。
   */
  private scStore: Scroller = new Scroller();
  private scDev: Scroller = new Scroller();
  private scMe: Scroller = new Scroller();

  aboutToAppear(): void {
    Theme.apply(getContext(this));
    L.mark('应用启动');
    // 打开应用就自动连手表：不必再进「设备」页点连接。
    // 设备页里那段重连只在它的 aboutToAppear 里跑，而 HdsTabs 的 TabContent
    // 是懒加载的，停在「应用」tab 时根本不会执行，所以提到这里。
    setTimeout(() => {
      Index.autoConnect(getContext(this) as common.Context);
    }, 300);
  }

  /** 启动即连上次用过的手表（有已配对设备才连） */
  private static async autoConnect(ctx: common.Context): Promise<void> {
    try {
      const last = Store.lastDevice();
      if (last.length === 0) {
        L.i('autoConnect: 没有历史设备，跳过');
        return;
      }
      const link = WatchLink.I;
      if (link.connecting || (link.connected && link.ready)) {
        return;
      }
      link.init(ctx);
      const name = Store.knownName(last).length > 0 ? Store.knownName(last) : Store.lastDeviceName();
      L.i('autoConnect: ' + name + ' ' + last);
      Store.setLastDevice(last, name);
      const ok = await link.connect(last, name);
      L.i('autoConnect result=' + ok + (ok ? '' : (' err=' + link.lastError)));
    } catch (e) {
      L.w('autoConnect fail: ' + (e as Error).message);
    }
  }

  /** 官方 BottomTabBarStyle：SVG 图标可按选中态着色 */
  private bar(icon: Resource, text: string): BottomTabBarStyle {
    const on: string = Theme.blue();
    const off: string = Theme.isDark() ? '#8C8C8C' : '#7A7E86';
    return new BottomTabBarStyle(icon, text)
      .iconStyle({ selectedColor: on, unselectedColor: off })
      .labelStyle({ font: { size: 10, weight: FontWeight.Medium }, selectedColor: on, unselectedColor: off });
  }

  @Builder
  pageMap(name: string, param: Object) {
    if (name === 'detail') {
      DetailPage({ appId: param as number })
    } else if (name === 'apps') {
      AppManagerPage({ addr: (param as string[])[0], type: Number((param as string[])[1]) })
    } else if (name === 'pair') {
      PairPage()
    } else if (name === 'devices') {
      DevicesPage()
    } else if (name === 'huaweiId') {
      HuaweiIdPage({ arg: param as HuaweiIdArg })
    } else if (name === 'logs') {
      LogPage()
    } else if (name === 'installCheck') {
      InstallCheckPage()
    } else if (name === 'devEco') {
      DevEcoLoginPage()
    }
  }

  build() {
    HdsNavigation(this.stack) {
      HdsTabs({ controller: this.tabs }) {
        TabContent() {
          StoreTab({ sc: this.scStore })
        }
        .tabBar(this.bar($r('app.media.ic_tab_store'), '应用'))

        TabContent() {
          DeviceTab({ sc: this.scDev })
        }
        .tabBar(this.bar($r('app.media.ic_tab_device'), '设备'))

        TabContent() {
          MeTab({ sc: this.scMe })
        }
        .tabBar(this.bar($r('app.media.ic_tab_me'), '我的'))
      }
      .barOverlap(true)
      .vertical(false)
      .barPosition(BarPosition.End)
      .barFloatingStyle({
        barBottomMargin: 14 + this.navIndH,
        barSideMargin: 20,
        // 写死沉浸光感 + 精美（强效）档，不再跟随系统：
        // 官方 hdsMaterial.MaterialLevel 四档 = EXQUISITE(精美/强效) / GENTLE(轻柔) / SMOOTH(流畅) / ADAPTIVE(自适应)，
        // MaterialType.ADAPTIVE 也是「跟随系统材质策略」，所以两个都换成显式值。
        // 代价：低算力设备上可能更吃 GPU（官方提示可能卡顿/发热），材质不支持的机器设了也不生效。
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.IMMERSIVE,
          materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
        }
      })
      .onChange((index: number) => {
        this.selected = index;
      })
      .width('100%')
      .height('100%')
      .backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    .navDestination(this.pageMap)
    // 顶部标题栏换成 HDS 的（官方《沉浸光感》最佳实践路线）：
    // 沉浸式渐变模糊 + 沉浸光感材质（含返回键 / menu 背板）+ 中大号标题，一次解决
    // 「模糊不是最强」「文字太小」「返回键不是沉浸光感」；
    // 背板铺满到屏幕最上沿靠组件自身的 ignoreLayoutSafeArea + expandSafeArea（不再是状态栏下面一根长条），
    // 标题栏内容带的状态栏避让靠 hdsBar 的 avoidLayoutSafeArea: true（否则标题压到状态栏上）。标题跟着当前 tab 变。
    .titleBar(Theme.hdsBar(this.selected === 1 ? '我的手表' : (this.selected === 2 ? '我的' : '应用')))
    .titleMode(HdsNavigationTitleMode.MINI)
    .hideBackButton(true)
    .bindToScrollable([this.scStore, this.scDev, this.scMe])
    .mode(NavigationMode.Stack)
    .backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    // 把 HdsNavigation 本体扩到状态栏 / 手势条区域，内容区从 y=0 起算，
    // 首屏留白由各个 tab 自己按 Theme.BAR_H() 加
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
