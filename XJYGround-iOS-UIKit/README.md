# XJY 地面站 · iOS

> ## ⚠️ 当前状态（2026-12-28 晚更新）
>
> - ✅ 图传：FYD 相机 WiFi（UDP 5555 / 2224 收帧）+ TCP 5252 / 2222 握手心跳已按 APK 逆向补齐
> - ✅ 遥测：已按同学写的固件 [`固件/ESP32_MAVLink_BLE/ESP32_MAVLink_BLE.ino`](固件/ESP32_MAVLink_BLE/ESP32_MAVLink_BLE.ino) **重写**蓝牙链路——
>   同一条 BLE 连接上同时订 NUS 原始 MAVLink 流 + JSON 结构化遥测（att / hri / raw / hud / gps / hb / link），
>   姿态、IMU、高度、速度、GPS 卫星数、链路计数都有真实来源（电池仍看原始流里的 SYS_STATUS，飞控不发就是 `--`）
> - ⚠️ **还没在真板子 + 真飞控上实测**：上一版「遥测读不出来」的原因无法回查（旧固件是自造的 MSP→MAVLink 转换，现在是飞控直出标准 MAVLink），
>   这一次按同学脚本改完需要实机复测才能把这条 Bug 划掉
>
> 点顶栏「飞机状态」能看到逐项自检（收包 / 帧 / 末条消息、IMU、ESP32 传输计数）。

XJY 创新工作室自研无人机地面站的 iOS 端（配套 NAZE/F1 飞控 + 自研 FYD 图传）。

> 2026-12-28：工作室研发重心全部转向自研 FYD 图传，**已删除 GoPro HERO3 / ESP32 中继两条图传来源及设置页的「图传来源」选项，只保留自研 FYD（默认且唯一）**。
>
> 2026-12-28（最新一轮）：
> - **FYD 图传模块没有内存卡卡槽** → 不再读相机 SD 卡目录（FTP 图库已删除）；主界面「快门」= 把当前图传画面**截图**存进手机相册（`UIImageWriteToSavedPhotosAlbum`，首次会弹相册写入权限），
>   「图库」= 直接读**手机相册**（`Photos` 框架，`NSPhotoLibraryUsageDescription`）。
> - **2026-12-30 恢复录像**：右上圆形箭头相机图标改回「拍照 / 录像」模式切换；录像模式按快门 = 向 FYD 发开始/停止录像指令（HN + CTP）+ 手机本地把图传帧编码成 MP4 并存入手机相册（`LocalVideoRecorder`，AVAssetWriter + Photos）；「切换前后镜头（FYD）」移到顶栏 `•••` 菜单。
> - **删除设置里所有相机相关项**：整个「相机」分页（分辨率/录像/语音对讲/切镜头/拍照）、图传页的「图传指令（切高清/标清/语音对讲）」、电池页的「相机回报电量」。
> - **删除 UDP / TCP / 中继选项**：遥测固定只走蓝牙 BLE，“手机 WiFi 只连图传、蓝牙只收遥测”；`TelemetryReceiver` 里的 UDP/TCP 代码与 `Prefs.telemetryMode` 已删。
> - **2026-12-31（本轮）**：
>   - 主界面新增截图同款黄字警告提示条（深色半透明底 + 黄色三角感叹号）：未连接时点起飞/返航弹「飞行器未连接」；确认起飞/返航后弹「起飞指令已发送」/「返航指令已发送」；低电量/严重低电量按等级变化弹一次并播对应语音；MSP 暂不支持指令也走该提示条。
>   - 图传设置（HD）删除 13~20 模拟信道噪声数据，改为读取 `VideoReceiver` 实测收帧耗时（首包→整帧拼完，ms），画最近 24 帧的延迟曲线图（单一曲线统计图）；无图传时显示「当前延迟 N/A / 等待图传画面」，不编数据。
>   - 新增异常检测：① 蓝牙遥测断开 → 提示条「信号丢失，已触发失控保护」并播「失控保护」语音；② 遥测连上但连续 3 秒读不到电池信息（电量/电压/电芯都没有）→ 提示条「电池异常」并播「电池异常」语音（恢复后再次丢失可重新触发）；③ 图传画面消失（超过 2 秒无新帧）→ 提示条「无图传信号，是否返航？」并弹窗选择「返航 / 暂不返航」，选返航真实下发 RTL；用户主动断开或切换图传地址时静默 3 秒，避免误报。
- **补充异常检测（2026-12-31 续）**：④ 电池温度 >60℃ → 「电池温度过高」提示条 + `tips_voice_battery_overheating.mp3` 语音，降到 55℃ 以下才重新允许触发；⑤ 之前有 3D 定位、之后连续 3 秒无有效定位（fix<3 或卫星<6）→ 「GPS 信号丢失」提示条；⑥ 遥控/蓝牙 RSSI 连续 3 秒低于 -85dBm → 「遥控链路信号弱」提示条（回升到 -80dBm 重置）。三项都只用真实遥测数据，不编造。

