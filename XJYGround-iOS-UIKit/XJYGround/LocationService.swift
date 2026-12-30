import Foundation
import CoreLocation

/// 手机定位服务：只用于地图显示（首次给地图定位到手机附近；飞机没 GPS 时地图跟手机位置）。
/// 需要 Info.plist 里的 NSLocationWhenInUseUsageDescription。
final class LocationService: NSObject, CLLocationManagerDelegate {

    static let shared = LocationService()

    private let manager = CLLocationManager()
    private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    private(set) var location: CLLocation?

    /// 每次收到手机定位回调（主线程）
    var onUpdate: ((CLLocation) -> Void)?
    /// 权限状态变化回调（主线程）
    var onAuthChange: ((CLAuthorizationStatus) -> Void)?

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 2
        authorizationStatus = CLLocationManager.authorizationStatus()
    }

    /// 请求「使用 App 期间」定位权限；已授权则直接开始更新位置。
    func requestPermissionAndStart() {
        let status = CLLocationManager.authorizationStatus()
        authorizationStatus = status
        switch status {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
        case .denied, .restricted:
            break
        @unknown default:
            break
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    // MARK: - CLLocationManagerDelegate（iOS 13 API）

    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        authorizationStatus = status
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.onAuthChange?(status)
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                manager.startUpdatingLocation()
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        location = loc
        DispatchQueue.main.async { [weak self] in
            self?.onUpdate?(loc)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 定位失败不打断地面站；下次系统回调会继续更新
    }
}

/// 坐标纠偏：WGS84（GPS/飞控/手机 CLLocation）→ GCJ02（国内地图瓦片，高德/ Bing 中国等）。
/// 不在国内范围直接原样返回，避免国外飞行时被误偏移。
enum MapCoordinate {

    /// 如果实测 Bing 瓦片与标记仍有偏移，可把这里改成 false 对比测试。
    static let chinaOffsetEnabled = true

    static func outOfChina(lat: Double, lon: Double) -> Bool {
        return lon < 72.004 || lon > 137.8347 || lat < 0.8293 || lat > 55.8271
    }

    static func gcj02FromWGS84(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        guard chinaOffsetEnabled, !outOfChina(lat: lat, lon: lon) else {
            return (lat, lon)
        }
        let a = 6378245.0
        let ee = 0.00669342162296594323
        var dLat = transformLat(lon - 105.0, lat - 35.0)
        var dLon = transformLon(lon - 105.0, lat - 35.0)
        let radLat = lat / 180.0 * Double.pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * Double.pi)
        dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * Double.pi)
        return (lat + dLat, lon + dLon)
    }

    private static func transformLat(_ x: Double, _ y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * Double.pi) + 40.0 * sin(y / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * Double.pi) + 320.0 * sin(y * Double.pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    private static func transformLon(_ x: Double, _ y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * Double.pi) + 40.0 * sin(x / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * Double.pi) + 300.0 * sin(x / 30.0 * Double.pi)) * 2.0 / 3.0
        return ret
    }
}
