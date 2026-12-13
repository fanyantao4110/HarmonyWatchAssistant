import { U } from '../common/Util';

export class DerNode {
  data: Uint8Array;
  tag: number = 0;
  start: number = 0;
  header: number = 0;
  len: number = 0;

  constructor(data: Uint8Array, start: number) {
    this.data = data;
    this.start = start;
    this.tag = data[start];
    let i = start + 1;
    let l = data[i];
    i++;
    if ((l & 0x80) !== 0) {
      const n = l & 0x7f;
      l = 0;
      for (let k = 0; k < n; k++) {
        l = (l << 8) | data[i];
        i++;
      }
    }
    this.header = i - start;
    this.len = l;
  }

  value(): Uint8Array {
    return this.data.slice(this.start + this.header, this.start + this.header + this.len);
  }

  full(): Uint8Array {
    return this.data.slice(this.start, this.start + this.header + this.len);
  }

  end(): number {
    return this.start + this.header + this.len;
  }

  kids(): DerNode[] {
    const out: DerNode[] = [];
    let p = this.start + this.header;
    const stop = p + this.len;
    while (p < stop) {
      const n = new DerNode(this.data, p);
      if (n.len < 0 || n.end() > stop) {
        break;
      }
      out.push(n);
      p = n.end();
    }
    return out;
  }

  isCtx(): boolean {
    return (this.tag & 0xe0) === 0xa0;
  }
}

export class Der {
  static readonly SEQ: number = 0x30;
  static readonly SET: number = 0x31;
  static readonly INT: number = 0x02;
  static readonly OCTET: number = 0x04;
  static readonly OID: number = 0x06;
  static readonly UTC: number = 0x17;
  static readonly NULL: number = 0x05;

  static len(n: number): Uint8Array {
    if (n < 0x80) {
      return new Uint8Array([n]);
    }
    if (n <= 0xff) {
      return new Uint8Array([0x81, n]);
    }
    if (n <= 0xffff) {
      return new Uint8Array([0x82, (n >> 8) & 0xff, n & 0xff]);
    }
    return new Uint8Array([0x83, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff]);
  }

  static tlv(tag: number, content: Uint8Array): Uint8Array {
    return U.catAll([new Uint8Array([tag]), Der.len(content.length), content]);
  }

  static seq(parts: Uint8Array[]): Uint8Array {
    return Der.tlv(Der.SEQ, U.catAll(parts));
  }

  static set(parts: Uint8Array[]): Uint8Array {
    return Der.tlv(Der.SET, U.catAll(parts));
  }

  static ctx(tag: number, content: Uint8Array): Uint8Array {
    return Der.tlv(tag, content);
  }

  static integer(v: number): Uint8Array {
    const b: number[] = [];
    let x = v;
    if (x === 0) {
      b.push(0);
    }
    while (x > 0) {
      b.unshift(x & 0xff);
      x = Math.floor(x / 256);
    }
    if ((b[0] & 0x80) !== 0) {
      b.unshift(0);
    }
    return Der.tlv(Der.INT, new Uint8Array(b));
  }

  static octet(d: Uint8Array): Uint8Array {
    return Der.tlv(Der.OCTET, d);
  }

  static nullValue(): Uint8Array {
    return new Uint8Array([0x05, 0x00]);
  }

  static utf8Time(s: string): Uint8Array {
    return Der.tlv(0x17, U.utf8(s));
  }

  static oid(str: string): Uint8Array {
    const parts = str.split('.');
    const body: number[] = [];
    const first = Number(parts[0]) * 40 + Number(parts[1]);
    body.push(first);
    for (let i = 2; i < parts.length; i++) {
      let v = Number(parts[i]);
      const tmp: number[] = [];
      tmp.push(v & 0x7f);
      v = Math.floor(v / 128);
      while (v > 0) {
        tmp.push((v & 0x7f) | 0x80);
        v = Math.floor(v / 128);
      }
      for (let k = tmp.length - 1; k >= 0; k--) {
        body.push(tmp[k]);
      }
    }
    return Der.tlv(Der.OID, new Uint8Array(body));
  }

  static first(data: Uint8Array): DerNode | undefined {
    if (data.length < 2) {
      return undefined;
    }
    return new DerNode(data, 0);
  }
}
