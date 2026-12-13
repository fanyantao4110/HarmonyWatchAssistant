import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { WatchItem } from '../common/Models';
import { Theme } from '../common/Theme';
import { WatchLink } from '../service/WatchLink';
import { Installer } from '../service/Installer';
import { WatchfaceReplace } from '../service/WatchfaceReplace';
import { ChoiceDialog, ChoiceOption, ProgressOverlay, TipDialog } from '../view/Dialogs';

@Component
export struct AppManagerPage {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  addr: string = '';
  type: number = 1;
  @State items: WatchItem[] = [];
  @State tip: string = '正在读取手表应用列表…';
  @State showProgress: boolean = false;
  @State pct: number = 0;
  @State msg: string = '';
  @State tick: number = 0;
  private dlg: CustomDialogController | undefined = undefined;

  aboutToAppear(): void {
    Installer.init(getContext(this));
    const link = WatchLink.I;
    link.onLists = () => {
      this.items = this.type === 2 ? link.faces.slice() : link.apps.slice();
      this.tip = '共 ' + this.items.length + ' 个' + (this.type === 2 ? '表盘' : '应用');
      this.tick++;
    };
    link.onInstall = (p: number, m: string) => {
      this.pct = p;
      this.msg = m;
      this.tip = m;
    };
    this.refresh();
  }

  private refresh(): void {
    this.tip = '正在读取手表' + (this.type === 2 ? '表盘' : '应用') + '列表…';
    if (this.type === 2) {
      WatchLink.I.requestFaceList();
      this.items = WatchLink.I.faces.slice();
    } else {
      WatchLink.I.requestAppList();
      this.items = WatchLink.I.apps.slice();
    }
    setTimeout(() => {
      this.items = this.type === 2 ? WatchLink.I.faces.slice() : WatchLink.I.apps.slice();
      this.tip = '共 ' + this.items.length + ' 个' + (this.type === 2 ? '表盘' : '应用');
    }, 1200);
  }

  private uninstall(item: WatchItem): void {
    if (item.type === 2) {
      const opts: ChoiceOption[] = [];
      opts.push(new ChoiceOption('设为当前表盘', '把手表桌面切到这个表盘', false));
      opts.push(new ChoiceOption('删除表盘', '从手表上移除这个表盘', true));
      this.sheet(item.title, '版本 ' + item.version, opts, (i: number) => {
        if (i === 0) {
          WatchLink.I.activateItem(item);
          this.tip = '已发送激活请求，正在刷新…';
          setTimeout(() => this.refresh(), 2500);
        } else {
          this.confirmDelete(item);
        }
      });
      return;
    }
    this.confirmDelete(item);
  }

  /** 统一的自定义选项弹窗（替代系统 ActionSheet） */
  private sheet(title: string, message: string, opts: ChoiceOption[], pick: (i: number) => void): void {
    this.dlg = new CustomDialogController({
      builder: ChoiceDialog({
        title: title,
        message: message,
        options: opts,
        onPick: pick
      }),
      autoCancel: true,
      customStyle: true,
      alignment: DialogAlignment.Center,
      width: '86%'
    });
    this.dlg.open();
  }

