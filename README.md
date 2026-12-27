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
        │   │   ├── Log.ets             # hilog + 内存环形缓冲（全量报文、导出用）
        │   │   ├── Models.ets          # AppItem / Pkg / WatchItem / DeviceRecord / ScanRow / HuaweiIdArg
        │   │   ├── Theme.ets           # 深浅色，只跟随系统
        │   │   └── Util.ets            # 字节/十六进制/大小/缓冲转换
        │   ├── service/
        │   │   ├── Protocol.ets        # 0x5A 帧、CRC16、TLV、varint、分帧、TLV 递归转储 tree()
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
        │   ├── view/Dialogs.ets        # 账号、通用输入、选项（替 ActionSheet）、提示（替 AlertDialog）、进度遮罩、Chip
        │   └── pages/
        │       ├── Index.ets           # 官方 HdsNavigation + HdsTabs
        │       ├── tabs/StoreTab.ets   # 应用库（可下载 / 悬赏）
        │       ├── tabs/DeviceTab.ets  # 我的手表
        │       ├── tabs/MeTab.ets      # 我的
        │       ├── DetailPage.ets      # 应用详情
        │       ├── AppManagerPage.ets  # 已安装应用 / 表盘管理
        │       ├── PairPage.ets        # 搜索并配对
        │       ├── DevicesPage.ets     # 设备记录 + AGC 同步
        │       ├── HuaweiIdPage.ets    # WebView 抓华为账号 ID
        │       ├── DevEcoLoginPage.ets # DevEco 账号登录（取 token/uid/teamId）
        │       ├── LogPage.ets         # 运行日志：全量报文查看 + 导出 txt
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
| 禁止 router | 全工程 grep `@ohos.router` 零命中：首页 `HdsNavigation(this.stack)`，栈用 `@Provide('navStack') stack: NavPathStack` 下发，子页共 15 处 `pushPath` 跳转，目标页统一由 Index 的 `pageMap()` builder 经 `.navDestination(this.pageMap)` 分发 |
| 顶部一律用系统标题栏（HDS） | 9 个页面（Index + 8 个子页）的顶栏全部换成 `@kit.UIDesignKit` 的 `HdsNavigation` / `HdsNavDestination`，参数集中在 `Theme.hdsBar(mainTitle, menu?)` 一处，页面里只写 `.titleBar(Theme.hdsBar('…'))`；不碰原生 `.title()` / `.titleMode()` 自绘，也不自己画顶栏——原生 `NavigationAttribute` 的 `systemMaterialEffect` 只覆盖返回键 / menu 的小背板，整条标题栏的沉浸光感官方只在 HDS 上开放 |
| 标题栏材质、顶部要铺到屏幕最上沿 | `hdsBar()` 里 `style.systemMaterialEffect = { materialType: IMMERSIVE, materialLevel: EXQUISITE }`（与底部 HdsTabs 同档位）+ `blurStrategy: BlurStrategy.ENABLE`（默认 ADAPTIVE 会按算力档位砍掉模糊）；`enableComponentSafeArea: false`（不把标题栏设成组件级安全区，否则内容永远钻不到它底下，看不出通透）；`avoidLayoutSafeArea: true`（**真机踩过的坑**：默认 false 时整条标题内容带从 y=0 起画，主标题和返回键压在状态栏的时间/电量上面，即「文字错位」；设 true 只让标题栏内容避让状态栏，背景的延伸由组件本体的 `ignoreLayoutSafeArea` 与窗口的全屏设置负责，两者互不冲突）。背景铺到屏幕最上沿由组件本体 `.ignoreLayoutSafeArea([SYSTEM],[TOP,BOTTOM])` + `.expandSafeArea()` 负责，另一半在 `Theme.paint()`：`setWindowLayoutFullScreen(true)` + 状态栏/导航条底色 `#00000000`——非全屏时状态栏那条是系统画的实色，半透明标题栏只能画在它下面，看着就是「一根长条」 |
| 标题栏模糊要最强、返回键要跟材质 | `scrollEffectOpts = { enableScrollEffect: true, scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR, blurEffectiveStartOffset: LengthMetrics.vp(0), blurEffectiveEndOffset: LengthMetrics.vp(56) }`（官方说法：比 GRADIENT_BLUR「模糊区域更大、过渡更自然、沉浸感更强」）+ `scrollEffectStyle.backgroundStyle.blurRadius: 128`（该字段上限，仅两种渐变模糊生效）+ `maskExtraHeight: 0`（官方：实际蒙层高度 = 标题栏高度 + `maskExtraHeight`，默认 32；留默认或给大值会让模糊带往下多伸一大截，刚进页面标题栏下面那行正文就被糊住），`originalStyle.backgroundStyle` 同给 128；刻意不写 `backgroundColor`，配了底色滚动模糊就被盖掉。模糊跟着内容联动得靠 `.bindToScrollable()`：Index 绑 StoreTab/DeviceTab/MeTab 三个 `Scroller`，Log/Detail/AppManager/Pair/Devices/InstallCheck 六页各绑自己的（HuaweiIdPage 无滚动容器、DevEcoLoginPage 是 Web，不绑）。标题字号 `mainTitleSize: TitleSize.TITLE_ML`（MINI 档默认偏小），返回键直接用 `HdsNavDestination.titleBar()` 自带的沉浸光感背板，去掉原先手写的 `.backButtonIcon()` |
| 标题栏文字不能压到状态栏上 | `hdsBar()` 里 `avoidLayoutSafeArea: true`——HDS 默认 false 表示标题栏**不**主动避让安全区，整条内容带（主标题 + 返回键 + menu）从 y=0 起画，真机上就是标题盖住状态栏时间/电量。设 true 之后标题带下移到状态栏之下，背板仍由 `ignoreLayoutSafeArea` / `expandSafeArea` / 全屏窗口铺到最上沿，观感不变 |
| 标题栏文字/图标跟随深浅色 | `hdsBar()` 里 `style.originalStyle.contentStyle` 与 `style.scrollEffectStyle.contentStyle` 同一份：`titleStyle.mainTitleColor / subTitleColor` = `Theme.tx()`（浅色 `#000000`、深色 `#FFFFFF`），`backIconStyle / menuStyle / subIconStyle` 的 `iconColor / textColor` 同值。两处必须都挂，只挂一边会「进页面是白的、滚一下才变黑」；页面都有 `@StorageLink('dark')`，系统切深浅色时 `build()` 重跑即重算颜色 |
| 「很大空」＝状态栏被算了两遍 | 首屏留白统一只用 `Theme.BAR_H()`（= `NAV_H` 56vp + `statusH()`），不再额外加一次状态栏高度；`statusH/navIndH` 由 `Theme.insets()` 从 `getWindowAvoidArea` 的 px 除以 `display.densityPixels` 换算成 vp 写进 AppStorage，并监听 `avoidAreaChange`（折叠屏展开、横竖屏切换会变），取不到按 0 兜底 |
| 首页「可下载 / 悬赏」筛选栏跟随滚动 | `tabs/StoreTab.ets` 的分段器和搜索框不再是 Column 里的固定头部，抽成 `@Builder filterBar()` 放进 `List` 的第一个 `ListItem`，跟应用卡片一起滚（对齐系统应用商店的手感）；加载失败时错误 + 「重试」也变成一个 `ListItem`。列表用 `contentStartOffset(Theme.BAR_H())` 避让标题栏，滚动时内容从半透明标题栏底下穿过；`List` 的 `Scroller` 由 Index 传入并 `bindToScrollable`，模糊才会跟着滚动联动。`DetailPage` 同理把 `padding({ top: Theme.BAR_H() })` 从外层 Column 挪进 `Scroll` 的内容 Column，让滚动区真正铺到屏幕顶 |
| 深浅色只跟随系统 | `Theme.apply()` 读 `resourceManager` 的 colorMode 写进 `AppStorage` 的 `dark`（页面用 `@StorageLink('dark')` 重绘），`EntryAbility.onConfigurationUpdate` 让系统切换即时生效；应用内不做任何主题切换入口 |
| 深色启动不闪白 | 启动窗口是系统画的，JS 还没跑，只能靠资源限定符：新增 `entry/src/main/resources/dark/element/color.json`，把 `bg/card/tx/tx2/line/blue/orange/seg` 整套刷成深色值，`module.json5` 的 `startWindowBackground: "$color:bg"` 在深色下即为纯黑。真窗口底色在 `onWindowStageCreate` 里用 `getMainWindowSync()` 同步调 `Theme.paint()` 抢在首帧前刷好（`getLastWindow` 是异步的，会闪白），`Theme.paintWindow()` 保留作异步兜底 |
| 弹窗只用应用内卡片样式 | 系统 `ActionSheet` / `AlertDialog` 全部换成 `view/Dialogs.ets` 的 `@CustomDialog`：选项类用 `ChoiceDialog`（卡片 + 副标题 + 危险项标红 + 限高可滚动），提示类用 `TipDialog`（可带次级按钮），输入类用 `InputDialog` / `AccountDialog`。1.5 补齐最后两处：`DevicesPage` 的设备操作弹窗（原 `showActionSheet`）和 `DetailPage` 的悬赏 / 邮件缺失提示（原 `AlertDialog.show`） |

---

## 四、功能对照（Android → HarmonyOS）

