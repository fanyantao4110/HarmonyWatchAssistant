import { zlib } from '@kit.BasicServicesKit';
import { L } from '../common/Log';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { U } from '../common/Util';
import { Der, DerNode } from './Der';
import { P7b, Profile } from './P7b';
import { Crypto } from './Crypto';

import { Dir } from '../common/Dir';
/**
 * HAP 签名（对应 Android 版 HapSigner）：bin 容器 + proBlock + CMS(P7b)。
 * 输出单条目 STORED zip，extract_version=10 / create_system=DOS，与手表校验要求一致。
 */

// ---------------- zip 中央目录顺序读取（对齐安卓 readZipEntries） ----------------

class ZipEnt {
  name: string = '';
  method: number = 0;
  csize: number = 0;
  usize: number = 0;
  lfh: number = 0;
}

/** 手写 zip 读取：保持**原包条目顺序**（手表按顺序校验资源表，乱序会静默拒装） */
class ZipReader {
  data: Uint8Array = new Uint8Array(0);
  ents: ZipEnt[] = [];

  constructor(data: Uint8Array) {
    this.data = data;
    this.parse();
  }

  private u32(off: number): number {
    return (this.data[off] | (this.data[off + 1] << 8) | (this.data[off + 2] << 16) |
      (this.data[off + 3] * 16777216)) >>> 0;
  }

  private u16(off: number): number {
    return this.data[off] | (this.data[off + 1] << 8);
  }

  private parse(): void {
    const n = this.data.length;
    let eocd = -1;
    const floor = n > 66000 ? n - 66000 : 0;
    for (let i = n - 22; i >= floor; i--) {
      if (this.data[i] === 0x50 && this.data[i + 1] === 0x4b && this.data[i + 2] === 0x05 &&
        this.data[i + 3] === 0x06) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) {
      throw new Error('zip: EOCD not found');
    }
    const count = this.u16(eocd + 10);
    let pos = this.u32(eocd + 16);
    for (let i = 0; i < count; i++) {
      if (this.u32(pos) !== 0x02014b50) {
        break;
      }
      const e = new ZipEnt();
      e.method = this.u16(pos + 10);
      e.csize = this.u32(pos + 20);
      e.usize = this.u32(pos + 24);
      const nl = this.u16(pos + 28);
      const el = this.u16(pos + 30);
      const cl = this.u16(pos + 32);
      e.lfh = this.u32(pos + 42);
      e.name = U.str(this.data.slice(pos + 46, pos + 46 + nl));
      this.ents.push(e);
      pos += 46 + nl + el + cl;
    }
  }

  async read(e: ZipEnt): Promise<Uint8Array> {
    const nl = this.u16(e.lfh + 26);
    const el = this.u16(e.lfh + 28);
    const dataAt = e.lfh + 30 + nl + el;
    const raw = this.data.slice(dataAt, dataAt + e.csize);
    if (e.method === 0) {
      return raw;
    }
    if (e.method !== 8) {
      throw new Error('zip: unsupported method ' + e.method);
    }
    if (e.usize <= 0) {
      return new Uint8Array(0);
    }
    const wrapped = HapSigner.zlibWrap(raw);
    const dest = new ArrayBuffer(e.usize);
    await zlib.createZipSync().uncompress(dest, wrapped.buffer as ArrayBuffer, wrapped.length);
    return new Uint8Array(dest);
  }

  hasConfig(): boolean {
    for (const e of this.ents) {
      if (e.name === 'config.json') {
        return true;
      }
    }
    return false;
  }

