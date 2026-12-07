import PhotosUI
import SwiftUI

/// 고른 사진·움짤·영상을 정해 둔 배치(자르기 또는 가운데 두기)대로 그린다.
struct MediaCanvas: View {
    @Environment(MediaStore.self) private var media
    let size: CGSize
    var zoom: CGFloat? = nil       // 편집 중일 때 잠깐 쓰는 값
    var offset: CGSize? = nil

    var body: some View {
        let base = Self.baseSize(aspect: media.aspect, in: size, fit: media.fit)
        let z = zoom ?? media.zoom
        let o = offset ?? CGSize(width: media.offsetX * size.width, height: media.offsetY * size.height)
        ZStack {
            media.background
            content
                .frame(width: base.width, height: base.height)
                .scaleEffect(z)
                .offset(o)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    @ViewBuilder private var content: some View {
        if let url = media.fileURL {
            switch media.kind {
            case .image:
                if let img = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: img).resizable().scaledToFill()
                }
            case .gif: GIFView(url: url)
            case .video: LoopingVideoView(url: url)
            case .youtube, .none: EmptyView()
            }
        } else if media.kind == .youtube, let id = media.youtubeID {
            YouTubeLoopView(videoID: id)
        }
    }

    /// 확대 1배일 때 그림이 차지하는 크기. 꽉 차게면 칸을 덮고, 가운데 두기면 칸 안에 다 들어간다.
    static func baseSize(aspect: CGFloat, in c: CGSize, fit: MediaStore.Fit) -> CGSize {
        let a = max(aspect, 0.01)
        let wider = a > c.width / max(c.height, 1)
        switch fit {
        case .fill: return wider ? CGSize(width: c.height * a, height: c.height) : CGSize(width: c.width, height: c.width / a)
        case .center: return wider ? CGSize(width: c.width, height: c.width / a) : CGSize(width: c.height * a, height: c.height)
        }
    }

    /// 꽉 차게일 때는 가장자리가 비지 않도록 이동을 막는다.
    static func clamp(_ o: CGSize, zoom: CGFloat, aspect: CGFloat, in c: CGSize, fit: MediaStore.Fit) -> CGSize {
        guard fit == .fill else { return o }
        let b = baseSize(aspect: aspect, in: c, fit: fit)
        let mx = max(0, (b.width * zoom - c.width) / 2)
        let my = max(0, (b.height * zoom - c.height) / 2)
        return CGSize(width: min(max(o.width, -mx), mx), height: min(max(o.height, -my), my))
    }
}

/// 오른쪽 아래 큰 칸: 형이 고른 것 + 클리커. 빈 곳을 꾹 누르면 바꾸기·자르기 창이 열린다.
struct MediaPanel: View {
    @Environment(MediaStore.self) private var media
    @State private var showEditor = false
    @State private var pick: PhotosPickerItem?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                if media.hasMedia {
                    MediaCanvas(size: geo.size)
                        .contentShape(Rectangle())
                        .onLongPressGesture(minimumDuration: 0.6) { showEditor = true }
                } else {
                    empty
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                ClickerView(panel: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            .onAppear { media.panelSize = geo.size }
            .onChange(of: geo.size) { _, s in media.panelSize = s }
        }
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .glassCard(cornerRadius: 32)
        .sheet(isPresented: $showEditor) { MediaEditorSheet() }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Palette.dim)
            Text("좋아하는 사진·움짤·영상을 띄워봐")
                .font(.system(size: 17, weight: .semibold))
            HStack(spacing: 12) {
                PhotosPicker(selection: $pick, matching: .any(of: [.images, .videos])) {
                    Label(media.loading ? "가져오는 중…" : "사진에서 고르기", systemImage: "plus")
                }
                .glassButton(prominent: true)
                Button { showEditor = true } label: { Label("유튜브 링크", systemImage: "play.rectangle") }
                    .glassButton()
            }
        }
        .onChange(of: pick) { _, item in
            guard let item else { return }
            Task { await media.load(item); pick = nil; showEditor = true }
        }
    }
}

