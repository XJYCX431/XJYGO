import UIKit
import Combine
// Xcode 11 的 Canvas 实时预览只认 SwiftUI 入口：用 #if 包住，Release 包不会带 SwiftUI 预览代码
#if canImport(SwiftUI) && DEBUG
import SwiftUI
#endif

/// 可被任意实例直接调用的「实时预览」页（FYD 图传画面全屏预览）。
///
/// 三种用法：
///  1. 直接把某个 UIWindow 实例的根控制器设成它：
///         let vc = LivePreviewViewController()
///         window.rootViewController = vc
///         window.makeKeyAndVisible()
///     （或 `let w = LivePreviewViewController.makeWindow()`，调用方自己强引用这个 window）
///  2. 从任意 UIViewController 实例弹出全屏实时预览：
///         LivePreviewViewController.present(from: self)
///  3. 启动参数 `-livePreview`（Xcode Scheme → Arguments）直接以实时预览作为启动页；
///     或者外部用 URL Scheme `xjyground://preview` 直接拉起（见 AppDelegate）。
///
/// 预览页只启动/复用图传链路（FydControl + VideoReceiver，都是幂等的 startIfNeeded），
/// 不启动 BLE 遥测，也不会停掉主界面正在用的图传连接；退出后图传继续在后台运行。
final class LivePreviewViewController: UIViewController {

    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared
    private var bag = Set<AnyCancellable>()

    private let imageView = UIImageView()
    private let waitingLabel = UILabel()
    private let topBar = UIView()
    private let statusLabel = UILabel()
    private let closeBtn = UIButton(type: .custom)

    /// 关闭时的回调（作为 window 根控制器、没有 presentingViewController 时使用）
    var onClose: (() -> Void)?
    /// 是否显示顶部状态条和关闭按钮（默认显示；点击画面也可以切换显隐）
    var showsOverlay = true {
        didSet { updateOverlay() }
    }
    private var overlayVisible = true

    init(showsOverlay: Bool = true) {
        self.showsOverlay = showsOverlay
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 便捷入口

    /// 适合直接塞进任何 UIWindow 实例的根控制器
    static func makeWindow() -> UIWindow {
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.backgroundColor = .black
        w.rootViewController = LivePreviewViewController()
        w.isHidden = false
        return w
    }

    /// 从任意 UIViewController 实例弹出全屏实时预览
    static func present(from host: UIViewController, animated: Bool = true) {
        let vc = LivePreviewViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.modalTransitionStyle = .crossDissolve
        DispatchQueue.main.async {
            var top: UIViewController = host
            while let p = top.presentedViewController, !p.isBeingDismissed {
                top = p
            }
            if top is LivePreviewViewController { return }
            top.present(vc, animated: animated, completion: nil)
        }
    }

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        imageView.backgroundColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = true
        view.addSubview(imageView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleOverlay))
        imageView.addGestureRecognizer(tap)

        waitingLabel.text = "等待图传画面…\n手机 WiFi 连接图传热点（FYD）"
        waitingLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        waitingLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        waitingLabel.textAlignment = .center
        waitingLabel.numberOfLines = 2
        view.addSubview(waitingLabel)

        topBar.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        view.addSubview(topBar)

        statusLabel.text = "实时预览"
        statusLabel.textColor = .white
        statusLabel.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        statusLabel.textAlignment = .left
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        topBar.addSubview(statusLabel)

        closeBtn.setTitle("关闭", for: .normal)
        closeBtn.setTitleColor(.white, for: .normal)
        closeBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        closeBtn.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        closeBtn.layer.cornerRadius = 15
        closeBtn.layer.borderWidth = 0.6
        closeBtn.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        topBar.addSubview(closeBtn)

