import { U } from '../common/Util';
import { Crypto } from './Crypto';
import { Tlv } from './Protocol';

/**
 * 手表鉴权：HiChain Lite 摘要（对应安卓 HuaweiCryptoSupport.createAuthDigest）
 * 与完整 HiChain 四步握手（对应安卓 HuaweiAuthProtocol）。
 */

const DIGEST_V1: number[] = [0x70, 0xfb, 0x6c, 0x24, 0x03, 0x5f, 0xdb, 0x55, 0x2f, 0x38, 0x89, 0x8a, 0xee, 0xde, 0x3f, 0x69];
const DIGEST_V2: number[] = [0x93, 0xac, 0xde, 0xf7, 0x6a, 0xcb, 0x09, 0x85, 0x7d, 0xbf, 0xe5, 0x26, 0x1a, 0xab, 0xcd, 0x78];
const DIGEST_V3: number[] = [0x9c, 0x27, 0x63, 0xa9, 0xcc, 0xe1, 0x34, 0x76, 0x6d, 0xe3, 0xff, 0x61, 0x18, 0x20, 0x05, 0x53];

const MSG_CHALLENGE: number[] = [1, 0];
const MSG_CHALLENGE_V4: number[] = [4, 0];
const MSG_RESPONSE: number[] = [1, 16];

const AAD_EXCHANGE: string = 'hichain_iso_exchange';
const AAD_RESULT: string = 'hichain_iso_result';
const INFO_SESSION_KEY: string = 'hichain_iso_session_key';
const INFO_RETURN_KEY: string = 'hichain_return_key';
export const GROUP_ID: string = '7B0BC0CBCE474F6C238D9661C63400B797B166EA7849B3A370FC73A9A236E989';

export class AuthDigest {
  challenge: Uint8Array;
  firstKey: Uint8Array;
  expectedResponse: Uint8Array;

  constructor(challenge: Uint8Array, firstKey: Uint8Array, expectedResponse: Uint8Array) {
    this.challenge = challenge;
    this.firstKey = firstKey;
    this.expectedResponse = expectedResponse;
  }
}

function bytes(arr: number[]): Uint8Array {
  return new Uint8Array(arr);
}

export class HiAuth {
  /** 最近一次 step3 解密诊断（写入日志与诊断页） */
  static lastDiag: string = '';
  /** 最近一次 GCM 单次尝试结果（成功长度 / 异常码） */
  static lastTry: string = '';

  static digestSecret(v: number): Uint8Array {
    if (v === 1 || v === 4) {
      return bytes(DIGEST_V1);
    }
    if (v === 2) {
      return bytes(DIGEST_V2);
    }
    return bytes(DIGEST_V3);
  }

  private static msg(kind: number, v4: boolean): Uint8Array {
    if (kind === 0) {
      return bytes(v4 ? MSG_CHALLENGE_V4 : MSG_CHALLENGE);
    }
    return bytes(MSG_RESPONSE);
  }

  /** computeDigest：64 字节 = HMAC(inner, nonceBlock) || inner */
  private static async computeDigest(version: number, message: Uint8Array, nonceBlock: Uint8Array): Promise<Uint8Array> {
    const secret = HiAuth.digestSecret(version);
    const inner = await Crypto.hmac(U.cat(secret, message), nonceBlock);
    const outer = await Crypto.hmac(inner, nonceBlock);
    return U.cat(outer, inner);
  }

