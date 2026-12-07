import CoreText
import Observation
import SwiftUI

/// 대시보드 전체 글꼴. 설정에서 고르고, 형이 가진 글꼴 파일(.ttf/.otf)도 넣을 수 있다.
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

    static let shared = FontStore()

    var choice: Choice { didSet { d.set(choice.rawValue, forKey: "fontChoice") } }
    /// 가져온 글꼴의 글꼴 모음 이름(굵기 고르기에 쓴다).
    private(set) var customFamily: String?
    private(set) var lastError: String?

    private let d = UserDefaults.standard

    private init() {
        choice = Choice(rawValue: d.string(forKey: "fontChoice") ?? "") ?? .system
        if let name = d.string(forKey: "fontFile") {
            customFamily = Self.register(Self.folder.appendingPathComponent(name))
        }
        if choice == .custom && customFamily == nil { choice = .system }
    }

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("KuukanFonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 파일 앱에서 고른 글꼴을 들여와서 바로 쓴다.
    func importFont(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext) else {
            lastError = "글꼴 파일(.ttf, .otf)만 넣을 수 있어."
            return
        }
        let name = "font-\(UUID().uuidString.prefix(8)).\(ext)"
        let dest = Self.folder.appendingPathComponent(name)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            lastError = "글꼴 파일을 못 가져왔어."
            return
        }
        guard let family = Self.register(dest) else {
            try? FileManager.default.removeItem(at: dest)
            lastError = "이 글꼴은 읽을 수 없어."
            return
        }
        // 예전에 넣은 글꼴 파일은 지운다.
        if let old = d.string(forKey: "fontFile") {
            let oldURL = Self.folder.appendingPathComponent(old)
            CTFontManagerUnregisterFontsForURL(oldURL as CFURL, .process, nil)
            try? FileManager.default.removeItem(at: oldURL)
        }
        d.set(name, forKey: "fontFile")
        customFamily = family
        lastError = nil
        choice = .custom
    }

    /// 글꼴 파일을 이 앱에서 쓸 수 있게 등록하고, 글꼴 모음 이름을 돌려준다.
    private static func register(_ url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var err: Unmanaged<CFError>?
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, &err)
        guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descs.first,
              let family = CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String
        else { return nil }
        return family
    }

    func font(size: CGFloat, weight: Font.Weight) -> Font {
        switch choice {
        case .system: return .system(size: size, weight: weight)
        case .rounded: return .system(size: size, weight: weight, design: .rounded)
        case .gothic: return Font.custom("Apple SD Gothic Neo", fixedSize: size).weight(weight)
        case .myungjo: return Font.custom("AppleMyungjo", fixedSize: size).weight(weight)
        case .custom:
            guard let customFamily else { return .system(size: size, weight: weight) }
            return Font.custom(customFamily, fixedSize: size).weight(weight)
        }
    }
}

extension Font {
    /// 대시보드에서 쓰는 글꼴. 설정에서 고른 글꼴로 그린다.
    @MainActor
    static func app(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        FontStore.shared.font(size: size, weight: weight)
    }
}
