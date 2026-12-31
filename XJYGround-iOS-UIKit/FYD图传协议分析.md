# FYD 玩具机 WiFi 图传协议（从 FYD-Viewer.exe / FYD-QGC-Bridge.exe 反编译整理）

设备默认 WiFi 热点，设备 IP：`192.168.1.1`。有两个方案/固件分支，查看器自动探测：

| 模式 | 视频端口 | 控制端口 | 备注 |
|---|---|---|---|
| HN 模式 | 本机监听 UDP 5555 | TCP 5252 | 9 字节头分片 JPEG，TCP 有加密握手 |
| 杰理 JL 模式 | 本机监听 UDP 2224 | TCP 2222 (CTP ASCII) | 2+13 字节头分片 JPEG，打开流需 CTP 命令 |

两个 UDP 端口都只是在本机 bind 监听，设备直接推流过来；不需要主动向视频端口发请求。

## 1. HN 模式：UDP 5555

每个 UDP 包：
```
[0]    = 0x03         视频包类型
[1]    = ?            未用/保留
[2]    = frameId      帧号（8 bit，回绕）
[3]    = seq          分片序号（从 0 开始）
[4]    = total        总包数（N；seq 到 N-1 时拼完一帧）
[5..8] = ?            未用（4 字节）
[9..]  = JPEG 数据分片（长度 = 包长 - 9）
```
拼帧：按 frameId + seq 顺序拼接，seq==0 开始新帧，`seq+1 == total` 完成；整帧就是一张 JPEG（最大 600000 字节）。

其他包：`[0]==4` 音频（payload 从偏移 1 或 3 起，暂不需要）；`[0]==102 && [1]==62` 状态包。

## 2. 杰理 JL 模式：UDP 2224

一个 UDP 报文里可能连续装多条记录：
```
u16le  payloadLen        // 注意：payload 长度
u32le  fid               // 帧号，递增
u32le  total             // 整帧 JPEG 总字节数（0 表示未知/丢弃）
u32le  off               // 本分片在整帧中的偏移
u8     typeRaw           // type = typeRaw & 0x7F
                         // 1=音频, 3=拍照, 2/4/5/6/7=视频, 0x80 可能表示尾包
u8[payloadLen] payload   // JPEG 分片
```
拼帧：`total` 就是整帧长度；把分片按 `off` 拷进帧缓冲，累计字节数达到 `total` 就得到完整 JPEG。最大 204800 字节。

## 3. HN 控制通道：TCP 5252

连接后立即发 4 字节固定命令（十六进制）：
```
cmd8  = 01 01 02 10      cmd10 = 02 01 03 20
```
约 500ms 后发：
```
cmd2  = 09 01 C0 90      cmd7  = 05 01 C0 50
cmd13 = 0F 01 AF F0      cmd16 = 0D 01 D0 D0
cmd23 = 1B 01 C0 B1 + "TIME yyyy-MM-dd HH:mm:ss"（ASCII 文本）
```
约 2000ms 后开始握手，失败每 5s 重试：
```
握手请求 14 字节：14 01 C0 41 + HnCipher.Encrypt(rand[10])
期望回显 14 字节：14 01 C0 41 + rand[10]（明文）
```
HnCipher（加密/解密都是同长度字节数组）：
```
Encrypt: out[n-1]=in[n-1]; for i=n-2..0:
  t = (((in[i] ^ out[i+1]) + out[i+1]) & 0xFF) ^ 0x8A
  out[i] = (t + 60) & 0xFF
Decrypt: out[n-1]=in[n-1]; for i=n-2..0:
  t = (((in[i] - 60) & 0xFF) ^ 0x8A)
  t = (t - in[i+1]) & 0xFF
  out[i] = t ^ in[i+1]
```
握手成功后每 1s 发心跳：`cmd14 = 0E 01 AF E0`。

设备事件：4 字节 `[类型, 参数, 0xC0, 0x??]`；连接后还会收到 `0x0A` 开头的 WiFi 版本 ASCII 字符串（最多 24 字节，以空/非可打印结束），以及 `[28, 电量%, power*4/50, ?]` 电量事件、`[13, sizeMode, 0xD0, 0xD0]` 分辨率等。

常用命令（4 字节十六进制）：
```
拍照       cmd4  = 07 01 C0 70
开始录像   cmd5  = 08 01 C0 80
停止录像   cmd6  = 08 00 C0 80
切换分辨率 cmd1/2= 0B B4 C0 B0 / 0B 01 C0 B0，另发 cmd16(0D 01 D0 D0)，再发 cmd17=[13, sizeMode, 14, 31]
切换前后镜头 cmd26 = 23 00 C0 32
语音开/关  cmd19/20 = 15 01 C0 51 / 15 00 C0 51
校准确认   cmd21 = 1A 01 C0 A1
断开       cmd24 = 1B 00 C0 B1
```

