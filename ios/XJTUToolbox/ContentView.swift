import SwiftUI

struct RootTabView: View {
    @EnvironmentObject private var store: CampusStore
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var activeLogin: LoginTarget?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.campusCanvas.ignoresSafeArea()
            TabView {
                NavigationStack { HomeView() }
                    .tabItem { Label("首页", systemImage: "square.grid.2x2.fill") }
                NavigationStack { ScheduleView() }
                    .tabItem { Label("课表", systemImage: "calendar") }
                NavigationStack { ToolsView() }
                    .tabItem { Label("工具", systemImage: "square.grid.3x3.fill") }
                NavigationStack { ProfileView() }
                    .tabItem { Label("我的", systemImage: "person.crop.circle") }
            }
            CampusAPIWebViewHost(webView: store.api.webView)
                .frame(width: 1, height: 1)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            CampusAPIWebViewHost(webView: store.library.api.webView)
                .frame(width: 1, height: 1)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            CampusAPIWebViewHost(webView: store.lms.api.webView)
                .frame(width: 1, height: 1)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .sheet(
            item: $activeLogin,
            onDismiss: {
                Task { await store.syncAfterLoginSheetDismissed() }
            }
        ) { target in
            Group {
                if target == .campusCard {
                    CampusCardPortalSheet { cookies in
                        Task { await store.completeCardPortal(cookies: cookies) }
                    }
                } else {
                    CampusLoginSheet(target: target) { cookies in
                        activeLogin = nil
                        switch target {
                        case .jwxt:
                            Task { await store.completeLogin(cookies: cookies) }
                        case .library:
                            Task { await store.completeLibraryLogin(cookies: cookies) }
                        case .lms:
                            Task { await store.completeLmsLogin(cookies: cookies) }
                        case .campusCard:
                            break
                        }
                    }
                }
            }
            .environmentObject(store)
            .environmentObject(theme)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: store.loginRequest) { _, target in
            guard let target else { return }
            activeLogin = target
            store.loginRequest = nil
        }
        .onChange(of: scenePhase) { _, newPhase in
            store.handleScenePhaseChange(newPhase)
            theme.refresh()
        }
        .onAppear { theme.apply() }
        .onChange(of: theme.phase) { _, _ in theme.apply() }
        .preferredColorScheme(theme.preferredColorScheme)
        .tint(CampusTheme.accentColor(for: theme.phase))
    }
}

