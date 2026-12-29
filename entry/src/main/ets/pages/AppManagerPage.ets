import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { WatchItem } from '../common/Models';
import { HdsNavDestination, HdsNavigationMenuContentOptions } from '@kit.UIDesignKit';
import { Theme, MenuText } from '../common/Theme';
import { WatchLink } from '../service/WatchLink';
import { Installer } from '../service/Installer';
import { WatchfaceReplace } from '../service/WatchfaceReplace';
import { PayloadKinds } from '../service/PayloadKinds';
import { HapInspector, FacePack } from '../service/HapInspector';
import { U } from '../common/Util';
import { ChoiceDialog, ChoiceOption, ProgressOverlay, TipDialog } from '../view/Dialogs';

/** 腕镜操作状态卡的 kind，取值与上游 OperationInfo.kind 一致 */
const OP_NONE = '';
const OP_SOURCE = 'source';
const OP_DIRECT = 'direct_install';
const OP_REPLACE = 'replacement';
const OP_DELETE = 'deletion';
const OP_ACTIVATE = 'activation';

/** 删除前置核验等新列表的等待上限（毫秒） */
const PREPARE_TIMEOUT = 6000;

/**
 * 下面几个 UI 片段的参数包。
 * ArkUI 的 @Builder 只有在「单个参数 + 对象字面量」时才是按引用传递，状态变量变了才会刷新；
 * 多个按值参数会把首次构建时的文案和禁用态冻在界面上——
 * 表现就是表盘列表已经刷回来了按钮还写「正在刷新」、安装按钮一直是灰的但点击照样有效。
 */
class PillSpec {
  text: string = '';
  enabled: boolean = true;
  tone: string = 'normal';
  span: number = 0;
  onTap: () => void = () => {};
}

class CapSpec {
  icon: string = '';
  text: string = '';
  enabled: boolean = true;
  onTap: () => void = () => {};
}

class RowSpec {
  label: string = '';
  value: string = '';
}

class HeadSpec {
  title: string = '';
}

/**
 * 应用 / 表盘管理页。
 *
 * type===1（应用）保持原样：标题栏菜单 + 点行卸载。
 * type===2（表盘）整页照搬腕镜 1.2.3 的「表盘」tab：
 * 顶部「HWT 文件 + 安装方式」操作卡 → 操作状态卡 → 表盘卡片列表（逐卡 替换 / 启用 / 删除）。
 */
@Component
export struct AppManagerPage {
  @Consume('navStack') stack: NavPathStack;
  private sc: Scroller = new Scroller();
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  addr: string = '';
  type: number = 1;
  @State items: WatchItem[] = [];
  @State faces: WatchItem[] = [];
  @State tip: string = '正在读取手表应用列表…';
  @State showProgress: boolean = false;
  @State pct: number = 0;
  @State msg: string = '';
  @State tick: number = 0;
  /** 替换法进行中的标记：进度浮层这时候才显示「取消」 */
  @State replacing: boolean = false;
  /** 已选的本地 .hwt 解包结果，对应腕镜的 state.source */
  @State srcPack: FacePack | undefined = undefined;
  @State srcPath: string = '';
  /** 「HWT 文件」详情是否展开 */
  @State srcOpen: boolean = false;
  /** 展开的表盘卡片 key 列表（key = 资源ID_版本） */
  @State expKeys: string[] = [];
  @State listBusy: boolean = false;
  @State listReady: boolean = false;
  @State opKind: string = OP_NONE;
  @State opDetail: string = '';
  @State opPct: number = 0;
  @State opActive: boolean = false;
  @State opFailed: boolean = false;
  private dlg: CustomDialogController | undefined = undefined;
  @State copying: boolean = false;
  private cancelled: boolean = false;
  /** 删除前的重新核验：等新一份表盘列表回来再弹确认 */
  private pendingDelete: WatchItem | undefined = undefined;
  private deleteTimer: number = -1;
  private prevLists: () => void = () => {};
  private prevInstall: (p: number, m: string) => void = () => {};
  private prevDone: (ok: boolean, m: string) => void = () => {};
  private prevState: (s: string) => void = () => {};

  aboutToAppear(): void {
    Installer.init(getContext(this));
    const link = WatchLink.I;
    this.prevLists = link.onLists;
    this.prevInstall = link.onInstall;
    this.prevDone = link.onInstallDone;
    this.prevState = link.onState;
    link.onLists = () => {
      this.prevLists();
      this.items = link.apps.slice();
      this.faces = link.faces.slice();
      this.tick++;
      if (this.type === 2) {
        this.listBusy = false;
        this.listReady = true;
        this.tip = '共 ' + this.faces.length + ' 个表盘';
        this.checkPendingDelete();
      } else {
        this.tip = '共 ' + this.items.length + ' 个应用';
      }
    };
    link.onInstall = (p: number, m: string) => {
      this.prevInstall(p, m);
      this.pct = p;
      this.msg = m;
      this.tip = m;
      if (this.opActive) {
        this.opPct = p;
        this.opDetail = m;
      }
    };
    link.onInstallDone = (ok: boolean, m: string) => {
      this.prevDone(ok, m);
    };
    // 删除、启用这类短事务的结论只从 onState 回传，镜像到操作状态卡
    link.onState = (s: string) => {
      this.prevState(s);
      if (this.opActive && this.type === 2) {
        this.opDetail = s;
      }
    };
    this.faces = link.faces.slice();
    this.items = link.apps.slice();
    if (this.type === 2) {
      this.listReady = link.faceCount >= 0;
      this.faces = link.faces.slice();
    }
    this.refresh();
  }

