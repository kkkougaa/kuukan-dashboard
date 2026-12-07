import SwiftUI
import UIKit
import UserNotifications

@main
struct KuukanApp: App {
    @State private var settings: AppSettings
    @State private var workday: WorkdayStore
    @State private var spotify: SpotifyService
    @State private var calendar: CalendarService
    @State private var weather: WeatherService
    @State private var media: MediaStore
    @State private var clicker: ClickerModel
    @State private var lyrics = LyricsService()

    init() {
        let s = AppSettings()
        _settings = State(initialValue: s)
        _workday = State(initialValue: WorkdayStore(settings: s))
        _spotify = State(initialValue: SpotifyService(settings: s))
        _calendar = State(initialValue: CalendarService(settings: s))
        _weather = State(initialValue: WeatherService())
        _media = State(initialValue: MediaStore())
        _clicker = State(initialValue: ClickerModel(settings: s))
    }

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environment(settings)
                .environment(workday)
                .environment(spotify)
                .environment(calendar)
                .environment(weather)
                .environment(media)
                .environment(clicker)
                .environment(lyrics)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .task {
                    // 책상 밑에 세워 두는 화면이라 자동 잠금을 끈다.
                    UIApplication.shared.isIdleTimerDisabled = true
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                    spotify.start()
                    calendar.start()
                    weather.start()
                }
        }
    }
}
