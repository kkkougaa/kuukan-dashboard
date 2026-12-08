import SwiftUI

/// 큰 시계 + 날씨.
struct ClockWeatherCard: View {
    let now: Date
    @Environment(WeatherService.self) private var weather

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(now, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                    .font(.app(size: 68, weight: .semibold).monospacedDigit())
                    .environment(\.locale, Locale(identifier: "en_GB"))  // 24시간제
                    .contentTransition(.numericText())
                Text(now, format: .dateTime.month().day().weekday(.wide))
                    .font(.app(size: 15, weight: .medium))
                    .foregroundStyle(Palette.dim)
                    .environment(\.locale, Locale(identifier: "ko_KR"))
            }
            Spacer()
            if let w = weather.now {
                let info = WeatherService.describe(w.code)
                HStack(spacing: 12) {
                    Image(systemName: info.1)
                        .symbolRenderingMode(.multicolor)
                        .font(.app(size: 42))
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(Int(w.temp.rounded()))°")
                            .font(.app(size: 38, weight: .semibold))
                        Text("\(info.0) · 최고 \(Int(w.high.rounded()))° 최저 \(Int(w.low.rounded()))°")
                            .font(.app(size: 13))
                            .foregroundStyle(Palette.dim)
                    }
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        .glassCard(cornerRadius: 32)
    }
}

/// 다음 회의 카드. 누르면 다가오는 회의 목록, 꾹 누르면 이 기기에만 저장하는 일정 추가.
struct MeetingCard: View {
    let now: Date
    /// "가기"를 누르면 회의 갔습니다 화면을 띄운다.
    var onGo: (Meeting) -> Void = { _ in }
    @Environment(CalendarService.self) private var calendar
    @Environment(\.openURL) private var openURL
    @State private var showList = false
    @State private var showAdd = false

