import { util } from '@kit.ArkTS';

export class U {
  static utf8(s: string): Uint8Array {
    // 鸿蒙 TextEncoder.encodeInto('') 返回 undefined，空串必须自己兜底
    if (s.length === 0) {
      return new Uint8Array(0);
    }
    const out = new util.TextEncoder().encodeInto(s);
    return out === undefined ? new Uint8Array(0) : out;
  }

  static str(b: Uint8Array): string {
    return util.TextDecoder.create('utf-8').decodeToString(b);
  }

  static hex(b: Uint8Array): string {
    let s = '';
    for (let i = 0; i < b.length; i++) {
      const v = b[i] & 0xff;
      s += (v < 16 ? '0' : '') + v.toString(16);
    }
    return s;
  }

  static unhex(s: string): Uint8Array {
    const out = new Uint8Array(Math.floor(s.length / 2));
    for (let i = 0; i < out.length; i++) {
      out[i] = parseInt(s.substring(i * 2, i * 2 + 2), 16);
    }
    return out;
  }

  static cat(a: Uint8Array, b: Uint8Array): Uint8Array {
    const out = new Uint8Array(a.length + b.length);
    out.set(a, 0);
    out.set(b, a.length);
    return out;
  }

  static catAll(list: Uint8Array[]): Uint8Array {
    let n = 0;
    for (const x of list) {
      n += x.length;
    }
    const out = new Uint8Array(n);
    let off = 0;
    for (const x of list) {
      out.set(x, off);
      off += x.length;
    }
    return out;
  }

  static slice(b: Uint8Array, start: number, end: number): Uint8Array {
    return b.slice(start, end);
  }

  static int4(v: number): Uint8Array {
    const b = new Uint8Array(4);
    b[0] = (v >>> 24) & 0xff;
    b[1] = (v >>> 16) & 0xff;
    b[2] = (v >>> 8) & 0xff;
    b[3] = v & 0xff;
    return b;
  }

  static int8(v: number): Uint8Array {
    const b = new Uint8Array(8);
    let x = v;
    for (let i = 7; i >= 0; i--) {
      b[i] = x & 0xff;
      x = Math.floor(x / 256);
    }
    return b;
  }

  static readInt(b: Uint8Array, off: number, len: number): number {
    let v = 0;
    for (let i = 0; i < len; i++) {
      v = v * 256 + (b[off + i] & 0xff);
    }
    return v;
  }

  static eq(a: Uint8Array, b: Uint8Array): boolean {
    if (a.length !== b.length) {
      return false;
    }
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) {
        return false;
      }
    }
    return true;
  }

  static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout(() => resolve(), ms);
    });
  }

  static buf2arr(ab: ArrayBuffer): Uint8Array {
    return new Uint8Array(ab.slice(0));
  }

  static arr2buf(a: Uint8Array): ArrayBuffer {
    const ab = new ArrayBuffer(a.length);
    new Uint8Array(ab).set(a);
    return ab;
  }

  static humanSize(n: number): string {
    if (n < 1024) {
      return n + ' B';
    }
    if (n < 1024 * 1024) {
      return (n / 1024).toFixed(0) + ' KB';
    }
    return (n / 1024 / 1024).toFixed(2) + ' MB';
  }

  static mask(s: string): string {
    if (s.length <= 6) {
      return s;
    }
    return s.substring(0, 3) + '...' + s.substring(s.length - 3);
  }
}

/** 简单的键值存储封装（等价 SharedPreferences） */
export class KV {
  private p: Map<string, string> = new Map<string, string>();
  private file: string = '';
  private ready: boolean = false;

  constructor(file: string) {
    this.file = file;
  }

  load(json: string): void {
    try {
      const obj = JSON.parse(json) as Record<string, string>;
      const keys = Object.keys(obj);
      for (const k of keys) {
        this.p.set(k, obj[k]);
      }
    } catch (e) {
      // 忽略损坏数据
    }
    this.ready = true;
  }

  get(k: string, def: string): string {
    const v = this.p.get(k);
    return v === undefined ? def : v;
  }

  put(k: string, v: string): void {
    this.p.set(k, v);
  }

  remove(k: string): void {
    this.p.delete(k);
  }

  keys(): string[] {
    const r: string[] = [];
    this.p.forEach((v: string, k: string) => {
      r.push(k);
    });
    return r;
  }

  dump(): string {
    const o: Record<string, string> = {};
    this.p.forEach((v: string, k: string) => {
      o[k] = v;
    });
    return JSON.stringify(o);
  }
}
