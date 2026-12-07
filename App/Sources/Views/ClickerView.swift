import SwiftUI
import UniformTypeIdentifiers

/// 클리커 캐릭터 자리. 톡 누르면 딸깍, 꾹 누르면 캐릭터 파일(.cvclk) 고르기 창이 열린다.
struct ClickerView: View {
    var size: CGFloat = 150
    @State private var showPicker = false

    var body: some View {
        let g = ClickerHost.geometry(size: size)
        ClickerHost(size: size) { showPicker = true }
            .frame(width: g.width, height: g.height)
            .accessibilityLabel("클리커 캐릭터")
            .accessibilityHint("길게 누르면 캐릭터 파일을 고를 수 있어")
            .sheet(isPresented: $showPicker) { ClickerPickerSheet() }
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
