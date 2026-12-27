import { access, ble, socket, connection, constant } from '@kit.ConnectivityKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { i18n } from '@kit.LocalizationKit';
import { U } from '../common/Util';
import { L } from '../common/Log';
import { Packet, Proto, Tlv } from './Protocol';
import { DeviceRecord, WatchItem } from '../common/Models';
import { Crypto } from './Crypto';
import { Store } from './Store';
import { FaceReplaceState, ReplaceAction, ReplacePhase, WatchfaceReplace } from './WatchfaceReplace';
import { HiAuth, HiChain, HiSession } from './HiAuth';

/** 一次进行中的表盘替换事务：状态机 + 冻结的载荷 */
/** UDID 候选：一个地址来源（可信度 rank + 来源名 + 归一化后的 12 位十六进制地址） */
class MacCand {
  rank: number;
  from: string;
  mac: string;

  constructor(rank: number, from: string, mac: string) {
    this.rank = rank;
    this.from = from;
    this.mac = mac;
  }
}

class FaceTx {
  state: FaceReplaceState;
  payload: Uint8Array;
  sourceName: string;
  /** 已发前置 0x27/0x02，等这份新鲜列表回来复核后才准发 0x27/0x03 */
  waitingPreList: boolean = false;
  /** 正在走 0x28 文件传输 */
  uploading: boolean = false;
  /** 已发出后置 0x27/0x03，等这一次自己触发的列表（安卓 ownQuery + postGeneration） */
  waitingList: boolean = false;
  /** 0x28 已传完 */
  uploadDone: boolean = false;

  constructor(state: FaceReplaceState, payload: Uint8Array, sourceName: string) {
    this.state = state;
    this.payload = payload;
    this.sourceName = sourceName;
  }
}

interface HiPayload {
  isoSalt?: string;
  peerAuthId?: string;
  token?: string;
  returnCodeMac?: string;
  encAuthToken?: string;
  nonce?: string;
  errorCode?: number;
}

interface HiRoot {
  payload?: HiPayload;
}

/** 一次 PIN 解密的解释结果：strict 为强命中（全数字 4~8 位），loose 为弱命中（可打印 ASCII） */
class PinGuess {
  strict: Uint8Array | undefined = undefined;
  loose: Uint8Array | undefined = undefined;
}

/**
 * 手表连接与协议实现（对应 Android 版 Bridge + NativeHuaweiWatchBackend）。
 * 传输优先 RFCOMM(SPP)，失败时不会静默回退，直接抛出可读错误。
 */
export class WatchLink {
  static readonly I: WatchLink = new WatchLink();

