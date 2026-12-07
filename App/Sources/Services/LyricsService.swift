import Foundation
import Observation

/// 지금 곡의 시간 맞춘 가사. 스포티파이 API에는 가사가 없어서 바깥 가사 모음에서 찾아 온다.
/// neofreekemo 와 같은 순서로 묻고, 앞에서 못 찾으면 다음으로 넘어간다:
/// 1) BiniLyrics (ISRC로 바로, 없으면 이름 검색)  2) Unison  3) LRCLIB
/// 곡 길이가 스포티파이와 4초 넘게 다르면 다른 녹음(라이브·빠르게 등)이라 버린다.
@MainActor
@Observable
final class LyricsService {
    /// 노래방처럼 칠할 단위(단어나 음절).
    struct Word: Equatable {
        let start: Int     // 밀리초
        let end: Int
        let text: String
        /// 앞 단어에 붙여 쓰는지(음절 단위일 때). 아니면 앞에 띄어쓰기.
        let joined: Bool
    }

    struct Line: Equatable {
        let time: Int      // 밀리초
        var end: Int? = nil
        let text: String
        /// 단어별 시간. 가사에 없으면 글자 수대로 고르게 나눠 채운다(timed 참고).
        var words: [Word] = []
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
        let found = Self.timed(await fetch(track))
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

    private static let lengthSlack = 4.0
    private static let userAgent = "Kuukan (https://github.com/kkkougaa/kuukan-dashboard)"

    private struct Query {
        let title: String
        let artist: String
        let album: String
        let seconds: Int
        let isrc: String?
    }

    private func fetch(_ t: SpotifyService.Track) async -> [Line] {
        let q = Query(title: t.title,
                      artist: t.artists.components(separatedBy: ", ").first ?? t.artists,
                      album: t.album,
                      seconds: max(1, min(3600, t.durationMs / 1000)),
                      isrc: t.isrc)
        if let l = await askBini(q), !l.isEmpty { return l }
        if let l = await askUnison(q), !l.isEmpty { return l }
        if let l = await askLRCLIB(q), !l.isEmpty { return l }
        return []
    }

    private func fits(_ length: Double?, _ q: Query) -> Bool {
        guard let length, length > 0 else { return true }
        return abs(length - Double(q.seconds)) <= Self.lengthSlack
    }

    // 1. BiniLyrics: ISRC로 lrc.red 의 TTML 을 바로 받고, 없으면 이름으로 검색한다.
    private func askBini(_ q: Query) async -> [Line]? {
        if let isrc = q.isrc, !isrc.isEmpty,
           let code = isrc.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
           let url = URL(string: "https://lrc.red/s/\(code).ttml"),
           let data = await download(url), let ttml = String(data: data, encoding: .utf8) {
            let lines = Self.parseTTML(ttml)
            if !lines.isEmpty { return lines }
        }
        struct Found: Decodable { let lyricsUrl: String?; let duration: Double?; let timing_type: String? }
        struct R: Decodable { let results: [Found]? }
        guard let r: R = await getJSON("https://lyrics-api.binimum.org/", [
            "track": q.title, "artist": q.artist, "album": q.album, "duration": String(q.seconds)
        ]) else { return nil }
        // 길이가 맞는 것 중에서 단어 단위 타이밍 → 길이가 가장 가까운 순.
        let best = (r.results ?? [])
            .filter { $0.lyricsUrl?.isEmpty == false && fits($0.duration, q) }
            .min { a, b in
                let wa = a.timing_type == "word", wb = b.timing_type == "word"
                if wa != wb { return wa }
                let ga = a.duration.map { abs($0 - Double(q.seconds)) } ?? Self.lengthSlack
                let gb = b.duration.map { abs($0 - Double(q.seconds)) } ?? Self.lengthSlack
                return ga < gb
            }
        guard let link = best?.lyricsUrl, let url = URL(string: link),
              let data = await download(url), let ttml = String(data: data, encoding: .utf8) else { return nil }
        return Self.parseTTML(ttml)
    }

