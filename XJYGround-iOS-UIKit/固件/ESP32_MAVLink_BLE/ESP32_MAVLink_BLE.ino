// ============================================================================
//  ESP32_MAVLink_BLE.ino
//  飞控遥测口(MAVLink) --> ESP32 UART2 --> 蓝牙(BLE) 发给手机/地面站
//
//  协议：MAVLink v1/v2（开源，ArduPilot / PX4 / QGroundControl 通用）
//
//  ---------------------------------------------------------------- 接线
//   飞控 遥测口 TX   --->  ESP32 GPIO16 (UART2 RX)
//   飞控 遥测口 RX   <---  ESP32 GPIO17 (UART2 TX)     （只单向读取也可以不接）
//   飞控 GND        --->  ESP32 GND                     （必须共地）
//   不要接 5V/VCC 到飞控，除非确认飞控遥测口能给 5V 供电
//
//  ---------------------------------------------------------------- 飞控侧
//  ArduPilot：SERIALx_PROTOCOL = 2 (MAVLink2)、SERIALx_BAUD = 57(57600)、
//             SRx_RAW_SENS / SRx_EXTRA1 / SRx_EXTRA3 设为 5~10 Hz 就有 IMU 数据
//  PX4：MAV_1_CONFIG 指到 TELEM 口、MAV_1_MODE = Normal、波特率 57600
//  飞控上电后串口必须真的在吐 MAVLink 字节流（见下面「自检」）
//
//  ---------------------------------------------------------------- BLE 用法
//  设备名：见 BLE_NAME
//  服务1 = Nordic UART (NUS)，标准透传：
//     6E400001-...  服务
//     6E400002-...  手机 --写--> ESP32 --> 飞控        (write / write-no-response)
//     6E400003-...  ESP32 --notify--> 手机：MAVLink 原始字节流（原样转发，不改一个字节）
//  服务2 = 结构化遥测（给自研 App 用，JSON 文本，notify）：
//     7A1E0001-...  服务
//     7A1E0002-...  notify：解析好的 IMU 全部数据，见下方字段表
//
//  两种用法可以同时开：QGC/自研地面站走 NUS 拿完整 MAVLink；自己写的 App 直接
//  收 JSON 就不用写 MAVLink 解码。ESP32 不会自己伪造任何遥测，全部来自飞控。
//
//  ---------------------------------------------------------------- JSON 字段
//  t     ESP32 开机毫秒数
//  hb    {t:机型, ap:飞控类型, bm:模式位, st:状态, cm:自定义模式, age}
//  att   {r,p,y:横滚/俯仰/偏航(弧度), rs,ps,ys:三轴角速度(rad/s), age}
//  quat  {q1,q2,q3,q4, rs,ps,ys, age}
//  hri   HIGHRES_IMU {ax,ay,az(m/s^2), gx,gy,gz(rad/s), mx,my,mz(高斯),
//                     ap:绝对气压(hPa), dp:差分气压, pa:气压高度(m),
//                     tp:温度(℃), fu:fields_updated 位掩码, id:IMU编号, age}
//  raw   RAW_IMU 原始整数值 {ax,ay,az, gx,gy,gz, mx,my,mz, tp, id, age}
//  imu2  SCALED_IMU2 {ax..mz, tp, age}    imu3 SCALED_IMU3 同结构
//        （SCALED_IMU 主 IMU 与 imu2 同结构，键名 sc1）
//  hud   VFR_HUD {as:空速, gs:地速, alt:高度, cl:爬升率, hdg:航向, thr:油门%, age}
//  gps   {fix,sat,lat,lon(1e-7度),alt(mm),eph,epv,age}
//  link  {rx:串口收到字节, frames:有效帧, crc:校验错, drop:BLE 丢字节, mtu}
//  某个块没出现过（飞控没发）就不出现在 JSON 里，age 是距最后一次收到的毫秒数。
//
//  ---------------------------------------------------------------- 自检
//  1) 只插 USB、不连蓝牙：串口助手 115200 看 [stat] 行，
//     frames 一直在涨 = 飞控的 MAVLink 收到了；crc 基本为 0 = 线路干净
//     frames 一直是 0 = 波特率不对 / 飞控遥测口没开 MAVLink / TX RX 接反
//  2) 手机连上 BLE：能搜到 BLE_NAME；订阅 NUS 6E400003 就能看到 MAVLink 字节流
//  3) 连上后 [stat] 里 ble=1，mtu 会变成 185/247/517 之类（说明手机要了大包）
//
//  ---------------------------------------------------------------- 编译
//  Arduino IDE：开发板管理器装 "esp32 by Espressif Systems"，
//  板子选 ESP32 Dev Module，直接上传。不需要任何第三方库。
//  （2.x / 3.x 内核都能编；如果用的是 NimBLE 而不是默认的 Bluedroid，
//    把 new BLE2902() 那两行去掉也能跑，手机自己会打开通知）
// ============================================================================

