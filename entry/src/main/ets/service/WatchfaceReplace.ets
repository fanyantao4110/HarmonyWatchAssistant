import { WatchItem } from '../common/Models';

/**
 * 表盘「替换法」安装的纯逻辑（移植自安卓版腕镜 WristMirror 的 WatchfaceReplace /
 * ReplacementState / FacePolicy / Wire，对齐到上游 1.2.3）。
 *
 * 鸿蒙 6.0.0.32 起，普通「新增表盘」会被固件按服务器授权/绑定/摘要校验拦掉，
 * 因此改为挑一个手表上已登记、允许改动的普通表盘槽，用同一资源 ID + 版本号 +1
 * 发 0x27/0x03(tag3=1) 申请「新版本替换」；只有设备回 need=1 才传文件。
 *
 * 上游 1.2.1 / 1.2.2 给列表判定加的三条，这里一并跟进：
 *   长编号（tag3 > 32 字节）只能启用，不能替换 / 删除；
 *   明确回空 version 的行没有替换基线（可删除，但要真读到版本才让替换）；
 *   同一资源 ID 出现多次时只锁这一行，不把整份列表判成只读。
 */

/** 0x27/0x02 tag5 的 type 位定义 */
const TYPE_CURRENT = 0x01;
const TYPE_PRESET = 0x02;
const TYPE_SUPPORT_DELETE = 0x04;
const TYPE_EDITABLE = 0x08;
const TYPE_VIDEO = 0x10;
const TYPE_PHOTO = 0x20;
const TYPE_TRIAL = 0x40;
const TYPE_KALEIDOSCOPE = 0x80;

const KNOWN_RAW_BITS = 0xff;
const INELIGIBLE_BITS = TYPE_PRESET | TYPE_VIDEO | TYPE_PHOTO | TYPE_TRIAL | TYPE_KALEIDOSCOPE;
/** 0x27/0x02 tag7 的业务枚举上限：1 视频 2 相册 3 万花筒 4 穿戴 5 贴纸（FacePolicy.EXPAND_*） */
const EXPAND_STICKER = 5;

/** 对应安卓 Wire.MAX_TEXT_BYTES / MAX_EXTENDED_LIST_ID_BYTES / Core.resource 的版本上限 */
const MAX_TEXT_BYTES = 32;
const MAX_EXTENDED_ID_BYTES = 128;
const MAX_VERSION_BYTES = 10;

const OPERATION_OK = 0;
const OPERATION_OK_ALT = 100000;

export enum ReplacePhase {
  WAIT_OPERATION = 0,
  TRANSFERRING = 1,
  WAIT_REPORT = 2,
  WAIT_POST = 3,
  WAIT_LIST = 4,
  LISTED = 5,
  NO_TRANSFER = 6,
  FAILED = 7,
  CANCELLED = 8,
  TIMED_OUT = 9
}

export enum ReplaceAction { NONE = 0, UPLOAD = 1, ACTIVATE = 2, QUERY = 3 }

/** 一次替换事务的状态机 */
export class FaceReplaceState {
  readonly id: string;
  readonly baseline: string;
  readonly version: string;

  phase: ReplacePhase = ReplacePhase.WAIT_OPERATION;
  reason: string = 'WAITING_DEVICE_OPERATION_RESPONSE';
  progress: number = -1;
  report: number = -1;
  listed: boolean = false;
  postObserved: boolean = false;
  uploadIssued: boolean = false;
  reportReceived: boolean = false;
  postIssued: boolean = false;
  nativeResult: number = -1;

  constructor(id: string, baseline: string, version: string) {
    this.id = id;
    this.baseline = baseline;
    this.version = version;
  }

  terminal(): boolean {
    return this.phase === ReplacePhase.LISTED || this.phase === ReplacePhase.NO_TRANSFER ||
      this.phase === ReplacePhase.FAILED || this.phase === ReplacePhase.CANCELLED ||
      this.phase === ReplacePhase.TIMED_OUT;
  }

  succeeded(): boolean {
    return this.phase === ReplacePhase.LISTED;
  }

