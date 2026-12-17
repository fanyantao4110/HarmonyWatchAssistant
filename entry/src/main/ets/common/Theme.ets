import { common } from '@kit.AbilityKit';
import { ConfigurationConstant } from '@kit.AbilityKit';
import { window, display, LengthMetrics } from '@kit.ArkUI';
import {
  hdsMaterial,
  BlurStrategy,
  ScrollEffectType,
  TitleSize,
  TextStyleMode,
  HdsNavigationIconOptions,
  HdsNavigationMenuItemOptions,
  HdsNavigationMenuContentOptions,
  HdsNavigationTitleBarOptions,
  HdsTitleBarContentStyle,
  HdsNavigationTitleStyle,
  HdsNavigationIconItemStyle
} from '@kit.UIDesignKit';
import { K } from './Const';
import { L } from './Log';

/**
 * 主题：只跟随系统深浅色，不提供任何手动切换入口。
 * 通过 AppStorage 的 'dark' 驱动全局重绘，不使用 router。
 */
export class Theme {
  static apply(ctx: common.Context): void {
    const dark = Theme.systemDark(ctx);
    AppStorage.setOrCreate('dark', dark);
    Theme.paintWindow(ctx, dark);
  }

  /**
   * 读系统深浅色。ConfigurationConstant.ColorMode：DARK=0 / LIGHT=1 / NOT_SET=-1。
   * 之前的写法只认 ===0，系统给 NOT_SET 时会永远当浅色；
   * 这里明确：0=深色，1=浅色，其余（-1）按浅色兜底。
   */
  static systemDark(ctx: common.Context): boolean {
    try {
      const cfg = ctx.resourceManager.getConfigurationSync();
      const mode: number = Number(cfg.colorMode);
      return mode === 0;
    } catch (e) {
      return false;
    }
  }

  /**
   * 窗口底色跟着主题走，否则切夜间时启动瞬间会闪一下白。
   * 传进来的窗口必须是已经建好的（getMainWindowSync / getLastWindow），
   * 这样首帧之前就能刷上底色。
   *
   * 顶部一定要「沉浸」就得让窗口铺满整屏：非全屏时状态栏那一条是系统自己画的实色，
   * 半透明标题栏只能画在它下面，看着就是一根长条。所以这里改成
   * setWindowLayoutFullScreen(true) + 状态栏/导航条底色透明，
   * 再把避让区高度（状态栏、底部手势条）记进 AppStorage，由页面自己让位
   * （标题栏背板靠组件自身的 ignoreLayoutSafeArea/expandSafeArea 铺到最上沿，
   *  内容首屏留白用 Theme.BAR_H()，底部悬浮 tab 用 navIndH）。
   */
  static paint(win: window.Window, dark: boolean): void {
    const bg = dark ? K.D_BG : K.BG;
    win.setWindowBackgroundColor(bg);
    win.setWindowLayoutFullScreen(true).catch((e: Error) => {
      L.w('fullScreen fail: ' + e.message);
    });
    win.setWindowSystemBarProperties({
      statusBarColor: '#00000000',
      navigationBarColor: '#00000000',
      statusBarContentColor: dark ? '#FFFFFF' : '#000000',
      navigationBarContentColor: dark ? '#FFFFFF' : '#000000'
    }).catch((e: Error) => {
      L.w('paint bar fail: ' + e.message);
    });
    Theme.insets(win);
  }

  /** 避让区只监听一次，paint() 会被深浅色切换反复调用 */
  private static insetWatched: boolean = false;

