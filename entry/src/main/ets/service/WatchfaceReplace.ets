import { WatchItem } from '../common/Models';

/**
 * 表盘「替换法」安装的纯逻辑（移植自安卓版 WatchfaceReplace.java）。
 *
 * 鸿蒙 6.0.0.32 起，普通「新增表盘」会被固件按服务器授权/绑定/摘要校验拦掉，
 * 因此改为挑一个手表上已登记、允许改动的普通表盘槽，用同一资源 ID + 版本号 +1
 * 发 0x27/0x03(tag3=1) 申请「新版本替换」；只有设备回 need=1 才传文件。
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
    for (const f of faces) {
      if (WatchfaceReplace.resourceIdOf(f.identifier) === this.id && f.version === this.version) {
        this.listed = true;
        break;
      }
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

  /** 严格模式：对齐原版 FacePolicy.eligible */
  static isReplaceable(item: WatchItem): boolean {
    if (item.type !== 2) {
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
    return expand === -1 || expand === 0;
  }

  static describe(item: WatchItem | undefined): string {
    if (item === undefined) {
      return '无效';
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

  /** 只把 baseline 的最后一个十进制字段加一，保留前导零，不进位 */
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
        return prefix + digits.join('');
      }
      digits[i] = '0';
    }
    return prefix + '1' + digits.join('');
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

  /** 手表服务忙：安卓会重试一次、再重连一次（isRecoverableWatchBusyResult） */
  static busyCode(code: number): boolean {
    return code === 100004 || code === 10004 || code === 140004;
  }

  /** 该表盘已存在（预置/已传过）：安卓不报错，而是直接激活已存在的那一个 */
  static existsCode(code: number): boolean {
    return code === 100008 || code === 140008;
  }

  /** 固件错误码 → 人话，对应安卓 uploadErrorMessage + 本工程实测 */
  static errorText(code: number): string {
    if (WatchfaceReplace.busyCode(code)) {
      return '手表表盘服务正忙（' + code + '），请稍等后刷新重试，或先删掉一个旧表盘';
    }
    if (WatchfaceReplace.existsCode(code)) {
      return '该表盘在手表上已存在（' + code + '），改为直接启用它';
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
}
