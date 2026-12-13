import { Theme } from '../common/Theme';
import { Store } from '../service/Store';
import { DeviceRecord } from '../common/Models';
import { pasteboard } from '@kit.BasicServicesKit';
import { Agc } from '../service/Agc';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

import { Dir } from '../common/Dir';
@Component
export struct DevicesPage {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @State list: DeviceRecord[] = [];
  @State tip: string = '';
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.reload();
  }

  private reload(): void {
    this.list = Store.devices();
    this.tip = this.list.length === 0
      ? '还没有设备。连接手表后会自动登记，这里就会出现。'
      : '共 ' + this.list.length + ' 台设备，点击可管理。连新手表会自动添加。';
  }

  /** 同步到 AGC 调试设备列表并申请一份调试 Profile（对齐安卓 DevicesActivity） */
  private async provision(d: DeviceRecord): Promise<void> {
    if (d.udid.length === 0) {
      this.tip = '这台设备还没有 UDID，请先连接一次手表。';
      return;
    }
    if (!Agc.hasCredential()) {
      this.tip = '请先在「我的 → AGC 密钥」导入凭据或登录 DevEco 账号。';
      return;
    }
    this.busy = true;
    this.tip = '正在同步设备并申请 Profile…';
    try {
      const deviceId = await Agc.ensureDevice(d.udid, d.name.length > 0 ? d.name : 'HUAWEI Watch');
      const certId = await Agc.ensureCert();
      const bundle = 'com.wlaz.watchassistant';
      const appId = await Agc.ensureApp(bundle, '鸿蒙手表助手');
      const p7b = await Agc.createProfile(appId, certId, deviceId, bundle, 'wl_' + Date.now());
      const ctx = getContext(this) as common.UIAbilityContext;
      const dir = ctx.filesDir + '/agc';
      Dir.ensure(dir);
      const f = fs.openSync(dir + '/wl_debug.p7b', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, p7b);
      fs.closeSync(f);
      Store.markAgc(d.mac, true);
      this.tip = 'Profile 已申请并保存（' + p7b.length + ' 字节）';
    } catch (e) {
      this.tip = '失败：' + (e as Error).message;
    }
    this.busy = false;
    this.reload();
  }

  private actions(d: DeviceRecord): void {
    this.getUIContext().showActionSheet({
      title: d.name,
      message: 'UDID ' + shortUdid(d.udid),
      sheets: [
        {
          title: '同步到 AGC 并申请 Profile',
          action: () => { this.provision(d); }
        },
        {
          title: '复制 UDID',
          action: () => {
            const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, d.udid);
            pasteboard.getSystemPasteboard().setDataSync(data);
            this.tip = 'UDID 已复制';
          }
        },
        {
          title: '删除记录',
          action: () => {
            Store.removeDevice(d.mac);
            this.reload();
          }
        },
        { title: '取消', action: () => {} }
      ]
    });
  }

  build() {
    NavDestination() {
      Column() {
        Row() {
          Text('‹').width(40).height(40).textAlign(TextAlign.Center)
            .fontSize(26).fontColor(Theme.tx()).backgroundColor(Theme.card()).borderRadius(20)
            .onClick(() => this.stack.pop())
          Text('设备管理').fontSize(24).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
            .layoutWeight(1).margin({ left: 14 })
        }.width('100%')
        Row() {
          Text(this.tip).fontSize(13).fontColor(Theme.tx2()).layoutWeight(1)
          if (this.busy) {
            LoadingProgress().width(20).height(20).color(Theme.blue())
          }
        }.width('100%').margin({ top: 10 })

        List({ space: 8 }) {
          ForEach(this.list, (d: DeviceRecord) => {
            ListItem() {
              Row() {
                Image($r('app.media.ic_watch')).width(42).height(42)
                Column() {
                  Text(d.name.length === 0 ? 'HUAWEI Watch' : d.name)
                    .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                  Text(shortUdid(d.udid) + (d.mac.length > 0 ? '  ·  ' + d.mac : ''))
                    .fontSize(12).fontColor(Theme.tx2()).margin({ top: 3 })
                }.layoutWeight(1).alignItems(HorizontalAlign.Start).margin({ left: 12 })
                Text(d.inAgc ? 'AGC 已登记' : '未同步').fontSize(11).fontColor(Theme.tx2())
                  .height(26).padding({ left: 10, right: 10 }).borderRadius(8).backgroundColor(Theme.seg())
              }
              .width('100%').padding(14).backgroundColor(Theme.card()).borderRadius(16)
              .onClick(() => this.actions(d))
            }
          }, (d: DeviceRecord) => d.mac)
        }.layoutWeight(1).margin({ top: 12 }).scrollBar(BarState.Off)
      }
      .width('100%').height('100%').padding(20).backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    .hideTitleBar(true)
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}

function shortUdid(u: string): string {
  if (u.length === 0) {
    return 'UDID -';
  }
  if (u.length <= 16) {
    return 'UDID ' + u;
  }
  return 'UDID ' + u.substring(0, 8) + '…' + u.substring(u.length - 6);
}