#include <Arduino.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include <stdint.h>
#include <stdarg.h>
#include <string.h>
#include <stdio.h>

// ============================================================================
//                            用 户 配 置 区
// ============================================================================

#define FC_BAUD             57600     // 飞控遥测口波特率，两边必须一致
#define FC_RX_PIN           16        // ESP32 RX <-- 飞控 TX
#define FC_TX_PIN           17        // ESP32 TX --> 飞控 RX
#define FC_SERIAL           Serial2   // 用 UART2（普通 ESP32 默认就是 16/17）

#define BLE_NAME            "ESP32-FC-TELEM"   // 手机蓝牙列表里看到的名字

#define ENABLE_JSON         1     // 1=开 JSON 遥测服务；0=只做 MAVLink 透传
#define JSON_RATE_HZ        10    // JSON 推送频率；如果手机端偶尔丢包，降到 5 更稳，别超过 20

#define ENABLE_FC_WRITE     1     // 1=允许手机发数据回飞控（QGC 会发心跳/参数请求）

#define RAW_BPS_MAX         12000 // 原始流转发的字节/秒上限（57600 波特率约 5.7KB/s）
#define RAW_MAX_BURST       1200  // 允许的瞬时积压字节，越小越不容易把 BLE 冲爆

#define LED_PIN             2     // 板载灯，没有就填 -1
#define LED_ON_LEVEL        HIGH

#define SERIAL_DEBUG        1     // 1=用 USB 串口(115200)打调试信息

// ============================================================================
//                              常 量 与 全局
// ============================================================================

// Nordic UART Service
#define NUS_SERVICE_UUID    "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
#define NUS_RX_CHAR_UUID    "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"  // 手机->ESP32
#define NUS_TX_CHAR_UUID    "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"  // ESP32->手机

// 结构化遥测服务
#define TLM_SERVICE_UUID    "7A1E0001-9C3B-4A6D-9F0C-1B2D3E4F5A6B"
#define TLM_JSON_CHAR_UUID  "7A1E0002-9C3B-4A6D-9F0C-1B2D3E4F5A6B"

#define RAW_BUF_SIZE        8192   // 原始流转发缓冲
#define FC_TX_BUF_SIZE      1024   // 手机->飞控缓冲
#define MAX_MAV_FRAME       300    // 最大帧长(255 负载 + 头 + 校验 + 签名)

// ============================================================================
//                        小 工 具：环 形 缓 冲
// ============================================================================

class RingBuf {
public:
    RingBuf(uint8_t* storage, uint16_t cap) : _p(storage), _cap(cap), _head(0), _tail(0), _dropped(0) {}

    uint16_t used() const  { return (uint16_t)((_head + _cap - _tail) % _cap); }
    uint16_t space() const { return (uint16_t)(_cap - 1 - used()); }

    void push(uint8_t b) {
        uint16_t nx = (uint16_t)((_head + 1) % _cap);
        if (nx == _tail) { _tail = (uint16_t)((_tail + 1) % _cap); _dropped++; }
        _p[_head] = b;
        _head = nx;
    }

    // 缓冲满时丢最新一个字节（只改 _head，不动 _tail），
    // 供「一个任务写、另一个任务读」的场景用，避免两个任务抢 _tail
    void pushDropNewest(uint8_t b) {
        uint16_t nx = (uint16_t)((_head + 1) % _cap);
        if (nx == _tail) { _dropped++; return; }
        _p[_head] = b;
        _head = nx;
    }

    int pop() {
        if (_head == _tail) return -1;
        uint8_t b = _p[_tail];
        _tail = (uint16_t)((_tail + 1) % _cap);
        return (int)b;
    }

    uint16_t peek(uint8_t* dst, uint16_t maxLen) const {
        uint16_t n = used();
        if (n > maxLen) n = maxLen;
        for (uint16_t i = 0; i < n; i++) dst[i] = _p[(_tail + i) % _cap];
        return n;
    }

    void consume(uint16_t n) { _tail = (uint16_t)((_tail + n) % _cap); }
    void clear() { _head = _tail = 0; }
    uint32_t dropped() const { return _dropped; }

private:
    uint8_t* _p;
    uint16_t _cap;
    volatile uint16_t _head;
    volatile uint16_t _tail;
    uint32_t _dropped;
};

static uint8_t  rawStore[RAW_BUF_SIZE];
static uint8_t  fcTxStore[FC_TX_BUF_SIZE];
static RingBuf  rawBuf(rawStore, RAW_BUF_SIZE);
static RingBuf  fcTxBuf(fcTxStore, FC_TX_BUF_SIZE);

