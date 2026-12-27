import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { AppItem, Pkg, WatchItem } from '../common/Models';
import { Net } from './Net';
import { Agc } from './Agc';
import { HapSigner } from './HapSigner';
import { HapInspector, FacePack } from './HapInspector';
import { WatchLink } from './WatchLink';
import { WatchfaceReplace } from './WatchfaceReplace';
import { U } from '../common/Util';
import { Crypto } from './Crypto';

import { Dir } from '../common/Dir';
import { L } from '../common/Log';
export class Installer {
  static ctx: common.Context | undefined = undefined;

  static init(ctx: common.Context): void {
    Installer.ctx = ctx;
  }

  /** 下载 → 申请 Profile → 重签名 → 推送到手表 */
  static async installFromStore(app: AppItem, pkg: Pkg, onProgress: (pct: number, msg: string) => void,
    done: (ok: boolean, msg: string) => void): Promise<void> {
    const ctx = Installer.ctx;
    if (ctx === undefined) {
      done(false, '内部错误：上下文未初始化');
      return;
    }
    try {
      if (!WatchLink.I.ready) {
        done(false, '请先连接手表');
        return;
      }
      const udid = WatchLink.I.udid;
      if (udid.length === 0) {
        done(false, '读不到这台手表的 UDID，请等连接就绪后重试');
        return;
      }
      if (!Agc.hasCredential()) {
        done(false, '请先在「我的 → AGC 密钥」导入 AGC 凭据或登录 DevEco 账号');
        return;
      }
      const dir = ctx.cacheDir + '/hap';
      Dir.ensure(dir);
      const src = dir + '/' + pkg.file;
      L.i('install start app=' + app.id + ' file=' + pkg.file + ' udid=' + udid + ' name=' + app.name);
      onProgress(2, '① 下载安装包…');
      await Net.download(pkg.url(), src, (p: number) => {
        onProgress(2 + Math.floor(p * 0.4), '① 下载安装包 ' + p + '%');
      });

      onProgress(45, '② 在线申请 Profile…（设备 ' + udid.substring(0, 12) + '…）');
      const rawBundle = await HapSigner.readBundle(ctx, src);
      // 同软件固定包名（覆盖升级），不同软件绝不撞名
      const bundle = Agc.bundleFor('s' + app.id, rawBundle);
      const profile = await Agc.provision(udid, WatchLink.I.name, bundle, app.name);
      L.i('install profile bytes=' + profile.length + ' bundle=' + bundle);

      onProgress(62, '③ 签名安装包…');
      const keyPem = U.str(ctx.resourceManager.getRawFileContentSync('wl_key.pem'));
      const caPem = U.str(ctx.resourceManager.getRawFileContentSync('hsu_ca.pem'));
      const out = ctx.cacheDir + '/signed_' + app.id + '.hap';
      const log = await HapSigner.sign(ctx, src, out, profile, keyPem, caPem);
      L.i('install signed: ' + log);
      // 导出到「下载」方便取包比对（失败不影响安装）
      const saved = await Installer.exportSigned(ctx, out, bundle + '_signed.hap');
      if (saved.length > 0) {
        onProgress(66, '③ 签名完成，已导出：' + saved);
      }

      onProgress(80, '④ 推送到手表…');
      // 传输进度必须接到 WatchLink 的 onInstall 上，否则界面卡在 80% 一动不动
      // （设备管理页能看到百分比，就是因为它接了这个回调）。
      const link = WatchLink.I;
      const prevInstall = link.onInstall;
      const prevDone = link.onInstallDone;
      link.onInstall = (pct: number, msg: string) => {
        onProgress(80 + Math.round(pct * 0.2), '④ ' + msg);
      };
      link.onInstallDone = (ok: boolean, msg: string) => {
        prevDone(ok, msg);
      };
      // ★★ 手表 40/2 上传要的是**裸 signed.bin**，不是包着它的 hap(zip)。
      // 「应用管理 → 直接安装」走的是 extractApp，取出 bin 再传，所以能装上；
      // 一键安装之前直接把 zip 传上去，手表照样 ACK 完 1MB，然后校验失败、静默不装。
      // 统一改成：从签好的 hap 里取出 signed.bin，再按 <bundle>_INSTALL 推。
      const pack = await HapInspector.extractApp(ctx, out);
      if (pack !== undefined) {
        L.i('install push bin=' + pack.payloadPath + ' name=' + pack.name +
          ' size=' + fs.statSync(pack.payloadPath).size);
        await WatchLink.I.installFile(pack.payloadPath, pack.name, false);
      } else {
        L.w('install 取不出 signed.bin，回退直接传 hap');
        await WatchLink.I.installFile(out, bundle + '_INSTALL', false);
      }
      link.onInstall = prevInstall;
      link.onInstallDone = prevDone;
      done(true, '安装完成：' + log);
    } catch (e) {
      L.e('install fail: ' + (e as Error).message);
      done(false, (e as Error).message);
    }
  }

