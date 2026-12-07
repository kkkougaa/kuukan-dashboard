import Foundation
import Observation

/// 클리커 캐릭터의 상태. 캐릭터 그림·움직임은 neofreekemo 와 같은 클리커 화면(ClickerWeb)이 그리고,
/// 여기서는 가져온 .cvclk 파일 목록, 고른 캐릭터, 알림 말풍선을 다룬다.
@MainActor
@Observable
final class ClickerModel {
    /// 가져온 캐릭터 파일 하나. 원래 .cvclk 를 그대로 보관하고, 여는 건 클리커 화면이 한다.
    struct Entry: Codable, Identifiable, Equatable {
        var id: String
        var label: String
        var names: [String] = []
        var locked = false
        var error = ""
    }

    struct Speech: Equatable {
        let id: Int
        let text: String
    }

    private(set) var entries: [Entry] = []
    private(set) var selectedID: String = ""      // "" 이면 기본 캐릭터
    private(set) var selectedIndex: Int = 0
    /// 캐릭터를 다시 보내야 할 때 1씩 오른다.
    private(set) var revision = 0
    /// 캐릭터에게 시킬 말. id 가 바뀔 때마다 한 번 말한다.
    private(set) var speech: Speech?

    /// 캐릭터 자리: 화면 전체에서 캐릭터 칸 가운데의 위치(0~1). 없으면 오른쪽 아래.
    private(set) var placeX: Double?
    private(set) var placeY: Double?
    /// 캐릭터 크기(포인트).
    private(set) var charSize: Double = 150
    static let sizeRange: ClosedRange<Double> = 90...260

    /// 박자 신호를 클리커 화면으로 보내는 곳(클리커 화면이 채운다).
    @ObservationIgnored var beatSink: ((Double, Double) -> Void)?

    func beat(strength: Double, interval: Double) { beatSink?(strength, interval) }

    private let settings: AppSettings
    private let d = UserDefaults.standard
    private var speechCount = 0
    private var lastWater = Date()
    private var lastStretch = Date()
    private var pendingReminder: String?
    private var reminderRepeatAt: Date?
    private var repeats = 0

    static let maxFile = 200 * 1024 * 1024