        bindVideo()
        refreshHUD()
        updateOverlay()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 幂等启动：主界面已开图传时不会重启，独立预览时自己拉起
        fyd.startIfNeeded(host: Prefs.shared.fydHost)
        video.startIfNeeded()
        refreshHUD()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        imageView.frame = b
        let insets = view.safeAreaInsets
        let barH: CGFloat = 44
        topBar.frame = CGRect(x: 0, y: 0, width: b.width, height: insets.top + barH)
        let closeW: CGFloat = 60
        let closeH: CGFloat = 30
        closeBtn.frame = CGRect(x: b.width - insets.right - closeW - 10,
                                y: insets.top + (barH - closeH) / 2,
                                width: closeW, height: closeH)
        closeBtn.layer.cornerRadius = closeH / 2
        let sx = insets.left + 14
        statusLabel.frame = CGRect(x: sx,
                                   y: insets.top + 4,
                                   width: max(40, closeBtn.frame.minX - sx - 8),
                                   height: barH - 8)
        waitingLabel.frame = CGRect(x: 20, y: b.height / 2 - 30, width: b.width - 40, height: 60)
    }

    // MARK: - 绑定图传

    private func bindVideo() {
        video.$frame
            .receive(on: DispatchQueue.main)
            .sink { [weak self] img in
                guard let self = self else { return }
                self.imageView.image = img
                self.waitingLabel.isHidden = (img != nil)
                self.refreshHUD()
            }
            .store(in: &bag)

        video.$statusText
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshHUD() }
            .store(in: &bag)

        video.$fps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshHUD() }
            .store(in: &bag)

        video.$frameSizeText
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshHUD() }
            .store(in: &bag)
    }

    private func refreshHUD() {
        if imageView.image != nil {
            let size = video.frameSizeText
            statusLabel.text = "实时预览 · \(video.fps) fps" + (size.isEmpty || size == "--" ? "" : " · \(size)")
        } else {
            let st = video.statusText.isEmpty ? "等待图传" : video.statusText
            statusLabel.text = "实时预览 · \(st)"
        }
        waitingLabel.isHidden = (imageView.image != nil)
    }

    private func updateOverlay() {
        let show = showsOverlay && overlayVisible
        topBar.isHidden = !show
        topBar.isUserInteractionEnabled = show
    }

    @objc private func toggleOverlay() {
        guard showsOverlay else { return }
        overlayVisible = !overlayVisible
        let show = overlayVisible
        topBar.isUserInteractionEnabled = show
        UIView.animate(withDuration: 0.18, animations: {
            self.topBar.alpha = show ? 1 : 0
        }, completion: { _ in
            self.topBar.isHidden = !show
        })
    }

    @objc private func closeTapped() {
        if let p = presentingViewController, !p.isBeingDismissed {
            dismiss(animated: true, completion: nil)
        } else {
            onClose?()
        }
    }
}

// MARK: - Xcode 11 实时编译预览（Editor → Canvas）
//
// Xcode 11 的 Preview/Canvas 不能直接显示 UIKit 控制器，必须在代码里加一层
// SwiftUI 的 UIViewControllerRepresentable 桥接 + PreviewProvider 入口，
// 并把 SwiftUI 的 import 放在文件最前面（用 #if canImport(SwiftUI) && DEBUG 包住，
// 正式打包不会编进去，也不影响 Xcode 11 / iOS 13 工程）。
//
// 用法：在 Xcode 11 打开本文件 → 点 Editor → Canvas（或编辑器右上角 Resume），
// 选 LivePreviewViewController_Previews 或 FlyViewController_Previews。
#if canImport(SwiftUI) && DEBUG
@available(iOS 13.0, *)
private struct LivePreviewViewControllerPreview: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> LivePreviewViewController {
        return LivePreviewViewController()
    }

    func updateUIViewController(_ uiViewController: LivePreviewViewController, context: Context) {
    }
}

@available(iOS 13.0, *)
struct LivePreviewViewController_Previews: PreviewProvider {
    static var previews: some View {
        LivePreviewViewControllerPreview()
            .previewLayout(.fixed(width: 667, height: 375))
            .edgesIgnoringSafeArea(.all)
    }
}

@available(iOS 13.0, *)
private struct FlyViewControllerPreview: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> FlyViewController {
        return FlyViewController()
    }

    func updateUIViewController(_ uiViewController: FlyViewController, context: Context) {
    }
}

@available(iOS 13.0, *)
struct FlyViewController_Previews: PreviewProvider {
    static var previews: some View {
        FlyViewControllerPreview()
            .previewLayout(.fixed(width: 667, height: 375))
            .edgesIgnoringSafeArea(.all)
    }
}
#endif