  /**
   * 收到 0x27/0x03 回包。
   *
   * 实测本表固件对 tag3=1 的回包只有 tag1(id)/tag2(version)/tag4(need)，**不带 tag127**。
   * 安卓那版把「缺 127」当结构性错误直接判失败，于是换到这台表上永远
   * OPERATION_FIELDS_MISSING —— 逻辑与固件实际行为不一致。
   * 这里改成：缺 127 视为成功（0），只要 need 在就继续走；真被拒时固件会带 127。
   */
  onOperationResponse(error: number | undefined, need: number | undefined): ReplaceAction {
    const err0: number = error === undefined ? OPERATION_OK : error;
    if (err0 !== OPERATION_OK && err0 !== OPERATION_OK_ALT) {
      this.fail('DEVICE_OPERATION_ERROR(' + err0 + ')');
      return ReplaceAction.NONE;
    }
    if (this.terminal()) {
      return ReplaceAction.NONE;
    }
    if (this.phase === ReplacePhase.WAIT_OPERATION) {
      if (need === undefined) {
        this.fail('OPERATION_FIELDS_MISSING');
        return ReplaceAction.NONE;
      }
      if (need === 0) {
        this.phase = ReplacePhase.NO_TRANSFER;
        this.reason = 'DEVICE_SAID_NEED_ZERO_NO_RETRY';
        return ReplaceAction.NONE;
      }
      if (need !== 1) {
        this.fail('OPERATION_NEED_INVALID(' + need + ')');
        return ReplaceAction.NONE;
      }
      this.uploadIssued = true;
      this.phase = ReplacePhase.TRANSFERRING;
      this.reason = 'DEVICE_REQUESTED_FILE';
      return ReplaceAction.UPLOAD;
    }
    if (this.postIssued) {
      if (need === undefined) {
        this.fail('POST_OPERATION_FIELDS_MISSING');
        return ReplaceAction.NONE;
      }
      if (need !== 0) {
        this.fail('POST_OPERATION_ASKED_MORE_FILE(' + need + ')');
        return ReplaceAction.NONE;
      }
      if (!this.postObserved) {
        this.postObserved = true;
      }
      this.phase = ReplacePhase.WAIT_LIST;
      this.reason = 'POST_OPERATION_CONFIRMED_WAIT_LIST';
      return ReplaceAction.QUERY;
    }
    return ReplaceAction.NONE;
  }

  /** 收到 0x27/0x05 表盘应用上报；type: 2=需要后置激活，3=失败 */
  onReport(type: number, error: number | undefined): ReplaceAction {
    if (error !== undefined && error !== OPERATION_OK && error !== OPERATION_OK_ALT) {
      this.fail('WATCH_REPORT_ERROR(' + error + ')');
      return ReplaceAction.NONE;
    }
    this.report = type;
    if (type === 3) {
      this.fail('WATCH_REPORT_FAILURE');
      return ReplaceAction.NONE;
    }
    if (this.terminal()) {
      return ReplaceAction.NONE;
    }
    if (type === 2 && this.uploadIssued) {
      this.reportReceived = true;
      if (!this.postIssued) {
        this.postIssued = true;
        this.phase = ReplacePhase.WAIT_POST;
        this.reason = 'REPORT_TWO_SEND_POST_OPERATION';
        return ReplaceAction.ACTIVATE;
      }
    }
    return ReplaceAction.NONE;
  }

  /** 0x28 文件传输结果：1=成功 */
  onNativeResult(raw: number): void {
    this.nativeResult = raw;
    if (raw === 0) {
      this.fail('NATIVE_FILE_RESULT_ZERO');
      return;
    }
    if (this.terminal()) {
      return;
    }
    if (raw === 1 && this.phase === ReplacePhase.TRANSFERRING) {
      this.phase = ReplacePhase.WAIT_REPORT;
      this.reason = 'TRANSFER_DONE_WAIT_REPORT';
    }
  }

  onNativeProgress(raw: number): void {
    if (raw >= 0 && raw <= 100) {
      this.progress = raw;
    }
  }