- 目标环境：Xcode 11.3（iOS 13.3 SDK / Swift 5.1），界面层 UIKit
- 免签名可在模拟器跑；真机用 Personal Team

## 功能

- 图传：**只做自研 FYD 协议**（手机 WiFi 连相机热点 `192.168.1.1`）
  - 视频：UDP `5555`（HN）/ `2224`（杰理）收分片 JPEG 拼帧
  - 控制：TCP `5252`（HN 握手/心跳/指令）、`2222`（杰理 CTP 文本指令）
  - 握手流程逐条照搬 APK（见下文「HN 握手稳定性」）
- 遥测：MAVLink v1/v2，**固定只走蓝牙 BLE**（没有 UDP / TCP / 中继选项；设置 → 通用 → 蓝牙遥测）
  - **蓝牙 BLE**：`BleLink` 用 CoreBluetooth 连同学固件 `ESP32_MAVLink_BLE.ino`（广播名 `ESP32-FC-TELEM`），
    同一条连接订两个服务：NUS（`6E400003` 原始 MAVLink 流 → `MavlinkParser`）+ JSON 结构化遥测
    （`7A1E0002`：`att / hri / raw / sc1 / hud / gps / hb / link` → `EspTelemetryParser` 拼包解析）；
    两路在 `TelemetryReceiver.mergeTelemetry()` 合并（JSON 优先，电池/RC/事件文字取原始流）；
    断线 2 秒自动重连，每秒向 `6E400002` 写一次地面站心跳（固件转给飞控）。详见 [`蓝牙遥测对接说明.md`](蓝牙遥测对接说明.md)
  - JSON 带来：姿态（roll/pitch/yaw 弧度→度）、HIGHRES_IMU（加速度/角速度/磁场/气压高度）、VFR_HUD（高度/地速/爬升/油门）、
    GPS（fix/sat/经纬度/eph）、HEARTBEAT（custom_mode/armed）、固件自数的链路计数（rx/frames/crc/drop/mtu）
  - 原始流解析：HEARTBEAT / SYS_STATUS / GPS_RAW_INT / GLOBAL_POSITION_INT / ATTITUDE / VFR_HUD / RC_CHANNELS / BATTERY_STATUS / STATUSTEXT（固件事件弹进 HUD）；兼容 MAVLink v2 的 payload 尾部零截断和签名帧
  兼容 MAVLink v2 的 payload 尾部零截断（按消息标准长度补零，否则 yawspeed=0 的 ATTITUDE 会被整条丢掉）
  每秒主动发一次地面站心跳（sysid 255 / compid 190）：既是标准 MAVLink 行为，也让对端知道手机在线
  可下发 NAV_RETURN_TO_LAUNCH / NAV_TAKEOFF / PARAM_REQUEST_READ / PARAM_SET
  已解析 NAMED_VALUE_FLOAT(251)：固件用 `wl_rssi` / `wl_loss` 上报「机上↔地面」那一跳的链路质量
