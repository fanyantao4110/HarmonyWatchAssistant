/**
 * 纯 ArkTS 的 AES-128-CBC 解密。
 *
 * 存在的意义：cryptoFramework 的对称解密在某些机型/版本上会直接抛错
 * （错误还会被上层 catch 吞掉），导致配对 PIN 无论如何都解不开。
 * 这里按 FIPS-197 自实现一份，只用于小数据（PIN / 密钥块），性能足够。
 */

export class Aes {
  private static sb: Uint8Array | undefined = undefined;
  private static isb: Uint8Array | undefined = undefined;

  private static rotl8(x: number, n: number): number {
    return ((x << n) | (x >> (8 - n))) & 0xff;
  }

  /** GF(2^8) 乘法 */
  private static mul(a: number, b: number): number {
    let p = 0;
    let x = a & 0xff;
    let y = b & 0xff;
    for (let i = 0; i < 8; i++) {
      if ((y & 1) !== 0) {
        p ^= x;
      }
      const hi = x & 0x80;
      x = (x << 1) & 0xff;
      if (hi !== 0) {
        x ^= 0x1b;
      }
      y >>= 1;
    }
    return p & 0xff;
  }

  private static pow(a: number, n: number): number {
    let r = 1;
    let base = a & 0xff;
    let e = n;
    while (e > 0) {
      if ((e & 1) !== 0) {
        r = Aes.mul(r, base);
      }
      base = Aes.mul(base, base);
      e >>= 1;
    }
    return r;
  }

  /** S 盒与逆 S 盒按定义生成，避免手抄 256 项常量出错 */
  private static boxes(): Uint8Array[] {
    if (Aes.sb === undefined || Aes.isb === undefined) {
      const s = new Uint8Array(256);
      const inv = new Uint8Array(256);
      for (let i = 0; i < 256; i++) {
        const x = i === 0 ? 0 : Aes.pow(i, 254);
        const v = (x ^ Aes.rotl8(x, 1) ^ Aes.rotl8(x, 2) ^ Aes.rotl8(x, 3) ^ Aes.rotl8(x, 4) ^ 0x63) & 0xff;
        s[i] = v;
        inv[v] = i;
      }
      Aes.sb = s;
      Aes.isb = inv;
    }
    const out: Uint8Array[] = [Aes.sb, Aes.isb];
    return out;
  }

  /** AES-128 密钥扩展：11 轮 × 16 字节 = 176 */
  private static expandKey(key: Uint8Array): Uint8Array {
    const sb = Aes.boxes()[0];
    const w = new Uint8Array(176);
    w.set(key.slice(0, 16), 0);
    let i = 16;
    let rcon = 1;
    while (i < 176) {
      let t0 = w[i - 4];
      let t1 = w[i - 3];
      let t2 = w[i - 2];
      let t3 = w[i - 1];
      if (i % 16 === 0) {
        const n0 = t0;
        t0 = sb[t1] ^ rcon;
        t1 = sb[t2];
        t2 = sb[t3];
        t3 = sb[n0];
        rcon = Aes.mul(rcon, 2);
      }
      w[i] = w[i - 16] ^ t0;
      w[i + 1] = w[i - 15] ^ t1;
      w[i + 2] = w[i - 14] ^ t2;
      w[i + 3] = w[i - 13] ^ t3;
      i += 4;
    }
    return w;
  }

  private static addRoundKey(s: Uint8Array, w: Uint8Array, r: number): void {
    for (let i = 0; i < 16; i++) {
      s[i] = (s[i] ^ w[r * 16 + i]) & 0xff;
    }
  }

  private static invShiftRows(s: Uint8Array): void {
    const t = new Uint8Array(s);
    for (let r = 1; r < 4; r++) {
      for (let c = 0; c < 4; c++) {
        s[r + 4 * c] = t[r + 4 * ((c - r + 4) % 4)];
      }
    }
  }

  private static invSubBytes(s: Uint8Array): void {
    const isb = Aes.boxes()[1];
    for (let i = 0; i < 16; i++) {
      s[i] = isb[s[i]];
    }
  }

  private static invMixColumns(s: Uint8Array): void {
    const m: number[] = [14, 11, 13, 9];
    for (let c = 0; c < 4; c++) {
      const a: number[] = [s[4 * c], s[4 * c + 1], s[4 * c + 2], s[4 * c + 3]];
      for (let r = 0; r < 4; r++) {
        let v = 0;
        for (let k = 0; k < 4; k++) {
          v ^= Aes.mul(a[k], m[(k - r + 4) % 4]);
        }
        s[4 * c + r] = v & 0xff;
      }
    }
  }

  private static decryptBlock(block: Uint8Array, w: Uint8Array): Uint8Array {
    const s = new Uint8Array(block);
    Aes.addRoundKey(s, w, 10);
    for (let r = 9; r >= 1; r--) {
      Aes.invShiftRows(s);
      Aes.invSubBytes(s);
      Aes.addRoundKey(s, w, r);
      Aes.invMixColumns(s);
    }
    Aes.invShiftRows(s);
    Aes.invSubBytes(s);
    Aes.addRoundKey(s, w, 0);
    return s;
  }

  /** AES-128-CBC 解密（不做填充处理） */
  static cbcDecrypt(key: Uint8Array, iv: Uint8Array, ct: Uint8Array): Uint8Array {
    const w = Aes.expandKey(key);
    const out = new Uint8Array(ct.length);
    let prev = new Uint8Array(iv);
    let off = 0;
    while (off + 16 <= ct.length) {
      const c = ct.slice(off, off + 16);
      const d = Aes.decryptBlock(c, w);
      for (let i = 0; i < 16; i++) {
        out[off + i] = d[i] ^ prev[i];
      }
      prev = c;
      off += 16;
    }
    return out;
  }

  /** PKCS7 去填充；填充非法返回 undefined */
  static unpad(b: Uint8Array): Uint8Array | undefined {
    if (b.length === 0) {
      return undefined;
    }
    const n = b[b.length - 1] & 0xff;
    if (n < 1 || n > 16 || n > b.length) {
      return undefined;
    }
    for (let i = b.length - n; i < b.length; i++) {
      if ((b[i] & 0xff) !== n) {
        return undefined;
      }
    }
    return b.slice(0, b.length - n);
  }
}