  /** 新列表到达：核对同一 ID 的新版本是否真的出现 */
  onList(faces: WatchItem[], fresh: boolean): void {
    this.listed = false;
    // 安卓 ReplacementState.list()：按归一化 ID 比较，且该 ID 必须**恰好出现一次**，
    // 否则这份列表不能证明替换生效（重复槽位无从判断改的是哪一块）。
    const key = WatchfaceReplace.resourceKey(this.id);
    let count = 0;
    for (const f of faces) {
      if (WatchfaceReplace.resourceKey(WatchfaceReplace.idOf(f)) !== key) {
        continue;
      }
      count++;
      if (f.version === this.version) {
        this.listed = true;
      }
    }
    if (count !== 1) {
      this.listed = false;
    }
    if (this.terminal()) {
      return;
    }
    if (this.uploadIssued && this.reportReceived && this.postIssued && this.postObserved &&
      this.listed && fresh && this.nativeResult === 1) {
      this.phase = ReplacePhase.LISTED;
      this.reason = 'REPLACEMENT_LISTED_CHECK_ON_WATCH';
    }
  }

  fail(why: string): void {
    this.reason = why;
    this.phase = ReplacePhase.FAILED;
  }

  cancel(): void {
    if (!this.terminal()) {
      this.phase = ReplacePhase.CANCELLED;
      this.reason = 'USER_CANCELLED';
    }
  }

  timeout(): void {
    if (!this.terminal()) {
      this.phase = ReplacePhase.TIMED_OUT;
      this.reason = 'TIMEOUT_NOT_INSTALL_VERDICT';
    }
  }

  summary(): string {
    return 'phase=' + this.phase + ' reason=' + this.reason + ' id=' + this.id +
      ' baseline=' + this.baseline + ' version=' + this.version + ' listed=' + this.listed;
  }
}

export class WatchfaceReplace {
  /**
   * 0x27/0x02 tag5 位 → 中文标签，与安卓 parseInstalledWatchfaces 的 statusLabel 一致：
   * bit0 当前表盘、bit1 预置、bit3 可编辑、bit4 视频、bit5 照片、bit6 试用、bit7 万花筒。
   */
  static flagsLabel(item: WatchItem): string {
    if (item.type !== 2 || item.rawType < 0) {
      return '';
    }
    const t = item.rawType;
    const out: string[] = [];
    if ((t & TYPE_CURRENT) !== 0) {
      out.push('当前表盘');
    }
    if ((t & TYPE_PRESET) !== 0) {
      out.push('预置');
    }
    if ((t & TYPE_SUPPORT_DELETE) !== 0) {
      out.push('可删除');
    }
    if ((t & TYPE_EDITABLE) !== 0) {
      out.push('可编辑');
    }
    if ((t & TYPE_VIDEO) !== 0) {
      out.push('视频');
    }
    if ((t & TYPE_PHOTO) !== 0) {
      out.push('照片');
    }
    if ((t & TYPE_TRIAL) !== 0) {
      out.push('试用');
    }
    if ((t & TYPE_KALEIDOSCOPE) !== 0) {
      out.push('万花筒');
    }
    return out.join(' · ');
  }

  /**
   * 列表角标用的短名。必须把「预置」和「普通（第三方）」分开：
   * 预置槽固件一律回 100014 / need=0，混在一起显示会让人误以为能替换。
   *
   * ★ 实测这块表（鸿蒙 6.0.0.32+）的出厂预置表盘**不带** PRESET(0x02) 位，
   * 只带 SUPPORT_DELETE(0x04)——它能删除，但改写成新版本会被固件拒绝。
   * 所以预置只能靠两条辅助证据认：本 App 传过的（一定是第三方）、
   * 以及真的被固件拒过的（记进 rejected）。
   */
  static kind(item: WatchItem): string {
    if (item.type !== 2) {
      return '';
    }
    if (item.extId) {
      return '长编号表盘';
    }
    if (item.rejected) {
      return '预置表盘';
    }
    const t = item.rawType;
    const expand = item.expandType;
    if (t < 0) {
      return '类型未读到';
    }
    if (expand > 0 || (t & (TYPE_VIDEO | TYPE_PHOTO)) !== 0) {
      return (t & TYPE_VIDEO) !== 0 ? '视频表盘' : '相册表盘';
    }
    if ((t & TYPE_KALEIDOSCOPE) !== 0) {
      return '万花筒';
    }
    if ((t & TYPE_PRESET) !== 0) {
      return '预置表盘';
    }
    if ((t & TYPE_TRIAL) !== 0) {
      return '试用表盘';
    }
    if (item.mine) {
      return '第三方表盘';
    }
    if ((t & TYPE_CURRENT) !== 0) {
      return '当前表盘';
    }
    return '普通表盘';
  }

