# XJY 地面站 · iOS

> ## ⚠️ 当前状态：存在 Bug（2026-12-27）
>
> **图传能出画面，遥测读不出来。**
>
> - ✅ 图传：GoPro HLS / ESP32 中继 MPEG-TS 都能显示画面
> - ❌ 姿态（roll / pitch / yaw）、电压、电量、GPS、地速、高度：全部空值
> - ❌ **MAVLink 数据读不出来**：手机连上中继，但收不到或解析不了遥测
>
> 根因未定位，正在排查。HUD 底部自检会显示 `遥测 -- 0 包` / `N 包 0 帧` / `N 帧 · msgX`。
> 归档时请按"未完成"对待，别当成品。
>
> **2026-12-27 新增**：遥测链路已增加第三条路——**蓝牙 BLE**（`BleLink.swift`，走 CoreBluetooth，
> 不需要 MFi）。设计目标是手机 WiFi 专心连图传相机、遥测走蓝牙，从而绕开 ESP32 单射频的老问题。
> 代码已就位、**尚未在真机 + 固件上联调通过**，因此仍按"未完成"对待。

XJY 创新工作室自研无人机地面站的 iOS 端（配套 NAZE/F1 飞控 + 自研 FYD 图传 + GoPro HERO3 HLS 图传）。

- 目标环境：Xcode 11.3（iOS 13.3 SDK / Swift 5.1），界面层 UIKit
- 免签名可在模拟器跑；真机用 Personal Team

## 功能

- 图传
  - 自研 FYD 协议：视频 UDP `5555`（HN）/ `2224`（杰理），控制 TCP `5252` / `2222`（握手、拍照、录像、切镜头）
  - GoPro HERO3 HLS：`http://10.5.5.9:8080/live/amba.m3u8`，两种播放内核
    - **自解 H.264**：自己拉 m3u8 → 拆 ts → 只取 H.264 视频 PID → AVSampleBufferDisplayLayer 硬解（音频整段丢弃）
    - **网页内核**：WKWebView 里用 `<video>` 播，等同 Safari
  - ESP32 中继（对应 `F1Link.ino`）：手机连 ESP32 的 `F1-GS` 热点，收它转发的 MPEG-TS，UDP `5600`（端口可改）
    - 手机侧只监听 UDP，不拉 m3u8；解封装复用 `TSDemuxer`，直接硬解上屏
    - 该模式下起飞/返航按钮置灰：F1Link 固件只转发遥测，不解析 MAVLink 指令，不做假控件
- 遥测：MAVLink v1/v2，三条链路任选（设置 → 遥测链路）
  - **UDP 监听** `14550`（指令同端口回发，QGC 标准）
  - **TCP 主动连**（SITL / mavlink-router 常用 `5760`）
  - **蓝牙 BLE**：`BleLink` 用 CoreBluetooth 连接 ESP32 的 GATT 服务（NUS 兼容，
    服务 `6E400001…`、notify `6E400003…`、write `6E400002…`），把 MAVLink 字节流收进来，
    同一个 `MavlinkParser` 解析；断线 2 秒自动重连，每秒向板子写一次地面站心跳。
    固件侧要求见 [`蓝牙遥测对接说明.md`](蓝牙遥测对接说明.md)
  已解析 HEARTBEAT / SYS_STATUS / GPS_RAW_INT / GLOBAL_POSITION_INT / ATTITUDE / VFR_HUD / RC_CHANNELS / BATTERY_STATUS / STATUSTEXT（固件事件弹进 HUD）
  兼容 MAVLink v2 的 payload 尾部零截断（按消息标准长度补零，否则 yawspeed=0 的 ATTITUDE 会被整条丢掉）
  每秒主动发一次地面站心跳（sysid 255 / compid 190）：既是标准 MAVLink 行为，也让 F1Link 固件「学到手机 IP」
  可下发 NAV_RETURN_TO_LAUNCH / NAV_TAKEOFF / PARAM_REQUEST_READ / PARAM_SET
  已解析 NAMED_VALUE_FLOAT(251)：固件用 `wl_rssi` / `wl_loss` 上报「机上↔地面」那一跳的链路质量
