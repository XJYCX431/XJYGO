import UIKit

/// iOS 13 起始页：不用 Scene，直接给 window 装根控制器（Info.plist 里没有 SceneManifest）
@UIApplicationMain
final class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {

        SoundFX.shared.enabled = Prefs.shared.soundOn

        let w = UIWindow(frame: UIScreen.main.bounds)
        w.backgroundColor = .black
        w.rootViewController = FlyViewController()
        w.makeKeyAndVisible()
        window = w
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // 后台不再保留图传/遥测连接，省电也避免被系统杀掉句柄
        VideoReceiver.shared.stop()
        TelemetryReceiver.shared.stop()
        FydControl.shared.stop()
    }
}