| Android | HarmonyOS | 说明 |
| --- | --- | --- |
| `MainActivity` 三页 | `Index` + `StoreTab` / `DeviceTab` / `MeTab` | 应用库、设备、我的 |
| `Api` / `AppItem` / `Adapter` | `Repo` / `Models.AppItem` / `StoreTab.appCard` | 目录 + 包列表、搜索、可下载/悬赏分段 |
| `DetailActivity` | `DetailPage` | 80vp 图标、三项统计、分享/复制链接、适配 chips、截图横滑、介绍、版本表、悬赏弹窗 |
| `AppManagerActivity` | `AppManagerPage`（`type===1`） | 已安装列表、安装（直接/签名）、卸载 |
| `FacesScreen` / `FaceCardActions` | `AppManagerPage`（`type===2`，即「表盘管理」） | 整页复刻腕镜「表盘」tab：HWT 文件卡（预览图 + 名称/格式/大小/版本/屏幕 + 载荷类型选择 + 格式说明）、「选择 HWT」「刷新列表」「清除导入缓存」「直接安装」「替换安装」、操作状态卡、逐卡 替换 / 启用 / 删除；详见第五章第 6 节 |
| `PayloadKinds` / `HwtSource` | `PayloadKinds` + `HapInspector.extractFace` | `bin` / `container` 两分与三分类文案（无 STRIPPED，见第六章） |
| `PairActivity` | `PairPage` | 扫描列表（含系统已配对设备，见第八章「已配对反而搜不到」）、长按改华为账号、连接后返回 |
| `HuaweiAuth` / `HuaweiIdActivity` | `HuaweiIdPage` | 内置 WebView（电脑版 UA）加载开发者控制台，自动从 Cookie `x-hd-grey` 提取 `agcTeamId-(\d+)`，取到后回到账号弹窗并回填 |
| `DevicesActivity` | `DevicesPage` | 同步到 AGC 并申请 Profile、复制 UDID、删除记录 |
| `HapSigner` / `P7b` / `Der` | `HapSigner` / `P7b` / `Der` | 华为 HAP 容器、proBlock、CMS(SHA256/ECDSA)、signHead、手写 ZIP |
| `AgcApi` | `Agc` | token、应用查询/创建、证书、设备、Profile（DevEco 通道 + SA 通道）、URL 重签 |
| `NativeHuaweiWatchBackend` | `WatchLink` | 连接、鉴权、配对收尾、列表、安装、表盘替换 |
| `HuaweiProtocol` | `Protocol` | 0x5A 帧头、CRC16(0x1021)、TLV、varint、分帧 |
| `HuaweiAuthProtocol` | `HiAuth.HiChain` | 四步 JSON 握手、`hichain_return_key` |
| `IsoAuth.checkPeerError` | `HiChain.errKey` | 对端显式报错识别：上游只认 `errorCode`，本工程额外认 `groupErrorMsg / errorMsg / errorInfo / failReason`，并区分最外层与 payload（见第五章第 2 节） |
| `HuaweiCryptoSupport` | `Crypto` + `HiAuth` | 摘要、PIN 解密、HKDF、bonding secret、AES-GCM/CBC |
| `HuaweiFileUploadProtocol` | `WatchLink.handleUpload` | 40/2 文件信息、40/3 hash、40/4 参数、40/5 分块、40/6 确认、40/7 结果 |
| `WatchfaceReplace` | `WatchfaceReplace` + `FaceTx` | 替换法状态机（前置列表复核、need 校验、后置确认）；槽位判定已对齐上游 1.2.3（归一化 ID + 恰好一次、长编号、空版本、重复 ID 单行锁定、`PayloadKinds` 只放行 BIN） |
| `HuaweiInstallPackageInspector` | `HapInspector` | `.hwt` / `.app` / `app.bin` 识别与载荷提取 |
| `Img` | 系统 `Image(url)` | 鸿蒙图片组件自带内存+磁盘缓存，无需自建 LRU |
| `Dl` 悬赏 | `DetailPage.bounty` | 邮箱 `harmonywatchapp@163.com`、`0.1 元`、`mailto:` 拉起邮件（失败复制邮箱） |
| —（安卓靠 logcat） | `Log` + `LogPage` | 鸿蒙独有：内存环形缓冲记全量报文 + TLV 树，「我的 → 运行日志」查看并导出 txt，见第五章第 8 节 |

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
  开扫时先 `connection.getPairedDevices()` 把**系统已配对设备**直接补进结果（`emitPaired`，回调多带一个
  `paired` 标记）——已配对的手表不再广播可发现，只等 `bluetoothDeviceFind` 会「已经配对反而搜不到」；
  补进来的设备一律再过 `WatchLink.watchLike()`：名字命中 HUAWEI/HONOR/WATCH/BAND/GT/FIT **或** 蓝牙设备类别
  `connection.getRemoteDeviceClass()` 是可穿戴（`MAJOR_WEARABLE` / `WEARABLE_WRIST_WATCH`），
  否则已配对列表里的耳机、车机、电脑会一起涌进配对页；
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

失败提示已翻译为中文，并在文案含"配对/通道"时于配对页显示「打开系统蓝牙设置」入口；「我的 → 运行日志」页头带通道类型、蓝牙开关、系统配对状态、最近错误码。

### 2. 鉴权

- 1/22 设备状态 → 1/51 安全协商（`mode` 由 `deviceSupportType` 推出：4→4，1/2/3/8→2）；
- 完整 HiChain 四步：`isoSalt` / `peerAuthId` / `token` / `encAuthToken`，会话密钥 `HKDF(psk, randSelf‖randPeer, "hichain_iso_session_key")`，最终密钥 `hichain_return_key`；
  - 回包解析（`HiChain.parse`）不认字段时**不再只报一句「解析失败」**：`HiStep` 带 `reason`/`keys`，把 payload 的真实键名、`errorCode`、`errorMessage`、原文前 200 字符一并吐到「需要鉴权」提示和运行日志页头的 `HiChain：` 行，方便按固件差异适配；
  - 兼容三种已知形状差异：payload 被再包成 JSON 字符串、键直接挂在根上（无 payload 外层）、JSON 前后补 NUL/空白（`jsonSlice` 截第一个 `{` 到最后一个 `}`）；
  - 收尾应答只回 `returnCode`/`result`/`authResult` 而没有密文字段的固件，按第四步成功处理（此前一律落到「解析失败」）；
  - **对端直接报错**（1.6）：`HiChain.errKey` 在 payload 和最外层两处扫 `groupErrorMsg / errorMsg / errorInfo / error / errorCode / failReason`，命中即 `HiStep.step = -1`、`errorCode` 取原值，不再当成「未识别的字段」。实测：手机装了官方「华为运动健康」时，手表对本工具的 op=2 第一步直接回 `{"groupErrorMsg":32896}`（`32896 = 0x8080`，固件没给可读原因，语义未证实，不臆造）；
  - op=2 被这类错误拒绝时按「本地密钥已失效」处理：清 `Store.secret(addr)` + `secretKey/pinCode`，自动回到 1/44 重新协商配对（与 step1 token 不匹配的恢复同一条路）；op=1 仍被拒绝才弹提示，文案点明可能是运动健康独占设备组，建议先在运动健康里断开该手表，**并明确劝阻在手表上解除配对（会清数据）**；
  - `Tlv.parse` 增加 `cut` 标志，回包尾部有解不掉的剩余字节时在日志里明确写「TLV 尾部被截断（分帧没收全）」，与「字段名不同」区分开；
  - 发出去的握手 JSON 全文按 `hiChain tx …` 落 hilog（`hdc shell hilog | grep WL`），逐步结果累加进 `hiTrace`。
- HiChain Lite：`digestSecret` ⊕ `sha256(hex(PIN))`，`alg==1` 时走 PBKDF2(hex(key), hex(nonce), 1000, 256bit)；
- PIN 由协议内部协商，**手表屏幕不会显示，用户无需（也无法）手动输入**，全部由 1/44 回包解密得到；
- **PIN 解密（1/44 回包）**：密钥 `digestSecret(authVersion)`，密文取 tag1、IV 取 tag2，`encryptMethod==1` 走 AES-GCM，否则 AES-CBC/PKCS7（与安卓 `decryptPinCode → cryptTransaction(2, …)` 等价）。
  - 主路径与安卓行为严格一致：**只要解密不抛异常就采纳，不校验明文内容**——手表加密的可能是 16 字节协议随机数而非 6 位数字，早期版本强制「必须是数字/可打印」会误杀正确结果。
  - 主路径解出二进制时，再按「密钥 V1/V2/V3 × 算法 GCM/CBC-PKCS7/CBC-NoPadding × IV 原值/12/16/补零 × 字段正反」扫一遍候选，优先采纳像 PIN（全数字 4~8 位 / 可打印 ASCII / UTF-16LE 数字）的结果，并保留主路径结果兜底。
  - 失败时把 `authVersion / encMethod / devType / authAlg / ct / siv / 候选明文` 写入运行日志页头，便于按固件差异继续收窄。
  - `cryptoFramework` 在个别机型上调用对称解密会直接抛错（且被上层 catch 吞掉），此时自动退回**纯 ArkTS 实现的 AES-128-CBC**（`service/Aes.ets`，S 盒按 GF(2⁸) 定义生成，已在 Node 侧用真实固件数据交叉验证），保证 PIN 一定能解开；运行日志页头的 `AES 系统调用` 一行记录首次失败原因。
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

**UDID 的取法（和安卓版对齐）**：申请调试 Profile 时写进 `deviceList` 的 UDID 必须就是手表认的那个值，否则装到一半被手表侧回滚（图标出现又消失）。安卓原版是 `WatchDeviceIdentity.buildUid(serialNumber, address)` = `sha256Hex( upper(trim(序列号)) + upper(trim(地址去掉 " : )) )`，输出 64 位大写 hex；公式已用 GT 6（`Atum-B19F`，正式型号名 `WATCH GT 6`，见 55/2 的 `httpProxy /dataService/v1/user/dataSources` 回包）实测逐字节确认一致，**分歧全在「地址」这一项上**，同一块表各端各给一个：

| 来源 | 值 | `sha256(SN + 值)` |
| --- | --- | --- |
| 安卓版配对地址 = **手表 1/51 tag9** | `E0:77:26:CF:B8:22` | `F758D8CB…9117F6AE` ← 正确、装得上 |
| 设备自报（55/1 明文回包 `deviceSn`） | 直接就是这个 64 位值 | `F758D8CB…9117F6AE` ← 与上行同值 |
| 手表 1/7 tag34 自报 | `E0:78:26:CF:B8:22`（第 2 字节差 1） | `C93E5089…FEC2B5F2` |
| 鸿蒙连接地址 | `64:DE:E0:6B:BA:0C`（另一张网口的虚拟地址） | `A2CD0E53…7ED572B` |

也就是说：公式一样，1.3 之所以装不上，是因为它只看 1/7 tag34 和连接地址这两个错值，把 1/51 里那个真地址整包丢掉了。
现在改成**候选列表**：同一次连接里所有能拿到 UDID 的地方都往一个池子里投，按可信度取最小的 rank，rank 更小的来源才允许覆盖已采纳的值（同级出现不同值只记日志、不来回改，避免握手值和 55 系推送互相打架）。`WatchLink.applyUdid(rank, from, val)` 是唯一的入口：

| rank | 来源 `from` | 产生位置 | 说明 |
| --- | --- | --- | --- |
| 1 | `<sid>/<cid> deviceSn` | `handlePacket()` → `findDevSn()` | 任何明文回包体里出现 `"deviceSn":"<64 位 hex>"` 就直接采纳；GT 6 的 `55/1`（wechatDevice 推的 JSON）就是这个值，等于设备亲口把原版 UDID 告诉我们 |
| 2 | `sha256(SN+1/51 tag9)` | `handleSecurityNegotiation()` 存 `peerMac` → `handleProductInfo()` 算 | **1/51 tag9 才是安卓 `buildUid` 用的配对地址**，旧代码只读 tag1/2/127，一直把它丢掉 |
| 3 | `1/51 tag5` / `HiChain peerAuthId` | `handleSecurityNegotiation()` / `handleHiChain()` step1 | 握手给出的 64 位值；老表（FIT 2）可用，GT 6 的 `peerAuthId` 不是 AGC 认的那个值 |
| 4 | `sha256(SN+1/7 tag34)` | `handleProductInfo()` | 1.3 的做法，保留成低优先级兜底 |
| 5 | `sha256(SN+conn addr)` | `handleProductInfo()` | 最后兜底，几乎一定是错的，只为留一行日志 |
| 6 | `本地记录` | `connectFlow()` 按 MAC 回退 | 连上之前先用这台表上次记下的 UDID 顶着，任何真实来源来了就把它盖掉 |