// ============================================================================
//                         MAVLink 帧 解 析
// ============================================================================

struct MavFrameInfo {
    uint32_t       msgid;
    uint8_t        sysid;
    uint8_t        compid;
    const uint8_t* payload;
    uint8_t        len;
};


// 读负载：MAVLink2 会把报文结尾的 0 字节截掉，所以缺的字节要当成 0 补上，
// 不然最后一个字段（比如温度、油门）会被读成 0
struct Payload {
    const uint8_t* d;
    uint8_t        n;

    uint8_t u8(uint16_t o) const { return o < n ? d[o] : 0; }

    uint32_t u32(uint16_t o) const {
        uint32_t v = 0;
        for (uint8_t i = 0; i < 4; i++) {
            uint16_t idx = (uint16_t)(o + i);
            if (idx < n) v |= ((uint32_t)d[idx]) << (8 * i);
        }
        return v;
    }
    uint16_t u16(uint16_t o) const { return (uint16_t)(u32(o) & 0xFFFFu); }
    int16_t  i16(uint16_t o) const { return (int16_t)u16(o); }
    uint64_t u64(uint16_t o) const { return (uint64_t)u32(o) | ((uint64_t)u32((uint16_t)(o + 4)) << 32); }
    float    f32(uint16_t o) const {
        uint32_t v = u32(o);
        float f;
        memcpy(&f, &v, 4);
        return f;
    }
};

// ============================================================================
//                          遥 测 数 据 存 放
// ============================================================================

struct ImuRawData {                 // RAW_IMU  msgid 27
    uint64_t t;                     // 飞控自己的时间戳（做时间对齐用，别直接和 millis 比）
    int16_t  ax, ay, az;
    int16_t  gx, gy, gz;
    int16_t  mx, my, mz;
    int16_t  temp;
    uint8_t  id;
    uint32_t rxMs;                  // ESP32 收到它的时刻
    bool     seen;
};

struct ImuScaledData {              // SCALED_IMU / 2 / 3
    uint32_t t;
    int16_t  ax, ay, az;
    int16_t  gx, gy, gz;
    int16_t  mx, my, mz;
    int16_t  temp;
    uint32_t rxMs;
    bool     seen;
};

struct ImuHighResData {             // HIGHRES_IMU  msgid 105
    uint64_t t;
    float    ax, ay, az;
    float    gx, gy, gz;
    float    mx, my, mz;
    float    absP, diffP, pAlt, temp;
    uint16_t fieldsUpd;
    uint8_t  id;
    uint32_t rxMs;
    bool     seen;
};

static ImuRawData     tRaw;
static ImuScaledData  tSc1, tSc2, tSc3;
static ImuHighResData tHri;

static bool     hbSeen  = false;
static uint32_t hbMs    = 0;
static uint8_t  hbType, hbAutopilot, hbBaseMode, hbSysStatus;
static uint32_t hbCustomMode;

static bool     attSeen = false;
static uint32_t attMs   = 0;
static float    attRoll, attPitch, attYaw, attRs, attPs, attYs;

static bool     quatSeen = false;
static uint32_t quatMs   = 0;
static float    q1, q2, q3, q4, qRs, qPs, qYs;

static bool     hudSeen = false;
static uint32_t hudMs   = 0;
static float    hudAs, hudGs, hudAlt, hudClimb;
static int16_t  hudHdg;
static uint16_t hudThr;

static bool     gpsSeen = false;
static uint32_t gpsMs   = 0;
static uint8_t  gpsFix, gpsSat;
static int32_t  gpsLat, gpsLon, gpsAlt;
static uint16_t gpsEph, gpsEpv;

static uint32_t rxBytes = 0;

// 蓝牙状态（loop 和蓝牙回调两边都要看，所以提到前面声明）
static volatile bool     bleConnected = false;
static volatile uint16_t mtu          = 23;      // 当前连接协商出来的 MTU，没有就是 23

// ---------------------------- JSON 缓冲类型 ----------------------------
static char jsonBuf[1800];

struct JBuf {
    char* p;
    int   cap;
    int   n;

    void f(const char* fmt, ...) {
        if (n >= cap - 1) return;
        va_list ap;
        va_start(ap, fmt);
        int k = vsnprintf(p + n, (size_t)(cap - n), fmt, ap);
        va_end(ap);
        if (k > 0) {
            n += k;
            if (n > cap - 1) n = cap - 1;   // 截断了也不越界
        }
    }
};

// ---------------------------- MAVLink CRC ----------------------------
static inline uint16_t crcX25(uint8_t d, uint16_t crc) {
    uint8_t t = (uint8_t)(d ^ (crc & 0xFF));
    t = (uint8_t)(t ^ (t << 4));
    return (uint16_t)((crc >> 8) ^ ((uint16_t)t << 8) ^ ((uint16_t)t << 3) ^ ((uint16_t)t >> 4));
}

