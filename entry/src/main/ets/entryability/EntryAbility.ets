import { AbilityConstant, UIAbility, Want, abilityAccessCtrl, Permissions, Configuration } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { Theme } from '../common/Theme';
import { Store } from '../service/Store';
import { WatchLink } from '../service/WatchLink';
import { Installer } from '../service/Installer';

const PERMS: Permissions[] = [
  'ohos.permission.ACCESS_BLUETOOTH',
  'ohos.permission.APPROXIMATELY_LOCATION'
];

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    Store.init(this.context);
    Theme.apply(this.context);
    WatchLink.I.init(this.context);
    Installer.init(this.context);
    this.requestPerms();
  }

  /** 蓝牙扫描与 SPP 连接需要运行时授权 */
  private async requestPerms(): Promise<void> {
    try {
      const at = abilityAccessCtrl.createAtManager();
      const res = await at.requestPermissionsFromUser(this.context, PERMS);
      if (res.authResults.some((v: number) => v !== 0)) {
        hilog.warn(0x0000, 'WL', 'bluetooth permission not fully granted');
      }
    } catch (e) {
      hilog.error(0x0000, 'WL', 'requestPermissions failed: %{public}s', (e as Error).message);
    }
  }

  /** 系统深浅色切换时立刻重算主题，否则「跟随系统」要重启才生效 */
  onConfigurationUpdate(newConfig: Configuration): void {
    Theme.apply(this.context);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // 窗口一建好就把底色刷成主题色：启动窗口的底色走的是 $color:bg（深色下已是黑色），
    // 但真窗口默认还是白的，Theme.apply 里的 getLastWindow 是异步的，
    // 首帧之前会闪一下白，所以这里先拿同步句柄刷一次，再走异步兜底。
    try {
      Theme.paint(windowStage.getMainWindowSync(), Theme.systemDark(this.context));
    } catch (e) {
      hilog.warn(0x0000, 'WL', 'sync paint failed: %{public}s', (e as Error).message);
    }
    windowStage.getMainWindow().then((win: window.Window) => {
      win.setWindowLayoutFullScreen(false).catch(() => {});
      Theme.apply(this.context);
    }).catch(() => {});
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'WL', 'loadContent failed %{public}s', JSON.stringify(err));
      } else {
        Theme.apply(this.context);
      }
    });
  }
}