- 地址清洗统一走 `WatchLink.cleanMac()`：去掉 `: - " 空格 NUL \t \r \n`、转大写，**必须正好 12 位十六进制**才返回，否则当没拿到；`sha256` 的输入是 `upper(trim(SN)) + 12 位大写地址`，与安卓 `buildUid` 同式。
- `handleSecurityNegotiation()` 新增：存 `this.peerMac`（公开字段，`diag()` 里显示成 `手表真实地址（1/51 tag9）：`），没有 tag9 时打 `securityNegotiation 无 1/51 tag9，tags=[…]`。
- `handleProductInfo()` 按上表构造 `MacCand[]` 逐个算并投池，最后打一行汇总 `udid sn=… 采用[…] … peerMac=… selfMac=… addr=…`；一个来源都没有时打 warn。
- 运行日志页头新增 `手表真实地址（1/51 tag9）：` 与 `UDID 来源：` 两行；`HiChain：`、`产品信息 1/7：`、`应用状态播报 42/2` 照旧。
- 多设备隔离、序列号口径（tag9 有就用、否则沿用 `DeviceRecord.serial`）、`Store.upsertDevice` 不用空值覆盖、`42/2` 播报记录全部保持不变。
- 用导出日志跑过一遍真实序列：`本地记录(6)` → `1/51 tag5(3)` → `sha256(SN+1/51 tag9)(2)` 采纳 `F758D8CB…F6AE` → `1/7 tag34(4)` 忽略 → `连接地址(5)` 忽略 → `55/1 deviceSn(1)` 采纳同值，终值与实测可安装的 UDID 一致。
- `42/2`（固件播报应用状态：102=安装完成 / 105=删除完成 / 104=处理中）每条记进 `appStatusTrace`，显示在运行日志页头的 `应用状态播报 42/2` 行。
- 此前加的「传完自动回查列表并报安装被回滚」已按要求移除，只保留 `42/2` 播报记录。

### 6. 表盘替换法（鸿蒙 6.0.0.32+）

普通"新增表盘"在新固件会被授权/摘要校验拦掉，因此改为挑选手表上已登记且允许改写的普通表盘槽：

1. 拉一次新鲜列表复核目标（版本必须未变、仍可替换），列表请求用 `39/2 {1=空, 6=2}`（普通列表是 `6=3`）；
2. `39/3 { 1=资源ID, 2=新版本, 3=1 }` 申请替换，校验回包 `error=0` 且 `need=1`；
   回包**缺 tag127 时按 0 处理**（本工程先这么改，上游 1.2.2 也把「缺 7F」默认成 0，只缺 `need` 才判失败）；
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

**槽位判定对齐腕镜 1.2.1 / 1.2.2 / 1.2.3**（本轮从上游 1.1.0 基线跟到 1.2.3）：

- 资源 ID 一律先归一化再比较（`WatchfaceReplace.resourceKey` = 安卓 `Wire.resourceIdKey`：
  纯数字去前导零），发送时仍用原样 ID；前置列表与后置列表都要求该 ID **恰好出现一次**才认，
  重复即判「无法确定目标」（安卓 `ReplacementState.list()` 的 `count!=1`）。
- **长编号行**（`39/2` 里 tag3 超 32 字节、≤128 字节、纯 ASCII 且含字母、`type==0x09`、expand 缺省或 0）
  按安卓 `Wire.extendedListId` 同样条件识别为「长编号表盘」：只允许启用，**不参与替换 / 删除**，
  也不再拿它去 `39/6` 问表盘名，日志里只打 `<extended-id:N>` 不打原文。
- **空版本行**（tag4 存在但长度为 0）保留空值不填默认，替换直接拒绝并提示
  「手表未提供原版本，暂不能替换」——上游 1.2.2 的口径是删除可以、替换必须有真实原版本。
- **重复 ID 只锁对应那一行**（`WatchItem.ambiguous`），不再因为个别歧义行把整份列表判成只读。
- 版本形状补上安卓 `Core.resource` / `VersionPolicy` 的约束：资源 ID 1~11 位数字，
  版本为 1~4 段十进制且 ≤10 字符；加一后超过 10 字符视为溢出、不当可用版本（`VERSION_INCREMENT_OVERFLOW`）。
- 前置列表复核新增一条安卓 `VersionPolicy.next` 的检查：加一得到的**新版本已经在表上**时直接停，
  不传文件（传上去只会得到同 ID 两条歧义条目）。
- 载荷形态按安卓 `PayloadKinds` 分成 `bin` / `container`：替换法只放行 `bin`
  （安卓 `PayloadKinds.replacementAllowed` 的口径），全能模式的 XML 资源容器在 `Installer.installFaceReplace` 里就拒掉，
  不再白跑一次事务。
- `100004/140004` 的提示改成安卓 `OperationFailureText` 的口径：**表盘/文件数量已达上限**
  （先删一个表盘或清音乐），`10004` 仍按「表盘服务忙」走 800ms 重发一次。

### 6.1 0x28 注册被拒的恢复（对齐安卓）

- `100008/140008`（表盘已存在）：不报错，改发 `39/3 op=1` 直接启用已有那份
  （安卓 `activateExistingWatchfaceUpload`）；
- `100004/10004/140004`：先等 800ms 原样重发一次再判失败（安卓 `recoverAfter100004`）；
  其中 `100004/140004` 的失败文案按 `DeviceRefusal.limited` 报「数量已达上限」，`10004` 报「服务忙」；
- 替换事务里 0x28 传完只是事务的一半，必须静默回收 Promise/兜底定时器
  （`endUploadQuiet`），否则 120s 后会冒一句"手表长时间没有响应"把在等上报的事务判死。

### 6.2 表盘管理页＝腕镜「表盘」tab 的整页复刻

「表盘管理」（`AppManagerPage` 的 `type===2` 分支）不再是一个列表页加菜单，
而是把上游 `ui/FacesScreen.kt` 的控件与顺序原样搬过来；应用管理（`type===1`）保持原样。

- 顺序与按钮位置：`HWT 文件`卡（可展开：预览图 + 名称/格式/大小/版本/屏幕 + 载荷类型选择 + `formatNote` 说明）
  → 一行两枚「选择 HWT」「刷新列表」→ 整宽「清除导入缓存」→「安装方式」标题 + 一行两枚「直接安装」「替换安装」
  → `操作状态`卡 → 段落标题（`全部表盘（N）` / `已读取的表盘（N）` / `表盘列表`）→ 表盘卡片；
  空列表时按安卓 `EmptyCard` 给「正在读取表盘 / 没有读到信息完整的表盘 / 尚未读取到表盘」三态文案。
- 闸门文案取自 `FaceCardPolicy`：`busy`「操作进行中，请保持连接并等待。」、`disconnected`
  「请先前往设备页连接手表」、`refreshing`、`expired`「请刷新表盘列表」、`source`「请先选择 HWT 文件」。
- 每张表盘卡展开后是三枚等宽胶囊 `⟳替换 / ✓启用 / ✕删除`（禁用时 `opacity 0.38` 但**仍可点开原因**），
  原因文案来自 `WatchfaceReplace.reason(item, action)`（对应 `FaceCardPolicy.reason` + `overwriteReason`），
  三类资格分别走 `isReplaceable` / `canActivate` / `canDelete`（对应 `eligible` / `canActivate` / `canDelete`）。
- 「替换安装」和上游一样**只是引导**：统计可替换槽、滚到第一张表盘卡、给 `FacePageGuideButton` 的提示，
  真正的目标选择仍走逐卡「替换」。
- 「直接安装」的载荷名不再裸随机：按安卓 `DirectInstallTargetPolicy` 固定在**首位 2 的九位 ID**
  （200000000~299999999，避开运动健康 17.0.8.320 把首位 6~9 归一化成会员免费表盘的区间），
  取 32 次避开 `WatchLink.faces` 已占用的资源 ID（`resourceKey` 归一化后比较），版本固定 `1.0.0`，
  单载荷超 128 MB（`Core.MAX_MEMBER`）直接拒。
- 直装载荷可在文件卡里选 `BIN 格式` / `XML 格式`（`HapInspector.chooseKind`）；
  默认选 **BIN**，与上游 `preferred`（容器优先）刻意不同——本工程主力机型是 GT / FIT 与 WATCH 省电模式。
- 预览图按安卓 `HwtSource.extractPreview` 的固定候选名 + 图片头 + 2 MB 上限抽取（`preview.image`），只展示不参与传输。
- 删除前先重新读一份列表再弹确认（对应 `prepareDeletion`）：新列表里该行消失、版本变化、
  或该 ID 出现多次，都拒绝这次删除；等待上限 6 秒。
- 标题栏菜单换成上游「疑难解答」里的表盘条目（`TroubleshootingContent` 的表盘部分，以弹窗呈现）。
- 1.6 修掉按钮溢出：`pill` 增加 `span` 权重参数（`Row` 里 `layoutWeight` 优先于 `width('100%')`，
  此前两枚按钮都想占满整行，第二枚被挤出卡片右边界）、文本 `maxLines(1)` + 省略号；
  `capsule` 同样补 `layoutWeight(1)`，三枚胶囊按上游 `weight(1f)` 等分一行，标签超长时省略。
- **`pill` / `capsule` / `valueRow` / `sectionHeading` 必须按引用传参**（单个参数 + 调用处直接写对象字面量，
  参数类型 `PillSpec` / `CapSpec` / `RowSpec` / `HeadSpec`）。ArkUI 的 `@Builder` 只有这一种形式会随状态变量刷新，
  多参数按值传递会把首次构建时的文案和禁用态永久冻在界面上：表盘页表现为「刷新列表」一直写「正在刷新」、
  安装按钮一直是灰的但点击有效（闸门是在点击当下重算的）。改这些片段时不要把参数拆回多个。
- 配套的协议侧修正：`WatchLink.sendFaceOp` 改为**直接下发列表观察到的 tag1/tag2 原值**
  （忙重试时复用 `faceOpId`/`faceOpVer`），不再从 `资源ID_版本` 拼出来的文件名按首个下划线反拆——
  长编号里带下划线，旧写法会把 ID 截断；文件名形式的调用（直装、替换事务）走 `sendFaceOpFile`。

### 7. 签名

- 容器：`0xBE` magic + bundle + 文件表（文件名/附加字段/8 字节长度/内容）；
- 头部：`proBlock`（0x02 块头 + profile）+ `0x00 块头`；
- 摘要：4KB 分片的 SHA256；
- CMS：`SignedData` + `SHA256/ECDSA`，证书链按 issuer/subject 哈希排序（根→叶）；
- 尾部：`"hw signed app   1000"` + int32 子长度；
- 外层 ZIP 手写：`extract_version=10`、`create_system=DOS`、STORED、无 extra 字段。

### 8. 日志（`common/Log.ets` + `pages/LogPage.ets`）

排查 GT 6 这类「设备返回了什么我们没认出来」的问题时，hilog 不够用：单条内容有长度上限、
系统环形缓冲区会被别的进程刷掉、出问题时手上没有数据线。所以现在日志有两个出口，
`L.i/w/e/d` 同时写 hilog **和**进程内环形缓冲。

- **环形缓冲**：`MAX_LINES=30000` / `MAX_CHARS=3000000`，超了只丢最旧的（保留最近 20000 行），
  并统计「已滚出」行数，导出时能看出来是不是丢过；
- **hilog 拆条**：单条超过 700 字符自动切成 `[n/m]` 多段发，避免尾部被吞；
- **全量报文**：`L.verbose`（日志页可切，默认开）打开后，收发两侧各记一条
  `TX/RX/RX(dec)` —— 头一行是方向 + `sid/cid` + 长度，后面是 `Tlv.tree()` 递归转储 + 完整 hex，
  一个字节都不截；关掉退回旧的「前 96 字节摘要」；
- **`Tlv.tree()`**（`Protocol.ets`）：一行一个标签，值能当 TLV 解开的自动递归展开（最深 6 层），
  文本按文本打（判据是 UTF-8 能整段还原 + 无控制字符，所以中文设备名不会被当二进制），
  二进制打完整 hex（每 48 字节换行），`parse` 解不动的尾巴由新增的 `Tlv.rest` 标出「N 字节未能解析」；
- **链路层不留死角**：`onData` 收到就记一条 `RX-B`（传输层原始字节 + 完整 hex），
  非 0x5A 开头的垃圾字节、坏帧、CRC 不匹配的帧全部带完整 hex 落日志——
  这三种情况以前只打数字，正好是「手表回了但我们看不见」的那一段；
