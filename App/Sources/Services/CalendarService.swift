import Foundation
import Observation
import UserNotifications

struct Meeting: Identifiable, Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var location: String
}

/// 아웃룩 일정에서 다음 회의를 찾는다.
/// 두 가지 길: 마이크로소프트 로그인(회사가 허용해야 함) 또는 아웃룩 웹의 '일정 게시' 링크.
@MainActor
@Observable
final class CalendarService {
    private(set) var upcoming: [Meeting] = []
    private(set) var lastError: String?
    private(set) var graphSignedIn = false

    private let settings: AppSettings
    private var pollTask: Task<Void, Never>?

    static let redirectURI = "kuukan://ms-callback"

    init(settings: AppSettings) {
        self.settings = settings
        graphSignedIn = graphClient.isSignedIn
    }

    /// 지금 진행 중이 아닌, 다음에 시작하는 회의.
    func nextMeeting(after now: Date) -> Meeting? {
        upcoming.first { $0.start > now }
    }

    private var graphClient: OAuthClient {
        let tenant = settings.msTenant.isEmpty ? "organizations" : settings.msTenant
        return OAuthClient(config: OAuthConfig(
            name: "microsoft",
            authorizeURL: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/authorize")!,
            tokenURL: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token")!,
            clientID: settings.msClientID,
            redirectURI: Self.redirectURI,
            scopes: ["offline_access", "User.Read", "Calendars.Read"],
            sendScopeOnRefresh: true))
    }

    func signInGraph() async {
        do {
            try await graphClient.signIn()
            graphSignedIn = true
            lastError = nil
            await refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func signOutGraph() {
        graphClient.signOut()
        graphSignedIn = false
        upcoming = []
    }

    func start() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    func refresh() async {
        do {
            let now = Date()
            let until = now.addingTimeInterval(3 * 24 * 3600)
            let list: [Meeting]
            switch settings.calendarMode {
            case .graph:
                guard graphSignedIn else { return }
                list = try await fetchGraph(from: now.addingTimeInterval(-3600), to: until)
            case .ics:
                guard let url = URL(string: settings.icsURL.trimmingCharacters(in: .whitespaces)),
                      url.scheme != nil else { return }
                list = try await fetchICS(url: url, from: now.addingTimeInterval(-3600), to: until)
            }
            upcoming = list.filter { $0.end > now }.sorted { $0.start < $1.start }
            lastError = nil
            await scheduleNotifications()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: 마이크로소프트 일정

    private func fetchGraph(from: Date, to: Date) async throws -> [Meeting] {
        let token = try await graphClient.validAccessToken()
        let iso = ISO8601DateFormatter()
        var comps = URLComponents(string: "https://graph.microsoft.com/v1.0/me/calendarView")!
        comps.queryItems = [
            URLQueryItem(name: "startDateTime", value: iso.string(from: from)),
            URLQueryItem(name: "endDateTime", value: iso.string(from: to)),
            URLQueryItem(name: "$orderby", value: "start/dateTime"),
            URLQueryItem(name: "$top", value: "30"),
            URLQueryItem(name: "$select", value: "id,subject,start,end,location,isCancelled,showAs")
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("outlook.timezone=\"UTC\"", forHTTPHeaderField: "Prefer")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 {
            throw SpotifyError.message("회사 계정에서 일정 읽기를 허용하지 않았어. 일정 게시 링크를 써봐.")
        }
        guard code == 200 else { throw SpotifyError.message("일정 오류 \(code)") }

        struct DT: Decodable { let dateTime: String }
        struct Loc: Decodable { let displayName: String? }
        struct E: Decodable {
            let id: String; let subject: String?; let start: DT; let end: DT
            let location: Loc?; let isCancelled: Bool?; let showAs: String?
        }
        struct R: Decodable { let value: [E] }
        let r = try JSONDecoder().decode(R.self, from: data)

        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return r.value.compactMap { (e: E) -> Meeting? in
            guard e.isCancelled != true, e.showAs != "free",
                  let s = f.date(from: String(e.start.dateTime.prefix(19))),
                  let en = f.date(from: String(e.end.dateTime.prefix(19))) else { return nil }
            return Meeting(id: e.id, title: e.subject ?? "(제목 없음)", start: s, end: en,
                           location: e.location?.displayName ?? "")
        }
    }

    // MARK: 일정 게시 링크 (ics)

    private func fetchICS(url: URL, from: Date, to: Date) async throws -> [Meeting] {
        var u = url
        if u.scheme == "webcal", var c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
            c.scheme = "https"; u = c.url ?? u
        }
        let (data, resp) = try await URLSession.shared.data(from: u)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8) else {
            throw SpotifyError.message("일정 게시 링크를 못 읽었어.")
        }
        return ICSParser.meetings(in: text, from: from, to: to)
    }

    // MARK: 회의 전 알림 (앱이 잠깐 가려져 있어도 울리게)

    private func scheduleNotifications() async {
        let center = UNUserNotificationCenter.current()
        let ids = upcoming.prefix(20).map { "meeting-\($0.id)-\(Int($0.start.timeIntervalSince1970))" }
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("meeting-") }
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { !ids.contains($0) })

        let lead = TimeInterval(settings.meetingAlertMinutes * 60)
        for (m, id) in zip(upcoming.prefix(20), ids) where !pending.contains(id) {
            let fire = m.start.addingTimeInterval(-lead)
            guard fire > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(settings.meetingAlertMinutes)분 뒤 회의"
            content.body = m.location.isEmpty ? m.title : "\(m.title) · \(m.location)"
            content.sound = .default
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }
}
