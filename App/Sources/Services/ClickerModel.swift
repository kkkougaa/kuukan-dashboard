import AudioToolbox
import Foundation
import Observation
import UIKit

/// 클리커 캐릭터의 마음. 누르면 딸깍 소리와 함께 머리가 꾹 눌리고 말풍선을 띄운다.
/// 물·스트레칭·회의 알림도 이 캐릭터가 말풍선으로 알려준다.
@MainActor
@Observable
final class ClickerModel {
    private(set) var pressed = false
    private(set) var face = 0            // 눌렸을 때 표정 번호(pressedImages 안에서)
    private(set) var bubble: String?
    private(set) var bubbleIsReminder = false
    private(set) var bubbleID = 0

    private let settings: AppSettings
    private var lineIndex = -1
    private var hideTask: Task<Void, Never>?

    private var lastWater = Date()
    private var lastStretch = Date()

    // MARK: 캐릭터 그림 (꾹 눌러서 파일로 바꿀 수 있다)

    enum Part: String, CaseIterable, Identifiable {
        case body, face, pressed
        var id: String { rawValue }
        var label: String {
            switch self {
            case .body: return "몸"
            case .face: return "평소 얼굴"
            case .pressed: return "눌렸을 때 얼굴"
            }
        }
    }

    private(set) var bodyImage: UIImage?
    private(set) var faceImage: UIImage?
    private(set) var pressedImages: [UIImage] = []
    private(set) var customParts: Set<Part> = []

    private static var skinFolder: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("clicker", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static func customURL(_ p: Part) -> URL { skinFolder.appendingPathComponent("\(p.rawValue).png") }

    func reloadSkin() {
        func custom(_ p: Part) -> UIImage? {
            let u = Self.customURL(p)
            guard FileManager.default.fileExists(atPath: u.path) else { return nil }
            return UIImage(contentsOfFile: u.path)
        }
        customParts = Set(Part.allCases.filter { custom($0) != nil })
        bodyImage = custom(.body) ?? UIImage(named: "body")
        faceImage = custom(.face) ?? UIImage(named: "head1")
        if let p = custom(.pressed) {
            pressedImages = [p]
        } else {
            pressedImages = ["head2", "head4"].compactMap { UIImage(named: $0) }
        }
    }

    /// 파일 앱에서 고른 그림을 캐릭터 부위로 쓴다. 투명 배경 PNG 가 제일 잘 어울린다.
    func setPart(_ part: Part, from url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard let img = UIImage(data: data), let png = img.pngData() else {
            throw SpotifyError.message("그림 파일이 아니야.")
        }
        try png.write(to: Self.customURL(part), options: .atomic)
        reloadSkin()
    }

    func resetPart(_ part: Part) {
        try? FileManager.default.removeItem(at: Self.customURL(part))
        reloadSkin()
    }

    init(settings: AppSettings) {
        self.settings = settings
        reloadSkin()
    }

    func pressDown() {
        guard !pressed else { return }
        pressed = true
        face = pressedImages.isEmpty ? 0 : Int.random(in: 0..<pressedImages.count)
        if settings.clickerSound { AudioServicesPlaySystemSound(1104) }

        // 알림 말풍선이 떠 있으면 누르는 걸 '확인'으로 친다.
        if bubbleIsReminder {
            show("좋아, 잘했어!", reminder: false, seconds: 1.5)
            return
        }
        let lines = settings.clickerLines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return }
        var next = Int.random(in: 0..<lines.count)
        if lines.count > 1, next == lineIndex { next = (next + 1) % lines.count }
        lineIndex = next
        show(lines[next], reminder: false, seconds: 1.5)
    }

    func pressUp() { pressed = false }

    /// 알림처럼 사용자가 누를 때까지 남는 말풍선.
    func remind(_ text: String) { show(text, reminder: true, seconds: nil) }

    func say(_ text: String, seconds: Double = 4) { show(text, reminder: false, seconds: seconds) }

    private func show(_ text: String, reminder: Bool, seconds: Double?) {
        bubble = text
        bubbleIsReminder = reminder
        bubbleID += 1
        hideTask?.cancel()
        guard let seconds else { return }
        let id = bubbleID
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, self.bubbleID == id else { return }
            self.bubble = nil
            self.bubbleIsReminder = false
        }
    }

    /// 1초마다 불린다. 근무 시간 안에서만 물·스트레칭 알림을 띄운다.
    func tick(now: Date, workStart: Int, workEnd: Int) {
        let m = WorkdayStore.minutes(of: now)
        guard m >= workStart, m < workEnd else {
            lastWater = now; lastStretch = now
            return
        }
        guard !bubbleIsReminder else { return }
        if settings.waterEvery > 0, now.timeIntervalSince(lastWater) >= Double(settings.waterEvery * 60) {
            lastWater = now
            remind("물 마실 시간이야! 한 잔만~")
        } else if settings.stretchEvery > 0, now.timeIntervalSince(lastStretch) >= Double(settings.stretchEvery * 60) {
            lastStretch = now
            remind("일어나서 기지개 한 번 켜자!")
        }
    }
}