- **专门补的三处原文**：`hiChain rx`（tag1 里的 JSON 原样打，没有 tag1 就打 TLV 树）、
  `productInfo`（1/7 全标签树，日志页头仍保留一行式摘要，上限从 1400 提到 4000 字符）、
  `42/2` 应用状态播报（完整树）；
- **时间线标记**：`L.mark()` 在应用启动、开始连接、断开连接、切换全量开关、清空日志处插入分隔条，
  导出后能一眼分清「连接 / 鉴权 / 列表 / 安装」各在哪一段；
- **查看与导出**（我的 → 运行日志）：界面只渲染最近 1500 条且不超过 150KB（一条大报文就可能几十 KB，
  全塞进 `Text` 会卡），导出走 `DocumentViewPicker.save()` 由用户选保存位置；
  弹框前先安静地把全文写一份到应用沙箱 `files/logs/wl-log-<时间戳>.txt`，
  保存框弹不出来（801 / 取消 / EPERM）也不至于白干，失败提示里直接给出沙箱路径，另有「复制」按钮兜底
  （剪贴板上限 200K 字符，超出只拷尾部）。导出正文自带表头：手机型号、系统版本与 API、
  通道、地址/序列号/UDID、`diag()` 的鉴权与错误上下文、日志统计。
- **诊断页已删除（1.5）**：原来的「我的 → 诊断」（`pages/DiagPage.ets`）整页去掉，
  `WatchLink.diag()` 一个字没改，改由 `LogPage` 在页头直接调用它渲染，导出文件同样以它开头——
  信息一条没少，只是不再有第二个入口。代码里凡是提示「去诊断页看」的文案都改成「运行日志」。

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
10. **新型号（WATCH GT 6 等）握手回包字段仍未按老键名适配**：老表走完整 HiChain 四步正常；GT 6 曾经报过 1/40 回包「解析失败」，说明它没按 `isoSalt/returnCodeMac/encAuthToken` 这套键名应答，但在最新一份导出日志的会话里握手是正常走完的（`HiChain 握手完成 op=2`，全程 0 条 W/E、无坏帧 / CRC 丢弃），所以这条降级为「未复现、保留观测」。当前版本已把回包的键名、`errorCode`、原文前缀显示到运行日志页头的 `HiChain：` 行，并且「我的 → 运行日志」会把 1/40 回包 tag1 里的 JSON **原文完整**记下来（含 TLV 全标签树与完整 hex，可一键导出 txt），拿到真实形状后再补映射；在此之前不要凭猜测改握手报文。
11. **GT 6 装完又回滚已定位，UDID 改为候选列表取法**。安卓 `buildUid(序列号, 配对地址)` 用的配对地址 `E0:77:26:CF:B8:22` **就在手表自己的回包里**——`1/51`（securityNegotiation 应答）的 **tag9**，带一个尾部 `0x00`；旧代码只读 1/51 的 tag1/2/127，把它整包丢掉了，才退到 1/7 tag34（`E0:78:26:CF:B8:22`，第 2 字节偏 1）和鸿蒙连接地址（`64:DE:E0:6B:BA:0C`）这两个错值。另外 `55/1`（`com.tencent.wechatrtos` / `hw.unitedevice.wechatDevice` 的解密回包）tag131 → tag7 的 JSON 里有 `{"productId":8240,"deviceSn":"F758D8CB…9117F6AE"}`，等于设备亲口把原版 UDID 报了出来。已确认 `sha256("5RJTQ25C23003450" + "E07726CFB822") == deviceSn`。现在按第五章第 5 节的 rank 表取值（`deviceSn` > `sha256(SN+1/51 tag9)` > 握手值 > `sha256(SN+tag34)` > `sha256(SN+连接地址)` > 本地记录），1.4 里加过的候选地址反查 / 差值规律学习 / 设备管理手工填 MAC·UDID 仍然全部撤销，**不加任何需要向华为申请的接口**。待真机验证：拿这版连一次 GT 6，看运行日志页头 `UDID 来源：` 是否为 `sha256(SN+1/51 tag9)` 或 `55/1 deviceSn`、`手表真实地址（1/51 tag9）：` 是否为 `E0:77:26:CF:B8:22`，再用这个值签 Profile 试装。1/7 里确认没有那个地址：tag34 只有 `E0:78:26:CF:B8:22`，tag35 是两段 16 字节 Base64，tag42 是 `TQ00-5RJ-025C23-003450`。此前加的「传完自动回查列表并报安装被回滚」已按要求移除，只保留 `42/2` 播报记录。
12. **装了官方「华为运动健康」时可能连不上，恢复路径待真机确认**：FIT 2 那份导出日志里 SPP 与 `1/51` 协商都正常
    （`sppConnect ok try=1 secure=true`），但手表对本工具 HiChain op=2 的第一步直接回 `{"groupErrorMsg":32896}`，
    不带任何握手字段。1.6 已把这类对端错误识别出来并按「本地密钥已失效」处理——清掉存的密钥、自动回到 1/44 重新配对，
    重新配对仍被拒才提示先在运动健康里断开该手表（**不要解除配对，那会清空手表数据**）。
    但 `32896 = 0x8080` 没有可查证的公开定义，「运动健康独占设备组导致组凭据失效」只是与现象吻合的推测，
    重新配对能否成功也还没在装有运动健康的机器上验证过；在此之前不要凭猜测改握手报文
    （不加 `groupId`、不换 `serviceType`、不改 `operationCode`）。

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
UDID 这轮（1.4 已发）随后按要求整体撤销：WatchLink 的 macCandidates / resolveUdidAddress / learnUdid /
udidFromMac 与 Store 的 udidFix / knownUdid / udidRule、设备管理的手工填 MAC·UDID 入口全部删除，
handleHiChain 恢复「握手 peerAuthId 即 UDID」、handleProductInfo 恢复「udid 为空时 sha256(SN + tag34)」，
即 1.3 的取法。保留：多设备鉴权隔离（connectFlow 状态重置 + 按 MAC 回退 UDID/序列号 + upsertDevice 不覆盖空值）、
HiChain 响应解析加固与诊断行、42/2 播报、产品信息 1/7 转储。
assembleHap / assembleApp 均 BUILD SUCCESSFUL；codelinter WatchLink / Store / DevicesPage / HiAuth / Protocol / Installer → No defects；
解包核对 modules.abc：udid from peerAuthId / HiChain 响应无法识别 / 产品信息 1/7 在，
手工指定 UDID / 手表蓝牙地址 / 已配对同名 均为 0 次命中

日志这轮（在上一轮回退的基础上叠加，UDID 取法未动）：
common/Log.ets 加进程内环形缓冲（30000 行 / 3000000 字符，超出丢最旧并计「已滚出」）、hilog 超 700 字符自动拆条、
L.d/L.pkt/L.mark/L.hexAll/L.tail/L.dump/L.stats/L.clear 与 L.verbose 全量开关；
Protocol.ets 新增 Tlv.tree() 递归转储 + Tlv.rest（未解析字节数），文本判据改为「UTF-8 可整段还原 + 无控制字符」；
WatchLink.ets 的 TX / RX / RX(dec) 改走 pktLog()（头 + 全量树 + 完整 hex），onData 增加 RX-B 原始字节，
垃圾字节 / 坏帧 / CRC 不匹配带完整 hex，hiChain 回包 JSON 原文、productInfo 全标签树、42/2 全标签树各补一条，
连接与断开头尾加 L.mark；
新增 pages/LogPage.ets（我的 → 运行日志，路由 name=`logs`）：全量报文开关、刷新 / 导出 / 复制 / 清空，
导出先写沙箱 files/logs/wl-log-<时间戳>.txt 再弹 DocumentViewPicker.save()，失败时提示沙箱路径并可复制全文；
界面渲染上限 1500 条 / 150KB。SDK 侧注意：本机 ArkUI 没有 `Switch` 组件（只有 `toggle.d.ts`），
开关必须写 `Toggle({ type: ToggleType.Switch, isOn })`；`Text` 也不接受 `.selectable()`。
assembleHap / assembleApp 均 BUILD SUCCESSFUL；codelinter Log / Protocol / WatchLink / LogPage / Index / MeTab → No defects；
解包核对 modules.abc：运行日志 / 全量报文 / 已滚出 / productInfo tags= / hiChain rx tags= / RX-B /
字节未能解析 / wl-log- / 日志已写沙箱 / 保存框没弹出来 均命中，
手工指定 UDID / 手表蓝牙地址 / 已配对同名 仍为 0 次命中，udid from peerAuthId / HiChain 响应无法识别 仍在