## 4. 杰理控制通道：TCP 2222（CTP ASCII）

报文格式全部是 ASCII：
```
CTP:<id:4位> <cmd:4位> <data长度:4位> <data>
```
如：`CTP:0001 0029 0006 0 null`（注意长度是 data 的字符数）。
设备回包同样以 `CTP:` 开头，4 位命令 + 4 位长度 + data。

连接后立即发：
```
CTP:0001 0029 0006 0 null     // 连接确认
CTP:0001 0005 0000            // 查 SSID
CTP:0001 0011 0000            // 查 TF 卡状态
CTP:0001 0026 0000            // 查 UUID
CTP:0001 0050 0003 5 1        // 打开视频流，档位 1（1=标清640，2=高清）
```
每 5 秒心跳：`CTP:9999 9993 0000 `（注意末尾有空格）。

其他命令：
```
切换模式/拍摄模式 CTP:0001 0001 0001 1  (或 0 / 2)
拍照              CTP:0001 0013 0001 1
开始录像          CTP:0001 0014 0001 1
停止录像          CTP:0001 0015 0001 1
```
回包 `0050` 的 data 类似 `state ... width height ... support720`，可用于取分辨率/支持 720P。

## 5. 可选飞行控制：UDP 5013（默认关闭，拆桨前别开）

HN 模式 13 字节：
```
[0]=102, [1]=ail, [2]=ele, [3]=thr, [4]=rudd, [5]=buttons,
[6]=ail^ele^thr^rudd^buttons,
[7]=0, [8]=0, [9]=duoji, [10]=0, [11]=0, [12]=136
```
杰理模式是 ASCII 字符串：`66 %02x %02x %02x %02x %02x %02x 99 66 00 01`。摇杆值 0..255，中位 128。查看器每 60ms 发一包。demo 可以先不做控制。

## 6. iOS demo 实现要点

- 设备 IP 默认 `192.168.1.1`；iPhone 先连无人机 WiFi。
- Info.plist 需要 `NSLocalNetworkUsageDescription`，否则 iOS 14+ 本地网络 UDP/TCP 会被拦。
- 自动模式同时监听 UDP 5555 和 2224，哪个先收到完整 JPEG 就用哪个模式；同时后台连接 TCP 5252 做 HN 握手心跳；收到 HN 帧后不连 CTP；收到 JL 帧后连 TCP 2222 CTP 并打开视频流。
- 视频显示：直接用 `UIImage(data: jpegData)` / SwiftUI `Image(uiImage:)` 显示，不需要转码。
- 注意：若无人机把图传包发到 `255.255.255.255` 广播地址，iOS 可能需要 multicast  entitlement（`com.apple.developer.networking.multicast`）；自签名/TrollStore 若没这个权限，先测试能否直接收到单播包，收不到的话用 ESP32 做 UDP 到 TCP/单播中继即可绕过。
- 可先不做 5013 摇杆控制；拍照/录像/切换镜头/分辨率用上面的 TCP 命令实现。

## 7. APK 逆向复核（FYD-UAV-V127.apk）

2026-12-28 用 jadx 反编译 `FYD-UAV-V127.apk`（入口 `com.ihunuo.hnmjpeg.device.HnDevice` / `socket.HNTCP`，
杰理侧为 `CTP` 命令表，图库为 `com.hsn.hn_photovideo_ftp.ftp.FTP`），与 1–4 节完全对得上，并补到这些细节：

- **建链顺序（HN）**：TCP 5252 连上立刻发 `01 01 02 10`、`02 01 03 20`；500ms 后发
  `09 01 C0 90`、`TIME yyyy-MM-dd HH:mm:ss` 文本、`05 01 C0 50`、`0F 01 AF F0`、`0D 01 D0 D0`、`1B 01 C0 B1`；
  2000ms 后发握手；握手失败每 5s 重试（`jiaoyanTime=3` 次后 APK 直接退出），握手成功后每 1s 发 `0E 01 AF E0`。
- **握手解密方向**：设备回显 `14 01 C0 41 + rand 明文`，即手机发出的密文 rand 必须被设备解密——
  `HnCipher.Encrypt/Decrypt` 是一对互逆的整段变换（密钥 0x8A 与 60），和解包出的 `Cipher.java` 逐行一致。