  /** 与安卓 KNOWN_SUPPORTED_SERVICES 完全一致的顺序，下标即支持位图的位序 */
  private static readonly SVC_LIST: number[] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
    23, 24, 25, 26, 27, 29, 32, 34, 35, 36, 37, 38, 39, 42, 43, 45, 46, 48, 50, 51, 52, 53];

  /** 与安卓 KNOWN_SUPPORTED_COMMANDS 一致：首元素是服务号，其后是该服务下的命令号 */
  private static readonly CMD_TABLE: number[][] = [
    [1, 4, 7, 8, 9, 10, 13, 14, 16, 17, 18, 19, 20, 27, 26, 29, 33, 34, 35, 36, 41, 42, 43, 50, 46, 49, 48, 53, 54, 55, 47],
    [2, 1, 4, 5, 6, 7, 8],
    [3, 1, 3, 4],
    [4, 1],
    [5, 1],
    [6, 1],
    [7, 1, 3, 5, 7, 8, 9, 10, 14, 16, 19, 22, 21, 23, 24, 27, 28, 29, 30, 33, 34, 35, 36, 37, 40, 41, 6, 31],
    [8, 1, 2, 3],
    [9, 1, 11, 12, 13, 14, 15],
    [10, 1, 9, 10],
    [11, 1, 3],
    [12, 1],
    [13, 1],
    [15, 1, 3, 5, 6, 7, 8, 10, 11, 12],
    [16, 1],
    [17, 1],
    [18, 1],
    [19, 1],
    [20, 1],
    [21, 1],
    [22, 1, 3, 7],
    [23, 1, 4, 6, 7, 11, 12, 16, 18, 21, 23],
    [24, 1, 2, 4, 5, 6, 9],
    [25, 1, 4],
    [26, 1, 3, 7, 5, 6],
    [27, 1, 15, 25, 26],
    [29, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
    [32, 1, 2, 3, 4, 9, 10],
    [34, 1],
    [35, 2, 11],
    [36, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12],
    [37, 2, 4, 14],
    [38, 2, 3],
    [39, 1, 14],
    [42, 1, 6],
    [43, 18],
    [45, 1],
    [46, 1, 2, 3],
    [48, 1],
    [50, 1],
    [51, 1, 2],
    [52, 1],
    [53, 3, 4],
  ];

  private static addCmds(out: Tlv, service: number): boolean {
    for (const row of WatchLink.CMD_TABLE) {
      if (row[0] === service) {
        out.putByte(2, service);
        const cmds = new Uint8Array(row.length - 1);
        for (let i = 1; i < row.length; i++) {
          cmds[i - 1] = row[i] & 0xff;
        }
        out.put(3, cmds);
        return true;
      }
    }
    return false;
  }

  /** 对应安卓 isSupportedCommand：命令能力位里对应位置非 0 即支持 */
  private static supports(t: Tlv, service: number, cmd: number): boolean {
    const inner = t.first(129);
    if (inner === undefined) {
      return false;
    }
    const p = Tlv.parse(inner);
    const svcs = p.all(2);
    const cmds = p.all(4);
    const n = Math.min(svcs.length, cmds.length);
    for (let i = 0; i < n; i++) {
      const s = svcs[i];
      if (s.length === 0 || (s[0] & 0xff) !== service) {
        continue;
      }
      const c = cmds[i];
      for (const row of WatchLink.CMD_TABLE) {
        if (row[0] !== service) {
          continue;
        }
        for (let k = 1; k < row.length && k - 1 < c.length; k++) {
          if (row[k] === cmd) {
            return (c[k - 1] & 0xff) !== 0;
          }
        }
        return false;
      }
    }
    return false;
  }

  /** 对应安卓 supportsExpandCapability：按位判断扩展能力号 */
  private static bit(buf: Uint8Array, bit: number): boolean {
    if (bit < 0 || bit >= buf.length * 8) {
      return false;
    }
    const mask = 1 << (bit % 8);
    return (buf[Math.floor(bit / 8)] & mask) === mask;
  }

  ctx: common.Context | undefined = undefined;
  addr: string = '';
  name: string = '';
  connected: boolean = false;
  ready: boolean = false;
  connecting: boolean = false;
  needPin: boolean = false;
  lastError: string = '';
  battery: number = -1;
  spaceMb: number = -1;
  serial: string = '';
  model: string = '';
  udid: string = '';
  /**
   * 1/51 securityNegotiation 应答 tag9 里手表报的**真实蓝牙地址**。
   * GT 6 实测：这里才是安卓 buildUid 用的配对地址（E0:77:26:CF:B8:22），
   * 1/7 tag34 自报的 E0:78:... 第 2 字节偏 1，系统连接地址 64:DE:... 是虚拟地址，
   * 拿后两者算 UDID 都会签错表 → 装完自动回滚。
   */
  peerMac: string = '';
  /**
   * UDID 候选来源优先级（数字越小越可信），见 applyUdid()：
   *   1 设备在 55 系服务里自报的 deviceSn —— 和安卓版 buildUid 结果逐字符相同，最硬
   *   2 sha256(序列号 + 1/51 tag9 的真实配对地址)
   *   3 HiChain 握手 peerAuthId —— FIT 2 上是好用的，GT 6 上是另一套身份，会签错表
   *   4 sha256(序列号 + 1/7 tag34 自报地址) —— GT 6 这里比 tag9 差 1 个字节
   *   5 sha256(序列号 + 系统连接地址) —— 虚拟地址，最后兜底
   *   6 本地记录里上次存的值
   */
  private udidRank: number = 9;
  private udidFrom: string = '';
  private static readonly SRC_DEVSN: number = 1;
  private static readonly SRC_151: number = 2;
  private static readonly SRC_HICHAIN: number = 3;
  private static readonly SRC_TAG34: number = 4;
  private static readonly SRC_ADDR: number = 5;
  private static readonly SRC_STORE: number = 6;
  /** 1/7 回包的完整标签转储，用来看手表到底在哪一段里报了设备号 */
  private prodDump: string = '';
  apps: WatchItem[] = [];
  faces: WatchItem[] = [];
  /** 替换法 tag6=2 的专用列表（不能覆盖 UI 用的 faces，否则界面里表盘名/类型全乱） */
  replFaces: WatchItem[] = [];
  /** 表盘名缓存：列表每次刷新都会重建 title，不缓存就会一直显示号段 ID */
  private faceNames: Map<string, string> = new Map<string, string>();
  private faceNamesAt: number = 0;
  private faceListMode: number = 3;
  appCount: number = -1;
  faceCount: number = -1;

  private sock: number = -1;
  /** 当前传输通道：'spp' | 'gatt' | '' */
  private transport: string = '';
  private gatt: ble.GattClientDevice | undefined = undefined;
  private gattWriteChar: ble.BLECharacteristic | undefined = undefined;
  private gattReadChar: ble.BLECharacteristic | undefined = undefined;
  private gattWriteSize: number = 20;
  private gattQueue: Uint8Array[] = [];
  private gattBusy: boolean = false;
  private gattConnCb: ((st: ble.BLEConnectionChangeState) => void) | undefined = undefined;
  private gattChangeCb: ((c: ble.BLECharacteristic) => void) | undefined = undefined;
  /** 最近一次连接失败的业务码，用于翻译成人话 */
  private lastCode: number = 0;
  /** 最近一次 PIN 解密失败的上下文（版本/算法/IV 长度），便于定位固件差异 */
  private lastPinDiag: string = '';
  /** PIN 解密各候选的明文 hex，仅失败时填充，用于反推固件用的加密参数 */
  private pinTrace: string = '';
  /** HiChain 握手走到哪一步、回包字段名，新固件排障用 */
  private hiTrace: string = '';
  private rx: Uint8Array = new Uint8Array(0);
  /** 分帧重组缓冲（sid/cid 只在首帧出现） */
  private asmSid: number = 0;
  private asmCid: number = 0;
  private asmBuf: Uint8Array = new Uint8Array(0);
  /** 收发串行队列：事务加密是异步的，必须保证顺序 */
  private txChain: Promise<void> = Promise.resolve();
  private rxChain: Promise<void> = Promise.resolve();
  private sliceSize: number = 244;
  private mtu: number = 244;
  private authVersion: number = 0;
  private authAlgorithm: number = 0;
  private deviceSupportType: number = 0;
  private encryptMethod: number = 0;
  private authMode: number = 0;
  private serverNonce: Uint8Array | undefined = undefined;
  private secretKey: Uint8Array | undefined = undefined;
  private pinCode: Uint8Array | undefined = undefined;
  private hiSeed: Uint8Array = new Uint8Array(0);
  private hiRandSelf: Uint8Array = new Uint8Array(0);
  private hiRequestId: number = 0;
  private hiOp: number = 1;
  private hiPsk: Uint8Array | undefined = undefined;
  private hiPeerRand: Uint8Array | undefined = undefined;
  private hiPeerAuth: Uint8Array | undefined = undefined;
  private hiSelfAuthId: Uint8Array = new Uint8Array(0);
  private hiSession: Uint8Array | undefined = undefined;
  private hiChallenge: Uint8Array | undefined = undefined;
  private selfAuthId: Uint8Array = new Uint8Array(0);
  private expectedAuth: Uint8Array | undefined = undefined;
  private firstKey: Uint8Array | undefined = undefined;
  private transactionCrypted: boolean = false;
  private bondStatus: number = 0;
  private encryptionCounter: number = 0;
  private bondSent: boolean = false;
  private bonded: boolean = false;
  private pinRequested: boolean = false;
  /** 本次连接里 HiChain 握手重启了几次（op1→op2 正常是 2 次），防止新固件来回弹同一步 */
  private hiRounds: number = 0;
  private postInited: boolean = false;
  // 配对收尾链（对齐安卓 NativeHuaweiWatchBackend 的 pairing finalization）
  private supExpand: boolean = false;
  private supSetting: boolean = false;
  private supAgree: boolean = false;
  private supReverse: boolean = false;
  private supActivity: boolean = false;
  private supConnect: boolean = false;
  private supAccount: boolean = false;
  private multiDevice: boolean = false;
  private chainTimer: number = -1;
  private chainGuard: number = -1;
  private protoReady: boolean = false;
  private faceNamesSent: boolean = false;
  private connectStatusSent: boolean = false;
  private accountOpt: boolean = false;
  /** 普通表盘操作：1=激活 2=删除，用于结果提示 */
  private faceOp: number = 0;
  /** 普通表盘操作的文件名（name_version），重发与提示都要用 */
  private faceOpName: string = '';
  /** 最后一次 0x27/0x03 实际下发的 tag1/tag2 原值：忙重试时原样复用，不再拆文件名 */
  private faceOpId: string = '';
  private faceOpVer: string = '';
  /** 100004「手表忙」恢复重试次数（安卓 recoverAfter100004：先重试，再重连） */
  private faceOpRetry: number = 0;
  private uploadRetry: number = 0;
  private hi: HiSession | undefined = undefined;
  private uploadPayload: Uint8Array | undefined = undefined;
  private uploadName: string = '';
  /** 发起 0x28 注册用的 TLV，100004「手表忙」时原样重发一次 */
  private uploadRegTlv: Tlv | undefined = undefined;
  /** 表盘已存在 → 改为激活，激活结果要当成这次安装的结果回给界面 */
  private activateInstall: boolean = false;
  /** 本 App 传上表的表盘资源 ID（一定是第三方表盘） */
  private faceOwn: Set<string> = new Set<string>();
  /** 固件实测拒绝改写的表盘资源 ID（本表预置表盘不带 0x02 位，只能靠失败记忆识别） */
  private faceReject: Set<string> = new Set<string>();
  private faceMemoAddr: string = '';
  private uploadType: number = 6;
  private uploadFileId: number = 0;
  private uploadOffset: number = 0;
  private uploadParamsReady: boolean = false;
  private uploadUnit: number = 0;
  private uploadMaxApply: number = 0;
  private uploadNoEnc: boolean = false;
  private uploadCounter: number = 0;
  private installResolve: (() => void) | undefined = undefined;
  private installTimer: number = -1;
  /** 最近几条 42/2 应用状态播报 */
  private appStatusTrace: string = '';
  /** 进行中的表盘替换事务（鸿蒙 6.0.0.32+ 替换法） */
  private repl: FaceTx | undefined = undefined;
  private replTimer: number = -1;

  // 回调
  onState: (s: string) => void = (s: string) => {};
  onBattery: (n: number) => void = (n: number) => {};
  onLists: () => void = () => {};
  onInstall: (pct: number, msg: string) => void = (p: number, m: string) => {};
  onInstallDone: (ok: boolean, msg: string) => void = (o: boolean, m: string) => {};
  onAuthRequired: (why: string) => void = (w: string) => {};

  init(ctx: common.Context): void {
    this.ctx = ctx;
    Store.init(ctx);
  }

  /** 运行日志用的运行时通道状态（对应 2900099 这类连接问题的排查） */
  diag(): string {
    let s = '通道：' + (this.transport.length === 0 ? '未连接' : this.transport.toUpperCase()) + '\n';
    s += '蓝牙开关：' + (WatchLink.btOn() ? '已开启' : '未开启') + '\n';
    if (this.addr.length > 0) {
      let ps = '查询失败';
      try {
        const st = connection.getPairState(this.addr);
        if (st === connection.BondState.BOND_STATE_BONDED) {
          ps = '已配对';
        } else if (st === connection.BondState.BOND_STATE_BONDING) {
          ps = '配对中';
        } else {
          ps = '未配对';
        }
      } catch (e) {
        ps = '查询失败';
      }
      s += '系统配对：' + ps + '\n';
    }
    s += '最近错误码：' + this.lastCode + '\n';
    if (this.peerMac.length > 0) {
      s += '手表真实地址（1/51 tag9）：' + this.peerMac + '\n';
    }
    if (this.udidFrom.length > 0) {
      s += 'UDID 来源：' + this.udidFrom + '\n';
    }
    if (this.lastPinDiag.length > 0) {
      s += 'PIN 解密上下文：' + this.lastPinDiag + '\n';
    }
    if (this.pinTrace.length > 0) {
      s += 'PIN 候选明文：' + this.pinTrace + '\n';
    }
    if (this.hiTrace.length > 0) {
      s += 'HiChain：' + this.hiTrace + '\n';
    }
    if (this.appStatusTrace.length > 0) {
      s += '应用状态播报 42/2：' + this.appStatusTrace + '\n';
    }
    if (this.prodDump.length > 0) {
      s += '产品信息 1/7：' + this.prodDump + '\n';
    }
    if (Crypto.lastAesError.length > 0) {
      s += 'AES 系统调用：' + Crypto.lastAesError + '\n';
    }
    if (this.transport === 'gatt') {
      s += 'GATT 写块：' + this.gattWriteSize + ' 字节\n';
      s += 'GATT 待发：' + this.gattQueue.length + ' 块\n';
    }
    return s;
  }

  /**
   * 扫描附近设备。SPP 连接需要真实的蓝牙 MAC，所以走经典蓝牙发现；
   * 同时保留 BLE 扫描补充手表广播名称。
   * 另外必须把系统已配对列表直接补进结果：手表一旦配对就不再广播可发现，
   * 只等 bluetoothDeviceFind 会变成「已经配对手表反而搜不到」。
   */
  startScan(cb: (name: string, addr: string, rssi: number, paired?: boolean) => void): void {
    // 幂等：重复调用前先解绑旧监听，避免回调叠加导致列表重复
    try {
      connection.off('bluetoothDeviceFind');
    } catch (e) {
      // ignore
    }
    try {
      ble.off('BLEDeviceFind');
    } catch (e) {
      // ignore
    }
    this.emitPaired(cb);
    try {
      connection.on('bluetoothDeviceFind', (addrs: Array<string>) => {
        for (const a of addrs) {
          if (a === undefined || a.length === 0) {
            continue;
          }
          let nm = '';
          try {
            nm = connection.getRemoteDeviceName(a);
          } catch (e) {
            nm = '';
          }
          cb(nm, a, 0);
        }
      });
      connection.startBluetoothDiscovery();
    } catch (e) {
      const err = e as BusinessError;
      this.lastError = '扫描失败：' + err.message;
    }
    try {
      ble.on('BLEDeviceFind', (results: Array<ble.ScanResult>) => {
        for (const r of results) {
          const nm = r.deviceName === undefined ? '' : r.deviceName;
          const id = r.deviceId;
          if (id === undefined || id.length === 0) {
            continue;
          }
          cb(nm, id, r.rssi);
        }
      });
      ble.startBLEScan([], { interval: 2000, dutyMode: ble.ScanDuty.SCAN_MODE_LOW_LATENCY, matchMode: ble.MatchMode.MATCH_MODE_AGGRESSIVE });
    } catch (e) {
      // BLE 仅作补充，失败不影响经典扫描
    }
  }

  stopScan(): void {
    try {
      connection.stopBluetoothDiscovery();
    } catch (e) {
      // ignore
    }
    try {
      connection.off('bluetoothDeviceFind');
    } catch (e) {
      // ignore
    }
    try {
      ble.stopBLEScan();
    } catch (e) {
      // ignore
    }
    try {
      ble.off('BLEDeviceFind');
    } catch (e) {
      // ignore
    }
  }

  /**
   * 把系统已配对设备直接喂给扫描回调（paired 标记为 true）。
   * 已配对的手表不再进可发现广播，经典发现和 BLE 扫描都拿不到它；
   * 名称取不到时给空串，由页面按「HUAWEI Watch」兜底。
   */
  private emitPaired(cb: (name: string, addr: string, rssi: number, paired?: boolean) => void): void {
    try {
      const list = connection.getPairedDevices();
      for (const a of list) {
        if (a === undefined || a.length === 0) {
          continue;
        }
        const nm = WatchLink.safeName(a);
        cb(nm === '?' ? '' : nm, a, 0, true);
      }
      L.i('scan seed paired=' + list.length);
    } catch (e) {
      const err = e as BusinessError;
      L.w('getPairedDevices fail code=' + err.code + ' msg=' + err.message);
    }
  }

  /**
   * 判断一台蓝牙设备像不像「华为手表」，两个条件取或：
   * 1) 名字命中关键字（HUAWEI / HONOR / WATCH / BAND / GT / FIT）；
   * 2) 蓝牙设备类别 CoD 是可穿戴（MAJOR_WEARABLE / WEARABLE_WRIST_WATCH）。
   * 系统已配对列表里耳机、车机、电脑、键盘一大堆，只按「已配对」就列出来会把配对页刷满；
   * 反过来只按名字过滤又会漏掉真机名不副实的表（内部代号那类），所以补上 CoD 这一路。
   * CoD 拿不到（未配对 / 栈里没缓存）时按不匹配处理，交给名字那一关。
   */
  static watchLike(addr: string, name: string): boolean {
    const u = name.toUpperCase();
    if (u.includes('HUAWEI') || u.includes('HONOR') || u.includes('WATCH') || u.includes('BAND') ||
      u.includes('GT') || u.includes('FIT')) {
      return true;
    }
    try {
      const dc = connection.getRemoteDeviceClass(WatchLink.canon(addr));
      return dc.majorClass === constant.MajorClass.MAJOR_WEARABLE ||
        dc.majorMinorClass === constant.MajorMinorClass.WEARABLE_WRIST_WATCH;
    } catch (e) {
      return false;
    }
  }

  async connect(addr: string, name: string): Promise<boolean> {
    if (this.connecting) {
      return false;
    }
    // ★ 连接流程里任何一处抛异常（ensurePaired / connectGatt 最常见），
    //   原来的写法都会把 connecting 永久留在 true，之后每次连接都在入口直接 return false，
    //   只能杀进程重进——这是"切表/多设备总要退出重进"的另一半原因。
    try {
      return await this.connectFlow(addr, name);
    } catch (e) {
      this.connecting = false;
      this.connected = false;
      this.ready = false;
      this.lastError = '连接流程异常：' + (e as Error).message;
      L.e('connect throw addr=' + addr + ' err=' + this.lastError);
      this.onState(this.lastError);
      return false;
    }
  }

  private async connectFlow(addr: string, name: string): Promise<boolean> {
    this.connecting = true;
    L.mark('开始连接 ' + addr + (name.length > 0 ? ' ' + name : ''));
    this.lastError = '';
    this.ready = false;
    this.connected = false;
    this.addr = addr;
    this.name = name;
    // ★ 多设备切换必须清掉「上一台表」的残留状态。
    //   selfAuthId 不重置最致命：连 B 表时还带着 A 表的 HiChain 身份，手表按配对时记住的
    //   身份算 token，op=2 认证必失败；进程重启后对象重建才恢复——这就是"切表总要重新鉴权、
    //   退出重进才好"的根因。协商参数同理，不能拿 A 表的 authVersion/encryptMethod 去解 B 表。
    this.selfAuthId = new Uint8Array(0);
    this.authVersion = 0;
    this.authAlgorithm = 0;
    this.deviceSupportType = 0;
    this.encryptMethod = 0;
    this.authMode = 0;
    this.serverNonce = undefined;
    this.bondStatus = 0;
    this.sliceSize = 244;
    this.mtu = 244;
    this.asmSid = 0;
    this.asmCid = 0;
    this.serial = '';
    this.peerMac = '';
    this.model = '';
    this.battery = -1;
    this.spaceMb = -1;
    this.appCount = -1;
    this.faceCount = -1;
    this.apps = [];
    this.faces = [];
    this.replFaces = [];
    this.faceNames.clear();
    // UDID 仍按 1.3 的取法（握手 peerAuthId 优先，其次 sha256(序列号+tag34)）；
    // 切表时先退回该 MAC 上次记下的值，避免安装时拿别的表的 UDID 签 profile。
    // 序列号同理：GT 6 这类固件有时 1/7 不返 tag9，安卓版就是回退用已存的序列号。
    let rememberedUdid = '';
    let rememberedSerial = '';
    for (const d of Store.devices()) {
      if (Store.norm(d.mac) === Store.norm(addr)) {
        rememberedUdid = d.udid;
        rememberedSerial = d.serial !== undefined ? d.serial : '';
        break;
      }
    }
    if (rememberedSerial.length > 0) {
      this.serial = rememberedSerial;
    }
    this.prodDump = '';
    this.udid = rememberedUdid;
    // 候选来源随表重置：上次记的值只当最低优先级的兜底，连上新表后一律由报文重新裁定
    this.udidRank = rememberedUdid.length > 0 ? WatchLink.SRC_STORE : 9;
    this.udidFrom = rememberedUdid.length > 0 ? '本地记录' : '';
    this.rx = new Uint8Array(0);
    this.ready = false;
    this.connected = false;
    this.uploadPayload = undefined;
    this.installResolve = undefined;
    if (this.installTimer !== -1) {
      clearTimeout(this.installTimer);
      this.installTimer = -1;
    }
    this.appStatusTrace = '';
    this.repl = undefined;
    this.postInited = false;
    this.supExpand = false;
    this.supSetting = false;
    this.supAgree = false;
    this.supReverse = false;
    this.supActivity = false;
    this.supConnect = false;
    this.supAccount = false;
    this.multiDevice = false;
    this.protoReady = false;
    this.faceNamesSent = false;
    this.connectStatusSent = false;
    this.accountOpt = false;
    this.clearChainTimer();
    if (this.chainGuard !== -1) {
      clearTimeout(this.chainGuard);
      this.chainGuard = -1;
    }
    this.bondSent = false;
    this.bonded = false;
    this.pinRequested = false;
    this.hiRounds = 0;
    this.expectedAuth = undefined;
    this.firstKey = undefined;
    this.hi = undefined;
    this.secretKey = undefined;
    const savedSecret = Store.secret(addr);
    if (savedSecret.length > 0) {
      this.secretKey = U.unhex(savedSecret);
    }
    // PIN 每轮由手表随机下发，**不能跨连接复用**，连接开始必须清空
    this.pinCode = undefined;
    this.transport = '';
    this.lastCode = 0;
    this.transactionCrypted = false;
    this.encryptionCounter = 0;
    this.txChain = Promise.resolve();
    this.rxChain = Promise.resolve();
    this.asmBuf = new Uint8Array(0);
    this.lastPinDiag = '';
    this.pinTrace = '';
    this.hiTrace = '';
    // 清掉上一轮可能残留的连接，避免旧 socket 占着通道导致本次必失败
    if (this.sock >= 0) {
      try {
        socket.off('sppRead', this.sock);
        socket.sppCloseClientSocket(this.sock);
      } catch (e) {
        // ignore
      }
      this.sock = -1;
    }
    this.closeGatt();
    // 发现过程会占用射频/句柄，安卓在连接前 cancelDiscovery；这里同样先停扫描并留收尾时间。
    // 注意只停扫描、不解绑回调，失败后配对页还能继续用原来的列表。
    try {
      connection.stopBluetoothDiscovery();
    } catch (e) {
      // ignore
    }
    try {
      ble.stopBLEScan();
    } catch (e) {
      // ignore
    }
    await U.sleep(300);
    this.onState('正在连接 ' + name + '…');
    if (!WatchLink.btOn()) {
      this.connecting = false;
      this.lastError = '蓝牙未开启，请先在系统设置里打开蓝牙';
      this.onState(this.lastError);
      return false;
    }
    // 1. 先确保系统蓝牙已配对。安卓 createRfcommSocketToServiceRecord().connect() 会隐式触发配对，
    //    鸿蒙的 sppConnect 不会，设备未配对时必然抛 2900099。
    this.logBondContext(addr);
    const paired = await this.ensurePaired(addr);
    if (!this.connecting) {
      return false;
    }
    if (!paired) {
      this.onState('未完成与手表的系统配对，仍尝试直连…');
    }
    // 2. SPP：5 次重试、每次间隔 5s（对齐安卓 RFCOMM_RETRY_DELAY_MS）
    for (let i = 1; i <= 5; i++) {
      if (!this.connecting) {
        return false;
      }
      if (i > 1) {
        this.onState('连接重试 ' + i + '/5…');
      }
      try {
        // 前 4 次走加密通道（与安卓一致），最后 1 次降级为非加密兜底
        const t0 = Date.now();
        const id = await this.trySpp(addr, i < 5);
        L.i('sppConnect ok try=' + i + ' secure=' + (i < 5) + ' id=' + id + ' cost=' + (Date.now() - t0) + 'ms');
        this.sock = id;
        this.transport = 'spp';
        this.connected = true;
        socket.on('sppRead', id, (data: ArrayBuffer) => {
          this.onData(new Uint8Array(data));
        });
        this.onState('已连接 ' + name + '，正在鉴权…');
        this.sendLinkParams();
        this.connecting = false;
        return true;
      } catch (e) {
        const err = e as BusinessError;
        if (err.code !== undefined && err.code > 0) {
          this.lastCode = err.code;
        }
        L.w('sppConnect fail try=' + i + ' secure=' + (i < 5) + ' code=' + this.lastCode + ' msg=' + err.message);
        if (this.sock >= 0) {
          try {
            socket.sppCloseClientSocket(this.sock);
          } catch (x) {
            // ignore
          }
          this.sock = -1;
        }
        if (i < 5) {
          this.onState('第 ' + i + ' 次连接失败（' + WatchLink.connText(this.lastCode, err.message) + '），5 秒后重试…');
          await U.sleep(5000);
        }
      }
    }
    // 3. SPP 全部失败 → 低功耗 GATT 回退（对齐安卓 startGattConnection）
    this.onState('SPP 通道不可用，改用低功耗通道连接…');
    const ok = await this.connectGatt(addr, name);
    this.connecting = false;
    if (ok) {
      return true;
    }
    this.connected = false;
    this.lastError = '连接失败：' + WatchLink.connText(this.lastCode, '蓝牙通道无法建立');
    this.onState(this.lastError);
    return false;
  }

  /** 把蓝牙栈业务码翻译成可读提示 */
  private static connText(code: number, msg: string): string {
    if (code === 2900001) {
      return '蓝牙服务未启动，请关闭再打开蓝牙后重试';
    }
    if (code === 2900003) {
      return '蓝牙未开启，请先打开蓝牙';
    }
    if (code === 2900004) {
      return '这台设备不支持所需蓝牙协议';
    }
    if (code === 2900099) {
      return '蓝牙通道建立失败（常见原因：设备未配对、通道被占用、手表未进入可连接状态）';
    }
    if (code === 2901054) {
      return '蓝牙读写错误，请重连';
    }
    if (msg !== undefined && msg.length > 0) {
      return msg;
    }
    return code > 0 ? ('蓝牙错误码 ' + code) : '蓝牙通道无法建立';
  }

  private static btOn(): boolean {
    try {
      return access.getState() === access.BluetoothState.STATE_ON;
    } catch (e) {
      return false;
    }
  }

  /**
   * 单次 SPP 尝试。secure=true 对应安卓的 createRfcommSocketToServiceRecord（加密通道）。
   * 回调在个别机型上可能长期不返回，故加 15s 超时；超时后迟到的成功结果会被立即关闭，防止句柄泄漏。
   */
  private trySpp(addr: string, secure: boolean): Promise<number> {
    return new Promise<number>((resolve: (v: number) => void, reject: (e: Error) => void) => {
      let done = false;
      const timer = setTimeout(() => {
        if (!done) {
          done = true;
          reject(new Error('连接超时（15 秒无响应）'));
        }
      }, 15000);
      socket.sppConnect(WatchLink.canon(addr), {
        uuid: '82FF3820-8411-400C-B85A-55BDB32CF060',
        secure: secure,
        type: socket.SppType.SPP_RFCOMM
      }, (err: BusinessError, sid: number) => {
        if (done) {
          if (!err && sid >= 0) {
            try {
              socket.sppCloseClientSocket(sid);
            } catch (e) {
              // ignore
            }
          }
          return;
        }
        done = true;
        clearTimeout(timer);
        if (err) {
          this.lastCode = err.code === undefined ? 0 : err.code;
          reject(new Error(err.message));
        } else {
          resolve(sid);
        }
      });
    });
  }

  /**
   * 打印蓝牙配对上下文：目标地址是否还在系统已配对列表里、
   * 已配对列表里有没有同名的另一个地址（取消配对后地址变化是最常见的连不上原因）。
   */
  private logBondContext(addr: string): void {
    const mac = WatchLink.canon(addr);
    try {
      let nm = '';
      try {
        nm = connection.getRemoteDeviceName(mac);
      } catch (e) {
        nm = '(name?)';
      }
      const list = connection.getPairedDevices();
      const items: string[] = [];
      for (const d of list) {
        items.push(d + '(' + WatchLink.safeName(d) + ')');
      }
      const inList = list.indexOf(mac) >= 0;
      L.i('bondCtx target=' + addr + ' mac=' + mac + ' name=' + nm + ' inPairedList=' + inList +
        ' paired=' + (items.length === 0 ? 'none' : items.join(',')));
    } catch (e) {
      const err = e as BusinessError;
      L.e('bondCtx error code=' + err.code + ' msg=' + err.message);
    }
  }

  private static safeName(addr: string): string {
    try {
      return connection.getRemoteDeviceName(addr);
    } catch (e) {
      return '?';
    }
  }

  /**
   * 确保系统蓝牙已配对该设备。未配对时主动 pairDevice，
   * 然后轮询配对结果（手表上会出现确认框）。
   */
  /**
   * 蓝牙地址规范化：设备列表里可能是无冒号的 "828C9739D64D"（BLE 扫描给的 deviceId），
   * 而 connection.getPairState / pairDevice 只认 "82:8C:97:39:D6:4D"，
   * 传错格式会直接 401 Invalid parameter，配对授权框也就弹不出来。
   */
  private static canon(addr: string): string {
    const s = addr.replaceAll(':', '').replaceAll('-', '').trim();
    if (s.length !== 12) {
      return addr;
    }
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      const hex = (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102);
      if (!hex) {
        return addr;
      }
    }
    const up = s.toUpperCase();
    let out = '';
    for (let i = 0; i < 12; i += 2) {
      if (i > 0) {
        out += ':';
      }
      out += up.substring(i, i + 2);
    }
    return out;
  }

  private async ensurePaired(addr: string): Promise<boolean> {
    const mac = WatchLink.canon(addr);
    L.i('ensurePaired raw=' + addr + ' canon=' + mac);
    // 处理方式：没配对就重新发起 pairDevice 让系统再弹授权框；配对中只等；
    // 超时则取消掉卡住的会话再来一轮，最多 3 轮。
    for (let round = 1; round <= 3; round++) {
      let st: connection.BondState = connection.BondState.BOND_STATE_INVALID;
      try {
        st = connection.getPairState(mac);
      } catch (e) {
        const err = e as BusinessError;
        L.e('getPairState error addr=' + addr + ' code=' + err.code + ' msg=' + err.message);
      }
      L.i('pairState round=' + round + ' addr=' + mac + ' st=' + st);
      if (st === connection.BondState.BOND_STATE_BONDED) {
        return true;
      }
      if (st !== connection.BondState.BOND_STATE_BONDING) {
        // 系统层已解绑 → 手表侧的 HiChain 密钥也失效了，本地缓存必须清掉，
        // 否则会拿旧密钥走 op2，step1 必失败。
        if (this.secretKey !== undefined || Store.secret(addr).length > 0) {
          L.w('unbonded detected, clear stored secret for ' + addr);
          Store.putSecret(addr, '');
          Store.putPin(addr, '');
          this.secretKey = undefined;
          this.pinCode = undefined;
          this.transactionCrypted = false;
        }
        try {
          this.onState('检测到手表未配对，正在发起配对授权…');
          L.i('pairDevice request round=' + round);
          await connection.pairDevice(mac);
          L.i('pairDevice returned round=' + round);
        } catch (e) {
          const err = e as BusinessError;
          this.lastCode = err.code === undefined ? 0 : err.code;
          L.e('pairDevice fail round=' + round + ' code=' + err.code + ' msg=' + err.message);
          // 2900003 蓝牙未开 / 2900002 设备地址无效，都不必再等
          if (err.code === 2900003 || err.code === 2900002) {
            return false;
          }
        }
      }
      // 等授权结果：最多 20 秒
      let sawBonding = false;
      for (let i = 0; i < 50; i++) {
        await U.sleep(400);
        if (!this.connecting) {
          return false;
        }
        let now: connection.BondState = connection.BondState.BOND_STATE_INVALID;
        try {
          now = connection.getPairState(mac);
        } catch (e) {
          // ignore
        }
        if (now === connection.BondState.BOND_STATE_BONDED) {
          L.i('pair success round=' + round + ' after ' + (i * 400) + 'ms');
          return true;
        }
        if (now === connection.BondState.BOND_STATE_BONDING) {
          if (!sawBonding) {
            sawBonding = true;
            this.onState('请在手表上点“确认”完成配对…');
          }
        }
      }
      L.w('pair round ' + round + ' timeout');
      // 取消掉可能卡住的配对会话，下一轮重新弹窗
      try {
        connection.setDevicePairingConfirmation(mac, false);
      } catch (e) {
        // ignore
      }
      await U.sleep(400);
    }
    L.e('pair failed after 3 rounds');
    this.lastError = '没能与手表完成系统配对。请在手表「设置 → 蓝牙」里重新配对，或在手机蓝牙设置里删除该手表后重试';
    this.onState(this.lastError);
    return false;
  }

  /** 鸿蒙 16 位 UUID 匹配：接受 FE86 与 0000fe86-0000-1000-8000-00805f9b34fb */
  private static uuidIs(uuid: string, short: string): boolean {
    if (uuid === undefined || uuid.length === 0) {
      return false;
    }
    const s = uuid.toLowerCase();
    const t = short.toLowerCase();
    return s === t || s === ('0000' + t + '-0000-1000-8000-00805f9b34fb');
  }

  /**
   * 低功耗通道（安卓的 FE86/FE01/FE02）。
   * 连接成功后做服务发现，开通知，之后写走串行队列（受 MTU 限制需要再切片）。
   */
  private async connectGatt(addr: string, name: string): Promise<boolean> {
    let dev: ble.GattClientDevice;
    try {
      dev = ble.createGattClientDevice(addr);
    } catch (e) {
      const err = e as BusinessError;
      this.lastCode = err.code === undefined ? 0 : err.code;
      return false;
    }
    this.gatt = dev;
    let settled = false;
    const opened = await new Promise<boolean>((resolve: (v: boolean) => void) => {
      const finish = (ok: boolean) => {
        if (!settled) {
          settled = true;
          resolve(ok);
        }
      };
      this.gattConnCb = (st: ble.BLEConnectionChangeState) => {
        if (st.state === 2) {
          finish(true);
        } else if (st.state === 0) {
          finish(false);
        }
      };
      try {
        dev.on('BLEConnectionStateChange', this.gattConnCb);
        dev.connect();
      } catch (e) {
        const err = e as BusinessError;
        this.lastCode = err.code === undefined ? 0 : err.code;
        finish(false);
      }
      setTimeout(() => {
        finish(false);
      }, 12000);
    });
    if (!opened) {
      this.closeGatt();
      return false;
    }
    let svcs: ble.GattService[] = [];
    // 服务发现偶发返回空表，重试两次再放弃（安卓同样在 onServicesDiscovered 里才建会话）
    for (let k = 0; k < 3; k++) {
      try {
        svcs = await dev.getServices();
      } catch (e) {
        svcs = [];
      }
      if (svcs.length > 0) {
        break;
      }
      await U.sleep(600);
    }
    let w: ble.BLECharacteristic | undefined = undefined;
    let r: ble.BLECharacteristic | undefined = undefined;
    for (const s of svcs) {
      if (!WatchLink.uuidIs(s.serviceUuid, 'FE86')) {
        continue;
      }
      for (const c of s.characteristics) {
        if (WatchLink.uuidIs(c.characteristicUuid, 'FE01')) {
          w = c;
        } else if (WatchLink.uuidIs(c.characteristicUuid, 'FE02')) {
          r = c;
        }
      }
    }
    if (w === undefined || r === undefined) {
      this.lastCode = 0;
      this.closeGatt();
      return false;
    }
    this.gattWriteChar = w;
    this.gattReadChar = r;
    this.gattWriteSize = 20;
    try {
      dev.setBLEMtuSize(247);
    } catch (e) {
      // 部分设备不允许主动协商 MTU
    }
    try {
      dev.on('BLEMtuChange', (mtu: number) => {
        this.gattWriteSize = Math.max(20, mtu - 3);
      });
    } catch (e) {
      // ignore
    }
    try {
      await dev.setCharacteristicChangeNotification(r, true);
    } catch (e) {
      // 有些固件通知默认开启
    }
    this.gattChangeCb = (c: ble.BLECharacteristic) => {
      if (!WatchLink.uuidIs(c.characteristicUuid, 'FE02')) {
        return;
      }
      const v = c.characteristicValue;
      if (v !== undefined) {
        this.onData(new Uint8Array(v));
      }
    };
    dev.on('BLECharacteristicChange', this.gattChangeCb);
    this.transport = 'gatt';
    this.connected = true;
    this.onState('已通过低功耗通道连接 ' + name + '，正在鉴权…');
    this.sendLinkParams();
    return true;
  }

  private closeGatt(): void {
    const dev = this.gatt;
    if (dev === undefined) {
      return;
    }
    try {
      if (this.gattConnCb !== undefined) {
        dev.off('BLEConnectionStateChange', this.gattConnCb);
      }
    } catch (e) {
      // ignore
    }
    try {
      if (this.gattChangeCb !== undefined) {
        dev.off('BLECharacteristicChange', this.gattChangeCb);
      }
    } catch (e) {
      // ignore
    }
    try {
      dev.disconnect();
    } catch (e) {
      // ignore
    }
    try {
      dev.close();
    } catch (e) {
      // ignore
    }
    this.gatt = undefined;
    this.gattWriteChar = undefined;
    this.gattReadChar = undefined;
    this.gattConnCb = undefined;
    this.gattChangeCb = undefined;
    this.gattQueue = [];
    this.gattBusy = false;
    this.gattWriteSize = 20;
  }

  private gattEnqueue(chunks: Uint8Array[]): void {
    if (this.gatt === undefined) {
      return;
    }
    for (const c of chunks) {
      this.gattQueue.push(c);
    }
    this.gattPump();
  }

  private gattPump(): void {
    if (this.gattBusy) {
      return;
    }
    const dev = this.gatt;
    const ch = this.gattWriteChar;
    if (dev === undefined || ch === undefined) {
      this.gattQueue = [];
      return;
    }
    const next = this.gattQueue.shift();
    if (next === undefined) {
      return;
    }
    this.gattBusy = true;
    ch.characteristicValue = U.arr2buf(next);
    dev.writeCharacteristicValue(ch, ble.GattWriteType.WRITE_NO_RESPONSE)
      .then(() => {
        this.gattBusy = false;
        this.gattPump();
      })
      .catch((e: BusinessError) => {
        this.gattBusy = false;
        this.gattQueue = [];
        this.lastError = '发送失败：' + WatchLink.connText(e.code, e.message);
      });
  }

  disconnect(): void {
    // 让正在进行的 connect()（含配对等待、重试退避）立即收尾
    this.connecting = false;
    if (this.uploadPayload !== undefined || this.installResolve !== undefined) {
      this.finishInstall(false, '连接已断开，安装已中止');
    }
    if (this.repl !== undefined && !this.repl.state.terminal()) {
      this.repl.state.cancel();
      this.repl = undefined;
      if (this.replTimer >= 0) {
        clearTimeout(this.replTimer);
        this.replTimer = -1;
      }
    }
    if (this.sock >= 0) {
      try {
        socket.off('sppRead', this.sock);
        socket.sppCloseClientSocket(this.sock);
      } catch (e) {
        // ignore
      }
    }
    this.closeGatt();
    this.sock = -1;
    this.transport = '';
    this.connected = false;
    this.ready = false;
    this.protoReady = false;
    if (this.installTimer !== -1) {
      clearTimeout(this.installTimer);
      this.installTimer = -1;
    }
    this.clearChainTimer();
    if (this.chainGuard !== -1) {
      clearTimeout(this.chainGuard);
      this.chainGuard = -1;
    }
    L.mark('断开连接 ' + this.addr);
    this.onState('已断开连接');
  }

  private write(data: Uint8Array): void {
    if (this.transport === 'gatt') {
      this.gattEnqueue(Proto.transportChunks([data], this.gattWriteSize));
      return;
    }
    if (this.sock < 0) {
      return;
    }
    try {
      socket.sppWrite(this.sock, U.arr2buf(data));
    } catch (e) {
      const err = e as BusinessError;
      this.lastError = '发送失败：' + WatchLink.connText(err.code, err.message);
    }
  }

  private send(sid: number, cid: number, tlv: Tlv): void {
    const raw = tlv.serialize();
    if (!this.transactionCrypted || this.secretKey === undefined) {
      this.writeFrames(sid, cid, raw);
      return;
    }
    // 鉴权后必须套 0x7C 事务信封：124=1, 125=IV(16B), 126=密文
    // 串行队列保证加密开销不会打乱 SPP 写入顺序
    this.txChain = this.txChain.then(async () => {
      const key = this.secretKey;
      if (key === undefined) {
        return;
      }
      const iv = Crypto.rand(16);
      const enc = await Crypto.transactionEncrypt(key, raw, iv, this.encryptMethod, this.deviceSupportType);
      if (enc === undefined) {
        L.e('tx encrypt failed sid=' + sid + ' cid=' + cid + ' n=' + raw.length);
        return;
      }
      const wrapped = new Tlv().putByte(124, 1).put(125, iv).put(126, enc).serialize();
      this.writeFrames(sid, cid, wrapped);
    });
  }

  private writeFrames(sid: number, cid: number, raw: Uint8Array): void {
    const frames = Proto.frames(sid, cid, raw, this.sliceSize);
    this.pktLog('TX', sid, cid, raw, 'frames=' + frames.length + ' slice=' + this.sliceSize);
    if (this.transport === 'gatt') {
      this.gattEnqueue(Proto.transportChunks(frames, this.gattWriteSize));
      return;
    }
    for (const f of frames) {
      this.write(f);
    }
  }

  /**
   * 全量报文日志：一行头（方向 / sid / cid / 长度）+ 递归 TLV 树 + 完整 hex。
   * 关掉「运行日志」页的全量开关后退回旧的 96 字节摘要。
   */
  private pktLog(dir: string, sid: number, cid: number, raw: Uint8Array, extra: string): void {
    const head = dir + ' ' + sid + '/' + cid + ' n=' + raw.length + (extra.length > 0 ? ' ' + extra : '');
    if (!L.verbose) {
      L.i(head + ' tlv=' + L.hex(raw, 96));
      return;
    }
    L.pkt(head + '\n' + Tlv.parse(raw).tree(1) + '  hex ' + L.hexAll(raw));
  }

  private sendLinkParams(): void {
    this.send(1, 1, new Tlv().putEmpty(1).putEmpty(2).putEmpty(3).putEmpty(4));
  }

  private onData(data: Uint8Array): void {
    if (L.verbose) {
      L.pkt('RX-B ' + this.transport.toUpperCase() + ' bytes n=' + data.length + '\n  hex ' + L.hexAll(data));
    }
    this.rx = U.cat(this.rx, data);
    // 丢弃垃圾字节
    let junk = 0;
    while (this.rx.length > 0 && this.rx[0] !== Proto.MAGIC) {
      this.rx = this.rx.slice(1);
      junk++;
    }
    if (junk > 0) {
      L.w('drop ' + junk + ' junk bytes before 0x5A');
    }
    while (this.rx.length >= 7) {
      const need = Proto.needLength(this.rx);
      if (need <= 0 || this.rx.length < need) {
        break;
      }
      const frame = this.rx.slice(0, need);
      this.rx = this.rx.slice(need);
      this.onFrame(frame);
    }
  }

  /**
   * 单个链路帧处理。必须按 0x5A 头里的 flag/seq 重组：
   *   flag=0 单帧（无 seq，body 直接是 sid|cid|data）
   *   flag=1 首帧（body = sid|cid|data，开始累积）
   *   flag=2 中间帧（body = data）
   *   flag=3 末帧（body = data，拼完再解析）
   * HiChain 的 JSON 远超 244 字节，设备必然拆成 3 帧；不重组就等于把半截 JSON 交给 JSON.parse。
   */
  private onFrame(frame: Uint8Array): void {
    const len = ((frame[1] & 0xff) << 8) | (frame[2] & 0xff);
    const flag = frame[3] & 0xff;
    const sliced = flag === 1 || flag === 2 || flag === 3;
    const p = sliced ? 5 : 4;
    const seq = sliced ? (frame[4] & 0xff) : 0;
    const bodyLen = len - (p - 3);
    if (bodyLen < 0 || p + bodyLen + 2 > frame.length) {
      L.w('drop bad frame flag=' + flag + ' len=' + len + ' total=' + frame.length +
        ' hex=' + L.hexAll(frame));
      return;
    }
    const body = frame.slice(p, p + bodyLen);
    const crcOff = p + bodyLen;
    const crc = ((frame[crcOff] & 0xff) << 8) | (frame[crcOff + 1] & 0xff);
    if (Proto.crc16(frame.slice(0, crcOff)) !== crc) {
      L.w('drop crc mismatch flag=' + flag + ' len=' + len + ' want=' + crc +
        ' hex=' + L.hexAll(frame));
      return;
    }
    if (flag === 0) {
      this.dispatch(body.length > 0 ? body[0] : 0, body.length > 1 ? body[1] : 0, body.length > 2 ? body.slice(2) : new Uint8Array(0));
      return;
    }
    if (flag === 1) {
      this.asmSid = body.length > 0 ? body[0] : 0;
      this.asmCid = body.length > 1 ? body[1] : 0;
      this.asmBuf = body.length > 2 ? body.slice(2) : new Uint8Array(0);
      L.i('rx frag start ' + this.asmSid + '/' + this.asmCid + ' seq=' + seq + ' n=' + this.asmBuf.length);
      return;
    }
    if (flag === 2) {
      this.asmBuf = U.cat(this.asmBuf, body);
      L.i('rx frag mid seq=' + seq + ' n=' + body.length + ' total=' + this.asmBuf.length);
      return;
    }
    // flag === 3
    this.asmBuf = U.cat(this.asmBuf, body);
    L.i('rx frag end ' + this.asmSid + '/' + this.asmCid + ' seq=' + seq + ' total=' + this.asmBuf.length);
    const sid = this.asmSid;
    const cid = this.asmCid;
    const payload = this.asmBuf;
    this.asmBuf = new Uint8Array(0);
    this.dispatch(sid, cid, payload);
  }

  private dispatch(sid: number, cid: number, payload: Uint8Array): void {
    if (sid === 0 && cid === 0) {
      L.w('drop empty packet');
      return;
    }
    const tlv = Tlv.parse(payload);
    // 事务信封：124=1 标志，125=IV，126=密文（对齐安卓 handleParsedHuaweiPacket）
    if (tlv.contains(124) && this.secretKey !== undefined) {
      const iv = tlv.first(125);
      const ct = tlv.first(126);
      if (iv !== undefined && ct !== undefined) {
        this.rxChain = this.rxChain.then(async () => {
          const key = this.secretKey;
          if (key === undefined) {
            return;
          }
          const inner = await Crypto.transactionDecrypt(key, ct, iv, this.encryptMethod, this.deviceSupportType);
          if (inner === undefined || inner.length === 0) {
            L.log('E', 'tx decrypt fail ' + sid + '/' + cid + ' ct=' + ct.length + 'B err=' + Crypto.lastAesError +
              '\n  iv ' + L.hexAll(iv) + '\n  ct ' + L.hexAll(ct));
            return;
          }
          this.pktLog('RX(dec)', sid, cid, inner, 'env=' + ct.length + 'B');
          this.handlePacket(new Packet(sid, cid, Tlv.parse(inner), inner, 0, 0));
        });
        return;
      }
    }
    this.pktLog('RX', sid, cid, payload, tlv.tags().join(','));
    this.handlePacket(new Packet(sid, cid, tlv, payload, 0, 0));
  }

  private handlePacket(p: Packet): void {
    const sid = p.serviceId;
    const cid = p.commandId;
    // 任何明文回包里只要出现设备自报的 deviceSn，就当作最高优先级的 UDID 收进候选
    const devSn = WatchLink.findDevSn(p.payload);
    if (devSn.length > 0) {
      this.applyUdid(WatchLink.SRC_DEVSN, sid + '/' + cid + ' deviceSn', devSn);
    }
    if (sid === 1 && cid === 1) {
      this.handleLinkParams(p.tlv);
      return;
    }
    if (sid === 1 && cid === 22) {
      this.sendSecurityNegotiation();
      return;
    }
    if (sid === 1 && cid === 51) {
      this.handleSecurityNegotiation(p.tlv);
      return;
    }
    if (sid === 1 && cid === 19) {
      this.handleAuthResponse(p.tlv);
      return;
    }
    if (sid === 1 && cid === 44) {
      this.handlePinCode(p.tlv);
      return;
    }
    if (sid === 1 && cid === 15) {
      this.handleBondParams(p.tlv);
      return;
    }
    if (sid === 1 && cid === 14) {
      this.handleBondResponse();
      return;
    }
    if (sid === 1 && cid === 40) {
      this.handleHiChain(p.tlv);
      return;
    }
    if (sid === 1 && cid === 7) {
      this.handleProductInfo(p.tlv);
      return;
    }
    if (sid === 1 && cid === 8) {
      const b = p.tlv.firstByte(1, -1);
      if (b >= 0 && b <= 100) {
        this.battery = b;
        this.onBattery(b);
      }
      return;
    }
    if (sid === 1 && cid === 2) {
      this.handleSupportedServices(p.tlv);
      return;
    }
    if (sid === 1 && cid === 3) {
      this.handleSupportedCommands(p.tlv);
      return;
    }
    if (sid === 1 && cid === 55) {
      this.handleExpand(p.tlv);
      return;
    }
    if (sid === 26 && cid === 5) {
      this.handleAccount(p.tlv);
      return;
    }
    if (sid === 1 && cid === 49) {
      this.handleSetting(p.tlv);
      return;
    }
    if (sid === 1 && cid === 48) {
      this.handleAgree(p.tlv);
      return;
    }
    if (sid === 1 && cid === 63) {
      this.handleReverse(p.tlv);
      return;
    }
    if (sid === 1 && cid === 62) {
      this.handleSetup(p.tlv);
      return;
    }
    if (sid === 1 && cid === 18) {
      this.handleActivity(p.tlv);
      return;
    }
    if (sid === 1 && cid === 61) {
      this.handleWear(p.tlv);
      return;
    }
    if (sid === 1 && cid === 53) {
      this.handleConnect(p.tlv);
      return;
    }
    if (sid === 39 && cid === 6) {
      this.handleFaceNames(p.tlv);
      return;
    }
    if (sid === 42 && cid === 3) {
      this.handleAppList(p.tlv);
      return;
    }
    if (sid === 37 && (cid === 4 || cid === 13)) {
      const raw = cid === 13 ? p.tlv.firstAsInteger(1, -1) : p.tlv.firstAsInteger(2, -1);
      if (raw > 0) {
        this.spaceMb = raw > 1048576 ? Math.max(1, Math.floor(raw / 1048576)) : raw;
      }
      return;
    }
    if (sid === 42 && cid === 1) {
      // 卸载结果
      const r = p.tlv.firstAsInteger(127, 0);
      if (r === 0 || r === 100000) {
        this.onState('应用已卸载');
        setTimeout(() => this.requestAppList(), 1500);
      } else {
        this.lastError = '卸载失败：' + r;
        this.onState('卸载失败：' + r);
      }
      return;
    }
    if (sid === 42 && cid === 2) {
      // 102=安装完成 105=删除完成，其余状态也需要重拉才能同步
      const st = p.tlv.firstByte(1, -1);
      this.noteAppStatus(st, p.tlv);
      const delay = (st === 102 || st === 105) ? 900 : 1500;
      setTimeout(() => this.requestAppList(), delay);
      return;
    }
    if (sid === 39 && cid === 2) {
      this.handleFaceList(p.tlv);
      return;
    }
    if (sid === 39 && cid === 3) {
      this.handleFaceOperation(p.tlv);
      return;
    }
    if (sid === 39 && cid === 5) {
      this.handleFaceReport(p.tlv);
      return;
    }
    if (sid === 40) {
      this.handleUpload(p);
      return;
    }
  }

  private handleLinkParams(t: Tlv): void {
    this.sliceSize = t.firstAsInteger(2, 244);
    if (this.sliceSize <= 8) {
      this.sliceSize = 244;
    }
    this.mtu = t.firstAsInteger(3, this.mtu);
    this.deviceSupportType = t.firstByte(7, this.deviceSupportType);
    this.authAlgorithm = t.firstByte(8, this.authAlgorithm);
    this.encryptMethod = t.firstByte(12, this.encryptMethod);
    const info = t.first(5);
    if (info !== undefined) {
      // 安卓 parseAuthVersion 只要求长度 >= 2；之前跟着 serverNonce 一起卡 >= 18，
      // 长度不足时 authVersion 会留在 0，导致 digestSecret 取到 V3、PIN 必然解不开。
      if (info.length >= 2) {
        this.authVersion = info[1] & 0xff;
      }
      if (info.length >= 18) {
        this.serverNonce = info.slice(2, 18);
      }
    }
    // 先取设备状态，再协商鉴权
    L.i('linkParams slice=' + this.sliceSize + ' mtu=' + this.mtu + ' devType=' + this.deviceSupportType +
      ' authVer=' + this.authVersion + ' authAlg=' + this.authAlgorithm + ' encMethod=' + this.encryptMethod +
      ' nonce=' + L.hex(this.serverNonce, 18));
    this.send(1, 22, new Tlv().putEmpty(1));
    this.send(1, 7, new Tlv().putEmpty(1));
    this.send(1, 8, new Tlv().putEmpty(1));
  }

  private sendSecurityNegotiation(): void {
    let mode = 0;
    if (this.deviceSupportType === 4) {
      mode = 4;
    } else if (this.deviceSupportType === 1 || this.deviceSupportType === 2 ||
      this.deviceSupportType === 3 || this.deviceSupportType === 8) {
      mode = 2;
    }
    this.authMode = mode;
    L.i('securityNegotiation mode=' + mode + ' hiId=' + (this.selfAuthId.length > 0 ? U.hex(this.selfAuthId) : '(pending)') +
      ' savedSecret=' + (this.secretKey === undefined ? 0 : this.secretKey.length) + 'B');
    if (mode === 0) {
      this.tryCompleteWithoutAuth();
      return;
    }
    if (this.selfAuthId.length === 0) {
      this.selfAuthId = U.utf8(this.ensureHiId());
    }
    const t = new Tlv().putByte(1, mode).put(5, this.selfAuthId).putByte(3, 1).putByte(4, 0);
    if (mode === 2 || mode === 4) {
      t.putByte(2, 1);
    }
    if (mode === 4) {
      t.putEmpty(6);
      t.putStr(7, this.model.length > 0 ? this.model : 'HarmonyOS');
    }
    if (this.encryptMethod === 1) {
      t.putByte(13, 1);
    }
    this.send(1, 51, t);
  }

  /** 本地 HiChain 身份（32 位十六进制字符串），首次连接生成并持久化 */
  private ensureHiId(): string {
    const saved = Store.hiId(this.addr);
    if (saved.length > 0) {
      return saved;
    }
    const id = U.hex(Crypto.rand(16));
    Store.putHiId(this.addr, id);
    return id;
  }

  private handleSecurityNegotiation(t: Tlv): void {
    // 手表在这条应答里就把自己的真实蓝牙地址报了（tag9，ASCII 带冒号 + 结尾 NUL）。
    // tag5 是它的 HiChain 身份，和 UDID 不是一回事（GT 6 上两者差很远），这里一并记下来。
    const pm = WatchLink.cleanMac(t.firstString(9));
    if (pm.length > 0) {
      this.peerMac = pm;
      L.i('securityNegotiation peerMac(1/51 tag9)=' + pm + ' tag5=' + t.firstString(5).trim());
      // tag5 就是 HiChain 的 peerAuthId，握手还没跑就先收进候选，握手失败也不影响
      this.applyUdid(WatchLink.SRC_HICHAIN, '1/51 tag5', t.firstString(5).trim());
    } else {
      L.i('securityNegotiation 无 1/51 tag9，tags=[' + t.tags().join(',') + ']');
    }
    let type = -1;
    let mask = -1;
    if (t.contains(1)) {
      const b = t.firstByte(1, 0);
      type = b === 1 ? 100000 : -1;
      mask = b === 4 ? 4 : -1;
    }
    if (t.contains(2)) {
      type = t.firstByte(2, 0);
      if (mask !== -1) {
        type = type ^ mask;
      }
    }
    if (t.contains(127)) {
      type = t.firstByte(127, type);
    }
    // 完整 HiChain：100000 / 5 / 6
    const full = type === 100000 || (type ^ 1) === 4 || (type ^ 2) === 4;
    L.i('authType type=' + type + ' mask=' + mask + ' full=' + full + ' tlv=' + L.hex(t.serialize(), 32));
    if (full) {
      // 只看内存状态：Store 里的 PIN 是历史诊断用途，不能拿来跨连接复用
      if (this.secretKey === undefined && this.pinCode === undefined) {
        this.requestPin();
      } else {
        this.startHiChain(this.secretKey === undefined);
      }
      return;
    }
    if (type === 1 || type === 2) {
      this.sendLiteAuth();
      return;
    }
    this.onAuthRequired('手表要求的鉴权方式暂不支持（type=' + type + '）');
  }

  /**
   * 地址归一化：去掉 NUL / 引号 / 空格 / 冒号 / 短横，转大写，
   * 只有凑满 12 个十六进制字符才认（否则宁可当没有，别拿脏值去算 UDID）。
   */
  private static cleanMac(s: string): string {
    let out = '';
    for (let i = 0; i < s.length; i++) {
      const c = s.charAt(i);
      if (c === ':' || c === '-' || c === '"' || c === ' ' || c === '\u0000' || c === '\t' ||
        c === '\r' || c === '\n') {
        continue;
      }
      out += c;
    }
    out = out.toUpperCase();
    if (out.length !== 12) {
      return '';
    }
    for (let i = 0; i < out.length; i++) {
      const code = out.charCodeAt(i);
      const digit = code >= 48 && code <= 57;
      const hex = code >= 65 && code <= 70;
      if (!digit && !hex) {
        return '';
      }
    }
    return out;
  }

  /**
   * 按候选优先级采纳 UDID：只有来源更可信（rank 更小）才覆盖，
   * 同级别出现不同值只记日志不来回改，避免握手值和 55 系推送互相打架。
   */
  private applyUdid(rank: number, from: string, val: string): void {
    const u = val.trim().toUpperCase();
    if (u.length < 32) {
      return;
    }
    if (this.udid.length === 0 || rank < this.udidRank) {
      if (this.udid.length > 0 && this.udid !== u) {
        L.i('udid 换来源 ' + this.udidFrom + ' → ' + from + ' 旧=' + this.udid + ' 新=' + u);
      }
      this.udid = u;
      this.udidRank = rank;
      this.udidFrom = from;
      L.i('udid 采用[' + from + '] ' + u);
    } else if (this.udid !== u) {
      L.i('忽略候选[' + from + '] ' + u + '，已采用[' + this.udidFrom + '] ' + this.udid);
    }
  }

  /**
   * 从明文回包里捞设备自报的 UDID：55 系服务（wechatDevice 等）的 JSON 里
   * 有 {"productId":8240,"deviceSn":"F758D8CB…F6AE"}，这个 deviceSn 就是安卓
   * sha256(序列号+配对地址) 的结果，等于设备亲口把原版 UDID 告诉我们。
   */
  private static findDevSn(b: Uint8Array): string {
    if (b.length === 0 || b.length > 8192) {
      return '';
    }
    const s = U.str(b);
    if (s.indexOf('deviceSn') < 0) {
      return '';
    }
    const m = s.match(/deviceSn"\s*:\s*"([0-9a-fA-F]{64})"/);
    return m === null ? '' : m[1].toUpperCase();
  }

  private tryCompleteWithoutAuth(): void {
    this.ready = true;
    this.onState('已连接 ' + this.name);
    this.postAuthInit();
  }

  private requestPin(): void {
    if (this.pinRequested) {
      return;
    }
    this.pinRequested = true;
    this.send(1, 44, new Tlv().putEmpty(1));
  }

  /** PIN 明文是否像个人识别码：全数字 4~8 位，或可打印 ASCII */
  private static allDigits(b: Uint8Array): boolean {
    if (b.length === 0) {
      return false;
    }
    for (const v of b) {
      const c = v & 0xff;
      if (c < 0x30 || c > 0x39) {
        return false;
      }
    }
    return true;
  }

  private static printable(b: Uint8Array): boolean {
    if (b.length < 1 || b.length > 16) {
      return false;
    }
    for (const v of b) {
      const c = v & 0xff;
      if (c < 0x20 || c > 0x7e) {
        return false;
      }
    }
    return true;
  }

  /** 摘要密钥候选：先按协商版本，其余版本兜底（应对 authVersion 缺失/解析偏差） */
  private static keyCandidates(v: number): Uint8Array[] {
    const out: Uint8Array[] = [];
    out.push(HiAuth.digestSecret(v));
    for (const x of [1, 2, 3]) {
      out.push(HiAuth.digestSecret(x));
    }
    return out;
  }

  /** IV 候选：原值、GCM 常用 12 字节、CBC 必需 16 字节（补零/截断） */
  private static ivCandidates(iv: Uint8Array): Uint8Array[] {
    const out: Uint8Array[] = [];
    out.push(iv);
    if (iv.length > 12) {
      out.push(iv.slice(0, 12));
      out.push(iv.slice(iv.length - 12));
    }
    if (iv.length !== 16) {
      const p = new Uint8Array(16);
      p.set(iv.slice(0, Math.min(16, iv.length)), 0);
      out.push(p);
    }
    if (iv.length > 16) {
      out.push(iv.slice(0, 16));
      out.push(iv.slice(iv.length - 16));
    }
    return out;
  }

  private static async tryGcm(key: Uint8Array, iv: Uint8Array, msg: Uint8Array): Promise<Uint8Array | undefined> {
    try {
      const p = await Crypto.aesGcmDecrypt(key, iv, msg, new Uint8Array(0));
      return p.length > 0 ? p : undefined;
    } catch (e) {
      return undefined;
    }
  }

  private static async tryCbc(key: Uint8Array, iv: Uint8Array, msg: Uint8Array): Promise<Uint8Array | undefined> {
    try {
      const p = await Crypto.aesCbcDecrypt(key, iv, msg);
      return p.length > 0 ? p : undefined;
    } catch (e) {
      return undefined;
    }
  }

  /** CBC/NoPadding：手表的定长缓冲形态（PIN + 0x00 补位），不做填充校验 */
  private static async tryCbcRaw(key: Uint8Array, iv: Uint8Array, msg: Uint8Array): Promise<Uint8Array | undefined> {
    try {
      const p = await Crypto.aesCbcDecryptRaw(key, iv, msg);
      return p.length > 0 ? p : undefined;
    } catch (e) {
      return undefined;
    }
  }

  /** 去掉首尾补位字节（0x00 / 空格 / CR / LF） */
  private static trimPad(b: Uint8Array): Uint8Array {
    const isPad = (c: number): boolean => c === 0x00 || c === 0x20 || c === 0x0a || c === 0x0d;
    let s = 0;
    let e = b.length;
    while (s < e && isPad(b[s] & 0xff)) {
      s++;
    }
    while (e > s && isPad(b[e - 1] & 0xff)) {
      e--;
    }
    if (s === 0 && e === b.length) {
      return b;
    }
    return b.slice(s, e);
  }

  /** UTF-16LE 形态：高位字节全 0 时取低字节 */
  private static fromUtf16le(b: Uint8Array): Uint8Array | undefined {
    if (b.length < 4 || b.length % 2 !== 0) {
      return undefined;
    }
    const out = new Uint8Array(b.length / 2);
    for (let i = 0; i < out.length; i++) {
      if (b[i * 2 + 1] !== 0) {
        return undefined;
      }
      out[i] = b[i * 2];
    }
    return out;
  }

  /** 把一次解密结果解释成 PIN：原样 / 去补位 / UTF-16LE 三种形态依次判定 */
  private static interpret(p: Uint8Array): PinGuess {
    const g = new PinGuess();
    const forms: Uint8Array[] = [p];
    const t = WatchLink.trimPad(p);
    if (t.length !== p.length) {
      forms.push(t);
    }
    const u = WatchLink.fromUtf16le(t);
    if (u !== undefined) {
      forms.push(WatchLink.trimPad(u));
    }
    for (const f of forms) {
      if (WatchLink.allDigits(f) && f.length >= 4 && f.length <= 8) {
        g.strict = f;
        return g;
      }
      if (g.loose === undefined && WatchLink.printable(f)) {
        g.loose = f;
      }
    }
    return g;
  }

  /** 在原始字节里扫连续 ASCII 数字（个别固件不加密，直接下发明文 PIN） */
  private static scanDigits(b: Uint8Array, minLen: number, maxLen: number): Uint8Array | undefined {
    let i = 0;
    while (i < b.length) {
      if (b[i] >= 0x30 && b[i] <= 0x39) {
        let j = i;
        while (j < b.length && b[j] >= 0x30 && b[j] <= 0x39) {
          j++;
        }
        const n = j - i;
        if (n >= minLen && n <= maxLen) {
          return b.slice(i, j);
        }
        i = j;
      } else {
        i++;
      }
    }
    return undefined;
  }

  /**
   * 解密手表回传的配对 PIN。
   * 安卓等价实现是 cryptTransaction(2, msg, digestSecret(authVersion), iv, encryptMethod, 0)，
   * 但固件在 encryptMethod、IV 长度、authVersion 上存在版本差异，这里按"候选 + 结果校验"逐一尝试：
   * 算法先按协商值，再交叉；密钥先按 authVersion，再用 V1/V2/V3 兜底；
   * IV 覆盖 12/16/补零三种形态。只有解出像 PIN 的明文才采纳，避免把乱码当 PIN 存下来。
   */
  private async handlePinCode(t: Tlv): Promise<void> {
    const msg = t.first(1);
    const iv = t.first(2);
    if (msg === undefined || iv === undefined || iv.length === 0) {
      this.onAuthRequired('手表没有返回配对 PIN，请在手表上重新发起配对');
      return;
    }
    // 主路径：与安卓 decryptPinCode 完全一致 —— digestSecret(authVersion) + tag2 作 IV，
    // 且**不校验明文内容**。手表加密的可能是 16 字节协议随机数而非 6 位数字，
    // 只要解密不抛异常就是有效 PIN（安卓同样只判 null / length）。
    const primaryKey = HiAuth.digestSecret(this.authVersion);
    L.i('pin request ct=' + L.hex(msg, 32) + '(' + msg.length + 'B) iv=' + L.hex(iv, 32) +
      '(' + iv.length + 'B) enc=' + this.encryptMethod + ' authVer=' + this.authVersion);
    const primary: Uint8Array | undefined = this.encryptMethod === 1
      ? await WatchLink.tryGcm(primaryKey, iv, msg)
      : await WatchLink.tryCbc(primaryKey, iv, msg);
    // 与安卓一致：主路径解密成功即采纳，不校验明文内容
    // （手表加密的是 3~16 字节协议随机数，不是可见 PIN）
    let pin: Uint8Array | undefined = primary;
    const needScan = primary === undefined;

    const traces: string[] = [];
    if (needScan) {
      const keys = WatchLink.keyCandidates(this.authVersion);
      // 2=CBC/PKCS7 3=CBC/NoPadding 1=GCM；按协商的 encryptMethod 排优先级，其余交叉兜底
      const algs: number[] = this.encryptMethod === 1 ? [1, 2, 3] : [2, 3, 1];
      let strict: Uint8Array | undefined = undefined;
      let loose: Uint8Array | undefined = undefined;
      let any: Uint8Array | undefined = undefined;
      // [密文, IV]：先按安卓的 tag1/tag2，再补一组交换候选（个别固件两者语义相反）
      const pairs: Uint8Array[][] = [[msg, iv]];
      if (!U.eq(msg, iv)) {
        pairs.push([iv, msg]);
      }
      for (const pair of pairs) {
        const body = pair[0];
        const ivs = WatchLink.ivCandidates(pair[1]);
        for (const k of keys) {
          for (const v of ivs) {
            for (const alg of algs) {
              let p: Uint8Array | undefined = undefined;
              if (alg === 1) {
                p = await WatchLink.tryGcm(k, v, body);
              } else if (alg === 2) {
                p = await WatchLink.tryCbc(k, v, body);
              } else {
                p = await WatchLink.tryCbcRaw(k, v, body);
              }
              if (p === undefined) {
                continue;
              }
              if (any === undefined) {
                any = p;
              }
              if (traces.length < 6) {
                traces.push(alg + ':' + U.hex(p));
              }
              const g = WatchLink.interpret(p);
              if (g.strict !== undefined) {
                strict = g.strict;
                break;
              }
              if (loose === undefined && g.loose !== undefined) {
                loose = g.loose;
              }
            }
            if (strict !== undefined) {
              break;
            }
          }
          if (strict !== undefined) {
            break;
          }
        }
        if (strict !== undefined) {
          break;
        }
      }
      // 优先像 PIN 的明文，其次可打印，最后接受任意成功解密结果（与安卓行为对齐）；
      // 候选都没命中时保留主路径的解密结果
      const best = strict !== undefined ? strict : (loose !== undefined ? loose : any);
      if (best !== undefined) {
        pin = best;
      }
      // 完全没有解密成功时，最后一招：明文直接下发
      if (pin === undefined) {
        pin = WatchLink.scanDigits(msg, 4, 8);
      }
    }
    if (pin === undefined) {
      L.e('pin decrypt failed, no candidate worked, traces=' + traces.join(' | '));
      this.lastPinDiag = 'authVersion=' + this.authVersion + ' encMethod=' + this.encryptMethod +
        ' devType=' + this.deviceSupportType + ' authAlg=' + this.authAlgorithm +
        ' iv=' + iv.length + 'B msg=' + msg.length + 'B ct=' + U.hex(msg) + ' siv=' + U.hex(iv);
      this.pinTrace = traces.join(' | ');
      // 清掉可能残留的旧 PIN，避免下次连接直接拿错 PIN 去撞 lite 鉴权
      Store.putPin(this.addr, '');
      // 允许同一次连接里再次协商时重新请求 PIN
      this.pinRequested = false;
      this.onAuthRequired('配对 PIN 解密失败，请把「我的 → 运行日志」里的 PIN 诊断串发我；也可先在手表上取消配对后重连');
      return;
    }
    this.pinCode = pin;
    L.i('pin ok mode=' + (needScan ? 'scan' : 'primary') + ' pin=' + U.hex(pin) + ' len=' + pin.length +
      ' traces=' + traces.join(' | '));
    this.lastPinDiag = (needScan ? '候选命中(非主路径)' : '主路径') + ' pin=' + U.hex(pin) + '/' + pin.length + 'B';
    this.pinTrace = traces.join(' | ');
    Store.putPin(this.addr, U.hex(pin));
    this.startHiChain(true);
  }

  /** HiChain Lite：用 PIN 摘要/会话密钥计算 challenge 与应答 */
  private async sendLiteAuth(): Promise<void> {
    if (this.serverNonce === undefined) {
      this.onAuthRequired('手表未提供鉴权随机数，请重连');
      return;
    }
    let material: Uint8Array | undefined = this.secretKey;
    if (this.authMode === 2) {
      if (this.authVersion === 2) {
        material = this.secretKey;
      } else {
        if (this.pinCode === undefined) {
          const stored = Store.pin(this.addr);
          if (stored.length > 0) {
            this.pinCode = U.unhex(stored);
          } else {
            this.onAuthRequired('缺少配对 PIN，请在手表上重新配对');
            return;
          }
        }
        material = this.pinCode;
      }
    }
    if (material === undefined) {
      this.onAuthRequired('缺少鉴权密钥，请重新配对');
      return;
    }
    const nonce = Crypto.rand(16);
    const d = await HiAuth.createAuthDigest(this.authVersion, this.authAlgorithm, this.authMode, material, this.serverNonce, nonce);
    if (d === undefined) {
      this.onAuthRequired('鉴权摘要计算失败');
      return;
    }
    this.expectedAuth = d.expectedResponse;
    this.firstKey = d.firstKey;
    const info = new Uint8Array(18);
    info[0] = (this.authVersion >> 8) & 0xff;
    info[1] = this.authVersion & 0xff;
    info.set(nonce, 2);
    const t = new Tlv().put(1, d.challenge).put(2, info);
    if (this.authMode === 2) {
      t.putByte(3, this.authAlgorithm);
    }
    this.send(1, 19, t);
  }

  private handleAuthResponse(t: Tlv): void {
    const v = t.first(1);
    if (v === undefined || this.expectedAuth === undefined || !U.eq(v, this.expectedAuth)) {
      this.onAuthRequired('鉴权响应不匹配，请检查华为账号或重新配对');
      return;
    }
    this.secretKey = this.firstKey;
    this.transactionCrypted = this.secretKey !== undefined;
    if (this.secretKey !== undefined) {
      Store.putSecret(this.addr, U.hex(this.secretKey));
    }
    // 先做绑定参数协商（1/15），拿到加密计数器后再发绑定（1/14）
    this.send(1, 15, new Tlv().putEmpty(1).put(3, this.selfAuthId).putByte(4, 2)
      .putEmpty(5).put(7, U.utf8(this.addr)).putEmpty(9));
    if (this.secretKey === undefined) {
      this.completeAuth();
    }
  }

  private handleBondParams(t: Tlv): void {
    this.bondStatus = t.firstByte(1, 0);
    this.encryptionCounter = t.firstAsInteger(9, 0);
    this.sendBond();
  }

  /** 绑定：把会话密钥用设备/版本派生的绑定密钥加密后交给手表 */
  private async sendBond(): Promise<void> {
    if (this.bondSent || this.secretKey === undefined) {
      return;
    }
    this.bondSent = true;
    try {
      let bondKey = this.secretKey;
      if (this.authMode !== 2) {
        bondKey = await WatchLink.createBondingSecret(this.authVersion, this.addr);
      }
      const iv = new Uint8Array(16);
      iv.set(Crypto.rand(12), 0);
      this.encryptionCounter = this.encryptionCounter === 0xffffffff ? 1 : this.encryptionCounter + 1;
      iv[12] = (this.encryptionCounter >> 24) & 0xff;
      iv[13] = (this.encryptionCounter >> 16) & 0xff;
      iv[14] = (this.encryptionCounter >> 8) & 0xff;
      iv[15] = this.encryptionCounter & 0xff;
      const enc = this.encryptMethod === 1
        ? await Crypto.aesGcmEncrypt(bondKey, iv, this.secretKey, new Uint8Array(0))
        : await Crypto.aesCbcEncrypt(bondKey, iv, this.secretKey);
      this.send(1, 14, new Tlv().putEmpty(1).putByte(3, 0).put(5, this.selfAuthId).put(6, enc).put(7, iv));
    } catch (e) {
      this.onAuthRequired('配对密钥绑定失败：' + (e as Error).message);
    }
  }

  private handleBondResponse(): void {
    this.bonded = true;
    if (this.secretKey !== undefined) {
      Store.putSecret(this.addr, U.hex(this.secretKey));
    }
    this.completeAuth();
  }

  private static async createBondingSecret(version: number, addr: string): Promise<Uint8Array> {
    const k1v1 = new Uint8Array([0x6f, 0x75, 0x6a, 0x79, 0x6d, 0x77, 0x71, 0x34, 0x63, 0x6c, 0x76, 0x39, 0x33, 0x37, 0x38, 0x79]);
    const k2v1 = new Uint8Array([0x62, 0x31, 0x30, 0x6a, 0x67, 0x66, 0x64, 0x39, 0x79, 0x37, 0x76, 0x73, 0x75, 0x64, 0x61, 0x39]);
    const k1v23 = new Uint8Array([0x55, 0x53, 0x86, 0xfc, 0x63, 0x20, 0x07, 0xaa, 0x86, 0x49, 0x35, 0x22, 0xb8, 0x6a, 0xe2, 0x5c]);
    const k2v23 = new Uint8Array([0x33, 0x07, 0x9b, 0xc5, 0x7a, 0x88, 0x6d, 0x3c, 0xf5, 0x61, 0x37, 0x09, 0x6f, 0x22, 0x80, 0x00]);
    const a = version === 1 ? k1v1 : k1v23;
    const b = version === 1 ? k2v1 : k2v23;
    const suffix = U.utf8(addr.replaceAll(':', '') + '0000');
    const mixed = new Uint8Array(16);
    for (let i = 0; i < 16; i++) {
      mixed[i] = (((a[i] & 0xff) << 4) ^ (b[i] & 0xff)) & 0xff;
    }
    const h = await Crypto.sha256(mixed);
    const x = new Uint8Array(16);
    for (let i = 0; i < 16; i++) {
      x[i] = (((h[i] & 0xff) >> 6) ^ (suffix[i] & 0xff)) & 0xff;
    }
    const out = await Crypto.sha256(x);
    return out.slice(0, 16);
  }

  // ---------------- HiChain ----------------
  private async startHiChain(first: boolean): Promise<void> {
    this.hiRounds++;
    if (this.hiRounds > 4) {
      this.hiTrace += '；握手已重启 ' + this.hiRounds + ' 次，停止（固件在同一步来回弹）';
      L.e('hiChain loop aborted rounds=' + this.hiRounds);
      this.onAuthRequired('HiChain 握手反复重启（' + this.hiRounds + ' 次），请把手表侧配对记录删掉再重连');
      return;
    }
    if (this.selfAuthId.length === 0) {
      this.selfAuthId = U.utf8(this.ensureHiId());
    }
    const savedHex = Store.secret(this.addr);
    const saved = savedHex.length > 0 ? U.unhex(savedHex) : this.secretKey;
    // 记录实际用于握手的 PIN 字节，HiChain 失败时可在运行日志里判断 PIN 是否解错
    if (this.pinCode !== undefined) {
      this.pinTrace = 'pin=' + U.hex(this.pinCode) + ' len=' + this.pinCode.length +
        (this.pinTrace.length > 0 ? ' | ' + this.pinTrace : '');
    }
    this.hi = new HiSession(first ? 1 : 2, Date.now(), this.selfAuthId, saved, this.pinCode);
    const t1 = HiChain.stepOne(this.hi);
    const txJson = t1.first(1);
    this.hiTrace = (this.hiTrace.length > 0 ? this.hiTrace + ' ‖ ' : '') +
      'op=' + this.hi.op + ' 第' + this.hiRounds + '轮，已发第一步';
    L.i('hiChain start op=' + this.hi.op + ' reqId=' + this.hi.requestId +
      ' pin=' + L.hex(this.pinCode, 16) + '(' + (this.pinCode === undefined ? 0 : this.pinCode.length) + 'B)' +
      ' seed=' + L.hex(this.hi.seed, 32) + ' randSelf=' + L.hex(this.hi.randSelf, 16) +
      ' selfId=' + U.str(this.selfAuthId) + ' saved=' + L.hex(saved, 32));
    L.i('hiChain tx ' + (txJson === undefined ? 'no tag1' : U.str(txJson)));
    this.send(1, 40, t1);
  }

  private async handleHiChain(t: Tlv): Promise<void> {
    // 先把设备原文完整记一条：JSON 就原样打，没有 tag1 就打完整 TLV 树
    const json = t.firstString(1);
    L.pkt('hiChain rx tags=[' + t.tags().join(',') + ']\n' +
      (json.length > 0 ? '  json ' + json : t.tree(1)));
    const r = HiChain.parse(t);
    if (r === undefined || r.step === 0) {
      const why = r === undefined ? '空回包'
        : (r.reason.length > 0 ? r.reason : 'payload 键=[' + r.keys + ']');
      this.hiTrace = (this.hiTrace.length > 0 ? this.hiTrace + ' ‖ ' : '') + 'rx 未识别：' + why +
        (t.cut ? '；TLV 尾部被截断（分帧没收全）' : '');
      L.log('E', 'hiChain parse fail ' + this.hiTrace + '\n' + t.tree(1) + '  hex ' + L.hexAll(t.serialize()));
      this.onAuthRequired('HiChain 响应无法识别 → ' + why);
      return;
    }
    this.hiTrace = (this.hiTrace.length > 0 ? this.hiTrace + ' ‖ ' : '') +
      'step' + r.step + '(err=' + r.errorCode + ')';
    L.i('hiChain rx keys=' + r.keys + (r.reason.length > 0 ? ' reason=' + r.reason : ''));
    // 按 1.3 的取法：手表的 HiChain peerAuthId 就是它的 UDID（64 位十六进制 ASCII 串），
    // 优先于 sha256(SN+MAC) 的本地推算。
    if (r.step === 1 && r.peerAuthId !== undefined && r.peerAuthId.length > 0) {
      const pid = U.str(r.peerAuthId).trim().toUpperCase();
      this.applyUdid(WatchLink.SRC_HICHAIN, 'HiChain peerAuthId', pid);
      if (this.udid === pid && this.udidFrom === 'HiChain peerAuthId') {
        const rec0 = new DeviceRecord();
        rec0.mac = this.addr;
        rec0.name = this.name.length > 0 ? this.name : 'HUAWEI Watch';
        rec0.udid = pid;
        Store.upsertDevice(rec0);
      }
    }
    L.i('hiChain rx step=' + r.step + ' err=' + r.errorCode +
      ' peerId=' + L.hex(r.peerAuthId, 32) + ' salt=' + L.hex(r.isoSalt, 16) +
      ' token=' + L.hex(r.token, 32) + ' nonce=' + L.hex(r.nonce, 16) +
      ' encToken=' + L.hex(r.encAuthToken, 48));
    if (r.errorCode !== 0) {
      const sess = this.hi;
      const why = r.reason.length > 0 ? r.reason : '错误码 ' + r.errorCode;
      this.hiTrace += '；手表拒绝，' + why;
      L.w('hiChain rejected step=' + r.step + ' code=' + r.errorCode + ' reason=' + r.reason +
        ' keys=' + r.keys);
      if (sess !== undefined && sess.op === 2) {
        // 已入组鉴权（op=2）被设备组直接拒绝：本地那份密钥多半已经作废（最常见是手表侧的组关系
        // 被官方运动健康改写）。继续拿它重连只会每次撞同一个错误，清掉后改走完整配对（手表端显示 PIN）。
        Store.putSecret(this.addr, '');
        this.secretKey = undefined;
        this.pinCode = undefined;
        this.pinRequested = false;
        L.w('group error on op=2, stored secret dropped, restart pairing with PIN');
        this.requestPin();
        return;
      }
      this.onAuthRequired('手表端拒绝了本工具的配对请求（' + why + '）。手机上装有官方「华为运动健康」时，' +
        '手表的设备组可能被它独占，先在运动健康里断开这台手表再重连；不要在手表上解除配对，那会清空手表数据。');
      return;
    }
    const s = this.hi;
    if (s === undefined) {
      this.onAuthRequired('HiChain 会话已失效，请重连');
      return;
    }
    let out: Tlv | undefined = undefined;
    if (r.step === 1) {
      if (!(await HiChain.handleStepOne(s, r))) {
        L.e('hiChain step1 verify fail op=' + s.op + ' psk=' + L.hex(s.psk, 32) +
          ' pin=' + L.hex(s.pinCode, 16) + ' saved=' + L.hex(s.savedSecretKey, 32));
        const miss: string[] = [];
        if (r.isoSalt === undefined) {
          miss.push('isoSalt');
        }
        if (r.peerAuthId === undefined) {
          miss.push('peerAuthId');
        }
        if (r.token === undefined) {
          miss.push('token');
        }
        this.hiTrace += miss.length > 0 ? '；step1 字段不是十六进制:' + miss.join('|')
          : (s.psk === undefined ? '；step1 缺少 PIN/本地密钥' : '；step1 token 不匹配（PIN 或密钥错）');
        if (s.op === 2) {
          // 本地存的密钥已失效（历史版本曾把返回密钥写回）：清掉后按新配对重来
          Store.putSecret(this.addr, '');
          this.secretKey = undefined;
          this.pinCode = undefined;
          this.pinRequested = false;
          L.w('stored secret rejected, restart pairing with PIN');
          this.requestPin();
          return;
        }
        this.onAuthRequired('配对 PIN 或密钥不正确');
        return;
      }
      this.hiTrace += '；step1 通过';
      L.i('hiChain step1 ok psk=' + L.hex(s.psk, 32));
      out = await HiChain.stepTwo(s);
    } else if (r.step === 2) {
      if (!(await HiChain.handleStepTwo(s, r))) {
        L.e('hiChain step2 verify fail got=' + L.hex(r.token, 16) + ' psk=' + L.hex(s.psk, 32));
        this.hiTrace += '；step2 校验失败';
        this.onAuthRequired('HiChain 第二步校验失败');
        return;
      }
      this.hiTrace += '；step2 通过';
      L.i('hiChain step2 ok');
      await HiChain.ensureSessionKey(s);
      L.i('hiChain sessionKey=' + L.hex(s.sessionKey, 32));
      out = await HiChain.stepThree(s);
      L.i('hiChain step3 sent challenge=' + L.hex(s.challenge, 16));
    } else if (r.step === 3) {
      L.i('hiChain step3 rx key=' + L.hex(s.sessionKey, 32) + ' challenge=' + L.hex(s.challenge, 16) +
        ' nonce=' + L.hex(r.nonce, 16) + ' ct=' + L.hex(r.encAuthToken, 64));
      if (!(await HiChain.handleStepThree(s, r))) {
        L.e('hiChain step3 decrypt fail diag=' + HiAuth.lastDiag);
        this.hiTrace += '；step3 会话密钥解密失败（4 种组合都不对）';
        this.onAuthRequired('HiChain 会话密钥解密失败');
        return;
      }
      this.hiTrace += '；step3 通过';
      L.i('hiChain step3 ok saved=' + L.hex(s.savedSecretKey, 48) + ' diag=' + HiAuth.lastDiag);
      if (s.savedSecretKey !== undefined) {
        this.secretKey = s.savedSecretKey;
        Store.putSecret(this.addr, U.hex(s.savedSecretKey));
      }
      out = await HiChain.stepFour(s, 4);
    } else if (r.step === 4) {
      if (s.op === 1) {
        // 绑定期先配对，再用保存的密钥做一次认证
        this.hiTrace += '；绑定阶段结束，转 op=2 认证';
        this.startHiChain(false);
        return;
      }
      const finalKey = await HiChain.finalReturnKey(s);
      if (finalKey !== undefined) {
        // 只用于本次会话的事务加密；**不要持久化**。
        // 安卓 authStore 里存的是 step3 解出的 savedSecretKey，用它做下次 op2 的 base。
        // 之前把返回密钥写回存储，导致下次连接 op2 step1 校验必失败。
        this.secretKey = finalKey;
      }
      this.hiTrace = 'HiChain 握手完成 op=2';
      this.completeAuth();
      return;
    }
    if (out === undefined) {
      this.hiTrace += '；第 ' + r.step + ' 步无法生成回包';
      this.onAuthRequired('HiChain 握手中断，请重连');
      return;
    }
    this.hiTrace += '；已发第 ' + (r.step + 1) + ' 步';
    this.send(1, 40, out);
  }

  private completeAuth(): void {
    if (this.ready) {
      return;
    }
    // 鉴权完成 → 之后所有命令都要套 0x7C 事务信封，否则设备统一回 127=100010
    this.transactionCrypted = this.secretKey !== undefined;
    L.i('auth complete transactionCrypted=' + this.transactionCrypted +
      ' key=' + L.hex(this.secretKey, 32));
    this.ready = true;
    this.onState('已连接 ' + this.name);
    this.postAuthInit();
  }

  /** 鉴权后的初始化：产品信息、校时、电量、支持的服务、应用/表盘列表 */
  private postAuthInit(): void {
    if (this.postInited) {
      return;
    }
    this.postInited = true;
    const pi = new Tlv();
    const tags: number[] = [1, 2, 7, 9, 10, 17, 18, 22, 26, 29, 30, 31, 32, 33, 34, 35];
    for (const tag of tags) {
      pi.putEmpty(tag);
    }
    this.send(1, 7, pi);
    const now = Math.floor(Date.now() / 1000);
    this.send(1, 5, new Tlv().putInt(1, now).put(2, new Uint8Array([this.tzHour(), this.tzMinute()])));
    this.send(1, 8, new Tlv().putEmpty(1));
    // 与安卓 KNOWN_SUPPORTED_SERVICES 一致
    const services = new Uint8Array([2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
      23, 24, 25, 26, 27, 29, 32, 34, 35, 36, 37, 38, 39, 42, 43, 45, 46, 48, 50, 51, 52, 53]);
    this.send(1, 2, new Tlv().put(1, services));
    // 37/4 + 37/13 查询可用空间（对齐安卓 requestNativeStatus）
    this.send(37, 4, new Tlv().putEmpty(1).putEmpty(2).putEmpty(3));
    this.send(37, 13, new Tlv().putEmpty(1).putEmpty(2).putEmpty(3).putEmpty(4).putEmpty(5));
    this.requestAppList();
    setTimeout(() => this.requestFaceList(), 400);
    // 旧固件可能不回能力查询，超时后直接进入协议就绪，避免列表一直等不到
    this.chainGuard = setTimeout(() => {
      this.chainGuard = -1;
      if (!this.protoReady) {
        this.protocolReady('capability chain timeout');
      }
    }, 2500);
  }

  // ---------------- 配对收尾链 ----------------
  // 安卓顺序：1/2 支持服务 → 1/3 支持命令 → 1/55 扩展能力 → 26/5 华为账号
  //          → 1/49 设置相关 → 1/48 协议同意 → 1/63 反向能力 → 1/62 设备状态
  //          → 1/18 活动类型 → 1/61 穿戴状态 → 1/53 连接状态 → 就绪

  private clearChainTimer(): void {
    if (this.chainTimer !== -1) {
      clearTimeout(this.chainTimer);
      this.chainTimer = -1;
    }
  }

  /** 每步最多等 1.5s，超时继续下一步，对齐安卓 postPairingFinalizationFallback */
  private chainWait(next: () => void): void {
    this.clearChainTimer();
    this.chainTimer = setTimeout(() => {
      this.chainTimer = -1;
      next();
    }, 1500);
  }

  private handleSupportedServices(t: Tlv): void {
    const bmp = t.first(2);
    if (bmp === undefined) {
      // 手表没给位图，直接按全量能力表上报
      const out = new Tlv();
      WatchLink.addCmds(out, 1);
      this.send(1, 3, new Tlv().put(129, out.serialize()));
      return;
    }
    const out = new Tlv();
    WatchLink.addCmds(out, 1);
    const n = Math.min(bmp.length, WatchLink.SVC_LIST.length);
    for (let i = 0; i < n; i++) {
      if (bmp[i] !== 0) {
        WatchLink.addCmds(out, WatchLink.SVC_LIST[i]);
      }
    }
    this.send(1, 3, new Tlv().put(129, out.serialize()));
  }

  private handleSupportedCommands(t: Tlv): void {
    this.supExpand = WatchLink.supports(t, 1, 55);
    this.supSetting = WatchLink.supports(t, 1, 49);
    this.supAgree = WatchLink.supports(t, 1, 48);
    this.supReverse = WatchLink.supports(t, 1, 63);
    this.supActivity = WatchLink.supports(t, 1, 18);
    this.supConnect = WatchLink.supports(t, 1, 53);
    this.supAccount = WatchLink.supports(t, 26, 5) && WatchLink.supports(t, 26, 6);
    this.sendExpand();
  }

  private sendExpand(): void {
    if (!this.supExpand) {
      this.sendAccount();
      return;
    }
    this.send(1, 55, new Tlv().putEmpty(1));
    this.chainWait(() => this.sendAccount());
  }

  private handleExpand(t: Tlv): void {
    const cap = t.first(1);
    if (cap !== undefined) {
      this.multiDevice = WatchLink.bit(cap, 109);
      this.accountOpt = WatchLink.bit(cap, 172);
    }
    this.clearChainTimer();
    this.sendAccount();
  }

  private sendAccount(): void {
    if (!this.supAccount) {
      this.sendSetting();
      return;
    }
    // 这里必须是用户填的华为账号，不能是本地 HiChain 身份串（32 位 hex），
    // 否则手表判定「华为账号不同」。
    const acc = Store.account(this.addr).trim();
    const t = new Tlv();
    if (acc.length === 0) {
      t.putByte(1, 0);
    } else {
      t.putStr(1, acc);
    }
    // tag3 只在设备支持「账号配对优化(bit172)」时才带
    if (this.accountOpt) {
      t.putByte(3, 1);
    }
    L.i('account send acc=' + (acc.length === 0 ? '(empty)' : acc) + ' opt=' + this.accountOpt);
    this.send(26, 5, t);
    this.chainWait(() => this.sendSetting());
  }

  private handleAccount(t: Tlv): void {
    const r = t.firstByte(2, -1);
    if (r === 0) {
      this.onState('手表已接受华为账号');
    }
    this.clearChainTimer();
    this.sendSetting();
  }

  private sendSetting(): void {
    if (!this.supSetting) {
      this.sendAgree();
      return;
    }
    const t = new Tlv();
    for (let i = 1; i <= 6; i++) {
      t.putEmpty(i);
    }
    this.send(1, 49, t);
    this.chainWait(() => this.sendAgree());
  }

  private handleSetting(t: Tlv): void {
    this.clearChainTimer();
    this.sendAgree();
  }

  /** 三条协议同意：service 1 / command 48，结构对齐安卓 HuaweiAuthProtocol.acceptAgreements */
  private sendAgree(): void {
    if (!this.supAgree) {
      this.sendReverse();
      return;
    }
    const now = Date.now().toString();
    const names: string[] = ['software_update_service_statement', 'device_information_management',
      'user_license_agreement'];
    const inner = new Tlv();
    for (const n of names) {
      const one = new Tlv().putStr(3, n).putByte(4, 1).putStr(5, '20230508-20230508-0-0').putStr(6, now);
      inner.put(130, one.serialize());
    }
    this.send(1, 48, new Tlv().put(129, inner.serialize()));
    this.chainWait(() => this.sendReverse());
  }

  private handleAgree(t: Tlv): void {
    this.clearChainTimer();
    this.sendReverse();
  }

  private sendReverse(): void {
    if (!this.supReverse) {
      this.sendSetup();
      return;
    }
    this.send(1, 63, new Tlv().put(1, new Uint8Array([0xfd, 0xf7, 0x73, 0x7a])));
    this.chainWait(() => this.sendSetup());
  }

  private handleReverse(t: Tlv): void {
    this.clearChainTimer();
    this.sendSetup();
  }

  private sendSetup(): void {
    if (!this.multiDevice) {
      this.sendActivity();
      return;
    }
    const dn = this.name.length > 0 ? this.name : 'HUAWEI Watch';
    this.send(1, 62, new Tlv().putByte(1, 1).putStr(2, dn).putByte(3, 0));
    this.chainWait(() => this.sendActivity());
  }

  private handleSetup(t: Tlv): void {
    this.clearChainTimer();
    this.sendActivity();
  }

  private sendActivity(): void {
    if (!this.supActivity) {
      this.sendWear();
      return;
    }
    this.send(1, 18, new Tlv().putEmpty(1));
    this.chainWait(() => this.sendWear());
  }

  private handleActivity(t: Tlv): void {
    this.clearChainTimer();
    this.sendWear();
  }

  private sendWear(): void {
    if (!this.multiDevice) {
      this.sendConnect();
      return;
    }
    this.send(1, 61, new Tlv().putEmpty(1));
    this.chainWait(() => this.sendConnect());
  }

  private handleWear(t: Tlv): void {
    this.clearChainTimer();
    this.sendConnect();
  }

  private sendConnect(): void {
    if (!this.supConnect) {
      this.protocolReady('connect status unsupported');
      return;
    }
    // 设备会周期性推送 1/61，别每次都重发 1/53
    if (this.connectStatusSent) {
      this.protocolReady('connect status already sent');
      return;
    }
    this.connectStatusSent = true;
    this.send(1, 53, new Tlv().putByte(1, 1));
    this.chainWait(() => this.protocolReady('connect status request timeout'));
  }

  private handleConnect(t: Tlv): void {
    this.clearChainTimer();
    this.protocolReady('connect status acknowledged');
  }

  /** 协议真正就绪：先发表盘参数上下文，再拉表盘/应用列表与设备状态 */
  private protocolReady(reason: string): void {
    if (this.protoReady) {
      return;
    }
    this.protoReady = true;
    this.clearChainTimer();
    if (this.chainGuard !== -1) {
      clearTimeout(this.chainGuard);
      this.chainGuard = -1;
    }
    // 安卓 markNativeProtocolReady：0x27/0x01 参数在前，0x27/0x02 列表在后
    this.send(39, 1, new Tlv().putEmpty(1).putEmpty(2).putEmpty(3).putEmpty(4).putEmpty(5)
      .putEmpty(0x14).putEmpty(0x15));
    setTimeout(() => this.requestFaceList(), 300);
    this.requestAppList();
    if (reason.length > 0) {
      this.onState('协议就绪（' + reason + '）');
    }
  }

  private tzHour(): number {
    const off = -new Date().getTimezoneOffset() / 60;
    if (off < 0) {
      return (Math.floor(-off) + 128) & 0xff;
    }
    return Math.floor(off) & 0xff;
  }

  private tzMinute(): number {
    const off = -new Date().getTimezoneOffset();
    return Math.floor((off / 60 % 1) * 60) & 0xff;
  }

  // ---------------- 列表 ----------------
  requestAppList(): void {
    if (!this.connected) {
      return;
    }
    this.send(42, 3, new Tlv().putEmpty(129));
  }

  requestFaceList(mode?: number): void {
    if (!this.connected) {
      return;
    }
    const m = mode === undefined ? 3 : mode;
    const tx = this.repl;
    const waiting = tx !== undefined && tx.waitingPreList && !tx.state.terminal();
    if (waiting && m !== 2) {
      // 替换事务正在等 tag6=2 的前置列表：此刻插一个 tag6=3 的普通列表，
      // 回包会先占掉 faceListMode，前置校验就永远等不到（安卓用管理队列串行避免抢跑）。
      L.w('face list 3 skipped: replacement waiting for pre-list');
      return;
    }
    // 安卓两套取值：普通列表 tag6=3；**替换法前置列表固定 tag6=2**
    // （NativeHuaweiWatchBackend 里 27/02 的两处调用）。之前替换流程误用了 3，
    // 手表回的是普通列表模型，替换事务拿不到该模型下的槽位信息，行为跟原版不一致。
    this.faceListMode = m;
    this.send(39, 2, new Tlv().putEmpty(1).putByte(6, m));
  }

  /** 中文系统按 LANGUAGE_CHINESE=2 请求，否则按 LANGUAGE_OTHER=1 */
  private langCode(): number {
    try {
      const lang: string = i18n.System.getSystemLanguage();
      if (lang.indexOf('zh') === 0) {
        return 2;
      }
    } catch (e) {
      // 取不到语言时按其它语言处理
    }
    return 1;
  }

  /** 对应安卓 requestWatchfaceNames：39/6，tag130 内每个 tag131 携带一个表盘文件名 */
  private requestFaceNames(): void {
    if (!this.connected || this.faces.length === 0) {
      return;
    }
    const inner = new Tlv();
    for (const f of this.faces) {
      // 长编号不是常规资源 ID，发给手表只会换来一屏读不懂的错误名（安卓 listedKeys 同样排除）
      if (f.extId) {
        continue;
      }
      const file = WatchfaceReplace.resourceIdOf(f.identifier);
      inner.put(131, new Tlv().putStr(4, file).serialize());
    }
    this.faceNamesSent = true;
    this.send(39, 6, new Tlv().putByte(1, this.langCode()).put(130, inner.serialize()));
  }

  private handleFaceNames(t: Tlv): void {
    const objs = t.objects(130, 131);
    if (objs.length === 0) {
      return;
    }
    const names = new Map<string, string>();
    for (const o of objs) {
      const file = o.firstString(4);
      const label = o.firstString(5);
      if (file.length > 0 && label.length > 0) {
        names.set(file, label);
      }
    }
    if (names.size === 0) {
      return;
    }
    let changed = false;
    names.forEach((label: string, id: string) => {
      const old = this.faceNames.get(id);
      if (old === undefined || old !== label) {
        this.faceNames.set(id, label);
        changed = true;
      }
    });
    for (const f of this.faces) {
      const label = this.faceNames.get(WatchfaceReplace.resourceIdOf(f.identifier));
      if (label !== undefined && label.length > 0 && label !== f.title) {
        f.title = label;
        changed = true;
      }
    }
    if (changed) {
      this.onLists();
    }
  }

  private handleAppList(t: Tlv): void {
    const items: WatchItem[] = [];
    for (const o of t.objects(129, 130)) {
      const name = o.firstString(3);
      const ver = o.firstString(4);
      const size = o.firstAsInteger(5, 0);
      const pkg = o.firstString(6);
      const vcode = o.firstAsInteger(9, 0);
      const type = o.firstByte(13, -1);
      if (name.length === 0 && pkg.length === 0) {
        continue;
      }
      const w = new WatchItem();
      w.type = 1;
      w.identifier = name.length > 0 ? name : pkg;
      w.title = pkg.length > 0 ? pkg : w.identifier;
      w.version = ver;
      const parts: string[] = [];
      if (size > 0) {
        parts.push(U.humanSize(size));
      }
      if (vcode > 0) {
        parts.push('versionCode ' + vcode);
      }
      if (type >= 0) {
        parts.push('type ' + type);
      }
      w.details = parts.join(' · ');
      items.push(w);
    }
    this.apps = items;
    this.appCount = items.length;
    this.onLists();
  }

  /**
   * 表盘来源记忆（按设备分开存）。
   *
   * ★ 为什么需要：这块表的固件在 0x27/0x02 里**不给出厂预置打 PRESET(0x02) 位**，
   * 预置槽和普通第三方槽报回来的 type 都是 0x04（可删除）——所以光看标志位必然把
   * 预置当普通表盘（相册/视频表盘另说，它们带 0x10/0x20，能被认出来）。
   * 固件愿意把它当什么，只有真发一次 0x27/0x03 才见分晓（预置回 100014 / need=0），
   * 于是把结论记下来：
   *   own    = 本 App 传上去的 ID → 一定是第三方表盘，替换法优先选它；
   *   reject = 被固件拒过改写的 ID → 之后一律标「预置表盘」并置灰，不再让人白试一次。
   */
  private static joinMemo(set: Set<string>): string {
    let s = '';
    for (const v of set) {
      if (s.length > 0) {
        s += ',';
      }
      s += v;
    }
    return s;
  }

  private static readMemo(s: string): Set<string> {
    const out = new Set<string>();
    if (s.length === 0) {
      return out;
    }
    for (const p of s.split(',')) {
      if (p.length > 0) {
        out.add(p);
      }
    }
    return out;
  }

  private loadFaceMemo(): void {
    const a = Store.norm(this.addr);
    if (this.faceMemoAddr === a) {
      return;
    }
    this.faceMemoAddr = a;
    this.faceOwn = WatchLink.readMemo(Store.cfgGet('face_own_' + a, ''));
    this.faceReject = WatchLink.readMemo(Store.cfgGet('face_reject_' + a, ''));
    L.i('face memo load addr=' + a + ' own=' + this.faceOwn.size + ' reject=' + this.faceReject.size);
  }

  private memoAdd(which: string, id: string): void {
    if (id.length === 0) {
      return;
    }
    this.loadFaceMemo();
    const set = which === 'own' ? this.faceOwn : this.faceReject;
    if (set.has(id)) {
      return;
    }
    set.add(id);
    Store.cfgPut('face_' + which + '_' + Store.norm(this.addr), WatchLink.joinMemo(set));
    L.i('face memo add ' + which + ' id=' + id);
  }

  /** 误判解除：用户确认这块表盘不是预置的（例如表盘市场下载的第三方表盘） */
  unmarkFaceRejected(item: WatchItem): void {
    const id = WatchfaceReplace.resourceIdOf(item.identifier);
    if (id.length === 0) {
      return;
    }
    this.loadFaceMemo();
    if (!this.faceReject.has(id)) {
      return;
    }
    this.faceReject.delete(id);
    Store.cfgPut('face_reject_' + Store.norm(this.addr), WatchLink.joinMemo(this.faceReject));
    item.rejected = false;
    item.kind = WatchfaceReplace.kind(item);
    L.i('face memo clear reject id=' + id);
  }

  private handleFaceList(t: Tlv): void {
    const items: WatchItem[] = [];
    this.loadFaceMemo();
    const rows = t.objects(129, 130);
    // 1.2.2：先按归一化 ID 数一遍，重复的只锁那几行（替换 / 启用 / 删除都定不了目标），
    // 不再因为个别歧义行就把整份列表降级成只读。
    const keyCount = new Map<string, number>();
    for (const o of rows) {
      const raw = o.firstString(3);
      if (raw.length === 0) {
        continue;
      }
      const k = WatchfaceReplace.resourceKey(raw);
      keyCount.set(k, keyCount.get(k) === undefined ? 1 : (keyCount.get(k) as number) + 1);
    }
    let rowCount = 0;
    for (const o of rows) {
      const idField = o.first(3);
      const id = o.firstString(3);
      if (id.length === 0) {
        continue;
      }
      rowCount++;
      const verField = o.first(4);
      const ver = o.firstString(4);
      const flags = o.firstByte(5, 0);
      // 安卓 firstPresentInteger(6,8,9) 拿的是**字节数**（sizeBytes），不是 versionCode；
      // 之前按 versionCode 显示，界面上每个表盘都挂着一串看不出意义的数字。
      let size = o.firstAsInteger(6, 0);
      if (size === 0) {
        size = o.firstAsInteger(8, 0);
      }
      if (size === 0) {
        size = o.firstAsInteger(9, 0);
      }
      const w = new WatchItem();
      w.type = 2;
      // watchfaceFullFileName：版本为空时不能留一个尾下划线，否则 resourceIdOf/split 会错位
      w.identifier = ver.length > 0 ? id + '_' + ver : id;
      w.title = id;
      w.version = ver;
      w.current = (flags & 1) !== 0;
      w.preset = ((flags >> 1) & 1) !== 0;
      // tag5 缺失时不能当 0 用（0 会被读成「普通表盘」），标 -1 让判定直接否掉
      w.rawType = o.contains(5) ? flags : -1;
      w.expandType = o.contains(7) ? o.firstByte(7, 0) : -1;
      w.size = size;
      w.mine = this.faceOwn.has(id);
      w.rejected = this.faceReject.has(id);
      w.resId = id;
      // 1.2.1：WATCH 4 Pro 一类设备的列表会回 65~92 字节的长编号，只允许「启用」，
      // 不能拿去替换 / 删除（安卓 Wire.extendedListId 同条件）
      w.extId = WatchfaceReplace.extendedId(idField === undefined ? 0 : idField.length,
        id, w.rawType, w.expandType, ver);
      // 1.2.2：tag4 存在但长度 0，是固件明确给了「空版本」，不是缺字段——保留空值，不填默认
      w.emptyVer = verField !== undefined && verField.length === 0 && ver.length === 0 &&
        w.rawType >= 0 && /^[0-9]{1,11}$/.test(id);
      w.ambiguous = (keyCount.get(WatchfaceReplace.resourceKey(id)) as number) > 1;
      w.kind = WatchfaceReplace.kind(w);
      w.status = WatchfaceReplace.flagsLabel(w);
      const det: string[] = [];
      // 原始 type 位直接摊出来：排查「为什么这块表盘被当成普通表盘」全靠它
      if (w.rawType < 0) {
        det.push('type 未读到');
      } else {
        det.push('type 0x' + (flags & 0xff).toString(16));
      }
      if (w.status.length > 0) {
        det.push(w.status);
      }
      if (w.mine) {
        det.push('本工具传的');
      }
      if (size > 0) {
        det.push(U.humanSize(size));
      }
      if (w.expandType > 0) {
        det.push('expandedType ' + w.expandType);
      }
      w.details = det.join(' · ');
      // 与安卓 handleWatchfaceList 同款逐条日志，抓 hilog 就能看清每块表盘的原始 type 位
      L.i('face item id=' + WatchfaceReplace.diagnosticId(w) + ' ver=' + ver + ' rawType=0x' +
        (w.rawType < 0 ? 'none' : flags.toString(16)) +
        ' expand=' + w.expandType + ' size=' + size + ' kind=' + w.kind +
        ' mine=' + w.mine + ' rejected=' + w.rejected + ' ext=' + w.extId + ' emptyVer=' + w.emptyVer +
        ' ambiguous=' + w.ambiguous +
        ' strict=' + WatchfaceReplace.isReplaceable(w) + ' (' + WatchfaceReplace.describe(w) + ')');
      items.push(w);
    }
    if (keyCount.size !== rowCount) {
      L.w('face list duplicate resource ids: rows=' + rowCount + ' distinct=' + keyCount.size);
    }
    const tx00 = this.repl;
    if (items.length === 0 && !t.contains(129) && tx00 !== undefined && tx00.waitingPreList) {
      // 安卓同款：空回包不算列表，但替换事务不能一直挂着等
      tx00.waitingPreList = false;
      this.failRepl('手表返回的表盘列表为空，无法确认替换槽，请刷新后重试');
      return;
    }
    if (this.faceListMode === 2) {
      // 替换法前置列表：只给替换事务用，绝不写进 UI 列表
      this.replFaces = items;
      const tx0 = this.repl;
      if (tx0 !== undefined && !tx0.state.terminal() && tx0.waitingPreList) {
        tx0.waitingPreList = false;
        const problem = this.checkPreList(tx0, items);
        if (problem.length > 0) {
          this.failRepl(problem);
          return;
        }
        this.sendReplaceOp(tx0);
      }
      return;
    }
    let named = false;
    for (const f of items) {
      const label = this.faceNames.get(WatchfaceReplace.resourceIdOf(f.identifier));
      if (label !== undefined && label.length > 0) {
        f.title = label;
        named = true;
      }
    }
    this.faces = items;
    this.faceCount = items.length;
    this.onLists();
    // 列表刷新会把 title 重置成资源 ID；缓存里没有的名字要再问一次手表（30s 冷却防抖）
    if (items.length > 0 && (!named || items.length > this.faceNames.size) &&
      Date.now() - this.faceNamesAt > 30000) {
      this.faceNamesAt = Date.now();
      setTimeout(() => this.requestFaceNames(), 300);
    }
    const tx = this.repl;
    if (tx !== undefined && !tx.state.terminal()) {
      if (tx.waitingPreList) {
        tx.waitingPreList = false;
        const problem = this.checkPreList(tx, items);
        if (problem.length > 0) {
          this.failRepl(problem);
          return;
        }
        this.sendReplaceOp(tx);
        return;
      }
      // 安卓 onList(faces, generation, ownQuery)：只有「后置 0x27/0x03 之后自己拉的那份」
      // 才算数，否则界面上一次普通刷新回来的旧列表就能把事务判成成功/失败。
      tx.state.onList(items, tx.waitingList);
      tx.waitingList = false;
      if (tx.state.phase === ReplacePhase.LISTED) {
        this.succeedRepl();
      }
    }
  }

  private async handleProductInfo(t: Tlv): Promise<void> {
    let dump = '';
    for (const e of t.entries) {
      const txt = U.str(e.value);
      const printable = txt.length > 0 && /^[\x20-\x7e]+$/.test(txt);
      dump += (dump.length > 0 ? ' ' : '') + e.tag + '=' + e.value.length +
        (printable ? ':"' + txt + '"' : ':' + L.hex(e.value, 80));
    }
    this.prodDump = dump.length > 4000 ? dump.substring(0, 4000) : dump;
    // 摘要行之外，完整内容进运行日志（树 + 每个标签的原始字节）
    L.pkt('productInfo tags=[' + t.tags().join(',') + ']\n' + t.tree(1));
    const sn9 = t.firstString(9).trim();
    // 对齐安卓：tag9 有就用 tag9，没有就沿用这台表已存的序列号
    if (sn9.length > 0) {
      this.serial = sn9;
    }
    this.model = t.firstString(10);
    const dn = t.firstString(17);
    if (dn.length > 0) {
      this.name = dn;
    }
    // UDID 候选列表（按可信度排序，applyUdid 只采纳更可信的）：
    //   设备自报 deviceSn（在 handlePacket 里收） > sha256(SN+1/51 tag9) > HiChain peerAuthId
    //   > sha256(SN+1/7 tag34) > sha256(SN+连接地址) > 本地记录
    // GT 6 实测：tag9 才是安卓 buildUid 用的配对地址，tag34 自报的地址第 2 字节偏 1，
    // 用 tag34 / 连接地址算出来的 UDID 签 Profile 会装完回滚。
    if (this.serial.length > 0) {
      const sn = this.serial.trim().toUpperCase();
      const selfMac = WatchLink.cleanMac(t.firstString(34));
      const connMac = WatchLink.cleanMac(this.addr);
      const cands: MacCand[] = [];
      if (this.peerMac.length === 12) {
        cands.push(new MacCand(WatchLink.SRC_151, 'sha256(SN+1/51 tag9)', this.peerMac));
      }
      if (selfMac.length === 12) {
        cands.push(new MacCand(WatchLink.SRC_TAG34, 'sha256(SN+1/7 tag34)', selfMac));
      }
      if (connMac.length === 12) {
        cands.push(new MacCand(WatchLink.SRC_ADDR, 'sha256(SN+conn addr)', connMac));
      }
      for (const c of cands) {
        const digest = await Crypto.sha256(U.utf8(sn + c.mac));
        L.i('udid 候选[' + c.from + '] mac=' + c.mac + ' → ' + U.hex(digest).toUpperCase());
        this.applyUdid(c.rank, c.from, U.hex(digest).toUpperCase());
      }
      L.i('udid sn=' + sn + ' 采用[' + (this.udidFrom.length > 0 ? this.udidFrom : '无') + '] ' + this.udid +
        ' peerMac=' + (this.peerMac.length > 0 ? this.peerMac : '(none)') +
        ' selfMac=' + (selfMac.length > 0 ? selfMac : '(none)') + ' addr=' + this.addr);
      if (this.udid.length === 0) {
        L.w('udid 没有任何可用来源：1/51 tag9、1/7 tag34、连接地址都拿不到');
      }
    }
    const rec = new DeviceRecord();
    rec.mac = this.addr;
    rec.name = this.name.length > 0 ? this.name : (this.model.length > 0 ? this.model : 'HUAWEI Watch');
    rec.udid = this.udid;
    rec.serial = this.serial;
    Store.upsertDevice(rec);
    Store.setLastDevice(this.addr, rec.name);
  }

  // ---------------- 删除 / 激活 ----------------
  /**
   * 对应安卓 normalizedWatchfaceOperationFileName：
   * identifier 已经是 name_version 就直接用，否则补一个 _version。
   */
  private faceOpFileName(item: WatchItem): string {
    if (item.identifier.indexOf('_') >= 0 || item.version.length === 0) {
      return item.identifier;
    }
    return item.identifier + '_' + item.version;
  }

  /** 对应安卓 watchfaceOperationTlv：tag1=资源 ID、tag2=版本、tag3=操作 */
  private sendFaceOp(name: string, version: string, op: number): void {
    this.faceOpId = name;
    this.faceOpVer = version;
    this.send(39, 3, new Tlv().putStr(1, name).putStr(2, version).putByte(3, op));
  }

  /** name_version 形式的载荷名入口（直装、替换事务用的都是拼好的名字） */
  private sendFaceOpFile(fileName: string, op: number): void {
    const cut = fileName.indexOf('_');
    this.sendFaceOp(cut <= 0 ? fileName : fileName.substring(0, cut),
      cut <= 0 ? '' : fileName.substring(cut + 1), op);
  }

  deleteItem(item: WatchItem): void {
    if (item.type === 1) {
      this.send(42, 1, new Tlv().putByte(1, 1).putStr(2, item.identifier));
    } else {
      this.faceOp = 2;
      this.faceOpName = this.faceOpFileName(item);
      this.faceOpRetry = 0;
      // 长编号里带下划线，不能再从拼出来的文件名反拆，直接用列表观察到的原值
      this.sendFaceOp(WatchfaceReplace.idOf(item), item.version, 2);
    }
  }

  /** 表盘激活：39/3 tag3=1，之后手表会回 39/3 结果并刷新列表 */
  activateItem(item: WatchItem): void {
    if (item.type !== 2) {
      return;
    }
    this.faceOp = 1;
    this.faceOpName = this.faceOpFileName(item);
    this.faceOpRetry = 0;
    this.sendFaceOp(WatchfaceReplace.idOf(item), item.version, 1);
  }

  // ---------------- 文件上传 ----------------
  async installFile(path: string, fileName: string, isFace: boolean): Promise<void> {
    const stat = fs.statSync(path);
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const buf = new Uint8Array(stat.size);
    fs.readSync(file.fd, buf.buffer, { offset: 0, length: stat.size });
    fs.closeSync(file);
    return this.installBytes(buf, fileName, isFace ? 1 : 6);
  }

  /** 以字节数组发起一次 0x28 文件传输，Promise 在收到最终结果时结束 */
  private installBytes(buf: Uint8Array, fileName: string, fileType: number): Promise<void> {
    this.uploadPayload = buf;
    this.uploadName = fileName;
    this.uploadType = fileType;
    this.uploadOffset = 0;
    this.uploadParamsReady = false;
    this.uploadCounter = 0;
    this.uploadRetry = 0;
    this.onInstall(0, '已准备安装包（' + buf.length + ' 字节）');
    const t = new Tlv().putStr(1, fileName).putInt(2, buf.length).putByte(3, fileType);
    if (fileType === 1 && fileName.indexOf('_') > 0) {
      const cut = fileName.indexOf('_');
      t.putStr(5, fileName.substring(0, cut));
      t.putStr(6, fileName.substring(cut + 1));
    }
    this.uploadRegTlv = t;
    this.activateInstall = false;
    return new Promise<void>((resolve: () => void) => {
      this.installResolve = resolve;
      this.send(40, 2, t);
      this.resetInstallTimer();
    });
  }

  /**
   * 传输彻底结束（成功或失败）后回收 Promise/定时器。
   * 替换法里 0x28 传完不等于事务结束，必须静默收尾，否则 120s 兜底定时器
   * 会冒出一句「手表长时间没有响应」，把还在等应用上报的事务判成失败。
   */
  private endUploadQuiet(): void {
    this.uploadPayload = undefined;
    if (this.installTimer !== -1) {
      clearTimeout(this.installTimer);
      this.installTimer = -1;
    }
    const r = this.installResolve;
    this.installResolve = undefined;
    if (r !== undefined) {
      r();
    }
  }

  /**
   * 对应安卓 activateExistingWatchfaceUpload：表盘已在手表上（预置 / 之前传过），
   * 不再重复传文件，直接发 0x27/0x03(op=1) 启用它。
   */
  private activateExistingFace(fileName: string): void {
    this.onInstall(99, '表盘已在手表上，直接启用…');
    this.endUploadQuiet();
    this.faceOp = 1;
    this.faceOpName = fileName;
    this.faceOpRetry = 0;
    this.activateInstall = true;
    this.sendFaceOpFile(fileName, 1);
  }

  /** 每收到一次上传相关报文就续期，避免大包传输被固定超时误判 */
  private resetInstallTimer(): void {
    if (this.installTimer !== -1) {
      clearTimeout(this.installTimer);
    }
    this.installTimer = setTimeout(() => {
      this.installTimer = -1;
      if (this.installResolve !== undefined) {
        this.finishInstall(false, '手表长时间没有响应，请重连后重试');
      }
    }, 120000);
  }

  /**
   * 传输类失败的统一出口。
   * 替换事务还挂着时必须先回收事务（failRepl → dropRepl → endUploadQuiet），
   * 否则 90s 兜底定时器又补一句「手表长时间没有响应」。
   */
  private failUpload(msg: string, why?: string): void {
    const tx = this.repl;
    if (tx !== undefined && tx.uploading) {
      tx.state.fail(why === undefined ? 'UPLOAD_FAILED' : why);
      this.failRepl(msg);
      return;
    }
    this.finishInstall(false, msg);
  }

  private finishInstall(ok: boolean, msg: string): void {
    this.uploadPayload = undefined;
    this.uploadRegTlv = undefined;
    this.activateInstall = false;
    if (this.installTimer !== -1) {
      clearTimeout(this.installTimer);
      this.installTimer = -1;
    }
    this.onInstallDone(ok, msg);
    const r = this.installResolve;
    this.installResolve = undefined;
    if (r !== undefined) {
      r();
    }
  }

  /**
   * 42/2 是固件播报应用状态的通知（102=安装完成 105=删除完成 104=进行中）。
   * 以前收到只管重拉列表，GT 6 这种「图标冒出来又自己消失」的回滚就完全没有痕迹。
   */
  private noteAppStatus(st: number, t: Tlv): void {
    const label = st === 102 ? '102 安装完成'
      : (st === 105 ? '105 删除完成' : (st === 104 ? '104 处理中' : 'st' + st));
    const dump = L.hex(t.serialize(), 40);
    L.pkt('42/2 app status ' + label + '\n' + t.tree(1));
    const line = (st < 0 ? '空' : label) + '{' + dump + '}';
    this.appStatusTrace = (this.appStatusTrace.length > 0 ? this.appStatusTrace + ' ‖ ' : '') + line;
    if (this.appStatusTrace.length > 420) {
      this.appStatusTrace = this.appStatusTrace.substring(this.appStatusTrace.length - 420);
    }
  }

  private async handleUpload(p: Packet): Promise<void> {
    const cid = p.commandId;
    if (this.uploadPayload === undefined) {
      return;
    }
    this.resetInstallTimer();
    const payload = this.uploadPayload;
    if (cid === 2) {
      const r = p.tlv.firstAsInteger(127, 0);
      if (r !== 0 && r !== 100000) {
        const tx = this.repl;
        const replacing = tx !== undefined && tx.uploading;
        // 安卓 activateExistingWatchfaceUpload：表盘已存在（预置/传过同一块）时固件回 100008/140008，
        // 这不是失败 —— 直接发 0x27/0x03(op=1) 把手上那份启用即可。
        // 之前这里一律报「手表拒绝安装包（140008）」，于是手表上本来就有的预置表盘
        // 被当成一个全新第三方表盘硬塞，永远装不上。
        if (WatchfaceReplace.existsCode(r) && this.uploadType === 1 && !replacing) {
          this.activateExistingFace(this.uploadName);
          return;
        }
        if (WatchfaceReplace.busyCode(r) && this.uploadRetry === 0) {
          // 安卓 recoverAfter100004：先等 800ms 原样重发一次
          this.uploadRetry++;
          this.onInstall(0, '手表表盘服务正忙，正在重试…');
          setTimeout(() => {
            if (this.uploadPayload !== undefined && this.uploadRegTlv !== undefined) {
              this.send(40, 2, this.uploadRegTlv);
            }
          }, 800);
          return;
        }
        this.failUpload(this.uploadType === 1 ? WatchfaceReplace.errorText(r) : ('手表拒绝安装包（' + r + '）'),
          'REGISTER_REJECTED(' + r + ')');
        return;
      }
      return;
    }
    if (cid === 3) {
      this.uploadFileId = p.tlv.firstByte(1, 0);
      const hash = await Crypto.sha256(payload);
      this.send(40, 3, new Tlv().putByte(1, this.uploadFileId).put(3, hash));
      return;
    }
    if (cid === 4) {
      this.uploadFileId = p.tlv.firstByte(1, this.uploadFileId);
      this.uploadUnit = p.tlv.firstAsInteger(5, 0);
      this.uploadMaxApply = p.tlv.firstAsInteger(6, 0);
      this.uploadNoEnc = p.tlv.firstByte(9, 0) === 1;
      this.uploadParamsReady = true;
      if (!this.uploadNoEnc && this.secretKey === undefined) {
        this.failUpload('手表要求加密传输，但当前会话没有可用密钥，请重新连接后重试', 'NO_SESSION_KEY');
        return;
      }
      const ack = new Tlv().putInt(127, 100000).putByte(1, this.uploadFileId);
      if (this.uploadNoEnc) {
        ack.putByte(9, 1);
      }
      this.send(40, 4, ack);
      this.onInstall(0, '手表已接受安装包，开始传输');
      return;
    }
    if (cid === 5) {
      const off = p.tlv.firstAsInteger(2, 0);
      let size = p.tlv.firstAsInteger(3, 0);
      if (this.uploadMaxApply > 0 && size > this.uploadMaxApply) {
        size = this.uploadMaxApply;
      }
      this.uploadOffset = Math.max(0, Math.min(payload.length, off));
      const chunk = Math.max(0, Math.min(size, payload.length - this.uploadOffset));
      const pct = payload.length === 0 ? 0 : Math.round(this.uploadOffset * 100 / payload.length);
      this.onInstall(pct, '正在传输 ' + pct + '%');
      if (this.repl !== undefined && this.repl.uploading) {
        this.repl.state.onNativeProgress(pct);
      }
      if (chunk <= 0) {
        this.failUpload('手表请求了空数据块', 'EMPTY_CHUNK_REQUEST');
        return;
      }
      if (this.uploadUnit <= 0) {
        this.uploadUnit = 4096;
      }
      const frames = await this.chunkFrames(payload, this.uploadOffset, chunk, this.uploadUnit);
      if (frames.length === 0) {
        this.failUpload('无法生成传输数据块', 'CHUNK_BUILD_FAILED');
        return;
      }
      for (const f of frames) {
        this.write(f);
      }
      return;
    }
    if (cid === 6) {
      // 每块数据的确认，非 0/100000 表示手表拒收
      const r = p.tlv.firstAsInteger(127, 0);
      if (r !== 0 && r !== 100000) {
        this.failUpload((this.uploadType === 1 ? '表盘数据被手表拒收：' : '手表拒绝数据块：') +
          WatchfaceReplace.errorText(r), 'CHUNK_REJECTED(' + r + ')');
      }
      return;
    }
    if (cid === 7) {
      this.send(40, 7, new Tlv().putInt(127, 100000).putByte(1, this.uploadFileId));
      const tx = this.repl;
      if (tx !== undefined && tx.uploading) {
        tx.uploading = false;
        tx.uploadDone = true;
        tx.state.onNativeResult(1);
        // 文件传完只是替换事务的一半：后面还要等 0x27/0x05 上报 + 后置 0x27/0x03。
        // 必须静默回收这次 0x28 的 Promise/兜底定时器，否则 120s 后会冒一句
        // 「手表长时间没有响应」，把还在等上报的事务直接判死。
        this.endUploadQuiet();
        if (tx.state.phase === ReplacePhase.LISTED) {
          this.succeedRepl();
        } else {
          this.onInstall(100, '表盘文件已传完，等手表应用');
          setTimeout(() => {
            if (this.repl === tx && !tx.state.terminal()) {
              this.requestFaceList();
            }
          }, 1500);
        }
        return;
      }
      this.onInstall(100, '传输完成，手表正在安装');
      if (this.uploadType === 1) {
        // 传成功的表盘必然是第三方表盘，记下来给替换法当首选目标
        this.memoAdd('own', WatchfaceReplace.resourceIdOf(this.uploadName));
      }
      this.finishInstall(true, this.uploadType === 6 ? '安装完成' : '表盘已传输，请在手表上确认');
      // 传的是表盘就得刷表盘列表，之前一律刷应用列表，装完表盘界面还是旧的
      setTimeout(() => {
        if (this.uploadType === 1) {
          this.requestFaceList();
        } else {
          this.requestAppList();
        }
      }, 1500);
      return;
    }
    if (cid === 8) {
      const r = p.tlv.firstAsInteger(127, 0);
      this.failUpload((this.uploadType === 1 ? '表盘文件传输失败：' : '手表返回错误：') +
        WatchfaceReplace.errorText(r), 'UPLOAD_DEVICE_ERROR(' + r + ')');
    }
  }

  private async chunkFrames(payload: Uint8Array, offset: number, size: number, unit: number): Promise<Uint8Array[]> {
    const out: Uint8Array[] = [];
    const end = Math.min(payload.length, offset + size);
    let i = offset;
    let seq = 0;
    while (i < end) {
      const n = Math.min(unit, end - i);
      const head = new Uint8Array(6 + n);
      head[0] = this.uploadFileId & 0xff;
      head[1] = seq & 0xff;
      head[2] = (i >> 24) & 0xff;
      head[3] = (i >> 16) & 0xff;
      head[4] = (i >> 8) & 0xff;
      head[5] = i & 0xff;
      head.set(payload.slice(i, i + n), 6);
      if (this.uploadNoEnc) {
        const frames = Proto.frames(40, 6, head, this.sliceSize);
        for (const f of frames) {
          out.push(f);
        }
      } else {
        const enc = await this.encryptChunk(head);
        if (enc === undefined) {
          return [];
        }
        const frames = Proto.frames(40, 6, enc, this.sliceSize);
        for (const f of frames) {
          out.push(f);
        }
      }
      i += n;
      seq++;
    }
    return out;
  }

  /** 加密分块：TLV 124=文件类型 125=事务 IV 126=密文（对应安卓 encryptedChunkFrames） */
  private async encryptChunk(data: Uint8Array): Promise<Uint8Array | undefined> {
    if (this.secretKey === undefined) {
      return undefined;
    }
    const gcm = this.encryptMethod === 1 || this.deviceSupportType === 4;
    const iv = new Uint8Array(16);
    iv.set(Crypto.rand(12), 0);
    if (this.deviceSupportType !== 4) {
      this.uploadCounter = this.uploadCounter === 0xffffffff ? 1 : this.uploadCounter + 1;
      iv[12] = (this.uploadCounter >> 24) & 0xff;
      iv[13] = (this.uploadCounter >> 16) & 0xff;
      iv[14] = (this.uploadCounter >> 8) & 0xff;
      iv[15] = this.uploadCounter & 0xff;
    }
    const key = this.secretKey;
    const t = new Tlv().putByte(124, 1).put(125, iv);
    const v: Uint8Array = gcm
      ? await Crypto.aesGcmEncrypt(key, iv, data, new Uint8Array(0))
      : await Crypto.aesCbcEncrypt(key, iv, data);
    t.put(126, v);
    return t.serialize();
  }

  // ---------------- 表盘替换法（鸿蒙 6.0.0.32+） ----------------
  /** 发起一次表盘替换：target 为手表上现有普通表盘，payload 为解包后的 watchface.bin */
  async startFaceReplace(target: WatchItem, payloadPath: string, sourceName: string): Promise<void> {
    if (!this.ready) {
      throw new Error('手表连接未就绪');
    }
    if (this.repl !== undefined && !this.repl.state.terminal()) {
      throw new Error('已有表盘替换任务在进行中');
    }
    if (this.uploadPayload !== undefined) {
      throw new Error('正在传输另一个安装包，请等它结束');
    }
    if (!WatchfaceReplace.isReplaceable(target)) {
      throw new Error('该表盘不能作为替换目标：' + WatchfaceReplace.describe(target));
    }
    const resourceId = WatchfaceReplace.idOf(target);
    const baseline = target.version;
    if (resourceId.length === 0 || baseline.length === 0) {
      throw new Error('目标表盘缺少资源 ID 或版本号（version 为空的槽不能替换，请先刷新列表）');
    }
    const next = WatchfaceReplace.nextVersion(baseline);
    if (next.length === 0) {
      throw new Error('无法从版本 ' + baseline + ' 推导新版本号');
    }
    const stat = fs.statSync(payloadPath);
    const file = fs.openSync(payloadPath, fs.OpenMode.READ_ONLY);
    const payload = new Uint8Array(stat.size);
    fs.readSync(file.fd, payload.buffer, { offset: 0, length: stat.size });
    fs.closeSync(file);

    L.i('REPLACE enter target=' + target.identifier + ' id=' + resourceId + ' baseline=' + baseline +
      ' next=' + next + ' rawType=0x' + target.rawType.toString(16) + ' expand=' + target.expandType +
      ' kind=' + target.kind + ' bytes=' + payload.length + ' src=' + sourceName);
    const tx = new FaceTx(new FaceReplaceState(resourceId, baseline, next), payload, sourceName);
    tx.waitingPreList = true;
    this.repl = tx;
    this.replFaces = [];
    this.activateInstall = false;
    this.onInstall(0, '正在获取手表表盘列表…');
    if (this.replTimer >= 0) {
      clearTimeout(this.replTimer);
    }
    this.replTimer = setTimeout(() => {
      const cur = this.repl;
      if (cur === tx && !tx.state.terminal()) {
        tx.state.timeout();
        this.failRepl('等待手表响应超时，请重连后重试');
      }
    }, 90000);
    // 替换法前置列表：tag6=2（安卓 NativeHuaweiWatchBackend:460 同款）
    this.requestFaceList(2);
  }

  private checkPreList(tx: FaceTx, faces: WatchItem[]): string {
    let count = 0;
    let found: WatchItem | undefined = undefined;
    const key = WatchfaceReplace.resourceKey(tx.state.id);
    for (const f of faces) {
      if (WatchfaceReplace.resourceKey(WatchfaceReplace.idOf(f)) === key) {
        count++;
        found = f;
      }
    }
    if (count === 0) {
      return '手表当前列表里找不到该表盘（可能已被更换或删除），请刷新后重试';
    }
    if (count > 1) {
      return '手表列表里该表盘 ID 重复，无法确定替换目标，请刷新后重试';
    }
    if (found === undefined) {
      return '手表列表读取异常，请刷新后重试';
    }
    if (found.version !== tx.state.baseline) {
      return '表盘版本已变化（' + tx.state.baseline + ' → ' + found.version + '），请刷新后重试';
    }
    // 安卓 VersionPolicy.next：加一得到的新版本如果已经在表上，传上去只会得到歧义条目，直接停
    for (const f of faces) {
      if (WatchfaceReplace.resourceKey(WatchfaceReplace.idOf(f)) === key && f.version === tx.state.version) {
        return '手表上已存在同 ID 的版本 ' + tx.state.version + '，无法再用它做替换，请刷新后重试';
      }
    }
    if (!WatchfaceReplace.isReplaceable(found)) {
      return '该表盘当前状态不允许替换：' + WatchfaceReplace.describe(found);
    }
    return '';
  }

  private sendReplaceOp(tx: FaceTx): void {
    if (this.repl !== tx || tx.state.terminal()) {
      return;
    }
    const fileName = WatchfaceReplace.replacementFileName(tx.state.id, tx.state.version);
    this.onInstall(0, '正在申请替换表盘槽…');
    L.i('REPLACE TX 27/03 file=' + fileName);
    this.sendFaceOpFile(fileName, 1);
  }

  private handleFaceOperation(t: Tlv): void {
    const tx = this.repl;
    if (tx === undefined || tx.state.terminal()) {
      // 普通删除 / 激活：按结果提示并刷新列表
      const r = t.firstAsInteger(127, 0);
      const op = this.faceOp;
      const activating = this.activateInstall;
      if (r === 0 || r === 100000) {
        this.activateInstall = false;
        this.faceOpRetry = 0;
        if (activating) {
          this.onInstall(100, '表盘已在手表上，已启用');
          this.finishInstall(true, '表盘已启用（手表上本来就有）');
        } else {
          this.onState(op === 2 ? '表盘已删除' : (op === 1 ? '已切换当前表盘' : '手表已收到表盘操作请求'));
        }
        setTimeout(() => this.requestFaceList(), 2500);
      } else if (WatchfaceReplace.busyCode(r) && this.faceOpRetry === 0 && this.faceOpName.length > 0) {
        // 安卓 recoverAfter100004：第一次先等 800ms 原样重发，别直接报失败
        this.faceOpRetry++;
        this.onState('手表表盘服务正忙，正在重试…');
        const op2 = this.faceOp;
        const id2 = this.faceOpId;
        const ver2 = this.faceOpVer;
        setTimeout(() => {
          if (this.connected && id2.length > 0) {
            this.sendFaceOp(id2, ver2, op2);
          }
        }, 800);
        return;
      } else {
        this.activateInstall = false;
        this.faceOpRetry = 0;
        this.lastError = WatchfaceReplace.errorText(r);
        this.onState('表盘操作失败：' + WatchfaceReplace.errorText(r));
        if (activating) {
          this.finishInstall(false, WatchfaceReplace.errorText(r));
        }
      }
      this.faceOp = 0;
      return;
    }
    const echoId = t.firstString(1);
    const echoVer = t.firstString(2);
    if (echoId.length > 0 && !(echoId === tx.state.id && echoVer === tx.state.version)) {
      return;
    }
    const err: number | undefined = t.contains(127) ? t.firstAsInteger(127, 0) : undefined;
    const need: number | undefined = t.contains(4) ? t.firstAsInteger(4, 0) : undefined;
    L.i('REPLACE RX 27/03 error=' + (err === undefined ? 'none' : err) + ' need=' +
      (need === undefined ? 'none' : need) + ' echo=' + echoId + '/' + echoVer);
    const action = tx.state.onOperationResponse(err, need);
    if (tx.state.phase === ReplacePhase.NO_TRANSFER) {
      // 固件说「不用传新文件」= 拒绝改写这个槽，记下 ID，下次直接标成预置表盘
      this.memoAdd('reject', tx.state.id);
      this.failRepl('手表不接受这个表盘槽的替换（need=0）：这就是出厂预置表盘。' +
        '请改选列表里标「第三方表盘」或 ✓ 的那块');
      return;
    }
    if (tx.state.phase === ReplacePhase.FAILED) {
      if (err !== undefined && (err === 100014 || err === 140014)) {
        this.memoAdd('reject', tx.state.id);
      }
      this.failRepl('替换被拒绝：' + (err === undefined ? tx.state.reason : WatchfaceReplace.errorText(err)));
      return;
    }
    if (action === ReplaceAction.UPLOAD) {
      tx.uploading = true;
      this.onInstall(0, '手表已接受替换请求，开始传输表盘文件…');
      const name = WatchfaceReplace.replacementFileName(tx.state.id, tx.state.version);
      this.installBytes(tx.payload, name, 1);
      return;
    }
    if (action === ReplaceAction.QUERY) {
      tx.waitingList = true;
      // 安卓 POST_WATCHFACE_OPERATION_REFRESH_DELAY_MS = 6000：
      // 后置操作回包后固件要几秒才把新版本登记进列表，早拉只会拿到旧数据、误判失败
      setTimeout(() => this.requestFaceList(3), 6000);
    }
  }

  private handleFaceReport(t: Tlv): void {
    let name = t.firstString(1);
    const ver = t.firstString(2);
    const type = t.firstAsInteger(3, 0);
    if (name.length === 0) {
      return;
    }
    if (ver.length > 0) {
      name = name + '_' + ver;
    }
    const tx = this.repl;
    if (tx === undefined || tx.state.terminal()) {
      // 普通路径：先回「已收到」，再判断这次上报到底关不关心
      const cut = name.indexOf('_');
      if (!t.contains(127) || t.firstAsInteger(127, 0) === 100000) {
        this.send(39, 5, new Tlv().putStr(1, cut > 0 ? name.substring(0, cut) : name)
          .putStr(2, cut > 0 ? name.substring(cut + 1) : '').putInt(127, 100000));
      }
      // 安卓 handleWatchfaceConfirm 的 z：只有 awaitingWatchfaceInstallsByAddress 里
      // 有同名会话，这份上报才算装完的凭证。普通新增表盘在 0x28 传完时已经给过结论，
      // 这里不能再报一次成功、更不能再补一次激活操作（会把手表当前表盘乱切）。
      if (!this.activateInstall || this.faceOpName !== name) {
        L.i('27/05 acknowledged without pending install: file=' + name + ' report=' + type);
        return;
      }
      if (type === 2) {
        // reportType=2：手表要求后置激活，等 0x27/0x03 的回包再定成败
        this.onInstall(98, '手表要求后置确认，正在启用…');
        this.faceOp = 1;
        this.faceOpName = name;
        this.faceOpRetry = 0;
        this.sendFaceOpFile(name, 1);
        return;
      }
      this.faceOp = 0;
      this.onInstall(100, '表盘已安装');
      this.finishInstall(true, '表盘已安装');
      setTimeout(() => this.requestFaceList(), 2500);
      return;
    }
    const err: number | undefined = t.contains(127) ? t.firstAsInteger(127, 0) : undefined;
    L.i('REPLACE RX 27/05 report=' + type + ' error=' + (err === undefined ? 'none' : err) +
      ' file=' + name);
    // 先回一个「已收到」，避免手表一直等
    if (err === undefined || err === 100000) {
      this.send(39, 5, new Tlv().putStr(1, tx.state.id).putStr(2, tx.state.version).putInt(127, 100000));
    }
    const action = tx.state.onReport(type, err);
    if (tx.state.phase === ReplacePhase.FAILED) {
      this.failRepl('表盘应用失败：' + (err === undefined ? tx.state.reason : WatchfaceReplace.errorText(err)));
      return;
    }
    if (action === ReplaceAction.ACTIVATE) {
      this.onInstall(100, '手表要求后置确认…');
      const pf = WatchfaceReplace.replacementFileName(tx.state.id, tx.state.version);
      this.sendFaceOpFile(pf, 1);
    }
  }

  private errOf(t: Tlv): number | undefined {
    return t.contains(127) ? t.firstAsInteger(127, 0) : undefined;
  }

  /** 事务结束统一清理：定时器 + 半途的 0x28 传输 + 前置/后置列表等待标记 */
  private dropRepl(tx: FaceTx | undefined): void {
    this.repl = undefined;
    if (this.replTimer >= 0) {
      clearTimeout(this.replTimer);
      this.replTimer = -1;
    }
    if (tx === undefined) {
      return;
    }
    tx.waitingPreList = false;
    tx.waitingList = false;
    if (tx.uploading) {
      tx.uploading = false;
      // 传输中途失败/取消：把这次 0x28 的 Promise 和兜底定时器一起收掉
      this.endUploadQuiet();
    }
  }

  private failRepl(msg: string): void {
    const tx = this.repl;
    const why = tx === undefined ? '' : tx.state.reason;
    this.dropRepl(tx);
    L.w('REPLACE fail ' + msg + ' reason=' + why);
    this.onInstallDone(false, why.length > 0 ? (msg + '（' + why + '）') : msg);
  }

  private succeedRepl(): void {
    const tx = this.repl;
    this.dropRepl(tx);
    L.i('REPLACE done ' + (tx === undefined ? '' : tx.state.summary()));
    if (tx !== undefined) {
      // 替换成功 = 这块槽确实是固件允许改写的普通表盘
      this.memoAdd('own', tx.state.id);
    }
    this.onInstall(100, '表盘替换完成，请在手表上确认画面');
    this.onInstallDone(true, '表盘替换完成');
    // 与安卓一致：成功后 6s 再刷一次列表（固件登记需要时间）
    setTimeout(() => this.requestFaceList(3), 6000);
  }

  cancelFaceReplace(): void {
    const tx = this.repl;
    if (tx !== undefined) {
      tx.state.cancel();
      this.dropRepl(tx);
      this.onInstallDone(false, '已取消表盘替换');
    }
  }
}
