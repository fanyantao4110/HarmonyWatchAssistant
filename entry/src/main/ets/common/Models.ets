import { C } from './Const';

export class Pkg {
  dev: string = '';
  ver: string = '';
  size: string = '';
  file: string = '';

  label(): string {
    return C.devName(this.dev) + ' · v' + this.ver + (this.size.length > 0 ? ' · ' + this.size : '');
  }

  url(): string {
    return C.PKG_BASE + this.file;
  }
}

export class AppItem {
  id: number = 0;
  name: string = '';
  icon: string = '';
  shots: string[] = [];
  desc: string = '';
  dev: string[] = [];
  ver: string = '';
  size: string = '';
  cat: string = '';
  devName: string = '';
  dl: number = 0;
  rating: number = 0;
  up: string = '';
  pkgs: Pkg[] = [];

  downloadable(): boolean {
    return this.pkgs.length > 0;
  }

  subText(): string {
    let sb = '';
    if (this.ver.length > 0) {
      sb += 'v' + this.ver;
    }
    if (this.size.length > 0) {
      if (sb.length > 0) {
        sb += ' · ';
      }
      sb += this.size;
    }
    if (this.devName.length > 0) {
      if (sb.length > 0) {
        sb += ' · ';
      }
      sb += this.devName;
    }
    return sb;
  }

  adaptLine(): string {
    let sb = '适配 ';
    if (this.dev.length === 0) {
      return sb + '-';
    }
    for (let i = 0; i < this.dev.length && i < 6; i++) {
      if (i > 0) {
        sb += '/';
      }
      sb += this.dev[i];
    }
    if (this.dev.length > 6) {
      sb += '/...';
    }
    return sb;
  }

  haveDevs(): string[] {
    const r: string[] = [];
    for (const p of this.pkgs) {
      if (!r.includes(p.dev)) {
        r.push(p.dev);
      }
    }
    return r;
  }

  wantedDevs(): string[] {
    const have = this.haveDevs();
    const r: string[] = [];
    for (const d of this.dev) {
      if (!have.includes(d)) {
        r.push(d);
      }
    }
    return r;
  }

  match(kw: string): boolean {
    if (kw.length === 0) {
      return true;
    }
    const k = kw.toLowerCase();
    const all = (this.name + ' ' + this.desc + ' ' + this.devName + ' ' + this.ver + ' ' + C.catName(this.cat)).toLowerCase();
    return all.includes(k);
  }
}

export class StoreData {
  apps: AppItem[] = [];

  byId(id: number): AppItem | undefined {
    for (const a of this.apps) {
      if (a.id === id) {
        return a;
      }
    }
    return undefined;
  }

  downloadable(): AppItem[] {
    const r: AppItem[] = [];
    for (const a of this.apps) {
      if (a.downloadable()) {
        r.push(a);
      }
    }
    return r;
  }
}

/** 手表上已安装的应用 / 表盘 */
export class WatchItem {
  type: number = 1; // 1=应用 2=表盘
  identifier: string = '';
  title: string = '';
  version: string = '';
  details: string = '';
  status: string = '';
  /** 表盘槽类型短名：当前表盘 / 预置表盘 / 试用表盘 / 视频表盘 / 相册表盘 / 万花筒 / 普通表盘 */
  kind: string = '';
  current: boolean = false;
  preset: boolean = false;
  rawType: number = 0;
  expandType: number = 0;
  /** 0x27/0x02 里 tag6/8/9 报的字节数（安卓当作 sizeBytes 用，不是 versionCode） */
  size: number = 0;
  /** 这块表盘是本 App 传上去的（本工具装的必然是第三方表盘） */
  mine: boolean = false;
  /** 固件实测拒绝改写它（100014 / need=0）：本表固件不给预置槽的 type 位，只能靠失败记忆 */
  rejected: boolean = false;
  /** 0x27/0x02 里 tag3 原样的资源 ID（长编号含下划线时不能再从 identifier 反推） */
  resId: string = '';
  /** 长编号表盘：编号超过常规 32 字节上限，腕镜 1.2.1 起只允许「启用」，不参与替换 / 删除 */
  extId: boolean = false;
  /** 列表明确回了 0 长度的 version（不是缺 tag4）：可删除，但没有可替换的版本基线 */
  emptyVer: boolean = false;
  /** 同一资源 ID 在本次列表里出现多次，无法确定操作目标 */
  ambiguous: boolean = false;

  subOf(): string {
    const parts: string[] = [];
    if (this.version.length > 0) {
      parts.push('v' + this.version);
    }
    if (this.details.length > 0) {
      parts.push(this.details);
    }
    return parts.join(' · ');
  }

  badge(): string {
    if (this.type === 2) {
      return this.kind.length > 0 ? this.kind : '表盘';
    }
    return this.status.length > 0 ? this.status : '已安装';
  }
}

export class DeviceRecord {
  mac: string = '';
  name: string = 'HUAWEI Watch';
  udid: string = '';
  /** 1/7 tag9 报过的序列号，下次 tag9 为空时按安卓版回退用它 */
  serial: string = '';
  inAgc: boolean = false;
}

/**
 * 「获取华为 ID」页面的入参。
 * 结果走回调而不是全局 AppStorage：只有发起请求的那条链路会被通知，
 * 弹窗可以据此重新打开并把新 ID 直接填进输入框。
 */
export class HuaweiIdArg {
  onResult: (id: string) => void = (id: string) => {};

  constructor(onResult: (id: string) => void) {
    this.onResult = onResult;
  }
}

export class ScanRow {
  name: string = '';
  addr: string = '';
  rssi: number = 0;
  bond: number = 10;

  constructor(name: string, addr: string, rssi: number, bond: number) {
    this.name = name;
    this.addr = addr;
    this.rssi = rssi;
    this.bond = bond;
  }
}
