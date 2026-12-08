import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(SpotifyService.self) private var spotify
    @Environment(CalendarService.self) private var calendar
    @Environment(\.dismiss) private var dismiss
    @Environment(BeatService.self) private var beats
    private var beatStatus: String? { beats.status.isEmpty ? nil : "지금 곡 템포: " + beats.status }

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    TextField("스포티파이 앱 아이디", text: $settings.spotifyClientID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    LabeledContent("돌아올 주소", value: SpotifyService.redirectURI)
                        .textSelection(.enabled)
                    if spotify.signedIn {
                        Button("연결 끊기", role: .destructive) { spotify.signOut() }
                    } else {
                        Button("스포티파이 로그인") { Task { await spotify.signIn() } }
                            .disabled(settings.spotifyClientID.isEmpty)
                    }
                    if let e = spotify.lastError { Text(e).font(.footnote).foregroundStyle(.secondary) }
                    Toggle("재생 버튼 아래 가사 보기", isOn: $settings.showLyrics)
                    VStack(alignment: .leading) {
                        Text("앨범아트 크기 \(Int(settings.albumArtSize))")
                        Slider(value: $settings.albumArtSize, in: AppSettings.albumArtRange, step: 10)
                    }
                } header: {
                    Text("스포티파이")
                } footer: {
                    Text("스포티파이 개발자 페이지에서 앱을 하나 만들고, 돌아올 주소에 위 주소를 그대로 넣은 뒤 앱 아이디를 붙여 넣어줘. 재생 조작은 프리미엄 계정에서만 돼.")
                }

                Section {
                    Picker("가져오는 방법", selection: $settings.calendarMode) {
                        ForEach(CalendarMode.allCases) { Text($0.label).tag($0) }
                    }
                    switch settings.calendarMode {
                    case .ics:
                        TextField("일정 게시 링크 (ics)", text: $settings.icsURL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.URL)
                    case .graph:
                        TextField("마이크로소프트 앱 아이디", text: $settings.msClientID)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("회사(테넌트) 아이디 · 모르면 비워 둬", text: $settings.msTenant)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Toggle("공유받은 팀 일정도 보기", isOn: $settings.msSharedCalendars)
                            .onChange(of: settings.msSharedCalendars) { _, _ in
                                // 받는 권한이 달라지니 다시 로그인해야 한다.
                                if calendar.graphSignedIn { calendar.signOutGraph() }
                            }
                        LabeledContent("돌아올 주소", value: CalendarService.redirectURI)
                            .textSelection(.enabled)
                        if calendar.graphSignedIn {
                            Button("연결 끊기", role: .destructive) { calendar.signOutGraph() }
                            calendarPicker
                        } else {
                            Button("마이크로소프트 로그인") { Task { await calendar.signInGraph() } }
                                .disabled(settings.msClientID.isEmpty)
                        }
                    }
                    Stepper("회의 \(settings.meetingAlertMinutes)분 전에 알림", value: $settings.meetingAlertMinutes, in: 1...30)
                    Button("지금 새로 고침") { Task { await calendar.refresh() } }
                    if let e = calendar.lastError { Text(e).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("아웃룩 일정")
                } footer: {
                    Text("일정 게시 링크: 아웃룩 웹 → 설정 → 일정 → 공유 일정 → 일정 게시에서 '모든 세부 정보'로 게시하고 ics 링크를 복사해줘. 회사가 막아뒀다면 마이크로소프트 로그인 방식을 써봐(회사 관리자 승인이 필요할 수 있어). 날 초대한 회의는 내 기본 일정에 다 들어와. 팀이 공유해 준 일정(QA 팀 일정 같은 거)은 아웃룩에서 한 번 추가해 두면 위 목록에 뜨니까 켜 주면 돼.")
                }

                Section("근무 시간") {
                    DatePicker("출근", selection: minutesBinding($settings.workStart), displayedComponents: .hourAndMinute)
                    DatePicker("정시 퇴근", selection: minutesBinding($settings.workEnd), displayedComponents: .hourAndMinute)
                    Toggle("퇴근길 비·눈 알림", isOn: $settings.rainAlert)
                    if settings.rainAlert {
                        DatePicker("비·눈 알려줄 시각", selection: minutesBinding($settings.rainAlertTime), displayedComponents: .hourAndMinute)
                    }
                }

                Section {
                    Stepper(settings.waterEvery == 0 ? "물 알림 끔" : "물 마시기 \(settings.waterEvery)분마다",
                            value: $settings.waterEvery, in: 0...240, step: 15)
                    Stepper(settings.stretchEvery == 0 ? "스트레칭 알림 끔" : "스트레칭 \(settings.stretchEvery)분마다",
                            value: $settings.stretchEvery, in: 0...240, step: 15)
                } header: {
                    Text("물·스트레칭 알림")
                } footer: {
                    Text("근무 시간 동안 클리커가 말풍선으로 알려줘. 캐릭터를 누르면 확인!")
                }

                Section {
                    Toggle("딸깍 소리", isOn: $settings.clickerSound)
                    Toggle("노래에 맞춰 머리 까딱", isOn: $settings.clickerBeat)
                    if settings.clickerBeat {
                        Stepper("박자 맞추기 \(settings.beatOffset > 0 ? "+" : "")\(settings.beatOffset)ms",
                                value: $settings.beatOffset, in: -1000...1000, step: 50)
                        if let st = beatStatus { Text(st).font(.footnote).foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("클리커")
                } footer: {
                    Text("캐릭터는 캐릭터를 꾹 눌러서 .cvclk 파일을 고르면 바뀌어. 자리와 크기도 꾹 눌러서 옮길 수 있어. 머리 까딱은 곡 템포를 Deezer에서 찾아(곡 제목·가수를 보내) 맞추는데, 박이 떨어지는 자리는 짐작이라 어긋나면 박자 맞추기로 당기거나 늦춰줘.")
                }

                fontSection
            }
            .navigationTitle("설정")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .onDisappear {
                Task { await calendar.refresh() }
            }
        }
    }

    private func minutesBinding(_ b: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: b.wrappedValue / 60 % 24, minute: b.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
            set: { b.wrappedValue = WorkdayStore.minutes(of: $0) })
    }
    @State private var importingFont = false
    @State private var importRole: FontStore.Role = .regular

    /// 대시보드 전체 글꼴: 일반 글씨와 굵은 글씨를 따로.
    private var fontSection: some View {
        let fonts = FontStore.shared
        return Section {
            ForEach(FontStore.Role.allCases) { role in
                let slot = fonts.slot(role)
                Picker(role.label, selection: Binding(get: { slot.choice }, set: { fonts.setChoice($0, for: role) })) {
                    ForEach(FontStore.Choice.allCases) { c in
                        if c != .custom || slot.customName != nil {
                            Text(c == .custom ? (slot.displayName ?? c.label) : c.label).tag(c)
                        }
                    }
                }
                Button { importRole = role; importingFont = true } label: {
                    Label("\(role.label) 글꼴 파일 가져오기", systemImage: "textformat")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("12:34 다음 회의").font(.app(size: 24, weight: .heavy))
                Text("앞으로 3일 동안 잡힌 회의가 없어").font(.app(size: 16))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let e = fonts.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("글꼴")
        } footer: {
            Text("대시보드 화면 전체 글씨가 바뀌어. 일반 글씨와 굵은 글씨(제목, 시간 숫자)를 따로 고를 수 있어. 가진 글꼴 파일(.ttf, .otf)을 넣으면 그 칸에 바로 적용돼.")
        }
        .fileImporter(isPresented: $importingFont,
                      allowedContentTypes: [.font, UTType(filenameExtension: "ttf") ?? .data, UTType(filenameExtension: "otf") ?? .data]) { result in
            if case .success(let url) = result { fonts.importFont(url, for: importRole) }
        }
    }

    /// 볼 일정 고르기: 내 일정 + 남이 공유해 준 팀 일정.
    @ViewBuilder private var calendarPicker: some View {
        if calendar.calendars.isEmpty {
            Button(calendar.loadingCalendars ? "일정 목록 불러오는 중…" : "볼 일정 목록 불러오기") {
                Task { await calendar.loadCalendars() }
            }
            .disabled(calendar.loadingCalendars)
        } else {
            ForEach(calendar.calendars) { c in
                Toggle(isOn: Binding(get: { calendar.isSelected(c) }, set: { calendar.setSelected(c, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.isDefault ? "\(c.name) (내 기본 일정)" : c.name)
                        if !c.owner.isEmpty { Text(c.owner).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            Button("일정 목록 다시 불러오기") { Task { await calendar.loadCalendars() } }
        }
    }

}