  /**
   * 按**本地文件头(LFH)的物理顺序**返回文件条目 —— 与安卓 ZipInputStream 逐字节等价。
   * 安卓端 HapSigner.readZipEntries 用的就是 ZipInputStream（顺序读 LFH），
   * 中央目录顺序只是"通常"与之一致，一旦被重写过就不一致；手表按顺序校验资源表，
   * 顺序错 = 静默拒装。所以这里必须走 LFH，不能图省事用 CD 顺序。
   * 尺寸仍取中央目录（LFH 在带 data descriptor 时是 0）。
   */
  localOrder(): ZipEnt[] {
    const byName = new Map<string, ZipEnt>();
    for (const e of this.ents) {
      byName.set(e.name, e);
    }
    const out: ZipEnt[] = [];
    const n = this.data.length;
    let off = 0;
    while (off + 30 <= n && this.u32(off) === 0x04034b50) {
      const flags = this.u16(off + 6);
      const method = this.u16(off + 8);
      let csize = this.u32(off + 18);
      let usize = this.u32(off + 22);
      const nl = this.u16(off + 26);
      const el = this.u16(off + 28);
      if (off + 30 + nl > n) {
        break;
      }
      const name = U.str(this.data.slice(off + 30, off + 30 + nl));
      const cd = byName.get(name);
      if ((flags & 8) !== 0 || csize === 0) {
        if (cd === undefined) {
          break;
        }
        csize = cd.csize;
        usize = cd.usize;
      }
      if (name.length > 0 && !name.endsWith('/')) {
        const e = new ZipEnt();
        e.name = name;
        e.method = method;
        e.csize = csize;
        e.usize = usize;
        e.lfh = off;
        out.push(e);
      }
      off = off + 30 + nl + el + csize;
    }
    return out;
  }
}

export class HapSigner {

  /** 给裸 deflate 包 zlib 头尾（78 01 + adler32），供系统 zlib.uncompress 使用 */
  static zlibWrap(src: Uint8Array): Uint8Array {
    const out = new Uint8Array(src.length + 6);
    out[0] = 0x78;
    out[1] = 0x01;
    out.set(src, 2);
    let a = 1;
    let b = 0;
    for (let i = 0; i < src.length; i++) {
      a = (a + (src[i] & 0xff)) % 65521;
      b = (b + a) % 65521;
    }
    const t = src.length + 2;
    out[t] = (b >>> 8) & 0xff;
    out[t + 1] = b & 0xff;
    out[t + 2] = (a >>> 8) & 0xff;
    out[t + 3] = a & 0xff;
    return out;
  }

  static readFileBytes(path: string): Uint8Array {
    const st = fs.statSync(path);
    const buf = new Uint8Array(st.size);
    const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
    let got = 0;
    while (got < st.size) {
      const tmp = new Uint8Array(st.size - got);
      const n = fs.readSync(f.fd, tmp.buffer, { offset: got, length: st.size - got });
      if (n <= 0) {
        break;
      }
      buf.set(tmp.subarray(0, n), got);
      got += n;
    }
    fs.closeSync(f);
    if (got !== st.size) {
      L.e('readFileBytes short read ' + got + '/' + st.size + ' ' + path);
    }
    return buf;
  }

  private static readonly OID_SHA256: string = '2.16.840.1.101.3.4.2.1';
  private static readonly OID_DATA: string = '1.2.840.113549.1.7.1';
  private static readonly OID_SIGNED_DATA: string = '1.2.840.113549.1.7.2';
  private static readonly OID_ECDSA_SHA256: string = '1.2.840.10045.4.3.2';
  private static readonly OID_SIGNING_TIME: string = '1.2.840.113549.1.9.5';
  private static readonly OID_CONTENT_TYPE: string = '1.2.840.113549.1.9.3';
  private static readonly OID_MESSAGE_DIGEST: string = '1.2.840.113549.1.9.4';

  static async sign(ctx: common.Context, srcPath: string, dstPath: string, profileBytes: Uint8Array,
    keyPem: string, caPem: string): Promise<string> {
    try {
      return await HapSigner.signInner(ctx, srcPath, dstPath, profileBytes, keyPem, caPem);
    } catch (e) {
      const err = e as Error;
      L.e('sign stack: ' + (err.stack === undefined ? err.message : err.stack));
      throw e as Error;
    }
  }

