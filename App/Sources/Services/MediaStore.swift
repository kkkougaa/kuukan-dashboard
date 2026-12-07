import AVFoundation
import Foundation
import ImageIO
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 형이 고른 사진·움짤·영상 하나를 앱 안에 복사해 두고, 자르기·배치 설정과 함께 보여준다.
@MainActor
@Observable
final class MediaStore {
    enum Kind: String { case image, gif, video, youtube }
    enum Fit: String { case fill, center }   // 꽉 차게 자르기 / 가운데 두고 배경색

    private(set) var kind: Kind?
    private(set) var fileURL: URL?
    private(set) var aspect: CGFloat = 1      // 원본 가로÷세로
    private(set) var youtubeID: String?
    private(set) var loading = false
    var lastError: String?

    // 배치. 확대 배율과, 칸 크기에 대한 비율로 적은 이동 거리.
    var fit: Fit { didSet { save() } }
    var zoom: CGFloat { didSet { save() } }
    var offsetX: CGFloat { didSet { save() } }
    var offsetY: CGFloat { didSet { save() } }
    var background: Color { didSet { save() } }

    /// 화면에 보이는 칸의 크기. 자르기 화면이 같은 비율로 보여주려고 기억한다.
    var panelSize = CGSize(width: 560, height: 380)

    private let d = UserDefaults.standard

    init() {
        fit = Fit(rawValue: d.string(forKey: "mediaFit") ?? "") ?? .fill
        zoom = CGFloat(d.object(forKey: "mediaZoom") as? Double ?? 1)
        offsetX = CGFloat(d.object(forKey: "mediaOffsetX") as? Double ?? 0)
        offsetY = CGFloat(d.object(forKey: "mediaOffsetY") as? Double ?? 0)
        background = Self.color(from: d.string(forKey: "mediaBackground")) ?? .black
        aspect = CGFloat(d.object(forKey: "mediaAspect") as? Double ?? 1)
        if d.string(forKey: "mediaKind") == Kind.youtube.rawValue, let yt = d.string(forKey: "mediaYouTube") {
            kind = .youtube; youtubeID = yt
        } else if let k = d.string(forKey: "mediaKind").flatMap(Kind.init(rawValue:)),
           let name = d.string(forKey: "mediaFile") {
            let url = Self.folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { kind = k; fileURL = url }
        }
    }

    private func save() {
        d.set(fit.rawValue, forKey: "mediaFit")
        d.set(Double(zoom), forKey: "mediaZoom")
        d.set(Double(offsetX), forKey: "mediaOffsetX")
        d.set(Double(offsetY), forKey: "mediaOffsetY")
        d.set(Self.hex(background), forKey: "mediaBackground")
    }

    func resetLayout() {
        zoom = 1; offsetX = 0; offsetY = 0
    }

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func load(_ item: PhotosPickerItem) async {
        loading = true
        defer { loading = false }
        let types = item.supportedContentTypes
        let kind: Kind
        let ext: String
        if types.contains(where: { $0.conforms(to: .gif) }) {
            kind = .gif; ext = "gif"
        } else if types.contains(where: { $0.conforms(to: .movie) }) {
            kind = .video
            ext = types.first(where: { $0.conforms(to: .movie) })?.preferredFilenameExtension ?? "mov"
        } else {
            kind = .image; ext = "jpg"
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                lastError = "파일을 못 읽었어."; return
            }
            let name = "media-\(Int(Date().timeIntervalSince1970)).\(ext)"
            let url = Self.folder.appendingPathComponent(name)
            var aspect: CGFloat = 1
            switch kind {
            case .image:
                guard let img = UIImage(data: data) else { lastError = "그림을 못 읽었어."; return }
                // 방향 정보를 반영해서 똑바로 다시 그린 뒤 저장한다.
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let upright = UIGraphicsImageRenderer(size: img.size, format: format).image { _ in img.draw(at: .zero) }
                try (upright.jpegData(compressionQuality: 0.92) ?? data).write(to: url)
                aspect = img.size.width / max(img.size.height, 1)
            case .gif:
                try data.write(to: url)
                if let src = CGImageSourceCreateWithData(data as CFData, nil),
                   let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    aspect = CGFloat(cg.width) / CGFloat(max(cg.height, 1))
                }
            case .video:
                try data.write(to: url)
                aspect = await Self.videoAspect(url) ?? 16 / 9
            case .youtube:
                return   // 사진 보관함에서는 유튜브가 오지 않는다
            }
            if let old = fileURL { try? FileManager.default.removeItem(at: old) }
            youtubeID = nil
            d.removeObject(forKey: "mediaYouTube")
            self.kind = kind
            self.fileURL = url
            self.aspect = aspect
            d.set(kind.rawValue, forKey: "mediaKind")
            d.set(name, forKey: "mediaFile")
            d.set(Double(aspect), forKey: "mediaAspect")
            // 새 파일은 기본 배치로 시작. 사진은 꽉 차게, 움짤·영상은 크기가 작을 수 있어도 일단 꽉 차게.
            fit = .fill
            resetLayout()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func clear() {
        if let old = fileURL { try? FileManager.default.removeItem(at: old) }
        kind = nil; fileURL = nil; youtubeID = nil
        d.removeObject(forKey: "mediaKind"); d.removeObject(forKey: "mediaFile"); d.removeObject(forKey: "mediaYouTube")
    }

    var hasMedia: Bool { fileURL != nil || youtubeID != nil }

    /// 유튜브 링크를 넣는다. 영상을 내려받지 않고 유튜브 공식 재생기로 소리 없이 반복 재생한다.
    func setYouTube(_ link: String) throws {
        guard let id = Self.youtubeID(from: link) else {
            throw SpotifyError.message("유튜브 링크를 못 알아봤어. 영상 주소를 그대로 붙여 넣어줘.")
        }
        if let old = fileURL { try? FileManager.default.removeItem(at: old) }
        fileURL = nil
        kind = .youtube
        youtubeID = id
        aspect = link.contains("/shorts/") ? 9.0 / 16.0 : 16.0 / 9.0
        d.set(Kind.youtube.rawValue, forKey: "mediaKind")
        d.set(id, forKey: "mediaYouTube")
        d.removeObject(forKey: "mediaFile")
        d.set(Double(aspect), forKey: "mediaAspect")
        fit = .fill
        resetLayout()
        lastError = nil
    }

    /// youtu.be/아이디, watch?v=아이디, shorts/아이디, embed/아이디, live/아이디 모두 받는다.
    static func youtubeID(from link: String) -> String? {
        let t = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid: (String) -> String? = { s in
            let ok = s.count == 11 && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            return ok ? s : nil
        }
        if let v = valid(t) { return v }
        guard let comps = URLComponents(string: t.hasPrefix("http") ? t : "https://" + t),
              let host = comps.host?.lowercased() else { return nil }
        if host.hasSuffix("youtu.be") {
            return valid(String(comps.path.dropFirst().prefix(11)))
        }
        guard host.contains("youtube.com") || host.contains("youtube-nocookie.com") else { return nil }
        if let v = comps.queryItems?.first(where: { $0.name == "v" })?.value { return valid(v) }
        let parts = comps.path.split(separator: "/").map(String.init)
        if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) { return valid(String(parts[1].prefix(11))) }
        return nil
    }

    private static func videoAspect(_ url: URL) async -> CGFloat? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let loaded = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let r = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
        return abs(r.width) / max(abs(r.height), 1)
    }

    // MARK: 색 저장

    static func hex(_ c: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    static func color(from hex: String?) -> Color? {
        guard let hex, hex.count == 6, let v = Int(hex, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
}