UDID 候选列表这轮（在回退 + 日志的基础上改 WatchLink.ets 一个文件）：
新增 peerMac（1/51 tag9 清洗后的 12 位地址，公开）、udidRank / udidFrom，SRC_DEVSN=1 / SRC_151=2 / SRC_HICHAIN=3 /
SRC_TAG34=4 / SRC_ADDR=5 / SRC_STORE=6 六级优先级，模块级 MacCand；
新增 cleanMac()（去 : - " 空格 NUL \t \r \n 转大写，必须正好 12 位 hex）、applyUdid()（rank 更小才覆盖，
同级不同值只打日志）、findDevSn()（>8192 字节直接跳过，先 indexOf('deviceSn') 再正则
/deviceSn"\s*:\s*"([0-9a-fA-F]{64})"/）；
handlePacket() 开头投 deviceSn（rank1，覆盖 55/1 解密回包及任何明文回包）、handleSecurityNegotiation() 存 peerMac
并投 tag5（rank3）、handleProductInfo() 构造 MacCand[] 逐个 sha256 后投池（rank2/4/5）+ 汇总日志、
handleHiChain() step1 改走 applyUdid（仅来源确实是 peerAuthId 时才写设备记录）、connectFlow() 重置 peerMac
并把本地记录记成 rank6、diag() 加 手表真实地址 / UDID 来源 两行。
assembleHap / assembleApp 均 BUILD SUCCESSFUL；codelinter WatchLink / Log / Protocol / LogPage / Index / MeTab → No defects；
解包核对 modules.abc：sha256(SN+1/51 tag9) / sha256(SN+1/7 tag34) / sha256(SN+conn addr) / peerMac(1/51 tag9) /
udid 采用[ / 忽略候选[ / udid 换来源 / udid sn= / deviceSn / HiChain peerAuthId / 本地记录 / UDID 来源 / 手表真实地址
各命中，旧串 udid from peerAuthId 已为 0 次命中，产品信息 1/7 / HiChain 响应无法识别 仍在；
手工指定 UDID / 手表蓝牙地址 / 已配对同名 / udid_fix_ / udid_map_ / udid_rule 仍全为 0 次命中。
离线用真实导出日志复放优先级链，终值 = F758D8CB…9117F6AE（= 55/1 deviceSn = sha256(SN+1/51 tag9)），与实测可安装值一致。

1.5 这轮（版本号 / 删诊断页 / 原生标题栏 / 弹窗统一）：
AppScope/app.json5 → versionCode 150、versionName "1.5"；
删除 pages/DiagPage.ets，Index.ets 去掉它的 import 与 pageMap 'diag' 分支，MeTab 去掉「诊断信息」行与跳转分支，
`WatchLink.diag()` 不动、改由 LogPage 页头渲染，服务层里「去诊断页看」的提示文案统一改成「运行日志」
（WatchLink 的 PIN 解密失败提示、Installer 的读不到 UDID 提示，以及 HiAuth / Crypto 的注释）；
顶部改系统原生标题栏：Theme 新增 navTitle()（backgroundBlurStyle=BlurStyle.COMPONENT_THICK、barStyle=BarStyle.STANDARD），
Index 用 Navigation.title({main,sub}) + titleMode(Full) 按 tab 切换标题并删掉三个 tab 自绘的大标题行，
DevicesPage / LogPage / AppManagerPage / PairPage / HuaweiIdPage / InstallCheckPage / DevEcoLoginPage / DetailPage
全部改成 NavDestination.title(...)，自绘「‹」返回按钮与 .hideTitleBar(true) 清零，
AppManagerPage 的「安装 / 刷新」迁到 .menus()；
DevicesPage 的设备操作弹窗由 showActionSheet 换成 ChoiceDialog（无 UDID 时前两项置灰），
DetailPage 两处 AlertDialog.show 换成 TipDialog（tipBox 增加 cancel/cancelThen 两个可选参数以承接「复制邮箱」）。
assembleHap / assembleApp 均 BUILD SUCCESSFUL；codelinter Index / DevicesPage / LogPage / AppManagerPage / DetailPage /
PairPage / HuaweiIdPage / InstallCheckPage / DevEcoLoginPage / MeTab / DeviceTab / StoreTab / Theme
→ 0 error，仅 StoreTab.ets:43 一条既有的「循环里读状态变量」warn（本轮未改动的 filtered()）；
解包核对 modules.abc：诊断信息 / ‹ 返回 均 0 次命中，运行日志 4 次、同步到 AGC 并申请 Profile / 删除记录 /
打开邮件 / 复制邮箱 命中，UDID 候选列表那批串（sha256(SN+1/51 tag9) / UDID 来源 / 手表真实地址 / deviceSn）仍在，
手工指定 UDID / 已配对同名 / udid from peerAuthId 仍为 0；
pack.info 与 HAP 内 module.json 均为 versionCode 150 / versionName 1.5，.app 内嵌 hap 与独立 hap 的 modules.abc 逐字节一致；

1.5 顶部二次修正（真机反馈：主界面标题栏占位太大且不透明、子页返回键没用新 API）：
Theme.navTitle() 由 backgroundBlurStyle=COMPONENT_THICK + BarStyle.STANDARD 改成
BarStyle.STACK + backgroundEffect{ radius:24, color:'#80FFFFFF' / '#801C1C1E' }（STACK 让内容顶到标题栏底下，
backgroundEffect 才有东西可糊，alpha 直接控制透明度）；
Index 的 .titleMode 由 NavigationTitleMode.Full 改 Mini，所有标题（根 + 8 个子页）sub 一律留空，
原先塞进副标题的说明文案搬回页面内容（DeviceTab 配对提示、InstallCheckPage 说明、LogPage 统计行 this.info、
AppManagerPage 卸载/菜单提示、DevEcoLoginPage 登录状态行）；
新增 Theme.NAV_H = 56，三个 tab 与八个子页内容容器的 padding.top 全部加上它，避免 STACK 下首行被标题栏盖住；
返回键改新 API：Theme.navBack() 用 SymbolGlyphModifier($r('sys.symbol.chevron_backward')) + fontColor，
每个子页 .backButtonIcon(Theme.navBack(), '返回')（API 19 两参重载，系统符号图标；官方限制不能用 fontSize 改尺寸）。
SymbolGlyphModifier 必须从 @kit.ArkUI 显式 import，不是全局声明，否则报 “only refers to a type”。
assembleHap / assembleApp 均 BUILD SUCCESSFUL（首轮因 SymbolGlyphModifier 未 import 编译失败，补 import 后通过）；
codelinter 13 个文件 → 0 error，仍只有 StoreTab.ets:43 那条既有 warn；
解包核对 modules.abc：backButtonIcon / navBack / navTitle / backgroundEffect / titleMode 均命中
（$r 系统资源编成数字 id，abc 里搜不到 chevron_backward 属正常，SDK sysResource.js 里该符号 id=125833534）；
诊断信息 / 为你的智能手表精选 均 0 次命中，运行日志 4 次，版本仍是 150 / 1.5。
产物 HarmonyWatchAssistant-1.5-unsigned.hap 1528234 B（sha256 e8f651faf6240061…ba284564）、
HarmonyWatchAssistant-1.5-unsigned.app 1529618 B（sha256 ff0b0ba64834f1f6…98d5128d）。

1.5 顶部三次修正（真机反馈：上一版还是没用最新 API）：
按 API 26 / HarmonyOS 7.0 的「沉浸光感」系统材质改 `Theme.navTitle()`——
`NavigationTitleOptions` 新增字段 `systemMaterial?: Material`（navigation.d.ts:2009，@since 26.0.0），
传入 `new uiMaterial.ImmersiveMaterial({ style: ULTRA_THIN, colorInvert: true, interactive: true, lightEffect: {} })`，
`import { window, SymbolGlyphModifier, uiMaterial } from '@kit.ArkUI'`（声明在本机 SDK ets/api/@ohos.arkui.uiMaterial.d.ts）。
材质对象存成 `private static readonly NAV_MATERIAL` 只建一次，避免运行时改参数触发材质重算；
`backgroundEffect` 保留作整条背板 + 不支持材质机型的兜底，`barStyle: BarStyle.STACK` 不变；
`module.json5` 不加 `ohos.arkui.UIMaterial.state` 这条 metadata（不配 = DEFAULT，DEFAULT/ENABLE 下组件级材质都生效；
写 enable 会连带 Dialog/Toggle/Select/Slider/悬浮 TabBar 换皮肤，超出本次范围）。
只改 `common/Theme.ets` 一个文件，根页与 8 个子页共用 `Theme.navTitle()` 自动全生效。
assembleHap / assembleApp 均 BUILD SUCCESSFUL（API 26 SDK 认这个字段，无新增告警）；
codelinter Theme.ets → No defects found in your code；
解包核对 modules.abc：systemMaterial 2 次、ImmersiveMaterial 1 次、NAV_MATERIAL 1 次、ULTRA_THIN 1 次、
navTitle 3 次、backgroundEffect 1 次，`@ohos:arkui.uiMaterial` 模块引用 1 次（导入解析到系统模块）；
pack.info 仍是 versionCode 150 / versionName 1.5、apiVersion compatible=26 target=26。
产物 HarmonyWatchAssistant-1.5-unsigned.hap 1528913 B（sha256 f6b55497fd07bae3…2982b7d9）、
HarmonyWatchAssistant-1.5-unsigned.app 1530297 B（sha256 001b353e8ff84cf0…1d5a3994）。

1.5 顶部四次修正（真机反馈：透明效果还是不对、最顶部不沉浸导致显示成一个长条、筛选栏要跟随滑动）：
先确认「长条」的根因——上一版窗口是 `setWindowLayoutFullScreen(false)`，状态栏那一条由系统画实色，
半透明背板 / 系统材质只能画在它下面，所以永远是一根短条而不是整屏通透。改动分四块：
1) `Theme.paint()` 改 `setWindowLayoutFullScreen(true)`（失败只打日志）+ `statusBarColor/navigationBarColor: '#00000000'`，
   状态栏图标颜色仍按深浅色给 `statusBarContentColor`；
2) 新增 `Theme.insets(win)`：`getWindowAvoidArea(TYPE_SYSTEM / TYPE_NAVIGATION_INDICATOR)` 返回的是 **px**，
   按 `display.getDefaultDisplaySync().densityPixels` 换算成 vp 写入 AppStorage `statusH` / `navIndH`，
   并只挂一次 `win.on('avoidAreaChange')` 跟随折叠屏展开与旋转；配套 `Theme.statusH()` / `navIndH()` / `BAR_H()`；
3) 标题栏改成**自定义标题**：`common/Theme.ets` 导出全局 `@Builder BarTitle(text, leading)`（铺满标题栏 + 垂直居中，
   子页 leading=0 由系统给返回键留位，首页 leading=20），9 页各自 `barTitle()` 返回
   `{ builder, height: Theme.BAR_H() }`；普通标题拿不到高度，这是唯一能把背板撑到屏幕最上沿的写法。
   根页同时删掉 `.titleMode(Mini)`（官方：自定义 height 生效后 titleMode 不生效）；
4) `Navigation` / `NavDestination` 全部加 `.ignoreLayoutSafeArea([SYSTEM],[TOP,BOTTOM])`——官方明确生效前提是
   「标题栏需隐藏或设为 STACK」，与 `barStyle: BarStyle.STACK` 配套；悬浮 tab 的 `barBottomMargin` 改 `14 + navIndH`；
   8 个子页 + 3 个 tab 里所有 `Theme.NAV_H` 换成 `Theme.BAR_H()`，每页补 `@StorageProp('statusH')` 触发重算。
另：StoreTab 的「可下载应用 / 悬赏应用」分段器与搜索框抽成 `@Builder filterBar()` 塞进 `List` 第一个 `ListItem`
（错误 + 重试同样变成 ListItem），外层不再 `padding.top`，改 `List.contentStartOffset(Theme.BAR_H())`，
首屏避让照旧、滚动时内容能从半透明标题栏底下穿过。
assembleHap / assembleApp 均 BUILD SUCCESSFUL；codelinter 12 个文件 → 0 error，仅 StoreTab 那条既有 warn
（hp-arkui-no-state-var-access-in-loop，行号因插入代码从 43 变 44）；
解包核对 modules.abc：ignoreLayoutSafeArea / contentStartOffset / BarTitle / BAR_H / statusH / navIndH /
avoidAreaChange / setWindowLayoutFullScreen / systemMaterial / ImmersiveMaterial 全部命中，
.app 内嵌 hap 的 modules.abc 与独立 hap 逐字节一致（sha256 16105c3720002fce…）。
真机未验证的点：自定义标题会不会与系统返回键重叠（官方称显示返回图标时 paddingStart 仍生效）、
状态栏区域内的事件被系统拦截是否影响标题栏点击。若还是不对，备选路线是整套换 `@kit.UIDesignKit` 的
`HdsNavigation` / `HdsNavDestination`（`TitleBarStyleOptions.systemMaterialEffect` + `ignoreLayoutSafeArea`
可让标题栏模糊直接铺到状态栏），代价是 9 个页面的 API 全换。
产物 HarmonyWatchAssistant-1.5-immersive-unsigned.hap 1560022 B（sha256 561a5b5fc7241925…8a589bb0）、
HarmonyWatchAssistant-1.5-immersive-unsigned.app 1561406 B（sha256 5ca22d664dafee09…d8ffce86）。

1.5 顶部五次修正（真机反馈：透明还是不对 / 顶部不沉浸是一根长条 / 模糊不是最强 / 文字太小 / 返回键不是沉浸光感 / 很大空）：
按上一轮留下的备选路线整体切到 `@kit.UIDesignKit` 的 `HdsNavigation` / `HdsNavDestination`——
官方《沉浸光感》最佳实践就是这条路线，且标题栏**整条背板**的材质能力只在 HDS 组件上开放，
原生 `NavigationTitleOptions.systemMaterial` 只管返回键背板 / menu 背板 / menu「更多」弹窗背板，
`ULTRA_THIN` 在浅色页上几乎看不出来（= 反馈里的「返回键不是沉浸光感」）；
原生 `NavigationAttribute` 也没有 `bindToScrollable`（只有 `NavDestinationAttribute` 有），
根页标题栏的滚动模糊根本联动不了（= 反馈里的「模糊不是最强」）。改动：
1) `common/Theme.ets`：删掉 `navTitle()` / `NAV_MATERIAL`（`uiMaterial.ImmersiveMaterial`）/ `navBack()`
   （`SymbolGlyphModifier`）/ 全局 `@Builder BarTitle`，新增 `hdsBar(mainTitle, menu?)` 与 `hdsTextMenu(items)`；
   `window/display/LengthMetrics` 仍从 `@kit.ArkUI`，另 import `hdsMaterial, BlurStrategy, ScrollEffectType,
   TitleSize, TextStyleMode` 等自 `@kit.UIDesignKit`；`paint()` / `insets()` / `statusH()` / `navIndH()` /
   `BAR_H()` 保留（窗口全屏与底部悬浮 tab 仍要用）。