- 双链路信号显示（蓝牙模式）：顶栏下方一行 `蓝牙 ▮▮▮▯▯ -62dBm  空链 ▮▮▮▮▯ -55dBm`
  - 蓝牙那一段是 iOS 自己 `readRSSI()` 读的，不需要固件配合
  - 空中那一段手机测不到，只能由地面板测了用 MAVLink 报上来；没报就显示 `--`，不编数字
  - 图传（相机 WiFi）那一段 iOS 拿不到 WiFi RSSI，用图传 fps / 码率 / 断流当健康度
- 界面：顶栏（模式 / 电量 / GPS / 遥控信号）、姿态球、高度与速度刻度带、Bing 小地图 + 航迹、
  右列按钮（设置 / 全屏地图 / 拍照 / 录像 / 切镜头 / 返航）、底部滑动起飞；横竖屏两套布局
- 地图：Bing 瓦片，双指缩放 / 双击放大 / ±与复位按钮，用户手动缩放后不再被遥测回调改回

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
├── FlyViewController.swift      飞行主界面（图传 + HUD + 底部动作区 + 布局）
├── SettingsViewController.swift 设置面板
├── BingMiniMapView.swift        小地图（Bing 瓦片 + 航迹 + 缩放）
├── Models.swift                 Telemetry 数据模型
├── Prefs.swift                  偏好设置（UserDefaults）
├── MavlinkParser.swift          MAVLink v1/v2 解析
├── SocketSupport.swift          UDP 监听 / TCP 客户端 / 地址与错误码工具
├── TelemetryReceiver.swift      遥测接收（UDP / TCP 双通道）
├── VideoReceiver.swift          FYD 图传：UDP 收帧 + 拼 JPEG
├── FydControl.swift             FYD 控制通道（TCP 握手 + 私有指令）
├── GoProVideoView.swift         GoPro 图层（双内核切换）
├── TSDemuxer.swift              MPEG-TS → H.264 解封装（HLS 与 UDP 中继共用）
├── GoproHLSPlayer.swift         自解 HLS：m3u8 → ts → TSDemuxer → 硬解
├── F1LinkVideoView.swift        ESP32 中继图传：UDP MPEG-TS + 统计 + 排查提示
└── SoundFX.swift                音效 / 语音播报
```

`XJYGround.xcodeproj/project.pbxproj` 由 `tools/gen_pbxproj.py` 生成：增删 `XJYGround/*.swift`
或 `Resources/*` 之后重跑一次即可（脚本会重新扫描文件并写回工程）。

`tools/_history/` 是历史补丁脚本（横屏、地图缩放、GoPro、MAVLink TCP 等按步骤落地的记录），仅作追溯用，不参与编译。

## 固件对接

配套固件 `F1Link.ino`（同学写的 ESP32 程序：F1 飞控 MSP → MAVLink，GoPro HERO3 → MPEG-TS）的
端口、帧格式、手机 IP 学习机制、以及 App 为此改了哪些文件，全部写在
[`F1Link固件对接说明.md`](F1Link固件对接说明.md)。

## 已知限制（如实记录）

- **没有实机飞行验证**，只保证能编译、能起界面、图传能出画面
- **ESP32 中继链路还没实机跑过**：固件仍在编译，App 侧只用真实 `amba_hls-4.ts` 做过离线解封装验证
- 中继模式下起飞/返航不可用（F1Link 固件没有 MAVLink 指令解析），按钮已置灰
- GoPro 自解内核**只有画面没有声音**：音频要另接 AudioConverter（该流音频是 AAC ADTS）
- GoPro HLS 延迟 1–3 秒，由相机侧分段决定，软件只能避免叠加延迟
- 相机热点（`10.5.5.x`）与 ESP32 热点（`192.168.4.x`）不同网段：连着相机 WiFi 时收不到遥测，App 会自动把遥测 TCP 退回 UDP 监听并提示原因
- 小地图瓦片来自 Bing，首次加载需要联网

## 踩过的坑（留档）

- `CGContext` 是 C API：只能 `saveGState()` / `restoreGState()`，没有 `setTransform`
- Swift 5.1 尾随闭包只匹配**最后一个**参数：`action` 必须放参数表末尾
- 局部变量别和实例方法同名（`start` → `'(String) -> ()' is not convertible to 'Bool'`）
- NAL 切分时下一个 NAL 的起始码前缀不属于当前 NAL，否则 slice 尾部多一字节脏数据
- **新加的全屏视频层/网页层必须设 frame**：`goproView` 曾一直是 `.zero`，导致"有声无画"

## 下一步架构设想：图传走 WiFi、遥测走 BLE（两条链路分开）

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
