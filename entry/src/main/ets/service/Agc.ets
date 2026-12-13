import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { Store } from './Store';
import { U } from '../common/Util';
import { L } from '../common/Log';
import { Crypto } from './Crypto';
import { P7b } from './P7b';
import { DevEcoAuth } from './DevEcoAuth';

interface AgcCred {
  client_id?: string;
  client_secret?: string;
  developer_id?: string;
}

interface AgcResp {
  ret?: AgcRet;
}

interface AgcRet {
  code?: number;
  msg?: string;
}

interface TokenResp {
  access_token?: string;
  accessToken?: string;
  expires_in?: number;
}

interface DeviceItem {
  deviceId?: string;
  id?: string;
  deviceName?: string;
  udid?: string;
  sn?: string;
}

class DeviceAddItem {
  udid: string = '';
  deviceName: string = '';
  deviceType: number = 1;

  constructor(udid: string, name: string) {
    this.udid = udid;
    this.deviceName = name;
    this.deviceType = 1;
  }
}

class DeviceAddBody {
  deviceList: DeviceAddItem[] = [];

  constructor(item: DeviceAddItem) {
    this.deviceList = [item];
  }
}

interface DeviceList {
  deviceList?: DeviceItem[];
  devices?: DeviceItem[];
}

interface CertItem {
  id?: string;
  certId?: string;
  name?: string;
  certName?: string;
  type?: number;
  certType?: number;
  expireTime?: string;
  certDownloadUrl?: string;
  certObjectId?: string;
  downloadUrl?: string;
  objectId?: string;
}

interface CertList {
  certList?: CertItem[];
  certs?: CertItem[];
}

interface AppIdItem {
  key?: string;
  value?: string;
}

interface ProjectItem {
  id?: string;
  name?: string;
}

interface UrlItem {
  newUrl?: string;
  url?: string;
}

interface ProvisionInfo {
  id?: string;
  provisionId?: string;
  provisionName?: string;
  provisionDownloadUrl?: string;
  downloadUrl?: string;
  url?: string;
  provisionFileUrl?: string;
}

/** 申请证书的单次结果 */
class CertAddResp {
  /** 云端给的证书 id，空串表示没拿到 */
  id: string = '';
  /** 业务/网络错误文案，空串表示成功 */
  err: string = '';
  /** 原始响应（截断前用于日志） */
  txt: string = '';
}

export class Agc {
  /** 内置 CSR（与 rawfile/wl_key.pem 同一对 EC 密钥，来自安卓原版） */
  static readonly CSR: string = '-----BEGIN NEW CERTIFICATE REQUEST-----\n' +
    'MIH+MIGkAgEAMBIxEDAOBgNVBAMMB2RlZmF1bHQwWTATBgcqhkjOPQIBBggqhkjO\n' +
    'PQMBBwNCAAR1VIBWnhZckS1Xr/GvhEpgr+HpSdlP48szkRw5xes+5+D2pAXts0Or\n' +
    'sXQ4Y0u/RIWqF7oF7tAtSt92rlhsGUSLoDAwLgYJKoZIhvcNAQkOMSEwHzAdBgNV\n' +
    'HQ4EFgQUIHP+3xCgek7Vv5FaHLI4sMRIpVMwCgYIKoZIzj0EAwIDSQAwRgIhAPIs\n' +
    '6WmMIQ+uLZAKEC4scBCNMXa2kZmlZcjFZo/L8S+6AiEAsbsz8jEJMXEL0SNXTAi3\n' +
    'KSHU01xBcwv1Q2Oi5zRlxos=\n' +
    '-----END NEW CERTIFICATE REQUEST-----';

  /** DevEco 通道（oauth2Token）专用路径 */
  static readonly DEV_DEVICE_LIST: string = '/api/cps/device-manage/v1/device/list?start=1&pageSize=100&encodeFlag=0';
  static readonly DEV_CERT_LIST: string = '/api/cps/harmony-cert-manage/v1/cert/list';
  static readonly DEV_CERT_ADD: string = '/api/cps/harmony-cert-manage/v1/cert/add';

  static readonly HOST_CN: string = 'https://developer.huawei.com';
  static readonly AUTH_PATH: string = '/consumer/cn/service/josp/agc/index.html#/myProject';
  static readonly BASE: string = 'https://connect-api.cloud.huawei.com';

  /** 归一化包名：只允许小写字母/数字/下划线/点，且至少含一个点 */
  static normalizeBundle(raw: string): string {
    const t = raw.trim().toLowerCase();
    if (t.length < 3 || t.length > 120) {
      return '';
    }
    if (!/^[a-z0-9_.]+$/.test(t)) {
      return '';
    }
    if (t.indexOf('.') < 0 || t.startsWith('.') || t.endsWith('.') || t.includes('..')) {
      return '';
    }
    return t;
  }

  static hasCredential(): boolean {
    return Store.hasCredential();
  }

