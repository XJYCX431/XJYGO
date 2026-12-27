import Foundation
import AVFoundation

/// 界面音效 + 语音提示：
///  - 界面点击音：AVAudioPlayer 播放 Resources/sfx_*.wav（点击 / 弹窗 / 确认 / 快门 / 连接 / 断开）
///  - 飞行语音提示：优先播放 Resources 里按标准命名的真实语音素材 tips_voice_*.mp3
///    （起飞 tips_voice_takeoff、返航 tips_voice_gohome、降落 tips_voice_landing、
///      低电量 tips_voice_low_power、严重低电量 tips_voice_seriou_low_power、
///      失联返航 tips_voice_disconnect_gohome、失效保护 tips_voice_falisafe 等），
///      找不到对应素材时才退回 AVSpeechSynthesizer。
/// 开关保存在 UserDefaults 的 "xjy.sound"，与设置页的 Toggle 共用。
final class SoundFX {
    static let shared = SoundFX()

    private var players: [String: AVAudioPlayer] = [:]
    private var currentVoice: AVAudioPlayer?
    private let speaker = AVSpeechSynthesizer()
    private var sessionReady = false

    private let defaults = UserDefaults.standard
    private let soundKey = "xjy.sound"

    var enabled: Bool {
        get {
            if defaults.object(forKey: soundKey) == nil { return true }
            return defaults.bool(forKey: soundKey)
        }
        set {
            defaults.set(newValue, forKey: soundKey)
        }
    }

    private init() {}

    private func configureSession() {
        guard !sessionReady else { return }
        sessionReady = true
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, options: [.mixWithOthers])
        try? s.setActive(true)
    }

    private func url(_ name: String, ext: String) -> URL? {
        if let u = Bundle.main.url(forResource: name, withExtension: ext) { return u }
        return Bundle.main.url(forResource: name, withExtension: ext)
    }

    private func assetURL(_ name: String) -> URL? {
        url(name, ext: "mp3") ?? url(name, ext: "wav")
    }

    /// 播放界面音效（name 不带后缀，自动按 .mp3 / .wav 查找），成功返回 true
    @discardableResult
    func play(_ name: String, volume: Float = 1.0) -> Bool {
        guard enabled else { return false }
        configureSession()
        if let p = players[name] {
            p.currentTime = 0
            p.volume = volume
            p.play()
            return true
        }
        guard let u = assetURL(name), let p = try? AVAudioPlayer(contentsOf: u) else { return false }
        p.prepareToPlay()
        p.volume = volume
        players[name] = p
        p.play()
        return true
    }

    /// 停止当前语音提示（tips_voice_*.mp3）
    func stopVoice() {
        currentVoice?.stop()
        currentVoice = nil
    }

    /// 播放一条真实语音素材（会打断上一条语音），成功返回 true
    @discardableResult
    func playVoice(_ name: String, volume: Float = 1.0) -> Bool {
        guard enabled else { return false }
        configureSession()
        guard let u = assetURL(name), let p = try? AVAudioPlayer(contentsOf: u) else { return false }
        stopVoice()
        speaker.stopSpeaking(at: .immediate)
        p.prepareToPlay()
        p.volume = volume
        currentVoice = p
        p.play()
        return true
    }

    /// 优先真实语音素材，缺失时退回系统 TTS
    private func say(_ clip: String, _ fallback: String) {
        if !playVoice(clip) { voice(fallback) }
    }

    /// 系统中文 TTS 播报（仅作素材缺失时的兜底）
    func voice(_ text: String) {
        guard enabled else { return }
        configureSession()
        stopVoice()
        speaker.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        u.rate = 0.5
        u.volume = 1.0
        speaker.speak(u)
    }

    // MARK: - 界面音效快捷方法

    func click() { play("sfx_click", volume: 0.55) }
    func popup() { play("sfx_popup", volume: 0.8) }
    func confirm() { play("sfx_confirm", volume: 0.9) }
    func shutter() { play("sfx_shutter", volume: 1.0) }
    func warn() { play("sfx_warn", volume: 0.9) }
    func connect() { play("sfx_connect", volume: 0.9) }
    func disconnect() { play("sfx_disconnect", volume: 0.9) }

    // MARK: - 飞行语音提示（素材名与 tips_voice_*.mp3 文件名一一对应）

    /// 起飞：tips_voice_takeoff.mp3
    func takeoff() { say("tips_voice_takeoff", "自动起飞") }
    /// 返航：tips_voice_gohome.mp3
    func goHome() { say("tips_voice_gohome", "开始返航") }
    /// 停止返航：tips_voice_stop_gohome.mp3
    func stopGoHome() { say("tips_voice_stop_gohome", "已停止返航") }
    /// 降落：tips_voice_landing.mp3
    func landing() { say("tips_voice_landing", "开始降落") }
    /// 停止降落：tips_voice_stop_landing.mp3
    func stopLanding() { say("tips_voice_stop_landing", "已停止降落") }
    /// 低电量：tips_voice_low_power.mp3
    func lowBattery() { say("tips_voice_low_power", "电量低") }
    /// 严重低电量：tips_voice_seriou_low_power.mp3
    func seriousLowBattery() { say("tips_voice_seriou_low_power", "严重低电量") }
    /// 智能低电量：tips_voice_smart_low_battery.mp3
    func smartLowBattery() { say("tips_voice_smart_low_battery", "智能电量低") }
    /// 智能严重低电量：tips_voice_smart_seriou_low_battery.mp3
    func smartSeriousLowBattery() { say("tips_voice_smart_seriou_low_battery", "智能电量严重不足") }
    /// 电池异常：tips_voice_battery_error.mp3
    func batteryError() { say("tips_voice_battery_error", "电池异常") }
    /// 电池过热：tips_voice_battery_overheating.mp3
    func batteryOverheating() { say("tips_voice_battery_overheating", "电池温度过高") }
    /// 指南针异常：tips_voice_compass_error.mp3
    func compassError() { say("tips_voice_compass_error", "指南针异常") }
    /// 姿态模式：tips_voice_atti_mode.mp3
    func attiMode() { say("tips_voice_atti_mode", "姿态模式") }
    /// 失控保护：tips_voice_falisafe.mp3
    func failsafe() { say("tips_voice_falisafe", "失控保护") }
    /// 图传/遥控信号丢失：tips_voice_no_signal.mp3
    func noSignal() { say("tips_voice_no_signal", "信号丢失") }
    /// 失联自动返航：tips_voice_disconnect_gohome.mp3
    func disconnectGoHome() { say("tips_voice_disconnect_gohome", "信号断开，自动返航") }
    /// 返航点已更新：tips_voice_home_point_is_update.mp3
    func homePointUpdated() { say("tips_voice_home_point_is_update", "返航点已更新") }
    /// 限高：tips_voice_height_limit.mp3
    func heightLimit() { say("tips_voice_height_limit", "已达限高") }
    /// 限距：tips_voice_distance_limit.mp3
    func distanceLimit() { say("tips_voice_distance_limit", "已达限距") }
    /// 云台限位：tips_voice_gimbal_limit.mp3
    func gimbalLimit() { say("tips_voice_gimbal_limit", "云台已达限位") }
    /// 倒计时 1/2/3：tips_voice_countdown_one/two/three.mp3
    func countdown(_ n: Int) {
        if n == 1 { say("tips_voice_countdown_one", "一") }
        else if n == 2 { say("tips_voice_countdown_two", "二") }
        else { say("tips_voice_countdown_three", "三") }
    }
}