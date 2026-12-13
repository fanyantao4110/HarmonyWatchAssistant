import { common } from '@kit.AbilityKit';
import { ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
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
   */
  static paint(win: window.Window, dark: boolean): void {
    const bg = dark ? K.D_BG : K.BG;
    win.setWindowBackgroundColor(bg);
    // 深色下的顶部/底部白边来自系统栏自己的底色，直接把两条系统栏刷成主题底色，
    // 不用沉浸式全屏（全屏会让页面内容顶到状态栏里、标题和时钟打架）。
    win.setWindowLayoutFullScreen(false).catch(() => {});
    win.setWindowSystemBarProperties({
      statusBarColor: bg,
      navigationBarColor: bg,
      statusBarContentColor: dark ? '#FFFFFF' : '#000000',
      navigationBarContentColor: dark ? '#FFFFFF' : '#000000'
    }).catch((e: Error) => {
      L.w('paint bar fail: ' + e.message);
    });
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
}
