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
  /** 替换法进行中的标记：进度浮层这时候才显示「取消」 */
  @State replacing: boolean = false;
  private dlg: CustomDialogController | undefined = undefined;
  private replacePath: string = '';
  private replaceName: string = '';
  private cancelled: boolean = false;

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
      if (item.rejected) {
        opts.push(new ChoiceOption('这块不是预置表盘', '解除「固件拒绝改写」标记，重新允许当作替换目标', false));
      }
      opts.push(new ChoiceOption('删除表盘', '从手表上移除这个表盘', true));
      this.sheet(item.title, '版本 ' + item.version + (item.kind.length > 0 ? ' · ' + item.kind : ''), opts,
        (i: number) => {
          if (i === 0) {
            WatchLink.I.activateItem(item);
            this.tip = '已发送激活请求，正在刷新…';
            setTimeout(() => this.refresh(), 2500);
          } else if (item.rejected && i === 1) {
            WatchLink.I.unmarkFaceRejected(item);
            this.tip = '已解除预置标记，这块表盘重新可以选为替换目标';
            this.refresh();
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

  private tipBox(title: string, message: string, ok: string, then?: () => void,
    cancel?: string, onCancel?: () => void): void {
    this.dlg = new CustomDialogController({
      builder: TipDialog({
        title: title,
        message: message,
        okText: ok,
        cancelText: cancel === undefined ? '' : cancel,
        onOk: () => {
          if (then !== undefined) {
            then();
          }
        },
        onCancel: () => {
          if (onCancel !== undefined) {
            onCancel();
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
      const fopts: ChoiceOption[] = [];
      fopts.push(new ChoiceOption('直接传输', '适用于鸿蒙 6.0.0.32 以下，走普通「新增表盘」', false));
      fopts.push(new ChoiceOption('替换法安装',
        '鸿蒙 6.0.0.32 及以上：借手表上已有的普通表盘槽，原资源 ID + 版本号加一覆盖', false));
      this.sheet('安装表盘', '从「文件管理」里选择 .hwt 表盘包', fopts, (i: number) => {
        if (i === 0) {
          this.pickFile(true, true);
        } else {
          this.startReplace();
        }
      });
      return;
    }
    const opts: ChoiceOption[] = [];
    opts.push(new ChoiceOption('直接安装', '仅支持已签名的 .hap', false));
    opts.push(new ChoiceOption('签名后再安装', '从 .app 里取出安装包并在线签名', false));
    this.sheet('导入应用', '从「文件管理」里选择安装包', opts, (i: number) => {
      this.pickFile(false, i === 0);
    });
  }

  /** 替换法第 1 步：先选本地 .hwt，选完再挑要覆盖哪个表盘槽 */
  private async startReplace(): Promise<void> {
    if (!WatchLink.I.ready) {
      this.tipBox('请先连接设备', '替换表盘前需要先连接手表。', '去连接', () => {
        this.stack.pushPathByName('pair', '');
      });
      return;
    }
    if (WatchLink.I.faces.length === 0) {
      WatchLink.I.requestFaceList();
      this.tip = '表盘列表还没读到，已请求刷新；选完文件后再选目标表盘';
    }
    try {
      const got = await this.copyPicked(true, true);
      if (got.length === 0) {
        return;
      }
      this.replacePath = got[0];
      this.replaceName = got[1];
      this.chooseReplaceTarget();
    } catch (e) {
      this.tip = '选择文件失败：' + (e as Error).message;
    }
  }

  /** 替换目标行：✓ + 版本推导 + 来源说明 */
  private replaceOption(f: WatchItem): ChoiceOption {
    const next = WatchfaceReplace.nextVersion(f.version);
    const ver = f.version.length > 0 && next.length > 0 ? ('　' + f.version + ' → ' + next) : '';
    const tag = f.mine ? '第三方表盘（本工具传的），最稳' : '普通表盘（固件标了可删除），可替换';
    return new ChoiceOption('✓ ' + (f.title.length === 0 ? '未命名表盘' : f.title), ver + '\n' + tag, false);
  }

  /**
   * 替换法第 2 步：列出表盘槽。
   *
   * 只有「带可删除位、且不是预置/试用/视频/相册/万花筒」的普通表盘能选，
   * 其余照样列出来但置灰，并写明为什么不能选 —— 之前把所有表盘一律显示成
   * 「表盘」，才会把出厂预置槽当第三方可替换槽用，固件直接回 100014 / need=0。
   */
  private chooseReplaceTarget(): void {
    const faces = WatchLink.I.faces;
    if (faces.length === 0) {
      this.tipBox('无法替换',
        '表盘列表还是空的。\n请先点右上角「刷新」，等表盘列表显示出来，再点「安装 → 替换法」。', '知道了');
      return;
    }
    const usable: WatchItem[] = [];
    for (const f of faces) {
      if (WatchfaceReplace.isReplaceable(f)) {
        usable.push(f);
      }
    }
    if (usable.length === 0) {
      this.tipBox('无法替换',
        '这块手表上没有可作为替换目标的表盘（要带「可删除」位，且不是预置/试用/视频/相册/万花筒类型）。' +
          '\n\n本次读到 ' + faces.length + ' 个表盘，全部不可替换。' +
          '\n请先在手表上添加一个第三方表盘，再回来尝试替换。', '知道了');
      return;
    }
    const opts: ChoiceOption[] = [];
    const picked: WatchItem[] = [];
    // 本 App 传过的排最前：那一定是固件允许改写的第三方表盘，命中率最高
    const first: WatchItem[] = [];
    const rest: WatchItem[] = [];
    for (const f of usable) {
      if (f.mine) {
        first.push(f);
      } else {
        rest.push(f);
      }
    }
    for (const f of first) {
      opts.push(this.replaceOption(f));
      picked.push(f);
    }
    for (const f of rest) {
      opts.push(this.replaceOption(f));
      picked.push(f);
    }
    for (const f of faces) {
      if (WatchfaceReplace.isReplaceable(f)) {
        continue;
      }
      opts.push(new ChoiceOption('✕ ' + (f.title.length === 0 ? '未命名表盘' : f.title),
        WatchfaceReplace.describe(f), false, true));
      picked.push(f);
    }
    this.sheet('选择要被替换的表盘',
      '共 ' + faces.length + ' 个，其中 ' + usable.length + ' 个可替换。带「本工具传的」的最稳，' +
        '出厂预置表盘固件不给改写。', opts,
      (i: number) => {
        if (i >= 0 && i < picked.length) {
          this.confirmReplace(picked[i]);
        }
      });
  }

  /** 替换法第 3 步：确认后才真正开事务 */
  private confirmReplace(target: WatchItem): void {
    const next = WatchfaceReplace.nextVersion(target.version);
    let msg = '本地文件：' + this.replaceName +
      '\n目标表盘：' + (target.title.length === 0 ? '未命名表盘' : target.title) +
      '\n版本：' + target.version + ' → ' + next +
      '\n\n替换会覆盖这个表盘槽的原有内容。' +
      '\n传输完成后请在手表上确认画面。';
    if (next.length === 0) {
      msg = '本地文件：' + this.replaceName +
        '\n目标表盘：' + (target.title.length === 0 ? '未命名表盘' : target.title) +
        '\n\n这个表盘槽的版本号是「' + target.version + '」，没法推导新版本号，不能替换。';
      this.tipBox('无法替换', msg, '知道了');
      return;
    }
    this.tipBox('确认替换', msg, '开始替换', () => {
      this.runReplace(target);
    }, '取消');
  }

  private async runReplace(target: WatchItem): Promise<void> {
    if (this.replacePath.length === 0) {
      this.tipBox('替换失败', '表盘包已失效，请重新点「安装 → 替换法」。', '知道了');
      return;
    }
    this.cancelled = false;
    this.replacing = true;
    this.pct = 0;
    this.msg = '准备替换…';
    this.showProgress = true;
    const onP = (pct: number, m: string) => {
      this.pct = pct;
      this.msg = m;
    };
    const onDone = (ok: boolean, m: string) => {
      this.showProgress = false;
      this.replacing = false;
      this.tip = m;
      if (this.cancelled) {
        this.cancelled = false;
        return;
      }
      if (!ok) {
        this.tipBox('替换失败', m, '知道了');
      } else {
        setTimeout(() => this.refresh(), 1500);
      }
    };
    try {
      await Installer.installFaceReplace(target, this.replacePath, onP, onDone);
    } catch (e) {
      this.showProgress = false;
      this.replacing = false;
      this.tipBox('替换失败', (e as Error).message, '知道了');
    }
  }

  private cancelReplace(): void {
    this.cancelled = true;
    this.replacing = false;
    this.showProgress = false;
    WatchLink.I.cancelFaceReplace();
    this.tip = '已取消表盘替换';
  }

  /** 把用户选的包复制到沙箱，返回 [沙箱路径, 原始文件名]；取消选择返回空数组 */
  private async copyPicked(isFace: boolean, direct: boolean): Promise<string[]> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const p = new picker.DocumentViewPicker(ctx);
    const uris = await p.select({
      maxSelectNumber: 1,
      fileSuffixFilters: isFace ? ['.hwt'] : ['.hap', '.app']
    });
    if (uris.length === 0) {
      return [];
    }
    const uri = uris[0];
    let base = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
    const q = base.indexOf('?');
    if (q > 0) {
      base = base.substring(0, q);
    }
    const dst = ctx.cacheDir + '/local_' + Date.now() + (isFace ? '.hwt' : (direct ? '.hap' : '.app'));
    const srcFd = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    fs.copyFileSync(srcFd.fd, dst);
    fs.closeSync(srcFd);
    return [dst, base];
  }

  private async pickFile(isFace: boolean, direct: boolean): Promise<void> {
    if (!WatchLink.I.ready) {
      this.tipBox('请先连接设备', '安装前需要先连接手表。', '去连接', () => {
        this.stack.pushPathByName('pair', '');
      });
      return;
    }
    try {
      const got = await this.copyPicked(isFace, direct);
      if (got.length === 0) {
        return;
      }
      const dst = got[0];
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
      await Installer.installLocal(dst, isFace, direct, onP, onDone);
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

        ProgressOverlay({
          visible: this.showProgress,
          pct: this.pct,
          message: this.msg,
          cancellable: this.replacing,
          onCancel: () => this.cancelReplace()
        })
      }.width('100%').height('100%')
    }
    .hideTitleBar(true)
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}