struct HomeView: View {
    @EnvironmentObject private var store: CampusStore
    @EnvironmentObject private var theme: ThemeStore
    @State private var showCreateEventSheet = false
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]
    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                headerBar

                if store.isSyncingAfterLogin {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("登录成功，正在自动刷新课表、成绩与待办数据…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                        Spacer(minLength: 0)
                    }
                    .padding(13)
                    .background(Color.campusBlue.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                }

                if store.isAuthenticated || !store.customEvents.isEmpty || store.isSyncingAfterLogin {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        nextAgendaHeroCard(now: context.date)
                    }
                }

                if !store.isAuthenticated && !store.isSyncingAfterLogin {
                    LoginPrompt(title: "登录校园账号", detail: "同步课表、成绩、考试与思源学堂。", target: .jwxt)
                }

                if let message = store.statusMessage {
                    InlineMessage(text: message, icon: "exclamationmark.triangle.fill")
                }

                if let upcoming = store.upcomingExam {
                    HomeUpcomingExamCard(upcoming: upcoming)
                }

                HomeUrgentLmsCard(lms: store.lms)

                HomeLibraryActiveCard(library: store.library)

                HomeCampusInboxCard(inbox: store.inbox)

                SectionTitle(title: "心栖一隅 · 情绪舒缓", subtitle: "忙着赶路时，也记得抱抱当下的自己")

                HomeHumanCareCard()

                LazyVGrid(columns: columns, spacing: 12) {
                    HomeServiceLink(title: "慢呼吸减压", subtitle: "跟随光圈调节心率", icon: "wind", color: Color.campusSage, destination: BreathingSpaceView())
                    HomeServiceLink(title: "情绪树洞", subtitle: "放飞烦恼 · 本机微记", icon: "paperplane.fill", color: Color.campusWarm, destination: MoodJournalView())
                    HomeServiceLink(title: "白噪音与小憩", subtitle: "雨声海浪与远眺计时", icon: "headphones", color: Color.campusTeal, destination: MindfulFocusView())
                    HomeServiceLink(title: "交大解忧签", subtitle: "校园暖心寄语收藏", icon: "sparkles", color: Color.campusPink, destination: CampusComfortNoteView())
                }

                HStack {
                    SectionTitle(title: "校园服务", subtitle: "常用学习与生活")
                    Spacer()
                    if store.isLoading { ProgressView().controlSize(.small) }
                }

                LazyVGrid(columns: columns, spacing: 12) {
                    HomeServiceLink(title: "我的日程", subtitle: "课程·考试·自建日程", icon: "calendar.badge.plus", color: Color.campusBlue, destination: AgendaView())
                    HomeServiceLink(title: "图书馆选座", subtitle: "平面图选座与签到", icon: "chair.lounge.fill", color: Color.campusGreen, destination: LibraryView(library: store.library))
                    HomeServiceLink(title: "思源学堂", subtitle: "作业截止与课程公告", icon: "book.pages.fill", color: Color.campusTeal, destination: LmsView(lms: store.lms))
                    HomeServiceLink(title: "空闲教室", subtitle: "教学楼空闲时段", icon: "building.2.fill", color: Color.campusCourseBlue, destination: EmptyClassroomView(roomStore: store.emptyRoom))
                    HomeServiceLink(title: "考试安排", subtitle: "考场座位与倒计时", icon: "pencil.and.list.clipboard", color: Color.campusPink, destination: ExamScheduleView())
                    HomeServiceLink(title: "成绩与 GPA", subtitle: "成绩单与绩点均分", icon: "graduationcap.fill", color: Color.campusPurple, destination: GradeView())
                    HomeServiceLink(title: "校历与作息", subtitle: "学期进度与节假日", icon: "calendar.badge.clock", color: Color.campusGreen, destination: SchoolCalendarView(calendarStore: store.calendar))
                    HomeServiceLink(title: "校园卡", subtitle: "余额与近期流水", icon: "creditcard.fill", color: Color.campusOrange, destination: CampusCardView())
                }

                SectionTitle(title: "学业速览", subtitle: "绩点与自习教室")

                LazyVGrid(columns: columns, spacing: 12) {
                    NavigationLink(destination: GradeView()) {
                        let scoreCap = store.weightedAverageScore.map { String(format: "均分 %.1f · \(store.grades.count) 门", $0) }
                            ?? (store.grades.isEmpty ? "登录后查看" : "\(store.grades.count) 条成绩记录")
                        SummaryTile(
                            title: "加权平均绩点",
                            value: store.grades.isEmpty ? "—" : String(format: "%.2f", store.gpa),
                            caption: scoreCap,
                            icon: "chart.bar.fill",
                            color: Color.campusPurple
                        )
                    }
                    NavigationLink(destination: EmptyClassroomView(roomStore: store.emptyRoom)) {
                        SummaryTile(
                            title: "空闲教室",
                            value: "立即查询",
                            caption: "四校区教学楼",
                            icon: "building.2.fill",
                            color: Color.campusTeal
                        )
                    }
                }
                .buttonStyle(.plain)

                if let updated = store.lastUpdated {
                    Text("更新于 \(updated.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 30)
        }
        .sheet(isPresented: $showCreateEventSheet) {
            CustomEventEditorSheet(
                initialDate: .now,
                existingEvent: nil,
                onSave: { event in store.addCustomEvent(event) },
                onDelete: nil
            )
        }
        .refreshable { await store.refreshFromUserAction() }
        .background(Color.campusCanvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Date.now.formatted(.dateTime.month(.wide).day().weekday(.wide)))
                    .font(.subheadline)
                    .foregroundStyle(Color.campusMuted)
                Text("岱宗盒子")
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.campusInk)
                HStack(spacing: 6) {
                    Image(systemName: theme.phase.symbol)
                        .font(.caption.weight(.semibold))
                    Text("\(theme.phase.title) · \(theme.phase.moodLine)")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(CampusTheme.accentColor(for: theme.phase))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(CampusTheme.glowColor(for: theme.phase).opacity(0.16), in: Capsule())
            }
            Spacer()
            Button {
                Task { await store.refreshFromUserAction() }
            } label: {
                Image(systemName: store.isLoading ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.campusInk)
                    .padding(12)
                    .background(Color.campusSurface, in: Circle())
            }
            .disabled(store.isLoading)
            .accessibilityLabel("刷新校园数据")
        }
    }

    private func nextAgendaHeroCard(now: Date) -> some View {
        let cal = ExamCountdown.campusCalendar
        let phase = DayPhase.current(at: now)
        let nowMinute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let remaining = store.remainingAgendaItemsToday(now: now)
        let totalToday = store.agendaItems(on: now)
        let tomorrowFirst = store.firstAgendaItemTomorrow(now: now)
        let nextItem = remaining.first

        let headerTitle: String = {
            if let nextItem {
                return nextItem.isOngoing(at: nowMinute) ? "正在进行" : "今日下一个日程"
            }
            return totalToday.isEmpty ? "今日日程" : "今日日程已全部完成"
        }()

        return ZStack(alignment: .topTrailing) {
            NavigationLink(destination: AgendaView()) {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 8) {
                        Label(headerTitle, systemImage: "calendar.badge.clock")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.92))
                        Spacer()
                        Text("星期\(weekdayNames[store.todayWeekday - 1])")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.17), in: Capsule())
                        Text(store.currentWeekLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.17), in: Capsule())
                        Spacer().frame(width: 32)
                    }

                    if store.isLoading && store.courses.isEmpty && remaining.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().tint(Color.white)
                            Text("正在同步今日日程…")
                                .font(.headline)
                                .foregroundStyle(Color.white)
                        }
                        .padding(.vertical, 6)
                    } else if let next = nextItem {
                        HStack(spacing: 8) {
                            Text(next.badgeLabel)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(CampusTheme.accentColor(for: phase))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white, in: Capsule())
                            Text(next.statusText(at: nowMinute))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                        }

                        Text(next.title)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(Color.white)
                            .lineLimit(2)

                        HStack(spacing: 12) {
                            Label(next.timeRangeText, systemImage: "clock.fill")
                            if !next.location.isEmpty {
                                Label(next.location, systemImage: "mappin.and.ellipse")
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .padding(12)
                        .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))

                        if remaining.count > 1 {
                            let after = remaining[1]
                            Text("今日余下 \(remaining.count) 项 · 之后：\(after.timeRangeText) \(after.title)")
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.84))
                                .lineLimit(1)
                        } else {
                            Text("这是今日最后一项安排 · 点击查看全部日程")
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.82))
                        }
                    } else {
                        Text(totalToday.isEmpty ? "今天没有待办日程" : "今天的安排已悉数完成")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(Color.white)
                        Text(totalToday.isEmpty ? "享受这段属于自己的慢时光吧。" : "辛苦啦，留点时间好好休息吧。")
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.86))
                        if let tmr = tomorrowFirst {
                            HStack(spacing: 8) {
                                Image(systemName: "sunrise.fill")
                                Text("明日预告：\(tmr.timeRangeText) · \(tmr.title)")
                                    .lineLimit(1)
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.white.opacity(0.94))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
                .padding(20)
                .background(
                    ZStack(alignment: .bottomTrailing) {
                        LinearGradient(
                            colors: CampusTheme.heroColors(for: phase),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: store.liveWeatherSymbol ?? phase.symbol)
                            .font(.system(size: 92, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.15))
                            .offset(x: 12, y: 16)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 26))
                )
            }
            .buttonStyle(.plain)

            Button {
                showCreateEventSheet = true
            } label: {
                Image(systemName: "plus")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.22), in: Circle())
            }
            .padding(.top, 18)
            .padding(.trailing, 18)
            .accessibilityLabel("新建日程")
        }
    }
}

