import AVFoundation
import ImageIO
import SwiftUI
import UIKit
import WebKit

/// 인터넷 그림(앨범아트)을 받아 와서 기억해 두는 보기. 곡이 바뀔 때 깜빡이지 않게 이전 그림을 잠깐 유지한다.
struct RemoteImage: View {
    let url: URL?
    @State private var image: UIImage?

    private static let cache = NSCache<NSURL, UIImage>()

    var body: some View {
        // 그림이 가로세로 비율대로 커지면서 자기 칸보다 커지지 않게, 빈 칸 위에 얹고 잘라낸다.
        Color.white.opacity(image == nil ? 0.06 : 0)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = Self.cache.object(forKey: url as NSURL) { image = hit; return }
            guard let res = try? await URLSession.shared.data(from: url), let img = UIImage(data: res.0) else { return }
            Self.cache.setObject(img, forKey: url as NSURL)
            withAnimation(.easeInOut(duration: 0.4)) { image = img }
        }
    }
}

/// 움짤을 프레임별 시간 그대로 돌린다.
struct GIFView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.contentMode = .scaleAspectFill
        v.clipsToBounds = true
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        v.image = Self.animatedImage(url)
        return v
    }

    func updateUIView(_ v: UIImageView, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.url = url
            v.image = Self.animatedImage(url)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    final class Coordinator { var url: URL; init(url: URL) { self.url = url } }

    static func animatedImage(_ url: URL) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(src)
        var frames: [UIImage] = []
        var total: Double = 0
        for i in 0..<count {
            guard let cg = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            frames.append(UIImage(cgImage: cg))
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            total += max(delay, 0.02)
        }
        if frames.count <= 1 { return frames.first }
        return UIImage.animatedImage(with: frames, duration: total)
    }
}

/// 영상은 소리 없이 계속 반복 재생한다.
struct LoopingVideoView: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
        var url: URL?
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.playerLayer.videoGravity = .resizeAspectFill
        configure(v)
        return v
    }

    func updateUIView(_ v: PlayerView, context: Context) {
        if v.url != url { configure(v) }
    }

    private func configure(_ v: PlayerView) {
        let item = AVPlayerItem(url: url)
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        v.looper = AVPlayerLooper(player: player, templateItem: item)
        v.playerLayer.player = player
        v.url = url
        player.play()
    }

    static func dismantleUIView(_ v: PlayerView, coordinator: ()) {
        v.playerLayer.player?.pause()
        v.looper = nil
    }
}

/// 유튜브 공식 재생기를 소리 없이, 컨트롤 없이, 무한 반복으로 띄운다. 영상은 내려받지 않는다.
struct YouTubeLoopView: UIViewRepresentable {
    let videoID: String

    final class Coordinator { var loaded: String? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.isUserInteractionEnabled = false   // 꾹 누르기는 대시보드가 받는다
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        guard context.coordinator.loaded != videoID else { return }
        context.coordinator.loaded = videoID
        let id = videoID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        // 유튜브 재생기 API로 띄워서, 끝나기 직전에 처음으로 되감는다.
        // 그러면 끝 화면(추천 영상·재생 버튼)이 안 나오고, 처음 불러올 때 뜨는 제목·재생 버튼은 검은 막으로 가린다.
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}
        #p,iframe{position:absolute;inset:0;width:100%;height:100%;border:0;pointer-events:none}
        #c{position:absolute;inset:0;background:#000;transition:opacity .5s;pointer-events:none;z-index:2}</style>
        </head><body><div id="p"></div><div id="c"></div>
        <script>
        var player, cover = document.getElementById('c'), hidden = false;
        function hideCover(){ if(!hidden){ hidden = true; setTimeout(function(){ cover.style.opacity = 0; }, 700); } }
        function onYouTubeIframeAPIReady(){
          player = new YT.Player('p', {
            videoId: '\(id)',
            playerVars: {autoplay:1, mute:1, controls:0, playsinline:1, rel:0, iv_load_policy:3,
                         disablekb:1, fs:0, modestbranding:1, loop:1, playlist:'\(id)', origin:'https://kuukan.local'},
            events: {
              onReady: function(e){ e.target.mute(); e.target.playVideo(); },
              onStateChange: function(e){
                if (e.data === 1) hideCover();
                if (e.data === 0 || e.data === 2) { player.seekTo(0, true); player.playVideo(); }
              }
            }
          });
          setInterval(function(){
            if (!player || !player.getDuration) return;
            var d = player.getDuration(), t = player.getCurrentTime();
            if (d > 1 && t > d - 0.4) player.seekTo(0, true);
          }, 100);
        }
        </script>
        <script src="https://www.youtube.com/iframe_api"></script>
        </body></html>
        """
        // 유튜브는 재생기를 띄운 곳의 주소(리퍼러)가 있어야 재생한다.
        web.loadHTMLString(html, baseURL: URL(string: "https://kuukan.local/"))
    }
}
