import { access } from '@kit.ConnectivityKit';
import { common } from '@kit.AbilityKit';
import { Crypto } from '../service/Crypto';
import { P7b } from '../service/P7b';
import { U } from '../common/Util';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { Theme } from '../common/Theme';
import { WatchLink } from '../service/WatchLink';
import { Store } from '../service/Store';

class CheckRow {
  name: string = '';
  ok: boolean = false;
  detail: string = '';

  constructor(name: string, ok: boolean, detail: string) {
    this.name = name;
    this.ok = ok;
    this.detail = detail;
  }
}

@Component
export struct InstallCheckPage {
  @Consume('navStack') stack: NavPathStack;
  private sc: Scroller = new Scroller();
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  @State rows: CheckRow[] = [];

  aboutToAppear(): void {
    this.run();
  }

  private async run(): Promise<void> {
    const out: CheckRow[] = [];
    let btOn = false;
    try {
      btOn = access.getState() === access.BluetoothState.STATE_ON;
    } catch (e) {
      btOn = false;
    }
    out.push(new CheckRow('蓝牙已开启', btOn, btOn ? '可扫描设备' : '请在系统设置中打开蓝牙'));
    const link = WatchLink.I;
    out.push(new CheckRow('手表已连接', link.ready, link.ready ? link.name : '请先在「设备」页连接手表'));
    out.push(new CheckRow('读出 UDID', link.udid.length > 0, link.udid.length > 0 ? link.udid : '需要连接后读取序列号'));
    out.push(new CheckRow('双协议栈', link.connected, link.connected ? 'RFCOMM 通道已建立' : '未建立 RFCOMM 通道'));
    const cred = Store.hasDevEcoLogin();
    out.push(new CheckRow('开发者账号', cred, cred ? ('已登录 ' + Store.accountLabel()) : '我的 → 开发者账号 → 登录 DevEco 账号'));
    // 真正加载一次内置私钥与证书，确保签名链路可用
    const ctx = getContext(this) as common.UIAbilityContext;
    let keyOk = false;
    let keyMsg = '内置 wl_key.pem 读取失败';
    try {
      const pem = U.str(ctx.resourceManager.getRawFileContentSync('wl_key.pem'));
      const key = await Crypto.ecPrivateKey(pem);
      keyOk = key !== undefined;
      keyMsg = keyOk ? '内置 wl_key.pem（EC secp256r1）可加载' : '私钥解析失败';
    } catch (e) {
      keyMsg = '私钥解析失败：' + (e as Error).message;
    }
    out.push(new CheckRow('签名私钥', keyOk, keyMsg));

    let caOk = false;
    let caMsg = '内置 hsu_ca.pem 读取失败';
    try {
      const text = U.str(ctx.resourceManager.getRawFileContentSync('hsu_ca.pem'));
      const re = /-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g;
      let m = re.exec(text);
      let count = 0;
      let derOk = true;
      while (m !== null) {
        count++;
        try {
          const der = P7b.fromPem(m[0]);
          if (der.length === 0) {
            derOk = false;
          }
        } catch (e) {
          derOk = false;
        }
        m = re.exec(text);
      }
      caOk = count > 0 && derOk;
      caMsg = count === 0 ? '证书链为空' : ('证书链 ' + count + ' 张' + (derOk ? '，DER 解析正常' : '，存在无法解析的证书'));
    } catch (e) {
      caMsg = '证书链解析失败：' + (e as Error).message;
    }
    out.push(new CheckRow('签名证书链', caOk, caMsg));
    this.rows = out;
  }

  build() {
    HdsNavDestination() {
      Column() {
        Text('逐项检查连接、UDID、凭据与签名材料，任一失败都会导致安装失败。')
          .fontSize(13).fontColor(Theme.tx2()).width('100%')
        List({ space: 8, scroller: this.sc }) {
          ForEach(this.rows, (r: CheckRow) => {
            ListItem() {
              Row() {
                Text(r.ok ? '✓' : '✗').fontSize(18).fontWeight(FontWeight.Bold)
                  .fontColor(r.ok ? '#34C759' : '#FF3B30').width(28)
                Column() {
                  Text(r.name).fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                  Text(r.detail).fontSize(12).fontColor(Theme.tx2()).margin({ top: 3 }).maxLines(2)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              }.width('100%').padding(14).backgroundColor(Theme.card()).borderRadius(16)
            }
          }, (r: CheckRow) => r.name)
        }.layoutWeight(1).margin({ top: 12 }).scrollBar(BarState.Off)
        Text('重新检测').width('100%').height(48).textAlign(TextAlign.Center)
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.blue())
          .backgroundColor(Theme.seg()).borderRadius(14).margin({ top: 12 })
          .onClick(() => this.run())
      }.width('100%').height('100%').padding({ left: 20, right: 20, top: 20 + Theme.BAR_H(), bottom: 20 })
      .backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    // 标题栏交给 HdsNavDestination（Theme.hdsBar）：沉浸式渐变模糊 + 沉浸光感材质 + 中大号标题；
    // 背板铺到屏幕最上沿靠页面本体的 ignoreLayoutSafeArea 扩到状态栏区域；标题栏内容带的状态栏避让在 Theme.hdsBar 里（avoidLayoutSafeArea: true）。
    .titleBar(Theme.hdsBar('安装环境检测'))
    .bindToScrollable([this.sc])
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}
