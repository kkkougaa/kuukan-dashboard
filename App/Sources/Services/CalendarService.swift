import Foundation
import Observation
import UserNotifications

struct Meeting: Identifiable, Equatable, Codable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var location: String
    var calendar: String = ""
    /// 형이 이 기기에만 직접 추가한 일정(아웃룩에는 안 올라간다).
    var local: Bool = false
    /// 온라인 회의(Teams 등) 참여 링크. 없으면 nil.
    var joinURL: String? = nil
}

/// 마이크로소프트 계정에서 볼 수 있는 일정(캘린더) 하나. 남이 공유해 준 팀 일정도 여기 들어온다.
struct OutlookCalendar: Identifiable, Equatable {
    var id: String
    var name: String
    var owner: String
    var isDefault: Bool
}

/// 아웃룩 일정에서 다음 회의를 찾는다.
/// 두 가지 길: 마이크로소프트 로그인(회사가 허용해야 함) 또는 아웃룩 웹의 '일정 게시' 링크.
@MainActor
@Observable
final class CalendarService {
    /// 아웃룩(또는 일정 게시 링크)에서 받은 일정.
    private(set) var remote: [Meeting] = []
    /// 이 기기에만 저장한 일정.
    private(set) var locals: [Meeting] = []

    /// 받은 일정 + 직접 추가한 일정, 시작 순.
    var upcoming: [Meeting] {
        let now = Date()
        return (remote + locals.filter { $0.end > now }).sorted { $0.start < $1.start }
    }
    private(set) var lastError: String?
    private(set) var graphSignedIn = false
    /// 로그인한 계정이 볼 수 있는 일정 목록(내 일정 + 공유받은 일정).
    private(set) var calendars: [OutlookCalendar] = []
    private(set) var loadingCalendars = false

    private let settings: AppSettings
    private var pollTask: Task<Void, Never>?

    static let redirectURI = "kuukan://ms-callback"

    init(settings: AppSettings) {
        self.settings = settings
        graphSignedIn = graphClient.isSignedIn
        if let data = UserDefaults.standard.data(forKey: "localMeetings"),
           let list = try? JSONDecoder().decode([Meeting].self, from: data) {
            // 하루 넘게 지난 건 버린다.
            locals = list.filter { $0.end > Date().addingTimeInterval(-24 * 3600) }
        }
    }

    // MARK: 직접 추가한 일정 (이 기기에만)

    func addLocal(title: String, start: Date, end: Date, location: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        locals.append(Meeting(id: "local-" + UUID().uuidString, title: t.isEmpty ? "(제목 없음)" : t,
                              start: start, end: max(end, start.addingTimeInterval(60)),
                              location: location.trimmingCharacters(in: .whitespacesAndNewlines),
                              calendar: "직접 추가", local: true))
        saveLocals()
    }

    func removeLocal(_ id: String) {
        locals.removeAll { $0.id == id }
        saveLocals()
    }

    private func saveLocals() {
        if let data = try? JSONEncoder().encode(locals) { UserDefaults.standard.set(data, forKey: "localMeetings") }
        Task { await scheduleNotifications() }
    }

    /// 이 회의와 시간이 겹치는 다른 회의들.
    func overlaps(_ m: Meeting) -> [Meeting] {
        upcoming.filter { $0.id != m.id && $0.start < m.end && m.start < $0.end }
    }

