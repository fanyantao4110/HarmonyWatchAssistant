import { Theme } from '../common/Theme';
import { Store } from '../service/Store';
import { DeviceRecord } from '../common/Models';
import { pasteboard } from '@kit.BasicServicesKit';
import { Agc } from '../service/Agc';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { InputDialog } from '../view/Dialogs';
import { WatchLink } from '../service/WatchLink';

import { Dir } from '../common/Dir';
@Component
export struct DevicesPage {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @State list: DeviceRecord[] = [];
  @State tip: string = '';
  @State busy: boolean = false;
  private udidDlg: CustomDialogController | undefined = undefined;

  aboutToAppear(): void {
    this.reload();
  }

  aboutToDisappear(): void {
    if (this.udidDlg !== undefined) {
      this.udidDlg.close();
      this.udidDlg = undefined;
    }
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
      message: 'UDID ' + shortUdid(d.udid) +
        (Store.udidFix(d.mac).length > 0 ? '（已手工固定）' : ''),
      sheets: [
        {
          title: '同步到 AGC 并申请 Profile',
          action: () => { this.provision(d); }
        },
        {
          title: '手工指定 UDID / 手表蓝牙地址（推算不准时覆盖）',
          action: () => { this.askUdid(d); }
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

  /**
   * UDID 自动来源只有 sha256(序列号+地址)，而「地址」这一项鸿蒙读不到安卓那侧的值，
   * 错进 Profile 就是「图标冒一下又没了」。这里允许手工覆盖两种填法：
   * 直接填 64 位 UDID，或者填手表屏上的蓝牙地址由本 App 现算（后者不需要安卓手机）。
   */
  private askUdid(d: DeviceRecord): void {
    if (this.udidDlg !== undefined) {
      this.udidDlg.close();
    }
    this.udidDlg = new CustomDialogController({
      builder: InputDialog({
        title: '手工指定 UDID',
        desc: '不知道 UDID 就填手表自己的蓝牙地址：手表「设置 → 系统 → 关于本机」里的 MAC，' +
          '例如 E0:77:26:CF:B8:22，本 App 按安卓公式 sha256(序列号+地址) 现算成 UDID。' +
          '也可以直接填 64 位 UDID。留空保存 = 恢复自动获取。',
        placeholder: '蓝牙地址（12 位）或 64 位 UDID',
        value: Store.udidFix(d.mac),
        onSave: (t: string) => { this.saveUdid(d, t); }
      }),
      autoCancel: true,
      customStyle: true,
      alignment: DialogAlignment.Center
    });
    this.udidDlg.open();
  }

  /** 这台表已知的序列号：先看记录（1/7 会写回），再看当前会话 */
  private serialOf(d: DeviceRecord): string {
    if (d.serial.length > 0) {
      return d.serial.trim().toUpperCase();
    }
    const online = Store.norm(WatchLink.I.addr) === Store.norm(d.mac);
    return online && WatchLink.I.serial.length > 0 ? WatchLink.I.serial.trim().toUpperCase() : '';
  }

  /** 填的是蓝牙地址 → 现算 UDID，再走同一条手工指定流程（顺带学地址规律） */
  private saveMac(d: DeviceRecord, mac: string): void {
    const sn = this.serialOf(d);
    if (sn.length === 0) {
      this.tip = '这台设备还没有序列号（连上手表时 1/7 产品信息会带回来），先连一次再填地址。';
      return;
    }
    const flat = WatchLink.isMac(mac) ? mac : '';
    if (flat.length === 0) {
      this.tip = '这个地址不像蓝牙地址：' + mac;
      return;
    }
    WatchLink.udidFromMac(sn, flat).then((u: string) => {
      if (u.length === 0) {
        this.tip = '算不出 UDID：序列号或地址格式不对。';
        return;
      }
      this.tip = '按 ' + sn + ' + ' + flat + ' 算出 UDID，正在保存…';
      this.saveUdid(d, u);
    });
  }

  private saveUdid(d: DeviceRecord, text: string): void {
    const v = text.trim().toUpperCase();
    // 去掉分隔符正好 12 位 hex → 这是蓝牙地址，现算成 UDID 再走同一条保存路径
    if (WatchLink.isMac(v)) {
      this.saveMac(d, v);
      return;
    }
    if (v.length > 0 && !/^[0-9A-F]{16,128}$/.test(v)) {
      this.tip = '要么填蓝牙地址（12 位十六进制，如 E0:77:26:CF:B8:22），要么填 64 位 UDID，' +
        '当前输入长度 ' + v.length + '。';
      return;
    }
    Store.putUdidFix(d.mac, v);
    const rec = new DeviceRecord();
    rec.mac = d.mac;
    rec.name = d.name;
    rec.inAgc = d.inAgc;
    if (v.length > 0) {
      rec.udid = v;
      Store.upsertDevice(rec);
    }
    // 取消手工指定时交还给这台表自己推算的值，别把会话里的 UDID 清成空
    const online = Store.norm(WatchLink.I.addr) === Store.norm(d.mac);
    if (online) {
      WatchLink.I.udid = v.length > 0 ? v : d.udid;
    }
    if (v.length === 0) {
      this.tip = '已恢复自动 UDID，重连这台表生效。';
    } else if (!online) {
      this.tip = '已固定 UDID：' + shortUdid(v) + '。这台不是当前连接的表，连上后再存一次才能学到地址规律。';
    } else {
      this.tip = '已固定 UDID：' + shortUdid(v) + '，正在反查它是哪个地址算出来的…';
      WatchLink.I.learnUdid(v).then((r: string) => {
        this.tip = '已固定 UDID：' + shortUdid(v) + '。' + r;
        this.reload();
      });
    }
    this.reload();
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
                  Text(shortUdid(d.udid) + (d.mac.length > 0 ? '  ·  ' + d.mac : '') +
                    (d.serial.length > 0 ? '  ·  SN ' + d.serial : '') +
                    (Store.udidFix(d.mac).length > 0 ? '  ·  UDID 已固定' : ''))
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
