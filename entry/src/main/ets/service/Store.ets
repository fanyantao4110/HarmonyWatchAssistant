import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { DeviceRecord, StoreData } from '../common/Models';

/**
 * 本地存储，等价 Android 版 HuaweiAuth + DeviceStore + AgcApi 的 Preferences。
 */
export class Store {
  static auth: preferences.Preferences | undefined = undefined;
  static dev: preferences.Preferences | undefined = undefined;
  static agc: preferences.Preferences | undefined = undefined;
  static cfg: preferences.Preferences | undefined = undefined;
  static cache: StoreData | undefined = undefined;
  static ctx: common.Context | undefined = undefined;

  static init(ctx: common.Context): void {
    Store.ctx = ctx;
    if (Store.auth === undefined) {
      Store.auth = preferences.getPreferencesSync(ctx, { name: 'watch_huawei_auth' });
    }
    if (Store.dev === undefined) {
      Store.dev = preferences.getPreferencesSync(ctx, { name: 'watch_devices' });
    }
    if (Store.agc === undefined) {
      Store.agc = preferences.getPreferencesSync(ctx, { name: 'watch_agc' });
    }
    if (Store.cfg === undefined) {
      Store.cfg = preferences.getPreferencesSync(ctx, { name: 'watch_cfg' });
    }
  }

  static norm(mac: string): string {
    return mac.trim().replaceAll(':', '').toUpperCase();
  }

  static account(mac: string): string {
    if (Store.auth === undefined) {
      return '';
    }
    return Store.auth.getSync('huawei_account_' + Store.norm(mac), '') as string;
  }

  static putAccount(mac: string, acc: string): void {
    if (Store.auth === undefined) {
      return;
    }
    if (acc.length === 0) {
      Store.auth.deleteSync('huawei_account_' + Store.norm(mac));
    } else {
      Store.auth.putSync('huawei_account_' + Store.norm(mac), acc.trim());
    }
    Store.auth.flush();
  }

  static knownName(mac: string): string {
    if (Store.auth === undefined) {
      return '';
    }
    return Store.auth.getSync('known_device_name_' + Store.norm(mac), '') as string;
  }

  static putKnown(mac: string, name: string): void {
    if (Store.auth === undefined || name.length === 0) {
      return;
    }
    Store.auth.putSync('known_device_name_' + Store.norm(mac), name.trim());
    Store.auth.flush();
  }

  static isKnown(mac: string): boolean {
    if (Store.auth === undefined) {
      return false;
    }
    const m = Store.norm(mac);
    return Store.auth.hasSync('known_device_name_' + m) || Store.auth.hasSync('huawei_account_' + m) ||
      Store.auth.hasSync('auth_key_' + m);
  }

  static authKey(mac: string): string {
    if (Store.auth === undefined) {
      return '';
    }
    return Store.auth.getSync('auth_key_' + Store.norm(mac), '') as string;
  }

  static putAuthKey(mac: string, key: string): void {
    if (Store.auth === undefined) {
      return;
    }
    Store.auth.putSync('auth_key_' + Store.norm(mac), key);
    Store.auth.flush();
  }

  static hiId(mac: string): string {
    if (Store.auth === undefined) {
      return '';
    }
    return Store.auth.getSync('hi_id_' + Store.norm(mac), '') as string;
  }

  static putHiId(mac: string, id: string): void {
    if (Store.auth === undefined) {
      return;
    }
    Store.auth.putSync('hi_id_' + Store.norm(mac), id);
    Store.auth.flush();
  }

  static secret(mac: string): string {
    if (Store.auth === undefined) {
      return '';
    }
    return Store.auth.getSync('secret_' + Store.norm(mac), '') as string;
  }

  static putSecret(mac: string, key: string): void {
    if (Store.auth === undefined) {
      return;
    }
    if (key.length === 0) {
      Store.auth.deleteSync('secret_' + Store.norm(mac));
    } else {
      Store.auth.putSync('secret_' + Store.norm(mac), key);
    }
    Store.auth.flush();
  }

  static pin(mac: string): string {
    if (Store.auth === undefined) {
      return '';
    }
    return Store.auth.getSync('pin_' + Store.norm(mac), '') as string;
  }

  static putPin(mac: string, pin: string): void {
    if (Store.auth === undefined) {
      return;
    }
    Store.auth.putSync('pin_' + Store.norm(mac), pin);
    Store.auth.flush();
  }

  static lastDevice(): string {
    if (Store.auth === undefined) {
      return '';
    }
    return Store.auth.getSync('last_device_', '') as string;
  }

  static lastDeviceName(): string {
    if (Store.auth === undefined) {
      return '';
    }
    return Store.auth.getSync('last_device_name_', '') as string;
  }

  static setLastDevice(mac: string, name: string): void {
    if (Store.auth === undefined) {
      return;
    }
    Store.auth.putSync('last_device_', mac);
    Store.auth.putSync('last_device_name_', name);
    Store.auth.flush();
  }