// 只对我们要解析的报文做校验；不在表里的报文照样原样转发，不校验
static int8_t crcExtraFor(uint32_t id) {
    switch (id) {
        case 0:   return 50;    // HEARTBEAT
        case 1:   return 124;   // SYS_STATUS
        case 2:   return 137;   // SYSTEM_TIME
        case 24:  return 24;    // GPS_RAW_INT
        case 26:  return 170;   // SCALED_IMU
        case 27:  return 144;   // RAW_IMU
        case 30:  return 39;    // ATTITUDE
        case 31:  return 246;   // ATTITUDE_QUATERNION
        case 33:  return 104;   // GLOBAL_POSITION_INT
        case 74:  return 20;    // VFR_HUD
        case 105: return 93;    // HIGHRES_IMU
        case 116: return 76;    // SCALED_IMU2
        case 129: return 46;    // SCALED_IMU3
        case 253: return 83;    // STATUSTEXT
        default:  return -1;
    }
}

// ---------------------------- MAVLink 帧解析 ----------------------------
class MavParser {
public:
    uint32_t crcFail = 0;
    uint32_t frames  = 0;

    void reset() { _len = 0; }

    // 逐字节喂进来；拼成完整且校验通过的帧时返回 true
    bool feed(uint8_t b, MavFrameInfo& out) {
        if (_len == 0) {
            if (b == 0xFD || b == 0xFE) _buf[_len++] = b;
            return false;              // 帧外的杂字节直接忽略
        }
        if (_len >= sizeof(_buf)) { _len = 0; return false; }
        _buf[_len++] = b;

        uint16_t need;
        if (_buf[0] == 0xFD) {
            if (_len < 3) return false;
            need = (uint16_t)(12 + _buf[1]);
            if (_buf[2] & 0x01) need = (uint16_t)(need + 13);   // 带签名
        } else {
            if (_len < 2) return false;
            need = (uint16_t)(8 + _buf[1]);
        }
        if (_len < need) return false;

        bool ok = parse(out);
        _len = 0;
        return ok;
    }

private:
    uint8_t  _buf[MAX_MAV_FRAME];
    uint16_t _len = 0;

    bool parse(MavFrameInfo& out) {
        uint8_t magic = _buf[0];
        uint8_t plen  = _buf[1];
        uint8_t hdr, sysid, compid;
        uint32_t msgid;

        if (magic == 0xFD) {
            hdr    = 10;
            sysid  = _buf[5];
            compid = _buf[6];
            msgid  = (uint32_t)_buf[7] | ((uint32_t)_buf[8] << 8) | ((uint32_t)_buf[9] << 16);
        } else {
            hdr    = 6;
            sysid  = _buf[3];
            compid = _buf[4];
            msgid  = _buf[5];
        }

        int8_t extra = crcExtraFor(msgid);
        if (extra >= 0) {
            uint16_t crc = 0xFFFF;
            for (uint16_t i = 1; i < (uint16_t)(hdr + plen); i++) crc = crcX25(_buf[i], crc);
            crc = crcX25((uint8_t)extra, crc);
            uint16_t got = (uint16_t)_buf[hdr + plen] | ((uint16_t)_buf[hdr + plen + 1] << 8);
            if (crc != got) { crcFail++; return false; }
        }

        frames++;
        out.msgid   = msgid;
        out.sysid   = sysid;
        out.compid  = compid;
        out.payload = _buf + hdr;
        out.len     = plen;
        return true;
    }
};

static MavParser mavParser;

// ============================================================================
//                        把 帧 填 进 遥 测 结 构
// ============================================================================