    var body: some View {
        let next = calendar.nextMeeting(after: now)
        let current = calendar.currentMeeting(at: now)
        VStack(alignment: .leading, spacing: 6) {
            if let c = current {
                inProgress(c, next: next)
            } else if let m = next {
                let days = Self.daysAhead(m.start, from: now)
                HStack(spacing: 8) {
                    Text("다음 회의")
                        .font(.app(size: 13, weight: .bold))
                        .foregroundStyle(Palette.meeting)
                    if days > 0 {
                        // 오늘이 아니면 며칠 뒤인지 눈에 띄게.
                        Text("\(days)일 뒤")
                            .font(.app(size: 14, weight: .heavy))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(Palette.meeting, in: Capsule())
                        Text(m.start, format: .dateTime.month().day().weekday(.abbreviated))
                            .font(.app(size: 13, weight: .bold))
                            .foregroundStyle(Palette.meeting)
                    } else {
                        Text("· " + Self.until(m.start, from: now))
                            .font(.app(size: 13, weight: .bold))
                            .foregroundStyle(Palette.meeting)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    // 곧 시작하는 회의(30분 안)면 참여·가기 버튼.
                    if m.start.timeIntervalSince(now) <= 30 * 60 { actions(m) }
                }
                Text(WorkdayStore.hhmm(WorkdayStore.minutes(of: m.start)))
                    .font(.app(size: 42, weight: .heavy).monospacedDigit())
                    .foregroundStyle(days > 0 ? .white.opacity(0.75) : .white)
                Text(m.title)
                    .font(.app(size: 16, weight: .bold))
                    .lineLimit(2)
                if let warn = overlapLine(m) {
                    warn
                } else {
                    let sub = [m.local ? "직접 추가" : "", m.location].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !sub.isEmpty {
                        Text(sub)
                            .font(.app(size: 13))
                            .foregroundStyle(Palette.dim)
                            .lineLimit(1)
                    }
                }
            } else {
                Text("다음 회의")
                    .font(.app(size: 13, weight: .bold))
                    .foregroundStyle(Palette.meeting)
                Text("없음")
                    .font(.app(size: 42, weight: .heavy))
                Text(calendar.lastError ?? "앞으로 3일 동안 잡힌 회의가 없어 · 꾹 눌러서 추가")
                    .font(.app(size: 13))
                    .foregroundStyle(Palette.dim)
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
        .contentShape(Rectangle())
        .onTapGesture { showList = true }
        .onLongPressGesture(minimumDuration: 0.6) { showAdd = true }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("누르면 회의 목록, 길게 누르면 일정 추가")
        .accessibilityAction(named: "일정 추가") { showAdd = true }
        // 어두운 유리: 글씨만 회의 색으로.
        .glassCard(cornerRadius: 32, tint: Color.black.opacity(0.45), interactive: true)
        .sheet(isPresented: $showList) { MeetingListSheet(now: now) }
        .sheet(isPresented: $showAdd) { AddMeetingSheet() }
    }

    /// 회의 중: 남은 시간을 크게, 진행 막대, 그다음 회의는 작게.
    @ViewBuilder private func inProgress(_ c: Meeting, next: Meeting?) -> some View {
        let total = max(c.end.timeIntervalSince(c.start), 60)
        let done = min(max(now.timeIntervalSince(c.start) / total, 0), 1)
        let left = Int(ceil(c.end.timeIntervalSince(now) / 60))
        HStack(spacing: 6) {
            Circle().fill(Palette.meeting).frame(width: 8, height: 8)
            Text("회의 중")
                .font(.app(size: 13, weight: .bold))
                .foregroundStyle(Palette.meeting)
            Spacer(minLength: 4)
            actions(c)
        }
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(left >= 60 ? "\(left / 60):\(String(format: "%02d", left % 60))" : "\(left)")
                .font(.app(size: 42, weight: .heavy).monospacedDigit())
            Text(left >= 60 ? "남음" : "분 남음")
                .font(.app(size: 15, weight: .bold))
                .foregroundStyle(Palette.dim)
        }
        Text(c.title)
            .font(.app(size: 16, weight: .bold))
            .lineLimit(1)
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                Capsule().fill(Palette.meeting).frame(width: g.size.width * done)
            }
        }
        .frame(height: 5)
        .padding(.top, 2)
        if let warn = overlapLine(c) {
            warn
        } else if let n = next {
            Text("다음 \(WorkdayStore.hhmm(WorkdayStore.minutes(of: n.start))) · \(n.title)")
                .font(.app(size: 12))
                .foregroundStyle(Palette.dim)
                .lineLimit(1)
        }
    }

    /// 참여(온라인 회의 링크가 있을 때)·가기 버튼.
    @ViewBuilder private func actions(_ m: Meeting) -> some View {
        HStack(spacing: 6) {
            if let link = m.joinURL, let url = URL(string: link) {
                Button { openURL(url) } label: {
                    Label("참여", systemImage: "video.fill").font(.app(size: 13, weight: .bold))
                }
                .glassButton(prominent: true, tint: Color(red: 0.36, green: 0.42, blue: 0.95))
                .controlSize(.small)
                .accessibilityLabel("온라인 회의 참여")
            }
            Button { onGo(m) } label: {
                Label("가기", systemImage: "figure.walk").font(.app(size: 13, weight: .bold))
            }
            .glassButton(prominent: true, tint: Palette.meeting)
            .foregroundStyle(.black)
            .controlSize(.small)
            .accessibilityLabel("회의 갔습니다 화면 띄우기")
        }
        .labelStyle(.titleAndIcon)
    }

    /// 시간이 겹치는 회의가 있으면 그 회의도 같이 알려준다.
    private func overlapLine(_ m: Meeting) -> Text? {
        let others = calendar.overlaps(m)
        guard let o = others.first else { return nil }
        let more = others.count > 1 ? " 외 \(others.count - 1)개" : ""
        return Text("⚠️ 겹침 · \(WorkdayStore.hhmm(WorkdayStore.minutes(of: o.start))) \(o.title)\(more)")
            .font(.app(size: 13, weight: .bold))
            .foregroundStyle(Color.orange)
    }