  /**
   * 记状态栏 / 底部手势条的高度（vp）到 AppStorage。
   * getWindowAvoidArea 返回的是 px，必须按屏幕密度换算，不能当 vp 直接用；
   * 折叠屏展开、横竖屏切换时这两块会变，所以还要挂 avoidAreaChange。
   */
  static insets(win: window.Window): void {
    try {
      const d = display.getDefaultDisplaySync().densityPixels;
      const sys = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const nav = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      AppStorage.setOrCreate('statusH', Math.round(sys.topRect.height / d));
      AppStorage.setOrCreate('navIndH', Math.round(nav.bottomRect.height / d));
      if (!Theme.insetWatched) {
        Theme.insetWatched = true;
        win.on('avoidAreaChange', (data: window.AvoidAreaOptions) => {
          try {
            const dd = display.getDefaultDisplaySync().densityPixels;
            if (data.type === window.AvoidAreaType.TYPE_SYSTEM) {
              AppStorage.setOrCreate('statusH', Math.round(data.area.topRect.height / dd));
            } else if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
              AppStorage.setOrCreate('navIndH', Math.round(data.area.bottomRect.height / dd));
            }
          } catch (e) {
            L.w('avoidAreaChange: ' + (e as Error).message);
          }
        });
      }
    } catch (e) {
      L.w('insets fail: ' + (e as Error).message);
    }
  }

  static paintWindow(ctx: common.Context, dark: boolean): void {
    window.getLastWindow(ctx).then((win: window.Window) => {
      Theme.paint(win, dark);
    }).catch(() => {
      // 拿不到窗口就算了
    });
  }

  static isDark(): boolean {
    return AppStorage.get<boolean>('dark') === true;
  }

  static bg(): string {
    return Theme.isDark() ? K.D_BG : K.BG;
  }

  static card(): string {
    return Theme.isDark() ? K.D_CARD : K.CARD;
  }

  static tx(): string {
    return Theme.isDark() ? K.D_TX : K.TX;
  }

  static tx2(): string {
    return Theme.isDark() ? K.D_TX2 : K.TX2;
  }

  static blue(): string {
    return Theme.isDark() ? K.D_BLUE : K.BLUE;
  }

  static orange(): string {
    return Theme.isDark() ? K.D_ORANGE : K.ORANGE;
  }

  static seg(): string {
    return Theme.isDark() ? K.D_SEG : K.SEG;
  }

  static line(): string {
    return Theme.isDark() ? K.D_LINE : K.LINE;
  }

  /**
   * HDS 标题栏（MINI 档）里「标题内容带」的高度，官方固定 56vp，配合下面的 BAR_H 使用。
   */
  static readonly NAV_H: number = 56;

  /** 状态栏避让高度（vp），取不到就按 0 兜底 */
  static statusH(): number {
    const v = AppStorage.get<number>('statusH');
    return v === undefined ? 0 : v;
  }

  /** 底部手势条避让高度（vp） */
  static navIndH(): number {
    const v = AppStorage.get<number>('navIndH');
    return v === undefined ? 0 : v;
  }

  /**
   * 标题栏总高 = 状态栏 + 内容带（HDS MINI 档 56vp）。
   * 标题栏内容带避让状态栏（hdsBar 里 avoidLayoutSafeArea: true），所以总高是状态栏 + 内容带；
   * 组件开了 ignoreLayoutSafeArea，内容区从 y=0 起算，
   * 所以首屏留白（padding.top / contentStartOffset / Blank）一律用它，不能用 56，
   * 也不能再额外加一次状态栏高度——上一版「很大空」就是状态栏被算了两遍。
   */
  static BAR_H(): number {
    return Theme.NAV_H + Theme.statusH();
  }

  /**
   * 顶部标题栏统一走 @kit.UIDesignKit 的 HdsNavigation / HdsNavDestination，
   * 这里给 9 个页面共用的 titleBar 参数（原生 Navigation 的 systemMaterial
   * 只管返回键/menu 背板，标题栏整条的沉浸光感官方只在 HDS 上开放）：
   * - scrollEffectType: IMMERSIVE_GRADIENT_BLUR（6.1.0(23)）→ 官方原话「模糊区域更大，
   *   过渡更自然，沉浸感更强」，配合 bindToScrollable 才有随滚动渐变的动态模糊；
   * - blurRadius: 128（该枚举取值 0~128，只有 GRADIENT_BLUR / IMMERSIVE_GRADIENT_BLUR 生效）→ 背板模糊拉满；
   *   maskExtraHeight: 0 —— 官方定义「实际蒙层高度 = 标题栏高度 + maskExtraHeight」，默认 32，
   *   留默认或给 56 都会让模糊带往下多伸一大截，刚进页面（还没滚动）标题栏下面那行正文就被糊住
   *   （真机反馈的「模糊范围太大」），所以蒙层严格收在标题栏自身高度内；
   *   注意不写 backgroundStyle.backgroundColor：配了底色就把滚动模糊盖掉了；
   * - blurStrategy: ENABLE → 不给系统降级的机会，强制开启模糊（默认 ADAPTIVE 会按算力档位砍）；
   * - systemMaterialEffect: IMMERSIVE + EXQUISITE → 沉浸光感材质写死强效档，
   *   和底部 HdsTabs 的 barFloatingStyle 保持一致，返回键 / menu 按钮背板都跟着走这套材质；
   * - avoidLayoutSafeArea: true → 标题栏内容（主标题 + 返回键 + menu）主动避让状态栏，
   *   否则整条内容带从 y=0 起画，标题和返回键压在状态栏的时间/电量上面（真机反馈的「文字错位」）；
   *   背景照样铺到屏幕最上沿——那是组件上的 ignoreLayoutSafeArea + expandSafeArea 管的，两者互不影响；
   * - enableComponentSafeArea: false → 不把标题栏设成组件级安全区，否则内容永远钻不到标题栏底下，看不出通透；
   * - mainTitleSize: TITLE_ML → 标题字号取「中大」档（默认偏小），仅 MINI 标题模式下生效；
   * - contentStyle → 标题栏的文字/图标按深浅色走 Theme.tx()（浅色 #000000 / 深色 #FFFFFF）。
   *   不写的话真机上主标题、返回箭头、menu 文字都是白的，浅色模式下几乎看不见；
   *   注意这套样式要同时挂给 originalStyle（未滚动）和 scrollEffectStyle（滚动后），
   *   只挂一边会出现「一进页面是白的、滚一下才变黑」的跳色。
   */
  static hdsBar(mainTitle: ResourceStr, menu?: HdsNavigationMenuContentOptions): HdsNavigationTitleBarOptions {
    const tx = Theme.tx();
    const ts: HdsNavigationTitleStyle = {
      mainTitleColor: tx,
      subTitleColor: tx
    };
    const icon: HdsNavigationIconItemStyle = { iconColor: tx, textColor: tx };
    const cs: HdsTitleBarContentStyle = {
      titleStyle: ts,
      backIconStyle: icon,
      menuStyle: icon,
      subIconStyle: icon
    };
    const o: HdsNavigationTitleBarOptions = {
      avoidLayoutSafeArea: true,
      enableComponentSafeArea: false,
      content: {
        title: {
          mainTitle: mainTitle,
          mainTitleSize: TitleSize.TITLE_ML
        },
        menu: menu
      },
      style: {
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR,
          blurEffectiveStartOffset: LengthMetrics.vp(0),
          blurEffectiveEndOffset: LengthMetrics.vp(56)
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 128,
            maskExtraHeight: 0
          },
          contentStyle: cs
        },
        originalStyle: {
          backgroundStyle: {
            blurRadius: 128
          },
          contentStyle: cs
        },
        blurStrategy: BlurStrategy.ENABLE,
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.IMMERSIVE,
          materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
        }
      }
    };
    return o;
  }

  /**
   * 标题栏右上角菜单（HDS 写法）：文字型按钮用 TextStyleMode.NORMAL，
   * 带图标的给 icon: SymbolGlyphModifier。原先原生 Navigation 的 .menus() 只有 value/action。
   */
  static hdsTextMenu(items: MenuText[]): HdsNavigationMenuContentOptions {
    const value: HdsNavigationMenuItemOptions[] = [];
    for (const it of items) {
      const c: HdsNavigationIconOptions = {
        label: it.label,
        type: TextStyleMode.NORMAL,
        isEnabled: true,
        action: () => it.then()
      };
      const m: HdsNavigationMenuItemOptions = { content: c };
      value.push(m);
    }
    const o: HdsNavigationMenuContentOptions = { value: value, maxCount: 3 };
    return o;
  }
}

/** 标题栏文字菜单项 */
export class MenuText {
  label: string;
  then: () => void;

  constructor(label: string, then: () => void) {
    this.label = label;
    this.then = then;
  }
}