  /**
   * 给一个软件挑**稳定且唯一**的包名（对齐安卓 AgcApi.bundleForApp）。
   *
   * 手表按 bundleName 判定是不是同一个应用：
   *   · 同一个软件每次都必须拿到同一个包名 → 重装是覆盖升级，不会出现第二个图标；
   *   · 不同软件绝不能共用包名 → 否则装 B 会把 A 顶掉（实测就是这个现象）。
   *
   * 优先级：① 本软件上次用过的（落盘）→ ② 安装包原始 bundleName → ③ 唯一兜底名
   */
  static bundleFor(appKey: string, rawBundle: string): string {
    const key = 'app_' + appKey + '_bundle';
    const saved = Store.agcGet(key, '');
    if (saved.length > 0) {
      return saved;
    }
    let want = Agc.normalizeBundle(rawBundle);
    if (want.length === 0) {
      want = 'com.wlaz.' + appKey.replace(/[^a-zA-Z0-9]/g, '').toLowerCase();
    }
    // 这个包名已经被别的软件占了 → 换一个不会撞的
    const owner = Store.agcGet('bundle_owner_' + want, '');
    if (owner.length > 0 && owner !== appKey) {
      L.w('bundle ' + want + ' 已被 ' + owner + ' 占用，为 ' + appKey + ' 换一个');
      let i = 2;
      while (Store.agcGet('bundle_owner_' + want + i, '').length > 0) {
        i++;
      }
      want = want + i;
    }
    Store.agcPut('bundle_owner_' + want, appKey);
    Store.agcPut(key, want);
    L.i('bundleFor ' + appKey + ' -> ' + want + (rawBundle.length > 0 ? '（原始 ' + rawBundle + '）' : ''));
    return want;
  }

  static logout(): void {
    Store.agcRemove('access_token');
    Store.agcRemove('token_exp');
    Store.agcRemove('client_id');
    Store.agcRemove('client_secret');
    Store.agcPut('uid', '');
  }

  /** 导入 agc-apiclient-*.json 文本；返回空串表示成功 */
  static importJson(text: string): string {
    try {
      const o = JSON.parse(text) as AgcCred;
      const id = o.client_id === undefined ? '' : o.client_id;
      const sec = o.client_secret === undefined ? '' : o.client_secret;
      if (id.length === 0 || sec.length === 0) {
        return '这不是 AGC API 密钥文件（缺 client_id / client_secret）';
      }
      Store.agcPut('client_id', id);
      Store.agcPut('client_secret', sec);
      Store.agcPut('developer_id', o.developer_id === undefined ? '' : o.developer_id);
      Store.agcRemove('access_token');
      Store.agcRemove('token_exp');
      return '';
    } catch (e) {
      return 'JSON 解析失败：' + (e as Error).message;
    }
  }

  static async token(force: boolean): Promise<string> {
    const cached = Store.agcGet('access_token', '');
    const exp = Number(Store.agcGet('token_exp', '0'));
    if (!force && cached.length > 0 && exp > Date.now() + 60000) {
      return cached;
    }
    // DevEco 模式：没有 client_id，用登录时保存的 oauth2Token；
    // 过期就靠 jwtToken 静默续期，不能让用户重新登录。
    if (Store.agcGet('client_id', '').length === 0) {
      const fresh = await DevEcoAuth.renew();
      if (fresh.length > 0) {
        return fresh;
      }
      if (cached.length > 0) {
        return cached;
      }
      throw new Error('还没有登录开发者账号（我的 → 开发者账号 → 登录 DevEco 账号）');
    }
    const body = JSON.stringify({
      grant_type: 'client_credentials',
      client_id: Store.agcGet('client_id', ''),
      client_secret: Store.agcGet('client_secret', '')
    });
    const req = http.createHttp();
    try {
      const r = await req.request(Agc.BASE + '/api/oauth2/v1/token', {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/json' },
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        readTimeout: 60000
      });
      if (r.responseCode !== 200) {
        throw new Error('取 token 失败 HTTP ' + r.responseCode);
      }
      const t = JSON.parse(r.result as string) as TokenResp;
      let tok = t.access_token === undefined ? '' : t.access_token;
      if (tok.length === 0 && t.accessToken !== undefined) {
        tok = t.accessToken;
      }
      if (tok.length === 0) {
        throw new Error('响应里没有 access_token');
      }
      const expires = t.expires_in === undefined ? 3600 : t.expires_in;
      Store.agcPut('access_token', tok);
      Store.agcPut('token_exp', String(Date.now() + (expires - 120) * 1000));
      return tok;
    } finally {
      req.destroy();
    }
  }

  private static async call(path: string, body: string, method: http.RequestMethod, retry: boolean): Promise<string> {
    const tok = await Agc.token(false);
    const req = http.createHttp();
    const dev = Store.agcGet('client_id', '').length === 0;
    const header: Record<string, string> = dev
      ? {
        'oauth2Token': tok,
        'uid': Store.agcGet('uid', ''),
        'teamId': Store.agcGet('team_id', '') || Store.agcGet('uid', ''),
        'User-Agent': 'DevEcoStudio/5.0.3 (WindowsNT)',
        'Content-Type': 'application/json'
      }
      : {
        'Authorization': 'Bearer ' + tok,
        'client_id': Store.agcGet('client_id', ''),
        'Content-Type': 'application/json'
      };
    try {
      const r = await req.request(Agc.BASE + path, {
        method: method,
        header: header,
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        readTimeout: 60000
      });
      if (r.responseCode === 401 && retry) {
        await Agc.token(true);
        return Agc.call(path, body, method, false);
      }
      if (r.responseCode !== 200) {
        throw new Error('HTTP ' + r.responseCode + ' ' + path);
      }
      return r.result as string;
    } finally {
      req.destroy();
    }
  }