  /** 严格模式：对齐原版 FacePolicy.eligible（1.2.2 起 = 普通可写类型 + validResource） */
  static isReplaceable(item: WatchItem): boolean {
    if (item.type !== 2) {
      return false;
    }
    // 1.2.1 / 1.2.2 新增的三类：长编号只允许启用、空版本没有替换基线、重复 ID 定不了目标
    if (item.extId || item.emptyVer || item.ambiguous) {
      return false;
    }
    // 本表固件不标预置位，被拒过的槽一律按「受保护」处理
    if (item.rejected) {
      return false;
    }
    const t = item.rawType;
    if (t < 0) {
      return false;
    }
    if ((t & ~KNOWN_RAW_BITS) !== 0) {
      return false;
    }
    if ((t & TYPE_SUPPORT_DELETE) === 0) {
      return false;
    }
    if ((t & INELIGIBLE_BITS) !== 0) {
      return false;
    }
    const expand = item.expandType;
    if (!(expand === -1 || expand === 0)) {
      return false;
    }
    return WatchfaceReplace.validResource(WatchfaceReplace.idOf(item), item.version);
  }

  /** 对应安卓 Core.resource()：资源 ID 1~11 位数字，版本 1~4 段十进制、总长不超过 10 */
  static validResource(id: string, version: string): boolean {
    if (!/^[0-9]{1,11}$/.test(id)) {
      return false;
    }
    return version.length > 0 && version.length <= MAX_VERSION_BYTES &&
      /^[0-9]+(\.[0-9]+){1,3}$/.test(version);
  }

  /**
   * 列表行的资源 ID：优先用解析时原样存下的 tag3（长编号里可能含下划线，
   * 从 identifier 反推会被第一个下划线截断）。
   */
  static idOf(item: WatchItem): string {
    return item.resId.length > 0 ? item.resId : WatchfaceReplace.resourceIdOf(item.identifier);
  }

  /** 对应安卓 Wire.resourceIdKey()：纯数字 ID 去前导零后再比较，仅用于冲突判定，不改写要发送的 ID */
  static resourceKey(id: string): string {
    if (!/^[0-9]{1,32}$/.test(id)) {
      return id;
    }
    const s = id.replace(/^0+(?!$)/, '');
    return s.length === 0 ? '0' : s;
  }

  /**
   * 对应安卓 Wire.extendedListId()：只在「编号超 32 字节、≤128 字节、纯 ASCII 且含字母、
   * type 恰为 0x09、expand 缺省或 0、带合法版本」时认定长编号行。宁可当普通行读不到，
   * 也不猜测编号含义。
   */
  static extendedId(idLen: number, id: string, rawType: number, expand: number, version: string): boolean {
    if (idLen <= MAX_TEXT_BYTES || idLen > MAX_EXTENDED_ID_BYTES) {
      return false;
    }
    if (version.length === 0 || rawType !== (TYPE_CURRENT | TYPE_EDITABLE)) {
      return false;
    }
    if (!(expand === -1 || expand === 0)) {
      return false;
    }
    return /^[A-Za-z0-9._:/+=@-]+$/.test(id) && /[A-Za-z]/.test(id);
  }

