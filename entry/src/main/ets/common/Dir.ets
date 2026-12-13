import { fileIo as fs } from '@kit.CoreFileKit';

/**
 * 目录工具。
 * 鸿蒙的 fs.mkdirSync 在目录已存在时会直接抛 EEXIST（错误信息就是 "file exists"，
 * 内核返回 -17），之前 Installer/HapSigner 里裸调 mkdirSync 导致第二次安装必失败。
 */
export class Dir {
  static exists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (e) {
      return false;
    }
  }

  /** 保证目录存在；已存在不报错 */
  static ensure(path: string): void {
    if (Dir.exists(path)) {
      return;
    }
    try {
      fs.mkdirSync(path);
    } catch (e) {
      // 并发创建或父目录刚被建好，再确认一次
      if (!Dir.exists(path)) {
        throw e as Error;
      }
    }
  }

  /** 清空目录（失败不抛，调用方随后 ensure 即可） */
  static clean(path: string): void {
    if (!Dir.exists(path)) {
      return;
    }
    try {
      fs.rmdirSync(path);
    } catch (e) {
      // 非空或占用时忽略，后续写入会覆盖同名文件
    }
  }

  /** clean + ensure */
  static reset(path: string): void {
    Dir.clean(path);
    Dir.ensure(path);
  }
}