    /// 오늘이면 0, 내일이면 1 … (날짜 기준)
    static func daysAhead(_ date: Date, from now: Date) -> Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 0
    }

    static func until(_ date: Date, from now: Date) -> String {
        let m = Int(ceil(date.timeIntervalSince(now) / 60))
        if m < 60 { return "\(m)분 뒤" }
        if m < 24 * 60 { return "\(m / 60)시간 \(m % 60)분 뒤" }
        return "\(m / (24 * 60))일 뒤"
    }
}

/// 이 기기에만 저장하는 일정 추가. 아웃룩에는 올라가지 않는다.
struct AddMeetingSheet: View {
    @Environment(CalendarService.self) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var location = ""
    @State private var start = AddMeetingSheet.nextSlot()
    @State private var end = AddMeetingSheet.nextSlot().addingTimeInterval(30 * 60)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("제목", text: $title)
                    TextField("장소 (없어도 돼)", text: $location)
                }
                Section {
                    DatePicker("시작", selection: $start)
                        .onChange(of: start) { old, new in end = end.addingTimeInterval(new.timeIntervalSince(old)) }
                    DatePicker("끝", selection: $end, in: start...)
                } footer: {
                    Text("이 아이패드에만 저장돼. 아웃룩에는 안 올라가. 회의 알림은 똑같이 울려.")
                }
            }
            .navigationTitle("일정 추가")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("추가") {
                        calendar.addLocal(title: title, start: start, end: end, location: location)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    /// 다음 30분 단위 시각.
    static func nextSlot() -> Date {
        let now = Date()
        let m = Calendar.current.component(.minute, from: now)
        let add = m < 30 ? 30 - m : 60 - m
        let d = now.addingTimeInterval(Double(add) * 60)
        return Calendar.current.date(bySetting: .second, value: 0, of: d) ?? d
    }
}

struct MeetingListSheet: View {
    let now: Date
    @Environment(CalendarService.self) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(calendar.upcoming) { m in
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading) {
                            Text(m.start, format: .dateTime.month().day().weekday())
                                .font(.caption).foregroundStyle(.secondary)
                            Text("\(WorkdayStore.hhmm(WorkdayStore.minutes(of: m.start)))–\(WorkdayStore.hhmm(WorkdayStore.minutes(of: m.end)))")
                                .font(.body.monospacedDigit().weight(.semibold))
                        }
                        .frame(width: 120, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).font(.headline)
                            let sub = [m.calendar, m.location].filter { !$0.isEmpty }.joined(separator: " · ")
                            if !sub.isEmpty { Text(sub).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                        if !calendar.overlaps(m).isEmpty {
                            Text("겹침")
                                .font(.caption.weight(.heavy))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Color.orange, in: Capsule())
                        }
                        let days = MeetingCard.daysAhead(m.start, from: now)
                        if days > 0 {
                            Text("\(days)일 뒤")
                                .font(.caption.weight(.heavy))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Palette.meeting, in: Capsule())
                        }
                    }
                    .opacity(m.start < now ? 0.5 : 1)
                    .swipeActions {
                        if m.local {
                            Button("지우기", role: .destructive) { calendar.removeLocal(m.id) }
                        }
                    }
                }
            }
            .overlay { if calendar.upcoming.isEmpty { ContentUnavailableView("회의가 없어", systemImage: "calendar") } }
            .navigationTitle("다가오는 회의")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } }
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button { Task { await calendar.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("새로 고침")
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("일정 추가")
                }
            }
            .sheet(isPresented: $showAdd) { AddMeetingSheet() }
        }
    }
}

/// 퇴근까지 남은 시간. 누르면 오늘 퇴근 시간을 바꾼다(야근).
struct WorkdayCard: View {
    let now: Date
    @Environment(WorkdayStore.self) private var workday
    @State private var showSheet = false