- 双链路信号显示（蓝牙模式）：顶栏下方一行 `蓝牙 ▮▮▮▯▯ -62dBm  空链 ▮▮▮▮▯ -55dBm`
  - 蓝牙那一段是 iOS 自己 `readRSSI()` 读的，不需要固件配合
  - 空中那一段手机测不到，只能由地面板测了用 MAVLink 报上来；没报就显示 `--`，不编数字
  - 图传（相机 WiFi）那一段 iOS 拿不到 WiFi RSSI，用图传 fps / 码率 / 断流当健康度
- 界面（2026-12-29 按 DJI Fly 相机页布局重画，`FlyViewController.swift`）：见下一节「主界面」
- 地图：Bing 瓦片，双指缩放 / 双击放大 / ±与复位按钮，用户手动缩放后不再被遥测回调改回

## 主界面（2026-12-29 按 DJI Fly 相机页布局重画；左上角是 XJY，不是 DJI）

```
┌────────────────────────────────────────────────────────────────────┐
│ XJY ▌设备未连接▐         ✈N/A  📡▮▮▮  🎮▮▮▮  HD▮▮▮  🔋N/A  •••  │ ← 顶栏
├────────────────────────────────────────────────────────────────────┤
│                        （全屏图传）                         ○切镜头 │
│      ↑ 起飞                                               ║●║ 变焦  │
│                                                               ◯快门 │
│      ↓ 返航                                               ⚙设置   │
│  ┌────────┐                                                       │
│  │ 小地图  │   D N/A          H N/A        A N/A                   │
│  └────────┘   H.S N/A        V.S N/A                      ▶图库   │
└────────────────────────────────────────────────────────────────────┘
```

**没连上飞机时，顶栏模式 / 电量 / 底部 D、H.S、H、V.S、A 全部显示 `N/A`，状态牌显示「设备未连接」**（有遥测帧且 5 秒内才切换成真实值）。真实数据 / 真实指令对照：

| 位置 | 内容 | 数据来源 / 动作 |
|---|---|---|
| 顶栏 左 | `XJY` 工作室标志（白色粗体，不是 DJI 标志） | 固定文字 |
| 顶栏 斜切状态牌 | `设备未连接` / `未定位` / `可以起飞` / `飞行中`，**点了弹飞机状态详情** | 遥测 fresh(<5s) + 解锁 + fix≥3 + 卫星≥6；`SlantStatusControl` |
| 顶栏 模式 | `P-GPS` / `P-ATTI` / `WP` / `RTH` / `ANGLE`，没连上 `N/A` | HEARTBEAT `custom_mode`（`MavlinkParser.modeName`） |
| 顶栏 GPS 信号条 | 5 格信号条（卫星 ≥12→5 格 … ≥1→1 格；没连上灰 0 格） | GPS_RAW_INT `satellites_visible` |
| 顶栏 遥控/链路条 | 5 格信号条（优先空中链路 `wl_rssi`，没有就退回蓝牙 RSSI） | `Telemetry.linkRssi` / `TelemetryReceiver.bleRssi` |
| 顶栏 HD 条 | 5 格信号条（按图传帧率 fps 分 0–5 格） | `VideoReceiver.fps` / `frame` |
| 顶栏 电量 | `N/A`（绿色占位）或 `16%`（低电变黄 / 严重低电变红）；MSP 固件没有百分比，改显示电压如 `12.6V` | SYS_STATUS / BATTERY_STATUS（没遥测时退回相机电量）；MSP_ANALOG `vbat` |
| 顶栏 ••• | 弹出菜单：飞机状态 / 设置 / 图库（手机相册）/ 断开连接 | `UIAlertController` actionSheet |
| 左侧 ↑ 起飞 | 弹确认框 → 发 `ARM + TAKEOFF(3m)`；没遥测只提示不发；**MSP 转发固件下提示「暂未接入 MSP」不发** | `MavlinkCommands.takeoffSequence` → `TelemetryReceiver.send`（BLE 写 ESP32 → 飞控） |
| 左侧 ↓ 返航 | 弹确认框 → 发 `MAV_CMD_NAV_RETURN_TO_LAUNCH`；没遥测只提示不发；**MSP 转发固件下同上不发** | `MavlinkCommands.rtl()` → BLE |
| 右侧 变焦滑杆 | 竖排刻度 + 蓝色圆点手柄，拖动连续 1X~4X，松手吸附 1X / 2X / 4X（软件中心裁切） | `ZoomRailControl` → `FlyViewController.zoomed(_:zoom:)` |
| 右侧 切镜头 | 前后镜头切换（图传没画面时提示并不发） | `FydControl.switchCamera()`（HN 指令 26） |
| 右侧 快门 | **截图**：把当前帧（含变焦裁切）存进手机相册；白圈 + 闪白 + 快门音 | `UIImageWriteToSavedPhotosAlbum`（`NSPhotoLibraryAddUsageDescription`） |
| 右侧 设置 | 打开设置面板（6 页：状态/参数/遥控/图传/电池/通用） | `SettingsViewController`（图传地址默认 `192.168.1.1`） |
| 左下 小地图 | Bing 瓦片 + 返航点 + 飞机位置 + 航迹；上方胶囊切「姿态球 / 地图」；点地图全屏 | `BingMapUIView`、`AttitudeBallUIView` |
| 底部 D / H.S | 距返航点（大字）/ 水平速度（小字） | GLOBAL_POSITION_INT、VFR_HUD ground speed |
| 底部 H / V.S | 高度（大字）/ 垂直速度（小字） | VFR_HUD alt / climb |
| 底部 A | 气压高度（小字） | ESP32 JSON `hri.pa` |
| 右下 ▶ 图库 | 手机相册：最近 120 张图片网格，点开看大图；首次弹相册读取权限 | `PhotoGalleryViewController`（`Photos` 框架） |

