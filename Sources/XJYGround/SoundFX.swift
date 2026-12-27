import Foundation
import AVFoundation

/// 界面音效：
///  - AVAudioPlayer 播放合成音效（点击 / 弹窗 / 确认 / 快门 / 告警 / 连接 / 断开）
///  - AVSpeechSynthesizer 中文播报（自动起飞 / 开始返航 / 电量低）
/// 开关保存在 UserDefaults 的 "xjy.sound"，与设置页的 Toggle 共用。
final class SoundFX {
    static let shared = SoundFX()

    private var players: [String: AVAudioPlayer] = [:]
    private let speaker = AVSpeechSynthesizer()
    private var sessionReady = false

    private let defaults = UserDefaults.standard
    private let soundKey = "xjy.sound"

    var enabled: Bool {
        if defaults.object(forKey: soundKey) == nil { return true }
        return defaults.bool(forKey: soundKey)
    }

    private init() {}

    private func configureSession() {
        guard !sessionReady else { return }
        sessionReady = true
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, options: [.mixWithOthers])
        try? s.setActive(true)
    }

    private func url(_ name: String) -> URL? {
        if let u = Bundle.module.url(forResource: name, withExtension: "wav") { return u }
        return Bundle.main.url(forResource: name, withExtension: "wav")
    }

    /// 播放音效（name 不带 .wav 后缀）
    func play(_ name: String, volume: Float = 1.0) {
        guard enabled else { return }
        configureSession()
        if let p = players[name] {
            p.currentTime = 0
            p.volume = volume
            p.play()
            return
        }
        guard let u = url(name), let p = try? AVAudioPlayer(contentsOf: u) else { return }
        p.prepareToPlay()
        p.volume = volume
        players[name] = p
        p.play()
    }

    /// 系统中文 TTS 播报
    func voice(_ text: String) {
        guard enabled else { return }
        configureSession()
        speaker.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        u.rate = 0.5
        u.volume = 1.0
        speaker.speak(u)
    }

    // MARK: 语义快捷方法

    func click() { play("sfx_click", volume: 0.55) }
    func popup() { play("sfx_popup", volume: 0.8) }
    func confirm() { play("sfx_confirm", volume: 0.9) }
    func shutter() { play("sfx_shutter", volume: 1.0) }
    func warn() { play("sfx_warn", volume: 0.9) }
    func connect() { play("sfx_connect", volume: 0.9) }
    func disconnect() { play("sfx_disconnect", volume: 0.9) }
}