  static describe(item: WatchItem | undefined): string {
    if (item === undefined) {
      return '无效';
    }
    if (item.extId) {
      return '长编号表盘（编号超过常规资源 ID 长度），只能启用，不能替换或删除';
    }
    if (item.ambiguous) {
      return '手表列表里这个资源 ID 出现了多次，无法确定操作目标，请刷新后重试';
    }
    if (item.emptyVer || item.version.length === 0) {
      return '手表未提供原版本，暂不能替换。刷新后若读到实际版本，可再操作';
    }
    if (!WatchfaceReplace.validResource(WatchfaceReplace.idOf(item), item.version)) {
      return '资源 ID 或版本号不符合固件要求（ID 1~11 位数字，版本为 1~4 段十进制）';
    }
    if (item.rejected) {
      return '固件拒绝改写这块表盘槽（实测 100014 / need=0），是出厂预置表盘，不可选';
    }
    const t = item.rawType;
    if (t < 0) {
      return '类型未读到';
    }
    const expand = item.expandType;
    if (expand > 0) {
      return '扩展类型表盘（视频/相册/贴纸等），不能替换';
    }
    if ((t & TYPE_KALEIDOSCOPE) !== 0) {
      return '万花筒表盘，不能替换';
    }
    if ((t & TYPE_VIDEO) !== 0 || (t & TYPE_PHOTO) !== 0) {
      return '视频/相册表盘，不能替换';
    }
    if ((t & TYPE_PRESET) !== 0) {
      return '预置表盘，固件会直接拒绝改写（实测 100014 / need=0）';
    }
    if ((t & TYPE_TRIAL) !== 0) {
      return '试用表盘，固件会拒绝改写';
    }
    if ((t & TYPE_SUPPORT_DELETE) === 0) {
      return '固件未标「可删除」，不允许改写';
    }
    if (item.mine) {
      return '第三方表盘（本工具传上去的），可替换';
    }
    return '普通表盘，可替换';
  }

  /** 只把 baseline 的最后一个十进制字段加一，保留前导零，不进位（对应安卓 VersionPolicy.incrementTail） */
  static nextVersion(baseline: string): string {
    if (baseline.length === 0) {
      return '';
    }
    const dot = baseline.lastIndexOf('.');
    const prefix = baseline.substring(0, dot + 1);
    const tail = baseline.substring(dot + 1);
    if (tail.length === 0) {
      return '';
    }
    const digits: string[] = tail.split('');
    for (let i = digits.length - 1; i >= 0; i--) {
      const c = digits[i];
      if (c < '0' || c > '9') {
        return '';
      }
      if (c < '9') {
        digits[i] = String.fromCharCode(c.charCodeAt(0) + 1);
        return WatchfaceReplace.fitVersion(prefix + digits.join(''));
      }
      digits[i] = '0';
    }
    return WatchfaceReplace.fitVersion(prefix + '1' + digits.join(''));
  }

  /** 对应安卓 VERSION_INCREMENT_OVERFLOW：加一后超过 10 字符就不算可用版本 */
  private static fitVersion(v: string): string {
    return v.length > MAX_VERSION_BYTES ? '' : v;
  }

  /** 替换用的传输文件名：资源ID_新版本 */
  static replacementFileName(resourceId: string, newVersion: string): string {
    if (resourceId.length === 0 || newVersion.length === 0) {
      return '';
    }
    return resourceId + '_' + newVersion;
  }

  /** 从 identifier（可能形如 name_version）取纯资源 ID */
  static resourceIdOf(identifier: string): string {
    const i = identifier.indexOf('_');
    return i <= 0 ? identifier : identifier.substring(0, i);
  }

  /** 对应安卓 TlvView.Face.diagnosticId()：日志里不输出长编号原文 */
  static diagnosticId(item: WatchItem): string {
    const id = WatchfaceReplace.idOf(item);
    return item.extId ? ('<extended-id:' + id.length + '>') : id;
  }

  /** 手表服务忙：安卓会重试一次、再重连一次（isRecoverableWatchBusyResult） */
  static busyCode(code: number): boolean {
    return code === 100004 || code === 10004 || code === 140004;
  }

  /** 1.2.0 新增：安卓 DeviceRefusal.limited —— 100004/140004 在文件登记阶段是「数量已达上限」 */
  static limitedCode(code: number): boolean {
    return code === 100004 || code === 140004;
  }

  /** 该表盘已存在（预置/已传过）：安卓不报错，而是直接激活已存在的那一个 */
  static existsCode(code: number): boolean {
    return code === 100008 || code === 140008;
  }

