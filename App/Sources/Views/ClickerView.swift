import SwiftUI
import UniformTypeIdentifiers

/// 클리커 캐릭터. 톡 누르면 딸깍, 꾹 누르면 캐릭터 그림 바꾸기 창이 열린다.
struct ClickerView: View {
    @Environment(ClickerModel.self) private var clicker
    @State private var showSkin = false
    var size: CGFloat = 150

    var body: some View {
        VStack(spacing: -6) {
            if let text = clicker.bubble {
                Text(text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        if clicker.bubbleIsReminder {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Palette.meeting, lineWidth: 2)
                        }
                    }
                    .fixedSize()
                    .id(clicker.bubbleID)
                    .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                    .zIndex(1)
            }
            character
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: clicker.bubbleID)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: clicker.bubble == nil)
        .sheet(isPresented: $showSkin) { ClickerSkinSheet() }
    }

    private var character: some View {
        ZStack {
            if let bodyImg = clicker.bodyImage {
                Image(uiImage: bodyImg).resizable().scaledToFit()
            }
            head
                .scaleEffect(x: clicker.pressed ? 1.03 : 1, y: clicker.pressed ? 0.93 : 1, anchor: .bottom)
                .offset(y: clicker.pressed ? size * 0.04 : 0)
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.12, dampingFraction: 0.45), value: clicker.pressed)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in clicker.pressDown() }
            .onEnded { _ in clicker.pressUp() })
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.8).onEnded { _ in
            clicker.pressUp()
            showSkin = true
        })
        .accessibilityElement()
        .accessibilityLabel("클리커 캐릭터")
        .accessibilityHint("두 번 탭하면 딸깍, 길게 누르면 그림 바꾸기")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { clicker.pressDown(); clicker.pressUp() }
    }

    @ViewBuilder private var head: some View {
        if clicker.pressed, clicker.face < clicker.pressedImages.count {
            Image(uiImage: clicker.pressedImages[clicker.face]).resizable().scaledToFit()
        } else if let f = clicker.faceImage {
            Image(uiImage: f).resizable().scaledToFit()
        }
    }
}

/// 캐릭터 부위별 그림을 파일 앱에서 골라 바꾸는 창.
struct ClickerSkinSheet: View {
    @Environment(ClickerModel.self) private var clicker
    @Environment(\.dismiss) private var dismiss
    @State private var importing: ClickerModel.Part?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ClickerModel.Part.allCases) { part in
                        HStack(spacing: 16) {
                            preview(part)
                                .frame(width: 64, height: 64)
                                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(part.label).font(.headline)
                                Text(clicker.customParts.contains(part) ? "직접 고른 그림" : "기본 그림")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if clicker.customParts.contains(part) {
                                Button("기본으로") { clicker.resetPart(part) }
                                    .buttonStyle(.borderless)
                            }
                            Button("파일 고르기") { importing = part }
                                .glassButton()
                        }
                        .padding(.vertical, 4)
                    }
                } footer: {
                    Text("투명 배경 PNG 를 추천해. 몸과 얼굴은 같은 크기의 정사각형 그림이면 딱 맞게 겹쳐져.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("클리커 캐릭터")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                          allowedContentTypes: [.png, .image]) { result in
                guard let part = importing else { return }
                importing = nil
                switch result {
                case .success(let url):
                    do { try clicker.setPart(part, from: url); error = nil } catch { self.error = error.localizedDescription }
                case .failure(let e):
                    error = e.localizedDescription
                }
            }
        }
    }

    @ViewBuilder private func preview(_ part: ClickerModel.Part) -> some View {
        let img: UIImage? = switch part {
        case .body: clicker.bodyImage
        case .face: clicker.faceImage
        case .pressed: clicker.pressedImages.first
        }
        if let img { Image(uiImage: img).resizable().scaledToFit() }
    }
}