  /** 本地包：已签名 hap 直接装；.app / .hwt 走签名或解包 */
  static async installLocal(path: string, isFace: boolean, direct: boolean,
    onProgress: (pct: number, msg: string) => void, done: (ok: boolean, msg: string) => void): Promise<void> {
    const ctx = Installer.ctx;
    if (ctx === undefined) {
      done(false, '内部错误：上下文未初始化');
      return;
    }
    try {
      if (!WatchLink.I.ready) {
        done(false, '手表连接未就绪');
        return;
      }
      const fileName = path.substring(path.lastIndexOf('/') + 1);
      if (isFace) {
        onProgress(12, '正在解析表盘包…');
        const pack = await HapInspector.extractFace(ctx, path, fileName);
        if (pack === undefined || pack.kinds.length === 0) {
          HapInspector.dropFaceCache(pack);
          done(false, '表盘包里没有可识别的 watchface 载荷');
          return;
        }
        await Installer.installFace(pack, onProgress, done);
        return;
      }
      if (direct) {
        onProgress(18, '正在检查安装包…');
        const app = await HapInspector.extractApp(ctx, path);
        if (app !== undefined) {
          const st = fs.statSync(app.payloadPath);
          onProgress(80, '推送安装包 ' + U.humanSize(st.size) + '…');
          await WatchLink.I.installFile(app.payloadPath, app.name, false);
          done(true, '已安装 ' + app.bundle + (app.version.length > 0 ? ' v' + app.version : ''));
          return;
        }
        onProgress(80, '推送安装包…');
        await WatchLink.I.installFile(path, fileName, false);
        done(true, '已交给手表安装');
        return;
      }
      // .app / 未签名 hap：申请 Profile 后签名
      if (!Agc.hasCredential()) {
        done(false, '请先在「我的 → AGC 密钥」导入 AGC 凭据或登录 DevEco 账号');
        return;
      }
      const udid = WatchLink.I.udid;
      if (udid.length === 0) {
        done(false, '读不到这台手表的 UDID，无法生成对得上的调试 Profile（等握手完成、运行日志里有 UDID 再试）');
        return;
      }
      L.i('install local udid=' + udid + ' bundle=' + fileName);
      const rawBundle = await HapSigner.readBundle(ctx, path);
      // 本地包的「同一软件」= 文件名，重装同一个文件仍是覆盖升级
      const bundle = Agc.bundleFor('f' + fileName.replace(/[^a-zA-Z0-9]/g, ''), rawBundle);
      const profile = await Agc.provision(udid, WatchLink.I.name, bundle, fileName);
      const keyPem = U.str(ctx.resourceManager.getRawFileContentSync('wl_key.pem'));
      const caPem = U.str(ctx.resourceManager.getRawFileContentSync('hsu_ca.pem'));
      const out = ctx.cacheDir + '/import_' + Date.now() + '.hap';
      onProgress(40, '签名安装包…');
      const log = await HapSigner.sign(ctx, path, out, profile, keyPem, caPem);
      const saved = await Installer.exportSigned(ctx, out, bundle + '_signed.hap');
      if (saved.length > 0) {
        L.i('签名包已导出：' + saved);
      }
      onProgress(80, '推送安装包…');
      // 同 installFromStore：传裸 signed.bin，不传 zip
      const pack2 = await HapInspector.extractApp(ctx, out);
      if (pack2 !== undefined) {
        L.i('install local push bin=' + pack2.name + ' size=' + fs.statSync(pack2.payloadPath).size);
        await WatchLink.I.installFile(pack2.payloadPath, pack2.name, false);
      } else {
        await WatchLink.I.installFile(out, bundle + '_INSTALL', false);
      }
      done(true, log);
    } catch (e) {
      L.e('install local fail: ' + (e as Error).message);
      done(false, (e as Error).message);
    }
  }

