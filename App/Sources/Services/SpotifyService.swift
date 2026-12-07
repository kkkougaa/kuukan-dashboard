import Foundation
import Observation

/// 스포티파이 웹 연동. 다른 기기(사무실 컴퓨터 등)에서 재생 중인 곡을 보고 조작한다.
/// 조작(이전·다음·재생·탐색·셔플)은 프리미엄 계정에서만 된다.
@MainActor
@Observable
final class SpotifyService {
    struct Track: Equatable {
        var id: String
        var uri: String
        var title: String
        var artists: String
        var album: String
        var artURL: URL?
        var durationMs: Int
        /// 녹음 고유번호(ISRC). 가사를 정확히 찾는 데 쓴다. 안 오면 비어 있다.
        var isrc: String? = nil
    }

    struct QueueItem: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var artists: String
        var artURL: URL?
    }

    private(set) var track: Track?
    private(set) var isPlaying = false
    private(set) var shuffle = false
    private(set) var repeatMode = "off"
    private(set) var deviceName: String?
    private(set) var isLiked = false
    private(set) var queue: [QueueItem] = []
    private(set) var lastError: String?
    private(set) var signedIn = false

    /// 마지막으로 받은 재생 위치와 받은 시각. 화면은 이걸로 매끄럽게 움직인다.
    private var progressMs = 0
    private var progressAt = Date()

    private let settings: AppSettings
    private var pollTask: Task<Void, Never>?

    static let redirectURI = "http://127.0.0.1:8888/callback"

    init(settings: AppSettings) {
        self.settings = settings
        signedIn = client.isSignedIn
    }

    private var client: OAuthClient {
        OAuthClient(config: OAuthConfig(
            name: "spotify",
            authorizeURL: URL(string: "https://accounts.spotify.com/authorize")!,
            tokenURL: URL(string: "https://accounts.spotify.com/api/token")!,
            clientID: settings.spotifyClientID,
            redirectURI: Self.redirectURI,
            scopes: ["user-read-playback-state", "user-modify-playback-state",
                     "user-read-currently-playing", "user-library-read", "user-library-modify"]))
    }

    func progress(at now: Date) -> Int {
        guard let track else { return 0 }
        let p = isPlaying ? progressMs + Int(now.timeIntervalSince(progressAt) * 1000) : progressMs
        return min(max(p, 0), track.durationMs)
    }

    // MARK: 로그인

    func signIn() async {
        do {
            try await client.signIn()
            signedIn = true
            lastError = nil
            await refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func signOut() {
        client.signOut()
        signedIn = false
        track = nil
    }

    // MARK: 주기적으로 상태 받기

    func start() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let playing = self?.isPlaying ?? false
                try? await Task.sleep(for: .seconds(playing ? 3 : 8))
            }
        }
    }

    func refresh() async {
        guard signedIn else { return }
        do {
            guard let data = try await request("GET", "/me/player?additional_types=episode") else {
                // 204: 아무 기기에서도 재생하지 않음
                track = nil; isPlaying = false; deviceName = nil
                return
            }
            let s = try JSONDecoder().decode(PlaybackState.self, from: data)
            let old = track?.id
            if let item = s.item {
                track = Track(id: item.id ?? item.uri ?? "",
                              uri: item.uri ?? "",
                              title: item.name,
                              artists: item.artists?.map(\.name).joined(separator: ", ") ?? item.show?.name ?? "",
                              album: item.album?.name ?? item.show?.name ?? "",
                              artURL: (item.album?.images ?? item.images ?? []).first.flatMap { URL(string: $0.url) },
                              durationMs: item.duration_ms ?? 0,
                              isrc: item.external_ids?.isrc)
            } else {
                track = nil
            }
            isPlaying = s.is_playing ?? false
            shuffle = s.shuffle_state ?? false
            repeatMode = s.repeat_state ?? "off"
            deviceName = s.device?.name
            progressMs = s.progress_ms ?? 0
            progressAt = Date()
            lastError = nil
            if track?.id != old {
                await refreshLiked()
                await refreshQueue()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refreshQueue() async {
        guard let data = try? await request("GET", "/me/player/queue"),
              let q = try? JSONDecoder().decode(QueueResponse.self, from: data) else { return }
        queue = q.queue.prefix(20).map {
            QueueItem(title: $0.name,
                      artists: $0.artists?.map(\.name).joined(separator: ", ") ?? $0.show?.name ?? "",
                      artURL: ($0.album?.images ?? $0.images ?? []).last.flatMap { URL(string: $0.url) })
        }
    }

    private func refreshLiked() async {
        guard let uri = track?.uri, !uri.isEmpty,
              let enc = uri.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let data = try? await request("GET", "/me/library/contains?uris=\(enc)"),
              let arr = try? JSONDecoder().decode([Bool].self, from: data) else { isLiked = false; return }
        isLiked = arr.first ?? false
    }

    // MARK: 조작

    func togglePlay() async {
        let wasPlaying = isPlaying
        progressMs = progress(at: Date()); progressAt = Date()
        isPlaying.toggle()
        await command("PUT", wasPlaying ? "/me/player/pause" : "/me/player/play")
    }

    func next() async { await command("POST", "/me/player/next"); await settleThenRefresh() }
    func previous() async { await command("POST", "/me/player/previous"); await settleThenRefresh() }

    func seek(toFraction f: Double) async {
        guard let track else { return }
        let ms = Int(Double(track.durationMs) * min(max(f, 0), 1))
        progressMs = ms; progressAt = Date()
        await command("PUT", "/me/player/seek?position_ms=\(ms)")
    }

    func toggleShuffle() async {
        shuffle.toggle()
        await command("PUT", "/me/player/shuffle?state=\(shuffle)")
        await refreshQueue()
    }

    func toggleLike() async {
        guard let uri = track?.uri, let enc = uri.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return }
        isLiked.toggle()
        await command(isLiked ? "PUT" : "DELETE", "/me/library?uris=\(enc)")
    }

    private func settleThenRefresh() async {
        try? await Task.sleep(for: .milliseconds(400))
        await refresh()
    }

    private func command(_ method: String, _ path: String) async {
        do { _ = try await request(method, path) } catch { lastError = error.localizedDescription }
    }

    /// 응답 본문을 돌려준다. 본문이 없으면(204 등) nil.
    private func request(_ method: String, _ path: String) async throws -> Data? {
        let token = try await client.validAccessToken()
        var req = URLRequest(url: URL(string: "https://api.spotify.com/v1" + path)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if method != "GET" { req.setValue("0", forHTTPHeaderField: "Content-Length") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300: return data.isEmpty ? nil : data
        case 401:
            signOut()
            throw OAuthError.notSignedIn
        case 403: throw SpotifyError.message("프리미엄 계정에서만 되는 조작이야.")
        case 404: throw SpotifyError.message("재생 중인 기기가 없어. 컴퓨터에서 스포티파이를 켜줘.")
        default: throw SpotifyError.message("스포티파이 오류 \(code)")
        }
    }
}

enum SpotifyError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}

// MARK: 응답 모양 (빠질 수 있는 값은 전부 선택값)

private struct SImage: Decodable { let url: String }
private struct SArtist: Decodable { let name: String }
private struct SAlbum: Decodable { let name: String; let images: [SImage]? }
private struct SShow: Decodable { let name: String }
private struct SItem: Decodable {
    let id: String?
    let uri: String?
    let name: String
    let duration_ms: Int?
    let artists: [SArtist]?
    let album: SAlbum?
    let images: [SImage]?   // 팟캐스트 회차
    let show: SShow?
    let external_ids: SExternalIDs?
}
private struct SExternalIDs: Decodable { let isrc: String? }
private struct SDevice: Decodable { let name: String? }
private struct PlaybackState: Decodable {
    let is_playing: Bool?
    let progress_ms: Int?
    let shuffle_state: Bool?
    let repeat_state: String?
    let device: SDevice?
    let item: SItem?
}
private struct QueueResponse: Decodable { let queue: [SItem] }