static void onMavFrame(const MavFrameInfo& f) {
    Payload p = { f.payload, f.len };

    switch (f.msgid) {
    case 0:     // HEARTBEAT：custom_mode@0, type@4, autopilot@5, base_mode@6, system_status@7
        hbCustomMode = p.u32(0);
        hbType       = p.u8(4);
        hbAutopilot  = p.u8(5);
        hbBaseMode   = p.u8(6);
        hbSysStatus  = p.u8(7);
        hbMs         = millis();
        hbSeen       = true;
        break;

    case 30:    // ATTITUDE：time@0, roll@4, pitch@8, yaw@12, rollspeed@16, pitchspeed@20, yawspeed@24
        attRoll  = p.f32(4);
        attPitch = p.f32(8);
        attYaw   = p.f32(12);
        attRs    = p.f32(16);
        attPs    = p.f32(20);
        attYs    = p.f32(24);
        attMs    = millis();
        attSeen  = true;
        break;

    case 31:    // ATTITUDE_QUATERNION：q1@4 ... q4@16, rates @20/24/28
        q1  = p.f32(4);
        q2  = p.f32(8);
        q3  = p.f32(12);
        q4  = p.f32(16);
        qRs = p.f32(20);
        qPs = p.f32(24);
        qYs = p.f32(28);
        quatMs   = millis();
        quatSeen = true;
        break;

    case 105:   // HIGHRES_IMU
        tHri.t   = p.u64(0);
        tHri.ax  = p.f32(8);
        tHri.ay  = p.f32(12);
        tHri.az  = p.f32(16);
        tHri.gx  = p.f32(20);
        tHri.gy  = p.f32(24);
        tHri.gz  = p.f32(28);
        tHri.mx  = p.f32(32);
        tHri.my  = p.f32(36);
        tHri.mz  = p.f32(40);
        tHri.absP     = p.f32(44);
        tHri.diffP    = p.f32(48);
        tHri.pAlt     = p.f32(52);
        tHri.temp     = p.f32(56);
        tHri.fieldsUpd = p.u16(60);
        tHri.id        = p.u8(62);
        tHri.rxMs      = millis();
        tHri.seen      = true;
        break;

    case 27:    // RAW_IMU：time@0, acc@8/10/12, gyro@14/16/18, mag@20/22/24, id@26, temp@27
        tRaw.t    = p.u64(0);
        tRaw.ax   = p.i16(8);
        tRaw.ay   = p.i16(10);
        tRaw.az   = p.i16(12);
        tRaw.gx   = p.i16(14);
        tRaw.gy   = p.i16(16);
        tRaw.gz   = p.i16(18);
        tRaw.mx   = p.i16(20);
        tRaw.my   = p.i16(22);
        tRaw.mz   = p.i16(24);
        tRaw.id   = p.u8(26);
        tRaw.temp = p.i16(27);
        tRaw.rxMs = millis();
        tRaw.seen = true;
        break;

    case 26:    // SCALED_IMU：time@0, acc@4/6/8, gyro@10/12/14, mag@16/18/20, temp@22
    case 116:   // SCALED_IMU2
    case 129:   // SCALED_IMU3
    {
        ImuScaledData& dst = (f.msgid == 26) ? tSc1 : (f.msgid == 116 ? tSc2 : tSc3);
        dst.t    = p.u32(0);
        dst.ax   = p.i16(4);
        dst.ay   = p.i16(6);
        dst.az   = p.i16(8);
        dst.gx   = p.i16(10);
        dst.gy   = p.i16(12);
        dst.gz   = p.i16(14);
        dst.mx   = p.i16(16);
        dst.my   = p.i16(18);
        dst.mz   = p.i16(20);
        dst.temp = p.i16(22);
        dst.rxMs = millis();
        dst.seen = true;
        break;
    }

    case 74:    // VFR_HUD：airspeed@0, groundspeed@4, alt@8, climb@12, heading@16, throttle@18
        hudAs    = p.f32(0);
        hudGs    = p.f32(4);
        hudAlt   = p.f32(8);
        hudClimb = p.f32(12);
        hudHdg   = p.i16(16);
        hudThr   = p.u16(18);
        hudMs    = millis();
        hudSeen  = true;
        break;

    case 24:    // GPS_RAW_INT：time@0, lat@8, lon@12, alt@16(mm), eph@20, epv@22, fix@28, sat@29
        gpsLat   = (int32_t)p.u32(8);
        gpsLon   = (int32_t)p.u32(12);
        gpsAlt   = (int32_t)p.u32(16);
        gpsEph   = p.u16(20);
        gpsEpv   = p.u16(22);
        gpsFix   = p.u8(28);
        gpsSat   = p.u8(29);
        gpsMs    = millis();
        gpsSeen  = true;
        break;

    default:
        break;      // 其它报文不解析，但已经原样转发给手机了
    }
}

// ============================================================================
//                          JSON 拼 装
// ============================================================================


static void putAge(JBuf& o, uint32_t now, uint32_t stampMs) {
    o.f(",\"age\":%lu", (unsigned long)(now - stampMs));
}

static void putScaled(JBuf& o, const char* key, const ImuScaledData& s, uint32_t now) {
    if (!s.seen) return;
    o.f(",\"%s\":{\"ax\":%d,\"ay\":%d,\"az\":%d,\"gx\":%d,\"gy\":%d,\"gz\":%d"
        ",\"mx\":%d,\"my\":%d,\"mz\":%d,\"tp\":%d",
        key, s.ax, s.ay, s.az, s.gx, s.gy, s.gz, s.mx, s.my, s.mz, s.temp);
    putAge(o, now, s.rxMs);
    o.f("}");
}