  /** HiChain Lite：distinct secret 由 PIN 摘要异或后再做 PBKDF2/HMAC */
  private static async computeDigestLite(version: number, alg: number, message: Uint8Array,
    pinCode: Uint8Array, nonceBlock: Uint8Array): Promise<Uint8Array> {
    const pinHash = await Crypto.sha256(U.utf8(U.hex(pinCode)));
    const secret = HiAuth.digestSecret(version);
    const mixed = new Uint8Array(secret.length);
    for (let i = 0; i < secret.length; i++) {
      mixed[i] = (pinHash[i] & 0xff) ^ (secret[i] & 0xff);
    }
    const keyBlock = U.cat(mixed, message);
    let mac: Uint8Array;
    if (alg === 1) {
      // 安卓：pbkdf2(hex(keyBlock) 作为口令, hex(nonceBlock) 的 ASCII 作为盐, 1000, 256bit)
      mac = await Crypto.pbkdf2(U.hex(keyBlock), U.utf8(U.hex(nonceBlock)), 1000, 32);
    } else {
      mac = await Crypto.hmac(keyBlock, nonceBlock);
    }
    const outer = await Crypto.hmac(mac, nonceBlock);
    return U.cat(outer, mac);
  }

  private static async digestFor(kind: number, version: number, alg: number, mode: number,
    key: Uint8Array | undefined, nonceBlock: Uint8Array): Promise<Uint8Array | undefined> {
    const message = HiAuth.msg(kind, version === 4);
    if (mode !== 2) {
      return HiAuth.computeDigest(version, message, nonceBlock);
    }
    if (key === undefined || key.length === 0) {
      return undefined;
    }
    if (version === 2) {
      // 老固件：直接 HMAC(PIN||message, nonceBlock) 拼在原串前面
      const block = U.cat(key, message);
      const mac = await Crypto.hmac(block, nonceBlock);
      return U.cat(mac, block);
    }
    return HiAuth.computeDigestLite(version, alg, message, key, nonceBlock);
  }

  /**
   * 生成鉴权摘要。mode=2 时 key 是 PIN 明文（或已保存的会话密钥）。
   * challenge 取前 32 字节，firstKey 取 32..48，expectedResponse 取响应摘要前 32 字节。
   */
  static async createAuthDigest(version: number, alg: number, mode: number, key: Uint8Array | undefined,
    serverNonce: Uint8Array, nonce: Uint8Array): Promise<AuthDigest | undefined> {
    const nonceBlock = U.cat(serverNonce, nonce);
    const ch = await HiAuth.digestFor(0, version, alg, mode, key, nonceBlock);
    const rs = await HiAuth.digestFor(1, version, alg, mode, key, nonceBlock);
    if (ch === undefined || rs === undefined || ch.length < 64 || rs.length < 32) {
      return undefined;
    }
    return new AuthDigest(ch.slice(0, 32), ch.slice(32, 48), rs.slice(0, 32));
  }
}

/** HiChain 一次握手的会话状态 */
export class HiSession {
  op: number = 1;
  requestId: number = 0;
  selfAuthId: Uint8Array = new Uint8Array(0);
  savedSecretKey: Uint8Array | undefined = undefined;
  pinCode: Uint8Array | undefined = undefined;
  seed: Uint8Array = new Uint8Array(32);
  randSelf: Uint8Array = new Uint8Array(16);
  randPeer: Uint8Array | undefined = undefined;
  authIdPeer: Uint8Array | undefined = undefined;
  psk: Uint8Array | undefined = undefined;
  sessionKey: Uint8Array | undefined = undefined;
  challenge: Uint8Array | undefined = undefined;

  constructor(op: number, requestId: number, selfAuthId: Uint8Array,
    saved: Uint8Array | undefined, pin: Uint8Array | undefined) {
    this.op = op;
    this.requestId = requestId;
    this.selfAuthId = selfAuthId;
    this.savedSecretKey = saved;
    this.pinCode = pin;
  }
}

export class HiStep {
  step: number = 0;
  errorCode: number = 0;
  isoSalt: Uint8Array | undefined = undefined;
  peerAuthId: Uint8Array | undefined = undefined;
  token: Uint8Array | undefined = undefined;
  nonce: Uint8Array | undefined = undefined;
  encAuthToken: Uint8Array | undefined = undefined;
}

interface HiPayloadIn {
  errorCode?: number;
  isoSalt?: string;
  peerAuthId?: string;
  token?: string;
  returnCodeMac?: string;
  nonce?: string;
  encAuthToken?: string;
}