> **没做的 DJI 截图元素（因为 FYD 图传 / 飞控没有对应数据或指令，不做假控件）**：
> ISO / SHUTTER / EV / WB / SD / CAPACITY 相机参数条与 AE 锁定（FYD 协议不回报曝光参数、也没有 AE 指令）。

### HN 握手稳定性（2026-12-28 逐条照搬 APK）

对照 `FYD-UAV-V127.apk` 的 `HNTCP.java` + `HnDevice.java`，找到之前 iOS 侧「经常握不上手」的差异并全部改成一样：

| 环节 | APK 的真实做法 | 之前 iOS（问题） | 现在 iOS |
|---|---|---|---|
| 命令发送节奏 | `writeThread` 每次只写一条，写完 `sleep(50ms)` | 0.5s 时把 2/TIME/7/13/16/23 连发成一大串，容易被板子粘成一个 TCP 段解析错位 | 50ms 定时「写泵」，一次只交一条；socket 开 `TCP_NODELAY` |
| 连上先发 | `createHNTCPSusscced(0)` → `send(8)`、`send(10)` | 同 | 同（进写队列） |
| 0.5s 初始化 | `2 / TIME / 7 / 13 / 16 / 23` | 同（但连发） | 同，按 50ms 一条发，`TIME` 现取时间 |
| 握手时机 | 第 1 次：开始后 2s；第 2、3 次：connect 后 5s、10s（`jiaoYanRunnable`，`jiaoYanTime=3`） | 2s 之后每 5s 一次，共 6 次，一直挂在同一条 socket 上 | 2s / 5s / 10s 共 3 次 |
| 握手失败 | 15s 时 `System.exit(0)` —— 进程死掉，socket 跟着断，重开 App 从连 TCP 重来 | 同一条死连接上反复重试，永远不重连 | 15s 未握上 → 关旧 socket，0.8s 后新建一条 TCP，整套流程从头再来（自动循环，无上限） |
| 握手成功 | 设备回显 `14 01 C0 41 + rand 明文`；APK 比对通过后回调 `createHNTCPSusscced(0)`，**再发一次 8、10** | 只置状态，没补发 8、10 | 置「已握手」并补发 8、10 |
| 心跳 | 线程启动就每秒 `send(14)`（socket 在就发） | 1s 后开始，同 | 0.2s 后开始，每秒一次 |
| 心跳看门狗 | 收到 `0E 01 AF E0` 回包把 `tcpReConnectFlag` 清 0；每 1s +1，≥15 就关 socket 重连 | 无看门狗 | 同：15s 收不到心跳回包就重连 |
| 随机数 | `new Random().nextInt(255)` → 0…254 | 同 | 同 |

