import { socket, http } from '@kit.NetworkKit';
import { common, Want } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { Store } from './Store';
import { L } from '../common/Log';

/**
 * DevEco（华为开发者）账号登录。
 *
 * 流程与 DevEco Studio / HdcKit 完全一致，不再从网页 localStorage 里刮 token：
 *   1. 本地回环监听随机端口（127.0.0.1:0）
 *   2. 拉起系统浏览器打开授权页 .../console/DevEcoIDE/apply?port=<port>&appid=1007
 *   3. 浏览器完成授权后 POST /callback（表单 tempToken / siteId）
 *   4. GET .../authrouter/auth/api/temptoken/check?site=1&tempToken=..&appid=1007&version=4.2.0
 *      → 响应体是明文 jwtToken
 *   5. GET .../authrouter/auth/api/jwToken/check（请求头 jwtToken + refresh:true）
 *      → { status, userInfo:{ userId, name, nickName, accessToken, realName } }
 *   6. 落盘：access_token(=accessToken，用于 connect-api 的 oauth2Token 头)、jwt_token、uid
 *
 * 不再需要 AGC API Client 的 client_id / client_secret。
 */

const DEVECO_HOST: string = 'https://cn.devecostudio.huawei.com';
const AUTH_PATH: string = '/console/DevEcoIDE/apply';
const TEMP_CHECK: string = '/authrouter/auth/api/temptoken/check';
const JWT_CHECK: string = '/authrouter/auth/api/jwToken/check';
const APP_ID: string = '1007';
const VERSION: string = '4.2.0';

interface UserInfoIn {
  userId?: string;
  name?: string;
  nickName?: string;
  accessToken?: string;
  realName?: boolean;
  jwtToken?: string;
}

interface JwtCheckIn {
  status?: boolean;
  userInfo?: UserInfoIn;
  data?: UserInfoIn;
}

class CallbackReq {
  method: string = '';
  target: string = '';
  body: string = '';
}

class HttpResult {
  code: number;
  body: string;

  constructor(code: number, body: string) {
    this.code = code;
    this.body = body;
  }
}

export class DevEcoAuth {
  /** '' 未登录 / 'ing' 登录中 / 'in' 已登录 */
  static state: string = '';
  static progress: string = '';
  static lastError: string = '';
  static userName: string = '';

  private static server: socket.TCPSocketServer | undefined = undefined;
  private static conn: socket.TCPSocketConnection | undefined = undefined;
  private static port: number = 0;
  private static raw: string = '';
  private static resolver: ((msg: string) => void) | undefined = undefined;
  private static timer: number = -1;
  private static exchangeBusy: boolean = false;

  static defaultLoginUrl(): string {
    return DEVECO_HOST + AUTH_PATH;
  }

  /** 用户可改的授权页地址；留空用默认 */
  static loginBase(): string {
    const saved = Store.agcGet('login_addr', '').trim();
    return saved.length > 0 ? saved : DevEcoAuth.defaultLoginUrl();
  }

  static setLoginBase(url: string): void {
    Store.agcPut('login_addr', url.trim());
  }

  static isLoggedIn(): boolean {
    return Store.agcGet('access_token', '').length > 0 && Store.agcGet('uid', '').length > 0;
  }

  static label(): string {
    const name = Store.agcGet('user_name', '');
    if (name.length > 0) {
      return name;
    }
    const uid = Store.agcGet('uid', '');
    return uid.length > 0 ? ('UID ' + uid) : '未登录';
  }

  static logout(): void {
    Store.agcPut('access_token', '');
    Store.agcPut('jwt_token', '');
    Store.agcPut('token_exp', '0');
    Store.agcPut('uid', '');
    Store.agcPut('team_id', '');
    Store.agcPut('user_name', '');
    Store.agcRemove('client_id');
    Store.agcRemove('client_secret');
    DevEcoAuth.state = '';
    DevEcoAuth.userName = '';
  }

