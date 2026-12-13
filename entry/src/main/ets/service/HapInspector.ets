import { zlib } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { U } from '../common/Util';

import { Dir } from '../common/Dir';
/** 解包后的表盘信息 */
export class FacePack {
  payloadPath: string = '';
  title: string = '';
  version: string = '';
  honor: boolean = false;
}

/** 解包后的应用载荷（华为 app.bin 容器） */
export class AppPack {
  payloadPath: string = '';
  bundle: string = '';
  version: string = '';
  /** 固件要求的载荷名：bundleName + "_INSTALL" */
  name: string = '';
}

/**
 * 安装包检查：对应安卓 HuaweiInstallPackageInspector。
 * .hwt 里可能是 com.huawei.watchface / com.honor.watchface / watchface.bin，
 * 其中载荷本身还可能是 zip，需要再解一层。
 */
export class HapInspector {
  private static listFiles(root: string, rel: string, out: string[]): void {
    const dir = rel.length === 0 ? root : root + '/' + rel;
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir);
    } catch (e) {
      return;
    }
    for (const n of names) {
      const r = rel.length === 0 ? n : rel + '/' + n;
      const full = root + '/' + r;
      let isDir = false;
      try {
        isDir = fs.statSync(full).isDirectory();
      } catch (e) {
        continue;
      }
      if (isDir) {
        HapInspector.listFiles(root, r, out);
      } else {
        out.push(r);
      }
    }
  }

  private static fileName(p: string): string {
    const i = p.lastIndexOf('/');
    return i < 0 ? p : p.substring(i + 1);
  }

  private static read(path: string): Uint8Array {
    const st = fs.statSync(path);
    const buf = new Uint8Array(st.size);
    const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
    fs.readSync(f.fd, buf.buffer, { offset: 0, length: st.size });
    fs.closeSync(f);
    return buf;
  }

  private static write(path: string, data: Uint8Array): void {
    const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    fs.writeSync(f.fd, data);
    fs.closeSync(f);
  }

  private static xmlText(txt: string, tag: string): string {
    const open = '<' + tag + '>';
    const close = '</' + tag + '>';
    const i = txt.indexOf(open);
    if (i < 0) {
      return '';
    }
    const s = i + open.length;
    const j = txt.indexOf(close, s);
    if (j < 0) {
      return '';
    }
    return txt.substring(s, j).trim();
  }

  /** 若 candidate 本身是 zip 且内含 watchface.bin，返回解出的文件路径 */
  private static async unwrapNested(candidate: string, tmp: string, tag: string): Promise<string> {
    const head = HapInspector.read(candidate);
    if (head.length < 4 || head[0] !== 0x50 || head[1] !== 0x4b) {
      return candidate;
    }
    const sub = tmp + '/nested_' + tag;
    Dir.ensure(sub);
    try {
      await zlib.decompressFile(candidate, sub);
    } catch (e) {
      return candidate;
    }
    const files: string[] = [];
    HapInspector.listFiles(sub, '', files);
    for (const p of files) {
      if (HapInspector.fileName(p) === 'watchface.bin') {
        return sub + '/' + p;
      }
    }
    return candidate;
  }

  /**
   * 从 .hwt 解出可直接传输的表盘载荷。
   * 优先 honor 包（description.xml 以 <HnTheme 开头）里的 com.honor.watchface，
   * 否则用 com.huawei.watchface，再次是任意 *watchface.bin。
   */
  static async extractFace(ctx: common.Context, path: string): Promise<FacePack | undefined> {
    const tmp = ctx.cacheDir + '/hwt_' + Date.now();
    Dir.reset(tmp);
    try {
      await zlib.decompressFile(path, tmp);
    } catch (e) {
      throw new Error('无法解压表盘包：' + (e as Error).message);
    }
    const files: string[] = [];
    HapInspector.listFiles(tmp, '', files);
    let desc = '';
    let huaweiBin = '';
    let honorBin = '';
    let anyBin = '';
    for (const rel of files) {
      const name = HapInspector.fileName(rel);
      const full = tmp + '/' + rel;
      if (name === 'description.xml') {
        try {
          desc = U.str(HapInspector.read(full));
        } catch (e) {
          desc = '';
        }
      } else if (name === 'com.huawei.watchface') {
        huaweiBin = full;
      } else if (name === 'com.honor.watchface') {
        honorBin = full;
      } else if (name.toLowerCase().endsWith('watchface.bin')) {
        anyBin = full;
      }
    }
    const honor = desc.trim().startsWith('<HnTheme');
    let chosen = '';
    if (honor && honorBin.length > 0) {
      chosen = honorBin;
    } else if (huaweiBin.length > 0) {
      chosen = huaweiBin;
    } else if (honorBin.length > 0) {
      chosen = honorBin;
    } else if (anyBin.length > 0) {
      chosen = anyBin;
    }
    if (chosen.length === 0) {
      return undefined;
    }
    const payload = await HapInspector.unwrapNested(chosen, tmp, 'p');
    const pack = new FacePack();
    pack.payloadPath = payload;
    pack.title = HapInspector.xmlText(desc, 'title');
    pack.version = HapInspector.xmlText(desc, 'version');
    pack.honor = honor;
    return pack;
  }

  /** 新增表盘时用的随机载荷名（固件要求 name_version 形式） */
  static randomFaceName(pack: FacePack): string {
    const n = Math.floor(Math.random() * 1000000000);
    const ver = pack.version.length > 0 ? pack.version : '1.0.0';
    return String(n) + '_' + ver;
  }

  // ---------------- 应用包（华为 app.bin 容器） ----------------

  /** 签名头长度：尾部 32 字节为 "hw signed app   " + "1000" + int32 签名长度 */
  private static signatureLength(data: Uint8Array): number {
    if (data.length < 32) {
      return 0;
    }
    const off = data.length - 32;
    const magic = 'hw signed app   ';
    for (let i = 0; i < magic.length; i++) {
      if (data[off + i] !== magic.charCodeAt(i)) {
        return 0;
      }
    }
    if (data[off + 16] !== 0x31 || data[off + 17] !== 0x30 || data[off + 18] !== 0x30 || data[off + 19] !== 0x30) {
      return 0;
    }
    const v = new DataView(data.buffer, data.byteOffset, data.byteLength);
    return v.getInt32(off + 20);
  }

  /** 是否华为 app.bin（magic 0xBE 且能解出 config.json 的 bundleName） */
  static isAppBin(data: Uint8Array): boolean {
    if (data.length < 9 || data[0] !== 0xbe) {
      return false;
    }
    const cfg = HapInspector.binConfig(data);
    return /"bundleName"\s*:\s*"[^"]+"/.test(cfg);
  }

  /** 按华为 bin 容器格式取出 config.json 文本（对齐安卓 parseAppConfig） */
  private static binConfig(data: Uint8Array): string {
    if (data.length < 9 || data[0] !== 0xbe) {
      return '';
    }
    const view = new DataView(data.buffer, data.byteOffset, data.byteLength);
    let p = 1;
    const readStr = (allowEmpty: boolean): string => {
      if (p + 4 > data.length) {
        throw new Error('eof');
      }
      const n = view.getInt32(p);
      p += 4;
      if (n < 0 || p + n > data.length || (!allowEmpty && n === 0)) {
        throw new Error('bad-len');
      }
      const s = U.str(data.slice(p, p + n));
      p += n;
      return s;
    };
    try {
      readStr(false);
      const sigLen = HapInspector.signatureLength(data);
      while (true) {
        if (data.length - p <= sigLen) {
          return '';
        }
        const name = readStr(false);
        readStr(true);
        if (p + 8 > data.length) {
          return '';
        }
        const hi = view.getInt32(p);
        const lo = view.getUint32(p + 4);
        p += 8;
        const size = hi * 4294967296 + lo;
        if (size <= 0 || p + size > data.length) {
          return '';
        }
        const content = data.slice(p, p + size);
        p += size;
        if (name === 'config.json') {
          return U.str(content);
        }
      }
    } catch (e) {
      return '';
    }
  }

  private static jsonStr(txt: string, key: string): string {
    const m = new RegExp('"' + key + '"\\s*:\\s*"([^"]+)"').exec(txt);
    return m === null ? '' : m[1];
  }

  private static appVersion(txt: string): string {
    const m = /"version"\s*:\s*\{[^}]*"name"\s*:\s*"([^"]+)"/.exec(txt);
    if (m !== null) {
      return m[1];
    }
    return HapInspector.jsonStr(txt, 'version');
  }

  private static async unzipTo(path: string, dir: string): Promise<boolean> {
    Dir.ensure(dir);
    try {
      await zlib.decompressFile(path, dir);
      return true;
    } catch (e) {
      return false;
    }
  }

  /**
   * 从本地文件里解出可直接传给手表的 app.bin。
   * 支持：直接是 bin 容器、.hap/.app（zip 内的 app.bin。
   */
  static async extractApp(ctx: common.Context, path: string): Promise<AppPack | undefined> {
    const head = HapInspector.read(path);
    const tmpBase = ctx.cacheDir + '/app_' + Date.now();
    let bin = '';
    if (head.length > 1 && head[0] === 0xbe && HapInspector.isAppBin(head)) {
      bin = path;
    } else {
      if (!(await HapInspector.unzipTo(path, tmpBase))) {
        return undefined;
      }
      const files: string[] = [];
      HapInspector.listFiles(tmpBase, '', files);
      const known: string[] = ['app.bin', 'entry/bin/app.bin', 'ets/app.bin', 'watchapp.bin'];
      for (const rel of files) {
        const lower = rel.toLowerCase();
        const full = tmpBase + '/' + rel;
        if (known.indexOf(lower) >= 0 || lower.endsWith('.bin')) {
          try {
            if (HapInspector.isAppBin(HapInspector.read(full))) {
              bin = full;
              break;
            }
          } catch (e) {
            // 读不了就继续找
          }
        }
      }
    }
    if (bin.length === 0) {
      return undefined;
    }
    const cfg = HapInspector.binConfig(HapInspector.read(bin));
    const pack = new AppPack();
    pack.payloadPath = bin;
    pack.bundle = HapInspector.jsonStr(cfg, 'bundleName');
    pack.version = HapInspector.appVersion(cfg);
    pack.name = (pack.bundle.length > 0 ? pack.bundle : 'app') + '_INSTALL';
    return pack;
  }
}
