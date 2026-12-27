/**
 * 表盘载荷类型口径，移植自腕镜 1.2.x 的 protocol/PayloadKinds.kt。
 *
 * 只描述「本地 .hwt 里能取出什么」，不代表手表端会接纳该内容。
 * 与上游的两处差异：
 *   1) 没有 STRIPPED（container_no_bin）派生载荷——本工程用 zlib.decompressFile 整体解包，
 *      没有 ZIP 写入能力，做不出「移除根 watchface.bin 再重新封装」，可用类型只有 bin / container；
 *   2) 上游默认选 preferred（容器优先），本工程默认选 BIN：主力机型是 GT / FIT 与 WATCH 省电模式，
 *      替换法也只认 BIN，全能模式 XML 直装需要用户在详情里手动切换。
 */
export class PayloadKinds {
  /** 内层 watchface.bin：经典 BIN 格式，直装（省电模式 / GT / FIT）和替换法都用它 */
  static readonly BIN: string = 'bin';
  /** 内层 com.huawei.watchface 原字节：XML 格式，WATCH 系列全能模式直装 */
  static readonly CONTAINER: string = 'container';

  /** 对应安卓 PayloadKinds.displayFormat：三分类汇总名 */
  static displayFormat(kinds: string[]): string {
    const bin = kinds.indexOf(PayloadKinds.BIN) >= 0;
    const xml = kinds.indexOf(PayloadKinds.CONTAINER) >= 0;
    if (bin && xml) {
      return '兼容格式';
    }
    if (bin) {
      return 'BIN 格式';
    }
    if (xml) {
      return 'XML 格式';
    }
    return '未识别可用的表盘格式';
  }

  /** 对应安卓 PayloadKinds.label */
  static label(kind: string): string {
    if (kind === PayloadKinds.BIN) {
      return 'BIN 格式';
    }
    return kind === PayloadKinds.CONTAINER ? 'XML 格式' : '无可传输内容';
  }

  /** 对应安卓 PayloadKinds.detail：确认弹窗里写清这次到底传什么 */
  static detail(kind: string): string {
    if (kind === PayloadKinds.BIN) {
      return '内层 watchface.bin（BIN 格式，仅用于覆盖既有表盘）';
    }
    if (kind === PayloadKinds.CONTAINER) {
      return '内层 com.huawei.watchface 原字节（XML 格式，含 watchface.bin）';
    }
    return '无';
  }

  /** 对应安卓 PayloadKinds.formatNote(kinds)：格式与适用场景的固定措辞 */
  static formatNote(kinds: string[]): string {
    const bin = kinds.indexOf(PayloadKinds.BIN) >= 0;
    const xml = kinds.indexOf(PayloadKinds.CONTAINER) >= 0;
    if (bin && xml) {
      return '兼容格式支持 WATCH 系列全能模式直装（不支持替换），' +
        '也支持 WATCH 系列省电模式以及 GT、FIT 等系列直装（6.0.0.32 之前）和替换。';
    }
    if (bin) {
      return 'BIN 格式仅支持 WATCH 系列省电模式以及 GT、FIT 等系列直装（6.0.0.32 之前）和替换，' +
        '不支持 WATCH 系列全能模式。';
    }
    if (xml) {
      return 'XML 格式仅支持 WATCH 系列全能模式直装，不支持替换，也不支持其他系列或模式。';
    }
    return '未识别可用的表盘格式。';
  }
}