  /**
   * 内嵌 WebView 用的自动登录：只起本地回调服务并返回授权页 URL。
   * 页面把 Web 直接指向该 URL，授权完成后的回调会打到本机 127.0.0.1:<port>/callback，
   * 换票成功后 isLoggedIn() 变真，页面据此自动返回。
   */
  static async begin(): Promise<string> {
    if (DevEcoAuth.server === undefined) {
      const ok = await DevEcoAuth.startServer();
      if (!ok) {
        DevEcoAuth.lastError = '无法启动本地回调服务（127.0.0.1）';
        return '';
      }
    }
    let base = DevEcoAuth.loginBase();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    const sep = base.indexOf('?') >= 0 ? '&' : '?';
    const url = base + sep + 'port=' + DevEcoAuth.port + '&appid=' + APP_ID;
    L.i('deveco begin url=' + url);
    DevEcoAuth.state = 'ing';
    DevEcoAuth.lastError = '';
    if (DevEcoAuth.timer !== -1) {
      clearTimeout(DevEcoAuth.timer);
    }
    DevEcoAuth.timer = setTimeout(() => {
      DevEcoAuth.finish('等待授权超时。可关闭页面重试。');
    }, 300000);
    return url;
  }

  /** 登录主流程：起回调服务 → 开浏览器 → 等回调换票 */
  static async login(ctx: common.UIAbilityContext): Promise<string> {
    if (DevEcoAuth.exchangeBusy) {
      return '登录已在进行中';
    }
    const started = await DevEcoAuth.startServer();
    if (!started) {
      return '无法启动本地回调服务（127.0.0.1），请确认应用有网络权限';
    }
    let base = DevEcoAuth.loginBase();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    const sep = base.indexOf('?') >= 0 ? '&' : '?';
    const url = base + sep + 'port=' + DevEcoAuth.port + '&appid=' + APP_ID;
    L.i('deveco login url=' + url);
    DevEcoAuth.state = 'ing';
    DevEcoAuth.progress = '正在打开浏览器授权页…';
    DevEcoAuth.lastError = '';
    const p = new Promise<string>((resolve: (v: string) => void) => {
      DevEcoAuth.resolver = resolve;
    });
    DevEcoAuth.timer = setTimeout(() => {
      DevEcoAuth.finish('等待授权超时（3 分钟）。可复制授权链接手动在浏览器打开，或用手动填授权码。');
    }, 180000);
    const ok = await DevEcoAuth.openBrowser(ctx, url);
    if (!ok) {
      DevEcoAuth.progress = '没能自动打开浏览器，请手动打开：' + url;
    }
    return await p;
  }

  /** 浏览器没回调时的兜底：直接粘贴 tempToken（也可粘整串 xxx&siteId=1） */
  static async submitTempToken(token: string): Promise<string> {
    const t = token.trim();
    if (t.length === 0) {
      return '授权码为空';
    }
    DevEcoAuth.state = 'ing';
    DevEcoAuth.progress = '正在验证授权码…';
    const msg = await DevEcoAuth.exchange(t);
    DevEcoAuth.state = DevEcoAuth.isLoggedIn() ? 'in' : '';
    return msg;
  }

  // ---------------- 内部 ----------------

