import { U } from '../common/Util';

export class TlvEntry {
  tag: number;
  value: Uint8Array;

  constructor(tag: number, value: Uint8Array) {
    this.tag = tag;
    this.value = value;
  }
}

export class Tlv {
  entries: TlvEntry[] = [];
  /** parse 提前中断（尾部还有字节没解出来）：说明包被截断或 TLV 结构不认识 */
  cut: boolean = false;
  /** cut 时还剩多少字节没解出来，日志里直接写出来省得再猜 */
  rest: number = 0;

  put(tag: number, value: Uint8Array): Tlv {
    this.entries.push(new TlvEntry(tag, value));
    return this;
  }

  putByte(tag: number, v: number): Tlv {
    return this.put(tag, new Uint8Array([v & 0xff]));
  }

  putInt(tag: number, v: number): Tlv {
    return this.put(tag, U.int4(v));
  }

  putStr(tag: number, s: string): Tlv {
    return this.put(tag, U.utf8(s));
  }

  putEmpty(tag: number): Tlv {
    return this.put(tag, new Uint8Array(0));
  }

  first(tag: number): Uint8Array | undefined {
    for (const e of this.entries) {
      if (e.tag === tag) {
        return e.value;
      }
    }
    return undefined;
  }

  all(tag: number): Uint8Array[] {
    const r: Uint8Array[] = [];
    for (const e of this.entries) {
      if (e.tag === tag) {
        r.push(e.value);
      }
    }
    return r;
  }

  contains(tag: number): boolean {
    return this.first(tag) !== undefined;
  }

  /** 已解析出的标签序列，诊断用 */
  tags(): number[] {
    const r: number[] = [];
    for (const e of this.entries) {
      r.push(e.tag);
    }
    return r;
  }

  firstByte(tag: number, def: number): number {
    const b = this.first(tag);
    if (b === undefined || b.length === 0) {
      return def;
    }
    return b[0] & 0xff;
  }

  firstAsInteger(tag: number, def: number): number {
    const b = this.first(tag);
    if (b === undefined || b.length === 0) {
      return def;
    }
    if (b.length === 1) {
      return b[0] & 0xff;
    }
    if (b.length === 2) {
      return ((b[0] & 0xff) << 8) | (b[1] & 0xff);
    }
    if (b.length >= 4) {
      const v = ((b[0] & 0xff) << 24) | ((b[1] & 0xff) << 16) | ((b[2] & 0xff) << 8) | (b[3] & 0xff);
      return v;
    }
    let v = 0;
    for (let i = 0; i < b.length; i++) {
      v = (v << 8) | (b[i] & 0xff);
    }
    return v;
  }

  firstString(tag: number): string {
    const b = this.first(tag);
    if (b === undefined) {
      return '';
    }
    return U.str(b);
  }

  objects(tag: number, sub: number): Tlv[] {
    const r: Tlv[] = [];
    const b = this.first(tag);
    if (b === undefined) {
      return r;
    }
    const outer = Tlv.parse(b);
    for (const e of outer.entries) {
      if (e.tag === sub) {
        r.push(Tlv.parse(e.value));
      }
    }
    return r;
  }

  /**
   * 可读转储：一行一个标签，值能当 TLV 解开的就递归展开。
   * 目的是把「设备到底返回了什么」原样摊开给人看——文本按文本打（含中文），
   * 二进制打完整 hex，解不动的尾部单独标出来。
   */
  tree(depth: number): string {
    if (depth > Tlv.TREE_DEPTH) {
      return '';
    }
    const pad = Tlv.padOf(depth);
    let s = '';
    for (const e of this.entries) {
      const v = e.value;
      s += pad + e.tag + '(' + v.length + ')';
      if (v.length === 0) {
        s += ' -\n';
        continue;
      }
      const txt = Tlv.asText(v);
      if (txt.length > 0) {
        s += ' "' + (txt.length > Tlv.TREE_TEXT_CAP ?
          txt.substring(0, Tlv.TREE_TEXT_CAP) + '…(+' + (txt.length - Tlv.TREE_TEXT_CAP) + ' 字符)' : txt) + '"\n';
        continue;
      }
      const sub = Tlv.parse(v);
      if (sub.entries.length >= 2 && !sub.cut && v.length >= 6) {
        s += ' {\n' + sub.tree(depth + 1) + pad + '}\n';
        continue;
      }
      s += ' ' + Tlv.hexBlock(v, pad) + '\n';
    }
    if (this.cut) {
      s += pad + '!' + this.rest + ' 字节未能解析（包被截断或不是 TLV）\n';
    }
    return s;
  }