    // 2. Unison: TTML 이나 LRC 로 준다.
    private func askUnison(_ q: Query) async -> [Line]? {
        struct D: Decodable { let format: String?; let lyrics: String?; let duration: Double? }
        struct R: Decodable { let data: D? }
        guard let r: R = await getJSON("https://unison.boidu.dev/lyrics", [
            "song": q.title, "artist": q.artist, "album": q.album, "duration": String(q.seconds)
        ]), let d = r.data, let text = d.lyrics, fits(d.duration, q) else { return nil }
        switch d.format {
        case "ttml": return Self.parseTTML(text)
        case "lrc": return Self.parse(text)
        default: return nil
        }
    }

    // 3. LRCLIB: 곡 정보로 정확히 찾고, 없으면 제목 꼬리를 떼고 검색해서 길이가 가장 가까운 것.
    private func askLRCLIB(_ q: Query) async -> [Line]? {
        struct Record: Decodable { let duration: Double?; let instrumental: Bool?; let syncedLyrics: String? }
        if let r: Record = await getJSON("https://lrclib.net/api/get", [
            "track_name": q.title, "artist_name": q.artist, "album_name": q.album, "duration": String(q.seconds)
        ]) {
            if let lrc = r.syncedLyrics, !lrc.isEmpty { return Self.parse(lrc) }
            if r.instrumental == true { return nil }
        }
        guard let list: [Record] = await getJSON("https://lrclib.net/api/search", [
            "track_name": Self.plainTitle(q.title), "artist_name": q.artist
        ]) else { return nil }
        let best = list.filter { $0.syncedLyrics?.isEmpty == false }
            .min { abs(($0.duration ?? 0) - Double(q.seconds)) < abs(($1.duration ?? 0) - Double(q.seconds)) }
        guard let best, let lrc = best.syncedLyrics,
              abs((best.duration ?? 0) - Double(q.seconds)) <= Self.lengthSlack else { return nil }
        return Self.parse(lrc)
    }

