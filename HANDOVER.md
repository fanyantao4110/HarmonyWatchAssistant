# 鸿蒙手表助手 · 交接文档

| 项目    | 内容                                                                |
| ----- | ----------------------------------------------------------------- |
| 交接对象  | bendiai                                                           |
| 交接日期  | 2026-12-13                                                        |
| 代码版本  | r13-4                                                             |
| 编译状态  | `BUILD SUCCESSFUL`，可编译、可安装                                        |
| 真机状态  | **未打通**：系统已配对后连接报 2900099；鉴权已推进到 HiChain 第 3 步                    |
| 一句话结论 | Android 版的 UI 与业务功能已全部移植完成，剩下的是**蓝牙链路层的真机兼容问题**，不是功能缺失，也不需要重写业务逻辑 |

> 文档里的行号基于 r13-4 快照。改动文件后行号会漂移，请以函数名为准。  
> 所有结论都标注了「已验证 / 未验证」，请勿把未验证的推断当成事实继续叠加。

---

## 0. 先看这三件事

1. **代码在哪、怎么编、怎么装**：§2、§3。特别注意：仓库产物是 **unsigned HAP**，真机安装前必须配签名。
2. **现在卡在哪、前任已经试过什么**：§7。这里包含真机诊断原始数据，能省掉几小时重复排查。
3. **下一步按什么顺序做**：§7.5 的实验矩阵 + §9 的 TODO。**不要直接改协议层**，先按实验矩阵确认 2900099 的归属。

---

## 1. 项目背景与硬性约束