  /** 在 AGC 调试设备列表里按 UDID 找 deviceId（找不到返回空串） */
  private static async findDeviceId(udid: string): Promise<string> {
    let txt = '';
    if (Agc.isDevMode()) {
      try {
        txt = await Agc.call(Agc.DEV_DEVICE_LIST, '', http.RequestMethod.GET, true);
      } catch (e) {
        L.w('dev device list fail: ' + (e as Error).message);
        txt = '';
      }
    }
    if (txt.length === 0) {
      txt = await Agc.call('/api/publish/v2/device/list', '', http.RequestMethod.GET, true);
    }
    L.i('agc device list len=' + txt.length + ' head=' + txt.substring(0, 300));
    try {
      const root = JSON.parse(txt) as Record<string, Object>;
      const list = Agc.deviceArray(root);
      L.i('agc device entries=' + list.length);
      for (const d of list) {
        const rec = d as Record<string, Object>;
        let hit = false;
        for (const k of Object.keys(rec)) {
          const v = rec[k];
          if (v === undefined || v === null) {
            continue;
          }
          const sv = String(v).replaceAll('"', '').replaceAll(':', '').trim().toUpperCase();
          if (sv === udid) {
            hit = true;
            break;
          }
        }
        if (!hit) {
          continue;
        }
        const id = d.deviceId === undefined ? d.id : d.deviceId;
        if (id !== undefined && String(id).length > 0) {
          L.i('device match id=' + String(id));
          return String(id);
        }
      }
      if (list.length > 0) {
        const first = list[0] as Record<string, Object>;
        L.i('device entry keys=' + Object.keys(first).join(','));
      }
    } catch (e) {
      L.w('agc device list parse fail');
    }
    return '';
  }

  /** 兼容 deviceList / devices / list / data.list 几种信封（实测 AGC 返回的是 list） */
  private static deviceArray(root: Record<string, Object>): DeviceItem[] {
    let v = root['list'];
    if (v === undefined) {
      v = root['deviceList'];
    }
    if (v === undefined) {
      v = root['devices'];
    }
    if (v === undefined && root['data'] !== undefined) {
      const d = root['data'] as Record<string, Object>;
      v = d['list'];
      if (v === undefined) {
        v = d['deviceList'];
      }
    }
    if (v === undefined) {
      return [];
    }
    return v as DeviceItem[];
  }

  static async ensureDevice(udid: string, name: string): Promise<string> {
    const u = udid.trim().toUpperCase();
    if (u.length === 0) {
      throw new Error('UDID 为空');
    }
    const exist = await Agc.findDeviceId(u);
    if (exist.length > 0) {
      return exist;
    }
    // 官方接口要求 {deviceList:[{udid,deviceName,deviceType}]}，不能发扁平对象，
    // 否则服务端报 addDeviceBatch.addDeviceReq.deviceList: must not be null。
    const item = new DeviceAddItem(u, name.length === 0 ? 'HUAWEI Watch' : name);
    const body = JSON.stringify(new DeviceAddBody(item));
    const created = await Agc.call('/api/publish/v2/device', body, http.RequestMethod.POST, true);
    L.i('agc add device resp=' + created.substring(0, 200));

    // 业务错误才算失败：ret.code==0 是成功，之前误判成“登记设备失败：0 success”
    let bizErr = '';
    let respId = '';
    try {
      const o = JSON.parse(created) as Record<string, Object>;
      bizErr = Agc.retError(o);
      const direct = o['deviceId'] === undefined ? o['id'] : o['deviceId'];
      if (direct !== undefined) {
        respId = String(direct);
      }
    } catch (e) {
      L.w('add device resp parse fail');
    }
    if (bizErr.length > 0) {
      throw new Error('登记设备失败：' + bizErr);
    }

    // 列表是最终一致的：刚加完可能要等一会儿才出现，轮询几次
    for (let i = 0; i < 6; i++) {
      if (i > 0) {
        await U.sleep(1200);
      }
      const id = await Agc.findDeviceId(u);
      if (id.length > 0) {
        L.i('device registered id=' + id + ' after ' + (i * 1200) + 'ms');
        return id;
      }
    }
    if (respId.length > 0) {
      L.i('device id from response=' + respId);
      return respId;
    }
    throw new Error('设备已提交登记，但在设备列表里没查到该 UDID（' + u.substring(0, 16) +
      '…）。请到 AGC 控制台设备列表确认，或稍后重试。');
  }

