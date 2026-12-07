import AVFoundation
import Foundation
import Observation

/// 노래에 맞춰 클리커가 머리를 까딱이게 한다. neofreekemo 의 ClickerMusic 과 같은 방식:
/// 스포티파이는 새 앱에 템포를 안 주니까 곡 BPM 을 Deezer 공개 API 에서 찾고(곡 정보에 없으면 30초 미리듣기를 받아 직접 잰다),
/// 스포티파이 재생 위치로 박자를 센다. 템포는 맞지만 첫 박이 어디인지는 알 수 없어서, 박자 맞추기 값으로 당기거나 늦춘다.
@MainActor
@Observable
final class BeatService {
    /// 설정에 보여줄 지금 곡의 템포 상태.
    private(set) var status = ""

    private let spotify: SpotifyService
    private let clicker: ClickerModel
    private let settings: AppSettings

    private var trackKey: String?
    private var bpm: Double = 0          // 박자 시계가 쓰는 템포(새 곡을 찾는 동안은 앞 곡 것을 유지)
    private var found: Double = 0        // 이 곡 자신의 템포, 모르면 0
    private var generation = 0
    private var lastBeat = -1
    private var retried: Set<String> = []
    private var loop: Task<Void, Never>?

    private static let cacheKey = "clickerBPMCache"

    init(spotify: SpotifyService, clicker: ClickerModel, settings: AppSettings) {
        self.spotify = spotify
        self.clicker = clicker
        self.settings = settings
    }

    func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func tick() {
        guard settings.clickerBeat, let t = spotify.track else { lastBeat = -1; return }
        let key = t.title + "|" + t.artists
        if key != trackKey {
            trackKey = key
            lookUp(title: t.title, artist: t.artists.components(separatedBy: ", ").first ?? t.artists, key: key)
        }
        guard spotify.isPlaying, bpm > 0 else { lastBeat = -1; return }
        let at = Double(spotify.progress(at: Date()) + settings.beatOffset) / 1000
        let interval = 60 / bpm
        let beat = Int(floor(at / interval))
        guard beat != lastBeat else { return }
        let first = lastBeat < 0
        lastBeat = beat
        if first { return }   // 박 중간부터 말고 다음 박부터
        clicker.beat(strength: beat % 4 == 0 ? 1.0 : 0.65, interval: interval)
    }

    // MARK: 템포 찾기

    private func lookUp(title: String, artist: String, key: String) {
        let cache = UserDefaults.standard.dictionary(forKey: Self.cacheKey) ?? [:]
        if let v = cache[key] as? Double, v > 0 {
            found = v; bpm = v
            status = String(format: "%.1f BPM (기억해 둔 값)", v)
            return
        }
        generation += 1
        let gen = generation
        found = 0
        status = bpm > 0 ? String(format: "찾는 중… (앞 곡 %.0f BPM 유지)", bpm) : "찾는 중…"
        Task {
            let (value, how) = await Self.findBPM(title: title, artist: artist)
            guard gen == generation else { return }
            if value > 0 {
                found = value; bpm = value
                status = String(format: "%.1f BPM (%@)", value, how)
                var next = UserDefaults.standard.dictionary(forKey: Self.cacheKey) ?? [:]
                if next.count > 300 { next.removeAll() }
                next[key] = value
                UserDefaults.standard.set(next, forKey: Self.cacheKey)
            } else {
                status = bpm > 0 ? String(format: "%@ (앞 곡 %.0f BPM 유지)", how, bpm) : how
                // 잠깐 막힌 걸 수도 있으니 20초 뒤 한 번만 더.
                if !retried.contains(key) {
                    retried.insert(key)
                    try? await Task.sleep(for: .seconds(20))
                    if trackKey == key && found <= 0 { lookUp(title: title, artist: artist, key: key) }
                }
            }
        }
    }