  private static async openBrowser(ctx: common.UIAbilityContext, url: string): Promise<boolean> {
    try {
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: url
      };
      await ctx.startAbility(want);
      return true;
    } catch (e) {
      L.e('open browser fail: ' + JSON.stringify(e));
      return false;
    }
  }

  private static async startServer(): Promise<boolean> {
    if (DevEcoAuth.server !== undefined) {
      return true;
    }
    try {
      const server = socket.constructTCPSocketServerInstance();
      await server.listen({ address: '127.0.0.1', port: 0, family: 1 });
      const local: socket.NetAddress = await server.getLocalAddress();
      DevEcoAuth.port = local.port === undefined ? 0 : local.port;
      if (DevEcoAuth.port <= 0) {
        await server.close();
        return false;
      }
      server.on('connect', (c: socket.TCPSocketConnection) => {
        DevEcoAuth.conn = c;
        DevEcoAuth.raw = '';
        c.on('message', (info: socket.SocketMessageInfo) => {
          const text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(info.message));
          DevEcoAuth.onData(c, text);
        });
      });
      server.on('error', (err: Error) => {
        L.e('callback server error: ' + err.message);
      });
      DevEcoAuth.server = server;
      L.i('callback server on 127.0.0.1:' + DevEcoAuth.port);
      return true;
    } catch (e) {
      L.e('start callback server fail: ' + JSON.stringify(e));
      return false;
    }
  }

  private static closeServer(): void {
    if (DevEcoAuth.timer !== -1) {
      clearTimeout(DevEcoAuth.timer);
      DevEcoAuth.timer = -1;
    }
    const s = DevEcoAuth.server;
    DevEcoAuth.server = undefined;
    DevEcoAuth.conn = undefined;
    if (s !== undefined) {
      s.close().catch((err: Error) => {
        L.w('close server: ' + err.message);
      });
    }
  }

  private static onData(c: socket.TCPSocketConnection, text: string): void {
    DevEcoAuth.raw += text;
    if (DevEcoAuth.raw.length > 65536) {
      DevEcoAuth.raw = '';
      DevEcoAuth.reply(c, 413, '<h3>请求过大</h3>');
      return;
    }
    const req = DevEcoAuth.parse(DevEcoAuth.raw);
    if (req === undefined) {
      return;
    }
    DevEcoAuth.raw = '';
    DevEcoAuth.handle(c, req);
  }

  private static parse(raw: string): CallbackReq | undefined {
    const headerEnd = raw.indexOf('\r\n\r\n');
    if (headerEnd < 0) {
      return undefined;
    }
    const head = raw.substring(0, headerEnd);
    const body = raw.substring(headerEnd + 4);
    const lines = head.split('\r\n');
    const first = lines[0].split(' ');
    if (first.length < 2) {
      return undefined;
    }
    const req = new CallbackReq();
    req.method = first[0].toUpperCase();
    req.target = first[1];
    let len = 0;
    for (const line of lines) {
      const i = line.indexOf(':');
      if (i <= 0) {
        continue;
      }
      if (line.substring(0, i).trim().toLowerCase() === 'content-length') {
        const v = Number(line.substring(i + 1).trim());
        len = Number.isNaN(v) ? 0 : v;
      }
    }
    if (req.method === 'POST' && body.length < len) {
      return undefined;
    }
    req.body = body;
    return req;
  }

  private static async httpGet(url: string, headers: string[][]): Promise<HttpResult> {
    const req = http.createHttp();
    try {
      const header: Record<string, string> = {
        'Content-Type': 'application/x-www-form-urlencoded',
        'User-Agent': 'DevEcoStudio/5.0.3 (WindowsNT)'
      };
      for (const h of headers) {
        header[h[0]] = h[1];
      }
      const r = await req.request(url, {
        method: http.RequestMethod.GET,
        header: header,
        expectDataType: http.HttpDataType.STRING,
        readTimeout: 30000,
        connectTimeout: 20000
      });
      const body = typeof r.result === 'string' ? (r.result as string) : JSON.stringify(r.result);
      return new HttpResult(r.responseCode, body);
    } finally {
      req.destroy();
    }
  }
  private static reply(c: socket.TCPSocketConnection, code: number, body: string): void {
    const enc = new util.TextEncoder();
    const bodyBytes = enc.encodeInto(body);
    const head = 'HTTP/1.1 ' + code + ' OK\r\n' +
      'Content-Type: text/html; charset=utf-8\r\n' +
      'Content-Length: ' + bodyBytes.length + '\r\n' +
      'Access-Control-Allow-Origin: *\r\n' +
      'Access-Control-Allow-Headers: *\r\n' +
      'Access-Control-Allow-Methods: GET,POST,OPTIONS\r\n' +
      'Connection: close\r\n\r\n';
    const headBytes = enc.encodeInto(head);
    const all = new Uint8Array(headBytes.length + bodyBytes.length);
    all.set(headBytes, 0);
    all.set(bodyBytes, headBytes.length);
    c.send({ data: all.buffer }).catch((err: Error) => {
      L.w('reply fail: ' + err.message);
    });
  }
  private static formValue(src: string, key: string): string {
    for (const seg of src.split('&')) {
      const i = seg.indexOf('=');
      if (i <= 0) {
        continue;
      }
      if (seg.substring(0, i) !== key) {
        continue;
      }
      const v = seg.substring(i + 1).split('+').join(' ');
      try {
        return decodeURIComponent(v).trim();
      } catch (e) {
        return v.trim();
      }
    }
    return '';
  }
  private static async exchange(tempToken: string): Promise<string> {
    if (DevEcoAuth.exchangeBusy) {
      return '正在处理上一次授权';
    }
    DevEcoAuth.exchangeBusy = true;
    try {
      const tokenOnly = tempToken.indexOf('&') >= 0 ? tempToken.substring(0, tempToken.indexOf('&')) : tempToken;
      const tempUrl = DEVECO_HOST + TEMP_CHECK + '?site=1&tempToken=' + encodeURIComponent(tokenOnly) +
        '&appid=' + APP_ID + '&version=' + VERSION;
      const r1 = await DevEcoAuth.httpGet(tempUrl, []);
      L.i('temptoken HTTP ' + r1.code + ' len=' + r1.body.length);
      if (r1.code !== 200) {
        DevEcoAuth.lastError = '校验授权码失败 HTTP ' + r1.code + ' ' + r1.body.substring(0, 120);
        return DevEcoAuth.lastError;
      }
      let jwt = r1.body.trim();
      if (jwt.startsWith('{')) {
        const j = JSON.parse(jwt) as JwtCheckIn;
        jwt = '';
        if (j.data !== undefined && j.data.jwtToken !== undefined) {
          jwt = j.data.jwtToken;
        }
      }
      jwt = jwt.replaceAll('"', '').trim();
      if (jwt.length === 0) {
        DevEcoAuth.lastError = '授权码校验没有返回 jwtToken';
        return DevEcoAuth.lastError;
      }
      DevEcoAuth.progress = '正在获取账号信息…';
      const r2 = await DevEcoAuth.httpGet(DEVECO_HOST + JWT_CHECK, [
        ['jwtToken', jwt],
        ['refresh', 'true']
      ]);
      L.i('jwToken HTTP ' + r2.code + ' len=' + r2.body.length);
      if (r2.code !== 200) {
        DevEcoAuth.lastError = '获取账号信息失败 HTTP ' + r2.code;
        return DevEcoAuth.lastError;
      }
      const obj = JSON.parse(r2.body) as JwtCheckIn;
      if (obj.status === false) {
        DevEcoAuth.lastError = '云端拒绝了该登录态（账号可能未完成开发者实名认证）';
        return DevEcoAuth.lastError;
      }
      let info = obj.userInfo;
      if (info === undefined) {
        info = obj.data;
      }
      if (info === undefined) {
        DevEcoAuth.lastError = '响应里没有 userInfo';
        return DevEcoAuth.lastError;
      }
      const access = info.accessToken === undefined ? '' : info.accessToken;
      const uid = info.userId === undefined ? '' : info.userId;
      if (access.length === 0 || uid.length === 0) {
        DevEcoAuth.lastError = '响应缺少 accessToken / userId';
        return DevEcoAuth.lastError;
      }
      let name = info.nickName === undefined ? '' : info.nickName;
      if (name.length === 0) {
        name = info.name === undefined ? '' : info.name;
      }
      Store.agcPut('access_token', access);
      Store.agcPut('jwt_token', jwt);
      Store.agcPut('token_exp', String(Date.now() + 6 * 3600 * 1000));
      Store.agcPut('uid', uid);
      Store.agcPut('team_id', Store.agcGet('team_id', '').length > 0 ? Store.agcGet('team_id', '') : uid);
      Store.agcPut('user_name', name);
      DevEcoAuth.userName = name;
      DevEcoAuth.state = 'in';
      DevEcoAuth.lastError = '';
      L.i('deveco login ok uid=' + uid + ' name=' + name + ' accessLen=' + access.length);
      return '登录成功：' + (name.length > 0 ? name : uid);
    } catch (e) {
      DevEcoAuth.lastError = '登录失败：' + (e as Error).message;
      L.e(DevEcoAuth.lastError);
      return DevEcoAuth.lastError;
    } finally {
      DevEcoAuth.exchangeBusy = false;
    }
  }
  private static handle(c: socket.TCPSocketConnection, req: CallbackReq): void {
    L.i('callback ' + req.method + ' ' + req.target + ' body=' + req.body.length);
    if (req.method === 'OPTIONS') {
      DevEcoAuth.reply(c, 204, '');
      return;
    }
    let token = '';
    if (req.method === 'POST') {
      token = DevEcoAuth.formValue(req.body, 'tempToken');
    } else {
      const q = req.target.indexOf('?');
      token = DevEcoAuth.formValue(q >= 0 ? req.target.substring(q + 1) : '', 'tempToken');
    }
    if (token.length === 0) {
      DevEcoAuth.reply(c, 400, '<h3>缺少 tempToken</h3>');
      return;
    }
    DevEcoAuth.progress = '已收到授权，正在换取登录令牌…';
    DevEcoAuth.exchange(token).then((msg: string) => {
      const ok = DevEcoAuth.isLoggedIn();
      DevEcoAuth.reply(c, ok ? 200 : 500,
        ok ? '<h3>授权成功</h3><p>请返回手表助手继续使用。</p>' :
          ('<h3>授权未完成</h3><p>' + msg + '</p>'));
      DevEcoAuth.finish(msg);
    });
  }



  private static finish(msg: string): void {
    DevEcoAuth.closeServer();
    DevEcoAuth.exchangeBusy = false;
    DevEcoAuth.progress = msg;
    const r = DevEcoAuth.resolver;
    DevEcoAuth.resolver = undefined;
    if (r !== undefined) {
      r(msg);
    }
  }

  /** tempToken → jwtToken → userInfo → 落盘 */

  /**
   * 静默续期：拿保存的 jwtToken 再走一次 jwToken/check（refresh:true），
   * 换一张新的 accessToken —— 不需要用户再扫码/登录，也不需要浏览器。
   * jwtToken 是长期票据，只要它没过期（账号没被踢），这里就一直能续。
   *
   * @returns 新的 accessToken；失败返回空串
   */
  static async renew(): Promise<string> {
    const jwt = Store.agcGet('jwt_token', '');
    if (jwt.length === 0) {
      L.w('renew: 没有 jwtToken，无法静默续期');
      return '';
    }
    try {
      const r = await DevEcoAuth.httpGet(DEVECO_HOST + JWT_CHECK, [
        ['jwtToken', jwt],
        ['refresh', 'true']
      ]);
      L.i('renew jwToken HTTP ' + r.code + ' len=' + r.body.length);
      if (r.code !== 200) {
        return '';
      }
      const obj = JSON.parse(r.body) as JwtCheckIn;
      if (obj.status === false) {
        L.w('renew: 云端拒绝该 jwtToken（可能过期/被踢），需要重新登录');
        return '';
      }
      let info = obj.userInfo;
      if (info === undefined) {
        info = obj.data;
      }
      if (info === undefined) {
        return '';
      }
      const access = info.accessToken === undefined ? '' : info.accessToken;
      if (access.length === 0) {
        return '';
      }
      const uid = info.userId === undefined ? '' : info.userId;
      Store.agcPut('access_token', access);
      // 服务端可能同时下发新的 jwtToken，有就一起更新
      const nj = info.jwtToken === undefined ? '' : info.jwtToken;
      if (nj.length > 0) {
        Store.agcPut('jwt_token', nj.replaceAll('"', '').trim());
      }
      Store.agcPut('token_exp', String(Date.now() + 3600 * 1000));
      if (uid.length > 0) {
        Store.agcPut('uid', uid);
      }
      let name = info.nickName === undefined ? '' : info.nickName;
      if (name.length === 0) {
        name = info.name === undefined ? '' : info.name;
      }
      if (name.length > 0) {
        Store.agcPut('user_name', name);
      }
      L.i('renew ok accessLen=' + access.length);
      return access;
    } catch (e) {
      L.w('renew fail: ' + (e as Error).message);
      return '';
    }
  }
}
