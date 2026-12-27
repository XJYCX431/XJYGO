# F1Link 固件 ↔ 地面站 对接说明

这份文档对应用户同学写的 `F1Link.ino`（ESP32：F1 飞控 MSP → MAVLink，GoPro HERO3 → MPEG-TS），
以及地面站 App 为此做的改动。**结论先行：固件的对外接口与地面站原有协议不冲突，但视频那一路
不是 HLS，而是「MPEG-TS over UDP」，所以 App 新增了一个 UDP 图传内核。**

---

## 一、固件到底做了什么

### 1. 网络拓扑（双角色，一个射频）

```
        ┌──────────── ESP32 ────────────┐
飞控 F1 ─┤ UART2 115200  MSP  ──> MSP 客户端  │
        │                              │
相机 HERO3 ┤ STA 连 10.5.5.9 拉 m3u8 ──> TS 归一化 │
        └──────────────┬───────────────┘
                       │ AP：SSID F1-GS / 密码 f1ground / 默认 192.168.4.1
                    手机（本 App）
```

- ESP32 先用 **STA** 连相机热点（`GOPRO_SSID` / `GOPRO_PASS`，默认 `HERO3` / `goprohero`），
  连上后再开 **AP**，并且把 AP 信道强行设成相机当前信道（`WIFI_AP_CHANNEL 0` 时自动跟随）。
  这一点很关键：单射频要同时当 STA 和 AP，信道不一致就会互相打断。
- 手机连的是 **F1-GS 热点**，不是相机热点。所以 App 里「GoPro 直连」那一套（连相机 10.5.5.9）
  在这条链路里不成立，必须切到「ESP32 中继」。

### 2. 遥测：MSP → MAVLink v2 → UDP 14550

- 从 MSP 轮询（`MSP_POLL_HZ 12`）拿到姿态/电压/电流/GPS/模式/RC 等，转成 9 种 MAVLink 消息发出去：
  `HEARTBEAT(0)`、`SYS_STATUS(1)`、`GPS_RAW_INT(24)`、`RAW_IMU(27)`、`ATTITUDE(30)`、
  `GLOBAL_POSITION_INT(33)`、`VFR_HUD(74)`、`BATTERY_STATUS(147)`、`STATUSTEXT(253)`。
- 帧是 **MAVLink v2（0xFD）**，`MavLinkOut::send` 默认 `trim=true`：
  **把 payload 尾部的连续 0 截掉**。这是最容易踩的坑（见第二节）。
- 发往手机的 **14550**（`QGC_UDP_PORT`），实际是「发给学到的那台手机的 14550 端口」。

### 3. 手机 IP 是怎么「学到」的

`Net::loop()` 在 14550 上 `parsePacket()`，任何人往这个端口发过包，它就把来源 IP 学下来
（只认 `192.168.4.x` 网段）。学不到时退化成往 `192.168.4.255` 广播。

→ **地面站必须主动发一次包**，否则只能赌广播能不能收到。App 的改法是：遥测一开，
每秒发一次标准 MAVLink 地面站心跳（`HEARTBEAT`，sysid 255 / compid 190），
既能让固件学到 IP，也是合法的 MAVLink 行为。

### 4. 视频：HLS 拉流 → 重封装成 MPEG-TS → UDP 5600

- ESP32 自己 HTTP 拉 `/live/amba.m3u8`（`GOPRO_IP:8080`），逐个下载 `amba_hls-N.ts`。
- `TsNormalizer` 做三件事：`TS_FIX_CONTINUITY 1` 修正连续计数器、`TS_DROP_NULL_PACKETS 1`
  丢掉 PID 0x1FFF 空包、解析 PAT/PMT 只为取 PID（**不改内容，PAT/PMT 原样转发**）。
- `VideoPump` 按 **7 个 TS 包 = 1316 字节** 组一个 UDP 包（`TS_PACKETS_PER_DATAGRAM 7`），
  发到手机 **5600**（`VIDEO_UDP_PORT`）。不足 1316 的尾巴会 flush 成一个小包。
- 可选 `USE_MUX 1`：遥测+视频都塞进 `5601`，4 字节包头 `0xAB, type, len_lo, len_hi`
  （type 0 = MAVLink，1 = MPEG-TS）。**默认 0，App 的默认接法也是 0。**

### 5. 固件没有的东西（重要，别假设有）

- **不收 MAVLink 指令**：没有 `COMMAND_LONG` / `MISSION` 解析，手机发 ARM/TAKEOFF/RTL 一律被当成
  「一个 UDP 包」读掉，不会转给飞控。
- 没有控制通道（老版本 ESP32 固件那套 TCP 5252/2222 在这里不存在）。
- 音频不转（只转视频轨，AAC 数据在 TS 里但 App 不解）。

---

## 二、为此改的地面站代码