    /// "Song (feat. X) - Remastered 2011" → "Song". Deezer 는 꼬리 없는 제목을 더 잘 찾는다.
    nonisolated static func plainTitle(_ title: String) -> String {
        var t = title
        for pattern in [#"\s*[\(\[][^\)\]]*[\)\]]"#, #"\s+-\s+.*$"#] {
            t = t.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? title : t
    }

    /// Deezer: 가장 맞는 곡의 BPM(자주 0이다). 없으면 그 곡의 30초 미리듣기를 받아 직접 잰다.
    nonisolated static func findBPM(title: String, artist: String) async -> (Double, String) {
        let plain = plainTitle(title)
        struct Hit: Decodable { let id: Int; let title: String?; let preview: String? }
        struct Search: Decodable { let data: [Hit]? }
        struct TrackInfo: Decodable { let bpm: Double? }
        var c = URLComponents(string: "https://api.deezer.com/search")!
        c.queryItems = [URLQueryItem(name: "limit", value: "5"), URLQueryItem(name: "q", value: "\(artist) \(plain)")]
        guard let url = c.url, let s: Search = await getJSON(url), let list = s.data, !list.isEmpty else {
            return (0, "Deezer에 없는 곡")
        }
        // 리믹스·라이브보다 제목이 똑같은 원곡.
        let pick = list.first { ($0.title ?? "").caseInsensitiveCompare(plain) == .orderedSame } ?? list[0]
        if let info: TrackInfo = await getJSON(URL(string: "https://api.deezer.com/track/\(pick.id)")!),
           let v = info.bpm, v >= 40, v <= 260 {
            return (v, "Deezer")
        }
        guard let p = pick.preview, let preview = URL(string: p), preview.scheme != nil,
              let dl = try? await URLSession.shared.download(from: preview) else {
            return (0, "미리듣기 없음")
        }
        let file = dl.0
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("kuukan_preview.mp3")
        try? FileManager.default.removeItem(at: copy)
        guard (try? FileManager.default.moveItem(at: file, to: copy)) != nil else { return (0, "미리듣기 못 읽음") }
        defer { try? FileManager.default.removeItem(at: copy) }
        let measured = await tempo(of: copy)
        return measured > 0 ? (measured, "미리듣기로 잼") : (0, "미리듣기 못 읽음")
    }

    nonisolated private static func getJSON<T: Decodable>(_ url: URL) async -> T? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        guard let res = try? await URLSession.shared.data(for: req),
              (res.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: res.0)
    }

    // MARK: 소리에서 템포 재기

    /// 짧은 소리 파일을 11025Hz 모노로 풀어서 템포를 잰다(최대 40초).
    nonisolated static func tempo(of file: URL) async -> Double {
        let asset = AVURLAsset(url: file)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return 0 }
        let rate = 11025.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        reader.add(output)
        guard reader.startReading() else { return 0 }
        var samples: [Float] = []
        while let buf = output.copyNextSampleBuffer() {
            if let block = CMSampleBufferGetDataBuffer(buf) {
                let length = CMBlockBufferGetDataLength(block)
                let count = length / MemoryLayout<Float>.size
                var chunk = [Float](repeating: 0, count: count)
                chunk.withUnsafeMutableBytes { raw in
                    _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                                   destination: raw.baseAddress!)
                }
                samples += chunk
            }
            if Double(samples.count) > 40 * rate { break }
        }
        reader.cancelReading()
        return tempo(samples, rate: rate)
    }

    /// 소리 → 짧은 구간별 세기 → 세기가 커지는 정도(박이 치는 곳) → 60~200 BPM 마다 자기 자신과 얼마나 닮았는지.
    /// 120 BPM 쪽으로 살짝 기운다. 느린 발라드는 두 배로 나올 수 있다.
    nonisolated static func tempo(_ x: [Float], rate: Double) -> Double {
        let hop = 256
        let frames = x.count / hop
        guard frames >= 200 else { return 0 }
        var onset = [Double](repeating: 0, count: frames)
        var previous = 0.0, mean = 0.0
        for f in 0..<frames {
            var e = 0.0
            for i in (f * hop)..<((f + 1) * hop) { e += Double(x[i]) * Double(x[i]) }
            let le = log1p(1000 * e)
            onset[f] = f == 0 ? 0 : max(0, le - previous)
            previous = le
            mean += onset[f]
        }
        mean /= Double(frames)
        for f in 0..<frames { onset[f] -= mean }

        func corr(_ lag: Double) -> Double {
            let l0 = Int(lag)
            let fr = lag - Double(l0)
            guard l0 + 1 < frames else { return 0 }
            var sum = 0.0
            var i = 0
            while i + l0 + 1 < frames {
                sum += onset[i] * ((1 - fr) * onset[i + l0] + fr * onset[i + l0 + 1])
                i += 1
            }
            return sum / Double(frames - l0)
        }

        let fps = rate / Double(hop)
        var best = 0.0, bestScore = -Double.infinity
        for b10 in 600...2000 {
            let bpm = Double(b10) / 10
            let lag = fps * 60 / bpm
            let weight = exp(-0.5 * pow(log2(bpm / 120) / 0.9, 2))
            let score = (corr(lag) + 0.5 * corr(2 * lag)) * weight
            if score > bestScore { bestScore = score; best = bpm }
        }
        return best
    }
}