  aboutToDisappear(): void {
    const link = WatchLink.I;
    link.onLists = this.prevLists;
    link.onInstall = this.prevInstall;
    link.onInstallDone = this.prevDone;
    link.onState = this.prevState;
    if (this.deleteTimer >= 0) {
      clearTimeout(this.deleteTimer);
      this.deleteTimer = -1;
    }
    this.pendingDelete = undefined;
  }

  private refresh(): void {
    if (this.type === 2) {
      this.tip = '正在读取手表表盘列表…';
      this.listBusy = true;
      WatchLink.I.requestFaceList();
      this.faces = WatchLink.I.faces.slice();
      this.toast('正在刷新表盘列表，请稍候');
      setTimeout(() => {
        if (this.listBusy) {
          this.listBusy = false;
          this.faces = WatchLink.I.faces.slice();
          this.tip = '共 ' + this.faces.length + ' 个表盘';
        }
      }, 2500);
      return;
    }
    this.tip = '正在读取手表应用列表…';
    WatchLink.I.requestAppList();
    this.items = WatchLink.I.apps.slice();
    setTimeout(() => {
      this.items = WatchLink.I.apps.slice();
      this.tip = '共 ' + this.items.length + ' 个应用';
    }, 1200);
  }

  /** 轻提示，对应腕镜满屏的 Toast；拿不到 UIContext 时退回页面顶部提示行 */
  private toast(s: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: s, duration: 2600 });
    } catch (e) {
      this.tip = s;
    }
  }

  // ---------------- 表盘页：状态与可用性 ----------------

  /** 模态/忙状态闸门，对应腕镜 FaceCardPolicy.modalReason 的本地等价 */
  private busyBlock(): string {
    if (this.copying || this.replacing || this.opActive) {
      return '操作进行中，请保持连接并等待。';
    }
    if (!WatchLink.I.connected && !WatchLink.I.connecting) {
      return '';
    }
    if (WatchLink.I.connecting) {
      return '正在连接手表，请稍候';
    }
    return '';
  }

  /** 需要「已连接 + 列表可用」的操作闸门，对应 commonReason */
  private faceBlock(): string {
    const link = WatchLink.I;
    const b = this.busyBlock();
    if (b.length > 0) {
      return b;
    }
    if (!link.ready) {
      return '请先前往设备页连接手表';
    }
    if (this.listBusy) {
      return '正在刷新表盘列表，请稍候';
    }
    if (!this.listReady) {
      return '请刷新表盘列表';
    }
    return '';
  }

  /** 这块表盘的某个逐卡操作现在能不能点，返回空串表示可以 */
  private capBlock(it: WatchItem, action: string): string {
    const b = this.faceBlock();
    if (b.length > 0) {
      return b;
    }
    const r = WatchfaceReplace.reason(it, action);
    if (r.length > 0) {
      return r;
    }
    if (action === 'replace') {
      if (this.srcPack === undefined) {
        return '请先选择 HWT 文件';
      }
      if (this.srcPack.binPath.length === 0) {
        return this.srcPack.kinds.indexOf(PayloadKinds.CONTAINER) >= 0
          ? 'XML 格式仅支持 WATCH 系列全能模式直装，不支持替换'
          : '该 HWT 未找到可传输的表盘内容';
      }
    }
    return '';
  }

  private opTitle(): string {
    if (this.opKind === OP_SOURCE) {
      return '准备 HWT 文件';
    }
    if (this.opKind === OP_REPLACE) {
      return '替换表盘';
    }
    if (this.opKind === OP_DIRECT) {
      return '安装表盘';
    }
    if (this.opKind === OP_DELETE) {
      return '删除表盘';
    }
    if (this.opKind === OP_ACTIVATE) {
      return '启用表盘';
    }
    return '操作状态';
  }

  /** 操作卡只在真的有过操作时出现，避免常驻一行废话 */
  private opVisible(): boolean {
    return this.opActive || this.opFailed || this.opDetail.length > 0;
  }

  private opStart(kind: string, detail: string, pct: number): void {
    this.opKind = kind;
    this.opActive = true;
    this.opFailed = false;
    this.opPct = pct;
    this.opDetail = detail;
  }

  private opEnd(ok: boolean, detail: string): void {
    this.opActive = false;
    this.opFailed = !ok;
    this.opDetail = detail;
  }

  private keyOf(it: WatchItem): string {
    return WatchfaceReplace.idOf(it) + '#' + it.version + '#' + it.identifier;
  }

  private isExp(it: WatchItem): boolean {
    return this.expKeys.indexOf(this.keyOf(it)) >= 0;
  }

  private toggleExp(it: WatchItem): void {
    const k = this.keyOf(it);
    const out: string[] = [];
    let hit = false;
    for (const e of this.expKeys) {
      if (e === k) {
        hit = true;
        continue;
      }
      out.push(e);
    }
    if (!hit) {
      out.push(k);
    }
    this.expKeys = out;
  }

  private faceHeading(): string {
    if (this.faces.length === 0) {
      return '表盘列表';
    }
    return this.listReady ? ('全部表盘（' + this.faces.length + '）') : ('已读取的表盘（' + this.faces.length + '）');
  }

  private emptyTitle(): string {
    if (this.listBusy) {
      return '正在读取表盘';
    }
    if (this.listReady) {
      return WatchLink.I.faceCount === 0 ? '手表返回了空列表' : '没有读到信息完整的表盘';
    }
    return '尚未读取到表盘';
  }

  private emptyMessage(): string {
    const link = WatchLink.I;
    if (link.ready && this.listBusy) {
      return '正在等待手表返回表盘列表。';
    }
    if (link.ready && this.listReady) {
      return '可选择 HWT 文件，尝试直接安装表盘。';
    }
    if (link.ready) {
      return '点「刷新列表」，等待手表返回表盘列表。';
    }
    return '请先前往设备页连接手表。';
  }

  /** 直装载荷选择是否可用（对应腕镜 PayloadSelectionPolicy.canSelect） */
  private canPickKind(): boolean {
    const p = this.srcPack;
    return p !== undefined && p.kinds.length > 1 && !this.opActive && !this.replacing && !this.listBusy;
  }

  private pickKind(kind: string): void {
    const p = this.srcPack;
    if (p === undefined) {
      return;
    }
    if (!this.canPickKind()) {
      this.toast(this.busyBlock().length > 0 ? this.busyBlock() : '正在刷新表盘列表，请稍候');
      return;
    }
    if (p.kind === kind) {
      return;
    }
    HapInspector.chooseKind(p, kind);
    this.srcPack = p;
    this.toast('直装载荷已改为 ' + PayloadKinds.label(kind));
  }

  // ---------------- 表盘页：动作 ----------------

  /** 选 .hwt 并解包，对应腕镜的 pickHwt + HwtSource.load */
  private async chooseHwt(): Promise<void> {
    const b = this.busyBlock();
    if (b.length > 0) {
      this.toast(b);
      return;
    }
    const old = this.srcPack;
    try {
      const got = await this.copyPicked(true, true);
      if (got.length === 0) {
        return;
      }
      this.opStart(OP_SOURCE, '正在解析表盘包…', 0);
      const ctx = getContext(this) as common.UIAbilityContext;
      const pack = await HapInspector.extractFace(ctx, got[0], got[1]);
      if (pack === undefined || pack.kinds.length === 0) {
        if (pack !== undefined) {
          HapInspector.dropFaceCache(pack);
        }
        this.unlink(got[0]);
        this.opEnd(false, '该 HWT 未找到可传输的表盘内容');
        this.toast('该 HWT 未找到可传输的表盘内容');
        return;
      }
      this.srcPack = pack;
      this.srcPath = got[0];
      this.srcOpen = true;
      this.opEnd(true, '已选择 ' + pack.fileName + '（' + PayloadKinds.displayFormat(pack.kinds) + '）');
      if (old !== undefined) {
        HapInspector.dropFaceCache(old);
      }
      if (pack.binPath.length === 0) {
        this.toast('这个包只有 XML 格式载荷，仅支持全能模式直装');
      }
    } catch (e) {
      this.opEnd(false, '选择文件失败：' + (e as Error).message);
      this.toast('选择文件失败：' + (e as Error).message);
    }
  }

  private unlink(p: string): void {
    if (p.length === 0) {
      return;
    }
    try {
      fs.unlinkSync(p);
    } catch (e) {
      // 缓存文件删不掉就算了，交给系统清理
    }
  }

  /** 清除导入缓存，对应腕镜 clearCache */
  private clearCache(): void {
    const b = this.busyBlock();
    if (b.length > 0) {
      this.toast('请先结束当前表盘操作');
      return;
    }
    const p = this.srcPack;
    if (p === undefined) {
      this.toast('当前没有已导入的表盘包');
      return;
    }
    HapInspector.dropFaceCache(p);
    this.unlink(this.srcPath);
    this.srcPack = undefined;
    this.srcPath = '';
    this.srcOpen = false;
    this.opKind = OP_NONE;
    this.opDetail = '导入缓存已清除';
    this.opFailed = false;
    this.toast('导入缓存已清除');
  }

  /** 直接安装（新增表盘槽）的可用性，对应 pageReason(DIRECT_INSTALL) */
  private directBlock(): string {
    const b = this.faceBlock();
    if (b.length > 0) {
      return b;
    }
    const p = this.srcPack;
    if (p === undefined) {
      return '请先选择 HWT 文件';
    }
    if (p.payloadPath.length === 0 || p.payloadBytes <= 0) {
      return '该 HWT 未找到可传输的表盘内容';
    }
    if (p.payloadBytes > WatchfaceReplace.MAX_MEMBER) {
      return '表盘内容超过直接安装的大小上限';
    }
    return '';
  }

  private directInstall(): void {
    const b = this.directBlock();
    const p = this.srcPack;
    if (b.length > 0 || p === undefined) {
      this.toast(b);
      return;
    }
    const msg = p.fileName +
      '\n格式：' + PayloadKinds.displayFormat(p.kinds) +
      '\n将传输：' + PayloadKinds.detail(p.kind) +
      '\n传输大小：' + p.payloadBytes + ' B' +
      '\n\n请先确认目标手表是 WATCH 系列全能模式，或其他系列/模式且固件版本在 6.0.0.32 之前。' +
      '\n传输完成后请在手表上确认画面。';
    this.tipBox('直接安装表盘？', msg, '安装', () => {
      this.runDirect(p);
    }, '取消');
  }

  private async runDirect(p: FacePack): Promise<void> {
    this.replacing = false;
    this.pct = 0;
    this.msg = '推送表盘文件…';
    this.showProgress = true;
    this.opStart(OP_DIRECT, '准备推送…', 0);
    const onP = (pct: number, m: string) => {
      this.pct = pct;
      this.msg = m;
    };
    const onDone = (ok: boolean, m: string) => {
      this.showProgress = false;
      this.tip = m;
      this.opEnd(ok, m);
      if (ok) {
        this.refresh();
      } else {
        this.toast(m);
      }
    };
    try {
      await Installer.installFace(p, onP, onDone);
    } catch (e) {
      this.showProgress = false;
      this.opEnd(false, (e as Error).message);
      this.tipBox('安装失败', (e as Error).message, '知道了');
    }
  }

  /**
   * 「替换安装」只做引导：滚到第一张表盘卡片并提示怎么点，
   * 目标选择和确认仍然走各卡片自己的「替换」按钮（与腕镜一致）。
   */
  private guideReplace(): void {
    const b = this.faceBlock();
    if (b.length > 0) {
      this.toast(b);
      return;
    }
    if (this.srcPack === undefined) {
      this.toast('请先选择 HWT 文件');
      return;
    }
    let usable = 0;
    for (const f of this.faces) {
      if (WatchfaceReplace.reason(f, 'replace').length === 0) {
        usable++;
      }
    }
    if (usable === 0) {
      this.toast('当前没有可替换的表盘');
      this.tipBox('无法替换',
        '这块手表上没有可作为替换目标的表盘（要带「可删除」位，且不是预置/试用/视频/相册/万花筒，' +
          '也不是长编号或版本重复的槽）。' +
          '\n\n本次读到 ' + this.faces.length + ' 个表盘，全部不可替换。' +
          '\n请先在手表上添加一个第三方表盘，再回来尝试替换。', '知道了');
      return;
    }
    const first = 1 + (this.opVisible() ? 1 : 0) + 1;
    try {
      this.sc.scrollToIndex(first, true);
    } catch (e) {
      // 滚动失败不影响引导文案
    }
    this.opKind = OP_REPLACE;
    this.opActive = false;
    this.opFailed = false;
    this.opDetail = '共 ' + usable + ' 个表盘可替换。展开目标表盘的信息，再点击「替换」即可替换安装。';
    this.toast('展开目标表盘的信息，再点击「替换」即可替换安装');
  }

  /** 替换确认文案，对应 requestReplacement 里的 prompt */
  private confirmReplace(target: WatchItem): void {
    const p = this.srcPack;
    if (p === undefined) {
      this.toast('请先选择 HWT 文件');
      return;
    }
    const next = WatchfaceReplace.nextVersion(target.version);
    if (next.length === 0) {
      this.toast('这个表盘槽的版本号「' + target.version + '」加一后超出固件允许的长度，不能替换');
      return;
    }
    const title = target.title.length === 0 ? '未命名表盘' : target.title;
    const warn = target.current ? '\n该表盘正在使用，替换时手表可能切换显示。' : '';
    const msg = title +
      '\nID：' + WatchfaceReplace.diagnosticId(target) +
      '\n文件：' + p.fileName +
      '\n' + target.version + ' → ' + next +
      '\n替换固定使用：经典/BIN 载荷 ' + p.payloadBytes + ' B' + warn +
      '\n\n将覆盖该 ID 的现有内容，不使用当前全能模式直装选择。' +
      '\n传输完成后请在手表上确认画面。';
    this.tipBox('替换该表盘？', msg, '替换', () => {
      this.runReplace(target);
    }, '取消');
  }

  private async runReplace(target: WatchItem): Promise<void> {
    const p = this.srcPack;
    if (p === undefined || p.binPath.length === 0) {
      this.tipBox('替换失败', '表盘包已失效，请重新点「选择 HWT」。', '知道了');
      return;
    }
    this.cancelled = false;
    this.replacing = true;
    this.pct = 0;
    this.msg = '准备替换…';
    this.showProgress = true;
    this.opStart(OP_REPLACE, '准备替换…', 0);
    const onP = (pct: number, m: string) => {
      this.pct = pct;
      this.msg = m;
    };
    const onDone = (ok: boolean, m: string) => {
      this.showProgress = false;
      this.replacing = false;
      this.tip = m;
      this.opEnd(ok, m);
      if (this.cancelled) {
        this.cancelled = false;
        return;
      }
      if (!ok) {
        this.tipBox('替换失败', m, '知道了');
      } else {
        this.refresh();
      }
    };
    try {
      await Installer.installFaceReplace(target, p, onP, onDone);
    } catch (e) {
      this.showProgress = false;
      this.replacing = false;
      this.opEnd(false, (e as Error).message);
      this.tipBox('替换失败', (e as Error).message, '知道了');
    }
  }

  private cancelReplace(): void {
    this.cancelled = true;
    this.replacing = false;
    this.showProgress = false;
    WatchLink.I.cancelFaceReplace();
    this.tip = '已取消表盘替换';
    this.opEnd(true, '已取消表盘替换');
  }

  /** 逐卡按钮入口：先过闸门，再按动作分派 */
  private cardAction(it: WatchItem, action: string): void {
    const b = this.capBlock(it, action);
    if (b.length > 0) {
      this.toast(b);
      return;
    }
    if (action === 'replace') {
      this.confirmReplace(it);
      return;
    }
    if (action === 'enable') {
      this.runActivate(it);
      return;
    }
    this.prepareDelete(it);
  }

  private runActivate(it: WatchItem): void {
    const title = it.title.length === 0 ? '未命名表盘' : it.title;
    this.opStart(OP_ACTIVATE, '正在启用：' + title + '…', 0);
    WatchLink.I.activateItem(it);
    this.tip = '已发送激活请求，正在刷新…';
    setTimeout(() => {
      if (this.opActive && this.opKind === OP_ACTIVATE) {
        this.opEnd(true, this.opDetail.length > 0 ? this.opDetail : '已发送启用请求');
      }
      this.refresh();
    }, 3500);
  }

  /**
   * 删除前先重新读一份表盘列表再弹确认，对应腕镜的 prepareDeletion：
   * 列表回来后发现该行变了或没了，就拒绝这次删除。
   */
  private prepareDelete(it: WatchItem): void {
    this.pendingDelete = it;
    this.listBusy = true;
    WatchLink.I.requestFaceList();
    this.toast('正在核对表盘当前状态…');
    if (this.deleteTimer >= 0) {
      clearTimeout(this.deleteTimer);
    }
    this.deleteTimer = setTimeout(() => {
      this.deleteTimer = -1;
      if (this.pendingDelete !== undefined) {
        this.pendingDelete = undefined;
        this.listBusy = false;
        this.toast('未能重新读取表盘列表，请刷新后重试');
      }
    }, PREPARE_TIMEOUT);
    this.checkPendingDelete();
  }

  /** 新列表回来后核对目标行是否还是原来那块表盘 */
  private checkPendingDelete(): void {
    const want = this.pendingDelete;
    if (want === undefined || !this.listReady) {
      return;
    }
    let hit: WatchItem | undefined = undefined;
    for (const f of this.faces) {
      if (WatchfaceReplace.idOf(f) === WatchfaceReplace.idOf(want) && f.version === want.version) {
        if (hit !== undefined) {
          // 同 ID 又出现多次，定不了目标
          this.abortDelete('手表列表里这个资源 ID 出现了多次，无法确定操作目标');
          return;
        }
        hit = f;
      }
    }
    if (this.deleteTimer >= 0) {
      clearTimeout(this.deleteTimer);
      this.deleteTimer = -1;
    }
    this.pendingDelete = undefined;
    if (hit === undefined) {
      this.abortDelete('该表盘已不在列表里，请刷新后重试');
      return;
    }
    if (!WatchfaceReplace.canDelete(hit)) {
      this.abortDelete(WatchfaceReplace.reason(hit, 'delete'));
      return;
    }
    this.confirmDelete(hit);
  }

  private abortDelete(why: string): void {
    if (this.deleteTimer >= 0) {
      clearTimeout(this.deleteTimer);
      this.deleteTimer = -1;
    }
    this.pendingDelete = undefined;
    this.toast(why.length > 0 ? why : '删除未开始');
  }

  /** 删除确认文案，对应 confirmDeletion 里的 prompt */
  private confirmDelete(item: WatchItem): void {
    const title = item.title.length === 0 ? '未命名表盘' : item.title;
    const warn = item.current ? '\n该表盘正在使用，删除后手表可能切换到其他表盘。' : '';
    const ver = item.version.length > 0 ? item.version : '手表回报为空';
    this.tipBox('删除该表盘？',
      title + '\nID：' + WatchfaceReplace.diagnosticId(item) + '\n原版本：' + ver + warn +
        '\n\n将从手表移除该表盘，删除后无法直接恢复。',
      '删除', () => {
        this.opStart(OP_DELETE, '正在删除：' + title + '…', 0);
        WatchLink.I.deleteItem(item);
        this.tip = '已发送删除请求，正在刷新…';
        setTimeout(() => {
          if (this.opActive && this.opKind === OP_DELETE) {
            this.opEnd(true, this.opDetail.length > 0 ? this.opDetail : '已发送删除请求');
          }
          this.refresh();
        }, 3500);
      }, '取消');
  }

  /** 疑难解答：腕镜 TroubleshootingContent 里与表盘相关的几条 */
  private showHelp(): void {
    this.tipBox('表盘安装说明',
      '「直接安装」会新增一个表盘，不覆盖已有表盘；「替换安装」会覆盖原表盘，' +
        '建议先挑一个不再使用的普通表盘。\n' +
        'BIN 格式：WATCH 省电模式、GT、FIT 等可替换普通表盘，固件早于 6.0.0.32 时也能直装。\n' +
        'XML 格式：仅 WATCH 系列全能模式直装，不支持替换。\n' +
        '点了「替换安装」不会直接开始：它会带你到表盘列表，展开要覆盖的表盘再点「替换」。\n' +
        '「替换」是灰的：先确认 HWT 含 BIN 载荷，再点「刷新列表」；预置、相册、视频和没有版本信息的表盘不能替换。\n' +
        '提示数量已达上限：先在手表上删掉一个不用的表盘，或清理手表里的音乐。\n' +
        '进度卡在 100%「核对操作结果」后超时、原表盘被删：这是正常现象，说明设备并没有接纳这次替换。',
      '知道了');
  }

  // ---------------- 应用页（保持原样） ----------------

  private uninstall(item: WatchItem): void {
    if (item.type === 2) {
      return;
    }
    this.confirmDeleteApp(item);
  }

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

  private confirmDeleteApp(item: WatchItem): void {
    this.tipBox('确认删除',
      item.title + (item.version.length > 0 ? '（v' + item.version + '）' : '') + '\n删除后需要重新安装才能恢复。',
      '删除', () => {
        WatchLink.I.deleteItem(item);
        this.tip = '已发送删除请求，正在刷新…';
        setTimeout(() => this.refresh(), 2500);
      });
  }

  private chooseInstall(): void {
    if (this.copying) {
      return;
    }
    const opts: ChoiceOption[] = [];
    opts.push(new ChoiceOption('直接安装', '仅支持已签名的 .hap', false));
    opts.push(new ChoiceOption('签名后再安装', '从 .app 里取出安装包并在线签名', false));
    this.sheet('导入应用', '从「文件管理」里选择安装包', opts, (i: number) => {
      this.pickFile(false, i === 0);
    });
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
    this.copying = true;
    try {
      const srcFd: fs.File = await fs.open(uri, fs.OpenMode.READ_ONLY);
      try {
        await fs.copyFile(srcFd.fd, dst);
      } finally {
        await fs.close(srcFd);
      }
    } finally {
      this.copying = false;
    }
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

  /** 应用页的标题栏菜单；表盘页的按钮都在页面里，只留一个「说明」 */
  private navMenus(): HdsNavigationMenuContentOptions | undefined {
    if (this.type === 2) {
      return Theme.hdsTextMenu([new MenuText('说明', () => this.showHelp())]);
    }
    return Theme.hdsTextMenu([
      new MenuText('安装', () => this.chooseInstall()),
      new MenuText('刷新', () => this.refresh())
    ]);
  }

  // ---------------- 表盘页 UI 片段 ----------------

  /**
   * 页面主按钮：44 高胶囊，禁用时半透明但照样能点开原因。
   * span>0 时按权重和兄弟按钮平分一行（Row 里 layoutWeight 优先于 width），0 表示独占整行。
   */
  @Builder
  pill(p: PillSpec) {
    Text(p.text)
      .fontSize(15).fontWeight(FontWeight.Bold)
      .fontColor(!p.enabled ? Theme.tx2() : (p.tone === 'primary' ? '#FFFFFF' : Theme.tx()))
      .width('100%').layoutWeight(p.span).height(44)
      .textAlign(TextAlign.Center).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .borderRadius(14)
      .backgroundColor(!p.enabled ? Theme.seg() : (p.tone === 'primary' ? Theme.blue() : Theme.seg()))
      .opacity(p.enabled ? 1 : 0.45)
      .onClick(() => p.onTap())
  }

  /** 逐卡三枚等宽胶囊，对应腕镜 FaceCardActions 的 weight(1f) */
  @Builder
  capsule(p: CapSpec) {
    Row() {
      Text(p.icon).fontSize(14).fontColor(Theme.tx()).opacity(p.enabled ? 1 : 0.38)
      Text(p.text).fontSize(14).fontWeight(FontWeight.Medium).fontColor(Theme.tx())
        .margin({ left: 5 }).opacity(p.enabled ? 1 : 0.38)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .justifyContent(FlexAlign.Center)
    .width('100%').layoutWeight(1).height(36).borderRadius(18).backgroundColor(Theme.seg())
    .opacity(p.enabled ? 1 : 0.38)
    .onClick(() => p.onTap())
  }

  @Builder
  valueRow(p: RowSpec) {
    Row() {
      Text(p.label).fontSize(12).fontColor(Theme.tx2()).width(56)
      Text(p.value).fontSize(13).fontWeight(FontWeight.Medium).fontColor(Theme.tx())
        .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.width('100%').margin({ top: 6 })
  }

  @Builder
  sectionHeading(p: HeadSpec) {
    Text(p.title).fontSize(17).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
      .width('100%').margin({ left: 8, top: 6 })
  }

  @Builder
  srcCard() {
    Column() {
      Row() {
        Column() {
          Text(this.srcPack === undefined ? 'HWT 文件：未选择' : 'HWT 文件：')
            .fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.tx())
          if (this.srcPack !== undefined) {
            Text(this.srcPack.fileName).fontSize(16).fontColor(Theme.tx())
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 4 })
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (this.srcPack !== undefined) {
          Text(this.srcOpen ? '⌃' : '⌄').fontSize(18).fontColor(Theme.tx2())
            .width(34).height(34).textAlign(TextAlign.Center)
            .onClick(() => {
              this.srcOpen = !this.srcOpen;
            })
        }
      }.width('100%')

      if (this.srcPack !== undefined && this.srcOpen) {
        Column() {
          Row({ space: 12 }) {
            if (this.srcPack.previewPath.length > 0) {
              Image('file://' + this.srcPack.previewPath).width(110).height(110)
                .borderRadius(12).backgroundColor(Theme.seg()).objectFit(ImageFit.Contain)
            } else {
              Column() {
                Text('HWT 未提供可用预览图').fontSize(12).fontColor(Theme.tx2())
              }
              .width(110).height(110).justifyContent(FlexAlign.Center)
              .backgroundColor(Theme.seg()).borderRadius(12)
            }
            Column() {
              this.valueRow({ label: '名称',
                value: this.srcPack.title.length > 0 ? this.srcPack.title : '本地 HWT' })
              this.valueRow({ label: '格式', value: PayloadKinds.displayFormat(this.srcPack.kinds) })
              this.valueRow({ label: '大小', value: U.humanSize(this.srcPack.sourceBytes) })
              this.valueRow({ label: '版本',
                value: this.srcPack.version.length > 0 ? this.srcPack.version : '未提供' })
              this.valueRow({ label: '屏幕',
                value: this.srcPack.screen.length > 0 ? this.srcPack.screen : '未提供' })
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%')

          if (this.srcPack.kinds.length > 1) {
            Row({ space: 8 }) {
              ForEach(this.srcPack.kinds, (k: string) => {
                Text(PayloadKinds.label(k))
                  .fontSize(13).fontWeight(FontWeight.Medium)
                  .fontColor(this.srcPack !== undefined && this.srcPack.kind === k ? Theme.blue() : Theme.tx2())
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(14)
                  .backgroundColor(this.srcPack !== undefined && this.srcPack.kind === k ? Theme.seg() : Color.Transparent)
                  .onClick(() => this.pickKind(k))
              }, (k: string) => k)
            }.width('100%').margin({ top: 10 })
          }
          Text(PayloadKinds.formatNote(this.srcPack.kinds))
            .fontSize(12).fontColor(Theme.tx2()).lineHeight(18).width('100%').margin({ top: 10 })
        }.width('100%')
      }

      Row({ space: 12 }) {
        this.pill({ text: '选择 HWT', enabled: this.busyBlock().length === 0, tone: 'primary', span: 1,
          onTap: () => this.chooseHwt() })
        this.pill({ text: this.listBusy ? '正在刷新' : '刷新列表',
          enabled: WatchLink.I.ready && !this.listBusy && !this.replacing, tone: 'normal', span: 1,
          onTap: () => this.refresh() })
      }.width('100%').margin({ top: 16 })

      this.pill({ text: '清除导入缓存',
        enabled: this.srcPack !== undefined && !this.opActive && !this.replacing, tone: 'normal', span: 0,
        onTap: () => this.clearCache() })

      Text('安装方式').fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.tx())
        .width('100%').margin({ top: 18, bottom: 10 })
      Row({ space: 12 }) {
        this.pill({ text: '直接安装', enabled: this.directBlock().length === 0, tone: 'primary', span: 1,
          onTap: () => this.directInstall() })
        this.pill({ text: '替换安装',
          enabled: this.faceBlock().length === 0 && this.srcPack !== undefined &&
            this.srcPack.binPath.length > 0 && this.faces.length > 0, tone: 'primary', span: 1,
          onTap: () => this.guideReplace() })
      }.width('100%')
    }
    .width('100%').padding(16).backgroundColor(Theme.card()).borderRadius(16)
  }

  @Builder
  opCard() {
    Column() {
      Row() {
        Text(this.opTitle()).fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.tx()).layoutWeight(1)
        if (this.opActive) {
          Text(this.opPct + '%').fontSize(12).fontColor(Theme.tx2())
            .padding({ left: 10, right: 10, top: 4, bottom: 4 }).borderRadius(12)
            .backgroundColor(Theme.seg())
        }
      }.width('100%')
      if (this.opDetail.length > 0) {
        Text(this.opDetail).fontSize(14).lineHeight(21)
          .fontColor(this.opFailed ? Theme.orange() : Theme.tx2())
          .width('100%').margin({ top: 8 })
      }
      if (this.opActive) {
        Text('操作进行中，请保持连接并等待。').fontSize(12).fontColor(Theme.tx2())
          .width('100%').margin({ top: 6 })
        Progress({ value: this.opPct, total: 100, type: ProgressType.Linear })
          .width('100%').margin({ top: 10 }).color(Theme.blue())
      }
    }
    .width('100%').padding(16).backgroundColor(Theme.card()).borderRadius(16)
  }

  @Builder
  emptyCard() {
    Column() {
      Image($r('app.media.ic_watch')).width(56).height(56).opacity(0.5)
      Text(this.emptyTitle()).fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.tx()).margin({ top: 10 })
      Text(this.emptyMessage()).fontSize(13).fontColor(Theme.tx2()).lineHeight(19)
        .textAlign(TextAlign.Center).margin({ top: 6 })
    }
    .width('100%').padding({ top: 22, bottom: 22, left: 16, right: 16 })
    .backgroundColor(Theme.card()).borderRadius(16)
  }

  @Builder
  faceCard(it: WatchItem) {
    Column() {
      Row() {
        Text(it.title.length === 0 ? ('表盘 ' + WatchfaceReplace.diagnosticId(it)) : it.title)
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.tx())
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (it.current) {
          Text('正在使用').fontSize(12).fontColor(Theme.tx2()).margin({ right: 8 })
        }
        Text(this.isExp(it) ? '⌃' : '⌄').fontSize(18).fontColor(Theme.tx2())
          .width(34).height(34).textAlign(TextAlign.Center)
      }
      .width('100%')
      .onClick(() => this.toggleExp(it))

      if (this.isExp(it)) {
        Column() {
          this.valueRow({ label: '版本', value: it.version.length > 0 ? it.version : '手表未提供' })
          this.valueRow({ label: 'ID', value: WatchfaceReplace.diagnosticId(it) })
          this.valueRow({ label: '类型',
            value: it.kind.length > 0 ? it.kind : (it.mine ? '第三方表盘' : '类型未确认') })
          if (it.mine || it.rejected) {
            Text(it.rejected ? '固件拒绝改写这块表盘槽（本工具装过或实测被拒）' : '本工具传上去的第三方表盘，替换最稳')
              .fontSize(12).fontColor(Theme.tx2()).lineHeight(18).width('100%').margin({ top: 8 })
          }
          Divider().color(Theme.line()).margin({ top: 10, bottom: 4 })
          Row({ space: 8 }) {
            this.capsule({ icon: '⟳', text: '替换', enabled: this.capBlock(it, 'replace').length === 0,
              onTap: () => this.cardAction(it, 'replace') })
            this.capsule({ icon: '✓', text: '启用', enabled: this.capBlock(it, 'enable').length === 0,
              onTap: () => this.cardAction(it, 'enable') })
            this.capsule({ icon: '✕', text: '删除', enabled: this.capBlock(it, 'delete').length === 0,
              onTap: () => this.cardAction(it, 'delete') })
          }.width('100%')

          if (it.rejected) {
            Text('这块不是预置表盘')
              .fontSize(13).fontColor(Theme.blue()).width('100%').textAlign(TextAlign.Center)
              .height(40).margin({ top: 6 })
              .onClick(() => {
                WatchLink.I.unmarkFaceRejected(it);
                this.toast('已解除预置标记，这块表盘重新可以选为替换目标');
                this.faces = WatchLink.I.faces.slice();
                this.tick++;
              })
          }
        }.width('100%').padding({ top: 6 })
      }
    }
    .width('100%').padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .backgroundColor(Theme.card()).borderRadius(16)
  }

  @Builder
  faceView() {
    List({ space: 12, scroller: this.sc }) {
      ListItem() {
        this.srcCard()
      }

      if (this.opVisible()) {
        ListItem() {
          this.opCard()
        }
      }

      ListItem() {
        this.sectionHeading({ title: this.faceHeading() })
      }

      if (this.faces.length === 0) {
        ListItem() {
          this.emptyCard()
        }
      } else {
        ForEach(this.faces, (it: WatchItem, i: number) => {
          ListItem() {
            this.faceCard(it)
          }
        }, (it: WatchItem, i: number) => this.keyOf(it) + ':' + i + ':' + this.tick)
      }
      ListItem() {
        Column().height(24)
      }
    }
    .width('100%').height('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
  }

  @Builder
  appView() {
    Column() {
      Text(this.tip).fontSize(13).fontColor(Theme.tx2()).width('100%')
      Text('点击条目可卸载，右上角菜单可刷新或安装。')
        .fontSize(12).fontColor(Theme.tx2()).width('100%').margin({ top: 4 })

      List({ space: 8, scroller: this.sc }) {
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
  }

  build() {
    HdsNavDestination() {
      Stack() {
        Column() {
          if (this.type === 2) {
            this.faceView()
          } else {
            this.appView()
          }
        }
        .width('100%').height('100%').padding({ left: 20, right: 20, top: 20 + Theme.BAR_H(), bottom: 20 })
        .backgroundColor(this.dark ? '#000000' : '#F2F2F7')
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
    // 标题栏交给 HdsNavDestination（Theme.hdsBar）：沉浸式渐变模糊 + 沉浸光感材质 + 中大号标题；
    // 背板铺到屏幕最上沿靠页面本体的 ignoreLayoutSafeArea 扩到状态栏区域；标题栏内容带的状态栏避让在 Theme.hdsBar 里（avoidLayoutSafeArea: true）。
    .titleBar(Theme.hdsBar(this.type === 2 ? '表盘管理' : '应用管理', this.navMenus()))
    .bindToScrollable([this.sc])
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onBackPressed(() => {
      this.stack.pop();
      return true;
    })
  }
}
