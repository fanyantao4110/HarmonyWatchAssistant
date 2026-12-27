import { zlib } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { U } from '../common/Util';

import { Dir } from '../common/Dir';
import { PayloadKinds } from './PayloadKinds';

/** 预览图大小上限，对应腕镜 HwtSource.MAX_PREVIEW_BYTES */
const MAX_PREVIEW_BYTES = 2 * 1024 * 1024;
/** 解包后的表盘信息（对齐腕镜 1.2.x 的 HwtSource + SourceInfo 展示口径） */
export class FacePack {
  /** 当前选定的直装载荷路径，随 chosen 变化 */
  payloadPath: string = '';
  title: string = '';
  version: string = '';
  honor: boolean = false;
  /**
   * 当前选定载荷的形态，取值同 PayloadKinds：
   *   bin       —— 内层 watchface.bin（经典表盘），直装和替换法都能用
   *   container —— 内层资源容器 ZIP 原字节（WATCH 全能模式的 XML 格式），只能直装
   */
  kind: string = '';
  /** 用户选的原始 .hwt 文件名（弹窗与日志里显示用） */
  fileName: string = '';
  /** 外层 .hwt 字节数 */
  sourceBytes: number = 0;
  /** 当前选定载荷的字节数 */
  payloadBytes: number = 0;
  /** description.xml 里的 <screen>，腕镜在文件信息卡上显示为「屏幕」 */
  screen: string = '';
  /** 解出来的预览图路径（没有则空串），只作展示，不参与传输 */
  previewPath: string = '';
  /** 这个包里实际可用的载荷类型，供界面上的格式选择 */
  kinds: string[] = [];
  /** 内层 watchface.bin 路径（可替换法使用） */
  binPath: string = '';
  /** 内层资源容器原字节路径（全能模式直装） */
  containerPath: string = '';
  /** 解包目录，「清除导入缓存」时整目录删除 */
  dir: string = '';
}

/** 内层资源容器的探测结果 */
class InnerPayload {
  /** 容器内的 watchface.bin 路径，没有则空串 */
  bin: string = '';
  /** 容器里除 watchface.bin 外还有 watchface/ 资源树 —— 全能模式 XML 的标志 */
  tree: boolean = false;
  /** 内层资源本身是不是 ZIP */
  zip: boolean = false;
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

  /**
   * 探内层资源容器：是 ZIP 就解到 sub，取出 watchface.bin，
   * 并判断容器里是否还有 watchface/ 资源树（全能模式 XML 的标志）。
   */
  private static async inspectInner(res: string, tmp: string, tag: string): Promise<InnerPayload> {
    const out = new InnerPayload();
    const head = HapInspector.read(res);
    out.zip = head.length >= 4 && head[0] === 0x50 && head[1] === 0x4b;
    if (!out.zip) {
      return out;
    }
    const sub = tmp + '/nested_' + tag;
    Dir.ensure(sub);
    try {
      await zlib.decompressFile(res, sub);
    } catch (e) {
      return out;
    }
    const files: string[] = [];
    HapInspector.listFiles(sub, '', files);
    for (const p of files) {
      if (HapInspector.fileName(p) === 'watchface.bin') {
        out.bin = sub + '/' + p;
      } else if (p.toLowerCase().indexOf('watchface/') === 0) {
        out.tree = true;
      }
    }
    return out;
  }

  /** 预览图候选名，取自腕镜 HwtSource.extractPreview 的同名列表 */
  private static readonly PREVIEW_CANDIDATES: string[] = [
    'preview/cover.jpg', 'preview/cover.jpeg', 'preview/cover.png', 'preview/cover.webp', 'preview/cover.gif',
    'preview/preview.png', 'preview/preview.jpg', 'preview/preview.jpeg', 'preview/preview.webp',
    'preview/preview.gif', 'preview.png', 'preview.jpg', 'preview.jpeg', 'preview.webp', 'preview.gif',
    'cover.png', 'cover.jpg', 'cover.jpeg', 'cover.webp',
    'preview/icon_small.png', 'preview/icon_small.jpg', 'preview/icon_small.jpeg', 'preview/icon_small.webp'
  ];

  /**
   * 抽一张预览图到解包目录（旁路信息，取不到不影响安装）。
   * 只认固定候选成员 + 图片头 + 2 MB 上限，与腕镜一致。
   */
  private static extractPreview(tmp: string, files: string[]): string {
    const lower: string[] = [];
    for (const rel of files) {
      lower.push(rel.toLowerCase());
    }
    for (const cand of HapInspector.PREVIEW_CANDIDATES) {
      for (let i = 0; i < lower.length; i++) {
        if (lower[i] !== cand && !lower[i].endsWith('/' + cand)) {
          continue;
        }
        const full = tmp + '/' + files[i];
        try {
          const st = fs.statSync(full);
          if (st.size <= 0 || st.size > MAX_PREVIEW_BYTES) {
            continue;
          }
          const bytes = HapInspector.read(full);
          if (!HapInspector.previewMagic(bytes)) {
            continue;
          }
          const dst = tmp + '/preview.image';
          fs.copyFileSync(full, dst);
          return dst;
        } catch (e) {
          // 坏图、读不了都只当没有预览
        }
      }
    }
    return '';
  }

