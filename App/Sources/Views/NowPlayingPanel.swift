import SwiftUI

/// 왼쪽 절반: 스포티파이 지금 재생 중.
struct NowPlayingPanel: View {
    let now: Date
    @Environment(SpotifyService.self) private var spotify
    @Binding var showSettings: Bool
    @State private var showQueue = false
    @State private var scrub: Double?
    @Environment(AppSettings.self) private var settings
    @GestureState private var pinch: CGFloat = 1

    @Environment(LyricsService.self) private var lyrics

    var body: some View {
        ZStack(alignment: .top) {
            if let track = spotify.track {
                // 앨범아트·곡 정보·버튼·가사를 한 덩어리로 칸 위아래 가운데에 둔다.
                VStack(alignment: .leading, spacing: 18) {
                    art(track)
                    titleRow(track)
                    progress(track)
                    controls
                    if settings.showLyrics && !lyrics.lines.isEmpty {
                        lyricsView(track)
                    }
                }
                .padding(.top, 28)   // 위쪽 '재생 중' 글자와 안 겹치게
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                emptyState
                    .padding(.top, 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            header
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glassCard(cornerRadius: 32)
        .sheet(isPresented: $showQueue) { QueueSheet() }
        .task(id: spotify.track?.id) { await lyrics.load(spotify.track) }
    }

    /// 재생 버튼 아래 가사. 지금 줄은 노래방처럼 부르는 만큼 칠해지고, 다음 줄은 흐리게.
    private func lyricsView(_ track: SpotifyService.Track) -> some View {
        // 1초 시계로는 칠하기가 뚝뚝 끊겨서, 가사만 화면 갱신마다 다시 그린다.
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            // 화면이 늦게 그려지는 만큼 살짝 앞당겨서 노래보다 늦지 않게.
            let ms = spotify.progress(at: ctx.date) + 150
            let pos = lyrics.current(at: ms)
            VStack(spacing: 8) {
                Group {
                    if let line = pos.now, !line.words.isEmpty {
                        KaraokeLine(line: line, ms: ms)
                    } else {
                        Text("♪").font(.app(size: 22, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                    }
                }
                .id("now-\(pos.now?.time ?? -1)")
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .move(edge: .top).combined(with: .opacity)))
                Text(pos.next?.text ?? " ")
                    .font(.app(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.28))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .id("next-\(pos.next?.time ?? -1)")
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .clipped()
            .animation(.easeInOut(duration: 0.35), value: pos.now?.time)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("가사: \(pos.now?.text ?? "")")
        }
    }

    /// 앨범아트. 두 손가락으로 오므리면 작아지고 벌리면 커진다(크기는 기억해 둔다).
    private func art(_ track: SpotifyService.Track) -> some View {
        let r = AppSettings.albumArtRange
        let side = min(max(settings.albumArtSize * pinch, r.lowerBound), r.upperBound)
        return RemoteImage(url: track.artURL)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: side, maxHeight: side)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
            .frame(maxWidth: .infinity)
            .gesture(MagnifyGesture()
                .updating($pinch) { v, s, _ in s = v.magnification }
                .onEnded { v in
                    settings.albumArtSize = min(max(settings.albumArtSize * v.magnification, r.lowerBound), r.upperBound)
                })
            .accessibilityLabel("앨범아트")
            .accessibilityHint("두 손가락으로 오므리거나 벌려서 크기를 바꿀 수 있어")
    }

    private var header: some View {
        HStack {
            Text(spotify.isPlaying ? "재생 중" : "일시정지됨")
                .font(.app(size: 13, weight: .bold))
                .foregroundStyle(Palette.dim)
            Spacer()
            if let device = spotify.deviceName {
                Label(device, systemImage: "hifispeaker.fill")
                    .font(.app(size: 13, weight: .bold))
                    .foregroundStyle(Palette.spotifyGreen)
                    .lineLimit(1)
            }
        }
    }

    private func titleRow(_ track: SpotifyService.Track) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title)
                    .font(.app(size: 28, weight: .heavy))
                    .lineLimit(1)
                Text(track.artists)
                    .font(.app(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                Task { await spotify.toggleLike() }
            } label: {
                Image(systemName: spotify.isLiked ? "checkmark.circle.fill" : "plus.circle")
                    .font(.app(size: 28))
                    .foregroundStyle(spotify.isLiked ? Palette.spotifyGreen : .white.opacity(0.8))
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spotify.isLiked ? "좋아요 취소" : "좋아요 표시")
        }
    }

