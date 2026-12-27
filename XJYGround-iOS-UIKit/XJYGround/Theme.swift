import UIKit

/// 全局配色/字体：仿 DJI GO 4 的深色 + 青绿主色
enum Theme {

    static let green = UIColor(red: 0.094, green: 0.788, blue: 0.392, alpha: 1.0)
    static let yellow = UIColor(red: 1.000, green: 0.757, blue: 0.008, alpha: 1.0)
    static let red = UIColor(red: 0.92, green: 0.24, blue: 0.23, alpha: 1.0)
    static let sky = UIColor(red: 0.35, green: 0.62, blue: 0.86, alpha: 1.0)
    static let ground = UIColor(red: 0.45, green: 0.30, blue: 0.16, alpha: 1.0)

    static let panel = UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
    static let card = UIColor(white: 1.0, alpha: 0.05)
    static let stroke = UIColor(white: 1.0, alpha: 0.10)

    static func text(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        return UIFont.systemFont(ofSize: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: UIFont.Weight = .semibold) -> UIFont {
        return UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}

/// 资源加载：优先读 bundle 里的 png（Resources 目录是文件夹引用），否则回落到 Asset Catalog
enum AssetLoader {

    static func image(_ name: String) -> UIImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = UIImage(contentsOfFile: url.path) {
            return img
        }
        return UIImage(named: name)
    }

    static func templateImage(_ name: String) -> UIImage? {
        return image(name)?.withRenderingMode(.alwaysTemplate)
    }
}
