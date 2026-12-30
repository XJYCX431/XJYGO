import UIKit

/// iOS 13 起始页：不用 Scene，直接给 window 装根控制器（Info.plist 里没有 SceneManifest）
@UIApplicationMain
final class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {

        SoundFX.shared.enabled = Prefs.shared.soundOn

        let args = ProcessInfo.processInfo.arguments
        let root: UIViewController = args.contains("-livePreview") ? LivePreviewViewController() : FlyViewController()

        let w = UIWindow(frame: UIScreen.main.bounds)
        w.backgroundColor = .black
        w.rootViewController = root
        w.makeKeyAndVisible()
        window = w

        // 冷启动被 URL Scheme 拉起：xjyground://preview
        if let url = launchOptions?[.url] as? URL {
            DispatchQueue.main.async { [weak self] in
                _ = self?.handle(url)
            }
        }
        return true
    }

    /// 外部实例/快捷指令直接拉起实时预览：xjyground://preview
    func application(_ app: UIApplication, open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        return handle(url)
    }

    @discardableResult
    private func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "xjyground" else { return false }
        let route = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        if route == "preview" || path == "/preview" {
            if let host = window?.rootViewController {
                LivePreviewViewController.present(from: host)
            }
            return true
        }
        return false
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // 后台不再保留图传/遥测连接，省电也避免被系统杀掉句柄
        VideoReceiver.shared.stop()
        TelemetryReceiver.shared.stop()
        FydControl.shared.stop()
    }
}
