/**
 * 全局常量，与 Android 版 C.java 一一对应。
 */
export class C {
  static readonly SITE: string = 'https://fanyantao4110.github.io/watchapp/';
  static readonly APPS_URL: string = C.SITE + 'apps.json';
  static readonly PKGS_URL: string = C.SITE + 'pkgs.json';
  static readonly PKG_BASE: string = 'https://fanyantao4110.github.io/watchapp-app/';
  static readonly UA: string = 'WLAssistant/1.0 (HarmonyOS)';
  static readonly DIR: string = '腕连助手';
  static readonly MAIL: string = 'harmonywatchapp@163.com';
  static readonly REWARD: string = '0.1 元';

  private static readonly DEV: Map<string, string> = new Map<string, string>([
    ['fit2', 'HUAWEI FIT 2'],
    ['fit3', 'HUAWEI FIT 3'],
    ['fit4', 'HUAWEI FIT 4'],
    ['fit5', 'HUAWEI FIT 5'],
    ['WatchD', 'HUAWEI Watch D'],
    ['WatchD2', 'HUAWEI Watch D 2'],
    ['WatchD3', 'HUAWEI Watch D 3'],
    ['gt2', 'HUAWEI WATCH GT 2'],
    ['gt3', 'HUAWEI WATCH GT 3'],
    ['gt4', 'HUAWEI WATCH GT 4'],
    ['gt5', 'HUAWEI WATCH GT 5'],
    ['gt6', 'HUAWEI WATCH GT 6'],
    ['GT7', 'HUAWEI WATCH GT 7'],
    ['GTCyber', 'HUAWEI GT Cyber'],
    ['GTRunner', 'HUAWEI GT Runner'],
    ['GT2022DC', 'HUAWEI GT 2022 典藏版'],
    ['GS3', 'HONOR GS 3'],
    ['GSPRO', 'HONOR GS PRO'],
    ['Buds', 'HUAWEI Watch Buds'],
    ['ultimate', 'HUAWEI WATCH Ultimate']
  ]);

  private static readonly CAT: Map<string, string> = new Map<string, string>([
    ['game', '游戏'],
    ['tools', '工具'],
    ['health', '健康'],
    ['entertainment', '娱乐'],
    ['self_sign_upload', '自助上传']
  ]);

  static devName(code: string): string {
    const n = C.DEV.get(code);
    return n === undefined ? code : n;
  }

  static catName(code: string): string {
    const n = C.CAT.get(code);
    return n === undefined ? code : n;
  }
}

export class K {
  static readonly BG: string = '#F2F2F7';
  static readonly CARD: string = '#FFFFFF';
  static readonly TX: string = '#000000';
  static readonly TX2: string = '#8E8E93';
  static readonly BLUE: string = '#007AFF';
  static readonly ORANGE: string = '#FF9500';
  static readonly SEG: string = '#E9E9EE';
  static readonly LINE: string = '#E5E5EA';

  static readonly D_BG: string = '#000000';
  static readonly D_CARD: string = '#1C1C1E';
  static readonly D_TX: string = '#FFFFFF';
  static readonly D_TX2: string = '#8E8E93';
  static readonly D_BLUE: string = '#0A84FF';
  static readonly D_ORANGE: string = '#FF9F0A';
  static readonly D_SEG: string = '#2C2C2E';
  static readonly D_LINE: string = '#2C2C2E';
}
