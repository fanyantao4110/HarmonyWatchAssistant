import { AppItem, Pkg, StoreData } from '../common/Models';
import { Net } from './Net';
import { C } from '../common/Const';
import { Store } from './Store';
import { fileIo as fs } from '@kit.CoreFileKit';
import { U } from '../common/Util';

interface RawApp {
  id?: number;
  name?: string;
  icon?: string;
  desc?: string;
  ver?: string;
  size?: string;
  cat?: string;
  dev_name?: string;
  dl?: number;
  rating?: number;
  up?: string;
  shots?: string[];
  dev?: string[];
}

interface RawPkg {
  name?: string;
  dev?: string;
  ver?: string;
  size?: string;
  file?: string;
}

interface RawPkgRoot {
  apps?: RawPkg[];
}

export class Repo {
  private static cachePath(): string {
    const ctx = Store.ctx;
    return ctx === undefined ? '' : ctx.filesDir + '/repo_apps.json';
  }

  static async load(): Promise<StoreData> {
    let text = '';
    try {
      text = await Net.text(C.APPS_URL);
      const p = Repo.cachePath();
      if (p.length > 0) {
        const f = fs.openSync(p, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.writeSync(f.fd, text);
        fs.closeSync(f);
      }
    } catch (e) {
      // 网络不可用时回退到上次成功的目录
      const p = Repo.cachePath();
      if (p.length === 0 || !fs.accessSync(p)) {
        throw e as Error;
      }
      const f = fs.openSync(p, fs.OpenMode.READ_ONLY);
      const st = fs.statSync(p);
      const buf = new Uint8Array(st.size);
      fs.readSync(f.fd, buf.buffer, { offset: 0, length: st.size });
      fs.closeSync(f);
      text = U.str(buf);
    }
    const s = new StoreData();
    const arr = JSON.parse(text) as RawApp[];
    for (const o of arr) {
      const a = new AppItem();
      a.id = o.id === undefined ? 0 : o.id;
      a.name = o.name === undefined ? '' : o.name;
      a.icon = o.icon === undefined ? '' : o.icon;
      a.desc = o.desc === undefined ? '' : o.desc;
      a.ver = o.ver === undefined ? '' : o.ver;
      a.size = o.size === undefined ? '' : o.size;
      a.cat = o.cat === undefined ? '' : o.cat;
      a.devName = o.dev_name === undefined ? '' : o.dev_name;
      a.dl = o.dl === undefined ? 0 : o.dl;
      a.rating = o.rating === undefined ? 0 : o.rating;
      a.up = o.up === undefined ? '' : o.up;
      a.shots = o.shots === undefined ? [] : o.shots;
      a.dev = o.dev === undefined ? [] : o.dev;
      s.apps.push(a);
    }

    try {
      const ptxt = await Net.text(C.PKGS_URL);
      const root = JSON.parse(ptxt) as RawPkgRoot;
      const pa = root.apps;
      if (pa !== undefined) {
        for (const o of pa) {
          const name = o.name === undefined ? '' : o.name;
          let target: AppItem | undefined = undefined;
          for (const a of s.apps) {
            if (a.name === name) {
              target = a;
              break;
            }
          }
          if (target === undefined) {
            continue;
          }
          const p = new Pkg();
          p.dev = o.dev === undefined ? '' : o.dev;
          p.ver = o.ver === undefined ? '' : o.ver;
          p.size = o.size === undefined ? '' : o.size;
          p.file = o.file === undefined ? '' : o.file;
          if (p.file.length > 0) {
            target.pkgs.push(p);
          }
        }
      }
    } catch (e) {
      // pkgs.json 缺失不影响目录
    }

    Store.cache = s;
    return s;
  }

  static cached(): StoreData | undefined {
    return Store.cache;
  }
}