2) `hdsBar()` 参数：`style.scrollEffectOpts` = `IMMERSIVE_GRADIENT_BLUR`（6.1.0(23)，官方「模糊区域更大、过渡更自然、
   沉浸感更强」）+ start/end 0vp/56vp；`scrollEffectStyle.backgroundStyle` = `blurRadius: 128`（该字段取值 0~128，
   仅 GRADIENT_BLUR / IMMERSIVE_GRADIENT_BLUR 生效，默认 12/16）+ `maskExtraHeight: 56`（后改 0，见「七次修正」），`originalStyle` 同给 blurRadius，
   **不给 backgroundColor**（配了会盖掉滚动模糊）；`blurStrategy: ENABLE` 强制不降级；
   `systemMaterialEffect` = IMMERSIVE + EXQUISITE，与底部 `HdsTabs` 同档；
   `content.title.mainTitleSize: TITLE_ML` 解决「文字太小」；
   `enableComponentSafeArea: false`（内容能钻到标题栏底下）；`avoidLayoutSafeArea` 初版留默认 false，
   真机反馈「文字错位」后改 true，见下一条。
3) `pages/Index.ets`：`Navigation` → `HdsNavigation(this.stack)`，`.title(this.barTitle(), Theme.navTitle())` →
   `.titleBar(Theme.hdsBar(随 tab 变的标题))`，补 `.titleMode(HdsNavigationTitleMode.MINI)`、`.hideBackButton(true)`、
   `.bindToScrollable([scStore, scDev, scMe])`；三个 Scroller 在 Index 里建好下传给 `StoreTab`（`List` 的 scroller） /
   `DeviceTab`、`MeTab`（`Scroll(this.sc)`）。
4) 8 个子页：根容器 `NavDestination` → `HdsNavDestination`，去掉 `.title() / .backButtonIcon()`，
   改 `.titleBar(Theme.hdsBar('…'))`；有滚动容器的 6 页（Log / Detail / AppManager / Pair / Devices / InstallCheck）
   各建 `private sc: Scroller` 挂到自己的 `List`/`Scroll` 上并 `.bindToScrollable([this.sc])`；
   `HuaweiIdPage`（无滚动容器）与 `DevEcoLoginPage`（Web）不绑；
   `AppManagerPage` 的 `.menus(NavigationMenuItem[])` 换成 `titleBar.content.menu`（`Theme.hdsTextMenu`）。
5) 「很大空」的根因是状态栏被算两遍：上一版自绘标题栏排在状态栏下面（实占 40+96），页面内容又自己加
   `padding.top = 20 + BAR_H`。现在标题栏高度由系统按 MINI 档给（56 + 状态栏），首屏留白统一只加一次 `Theme.BAR_H()`；
   `DetailPage` 另把 `padding({ top: Theme.BAR_H() })` 从外层 Column 挪进 `Scroll` 的内容 Column，滚动区真正铺到顶。
assembleHap / assembleApp 均 BUILD SUCCESSFUL，无新增告警（仅 getContext / userAgent 等既有弃用提示）；
codelinter Theme / Index / LogPage / DetailPage / AppManagerPage → No defects found，
其余 8 个文件仅 StoreTab 那条既有 warn（hp-arkui-no-state-var-access-in-loop，插码后行号 44→46）；
解包核对 modules.abc：hdsBar / HdsNavDestination / bindToScrollable / titleBar / IMMERSIVE_GRADIENT_BLUR 均命中，
navTitle / BarTitle 0 次命中（旧写法已清干净）；`.app` 内嵌 hap 的 modules.abc 与独立 hap 逐字节一致
（sha256 ba5d435c3414bf2a…）。
官方 FAQ 的既有约束，真机看效果时先记住：材质透光要「有内容穿过标题栏」才看得见，滚动到顶时标题栏后面是纯色背景，
看着像「没效果」属正常；沉浸光感开启后除弹窗类组件、Slider、Toggle 外，其他组件仅在 Navigation/NavDestination 标题栏、
或 `barPosition=End` 的横向 Tabs 底部 TabBar 中生效。
仍需真机验证：`navDestination(this.pageMap)` 里带构造参数的自定义组件在 HDS 下是否正常出页、
标题栏背板在 `avoidLayoutSafeArea:true` 下是否仍铺到屏幕最上沿（若状态栏那一格变成没模糊的空档，
说明 HDS 把整条栏一起下移了，那就回到「一根长条」，得改回 false + 手动给 `content.title` 加顶距）。
产物 HarmonyWatchAssistant-1.5-hdstitle-unsigned.hap 1552655 B（sha256 5df39109b623dee5…a68d1d0f）、
HarmonyWatchAssistant-1.5-hdstitle-unsigned.app 1554039 B（sha256 8234e7e3c764eb4f…775e34ab）。

1.5 顶部六次修正（真机反馈：模糊好了、按钮也行了，但**标题文字错位、跑到状态栏上面**）：
根因是 `hdsBar()` 沿用了 HDS 默认值 `avoidLayoutSafeArea: false`。官方参考文档写得很直白——
「是否需要标题栏主动避让安全区，默认 false：不需要标题栏主动避让安全区」，
即整条标题内容带（主标题 + 返回键 + menu）从 y=0 起画，于是标题压住状态栏的时间/电量。
华为论坛的结论也一致：「`avoidLayoutSafeArea: true` 只让 HdsNavigation 标题栏避让状态栏；
`ignoreLayoutSafeArea` 保持整个背景沉浸」——**背景延伸与内容避让是两件事**，上一轮把 false 当成
「让背板铺到顶」的开关是误读，背板铺到顶实际由组件的 `.ignoreLayoutSafeArea([SYSTEM],[TOP,BOTTOM])`
+ `.expandSafeArea()` 和 `Theme.paint()` 的 `setWindowLayoutFullScreen(true)` 负责。改动只有一处值：
1) `common/Theme.ets`：`hdsBar()` 的 `avoidLayoutSafeArea` false → `true`；
   `BAR_H()` 语义不变（仍 = `NAV_H` 56 + `statusH()`），因为 `enableComponentSafeArea` 保持 false，
   标题栏没被登记成组件级安全区，内容区依旧从 y=0 起算，首屏留白仍由各界面自己加一次 `BAR_H()`。
   顺带把 `paint()` / `BAR_H()` / `hdsBar()` 与 9 个页面里那些「avoidLayoutSafeArea 默认 false → 背板铺到最上沿」
   的注释改成实际负责的 API，避免下次又照着错的注释改回去。
2) 没有引入 `systemBarStyle()`：官方明确「不建议混合使用 `systemBarStyle` 和 `setWindowSystemBarProperties`」，
   本工程状态栏颜色走 `Theme.paint()` 里的 `setWindowSystemBarProperties`。
assembleHap / assembleApp 均 BUILD SUCCESSFUL，无新增告警；codelinter Theme / Index / DevicesPage →
No defects found；解包核对 modules.abc：`avoidLayoutSafeArea` 命中，`navTitle` / `BarTitle` 仍 0 命中，
`.app` 内嵌 hap 的 modules.abc 与独立 hap 逐字节一致（sha256 19f93d5e858f3210…462a84b82）。
产物 HarmonyWatchAssistant-1.5-hdstitle-unsigned.hap 1552658 B（sha256 6a051787eac2535d…b69855b9）、
HarmonyWatchAssistant-1.5-hdstitle-unsigned.app 1554042 B（sha256 892e8039711db999…ef51e3b99）。

1.5 顶部七次修正（真机反馈：模糊和按钮都对了，但**模糊范围太大，刚进页面正文就被糊住**）：
`avoidLayoutSafeArea: true` 之后标题不再压状态栏，剩下的观感问题出在模糊蒙层的高度。
官方 `HdsNavigationBackgroundStyle.maskExtraHeight` 的定义是「实际蒙层高度 = 标题栏高度 + maskExtraHeight，
默认 32」，而上一轮为了「模糊带往下多伸一点」显式写了 **56**，等于在标题栏（状态栏 + 56）底下又糊了 56vp，
页面第一行正文（如 DevicesPage 的「共 N 台设备…」）在还没滚动时就被蒙层盖住糊掉了。
改动：`Theme.hdsBar()` 里 `scrollEffectStyle.backgroundStyle.maskExtraHeight` 56 → **0**，
蒙层严格收在标题栏自身高度内；`blurRadius: 128` 与 `IMMERSIVE_GRADIENT_BLUR` 不动（模糊强度是用户认可的）；
`blurEffectiveStartOffset/EndOffset` 0vp/56vp 也不动——那两个是**滚动距离阈值**（内容滚过多远完成透明↔模糊的过渡，
官方给 IMMERSIVE_GRADIENT_BLUR 的默认就是 56vp），跟蒙层高度无关，不是本问题的开关。
assembleHap / assembleApp 均 BUILD SUCCESSFUL，无新增告警；codelinter Theme → No defects found；
解包核对 `.app` 内嵌 hap 的 modules.abc 与独立 hap 逐字节一致（sha256 05d5607e98cf3a85…13381cca）。
产物 HarmonyWatchAssistant-1.5-hdstitle-unsigned.hap 1552660 B（sha256 f4798fa79482107e…11f10517）、
HarmonyWatchAssistant-1.5-hdstitle-unsigned.app 1554044 B（sha256 b2799aef1fefc593…659f86d41）。

1.5 顶部八次修正（标题栏文字/图标按深浅色给）：
真机截图里浅色模式下主标题、返回箭头都是白的，靠模糊背板的对比度才勉强认得出——`Theme` 里从没给 HDS 标题栏
传过颜色，HDS 默认按深色底给白字。补 `Theme.hdsBar()` 的 `contentStyle`（`HdsTitleBarContentStyle`）：
`titleStyle.mainTitleColor / subTitleColor` = `Theme.tx()`（浅色 `K.TX` #000000 / 深色 `K.D_TX` #FFFFFF），
`backIconStyle / menuStyle / subIconStyle` 共用一份 `HdsNavigationIconItemStyle{ iconColor, textColor }` 同值；
**同时挂给 `style.originalStyle` 和 `style.scrollEffectStyle`**——前者是未滚动态、后者是滚动生效态，
只挂一边会出现「一进页面白字、滚一下才变黑」的跳色。深浅色切换靠各页面都有的 `@StorageLink('dark')`
触发 `build()` 重跑，`hdsBar()` 在 build 里调用，颜色自然重算，不需要额外监听。
新增 import `HdsTitleBarContentStyle, HdsNavigationTitleStyle, HdsNavigationIconItemStyle`（均在 `@kit.UIDesignKit` 导出）。
没动 `systemBarStyle()`：状态栏文字颜色仍由 `Theme.paint()` 的 `setWindowSystemBarProperties` 按深浅色给。
assembleHap / assembleApp 均 BUILD SUCCESSFUL，无新增告警（Theme.ets 那条「Function may throw exceptions」
是原有的 `setWindowBackgroundColor`，只因加 import 行号从 58 → 61）；codelinter Theme → No defects found；
解包核对 modules.abc：`contentStyle / titleStyle / mainTitleColor / backIconStyle / menuStyle` 全部命中，
`.app` 内嵌 hap 的 modules.abc 与独立 hap 逐字节一致（sha256 354edd7c06d3bab9…7c5035e0）。
产物 HarmonyWatchAssistant-1.5-hdstitle-unsigned.hap 1553622 B（sha256 41321be6bc5caa28…63d06b4e7）、
HarmonyWatchAssistant-1.5-hdstitle-unsigned.app 1555006 B（sha256 ee4c81d7aef53ef4…03586847）。

