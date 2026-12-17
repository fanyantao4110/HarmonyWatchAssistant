import { hilog } from '@kit.PerformanceAnalysisKit';

/**
 * 统一日志出口：hilog + 进程内环形缓冲。
 *   hdc shell hilog -x | grep WL        —— 无界面时看
 *   「我的 → 运行日志」→ 导出            —— 有界面时看，含完整报文和递归 TLV 树
 * 内容一律用 %{public}s，避免被隐私模式吞掉。
 *
 * 为什么要自己留一份内存缓冲：hilog 单条有长度上限、环形缓冲区还会被别的进程刷掉，
 * 手表回包（尤其 HiChain 的 JSON、1/7 产品信息、应用列表）恰恰是最容易被截断的那几段，
 * 出问题时设备上根本复现不出来。这里按行存全量，导出时一条不丢。
 */
const DOMAIN: number = 0x0A0B;
const TAG: string = 'WL';
/** 环形缓冲上限：行数 / 字符数。超了丢最旧的，保留最近 KEEP_LINES 行 */
const MAX_LINES: number = 30000;
const MAX_CHARS: number = 3000000;
const KEEP_LINES: number = 20000;
/** hilog 单条内容上限，长内容必须拆条发，否则尾部被吞 */
const HI_CHUNK: number = 700;

export class L {
  private static buf: string[] = [];
  private static chars: number = 0;
  private static dropped: number = 0;
  /** 全量报文开关：开 = 完整 hex + TLV 树；关 = 只记前 96 字节摘要（旧行为） */
  static verbose: boolean = true;

  static i(msg: string): void {
    L.log('I', msg);
  }

  static w(msg: string): void {
    L.log('W', msg);
  }

  static e(msg: string): void {
    L.log('E', msg);
  }

  static d(msg: string): void {
    L.log('D', msg);
  }

  /** 报文专用（P=packet），内容可多行 */
  static pkt(msg: string): void {
    L.log('P', msg);
  }

  /** 时间线分段标记，导出后好定位「连接 / 鉴权 / 安装」各在哪一段 */
  static mark(msg: string): void {
    L.log('M', '========== ' + msg + ' ==========');
  }

  static log(level: string, msg: string): void {
    L.push(L.now() + ' ' + level + ' ' + msg);
    if (msg.length <= HI_CHUNK) {
      L.hi(level, msg);
      return;
    }
    const total = Math.ceil(msg.length / HI_CHUNK);
    for (let k = 0; k < total; k++) {
      const from = k * HI_CHUNK;
      L.hi(level, '[' + (k + 1) + '/' + total + '] ' + msg.substring(from, Math.min(msg.length, from + HI_CHUNK)));
    }
  }

  private static hi(level: string, s: string): void {
    if (level === 'E') {
      hilog.error(DOMAIN, TAG, '%{public}s', s);
    } else if (level === 'W') {
      hilog.warn(DOMAIN, TAG, '%{public}s', s);
    } else {
      hilog.info(DOMAIN, TAG, '%{public}s', s);
    }
  }

  private static push(line: string): void {
    L.buf.push(line);
    L.chars += line.length + 1;
    if (L.buf.length <= MAX_LINES && L.chars <= MAX_CHARS) {
      return;
    }
    let cut = L.buf.length - KEEP_LINES;
    if (cut < 1) {
      cut = 1;
    }
    for (let i = 0; i < cut; i++) {
      L.chars -= L.buf[i].length + 1;
    }
    L.buf = L.buf.slice(cut);
    L.dropped += cut;
    if (L.chars < 0) {
      L.chars = 0;
    }
  }

  /** HH:mm:ss.SSS，同一天内足够对齐 */
  static now(): string {
    const d = new Date();
    return L.pad(d.getHours(), 2) + ':' + L.pad(d.getMinutes(), 2) + ':' + L.pad(d.getSeconds(), 2) +
      '.' + L.pad(d.getMilliseconds(), 3);
  }

  /** 20261216-153001，导出文件名用 */
  static stamp(): string {
    const d = new Date();
    return '' + d.getFullYear() + L.pad(d.getMonth() + 1, 2) + L.pad(d.getDate(), 2) + '-' +
      L.pad(d.getHours(), 2) + L.pad(d.getMinutes(), 2) + L.pad(d.getSeconds(), 2);
  }

  private static pad(v: number, w: number): string {
    let s = '' + v;
    while (s.length < w) {
      s = '0' + s;
    }
    return s;
  }

  /** 十六进制预览，max 为最多输出字节数，超出加 …(+n)；max<=0 表示不截断 */
  static hex(b: Uint8Array | undefined, max: number): string {
    if (b === undefined) {
      return 'null';
    }
    const n = max <= 0 ? b.length : Math.min(b.length, max);
    let s = '';
    for (let i = 0; i < n; i++) {
      const v = b[i] & 0xff;
      s += (v < 16 ? '0' : '') + v.toString(16);
    }
    if (b.length > n) {
      s += '…(+' + (b.length - n) + 'B)';
    }
    return s;
  }

  /** 完整十六进制，一个字节都不截 */
  static hexAll(b: Uint8Array | undefined): string {
    return L.hex(b, 0);
  }

  /** 缓冲区里全部日志（不含环境信息，导出时由日志页补表头） */
  static dump(): string {
    return L.buf.join('\n');
  }

  /**
   * 最近若干行，界面渲染用；全量请用 dump()/导出。
   * 一条报文日志算「一行」但内部可能有几十 KB，所以这里按字符数兜底，
   * 否则 Text 组件会被单条大报文撑爆、翻页直接卡住。
   */
  static tail(n: number, maxChars: number): string {
    const start = L.buf.length > n ? L.buf.length - n : 0;
    let sum = 0;
    let from = L.buf.length;
    for (let i = L.buf.length - 1; i >= start; i--) {
      sum += L.buf[i].length + 1;
      // 至少留最近一条，否则整屏空白更看不懂
      if (sum > maxChars && from < L.buf.length) {
        break;
      }
      from = i;
    }
    if (from > 0) {
      return '…（前面还有 ' + from + ' 条，导出可看全部）\n' + L.buf.slice(from).join('\n');
    }
    return L.buf.join('\n');
  }

  static lines(): number {
    return L.buf.length;
  }

  /** 一行状态摘要：1234 行 · 56.7KB · 已滚出 0 */
  static stats(): string {
    return L.buf.length + ' 行 · ' + (L.chars / 1024).toFixed(1) + 'KB · 已滚出 ' + L.dropped + ' 行';
  }

  static droppedLines(): number {
    return L.dropped;
  }

  static clear(): void {
    L.buf = [];
    L.chars = 0;
    L.dropped = 0;
    L.mark('日志已清空');
  }
}
