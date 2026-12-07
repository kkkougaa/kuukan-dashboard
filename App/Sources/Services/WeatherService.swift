import CoreLocation
import Foundation
import Observation

/// 무료 날씨 서비스(오픈메테오)에서 지금 날씨와 오늘 최고·최저 기온을 받는다. 열쇠가 필요 없다.
@MainActor
@Observable
final class WeatherService: NSObject, CLLocationManagerDelegate {
    struct Now: Equatable {
        var temp: Double
        var high: Double
        var low: Double
        var code: Int
    }

    private(set) var now: Now?
    private let manager = CLLocationManager()
    private var coord = CLLocationCoordinate2D(latitude: 37.5665, longitude: 126.9780) // 위치를 못 받으면 서울
    private var pollTask: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func start() {
        manager.requestWhenInUseAuthorization()
        manager.requestLocation()
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(1800))
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        Task { @MainActor in
            self.coord = c
            await self.refresh()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.manager.requestLocation() }
    }

    func refresh() async {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            URLQueryItem(name: "latitude", value: String(coord.latitude)),
            URLQueryItem(name: "longitude", value: String(coord.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1")
        ]
        struct Cur: Decodable { let temperature_2m: Double; let weather_code: Int }
        struct Day: Decodable { let temperature_2m_max: [Double]; let temperature_2m_min: [Double] }
        struct R: Decodable { let current: Cur; let daily: Day }
        guard let res = try? await URLSession.shared.data(from: c.url!),
              let r = try? JSONDecoder().decode(R.self, from: res.0) else { return }
        now = Now(temp: r.current.temperature_2m,
                  high: r.daily.temperature_2m_max.first ?? r.current.temperature_2m,
                  low: r.daily.temperature_2m_min.first ?? r.current.temperature_2m,
                  code: r.current.weather_code)
    }

    /// 날씨 코드 → (설명, 그림 이름)
    static func describe(_ code: Int) -> (String, String) {
        switch code {
        case 0: return ("맑음", "sun.max.fill")
        case 1, 2: return ("구름 조금", "cloud.sun.fill")
        case 3: return ("흐림", "cloud.fill")
        case 45, 48: return ("안개", "cloud.fog.fill")
        case 51...57: return ("이슬비", "cloud.drizzle.fill")
        case 61...67, 80...82: return ("비", "cloud.rain.fill")
        case 71...77, 85, 86: return ("눈", "cloud.snow.fill")
        case 95...99: return ("뇌우", "cloud.bolt.rain.fill")
        default: return ("날씨", "cloud.fill")
        }
    }
}