interface HiRootIn {
  payload?: HiPayloadIn;
}

export class HiChain {
  /** 解析手表回包：tag4=0 正常，否则按第四步失败处理 */
  static parse(t: Tlv): HiStep | undefined {
    if (t.firstByte(4, 0) !== 0) {
      const bad = new HiStep();
      bad.step = 4;
      return bad;
    }
    const s = t.firstString(1);
    if (s.length === 0) {
      return undefined;
    }
    let root: HiRootIn;
    try {
      root = JSON.parse(s) as HiRootIn;
    } catch (e) {
      return undefined;
    }
    const p = root.payload;
    if (p === undefined) {
      return undefined;
    }
    const r = new HiStep();
    r.errorCode = p.errorCode === undefined ? 0 : p.errorCode;
    if (p.isoSalt !== undefined) {
      r.step = 1;
      r.isoSalt = U.unhex(p.isoSalt);
      r.peerAuthId = p.peerAuthId === undefined ? undefined : U.unhex(p.peerAuthId);
      r.token = p.token === undefined ? undefined : U.unhex(p.token);
      return r;
    }
    if (p.returnCodeMac !== undefined) {
      r.step = 2;
      r.token = U.unhex(p.returnCodeMac);
      return r;
    }
    if (p.encAuthToken !== undefined) {
      r.step = 3;
      r.nonce = p.nonce === undefined ? undefined : U.unhex(p.nonce);
      r.encAuthToken = U.unhex(p.encAuthToken);
      return r;
    }
    return undefined;
  }

  private static baseValue(s: HiSession, message: number, payload: string): string {
    let msg = message;
    if (s.op === 2) {
      msg = message | 16;
    }
    let v = '{"authForm":0,"payload":' + payload + ',"groupAndModuleVersion":"2.0.1","message":' + msg;
    if (s.op === 1) {
      const self = U.str(s.selfAuthId);
      v += ',"requestId":"' + s.requestId + '","groupId":"' + GROUP_ID +
        '","groupName":"health_group_name","groupOp":2,"groupType":256' +
        ',"peerDeviceId":"' + self + '","connDeviceId":"' + self +
        '","appId":"com.huawei.health","ownerName":""';
    }
    return v + '}';
  }

  private static basePayload(): string {
    return '"version":{"minVersion":"1.0.0","currentVersion":"2.0.16"}';
  }

  static stepOne(s: HiSession): Tlv {
    s.seed = Crypto.rand(32);
    s.randSelf = Crypto.rand(16);
    let payload = '{"version":{"minVersion":"1.0.0","currentVersion":"2.0.16"},' +
      '"isoSalt":"' + U.hex(s.randSelf) + '","peerAuthId":"' + U.hex(s.selfAuthId) +
      '","operationCode":' + s.op + ',"seed":"' + U.hex(s.seed) + '","peerUserType":0';
    if (s.op === 2) {
      payload += ',"pkgName":"com.huawei.devicegroupmanage","serviceType":"' + GROUP_ID + '","keyLength":32';
    }
    payload += '}';
    let value = HiChain.baseValue(s, 1, payload);
    if (s.op === 2) {
      value = value.substring(0, value.length - 1) + ',"isDeviceLevel":false}';
    }
    return HiChain.tlv(s, value);
  }

  /** 校验设备第一步回包，并保存对端随机数与 PSK */
  static async handleStepOne(s: HiSession, r: HiStep): Promise<boolean> {
    if (r.step !== 1 || r.peerAuthId === undefined || r.isoSalt === undefined || r.token === undefined) {
      return false;
    }
    s.authIdPeer = r.peerAuthId;
    s.randPeer = r.isoSalt;
    let base: Uint8Array | undefined;
    if (s.op === 1) {
      if (s.pinCode === undefined || s.pinCode.length === 0) {
        return false;
      }
      base = await Crypto.sha256(U.utf8(U.hex(s.pinCode)));
    } else {
      base = s.savedSecretKey;
    }
    if (base === undefined) {
      return false;
    }
    s.psk = await Crypto.hmac(base, s.seed);
    const data = U.catAll([s.randPeer, s.randSelf, s.selfAuthId, s.authIdPeer]);
    const expect = await Crypto.hmac(s.psk, data);
    return U.eq(expect, r.token);
  }