    init(settings: AppSettings) {
        self.settings = settings
        if let data = d.data(forKey: "clickerEntries"),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = list.filter { FileManager.default.fileExists(atPath: Self.fileURL($0.id).path) }
        }
        let sel = d.string(forKey: "clickerSelected") ?? ""
        selectedID = entries.contains { $0.id == sel } ? sel : ""
        selectedIndex = max(0, d.integer(forKey: "clickerIndex"))
        if d.object(forKey: "clickerScreenX") != nil {
            placeX = d.double(forKey: "clickerScreenX")
            placeY = d.double(forKey: "clickerScreenY")
        }
        if d.object(forKey: "clickerSize") != nil {
            charSize = min(max(d.double(forKey: "clickerSize"), Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
        }
    }

    // MARK: 자리·크기

    func setPlace(x: Double, y: Double) {
        placeX = min(max(x, 0), 1); placeY = min(max(y, 0), 1)
        d.set(placeX, forKey: "clickerScreenX"); d.set(placeY, forKey: "clickerScreenY")
    }

    func setSize(_ v: Double) {
        charSize = min(max(v, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
        d.set(charSize, forKey: "clickerSize")
    }

    func resetPlace() {
        placeX = nil; placeY = nil; charSize = 150
        d.removeObject(forKey: "clickerScreenX"); d.removeObject(forKey: "clickerScreenY")
        d.removeObject(forKey: "clickerSize")
    }

    // MARK: 파일

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("KuukanClicker", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func fileURL(_ id: String) -> URL { folder.appendingPathComponent(id + ".cvclk") }

    func fileData(_ id: String) -> Data? {
        guard !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return nil }
        return try? Data(contentsOf: Self.fileURL(id), options: .mappedIfSafe)
    }

    var selectedLabel: String {
        guard let e = entries.first(where: { $0.id == selectedID }) else { return "기본 캐릭터" }
        if selectedIndex < e.names.count { return e.names[selectedIndex] }
        return e.label
    }

    /// 파일 앱에서 고른 .cvclk 를 들여온다. 파츠 파일(.cvpart)이나 모르는 파일은 거절한다.
    @discardableResult
    func importFile(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let bad = "읽을 수 없는 파일이야. 클리커에서 내보낸 .cvclk 가 맞는지 봐줘."
        guard data.count >= 12, data.count <= Self.maxFile else { throw SpotifyError.message(bad) }
        let bytes = [UInt8](data.prefix(8))
        let locked = bytes == Array("BCVCLK2\n".utf8)
        let parts = bytes == Array("BCVPART1".utf8)
        let skip = data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        let json = [UInt8](data.prefix(skip + 1)).last == UInt8(ascii: "{")
        if parts { throw SpotifyError.message("파츠만 담긴 파일(.cvpart)이야. 캐릭터 파일(.cvclk)을 골라줘.") }
        guard locked || json else { throw SpotifyError.message(bad) }
        let id = UUID().uuidString.lowercased()
        try data.write(to: Self.fileURL(id), options: .atomic)
        entries.append(Entry(id: id, label: url.deletingPathExtension().lastPathComponent))
        saveEntries()
        select(id, index: 0)
        return id
    }

    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: Self.fileURL(id))
        entries.removeAll { $0.id == id }
        saveEntries()
        if selectedID == id { select("", index: 0) }
    }

    func select(_ id: String, index: Int) {
        selectedID = id
        selectedIndex = max(0, index)
        d.set(id, forKey: "clickerSelected")
        d.set(selectedIndex, forKey: "clickerIndex")
        revision += 1
    }

    /// 클리커 화면이 파일을 열어 본 결과(안에 든 캐릭터 이름, 실패 이유).
    func note(_ id: String, names: [String], locked: Bool, error: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        var e = entries[i]
        if !names.isEmpty { e.names = names.map { String($0.prefix(60)) } }
        e.locked = locked
        e.error = error
        if e != entries[i] { entries[i] = e; saveEntries() }
    }

    func settingsChanged() { revision += 1 }

    private func saveEntries() {
        if let data = try? JSONEncoder().encode(entries) { d.set(data, forKey: "clickerEntries") }
    }

    // MARK: 말풍선

    func say(_ text: String) {
        speechCount += 1
        speech = Speech(id: speechCount, text: text)
    }

    /// 알림: 한 번 말하고, 캐릭터를 누를 때까지 1분마다 다시 말한다(최대 3번).
    func remind(_ text: String) {
        pendingReminder = text
        reminderRepeatAt = Date().addingTimeInterval(60)
        repeats = 0
        say(text)
    }

    /// 캐릭터를 누르면 알림을 확인한 걸로 친다.
    func clicked() {
        guard pendingReminder != nil else { return }
        pendingReminder = nil
        reminderRepeatAt = nil
    }

    /// 1초마다 불린다. 근무 시간 안에서만 물·스트레칭 알림을 띄운다.
    func tick(now: Date, workStart: Int, workEnd: Int) {
        if let text = pendingReminder, let at = reminderRepeatAt, now >= at {
            repeats += 1
            if repeats >= 2 {
                pendingReminder = nil; reminderRepeatAt = nil
            } else {
                reminderRepeatAt = now.addingTimeInterval(60)
            }
            say(text)
        }
        let m = WorkdayStore.minutes(of: now)
        guard m >= workStart, m < workEnd else {
            lastWater = now; lastStretch = now
            return
        }
        guard pendingReminder == nil else { return }
        if settings.waterEvery > 0, now.timeIntervalSince(lastWater) >= Double(settings.waterEvery * 60) {
            lastWater = now
            remind("물 마실 시간이야! 한 잔만~")
        } else if settings.stretchEvery > 0, now.timeIntervalSince(lastStretch) >= Double(settings.stretchEvery * 60) {
            lastStretch = now
            remind("일어나서 기지개 한 번 켜자!")
        }
    }
}