  static knownDevices(): Map<string, string> {
    const out: Map<string, string> = new Map<string, string>();
    if (Store.auth === undefined) {
      return out;
    }
    const keys = Store.auth.getAllSync();
    const names = Object.keys(keys);
    for (const key of names) {
      let mac = '';
      if (key.startsWith('known_device_name_')) {
        mac = key.substring('known_device_name_'.length);
      } else if (key.startsWith('huawei_account_')) {
        mac = key.substring('huawei_account_'.length);
      } else if (key.startsWith('auth_key_')) {
        mac = key.substring('auth_key_'.length);
      }
      if (mac.length === 0) {
        continue;
      }
      let n = Store.knownName(mac);
      if (n.length === 0) {
        n = 'HUAWEI Watch';
      }
      out.set(mac, n);
    }
    return out;
  }

  // ---------------- 设备记录 ----------------
  static devices(): DeviceRecord[] {
    const out: DeviceRecord[] = [];
    if (Store.dev === undefined) {
      return out;
    }
    try {
      const s = Store.dev.getSync('list', '[]') as string;
      const arr = JSON.parse(s) as DeviceRecord[];
      for (const d of arr) {
        out.push(d);
      }
    } catch (e) {
      // 忽略
    }
    return out;
  }

  static saveDevices(list: DeviceRecord[]): void {
    if (Store.dev === undefined) {
      return;
    }
    Store.dev.putSync('list', JSON.stringify(list));
    Store.dev.flush();
  }

  static upsertDevice(rec: DeviceRecord): void {
    const list = Store.devices();
    let found = false;
    for (const d of list) {
      if (d.mac === rec.mac) {
        d.name = rec.name;
        // 这次没算出 UDID 就别把上次记的擦掉，安卓版也是回退到已存 uid
        if (rec.udid.length > 0) {
          d.udid = rec.udid;
        }
        if (rec.serial !== undefined && rec.serial.length > 0) {
          d.serial = rec.serial;
        }
        d.inAgc = rec.inAgc;
        found = true;
      }
    }
    if (!found) {
      list.push(rec);
    }
    Store.saveDevices(list);
  }

  static removeDevice(mac: string): void {
    const list = Store.devices();
    const out: DeviceRecord[] = [];
    for (const d of list) {
      if (d.mac !== mac) {
        out.push(d);
      }
    }
    Store.saveDevices(out);
  }

  /** 标记该设备已同步到 AGC 调试设备列表 */
  static markAgc(mac: string, inAgc: boolean): void {
    const list = Store.devices();
    for (const d of list) {
      if (d.mac === mac) {
        d.inAgc = inAgc;
      }
    }
    Store.saveDevices(list);
  }

  /**
   * 手工指定的 UDID。同一块表在安卓侧配对的是另一个蓝牙地址（GT 6 实测 tag34 第 2 字节减 1），
   * 鸿蒙拿不到那个地址，所以第一次只能照抄安卓的值；指定后 WatchLink 会反查出是哪个候选地址
   * 算出它的，存成 knownUdid + udidRule，以后新表按规律直接算。
   */
  static udidFix(mac: string): string {
    return Store.cfgGet('udid_fix_' + Store.norm(mac), '');
  }

  static putUdidFix(mac: string, udid: string): void {
    Store.cfgPut('udid_fix_' + Store.norm(mac), udid.trim().toUpperCase());
  }

  /**
   * 反查出来的「这台表的地址 → 正确 UDID」映射。
   * 手工指定一次之后，重连就不用再管了（只在推算不出正确地址时起作用）。
   */
  static knownUdid(mac: string): string {
    return Store.cfgGet('udid_map_' + Store.norm(mac), '');
  }

  static putKnownUdid(mac: string, udid: string): void {
    Store.cfgPut('udid_map_' + Store.norm(mac), udid.trim().toUpperCase());
  }

  /**
   * 从上次反查里学到的地址规律，形如 "t34|1|-1"（tag34 第 2 字节减 1）。
   * 换一块新表时先按这条规律试，省得每次都要手工指定。
   */
  static udidRule(): string {
    return Store.cfgGet('udid_rule', '');
  }

  static putUdidRule(rule: string): void {
    Store.cfgPut('udid_rule', rule);
  }

  // ---------------- AGC ----------------
  static agcGet(k: string, def: string): string {
    if (Store.agc === undefined) {
      return def;
    }
    return Store.agc.getSync(k, def) as string;
  }

  static agcPut(k: string, v: string): void {
    if (Store.agc === undefined) {
      return;
    }
    Store.agc.putSync(k, v);
    Store.agc.flush();
  }

  static agcRemove(k: string): void {
    if (Store.agc === undefined) {
      return;
    }
    Store.agc.deleteSync(k);
    Store.agc.flush();
  }

  static hasCredential(): boolean {
    return Store.agcGet('client_id', '').length > 0 || Store.agcGet('access_token', '').length > 0;
  }

  static hasDevEcoLogin(): boolean {
    return Store.agcGet('access_token', '').length > 0;
  }

  static accountLabel(): string {
    const uid = Store.agcGet('uid', '');
    return uid.length > 0 ? ('ID ' + uid) : '已登录';
  }

  // ---------------- 设置 ----------------
  static cfgGet(k: string, def: string): string {
    if (Store.cfg === undefined) {
      return def;
    }
    return Store.cfg.getSync(k, def) as string;
  }

  static cfgPut(k: string, v: string): void {
    if (Store.cfg === undefined) {
      return;
    }
    Store.cfg.putSync(k, v);
    Store.cfg.flush();
  }
}