  private static padOf(depth: number): string {
    let s = '';
    for (let i = 0; i < depth; i++) {
      s += '  ';
    }
    return s;
  }

  /** 完整 hex，每 48 字节换行；超过 TREE_HEX_CAP 才截断并标出剩余 */
  private static hexBlock(v: Uint8Array, pad: string): string {
    const cap = v.length > Tlv.TREE_HEX_CAP ? Tlv.TREE_HEX_CAP : v.length;
    let s = '';
    for (let i = 0; i < cap; i++) {
      if (i > 0 && i % 48 === 0) {
        s += '\n' + pad + '  ';
      }
      const b = v[i] & 0xff;
      s += (b < 16 ? '0' : '') + b.toString(16);
    }
    if (v.length > cap) {
      s += '…(+' + (v.length - cap) + 'B)';
    }
    return s;
  }

  /**
   * 是不是「人能读的文本」：UTF-8 能整段还原、且没有控制字符。
   * 只用 ASCII 判会把中文设备名当二进制打。
   */
  private static asText(v: Uint8Array): string {
    const txt = U.str(v);
    if (txt.length === 0) {
      return '';
    }
    for (let i = 0; i < txt.length; i++) {
      const c = txt.charCodeAt(i);
      if (c === 9 || c === 10 || c === 13) {
        continue;
      }
      if (c < 32 || c === 127) {
        return '';
      }
    }
    // 反向编码一次，长度对得上说明这串字节本来就是合法 UTF-8
    if (U.utf8(txt).length !== v.length) {
      return '';
    }
    return txt;
  }

  static readonly TREE_DEPTH: number = 6;
  static readonly TREE_TEXT_CAP: number = 4000;
  static readonly TREE_HEX_CAP: number = 1024;

  serialize(): Uint8Array {
    const parts: Uint8Array[] = [];
    for (const e of this.entries) {
      parts.push(new Uint8Array([e.tag & 0xff]));
      parts.push(Tlv.varInt(e.value.length));
      parts.push(e.value);
    }
    return U.catAll(parts);
  }

  static varInt(n: number): Uint8Array {
    const tmp: number[] = [];
    let v = n;
    do {
      tmp.push(v & 0x7f);
      v = v >>> 7;
    } while (v !== 0);
    const out = new Uint8Array(tmp.length);
    for (let i = 0; i < tmp.length; i++) {
      const b = tmp[tmp.length - 1 - i];
      out[i] = i === tmp.length - 1 ? b : (b | 0x80);
    }
    return out;
  }

  static parse(data: Uint8Array): Tlv {
    const t = new Tlv();
    let i = 0;
    while (i < data.length) {
      const tag = data[i];
      i++;
      let len = 0;
      let shift = 0;
      let ok = false;
      while (i < data.length) {
        const b = data[i];
        i++;
        len = (len << 7) | (b & 0x7f);
        if ((b & 0x80) === 0) {
          ok = true;
          break;
        }
        shift++;
        if (shift > 4) {
          break;
        }
      }
      if (!ok || len < 0 || i + len > data.length) {
        break;
      }
      t.entries.push(new TlvEntry(tag, data.slice(i, i + len)));
      i += len;
    }
    t.cut = i < data.length;
    t.rest = data.length - i;
    return t;
  }
}

export class Packet {
  serviceId: number;
  commandId: number;
  tlv: Tlv;
  payload: Uint8Array;
  sliceFlag: number;
  sliceIndex: number;

  constructor(sid: number, cid: number, tlv: Tlv, payload: Uint8Array, flag: number, idx: number) {
    this.serviceId = sid;
    this.commandId = cid;
    this.tlv = tlv;
    this.payload = payload;
    this.sliceFlag = flag;
    this.sliceIndex = idx;
  }
}

export class Proto {
  static readonly MAGIC: number = 90;

  static crc16(data: Uint8Array): number {
    let crc = 0;
    for (let i = 0; i < data.length; i++) {
      crc ^= (data[i] & 0xff) << 8;
      for (let j = 0; j < 8; j++) {
        crc = ((crc & 0x8000) !== 0) ? ((crc << 1) ^ 0x1021) : (crc << 1);
        crc &= 0xffff;
      }
    }
    return crc & 0xffff;
  }

  static frame(sid: number, cid: number, tlv: Tlv): Uint8Array {
    return Proto.frameRaw(sid, cid, tlv.serialize());
  }