1.5 已发布：tag `v1.5.0`（annotated，指 `4c9a48b`）+ GitHub Release「鸿蒙手表助手 1.5（未签名包）」，
资产为上文的 hap 与 `.app.zip`（GitHub 不允许直接传 `.app`，沿用 1.4 的打包方式）。

1.5 配对扫描修正（真机反馈：**手表已经被配对，就搜不到手表了**）：
`startScan()` 原来只挂 `connection.on('bluetoothDeviceFind')` + BLE 扫描，这两条路都只能拿到**正在广播可发现**
的设备；手表一旦跟手机配对成功就退出可发现模式，于是「第一次能搜到、配对完再也搜不到」，
用户只能去系统设置里取消配对才能重新扫到。改动：
1) `service/WatchLink.ets`：`startScan` 回调签名加可选第 4 参 `paired?: boolean`；
   解绑旧监听之后、起发现之前先调新方法 `emitPaired(cb)` —— 遍历 `connection.getPairedDevices()`，
   名字用现成的 `WatchLink.safeName()`（取不到给空串，由页面按「HUAWEI Watch」兜底），
   逐个以 `paired=true` 喂回回调，并记一条 `scan seed paired=N` 日志；
   放在最前面是因为经典发现起不来（权限/射频占用）时，已配对列表仍然能出结果。
2) `pages/PairPage.ets`：`onFound` 加 `paired` 形参，paired 的行**跳过**「名字为空丢弃」和
   「名字不像华为手表就丢弃」两道过滤（否则已配对设备会被 `looks()` 拦掉），并按 `ScanRow.bond=12`
   直接显示成「已配对」；后续 `bluetoothDeviceFind` / BLE 再报同一地址时只更新名字与 rssi，不会把 12 冲掉。
连接链路本身不用改：`ensurePaired()` 一开始就查 `getPairState`，已配对直接跳过 `pairDevice`。
assembleHap / assembleApp 均 BUILD SUCCESSFUL，无新增告警（WatchLink / PairPage 的告警集合与上一版逐条一致，
只是行号整体后移）；codelinter WatchLink / PairPage → No defects found；
解包核对 `.app` 内嵌 hap 的 modules.abc 与独立 hap 逐字节一致（sha256 3cc543e0937112aa…b45abe18），
新字符串 `scan seed paired` 命中。
产物 HarmonyWatchAssistant-1.5-pairedscan-unsigned.hap 1555861 B（sha256 dca61aea3abc725e…e92104e9）、
HarmonyWatchAssistant-1.5-pairedscan-unsigned.app 1557245 B（sha256 5009e7304600b753…bd4bbe3f）。

1.5 扫描列表过滤（真机反馈：**设备列表里列了一堆不是华为手表的设备**）：
上一条修复留下的副作用——`emitPaired` 把 `getPairedDevices()` 整个列表喂进回调，而 `PairPage.onFound`
当时对 `paired=true` 的行**跳过了名字过滤**，于是手机上配过的耳机、车机、笔记本、键盘全进了配对页；
更糟的是这些行还会被 `Store.putKnown()` 写进持久化，之后 `Store.isKnown()` 为真又永久免过滤，
列表只会越来越脏。改动：
1) `service/WatchLink.ets`：新增 `static watchLike(addr, name)` —— 名字命中 HUAWEI / HONOR / WATCH / BAND /
   GT / FIT **或** `connection.getRemoteDeviceClass(canon(addr))` 的 `majorClass == MAJOR_WEARABLE`
   （`WEARABLE_WRIST_WATCH` 也算），两个条件取或：只看名字会漏掉名不副实的真表，只看 CoD 又拿不到未缓存类别的
   设备；`@kit.ConnectivityKit` 追加 import `constant`。
2) `service/Store.ets`：新增 `static usedDevice(mac)` —— 只认 `huawei_account_` / `auth_key_` 两类记录，
   区别于 `isKnown()`（后者含「扫描时顺手记下的名字」）。
3) `pages/PairPage.ets`：`onFound` 的免过滤条件从 `isKnown` 换成 `usedDevice`，并删掉本地 `looks()`，
   统一走 `WatchLink.watchLike`；`paired` 只保留「标成已配对 bond=12」的作用，不再当免过滤通行证；
   `restore()` 同样只列 `usedDevice || watchLike` 的历史条目，之前存进去的耳机 / 车机不再出现在列表里
   （记录本身不删，避免动用户数据）；新增 `same(a, b)` 按去冒号大写比较地址 —— 存储里是 12 位无冒号、
   扫描回的是冒号形式，原来 `r.addr === addr` 认不出同一台表，会重复列两行。
assembleHap / assembleApp 均 BUILD SUCCESSFUL；codelinter WatchLink / Store / PairPage → No defects found；
新增的两条 `Function may throw exceptions` 是 `Store.usedDevice` 里的 `hasSync`，与既有 `isKnown` 同一类提示；
解包核对 `.app` 内嵌 hap 的 modules.abc 与独立 hap 逐字节一致（sha256 81b0ef21e78a31ba…5b4ad210），
`getRemoteDeviceClass` 命中。
产物 HarmonyWatchAssistant-1.5-scanfilter-unsigned.hap 1558553 B（sha256 fcc94f163e7bd440…7ea34516）、
HarmonyWatchAssistant-1.5-scanfilter-unsigned.app 1559937 B（sha256 603ffbc0b029b8cf…8a32f41fc）。

1.5.1 发版：`AppScope/app.json5` 升到 `versionName 1.5.1` / `versionCode 151`（hap 内 module.json 已核对），
内容即上面两条修复（已配对设备能扫到 + 列表只留手表）。`modules.abc` 与 scanfilter 版逐字节一致
（sha256 81b0ef21e78a31ba…5b4ad210），只有版本配置变了。
assembleHap / assembleApp 均 BUILD SUCCESSFUL。
产物 HarmonyWatchAssistant-1.5.1-unsigned.hap 1558557 B（sha256 53ce8dd1ce74ebfe…86e1f28a）、
HarmonyWatchAssistant-1.5.1-unsigned.app 1559943 B（sha256 9dc415b50ef58da0…d6646ba822ef）。
tag `v1.5.1`（annotated，对象 `c6f4bf26`，指 `81f6fd2`）+ Release「鸿蒙手表助手 1.5.1（未签名包）」
https://github.com/fanyantao4110/HarmonyWatchAssistant/releases/tag/v1.5.1 ，已标 Latest；
资产 hap 与 `.app.zip`（外层 zip 自身 sha256 4f16850e8b0cee28…38225f312，GitHub digest 与本地一致），`v1.5.0` 保持原样不动。

替换法对齐腕镜 1.2.3（用户反馈：移植基线是上游 1.1.0，上游已到 1.2.3）：
上游仓库 `Escosis/WristMirror`（Android，包名 `io.github.escosis.hwtfaceswap`），本地克隆
`/data/upstream/wristmirror`，比对区间 `v1.1.0..HEAD`（HEAD=`ca4f438`，1.2.3 线，最新 tag 只到 `v1.2.3-preview`）。
落在替换法上的四条改动，全部跟进本工程：

1) `service/WatchfaceReplace.ets`：新增 `resourceKey`（安卓 `Wire.resourceIdKey`，纯数字去前导零，
   只用于冲突判定不改写发送值）、`idOf`（优先用解析时原样存下的 tag3）、`validResource`
   （安卓 `Core.resource`：ID 1~11 位数字、版本 1~4 段十进制且 ≤10 字符）、`extendedId`
   （安卓 `Wire.extendedListId` 同条件）、`diagnosticId`（日志不打长编号原文）、`limitedCode`；
   `isReplaceable` 补 `extId || emptyVer || ambiguous` 三条否决并末尾过 `validResource`；
   `describe` 按上游文案给出「长编号表盘只能启用」「手表未提供原版本，暂不能替换」「资源 ID 重复」三类原因；
   `nextVersion` 加一后超 10 字符返回空（安卓 `VERSION_INCREMENT_OVERFLOW`）；
   `FaceReplaceState.onList` 改成按归一化 key 计数、`count!=1` 不算 listed（安卓 `ReplacementState.list`）；
   `errorText` 里 `100004/140004` 换成「表盘/文件数量已达上限」口径（安卓 `OperationFailureText`）。
2) `common/Models.ets`：`WatchItem` 加 `resId` / `extId` / `emptyVer` / `ambiguous` 四个字段。
3) `service/WatchLink.ets`：`handleFaceList` 预扫一遍 tag3 统计归一化 ID 出现次数（重复只锁对应行，
   不再整表只读），逐行按 `extendedListId` / 空版本条件打标，`face item` 日志补 `ext/emptyVer/ambiguous`；
   `requestFaceNames` 跳过长编号行；`checkPreList` 改用 `resourceKey`+`idOf` 比较，并新增
   「加一得到的新版本已在表上」即停的 `VersionPolicy.next` 检查；`startFaceReplace` 取 ID 改走 `idOf`。
4) `service/HapInspector.ets` + `service/Installer.ets` + `pages/AppManagerPage.ets`：
   `FacePack.kind` 按安卓 `PayloadKinds` 分 `bin` / `container`（内层取不到 watchface.bin 且是 ZIP 容器即 XML 格式），
   `installFaceReplace` 在非 bin 时直接拒（`replacementAllowed` 只放行 bin），入口文案与「无可替换槽」提示同步。

上游另有一批与替换法无关的 1.2.x 变更，当时**未**跟进：旧式 Lite 认证明文服务表/产品信息回包、
BLE 分阶段诊断与有限次自动重连、疑难解答独立页、HistoryOperationSheet 操作历史、
按设备记忆分辨率与 HWT 目录、Introduction 全局门禁、STRIPPED 派生载荷（无 ZIP 写入能力，做不出来）。
其中「直装资源 ID 固定在首位 2 的九位区间避让已占用 ID」与「WATCH 全能模式 XML 容器直装」
**已在下一轮补齐**，见下面 1.5.1-faces 的记录。
逻辑改动用 tsc 编译后跑了 38 条断言（resourceKey / validResource / extendedId / nextVersion /
isReplaceable / describe / onList 去重）全部通过。
本轮当时**未能构建**：沙箱重置把 `/data/sdk`（DevEco command-line-tools，含 HMS / UIDesignKit 声明）整个清掉了，
`/uploads` 里只剩工程源码包，公开地址取不到（`developer.huawei.com/consumer/cn/download/command-line-tools-for-hmos.zip` 回 403），
所以 assembleHap / assembleApp / codelinter 与产物 sha256 在下一轮补做（见末尾）。
```

```
表盘管理整页复刻腕镜「表盘」tab + 补齐 1.2.x 直装（用户要求：「表盘管理改成跟腕镜底部表盘 tab 一样的
按钮位置什么的」「把腕镜关于表盘的所有功能都搬到我们这个工具里，就是表盘管理」）：

