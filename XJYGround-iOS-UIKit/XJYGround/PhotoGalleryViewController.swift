import UIKit
import Photos

/// 图库：**直接读手机相册**（不再是相机 SD 卡的 FTP）。
///
/// FYD 图传模块没有内存卡卡槽：主界面「快门」= 把当前图传画面截图存进手机相册；
/// 这里用 `Photos` 向系统申请相册读取权限（`NSPhotoLibraryUsageDescription`），按时间倒序列出最近的图片预览。
final class PhotoGalleryViewController: UIViewController {

    private let header = UIView()
    private let titleLabel = makeLabel("手机相册", size: 16, weight: .bold)
    private let closeButton = GlassButton(iconName: nil, title: "关闭", size: 34)
    private let hintLabel = makeLabel("按快门会把当前图传画面截图存到这里", size: 11, weight: .medium,
                                      color: UIColor.white.withAlphaComponent(0.55))
    private let emptyLabel = makeLabel("相册里还没有图片\n按主界面快门可截图保存", size: 13, weight: .medium,
                                       color: UIColor.white.withAlphaComponent(0.55))
    private let grid: UICollectionView

    private let imageManager = PHImageManager.default()
    private var assets: [PHAsset] = []
    private var thumbs: [String: UIImage] = [:]

    init() {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.panel

        header.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        view.addSubview(header)
        header.addSubview(titleLabel)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        header.addSubview(closeButton)

        hintLabel.numberOfLines = 0
        view.addSubview(hintLabel)

        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)

        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.register(PhotoThumbCell.self, forCellWithReuseIdentifier: "thumb")
        view.addSubview(grid)

        checkAuth()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let top = view.safeAreaInsets.top
        header.frame = CGRect(x: 0, y: 0, width: w, height: top + 44)
        titleLabel.frame = CGRect(x: 16, y: top + 10, width: 160, height: 24)
        closeButton.frame = CGRect(x: w - 74, y: top + 5, width: 62, height: 34)
        hintLabel.frame = CGRect(x: 16, y: header.frame.maxY + 8, width: w - 32, height: 18)
        let gridY = hintLabel.frame.maxY + 6
        grid.frame = CGRect(x: 0, y: gridY, width: w, height: view.bounds.height - gridY)
        emptyLabel.frame = CGRect(x: 24, y: gridY + 120, width: w - 48, height: 50)
        if let l = grid.collectionViewLayout as? UICollectionViewFlowLayout {
            let cols: CGFloat = 3
            let side = floor((w - (cols - 1) * 2) / cols)
            l.itemSize = CGSize(width: side, height: side)
            l.sectionInset = .zero
        }
    }

    // MARK: - 相册权限 + 拉取

    private func isAllowed(_ s: PHAuthorizationStatus) -> Bool {
        if s == .authorized { return true }
        if #available(iOS 14, *), s == .limited { return true }   // iOS 14+「仅选中的照片」也能列出来
        return false
    }

    private func checkAuth() {
        let status = PHPhotoLibrary.authorizationStatus()
        if isAllowed(status) {
            loadAssets()
        } else if status == .notDetermined {
            PHPhotoLibrary.requestAuthorization { [weak self] s in
                DispatchQueue.main.async {
                    if self?.isAllowed(s) == true { self?.loadAssets() } else { self?.showNoPermission() }
                }
            }
        } else {
            showNoPermission()
        }
    }

    private func showNoPermission() {
        hintLabel.text = "没有相册权限：系统设置 → 本 App → 照片，打开「读取照片」后重开图库"
        emptyLabel.text = "没有相册访问权限"
        emptyLabel.isHidden = false
    }

    private func loadAssets() {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 120
        let result = PHAsset.fetchAssets(with: .image, options: opts)
        var arr: [PHAsset] = []
        result.enumerateObjects { a, _, _ in arr.append(a) }
        assets = arr
        grid.reloadData()
        if arr.isEmpty {
            emptyLabel.text = "相册里还没有图片\n按主界面快门可截图保存"
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
            hintLabel.text = "最近 \(arr.count) 张（按时间倒序，点开可看大图）"
        }
    }

    @objc private func closeTapped() {
        SoundFX.shared.click()
        dismiss(animated: true, completion: nil)
    }
}

extension PhotoGalleryViewController: UICollectionViewDataSource, UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return assets.count
    }

    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "thumb", for: indexPath) as! PhotoThumbCell
        let asset = assets[indexPath.item]
        let id = asset.localIdentifier
        cell.assetID = id
        if let t = thumbs[id] {
            cell.imageView.image = t
            return cell
        }
        cell.imageView.image = nil
        let side = 240 * UIScreen.main.scale
        imageManager.requestImage(for: asset,
                                  targetSize: CGSize(width: side, height: side),
                                  contentMode: .aspectFill,
                                  options: nil) { [weak self] img, _ in
            guard let img = img, let self = self else { return }
            DispatchQueue.main.async {
                self.thumbs[id] = img
                if let i = self.assets.firstIndex(where: { $0.localIdentifier == id }) {
                    self.grid.reloadItems(at: [IndexPath(item: i, section: 0)])
                }
            }
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        SoundFX.shared.click()
        let asset = assets[indexPath.item]
        let vc = PhotoPreviewViewController(asset: asset, preloaded: thumbs[asset.localIdentifier])
        vc.modalPresentationStyle = .fullScreen
        present(vc, animated: true, completion: nil)
    }
}

private final class PhotoThumbCell: UICollectionViewCell {
    let imageView = UIImageView()
    var assetID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.06)
        imageView.contentMode = .aspectFill
        imageView.clipsToBounds = true
        contentView.addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = contentView.bounds
    }
}

/// 相册单张预览（看大图）
private final class PhotoPreviewViewController: UIViewController {

    private let asset: PHAsset
    private var image: UIImage?
    private let imageView = UIImageView()
    private let closeButton = GlassButton(iconName: nil, title: "关闭", size: 34)
    private let loading = UIActivityIndicatorView(style: .white)

    init(asset: PHAsset, preloaded: UIImage?) {
        self.asset = asset
        self.image = preloaded
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .black
        view.addSubview(imageView)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(closeButton)
        view.addSubview(loading)
        loading.startAnimating()
        imageView.image = image

        // 先给缩略图垫着，再异步要一张屏幕大小的原图
        let size = UIScreen.main.bounds.size
        let target = CGSize(width: size.width * UIScreen.main.scale, height: size.height * UIScreen.main.scale)
        PHImageManager.default().requestImage(for: asset, targetSize: target, contentMode: .aspectFit,
                                              options: nil) { [weak self] img, _ in
            DispatchQueue.main.async {
                self?.loading.stopAnimating()
                if let img = img {
                    self?.image = img
                    self?.imageView.image = img
                }
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        imageView.frame = view.bounds
        let top = view.safeAreaInsets.top
        closeButton.frame = CGRect(x: view.bounds.width - 74, y: top + 5, width: 62, height: 34)
        loading.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    }

    @objc private func closeTapped() {
        SoundFX.shared.click()
        dismiss(animated: true, completion: nil)
    }
}