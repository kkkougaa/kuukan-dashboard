import SwiftUI
import UIKit
import WebKit

/// neofreekemo 의 클리커 화면(ClickerWeb/src/pet/pet.html)을 그대로 띄운다.
/// 화면 쪽 다리(ios-bridge.js)가 webkit.messageHandlers.clicker 로 말을 걸면 여기서 답한다.
/// .cvclk 는 원래 파일 그대로 넘기고, 여는 건 화면 쪽(ios-import.js)이 한다.
struct ClickerHost: UIViewRepresentable {
    @Environment(ClickerModel.self) private var clicker
    @Environment(AppSettings.self) private var settings
    var size: CGFloat = 150
    var onLongPress: () -> Void

    /// 캐릭터 둘레의 여백(말풍선 자리 포함). 데스크톱 창 모양을 대시보드 칸에 맞게 줄였다.
    static func geometry(size: CGFloat) -> (side: CGFloat, zone: CGFloat, bottom: CGFloat, width: CGFloat, height: CGFloat) {
        let side = max(70, (size * 0.5).rounded())
        let zone = max(130, (size * 0.85).rounded())
        let bottom = max(24, (size * 0.18).rounded())
        return (side, zone, bottom, size + side * 2, size + zone + bottom)
    }

    func makeUIView(context: Context) -> ClickerWebView {
        let v = ClickerWebView()
        v.model = clicker
        clicker.beatSink = { [weak v] st, iv in v?.beat(strength: st, interval: iv) }
        v.size = size
        v.mute = !settings.clickerSound
        v.onLongPress = onLongPress
        return v
    }

    func updateUIView(_ v: ClickerWebView, context: Context) {
        v.model = clicker
        v.onLongPress = onLongPress
        let mute = !settings.clickerSound
        if v.revision != clicker.revision || v.mute != mute || v.size != size {
            v.revision = clicker.revision
            v.mute = mute
            v.size = size
            v.pushData()
        }
        if let s = clicker.speech, s.id != v.spokenID {
            v.spokenID = s.id
            v.say(s.text)
        }
    }
}

private final class ScriptProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

final class ClickerWebView: UIView, WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate {
    weak var model: ClickerModel?
    var size: CGFloat = 150
    var mute = false
    var revision = -1
    var spokenID = 0
    var onLongPress: (() -> Void)?

    private var web: WKWebView!
    private var ready = false
    private var maskBits: [UInt8] = []
    private var maskW = 0, maskH = 0
    private var hots: [String: CGRect] = [:]
    private var sentFiles = Set<String>()