static int buildJson() {
    uint32_t now = millis();
    JBuf o;
    o.p   = jsonBuf;
    o.cap = (int)sizeof(jsonBuf);
    o.n   = 0;

    o.f("{\"t\":%lu", (unsigned long)now);

    if (hbSeen) {
        o.f(",\"hb\":{\"t\":%u,\"ap\":%u,\"bm\":%u,\"st\":%u,\"cm\":%lu",
            (unsigned)hbType, (unsigned)hbAutopilot, (unsigned)hbBaseMode,
            (unsigned)hbSysStatus, (unsigned long)hbCustomMode);
        putAge(o, now, hbMs);
        o.f("}");
    }

    if (attSeen) {
        o.f(",\"att\":{\"r\":%.4f,\"p\":%.4f,\"y\":%.4f,\"rs\":%.4f,\"ps\":%.4f,\"ys\":%.4f",
            attRoll, attPitch, attYaw, attRs, attPs, attYs);
        putAge(o, now, attMs);
        o.f("}");
    }

    if (quatSeen) {
        o.f(",\"quat\":{\"q1\":%.4f,\"q2\":%.4f,\"q3\":%.4f,\"q4\":%.4f,\"rs\":%.4f,\"ps\":%.4f,\"ys\":%.4f",
            q1, q2, q3, q4, qRs, qPs, qYs);
        putAge(o, now, quatMs);
        o.f("}");
    }

    if (tHri.seen) {
        o.f(",\"hri\":{\"ax\":%.3f,\"ay\":%.3f,\"az\":%.3f,\"gx\":%.4f,\"gy\":%.4f,\"gz\":%.4f"
            ",\"mx\":%.2f,\"my\":%.2f,\"mz\":%.2f,\"ap\":%.1f,\"dp\":%.1f,\"pa\":%.1f"
            ",\"tp\":%.1f,\"fu\":%u,\"id\":%u",
            tHri.ax, tHri.ay, tHri.az, tHri.gx, tHri.gy, tHri.gz,
            tHri.mx, tHri.my, tHri.mz, tHri.absP, tHri.diffP, tHri.pAlt,
            tHri.temp, (unsigned)tHri.fieldsUpd, (unsigned)tHri.id);
        putAge(o, now, tHri.rxMs);
        o.f("}");
    }

    if (tRaw.seen) {
        o.f(",\"raw\":{\"ax\":%d,\"ay\":%d,\"az\":%d,\"gx\":%d,\"gy\":%d,\"gz\":%d"
            ",\"mx\":%d,\"my\":%d,\"mz\":%d,\"tp\":%d,\"id\":%u",
            tRaw.ax, tRaw.ay, tRaw.az, tRaw.gx, tRaw.gy, tRaw.gz,
            tRaw.mx, tRaw.my, tRaw.mz, tRaw.temp, (unsigned)tRaw.id);
        putAge(o, now, tRaw.rxMs);
        o.f("}");
    }

    putScaled(o, "sc1", tSc1, now);
    putScaled(o, "imu2", tSc2, now);
    putScaled(o, "imu3", tSc3, now);

    if (hudSeen) {
        o.f(",\"hud\":{\"as\":%.2f,\"gs\":%.2f,\"alt\":%.2f,\"cl\":%.2f,\"hdg\":%d,\"thr\":%u",
            hudAs, hudGs, hudAlt, hudClimb, (int)hudHdg, (unsigned)hudThr);
        putAge(o, now, hudMs);
        o.f("}");
    }

    if (gpsSeen) {
        o.f(",\"gps\":{\"fix\":%u,\"sat\":%u,\"lat\":%ld,\"lon\":%ld,\"alt\":%ld,\"eph\":%u,\"epv\":%u",
            (unsigned)gpsFix, (unsigned)gpsSat,
            (long)gpsLat, (long)gpsLon, (long)gpsAlt,
            (unsigned)gpsEph, (unsigned)gpsEpv);
        putAge(o, now, gpsMs);
        o.f("}");
    }

    o.f(",\"link\":{\"rx\":%lu,\"frames\":%lu,\"crc\":%lu,\"drop\":%lu,\"mtu\":%u}}",
        (unsigned long)rxBytes,
        (unsigned long)mavParser.frames,
        (unsigned long)mavParser.crcFail,
        (unsigned long)rawBuf.dropped(),
        (unsigned)mtu);

    return o.n;
}

// ============================================================================
//                    发 送 节 奏 相 关 的 全 局 变 量
//  （放在蓝牙回调前面，回调里要用）
// ============================================================================

static uint32_t      rawBudget  = 0;      // 令牌桶：允许发的字节数
static uint32_t      rawLastMs  = 0;
static volatile bool wantFlushRaw = false; // 蓝牙连接/断开时置位，由 loop 清缓冲

#if ENABLE_JSON
static int      jsonLen    = 0;
static int      jsonOff    = 0;
static uint32_t jsonNextMs = 0;
#endif