    private func progress(_ track: SpotifyService.Track) -> some View {
        let duration = max(track.durationMs, 1)
        let current = scrub.map { Int($0 * Double(duration)) } ?? spotify.progress(at: now)
        let fraction = Double(current) / Double(duration)
        return VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25)).frame(height: 4)
                    Capsule().fill(scrub == nil ? Color.white : Palette.spotifyGreen)
                        .frame(width: geo.size.width * fraction, height: 4)
                    Circle().fill(.white)
                        .frame(width: scrub == nil ? 12 : 18, height: scrub == nil ? 12 : 18)
                        .offset(x: geo.size.width * fraction - (scrub == nil ? 6 : 9))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in scrub = min(max(v.location.x / geo.size.width, 0), 1) }
                    .onEnded { _ in
                        if let s = scrub { Task { await spotify.seek(toFraction: s) } }
                        scrub = nil
                    })
            }
            .frame(height: 24)
            HStack {
                Text(Self.time(current))
                Spacer()
                Text("-" + Self.time(duration - current))
            }
            .font(.app(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(Palette.dim)
        }
        .animation(.linear(duration: 0.2), value: fraction)
    }

    private var controls: some View {
        HStack {
            iconButton(spotify.shuffle ? "shuffle" : "shuffle", tint: spotify.shuffle ? Palette.spotifyGreen : Palette.dim,
                       label: spotify.shuffle ? "셔플 끄기" : "셔플 켜기", dot: spotify.shuffle) {
                Task { await spotify.toggleShuffle() }
            }
            Spacer()
            iconButton("backward.end.fill", size: 30, label: "이전 곡") { Task { await spotify.previous() } }
            Spacer()
            Button {
                Task { await spotify.togglePlay() }
            } label: {
                Image(systemName: spotify.isPlaying ? "pause.fill" : "play.fill")
                    .font(.app(size: 28, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 52, height: 52)
            }
            .buttonBorderShape(.circle)
            .glassButton(prominent: true, tint: Palette.spotifyGreen)
            .accessibilityLabel(spotify.isPlaying ? "일시정지" : "재생")
            Spacer()
            iconButton("forward.end.fill", size: 30, label: "다음 곡") { Task { await spotify.next() } }
            Spacer()
            iconButton("list.bullet", tint: Palette.dim, label: "재생목록 보기") {
                Task { await spotify.refreshQueue() }
                showQueue = true
            }
        }
    }

    private func iconButton(_ name: String, size: CGFloat = 22, tint: Color = .white, label: String,
                            dot: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: name).font(.app(size: size, weight: .semibold))
                Circle().fill(dot ? tint : .clear).frame(width: 4, height: 4)
            }
            .foregroundStyle(tint)
            .frame(width: 56, height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "music.note")
                .font(.app(size: 64, weight: .light))
                .foregroundStyle(Palette.dim)
            if spotify.signedIn {
                Text("지금 재생 중인 곡이 없어")
                    .font(.app(size: 20, weight: .bold))
                Text("컴퓨터나 휴대폰에서 스포티파이를 틀어줘!")
                    .foregroundStyle(Palette.dim)
            } else {
                Text("스포티파이를 연결해줘")
                    .font(.app(size: 20, weight: .bold))
                Button("설정 열기") { showSettings = true }
                    .glassButton(prominent: true, tint: Palette.spotifyGreen)
            }
            if let e = spotify.lastError {
                Text(e).font(.footnote).foregroundStyle(Palette.dim).multilineTextAlignment(.center)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    static func time(_ ms: Int) -> String {
        let s = max(ms, 0) / 1000
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// 다음에 나올 곡 목록.
struct QueueSheet: View {
    @Environment(SpotifyService.self) private var spotify
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let t = spotify.track {
                    Section("지금 재생 중") { row(t.title, t.artists, t.artURL) }
                }
                Section("다음 재생") {
                    if spotify.queue.isEmpty {
                        Text("대기 중인 곡이 없어").foregroundStyle(.secondary)
                    }
                    ForEach(spotify.queue) { q in row(q.title, q.artists, q.artURL) }
                }
            }
            .navigationTitle("재생목록")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
        }
    }

    private func row(_ title: String, _ artists: String, _ art: URL?) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: art)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).lineLimit(1)
                Text(artists).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// 노래방 가사 한 줄: 단어마다 부르는 시간만큼 왼쪽부터 하얗게 칠한다. 칸보다 길면 통째로 줄인다.
private struct KaraokeLine: View {
    let line: LyricsService.Line
    let ms: Int
    @State private var natural: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let scale = natural > 0 ? min(1, geo.size.width / natural) : 1
            HStack(spacing: 0) {
                ForEach(Array(line.words.enumerated()), id: \.offset) { i, w in
                    word((i == 0 || w.joined ? "" : " ") + w.text, fill: fill(w))
                }
            }
            .fixedSize()
            .background(GeometryReader { g in
                Color.clear.onAppear { natural = g.size.width }
                    .onChange(of: g.size.width) { _, v in natural = v }
            })
            .scaleEffect(scale)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: 30)
    }

    private func fill(_ w: LyricsService.Word) -> CGFloat {
        if ms <= w.start { return 0 }
        if ms >= w.end || w.end <= w.start { return 1 }
        return CGFloat(ms - w.start) / CGFloat(w.end - w.start)
    }

    private func word(_ text: String, fill: CGFloat) -> some View {
        let base = Text(text).font(.app(size: 22, weight: .bold))
        return base
            .foregroundStyle(.white.opacity(0.35))
            .overlay(alignment: .leading) {
                base.foregroundStyle(.white)
                    .mask(alignment: .leading) {
                        GeometryReader { g in Rectangle().frame(width: g.size.width * fill) }
                    }
            }
    }
}
