import { hilog } from '@kit.PerformanceAnalysisKit';

/**
 * 统一日志出口。全部走 hilog，tag=WL，方便：
 *   hdc shell hilog -x | grep WL
 * 内容一律用 %{public}s，避免被隐私模式吞掉。
 */
const DOMAIN: number = 0x0A0B;
const TAG: string = 'WL';

export class L {
  static i(msg: string): void {
    hilog.info(DOMAIN, TAG, '%{public}s', msg);
  }

  static w(msg: string): void {
    hilog.warn(DOMAIN, TAG, '%{public}s', msg);
  }

  static e(msg: string): void {
    hilog.error(DOMAIN, TAG, '%{public}s', msg);
  }

  /** 十六进制预览，max 为最多输出字节数，超出加 …(+n) */
  static hex(b: Uint8Array | undefined, max: number): string {
    if (b === undefined) {
      return 'null';
    }
    const n = Math.min(b.length, max);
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
}