  /** 固件错误码 → 人话，对应安卓 uploadErrorMessage + OperationFailureText + 本工程实测 */
  static errorText(code: number): string {
    if (WatchfaceReplace.existsCode(code)) {
      return '该表盘在手表上已存在（' + code + '），改为直接启用它';
    }
    if (WatchfaceReplace.limitedCode(code)) {
      return '手表表盘/文件数量已达上限（' + code + '）：先在手表上删掉一个不用的表盘，' +
        '或清理手表里的音乐，再刷新列表重试';
    }
    if (WatchfaceReplace.busyCode(code)) {
      return '手表表盘服务正忙（' + code + '），请稍等后刷新重试，或先删掉一个旧表盘';
    }
    if (code === 140009) {
      return '手表存储空间不足（140009）';
    }
    if (code === 100014 || code === 140014) {
      return '固件拒绝操作这个表盘槽（' + code + '）：预置/受保护表盘不允许改写';
    }
    if (code === 100002 || code === 140002) {
      return '手表拒绝该请求（' + code + '）';
    }
    return '手表返回错误码 ' + code;
  }

  /**
   * 对应安卓 FacePolicy.canActivate：「启用已安装资源」和「覆盖 / 删除」是两套资格。
   * 已知 0xff 位 + 有效资源（或明确回空的版本）+ expand 在 0..5 即可启用；
   * 预置、试用、视频、相册这类特殊表盘同样能走原 ID/原版本的 op1。
   * 长编号只认「type 恰为 当前+可编辑、expand 缺省 0」这一种标记。
   */
  static canActivate(item: WatchItem): boolean {
    if (item.type !== 2) {
      return false;
    }
    const t = item.rawType;
    const expand = item.expandType;
    if (item.extId) {
      return t >= 0 && (t & ~TYPE_CURRENT) === TYPE_EDITABLE && (expand === -1 || expand === 0);
    }
    if (t < 0) {
      return false;
    }
    if ((t & ~KNOWN_RAW_BITS) !== 0) {
      return false;
    }
    if (!(WatchfaceReplace.validResource(WatchfaceReplace.idOf(item), item.version) ||
      WatchfaceReplace.observedEmptyVersion(item))) {
      return false;
    }
    const e = expand === -1 ? 0 : expand;
    return e >= 0 && e <= EXPAND_STICKER;
  }

  /**
   * 对应安卓 FacePolicy.canDelete：普通可写类型 + （有效资源 或 明确回空的版本）。
   * 长编号和重复 ID 都不给删——前者不是常规资源 ID，后者定不了目标。
   */
  static canDelete(item: WatchItem): boolean {
    if (item.type !== 2 || item.extId || item.ambiguous) {
      return false;
    }
    if (!WatchfaceReplace.ordinaryWritableType(item)) {
      return false;
    }
    return WatchfaceReplace.validResource(WatchfaceReplace.idOf(item), item.version) ||
      WatchfaceReplace.observedEmptyVersion(item);
  }

  /** 对应安卓 FacePolicy.observedEmptyVersion：列表明确回了 0 长度的 version */
  static observedEmptyVersion(item: WatchItem): boolean {
    return item.emptyVer && !item.extId && item.version.length === 0 &&
      /^[0-9]{1,11}$/.test(WatchfaceReplace.idOf(item));
  }

  /** 对应安卓 FacePolicy.ordinaryWritableType：无未知高位、带可删除位、不含特殊位、expand 为 0 */
  private static ordinaryWritableType(item: WatchItem): boolean {
    const t = item.rawType;
    if (t < 0) {
      return false;
    }
    if ((t & ~KNOWN_RAW_BITS) !== 0 || (t & TYPE_SUPPORT_DELETE) === 0) {
      return false;
    }
    if ((t & INELIGIBLE_BITS) !== 0) {
      return false;
    }
    const expand = item.expandType;
    return expand === -1 || expand === 0;
  }

  /** 腕镜 overwriteReason 的 special 集合（本地 kind() 的取名口径 + 上游原文名一并兼容） */
  private static specialKind(item: WatchItem): boolean {
    const k = WatchfaceReplace.kind(item);
    return k === '视频表盘' || k === '相册表盘' || k === '万花筒' || k === '万花筒表盘' ||
      k === '穿戴表盘' || k === '趣味贴纸' || k === '长编号表盘';
  }