/// 자르기·배치 편집. 화면에 보이는 칸과 같은 비율로 보여주고, 손가락으로 옮기고 벌려서 맞춘다.
struct MediaEditorSheet: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    @State private var pick: PhotosPickerItem?
    @State private var link = ""

    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero         // 미리보기 칸 기준 포인트
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        @Bindable var media = media
        NavigationStack {
            VStack(spacing: 20) {
                GeometryReader { geo in
                    let box = fitted(media.panelSize, in: geo.size)
                    let liveZoom = max(0.2, min(zoom * pinch, 8))
                    let liveOffset = MediaCanvas.clamp(CGSize(width: offset.width + drag.width,
                                                              height: offset.height + drag.height),
                                                       zoom: liveZoom, aspect: media.aspect, in: box, fit: media.fit)
                    MediaCanvas(size: box, zoom: liveZoom, offset: liveOffset)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(.white.opacity(0.5), lineWidth: 1))
                        .overlay(grid(box))
                        .gesture(SimultaneousGesture(
                            MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }
                                .onEnded { v in zoom = max(media.fit == .fill ? 1 : 0.2, min(zoom * v.magnification, 8)) ; commit(box) },
                            DragGesture().updating($drag) { v, s, _ in s = v.translation }
                                .onEnded { v in
                                    offset.width += v.translation.width
                                    offset.height += v.translation.height
                                    commit(box)
                                }))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onAppear {
                            zoom = media.zoom
                            offset = CGSize(width: media.offsetX * box.width, height: media.offsetY * box.height)
                        }
                }

                VStack(spacing: 14) {
                    Picker("배치", selection: $media.fit) {
                        Text("꽉 차게 자르기").tag(MediaStore.Fit.fill)
                        Text("가운데 두기").tag(MediaStore.Fit.center)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)
                    .onChange(of: media.fit) { _, _ in zoom = 1; offset = .zero; media.resetLayout() }

                    HStack(spacing: 12) {
                        if media.fit == .center {
                            ColorPicker("배경색", selection: $media.background, supportsOpacity: false)
                                .fixedSize()
                        }
                        Button("처음 상태로") { zoom = 1; offset = .zero; media.resetLayout() }
                            .glassButton()
                        PhotosPicker(selection: $pick, matching: .any(of: [.images, .videos])) {
                            Label("다른 걸로 바꾸기", systemImage: "photo")
                        }
                        .glassButton()
                        Button("지우기", role: .destructive) { media.clear(); dismiss() }
                            .glassButton()
                    }
                    HStack(spacing: 12) {
                        TextField("유튜브 링크 붙여 넣기", text: $link)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.URL)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 420)
                        Button("유튜브 적용") {
                            do { try media.setYouTube(link); zoom = 1; offset = .zero; link = "" }
                            catch { media.lastError = error.localizedDescription }
                        }
                        .glassButton(prominent: true)
                        .disabled(link.isEmpty)
                    }
                    if let e = media.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
                    Text(media.kind == .image ? "두 손가락으로 벌려서 확대하고, 끌어서 보일 부분을 골라줘."
                         : media.kind == .youtube ? "유튜브 영상은 내려받지 않고 유튜브 재생기로 소리 없이 계속 반복돼. 인터넷이 필요해."
                         : "움짤·영상은 소리 없이 계속 반복돼. 작으면 꽉 차게, 아니면 가운데 두고 배경색을 골라줘.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .navigationTitle("사진·움짤·영상")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task { await media.load(item); pick = nil; zoom = 1; offset = .zero }
            }
        }
    }

    /// 편집한 값을 칸 크기에 대한 비율로 바꿔 저장한다.
    private func commit(_ box: CGSize) {
        let o = MediaCanvas.clamp(offset, zoom: zoom, aspect: media.aspect, in: box, fit: media.fit)
        offset = o
        media.zoom = zoom
        media.offsetX = o.width / max(box.width, 1)
        media.offsetY = o.height / max(box.height, 1)
    }

    private func fitted(_ panel: CGSize, in avail: CGSize) -> CGSize {
        let a = panel.width / max(panel.height, 1)
        let w = min(avail.width, avail.height * a)
        return CGSize(width: w, height: w / a)
    }

    private func grid(_ box: CGSize) -> some View {
        Path { p in
            for i in 1...2 {
                let x = box.width * CGFloat(i) / 3, y = box.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: box.height))
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: box.width, y: y))
            }
        }
        .stroke(.white.opacity(0.25), lineWidth: 0.5)
        .allowsHitTesting(false)
    }
}
