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
    enum Kind: String { case image, gif, video }
    enum Fit: String { case fill, center }   // 꽉 차게 자르기 / 가운데 두고 배경색

    private(set) var kind: Kind?
    private(set) var fileURL: URL?
    private(set) var aspect: CGFloat = 1      // 원본 가로÷세로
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
        if let k = d.string(forKey: "mediaKind").flatMap(Kind.init(rawValue:)),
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
            }
            if let old = fileURL { try? FileManager.default.removeItem(at: old) }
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
        kind = nil; fileURL = nil
        d.removeObject(forKey: "mediaKind"); d.removeObject(forKey: "mediaFile")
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
