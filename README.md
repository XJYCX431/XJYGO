# 小涵图传 iOS 地面站（SwiftUI / SwiftPM）

用 DJI GO 4 提取的旧素材（状态栏/电池/GPS/信号/按钮图）做的 iOS 地面站，界面类似 DJI GO。手机连 ESP32 中继，收图传画面 + MAVLink 遥测，并对图传模块下发拍照/录像等控制。

## 已实现

- **图传接收**：同时监听本机 UDP `5555`（HN 9 字节头分片）和 UDP `2224`（杰理 2+13 字节头分片），自动判断模式并拼成 JPEG 显示。
- **HN 控制**：TCP `5252` 连接后按 FYD-Viewer 流程发初始化命令、每 1s 心跳、2s 后加密握手（`HnCipher`），解析电量事件。
- **杰理控制**：收到杰理图传后自动连 TCP `2222`，发 `CTP:0001 ...` 的 `0029/0005/0011/0026/0050`，5s 心跳，解析 `0050` 分辨率回包。
- **控制按钮**：拍照、开始/停止设备录像、切换分辨率、切换前后镜头。命令字节与 FYD-Viewer 反编译源码一致。
- **遥测**：UDP `14550` 接收 **MAVLink**（同时认 v1 `0xFE` / v2 `0xFD`），解析并显示：
  - HEARTBEAT → 解锁/锁定状态
  - SYS_STATUS → 电池电压、剩余电量
  - GPS_RAW_INT → 经纬度、卫星数、定位类型、水平精度
  - GLOBAL_POSITION_INT → 经纬度、相对高度、航向
  - ATTITUDE → 机头朝向
  - VFR_HUD → 地速、高度、航向
- **设置页**：可改 ESP32 中继 IP（默认 `192.168.4.1`）和遥测端口；有图传状态、HN/CTP 连接状态。
- 画面区域点一下可隐藏/显示 HUD。

## ESP32 中继需要配合的约定

- 手机连 ESP32 的热点（默认网关 `192.168.4.1`）。
- **图传**：ESP32 把无人机 `UDP 5555 / 2224` 的分片包**原样单播转发**给手机 IP（手机监听 5555/2224），不需要重新拼帧。
- **控制**：ESP32 把手机发往自己 `TCP 5252 / 2222` 的数据转发给无人机，反之亦然。
- **遥测**：ESP32 把飞控遥测转成 **MAVLink**，发到手机的 `14550` 端口。v1 或 v2 都行，发上面表格里的标准消息即可；只发部分字段也没关系，App 会保留上次值。

> 你之前的 ESP32 QGC 桥固件就是往 14550 发 MAVLink 的，端口和协议能对上就能直接用；对不上就把 ESP32 固件源码发来，按它实际发的调 iOS 端。

## 构建（GitHub Actions，推荐）

工程已经带好 `.github/workflows/build-ios.yml`，**不需要本地装 Xcode**，上传到 GitHub 就能自动出 IPA。

1. 到 github.com 建一个新仓库（或把工程 push 到已有仓库）。
2. 把 `XJY_iOS_GroundDemo` 文件夹里的东西整个传上去（包括 `.github`、`Package.swift`、`Sources`、`Support`、`xtool.yml`）。
3. 推到 `main` 或 `master` 分支，Workflow 自动跑起来（仓库页面上方 **Actions** 标签能看进度）。
4. 跑完后在 Actions 运行记录底部的 **Artifacts** 里下载 `XJYGround-iOS`，解压得到 `XJYGround.ipa`。

## 安装到 iPhone（免费 Apple ID）

GitHub Actions 出来的 IPA 是 **ad-hoc 签名**，不能直接装，要用你自己的免费 Apple ID 重签一次（7 天有效，到期重签即可）：

- **Windows 电脑**：下载 Sideloadly（sideloadly.io），手机连电脑，拖进 IPA，填你的 Apple ID 和密码，点 Start。
- 或手机端装 AltStore（需要电脑配合装一次）。

免费账号签名 7 天后要重新签一次，不影响平时使用。

## 备选：xtool 本地构建

工程也保留了 `xtool.yml`，在你的 WSL / Linux 装了 xtool 的话可以本地编：

```bash
xtool setup                       # 需要 Apple ID 下载并提取 Xcode.xip
cd XJY_iOS_GroundDemo
xtool dev build --ipa             # 生成未签名 IPA
```

## 注意

- Info.plist 已加 `NSLocalNetworkUsageDescription`，首次连接会弹本地网络权限，必须允许。
- 这个 demo **没有做摇杆控制**，也不要在桨还装着的时候开控制。
- 图传/控制端口与设备端一致；如果 ESP32 中继换端口，改 `VideoReceiver.swift` / `FydControl.swift` 里的端口常量即可。
- App 图标用素材里的摄像头图案重画了一个，没有用 DJI logo。
