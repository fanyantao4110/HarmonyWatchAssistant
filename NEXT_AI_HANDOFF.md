# 交接：手表一键安装已打通（给下一个 AI）

> 2026-12-13 18:20。签名、上传、进度、包名、自动连接全部跑通。实测手表侧
> 42/2 进度 70→80→90→102（102 = 已安装）。旧的「图标不落地=签名错」判断已作废。

## 0. 环境

| 项 | 值 |
|---|---|
| 鸿蒙工程 | `E:\huawei\HarmonyWatchAssistant` |
| 安卓权威源码 | `harmony-watch-assistant-main`（`src/com/wlaz/HapSigner.java`、`AgcApi.java`） |
| **能装的参考包** | `2048新版_1.1_Fit2_ORDMPMNOPSLAFA64C43B94C091B.hap`（内含 signed.bin） |
| 解剖脚本 | `.workbuddy/tmp/parse.js`（结构）、`v2.js`（逐证书验签）、`cfg.js`（config/pack 对比） |
| 手机 | 华为 nova 15 Ultra，hdc 已连，包名 `com.wlaz.harmonywatch` |
| 手表 | HUAWEI WATCH FIT 2，UDID=`2B4D53A793F1E3E4F250B825515F187B76C382C4CB780077AE21166E061CDA0C` |

## 1. 构建 / 调试命令

```bash
cd "E:/huawei/HarmonyWatchAssistant" && export DEVECO_SDK_HOME="E:/Program Files/Huawei/DevEco Studio/sdk"
"E:/Program Files/Huawei/DevEco Studio/tools/node/node.exe" \
  "E:/Program Files/Huawei/DevEco Studio/tools/hvigor/bin/hvigorw.js" \
  --mode module -p module=entry@default -p product=default -p requiredDeviceType=phone \
  assembleHap --analyze=normal --parallel --incremental --daemon
# 产物 entry/build/default/outputs/default/entry-default-signed.hap

hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
hdc shell "aa force-stop com.wlaz.harmonywatch"; hdc shell "aa start -a EntryAbility -b com.wlaz.harmonywatch"

# ★ Git Bash 下 hdc 的 /data 路径必须关掉路径转换，否则会被拼成 Windows 路径
export MSYS_NO_PATHCONV=1
hdc file recv /data/local/tmp/s.jpeg ./s.jpg
hdc shell "snapshot_display -f /data/local/tmp/s.jpeg"
hdc shell "uitest dumpLayout -p /data/local/tmp/layout.json"   # 取真实控件坐标
hdc shell "uitest uiInput click <x> <y>"
hdc shell "hilog -x | grep 'WL:' | tail -20"
```

## 2. 这一轮修掉的坑（不要回退）

1. `signHead` 尾块 = `MARKER(20B) + int4(sub) + 00 00 00 02 00 00 00 00`，
   `02` 在 `marker.length + 7`（旧代码写成 +8，尾块错位一字节）。
2. CMS `SignedData` 必须有空的 `[1] crls`（`A1 00`），夹在 certificates 和
   signerInfos 之间 —— 参考包有，缺了手表按位置解析就错位。
3. zip CDH `version made by = 0x0014`（对齐参考包）。
4. ECDSA 一次性 `sign({data})`，**别** `update()+sign(null)`；平台若返回 64B 裸
   r||s 要自己包成 DER（本机返回 70~72B DER）。
5. 自校验**不要**用 `cert.X509Cert.getPublicKey()` 喂 `createVerify().init()`
   （跨框架 CFI 直接 SIGABRT）；从证书抠 SPKI → `convertPemKey` 造 PubKey。
6. **证书必须逐张比对 EC 公钥点**再复用（`Agc.certMatches`）。AGC 里那张
   `certType=1` 是别人的证书，公钥≠wl_key.pem，用它签包必然验签失败。
   `cert/add` 的 id 取响应 `certInfo.id`，**不能**取证书列表第一条
   （否则报 `the provisionType does not match the certType`）。
7. **40/2 上传的是裸 signed.bin，不是 hap(zip)**。这是「传完 1MB 却不装」的直接
   原因：先 `HapInspector.extractApp(ctx, out)` 取出 bin，再
   `installFile(binPath, '<bundle>_INSTALL', false)`。
8. 传输进度接 `WatchLink.I.onInstall`（Installer 里临时接管、结束还原），
   否则界面卡在 80%。
9. 包名用 `Agc.bundleFor(appKey, rawBundle)`：同一软件固定（覆盖升级），
   不同软件带序号避免撞名。
10. DevEco token 过期静默续期：`DevEcoAuth.renew()`（jwtToken + `refresh:true`
    换新 accessToken），`Agc.token(true)` 里调用。

## 3. 已知限制（踩过的实测结论）

- 手机上**没有**静默写公共「下载」目录的 API：
  `Environment.getUserDownloadDir()` → 801 `The device doesn't support this api`；
  直写 `/storage/Users/currentUser/Download` → EPERM；
  `DocumentViewPicker.save()` 必弹「保存位置」。
  所以签名产物现在存**应用沙箱** `files/signed/<bundle>_signed.hap`
  （`Installer.exportSigned`），不弹任何框。
- 商店里部分包是**别的手表型号**的（如文件查看器只给 GT7 版），装到 FIT 2 上
  能装、42/3 列表里也有，但桌面不显示图标 —— 不是签名问题。
- `hdc install -r` 会清掉应用数据（本地偏好、缓存的导出目录），调试时别拿它当
  「功能失效」判据。

## 4. 待办

- 桌面图标是否出现按「机型/包适配」判断，别再当签名判据。
- 若确实要导出到下载目录，只能 DocumentViewPicker（弹一次框）或给 profile 加 ACL。

## 5. 安卓参照文件

| 文件 | 用途 |
|---|---|
| `src/com/wlaz/HapSigner.java` | 签名权威实现（binBuild/buildCms/buildHapZip/sign + 实测注释） |
| `src/com/wlaz/Der.java`、`P7b.java` | DER / p7b 解析 |
| `src/com/wlaz/AgcApi.java` | 设备/证书/Profile 接口；`ensureDebugCert` 的公钥比对逻辑 |
| `src/com/watch/assistant/bridge/HuaweiFileUploadProtocol.java` | 40/x 上传、40/6 分片格式 |
| `src/com/watch/assistant/bridge/NativeHuaweiWatchBackend.java` | 42/2 状态、事务加密（0x7C） |

## 6. 历史文档

- `HANDOVER.md` §13/§14：鉴权、事务加密、蓝牙取消配对、UDID、DevEco 登录。
- `.workbuddy/memory/2026-12-13.md`：当日完整工作日志（含本轮全部结论）。
- 日志样本：`.workbuddy/logs/wlG~wlH.log`。
