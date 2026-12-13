import { util } from '@kit.ArkTS';
import { U } from '../common/Util';
import { Der, DerNode } from './Der';

export class Profile {
  json: string = '';
  bundleName: string = '';
  leafCertPem: string = '';
  type: string = '';
  notBefore: number = 0;
  deviceIds: string[] = [];
  certPems: string[] = [];
}

export class P7b {
  static fromPem(pem: string): Uint8Array {
    const body = pem.replace(/-----BEGIN [^-]+-----/g, '').replace(/-----END [^-]+-----/g, '').replace(/\s/g, '');
    const helper = new util.Base64Helper();
    return helper.decodeSync(body);
  }

  static toPem(der: Uint8Array): string {
    const helper = new util.Base64Helper();
    const b = helper.encodeToStringSync(der);
    let s = '-----BEGIN CERTIFICATE-----\n';
    for (let i = 0; i < b.length; i += 64) {
      s += b.substring(i, Math.min(i + 64, b.length)) + '\n';
    }
    s += '-----END CERTIFICATE-----\n';
    return s;
  }

  static parse(p7b: Uint8Array): Profile {
    const out = new Profile();
    const ci = Der.first(p7b);
    if (ci === undefined) {
      throw new Error('p7b 不是合法 DER');
    }
    const ciKids = ci.kids();
    if (ciKids.length < 2) {
      throw new Error('p7b ContentInfo 结构异常');
    }
    let explicit: DerNode | undefined = undefined;
    for (const n of ciKids) {
      if (n.isCtx()) {
        explicit = n;
        break;
      }
    }
    if (explicit === undefined) {
      throw new Error('p7b 缺少 [0] 内容');
    }
    const expKids = explicit.kids();
    if (expKids.length === 0) {
      throw new Error('p7b [0] 为空');
    }
    const sd = expKids[0].kids();
    let encap: DerNode | undefined = undefined;
    let certs: DerNode | undefined = undefined;
    for (const n of sd) {
      if (n.isCtx()) {
        if (certs === undefined) {
          certs = n;
        }
        continue;
      }
      if (encap === undefined && n.tag === Der.SEQ) {
        const k = n.kids();
        if (k.length >= 2 && k[0].tag === Der.OID) {
          encap = n;
        }
      }
    }
    if (encap === undefined) {
      throw new Error('p7b 缺少 encapContentInfo');
    }
    let content: Uint8Array | undefined = undefined;
    for (const n of encap.kids()) {
      if (n.isCtx()) {
        for (const x of n.kids()) {
          if (x.tag === Der.OCTET) {
            content = x.value();
            break;
          }
        }
        if (content === undefined) {
          content = n.value();
        }
      } else if (n.tag === Der.OCTET) {
        content = n.value();
      }
    }
    if (content === undefined) {
      throw new Error('p7b 里没有 eContent');
    }
    out.json = U.str(content);
    if (certs !== undefined) {
      for (const c of certs.kids()) {
        if (c.tag === Der.SEQ) {
          out.certPems.push(P7b.toPem(c.full()));
        }
      }
    }
    const root = JSON.parse(out.json) as Record<string, Object>;
    const bi = root['bundle-info'] as Record<string, Object>;
    if (bi !== undefined) {
      out.bundleName = bi['bundle-name'] === undefined ? '' : String(bi['bundle-name']);
      out.leafCertPem = bi['development-certificate'] === undefined ? '' : String(bi['development-certificate']);
    }
    out.type = root['type'] === undefined ? '' : String(root['type']);
    const valid = root['validity'] as Record<string, Object>;
    if (valid !== undefined) {
      out.notBefore = valid['not-before'] === undefined ? 0 : Number(valid['not-before']);
    }
    const di = root['debug-info'] as Record<string, Object>;
    if (di !== undefined) {
      const ids = di['device-ids'] as string[];
      if (ids !== undefined) {
        for (const d of ids) {
          out.deviceIds.push(String(d));
        }
      }
    }
    if (out.leafCertPem.length === 0 && out.certPems.length > 0) {
      out.leafCertPem = out.certPems[0];
    }
    return out;
  }
}
