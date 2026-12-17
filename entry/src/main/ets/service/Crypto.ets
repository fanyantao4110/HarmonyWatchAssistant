import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { U } from '../common/Util';
import { L } from '../common/Log';
import { Aes } from './Aes';
import { Der } from './Der';
import { P7b } from './P7b';

/**
 * 加密能力封装：SHA-256 / HMAC-SHA256 / HKDF / AES-GCM / AES-CBC。
 * 与 Android 版 HuaweiCryptoSupport 对应。
 */
export class Crypto {
  /** 最近一次 AES-CBC 解密的失败原因，用于在运行日志里定位 cryptoFramework 兼容性问题 */
  static lastAesError: string = '';

  static async sha256(data: Uint8Array): Promise<Uint8Array> {
    const md = cryptoFramework.createMd('SHA256');
    await md.update({ data: data });
    const out = await md.digest();
    return out.data;
  }

  static async hmac(key: Uint8Array, data: Uint8Array): Promise<Uint8Array> {
    const gen = cryptoFramework.createSymKeyGenerator('HMAC');
    const k = gen.convertKeySync({ data: key });
    const mac = cryptoFramework.createMac('SHA256');
    await mac.init(k);
    await mac.update({ data: data });
    const out = await mac.doFinal();
    return out.data;
  }

  static async hkdf(ikm: Uint8Array, salt: Uint8Array, info: Uint8Array, len: number): Promise<Uint8Array> {
    const prk = await Crypto.hmac(salt, ikm);
    const parts: Uint8Array[] = [];
    let prev = new Uint8Array(0);
    const n = Math.ceil(len / 32);
    for (let i = 1; i <= n; i++) {
      prev = await Crypto.hmac(prk, U.catAll([prev, info, new Uint8Array([i])]));
      parts.push(prev);
    }
    return U.catAll(parts).slice(0, len);
  }

  private static symKey(key: Uint8Array): cryptoFramework.SymKey {
    const gen = cryptoFramework.createSymKeyGenerator(key.length === 16 ? 'AES128' : 'AES256');
    return gen.convertKeySync({ data: key });
  }