  private tipBox(title: string, message: string, ok: string, then?: () => void): void {
    this.dlg = new CustomDialogController({
      builder: TipDialog({
        title: title,
        message: message,
        okText: ok,
        onOk: () => {
          if (then !== undefined) {
            then();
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

  private confirmDelete(item: WatchItem): void {
    this.tipBox('确认删除',
      item.title + (item.version.length > 0 ? '（v' + item.version + '）' : '') + '\n删除后需要重新安装才能恢复。',
      '删除', () => {
        WatchLink.I.deleteItem(item);
        this.tip = '已发送删除请求，正在刷新…';
        setTimeout(() => this.refresh(), 2500);
      });
  }

  private chooseInstall(): void {
    if (this.type === 2) {
      // 替换法先不对外开放（逻辑留在 chooseReplaceTarget / WatchfaceReplace 里，需要时再挂回来）
      this.pickFile(true, true);
      return;
    }
    const opts: ChoiceOption[] = [];
    opts.push(new ChoiceOption('直接安装', '仅支持已签名的 .hap', false));
    opts.push(new ChoiceOption('签名后再安装', '从 .app 里取出安装包并在线签名', false));
    this.sheet('导入应用', '从「文件管理」里选择安装包', opts, (i: number) => {
      this.pickFile(false, i === 0);
    });
  }

  /** 替换法第一步：选手表上已存在的普通表盘作为槽位 */
  private chooseReplaceTarget(): void {
    const faces = WatchLink.I.faces;
    const opts: ChoiceOption[] = [];
    const droppable: WatchItem[] = [];
    let presetCount = 0;
    for (let i = 0; i < faces.length; i++) {
      const f = faces[i];
      if (!WatchfaceReplace.isReplaceable(f)) {
        if (f.preset) {
          presetCount++;
        }
        continue;
      }
      droppable.push(f);
    }
    for (const f of droppable) {
      opts.push(new ChoiceOption(f.title, 'v' + f.version + ' · 普通表盘', false));
    }
    if (opts.length === 0) {
      this.tipBox('没有可替换的表盘',
        presetCount > 0
          ? '手表上只有预置表盘。预置表盘受固件保护，不能当替换槽位。先在手表上新建一个普通表盘再试。'
          : '手表上没有可用于替换的普通表盘。先在手表上添加一个普通表盘，刷新后再试。', '知道了');
      return;
    }
    this.sheet('选择要替换的表盘',
      '只列出可替换的普通表盘（预置/视频/相册类已被过滤）', opts, (i: number) => {
        if (i >= 0 && i < droppable.length) {
          this.pickFile(true, false, droppable[i]);
        }
      });
  }

  private async pickFile(isFace: boolean, direct: boolean, target?: WatchItem): Promise<void> {
    if (!WatchLink.I.ready) {
      this.tipBox('请先连接设备', '安装前需要先连接手表。', '去连接', () => {
        this.stack.pushPathByName('pair', '');
      });
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = new picker.DocumentViewPicker(ctx);
      const uris = await p.select({
        maxSelectNumber: 1,
        fileSuffixFilters: isFace ? ['.hwt'] : ['.hap', '.app']
      });
      if (uris.length === 0) {
        return;
      }
      const uri = uris[0];
      const dst = ctx.cacheDir + '/local_' + Date.now() + (isFace ? '.hwt' : (direct ? '.hap' : '.app'));
      const srcFd = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      fs.copyFileSync(srcFd.fd, dst);
      fs.closeSync(srcFd);
      this.pct = 0;
      this.msg = '准备安装…';
      this.showProgress = true;
      const onP = (pct: number, m: string) => {
        this.pct = pct;
        this.msg = m;
      };
      const onDone = (ok: boolean, m: string) => {
        this.showProgress = false;
        this.tip = m;
        if (!ok) {
          this.tipBox('安装失败', m, '知道了');
        } else {
          setTimeout(() => this.refresh(), 1500);
        }
      };
      if (target !== undefined) {
        await Installer.installFaceReplace(target, dst, onP, onDone);
      } else {
        await Installer.installLocal(dst, isFace, direct, onP, onDone);
      }
    } catch (e) {
      this.tip = '选择文件失败：' + (e as Error).message;
    }
  }

  build() {
    NavDestination() {
      Stack() {
        Column() {
          Row() {
            Text('‹').width(40).height(40).textAlign(TextAlign.Center)
              .fontSize(26).fontColor(Theme.tx())
              .backgroundColor(Theme.card()).borderRadius(20)
              .onClick(() => this.stack.pop())
            Text(this.type === 2 ? '表盘管理' : '应用管理')
              .fontSize(24).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
              .layoutWeight(1).margin({ left: 14 })
            Text('安装').fontSize(14).fontWeight(FontWeight.Bold).fontColor(Theme.blue())
              .height(40).padding({ left: 16, right: 16 }).borderRadius(12)
              .backgroundColor(Theme.seg()).margin({ right: 8 }).textAlign(TextAlign.Center)
              .onClick(() => this.chooseInstall())
            Text('刷新').fontSize(14).fontWeight(FontWeight.Bold).fontColor(Theme.blue())
              .height(40).padding({ left: 16, right: 16 }).borderRadius(12)
              .backgroundColor(Theme.seg()).textAlign(TextAlign.Center)
              .onClick(() => this.refresh())
          }.width('100%')

          Text(this.tip).fontSize(13).fontColor(Theme.tx2()).width('100%').margin({ top: 10 })

          List({ space: 8 }) {
            ForEach(this.items, (it: WatchItem) => {
              ListItem() {
                Row() {
                  Image($r('app.media.ic_watch')).width(42).height(42)
                  Column() {
                    Text(it.title.length === 0 ? '未命名' : it.title)
                      .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.tx()).maxLines(1)
                    Text(it.subOf()).fontSize(12).fontColor(Theme.tx2()).margin({ top: 3 }).lineHeight(17)
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start).margin({ left: 12 })
                  Text(it.badge()).fontSize(11).fontColor(Theme.tx2())
                    .height(26).padding({ left: 10, right: 10 }).borderRadius(8)
                    .backgroundColor(Theme.seg())
                }
                .width('100%').padding(14).backgroundColor(Theme.card()).borderRadius(16)
                .onClick(() => this.uninstall(it))
              }
            }, (it: WatchItem) => it.identifier + it.version)
          }
          .layoutWeight(1).margin({ top: 12 }).scrollBar(BarState.Off)
        }
        .width('100%').height('100%').padding(20).backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

        ProgressOverlay({ visible: this.showProgress, pct: this.pct, message: this.msg })
      }.width('100%').height('100%')
    }
    .hideTitleBar(true)
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}