握手状态会实时显示在顶栏「飞机状态」面板的「相机 TCP 5252」一行（`已连接，握手中…` / `握手第 n/3 次…` / `已握手` / `握手超时 15s → 重连第 N 次`）。
设备指示灯：握手成功后闪，常亮就是没握上——对着状态面板看卡在哪一步。

## FYD 图传协议（逆向自 FYD-UAV-V127.apk）

详见 [`FYD图传协议分析.md`](FYD图传协议分析.md)（纯逆向记录），代码在 `FydControl.swift` / `VideoReceiver.swift`：

- 相机热点网关 `192.168.1.1`
- 控制 TCP `5252`（HN 模式）：连上发 `01 01 02 10`、`02 01 03 20`，500ms 后 `09 01 C0 90`、`TIME ...`、`05 01 C0 50`、`0F 01 AF F0`、`0D 01 D0 D0`、`1B 01 C0 B1`；2s 后发 14 字节握手 `14 01 C0 41 + Cipher.Encrypt(rand10)`，期望回显 `14 01 C0 41 + rand 明文`；握手成功后 **每 1s 心跳 `0E 01 AF E0`**
- Cipher：`out[n-1]=in[n-1]; out[i]=((((in[i]^out[i+1])+out[i+1])^0x8A)+60)&0xFF`
- 预览：手机 UDP 监听 `5555`，设备推 9 字节头分片 JPEG（0x03 / frameId / seq / total …）
- 杰理模式：控制 TCP `2222`（CTP ASCII），预览 UDP `2224`
- 图库：APK 里是 FTP `192.168.1.1:21`（`FTPX / 12345678`）——**本 App 已不用**，因为图传模块没有内存卡卡槽，图库改成读手机相册

## 编译

```bash
open XJYGround.xcodeproj
# 模拟器：⌘⇧K 清缓存 → ⌘B → ⌘R
```

真机：Signing & Capabilities → Team 选自己的 Apple ID。模拟器不需要签名，`Capabilities for Signing` 那条黄色警告可无视。

## 工程结构

```
XJYGround/
├── AppDelegate.swift            UIWindow + 根控制器（无 Scene）
├── Theme.swift                  配色 / 字体 / 资源加载
├── Widgets.swift                胶囊按钮、滑动确认、刻度带
├── AttitudeBallUIView.swift     姿态球（CoreGraphics 绘制）
├── FlyViewController.swift      飞行主界面（DJI Fly 风格：XJY 顶栏 / 左侧起飞·返航 / 右侧变焦·快门 / 底部大字遥测）
├── AircraftStatusViewController.swift  点「飞机状态」弹出的全字段详情面板
├── PhotoGalleryViewController.swift  图库 = 手机相册（Photos 权限 + 网格缩略图 + 大图预览）
├── SettingsViewController.swift 设置面板
├── BingMiniMapView.swift        小地图（Bing 瓦片 + 航迹 + 缩放）
├── Models.swift                 Telemetry / ImuSample / EspLinkStats 数据模型
├── Prefs.swift                  偏好设置（UserDefaults）
├── MavlinkParser.swift          MAVLink v1/v2 解析（NUS 原始流）
├── EspTelemetryParser.swift     ESP32 JSON 结构化遥测：拼包 + 字段映射（7A1E0002）
├── SocketSupport.swift          UDP 收图传 / TCP 客户端（FYD 5252/2222） / 地址与错误码工具
├── TelemetryReceiver.swift      遥测接收（只走 BLE：MavlinkParser + EspTelemetryParser 合并）
├── VideoReceiver.swift          FYD 图传：UDP 收帧 + 拼 JPEG
├── FydControl.swift             FYD 控制通道（TCP 5252 握手/心跳 + 2222 CTP）
├── BleLink.swift                蓝牙 BLE（CoreBluetooth：NUS + JSON 双服务）遥测链路
└── SoundFX.swift                音效 / 语音播报
```