- **HN 事件**（4 字节 `[type, param, 0xC0, 0x??]`）：`[14,1,0xAF,0xE0]` 心跳回包、`[6,x,0xC0,0x60]` TF 卡、
  `[13,sizeMode,0xD0,0xD0]` 分辨率、`[10,…]` WiFi 版本 ASCII、`[16,1]` WiFi 占用、`[28,电量%,功率*4/50,…]` 相机电量、
  `[35,0,0xC0,0x32]` 切镜头回包、`[38,droneType]`、`[40,x]` 双摄。
- **预览**：手机 UDP 监听 5555（HN）/ 2224（杰理），设备主动推分片 JPEG，与第 1、2 节头部布局一致。
- **图库（新增）**：FTP 服务器 `192.168.1.1:21`，用户名 `FTPX`，密码 `12345678`；
  `listFiles()` 列根目录，`downloadSingleFile(name)` 取单个文件。iOS 侧对应 `FTPClient.swift` + `GalleryViewController.swift`
  （PASV 被动模式，NLST 列名，RETR 下载到内存预览）。
- **没有找到变焦相关指令**：APK 里只有分辨率/镜头切换，所以界面上的 `1X/2X/4X` 做成软件中心裁切
  （`FlyViewController.zoomed(_:zoom:)`），不影响相机端。

## 8. 握手时序（按 HNTCP.java / HnDevice.java 逐行核对）

APK 里 HN 的 TCP 5252 由两个类配合：`HnDevice` 负责“什么时候发哪条”，`HNTCP` 负责“怎么发、收到怎么判”。

### 8.1 写队列：每条命令之间 50ms

- 所有指令都进 `HNTCP.sendBufQueue`，由 `writeThread` 一条一条 `write()`，每写一条 `Thread.sleep(50L)`；
  队列空时线程 `wait()`，来新命令再唤醒。
- 也就是说 **2 / TIME / 7 / 13 / 16 / 23 是分 6 个 TCP 写、间隔 50ms 发出去的**，不是一次性连发。
- 读回来：`read(byte[100])`，若首字节不是 `20`(0x14) 也不是 `10`(0x0A)，先按每 4 字节切一遍当事件解析，再整包解析一次。

### 8.2 建链时间线（相对 TCP connect）

| 时刻 | 动作 | 出处 |
|---|---|---|
| 0 | `createHNTCPSusscced(0)` → `send(8)=01 01 02 10`、`send(10)=02 01 03 20` | LauncherActivity / MainActivity 回调 |
| 每 1s（从 socket 存在起） | `send(14)=0E 01 AF E0` 心跳 | `HnDevice.runnableTCPHeartbeat` |
| +0.5s | `send(2)=09 01 C0 90`、`send(3)=TIME yyyy-MM-dd HH:mm:ss`（现拼）、`send(7)=05 01 C0 50`、`send(13)=0F 01 AF F0`、`send(16)=0D 01 D0 D0`、`send(23)=1B 01 C0 B1` | `HnDevice.sendFirstConnet()` 第一段 |
| +2.0s | 第 1 次握手 `send(18)` = `14 01 C0 41 + Cipher.Encrypt(rand[10])`（rand = `nextInt(255)` 即 0…254） | `sendFirstConnet()` 第二段 |
| +5.0s | 第 2 次握手（`jiaoYanTime` 3→2，先 `send(18)`，再 `postDelayed 5000`） | `HNTCP.jiaoYanRunnable` |
| +10.0s | 第 3 次握手（`jiaoYanTime` 2→1） | 同上 |
| +15.0s | `jiaoYanTime` 1→0 → `System.exit(0)`：进程结束、socket 断开，用户重开 App 重新走整条流程 | 同上 |

### 8.3 握手成功 / 失败的判定与后续

- 设备回显 14 字节 `14 01 C0 41 + rand 明文`，与 `rand_num_jiaoyan`（`[14,1,192,65] + rand 明文`）逐字节相等才算成功：
  `jiaoyanflag = true`，并回调 `createHNTCPSusscced(0)` —— 上层收到后**会再发一次 8、10**（`MainActivity.HNListener`、`LauncherActivity.HNListener` 都是这个实现）。
- 心跳回包 `0E 01 AF E0`（`[14,1,0xAF,0xE0]`）会把 `tcpReConnectFlag` 清 0；`HnDevice.runnableTcpReConnect` 每 1s 把它 +1（`isMjpeg>0` 时），
  **累计 ≥15（即 15 秒没收到心跳回包）就关 socket、重建 UDP、重新 `HNTCP.start()` + `sendFirstConnet()`** —— 整套从头再来。
- 因此 APK 的“稳”来自三件事：① 指令 50ms 一条分开发；② 握手只在 2s/5s/10s 试 3 次，15s 不成就整条连接重来，不死磕同一条 socket；③ 心跳回包超时 15s 也会整条重连。