  static async aesGcmEncrypt(key: Uint8Array, iv: Uint8Array, plain: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
    const cipher = cryptoFramework.createCipher(key.length === 16 ? 'AES128|GCM|NoPadding' : 'AES256|GCM|NoPadding');
    const params: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec',
      iv: { data: iv },
      aad: { data: aad },
      authTag: { data: new Uint8Array(0) }
    };
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, Crypto.symKey(key), params);
    const u = await cipher.update({ data: plain });
    const f = await cipher.doFinal(null);
    let tail = new Uint8Array(0);
    try {
      tail = f.data;
    } catch (e) {
      tail = new Uint8Array(0);
    }
    return U.cat(u === undefined ? new Uint8Array(0) : u.data, tail);
  }

  static async aesGcmDecrypt(key: Uint8Array, iv: Uint8Array, cipherText: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
    if (cipherText.length <= 16) {
      throw new Error('gcm cipher too short');
    }
    const tag = cipherText.slice(cipherText.length - 16);
    const body = cipherText.slice(0, cipherText.length - 16);
    const params: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec',
      iv: { data: iv },
      aad: { data: aad },
      authTag: { data: tag }
    };
    // 1) update + doFinal(null)：鸿蒙 GCM 解密常常把明文全部塞在 update 里，
    //    doFinal 返回 null，旧代码直接读 f.data 会抛 "Cannot read property data of null"。
    try {
      const cipher = cryptoFramework.createCipher(key.length === 16 ? 'AES128|GCM|NoPadding' : 'AES256|GCM|NoPadding');
      await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, Crypto.symKey(key), params);
      const u = await cipher.update({ data: body });
      const f = await cipher.doFinal(null);
      const head = u === undefined ? new Uint8Array(0) : u.data;
      let tail = new Uint8Array(0);
      try {
        tail = f.data;
      } catch (e) {
        tail = new Uint8Array(0);
      }
      if (head.length + tail.length > 0) {
        return U.cat(head, tail);
      }
      Crypto.lastAesError = 'gcm:empty';
    } catch (e) {
      const err = e as BusinessError;
      Crypto.lastAesError = 'gcm1:' + (err.code === undefined ? '' : err.code + ' ') +
        (err.message === undefined ? '' : err.message);
    }
    // 2) 一把梭：body 直接交给 doFinal
    try {
      const cipher2 = cryptoFramework.createCipher(key.length === 16 ? 'AES128|GCM|NoPadding' : 'AES256|GCM|NoPadding');
      await cipher2.init(cryptoFramework.CryptoMode.DECRYPT_MODE, Crypto.symKey(key), params);
      const f2 = await cipher2.doFinal({ data: body });
      let all = new Uint8Array(0);
      try {
        all = f2.data;
      } catch (e) {
        all = new Uint8Array(0);
      }
      if (all.length > 0) {
        return all;
      }
      Crypto.lastAesError = 'gcm:empty2';
    } catch (e) {
      const err = e as BusinessError;
      Crypto.lastAesError = Crypto.lastAesError + ' | gcm2:' +
        (err.code === undefined ? '' : err.code + ' ') + (err.message === undefined ? '' : err.message);
    }
    throw new Error('aes gcm decrypt failed');
  }

  static async aesCbcDecrypt(key: Uint8Array, iv: Uint8Array, cipherText: Uint8Array): Promise<Uint8Array> {
    // 1) 优先用系统实现：NoPadding 取原文，PKCS7 去填充自己做，
    //    避免不同版本 cryptoFramework 在填充处理上的差异直接抛错。
    try {
      const raw = await Crypto.aesCbcDecryptRaw(key, iv, cipherText);
      const p = Aes.unpad(raw);
      if (p !== undefined) {
        return p;
      }
      Crypto.lastAesError = 'sys:badpad';
    } catch (e) {
      const err = e as BusinessError;
      const code = err.code === undefined ? '' : String(err.code) + ' ';
      const msg = err.message === undefined ? '' : err.message;
      Crypto.lastAesError = 'sys:' + code + msg;
    }
    // 2) 系统调用失败（机型/版本兼容问题），退回纯 ArkTS 实现
    const raw2 = Aes.cbcDecrypt(key, iv, cipherText);
    const p2 = Aes.unpad(raw2);
    if (p2 !== undefined) {
      if (Crypto.lastAesError.length > 0) {
        Crypto.lastAesError = Crypto.lastAesError + ' -> fallback ok';
      }
      return p2;
    }
    throw new Error('aes cbc decrypt failed');
  }

  /**
   * CBC 解密但不做填充校验。
   * 手表 1/44 的 PIN 密文是定长 16 字节块，明文很可能是「PIN + 0x00 补位」，
   * 这种数据用 PKCS7 去填充必定抛 BadPadding（安卓那边就是被 catch 吞成 null）。
   */
  static async aesCbcDecryptRaw(key: Uint8Array, iv: Uint8Array, cipherText: Uint8Array): Promise<Uint8Array> {
    const cipher = cryptoFramework.createCipher(key.length === 16 ? 'AES128|CBC|NoPadding' : 'AES256|CBC|NoPadding');
    const params: cryptoFramework.IvParamsSpec = { algName: 'IvParamsSpec', iv: { data: iv } };
    await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, Crypto.symKey(key), params);
    const u = await cipher.update({ data: cipherText });
    const f = await cipher.doFinal(null);
    return U.cat(u === undefined ? new Uint8Array(0) : u.data, f.data);
  }

  /** CBC 加密（NoPadding），仅用于自检，验证 cryptoFramework 的 CBC 链路可用 */
  static async aesCbcEncryptRaw(key: Uint8Array, iv: Uint8Array, plain: Uint8Array): Promise<Uint8Array> {
    const cipher = cryptoFramework.createCipher(key.length === 16 ? 'AES128|CBC|NoPadding' : 'AES256|CBC|NoPadding');
    const params: cryptoFramework.IvParamsSpec = { algName: 'IvParamsSpec', iv: { data: iv } };
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, Crypto.symKey(key), params);
    const u = await cipher.update({ data: plain });
    const f = await cipher.doFinal(null);
    let tail = new Uint8Array(0);
    try {
      tail = f.data;
    } catch (e) {
      tail = new Uint8Array(0);
    }
    return U.cat(u === undefined ? new Uint8Array(0) : u.data, tail);
  }

  static async aesCbcEncrypt(key: Uint8Array, iv: Uint8Array, plain: Uint8Array): Promise<Uint8Array> {
    const cipher = cryptoFramework.createCipher(key.length === 16 ? 'AES128|CBC|PKCS7' : 'AES256|CBC|PKCS7');
    const params: cryptoFramework.IvParamsSpec = { algName: 'IvParamsSpec', iv: { data: iv } };
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, Crypto.symKey(key), params);
    const u = await cipher.update({ data: plain });
    const f = await cipher.doFinal(null);
    let tail = new Uint8Array(0);
    try {
      tail = f.data;
    } catch (e) {
      tail = new Uint8Array(0);
    }
    return U.cat(u === undefined ? new Uint8Array(0) : u.data, tail);
  }

  /**
   * 事务加密方式判定（对齐安卓 cryptTransaction）：
   *   encryptMethod==1 或 devType==4 走 AES-GCM，其余走 AES-CBC/PKCS7。
   * 真机 FIT 2 是 devType=4 + encryptMethod=0，实际仍是 GCM。
   */
  static txIsGcm(encMethod: number, devType: number): boolean {
    return encMethod === 1 || devType === 4;
  }

  static async transactionEncrypt(key: Uint8Array, data: Uint8Array, iv: Uint8Array,
    encMethod: number, devType: number): Promise<Uint8Array | undefined> {
    try {
      if (Crypto.txIsGcm(encMethod, devType)) {
        return await Crypto.aesGcmEncrypt(key, iv, data, new Uint8Array(0));
      }
      return await Crypto.aesCbcEncrypt(key, iv, data);
    } catch (e) {
      const err = e as BusinessError;
      Crypto.lastAesError = 'tx-enc:' + (err.message === undefined ? '?' : err.message);
      return undefined;
    }
  }

  static async transactionDecrypt(key: Uint8Array, cipherText: Uint8Array, iv: Uint8Array,
    encMethod: number, devType: number): Promise<Uint8Array | undefined> {
    try {
      if (Crypto.txIsGcm(encMethod, devType)) {
        return await Crypto.aesGcmDecrypt(key, iv, cipherText, new Uint8Array(0));
      }
      return await Crypto.aesCbcDecrypt(key, iv, cipherText);
    } catch (e) {
      const err = e as BusinessError;
      Crypto.lastAesError = 'tx-dec:' + (err.message === undefined ? '?' : err.message);
      return undefined;
    }
  }

  static rand(n: number): Uint8Array {
    const r = cryptoFramework.createRandom();
    return r.generateRandomSync(n).data;
  }

  static async pbkdf2(password: string, salt: Uint8Array, iterations: number, len: number): Promise<Uint8Array> {
    const kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
    const spec: cryptoFramework.PBKDF2Spec = {
      algName: 'PBKDF2',
      password: password,
      salt: salt,
      iterations: iterations,
      keySize: len
    };
    const out = await kdf.generateSecret(spec);
    return out.data;
  }

  /** 从 PEM(PKCS#8) 导入 EC 私钥（secp256r1） */
  static async ecPrivateKey(pem: string): Promise<cryptoFramework.PriKey> {
    const gen = cryptoFramework.createAsyKeyGenerator('ECC256');
    const pair = await gen.convertPemKey(null, pem);
    return pair.priKey;
  }

  static async ecdsaSign(key: cryptoFramework.PriKey, data: Uint8Array): Promise<Uint8Array> {
    const signer = cryptoFramework.createSign('ECC256|SHA256');
    try {
      await signer.init(key);
    } catch (e) {
      throw new Error('ecdsa init fail: ' + (e as Error).message);
    }
    // ★ 必须一次性把明文交给 sign()：`update(x)` + `sign(null)` 在鸿蒙上不保证把累积数据
    //   参与运算（部分版本会对空数据签名），产出的 CMS 签名 100% 验不过，
    //   而安装阶段的容器校验察觉不到，表现就是「传完了但图标不落地」。
    let sig: cryptoFramework.DataBlob | undefined = undefined;
    try {
      sig = await signer.sign({ data: data });
    } catch (e) {
      throw new Error('ecdsa sign fail: ' + (e as Error).message);
    }
    if (sig === undefined || sig.data.length === 0) {
      throw new Error('ecdsa sign fail: null');
    }
    return Crypto.ecdsaToDer(sig.data);
  }

  /**
   * 签名结果统一成 DER（SEQUENCE{INTEGER r, INTEGER s}）。
   * 安卓 SHA256withECDSA 输出就是 DER；鸿蒙若返回裸 r||s（64 字节）必须自己包一层，
   * 否则 CMS 里的 signatureValue 结构非法，手表运行期验签失败。
   */
  static ecdsaToDer(sig: Uint8Array): Uint8Array {
    if (sig.length !== 64) {
      return sig;
    }
    const r = Crypto.intMinimal(sig.subarray(0, 32));
    const s = Crypto.intMinimal(sig.subarray(32, 64));
    const body = U.catAll([new Uint8Array([0x02, r.length]), r, new Uint8Array([0x02, s.length]), s]);
    return U.catAll([new Uint8Array([0x30, body.length]), body]);
  }

  /** 大端无符号整数 -> DER INTEGER 内容（去前导 0，最高位为 1 时补 0） */
  private static intMinimal(b: Uint8Array): Uint8Array {
    let i = 0;
    while (i < b.length - 1 && b[i] === 0) {
      i++;
    }
    const v = b.subarray(i);
    if ((v[0] & 0x80) === 0) {
      return v;
    }
    return U.cat(new Uint8Array([0x00]), v);
  }

  /**
   * 用叶子证书（PEM）自校验签名，确认「签名数据 + 私钥 + 证书」三者一致。
   *
   * ★ 千万别把 cert.X509Cert.getPublicKey() 的 PubKey 直接丢给 createVerify().init()：
   *   那是 libcert 造的对象，cryptoframework 的 NapiVerify::JsInit 会走 CFI 检查，
   *   跨框架的 PubKey 直接触发 __cfi_check 失败 → SIGABRT 整个进程崩掉（已踩过）。
   *   正确做法：从证书 DER 里抠出 SubjectPublicKeyInfo 自己拼 PEM，
   *   交给 cryptoframework 的 ECC256 生成器 convertPemKey，得到它自己的 PubKey。
   */
  static async verifyWithCert(certPem: string, data: Uint8Array, sig: Uint8Array): Promise<boolean> {
    try {
      const spki = Crypto.spkiDer(P7b.fromPem(certPem));
      if (spki === undefined) {
        L.e('verifyWithCert: 证书里找不到 SubjectPublicKeyInfo');
        return false;
      }
      const helper = new util.Base64Helper();
      const body = helper.encodeToStringSync(spki);
      let pem = '-----BEGIN PUBLIC KEY-----\n';
      for (let i = 0; i < body.length; i += 64) {
        pem += body.substring(i, Math.min(i + 64, body.length)) + '\n';
      }
      pem += '-----END PUBLIC KEY-----\n';
      const gen = cryptoFramework.createAsyKeyGenerator('ECC256');
      const pair = await gen.convertPemKey(pem, null);
      const verifier = cryptoFramework.createVerify('ECC256|SHA256');
      await verifier.init(pair.pubKey);
      const ok = await verifier.verify({ data: data }, { data: sig });
      return ok;
    } catch (e) {
      L.e('verifyWithCert: ' + (e as Error).message);
      return false;
    }
  }

  /** 从证书 DER 取出 SubjectPublicKeyInfo 整段（含头） */
  static spkiDer(certDer: Uint8Array): Uint8Array | undefined {
    const ci = Der.first(certDer);
    if (ci === undefined) {
      return undefined;
    }
    const tbs = ci.kids()[0];
    if (tbs === undefined) {
      return undefined;
    }
    const k = tbs.kids();
    let idx = 0;
    if (k.length > 0 && k[0].tag === 0xa0) {
      idx = 1;
    }
    // tbs: [version?] serial sigAlg issuer validity subject spki
    const spki = k[idx + 5];
    if (spki === undefined || spki.tag !== Der.SEQ) {
      return undefined;
    }
    return spki.full();
  }

  /** 从 CSR 的 DER 取出 SubjectPublicKeyInfo（CRI 里 subject 后面那个 SEQ） */
  static spkiOfCsr(csrDer: Uint8Array): Uint8Array | undefined {
    const outer = Der.first(csrDer);
    if (outer === undefined) {
      return undefined;
    }
    const cri = outer.kids()[0];
    if (cri === undefined) {
      return undefined;
    }
    let seenSubject = false;
    for (const n of cri.kids()) {
      if (n.tag !== Der.SEQ) {
        continue;
      }
      if (n.tag === Der.SEQ && seenSubject) {
        // algId 是 SEQ 的 spki：第一个子节点是 AlgorithmIdentifier(SEQ)
        const first = n.kids()[0];
        if (first !== undefined && first.tag === Der.SEQ) {
          return n.full();
        }
      }
      seenSubject = true;
    }
    return undefined;
  }

  /** SPKI → EC 公钥点（04||X||Y，65 字节）；非 EC256 返回 undefined */
  static pointOfSpki(spki: Uint8Array): Uint8Array | undefined {
    const n = Der.first(spki);
    if (n === undefined) {
      return undefined;
    }
    const kids = n.kids();
    if (kids.length < 2) {
      return undefined;
    }
    const bits = kids[1];
    if (bits.tag !== 0x03) {
      return undefined;
    }
    const v = bits.value();
    // BIT STRING: 第 0 字节是 unused bits（EC 点为 0），之后是 04||X||Y
    if (v.length < 66 || v[0] !== 0x00 || v[1] !== 0x04) {
      return undefined;
    }
    return v.slice(1, 66);
  }

  /** PEM/DER 证书链里最后一张（叶子）的公钥点 */
  static leafPointOfChain(certPems: string[]): Uint8Array | undefined {
    if (certPems.length === 0) {
      return undefined;
    }
    const leaf = P7b.fromPem(certPems[certPems.length - 1]);
    const spki = Crypto.spkiDer(leaf);
    if (spki === undefined) {
      return undefined;
    }
    return Crypto.pointOfSpki(spki);
  }
}