    static var bundleDir: URL? { Bundle.main.url(forResource: "ClickerWeb", withExtension: nil) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let content = WKUserContentController()
        if let dir = Self.bundleDir {
            let bridge = (try? String(contentsOf: dir.appendingPathComponent("ios-bridge.js"), encoding: .utf8)) ?? ""
            content.addUserScript(WKUserScript(source: "window.__clkLang=\"ko\";\n" + bridge,
                                               injectionTime: .atDocumentStart, forMainFrameOnly: true))
            if let importer = try? String(contentsOf: dir.appendingPathComponent("ios-import.js"), encoding: .utf8) {
                content.addUserScript(WKUserScript(source: importer, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
        }
        let proxy = ScriptProxy()
        proxy.target = self
        content.add(proxy, name: "clicker")
        config.userContentController = content

        web = WKWebView(frame: bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.minimumZoomScale = 1
        web.scrollView.maximumZoomScale = 1
        web.scrollView.pinchGestureRecognizer?.isEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = self
        addSubview(web)

        // 꾹 누르면 캐릭터 고르기. 화면 쪽 터치는 그대로 받게 같이 인식한다.
        let long = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        long.minimumPressDuration = 1.0
        long.cancelsTouchesInView = false
        long.delegate = self
        addGestureRecognizer(long)

        if let dir = Self.bundleDir,
           var page = URLComponents(url: dir.appendingPathComponent("src/pet/pet.html"), resolvingAgainstBaseURL: false) {
            page.query = "id=home"
            if let url = page.url { web.loadFileURL(url, allowingReadAccessTo: dir) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func longPressed(_ g: UILongPressGestureRecognizer) {
        if g.state == .began { onLongPress?() }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        maskBits = []
        hots = [:]
        sentFiles = []
        webView.reload()
    }

    // 그림이 그려진 칸에서만 터치를 받고, 투명한 곳은 아래로 흘려보낸다.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard ready, wants(point) else { return nil }
        return super.hitTest(point, with: event)
    }

    private func wants(_ p: CGPoint) -> Bool {
        let s = bounds.size
        guard s.width > 0, s.height > 0, bounds.contains(p) else { return false }
        if hots.values.contains(where: { $0.contains(p) }) { return true }
        guard maskW > 0, maskH > 0, !maskBits.isEmpty else { return false }
        let gx = min(maskW - 1, Int(p.x / s.width * CGFloat(maskW)))
        let gy = min(maskH - 1, Int(p.y / s.height * CGFloat(maskH)))
        let i = gy * maskW + gx
        return i >= 0 && i < maskBits.count && maskBits[i] == 1
    }

    // MARK: 화면에 말 걸기

    private func js(_ s: String) { web.evaluateJavaScript(s, completionHandler: nil) }

    private func resolve(_ cb: Int, _ value: Any?) {
        guard cb > 0 else { return }
        js("window.__clk&&__clk.resolve(\(cb),\(Self.json(value)))")
    }

    private func emit(_ channel: String, _ value: Any?) {
        js("window.__clk&&__clk.emit(\(Self.json(channel)),\(Self.json(value)))")
    }

    func pushData() {
        guard ready, let p = payload() else { return }
        emit("data", p)
    }

    /// 노래 박자 한 번: 캐릭터가 머리를 까딱한다(neofreekemo 와 같은 신호).
    func beat(strength: Double, interval: Double) {
        guard ready else { return }
        let st = max(0.05, min(1.0, strength)), iv = max(0.2, min(2.0, interval))
        js(String(format: "window.__clk&&__clk.emit('react',{kind:'beat',strength:%.3f,interval:%.3f})", st, iv))
    }

    func say(_ text: String) {
        guard ready else { return }
        js("window.__clkSay&&__clkSay(\(Self.json(text)),false,null)")
    }

    /// 데스크톱 main.js petPayload() 와 같은 모양: 캐릭터 창 하나에 필요한 것.
    private func payload() -> [String: Any]? {
        guard let builtIn = Self.builtInCharacter else { return nil }
        let g = ClickerHost.geometry(size: size)
        var p: [String: Any] = [
            "pet": [
                "id": "home", "charId": "default", "size": size, "flip": false, "lock": true,
                "mute": mute, "music": false, "typing": false, "keyBg": "",
                "alwaysOnTop": true, "clickThrough": true
            ],
            "geom": ["size": size, "side": g.side, "bubbleZone": g.zone, "bottom": g.bottom,
                     "width": g.width, "height": g.height],
            "lift": 0,
            "area": ["left": 0, "top": 0, "right": g.width, "bottom": g.height],
            "prefs": [
                "react": ["sense": 5, "keyEvery": 1, "beatOffset": 0, "sound": "music"],
                "ui": ["bubbleTheme": "dark", "bubbleFont": 14, "lite": false, "menuStyle": "native",
                       "reduceMotion": UIAccessibility.isReduceMotionEnabled, "restIdle": false, "motionOs": true],
                "update": ["auto": false]
            ],
            "clk": ["bubbleX": 0, "bubbleY": 0, "bubbleSize": 100, "idleMs": 0]
        ]
        let entry = model?.selectedID ?? ""
        if !entry.isEmpty {
            p["charKey"] = entry
            p["charIndex"] = model?.selectedIndex ?? 0
            p["charDefault"] = builtIn
            if !sentFiles.contains(entry), let file = model?.fileData(entry) {
                p["charFile"] = file.base64EncodedString()
            }
        } else {
            p["char"] = builtIn
        }
        return p
    }

    // MARK: 화면이 보내는 말

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let op = m["op"] as? String else { return }
        let args = m["args"] as? [Any] ?? []
        let cb = (m["cb"] as? NSNumber)?.intValue ?? 0

        switch op {
        case "ready":
            ready = true
            resolve(cb, payload())
        case "mask":
            guard let mask = args.first as? [String: Any], let bits = mask["bits"] as? [Any] else { return }
            maskBits = bits.map { (($0 as? NSNumber)?.intValue ?? 0) == 1 ? 1 : 0 }
            maskW = (mask["gw"] as? NSNumber)?.intValue ?? 0
            maskH = (mask["gh"] as? NSNumber)?.intValue ?? 0
        case "hot":
            let key = (args.count > 1 ? args[1] as? String : nil) ?? "remind"
            if let r = args.first as? [String: Any], let l = (r["l"] as? NSNumber)?.doubleValue {
                let t = (r["t"] as? NSNumber)?.doubleValue ?? 0
                let rr = (r["r"] as? NSNumber)?.doubleValue ?? l
                let b = (r["b"] as? NSNumber)?.doubleValue ?? t
                hots[key] = CGRect(x: l, y: t, width: rr - l, height: b - t)
            } else {
                hots[key] = nil
            }
        case "dragStart":
            resolve(cb, false)   // 대시보드에서는 제자리에 앉아 있는다
        case "clicked":
            model?.clicked()
        case "charInfo":
            guard let key = args.first as? String else { return }
            let names = (args.count > 1 ? args[1] as? [Any] : nil)?.compactMap { $0 as? String } ?? []
            let locked = (args.count > 2 ? args[2] as? Bool : nil) ?? false
            let error = (args.count > 3 ? args[3] as? String : nil) ?? ""
            sentFiles.insert(key)
            model?.note(key, names: names, locked: locked, error: error)
        case "charNeed":
            guard let key = args.first as? String else { return }
            let failed = !(model?.entries.first(where: { $0.id == key })?.error.isEmpty ?? true)
            if !failed, sentFiles.contains(key) {
                sentFiles.remove(key)
                pushData()
            }
        case "lineSound":
            let charId = args.first as? String ?? "default"
            guard !charId.contains("/"), !charId.hasPrefix("."), let dir = Self.bundleDir else { resolve(cb, ""); return }
            let charDir = dir.appendingPathComponent("assets/characters/\(charId)")
            resolve(cb, Self.fileURL(charDir, args.count > 1 ? args[1] : nil, max: 2 * 1024 * 1024))
        default:
            if cb > 0 { resolve(cb, nil) }
        }
    }

    // MARK: 기본 캐릭터 (character.json + 그림을 data: 주소로)

    private static let slots: [String] = {
        var a = ["back1", "back2", "head1", "head2", "head3", "head4", "head5", "body", "body2", "side1", "side2"]
        for i in 1...4 { a += ["ex\(i)", "ex\(i)p"] }
        for top in ["partTop", "partTop2", "partTop3"] { a += [top, top + "Blink", top + "Sh"] }
        a += ["bbTL", "bbTR", "bbBL", "bbBR", "bbSkin", "petImg1", "petImg2", "petImg3"]
        return a
    }()

    private static let builtInCharacter: [String: Any]? = {
        guard let dir = bundleDir?.appendingPathComponent("assets/characters/default"),
              let data = try? Data(contentsOf: dir.appendingPathComponent("character.json")),
              let c = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let maxImage = 8 * 1024 * 1024
        var out = c
        out["id"] = "default"
        for slot in slots { out[slot + "Url"] = fileURL(dir, c[slot], max: maxImage) }
        out["soundUrl"] = fileURL(dir, c["soundFile"], max: 2 * 1024 * 1024)
        out["fontUrl"] = fileURL(dir, c["fontFile"], max: 12 * 1024 * 1024)
        var rig: [[String: Any]] = []
        var ear = false
        for case let part as [String: Any] in (c["rig"] as? [Any] ?? []) {
            var p = part
            p["url"] = fileURL(dir, part["img"], max: maxImage)
            rig.append(p)
            ear = ear || (part["kind"] as? String) == "ear"
        }
        out["rig"] = rig
        out["head1EdgeUrl"] = ear ? (out["head1Url"] ?? "") : ""
        return out
    }()

    private static func fileURL(_ dir: URL, _ name: Any?, max: Int) -> String {
        guard let s = name as? String, !s.isEmpty else { return "" }
        if s.hasPrefix("data:") || s.hasPrefix("https:") || s.hasPrefix("http:") { return s }
        if s.contains("/") || s.contains("\\") || s.hasPrefix(".") { return "" }
        let ext = (s as NSString).pathExtension.lowercased()
        if ext == "bcp" { return "" }
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(s)), !d.isEmpty, d.count <= max,
              let mime = sniff(d, ext) else { return "" }
        return "data:\(mime);base64,\(d.base64EncodedString())"
    }

    private static func sniff(_ d: Data, _ ext: String) -> String? {
        let b = [UInt8](d.prefix(12))
        if b.count >= 4, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return "image/png" }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8 { return "image/jpeg" }
        if b.count >= 12, Array(b[0..<4]) == Array("RIFF".utf8), Array(b[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
        if b.count >= 4, Array(b[0..<4]) == Array("GIF8".utf8) { return "image/gif" }
        let byExt = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp",
                     "gif": "image/gif", "wav": "audio/wav", "mp3": "audio/mpeg", "ogg": "audio/ogg",
                     "m4a": "audio/mp4", "ttf": "font/ttf", "otf": "font/otf", "woff": "font/woff", "woff2": "font/woff2"]
        return byExt[ext]
    }

    static func json(_ v: Any?) -> String {
        guard let v, !(v is NSNull) else { return "null" }
        guard let d = try? JSONSerialization.data(withJSONObject: [v]),
              let s = String(data: d, encoding: .utf8), s.count >= 2 else { return "null" }
        return String(s.dropFirst().dropLast())
    }
}
