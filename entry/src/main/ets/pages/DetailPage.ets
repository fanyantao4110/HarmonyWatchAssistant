import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { AppItem, Pkg } from '../common/Models';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { Theme } from '../common/Theme';
import { C } from '../common/Const';
import { Repo } from '../service/Repo';
import { Installer } from '../service/Installer';
import { ChoiceDialog, ChoiceOption, ProgressOverlay, TipDialog } from '../view/Dialogs';
import { WatchLink } from '../service/WatchLink';

@Component
export struct DetailPage {
  @Consume('navStack') stack: NavPathStack;
  private sc: Scroller = new Scroller();
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  appId: number = 0;
  @State app: AppItem | undefined = undefined;
  @State showProgress: boolean = false;
  private dlg: CustomDialogController | undefined = undefined;
  @State pct: number = 0;
  @State msg: string = '';
  @State tick: number = 0;

  aboutToAppear(): void {
    Installer.init(getContext(this));
    this.find();
  }

  private async find(): Promise<void> {
    const cache = Repo.cached();
    if (cache !== undefined) {
      this.app = cache.byId(this.appId);
      return;
    }
    try {
      const s = await Repo.load();
      this.app = s.byId(this.appId);
    } catch (e) {
      this.msg = (e as Error).message;
    }
  }