// ============================================================================
//                              蓝 牙
// ============================================================================

static BLEServer*         pServer   = nullptr;
static BLECharacteristic* pTxChar   = nullptr;   // NUS TX：MAVLink 原始流
static BLECharacteristic* pRxChar   = nullptr;   // NUS RX：手机写回飞控
static BLECharacteristic* pJsonChar = nullptr;   // 结构化遥测

static uint8_t txTmp[520];

class ServerCallbacks : public BLEServerCallbacks {
    void onConnect(BLEServer* s) override {
        bleConnected = true;
        uint16_t m = s->getPeerMTU(s->getConnId());
        if (m >= 23) mtu = m;
        wantFlushRaw = true;      // 地面站刚连上：丢掉积压的旧帧，从当前字节开始发
        rawBudget    = 0;
        rawLastMs    = millis();
#if ENABLE_JSON
        jsonLen     = 0;
        jsonOff     = 0;
        jsonNextMs  = millis() + 300;
#endif
#if SERIAL_DEBUG
        Serial.println("[ble] connected");
#endif
    }

    void onDisconnect(BLEServer* s) override {
        bleConnected = false;
        mtu = 23;
        wantFlushRaw = true;
        s->startAdvertising();
#if SERIAL_DEBUG
        Serial.println("[ble] disconnected, advertising again");
#endif
    }
};

class RxCallbacks : public BLECharacteristicCallbacks {
    void onWrite(BLECharacteristic* c) override {
#if ENABLE_FC_WRITE
        uint8_t* d = c->getData();
        size_t   n = c->getLength();
        for (size_t i = 0; i < n; i++) fcTxBuf.pushDropNewest(d[i]);
#else
        (void)c;
#endif
    }
};