| 文件 | 改动 |
|---|---|
| `TSDemuxer.swift` | **新增**。把原来写死在 `GoproHLSPlayer` 里的 TS 解封装抽出来：PAT/PMT/PES → H.264 Annex-B → AVCC → CMSampleBuffer。两种输入共用。 |
| `F1LinkVideoView.swift` | **新增**。监听 UDP 端口（默认 5600），把每个数据报喂给 `TSDemuxer`，`AVSampleBufferDisplayLayer` 硬解上屏；带每秒统计（包数/速率/分辨率/fps/PID）和「3 秒没包」的排查提示。 |
| `GoproHLSPlayer.swift` | 改为调用 `TSDemuxer`，自己的解封装代码删掉，只留 m3u8 拉清单 / 分片下载 / 追帧策略。 |
| `MavlinkParser.swift` | ① 新增 `gcsHeartbeat()`（地面站心跳，CRC_EXTRA 50，v1 帧）；② **按消息补零**：v2 的 payload 截断会让 `ATTITUDE`（yawspeed=0）只剩 16 字节、`GLOBAL_POSITION_INT`（hdg=0）只剩 26 字节，长度检查一过不去整条消息就丢；③ 新增 `STATUSTEXT(253)` 解析。 |
| `TelemetryReceiver.swift` | 遥测一开就每秒发一次心跳，发往「中继地址」和当前网段的 `.255` 广播（带 `SO_BROADCAST`），让固件学到手机 IP。 |
| `Prefs.swift` | 新增 `relayPort`（默认 5600）；`videoSource` 增加取值 `2 = ESP32 中继`。 |
| `SettingsViewController.swift` | 图传来源改成三段（自研 FYD / GoPro 直连 / ESP32 中继），新增「中继图传 UDP 端口」输入框，更新接法说明。 |
| `FlyViewController.swift` | 新增 `relayView` 图层并纳入三选一互斥切换；中继模式下 **起飞/返航按钮置灰且拦截**（固件不收指令，不做假控件）；`STATUSTEXT` 变化时在 HUD 弹「固件：CAM: xxx」。 |

---

## 三、踩点与验证

- 用真实分片 `amba_hls-4.ts`（184 个 TS 包）跑过一遍解封装逻辑：
  整片模式解出 **8 个访问单元**（关键帧 NAL 序列 `AUD,SPS,PPS,SEI,IDR`，其余 `AUD,SEI,slice`），
  且每个 NAL 末尾没有多余 `0x00/0x01` 脏字节。
- 按 1316 字节 UDP 数据报切分喂入，解出 7 个 + 1 个待发（片尾帧要等下一片的 PUSI 收尾，正常）。
- **不能**在每个 UDP 数据报后 flush：一帧 IDR 有 13989 字节 ≈ 10 个数据报，中途 flush 会把帧切两半，
  后半段没有 PES 头，直接丢帧。所以 `TSDemuxer.feed(_:flushAtEnd:)` 只让 HLS 分片 flush。

**未验证部分（如实标注）**：这套中继链路还没有实机跑过——固件那边还在编译。
App 侧只做了语法自检和用真实 TS 样本的离线验证。

---

## 四、手机上怎么用

1. 相机开 WiFi 模式（GoPro App 模式），记下 SSID，填进固件 `GOPRO_SSID`。
2. ESP32 上电，串口日志确认两行：`相机已连上, 本机 IP=10.5.5.9 ...`、`手机热点: F1-GS / f1ground IP=192.168.4.1`。
3. 手机连 **F1-GS**（密码 `f1ground`）。
4. App → 设置 → 图传来源选 **ESP32 中继**，中继端口 `5600`，中继地址 `192.168.4.1`，点「应用并连接」。
5. 正常表现：几秒内先出画面（左上角诊断面板会写 `视频 PID 0x1011`、`解出 H.264 320x240`），
   每秒统计开始跳；遥测栏出姿态/电压；固件状态变化时 HUD 弹 `固件：CAM: ...`。

## 五、遥测「能连上但读不出数据」怎么查

App 的 HUD 底部状态行现在会直接写三种情况，一眼就能分清故障在哪一层：

| 状态行 | 含义 | 下一步 |
|---|---|---|
| `遥测 -- 0 包` | 14550 上一个 UDP 包都没收到 | 网络层：手机是否在 `192.168.4.x`；固件串口有没有 `学到手机 IP`；`MSP ok=` 是否为 0 |
| `遥测 -- N 包 0 帧` | 收到数据但不是 MAVLink | 端口/协议不对（比如填成了 5600，或固件开了 `USE_MUX`） |
| `遥测 -- N 帧 · msgX` | 帧收到了，消息号对不上 | `msgX` 直接告诉你固件在发什么，对照第一节的 9 种消息 |
| `遥测 ✓` | 正常 | — |

另外两个已经修掉的坑：

1. **TCP 卡死**：设置里如果之前选了「TCP 连接」，而 F1Link 只开 UDP，App 会一直连不上、也不监听，表现就是"连上了但没数据"。
   现在 TCP 一次都没连上就自动退回 UDP 监听 14550，并在状态里写明原因。
2. **心跳目标**：地面站心跳除了发给你填的中继地址，也会固定往 `192.168.4.1` 和本网段 `.255` 各发一份，
   免得中继地址还留着 GoPro 时代的 `10.5.5.9`，导致固件永远学不到手机 IP。

排错顺序：
- **3 秒没收到视频包** → 手机是不是还连着相机热点？固件串口有没有 `学到手机 IP`？
- **有包但不出画面** → 看诊断面板的 `视频 PID`：一直是 `-` 说明 PAT/PMT 没进来（固件刚起播时会重复发）。
- **遥测不动** → 固件串口 `MSP ok=` 是不是 0；UART2 的 RX/TX 是不是接反了（16/17）。
