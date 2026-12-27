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
- 遥测：MAVLink v1/v2，UDP 监听 `14550`（指令同端口回发）或 TCP 主动连（SITL 常用 `5760`）
  已解析 HEARTBEAT / SYS_STATUS / GPS_RAW_INT / GLOBAL_POSITION_INT / ATTITUDE / VFR_HUD / RC_CHANNELS / BATTERY_STATUS / STATUSTEXT（固件事件弹进 HUD）
  兼容 MAVLink v2 的 payload 尾部零截断（按消息标准长度补零，否则 yawspeed=0 的 ATTITUDE 会被整条丢掉）
  每秒主动发一次地面站心跳（sysid 255 / compid 190）：既是标准 MAVLink 行为，也让 F1Link 固件「学到手机 IP」
  可下发 NAV_RETURN_TO_LAUNCH / NAV_TAKEOFF / PARAM_REQUEST_READ / PARAM_SET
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

## 下一步架构设想：两条链路分开（双 ESP32 + BLE）

**要解决的问题**：ESP32 只有一套 2.4G 射频，同一时刻只能守一个信道。
只要它既要连相机（STA）、又要给手机开热点（AP），画面就得从 ESP32 中转，
延迟和码率都要被它拖一遍——这也是目前中继画面不够流畅的根源。

**思路**：把「图传」和「遥测」彻底拆成两条互不相干的链路。

```
相机 HERO3 ──WiFi(10.5.5.x)──> 手机        ← 手机直连相机，画面不经任何中转
飞控 UART ──> ESP32-A ──WiFi──> ESP32-B ──BLE──> 手机   ← 遥测单独一条
             (机上)              (地面)
```

- **ESP32-A（机上）**：接飞控 UART，跑 MSP → MAVLink，开热点或走 ESP-NOW 把遥测发出去。
- **ESP32-B（地面）**：STA 连 A，把遥测转成 BLE 的 GATT 数据流。
- **手机**：只连相机 WiFi 拿画面，遥测从 BLE 收，两条链路完全不抢信道。

### 为什么不是「C to Lightning 线」

原设想是 B 走 USB 线进手机，理由是"只往外发数据、不走双向，所以不用 MFi"。
这个前提不成立：**MFi 管的是「能不能被 iOS 认成合法配件」，跟数据方向无关**。

- iOS 对外部配件的串口 / 原始 USB 数据只通过 `ExternalAccessory`（即 iAP2，必须 MFi 认证芯片与协议串）。
- 第三方 App 拿不到任意 USB 串口，也不允许申请 USB 主机权限。
- 例外只有系统自带驱动的少数设备类别（U 盘、键盘、音频、相机、特定芯片的 USB 网卡）。
- ESP32（经典款）**没有 USB OTG**，物理上当不了 USB 设备；ESP32-S3 有 OTG，
  但要让 iOS 认成网卡需要 CDC-ECM 且 iOS 侧支持不确定，属于不可靠的赌。

结论：**这条路要花 MFi 认证费 + 认证芯片，且要改硬件，现阶段不划算。**

### 替代方案：BLE（推荐）

- iOS 原生 `CoreBluetooth`，**不需要 MFi**，iOS 13 直接可用。
- 带宽：MAVLink 遥测按 ATTITUDE 10Hz、其余 1–4Hz 算，约 **2–5 KB/s**；
  BLE 4.2 实测 5–10 KB/s，够用（大文件、图传不行，但遥测只需要小包）。
- ESP32 侧：NimBLE 或 Arduino `BLEDevice` 建一个类似 NUS 的收发特征值，直接把 MAVLink 字节流塞进去。
- 地面站侧改动：加一个 `BleTelemetryReceiver`（GATT 连接 + 通知订阅 + 同一套 `MavlinkParser`），
  设置里「遥测方式」增加一项 `BLE`，与现有 UDP/TCP 并列。**这部分随时可以写。**

### 要注意的限制（先说清楚，别到时候骂）

1. **ESP32 单射频分时**：WiFi STA 和 BLE 共存时两边吞吐都会降，遥测没问题，别指望同时跑视频。
2. **BLE 距离 10–30 米**：B 拿在手里、人在飞手位就没问题；别指望它当远距离链路。
3. 手机同时开着相机 WiFi + BLE 是允许的（不同射频），这才是这套方案能成立的关键。
4. 若最后还是想"一根线"，唯一现实路径是 Lightning/USB-C 转 **USB 网卡**（AX88179 那类系统自带驱动的芯片），
   但 ESP32 变不成网卡设备，这条路要换成带以太网的板子（如 ESP32 + LAN8720，或树莓派）。