1) `service/PayloadKinds.ets`（新增）：上游 `protocol/PayloadKinds.kt` 的可用子集——`bin` / `container`
   两个常量 + `displayFormat` / `label` / `detail` / `formatNote` 四套固定文案。
   没有 STRIPPED（`container_no_bin`）：本工程用 `zlib.decompressFile` 整体解包、无 ZIP 写入能力；
   默认载荷选 BIN 而非上游 `preferred`（容器优先），因为主力机型是 GT / FIT 与 WATCH 省电模式。
2) `pages/AppManagerPage.ets`：`type===2` 分支整页重写为上游 `ui/FacesScreen.kt` 的结构与按钮位置
   （HWT 文件卡 → 选择 HWT / 刷新列表 → 清除导入缓存 → 安装方式：直接安装 / 替换安装 → 操作状态卡 →
   段落标题 → 表盘卡片 → 空态卡），逐卡三枚等宽胶囊 替换 / 启用 / 删除（禁用 `opacity 0.38` 仍可点开原因），
   闸门与确认文案取自 `FaceCardPolicy` / `WatchViewModel` 的 prompt；「替换安装」只做滚动引导；
   删除前先重新读列表核验该行（对应 `prepareDeletion`，上限 6 秒）；标题栏菜单「说明」搬 `TroubleshootingContent`
   的表盘条目；应用页（`type===1`）行为不变。
3) `service/WatchfaceReplace.ets`：新增 `canActivate` / `canDelete` / `observedEmptyVersion` /
   `ordinaryWritableType` / `reason(item, action)`（对齐 `FacePolicy` + `FaceCardPolicy.overwriteReason`），
   以及 `DirectInstallTargetPolicy` 的 `toSafeId` / `sameNumericId` / `allocateDirectId` / `directFileName`
   （首位 2 的九位 ID、取样区间 1..299999999、32 次避让已占用 ID、版本固定 `1.0.0`）、`DIRECT_VERSION` / `MAX_MEMBER`。
4) `service/HapInspector.ets`：`FacePack` 扩 `fileName/sourceBytes/payloadBytes/screen/previewPath/kinds/
   binPath/containerPath/dir`；`inspectInner` 探内层容器是否 ZIP、是否带 `watchface/` 资源树；
   `extractPreview`（候选名 + 图片头 + 2 MB 上限）；`chooseKind` 切换直装载荷；`dropFaceCache` 递归删解包目录；
   `extractFace(ctx, path, fileName)` 取不到可用载荷时**返回带 dir 的空 kinds pack**，让调用方能清缓存。
5) `service/Installer.ets`：新增 `installFace`（直装：分配 ID → 40 传输 → 结论取 `onInstallDone`），
   `installFaceReplace` 改收已解包的 `FacePack` 并固定用 `binPath`，非 BIN 载荷在入口就拒。
6) `service/WatchLink.ets`：`sendFaceOp(name, version, op)` 直接下发列表观察到的 tag1/tag2 原值
   （忙重试用 `faceOpId`/`faceOpVer` 原样复用），文件名形式的调用改走 `sendFaceOpFile`；
   修掉长编号（含下划线）启用/删除时 ID 被首个下划线截断的问题。
7) `common/Dir.ets`：新增 `remove(path)` 递归删目录——本 SDK 的 `fileIo` 没有 `rmSync`，
   `rmdirSync` 只能删空目录，「清除导入缓存」否则删不掉解包出来的载荷文件。

验证：`node /tmp/t/t.js` 38 条 + 新增 `node /tmp/t/t2.js` 75 条断言全部通过
（`canActivate` / `canDelete` / `observedEmptyVersion` / `reason` 三动作文案 / `toSafeId` 区间折叠 /
`allocateDirectId` 避让与确定性取样 / `limitedCode` 与 `errorText` 口径）。
工具链恢复：重新下载 `commandline-tools-linux-x64-26.0.1.450.zip`（2950052161 B）解压到 `/data/sdk/command-line-tools`，
`DEVECO_SDK_HOME=/data/sdk/command-line-tools/sdk`（HarmonyOS 26.0.1 Release，含 HMS ets 声明）。
assembleHap / assembleApp 均 BUILD SUCCESSFUL（26.0.1.450 / hvigor 6.26.22）；
codelinter 对改动的 8 个文件跑完，报告 `/data/lint.txt` 零缺陷。
解包核对：`entry-default-unsigned.hap` 内 `ets/modules.abc` 1089664 B
（sha256 595b28693d482ff6…0d6bef5823dcc），`PayloadKinds` / `sendFaceOpFile` / `allocateDirectId` /
`observedEmptyVersion` / `direct_install` / `<extended-id:` 符号均已在产物里。
产物 HarmonyWatchAssistant-1.5.1-faces-unsigned.hap 1720452 B（sha256 61a57c5dad2ec17f…04cf0e）、
HarmonyWatchAssistant-1.5.1-faces-unsigned.app 1721838 B（sha256 17b90cd37151c5e0…a52b20）。
`versionName` 仍是 1.5.1（未擅自改版本号，也未提交/发版）。
真机待验：XML 容器直装、长编号启用、`validResource` 要求版本至少含一个点（GT 6 若回无点单段版本会让替换目标全灰）。
```

```
1.6（用户要求三件事：「按钮挤出去了」「如果设备上安装了官方的运动健康，就无法连接手表」「弄完版本号改为 1.6」）：

1) `pages/AppManagerPage.ets`：`pill` 增加 `span` 权重参数，同行按钮用 `layoutWeight` 平分
   （ArkUI 在 Row/Column 内 `layoutWeight` 优先于 `width`；此前每枚按钮都 `width('100%')`，
   同行第二枚被顶出卡片右边界——截图里「刷新列表」「替换安装」只剩一条边），文本加 `maxLines(1)` + 省略号；
   `capsule` 补 `layoutWeight(1)`，表盘卡三枚胶囊按上游 `weight(1f)` 等分一行，标签同样省略。
   「选择 HWT / 刷新列表」「直接安装 / 替换安装」传 span=1，「清除导入缓存」保持整行（span=0）。
2) `service/HiAuth.ets`：新增 `HiChain.errKey()`，在 payload 与最外层两处扫
   `groupErrorMsg / errorMsg / errorInfo / error / errorCode / failReason`，命中即 `HiStep.step=-1` 并带上原值，
   不再落到「未识别的字段[…]」那条死路上。
3) `service/WatchLink.ets`：`handleHiChain` 的拒绝分支改为——op=2 被这类错误拒绝时清 `Store.secret(addr)`
   与内存里的 `secretKey/pinCode`，`requestPin()` 自动回到完整配对；op=1 仍被拒绝才提示
   「可能是官方运动健康独占手表的设备组，先在运动健康里断开这台手表」，并明确劝阻解除配对（会清数据）。
   依据日志 `wl-log-20261227-120242.txt`：两次连接（12:02:22 / 12:02:27）SPP 与 1/51 协商都正常
   （`sppConnect ok try=1 secure=true`），手表对本工具 op=2 第一步直接回 `1(23) "{"groupErrorMsg":32896}"`，
   随后的 `tx decrypt fail 15/3`、`37/1` 只是没有会话密钥的连带现象。
   `32896 = 0x8080` 没有可查证的公开定义（检索两轮无果），**不臆造语义**，只按「设备组拒绝」处理。
4) `AppScope/app.json5`：`versionCode` 151 → 160，`versionName` 1.5.1 → 1.6。
5) 第二轮反馈（「安装那些按钮都是灰的。但是点击没问题。然后刷新表盘列表刷新成功了，但按钮还是显示正在刷新」）：
   根因不是忙标志卡住，而是 **ArkUI `@Builder` 的按值传参不会随状态变量刷新**——官方文档与实测都只认
   「单个参数 + 调用处直接写对象字面量」这一种按引用传递形式，两个及以上参数或传基础类型一律在调用时被固化
   （见 [@Builder 装饰器文档](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/arkts-builder)）。
   于是 `pill` / `capsule` / `valueRow` / `sectionHeading` 全被冻在**首次构建时**的文案与禁用态：
   进页面时 `listBusy=true` → 「刷新列表」永远写「正在刷新」；首次构建时 `srcPack` 还没选 →
   「清除导入缓存」「直接安装」「替换安装」永远灰着；而点击有效是因为 `onTap` 里的
   `directInstall()` / `cardAction()` 在点击当下重新算了一遍闸门。
   表盘卡里的三枚胶囊显示正常，正是因为 `faceCard` 挂在带 `tick` 的 `ForEach` key 上被整体重建过。
   改法：新增 `PillSpec` / `CapSpec` / `RowSpec` / `HeadSpec` 四个参数类（照官方示例用 class + 字段默认值），
   四个 `@Builder` 改成单参数，17 处调用点全部改成对象字面量传参（`valueRow` 8、`pill` 5、`capsule` 3、`sectionHeading` 1）。
   同类隐患仍存在于 `MeTab.infoRow`、`DeviceTab.actionRow`、`DetailPage.stat/verRow`、`LogPage.action`
   （都是多参数按值传递），本轮未动。

验证：assembleHap / assembleApp 均 BUILD SUCCESSFUL（26.0.1.450 / hvigor 6.26.22）；
codelinter 对改动的 9 个文件跑完，`/data/lint.txt` 零缺陷。
解包核对：`entry-default-unsigned.hap` 内 `ets/modules.abc` 1104360 B
（sha256 9175415faf759a33…77d39a22086e0e6c），新增的 `groupErrorMsg` / `在最外层，无 payload` /
`group error on op=2` / `设备组可能被它独占` 与 `PillSpec` / `CapSpec` / `RowSpec` / `HeadSpec`、
以及上一轮的 `PayloadKinds` / `sendFaceOpFile` / `allocateDirectId` /
`observedEmptyVersion` / `direct_install` / `extended-id` 符号全部在位；
`.app` 里 `entry-default.hap` 解出的 `modules.abc` 与直发 HAP 同哈希。
产物 HarmonyWatchAssistant-1.6-unsigned.hap 1738318 B（sha256 b5124698656b4883…c87511b4f2db8a518）、
HarmonyWatchAssistant-1.6-unsigned.app 1739702 B（sha256 56bdaad3c25b7fb9…ddc54c50c44164ad）。
发版：`main` = `f6d8c5f`（两个提交：`6739b35` feat + `f6d8c5f` chore 版本号），
tag `v1.6`（annotated，对象 `a81b4997`，指 `f6d8c5f`）+
Release「鸿蒙手表助手 1.6（未签名包）」id `499390766`，已标 Latest，
https://github.com/fanyantao4110/HarmonyWatchAssistant/releases/tag/v1.6 ；
`.app` 因 GitHub Release 不收 `.app` 扩展名，沿用 1.5.1 的做法打包成
`HarmonyWatchAssistant-1.6-unsigned.app.zip`（511560 B，sha256 20be5804c5f7a4b8…afe8552ced15cb），
`.hap` 直接上传；两个资产在 GitHub 侧回读的 sha256 与本地一致。
真机待验：装了官方运动健康后 op=2 被拒 → 能否靠 1/44 重新拿到 PIN 走完 op=1 握手；
表盘页同行按钮与三枚胶囊在窄屏上不再溢出；选完 HWT、刷完列表后按钮的灰/蓝是否跟着变。
```
