import UIKit

/// 图库：从相机 SD 卡（FTP 192.168.1.1，用户 FTPX / 密码 12345678）列文件、下载、预览。
/// 参数全部来自逆向 FYD-UAV-V127.apk（com.hsn.hn_photovideo_ftp.ftp.FTP）。
final class GalleryViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let host: String
    private let queue = DispatchQueue(label: "xjy.gallery", qos: .utility)

    private var files: [String] = []
    private var busy = false

    private let titleLabel = makeLabel("图库 · 相机 SD 卡", size: 16, weight: .bold)
    private let closeBtn = makeLabel("关闭", size: 13, weight: .semibold, color: Theme.green)
    private let statusLabel = makeLabel("正在连接相机…", size: 12, color: UIColor.white.withAlphaComponent(0.6))
    private let table = UITableView(frame: .zero, style: .plain)
    private let refreshBtn = makeLabel("刷新", size: 13, weight: .semibold, color: Theme.green)

    private let previewOverlay = UIView()
    private let previewImage = UIImageView()
    private let previewName = makeLabel("", size: 12, weight: .semibold)
    private let previewClose = makeLabel("关闭预览", size: 13, weight: .semibold, color: Theme.green)

    init(host: String) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.panel

        titleLabel.frame = CGRect(x: 16, y: 12, width: 220, height: 24)
        closeBtn.frame = CGRect(x: view.bounds.width - 60, y: 12, width: 48, height: 24)
        closeBtn.textAlignment = .right
        closeBtn.isUserInteractionEnabled = true
        closeBtn.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closeTapped)))
        refreshBtn.frame = CGRect(x: view.bounds.width - 120, y: 12, width: 44, height: 24)
        refreshBtn.textAlignment = .right
        refreshBtn.isUserInteractionEnabled = true
        refreshBtn.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(refreshTapped)))
        statusLabel.frame = CGRect(x: 16, y: 40, width: view.bounds.width - 32, height: 18)

        table.frame = CGRect(x: 0, y: 64, width: view.bounds.width, height: view.bounds.height - 64)
        table.backgroundColor = .clear
        table.separatorColor = UIColor.white.withAlphaComponent(0.12)
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")

        view.addSubview(titleLabel)
        view.addSubview(closeBtn)
        view.addSubview(refreshBtn)
        view.addSubview(statusLabel)
        view.addSubview(table)

        setupPreview()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        closeBtn.frame = CGRect(x: view.bounds.width - 60, y: 12, width: 48, height: 24)
        refreshBtn.frame = CGRect(x: view.bounds.width - 120, y: 12, width: 44, height: 24)
        statusLabel.frame = CGRect(x: 16, y: 40, width: view.bounds.width - 32, height: 18)
        table.frame = CGRect(x: 0, y: 64, width: view.bounds.width, height: view.bounds.height - 64)
        previewOverlay.frame = view.bounds
        previewImage.frame = CGRect(x: 12, y: 60, width: view.bounds.width - 24, height: view.bounds.height - 140)
        previewName.frame = CGRect(x: 16, y: 24, width: view.bounds.width - 32, height: 20)
        previewClose.frame = CGRect(x: 16, y: view.bounds.height - 56, width: view.bounds.width - 32, height: 30)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if files.isEmpty && !busy { reload() }
    }

    private func setupPreview() {
        previewOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.88)
        previewOverlay.isHidden = true
        previewImage.contentMode = .scaleAspectFit
        previewImage.backgroundColor = .black
        previewName.textColor = .white
        previewClose.textAlignment = .center
        previewClose.isUserInteractionEnabled = true
        previewClose.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closePreview)))
        previewOverlay.addSubview(previewName)
        previewOverlay.addSubview(previewImage)
        previewOverlay.addSubview(previewClose)
        view.addSubview(previewOverlay)
    }

    // MARK: - 动作

    @objc private func closeTapped() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func refreshTapped() {
        reload()
    }

    @objc private func closePreview() {
        previewOverlay.isHidden = true
        previewImage.image = nil
    }

    private func reload() {
        guard !busy else { return }
        busy = true
        statusLabel.text = "正在连接 \(host):21（相机热点）…"
        files = []
        table.reloadData()
        let h = host
        queue.async { [weak self] in
            var result: Result<[String], Error>
            do {
                let c = FTPClient(host: h)
                try c.connect()
                let names = try c.listNames()
                c.close()
                result = .success(names)
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                switch result {
                case .success(let names):
                    self.files = names.sorted()
                    self.statusLabel.text = names.isEmpty ? "相机 SD 卡里没有文件（或目录为空）" : "共 \(names.count) 个文件，点一个预览"
                    self.table.reloadData()
                case .failure(let e):
                    self.statusLabel.text = "连接失败：\(e)"
                }
            }
        }
    }

    private func openFile(_ name: String) {
        guard !busy else { return }
        busy = true
        statusLabel.text = "下载 \(name) …"
        let h = host
        queue.async { [weak self] in
            var data: Data?
            var errText = ""
            do {
                let c = FTPClient(host: h)
                try c.connect()
                data = try c.download(name)
                c.close()
            } catch {
                errText = "\(error)"
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                self.statusLabel.text = "共 \(self.files.count) 个文件，点一个预览"
                guard let d = data else {
                    self.statusLabel.text = "下载失败：\(errText)"
                    return
                }
                if let img = UIImage(data: d) {
                    self.previewName.text = "\(name)（\(d.count / 1024) KB）"
                    self.previewImage.image = img
                } else {
                    self.previewName.text = "\(name)（\(d.count / 1024) KB，非图片，无法预览）"
                    self.previewImage.image = nil
                }
                self.previewOverlay.isHidden = false
            }
        }
    }

    // MARK: - 表格

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return files.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.backgroundColor = .clear
        cell.textLabel?.text = files[indexPath.row]
        cell.textLabel?.textColor = .white
        cell.textLabel?.font = Theme.mono(13, .regular)
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        openFile(files[indexPath.row])
    }
}