  /** 列出账号下的证书（DevEco 通道用 cps 接口，publish/v2 在 DevEco 模式下 404） */
  private static async listCerts(): Promise<CertItem[]> {
    let txt = '';
    if (Agc.isDevMode()) {
      try {
        txt = await Agc.call(Agc.DEV_CERT_LIST, '{}', http.RequestMethod.POST, true);
      } catch (e) {
        L.w('dev cert list fail: ' + (e as Error).message);
      }
    }
    if (txt.length === 0) {
      try {
        txt = await Agc.call('/api/publish/v2/cert/list', '', http.RequestMethod.GET, true);
      } catch (e) {
        L.w('cert list fail: ' + (e as Error).message);
        return [];
      }
    }
    L.i('agc cert list len=' + txt.length);
    try {
      const root = JSON.parse(txt) as Record<string, Object>;
      const err = Agc.retError(root);
      if (err.length > 0) {
        L.w('cert list biz error: ' + err);
        return [];
      }
      const out = Agc.certArray(root);
      // 空列表必须留下响应原文，否则「明明有证书却读不出来」这种问题只能靠猜
      if (out.length === 0) {
        L.i('cert list empty, head=' + txt.substring(0, 300));
      }
      return out;
    } catch (e) {
      L.w('cert list parse fail: ' + (e as Error).message);
    }
    return [];
  }

  /** 证书数组在各家接口里的键名不统一，逐个形状试 */
  private static certArray(root: Record<string, Object>): CertItem[] {
    const keys: string[] = ['list', 'certList', 'certificateList', 'records', 'rows', 'result'];
    const scopes: Array<Record<string, Object>> = [root];
    const d = root['data'];
    if (d !== undefined && d !== null) {
      if (Array.isArray(d)) {
        return d as CertItem[];
      }
      scopes.push(d as Record<string, Object>);
    }
    for (const s of scopes) {
      for (const k of keys) {
        const v = s[k];
        if (Array.isArray(v)) {
          return v as CertItem[];
        }
      }
    }
    return [];
  }

  /** 证书过期时间（毫秒）；读不到返回 0 当作不过期。云端可能给秒，也可能给日期串 */
  private static expireOf(c: CertItem): number {
    const raw = c.expireTime === undefined ? '' : String(c.expireTime);
    if (raw.length === 0) {
      return 0;
    }
    const n = Number(raw);
    if (!isNaN(n) && n > 0) {
      return n > 100000000000 ? n : n * 1000;
    }
    const t = Date.parse(raw);
    return isNaN(t) ? 0 : t;
  }

  /** 内置 CSR 对应的 EC 公钥点（04||X||Y，65 字节）；CSR 与 wl_key.pem 是同一对密钥 */
  private static myPoint(): Uint8Array | undefined {
    try {
      const spki = Crypto.spkiOfCsr(P7b.fromPem(Agc.CSR));
      if (spki === undefined) {
        return undefined;
      }
      const pt = Crypto.pointOfSpki(spki);
      if (pt !== undefined) {
        L.i('内置公钥点=' + U.hex(pt).substring(0, 16) + '… ' + pt.length + 'B');
      }
      return pt;
    } catch (e) {
      L.w('myPoint: ' + (e as Error).message);
      return undefined;
    }
  }

  /** 该证书（整条链取叶子）的公钥点是否与内置私钥一致 */
  private static async certMatches(c: CertItem, mine: Uint8Array): Promise<boolean> {
    try {
      const url = await Agc.certUrl(c);
      if (url.length === 0) {
        return false;
      }
      const pem = await Agc.fetchText(url);
      const re = /-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g;
      const pems: string[] = [];
      let m = re.exec(pem);
      while (m !== null) {
        pems.push(m[0]);
        m = re.exec(pem);
      }
      if (pems.length === 0) {
        return false;
      }
      const pt = Crypto.leafPointOfChain(pems);
      if (pt === undefined || pt.length !== mine.length) {
        return false;
      }
      return U.eq(pt, mine);
    } catch (e) {
      L.w('certMatches: ' + (e as Error).message);
      return false;
    }
  }

  /** 证书直链：旧通道给 certDownloadUrl，DevEco 通道只有 objectId，要换直链 */
  private static async certUrl(c: CertItem): Promise<string> {
    const direct = c.certDownloadUrl !== undefined ? c.certDownloadUrl
      : (c.downloadUrl === undefined ? '' : c.downloadUrl);
    if (direct.startsWith('http')) {
      return direct;
    }
    const oid = c.certObjectId !== undefined ? c.certObjectId
      : (c.objectId === undefined ? '' : c.objectId);
    if (oid.length === 0) {
      return '';
    }
    return await Agc.reapplyUrl(oid);
  }