  /** PNG / JPEG / WEBP(RIFF) / GIF 文件头 */
  private static previewMagic(b: Uint8Array): boolean {
    if (b.length >= 8 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47 &&
      b[4] === 0x0d && b[5] === 0x0a && b[6] === 0x1a && b[7] === 0x0a) {
      return true;
    }
    if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) {
      return true;
    }
    if (b.length >= 12 && b[0] === 0x52 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x46 &&
      b[8] === 0x57 && b[9] === 0x45 && b[10] === 0x42 && b[11] === 0x50) {
      return true;
    }
    return b.length >= 6 && b[0] === 0x47 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x38 &&
      (b[4] === 0x37 || b[4] === 0x39) && b[5] === 0x61;
  }

  /**
   * 从 .hwt 解出表盘载荷与展示信息。
   * 优先 honor 包（description.xml 以 <HnTheme 开头）里的 com.honor.watchface，
   * 否则用 com.huawei.watchface，再次是任意 *watchface.bin。
   *
   * 载荷类型按腕镜 PayloadKinds 的口径分 bin / container 两种：
   * 内层容器带 watchface/ 资源树时才算 XML 格式（全能模式直装），
   * 能取到 watchface.bin 才算 BIN 格式（替换法只认这一种）。
   */
  static async extractFace(ctx: common.Context, path: string, fileName: string): Promise<FacePack | undefined> {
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
    let resource = '';
    if (honor && honorBin.length > 0) {
      resource = honorBin;
    } else if (huaweiBin.length > 0) {
      resource = huaweiBin;
    } else if (honorBin.length > 0) {
      resource = honorBin;
    }
    const pack = new FacePack();
    pack.dir = tmp;
    pack.fileName = fileName.length > 0 ? fileName : HapInspector.fileName(path);
    pack.honor = honor;
    pack.title = HapInspector.xmlText(desc, 'title');
    pack.version = HapInspector.xmlText(desc, 'version');
    pack.screen = HapInspector.xmlText(desc, 'screen');
    pack.previewPath = HapInspector.extractPreview(tmp, files);
    let srcBytes = 0;
    try {
      srcBytes = fs.statSync(path).size;
    } catch (e) {
      srcBytes = 0;
    }
    pack.sourceBytes = srcBytes;

    let bin = '';
    if (resource.length > 0) {
      const inner = await HapInspector.inspectInner(resource, tmp, 'p');
      bin = inner.bin;
      if (!inner.zip) {
        // 内层资源不是 ZIP，本身就是经典 BIN 载荷
        bin = resource;
      } else if (inner.tree) {
        pack.containerPath = resource;
      }
    }
    if (bin.length === 0) {
      bin = anyBin;
    }
    if (bin.length > 0) {
      pack.binPath = bin;
      pack.kinds.push(PayloadKinds.BIN);
    }
    // kinds 的顺序与安卓 PayloadKinds.available 一致：bin 在前、container 在后
    if (pack.containerPath.length > 0) {
      pack.kinds.push(PayloadKinds.CONTAINER);
    }
    if (pack.kinds.length === 0) {
      // 没有可用载荷也带上解包目录，调用方才能清掉这份缓存
      return pack;
    }
    // 默认选 BIN：本工具主力机型是 GT / FIT 与 WATCH 省电模式，替换法也只认 BIN
    HapInspector.chooseKind(pack, PayloadKinds.BIN);
    return pack;
  }

  /**
   * 切换直装载荷类型（对应腕镜 PayloadSelectionPolicy.selectPayloadKind）。
   * 只接受这个包里实际可用的类型；替换法永远用 binPath，不受这里影响。
   */
  static chooseKind(pack: FacePack, kind: string): boolean {
    if (pack.kinds.indexOf(kind) < 0) {
      return false;
    }
    pack.kind = kind;
    pack.payloadPath = kind === PayloadKinds.BIN ? pack.binPath : pack.containerPath;
    try {
      pack.payloadBytes = pack.payloadPath.length > 0 ? fs.statSync(pack.payloadPath).size : 0;
    } catch (e) {
      pack.payloadBytes = 0;
    }
    return true;
  }

  /** 丢弃解包目录（界面上的「清除导入缓存」），连解出来的载荷文件一起删掉 */
  static dropFaceCache(pack: FacePack | undefined): void {
    if (pack === undefined || pack.dir.length === 0) {
      return;
    }
    // Dir.remove 内部已逐项容错
    Dir.remove(pack.dir);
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