  static async stepTwo(s: HiSession): Promise<Tlv | undefined> {
    if (s.psk === undefined || s.randPeer === undefined || s.authIdPeer === undefined) {
      return undefined;
    }
    const data = U.catAll([s.randSelf, s.randPeer, s.authIdPeer, s.selfAuthId]);
    const tok = await Crypto.hmac(s.psk, data);
    let payload = '{"version":{"minVersion":"1.0.0","currentVersion":"2.0.16"},' +
      '"peerAuthId":"' + U.hex(s.selfAuthId) + '","token":"' + U.hex(tok) + '"}';
    let value = HiChain.baseValue(s, 2, payload);
    if (s.op === 2) {
      value = value.substring(0, value.length - 1) + ',"isDeviceLevel":false}';
    }
    return HiChain.tlv(s, value);
  }

  static async handleStepTwo(s: HiSession, r: HiStep): Promise<boolean> {
    if (r.step !== 2 || r.token === undefined || s.psk === undefined) {
      return false;
    }
    const expect = await Crypto.hmac(s.psk, new Uint8Array([0, 0, 0, 0]));
    return U.eq(expect, r.token);
  }

  static async ensureSessionKey(s: HiSession): Promise<boolean> {
    if (s.sessionKey !== undefined) {
      return true;
    }
    if (s.psk !== undefined && s.randSelf !== undefined && s.randPeer !== undefined) {
      s.sessionKey = await Crypto.hkdf(s.psk, U.cat(s.randSelf, s.randPeer), U.utf8(INFO_SESSION_KEY), 32);
      return true;
    }
    return false;
  }

  static async stepThree(s: HiSession): Promise<Tlv | undefined> {
    if (s.op !== 1) {
      return HiChain.stepFour(s, 3);
    }
    if (!(await HiChain.ensureSessionKey(s))) {
      return undefined;
    }
    const key = s.sessionKey;
    if (key === undefined) {
      return undefined;
    }
    const nonce = Crypto.rand(12);
    s.challenge = Crypto.rand(16);
    const enc = await Crypto.aesGcmEncrypt(key, nonce, s.challenge, U.utf8(AAD_EXCHANGE));
    const payload = '{"version":{"minVersion":"1.0.0","currentVersion":"2.0.16"},' +
      '"nonce":"' + U.hex(nonce) + '","encData":"' + U.hex(enc) + '"}';
    return HiChain.tlv(s, HiChain.baseValue(s, 3, payload));
  }

  static async stepFour(s: HiSession, message: number): Promise<Tlv | undefined> {
    if (!(await HiChain.ensureSessionKey(s))) {
      return undefined;
    }
    const key = s.sessionKey;
    if (key === undefined) {
      return undefined;
    }
    const nonce = Crypto.rand(12);
    const enc = await Crypto.aesGcmEncrypt(key, nonce, new Uint8Array([0, 0, 0, 0]), U.utf8(AAD_RESULT));
    const payload = '{"version":{"minVersion":"1.0.0","currentVersion":"2.0.16"},' +
      '"nonce":"' + U.hex(nonce) + '","encResult":"' + U.hex(enc) + '","operationCode":' + s.op + '}';
    return HiChain.tlv(s, HiChain.baseValue(s, message, payload));
  }

