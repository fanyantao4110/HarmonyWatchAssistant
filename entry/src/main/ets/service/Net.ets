import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { C } from '../common/Const';

export class Net {
  static async text(url: string): Promise<string> {
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        header: {
          'User-Agent': C.UA,
          'Accept-Encoding': 'gzip'
        },
        connectTimeout: 15000,
        readTimeout: 25000,
        usingCache: true
      });
      if (resp.responseCode !== 200) {
        throw new Error('HTTP ' + resp.responseCode);
      }
      return resp.result as string;
    } finally {
      req.destroy();
    }
  }

  static async bytes(url: string): Promise<ArrayBuffer> {
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        header: { 'User-Agent': C.UA },
        connectTimeout: 20000,
        readTimeout: 120000
      });
      if (resp.responseCode !== 200) {
        throw new Error('HTTP ' + resp.responseCode);
      }
      return resp.result as ArrayBuffer;
    } finally {
      req.destroy();
    }
  }

  /** 流式下载到文件，回调 0-100 */
  static async download(url: string, path: string, onProgress: (pct: number) => void): Promise<number> {
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    const req = http.createHttp();
    let total = 0;
    let expect = 0;
    let lastPct = -1;
    req.on('headersReceive', (h: Object) => {
      const headers = h as Record<string, string>;
      const len = headers['content-length'];
      if (len !== undefined) {
        expect = parseInt(len, 10);
      }
    });
    try {
      await new Promise<void>((resolve, reject) => {
        req.on('dataReceive', (data: ArrayBuffer) => {
          fs.writeSync(file.fd, data);
          total += data.byteLength;
          if (expect > 0) {
            const pct = Math.min(100, Math.floor(total * 100 / expect));
            if (pct !== lastPct) {
              lastPct = pct;
              onProgress(pct);
            }
          }
        });
        req.requestInStream(url, {
          method: http.RequestMethod.GET,
          header: { 'User-Agent': C.UA },
          connectTimeout: 20000,
          readTimeout: 120000
        }, (err: Error, code: number) => {
          if (err !== undefined && err !== null) {
            reject(new Error(err.message));
            return;
          }
          if (code !== 200) {
            reject(new Error('HTTP ' + code));
            return;
          }
          resolve();
        });
      });
    } finally {
      req.destroy();
      fs.closeSync(file);
    }
    return total;
  }
}
