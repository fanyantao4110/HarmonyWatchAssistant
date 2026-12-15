# 鸿蒙手表助手（HarmonyOS 版）

Android 项目 [`fanyantao4110/harmony-watch-assistant`](https://github.com/fanyantao4110/harmony-watch-assistant) 的鸿蒙原生移植版。
功能与界面按 Android 版 1:1 复刻，底层手表协议、签名链路、AGC 接口全部用 ArkTS 重写，不使用任何 Android 桥接。

- **Bundle Name**：`com.wlaz.harmonywatch`
- **SDK**：HarmonyOS 6 / API 26（`compatibleSdkVersion: "26.0.0"`，`runtimeOS: HarmonyOS`）
- **模型**：Stage 模型，ArkTS / ArkUI 声明式 UI
- **实测状态**：华为 nova 15 Ultra + HUAWEI WATCH FIT 2 上跑通「蓝牙连接 → 鉴权 → 应用列表 → 在线签名 → 一键安装」，手表侧安装状态回到 `102`（已安装）。

> 签名链路是本项目最硬的部分：HAP 的 signed.bin 容器、CMS 签名、Profile 绑定任一处差一个字节，
> 手表都会「收完 1MB 然后静默不装」。踩坑记录见本文「五、手表协议实现要点 · 7. 签名」。

---

## 一、构建

### 1. 环境

已用华为命令行工具 `commandline-tools-linux-x64-26.0.1.450` 验证通过（内置 hvigor 6.26.22、ohpm、SDK、JDK 21、Node）。

```bash
# 解压后目录结构应为：
# command-line-tools/{bin,sdk,tool,node,...}
export DEVECO_SDK_HOME=/path/to/commandline-tools/sdk
```

### 2. 命令行构建

```bash
cd HarmonyWatchAssistant
DEVECO_SDK_HOME=/path/to/commandline-tools/sdk \
  /path/to/commandline-tools/bin/hvigorw assembleHap \
  --mode module -p product=default --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-unsigned.hap`

### 3. 签名

`build-profile.json5` 的 `signingConfigs` 为空，因此输出的是 **unsigned HAP**。
用 DevEco Studio 打开工程后：

1. `File → Project Structure → Signing Configs`，勾选 `Automatically generate signature`（需登录华为开发者账号）；
2. 或手动填入 `.p12` / `.cer` / `.p7b` 后重新 `assembleHap`。

> 说明：本项目内部还有一套"手表专用 HAP 重签名"链路（见下），它与"给应用本身签名以便安装到手机"是两件事，互不影响。

### 4. DevEco Studio

直接 `Open` 本目录即可，工程未使用任何三方 ohpm 依赖，无需 `ohpm install`。

---

## 二、目录结构

```
HarmonyWatchAssistant/
├── AppScope/
│   ├── app.json5                       # bundleName / 版本 / 图标
│   └── resources/base/media/app_icon.png
├── build-profile.json5                 # API 26、product default
├── hvigorfile.ts
├── oh-package.json5
└── entry/
    ├── build-profile.json5
    ├── hvigorfile.ts
    ├── oh-package.json5
    └── src/main/
        ├── module.json5                # 权限、EntryAbility、首页
        ├── ets/
        │   ├── entryability/EntryAbility.ets
        │   ├── common/
        │   │   ├── Const.ets           # 站点/接口/设备与分类映射/色板
        │   │   ├── Models.ets          # AppItem / Pkg / WatchItem / DeviceRecord / ScanRow / HuaweiIdArg
        │   │   ├── Theme.ets           # 深浅色，只跟随系统
        │   │   └── Util.ets            # 字节/十六进制/大小/缓冲转换
        │   ├── service/
        │   │   ├── Protocol.ets        # 0x5A 帧、CRC16、TLV、varint、分帧
        │   │   ├── Crypto.ets          # SHA256/HMAC/HKDF/AES-GCM/AES-CBC/PBKDF2/ECDSA
        │   │   ├── HiAuth.ets          # HiChain 四步 + Lite 摘要 + PIN 解密
        │   │   ├── WatchLink.ets       # 连接、鉴权、配对收尾、列表、安装、表盘替换
        │   │   ├── WatchfaceReplace.ets# 替换法状态机
        │   │   ├── HapInspector.ets    # .hwt 解包、app.bin 识别、表盘载荷提取
        │   │   ├── HapSigner.ets       # 华为 HAP 容器 + CMS 签名 + 手写 ZIP
        │   │   ├── Der.ets / P7b.ets   # DER 编解码、p7b 解析
        │   │   ├── Agc.ets             # AGC OpenAPI（应用/证书/设备/Profile）
        │   │   ├── Installer.ets       # 下载→申请 Profile→签名→推送
        │   │   ├── Net.ets / Repo.ets  # HTTP、应用库目录与包列表（带本地缓存）
        │   │   └── Store.ets           # preferences：凭据/设备/账号/PIN/密钥
        │   ├── view/Dialogs.ets        # 账号、通用输入、PIN、进度遮罩、Chip
        │   └── pages/
        │       ├── Index.ets           # 官方 HdsTabs + Navigation
        │       ├── tabs/StoreTab.ets   # 应用库（可下载 / 悬赏）
        │       ├── tabs/DeviceTab.ets  # 我的手表
        │       ├── tabs/MeTab.ets      # 我的
        │       ├── DetailPage.ets      # 应用详情
        │       ├── AppManagerPage.ets  # 已安装应用 / 表盘管理
        │       ├── PairPage.ets        # 搜索并配对
        │       ├── DevicesPage.ets     # 设备记录 + AGC 同步
        │       ├── HuaweiIdPage.ets    # WebView 抓华为账号 ID
        │       ├── DevEcoLoginPage.ets # DevEco 账号登录（取 token/uid/teamId）
        │       ├── DiagPage.ets        # 运行时诊断
        │       └── InstallCheckPage.ets# 安装环境 7 项体检
        └── resources/
            ├── base/element/           # 字符串、颜色
            ├── base/media/             # 图标（tab 图标为可着色 SVG）
            ├── base/profile/main_pages.json
            └── rawfile/                # wl_key.pem、hsu_ca.pem（手表签名私钥/证书链）
```

---

## 三、界面规范落实

| 要求 | 实现 |
| --- | --- |
| 底部 tab 必须用官方 HDS 沉浸光感 | `Index.ets` 使用 `@kit.UIDesignKit` 的 `HdsTabs` + `HdsTabsController`，`.barPosition(BarPosition.End)` + `.barOverlap(true)` + `.barFloatingStyle({ barBottomMargin: 14, barSideMargin: 20, systemMaterialEffect: { materialType: hdsMaterial.MaterialType.IMMERSIVE, materialLevel: hdsMaterial.MaterialLevel.EXQUISITE } })`，没有任何自绘 tab 栏。材质档位不再交给系统：官方 `hdsMaterial.MaterialLevel` 四档为 EXQUISITE（精美/强效，完整光效）/ GENTLE（轻柔）/ SMOOTH（流畅）/ ADAPTIVE（自适应），`MaterialType.ADAPTIVE` 同样是「跟随系统材质策略」，所以 type 写死 `IMMERSIVE`、level 写死 `EXQUISITE`。代价见第七章第 7 条 |
| 禁止 router | 全工程仅用 `Navigation` + `NavPathStack`（`@Provide('navStack')` / `@Consume('navStack')`），页面通过 `pushPathByName` 跳转，`pageMap` 统一分发 |
| 深浅色只跟随系统 | `Theme.apply()` 读 `resourceManager` 的 colorMode 写进 `AppStorage` 的 `dark`（页面用 `@StorageLink('dark')` 重绘），`EntryAbility.onConfigurationUpdate` 让系统切换即时生效；应用内不做任何主题切换入口 |
| 深色启动不闪白 | 启动窗口是系统画的，JS 还没跑，只能靠资源限定符：新增 `entry/src/main/resources/dark/element/color.json`，把 `bg/card/tx/tx2/line/blue/orange/seg` 整套刷成深色值，`module.json5` 的 `startWindowBackground: "$color:bg"` 在深色下即为纯黑。真窗口底色在 `onWindowStageCreate` 里用 `getMainWindowSync()` 同步调 `Theme.paint()` 抢在首帧前刷好（`getLastWindow` 是异步的，会闪白），`Theme.paintWindow()` 保留作异步兜底 |

---

## 四、功能对照（Android → HarmonyOS）

| Android | HarmonyOS | 说明 |
| --- | --- | --- |
| `MainActivity` 三页 | `Index` + `StoreTab` / `DeviceTab` / `MeTab` | 应用库、设备、我的 |
| `Api` / `AppItem` / `Adapter` | `Repo` / `Models.AppItem` / `StoreTab.appCard` | 目录 + 包列表、搜索、可下载/悬赏分段 |
| `DetailActivity` | `DetailPage` | 80vp 图标、三项统计、分享/复制链接、适配 chips、截图横滑、介绍、版本表、悬赏弹窗 |
| `AppManagerActivity` | `AppManagerPage` | 已安装列表、安装（直接/签名）、表盘直接传输/替换法、设为当前表盘、卸载 |
| `PairActivity` | `PairPage` | 扫描列表、长按改华为账号、连接后返回 |
| `HuaweiAuth` / `HuaweiIdActivity` | `HuaweiIdPage` | 内置 WebView（电脑版 UA）加载开发者控制台，自动从 Cookie `x-hd-grey` 提取 `agcTeamId-(\d+)`，取到后回到账号弹窗并回填 |
| `DevicesActivity` | `DevicesPage` | 同步到 AGC 并申请 Profile、复制 UDID、删除记录 |
| `HapSigner` / `P7b` / `Der` | `HapSigner` / `P7b` / `Der` | 华为 HAP 容器、proBlock、CMS(SHA256/ECDSA)、signHead、手写 ZIP |
| `AgcApi` | `Agc` | token、应用查询/创建、证书、设备、Profile（DevEco 通道 + SA 通道）、URL 重签 |
| `NativeHuaweiWatchBackend` | `WatchLink` | 连接、鉴权、配对收尾、列表、安装、表盘替换 |
| `HuaweiProtocol` | `Protocol` | 0x5A 帧头、CRC16(0x1021)、TLV、varint、分帧 |
| `HuaweiAuthProtocol` | `HiAuth.HiChain` | 四步 JSON 握手、`hichain_return_key` |
| `HuaweiCryptoSupport` | `Crypto` + `HiAuth` | 摘要、PIN 解密、HKDF、bonding secret、AES-GCM/CBC |
| `HuaweiFileUploadProtocol` | `WatchLink.handleUpload` | 40/2 文件信息、40/3 hash、40/4 参数、40/5 分块、40/6 确认、40/7 结果 |
| `WatchfaceReplace` | `WatchfaceReplace` + `FaceTx` | 替换法状态机（前置列表复核、need 校验、后置确认） |
| `HuaweiInstallPackageInspector` | `HapInspector` | `.hwt` / `.app` / `app.bin` 识别与载荷提取 |
| `Img` | 系统 `Image(url)` | 鸿蒙图片组件自带内存+磁盘缓存，无需自建 LRU |
| `Dl` 悬赏 | `DetailPage.bounty` | 邮箱 `harmonywatchapp@163.com`、`0.1 元`、`mailto:` 拉起邮件（失败复制邮箱） |

---

## 五、手表协议实现要点

### 1. 传输

**通道建立顺序（与安卓 `startRfcommConnection` + `connectRfcommSocket` 对齐）**

1. 停扫描：`connection.stopBluetoothDiscovery()` / `ble.stopBLEScan()`，等待 300ms 让射频句柄释放；
2. 系统配对：`connection.getPairState()`，未配对则 `connection.pairDevice()` 并轮询到 `BOND_STATE_BONDED`；
3. SPP 连接：UUID `82FF3820-8411-400C-B85A-55BDB32CF060`，`type: SPP_RFCOMM`，**`secure: true`**（对应安卓 `createRfcommSocketToServiceRecord`，即加密通道）；
4. 重试：最多 5 次、每次间隔 5000ms（安卓 `RFCOMM_RETRY_DELAY_MS`），第 5 次降级为 `secure: false` 兜底；
5. GATT 回退：SPP 全失败后走 `ble.createGattClientDevice` → 服务 `FE86` / 写 `FE01` / 通知 `FE02`，MTU 协商后按 `max(20, mtu-3)` 切片串行写入。

- 扫描：`connection.startBluetoothDiscovery()` + `on('bluetoothDeviceFind')` 取真实 MAC，BLE 扫描作补充；
- 分帧：首帧 `flag=1`（含 service/command），中间 `flag=2`，末帧 `flag=3`；`len = 2 + (first?2:0) + n`；每帧独立 CRC；
- GATT 额外切片：`Proto.transportChunks(frames, gattWriteSize)`，与安卓 `HuaweiProtocol.transportChunks` 一致。

**连接排错：`BussinessError 2900099: Operation failed`**

该码由 `socket.sppConnect` / `connection.pairDevice` 抛出，含义是"蓝牙栈操作失败"，绝大多数不是代码错误，而是链路前置条件不满足：

| 原因 | 处理 |
| --- | --- |
| 设备未在系统蓝牙配对 | 已在 `ensurePaired()` 里自动发起配对，手表上点"确认"即可 |
| 用非加密通道连加密服务 | 已改为 `secure: true`（此前误设为 `false`，是本次报错的直接原因之一） |
| 扫描未停止就建链 | 连接前主动 `stopBluetoothDiscovery()` + 300ms 收尾 |
| 旧 socket / 通道被占用 | 每次连接前关闭残留 socket 与 GATT；失败后立即 `sppCloseClientSocket` |
| `sppConnect` 回调不返回 | 单次尝试 15s 超时，超时后迟到的 socket 立即关闭 |
| 设备只支持 BLE | SPP 全部失败后自动回退 FE86 GATT 通道 |

失败提示已翻译为中文，并在文案含"配对/通道"时于配对页显示「打开系统蓝牙设置」入口；「我的 → 诊断」新增通道类型、蓝牙开关、系统配对状态、最近错误码。

### 2. 鉴权

- 1/22 设备状态 → 1/51 安全协商（`mode` 由 `deviceSupportType` 推出：4→4，1/2/3/8→2）；
- 完整 HiChain 四步：`isoSalt` / `peerAuthId` / `token` / `encAuthToken`，会话密钥 `HKDF(psk, randSelf‖randPeer, "hichain_iso_session_key")`，最终密钥 `hichain_return_key`；
  - 回包解析（`HiChain.parse`）不认字段时**不再只报一句「解析失败」**：`HiStep` 带 `reason`/`keys`，把 payload 的真实键名、`errorCode`、`errorMessage`、原文前 200 字符一并吐到「需要鉴权」提示和诊断页的 `HiChain：` 行，方便按固件差异适配；
  - 兼容三种已知形状差异：payload 被再包成 JSON 字符串、键直接挂在根上（无 payload 外层）、JSON 前后补 NUL/空白（`jsonSlice` 截第一个 `{` 到最后一个 `}`）；
  - 收尾应答只回 `returnCode`/`result`/`authResult` 而没有密文字段的固件，按第四步成功处理（此前一律落到「解析失败」）；
  - `Tlv.parse` 增加 `cut` 标志，回包尾部有解不掉的剩余字节时在诊断里明确写「TLV 尾部被截断（分帧没收全）」，与「字段名不同」区分开；
  - 发出去的握手 JSON 全文按 `hiChain tx …` 落 hilog（`hdc shell hilog | grep WL`），逐步结果累加进 `hiTrace`。
- HiChain Lite：`digestSecret` ⊕ `sha256(hex(PIN))`，`alg==1` 时走 PBKDF2(hex(key), hex(nonce), 1000, 256bit)；
- PIN 由协议内部协商，**手表屏幕不会显示，用户无需（也无法）手动输入**，全部由 1/44 回包解密得到；
- **PIN 解密（1/44 回包）**：密钥 `digestSecret(authVersion)`，密文取 tag1、IV 取 tag2，`encryptMethod==1` 走 AES-GCM，否则 AES-CBC/PKCS7（与安卓 `decryptPinCode → cryptTransaction(2, …)` 等价）。
  - 主路径与安卓行为严格一致：**只要解密不抛异常就采纳，不校验明文内容**——手表加密的可能是 16 字节协议随机数而非 6 位数字，早期版本强制「必须是数字/可打印」会误杀正确结果。
  - 主路径解出二进制时，再按「密钥 V1/V2/V3 × 算法 GCM/CBC-PKCS7/CBC-NoPadding × IV 原值/12/16/补零 × 字段正反」扫一遍候选，优先采纳像 PIN（全数字 4~8 位 / 可打印 ASCII / UTF-16LE 数字）的结果，并保留主路径结果兜底。
  - 失败时把 `authVersion / encMethod / devType / authAlg / ct / siv / 候选明文` 写入「我的 → 诊断」，便于按固件差异继续收窄。
  - `cryptoFramework` 在个别机型上调用对称解密会直接抛错（且被上层 catch 吞掉），此时自动退回**纯 ArkTS 实现的 AES-128-CBC**（`service/Aes.ets`，S 盒按 GF(2⁸) 定义生成，已在 Node 侧用真实固件数据交叉验证），保证 PIN 一定能解开；诊断页的 `AES 系统调用` 一行记录首次失败原因。
- `authVersion` 从 1/1 的 tag5 第 2 字节取（安卓 `parseAuthVersion` 仅要求长度 ≥ 2，此处已对齐；此前误与 `serverNonce` 一起要求 ≥ 18，会导致取不到版本、用错摘要密钥）；
- 绑定：1/15 `bondParams` → 1/14 `bond`，成功后密钥写入 preferences 供下次直连。
- **多设备切换（"切表必掉鉴权、退出重进才好"的根因）**：`WatchLink` 是单例，安卓那边是每台表一个 `HuaweiGattSession`。`connect()` 现在会把上一台表的残留全部清掉：
  - `selfAuthId`（本机 HiChain 身份）——不重置就会拿 A 表配对时用的身份去连 B 表，手表按配对时记住的身份算 token，op=2 认证必失败；重置后按 MAC 从 `Store.hiId(addr)` 重新取；
  - 协商参数 `authVersion / authAlgorithm / deviceSupportType / encryptMethod / authMode / serverNonce / sliceSize / mtu`——不能让 B 表拿 A 表的算法去解 PIN 和事务；
  - 设备信息 `serial / model / udid / battery / spaceMb / appCount / faceCount` 与 `apps / faces / replFaces / faceNames`，避免列表和 UDID 串台（UDID 串台会直接签错 Profile）。
- `connect()` 外层加了 try/catch：`ensurePaired`、`connectGatt` 一抛异常，原来会把 `connecting` 永久卡在 `true`，此后每次连接在入口就 `return false`，只能杀进程——现在异常会复位 `connecting/connected/ready` 并把原因显示出来。

### 3. 配对收尾（对齐原版 `pairing finalization`）

```
1/2 支持服务位图 → 1/3 支持命令能力
  → 1/55 扩展能力（bit109 = 多设备）
  → 26/5 华为账号（tag1=账号ID / 0，tag3=1）
  → 1/49 设置相关（tag1..6 空）
  → 1/48 协议同意（三条协议：software_update_service_statement / device_information_management / user_license_agreement，版本 20230508-20230508-0-0 + 毫秒时间戳）
  → 1/63 反向能力（tag1 = FD F7 73 7A）
  → 1/62 设备状态（多设备时，tag1=1、tag2=手机名、tag3=0）
  → 1/18 活动类型 → 1/61 穿戴状态 → 1/53 连接状态
  → 协议就绪：39/1 表盘参数上下文 → 39/2 表盘列表 → 42/3 应用列表
```

每一步都有 1.5s 超时兜底继续下一环；整链 2.5s 内无响应会直接进入"协议就绪"，避免旧固件卡死初始化。

### 4. 列表

- 应用：`129{ 130{ 3=名称, 4=版本, 5=大小, 6=包名, 9=versionCode, 13=type } }`；
- 表盘：`129{ 130{ 3=资源ID, 4=版本, 5=标志位, 6/8/9=**字节数**, 7=expandType } }`，
  标志位 bit0=当前、bit1=预置、bit2=可删除、bit3=可编辑、bit4=视频、bit5=照片、bit6=试用、bit7=万花筒；
  tag6/8/9 与安卓 `firstPresentInteger(6,8,9)` 一样按 **sizeBytes** 用，早期版本当 versionCode 显示是错的；
  tag5 缺失一律记 `rawType=-1`（当 0 会被误判成"普通表盘"），判定直接否掉；
- 中文名：列表回来后发 `39/6`，`tag1=2`（中文系统）/`1`（其它），`tag130{ 131{ 4=文件名 } ... }`，
  手表回 `130{ 131{ 4=文件名, 5=显示名 } }`，用于把列表标题换成中文表盘名。

### 5. 安装（0x28 / service 40）

```
40/2 fileInfo（1=文件名, 2=大小, 3=类型[1=表盘,6=应用], 表盘再带 5=名/6=版本）
40/3 hash（1=fileId, 3=SHA256(payload)）
40/4 参数（1=fileId, 3=appWaitTime, 5=unitSize, 6=maxApply, 7=interval, 9=不加密）
40/4 回执（127=100000, 1=fileId, 不加密时 9=1）
40/5 手表请求下一块（2=offset, 3=size）→ 40/6 分块（6 字节头：fileId/seq/offset + 数据）
40/6 手表确认（127 非 0/100000 为失败）
40/7 结果 → 回 40/7（127=100000）
```

加密分块为 `TLV{ 124=1, 125=事务IV, 126=密文 }`；GCM 条件 `encryptMethod==1 || deviceSupportType==4`；
`deviceSupportType != 4` 时 IV 末 4 字节为递增计数器。

**UDID 的取法（和安卓版对齐）**：申请调试 Profile 时写进 `deviceList` 的 UDID 必须就是手表认的那个值，否则装到一半被手表侧回滚（图标出现又消失）。安卓原版是 `WatchDeviceIdentity.buildUid(serialNumber, address)` = `sha256Hex( upper(trim(序列号)) + upper(trim(地址去掉 " : )) )`，输出 64 位大写 hex；公式已用 GT 6（Atum-B19F）实测逐字节确认一致，**分歧全在「地址」这一项上**，同一块表三端各给一个：

| 来源 | 值 | `sha256(SN + 值)` |
| --- | --- | --- |
| 安卓版配对地址 | `E0:77:26:CF:B8:22` | `F758D8CB…9117F6AE` ← 正确、装得上 |
| 手表 1/7 tag34 自报 | `E0:78:26:CF:B8:22`（第 2 字节差 1） | `C93E5089…FEC2B5F2` |
| 鸿蒙连接地址 | `64:DE:E0:6B:BA:0C`（另一张网口的虚拟地址） | `A2CD0E53…7ED572B` |

也就是说：公式一样，但鸿蒙 App 拿不到安卓那侧的配对地址（三方只能读到会话用的虚拟地址），纯算必然对不上。现在 `handleProductInfo` 的处理是：

- `WatchLink.macCandidates()` 造候选地址：tag34、连接地址、以及它们各自的**单字节 ±1..±4 邻值**、1/7 里其它长得像 MAC 的串（≤200 个，GT 6 实测出 98 个候选）；
- 逐个算 `sha256(SN + 候选)`，谁等于「手工指定 UDID / 已存映射」就用谁，命中后写 `Store.knownUdid(mac)`（`udid_map_<MAC>`）；同时把这条差值学成规律 `Store.udidRule()`（这台表学到的是 `t34|1|-1`，即 tag34 第 2 字节减 1），换一块新表直接按规律取地址，不必再手工指定；
- **存 UDID 的当场就反查**（`WatchLink.learnUdid()`，由「设备管理 → 手工指定 UDID / 手表蓝牙地址」调用，结果直接显示在提示里）——早期版本只在收到 1/7 时反查一次，「先连表 → 后填 UDID」这个顺序下必然学不到，表现就是手工值明明装得上、`buildUid` 却还是 tag34 那串；
- **没有安卓手机时的正路：用户自己填**。设备管理里「手工指定 UDID / 手表蓝牙地址」这一个输入框同时收两种值：去掉分隔符正好 12 位十六进制 → 当作手表屏上（设置 → 系统 → 关于本机）的蓝牙 MAC，按安卓公式现算（`WatchLink.udidFromMac(序列号, 地址)` = `sha256(upper(SN) + upper(地址去 : -))`，序列号取这台表 1/7 回过的 tag9 / `DeviceRecord.serial`）；否则按 64 位 UDID 处理。算出来的值走同一条保存路径，所以顺带也会 `learnUdid()` 反查、落映射和规律；设备列表副标题现在会显示 `SN xxx`，方便核对用的是哪个序列号；
- 一个都没命中时退回 tag34 原值，诊断页 `UDID 输入：sn=… addr=… tag34=… 用=<地址>(<来源>) 候选=<n> 规律=<rule> 映射=<known>`，另加 `产品信息 1/7：` 的完整标签转储（含字符串/十六进制），用于核对设备号到底来自哪一段；
- 已确认 GT 6 **不会在 1/7 里直接报那个地址**：tag34 只有 `E0:78:26:CF:B8:22` 一个 MAC，另外 tag35 是两段 16 字节的 Base64（`g2PbVKKkQEdtU3isBLSujQ==` / `cSlsFiDW7AjSJdA526+4ng==`）、tag42 是 `TQ00-5RJ-025C23-003450` 这种内部编码，都不等于 `E0:77:26:CF:B8:22`；
- 握手回包里的 `peerAuthId` **不再充当 UDID**（安卓版从不拿它当 uid），只记成 `udidPeer` 供对照 —— 上一版就是它抢先把 `this.udid` 覆盖成握手值，才让 GT 6 一直装不上；
- 序列号按安卓口径处理：tag9 有就用 tag9，为空则回退这台表已存的序列号（`DeviceRecord.serial` 新增字段，`Store.upsertDevice` 不再用空值覆盖）；
- `42/2`（固件播报应用状态：102=安装完成 / 105=删除完成 / 104=处理中）每条记进 `appStatusTrace`，显示在「我的 → 诊断」的 `应用状态播报 42/2` 行；
- 操作口径：拿不到 UDID 就抄手表屏上的蓝牙地址填进「设备管理 → 点设备 → 手工指定 UDID / 手表蓝牙地址」，本 App 现算；有安卓手机时也可以直接抄安卓显示的 64 位 UDID。任一填法都只会做一次，之后这台表（以及按同规律的新表）自动对得上。

### 6. 表盘替换法（鸿蒙 6.0.0.32+）

普通"新增表盘"在新固件会被授权/摘要校验拦掉，因此改为挑选手表上已登记且允许改写的普通表盘槽：

1. 拉一次新鲜列表复核目标（版本必须未变、仍可替换），列表请求用 `39/2 {1=空, 6=2}`（普通列表是 `6=3`）；
2. `39/3 { 1=资源ID, 2=新版本, 3=1 }` 申请替换，校验回包 `error=0` 且 `need=1`；
3. 走 40 文件传输，载荷名 `资源ID_新版本`；
4. 等 `39/5` 上报（type=2 还要补一次后置 `39/3 op=1`）+ 后置操作之后**自己拉的那份列表**出现新版本
   + 原生传输结果，全部满足才判定成功（对齐安卓 `onList(faces, generation, ownQuery)`）。

界面入口：表盘管理 →「安装」→ 直接传输 / 替换法安装 两步选择 → 选 `.hwt` → 选槽位 → 确认后才开事务；
进度浮层带「取消」，走 `cancelFaceReplace()` 静默回收事务。

**预置表盘识别（实测）**：WATCH FIT 2（鸿蒙 6.0.0.32+）的出厂预置表盘**不带** bit1(0x02)，
和真正的第三方槽一样只报 `0x04`（可删除），只有相册/视频表盘带 0x10/0x20 能认出来。
所以单看标志位必然把预置当普通表盘，而固件对预置槽一律回 `need=0` / `100014`。
本工程加了一层按设备分开的行为记忆（`face_own_<mac>` / `face_reject_<mac>`）：

- 传输或替换成功 → 记为"第三方表盘（本工具传的）"，替换列表里排最前；
- `need=0` 或 100014/140014 → 记为"预置表盘"，角标与替换列表都置灰并写明原因；
- 表盘行菜单「这块不是预置表盘」可解除误判。

列表副标题同时摊出原始 `type 0x..`，`face item ...` 逐条日志与安卓 `handleWatchfaceList` 对齐，
便于继续收敛识别规则。

### 6.1 0x28 注册被拒的恢复（对齐安卓）

- `100008/140008`（表盘已存在）：不报错，改发 `39/3 op=1` 直接启用已有那份
  （安卓 `activateExistingWatchfaceUpload`）；
- `100004/10004/140004`（表盘服务忙）：等 800ms 原样重发一次再判失败（安卓 `recoverAfter100004`）；
- 替换事务里 0x28 传完只是事务的一半，必须静默回收 Promise/兜底定时器
  （`endUploadQuiet`），否则 120s 后会冒一句"手表长时间没有响应"把在等上报的事务判死。

### 7. 签名

- 容器：`0xBE` magic + bundle + 文件表（文件名/附加字段/8 字节长度/内容）；
- 头部：`proBlock`（0x02 块头 + profile）+ `0x00 块头`；
- 摘要：4KB 分片的 SHA256；
- CMS：`SignedData` + `SHA256/ECDSA`，证书链按 issuer/subject 哈希排序（根→叶）；
- 尾部：`"hw signed app   1000"` + int32 子长度；
- 外层 ZIP 手写：`extract_version=10`、`create_system=DOS`、STORED、无 extra 字段。

---

## 六、AGC 接口

| 用途 | 接口 |
| --- | --- |
| 取 token | `POST /api/oauth2/v1/token` |
| 设备列表 / 新增 | `GET/POST /api/publish/v2/device/list`、`/api/publish/v2/device` |
| 证书列表 | `GET /api/publish/v2/cert/list`（DevEco 模式改用 `POST /api/cps/harmony-cert-manage/v1/cert/list`） |
| 申请调试证书 | `POST /api/cps/harmony-cert-manage/v1/cert/add`（DevEco：`certType` 传字符串 `"1"` + `reqSource:"IDE"`）/ `POST /api/publish/v3/cert`（SA：`certType` 传数字 `1`） |
| 应用查询 | `GET /api/publish/v2/appid-list?packageName=` |
| 应用创建 | `POST /api/publish/v3/app?projectId=` |
| 项目列表 | `GET /api/project-service/v1/projects` |
| Profile | `POST /api/publish/v3/provision`（SA）/ `POST /api/cps/provision-manage/v1/ide/test/provision/add`（DevEco） |
| URL 重签 | `POST /api/amis/app-manage/v1/objects/url/reapply` |

两种凭据模式：

- **AGC API 客户端**：`我的 → AGC 密钥 → 导入 AGC 密钥`，选 `agc-apiclient-*.json`，取 `client_id` / `client_secret`；
- **DevEco 账号**：`我的 → AGC 密钥 → 登录 DevEco 账号`，内置 WebView 登录后从 localStorage/cookie 提取 `oauth2Token`、`uid`、`teamId`，请求头切换为 `oauth2Token` / `uid` / `teamId` + DevEco UA。

### 调试证书自愈（`Agc.ensureCert`）

签名必须用「公钥与内置私钥 `rawfile/wl_key.pem` 配对」的那张 type=1 调试证书，否则手表静默回滚。流程：

1. 拉证书列表（`certArray()` 兼容 `list/certList/certificateList/records/rows/result` 与 `data` 直挂数组等形状，读空时把响应头 300 字节打进日志）；
2. 两轮扫描（先看落盘 `cert_id`，再扫其余），只接受 `type=1` + 未过期（`expireTime` 秒/毫秒/日期串都认）+ 逐张下载证书比对 EC 公钥点；
3. **列表为空、或没有一张与内置私钥配对 → 直接用内置 CSR 申请一张 `wl_dbg_xxxx`**，两条通道按当前登录态先后各试一次，任一成功即采用；
4. 云端回「已有相同公钥的证书」不算失败——CSR 固定，那张必然是内置证书，回列表按公钥认领，比对不了就认领名字 `wl_dbg_*` 的调试证书（最终仍有 Profile 公钥硬闸兜底）；
5. 读不到内置公钥点时，沿用仍在列表里的老 `cert_id`，不白占配额；
6. `provision()` 把「证书 + Profile」整体重试一次：Profile 里的开发证书与内置私钥不配对时，清掉 `cert_id` 重新申请，而不是把「去 AGC 手动删证书」直接甩给用户；
7. 申请失败时错误里带上**两条通道的云端原文**，便于继续定位。

---

## 七、已知限制

1. **签名需要自己的开发者账号**：本仓库不带任何 AGC 凭据，安装前必须登录自己的华为开发者账号（DevEco 账号或 AGC API 客户端）。账号里没有与 `rawfile/wl_key.pem` 配对的调试证书时，App 会用内置 CSR 自动申请一张（见第六章「调试证书自愈」）；只有配额满、账号未签协议、或两条通道都拒绝时才报错，错误里带云端原文。
2. **SPP 为主、GATT 兜底**：SPP 5 次重试仍失败时自动回退 `FE86/FE01/FE02` 低功耗通道；GATT 通道未在真机验证，若手表固件对 `writeWithoutResponse` 有限制可能仍需调整。
3. **本工程 HAP 需要自己的签名配置**：`build-profile.json5` 的 `signingConfigs` 为空，本仓库产出 unsigned HAP，装手机需要自行在 DevEco 里配置签名（这不是手表包的签名，两套东西）。
4. **出厂预置表盘没有可靠标志位**：本表固件对预置槽只报 `0x04`（可删除），不打 `0x02`（预置），
   因此第一次尝试替换预置表盘必然仍会失败一次（固件回 `need=0` / 100014）；失败后该槽会被记住并标成
   "预置表盘"置灰，本 App 传过的表盘则直接标"第三方表盘"排在最前。详见第五章第 6 节。
5. **签名产物落应用沙箱**：手机上没有静默写公共「下载」目录的 API（`Environment.getUserDownloadDir()` 在手机上抛 801、直写 `/storage/Users/currentUser/Download` 是 EPERM），所以签好的包留在 `files/signed/<bundle>_signed.hap`。
6. **主题只跟随系统**：应用库右上角的外观切换入口、`Theme.mode()/setMode()` 与 `watch_theme` 偏好存储已全部删除，深浅色完全由系统决定（`EntryAbility.onConfigurationUpdate` 实时跟随）。
7. **华为 ID 抓取依赖 WebView Cookie**：与 Android 版一致，登录页改版可能导致正则匹配失败，此时页面不会自动返回，可点“已完成登录，立即读取”重试，或长按设备手动填写账号 ID。
8. **系统配对需手工确认**：首次连接时手表会弹配对确认框，超时（约 20s）后会自动转直连尝试；若手表侧留着旧的失效配对记录，需先在系统蓝牙设置里"取消配对"再重连。
9. **底部 tab 写死强效材质**：官方推荐低算力机型用 `ADAPTIVE` 自适应以免卡顿发热，这里按需求固定 `IMMERSIVE + EXQUISITE`——低端机上可能更吃 GPU，且用户「设置 → 桌面和个性化 → 沉浸光感」选弱档时最终观感仍会被系统收敛；不支持沉浸材质的设备设了不报错也不生效。
10. **新型号（WATCH GT 6 等）握手回包字段未适配**：老表走完整 HiChain 四步正常，GT 6 在 1/40 回包上被判「解析失败」，说明它没按 `isoSalt/returnCodeMac/encAuthToken` 这套键名应答。当前版本已把回包的键名、`errorCode`、原文前缀显示到「我的 → 诊断」的 `HiChain：` 行，拿到真实形状后再补映射；在此之前不要凭猜测改握手报文。
11. **GT 6 装完又回滚的根因已实测确认：不是公式错，是「地址」拿不到**。安卓 `buildUid(序列号, 配对地址)` 用的配对地址是 `E0:77:26:CF:B8:22`，而手表 1/7 tag34 自报的是 `E0:78:26:CF:B8:22`（第 2 字节差 1），鸿蒙侧连接用的是 `64:DE:E0:6B:BA:0C` —— 用后两者算出的 UDID 都进不了 AGC 的设备校验，Profile 一签错表就回滚。现在按候选地址反查 + 学习差值规律处理（见第五章第 5 节），首次仍建议手工指定一次：抄手表屏上的蓝牙地址（关于本机里的 MAC）让本 App 现算，或直接抄安卓显示的 64 位 UDID。此前加的「传完自动回查列表并报安装被回滚」已按要求移除，只保留 `42/2` 播报记录。

---

## 八、构建校验记录

```
> hvigor BUILD SUCCESSFUL
产物 entry/build/default/outputs/default/entry-default-unsigned.hap（v1.3 / versionCode 130，1452073 B）
产物 build/outputs/default/HarmonyWatchAssistant-default-unsigned.app（assembleApp 打包，1453457 B，含 entry-default.hap + pack.info + pac.json）
ArkTS 编译 0 error（仅保留 getContext 等官方弃用告警）
codelinter 0 error，仅 2 条 Dialogs 自定义组件的性能 warn（既有写法）
深色模式这轮：新增 resources/dark/element/color.json 后 HAP 内 resources.index 由 2841 B 增至 2997 B（8 个深色色值已打进包）；
本轮改动文件 Theme.ets / EntryAbility.ets / Index.ets 单独跑 codelinter → No defects found
证书这轮：Agc.ets 重写 ensureCert（空列表/无内置证书自动申请、两条通道都试、同公钥改认领、跳过过期证书、列表形状兼容），
provision 改为证书+Profile 整体重试一次；assembleHap BUILD SUCCESSFUL，codelinter Agc.ets → No defects found
实测机型：nova 15 Ultra（HarmonyOS 6 / API 26）+ HUAWEI WATCH FIT 2（鸿蒙 6.0.0.32+）
UDID 这轮（v1.4 / versionCode 140）：HiChain.parse 加固 + 多设备状态重置 + UDID 取法对齐安卓 buildUid，
最终按「用户自己填」收口：WatchLink.isMac() / udidFromMac(序列号, 地址) 现算，设备管理同一个输入框
兼容 12 位 MAC 与 64 位 UDID，列表副标题显示 SN；曾试过的「读系统配对列表自动推算」已按要求整体回退。
assembleHap / assembleApp 均 BUILD SUCCESSFUL；codelinter WatchLink.ets / Store.ets / DevicesPage.ets / Models.ets → No defects；
Node 复算 sha256("5RJTQ25C23003450" + "E07726CFB822") = F758D8CB…9117F6AE（大小写、带 : 或 - 三种写法都得同一值）
```