    /// 지금 하고 있는 회의(여러 개면 가장 늦게 시작한 것).
    func currentMeeting(at now: Date) -> Meeting? {
        upcoming.filter { $0.start <= now && $0.end > now }.max { $0.start < $1.start }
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
            scopes: ["offline_access", "User.Read", "Calendars.Read"]
                + (settings.msSharedCalendars ? ["Calendars.Read.Shared"] : []),
            sendScopeOnRefresh: true))
    }

    func signInGraph() async {
        do {
            try await graphClient.signIn()
            graphSignedIn = true
            lastError = nil
            await loadCalendars()
            await refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func signOutGraph() {
        graphClient.signOut()
        graphSignedIn = false
        remote = []
        calendars = []
    }

    // MARK: 볼 일정 고르기

    /// 지금 보고 있는 일정 아이디들. 아무것도 안 골랐으면 내 기본 일정.
    var selectedCalendarIDs: Set<String> {
        if !settings.msCalendarIDs.isEmpty { return Set(settings.msCalendarIDs) }
        return Set(calendars.filter(\.isDefault).map(\.id))
    }

    func isSelected(_ c: OutlookCalendar) -> Bool { selectedCalendarIDs.contains(c.id) }

    func setSelected(_ c: OutlookCalendar, _ on: Bool) {
        var ids = selectedCalendarIDs
        if on { ids.insert(c.id) } else { ids.remove(c.id) }
        // 하나도 안 남으면 기본 일정으로 돌아간다.
        settings.msCalendarIDs = calendars.map(\.id).filter { ids.contains($0) }
        Task { await refresh() }
    }

    /// 내 일정과 공유받은 일정 목록을 받아 온다. 일정 그룹(다른 일정, 사람 일정 등) 안에 있는 것까지 다 모은다.
    func loadCalendars() async {
        guard graphSignedIn else { return }
        loadingCalendars = true
        defer { loadingCalendars = false }
        struct Addr: Decodable { let name: String?; let address: String? }
        struct C: Decodable { let id: String; let name: String?; let owner: Addr?; let isDefaultCalendar: Bool? }
        struct G: Decodable { let calendars: [C]? }
        struct R<T: Decodable>: Decodable { let value: [T] }
        do {
            let sel = "id,name,owner,isDefaultCalendar"
            let mine: R<C> = try await graphGET("me/calendars?$select=\(sel)&$top=100")
            var all = mine.value
            if let groups: R<G> = try? await graphGET("me/calendarGroups?$expand=calendars($select=\(sel))&$top=50") {
                all += groups.value.flatMap { $0.calendars ?? [] }
            }
            var seen = Set<String>()
            calendars = all.compactMap { c in
                guard seen.insert(c.id).inserted else { return nil }
                return OutlookCalendar(id: c.id, name: c.name ?? "(이름 없음)",
                                       owner: c.owner?.name ?? c.owner?.address ?? "",
                                       isDefault: c.isDefaultCalendar ?? false)
            }
            .sorted { ($0.isDefault ? 0 : 1, $0.name) < ($1.isDefault ? 0 : 1, $1.name) }
            // 없어진 일정은 골라둔 목록에서도 뺀다.
            let known = Set(calendars.map(\.id))
            let kept = settings.msCalendarIDs.filter { known.contains($0) }
            if kept != settings.msCalendarIDs { settings.msCalendarIDs = kept }
        } catch {
            lastError = error.localizedDescription
            graphSignedIn = graphClient.isSignedIn
        }
    }

    private func graphGET<T: Decodable>(_ path: String, timezoneUTC: Bool = false) async throws -> T {
        let token = try await graphClient.validAccessToken()
        guard let url = URL(string: "https://graph.microsoft.com/v1.0/" + path) else {
            throw SpotifyError.message("일정 주소가 이상해.")
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if timezoneUTC { req.setValue("outlook.timezone=\"UTC\"", forHTTPHeaderField: "Prefer") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 {
            throw SpotifyError.message("마이크로소프트 로그인이 풀렸어. 설정에서 연결 끊기 → 다시 로그인해줘.")
        }
        if code == 403 {
            throw SpotifyError.message("이 일정을 읽을 권한이 없어. 앱 등록에 Calendars.Read.Shared 를 넣고 다시 로그인해줘.")
        }
        guard code == 200 else { throw GraphStatus(code: code) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct GraphStatus: LocalizedError {
        let code: Int
        var errorDescription: String? { "일정 오류 \(code)" }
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
            remote = list.filter { $0.end > now }
            lastError = nil
            await scheduleNotifications()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: 마이크로소프트 일정

    private func fetchGraph(from: Date, to: Date) async throws -> [Meeting] {
        if calendars.isEmpty { await loadCalendars() }
        let iso = ISO8601DateFormatter()
        let query = "startDateTime=\(iso.string(from: from))&endDateTime=\(iso.string(from: to))"
            + "&$orderby=start/dateTime&$top=50"
            + "&$select=id,subject,start,end,location,isCancelled,showAs,isOnlineMeeting,onlineMeeting,onlineMeetingUrl"
        let picked = settings.msCalendarIDs
        // 고른 게 없으면 내 기본 일정(초대받은 회의도 여기 다 들어온다).
        var targets: [(path: String, name: String)] = []
        if picked.isEmpty {
            targets = [("me/calendarView?" + query, "")]
        } else {
            for id in picked {
                let enc = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? id
                let name = calendars.first { $0.id == id }.map { $0.isDefault ? "" : $0.name } ?? ""
                targets.append(("me/calendars/\(enc)/calendarView?" + query, name))
            }
        }

        struct DT: Decodable { let dateTime: String }
        struct Loc: Decodable { let displayName: String? }
        struct E: Decodable {
            let id: String; let subject: String?; let start: DT; let end: DT
            let location: Loc?; let isCancelled: Bool?; let showAs: String?
            let onlineMeeting: Online?; let onlineMeetingUrl: String?
        }
        struct Online: Decodable { let joinUrl: String? }
        struct R: Decodable { let value: [E] }

        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"

        var out: [Meeting] = []
        var seen = Set<String>()
        var firstError: Error?
        var anyOK = false
        for t in targets {
            let r: R
            do { r = try await graphGET(t.path, timezoneUTC: true); anyOK = true }
            catch { if firstError == nil { firstError = error }; continue }
            for e in r.value {
                guard e.isCancelled != true, e.showAs != "free",
                      let s = f.date(from: String(e.start.dateTime.prefix(19))),
                      let en = f.date(from: String(e.end.dateTime.prefix(19))) else { continue }
                let title = e.subject ?? "(제목 없음)"
                // 같은 회의가 내 일정과 팀 일정에 둘 다 있으면 한 번만.
                guard seen.insert("\(title)|\(Int(s.timeIntervalSince1970))").inserted else { continue }
                out.append(Meeting(id: e.id, title: title, start: s, end: en,
                                   location: e.location?.displayName ?? "", calendar: t.name,
                                   joinURL: e.onlineMeeting?.joinUrl ?? e.onlineMeetingUrl))
            }
        }
        if !anyOK, let firstError {
            graphSignedIn = graphClient.isSignedIn
            throw firstError
        }
        return out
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
        let soon = upcoming
        let ids = soon.prefix(20).map { "meeting-\($0.id)-\(Int($0.start.timeIntervalSince1970))" }
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("meeting-") }
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { !ids.contains($0) })

        let lead = TimeInterval(settings.meetingAlertMinutes * 60)
        for (m, id) in zip(soon.prefix(20), ids) where !pending.contains(id) {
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