  static frameRaw(sid: number, cid: number, payload: Uint8Array): Uint8Array {
    const head = new Uint8Array(6 + payload.length);
    head[0] = Proto.MAGIC;
    const len = payload.length + 3;
    head[1] = (len >> 8) & 0xff;
    head[2] = len & 0xff;
    head[3] = 0;
    head[4] = sid & 0xff;
    head[5] = cid & 0xff;
    head.set(payload, 6);
    const crc = Proto.crc16(head);
    const out = new Uint8Array(head.length + 2);
    out.set(head, 0);
    out[head.length] = (crc >> 8) & 0xff;
    out[head.length + 1] = crc & 0xff;
    return out;
  }

  /** 分片组帧，maxFrame 为单帧最大字节数（含头尾） */
  static frames(sid: number, cid: number, payload: Uint8Array, maxFrame: number): Uint8Array[] {
    const limit = maxFrame > 8 ? maxFrame : 244;
    // 单帧容量：5 字节基本头 + 2 字节 CRC；首帧还要塞 sid/cid
    if (payload.length + 2 <= limit - 7) {
      return [Proto.frameRaw(sid, cid, payload)];
    }
    const out: Uint8Array[] = [];
    let off = 0;
    let idx = 0;
    while (off < payload.length) {
      const first = idx === 0;
      const cap = first ? limit - 9 : limit - 7;
      const n = Math.min(cap, payload.length - off);
      const last = off + n >= payload.length;
      const flagByte = last ? 3 : (first ? 1 : 2);
      // len 字段 = flag + seq + [sid + cid] + data
      const len = 2 + (first ? 2 : 0) + n;
      const total = 5 + len;
      const frame = new Uint8Array(total);
      frame[0] = Proto.MAGIC;
      frame[1] = (len >> 8) & 0xff;
      frame[2] = len & 0xff;
      frame[3] = flagByte;
      frame[4] = idx & 0xff;
      let p = 5;
      if (first) {
        frame[p] = sid & 0xff;
        frame[p + 1] = cid & 0xff;
        p += 2;
      }
      frame.set(payload.slice(off, off + n), p);
      const crc = Proto.crc16(frame.slice(0, frame.length - 2));
      frame[frame.length - 2] = (crc >> 8) & 0xff;
      frame[frame.length - 1] = crc & 0xff;
      out.push(frame);
      off += n;
      idx++;
    }
    return out;
  }

  /**
   * 传输层再切片（对应安卓 HuaweiProtocol.transportChunks）。
   * SPP 是流式，整帧直接写；GATT 单次写入受 MTU 限制，一帧可能要拆成多次。
   */
  static transportChunks(frames: Uint8Array[], maxChunk: number): Uint8Array[] {
    const out: Uint8Array[] = [];
    if (maxChunk <= 0) {
      return out;
    }
    for (const f of frames) {
      if (f === undefined || f.length === 0) {
        continue;
      }
      for (let i = 0; i < f.length; i += maxChunk) {
        out.push(f.slice(i, Math.min(f.length, i + maxChunk)));
      }
    }
    return out;
  }

  /** 从缓冲里解析一个完整包；返回 null 表示数据还不够 */
  static parseOne(buf: Uint8Array): Packet | undefined {
    if (buf.length < 7 || buf[0] !== Proto.MAGIC) {
      return undefined;
    }
    const len = ((buf[1] & 0xff) << 8) | (buf[2] & 0xff);
    if (len < 3 || len + 5 > buf.length) {
      return undefined;
    }
    const flag = buf[3];
    let p = 4;
    let idx = 0;
    if (flag === 1 || flag === 2 || flag === 3) {
      idx = buf[4];
      p = 5;
    }
    const bodyLen = len - (p - 3);
    if (bodyLen < 0) {
      return undefined;
    }
    const body = buf.slice(p, p + bodyLen);
    const crcOff = p + bodyLen;
    const crc = ((buf[crcOff] & 0xff) << 8) | (buf[crcOff + 1] & 0xff);
    if (Proto.crc16(buf.slice(0, crcOff)) !== crc) {
      return undefined;
    }
    const sid = body.length > 0 ? body[0] : 0;
    const cid = body.length > 1 ? body[1] : 0;
    const tlv = Tlv.parse(body.length > 2 ? body.slice(2) : new Uint8Array(0));
    return new Packet(sid, cid, tlv, body, flag, idx);
  }

  static needLength(buf: Uint8Array): number {
    if (buf.length < 3) {
      return 0;
    }
    const len = ((buf[1] & 0xff) << 8) | (buf[2] & 0xff);
    return len + 5;
  }

  static parsePayload(data: Uint8Array): Packet {
    const sid = data.length > 0 ? data[0] : 0;
    const cid = data.length > 1 ? data[1] : 0;
    return new Packet(sid, cid, Tlv.parse(data.length > 2 ? data.slice(2) : new Uint8Array(0)), data, 0, 0);
  }
}