    var body: some View {
        let nowM = WorkdayStore.minutes(of: now)
        let left = max(0, workday.end - nowM)
        let total = max(workday.end - workday.start, 1)
        let fraction = min(max(Double(nowM - workday.start) / Double(total), 0), 1)
        let color = workday.isOvertime ? Palette.overtime : Palette.workday

        Button { showSheet = true } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(workday.isOvertime ? "야근 모드 · 퇴근까지" : "퇴근까지")
                    Spacer()
                    Image(systemName: "pencil")
                }
                .font(.app(size: 13, weight: .bold))
                .foregroundStyle(Palette.dim)
                if left == 0 {
                    Text("퇴근!").font(.app(size: 42, weight: .heavy))
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(left / 60):\(String(format: "%02d", left % 60))")
                            .font(.app(size: 42, weight: .heavy).monospacedDigit())
                        Text("남음").font(.app(size: 17, weight: .semibold)).foregroundStyle(Palette.dim)
                    }
                }
                Spacer(minLength: 4)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.15))
                        Capsule().fill(color).frame(width: g.size.width * fraction)
                    }
                }
                .frame(height: 8)
                HStack {
                    Text("\(WorkdayStore.hhmm(workday.start)) 출근")
                    Spacer()
                    Text("\(WorkdayStore.hhmm(workday.end)) 퇴근")
                }
                .font(.app(size: 12))
                .foregroundStyle(Palette.dim)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassCard(cornerRadius: 32, tint: workday.isOvertime ? Palette.overtime.opacity(0.25) : nil, interactive: true)
        .sheet(isPresented: $showSheet) { WorkdaySheet(now: now) }
    }
}

struct WorkdaySheet: View {
    let now: Date
    @Environment(WorkdayStore.self) private var workday
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var custom = Date()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    option("정시 퇴근", end: nil, shown: settings.workEnd)
                    option("야근 · 오후 10시", end: 22 * 60, shown: 22 * 60)
                    option("야근 · 오후 11시", end: 23 * 60, shown: 23 * 60)
                } footer: {
                    Text("오늘만 적용돼. 내일은 다시 정시로 돌아가!")
                }
                Section("기타") {
                    DatePicker("퇴근 시각 직접 고르기", selection: $custom, displayedComponents: .hourAndMinute)
                    Button("이 시각으로 정하기") {
                        let m = WorkdayStore.minutes(of: custom)
                        workday.setToday(end: m == settings.workEnd ? nil : m)
                        dismiss()
                    }
                }
            }
            .navigationTitle("오늘 퇴근 시간")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
            .onAppear {
                custom = Calendar.current.date(bySettingHour: workday.end / 60 % 24, minute: workday.end % 60,
                                               second: 0, of: now) ?? now
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func option(_ title: String, end: Int?, shown: Int) -> some View {
        let selected = (end == nil && workday.overrideEnd == nil) || (end != nil && workday.overrideEnd == end)
        return Button {
            workday.setToday(end: end)
            dismiss()
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(WorkdayStore.hhmm(shown)).foregroundStyle(.secondary).monospacedDigit()
                if selected { Image(systemName: "checkmark").foregroundStyle(Palette.workday) }
            }
        }
    }
}