  private static async fetchText(url: string): Promise<string> {
    const req = http.createHttp();
    try {
      const r = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        readTimeout: 30000
      });
      if (r.responseCode !== 200) {
        throw new Error('HTTP ' + r.responseCode);
      }
      return String(r.result);
    } finally {
      req.destroy();
    }
  }

  /** 业务错误（HTTP 200 但 ret.code/code 非 0） */
  private static retError(root: Record<string, Object>): string {
    const ret = root['ret'];
    if (ret !== undefined) {
      const r = ret as Record<string, Object>;
      const code = r['code'] === undefined ? 0 : Number(r['code']);
      if (code !== 0) {
        return r['msg'] === undefined ? ('错误码 ' + code) : String(r['msg']);
      }
    }
    const c2 = root['code'];
    if (c2 !== undefined && Number(c2) !== 0) {
      return root['msg'] === undefined ? ('错误码 ' + c2) : String(root['msg']);
    }
    return '';
  }

  /**
   * 找到/申请一张可用的调试证书，返回 certId。
   *
   * ★★ 必须选「公钥与内置私钥 wl_key.pem 配对」的那张证书！
   * AGC 账号里通常已经有一堆别人（DevEco Studio / 原版腕连）建的 type=1 调试证书，
   * 我们拿不到它们的私钥。用它们的 Profile 签出来的包，CMS 签名验不过，
   * 手表安装阶段能过、随后静默回滚——就是「图标不落地」的根因。
   * 安卓版 ensureDebugCert 就是这么做的（逐张下载证书比对 EC 公钥点），这里照抄。
   *
   * 账号里一张证书都没有、或者有一堆但没有内置那张，都走同一条路：
   * 拿内置 CSR 现申请一张（两条通道都试）；云端回「已有相同公钥的证书」也当成功处理，
   * 回列表把那张认领回来，而不是把签名整个搞失败。
   */
  static async ensureCert(): Promise<string> {
    const mine = Agc.myPoint();
    const saved = Store.agcGet('cert_id', '');
    const list = await Agc.listCerts();
    L.i('cert 账号共 ' + list.length + ' 张证书，内置公钥点=' + (mine === undefined ? 'null' : 'ok'));
    const hit = await Agc.pickCert(list, mine, saved);
    if (hit.length > 0) {
      return hit;
    }
    // 没有内置调试证书 → 自动申请一张
    const name = 'wl_dbg_' + Math.floor(Math.random() * 9000 + 1000);
    const dev = Agc.isDevMode();
    const paths: string[] = dev ? [Agc.DEV_CERT_ADD, '/api/publish/v3/cert']
      : ['/api/publish/v3/cert', Agc.DEV_CERT_ADD];
    let best = new CertAddResp();
    const errs: string[] = [];
    for (let i = 0; i < paths.length; i++) {
      const r = await Agc.addCert(paths[i], name, i === 0 ? dev : !dev);
      L.i('cert add ' + paths[i] + ' err=' + r.err + ' txt=' + r.txt.substring(0, 160));
      if (r.err.length === 0 && r.txt.length > 0) {
        best = r;
        break;
      }
      errs.push(paths[i] + '：' + (r.err.length > 0 ? r.err : '空响应'));
      if (best.err.length === 0) {
        best = r;
      }
    }
    if (best.err.length > 0) {
      // 两条通道的原文都摊出来，否则用户只能看到一句没头没尾的「签名失败」
      const detail = errs.join(' / ');
      if (Agc.sameKeyError(best.err)) {
        const claimed = await Agc.claimSameKey(mine, name);
        if (claimed.length > 0) {
          return claimed;
        }
        throw new Error('账号里已有同公钥的调试证书，但列表里认不出来。' +
          '请到 AGC 控制台 → 证书 确认可用的调试证书，或稍后重试（' + detail + '）');
      }
      if (best.err.includes('exceeds limit') || best.err.includes('204144856')) {
        throw new Error('申请调试证书失败：账号调试证书数量已达上限，请到 AGC 控制台 → 证书、APP ID 和 Profile → 证书'
          + ' 删除不用的证书后重试（' + detail + '）');
      }
      throw new Error('申请调试证书失败：' + detail);
    }
    // 优先用 add 响应里给的 certInfo.id —— 不能直接拿列表第一张！
    // 列表里混着发布证书/别人的证书，取错会报
    // "the provisionType does not match the certType"。
    let newId = best.id;
    if (newId.length === 0) {
      // 响应里没给 id：回查列表，按证书名 + type=1 精确匹配
      newId = await Agc.findCertByName(name);
    }
    if (newId.length === 0) {
      throw new Error('证书已提交申请，但拿不到证书 id：' + best.txt.substring(0, 200));
    }
    Store.agcPut('cert_id', newId);
    L.i('cert created id=' + newId + ' name=' + name);
    return newId;
  }

  /**
   * 在列表里挑内置那张：只认 type=1（调试证书）、未过期、公钥与内置私钥配对的。
   * 两轮：先看上次存下的 cert_id，再扫其余。
   */
  private static async pickCert(list: CertItem[], mine: Uint8Array | undefined, saved: string): Promise<string> {
    if (mine === undefined) {
      // 读不到内置公钥点：至少把还在列表里的老 cert_id 接着用，别白建一张占配额
      for (const c of list) {
        const id = Agc.certIdOf(c);
        if (id.length === 0 || id !== saved || Agc.certTypeOf(c) !== 1 || Agc.certExpired(c)) {
          continue;
        }
        L.i('cert 读不到内置公钥点，沿用上次那张 id=' + id);
        return id;
      }
      return '';
    }
    for (let pass = 0; pass < 2; pass++) {
      for (const c of list) {
        const id = Agc.certIdOf(c);
        if (id.length === 0) {
          continue;
        }
        // 只有调试证书(type=1)才能配调试 Profile，
        // 复用发布证书会报 the provisionType does not match the certType
        if (Agc.certTypeOf(c) !== 1) {
          continue;
        }
        if (Agc.certExpired(c)) {
          L.i('跳过已过期证书 ' + Agc.certNameOf(c) + '/' + id);
          continue;
        }
        const isSaved = saved.length > 0 && id === saved;
        if ((pass === 0) !== isSaved) {
          continue;
        }
        const nm = Agc.certNameOf(c);
        const match = await Agc.certMatches(c, mine);
        L.i('cert ' + nm + '/' + id + ' 公钥配对=' + match);
        if (!match) {
          continue;
        }
        Store.agcPut('cert_id', id);
        L.i('cert 复用配对证书 id=' + id);
        return id;
      }
    }
    L.w('cert 列表里没有与内置私钥配对的调试证书，准备新建 (' + list.length + ' 张)');
    return '';
  }

  /** 申请一张调试证书。dev=true 走 cps 通道（certType 字符串 + reqSource=IDE），false 走 SA 通道（certType 数字） */
  private static async addCert(path: string, name: string, dev: boolean): Promise<CertAddResp> {
    const out = new CertAddResp();
    const body = dev
      ? JSON.stringify({ certName: name, certType: '1', csr: Agc.CSR, reqSource: 'IDE' })
      : JSON.stringify({ certName: name, certType: 1, csr: Agc.CSR });
    let txt = '';
    try {
      txt = await Agc.call(path, body, http.RequestMethod.POST, true);
    } catch (e) {
      out.err = (e as Error).message;
      return out;
    }
    out.txt = txt;
    let root: Record<string, Object>;
    try {
      root = JSON.parse(txt) as Record<string, Object>;
    } catch (e) {
      out.err = '响应不是 JSON';
      return out;
    }
    out.err = Agc.retError(root);
    if (out.err.length > 0) {
      return out;
    }
    const ci = root['certInfo'] === undefined ? root : (root['certInfo'] as Record<string, Object>);
    const id = ci['id'] === undefined ? (ci['certId'] === undefined ? '' : String(ci['certId'])) : String(ci['id']);
    out.id = id === 'undefined' ? '' : id;
    return out;
  }

  /** 云端「账号里已有相同公钥证书」这类提示 */
  private static sameKeyError(err: string): boolean {
    return err.includes('public key') || err.includes('duplicate') || err.includes('已存在');
  }

  /**
   * 云端说已有同公钥证书：CSR 是固定的，那张必然是内置密钥建的证书，
   * 重新拉列表按公钥认领；比对不了就退一步认领名字为 wl_dbg_* 的调试证书
   * （这名字只有本 App / 原版腕连会建），最终仍有 Profile 公钥硬闸兜底。
   */
  private static async claimSameKey(mine: Uint8Array | undefined, name: string): Promise<string> {
    const again = await Agc.listCerts();
    const byKey = await Agc.pickCert(again, mine, '');
    if (byKey.length > 0) {
      return byKey;
    }
    let fallback = '';
    for (const c of again) {
      const nm = Agc.certNameOf(c);
      if (Agc.certTypeOf(c) !== 1 || Agc.certExpired(c)) {
        continue;
      }
      const id = Agc.certIdOf(c);
      if (id.length === 0) {
        continue;
      }
      if (nm === name) {
        fallback = id;
        break;
      }
      if (nm.startsWith('wl_dbg_') && fallback.length === 0) {
        fallback = id;
      }
    }
    if (fallback.length > 0) {
      Store.agcPut('cert_id', fallback);
      L.i('cert 认领同公钥内置证书 id=' + fallback);
    }
    return fallback;
  }

  /** add 响应没给 id 时按证书名回查列表 */
  private static async findCertByName(name: string): Promise<string> {
    for (const c of await Agc.listCerts()) {
      if (Agc.certTypeOf(c) === 1 && Agc.certNameOf(c) === name) {
        return Agc.certIdOf(c);
      }
    }
    return '';
  }

  private static certIdOf(c: CertItem): string {
    const id = c.id === undefined ? c.certId : c.id;
    return id === undefined ? '' : String(id);
  }

  private static certNameOf(c: CertItem): string {
    const nm = c.certName === undefined ? c.name : c.certName;
    return nm === undefined ? '' : String(nm);
  }

  /** 1=调试证书；读不到返回 -1 */
  private static certTypeOf(c: CertItem): number {
    const t = c.certType === undefined ? c.type : c.certType;
    return t === undefined ? -1 : Number(t);
  }

  private static certExpired(c: CertItem): boolean {
    const e = Agc.expireOf(c);
    return e > 0 && e < Date.now();
  }

  private static isDevMode(): boolean {
    return Store.agcGet('client_id', '').length === 0 && Store.agcGet('access_token', '').length > 0;
  }

  /** 按包名查 AGC appId */
  private static async appIdOfPackage(bundle: string): Promise<string> {
    try {
      const txt = await Agc.call('/api/publish/v2/appid-list?packageName=' + encodeURIComponent(bundle),
        '', http.RequestMethod.GET, true);
      const root = JSON.parse(txt) as Record<string, Object>;
      const arr = root['appids'];
      if (arr !== undefined) {
        const list = arr as AppIdItem[];
        for (const o of list) {
          const v = o.value === undefined ? '' : o.value;
          if (v.length > 0) {
            return v;
          }
        }
      }
    } catch (e) {
      // 查不到就创建
    }
    return '';
  }

  /** 找 hdckit 项目（固定复用，避免自动建项目触发日配额） */
  private static async pickProject(): Promise<string> {
    const saved = Store.agcGet('bound_project_id', '');
    if (saved.length > 0) {
      return saved;
    }
    try {
      const txt = await Agc.call('/api/project-service/v1/projects', '', http.RequestMethod.GET, true);
      const root = JSON.parse(txt) as Record<string, Object>;
      const arr = root['projectList'];
      if (arr !== undefined) {
        const list = arr as ProjectItem[];
        for (const p of list) {
          const name = p.name === undefined ? '' : p.name;
          const id = p.id === undefined ? '' : p.id;
          if (name === 'hdckit' && id.length > 0) {
            Store.agcPut('bound_project_id', id);
            return id;
          }
        }
        // 没有同名项目时，任何项目都不能乱建；退回第一个可用项目
        for (const p of list) {
          const id = p.id === undefined ? '' : p.id;
          if (id.length > 0) {
            Store.agcPut('bound_project_id', id);
            return id;
          }
        }
      }
    } catch (e) {
      // ignore
    }
    return '';
  }

  /** 确保包名在 AGC 下有应用实体，返回 appId（SA 通道申请 Profile 必需） */
  static async ensureApp(bundle: string, appName: string): Promise<string> {
    const key = 'appid_' + bundle;
    const saved = Store.agcGet(key, '');
    if (saved.length > 0) {
      return saved;
    }
    const existed = await Agc.appIdOfPackage(bundle);
    if (existed.length > 0) {
      Store.agcPut(key, existed);
      return existed;
    }
    const projectId = await Agc.pickProject();
    if (projectId.length === 0) {
      throw new Error('账号下没有可用项目，无法创建应用 ' + bundle + '，请先在 AGC 控制台建一个项目');
    }
    const body = JSON.stringify({
      appName: appName.length === 0 ? bundle : appName,
      packageName: bundle,
      parentType: 13,
      installationFree: 0
    });
    const txt = await Agc.call('/api/publish/v3/app?projectId=' + projectId, body, http.RequestMethod.POST, true);
    try {
      const o = JSON.parse(txt) as Record<string, Object>;
      const idv = o['appId'];
      if (idv !== undefined) {
        const id = String(idv);
        Store.agcPut(key, id);
        return id;
      }
    } catch (e) {
      // ignore
    }
    throw new Error('创建应用失败 [' + bundle + ']：' + txt.substring(0, 200));
  }

  /** 申请调试 Profile 并下载 p7b */
  static async createProfile(appId: string, certId: string, deviceId: string, bundle: string,
    provisionName: string): Promise<Uint8Array> {
    let txt = '';
    if (Agc.isDevMode()) {
      const body = JSON.stringify({
        certList: [certId],
        packageName: bundle,
        deviceList: [deviceId],
        provisionName: provisionName.length === 0 ? bundle : provisionName,
        aclPermissionList: []
      });
      txt = await Agc.call('/api/cps/provision-manage/v1/ide/test/provision/add', body, http.RequestMethod.POST, true);
    } else {
      const body = JSON.stringify({
        provisionName: provisionName.length === 0 ? bundle : provisionName,
        provisionType: 1,
        certId: certId,
        appId: appId,
        deviceIdList: [deviceId]
      });
      txt = await Agc.call('/api/publish/v3/provision', body, http.RequestMethod.POST, true);
    }
    let url = '';
    let objectId = '';
    try {
      const root = JSON.parse(txt) as Record<string, Object>;
      const info = root['provisionInfo'] === undefined ? (root['data'] === undefined ? root : root['data']) : root['provisionInfo'];
      if (info !== undefined) {
        const p = info as ProvisionInfo;
        url = p.provisionDownloadUrl === undefined ? '' : p.provisionDownloadUrl;
        if (url.length === 0 && p.downloadUrl !== undefined) {
          url = p.downloadUrl;
        }
        if (url.length === 0 && p.url !== undefined) {
          url = p.url;
        }
        objectId = p.id === undefined ? '' : p.id;
      }
      // DevEco 通道把直链放在根级 provisionFileUrl（实测返回 {"ret":...,"provisionFileUrl":...}）
      if (url.length === 0 && root['provisionFileUrl'] !== undefined) {
        url = String(root['provisionFileUrl']);
      }
      if (url.length === 0 && root['downloadUrl'] !== undefined) {
        url = String(root['downloadUrl']);
      }
      if (url.length === 0 && root['url'] !== undefined) {
        url = String(root['url']);
      }
    } catch (e) {
      // ignore
    }
    if (url.length === 0 && objectId.length > 0) {
      url = await Agc.reapplyUrl(objectId);
    }
    if (url.length === 0) {
      throw new Error('申请 Profile 失败：' + txt.substring(0, 200));
    }
    const req = http.createHttp();
    try {
      const r = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        readTimeout: 60000
      });
      if (r.responseCode !== 200) {
        throw new Error('下载 Profile 失败 HTTP ' + r.responseCode);
      }
      return new Uint8Array(r.result as ArrayBuffer);
    } finally {
      req.destroy();
    }
  }

  /** objectId → 下载直链 */
  private static async reapplyUrl(objectId: string): Promise<string> {
    if (objectId.startsWith('http')) {
      return objectId;
    }
    if (!Agc.isDevMode()) {
      return '';
    }
    try {
      const body = JSON.stringify({ sourceUrls: [objectId] });
      const txt = await Agc.call('/api/amis/app-manage/v1/objects/url/reapply', body, http.RequestMethod.POST, true);
      const root = JSON.parse(txt) as Record<string, Object>;
      const arr = root['urlsInfo'];
      if (arr !== undefined) {
        const list = arr as UrlItem[];
        for (const o of list) {
          const u = o.newUrl !== undefined ? o.newUrl : (o.url !== undefined ? o.url : '');
          if (u.length > 0) {
            return u;
          }
        }
      }
    } catch (e) {
      // ignore
    }
    return '';
  }

  /** 一站式：设备 → 证书 →（SA 通道）应用 → Profile → 下载 p7b */
  static async provision(udid: string, watchName: string, bundle: string,
    appName: string): Promise<Uint8Array> {
    if (!Agc.hasCredential()) {
      throw new Error('还没有登录开发者账号（我的 → 开发者账号 → 登录 DevEco 账号）');
    }
    const deviceId = await Agc.ensureDevice(udid, watchName);
    let appId = '';
    if (!Agc.isDevMode()) {
      appId = await Agc.ensureApp(bundle, appName);
    }
    // 证书 + Profile 一起重试一次：账号里那张内置证书可能已经被删掉/过期/换了，
    // 落盘的老 cert_id 会让 Profile 一路签错证书，最后被公钥硬闸拦下。
    // 与其把「去 AGC 控制台手动处理」甩给用户，不如清掉记录重新申请一张。
    let last: Error | undefined = undefined;
    for (let attempt = 0; attempt < 2; attempt++) {
      const certId = await Agc.ensureCert();
      const name = 'wl_' + bundle.replaceAll('.', '_') + '_' + Date.now().toString().substring(6);
      try {
        const p7b = await Agc.createProfile(appId, certId, deviceId, bundle, name);
        // 落地前的最后一道闸：Profile 里的开发证书公钥必须等于内置私钥。
        // 不等就说明选错了证书，签出来的包手表 100% 静默拒装，别浪费一次蓝牙上传。
        Agc.assertProfileKeyMatches(p7b);
        return p7b;
      } catch (e) {
        last = e as Error;
        L.w('provision 第 ' + (attempt + 1) + ' 次失败: ' + last.message);
        if (attempt === 1 || !Agc.certProblem(last.message)) {
          throw last;
        }
        Store.agcRemove('cert_id');
        L.i('provision 清掉 cert_id 重新申请证书');
      }
    }
    throw last === undefined ? new Error('申请 Profile 失败') : last;
  }

  /** 这条错误是不是「证书/Profile 选错了」这类、换个证书重跑就有救的 */
  private static certProblem(msg: string): boolean {
    return msg.includes('不配对') || msg.includes('provisionType') || msg.includes('certType')
      || msg.includes('证书') || msg.includes('certificate') || msg.includes('Profile 失败');
  }

  private static assertProfileKeyMatches(p7b: Uint8Array): void {
    try {
      const p = P7b.parse(p7b);
      // 关键字段打点：和参考包（可安装的 2048）逐项对照用
      const pick = (k: string): string => {
        const m = new RegExp('"' + k + '"\\s*:\\s*("(?:[^"\\\\]|\\\\.)*"|[0-9]+)').exec(p.json);
        return m === null ? '?' : m[1].replaceAll('"', '');
      };
      L.i('profile uuid=' + pick('uuid') + ' ver=' + pick('version-code') +
        ' issuer=' + pick('issuer') + ' apl=' + pick('apl') +
        ' appid=' + pick('app-identifier') + ' nb=' + pick('not-before') + ' na=' + pick('not-after'));
      L.i('profile devices=' + p.deviceIds.length +
        (p.deviceIds.length > 0 ? (' first=' + p.deviceIds[0].substring(0, 12) + '…') : ''));
      const mine = Agc.myPoint();
      if (mine === undefined) {
        return;
      }
      if (p.leafCertPem.length === 0) {
        L.w('profile 里没有 development-certificate，跳过公钥校验');
        return;
      }
      const spki = Crypto.spkiDer(P7b.fromPem(p.leafCertPem));
      const pt = spki === undefined ? undefined : Crypto.pointOfSpki(spki);
      if (pt !== undefined && U.eq(pt, mine)) {
        L.i('profile 证书公钥与内置私钥配对 ✓');
        return;
      }
      L.e('profile 证书公钥与内置私钥不配对！证书点=' +
        (pt === undefined ? 'null' : U.hex(pt).substring(0, 16)));
      throw new Error('申请的 Profile 用的是别人的调试证书（公钥和内置私钥不配对），' +
        '签出来的包手表会静默拒装；已自动换证书重试仍如此，请到 AGC 控制台删除该调试证书后重试。');
    } catch (e) {
      const err = e as Error;
      if (err.message.includes('不配对')) {
        throw err;
      }
      L.w('assertProfileKeyMatches: ' + err.message);
    }
  }
}
