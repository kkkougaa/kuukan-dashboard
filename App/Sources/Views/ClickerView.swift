import SwiftUI
import UniformTypeIdentifiers

/// 클리커 캐릭터. 톡 누르면 딸깍, 꾹 누르면 메뉴(자리 옮기기 / 캐릭터 파일)가 뜬다.
/// 자리 옮기기 중에는 끌어서 옮기고, 두 손가락으로 벌려서 크기를 바꾼다.
struct ClickerView: View {
    /// 캐릭터가 돌아다닐 수 있는 곳(화면 전체)의 크기.
    let panel: CGSize
    @Environment(ClickerModel.self) private var clicker
    @State private var showPicker = false
    @State private var showMenu = false
    @State private var editing = false
    @GestureState private var drag: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        let size = CGFloat(clicker.charSize)
        let g = ClickerHost.geometry(size: size)
        let live = min(max(size * pinch, CGFloat(ClickerModel.sizeRange.lowerBound)), CGFloat(ClickerModel.sizeRange.upperBound))
        let lg = ClickerHost.geometry(size: live)
        let c = clamp(CGPoint(x: center(g).x + drag.width, y: center(g).y + drag.height), lg)

        ClickerHost(size: size) { if !editing { showMenu = true } }
            .frame(width: g.width, height: g.height)
            .scaleEffect(live / size, anchor: .bottom)
            .allowsHitTesting(!editing)
            .overlay { if editing { editOverlay(g: g, live: lg) } }
            .position(c)
            .accessibilityLabel("클리커 캐릭터")
            .accessibilityHint("길게 누르면 자리를 옮기거나 캐릭터 파일을 고를 수 있어")
            .confirmationDialog("클리커", isPresented: $showMenu) {
                Button("자리·크기 옮기기") { withAnimation(.snappy) { editing = true } }
                Button("캐릭터 파일 고르기") { showPicker = true }
                if clicker.placeX != nil || clicker.charSize != 150 {
                    Button("원래 자리로", role: .destructive) { withAnimation(.snappy) { clicker.resetPlace() } }
                }
            }
            .sheet(isPresented: $showPicker) { ClickerPickerSheet() }
    }

    /// 옮기는 중일 때 캐릭터 위에 덮는 판: 점선 테두리, 끌기·벌리기, 다 됐어 버튼.
    private func editOverlay(g: (side: CGFloat, zone: CGFloat, bottom: CGFloat, width: CGFloat, height: CGFloat),
                             live: (side: CGFloat, zone: CGFloat, bottom: CGFloat, width: CGFloat, height: CGFloat)) -> some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(.white.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .contentShape(Rectangle())
                .gesture(SimultaneousGesture(
                    DragGesture()
                        .updating($drag) { v, s, _ in s = v.translation }
                        .onEnded { v in
                            let p = clamp(CGPoint(x: center(g).x + v.translation.width,
                                                  y: center(g).y + v.translation.height), g)
                            clicker.setPlace(x: p.x / max(panel.width, 1), y: p.y / max(panel.height, 1))
                        },
                    MagnifyGesture()
                        .updating($pinch) { v, s, _ in s = v.magnification }
                        .onEnded { v in
                            let old = clicker.charSize
                            clicker.setSize(old * v.magnification)
                            // 크기가 바뀌어도 화면 밖으로 안 나가게 자리를 다시 맞춘다.
                            let ng = ClickerHost.geometry(size: CGFloat(clicker.charSize))
                            let p = clamp(center(ng), ng)
                            clicker.setPlace(x: p.x / max(panel.width, 1), y: p.y / max(panel.height, 1))
                        }))
            Button("다 됐어") { withAnimation(.snappy) { editing = false } }
                .glassButton(prominent: true)
                .padding(.top, 10)
        }
        .frame(width: g.width, height: g.height)
    }

    /// 지금 저장된 자리(캐릭터 칸의 가운데). 없으면 오른쪽 아래 구석.
    private func center(_ g: (side: CGFloat, zone: CGFloat, bottom: CGFloat, width: CGFloat, height: CGFloat)) -> CGPoint {
        if let x = clicker.placeX, let y = clicker.placeY {
            return CGPoint(x: x * panel.width, y: y * panel.height)
        }
        // 처음엔 예전처럼 사진 칸 오른쪽 아래 구석.
        return CGPoint(x: panel.width - 42 - g.width / 2,
                       y: panel.height - 30 - g.height / 2)
    }

    /// 캐릭터 몸이 화면 밖으로 안 나가게. 캐릭터 둘레의 빈 여백은 칸 밖으로 나가도 된다.
    private func clamp(_ p: CGPoint, _ g: (side: CGFloat, zone: CGFloat, bottom: CGFloat, width: CGFloat, height: CGFloat)) -> CGPoint {
        let minX = g.width / 2 - g.side, maxX = panel.width - g.width / 2 + g.side
        let minY = g.height / 2 - g.zone + 40, maxY = panel.height - g.height / 2 + g.bottom
        return CGPoint(x: min(max(p.x, minX), max(minX, maxX)),
                       y: min(max(p.y, minY), max(minY, maxY)))
    }
}

/// 가져온 .cvclk 파일과 그 안의 캐릭터 중에서 고르는 창.
struct ClickerPickerSheet: View {
    @Environment(ClickerModel.self) private var clicker
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row(title: "기본 캐릭터", subtitle: nil, selected: clicker.selectedID.isEmpty) {
                        clicker.select("", index: 0)
                    }
                }
                ForEach(clicker.entries) { e in
                    Section {
                        if !e.error.isEmpty {
                            Text(e.error).foregroundStyle(.red).font(.subheadline)
                        } else if e.names.isEmpty {
                            row(title: e.label, subtitle: clicker.selectedID == e.id ? "여는 중…" : "골라서 열기",
                                selected: clicker.selectedID == e.id) { clicker.select(e.id, index: 0) }
                        } else {
                            ForEach(Array(e.names.enumerated()), id: \.offset) { i, name in
                                row(title: name, subtitle: nil, selected: clicker.selectedID == e.id && clicker.selectedIndex == i) {
                                    clicker.select(e.id, index: i)
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(e.label)
                            Spacer()
                            Button("지우기", role: .destructive) { clicker.remove(e.id) }
                                .font(.footnote)
                        }
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        importing = true
                    } label: {
                        Label(".cvclk 파일 가져오기", systemImage: "square.and.arrow.down")
                    }
                } footer: {
                    Text("클리커에서 내보낸 캐릭터 파일(.cvclk)을 통째로 적용해. 파일 하나에 캐릭터가 여러 개면 고를 수 있어.")
                }
            }
            .navigationTitle("클리커 캐릭터")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .json]) { result in
                switch result {
                case .success(let url):
                    do { try clicker.importFile(url); error = nil } catch { self.error = error.localizedDescription }
                case .failure(let e):
                    error = e.localizedDescription
                }
            }
        }
    }

    private func row(title: String, subtitle: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Palette.spotifyGreen) }
            }
        }
    }
}
