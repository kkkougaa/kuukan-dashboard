import Foundation

/// 아웃룩 '일정 게시' 링크(ics)를 읽는 작은 해석기.
/// 반복 회의는 매일·매주·매월(같은 날짜) 규칙과 제외 날짜, 한 번만 바뀐 회차까지 다룬다.
enum ICSParser {
    private struct Event {
        var uid = ""
        var summary = ""
        var location = ""
        var start: Date?
        var end: Date?
        var duration: TimeInterval?
        var allDay = false
        var rrule: [String: String] = [:]
        var exdates: [Date] = []
        var recurrenceID: Date?
        var cancelled = false
        var free = false
    }

    static func meetings(in text: String, from: Date, to: Date) -> [Meeting] {
        var masters: [Event] = []
        var overrides: [Event] = []
        var cur: Event?

        for line in unfold(text) {
            if line == "BEGIN:VEVENT" { cur = Event(); continue }
            if line == "END:VEVENT" {
                if let e = cur { if e.recurrenceID != nil { overrides.append(e) } else { masters.append(e) } }
                cur = nil; continue
            }
            guard cur != nil, let colon = line.firstIndex(of: ":") else { continue }
            let head = String(line[..<colon])
            let value = String(line[line.index(after: colon)...])
            let parts = head.split(separator: ";").map(String.init)
            let name = parts.first?.uppercased() ?? ""
            var params: [String: String] = [:]
            for p in parts.dropFirst() {
                let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { params[kv[0].uppercased()] = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
            switch name {
            case "UID": cur!.uid = value
            case "SUMMARY": cur!.summary = unescape(value)
            case "LOCATION": cur!.location = unescape(value)
            case "DTSTART":
                cur!.allDay = params["VALUE"] == "DATE" || value.count == 8
                cur!.start = parseDate(value, tzid: params["TZID"])
            case "DTEND": cur!.end = parseDate(value, tzid: params["TZID"])
            case "DURATION": cur!.duration = parseDuration(value)
            case "RRULE":
                for kv in value.split(separator: ";") {
                    let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
                    if p.count == 2 { cur!.rrule[p[0].uppercased()] = p[1] }
                }
            case "EXDATE":
                for v in value.split(separator: ",") {
                    if let d = parseDate(String(v), tzid: params["TZID"]) { cur!.exdates.append(d) }
                }
            case "RECURRENCE-ID": cur!.recurrenceID = parseDate(value, tzid: params["TZID"])
            case "STATUS": cur!.cancelled = value.uppercased() == "CANCELLED"
            case "X-MICROSOFT-CDO-BUSYSTATUS": cur!.free = value.uppercased() == "FREE"
            case "TRANSP": if value.uppercased() == "TRANSPARENT" { cur!.free = true }
            default: break
            }
        }

        let overrideKeys = Set(overrides.compactMap { o in o.recurrenceID.map { "\(o.uid)|\($0.timeIntervalSince1970)" } })
        var out: [Meeting] = []

        for e in masters + overrides where !e.cancelled && !e.free && !e.allDay {
            guard let start = e.start else { continue }
            let length = e.end.map { $0.timeIntervalSince(start) } ?? e.duration ?? 3600
            let isOverride = e.recurrenceID != nil
            let starts = (e.rrule.isEmpty || isOverride) ? [start] : expand(e, start: start, until: to)
            for s in starts {
                if !isOverride {
                    if e.exdates.contains(where: { abs($0.timeIntervalSince(s)) < 60 }) { continue }
                    if overrideKeys.contains("\(e.uid)|\(s.timeIntervalSince1970)") { continue }
                }
                let en = s.addingTimeInterval(length)
                guard en > from, s < to else { continue }
                out.append(Meeting(id: "\(e.uid)-\(Int(s.timeIntervalSince1970))",
                                   title: e.summary.isEmpty ? "(제목 없음)" : e.summary,
                                   start: s, end: en, location: e.location))
            }
        }
        // 취소된 단일 회차는 위에서 빠지고, 그 자리를 원래 회차가 채우지 않도록 키로 막는다.
        return out.sorted { $0.start < $1.start }
    }

    // MARK: 반복 규칙 펼치기

    private static func expand(_ e: Event, start: Date, until: Date) -> [Date] {
        let cal = Calendar.current
        let freq = e.rrule["FREQ"]?.uppercased() ?? ""
        let interval = max(1, Int(e.rrule["INTERVAL"] ?? "1") ?? 1)
        let count = Int(e.rrule["COUNT"] ?? "")
        let ruleUntil = e.rrule["UNTIL"].flatMap { parseDate($0, tzid: nil) }
        let limit = min(until, ruleUntil ?? until)
        let weekdayMap = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
        let byDays: [Int] = (e.rrule["BYDAY"] ?? "").split(separator: ",").compactMap {
            weekdayMap[String($0.suffix(2)).uppercased()]
        }

        var result: [Date] = []
        var made = 0
        let time = cal.dateComponents([.hour, .minute, .second], from: start)

        switch freq {
        case "DAILY":
            var d = start
            while d <= limit {
                made += 1
                if let count, made > count { break }
                result.append(d)
                guard let n = cal.date(byAdding: .day, value: interval, to: d) else { break }
                d = n
            }
        case "WEEKLY":
            let days = byDays.isEmpty ? [cal.component(.weekday, from: start)] : byDays.sorted()
            // 시작한 주의 일요일부터 interval 주씩 건너뛴다.
            var weekStart = cal.date(byAdding: .day, value: -(cal.component(.weekday, from: start) - 1),
                                     to: cal.startOfDay(for: start))!
            outer: while weekStart <= limit {
                for wd in days {
                    guard let day = cal.date(byAdding: .day, value: wd - 1, to: weekStart),
                          let occ = cal.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                                             second: time.second ?? 0, of: day) else { continue }
                    if occ < start { continue }
                    if occ > limit { break outer }
                    made += 1
                    if let count, made > count { break outer }
                    result.append(occ)
                }
                guard let n = cal.date(byAdding: .day, value: 7 * interval, to: weekStart) else { break }
                weekStart = n
            }
        case "MONTHLY":
            var d = start
            var i = 0
            while d <= limit {
                made += 1
                if let count, made > count { break }
                result.append(d)
                i += interval
                guard let n = cal.date(byAdding: .month, value: i, to: start) else { break }
                d = n
            }
        default:
            result = [start]
        }
        return result
    }

    // MARK: 글자 다루기

    private static func unfold(_ text: String) -> [String] {
        var lines: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if let first = raw.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else {
                lines.append(String(raw))
            }
        }
        return lines
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\n", with: " ")
            .replacingOccurrences(of: "\\N", with: " ")
            .replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func parseDate(_ value: String, tzid: String?) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        var v = value
        if v.hasSuffix("Z") {
            v.removeLast()
            f.timeZone = TimeZone(identifier: "UTC")
        } else {
            f.timeZone = tzid.flatMap(timeZone(for:)) ?? .current
        }
        f.dateFormat = v.count == 8 ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss"
        return f.date(from: v)
    }

