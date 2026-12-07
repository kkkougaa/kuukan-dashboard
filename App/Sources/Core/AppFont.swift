import CoreText
import Observation
import SwiftUI

/// 대시보드 전체 글꼴. 일반 글씨와 굵은 글씨를 따로 고를 수 있고, 형이 가진 글꼴 파일(.ttf/.otf)도 넣을 수 있다.
@MainActor
@Observable
final class FontStore {
    enum Choice: String, CaseIterable, Identifiable {
        case system, rounded, gothic, myungjo, custom
        var id: String { rawValue }
        var label: String {
            switch self {
            case .system: "기본"
            case .rounded: "둥근 글씨"
            case .gothic: "산돌고딕 Neo"
            case .myungjo: "명조"
            case .custom: "가져온 글꼴"
            }
        }
    }

    /// 일반 글씨용, 굵은 글씨용.
    enum Role: String, CaseIterable, Identifiable {
        case regular, bold
        var id: String { rawValue }
        var label: String { self == .regular ? "일반 글씨" : "굵은 글씨" }
    }

    /// 글꼴 한 칸(일반 또는 굵게)의 설정.
    struct Slot: Equatable {
        var choice: Choice = .system
        /// 가져온 글꼴 파일의 글꼴 이름(PostScript 이름)과 보여줄 이름.
        var customName: String?
        var displayName: String?
    }

    static let shared = FontStore()

    private(set) var slots: [Role: Slot] = [:]
    private(set) var lastError: String?

    private let d = UserDefaults.standard

    private init() {
        for role in Role.allCases {
            var slot = Slot()
            slot.choice = Choice(rawValue: d.string(forKey: "font.\(role.rawValue).choice") ?? "") ?? .system
            if let file = d.string(forKey: "font.\(role.rawValue).file"),
               let names = Self.register(Self.folder.appendingPathComponent(file)) {
                slot.customName = names.postScript
                slot.displayName = names.display
            }
            if slot.choice == .custom && slot.customName == nil { slot.choice = .system }
            slots[role] = slot
        }
    }

    func slot(_ role: Role) -> Slot { slots[role] ?? Slot() }

    func setChoice(_ choice: Choice, for role: Role) {
        var s = slot(role)
        guard choice != .custom || s.customName != nil else { return }
        s.choice = choice
        slots[role] = s
        d.set(choice.rawValue, forKey: "font.\(role.rawValue).choice")
    }

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("KuukanFonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 파일 앱에서 고른 글꼴을 들여와서 그 칸(일반/굵게)에 바로 쓴다.
    func importFont(_ url: URL, for role: Role) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext) else {
            lastError = "글꼴 파일(.ttf, .otf)만 넣을 수 있어."
            return
        }
        let file = "\(role.rawValue)-\(UUID().uuidString.prefix(8)).\(ext)"
        let dest = Self.folder.appendingPathComponent(file)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            lastError = "글꼴 파일을 못 가져왔어."
            return
        }
        guard let names = Self.register(dest) else {
            try? FileManager.default.removeItem(at: dest)
            lastError = "이 글꼴은 읽을 수 없어."
            return
        }
        // 이 칸에 예전에 넣은 글꼴 파일은 지운다(다른 칸이 같은 파일을 쓰진 않는다).
        if let old = d.string(forKey: "font.\(role.rawValue).file") {
            let oldURL = Self.folder.appendingPathComponent(old)
            CTFontManagerUnregisterFontsForURL(oldURL as CFURL, .process, nil)
            try? FileManager.default.removeItem(at: oldURL)
        }
        d.set(file, forKey: "font.\(role.rawValue).file")
        var s = slot(role)
        s.customName = names.postScript
        s.displayName = names.display
        slots[role] = s
        lastError = nil
        setChoice(.custom, for: role)
    }

    /// 글꼴 파일을 이 앱에서 쓸 수 있게 등록하고, 첫 글꼴의 이름을 돌려준다.
    private static func register(_ url: URL) -> (postScript: String, display: String)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var err: Unmanaged<CFError>?
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, &err)
        guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descs.first,
              let ps = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String
        else { return nil }
        let display = (CTFontDescriptorCopyAttribute(first, kCTFontDisplayNameAttribute) as? String) ?? ps
        return (ps, display)
    }

    private static let boldWeights: [Font.Weight] = [.semibold, .bold, .heavy, .black]

    func font(size: CGFloat, weight: Font.Weight) -> Font {
        let role: Role = Self.boldWeights.contains(weight) ? .bold : .regular
        let s = slot(role)
        switch s.choice {
        case .system: return .system(size: size, weight: weight)
        case .rounded: return .system(size: size, weight: weight, design: .rounded)
        case .gothic: return Font.custom("Apple SD Gothic Neo", fixedSize: size).weight(weight)
        case .myungjo: return Font.custom("AppleMyungjo", fixedSize: size).weight(weight)
        case .custom:
            // 가져온 글꼴은 그 파일 모양 그대로 쓴다(굵은 칸에는 굵은 글꼴 파일을 넣으면 된다).
            guard let name = s.customName else { return .system(size: size, weight: weight) }
            return Font.custom(name, fixedSize: size)
        }
    }
}

extension Font {
    /// 대시보드에서 쓰는 글꼴. 설정에서 고른 일반/굵은 글꼴로 그린다.
    @MainActor
    static func app(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        FontStore.shared.font(size: size, weight: weight)
    }
}