  /**
   * 逐卡按钮的禁用原因，对应安卓 FaceCardPolicy.reason + overwriteReason。
   * action 取 'replace' / 'enable' / 'delete'；返回空串表示这块表盘本身符合条件
   * （连接、忙、列表未就绪这类全局条件由页面另算）。
   */
  static reason(item: WatchItem, action: string): string {
    const label = action === 'replace' ? '替换' : (action === 'delete' ? '删除' : '启用');
    if (item.type !== 2) {
      return '这不是表盘';
    }
    if (action === 'enable') {
      if (!WatchfaceReplace.canActivate(item)) {
        return '该表盘的类型或资源信息不支持启用，请刷新后重试';
      }
      if (item.current) {
        return '该表盘正在使用，无需重复启用';
      }
      return '';
    }
    if (item.ambiguous) {
      return '手表列表里这个资源 ID 出现了多次，无法确定操作目标，请刷新后重试';
    }
    if (action === 'replace' && item.version.length === 0) {
      return '手表未提供原版本，暂不能替换。刷新后若读到实际版本，可再操作';
    }
    if (action === 'replace' ? !WatchfaceReplace.isReplaceable(item) : !WatchfaceReplace.canDelete(item)) {
      if (WatchfaceReplace.specialKind(item)) {
        return WatchfaceReplace.canActivate(item)
          ? (WatchfaceReplace.kind(item) + '仅支持启用，不支持' + label)
          : (WatchfaceReplace.kind(item) + '不支持' + label + '；启用还需有效的已安装资源信息');
      }
      return '该类型表盘不支持' + label + '，仅可对符合条件的普通表盘执行此操作';
    }
    if (action === 'replace' && WatchfaceReplace.nextVersion(item.version).length === 0) {
      return '这个表盘槽的版本号是「' + item.version + '」，加一后超过固件允许的 10 个字符，不能替换';
    }
    return '';
  }

  /** 对应安卓 DirectInstallTargetPolicy.VERSION：直装新表盘固定用 1.0.0 */
  static readonly DIRECT_VERSION: string = '1.0.0';
  /** 对应安卓 Core.MAX_MEMBER：单个载荷超过 128 MB 一律不传 */
  static readonly MAX_MEMBER: number = 128 * 1024 * 1024;
  /** 运动健康 17.0.8.320 会把首位 6~9 的 ID 归一化并标成会员免费表盘，所以本地 ID 固定在首位 2 */
  private static readonly MIN_SAFE_ID: number = 200000000;
  private static readonly MAX_SAFE_ID: number = 299999999;

  /** 对应安卓 DirectInstallTargetPolicy.toSafeId：区间内原样保留，低于区间折入区间，超出返回空 */
  static toSafeId(value: number): string {
    const min = WatchfaceReplace.MIN_SAFE_ID;
    const max = WatchfaceReplace.MAX_SAFE_ID;
    if (value >= min && value <= max) {
      return String(value);
    }
    if (value >= 1 && value < min) {
      return String(min + (value - 1) % (max - min + 1));
    }
    return '';
  }

  /** 对应安卓 DirectInstallTargetPolicy.sameNumericId：去前导零后比数值 */
  static sameNumericId(a: string, b: string): boolean {
    const ka = WatchfaceReplace.resourceKey(a);
    const kb = WatchfaceReplace.resourceKey(b);
    return ka.length > 0 && ka === kb;
  }

  /**
   * 对应安卓 DirectInstallTargetPolicy.allocate：随机取一个首位 2 的九位 ID，
   * 避开手表上已占用的资源 ID（最多试 32 次，取不到返回空串让调用方报错）。
   */
  static allocateDirectId(occupied: string[]): string {
    for (let i = 0; i < 32; i++) {
      // 取样区间与接受区间一致（安卓 random.nextInt(MAX_SAFE_ID) + 1 → 1..299999999）
      const raw = Math.floor(Math.random() * WatchfaceReplace.MAX_SAFE_ID) + 1;
      const id = WatchfaceReplace.toSafeId(raw);
      if (id.length === 0) {
        continue;
      }
      let hit = false;
      for (const o of occupied) {
        if (WatchfaceReplace.sameNumericId(o, id)) {
          hit = true;
          break;
        }
      }
      if (!hit) {
        return id;
      }
    }
    return '';
  }

  /** 直装新表盘的固件载荷名：分配的 ID + 固定版本 1.0.0 */
  static directFileName(occupied: string[]): string {
    const id = WatchfaceReplace.allocateDirectId(occupied);
    return id.length === 0 ? '' : (id + '_' + WatchfaceReplace.DIRECT_VERSION);
  }
}