  private copy(text: string): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setDataSync(data);
  }

  /** 系统分享面板（安卓原版这里是空按钮，鸿蒙端补成真实分享） */
  private share(url: string, title: string): void {
    try {
      const data = new systemShare.SharedData({ utd: 'general.hyperlink', content: url, title: title });
      const controller = new systemShare.ShareController(data);
      const ctx = getContext(this) as common.UIAbilityContext;
      controller.show(ctx, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DETAIL
      }).catch(() => {
        this.copy(url);
      });
    } catch (e) {
      this.copy(url);
    }
  }

  /** 悬赏应用：提交已签名 hap（与网页版 #dialog 文案一致），用新版卡片弹窗 */
  private bounty(a: AppItem): void {
    const nm = a.name.length === 0 ? '应用' : a.name;
    this.tipBox('提交已签名 hap',
      '应用：' + nm + '\n\n把【已签名的 hap】和【收款码】发到下面的邮箱，邮件里写明应用名和你的手表型号。\n\n核对通过后发放 ' + C.REWARD + '。\n\n邮箱：' + C.MAIL,
      '打开邮件', () => { this.mailBounty(nm); }, '复制邮箱', () => { this.copy(C.MAIL); });
  }

  private mailBounty(nm: string): void {
    const subject = '提交已签名 hap：' + nm;
    const body = '应用名：' + nm + '\n\n手表型号：（请填写你的手表型号）\n\n' +
      '附件：已签名 hap + 收款码（请把两个文件作为附件添加）\n\n核对通过后发放 ' + C.REWARD + '，收款码请一并附上。';
    const uri = 'mailto:' + C.MAIL + '?subject=' + encodeURIComponent(subject) + '&body=' + encodeURIComponent(body);
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.sendToData',
      uri: uri
    }).catch(() => {
      this.copy(C.MAIL);
      this.tipBox('没有找到邮件应用', '邮箱已复制，请手动发送到 ' + C.MAIL);
    });
  }

  private pickPkg(a: AppItem): void {
    if (!WatchLink.I.ready) {
      this.tipBox('请先连接设备', '下载和安装要用已连接手表的 UDID 申请 Profile，先连上手表。', '去连接', () => {
        this.stack.pushPathByName('pair', '');
      });
      return;
    }
    const opts: ChoiceOption[] = [];
    for (let i = 0; i < a.pkgs.length; i++) {
      const pk: Pkg = a.pkgs[i];
      opts.push(new ChoiceOption(pk.label(), '对应型号专用安装包', false));
    }
    this.dlg = new CustomDialogController({
      builder: ChoiceDialog({
        title: '选择手表型号',
        message: '不同型号的安装包不通用，选你手表对应的那一版',
        options: opts,
        onPick: (i: number) => { this.install(a, a.pkgs[i]); }
      }),
      autoCancel: true,
      customStyle: true,
      alignment: DialogAlignment.Center,
      width: '86%'
    });
    this.dlg.open();
  }

  private async install(a: AppItem, p: Pkg): Promise<void> {
    this.pct = 0;
    this.msg = '准备中…';
    this.showProgress = true;
    await Installer.installFromStore(a, p, (pct: number, m: string) => {
      this.pct = pct;
      this.msg = m;
    }, (ok: boolean, m: string) => {
      this.showProgress = false;
      if (!ok) {
        this.tipBox('安装失败', m);
      }
    });
  }

  private sheet(title: string, message: string, opts: ChoiceOption[], pick: (i: number) => void): void {
    this.dlg = new CustomDialogController({
      builder: ChoiceDialog({ title: title, message: message, options: opts, onPick: pick }),
      autoCancel: true,
      customStyle: true,
      alignment: DialogAlignment.Center,
      width: '86%'
    });
    this.dlg.open();
  }

  /** 新版提示弹窗（TipDialog 卡片样式），cancel 非空时多一个次级按钮 */
  private tipBox(title: string, message: string, ok?: string, then?: () => void,
    cancel?: string, cancelThen?: () => void): void {
    this.dlg = new CustomDialogController({
      builder: TipDialog({
        title: title,
        message: message,
        okText: ok === undefined ? '知道了' : ok,
        cancelText: cancel === undefined ? '' : cancel,
        onOk: () => {
          if (then !== undefined) {
            then();
          }
        },
        onCancel: () => {
          if (cancelThen !== undefined) {
            cancelThen();
          }
        }
      }),
      autoCancel: true,
      customStyle: true,
      alignment: DialogAlignment.Center,
      width: '84%'
    });
    this.dlg.open();
  }

  @Builder
  stat(value: string, label: string) {
    Column() {
      Text(value).fontSize(18).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
      Text(label).fontSize(12).fontColor(Theme.tx2()).margin({ top: 3 })
    }.layoutWeight(1)
  }

  build() {
    HdsNavDestination() {
      Stack() {
        Column() {
          // 顶部返回交给系统原生标题栏
          if (this.app === undefined) {
            LoadingProgress().width(48).height(48).color(Theme.blue()).margin({ top: 100 })
          } else {
            Scroll(this.sc) {
              Column() {
                Row() {
                  Image(this.app.icon.length === 0 ? $r('app.media.ic_watch') : C.SITE + this.app.icon)
                    .width(80).height(80).objectFit(ImageFit.Cover).borderRadius(12)
                    .alt($r('app.media.ic_watch'))
                  Column() {
                    Text(this.app.name).fontSize(24).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                      .maxLines(2)
                    Text(this.app.subText()).fontSize(15).fontColor(Theme.tx2()).margin({ top: 6 })
                    if (this.app.downloadable()) {
                      Text('获取').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
                        .height(40).padding({ left: 22, right: 22 }).borderRadius(20)
                        .backgroundColor(Theme.blue()).margin({ top: 12 })
                        .onClick(() => {
                          if (this.app !== undefined) {
                            this.pickPkg(this.app);
                          }
                        })
                    } else {
                      Text('提交悬赏').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
                        .height(40).padding({ left: 20, right: 20 }).borderRadius(20)
                        .backgroundColor(Theme.orange()).margin({ top: 12 })
                        .onClick(() => {
                          if (this.app !== undefined) {
                            this.bounty(this.app);
                          }
                        })
                    }
                  }
                  .layoutWeight(1).alignItems(HorizontalAlign.Start).margin({ left: 16 })
                }
                .width('100%').padding({ left: 24, right: 24, top: 16, bottom: 16 })
                .alignItems(VerticalAlign.Top)

                Divider().color(Theme.line()).margin({ left: 24, right: 24 })

                Row() {
                  this.stat(this.app.size.length === 0 ? '-' : this.app.size, '文件大小')
                  this.stat(this.app.dl > 0 ? String(this.app.dl) : '-', '累计下载')
                  this.stat(this.app.rating > 0 ? this.app.rating + '.0' : '-', '评分')
                }
                .width('100%').padding({ left: 34, right: 34, top: 20, bottom: 20 })

                Divider().color(Theme.line()).margin({ left: 24, right: 24 })

                Row({ space: 12 }) {
                  Text('分享').fontSize(15).fontColor(Theme.tx()).height(42).textAlign(TextAlign.Center)
                    .layoutWeight(1).backgroundColor(Theme.seg()).borderRadius(12)
                    .onClick(() => {
                      if (this.app !== undefined) {
                        this.share(C.SITE + 'app.html?id=' + this.app.id, this.app.name);
                      }
                    })
                  Text('复制网页链接').fontSize(15).fontColor(Theme.tx()).height(42).textAlign(TextAlign.Center)
                    .layoutWeight(1).backgroundColor(Theme.seg()).borderRadius(12)
                    .onClick(() => {
                      if (this.app !== undefined) {
                        this.copy(C.SITE + 'app.html?id=' + this.app.id);
                      }
                    })
                }.width('100%').padding({ left: 24, right: 24, top: 16 })

                Text('适配设备').fontSize(16).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                  .width('100%').padding({ left: 24, top: 20 })

                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.app.dev, (d: string) => {
                    Text(C.devName(d)).fontSize(12)
                      .fontColor(this.app !== undefined && this.app.haveDevs().includes(d) ? Theme.blue() : Theme.tx2())
                      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                      .backgroundColor(Theme.seg()).borderRadius(12)
                      .margin({ right: 6, top: 6 })
                  }, (d: string) => d)
                }.width('100%').padding({ left: 24, right: 24, top: 8 })

                if (this.app.shots.length > 0) {
                  Text('应用截图').fontSize(16).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                    .width('100%').padding({ left: 24, top: 20 })
                  Scroll() {
                    Row({ space: 8 }) {
                      ForEach(this.app.shots, (p: string) => {
                        Image(C.SITE + p).width(140).height(140).objectFit(ImageFit.Contain)
                      }, (p: string) => p)
                    }
                  }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
                  .width('100%').padding({ left: 24, right: 24, top: 8 })
                }

                Text('应用介绍').fontSize(16).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                  .width('100%').padding({ left: 24, top: 20 })
                Text(this.app.desc.length === 0 ? '（暂无介绍）' : this.app.desc)
                  .fontSize(15).fontColor(Theme.tx()).lineHeight(23)
                  .width('calc(100% - 48vp)').padding(16)
                  .backgroundColor(Theme.card()).borderRadius(16)
                  .margin({ left: 24, right: 24, top: 8 })

                Text('版本与更新').fontSize(16).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
                  .width('100%').padding({ left: 24, top: 20 })
                Column() {
                  this.verRow('当前版本', this.app.ver.length === 0 ? '-' : 'v' + this.app.ver)
                  Divider().color(Theme.line())
                  this.verRow('更新时间', this.app.up.length === 0 ? '-' : this.app.up)
                  Divider().color(Theme.line())
                  this.verRow('开发者', this.app.devName.length === 0 ? '-' : this.app.devName)
                }
                .width('calc(100% - 48vp)').padding(16).backgroundColor(Theme.card()).borderRadius(16)
                .margin({ left: 24, right: 24, top: 8 })

                Column().height(96)
              }
              // 首屏留白放在滚动内容内部：Scroll 自己从 y=0 铺满，
              // 往上滚时内容才钻得进半透明标题栏底下，模糊 / 材质才看得见
              .width('100%').padding({ top: Theme.BAR_H() })
            }
            .layoutWeight(1).scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
          }
        }
        .width('100%').height('100%')
        .backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

        ProgressOverlay({ visible: this.showProgress, pct: this.pct, message: this.msg })
      }
      .width('100%').height('100%')
    }
    // 标题栏交给 HdsNavDestination（Theme.hdsBar）：沉浸式渐变模糊 + 沉浸光感材质 + 中大号标题；
    // 背板铺到屏幕最上沿靠页面本体的 ignoreLayoutSafeArea 扩到状态栏区域；标题栏内容带的状态栏避让在 Theme.hdsBar 里（avoidLayoutSafeArea: true）。
    .titleBar(Theme.hdsBar('应用详情'))
    .bindToScrollable([this.sc])
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }

  @Builder
  verRow(k: string, v: string) {
    Row() {
      Text(k).fontSize(15).fontColor(Theme.tx2()).layoutWeight(1)
      Text(v).fontSize(15).fontColor(Theme.tx())
    }.width('100%').padding({ top: 8, bottom: 8 })
  }
}
