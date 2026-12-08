import SwiftUI

/// 한 화면 전체. 왼쪽 절반은 음악, 오른쪽 절반은 시계·회의·퇴근·사진과 클리커.
struct DashboardView: View {
    @Environment(SpotifyService.self) private var spotify
    @Environment(CalendarService.self) private var calendar
    @Environment(WorkdayStore.self) private var workday
    @Environment(AppSettings.self) private var settings
    @Environment(ClickerModel.self) private var clicker

    @State private var now = Date()
    @State private var showSettings = false
    @State private var bannerMeeting: Meeting?
    @State private var alertedIDs: Set<String> = []
    @State private var awayMeeting: Meeting?
    /// 회의 말고 그냥 자리 비움.
    @State private var awayPlain = false
    @State private var askAway = false
    @State private var rainCheckedDay = ""
    @State private var rainNotice: String?
    @Environment(WeatherService.self) private var weather

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 16) {
                NowPlayingPanel(now: now, showSettings: $showSettings)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 16) {
                    ClockWeatherCard(now: now)
                        .contentShape(Rectangle())
                        .onTapGesture { askAway = true }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("누르면 자리 비움으로 바꿀 수 있어")
                    HStack(spacing: 16) {
                        MeetingCard(now: now) { m in
                            withAnimation(.easeInOut(duration: 0.4)) { bannerMeeting = nil; awayMeeting = m }
                        }
                        WorkdayCard(now: now)
                    }
                    .frame(height: 190)
                    MediaPanel()
                }
                .frame(maxWidth: .infinity)
            }
            .padding(24)

            if let r = rainNotice, bannerMeeting == nil {
                RainBanner(text: r) { withAnimation(.spring) { rainNotice = nil } }
                    .padding(.top, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(2)
            }
            if let m = bannerMeeting {
                MeetingBanner(meeting: m, now: now, overlaps: calendar.overlaps(m), onGo: {
                    withAnimation(.easeInOut(duration: 0.4)) { bannerMeeting = nil; awayMeeting = m }
                }, onDismiss: {
                    withAnimation(.spring) { bannerMeeting = nil }
                })
                .padding(.top, 18)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .font(.app(size: 17))
        .background { background }
        .overlay(alignment: .bottomLeading) { settingsButton }
        .overlay {
            // 클리커는 화면 어디에나 둘 수 있다(꾹 눌러서 자리 옮기기).
            GeometryReader { geo in
                ClickerView(panel: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .overlay {
            // 회의 가는 동안은 클리커까지 전부 덮는다.
            if awayMeeting != nil || awayPlain {
                AwayOverlay(meeting: awayMeeting, now: now) {
                    withAnimation(.easeInOut(duration: 0.4)) { awayMeeting = nil; awayPlain = false }
                }
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .alert("자리 비움 처리할까요?", isPresented: $askAway) {
            Button("자리 비움") { withAnimation(.easeInOut(duration: 0.4)) { awayPlain = true } }
            Button("취소", role: .cancel) {}
        } message: {
            Text("화면을 어둡게 덮어 둘게. 아무 데나 누르면 돌아와.")
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .onReceive(timer) { t in tick(t) }
    }

    /// 유리 뒤로 비치는 배경: 지금 앨범아트를 크게 번지게 깐다.
    private var background: some View {
        // 배경은 화면 크기를 절대 넘기지 않게 한다(넘기면 화면 전체가 위아래로 늘어난다).
        Color(red: 0.04, green: 0.04, blue: 0.055).overlay {
            ZStack {
            if let url = spotify.track?.artURL {
                RemoteImage(url: url)
                    .scaleEffect(1.4)
                    .blur(radius: 90)
                    .opacity(0.85)
                    .transition(.opacity)
            } else {
                Circle().fill(Color(red: 0.36, green: 0.23, blue: 0.55)).frame(width: 700)
                    .blur(radius: 120).offset(x: -320, y: -200)
                Circle().fill(Color(red: 0.12, green: 0.44, blue: 0.39)).frame(width: 560)
                    .blur(radius: 130).offset(x: 380, y: 260)
            }
            Color.black.opacity(0.25)
            }
        }
        .clipped()
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: spotify.track?.artURL)
    }

    /// 화면을 가리지 않게 왼쪽 아래 구석에 작게.
    private var settingsButton: some View {
        Button { showSettings = true } label: {
            Image(systemName: "gearshape.fill")
                .font(.app(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassCapsule(interactive: true)
        .padding(.leading, 6)
        .padding(.bottom, 6)
        .accessibilityLabel("설정")
    }

    /// 정해 둔 시각(기본 18:58)에 하루 한 번, 퇴근길(그 뒤 4시간)에 비나 눈이 오면 알려준다.
    private func checkRain(_ t: Date) {
        guard settings.rainAlert else { return }
        let day = WorkdayStore.dayKey(t)
        guard rainCheckedDay != day, WorkdayStore.minutes(of: t) >= settings.rainAlertTime else { return }
        // 앱을 늦게 켰으면(알림 시각에서 30분 넘게 지남) 오늘은 건너뛴다.
        guard WorkdayStore.minutes(of: t) < settings.rainAlertTime + 30 else { rainCheckedDay = day; return }
        rainCheckedDay = day
        guard let w = weather.wetOutlook(from: t, to: t.addingTimeInterval(4 * 3600)) else { return }
        let what = w.snow ? "눈" : "비"
        let line = w.chance > 0
            ? "퇴근길에 \(what) 올 수도 있어(\(w.chance)%)! \(w.snow ? "따뜻하게 입고" : "우산") 챙겨~"
            : "퇴근길에 \(what) 소식 있어! \(w.snow ? "따뜻하게 입고" : "우산") 챙겨~"
        clicker.remind(line)
        withAnimation(.spring) { rainNotice = line }
    }

    private func tick(_ t: Date) {
        now = t
        workday.rollOverIfNeeded(now: t)
        // 회의 가 있는 동안은 물·스트레칭 알림을 쉰다(돌아오면 그때부터 다시 센다).
        if awayMeeting == nil && !awayPlain {
            clicker.tick(now: t, workStart: workday.start, workEnd: workday.end)
        }
        if let a = awayMeeting, a.end <= t {
            withAnimation(.easeInOut(duration: 0.4)) { awayMeeting = nil }
        }
        checkRain(t)

        // 회의 N분 전 알림창 + 클리커 말풍선
        let lead = TimeInterval(settings.meetingAlertMinutes * 60)
        if let m = calendar.nextMeeting(after: t) {
            let left = m.start.timeIntervalSince(t)
            if left <= lead, left > 0, !alertedIDs.contains(m.id) {
                alertedIDs.insert(m.id)
                withAnimation(.spring) { bannerMeeting = m }
                clicker.remind("회의 \(Int(ceil(left / 60)))분 전이야!")
            }
        }
        if let b = bannerMeeting, b.start <= t {
            withAnimation(.spring) { bannerMeeting = nil }
        }
    }
}
