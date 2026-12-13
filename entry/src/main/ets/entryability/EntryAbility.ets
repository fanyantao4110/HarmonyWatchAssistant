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
    // 窗口一建好就进入沉浸式，避免切深色时顶部/底部露白边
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