`固件/ESP32_MAVLink_BLE/ESP32_MAVLink_BLE.ino` 是同学写的 ESP32 固件（原样收录，不由本工程编译）。

`XJYGround.xcodeproj/project.pbxproj` 由 `tools/gen_pbxproj.py` 生成：增删 `XJYGround/*.swift`
或 `Resources/*` 之后重跑一次即可（脚本会重新扫描文件并写回工程）。

`tools/_history/` 是历史补丁脚本（横屏、地图缩放、GoPro、MAVLink TCP 等按步骤落地的记录），仅作追溯用，不参与编译。

## 固件对接

- 遥测固件：同学写的 [`固件/ESP32_MAVLink_BLE/ESP32_MAVLink_BLE.ino`](固件/ESP32_MAVLink_BLE/ESP32_MAVLink_BLE.ino)（飞控 UART2 57600 → BLE，NUS + JSON 双服务），
  App 侧对接说明见 [`蓝牙遥测对接说明.md`](蓝牙遥测对接说明.md)
- 图传：自研 FYD（协议见 [`FYD图传协议分析.md`](FYD图传协议分析.md)）
- 历史文档 [`F1Link固件对接说明.md`](F1Link固件对接说明.md) 记的是早期「ESP32 中继 + GoPro」方案（已从 App 删除）

## 已知限制（如实记录）

- **没有实机飞行验证**，只保证能编译、能起界面、图传能出画面
- 新版握手流程是照 APK 逻辑改的，**还没有在真板子上实测握手成功率**（板子指示灯闪 = 握上，常亮 = 没握上）
- 小地图瓦片来自 Bing，首次加载需要联网
- 新版界面是纯代码布局，**本机没有 Xcode，只做了 tree-sitter 语法自检（19 个 .swift 全过），未在 Xcode / 真机上编译**
- 蓝牙 JSON 遥测按 `ESP32_MAVLink_BLE.ino` 的字段表写的，**还没上真机收过包**；设置 → 通用 → 蓝牙遥测的状态文字会显示订上了哪些通道
- 数码变焦 1X/2X/4X 是软件中心裁切图传 JPEG，不是相机光学变焦（APK 里未见变焦指令）
- 图库读的是**手机相册**（系统相册里有什么就显示什么，最多最近 120 张）；快门截图靠系统 `UIImageWriteToSavedPhotosAlbum` 存相册，模拟器/没相册权限时会 toast 报错
- 快门截的是 App 内当前图传帧（含数码变焦裁切），不是系统截屏，不含 HUD 文字

## 踩过的坑（留档）

- `CGContext` 是 C API：只能 `saveGState()` / `restoreGState()`，没有 `setTransform`
- Swift 5.1 尾随闭包只匹配**最后一个**参数：`action` 必须放参数表末尾
- 局部变量别和实例方法同名（`start` → `'(String) -> ()' is not convertible to 'Bool'`）
- NAL 切分时下一个 NAL 的起始码前缀不属于当前 NAL，否则 slice 尾部多一字节脏数据
- **新加的全屏视频层/网页层必须设 frame**：`goproView` 曾一直是 `.zero`，导致"有声无画"

## 历史笔记：图传走 WiFi、遥测走 BLE 的早期设想（已被同学的 `ESP32_MAVLink_BLE.ino` 定稿取代，见上）