static void setupBle() {
    BLEDevice::init(BLE_NAME);
    BLEDevice::setMTU(517);                 // 允许手机协商到 517，单包能装几百字节

    pServer = BLEDevice::createServer();
    pServer->setCallbacks(new ServerCallbacks());

    BLEService* nus = pServer->createService(NUS_SERVICE_UUID);
    pRxChar = nus->createCharacteristic(NUS_RX_CHAR_UUID,
                BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
    pRxChar->setCallbacks(new RxCallbacks());
    pTxChar = nus->createCharacteristic(NUS_TX_CHAR_UUID, BLECharacteristic::PROPERTY_NOTIFY);
    pTxChar->addDescriptor(new BLE2902());
    nus->start();

#if ENABLE_JSON
    BLEService* tlm = pServer->createService(TLM_SERVICE_UUID);
    pJsonChar = tlm->createCharacteristic(TLM_JSON_CHAR_UUID, BLECharacteristic::PROPERTY_NOTIFY);
    pJsonChar->addDescriptor(new BLE2902());
    tlm->start();
#endif

    BLEAdvertising* adv = BLEDevice::getAdvertising();
    adv->addServiceUUID(NUS_SERVICE_UUID);
    adv->setScanResponse(true);
    adv->setMinPreferred(0x06);
    BLEDevice::startAdvertising();
}

// ============================================================================
//                    串 口 --> 缓 冲 / 解 析，缓 冲 --> 蓝 牙
// ============================================================================

static void serviceSerial() {
    uint16_t guard = 0;
    while (FC_SERIAL.available() > 0 && guard < 1024) {
        int c = FC_SERIAL.read();
        if (c < 0) break;
        uint8_t b = (uint8_t)c;
        guard++;
        rxBytes++;

        rawBuf.push(b);                    // 所有字节都原样转发，不管它是什么协议

        MavFrameInfo fi;
        if (mavParser.feed(b, fi)) onMavFrame(fi);
    }
}

static void serviceRawToBle() {
    uint32_t now = millis();

    if (wantFlushRaw) {          // 蓝牙刚连上/刚断开：在 loop 里清，避免和回调抢同一个缓冲
        wantFlushRaw = false;
        rawBuf.clear();
        rawBudget = 0;
        rawLastMs = now;
        return;
    }

    if (!bleConnected) {
        rawLastMs = now;
        rawBudget = 0;
        return;
    }

    uint32_t dt = now - rawLastMs;
    if (dt) {
        rawBudget += (uint32_t)(((uint64_t)dt * RAW_BPS_MAX) / 1000);
        rawLastMs = now;
        if (rawBudget > RAW_MAX_BURST) rawBudget = RAW_MAX_BURST;
    }
    if (rawBudget == 0) return;

    uint16_t avail = rawBuf.used();
    if (!avail) return;

    uint16_t chunk = (mtu > 23) ? (uint16_t)(mtu - 3) : 20;
    if (chunk > sizeof(txTmp)) chunk = sizeof(txTmp);
    if (chunk > avail) chunk = avail;
    if (chunk > rawBudget) chunk = (uint16_t)rawBudget;

    rawBuf.peek(txTmp, chunk);
    pTxChar->setValue(txTmp, chunk);
    pTxChar->notify();
    rawBuf.consume(chunk);
    rawBudget -= chunk;
}

static void serviceBleToFc() {
#if ENABLE_FC_WRITE
    uint16_t sent = 0;
    while (sent < 64) {
        int b = fcTxBuf.pop();
        if (b < 0) break;
        FC_SERIAL.write((uint8_t)b);
        sent++;
    }
#endif
}

// JSON 用非阻塞方式一点点发：每轮 loop 发一个包，别把串口读停了
#if ENABLE_JSON
static void serviceJson() {
    static uint32_t chunkLastMs = 0;
    uint32_t now = millis();

    // MTU 只有 23（手机没申请大包）时一包只能装 20 字节，降频到 2Hz，否则会把蓝牙冲爆
    uint32_t period = (mtu > 23) ? (uint32_t)(1000 / JSON_RATE_HZ) : 500;

    if (jsonOff >= jsonLen && (int32_t)(now - jsonNextMs) >= 0) {
        jsonLen    = buildJson();
        jsonOff    = 0;
        jsonNextMs = now + period;
    }
    if (!bleConnected || jsonOff >= jsonLen) return;

    if (now - chunkLastMs < 5) return;      // 包与包之间留 5ms 给蓝牙协议栈
    chunkLastMs = now;

    uint16_t chunk = (mtu > 23) ? (uint16_t)(mtu - 3) : 20;
    int left = jsonLen - jsonOff;
    if (left < (int)chunk) chunk = (uint16_t)left;
    if (chunk == 0) return;

    pJsonChar->setValue((uint8_t*)(jsonBuf + jsonOff), (size_t)chunk);
    pJsonChar->notify();
    jsonOff += chunk;
}
#endif

static void refreshMtu() {
    static uint32_t last = 0;
    uint32_t now = millis();
    if (!bleConnected || now - last < 500) return;
    last = now;
    uint16_t m = pServer->getPeerMTU(pServer->getConnId());
    if (m >= 23) {
        if (m > 517) m = 517;
        mtu = m;
    }
}

static void serviceLed() {
#if LED_PIN >= 0
    uint32_t now = millis();
    bool on;
    if (bleConnected)                       on = true;                       // 常亮：蓝牙已连
    else if (now - attMs < 500 && attSeen)  on = (now % 500) < 60;            // 有数据但没连接：快闪
    else                                    on = (now % 1000) < 500;         // 慢闪：等连接
    digitalWrite(LED_PIN, on ? LED_ON_LEVEL : (LED_ON_LEVEL == HIGH ? LOW : HIGH));
#endif
}

// ============================================================================
//                            setup / loop
// ============================================================================

void setup() {
#if SERIAL_DEBUG
    Serial.begin(115200);
    delay(200);
    Serial.println();
    Serial.println("[boot] ESP32 MAVLink -> BLE bridge");
    Serial.printf("[boot] FC uart rx=%d tx=%d baud=%d\n", FC_RX_PIN, FC_TX_PIN, FC_BAUD);
#endif

#if LED_PIN >= 0
    pinMode(LED_PIN, OUTPUT);
    digitalWrite(LED_PIN, LED_ON_LEVEL == HIGH ? LOW : HIGH);
#endif

    FC_SERIAL.setRxBufferSize(4096);        // 必须在 begin 之前
    FC_SERIAL.begin(FC_BAUD, SERIAL_8N1, FC_RX_PIN, FC_TX_PIN);

    setupBle();

#if SERIAL_DEBUG
    Serial.println("[boot] BLE ready, connect with QGC / your app");
#endif
}

void loop() {
    serviceSerial();        // 串口 -> 缓冲 + 解析（先干这个，别丢字节）
    refreshMtu();
    serviceBleToFc();       // 手机写来的数据 -> 飞控
    serviceRawToBle();      // 原始 MAVLink 流 -> BLE
#if ENABLE_JSON
    serviceJson();          // 解析好的 IMU JSON -> BLE
#endif
    serviceLed();

#if SERIAL_DEBUG
    static uint32_t lastPrint = 0;
    uint32_t now = millis();
    if (now - lastPrint >= 2000) {
        lastPrint = now;
        Serial.printf("[stat] rx=%lu frames=%lu crc=%lu drop=%lu buf=%u ble=%d mtu=%u\n",
                      (unsigned long)rxBytes,
                      (unsigned long)mavParser.frames,
                      (unsigned long)mavParser.crcFail,
                      (unsigned long)rawBuf.dropped(),
                      (unsigned)rawBuf.used(),
                      bleConnected ? 1 : 0,
                      (unsigned)mtu);
    }
#endif
}
