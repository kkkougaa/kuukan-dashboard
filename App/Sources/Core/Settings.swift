import Foundation
import Observation

/// 설정 화면에서 바꾸는 값들. 전부 기기 안(UserDefaults)에 저장한다.
@MainActor
@Observable
final class AppSettings {
    private let d = UserDefaults.standard

    // 스포티파이
    var spotifyClientID: String { didSet { d.set(spotifyClientID, forKey: "spotifyClientID") } }

    // 일정: 마이크로소프트 로그인 또는 일정 게시 링크
    var calendarMode: CalendarMode { didSet { d.set(calendarMode.rawValue, forKey: "calendarMode") } }
    var msClientID: String { didSet { d.set(msClientID, forKey: "msClientID") } }
    var msTenant: String { didSet { d.set(msTenant, forKey: "msTenant") } }
    var icsURL: String { didSet { d.set(icsURL, forKey: "icsURL") } }
    /// 마이크로소프트 로그인일 때 볼 일정(캘린더) 아이디들. 비어 있으면 내 기본 일정만.
    /// 남이 공유해 준 일정까지 읽는 권한(Calendars.Read.Shared)을 요청할지. 회사에서 이 권한을 승인해 줘야 한다.
    var msSharedCalendars: Bool { didSet { d.set(msSharedCalendars, forKey: "msSharedCalendars") } }
    var msCalendarIDs: [String] { didSet { d.set(msCalendarIDs, forKey: "msCalendarIDs") } }
    var meetingAlertMinutes: Int { didSet { d.set(meetingAlertMinutes, forKey: "meetingAlertMinutes") } }

    // 근무 시간(분 단위, 0시 기준)
    var workStart: Int { didSet { d.set(workStart, forKey: "workStart") } }
    var workEnd: Int { didSet { d.set(workEnd, forKey: "workEnd") } }

    // 알림
    var waterEvery: Int { didSet { d.set(waterEvery, forKey: "waterEvery") } }       // 분, 0 이면 끔
    var stretchEvery: Int { didSet { d.set(stretchEvery, forKey: "stretchEvery") } } // 분, 0 이면 끔

    // 클리커
    var clickerSound: Bool { didSet { d.set(clickerSound, forKey: "clickerSound") } }
    /// 앨범아트 크기(포인트). 앨범아트를 두 손가락으로 오므리거나 설정에서 바꾼다.
    /// 노래에 맞춰 클리커가 머리를 까딱이는지, 박자를 얼마나 당기거나 늦출지(밀리초).
    var clickerBeat: Bool { didSet { d.set(clickerBeat, forKey: "clickerBeat") } }
    var beatOffset: Int { didSet { d.set(beatOffset, forKey: "beatOffset") } }
    /// 퇴근길 비·눈 알림과 그 시각(자정부터 분). 기본 18:58.
    var rainAlert: Bool { didSet { d.set(rainAlert, forKey: "rainAlert") } }
    var rainAlertTime: Int { didSet { d.set(rainAlertTime, forKey: "rainAlertTime") } }
    var showLyrics: Bool { didSet { d.set(showLyrics, forKey: "showLyrics") } }
    var albumArtSize: Double { didSet { d.set(albumArtSize, forKey: "albumArtSize") } }
    static let albumArtRange: ClosedRange<Double> = 200...450

    init() {
        spotifyClientID = d.string(forKey: "spotifyClientID") ?? ""
        calendarMode = CalendarMode(rawValue: d.string(forKey: "calendarMode") ?? "") ?? .ics
        msClientID = d.string(forKey: "msClientID") ?? ""
        msTenant = d.string(forKey: "msTenant") ?? "organizations"
        icsURL = d.string(forKey: "icsURL") ?? ""
        msCalendarIDs = d.stringArray(forKey: "msCalendarIDs") ?? []
        msSharedCalendars = d.bool(forKey: "msSharedCalendars")
        clickerBeat = d.object(forKey: "clickerBeat") == nil ? true : d.bool(forKey: "clickerBeat")
        beatOffset = d.integer(forKey: "beatOffset")
        rainAlert = d.object(forKey: "rainAlert") == nil ? true : d.bool(forKey: "rainAlert")
        rainAlertTime = d.object(forKey: "rainAlertTime") == nil ? 18 * 60 + 58 : d.integer(forKey: "rainAlertTime")
        showLyrics = d.object(forKey: "showLyrics") == nil ? true : d.bool(forKey: "showLyrics")
        albumArtSize = d.object(forKey: "albumArtSize") == nil ? 340 : d.double(forKey: "albumArtSize")
        meetingAlertMinutes = d.object(forKey: "meetingAlertMinutes") as? Int ?? 5
        workStart = d.object(forKey: "workStart") as? Int ?? 9 * 60
        workEnd = d.object(forKey: "workEnd") as? Int ?? 18 * 60
        waterEvery = d.object(forKey: "waterEvery") as? Int ?? 60
        stretchEvery = d.object(forKey: "stretchEvery") as? Int ?? 90
        clickerSound = d.object(forKey: "clickerSound") as? Bool ?? true
    }
}

enum CalendarMode: String, CaseIterable, Identifiable {
    case graph, ics
    var id: String { rawValue }
    var label: String {
        switch self {
        case .graph: return "마이크로소프트 로그인"
        case .ics: return "일정 게시 링크"
        }
    }
}

/// 오늘의 퇴근 시간. 야근 설정은 그날만 살아 있고 다음 날엔 정시로 돌아간다.
@MainActor
@Observable
final class WorkdayStore {
    private let d = UserDefaults.standard
    private let settings: AppSettings

    private(set) var overrideEnd: Int?

    init(settings: AppSettings) {
        self.settings = settings
        if d.string(forKey: "overrideDay") == Self.dayKey(Date()) {
            overrideEnd = d.object(forKey: "overrideEnd") as? Int
        }
    }

    var start: Int { settings.workStart }
    var end: Int { overrideEnd ?? settings.workEnd }
    var isOvertime: Bool { end > settings.workEnd }

    func setToday(end: Int?) {
        overrideEnd = end
        d.set(Self.dayKey(Date()), forKey: "overrideDay")
        if let end { d.set(end, forKey: "overrideEnd") } else { d.removeObject(forKey: "overrideEnd") }
    }

    /// 날짜가 바뀌었으면 야근 설정을 지운다.
    func rollOverIfNeeded(now: Date) {
        if overrideEnd != nil, d.string(forKey: "overrideDay") != Self.dayKey(now) {
            overrideEnd = nil
            d.removeObject(forKey: "overrideEnd")
        }
    }

    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    static func minutes(of date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    static func hhmm(_ m: Int) -> String {
        String(format: "%02d:%02d", (m / 60) % 24, m % 60)
    }
}