    /// "Song - Remastered 2011", "Song (feat. Someone)" 같은 꼬리를 뗀다. 느슨한 검색에만 쓴다.
    nonisolated static func plainTitle(_ title: String) -> String {
        var t = title
        if let r = t.range(of: " - "), r.lowerBound > t.startIndex { t = String(t[..<r.lowerBound]) }
        t = t.replacingOccurrences(of: #"\s*[(\[](feat\.?|ft\.?|with|prod\.?)[^)\]]*[)\]]"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? title : t
    }

    // MARK: 네트워크

    private func download(_ url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        guard let res = try? await URLSession.shared.data(for: req),
              (res.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return res.0
    }

    private func getJSON<T: Decodable>(_ base: String, _ query: [String: String]) async -> T? {
        guard var c = URLComponents(string: base) else { return nil }
        c.queryItems = query.filter { !$0.value.isEmpty }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = c.url, let data = await download(url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: 읽기

    /// "83.2", "1:23.2", "00:01:23.200", "83.2s", "500ms" → 밀리초. 못 읽으면 nil.
    nonisolated static func clock(_ text: String?) -> Int? {
        guard var t = text?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        if t.hasSuffix("ms") { return Double(t.dropLast(2)).map { Int($0) } }
        if t.hasSuffix("s") { t.removeLast() }
        var total = 0.0
        for part in t.split(separator: ":", omittingEmptySubsequences: false) {
            guard let v = Double(part) else { return nil }
            total = total * 60 + v
        }
        return Int(total * 1000)
    }

    /// 애플 뮤직 형식 TTML: <p begin> 한 줄, 안의 <span> 은 단어·음절. 배경 보컬(x-bg)과 <body> 밖은 뺀다.
    nonisolated static func parseTTML(_ ttml: String) -> [Line] {
        guard let data = ttml.data(using: .utf8) else { return [] }
        let reader = TTMLReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.parse()
        return reader.lines.sorted { $0.time < $1.time }
    }

    private final class TTMLReader: NSObject, XMLParserDelegate {
        var lines: [Line] = []
        private var inBody = false
        private var inLine = false
        private var start: Int?
        private var end: Int?
        private var plain = ""
        private var words: [Word] = []
        private var spans: [String] = []   // 열린 span 마다 "word", "bg", "other"
        private var wordStart: Int?
        private var wordEnd: Int?
        private var wordText = ""
        private var inWord = false
        private var spaceBefore = false

        private static func attr(_ a: [String: String], _ name: String) -> String? {
            a.first { $0.key == name || $0.key.hasSuffix(":" + name) }?.value
        }
        private static func local(_ n: String) -> String { n.split(separator: ":").last.map(String.init) ?? n }
        private var inBackground: Bool { spans.contains("bg") }

        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch Self.local(name) {
            case "body": inBody = true
            case "p" where inBody:
                inLine = true; plain = ""; words = []; spans = []; spaceBefore = false; inWord = false
                start = LyricsService.clock(Self.attr(a, "begin"))
                end = LyricsService.clock(Self.attr(a, "end"))
            case "span" where inLine:
                let begin = Self.attr(a, "begin")
                if Self.attr(a, "role") == "x-bg" || inBackground {
                    spans.append("bg")
                } else if let begin, !inWord {
                    spans.append("word")
                    inWord = true
                    wordStart = LyricsService.clock(begin)
                    wordEnd = LyricsService.clock(Self.attr(a, "end"))
                    wordText = ""
                } else {
                    spans.append("other")
                }
            default: break
            }
        }

        func parser(_ p: XMLParser, foundCharacters s: String) {
            guard inLine, !inBackground else { return }
            if inWord { wordText += s; return }
            if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { spaceBefore = true }
            plain += s
        }

        func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch Self.local(name) {
            case "body": inBody = false
            case "span" where inLine:
                guard let kind = spans.popLast() else { return }
                if kind == "word" {
                    let t = wordText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty, let ws = wordStart {
                        let joined = !words.isEmpty && !spaceBefore && !wordText.hasPrefix(" ")
                        words.append(Word(start: ws, end: max(wordEnd ?? ws, ws), text: t, joined: joined))
                        spaceBefore = wordText.hasSuffix(" ")
                    }
                    inWord = false
                }
            case "p" where inLine:
                let text: String
                if words.isEmpty {
                    text = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                } else {
                    text = words.enumerated().map { i, w in (i == 0 || w.joined ? "" : " ") + w.text }.joined()
                }
                let s0 = start ?? words.first?.start
                if let s0, !text.isEmpty {
                    lines.append(Line(time: s0, end: end ?? words.last?.end, text: text, words: words))
                }
                inLine = false
            default: break
            }
        }
    }

    /// 단어별 시간이 없는 줄은, 그 줄 시작부터 끝(또는 다음 줄 조금 전)까지를 글자 수대로 나눠 단어에 준다.
    nonisolated static func timed(_ lines: [Line]) -> [Line] {
        var out = lines
        for i in out.indices where out[i].words.isEmpty {
            let start = out[i].time
            let next = i + 1 < out.count ? out[i + 1].time - 150 : start + 5000
            let until = max(start + 300, min(out[i].end ?? next, next))
            let pieces = out[i].text.split(separator: " ").map(String.init)
            let total = max(1, pieces.reduce(0) { $0 + $1.count })
            var t = Double(start)
            let per = Double(until - start) / Double(total)
            out[i].words = pieces.map { w in
                let ws = Int(t); t += per * Double(w.count)
                return Word(start: ws, end: Int(t), text: w, joined: false)
            }
        }
        return out
    }

    /// "[01:23.45] 가사" 줄들을 읽는다. 한 줄에 시간이 여러 개 있어도 된다.
    nonisolated static func parse(_ lrc: String) -> [Line] {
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