private struct HomeUpcomingExamCard: View {
    let upcoming: ExamCountdown.Upcoming

    var body: some View {
        let urgent = upcoming.daysLeft <= ExamCountdown.soonDays
        let tint = urgent ? Color.campusPink : Color.campusPurple
        NavigationLink(destination: ExamScheduleView()) {
            HStack(spacing: 12) {
                Image(systemName: "pencil.and.list.clipboard")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 40)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text("最近考试：\(upcoming.exam.courseName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                        .lineLimit(1)
                    Text([upcoming.exam.examDate, upcoming.exam.examTime, upcoming.exam.location].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)
                }
                Spacer()
                Text(upcoming.label)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(tint.opacity(0.11), in: Capsule())
            }
            .padding(15)
            .campusCard()
        }
        .buttonStyle(.plain)
    }
}

private struct HomeUrgentLmsCard: View {
    @ObservedObject var lms: LmsStore

    var body: some View {
        if let first = lms.todos.first {
            NavigationLink(destination: LmsView(lms: lms)) {
                HStack(spacing: 12) {
                    Image(systemName: "book.pages.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.campusTeal)
                        .frame(width: 40, height: 40)
                        .background(Color.campusTeal.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("思源学堂待办（\(lms.todos.count) 项）：\(first.title)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                            .lineLimit(1)
                        Text("\(first.courseName) · \(first.remainingText)")
                            .font(.caption)
                            .foregroundStyle(first.isUrgent ? Color.campusOrange : Color.campusMuted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusMuted)
                }
                .padding(15)
                .campusCard()
            }
            .buttonStyle(.plain)
        }
    }
}

private struct HomeCampusInboxCard: View {
    @ObservedObject var inbox: YwtbInboxStore

    var body: some View {
        if let first = inbox.todos.first {
            let subtitleText = [
                first.source,
                first.nodeName,
                first.isOverdue ? "已超期" : first.timeText
            ]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: " · ")

            NavigationLink(destination: CampusInboxView(inboxStore: inbox)) {
                HStack(spacing: 12) {
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.campusPurple)
                        .frame(width: 40, height: 40)
                        .background(Color.campusPurple.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("一网通办待办（\(inbox.todos.count) 项）：\(first.title)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                            .lineLimit(1)
                        if !subtitleText.isEmpty {
                            Text(subtitleText)
                                .font(.caption)
                                .foregroundStyle(first.isOverdue ? Color.campusOrange : Color.campusMuted)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusMuted)
                }
                .padding(15)
                .campusCard()
            }
            .buttonStyle(.plain)
        }
    }
}

struct ScheduleView: View {
    @EnvironmentObject private var store: CampusStore
    @AppStorage("campus.scheduleViewMode.v1") private var viewMode: Int = 0
    @State private var weekday = ExamCountdown.campusCalendar.component(.weekday, from: .now).mapToMondayFirst
    @State private var selectedWeek: Int?
    @State private var showCreateEventSheet = false
    @State private var showExtrasSheet = false
    @State private var selectedCourse: Course?
    @State private var exportedIcsFile: ExportedIcsFile?
    @State private var exportError: String?
    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

    private var effectiveWeek: Int {
        if let selectedWeek, selectedWeek > 0 { return selectedWeek }
        if let cw = store.currentWeek, cw > 0 { return cw }
        return 1
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        let seasonNote = XjtuBellTime.isSummerTime() ? "夏季作息" : "冬季作息"
                        Text("\(store.displayTermName) · \(seasonNote)")
                            .font(.subheadline)
                            .foregroundStyle(Color.campusMuted)
                        Text("我的课表")
                            .font(.largeTitle.bold())
                            .foregroundStyle(Color.campusInk)
                    }
                    Spacer()
                    if let cw = store.currentWeek, cw > 0, effectiveWeek != cw {
                        Button("回到本周(第\(cw)周)") {
                            selectedWeek = cw
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.campusBlue.opacity(0.10), in: Capsule())
                    }
                }

                if store.isAuthenticated && store.totalWeeks > 0 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(1...max(1, store.totalWeeks), id: \.self) { wk in
                                let isSelected = effectiveWeek == wk
                                let isCurrent = store.currentWeek == wk
                                Button {
                                    selectedWeek = wk
                                } label: {
                                    Text(isCurrent ? "第\(wk)周·本" : "第\(wk)周")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isSelected ? Color.white : (isCurrent ? Color.campusBlue : Color.campusInk))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(isSelected ? Color.campusBlue : Color.campusSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Picker("课表视图", selection: $viewMode) {
                    Text("周课表").tag(0)
                    Text("按日列表").tag(1)
                }
                .pickerStyle(.segmented)

                if viewMode == 1 {
                    HStack(spacing: 0) {
                        ForEach(1...7, id: \.self) { day in
                            Button { weekday = day } label: {
                                VStack(spacing: 8) {
                                    Text(weekdays[day - 1]).font(.subheadline.weight(.semibold))
                                    Circle().fill(weekday == day ? Color.campusBlue : Color.clear).frame(width: 5, height: 5)
                                }
                                .foregroundStyle(weekday == day ? Color.campusBlue : Color.campusMuted)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(weekday == day ? Color.campusBlue.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !store.scheduleChanges.isEmpty || !store.unscheduledCourses.isEmpty {
                    Button {
                        showExtrasSheet = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.triangle.swap")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.campusBlue)
                            Text([
                                store.scheduleChanges.isEmpty ? nil : "已合并 \(store.scheduleChanges.count) 条调停补课",
                                store.unscheduledCourses.isEmpty ? nil : "未排固定时间课程 \(store.unscheduledCourses.count) 门"
                            ].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                        .padding(12)
                        .background(Color.campusBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }

                if let exportError {
                    InlineMessage(text: exportError, icon: "exclamationmark.triangle.fill")
                }

                HStack {
                    Text(viewMode == 0 ? "第 \(effectiveWeek) 周 · 周课表" : "第 \(effectiveWeek) 周 · 星期\(weekdays[weekday - 1])")
                        .font(.title3.bold())
                        .foregroundStyle(Color.campusInk)
                    Spacer()
                    Button {
                        Task { await store.refreshFromUserAction() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isLoading)
                    .accessibilityLabel("刷新校园数据")
                }

                let weekCourses = store.courses.filter { $0.isActive(in: effectiveWeek) }
                let dayCourses = store.courses(on: weekday, week: effectiveWeek)

                if !store.isAuthenticated {
                    LoginPrompt(title: "先连接教务账号", detail: "课表将从西安交通大学教务系统实时读取。", target: .jwxt)
                } else if store.isLoading && store.courses.isEmpty {
                    ProgressView("正在读取教务课表…").frame(maxWidth: .infinity).padding(24)
                } else if store.currentWeek == nil && selectedWeek == nil {
                    EmptyState(icon: "calendar.badge.exclamationmark", title: "无法确定当前教学周", detail: "请下拉刷新，或点击上方周次条手动浏览对应周课表。")
                } else if store.currentWeek == 0 && selectedWeek == nil {
                    EmptyState(icon: "calendar", title: "当前不在授课周", detail: "学期尚未开始或已放假，可点击上方周次条预览任意教学周课表。")
                } else if viewMode == 0 {
                    if weekCourses.isEmpty {
                        EmptyState(icon: "calendar", title: "第 \(effectiveWeek) 周暂无排课", detail: "可点击上方周次条切换其他教学周，或查看右上角「未排课」记录。")
                    } else {
                        WeeklyScheduleGridView(
                            courses: weekCourses,
                            week: effectiveWeek,
                            termMonday: store.termMondayDate(),
                            onSelectCourse: { selectedCourse = $0 }
                        )
                    }
                } else if dayCourses.isEmpty {
                    EmptyState(icon: "calendar", title: "第 \(effectiveWeek) 周星期\(weekdays[weekday - 1])没有排课", detail: "可切换其他星期或周次查看。")
                } else {
                    ForEach(dayCourses) { course in
                        Button {
                            selectedCourse = course
                        } label: {
                            CourseRow(course: course)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let message = store.statusMessage {
                    InlineMessage(text: message, icon: "exclamationmark.triangle.fill")
                }
            }
            .padding(20)
        }
        .onAppear {
            if selectedWeek == nil, let cw = store.currentWeek, cw > 0 {
                selectedWeek = cw
            }
        }
        .onChange(of: store.currentWeek) { _, newWeek in
            if selectedWeek == nil, let nw = newWeek, nw > 0 {
                selectedWeek = nw
            }
        }
        .refreshable { await store.refreshFromUserAction() }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("课表")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    Button {
                        exportError = nil
                        do {
                            let url = try ScheduleICSExporter.exportURL(
                                courses: store.courses,
                                exams: store.exams,
                                termMonday: store.termMondayDate(),
                                termCode: store.termCode,
                                totalWeeks: store.totalWeeks
                            )
                            exportedIcsFile = ExportedIcsFile(url: url)
                        } catch {
                            exportError = error.localizedDescription
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(store.courses.isEmpty && store.exams.isEmpty)
                    .accessibilityLabel("导出 ICS 日历")

                    NavigationLink(destination: AgendaView()) {
                        Label("日程", systemImage: "list.bullet.rectangle.portrait")
                    }
                    Button {
                        showCreateEventSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .accessibilityLabel("新建日程")
                }
            }
        }
        .sheet(isPresented: $showCreateEventSheet) {
            CustomEventEditorSheet(
                initialDate: .now,
                existingEvent: nil,
                onSave: { event in store.addCustomEvent(event) },
                onDelete: nil
            )
        }
        .sheet(isPresented: $showExtrasSheet) {
            ScheduleExtrasSheet(changes: store.scheduleChanges, unscheduled: store.unscheduledCourses)
        }
        .sheet(item: $selectedCourse) { course in
            CourseDetailSheet(course: course, scheduleChanges: store.scheduleChanges, lms: store.lms)
        }
        .sheet(item: $exportedIcsFile) { file in
            ActivityShareSheet(activityItems: [file.url])
        }
    }
}

struct HomeLibraryActiveCard: View {
    @ObservedObject var library: LibraryStore

    var body: some View {
        if let active = library.activeBooking {
            NavigationLink(destination: LibraryView(library: library)) {
                HStack(spacing: 12) {
                    Image(systemName: "chair.lounge.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.campusGreen)
                        .frame(width: 40, height: 40)
                        .background(Color.campusGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("图书馆座位：\(active.seatId ?? "—")")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                        Text([active.area, active.statusText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusMuted)
                }
                .padding(15)
                .campusCard()
            }
            .buttonStyle(.plain)
        }
    }
}

struct ToolsView: View {
    @EnvironmentObject private var store: CampusStore
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("学习与生活").font(.subheadline).foregroundStyle(Color.campusMuted)
                    Text("校园工具箱").font(.largeTitle.bold()).foregroundStyle(Color.campusInk)
                }
                SectionTitle(title: "学业与教务", subtitle: "课表·成绩·考试·评教")

                LazyVGrid(columns: columns, spacing: 13) {
                    HomeServiceLink(title: "我的日程", subtitle: "课程·考试·自建日程", icon: "calendar.badge.plus", color: Color.campusBlue, destination: AgendaView())
                    HomeServiceLink(title: "我的课表", subtitle: "全学期周次浏览", icon: "calendar", color: Color.campusBlue, destination: ScheduleView())
                    HomeServiceLink(title: "全校课表", subtitle: "全校开课与蹭课检索", icon: "text.magnifyingglass", color: Color.campusBlue, destination: SchoolCourseSearchView(courseStore: store.schoolCourse))
                    HomeServiceLink(title: "思源学堂", subtitle: "待交作业与课程公告", icon: "book.pages.fill", color: Color.campusTeal, destination: LmsView(lms: store.lms))
                    HomeServiceLink(title: "空闲教室", subtitle: "按校区与节次查找", icon: "building.2.fill", color: Color.campusBlue, destination: EmptyClassroomView(roomStore: store.emptyRoom))
                    HomeServiceLink(title: "考试安排", subtitle: "考场座位与倒计时", icon: "pencil.and.list.clipboard", color: Color.campusPink, destination: ExamScheduleView())
                    HomeServiceLink(title: "成绩与 GPA", subtitle: "成绩单与绩点均分", icon: "graduationcap.fill", color: Color.campusPurple, destination: GradeView())
                    HomeServiceLink(title: "电子成绩单", subtitle: "官方签章 PDF 下载", icon: "doc.richtext.fill", color: Color.campusPurple, destination: TranscriptGeneratorView(transcriptStore: store.transcript))
                    HomeServiceLink(title: "课程考勤", subtitle: "出勤统计·流水·请假", icon: "checkmark.seal.fill", color: Color.campusTeal, destination: CampusAttendanceView(attendanceStore: store.attendance))
                    HomeServiceLink(title: "培养方案", subtitle: "毕业学分与进度核查", icon: "checklist.checked", color: Color.campusPurple, destination: DegreeAuditView(degreeStore: store.degree))
                    HomeServiceLink(title: "教材教参", subtitle: "课程电子教材检索阅读", icon: "books.vertical.fill", color: Color.campusOrange, destination: CampusTextbookView(textbookStore: store.textbook))
                    HomeServiceLink(title: "学辅资料库", subtitle: "历年真题与课程复习资料", icon: "folder.fill", color: Color.campusTeal, destination: StudyArchiveView(archiveStore: store.studyArchive))
                    HomeServiceLink(title: "学生评教", subtitle: "QMS 一键评教与撤回", icon: "star.bubble.fill", color: Color.campusBlue, destination: CourseEvaluationView(evalStore: store.evaluation))
                    HomeServiceLink(title: "教师主页", subtitle: "学院师资与研究方向", icon: "person.text.rectangle.fill", color: Color.campusTeal, destination: FacultySearchView(facultyStore: store.faculty))
                }

                SectionTitle(title: "校园生活与服务", subtitle: "选座·校车·消息·活动·体测")

                LazyVGrid(columns: columns, spacing: 13) {
                    HomeServiceLink(title: "图书馆选座", subtitle: "三校区平面图与签到", icon: "chair.lounge.fill", color: Color.campusGreen, destination: LibraryView(library: store.library))
                    HomeServiceLink(title: "体育场馆", subtitle: "余位查询·订场·订单", icon: "sportscourt.fill", color: Color.campusGreen, destination: CampusVenueView(venueStore: store.venue))
                    HomeServiceLink(title: "校园卡", subtitle: "余额·流水·付款码", icon: "creditcard.fill", color: Color.campusOrange, destination: CampusCardView())
                    HomeServiceLink(title: "校园消息", subtitle: "一网通办待办与通知", icon: "bell.badge.fill", color: Color.campusPurple, destination: CampusInboxView(inboxStore: store.inbox))
                    HomeServiceLink(title: "校园活动", subtitle: "智慧社区报名与签到", icon: "sparkles.rectangle.stack.fill", color: Color.campusGreen, destination: CampusActivitiesView(activityStore: store.activities))
                    HomeServiceLink(title: "体测成绩", subtitle: "年度体质健康明细", icon: "figure.run", color: Color.campusGreen, destination: FitnessScoreView(fitnessStore: store.fitness))
                    HomeServiceLink(title: "校历与作息", subtitle: "学期进度与节假日", icon: "calendar.badge.clock", color: Color.campusGreen, destination: SchoolCalendarView(calendarStore: store.calendar))
                    HomeServiceLink(title: "校车时刻", subtitle: "多校区班车与余座", icon: "bus.fill", color: Color.campusBlue, destination: CampusBusView(busStore: store.bus))
                    HomeServiceLink(title: "校园黄页", subtitle: "校内部门与一键拨号", icon: "phone.fill", color: Color.campusTeal, destination: CampusYellowPageView(store: store.yellowPage))
                    HomeServiceLink(title: "WebVPN 工具", subtitle: "校外访问转换", icon: "network.badge.shield.half.filled", color: Color.campusPurple, destination: WebVPNToolView())
                }

                SectionTitle(title: "心栖一隅 · 情绪舒缓", subtitle: "照顾好学习之外的心情与休息")

                LazyVGrid(columns: columns, spacing: 13) {
                    HomeServiceLink(title: "慢呼吸减压", subtitle: "4-7-8 / 盒式呼吸引导", icon: "wind", color: Color.campusSage, destination: BreathingSpaceView())
                    HomeServiceLink(title: "情绪树洞", subtitle: "烦恼放飞与心情微记", icon: "paperplane.fill", color: Color.campusWarm, destination: MoodJournalView())
                    HomeServiceLink(title: "白噪音与小憩", subtitle: "雨声海浪与远眺计时", icon: "headphones", color: Color.campusTeal, destination: MindfulFocusView())
                    HomeServiceLink(title: "交大解忧签", subtitle: "校园暖心寄语收藏", icon: "sparkles", color: Color.campusPink, destination: CampusComfortNoteView())
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("工具")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ProfileView: View {
    @EnvironmentObject private var store: CampusStore
    @EnvironmentObject private var theme: ThemeStore
    @State private var showLogoutConfirm = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 66))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color.campusBlue)
                    Text(store.isAuthenticated ? "校园账号已登录" : "尚未登录校园账号")
                        .font(.title2.bold())
                        .foregroundStyle(Color.campusInk)
                    if let acct = store.savedAccountName, !acct.isEmpty {
                        Text(store.hasAutoReloginEnabled ? "\(acct) · 长期登录已开启" : acct)
                            .font(.subheadline)
                            .foregroundStyle(Color.campusMuted)
                    } else {
                        Text(store.isAuthenticated ? "西安交通大学统一身份认证" : "登录后同步你的校园数据")
                            .font(.subheadline)
                            .foregroundStyle(Color.campusMuted)
                    }
                    HStack(spacing: 10) {
                        Button { store.loginRequest = .jwxt } label: {
                            Label(store.isAuthenticated ? "切换或重登" : "登录校园账号", systemImage: "person.badge.key.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .background(Color.campusBlue, in: Capsule())
                        }
                        if store.isAuthenticated || store.savedAccountName != nil {
                            Button { showLogoutConfirm = true } label: {
                                Text("退出登录")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusPink)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .background(Color.campusPink.opacity(0.10), in: Capsule())
                            }
                        }
                    }
                    Button { store.loginRequest = .campusCard } label: {
                        Label(store.isCardPortalConnected ? "继续查看校园卡" : "打开校园卡", systemImage: "creditcard")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(Color.campusBlue.opacity(0.08), in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .campusCard()

                AppearanceSettingsCard()

                VStack(spacing: 0) {
                    ProfileRow(icon: "calendar", title: "教务信息", detail: store.isAuthenticated ? "已同步课表、成绩与考试" : "尚未登录")
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: LmsView(lms: store.lms)) {
                        ProfileLmsRow(lms: store.lms)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: LibraryView(library: store.library)) {
                        ProfileRow(icon: "chair.lounge.fill", title: "图书馆选座", detail: "支持兴庆 / 雁塔 / 创新港预约、换座与签到", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: WebVPNToolView()) {
                        ProfileRow(icon: "network.badge.shield.half.filled", title: "WebVPN 工具", detail: "校外访问校内网站", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: AboutView()) {
                        ProfileRow(icon: "info.circle.fill", title: "关于岱宗盒子", detail: "v\(AppMetadata.shortVersion)", showsChevron: true)
                    }
                }
                .campusCard()

                if let message = store.statusMessage {
                    InlineMessage(text: message, icon: "exclamationmark.triangle.fill")
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .alert("退出登录", isPresented: $showLogoutConfirm) {
            Button("取消", role: .cancel) {}
            Button("退出并清除登录信息", role: .destructive) {
                Task { await store.logout() }
            }
        } message: {
            Text("将清除本机保存的统一身份认证登录状态与缓存数据。")
        }
    }
}

private struct AppearanceSettingsCard: View {
    @EnvironmentObject private var theme: ThemeStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: theme.phase.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CampusTheme.accentColor(for: theme.phase))
                    .frame(width: 34, height: 34)
                    .background(CampusTheme.glowColor(for: theme.phase).opacity(0.18), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前时段：\(theme.phase.title) · \(theme.phase.timeRangeText)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                    Text(theme.phase.moodLine)
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                ForEach(DayPhase.allCases) { p in
                    let isCurrent = (p == theme.phase)
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(
                                LinearGradient(
                                    colors: CampusTheme.heroColors(for: p),
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(height: 18)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(isCurrent ? Color.campusInk : Color.clear, lineWidth: 1.5)
                            )
                        Text(p.title)
                            .font(.system(size: 10, weight: isCurrent ? .bold : .regular))
                            .foregroundStyle(isCurrent ? Color.campusInk : Color.campusMuted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            Picker("外观模式", selection: $theme.preference) {
                ForEach(AppearancePreference.allCases) { pref in
                    Text(pref.label).tag(pref)
                }
            }
            .pickerStyle(.segmented)

            Text(theme.appliedStyleDescription)
                .font(.caption2)
                .foregroundStyle(Color.campusMuted)
        }
        .padding(16)
        .campusCard()
    }
}

private enum AppMetadata {
    static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4.15"
    }
}

private struct ProfileLmsRow: View {
    @ObservedObject var lms: LmsStore

    var body: some View {
        ProfileRow(
            icon: "book.pages.fill",
            title: "思源学堂",
            detail: lms.isAuthenticated ? "待办 \(lms.todos.count) 项 · 课程 \(lms.courses.count) 门" : "查看作业与课程",
            showsChevron: true
        )
    }
}

struct AboutView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(spacing: 12) {
                    Image("AppLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: Color.black.opacity(0.12), radius: 10, y: 4)
                    Text("岱宗盒子")
                        .font(.title2.bold())
                        .foregroundStyle(Color.campusInk)
                    Text("西安交通大学校园助手")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                    Text("v\(AppMetadata.shortVersion)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.campusBlue.opacity(0.08), in: Capsule())
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .campusCard()

                VStack(alignment: .leading, spacing: 10) {
                    Text("关于应用")
                        .font(.headline)
                        .foregroundStyle(Color.campusInk)
                    Text("陪伴交大日常的校园助手，整合课表日程、成绩分项与绩点模拟、图书馆选座、空闲教室、思源学堂、评教体测、校园消息活动与情绪舒缓空间。")
                        .font(.subheadline)
                        .foregroundStyle(Color.campusMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .campusCard()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Copyright © 2026 XJTU Toolbox iOS contributors")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                    Text("本软件按 GNU GPL v3 条款发布，可依该许可复制和修改；软件不提供任何担保。")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("查看 GPL-3.0 许可证", destination: URL(string: "https://github.com/leowuyunwei/xjtu-toolbox-ios/blob/main/LICENSE")!)
                        .font(.caption.weight(.medium))
                    Text("环境音效基于 Moodist (CC0 / Pixabay) 开源声景。")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .campusCard()
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SectionTitle: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title3.bold()).foregroundStyle(Color.campusInk)
            Text(subtitle).font(.caption).foregroundStyle(Color.campusMuted)
        }
    }
}

struct SummaryTile: View {
    let title: String
    let value: String
    let caption: String
    let icon: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .padding(9)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
            }
            Text(title).font(.caption).foregroundStyle(Color.campusMuted)
            Text(value).font(.title2.bold().monospacedDigit()).foregroundStyle(Color.campusInk)
            Text(caption).font(.caption2).foregroundStyle(Color.campusMuted).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .campusCard()
    }
}

struct HomeServiceLink<Destination: View>: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color
    let destination: Destination
    var body: some View {
        NavigationLink(destination: destination) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 42, height: 42)
                    .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.campusInk)
                    Text(subtitle).font(.caption2).foregroundStyle(Color.campusMuted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .padding(14)
            .campusCard()
        }
        .buttonStyle(.plain)
    }
}

struct ProfileRow: View {
    let icon: String
    let title: String
    let detail: String
    var showsChevron = false
    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.campusBlue)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.campusInk)
                Text(detail).font(.caption).foregroundStyle(Color.campusMuted)
            }
            Spacer()
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted.opacity(0.65))
            }
        }
        .padding(16)
    }
}

struct LoginPrompt: View {
    let title: String
    let detail: String
    let target: LoginTarget
    @EnvironmentObject private var store: CampusStore
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: "person.badge.key.fill")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(Color.campusMuted)
            Button { store.loginRequest = target } label: {
                Text("打开学校登录页")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.campusBlue, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .campusCard()
    }
}

struct InlineMessage: View {
    let text: String
    let icon: String
    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon).foregroundStyle(Color.campusOrange)
            Text(text).font(.caption).foregroundStyle(Color.campusMuted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(Color.campusOrange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(Color.campusBlue.opacity(0.75))
            Text(title).font(.headline).foregroundStyle(Color.campusInk)
            Text(detail).font(.caption).foregroundStyle(Color.campusMuted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .campusCard()
    }
}

extension Int {
    var mapToMondayFirst: Int { (self + 5) % 7 + 1 }
}

extension View {
    func campusCard() -> some View {
        self.background(Color.campusSurface, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.campusHairline, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.035), radius: 12, y: 4)
    }
}