把 Android 项目 [harmony-watch-assistant](https://github.com/fanyantao4110/harmony-watch-assistant)（鸿蒙手表助手，用于给华为手表安装三方应用、替换表盘、签名 HAP）完整移植到 HarmonyOS。

用户提出的硬性约束，**接手后不得违反**：

| 约束                               | 现状                                                                |
| -------------------------------- | ----------------------------------------------------------------- |
| 功能与 UI 与 Android 版一致，**不得有空壳功能** | 已按页面/模块逐一实现，见 §5                                                  |
| 底部 tab 必须用官方 HDS 沉浸光感接口，禁止自绘     | `Index.ets` 用 `HdsTabs` + `barFloatingStyle.systemMaterialEffect` |
| **禁止使用 `router`**                | 全工程只用 `Navigation` + `NavPathStack`                               |
| 目标 API 26（HarmonyOS 6）           | `compatibleSdkVersion: "26.0.0"`，`deviceTypes: phone/tablet`      |
| 完成后交付源码 zip                      | 已交付，见 §2                                                          |

用户是普通使用者而非开发者，反馈以现象为主（"连不上""提示鉴权失败""诊断页没有"）。**给用户的回复要避免术语堆砌，直接给操作步骤和判断依据。**

---

## 2. 代码与产物位置

| 路径                                              | 说明                                                               |
| ----------------------------------------------- | ---------------------------------------------------------------- |
| `/workspace/HarmonyWatchAssistant/`             | HarmonyOS 工程根（hvigor 标准结构）                                       |
| `/workspace/HarmonyWatchAssistant-src.zip`      | 源码包，已排除 `build/`、`.hvigor/`、`oh_modules/`                        |
| `/workspace/HarmonyWatchAssistant-unsigned.hap` | 未签名产物，约 1.2 MB                                                   |
| `/workspace/harmony-watch-assistant/`           | **Android 原版源码**（git，HEAD `a7665e1`），约 18,195 行 Java，协议实现的唯一权威参照 |
| `/workspace/HANDOVER.md`                        | 本文档（同时复制进工程根目录）                                                  |

Android 版关键文件（对照时优先看这几个）：

```
src/com/watch/assistant/bridge/
  NativeHuaweiWatchBackend.java   连接/鉴权/配对收尾/列表/安装（约 4000 行，最重要）
  HuaweiProtocol.java             0x5A 帧、CRC16、TLV、分帧
  HuaweiAuthProtocol.java         HiChain 四步 JSON 握手
  HuaweiCryptoSupport.java        摘要、PIN 解密、HKDF、AES
  HuaweiRfcommWriter.java         SPP 串行写线程（鸿蒙侧曾因缺它而出错）
  WatchfaceReplace.java           表盘替换状态机
  HuaweiInstallPackageInspector.java  .hwt/.app/app.bin 解析
```

---

## 3. 构建、安装、调试

### 3.1 构建

```bash
export DEVECO_SDK_HOME=/root/hos/tools/command-line-tools/sdk
cd /workspace/HarmonyWatchAssistant

# 全量重编（改过 Aes.ets / HiAuth.ets 后建议先 clean，避免增量缓存）
/root/hos/tools/command-line-tools/bin/hvigorw clean --no-daemon
/root/hos/tools/command-line-tools/bin/hvigorw assembleHap \
  --mode module -p product=default --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-unsigned.hap`

只检查编译错误时可用：

```bash
... assembleHap ... 2>&1 | grep -E "ERROR|Error Message|BUILD"
```

工具链缺失时下载 `commandline-tools-linux-x64-26.0.1.450.zip`，解压为 `commandline-tools/{bin,sdk,tool,node}`。

### 3.2 签名（装不上的第一嫌疑）

`build-profile.json5` 里 `signingConfigs: []`，仓库产物是 **unsigned**，直接 `hdc install` 会失败。两条路：

1. **DevEco Studio 自动签名**（推荐给人工接手）：`File > Project Structure > Signing Configs`，勾选 `Automatically generate signature`，登录华为账号后重新 `Build > Build Hap(s)`。
2. **沿用已有证书**：把 `signingConfigs` 配好 `certpath / profile / keystore / keyAlias`，再命令行构建。

> 历史背景：用户此前能持续安装新包，说明他本机已有签名流程。**改完代码交付时必须同步给出"重新签名后的 HAP"，只给 unsigned 包用户装不上。**

### 3.3 安装与常用命令

```bash
hdc list targets
hdc install -r /workspace/HarmonyWatchAssistant-unsigned.hap   # 需已签名
hdc shell aa start -a EntryAbility -b com.wlaz.harmonywatch
hdc shell bm dump -n com.wlaz.harmonywatch | grep -E "versionName|versionCode"
hdc shell bm uninstall com.wlaz.harmonywatch
hdc shell bm clean -n com.wlaz.harmonywatch -d    # 只清数据不卸载，验证是否 App 持久化状态问题
```

包名 `com.wlaz.harmonywatch`，versionCode 100 / versionName 1.0。

---

## 4. 代码地图

| 文件                             |        行数 | 职责                                                       | 对应 Android                                      |
| ------------------------------ | --------: | -------------------------------------------------------- | ----------------------------------------------- |
| `service/WatchLink.ets`        |      2927 | **核心**：扫描、SPP/GATT 连接、鉴权编排、配对收尾、列表、安装、表盘替换               | `NativeHuaweiWatchBackend`                      |
| `service/Protocol.ets`         |       332 | 0x5A 帧、CRC16(0x1021)、TLV、varint、分帧/重组                    | `HuaweiProtocol`                                |
| `service/HiAuth.ets`           |       430 | 摘要密钥、HiChain 四步 JSON 握手、HKDF                             | `HuaweiAuthProtocol` + 部分 `HuaweiCryptoSupport` |
| `service/Crypto.ets`           |       215 | 系统加密封装（AES/HMAC/SHA/HKDF/PBKDF2），失败自动降级纯 ArkTS           | `HuaweiCryptoSupport`                           |
| `service/Aes.ets`              |       381 | **纯 ArkTS** AES-128/192/256 CBC + GCM（CTR/GHASH），S 盒现场生成 | 无（鸿蒙侧兜底）                                        |
| `service/Store.ets`            |       311 | preferences：secret/pin/hiId/账号/设备列表/AGC 凭据               | `HuaweiAuthStore` / `WatchDeviceStore`          |
| `service/HapSigner.ets`        |       427 | HAP 容器、proBlock、CMS(SHA256/ECDSA)、signHead、手写 ZIP        | `HapSigner`                                     |
| `service/Agc.ets`              |       465 | token、应用/证书/设备/Profile 双通道、URL 重签                        | `AgcApi`                                        |
| `service/HapInspector.ets`     |       324 | `.hwt` / `.app` / `app.bin` 识别与载荷提取                      | `HuaweiInstallPackageInspector`                 |
| `service/WatchfaceReplace.ets` |       325 | 表盘替换状态机                                                  | `WatchfaceReplace`                              |
| `service/Der.ets` / `P7b.ets`  | 154 / 129 | DER 编解码、PKCS#7 证书链                                       | `Der` / `P7b`                                   |
| `service/Installer.ets`        |       192 | 签名+安装编排                                                  | `Installer`                                     |
| `service/Net.ets` / `Repo.ets` |  98 / 123 | HTTP、应用库数据源                                              | `Api`                                           |
| `pages/Index.ets`              |        99 | HdsTabs 三 tab + Navigation `pageMap`                     | `MainActivity`                                  |
| `pages/tabs/*.ets`             |         - | 应用库 / 设备 / 我的                                            | 三个 Fragment                                     |
| `pages/DiagPage.ets`           |        63 | 诊断信息（纯文本，见 §8.2）                                         | 无（鸿蒙新增）                                         |
| `pages/PairPage.ets`           |       232 | 扫描列表、长按改华为账号                                             | `PairActivity`                                  |
| `pages/AppManagerPage.ets`     |       279 | 已安装应用/表盘、安装、卸载、设当前表盘                                     | `AppManagerActivity`                            |
| `common/Util.ets`              |         - | `hex/unhex/int4/int8/utf8/hmac 辅助`                       | -                                               |

---

## 5. 已完成的模块（功能级）

| 模块                          | 状态         | 备注                              |
| --------------------------- | ---------- | ------------------------------- |
| 三 tab + HDS 沉浸光感底栏          | 完成         | 官方 `HdsTabs`，无自绘                |
| 应用库（列表/搜索/详情/下载/悬赏 mailto）  | 完成         | 头像、截图横滑、版本表、适配 chips            |
| 应用管理（安装/签名安装/卸载/表盘传输）       | 完成         | 走 `40/x` 文件传输                   |
| 表盘替换法                       | 完成         | 前置列表复核 → `0x27/0x03` → 后置确认     |
| 签名工具链（HAP 容器 + CMS + ZIP）   | 完成         | 含证书链真实排序                        |
| AGC（双通道 Profile、设备、证书、重签）   | 完成         | DevEco token + API Client       |
| 华为 ID 回填（WebView Cookie）    | 完成         | 正则 `agcTeamId-(\d+)`            |
| 设备管理（同步 AGC、复制 UDID、删除）     | 完成         | -                               |
| 主题（跟随/白天/夜晚）                | 完成         | `AppStorage.dark`               |
| 扫描 / 配对 / 连接 / 鉴权 / 收尾 / 列表 | **部分**     | 能连上并解出 PIN，HiChain 卡 step3；见 §7 |
| GATT 低功耗通道                  | 代码完成，未真机验证 | FE86/FE01/FE02                  |

---

## 6. 协议实现要点（改协议前必读）

### 6.1 传输

- **SPP**：UUID `82FF3820-8411-400C-B85A-55BDB32CF060`，`socket.SppType.SPP_RFCOMM`，`sppConnect(addr, {uuid, secure, type})`。
- **GATT 回退**：服务 `FE86`，写 `FE01`，通知 `FE02`；MTU 协商 247，写块 `max(20, mtu-3)`。
- 连接前必须 `stopBluetoothDiscovery()`，否则射频被占用会 2900099。

### 6.2 帧格式（`Protocol.frames`，Protocol.ets:226）

```
0x5A | len(2B 大端) | flag | seq | [sid,cid 仅首帧] | payload | crc16(2B 大端)
len = 2 + (首帧?2:0) + n
flag: 1=首帧, 2=中间帧, 3=末帧
单帧上限 = link params 的 sliceSize（默认 244）
```

收包必须按 `flag/seq` 重组（`WatchLink.reassemble`，WatchLink.ets:1158）：1 开始累积、2 继续、3 拼完再解析。**HiChain 的 JSON 超过 600 字节，必然分 3 帧，漏了重组会 `JSON.parse` 失败。**

### 6.3 TLV

`tag` 用 varint，`len` 用 varint，然后 value。`Tlv.put/putByte/putInt/putStr/putEmpty` 与 Android 逐字节一致。注意 `putInt` 是 4 字节大端，`U.int8` 是 8 字节大端（requestId 用）。

### 6.4 链路参数与鉴权分流

连接成功后发 `1/1` 空 TLV（tag1~4）。设备回 `1/1`，解析：

| tag | 含义                                               | 代码                                    |
| --- | ------------------------------------------------ | ------------------------------------- |
| 2   | sliceSize（默认 244）                                | `handleLinkParams`                    |
| 3   | MTU                                              | 同上                                    |
| 5   | `[0]` 保留，`[1]`=authVersion，`[2..18]`=serverNonce | **长度判断必须分开**：≥2 取 version，≥18 取 nonce |
| 7   | deviceSupportType（FIT 2 = 4）                     | -                                     |
| 8   | authAlgorithm                                    | -                                     |
| 12  | encryptMethod（0=CBC，1=GCM）                       | -                                     |

然后发 `1/22`、`1/7`、`1/8` 取设备状态，再发 `1/51` 安全协商：

- `devType == 4` → mode 4（额外带 tag6、tag7=型号）
- `devType ∈ {1,2,3,8}` → mode 2
- 其它 → mode 0，直接 `tryCompleteWithoutAuth()`

设备回 `1/51` 决定鉴权方式：`type=100000/5/6` → 完整 HiChain；`type=1/2` → Lite 摘要。

### 6.5 PIN（已真机验证通过，不要动）

请求 `1/44` 空 TLV；设备回 `1/44`，`tag1`=密文，`tag2`=IV。

```
key = digestSecret(authVersion)
  v1 / v4 -> DIGEST_V1
  v2      -> DIGEST_V2
  其它    -> DIGEST_V3
算法 = encryptMethod==1 ? AES-GCM : AES-CBC/PKCS7
IV   = tag2 全文（16 字节）
```

**真机实测数据（HUAWEI WATCH FIT 2，务必保留）**：

```
authVersion=1 encMethod=0 devType=4 authAlg=0
ct = 9340294ba69d9d85d052b27ae51f238f
iv = 36a8f9431df6b6449276d24a2d525ddb
解出明文 = 63 85 00（3 字节，不是 6 位数字）
```

也就是说：**PIN 不是给人看的数字，而是 3 字节随机数**，`hex` 后是 `638500`。任何"必须是 4~8 位数字"的校验都会误杀，这个坑已经踩过两次。当前实现是「主路径解密成功即采纳，失败才穷举候选」。

### 6.6 HiChain 四步（`HiAuth.ets`）

| 步         | 发送                                                                                                           | 校验                                                                                                             |                                                                                |
| --------- | ------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| op1       | `1/40` stepOne：isoSalt(random16)、peerAuthId、seed(random32)、operationCode=1                                   | 回包含 isoSalt/peerAuthId/token → step1                                                                           |                                                                                |
| step1 校验  | -                                                                                                            | `base = sha256(utf8(hex(pin)))`；`psk = HMAC(base, seed)`；`HMAC(psk, randPeer‖randSelf‖selfId‖peerId) == token` |                                                                                |
| op1 step2 | `1/40` stepTwo：`HMAC(psk, randSelf‖randPeer‖peerId‖selfId)`                                                  | 回 `returnCodeMac` → `HMAC(psk, 0000)` 校验                                                                       |                                                                                |
| op1 step3 | `1/40` stepThree：`nonce(12)` + `encData = GCM(sessionKey, nonce, challenge(16), AAD="hichain_iso_exchange")` | 回 `encAuthToken` + `nonce`，GCM 解出 savedSecretKey                                                               |                                                                                |
| op1 结束    | 设备回 `tag4 != 0` 表示本轮结束                                                                                       | 转 op2 绑定                                                                                                       |                                                                                |
| op2       | stepOne~stepFour，`base = savedSecretKey`，message 全部 \`                                                       | 16\`                                                                                                           | 完成时 `finalKey = HKDF(sessionKey, randSelf‖randPeer, "hichain_return_key", 32)` |

`sessionKey = HKDF(psk, randSelf‖randPeer, "hichain_iso_session_key", 32)`。

**已确认**：`PIN 正确 → step1 通过 → step2 通过 → step3 失败`（用户反馈 `HiChain 会话密钥解密失败`）。step3 已做三组 AAD 候选 + tag 头/尾 + 无 tag CTR 兜底，但**尚未拿到用户的新诊断确认是否修好**。

### 6.7 配对收尾链（顺序不能变）

```
1/2 支持服务 → 1/3 支持命令 → 1/55 扩展 → 26/5 华为账号
→ 1/49 设置 → 1/48 协议同意 → 1/63 反向能力 → 1/62 设备名
→ 1/18 活动类型 → 1/61 穿戴状态 → 1/53 连接状态 → protocolReady
```

每步等回包最多 1.5 秒，超时直接下一步（对齐 Android `postPairingFinalizationFallback`），不要卡死整条链。

### 6.8 安装与表盘

- 安装：`40/2` 文件信息 → `40/3` hash → `40/4` 参数 → `40/5` 分块 → `40/6` 确认 → `40/7` 结果（`WatchLink.installBytes`）。
- 表盘替换：`39/2` 列表 → 复核目标 → `27/2` 前置列表 → `27/3` 替换 → `39/3` 激活/删除 → 后置列表确认（`startFaceReplace`）。
- 表盘中文名：`39/6`，tag1 语言码（2=中文，1=英文）。

---

## 7. 当前问题（重点）


### 7.1 P0：系统已配对后连接失败（2900099），只有卸载重装能恢复

**现象（用户原话）**：

> 如果系统已经配对过了，会无法连接，提示蓝牙通道建立失败，所以导致我每次都要把软件删了重新装。

**关键事实**

| 事实 | 含义 |
|---|---|
| 首次安装、在 App 内完成配对后能连上，且能解出 PIN | 说明 SPP 建链、帧、TLV、PIN 链路本身是通的 |
| 系统蓝牙里已配对（不是 App 内新配对）时，连接必失败 | 与"已配对状态"强相关，不是随机故障 |
| 报错是「蓝牙通道建立失败」（2900099） | 失败发生在 `sppConnect`/GATT 建链阶段，**不是鉴权阶段** |
| 卸载重装后恢复 | 卸载会强制回收该 App 的所有蓝牙句柄并断开 ACL；同时清空 preferences 与权限授予状态 |
| 等待、重开 App 通常无效（用户未明确验证，需确认） | 倾向"句柄/链路被占"，而不是"瞬时抖动" |

**r13-4 已做的四项修复**

| 修复 | 位置 | 是否真机验证 |
|---|---|---|
| `openSpp` 拆分 try：建链成功后，注册回调/发参数抛异常不再关闭 socket | WatchLink.ets:652 | 未验证 |
| 已配对也发一次 `pairDevice`（3s 超时）促建 ACL | WatchLink.ets:783 | 未验证 |
| 关旧 socket 后等 700ms，重试 3/5/8/8 秒 | WatchLink.ets:520、:585 | 未验证 |
| `onBackground` 主动断开（无安装/替换时） | EntryAbility.ets:49 | 未验证 |

**为什么仍可能失败：三个假设，按可能性排序**

**假设 A（最可能）：手表/手机蓝牙栈仍认为上一轮 RFCOMM 活着。**
手表侧通常只接受一条 SPP。App 进程被划掉时 socket 不会走 `sppCloseClientSocket`，手表要等自己的超时才释放，期间所有 `sppConnect` 都返回 2900099。卸载重装会触发 ACL 拆除，所以"立刻恢复"。
验证：连不上时，**关开手机蓝牙**或**在手表上断开与手机的连接**，再点连接。若成功 → 假设 A 成立。
处置：连接失败后不要只重试 18 秒×5，改成"提示用户关开蓝牙/断开手表连接"，或把重试窗口拉长到 2~3 分钟并允许取消；更彻底的做法是连接前先 `connection.getRemoteProfileUuids` + 短暂 `connectGatt` 触发链路重建（已有 SDP 查询，但没等结果）。

**假设 B：已配对分支里的 `pairDevice` 反而破坏了链路。**
`ensurePaired` 对 BONDED 设备仍调 `pairDevice`。在部分鸿蒙版本上这会触发重新协商/密钥刷新，导致 ACL 抖动，紧接着的 `sppConnect` 撞车；而未配对路径是先 `pairDevice` 再等 BONDED 再连，节奏反而正确。
验证（改动最小，优先做）：把 WatchLink.ets:783 的 BONDED 分支改成**直接 return true**，不调 `pairDevice`，重装后测"已配对场景"。
注意：这只是 A/B 实验，别直接合并，否则可能让某些机型建不起 ACL。

**假设 C：权限状态。**
`ACCESS_BLUETOOTH` + `APPROXIMATELY_LOCATION` 是运行时权限，`requestPermissionsFromUser` 在 `onCreate` 调用。若用户某次点了"仅本次允许"或拒绝，后续 `sppConnect` 会失败。卸载重装会重新弹窗。
验证：连不上时去 设置 → 应用 → 权限，确认"附近设备/蓝牙"是"始终允许"。诊断页加一行 `权限：已授予/未授予`（现在没有，建议补）。

**排除项**：不是 PIN、不是 HiChain、不是分帧、不是签名。这些都已有明确证据或已修复。

### 7.2 P1：用户反馈"诊断页没有"

两种可能，按概率排序：

1. **页面不刷新（高概率）**。`DiagPage` 只在 `aboutToAppear` 调 `refreshText()`（DiagPage.ets:11）。如果用户先打开诊断页、再去连接、然后返回，Navigation 复用同一个页面实例，**不会重新执行 aboutToAppear**，看到的还是旧文本；虽然有"刷新"按钮，但用户不会点。
   修复：把刷新挂到 `NavDestination.onShown`，或加 1 秒定时器，或连接状态变化时通过 `AppStorage` 通知。
2. **装的是旧包（中概率）**。诊断页第一行是硬编码的 `构建：r13-4`。若第一行不是它，就是旧 HAP。
|  |  |
| --- | --- |
   确认：`hdc shell bm dump -n com.wlaz.harmonywatch | grep versionCode`；或让用户截图第一行。
3. 入口路径：我的 → 诊断信息（MeTab.ets:91），路由名 `diag` 与 `Index.pageMap` 一致，代码上没问题。

> 建议把构建号改成从 `bundleManager.getBundleInfoForSelf()` 读 `versionName + buildTime`，不要再硬编码，否则每次都要手动改、容易对不上包。

### 7.3 P2：HiChain step3 曾失败

用户上一轮报 `HiChain 会话密钥解密失败`。当时链路是 step1✓、step2✓、step3 挂。已做：

- 系统 GCM 返回 null 不再当成空明文（`Crypto.tailOf`）；
- 纯 ArkTS GCM 兜底（`Aes.gcmDecrypt`，Node 与标准库交叉验证通过）；
- step3 AAD 三候选（challenge / `hichain_iso_exchange` / 空）、tag 头尾、无 tag CTR；
- step3 失败整体重试一次。

**未验证**。需要用户提供诊断页 `GCM 解密` 一行，才能判断是 AAD 不对、tag 位置不对，还是会话密钥本身错（后者说明 step2 的 HKDF 输入有偏差）。

### 7.4 已知但未处理的细节

| 项 | 说明 |
|---|---|
| `releaseOnBackground` 可能不释放 | 若 `uploadPayload`/`installResolve` 残留（安装异常中断），后台释放会被跳过，句柄长期占用 → 正好触发假设 A。建议加超时强制清理 |
| `sppBusy` 无超时 | `sppWrite` 卡住时队列永久阻塞，表现为"连上了但没反应"。建议加 5s 写超时 |
| 诊断页不能一键复制 | 用户只能截图，长文本容易截不全。建议加"复制全部"按钮 |
| 构建号硬编码 | 见 §7.2 |
| GATT 通道未真机验证 | 写特征值是否支持 `writeWithoutResponse`、MTU 协商是否生效都未知 |

### 7.5 建议的验证顺序（照做，不要跳）

| # | 实验 | 操作 | 判据 |
|---|---|---|---|
| 1 | 确认版本 | 看诊断页第一行是否 `构建：r13-4` | 不是 → 先解决装包问题，后面都别做 |
| 2 | 链路残留 | 连不上时关开手机蓝牙，再连 | 成功 → 假设 A |
| 3 | 手表侧占用 | 在手表"设置 → 蓝牙"里断开与手机连接，再连 | 成功 → 假设 A |
| 4 | 权限 | 设置里确认蓝牙/附近设备权限为"始终允许" | 被拒 → 假设 C |
| 5 | 清数据不卸载 | `hdc shell bm clean -n com.wlaz.harmonywatch -d` 后重连 | 恢复 → 与 preferences 有关（但会丢 secret，需重新配对） |
| 6 | A/B 去 pairDevice | 注释 WatchLink.ets:783 的 `pairDevice`，重装测已配对场景 | 恢复 → 假设 B |
| 7 | 抓日志 | 见 §8.1，重点看 2900099 是 `sppConnect` 抛出还是 18s 超时 | 区分"被拒"与"无响应" |

只有 2/3/5/6 全部失败，才考虑改连接策略（例如默认先 GATT 建链再切 SPP）。

---

## 8. 调试手册

### 8.1 日志

当前代码几乎没有 `hilog` 打点，出问题只能靠诊断页。**接手第一件事建议补日志**（不要用 `console.log`）：

```ts
import { hilog } from '@kit.PerformanceAnalysisKit';
hilog.info(0x0000, 'WL', 'sppConnect secure=%{public}d -> id=%{public}d cost=%{public}d',
  secure ? 1 : 0, id, Date.now() - t0);
```

优先加在：`trySpp` 的成功/catch 分支（WatchLink.ets:730）、`connect` 的每个分支（:549/:571/:602/:614）、`handlePacket` 的 sid/cid（:1180）。

抓取：

```bash
hdc shell hilog -r                 # 清空
# 复现问题
hdc shell hilog | grep -E "WL|Bluetooth|2900099|spp"
```

### 8.2 诊断页字段含义

入口：我的 → 诊断信息。当前输出示例：

```
构建：r13-4（GCM 兜底 / 连接预热 / 后台断开）
后端类型：ArkTS 原生实现（无 dex 加载）
就绪：false
通道：SPP
蓝牙开关：已开启
系统配对：已配对
连接过程：配对=已配对(系统已有) SDP=3 | SPP(secure=0)18002ms code=2900099 | GATT 12001ms 失败
最近错误码：2900099
PIN 解密上下文：authVersion=1 encMethod=0 ...
PIN 候选明文：主:638500/3B
HiChain 握手：发op1(pin=638500) | step1✓ | step2✓ | step3 解密失败(失败 ct=48B nonce=12B ...)
AES 系统调用：sys:... -> fallback ok
GCM 解密：失败 ct=48B nonce=12B ch=16B ct0=...
```

| 字段 | 怎么读 |
|---|---|
| `连接过程` | 每次 `sppConnect` 的 secure 标志、耗时、错误码。`18002ms code=2900099` = 被拒/超时 |
| `PIN 解密上下文` | 只有解密失败才出现；含 ct/siv，可直接拿到本地用 Node 复算 |
| `PIN 候选明文` | `主:638500/3B` 表示主路径解出 3 字节；`候选N:` 表示走了穷举 |
| `HiChain 握手` | 逐步进度；`结束tag4=x len=y` = 设备拒绝，`len` 是回包长度，可判断是否被截断 |
| `GCM 解密` | step3 命中/失败详情；`命中 tag尾/challenge len=32B` 是正常 |
| `AES 系统调用` | `sys:... -> fallback ok` 表示系统 cryptoFramework 抛错、已走纯 ArkTS |

### 8.3 与 Android 对照的方法

不要凭记忆改协议。标准流程：

|  |  |
| --- | --- |
1. 在 Android 源码里 `grep` 对应命令号，例如 `grep -n "0x28\|CMD_FILE" NativeHuaweiWatchBackend.java`；
2. 看它 `Tlv` 的 tag 顺序、`putInt` 还是 `putByte`、字符串是否 UTF-8；
3. 对照 `WatchLink.ets` 同名函数；
4. 改完用 Node 复算关键字节（PIN/AES 都这样验证过）。

已经踩过的"不等价"坑：`authVersion` 取值条件、PIN 明文校验过严、SPP 并发写、收包不重组、`doFinal` 返回 null、PIN 跨连接复用。**改协议前先搜一遍这六条。**

---

## 9. 下一步 TODO（按优先级）

| 优先级 | 任务 | 具体位置 | 验收 |
|---|---|---|---|
| P0 | 按 §7.5 定位 2900099，先做实验 2/3/6 | `WatchLink.connect` / `ensurePaired` | 已配对场景连续 3 次冷启动都能连上 |
| P0 | 补 hilog 打点 | `trySpp`、`connect` 分支 | 无 UI 也能从日志判断失败点 |
| P0 | 修 `releaseOnBackground` 的残留不释放 | WatchLink.ets:1023 | 安装中断后切后台，句柄仍能释放 |
| P1 | 诊断页改为 `onShown` 刷新 + 一键复制 | DiagPage.ets:11 | 连完再进诊断页能看到最新数据 |
| P1 | 构建号自动读取 | DiagPage.ets:17 | 不再出现"版本对不上" |
| P1 | 诊断页加"权限状态" | DiagPage / EntryAbility | 能直接看出权限是否被拒 |
| P2 | 确认 HiChain step3 | `HiAuth.handleStepThree` | 用户诊断显示 `step3✓ | 完成` |
| P2 | GATT 通道真机验证 | `connectGatt` | 关掉 SPP 也能完成鉴权+列表 |
| P2 | `sppWrite` 加超时 | `sppPump` | 卡写不会永久阻塞 |

---

## 10. 雷区（改代码前必看）

1. **不要用 `router`**。新增页面必须走 `NavPathStack.pushPathByName` + `Index.pageMap` 注册。
2. **不要自绘 tab**。`HdsTabs` 的 `barFloatingStyle` 不能改成普通 `Tabs`。
3. **不要给功能留空壳**。按钮必须有真实实现，哪怕失败也要有错误提示。
4. **SPP 必须串行写**。`sppPump` 的队列不能绕过，否则大报文必挂。
5. **收包必须重组**。`reassemble` 不能省。
6. **PIN 不能跨连接复用**。每轮手表随机下发，连接开始时必须清空。
7. **不要用"像不像 PIN"来验收解密结果**。明文是 3 字节随机数。
8. **`doFinal()` 可能返回 null**。读 `.data` 前必须判空（`Crypto.tailOf`）。
9. **ArkTS 限制**：不能用 `any`、不能对象字面量赋给有类型参数（用 `class`/`interface` + 显式构造）、`catch` 里取 `err.code` 要先断言 `BusinessError`。
10. **API 26 才有 HdsTabs**。降级 SDK 会直接编译失败。

---

## 11. 变更记录（摘要）

| 版本 | 内容 |
|---|---|
| r1~r9 | 主体移植：三 tab、应用库/详情、应用管理、签名、AGC、设备、表盘、安装、Store |
| r10 | 连接层修复：secure、系统配对、停扫描、重试、GATT 回退（2900099 第一轮） |
| r11 | PIN：authVersion 解析拆分；去掉过严的明文校验；删除 PIN 手输弹窗 |
| r12 | 纯 ArkTS AES-CBC 兜底；`doFinal` 判空；诊断增加 AES 行 |
| r13 | SPP 串行写、收包重组、PIN 候选校验、PIN 不复用 |
| r13-2 | 纯 ArkTS AES-GCM；step3 三 AAD 候选；已配对连接分流 |
| r13-4 | `openSpp` 拆分 try（连上不再被误判失败）、已配对预热、后台断开、700ms 冷却、连接过程日志 |

---

## 12. 上手清单（10 分钟）

1. 读 §7.1，明确当前不是"功能没做完"，而是"链路建不起来"。
2. `cd /workspace/HarmonyWatchAssistant`，跑一次 §3.1 的构建，确认 `BUILD SUCCESSFUL`。
3. 打开 `WatchLink.ets`，按顺序读：`connect`(427) → `openSpp`(652) → `ensurePaired`(770) → `handlePacket`(1180) → `handleSecurityNegotiation`(1390) → `handlePinCode`(1606) → `handleHiChain`(1884)。
4. 打开 `HiAuth.ets`，读 `stepOne`(248) / `handleStepOne`(266) / `handleStepThree`(358)。
5. 真机按 §7.5 做实验 1、2、3，把结果记在 §7.1 的假设旁边。
6. 只在实验有结论后再改代码；每次改完必须重编 + 重新签名 + 更新 `-src.zip`。

---

## 附：给用户的沟通模板

> 这版修的是「已经配对过就连不上」的问题。麻烦按顺序试三件事：
> 1. 打开 App 前，先把手机蓝牙关掉再打开；
> 2. 如果还连不上，在手表上「设置 → 蓝牙」里断开手机，再回 App 点连接；
> 3. 还不行的话，把「我的 → 诊断信息」第一行和「连接过程」那一行截图发我。
>
> 另外诊断页的内容不会自动刷新，进去后请点一下底部的「刷新」。
---

## 13. r14 变更记录（2026-12-13 真机打通）

### 13.1 鉴权：已完全打通
真机日志确认 `step1✓ step2✓ step3✓ → op2 bind✓ → auth complete`，会话密钥 32B。

| 修复 | 根因 | 位置 |
|---|---|---|
| GCM doFinal 返回 null 未判空 | 鸿蒙 cryptoFramework 的 GCM 解密把明文都放在 `update()`，`doFinal(null)` 返回 null，旧代码直接读 `f.data` 抛 "Cannot read property data of null" | `Crypto.aesGcmDecrypt`（现在两条路径 + 空值兜底） |
| 收包没有分帧重组 | HiChain JSON 超过 sliceSize 会被拆帧，每帧单独解析必坏 | `WatchLink.onFrame` / `dispatch` |
| 返回密钥被写回存储 | 安卓只持久化 step3 的 `savedSecretKey`，返回密钥仅本次会话使用；写回后下次 op2 step1 必失败 | `handleHiChain` step4（不再 `putSecret`） |
| 旧密钥自愈 | op2 step1 失败时清掉本地 secret/pin，重新走 PIN 配对 | `handleHiChain` step1 分支 |

### 13.2 鉴权后必须做事务加密（0x7C 信封）
设备在鉴权后拒收明文命令，统一回 `7f 04 000186a4/100010`。
- 发包：`Tlv.put(124,1).put(125,iv16).put(126,密文)`，写队列 `txChain` 串行保证顺序（`WatchLink.send`）。
- 收包：TLV 含 124/125/126 就解密后再分发（`WatchLink.dispatch`，`rxChain` 串行）。
- 算法：`devType==4 || encryptMethod==1` → AES-GCM，否则 AES-CBC/PKCS7（`Crypto.transactionEncrypt/transactionDecrypt`）。
- 实测：应用列表、表盘列表、表盘中文名、存储空间全部正常解出。

### 13.3 蓝牙：取消配对后连不上（已修）
根因是**地址格式**：设备列表存的是无冒号 `828C9739D64D`，而 `connection.getPairState/pairDevice` 只认 `82:8C:97:39:D6:4D`，传错格式直接 401 Invalid parameter，配对授权框根本弹不出来。
- 新增 `WatchLink.canon()`：12 位十六进制 → 标准 MAC，所有 connection API + sppConnect 统一走它。
- `ensurePaired` 重写：未配对 → `pairDevice` 弹授权框 → 20s 轮询 → 超时取消再重试，共 3 轮；并在系统层已解绑时清掉本地 HiChain 密钥。

### 13.4 UDID 改用 HiChain peerAuthId
手表在 HiChain step1 里自报 `peerAuthId`，就是它的 UDID（64 位十六进制 ASCII 串）。
真机实测：`2B4D53A793F1E3E4F250B825515F187B76C382C4CB780077AE21166E061CDA0C`。
不要再拿 `sha256(SN+蓝牙地址)` 推算——HarmonyOS 给的是系统虚拟地址（`82:8C:…`），手表自报的真实 MAC 在 `1/7` 的 tag34（如 `CC:5F:BD:EC:BB:F4`），两者不一致，算出来必然和安卓版对不上。

### 13.5 账号：只保留 DevEco 账号登录（AGC API Client 密钥已删）
- 新增 `service/DevEcoAuth.ets`：本地 127.0.0.1 随机端口回调 + 内嵌 WebView 自动登录。
  授权页 `https://cn.devecostudio.huawei.com/console/DevEcoIDE/apply?port=<port>&appid=1007`，
  回调收到 tempToken → `temptoken/check` 换 jwtToken → `jwToken/check` 换 accessToken/userId。
- 登录成功直接落 `access_token`(=oauth2Token 头用) / `jwt_token` / `uid` / `team_id`，`Agc.call` 的 DevEco 分支无需改动。
- WebView 必须用**桌面版 UA**，手机 UA 会进精简页拿不到回调。
- 我的 → 开发者账号：登录 / 填写授权页地址 / 退出登录；不再有「导入 AGC 密钥」。

### 13.6 日志
全协议打点：`hdc shell hilog -x | grep 'WL:'`。
收/发每帧、鉴权每步、事务加解密、配对状态、UDID 来源都有对应行。

---

## 14. r15：一键安装全链路（2026-12-13）

安装失败五连坑，全部真机验证通过（文件查看器 200KB 从下载到手表安装失败）：

| # | 现象 | 根因 | 修复 |
|---|---|---|---|
| 1 | "file exists" | `fs.mkdirSync` 目录已存在抛 EEXIST(-17)，不是手表报错 | 新增 `common/Dir.ets`（ensure/reset 幂等），8 处裸调用替换 |
| 2 | "无法签名" | AGC 登记设备请求体是扁平对象，官方要 `{deviceList:[{udid,deviceName,deviceType}]}` | `Agc.ensureDevice` 重写；POST 后按 UDID 轮询列表拿 deviceId |
| 3 | deviceList 解析 0 条 | AGC 返回的数组字段名是 **`list`**，不是 deviceList | `Agc.deviceArray/listCerts` 兼容 list/deviceList/data.list |
| 4 | provisionType does not match certType | 复用证书时没过滤类型，拿了发布证书 | 只复用 `certType=1`；没有调试证书时用内置 CSR（`Agc.CSR`，与 wl_key.pem 成对）新申请 |
| 5 | Profile 解析失败 | DevEco 通道把直链放在**根级 `provisionFileUrl`** | `createProfile` 补根级字段解析 |
| 6 | Cannot read property length of undefined | `U.utf8('')` 对空串返回 undefined（`TextEncoder.encodeInto` 行为） | `U.utf8` 空串兜底 |
| 7 | create c sign fail | `createSign('SHA256|ECDSA')` 参数顺序错 | 正确写法 **`'ECC256|SHA256'`** |

其他要点：
- 应用包名必须叫 `<bundle>_INSTALL`（安卓同款，手表按文件名判重）。
- 证书接口：DevEco 模式用 `cps/harmony-cert-manage/v1/cert/list|add`（publish/v2 会 404）；cert/add 要带 `reqSource:'IDE'`。
- 设备/证书列表是最终一致，登记后要轮询 1.2s×6。
- 40/7 回执 `tag1=103` 表示安装中/完成，随后 `42/2` 带 bundle 名，然后自动刷新 42/3。
- 调试技巧：`hdc shell "uitest uiInput click <x> <y>"` 可自动点 UI；截屏用 `snapshot_display` + `hdc file recv`。
- 签名/安装全程已有 WL 日志（install start / profile bytes / sign profile / sign collect / install signed / install fail）。