/// 회의 직전 알림창. 화면 위쪽에 유리로 뜬다.
struct MeetingBanner: View {
    let meeting: Meeting
    let now: Date
    /// 같은 시간에 겹치는 다른 회의들(둘 다 안내).
    var overlaps: [Meeting] = []
    var onGo: () -> Void
    var onDismiss: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "calendar")
                .font(.app(size: 22, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: 48, height: 48)
                .background(Palette.meeting, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(MeetingCard.until(meeting.start, from: now)) 회의 시작 · \(WorkdayStore.hhmm(WorkdayStore.minutes(of: meeting.start)))")
                    .font(.app(size: 13, weight: .bold))
                    .foregroundStyle(Palette.meeting)
                Text(meeting.title).font(.app(size: 17, weight: .bold)).lineLimit(1)
                if !meeting.location.isEmpty {
                    Text(meeting.location).font(.app(size: 13)).foregroundStyle(Palette.dim).lineLimit(1)
                }
                ForEach(overlaps) { o in
                    Text("⚠️ 겹침: \(WorkdayStore.hhmm(WorkdayStore.minutes(of: o.start)))–\(WorkdayStore.hhmm(WorkdayStore.minutes(of: o.end))) \(o.title)\(o.location.isEmpty ? "" : " · " + o.location)")
                        .font(.app(size: 13, weight: .bold))
                        .foregroundStyle(Color.orange)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let link = meeting.joinURL, let url = URL(string: link) {
                Button { openURL(url) } label: {
                    Label("참여", systemImage: "video.fill").font(.app(size: 16, weight: .bold))
                }
                .glassButton(prominent: true, tint: Color(red: 0.36, green: 0.42, blue: 0.95))
            }
            Button("닫기", action: onDismiss)
                .font(.app(size: 16, weight: .bold))
                .glassButton()
            Button(action: onGo) {
                Label("가기", systemImage: "figure.walk")
                    .font(.app(size: 16, weight: .bold))
            }
            .glassButton(prominent: true, tint: Palette.meeting)
            .foregroundStyle(.black)
        }
        .padding(.vertical, 14)
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(width: 720)
        .glassCard(cornerRadius: 28)
    }
}

/// 회의 가는 동안 화면 전체를 반투명 검정으로 덮고 가운데에 어디 갔는지 띄운다.
/// 아무 데나 누르거나 회의가 끝나면 걷힌다.
struct AwayOverlay: View {
    /// 회의 가는 거면 그 회의, 그냥 자리 비움이면 nil.
    let meeting: Meeting?
    let now: Date
    var onBack: () -> Void

    var body: some View {
        ZStack {
            // 뒤 화면을 살짝 흐리게 하고 그 위에 반투명 검정.
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(0.55)
            if let meeting {
                meetingInfo(meeting)
            } else {
                Text("자리 비움")
                    .font(.app(size: 72, weight: .heavy))
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture(perform: onBack)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("누르면 돌아온 걸로 하고 화면을 다시 밝힌다")
    }

    private func meetingInfo(_ meeting: Meeting) -> some View {
            VStack(spacing: 18) {
                Image(systemName: "figure.walk.departure")
                    .font(.app(size: 44, weight: .semibold))
                    .foregroundStyle(Palette.meeting)
                Text("회의 갔습니다~")
                    .font(.app(size: 60, weight: .heavy))
                VStack(spacing: 8) {
                    Text(meeting.title)
                        .font(.app(size: 28, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text("\(WorkdayStore.hhmm(WorkdayStore.minutes(of: meeting.start))) – \(WorkdayStore.hhmm(WorkdayStore.minutes(of: meeting.end)))")
                        .font(.app(size: 24, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                    if !meeting.location.isEmpty {
                        Label(meeting.location, systemImage: "mappin.and.ellipse")
                            .font(.app(size: 20, weight: .semibold))
                            .foregroundStyle(Palette.meeting)
                    }
                }
                Text(status(meeting))
                    .font(.app(size: 15))
                    .foregroundStyle(Palette.dim)
                    .padding(.top, 6)
            }
            .padding(48)
            .frame(maxWidth: 700)
    }

    private func status(_ meeting: Meeting) -> String {
        if now < meeting.start {
            return "\(MeetingCard.until(meeting.start, from: now)) 시작 · 누르면 돌아온 걸로 할게"
        }
        let left = Int(ceil(meeting.end.timeIntervalSince(now) / 60))
        return "끝나기까지 \(left)분 · 누르면 돌아온 걸로 할게"
    }
}

/// 퇴근길 비·눈 알림 띠.
struct RainBanner: View {
    let text: String
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "umbrella.fill")
                .font(.app(size: 22, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: 48, height: 48)
                .background(Color(red: 0.45, green: 0.72, blue: 1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(text)
                .font(.app(size: 17, weight: .bold))
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("알겠어", action: onDismiss)
                .font(.app(size: 16, weight: .bold))
                .glassButton()
        }
        .padding(.vertical, 14)
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(width: 640)
        .glassCard(cornerRadius: 28)
    }
}