**要解决的问题**：ESP32 只有一套 2.4G 射频，同一时刻只能守一个信道。
只要它既要连相机（STA）、又要给手机开热点（AP），画面就得从 ESP32 中转，
延迟和码率都被它拖一遍——这是目前中继画面不够流畅的根源。

**关键前提**：手机的 WiFi 和蓝牙是**两个独立的射频**，可以各连一个设备。
所以完全可以「WiFi 连相机看画面、BLE 连另一块板收遥测」，两边互不抢信道。

### v1（推荐先做，手机端代码已完成）：一块 ESP32 就够

```
相机 HERO3 ──WiFi(10.5.5.x)──> 手机        ← 画面直连相机，不经任何中转
飞控 UART ──> ESP32(BLE) ─────────────> 手机   ← 遥测单独走蓝牙
```

- 机上那块 ESP32 只需做两件事：MSP → MAVLink、MAVLink 字节流塞进 BLE。
  现成的 `F1Link.ino` 里 MSP 轮询和 MAVLink 编码部分**整段可复用**，删掉视频与 AP 部分即可。
- 省钱省一块板，少一个供电和一处故障点。

### v2（要远距离时）：双 ESP32 中继

```
飞控 ──UART──> ESP32-A ──WiFi──> ESP32-B ──BLE──> 手机
              (机上)             (地面/手持)
```

A 开热点或 ESP-NOW 把遥测发到地面，B 收到后转成 BLE 给手机。
WiFi 那一跳负责距离，BLE 这一跳只负责进手机。

### 能拉多远（现实预期，别按厂商标称算）

| 方案 | 芯片 | 遥测可靠距离（开阔、无遮挡） |
|---|---|---|
| BLE 4.2 默认 | ESP32 经典款 | 20–50 m，勉强到 100 m |
| BLE 5 Coded PHY（S=8） | ESP32-C3 / S3 | 200–400 m，速率降到 ~125 kbps 原始 |
| WiFi + BLE 中继 | 两块经典 ESP32 | WiFi 一跳 100 m+，等于把距离交给 WiFi |

遥测一秒钟只需 **2–5 KB/s**，Coded PHY 的 ~15 KB/s 原始带宽完全够——
**「低速率换距离」在遥测场景里是白赚的**。

### 为什么不是「C to Lightning 线」

原设想是 B 走 USB 线进手机，理由是"只往外发数据、不走双向，所以不用 MFi"。
这个前提不成立：**MFi 管的是「能不能被 iOS 认成合法配件」，跟数据方向无关**。

- iOS 对外部配件的串口 / 原始 USB 数据只通过 `ExternalAccessory`（即 iAP2，必须 MFi 认证芯片与协议串）。
- 第三方 App 拿不到任意 USB 串口，也不允许申请 USB 主机权限。
- 例外只有系统自带驱动的少数设备类别（U 盘、键盘、音频、相机、特定芯片的 USB 网卡）。
- ESP32（经典款）**没有 USB OTG**，物理上当不了 USB 设备；ESP32-S3 有 OTG，
  但要让 iOS 认成网卡需要 CDC-ECM 且 iOS 侧支持不确定，属于不可靠的赌。

结论：**这条路要花 MFi 认证费 + 认证芯片、还要改硬件，现阶段不划算。**

### BLE 方案的落地细节

- iOS 侧：原生 `CoreBluetooth`，**不需要 MFi**，iOS 13 即可用；新增 `BleTelemetryReceiver`
  （GATT 连接 + 订阅通知 + 复用现有 `MavlinkParser`），设置里「遥测方式」多一项 `BLE`。
- ESP32 侧：Arduino `BLEDevice` 或 NimBLE，建一个类似 NUS 的收发特征值，把 MAVLink 字节流直接灌进去。
- 已知限制：ESP32 单射频分时，WiFi 与 BLE 共存时双方吞吐都会降（遥测无妨，别指望同时跑视频）；
  手机锁屏/切后台后 BLE 通知可能停，飞的时候保持 App 在前台。