  /**
   * 表盘直装（新增一个表盘槽）：载荷名对齐腕镜 1.2.3 的 DirectInstallTargetPolicy，
   * 固定在首位 2 的九位 ID 区间并避开手表上已占用的资源 ID，版本固定 1.0.0。
   * 运动健康 17.0.8.320 会把首位 6~9 的 ID 归一化并标成会员免费表盘，所以不能再随机裸取。
   */
  static async installFace(pack: FacePack, onProgress: (pct: number, msg: string) => void,
    done: (ok: boolean, msg: string) => void): Promise<void> {
    try {
      if (!WatchLink.I.ready) {
        done(false, '手表连接未就绪');
        return;
      }
      if (pack.payloadPath.length === 0 || pack.payloadBytes <= 0) {
        done(false, '该 HWT 未找到可传输的表盘内容');
        return;
      }
      const link = WatchLink.I;
      const occupied: string[] = [];
      for (const f of link.faces) {
        const id = WatchfaceReplace.idOf(f);
        if (id.length > 0) {
          occupied.push(id);
        }
      }
      const name = WatchfaceReplace.directFileName(occupied);
      if (name.length === 0) {
        done(false, '手表上首位 2 的表盘编号已占满，先删掉几个表盘再试');
        return;
      }
      L.i('face direct id=' + name + ' kind=' + pack.kind + ' bytes=' + pack.payloadBytes +
        ' occupied=' + occupied.length);
      onProgress(80, '推送表盘文件…');
      // ★ 结论必须取自在途事务的 onInstallDone：installFile() 的 Promise
      // 成功和失败都会 resolve，直接 done(true) 会把「手表拒绝安装包」报成成功。
      const prevInstall = link.onInstall;
      const prevDone = link.onInstallDone;
      let ok = false;
      let verdict = '';
      link.onInstall = (pct: number, msg: string) => {
        prevInstall(pct, msg);
        onProgress(Math.min(99, 80 + Math.round(pct * 0.19)), '推送表盘文件…' + msg);
      };
      link.onInstallDone = (o: boolean, m: string) => {
        prevDone(o, m);
        ok = o;
        verdict = m;
      };
      await link.installFile(pack.payloadPath, name, true);
      link.onInstall = prevInstall;
      link.onInstallDone = prevDone;
      if (!ok) {
        done(false, verdict.length > 0 ? verdict : '表盘传输失败');
        return;
      }
      done(true, verdict.length > 0 ? verdict : ('表盘已传输：' + U.humanSize(pack.payloadBytes) + '（编号 ' + name + '）'));
    } catch (e) {
      L.e('install face fail: ' + (e as Error).message);
      done(false, (e as Error).message);
    }
  }

  /**
   * 表盘替换法：用已解出的 BIN 载荷，交给 WatchLink 走 0x27/0x03 + 0x28 事务。
   * target 必须是手表上已存在的普通表盘（表盘管理页已按 FacePolicy 过滤）。
   */
  static async installFaceReplace(target: WatchItem, pack: FacePack | undefined,
    onProgress: (pct: number, msg: string) => void,
    done: (ok: boolean, msg: string) => void): Promise<void> {
    try {
      if (!WatchLink.I.ready) {
        done(false, '手表连接未就绪');
        return;
      }
      if (pack === undefined) {
        done(false, '表盘包已失效，请重新点「选择 HWT」。');
        return;
      }
      // 腕镜 1.2.0 起的硬规则：替换法只用经典 BIN 载荷，XML 资源容器（WATCH 全能模式）
      // 没有验证过的覆盖路径，传上去必然被固件拒收，这里提前拦住别浪费一次事务。
      if (pack.binPath.length === 0) {
        done(false, '这个 .hwt 里只有全能模式的 XML 资源容器，不支持替换法安装。' +
          '请改用「直接安装」，或换 BIN 格式（含 watchface.bin）的表盘包。');
        return;
      }
      onProgress(15, pack.title.length > 0 ? ('表盘：' + pack.title) : '表盘已解析');
      let size = pack.payloadBytes;
      try {
        size = fs.statSync(pack.binPath).size;
      } catch (e) {
        // 拿不到大小就沿用解包时记下的
      }
      onProgress(20, '准备替换：' + U.humanSize(size));
      const link = WatchLink.I;
      const prevInstall = link.onInstall;
      link.onInstall = (pct: number, msg: string) => {
        prevInstall(pct, msg);
        onProgress(pct, msg);
      };
      const prevDone = link.onInstallDone;
      link.onInstallDone = (ok: boolean, msg: string) => {
        prevDone(ok, msg);
        link.onInstall = prevInstall;
        link.onInstallDone = prevDone;
        done(ok, msg);
      };
      await link.startFaceReplace(target, pack.binPath, pack.fileName);
    } catch (e) {
      done(false, (e as Error).message);
    }
  }

  static signedDir(ctx: common.Context): string {
    const dir = ctx.filesDir + '/signed';
    Dir.ensure(dir);
    return dir;
  }

  /**
   * 把签名产物留一份在**应用沙箱**（files/signed），只落盘、不弹任何对话框。
   *
   * 手机上没有「静默写公共下载目录」的 API：Environment.getUserDownloadDir()
   * 在手机上直接抛 801（The device doesn't support this api），直写
   * /storage/Users/currentUser/Download 是 EPERM，DocumentViewPicker.save()
   * 必然弹「保存位置」。既然只是留档排查，就放沙箱里，安静且不会失败。
   *
   * @returns 沙箱内路径（失败返回空串）
   */
  static async exportSigned(ctx: common.Context, srcPath: string, fileName: string): Promise<string> {
    try {
      const dir = Installer.signedDir(ctx);
      const dst = dir + '/' + fileName;
      const data = HapSigner.readFileBytes(srcPath);
      Installer.writeAll(dst, U.arr2buf(data));
      L.i('export signed -> ' + dst + '（应用沙箱，' + data.length + 'B）');
      return dst;
    } catch (e) {
      L.w('export signed fail: ' + (e as Error).message);
      return '';
    }
  }

  private static writeAll(path: string, buf: ArrayBuffer): void {
    const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(f.fd, buf);
    } finally {
      fs.closeSync(f);
    }
  }
}