    /// 아웃룩은 시간대를 윈도우식 이름으로 쓰기도 한다.
    private static func timeZone(for tzid: String) -> TimeZone? {
        if let tz = TimeZone(identifier: tzid) { return tz }
        let map: [String: String] = [
            "Korea Standard Time": "Asia/Seoul",
            "Tokyo Standard Time": "Asia/Tokyo",
            "China Standard Time": "Asia/Shanghai",
            "Taipei Standard Time": "Asia/Taipei",
            "Singapore Standard Time": "Asia/Singapore",
            "UTC": "UTC",
            "GMT Standard Time": "Europe/London",
            "W. Europe Standard Time": "Europe/Berlin",
            "Pacific Standard Time": "America/Los_Angeles",
            "Mountain Standard Time": "America/Denver",
            "Central Standard Time": "America/Chicago",
            "Eastern Standard Time": "America/New_York"
        ]
        return map[tzid].flatMap { TimeZone(identifier: $0) }
    }

    private static func parseDuration(_ v: String) -> TimeInterval? {
        // 예: PT1H30M, PT45M, P1D
        var total: TimeInterval = 0
        var num = ""
        var inTime = false
        for ch in v.uppercased() {
            switch ch {
            case "P": continue
            case "T": inTime = true
            case "0"..."9": num.append(ch)
            case "W": total += (Double(num) ?? 0) * 7 * 86400; num = ""
            case "D": total += (Double(num) ?? 0) * 86400; num = ""
            case "H": total += (Double(num) ?? 0) * 3600; num = ""
            case "M": total += (Double(num) ?? 0) * (inTime ? 60 : 30 * 86400); num = ""
            case "S": total += Double(num) ?? 0; num = ""
            default: break
            }
        }
        return total > 0 ? total : nil
    }
}
