import Foundation
import Observation

/// 지금 곡의 시간 맞춘 가사. 스포티파이 API에는 가사가 없어서, 공개 가사 모음(LRCLIB)에서 찾아 온다.
@MainActor
@Observable
final class LyricsService {
    struct Line: Equatable {
        let time: Int      // 밀리초
        let text: String
    }

    private(set) var lines: [Line] = []
    private(set) var trackID: String?

    private var cache: [String: [Line]] = [:]

    /// 곡이 바뀔 때 부른다. 못 찾으면 가사 없이 둔다.
    func load(_ track: SpotifyService.Track?) async {
        guard let track else { lines = []; trackID = nil; return }
        guard track.id != trackID else { return }
        trackID = track.id
        lines = []
        if let hit = cache[track.id] { lines = hit; return }
        let found = await fetch(track)
        guard trackID == track.id else { return }   // 그새 곡이 바뀌었으면 버린다
        cache[track.id] = found
        lines = found
    }

    /// 지금 시간에 맞는 줄과 그다음 줄.
    func current(at ms: Int) -> (now: Line?, next: Line?) {
        guard !lines.isEmpty else { return (nil, nil) }
        var lo = 0, hi = lines.count - 1, idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= ms { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        let now = idx >= 0 ? lines[idx] : nil
        let next = idx + 1 < lines.count ? lines[idx + 1] : nil
        return (now, next)
    }

    // MARK: 가져오기

    private struct Record: Decodable {
        let duration: Double?
        let instrumental: Bool?
        let syncedLyrics: String?
    }

    private func fetch(_ t: SpotifyService.Track) async -> [Line] {
        let artist = t.artists.components(separatedBy: ", ").first ?? t.artists
        let seconds = max(1, min(3600, t.durationMs / 1000))
        // 1) 곡 정보로 정확히 찾기
        if let r: Record = await get("get", [
            "track_name": t.title, "artist_name": artist,
            "album_name": t.album, "duration": String(seconds)
        ]), let lrc = r.syncedLyrics, r.instrumental != true {
            let parsed = Self.parse(lrc)
            if !parsed.isEmpty { return parsed }
        }
        // 2) 못 찾으면 검색해서 길이가 비슷한 것
        if let list: [Record] = await get("search", ["track_name": t.title, "artist_name": artist]) {
            let match = list.first {
                $0.syncedLyrics?.isEmpty == false && abs(($0.duration ?? 0) - Double(seconds)) <= 3
            }
            if let lrc = match?.syncedLyrics { return Self.parse(lrc) }
        }
        return []
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String]) async -> T? {
        var c = URLComponents(string: "https://lrclib.net/api/\(path)")!
        c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Kuukan (https://github.com/kkkougaa/kuukan-dashboard)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10
        guard let res = try? await URLSession.shared.data(for: req),
              (res.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: res.0)
    }

    /// "[01:23.45] 가사" 줄들을 읽는다. 한 줄에 시간이 여러 개 있어도 된다.
    static func parse(_ lrc: String) -> [Line] {
        var out: [Line] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw)
            var times: [Int] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                let parts = tag.split(separator: ":")
                if parts.count == 2, let m = Int(parts[0]), let s = Double(parts[1]) {
                    times.append(m * 60_000 + Int(s * 1000))
                }
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { out.append(Line(time: t, text: text)) }
        }
        return out.sorted { $0.time < $1.time }
    }
}