  private static async signInner(ctx: common.Context, srcPath: string, dstPath: string,
    profileBytes: Uint8Array, keyPem: string, caPem: string): Promise<string> {
    const profile = P7b.parse(profileBytes);
    L.i('sign profile type=' + profile.type + ' bundle=' + profile.bundleName +
      ' devices=' + profile.deviceIds.length + ' bytes=' + profileBytes.length);
    if (profile.type.toLowerCase() !== 'debug') {
      throw new Error('只接受调试 Profile（type=debug），当前 type=' + profile.type);
    }
    if (profile.deviceIds.length === 0) {
      throw new Error('该调试 Profile 没有绑定任何设备，手表会拒绝安装');
    }
    const bundle = profile.bundleName;
    const files = await HapSigner.collect(ctx, srcPath);
    if (files.size === 0) {
      throw new Error('不是有效的 .app / .hap（没找到 config.json）');
    }
    const cfg = files.get('config.json');
    if (cfg === undefined) {
      throw new Error('hap 中未找到 config.json');
    }
    const cfgText = U.str(cfg);
    const newCfg = HapSigner.replaceVersionCode(HapSigner.replaceJsonString(cfgText, 'bundleName', bundle), 0);
    if (newCfg !== cfgText) {
      files.set('config.json', U.utf8(newCfg));
    }

    const ub = HapSigner.binBuild(files, bundle);
    const offPro = ub.length + 16;
    const offSign = offPro + profileBytes.length;
    const head = U.catAll([
      ub,
      HapSigner.blockHead(0x02, 0x00, profileBytes.length, offPro),
      HapSigner.blockHead(0x00, 0x00, 0, offSign),
      profileBytes
    ]);
    if (head.length !== offSign) {
      throw new Error('块偏移计算错误');
    }
    const digest = await HapSigner.slicedSha256(head, 4096);
    const econtent = HapSigner.byteContent(digest);
    L.i('sign ub=' + ub.length + ' pro=' + profileBytes.length + ' head=' + head.length +
      ' offPro=' + offPro + ' offSign=' + offSign);
    L.i('sign digest=' + U.hex(digest));

    L.i('sign collect files=' + files.size + ' keyPem=' + keyPem.length + 'B caPem=' + caPem.length + 'B');
    const key = await Crypto.ecPrivateKey(keyPem);
    const chain: string[] = [];
    chain.push(profile.leafCertPem);
    for (const pem of HapSigner.pemCerts(caPem)) {
      chain.push(pem);
    }
    const ordered = await HapSigner.orderChain(chain);
    // 网页签名工具用 Profile 的生效时间当 signingTime，这里照抄
    const stamp = HapSigner.utcStamp(profile.notBefore > 100000000000 ? profile.notBefore : Date.now());
    L.i('sign chain=' + ordered.length + ' signTime=' + stamp);
    const cms = await HapSigner.buildCms(econtent, ordered, key, stamp);

    const total = offSign + cms.length;
    const sub = total - ub.length + 32;
    const finalBin = U.catAll([head, cms, HapSigner.signHead(sub)]);
    const zip = HapSigner.buildHapZip('signed.bin', finalBin);
    L.i('sign cms=' + cms.length + ' bin=' + finalBin.length + ' sub=' + sub + ' hap=' + zip.length);
    L.i('sign tail=' + U.hex(finalBin.slice(finalBin.length - 32)));

    const f = fs.openSync(dstPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    fs.writeSync(f.fd, U.arr2buf(zip));
    fs.closeSync(f);
    return 'bundle=' + bundle + '，文件 ' + files.size + ' 个，签名块 ' + finalBin.length + ' 字节';
  }

  /** 读取安装包 config.json 里的原始 bundleName（没有则返回空串） */
  static async readBundle(ctx: common.Context, srcPath: string): Promise<string> {
    try {
      const files = await HapSigner.collect(ctx, srcPath);
      const cfg = files.get('config.json');
      if (cfg === undefined) {
        return '';
      }
      const txt = U.str(cfg);
      const m = /"bundleName"\s*:\s*"([^"]+)"/.exec(txt);
      return m === null ? '' : m[1];
    } catch (e) {
      return '';
    }
  }

  /**
   * 按安卓 collectFromApp 同款逻辑收集文件，**保持 zip 本地头的物理顺序**：
   *   .app -> 找内层 .hap（多个时取最后一个，与 ZipFile 枚举一致）-> 按 LFH 顺序读全部条目
   *   .hap -> 直接按 LFH 顺序读
   * 跳过 signed.bin / META-INF。手表按顺序校验资源表，文件集合对但顺序乱会被静默拒装。
   */
  private static async collect(ctx: common.Context, srcPath: string): Promise<Map<string, Uint8Array>> {
    const srcBytes = HapSigner.readFileBytes(srcPath);
    const outer = new ZipReader(srcBytes);
    let innerEnt: ZipEnt | undefined = undefined;
    let innerName = '';
    for (const e of outer.ents) {
      if (e.name.endsWith('.hap')) {
        innerEnt = e;
        innerName = e.name;
      }
    }
    let zr: ZipReader = outer;
    let used = 'self';
    if (innerEnt !== undefined) {
      const innerData = await outer.read(innerEnt);
      const inner = new ZipReader(innerData);
      L.i('collect inner hap=' + innerName + ' ' + innerData.length + 'B cd=' + inner.ents.length);
      if (inner.hasConfig()) {
        zr = inner;
        used = innerName;
      }
    }
    let list = zr.localOrder();
    if (list.length === 0) {
      L.e('collect localOrder empty, fallback to central directory');
      list = zr.ents;
    }
    const out = new Map<string, Uint8Array>();
    for (const e of list) {
      if (e.name === 'signed.bin' || e.name.startsWith('META-INF/')) {
        continue;
      }
      out.set(e.name, await zr.read(e));
    }
    L.i('collect ordered files=' + out.size + ' lfh=' + list.length + ' from=' + used);
    return out;
  }

  private static walk(root: string, rel: string, out: Map<string, Uint8Array>): void {
    const dir = rel.length === 0 ? root : root + '/' + rel;
    const names = fs.listFileSync(dir);
    for (const n of names) {
      const r = rel.length === 0 ? n : rel + '/' + n;
      const full = root + '/' + r;
      const st = fs.statSync(full);
      if (st.isDirectory()) {
        HapSigner.walk(root, r, out);
      } else {
        const buf = new Uint8Array(st.size);
        const f = fs.openSync(full, fs.OpenMode.READ_ONLY);
        fs.readSync(f.fd, buf.buffer, { offset: 0, length: st.size });
        fs.closeSync(f);
        out.set(r, buf);
      }
    }
  }

  private static binBuild(files: Map<string, Uint8Array>, bundle: string): Uint8Array {
    const parts: Uint8Array[] = [];
    const bb = U.utf8(bundle);
    // 长度必须按**字节数**分配：中文/非 ASCII 包名字符数≠字节数，按字符数开会 set 越界
    const head = new Uint8Array(1 + 4 + bb.length);
    head[0] = 0xbe;
    head.set(U.int4(bb.length), 1);
    head.set(bb, 5);
    parts.push(head);
    files.forEach((content: Uint8Array, full: string) => {
      let fn = full;
      let relDir = '';
      const slash = full.lastIndexOf('/');
      if (slash >= 0) {
        fn = full.substring(slash + 1);
        relDir = '/' + full.substring(0, slash);
      }
      const fb = U.utf8(fn);
      const rb = U.utf8(relDir);
      parts.push(U.int4(fb.length));
      parts.push(fb);
      parts.push(U.int4(rb.length));
      parts.push(rb);
      const len8 = new Uint8Array(8);
      len8[4] = (content.length >>> 24) & 0xff;
      len8[5] = (content.length >>> 16) & 0xff;
      len8[6] = (content.length >>> 8) & 0xff;
      len8[7] = content.length & 0xff;
      parts.push(len8);
      parts.push(content);
    });
    return U.catAll(parts);
  }

  private static blockHead(t: number, tag: number, len: number, off: number): Uint8Array {
    return new Uint8Array([t, tag, (len >> 8) & 0xff, len & 0xff,
      (off >>> 24) & 0xff, (off >>> 16) & 0xff, (off >>> 8) & 0xff, off & 0xff]);
  }

  /**
   * 签名尾块（32 字节）：
   *   MARKER(20B "hw signed app   1000") + int4(sub) + {00 00 00 02 00 00 00 00}
   * 安卓原样：`o.write(new byte[]{0,0,0,2,0,0,0,0})` 紧跟在 sub 之后，
   * 即 0x02 落在 marker.length+7，不是 +8。鸿蒙旧代码写在 +8，
   * 尾块整体错位一字节，手表认不出签名头 -> 容器能装、图标不落地。
   */
  private static signHead(sub: number): Uint8Array {
    const marker = U.utf8('hw signed app   1000');
    const b = new Uint8Array(marker.length + 12);
    b.set(marker, 0);
    b[marker.length] = (sub >>> 24) & 0xff;
    b[marker.length + 1] = (sub >>> 16) & 0xff;
    b[marker.length + 2] = (sub >>> 8) & 0xff;
    b[marker.length + 3] = sub & 0xff;
    b[marker.length + 7] = 2;
    return b;
  }

  private static async slicedSha256(data: Uint8Array, chunk: number): Promise<Uint8Array> {
    const parts: Uint8Array[] = [];
    for (let off = 0; off < data.length; off += chunk) {
      parts.push(await Crypto.sha256(data.slice(off, Math.min(off + chunk, data.length))));
    }
    return Crypto.sha256(U.catAll(parts));
  }

  private static byteContent(digest: Uint8Array): Uint8Array {
    const size = 8 + 8 + digest.length;
    const b = new Uint8Array(8 + 8 + digest.length);
    b[0] = 0x31;
    b[1] = 0x30;
    b[2] = 0x30;
    b[3] = 0x30;
    b[4] = (size >> 8) & 0xff;
    b[5] = size & 0xff;
    b[6] = 0x00;
    b[7] = 0x01;
    b[8] = 0x00;
    b[9] = 0x88;
    b[10] = 0x00;
    b[11] = 0x06;
    b[12] = (digest.length >> 24) & 0xff;
    b[13] = (digest.length >> 16) & 0xff;
    b[14] = (digest.length >> 8) & 0xff;
    b[15] = digest.length & 0xff;
    b.set(digest, 16);
    return b;
  }

  private static async buildCms(econtent: Uint8Array, chainPems: string[], key: cryptoFramework.PriKey,
    signTime: string): Promise<Uint8Array> {
    const shaDigest = await Crypto.sha256(econtent);
    const attrs: Uint8Array[] = [
      Der.seq([Der.oid(HapSigner.OID_CONTENT_TYPE), Der.set([Der.oid(HapSigner.OID_DATA)])]),
      Der.seq([Der.oid(HapSigner.OID_SIGNING_TIME), Der.set([Der.utf8Time(signTime)])]),
      Der.seq([Der.oid(HapSigner.OID_MESSAGE_DIGEST), Der.set([Der.octet(shaDigest)])])
    ];
    const signedAttrsSet = Der.set(attrs);
    const signedAttrsField = Der.ctx(0xa0, U.catAll(attrs));
    const signatureValue = await Crypto.ecdsaSign(key, signedAttrsSet);
    L.i('cms attrs=' + signedAttrsSet.length + ' sig=' + signatureValue.length + 'B');
    L.i('cms attrshex=' + U.hex(signedAttrsSet));
    L.i('cms sighex=' + U.hex(signatureValue));
    const leafSpki = Crypto.spkiDer(P7b.fromPem(chainPems[0]));
    if (leafSpki !== undefined) {
      L.i('cms leafspki=' + U.hex(leafSpki));
    }
    const ok = await Crypto.verifyWithCert(chainPems[0], signedAttrsSet, signatureValue);
    if (!ok) {
      L.e('cms 自校验失败：签名与叶子证书不匹配（或签名编码不是 DER）');
    }

    const leafDer = P7b.fromPem(chainPems[0]);
    const leafKids = Der.first(leafDer) === undefined ? [] : (Der.first(leafDer) as DerNode).kids();
    const tbs = leafKids[0];
    const tbsKids = tbs.kids();
    let idx = 0;
    if (tbsKids[0].tag === 0xa0) {
      idx = 1;
    }
    const serialDer = tbsKids[idx].full();
    const issuerDer = tbsKids[idx + 2].full();
    const issuerAndSerial = Der.seq([issuerDer, serialDer]);
    const digestAlg = Der.seq([Der.oid(HapSigner.OID_SHA256), Der.nullValue()]);
    const sigAlg = Der.seq([Der.oid(HapSigner.OID_ECDSA_SHA256)]);
    const signerInfo = Der.seq([
      Der.integer(1), issuerAndSerial, digestAlg, signedAttrsField, sigAlg, Der.octet(signatureValue)
    ]);
    const certList: Uint8Array[] = [];
    for (const pem of chainPems) {
      certList.push(P7b.fromPem(pem));
    }
    const encap = Der.seq([Der.oid(HapSigner.OID_DATA), Der.ctx(0xa0, Der.octet(econtent))]);
    const digestAlgs = Der.set([Der.seq([Der.oid(HapSigner.OID_SHA256), Der.nullValue()])]);
    const certSet = Der.ctx(0xa0, U.catAll(certList));
    // ★ SignedData ::= SEQ{ version, digestAlgorithms, encapContentInfo,
    //                       [0] certificates, [1] crls, signerInfos }
    //   官方产出包（可安装的 2048）里 [1] crls 是一个**空的上下文标签 A1 00**，
    //   位置在 certificates 与 signerInfos 之间。手表按位置读字段，
    //   少了它就把 signerInfos 当成 crls 吃掉，然后"找不到签名者"→ 静默不装。
    //   安卓版没写这个字段（大概率也是坏的），以参考包为准。
    const crls = Der.ctx(0xa1, new Uint8Array(0));
    const signedData = Der.seq([Der.integer(1), digestAlgs, encap, certSet, crls, Der.set([signerInfo])]);
    return Der.seq([Der.oid(HapSigner.OID_SIGNED_DATA), Der.ctx(0xa0, signedData)]);
  }

  private static utcStamp(ms: number): string {
    const d = new Date(ms);
    const p = (n: number): string => n < 10 ? '0' + n : '' + n;
    return p(d.getUTCFullYear() % 100) + p(d.getUTCMonth() + 1) + p(d.getUTCDate()) +
      p(d.getUTCHours()) + p(d.getUTCMinutes()) + p(d.getUTCSeconds()) + 'Z';
  }

  /** 按 issuer/subject 关系把证书链排成「叶子 → 中间 → 根」 */
  private static async orderChain(pems: string[]): Promise<string[]> {
    const n = pems.length;
    if (n <= 1) {
      return pems;
    }
    const subj: string[] = [];
    const iss: string[] = [];
    for (const pem of pems) {
      const d = P7b.fromPem(pem);
      const ci = Der.first(d);
      if (ci === undefined) {
        return pems;
      }
      const tbs = ci.kids()[0];
      const k = tbs.kids();
      let idx = 0;
      if (k[0].tag === 0xa0) {
        idx = 1;
      }
      iss.push(await HapSigner.hashOf(k[idx + 2].full()));
      subj.push(await HapSigner.hashOf(k[idx + 4].full()));
    }
    let leaf = -1;
    for (let i = 0; i < n; i++) {
      let used = false;
      for (let j = 0; j < n; j++) {
        if (i !== j && iss[j] === subj[i]) {
          used = true;
          break;
        }
      }
      if (!used) {
        leaf = i;
        break;
      }
    }
    const out: string[] = [];
    if (leaf < 0) {
      return pems;
    }
    let cur = leaf;
    let guard = 0;
    while (cur >= 0 && guard++ < 8) {
      out.push(pems[cur]);
      if (subj[cur] === iss[cur]) {
        break;
      }
      let next = -1;
      for (let j = 0; j < n; j++) {
        if (j !== cur && subj[j] === iss[cur]) {
          next = j;
          break;
        }
      }
      cur = next;
    }
    return out;
  }

  private static async hashOf(der: Uint8Array): Promise<string> {
    return U.hex(await Crypto.sha256(der));
  }

  private static pemCerts(pemText: string): string[] {
    const out: string[] = [];
    const re = /-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g;
    let m = re.exec(pemText);
    while (m !== null) {
      out.push(m[0]);
      m = re.exec(pemText);
    }
    return out;
  }

  private static replaceVersionCode(json: string, code: number): string {
    return json.replace(/"code"\s*:\s*\d+/, '"code":' + code);
  }

  private static replaceJsonString(json: string, key: string, value: string): string {
    const re = new RegExp('"' + key + '"\\s*:\\s*"(?:[^"\\\\]|\\\\.)*"');
    const m = re.exec(json);
    if (m === null) {
      return json;
    }
    const hit = m[0];
    const c = hit.indexOf(':');
    // 与安卓逐字节一致：只换 value，**保留 key 与冒号之间的原有空白**
    const replaced = hit.substring(0, c + 1) + '"' + value + '"';
    return json.substring(0, m.index) + replaced + json.substring(m.index + hit.length);
  }

  private static buildHapZip(name: string, data: Uint8Array): Uint8Array {
    const nb = U.utf8(name);
    const crc = HapSigner.crc32(data);
    const sz = data.length;
    const dt = ((2026 - 1980) << 9) | (11 << 5) | 21;
    const tm = (12 << 11) | (35 << 5) | 7;

    const lfh: number[] = [];
    HapSigner.le32(lfh, 0x04034b50);
    HapSigner.le16(lfh, 10);
    HapSigner.le16(lfh, 0);
    HapSigner.le16(lfh, 0);
    HapSigner.le16(lfh, tm);
    HapSigner.le16(lfh, dt);
    HapSigner.le32(lfh, crc);
    HapSigner.le32(lfh, sz);
    HapSigner.le32(lfh, sz);
    HapSigner.le16(lfh, nb.length);
    HapSigner.le16(lfh, 0);
    const lfhBytes = U.cat(U.catAll([new Uint8Array(lfh), nb]), data);

    const cdh: number[] = [];
    HapSigner.le32(cdh, 0x02014b50);
    // 对齐参考包（可安装的 2048）：version made by = 0x0014，version needed = 0x000a
    HapSigner.le16(cdh, 0x0014);
    HapSigner.le16(cdh, 10);
    HapSigner.le16(cdh, 0);
    HapSigner.le16(cdh, 0);
    HapSigner.le16(cdh, tm);
    HapSigner.le16(cdh, dt);
    HapSigner.le32(cdh, crc);
    HapSigner.le32(cdh, sz);
    HapSigner.le32(cdh, sz);
    HapSigner.le16(cdh, nb.length);
    HapSigner.le16(cdh, 0);
    HapSigner.le16(cdh, 0);
    HapSigner.le16(cdh, 0);
    HapSigner.le16(cdh, 0);
    HapSigner.le32(cdh, 0);
    HapSigner.le32(cdh, 0);
    const cdhBytes = U.catAll([new Uint8Array(cdh), nb]);

    const eocd: number[] = [];
    HapSigner.le32(eocd, 0x06054b50);
    HapSigner.le16(eocd, 0);
    HapSigner.le16(eocd, 0);
    HapSigner.le16(eocd, 1);
    HapSigner.le16(eocd, 1);
    HapSigner.le32(eocd, cdhBytes.length);
    HapSigner.le32(eocd, lfhBytes.length);
    HapSigner.le16(eocd, 0);
    return U.catAll([lfhBytes, cdhBytes, new Uint8Array(eocd)]);
  }

  private static crc32(d: Uint8Array): number {
    let crc = 0xffffffff;
    for (let i = 0; i < d.length; i++) {
      crc ^= d[i];
      for (let j = 0; j < 8; j++) {
        crc = (crc >>> 1) ^ ((crc & 1) !== 0 ? 0xedb88320 : 0);
      }
    }
    return (crc ^ 0xffffffff) >>> 0;
  }

  private static le16(out: number[], v: number): void {
    out.push(v & 0xff, (v >>> 8) & 0xff);
  }

  private static le32(out: number[], v: number): void {
    out.push(v & 0xff, (v >>> 8) & 0xff, (v >>> 16) & 0xff, (v >>> 24) & 0xff);
  }
}

