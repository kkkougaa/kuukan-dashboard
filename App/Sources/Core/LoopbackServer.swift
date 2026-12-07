import Foundation
import Network

/// 로그인 후 돌아오는 주소(http://127.0.0.1:포트/경로)를 앱 안에서 직접 받는 아주 작은 수신기.
/// 스포티파이는 앱 전용 주소 대신 이런 기기 자신 주소(루프백)를 권한다.
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let path: String
    private let queue = DispatchQueue(label: "kuukan.loopback")
    private var onURL: ((URL) -> Void)?
    private var finished = false

    init(port: UInt16, path: String) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        self.path = path
    }

    /// 돌아온 주소 전체(쿼리 포함)를 한 번 넘겨준다.
    func start(onURL: @escaping (URL) -> Void) {
        self.onURL = onURL
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener.start(queue: queue)
    }

    func stop() {
        queue.async { [self] in
            onURL = nil
            listener.cancel()
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { conn.cancel(); return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            // 첫 줄: GET /callback?code=... HTTP/1.1
            let target = request.components(separatedBy: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let isCallback = target.hasPrefix(self.path)
            let body = isCallback
                ? "<html><head><meta charset=utf-8><meta name=viewport content='width=device-width'></head><body style='font-family:-apple-system;background:#111;color:#fff;text-align:center;padding-top:30vh'><h2>로그인 완료!</h2><p>잠깐만 기다리면 창이 닫혀.</p></body></html>"
                : "<html><body></body></html>"
            let bytes = Data(body.utf8)
            let head = "HTTP/1.1 \(isCallback ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in conn.cancel() })
            if isCallback, !self.finished, let url = URL(string: "http://127.0.0.1" + target) {
                self.finished = true
                let cb = self.onURL
                DispatchQueue.main.async { cb?(url) }
            }
        }
    }
}