  /** 解密一次；tagPos='tail' 表示 tag 在密文尾部，'head' 表示在头部 */
  private static async decOnce(key: Uint8Array, nonce: Uint8Array, ct: Uint8Array,
    aad: Uint8Array, tagPos: string): Promise<Uint8Array | undefined> {
    if (ct.length <= 16) {
      HiAuth.lastTry = 'ct too short ' + ct.length + 'B';
      return undefined;
    }
    let blob = ct;
    if (tagPos === 'head') {
      blob = U.cat(ct.slice(16), ct.slice(0, 16));
    }
    try {
      const out = await Crypto.aesGcmDecrypt(key, nonce, blob, aad);
      HiAuth.lastTry = 'ok ' + out.length + 'B';
      return out;
    } catch (e) {
      HiAuth.lastTry = 'err ' + ((e as Error).message === undefined ? '?' : (e as Error).message);
      return undefined;
    }
  }

  static async handleStepThree(s: HiSession, r: HiStep): Promise<boolean> {
    if (r.step !== 3 || r.nonce === undefined || r.encAuthToken === undefined ||
      s.sessionKey === undefined || s.challenge === undefined) {
      HiAuth.lastDiag = 'missing field step=' + r.step +
        ' nonce=' + (r.nonce === undefined ? 0 : r.nonce.length) +
        ' ct=' + (r.encAuthToken === undefined ? 0 : r.encAuthToken.length) +
        ' key=' + (s.sessionKey === undefined ? 0 : s.sessionKey.length) +
        ' ch=' + (s.challenge === undefined ? 0 : s.challenge.length);
      return false;
    }
    const key = s.sessionKey;
    const nonce = r.nonce;
    const ct = r.encAuthToken;
    const ch = s.challenge;
    const log: string[] = [];
    // 1) 与安卓 decryptAesGcm 完全一致：GCM(ct=密文||tag, AAD=challenge)
    let p = await HiChain.decOnce(key, nonce, ct, ch, 'tail');
    log.push('tail/ch:' + HiAuth.lastTry);
    if (p !== undefined) {
      s.savedSecretKey = p;
      HiAuth.lastDiag = log.join(' ');
      return true;
    }
    // 2) tag 在头部（个别固件把 tag 前置）
    p = await HiChain.decOnce(key, nonce, ct, ch, 'head');
    log.push('head/ch:' + HiAuth.lastTry);
    if (p !== undefined) {
      s.savedSecretKey = p;
      HiAuth.lastDiag = log.join(' ');
      return true;
    }
    // 3) AAD 换成 exchange 标签 / 空 —— 只是兜底，正常应命中第 1 条
    p = await HiChain.decOnce(key, nonce, ct, U.utf8(AAD_EXCHANGE), 'tail');
    log.push('tail/exchange:' + HiAuth.lastTry);
    if (p !== undefined) {
      s.savedSecretKey = p;
      HiAuth.lastDiag = log.join(' ');
      return true;
    }
    p = await HiChain.decOnce(key, nonce, ct, new Uint8Array(0), 'tail');
    log.push('tail/empty:' + HiAuth.lastTry);
    if (p !== undefined) {
      s.savedSecretKey = p;
      HiAuth.lastDiag = log.join(' ');
      return true;
    }
    HiAuth.lastDiag = 'key=' + U.hex(key) + ' nonce=' + U.hex(nonce) + ' ch=' + U.hex(ch) +
      ' ct=' + U.hex(ct) + ' | ' + log.join(' ');
    return false;
  }

  /** 绑定完成后用会话密钥派生最终返回密钥 */
  static async finalReturnKey(s: HiSession): Promise<Uint8Array | undefined> {
    if (s.sessionKey === undefined || s.randSelf === undefined || s.randPeer === undefined) {
      return undefined;
    }
    return Crypto.hkdf(s.sessionKey, U.cat(s.randSelf, s.randPeer), U.utf8(INFO_RETURN_KEY), 32);
  }

  private static tlv(s: HiSession, value: string): Tlv {
    return new Tlv().putStr(1, value).putByte(2, s.op).put(3, U.int8(s.requestId));
  }
}
