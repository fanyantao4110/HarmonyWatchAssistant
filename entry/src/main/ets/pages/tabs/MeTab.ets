import { Theme } from '../../common/Theme';
import { Store } from '../../service/Store';
import { Repo } from '../../service/Repo';
import { DevEcoAuth } from '../../service/DevEcoAuth';
import { ChoiceDialog, ChoiceOption, InputDialog } from '../../view/Dialogs';

@Component
export struct MeTab {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @State count: string = '';
  @State agcState: string = '未登录';
  @State devCount: string = '';
  private dlg: CustomDialogController | undefined = undefined;

  aboutToAppear(): void {
    this.refresh();
  }

  private refresh(): void {
    this.count = Store.cfgGet('store_count', '0') + ' 个可下载';
    this.agcState = DevEcoAuth.isLoggedIn() ? ('已登录 ' + DevEcoAuth.label()) : '未登录';
    const n = Store.devices().length;
    this.devCount = n === 0 ? '暂无设备' : n + ' 台';
  }

  build() {
    Scroll() {
      Column() {
        Text('我的').fontSize(34).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
          .width('100%').padding({ left: 8 })
        Text('通用设置').fontSize(16).fontColor(Theme.tx2())
          .width('100%').padding({ left: 8 }).margin({ top: 4, bottom: 16 })

        Column() {
          Text('服务').fontSize(16).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
            .width('100%').padding({ left: 16, top: 16, bottom: 8 })
          this.infoRow('服务器', 'fanyantao4110.github.io', false)
          Divider().color(Theme.line()).margin({ left: 16 })
          this.infoRow('安装包目录', 'watchapp-app', false)
          Divider().color(Theme.line()).margin({ left: 16 })
          this.infoRow('重新获取应用列表', this.count, true)
        }
        .width('100%').backgroundColor(Theme.card()).borderRadius(16).margin({ top: 16 })
        .shadow({ radius: 4, color: '#10000000', offsetY: 1 })

        Column() {
          Text('一键安装').fontSize(16).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
            .width('100%').padding({ left: 16, top: 16, bottom: 8 })
          this.infoRow('开发者账号', this.agcState, true)
          Divider().color(Theme.line()).margin({ left: 16 })
          this.infoRow('设备管理', this.devCount, true)
          Divider().color(Theme.line()).margin({ left: 16 })
          this.infoRow('诊断信息', '查看', true)
          Divider().color(Theme.line()).margin({ left: 16 })
          this.infoRow('安装环境检测', '查看', true)
        }
        .width('100%').backgroundColor(Theme.card()).borderRadius(16).margin({ top: 16 })
        .shadow({ radius: 4, color: '#10000000', offsetY: 1 })

        Column().height(110)
      }
      .width('100%').padding({ left: 16, right: 16, top: 24 })
    }
    .scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
    .width('100%').height('100%').backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  infoRow(title: string, value: string, clickable: boolean) {
    Row() {
      Text(title).fontSize(15).fontColor(Theme.tx()).layoutWeight(1)
      Text(value).fontSize(13).fontColor(Theme.tx2()).maxLines(2).textAlign(TextAlign.End)
    }
    .width('100%').constraintSize({ minHeight: 56 }).padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .onClick(() => {
      if (!clickable) {
        return;
      }
      if (title === '重新获取应用列表') {
        this.reload();
      } else if (title === '开发者账号') {
        this.agcMenu();
      } else if (title === '设备管理') {
        this.stack.pushPathByName('devices', '');
      } else if (title === '诊断信息') {
        this.stack.pushPathByName('diag', '');
      } else if (title === '安装环境检测') {
        this.stack.pushPathByName('installCheck', '');
      }
    })
  }

  private agcMenu(): void {
    const logged = DevEcoAuth.isLoggedIn();
    const opts: ChoiceOption[] = [];
    opts.push(new ChoiceOption('登录 DevEco 账号',
      logged ? '重新登录可刷新授权（token 过期会自动续期）' : '登录后即可在线申请调试 Profile', false));
    opts.push(new ChoiceOption('填写授权页地址', '默认用官方授权页，一般不用改', false));
    if (logged) {
      opts.push(new ChoiceOption('退出登录', '清除本地授权，下次安装前需要重新登录', true));
    }
    this.dlg = new CustomDialogController({
      builder: ChoiceDialog({
        title: '开发者账号',
        message: logged ? ('已登录：' + DevEcoAuth.label()) : '未登录：一键安装前需要登录',
        options: opts,
        onPick: (i: number) => {
          if (i === 0) {
            this.devEcoLogin();
          } else if (i === 1) {
            this.editLoginAddr();
          } else {
            DevEcoAuth.logout();
            this.refresh();
          }
        }
      }),
      autoCancel: true,
      customStyle: true,
      alignment: DialogAlignment.Center,
      width: '86%'
    });
    this.dlg.open();
  }

  private async reload(): Promise<void> {
    try {
      const s = await Repo.load();
      Store.cfgPut('store_count', String(s.downloadable().length));
      this.refresh();
    } catch (e) {
      this.agcState = '拉取失败：' + (e as Error).message;
    }
  }

  /** 通用输入弹窗（登录地址等） */
  private ask(title: string, desc: string, value: string, placeholder: string, numberOnly: boolean,
    cb: (t: string) => void): void {
    this.dlg = new CustomDialogController({
      builder: InputDialog({
        title: title,
        desc: desc,
        value: value,
        placeholder: placeholder,
        numberOnly: numberOnly,
        onSave: (t: string) => { cb(t); }
      }),
      autoCancel: true,
      customStyle: true,
      alignment: DialogAlignment.Center,
      width: '86%'
    });
    this.dlg.open();
  }

  private devEcoLogin(): void {
    this.stack.pushPathByName('devEco', '');
    setTimeout(() => this.refresh(), 1200);
  }

  private editLoginAddr(): void {
    this.ask('授权页地址', '留空使用默认：' + DevEcoAuth.defaultLoginUrl(),
      Store.agcGet('login_addr', ''), DevEcoAuth.defaultLoginUrl(), false, (t: string) => {
        DevEcoAuth.setLoginBase(t);
        this.refresh();
      });
  }

}
