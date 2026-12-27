import SwiftUI

private enum CampusDeepLinkDestination: String, Identifiable {
    case agenda
    case focus
    case library
    case pay
    case map
    case attendance

    var id: String { rawValue }
}

struct RootTabView: View {
    @EnvironmentObject private var store: CampusStore
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var activeLogin: LoginTarget?
    @State private var activeDeepLink: CampusDeepLinkDestination?
    @State private var dismissedPayDeepLink = false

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
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "xjtu-toolbox" else { return }
            let target = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
            handleDeepLink(target)
        }
        .onReceive(NotificationCenter.default.publisher(for: .campusOpenDeepLink)) { note in
            if let target = note.object as? String {
                handleDeepLink(target.lowercased())
            }
        }
        .sheet(item: $activeDeepLink, onDismiss: {
            if dismissedPayDeepLink {
                dismissedPayDeepLink = false
                if store.isAuthenticated {
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        await store.card.refresh(silent: true)
                    }
                }
            }
        }) { dest in
            if dest == .pay {
                PaymentBarcodeSheet(card: store.card)
                    .environmentObject(store)
                    .environmentObject(theme)
            } else {
                NavigationStack {
                    Group {
                        switch dest {
                        case .agenda:
                            AgendaView()
                        case .focus:
                            MindfulFocusView()
                        case .library:
                            LibraryView(library: store.library)
                        case .map:
                            CampusMapView()
                        case .attendance:
                            CampusAttendanceView(attendanceStore: store.attendance)
                        case .pay:
                            EmptyView()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("完成") { activeDeepLink = nil }
                        }
                    }
                }
                .environmentObject(store)
                .environmentObject(theme)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            store.handleScenePhaseChange(newPhase)
            theme.refresh(force: newPhase == .active)
        }
        .onAppear { theme.apply() }
        .onChange(of: theme.phase) { _, _ in theme.apply() }
        .preferredColorScheme(theme.preferredColorScheme)
        .tint(CampusTheme.accentColor(for: theme.phase))
    }

    private func handleDeepLink(_ rawTarget: String) {
        switch rawTarget {
        case "agenda":
            activeDeepLink = .agenda
        case "focus":
            activeDeepLink = .focus
        case "library":
            activeDeepLink = .library
        case "pay":
            dismissedPayDeepLink = true
            activeDeepLink = .pay
        case "map":
            activeDeepLink = .map
        case "attendance":
            activeDeepLink = .attendance
        default:
            break
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var store: CampusStore
    @EnvironmentObject private var theme: ThemeStore
    @StateObject private var shortcuts = HomeQuickShortcutsStore()
    @State private var showCreateEventSheet = false
    @State private var showGlobalSearch = false
    @State private var showPaySheet = false
    @State private var showCustomizeShortcuts = false
    @State private var venueEntryQR: VenueEntryQRPayload?
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]
    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                headerBar

                if let banner = store.activeAttendanceBanner {
                    HomeAttendanceAlertBannerView(banner: banner, store: store)
                }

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
                        let triggerKey = attendanceCheckpointKey(now: context.date)
                        let windowKey = liveActivityWindowKey(now: context.date)
                        nextAgendaHeroCard(now: context.date)
                            .task(id: triggerKey) {
                                guard store.isAuthenticated, !triggerKey.isEmpty else { return }
                                let shouldForce = triggerKey.hasSuffix("|pre5") || triggerKey.hasSuffix("|post3")
                                await store.syncTodayAttendanceAndAlerts(force: shouldForce, now: context.date)
                            }
                            .task(id: windowKey) {
                                guard store.liveActivity.autoSyncAgenda, !windowKey.isEmpty else { return }
                                store.syncAgendaLiveActivityIfEnabled(now: context.date)
                            }
                    }
                }

                HomeTodayVenueQuickCard(
                    venue: store.venue,
                    heroVenueOrderId: {
                        if let next = store.remainingAgendaItemsToday(now: .now).first,
                           case .venue(let slot) = next.kind {
                            return slot.orderId
                        }
                        return nil
                    }(),
                    onShowQR: { payload in
                        venueEntryQR = payload
                    }
                )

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
                    SectionTitle(title: "校园服务", subtitle: "长按或点右侧定制常用入口")
                    Spacer()
                    if store.isLoading { ProgressView().controlSize(.small) }
                    Button {
                        showCustomizeShortcuts = true
                    } label: {
                        Label("定制", systemImage: "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.campusBlue.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("定制首页快捷服务")
                }

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(shortcuts.resolvedEntries) { entry in
                        NavigationLink(destination: CampusToolCatalog.destinationView(for: entry.destination, store: store)) {
                            HomeServiceCardLabel(
                                title: entry.title,
                                subtitle: entry.subtitle,
                                icon: entry.icon,
                                color: entry.color
                            )
                        }
                        .buttonStyle(.plain)
                    }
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
        .sheet(isPresented: $showGlobalSearch) {
            CampusGlobalSearchSheet()
                .environmentObject(store)
                .environmentObject(theme)
        }
        .sheet(isPresented: $showPaySheet, onDismiss: {
            guard store.isAuthenticated else { return }
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await store.card.refresh(silent: true)
            }
        }) {
            PaymentBarcodeSheet(card: store.card)
        }
        .sheet(item: $venueEntryQR) { payload in
            VenueEntryQRSheet(payload: payload, venueAPI: store.venue.api)
        }
        .sheet(isPresented: $showCustomizeShortcuts) {
            HomeServiceCustomizeSheet(shortcuts: shortcuts)
        }
        .safeRefreshable { await store.refreshFromUserAction() }
        .background(Color.campusCanvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Date.now.formatted(.dateTime.month(.wide).day().weekday(.wide)))
                    .font(.subheadline)
                    .foregroundStyle(Color.campusMuted)
                Text("仙小帮")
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
            HStack(spacing: 8) {
                if store.isAuthenticated {
                    Button {
                        showPaySheet = true
                    } label: {
                        Image(systemName: "barcode.viewfinder")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.campusOrange)
                            .padding(11)
                            .background(Color.campusSurface, in: Circle())
                    }
                    .accessibilityLabel("打开校园卡付款码")
                }

                Button {
                    showGlobalSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.campusInk)
                        .padding(11)
                        .background(Color.campusSurface, in: Circle())
                }
                .accessibilityLabel("全局搜索")

                Button {
                    Task { await store.refreshFromUserAction() }
                } label: {
                    Image(systemName: store.isLoading ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.campusInk)
                        .padding(11)
                        .background(Color.campusSurface, in: Circle())
                }
                .disabled(store.isLoading)
                .accessibilityLabel("刷新校园数据")
            }
        }
    }

    private func attendanceCheckpointKey(now: Date) -> String {
        guard store.isAuthenticated else { return "" }
        let cal = ExamCountdown.campusCalendar
        let dayKey = CampusStore.campusDateString(from: now)
        let nowMinute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        guard let next = store.remainingAgendaItemsToday(now: now).first,
              case .course(let course) = next.kind else {
            return ""
        }
        if store.attendance.isCourseCheckedInToday(course, now: now) {
            return ""
        }
        let delta = nowMinute - next.sortMinute
        if (3...15).contains(delta) {
            return "\(dayKey)|\(course.id)|post3"
        }
        if (-5...2).contains(delta) {
            return "\(dayKey)|\(course.id)|pre5"
        }
        if store.attendance.lastTodaySyncAt == nil || store.attendance.todayDateString != dayKey {
            return "\(dayKey)|\(course.id)|init"
        }
        return ""
    }

    private func liveActivityWindowKey(now: Date) -> String {
        guard store.liveActivity.autoSyncAgenda else { return "" }
        guard let next = store.remainingAgendaItemsToday(now: now).first(where: { !$0.isAllDay }),
              let win = CampusLiveActivityStore.agendaWindowDates(for: next, now: now) else {
            return ""
        }
        let inWindow = CampusLiveActivityStore.isWithinAgendaLeadWindow(startDate: win.start, endDate: win.end, now: now)
        return "\(next.id)|\(inWindow)"
    }

    private func nextAgendaHeroCard(now: Date) -> some View {
        let cal = ExamCountdown.campusCalendar
        let nowWeekday = (cal.component(.weekday, from: now) + 5) % 7 + 1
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
            VStack(alignment: .leading, spacing: 12) {
                NavigationLink(destination: AgendaView()) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Label(headerTitle, systemImage: "calendar.badge.clock")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("周\(weekdayNames[nowWeekday - 1]) · \(store.currentWeekLabel)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.18), in: Capsule())
                                .lineLimit(1)
                            Spacer().frame(width: 34)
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
                                let badgeIcon: String = {
                                    switch next.kind {
                                    case .course: return "book.fill"
                                    case .exam: return "pencil.and.list.clipboard"
                                    case .venue: return "sportscourt.fill"
                                    case .custom: return "calendar.badge.plus"
                                    }
                                }()
                                Label(next.badgeLabel, systemImage: badgeIcon)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(CampusTheme.accentColor(for: phase))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white, in: Capsule())
                                Text(next.statusText(at: nowMinute))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .lineLimit(1)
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
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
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
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                if let next = nextItem {
                    if store.isAuthenticated, case .course(let course) = next.kind {
                        HomeCourseAttendanceStrip(
                            course: course,
                            attendance: store.attendance,
                            reminders: store.reminders,
                            now: now,
                            onRefresh: {
                                Task { await store.syncTodayAttendanceAndAlerts(force: true, now: now) }
                            }
                        )
                    } else if case .venue(let slot) = next.kind, slot.canShowEntryQR {
                        HomeVenueEntryStrip(slot: slot) {
                            venueEntryQR = VenueEntryQRPayload(slot: slot)
                        }
                    }

                    HStack(alignment: .center, spacing: 10) {
                        NavigationLink(destination: AgendaView()) {
                            if remaining.count > 1 {
                                let after = remaining[1]
                                Text("余下 \(remaining.count) 项 · 之后 \(after.title)")
                                    .font(.caption)
                                    .foregroundStyle(Color.white.opacity(0.86))
                                    .lineLimit(1)
                            } else {
                                Text("今日最后一项 · 查看全部日程")
                                    .font(.caption)
                                    .foregroundStyle(Color.white.opacity(0.84))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        if !next.isAllDay {
                            let after = remaining.count > 1 ? remaining[1] : nil
                            HomeLiveActivityToggleRow(live: store.liveActivity, item: next, nextItem: after, now: now)
                        }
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
                        .foregroundStyle(Color.white.opacity(0.14))
                        .offset(x: 12, y: 16)
                        .contentTransition(.symbolEffect(.replace))
                }
                .clipShape(RoundedRectangle(cornerRadius: 26))
            )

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
    @EnvironmentObject private var theme: ThemeStore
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
                            selectedWeek = nil
                            if viewMode == 1 {
                                weekday = ExamCountdown.campusCalendar.component(.weekday, from: .now).mapToMondayFirst
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.campusBlue.opacity(0.10), in: Capsule())
                    }
                }

                if store.isAuthenticated && store.totalWeeks > 0 {
                    ScrollViewReader { weekProxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(1...max(1, store.totalWeeks), id: \.self) { wk in
                                    let isSelected = effectiveWeek == wk
                                    let isCurrent = store.currentWeek == wk
                                    Button {
                                        selectedWeek = (wk == store.currentWeek) ? nil : wk
                                    } label: {
                                        Text(isCurrent ? "第\(wk)周·本" : "第\(wk)周")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(isSelected ? Color.white : (isCurrent ? Color.campusBlue : Color.campusInk))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 7)
                                            .background(isSelected ? Color.campusBlue : Color.campusSurface, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .id(wk)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .onAppear {
                            weekProxy.scrollTo(effectiveWeek, anchor: .center)
                        }
                        .onChange(of: effectiveWeek) { _, target in
                            withAnimation(.easeInOut(duration: 0.2)) {
                                weekProxy.scrollTo(target, anchor: .center)
                            }
                        }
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

                HStack(spacing: 10) {
                    Text(viewMode == 0 ? "第 \(effectiveWeek) 周 · 周课表" : "第 \(effectiveWeek) 周 · 星期\(weekdays[weekday - 1])")
                        .font(.title3.bold())
                        .foregroundStyle(Color.campusInk)
                    if store.totalWeeks > 1 {
                        HStack(spacing: 6) {
                            Button {
                                let next = max(1, effectiveWeek - 1)
                                selectedWeek = (next == store.currentWeek) ? nil : next
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(effectiveWeek > 1 ? Color.campusBlue : Color.campusMuted.opacity(0.5))
                                    .frame(width: 26, height: 26)
                                    .background(Color.campusSurface, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(effectiveWeek <= 1)
                            .accessibilityLabel("上一周")

                            Button {
                                let next = min(max(1, store.totalWeeks), effectiveWeek + 1)
                                selectedWeek = (next == store.currentWeek) ? nil : next
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(effectiveWeek < max(1, store.totalWeeks) ? Color.campusBlue : Color.campusMuted.opacity(0.5))
                                    .frame(width: 26, height: 26)
                                    .background(Color.campusSurface, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(effectiveWeek >= max(1, store.totalWeeks))
                            .accessibilityLabel("下一周")
                        }
                    }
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
                            holidays: store.holidays.holidays,
                            onSelectCourse: { selectedCourse = $0 }
                        )
                        .id(theme.schedulePalette)
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 36)
                                .onEnded { value in
                                    let dx = value.translation.width
                                    let dy = value.translation.height
                                    guard abs(dx) > 55, abs(dx) > abs(dy) * 1.8, store.totalWeeks > 1 else { return }
                                    if dx < 0 {
                                        let next = min(max(1, store.totalWeeks), effectiveWeek + 1)
                                        selectedWeek = (next == store.currentWeek) ? nil : next
                                    } else {
                                        let next = max(1, effectiveWeek - 1)
                                        selectedWeek = (next == store.currentWeek) ? nil : next
                                    }
                                }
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
                    .id(theme.schedulePalette)
                }

                if let message = store.statusMessage {
                    InlineMessage(text: message, icon: "exclamationmark.triangle.fill")
                }
            }
            .padding(20)
        }
        .task {
            await store.holidays.loadIfNeeded()
        }
        .onChange(of: store.termCode) { _, _ in
            selectedWeek = nil
        }
        .onChange(of: store.isAuthenticated) { _, _ in
            selectedWeek = nil
        }
        .safeRefreshable { await store.refreshFromUserAction() }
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

                    Menu {
                        ForEach(SchedulePaletteStyle.allCases) { style in
                            Button {
                                theme.schedulePalette = style
                            } label: {
                                if theme.schedulePalette == style {
                                    Label(style.label, systemImage: "checkmark")
                                } else {
                                    Text(style.label)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "paintpalette")
                    }
                    .accessibilityLabel("切换课表色板")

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

enum ToolSection: String, CaseIterable, Identifiable {
    case academic = "学业与教务"
    case life = "校园生活与服务"
    case wellness = "心栖一隅 · 情绪舒缓"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .academic: return "课表·成绩·考试·资料·评教"
        case .life: return "选座·场馆·校车·扫码·活动"
        case .wellness: return "照顾好学习之外的心情与休息"
        }
    }
}

enum ToolDestination: String, Hashable, CaseIterable, Identifiable {
    case agenda, schedule, schoolCourse, lms, emptyRoom, exams, grades, termReport, transcript, attendance, iclassface, degree, textbook, studyArchive, evaluation, faculty
    case library, venue, card, coupon, inbox, activities, fitness, calendar, reminders, dynamicIsland, shortcuts, campusMap, bus, yellowPage, downloads, qrLogin, webvpn
    case breathing, moodJournal, mindfulFocus, comfortNote, gpa2048

    var id: String { rawValue }
}

struct ToolEntry: Identifiable {
    var id: ToolDestination { destination }
    let section: ToolSection
    let title: String
    let subtitle: String
    let icon: String
    let color: Color
    let keywords: String
    let destination: ToolDestination
}

enum CampusToolCatalog {
    static let defaultHomePinned: [ToolDestination] = [
        .agenda, .library, .lms, .emptyRoom,
        .exams, .grades, .calendar, .card
    ]

    static let all: [ToolEntry] = [
        ToolEntry(section: .academic, title: "我的日程", subtitle: "课程·考试·自建日程", icon: "calendar.badge.plus", color: Color.campusBlue, keywords: "agenda todo 事件 安排", destination: .agenda),
        ToolEntry(section: .academic, title: "我的课表", subtitle: "全学期周次浏览", icon: "calendar", color: Color.campusBlue, keywords: "timetable course 周课表", destination: .schedule),
        ToolEntry(section: .academic, title: "全校课表", subtitle: "全校开课与蹭课检索", icon: "text.magnifyingglass", color: Color.campusBlue, keywords: "通识 公选 蹭课 教室 教师", destination: .schoolCourse),
        ToolEntry(section: .academic, title: "思源学堂", subtitle: "待交作业与课程公告", icon: "book.pages.fill", color: Color.campusTeal, keywords: "lms ddl 作业 课件 回放", destination: .lms),
        ToolEntry(section: .academic, title: "空闲教室", subtitle: "按校区与节次查找", icon: "building.2.fill", color: Color.campusBlue, keywords: "自习 空教室", destination: .emptyRoom),
        ToolEntry(section: .academic, title: "考试安排", subtitle: "考场座位与倒计时", icon: "pencil.and.list.clipboard", color: Color.campusPink, keywords: "exam 考场", destination: .exams),
        ToolEntry(section: .academic, title: "成绩与 GPA", subtitle: "成绩单与绩点均分", icon: "graduationcap.fill", color: Color.campusPurple, keywords: "score gpa 绩点 模拟", destination: .grades),
        ToolEntry(section: .academic, title: "学期报告", subtitle: "学业成绩·课表·校园足迹", icon: "doc.text.image.fill", color: Color.campusPurple, keywords: "回顾 总结 海报 绩点 早八", destination: .termReport),
        ToolEntry(section: .academic, title: "电子成绩单", subtitle: "官方签章 PDF 下载", icon: "doc.richtext.fill", color: Color.campusPurple, keywords: "pdf 签章 证明", destination: .transcript),
        ToolEntry(section: .academic, title: "课程考勤", subtitle: "出勤统计·流水·请假", icon: "checkmark.seal.fill", color: Color.campusTeal, keywords: "kq 签到 请假 出勤", destination: .attendance),
        ToolEntry(section: .academic, title: "人脸签到", subtitle: "当日刷脸/刷卡快速流水", icon: "faceid", color: Color.campusTeal, keywords: "iclassface 考勤 打卡 刷脸 签到 流水", destination: .iclassface),
        ToolEntry(section: .academic, title: "培养方案", subtitle: "毕业学分与进度核查", icon: "checklist.checked", color: Color.campusPurple, keywords: "毕业 学分 方案 转专业", destination: .degree),
        ToolEntry(section: .academic, title: "教材教参", subtitle: "课程电子教材检索阅读", icon: "books.vertical.fill", color: Color.campusOrange, keywords: "书 电子书 图书馆 课本", destination: .textbook),
        ToolEntry(section: .academic, title: "学辅资料库", subtitle: "历年真题与课程复习资料", icon: "folder.fill", color: Color.campusTeal, keywords: "zyxf 仲英 试卷 真题 笔记", destination: .studyArchive),
        ToolEntry(section: .academic, title: "学生评教", subtitle: "QMS 一键评教与撤回", icon: "star.bubble.fill", color: Color.campusBlue, keywords: "qms 评价 问卷", destination: .evaluation),
        ToolEntry(section: .academic, title: "教师主页", subtitle: "学院师资与研究方向", icon: "person.text.rectangle.fill", color: Color.campusTeal, keywords: "导师 老师 教授", destination: .faculty),

        ToolEntry(section: .life, title: "图书馆选座", subtitle: "三校区平面图与签到", icon: "chair.lounge.fill", color: Color.campusGreen, keywords: "seat 座位 预约 扫码", destination: .library),
        ToolEntry(section: .life, title: "体育场馆", subtitle: "余位查询·订场·订单", icon: "sportscourt.fill", color: Color.campusGreen, keywords: "羽毛球 乒乓球 篮球 网球 预约", destination: .venue),
        ToolEntry(section: .life, title: "校园卡", subtitle: "余额·流水·付款码", icon: "creditcard.fill", color: Color.campusOrange, keywords: "一卡通 饭卡 食堂 付款", destination: .card),
        ToolEntry(section: .life, title: "加餐券", subtitle: "领取与查看校园餐补券", icon: "ticket.fill", color: Color.campusOrange, keywords: "餐券 餐补 优惠券 补贴 食堂 领券", destination: .coupon),
        ToolEntry(section: .life, title: "校园消息", subtitle: "一网通办待办与通知", icon: "bell.badge.fill", color: Color.campusPurple, keywords: "ywtb 通知 待办 预约", destination: .inbox),
        ToolEntry(section: .life, title: "校园活动", subtitle: "智慧社区报名与签到", icon: "sparkles.rectangle.stack.fill", color: Color.campusGreen, keywords: "报名 签到 积分 证明", destination: .activities),
        ToolEntry(section: .life, title: "体测成绩", subtitle: "年度体质健康明细", icon: "figure.run", color: Color.campusGreen, keywords: "体测 体育 成绩", destination: .fitness),
        ToolEntry(section: .life, title: "校历与作息", subtitle: "学期进度与节假日", icon: "calendar.badge.clock", color: Color.campusGreen, keywords: "放假 作息 时间表 原图", destination: .calendar),
        ToolEntry(section: .life, title: "智能提醒", subtitle: "课前·考试·DDL 本地通知", icon: "bell.and.waves.left.and.right.fill", color: Color.campusOrange, keywords: "提醒 通知 闹钟 ddl 课前 考前", destination: .reminders),
        ToolEntry(section: .life, title: "灵动岛", subtitle: "课程·专注·选座实时活动", icon: "dot.radiowaves.left.and.right", color: Color.campusBlue, keywords: "live activity 锁屏 实时活动 上岛", destination: .dynamicIsland),
        ToolEntry(section: .life, title: "Siri 与快捷指令", subtitle: "语音查课与操作按钮直达", icon: "mic.fill", color: Color.campusPurple, keywords: "siri 快捷指令 shortcuts 语音 操作按钮", destination: .shortcuts),
        ToolEntry(section: .life, title: "校园地图", subtitle: "四校区建筑·食堂·步行导航", icon: "map.fill", color: Color.campusTeal, keywords: "导航 教学楼 食堂 图书馆 创新港 兴庆 雁塔 曲江", destination: .campusMap),
        ToolEntry(section: .life, title: "校车时刻", subtitle: "多校区班车与余座", icon: "bus.fill", color: Color.campusBlue, keywords: "班车 创新港 兴庆 雁塔", destination: .bus),
        ToolEntry(section: .life, title: "校园黄页", subtitle: "校内部门与一键拨号", icon: "phone.fill", color: Color.campusTeal, keywords: "电话 部门 办公", destination: .yellowPage),
        ToolEntry(section: .life, title: "离线文件", subtitle: "成绩单·学辅·思源附件管理", icon: "folder.badge.gearshape", color: Color.campusBlue, keywords: "下载 缓存 文件 pdf 附件 离线", destination: .downloads),
        ToolEntry(section: .life, title: "电脑扫码登录", subtitle: "扫码授权网页统一认证", icon: "qrcode.viewfinder", color: Color.campusBlue, keywords: "cas 二维码 授权 网页", destination: .qrLogin),
        ToolEntry(section: .life, title: "WebVPN 工具", subtitle: "校外访问转换", icon: "network.badge.shield.half.filled", color: Color.campusPurple, keywords: "vpn 校外 转换", destination: .webvpn),

        ToolEntry(section: .wellness, title: "慢呼吸减压", subtitle: "4-7-8 / 盒式呼吸引导", icon: "wind", color: Color.campusSage, keywords: "呼吸 放松 焦虑", destination: .breathing),
        ToolEntry(section: .wellness, title: "情绪树洞", subtitle: "烦恼放飞与心情微记", icon: "paperplane.fill", color: Color.campusWarm, keywords: "心情 日记 树洞", destination: .moodJournal),
        ToolEntry(section: .wellness, title: "白噪音与小憩", subtitle: "雨声海浪与远眺计时", icon: "headphones", color: Color.campusTeal, keywords: "专注 睡眠 雨声 番茄", destination: .mindfulFocus),
        ToolEntry(section: .wellness, title: "交大解忧签", subtitle: "校园暖心寄语收藏", icon: "sparkles", color: Color.campusPink, keywords: "鼓励 签文 温暖", destination: .comfortNote),
        ToolEntry(section: .wellness, title: "西交 GPA 2048", subtitle: "从 F 合成到 A+ 的解压小游戏", icon: "square.grid.2x2.fill", color: Color.campusOrange, keywords: "2048 游戏 解压 绩点 gpa", destination: .gpa2048)
    ]

    static func entry(for destination: ToolDestination) -> ToolEntry? {
        all.first { $0.destination == destination }
    }

    @MainActor @ViewBuilder
    static func destinationView(for dest: ToolDestination, store: CampusStore) -> some View {
        switch dest {
        case .agenda: AgendaView()
        case .schedule: ScheduleView()
        case .schoolCourse: SchoolCourseSearchView(courseStore: store.schoolCourse)
        case .lms: LmsView(lms: store.lms)
        case .emptyRoom: EmptyClassroomView(roomStore: store.emptyRoom)
        case .exams: ExamScheduleView()
        case .grades: GradeView()
        case .termReport: CampusTermReportView()
        case .transcript: TranscriptGeneratorView(transcriptStore: store.transcript)
        case .attendance: CampusAttendanceView(attendanceStore: store.attendance)
        case .iclassface: CampusIclassfaceView(faceStore: store.iclassface)
        case .degree: DegreeAuditView(degreeStore: store.degree)
        case .textbook: CampusTextbookView(textbookStore: store.textbook)
        case .studyArchive: StudyArchiveView(archiveStore: store.studyArchive)
        case .evaluation: CourseEvaluationView(evalStore: store.evaluation)
        case .faculty: FacultySearchView(facultyStore: store.faculty)
        case .library: LibraryView(library: store.library)
        case .venue: CampusVenueView(venueStore: store.venue)
        case .card: CampusCardView()
        case .coupon: CampusCouponView(couponStore: store.coupon)
        case .inbox: CampusInboxView(inboxStore: store.inbox)
        case .activities: CampusActivitiesView(activityStore: store.activities)
        case .fitness: FitnessScoreView(fitnessStore: store.fitness)
        case .calendar: SchoolCalendarView(calendarStore: store.calendar)
        case .reminders: CampusReminderSettingsView()
        case .dynamicIsland: CampusDynamicIslandView()
        case .shortcuts: CampusShortcutsGuideView()
        case .campusMap: CampusMapView()
        case .bus: CampusBusView(busStore: store.bus)
        case .yellowPage: CampusYellowPageView(store: store.yellowPage)
        case .downloads: CampusDownloadsView()
        case .qrLogin: CampusQrLoginView()
        case .webvpn: WebVPNToolView()
        case .breathing: BreathingSpaceView()
        case .moodJournal: MoodJournalView()
        case .mindfulFocus: MindfulFocusView()
        case .comfortNote: CampusComfortNoteView()
        case .gpa2048: Gpa2048View()
        }
    }
}

@MainActor
final class HomeQuickShortcutsStore: ObservableObject {
    private static let key = "campus.home.pinnedTools.v1"
    static let maxCount = 8

    @Published var pinned: [ToolDestination] {
        didSet {
            UserDefaults.standard.set(pinned.map(\.rawValue), forKey: Self.key)
        }
    }

    init() {
        if let raw = UserDefaults.standard.stringArray(forKey: Self.key) {
            let parsed = raw.compactMap { ToolDestination(rawValue: $0) }
            pinned = parsed.isEmpty ? CampusToolCatalog.defaultHomePinned : Array(parsed.prefix(Self.maxCount))
        } else {
            pinned = CampusToolCatalog.defaultHomePinned
        }
    }

    var resolvedEntries: [ToolEntry] {
        let list = pinned.compactMap { CampusToolCatalog.entry(for: $0) }
        return list.isEmpty ? CampusToolCatalog.defaultHomePinned.compactMap { CampusToolCatalog.entry(for: $0) } : list
    }

    func toggle(_ dest: ToolDestination) {
        if let idx = pinned.firstIndex(of: dest) {
            guard pinned.count > 2 else { return }
            pinned.remove(at: idx)
        } else if pinned.count < Self.maxCount {
            pinned.append(dest)
        }
    }

    func moveUp(_ dest: ToolDestination) {
        guard let idx = pinned.firstIndex(of: dest), idx > 0 else { return }
        pinned.swapAt(idx, idx - 1)
    }

    func resetToDefault() {
        pinned = CampusToolCatalog.defaultHomePinned
    }
}

private struct HomeServiceCustomizeSheet: View {
    @ObservedObject var shortcuts: HomeQuickShortcutsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("已固定到首页（\(shortcuts.pinned.count)/\(HomeQuickShortcutsStore.maxCount)）") {
                    ForEach(shortcuts.pinned) { dest in
                        if let entry = CampusToolCatalog.entry(for: dest) {
                            HStack(spacing: 12) {
                                Image(systemName: entry.icon)
                                    .foregroundStyle(entry.color)
                                    .frame(width: 24)
                                Text(entry.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                if shortcuts.pinned.first != dest {
                                    Button {
                                        shortcuts.moveUp(dest)
                                    } label: {
                                        Image(systemName: "arrow.up.circle")
                                            .foregroundStyle(Color.campusBlue)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("上移\(entry.title)")
                                }
                                Button {
                                    shortcuts.toggle(dest)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(shortcuts.pinned.count > 2 ? Color.campusPink : Color.campusMuted.opacity(0.4))
                                }
                                .buttonStyle(.plain)
                                .disabled(shortcuts.pinned.count <= 2)
                                .accessibilityLabel("移除\(entry.title)")
                            }
                        }
                    }
                }

                ForEach(ToolSection.allCases) { section in
                    let available = CampusToolCatalog.all.filter { $0.section == section && !shortcuts.pinned.contains($0.destination) }
                    if !available.isEmpty {
                        Section(section.rawValue) {
                            ForEach(available) { entry in
                                Button {
                                    shortcuts.toggle(entry.destination)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: entry.icon)
                                            .foregroundStyle(entry.color)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(Color.campusInk)
                                            Text(entry.subtitle)
                                                .font(.caption2)
                                                .foregroundStyle(Color.campusMuted)
                                        }
                                        Spacer()
                                        Image(systemName: "plus.circle.fill")
                                            .foregroundStyle(shortcuts.pinned.count < HomeQuickShortcutsStore.maxCount ? Color.campusGreen : Color.campusMuted.opacity(0.4))
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(shortcuts.pinned.count >= HomeQuickShortcutsStore.maxCount)
                            }
                        }
                    }
                }
            }
            .navigationTitle("定制首页服务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("恢复默认") { shortcuts.resetToDefault() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct ToolsView: View {
    @EnvironmentObject private var store: CampusStore
    @State private var searchText = ""
    @State private var selectedSection: ToolSection? = nil
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    private var visibleSections: [ToolSection] {
        if let selectedSection { return [selectedSection] }
        return ToolSection.allCases
    }

    private func entries(in section: ToolSection) -> [ToolEntry] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return CampusToolCatalog.all.filter { entry in
            guard entry.section == section else { return false }
            if kw.isEmpty { return true }
            return entry.title.lowercased().contains(kw)
                || entry.subtitle.lowercased().contains(kw)
                || entry.keywords.lowercased().contains(kw)
        }
    }

    var body: some View {
        let hasAnyMatch = visibleSections.contains { !entries(in: $0).isEmpty }

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("学习与生活").font(.subheadline).foregroundStyle(Color.campusMuted)
                    Text("校园工具箱").font(.largeTitle.bold()).foregroundStyle(Color.campusInk)
                }

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color.campusMuted)
                    TextField("搜索校园工具，如 成绩单、场馆、资料、扫码…", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color.campusMuted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .campusCard()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        let allActive = (selectedSection == nil)
                        let allCount = ToolSection.allCases.reduce(0) { $0 + entries(in: $1).count }
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { selectedSection = nil }
                        } label: {
                            Text("全部 (\(allCount))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(allActive ? .white : Color.campusInk)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(allActive ? Color.campusBlue : Color.campusSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        ForEach(ToolSection.allCases) { section in
                            let active = (selectedSection == section)
                            let count = entries(in: section).count
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    selectedSection = active ? nil : section
                                }
                            } label: {
                                Text("\(section.rawValue.split(separator: " ").first.map(String.init) ?? section.rawValue) (\(count))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(active ? .white : Color.campusInk)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !hasAnyMatch {
                    EmptyState(
                        icon: "magnifyingglass",
                        title: "未找到匹配的校园工具",
                        detail: "请尝试搜索「课表」「成绩」「场馆」「资料」「扫码」等关键词。"
                    )
                } else {
                    ForEach(visibleSections) { section in
                        let sectionItems = entries(in: section)
                        if !sectionItems.isEmpty {
                            SectionTitle(title: section.rawValue, subtitle: section.subtitle)
                            LazyVGrid(columns: columns, spacing: 13) {
                                ForEach(sectionItems) { item in
                                    NavigationLink(destination: CampusToolCatalog.destinationView(for: item.destination, store: store)) {
                                        toolCardLabel(item)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("工具")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toolCardLabel(_ item: ToolEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: item.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(item.color)
                .frame(width: 38, height: 38)
                .background(item.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .campusCard()
    }
}

private struct CampusAccountHeaderCard: View {
    @Binding var showLogoutConfirm: Bool
    @EnvironmentObject private var store: CampusStore

    var body: some View {
        VStack(spacing: 12) {
            Image("AppLogo")
                .resizable()
                .scaledToFill()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)

            Text(store.isAuthenticated ? "校园账号已连接" : "尚未登录校园账号")
                .font(.title2.bold())
                .foregroundStyle(Color.campusInk)

            Text(displaySubtitle)
                .font(.subheadline)
                .foregroundStyle(Color.campusMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)

            if store.isAuthenticated {
                HStack(spacing: 8) {
                    badge(store.displayTermName, color: Color.campusTeal)
                    badge(store.currentWeekLabel, color: Color.campusBlue)
                    if store.hasAutoReloginEnabled {
                        badge("长期登录", color: Color.campusGreen)
                    }
                }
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
                Label(store.isCardPortalConnected ? "继续查看校园卡" : "打开校园卡网页", systemImage: "creditcard")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusBlue)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.campusBlue.opacity(0.08), in: Capsule())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .campusCard()
    }

    private var displaySubtitle: String {
        if let acct = store.savedAccountName, !acct.isEmpty {
            return store.hasAutoReloginEnabled ? "\(acct) · 长期登录已开启" : acct
        }
        return store.isAuthenticated ? "西安交通大学统一身份认证" : "登录后同步课表、成绩、考勤与校园卡"
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.12), in: Capsule())
    }
}

struct ProfileView: View {
    @EnvironmentObject private var store: CampusStore
    @EnvironmentObject private var theme: ThemeStore
    @State private var showLogoutConfirm = false
    @State private var showClearCacheConfirm = false
    @State private var tempCacheSizeText = "计算中…"
    @State private var cacheNoticeText: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                CampusAccountHeaderCard(showLogoutConfirm: $showLogoutConfirm)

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
                    NavigationLink(destination: CampusReminderSettingsView()) {
                        ProfileRow(icon: "bell.and.waves.left.and.right.fill", title: "智能日程提醒", detail: "课前、考试、思源待办与自建日程本地通知", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: CampusDynamicIslandView()) {
                        ProfileRow(icon: "dot.radiowaves.left.and.right", title: "灵动岛与实时活动", detail: "课程倒计时、白噪音专注与图书馆座位上岛", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: CampusShortcutsGuideView()) {
                        ProfileRow(icon: "mic.fill", title: "Siri 与快捷指令", detail: "语音查下一节课、操作按钮直达付款码/地图/选座", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: CampusTermReportView()) {
                        ProfileRow(icon: "doc.text.image.fill", title: "学期学业报告", detail: "汇总学期绩点、课表节奏与校园足迹海报", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: CampusMapView()) {
                        ProfileRow(icon: "map.fill", title: "四校区校园地图", detail: "离线建筑简图、步行距离估算与导航", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: CampusQrLoginView()) {
                        ProfileRow(icon: "qrcode.viewfinder", title: "电脑扫码登录", detail: "扫描电脑端统一身份认证二维码一键登录", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: WebVPNToolView()) {
                        ProfileRow(icon: "network.badge.shield.half.filled", title: "WebVPN 工具", detail: "校外访问校内网站", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: CampusDownloadsView()) {
                        ProfileRow(icon: "folder.fill", title: "离线文件中心", detail: "管理已下载的成绩单、学辅真题与思源附件", showsChevron: true)
                    }
                    Divider().padding(.leading, 56)
                    Button {
                        showClearCacheConfirm = true
                    } label: {
                        ProfileRow(
                            icon: "trash.circle.fill",
                            title: "清理临时缓存",
                            detail: cacheNoticeText ?? "教材与图书馆平面图、空闲教室、校历缓存（\(tempCacheSizeText)）",
                            showsChevron: true
                        )
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 56)
                    NavigationLink(destination: AboutView()) {
                        ProfileRow(icon: "info.circle.fill", title: "关于仙小帮", detail: "v\(AppMetadata.shortVersion)", showsChevron: true)
                    }
                }
                .campusCard()

                if let message = store.statusMessage {
                    InlineMessage(text: message, icon: "exclamationmark.triangle.fill")
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await store.refreshFromUserAction()
            refreshCacheSize()
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            refreshCacheSize()
        }
        .alert("清理临时缓存", isPresented: $showClearCacheConfirm) {
            Button("取消", role: .cancel) {}
            Button("立即清理", role: .destructive) {
                let freed = CampusTempCacheManager.clear()
                let freedText = CampusTempCacheManager.formatBytes(freed)
                tempCacheSizeText = CampusTempCacheManager.formatBytes(CampusTempCacheManager.totalBytes())
                cacheNoticeText = freed > 0 ? "已清理 \(freedText) 临时缓存" : "当前没有可清理的临时缓存"
            }
        } message: {
            Text("仅清理教材图片、图书馆平面图、空闲教室及校历等可重新下载的临时缓存；已保存的电子成绩单、学辅资料、自建日程、收藏与登录状态将完整保留。")
        }
        .alert("退出登录", isPresented: $showLogoutConfirm) {
            Button("取消", role: .cancel) {}
            Button("退出并清除登录信息", role: .destructive) {
                Task { await store.logout() }
            }
        } message: {
            Text("将清除本机保存的统一身份认证登录状态与缓存数据。")
        }
    }

    private func refreshCacheSize() {
        cacheNoticeText = nil
        tempCacheSizeText = CampusTempCacheManager.formatBytes(CampusTempCacheManager.totalBytes())
    }
}

private enum CampusTempCacheManager {
    private static let safeRelativePaths = [
        "jiaocai1",
        "library-plan-cache",
        "empty-room-cdn",
        "empty-room-direct-day",
        "live-rooms-cache",
        "school-calendar-v1.json",
        "school-calendar-images"
    ]

    private static var cachesRoot: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }

    static func totalBytes() -> Int64 {
        guard let root = cachesRoot else { return 0 }
        let fm = FileManager.default
        var total: Int64 = 0
        for rel in safeRelativePaths {
            let url = root.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let fileURL as URL in enumerator {
                        if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                           vals.isRegularFile == true,
                           let size = vals.fileSize {
                            total += Int64(size)
                        }
                    }
                }
            } else if let vals = try? url.resourceValues(forKeys: [.fileSizeKey]),
                      let size = vals.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    @discardableResult
    static func clear() -> Int64 {
        let before = totalBytes()
        guard let root = cachesRoot else { return 0 }
        let fm = FileManager.default
        for rel in safeRelativePaths {
            let url = root.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
        let after = totalBytes()
        return max(0, before - after)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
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

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("课表色板")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusInk)

                Picker("课表色板", selection: $theme.schedulePalette) {
                    ForEach(SchedulePaletteStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 6) {
                    ForEach(Array(theme.schedulePalette.colors.enumerated()), id: \.offset) { _, color in
                        Circle()
                            .fill(color)
                            .frame(maxWidth: .infinity)
                            .frame(height: 16)
                    }
                }
            }
        }
        .padding(16)
        .campusCard()
    }
}

private enum AppMetadata {
    static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4.44"
    }
}

private struct HomeAttendanceAlertBannerView: View {
    let banner: CampusAttendanceAlertBanner
    @ObservedObject var store: CampusStore

    var body: some View {
        let tint = banner.isPostStart ? Color.campusPink : Color.campusOrange
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bell.badge.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tint, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(tint)
                    Text(banner.detail + (banner.room.isEmpty ? "" : "（\(banner.room)）"))
                        .font(.caption)
                        .foregroundStyle(Color.campusInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.activeAttendanceBanner = nil
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.campusMuted)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭考勤提醒")
            }

            HStack(spacing: 10) {
                Button {
                    Task { await store.syncTodayAttendanceAndAlerts(force: true) }
                } label: {
                    Label("重新核验", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(tint.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)

                NavigationLink(destination: CampusAttendanceView(attendanceStore: store.attendance)) {
                    Text("查看考勤")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(tint, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer()
            }
        }
        .padding(14)
        .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(tint.opacity(0.38), lineWidth: 1))
    }
}

private struct HomeCourseAttendanceStrip: View {
    let course: Course
    @ObservedObject var attendance: CampusAttendanceStore
    @ObservedObject var reminders: CampusReminderStore
    let now: Date
    let onRefresh: () -> Void

    var body: some View {
        let state = attendance.checkInState(for: course, now: now)
        let visual = Self.style(for: state)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: visual.icon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(visual.badgeColor)
                    .frame(width: 22, height: 22)
                    .background(Color.white, in: Circle())

                VStack(alignment: .leading, spacing: 1) {
                    Text(visual.badgeText)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                    Text(visual.detailText)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.84))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if attendance.isSyncingToday {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.white)
                } else {
                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .frame(width: 26, height: 26)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("刷新本节考勤")
                }

                NavigationLink(destination: CampusAttendanceView(attendanceStore: attendance)) {
                    HStack(spacing: 2) {
                        Text("考勤")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.20), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if reminders.authorizationStatus == .notDetermined && reminders.settings.attendanceCheckInEnabled {
                Button {
                    Task {
                        _ = await reminders.requestAuthorizationIfNeeded()
                        onRefresh()
                    }
                } label: {
                    Label("点此开启课前 5 分钟 / 开课 3 分钟未考勤弹窗提醒", systemImage: "bell.badge")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(visual.borderColor, lineWidth: 1)
        )
    }

    private static func style(for state: CampusCourseCheckInState) -> (icon: String, badgeText: String, detailText: String, badgeColor: Color, borderColor: Color) {
        switch state {
        case .checkedIn(let badge, let detail, let status):
            let c: Color = status == .late ? .campusOrange : (status == .leave ? .campusBlue : .campusGreen)
            let sym = status == .leave ? "calendar.badge.checkmark" : "checkmark.circle.fill"
            return (sym, badge, detail, c, Color.campusGreen.opacity(0.55))
        case .absent(let detail):
            return ("xmark.circle.fill", "考勤异常 · 缺勤", detail, .campusPink, Color.campusPink.opacity(0.75))
        case .uncheckedUrgent(let badge, let detail):
            return ("exclamationmark.triangle.fill", badge, detail, .campusOrange, Color.campusOrange.opacity(0.85))
        case .uncheckedUpcoming(let detail):
            return ("clock.badge.questionmark", "本节待考勤", detail, .campusBlue, Color.white.opacity(0.18))
        case .syncing:
            return ("arrow.triangle.2.circlepath", "正在核验考勤…", "同步今日刷卡流水", .campusTeal, Color.white.opacity(0.18))
        case .unavailable(let detail):
            return ("person.badge.clock", "未同步今日考勤", detail, .campusMuted, Color.white.opacity(0.18))
        }
    }
}

private struct HomeVenueEntryStrip: View {
    let slot: VenueBookedSlot
    let onShowQR: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "qrcode")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(0.20), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text("场馆入场二维码 · \(slot.orderId)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                let sub = [slot.venueName, slot.areaName, slot.timeRangeText]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                Text(sub)
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.86))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onShowQR) {
                Text("出示入场码")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.campusTeal)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("出示体育场馆入场二维码")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.24), lineWidth: 1)
        )
    }
}

private struct HomeTodayVenueQuickCard: View {
    @ObservedObject var venue: CampusVenueStore
    let heroVenueOrderId: String?
    let onShowQR: (VenueEntryQRPayload) -> Void

    var body: some View {
        if let slot = venue.todayUpcomingEntrySlot, slot.orderId != heroVenueOrderId {
            HStack(spacing: 12) {
                Image(systemName: "sportscourt.fill")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(Color.campusTeal, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("今日场馆预约 · \(slot.timeRangeText)")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                        .lineLimit(1)
                    Text([slot.venueName, slot.areaName].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    onShowQR(VenueEntryQRPayload(slot: slot))
                } label: {
                    Label("入场码", systemImage: "qrcode")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.campusTeal, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .campusCard()
        }
    }
}

private struct HomeLiveActivityToggleRow: View {
    @ObservedObject var live: CampusLiveActivityStore
    let item: AgendaItem
    let nextItem: AgendaItem?
    let now: Date

    var body: some View {
        let isActive = (live.activeAgendaTitle == item.title && live.activeAgendaLocation == item.location)
        let isScheduled = (!isActive && live.scheduledAgendaTitle == item.title)
        let withinWindow: Bool = {
            guard let win = CampusLiveActivityStore.agendaWindowDates(for: item, now: now) else { return false }
            return CampusLiveActivityStore.isWithinAgendaLeadWindow(startDate: win.start, endDate: win.end, now: now)
        }()
        let labelText: String = {
            if isActive { return "灵动岛中" }
            if isScheduled, let start = live.scheduledAgendaStartDate {
                return "约 \(CampusLiveActivityStore.activationTimeText(for: start)) 上岛"
            }
            return withinWindow ? "上岛" : "30分前上岛"
        }()
        let iconName: String = {
            if isActive { return "dot.radiowaves.left.and.right" }
            if isScheduled { return "clock.badge.checkmark" }
            return "rectangle.topthird.inset.filled"
        }()

        Button {
            Task {
                if isActive {
                    await live.endAgendaActivities()
                } else if isScheduled {
                    live.cancelScheduledAgendaActivation()
                } else {
                    await live.startOrUpdateAgenda(item: item, nextItem: nextItem, now: now, isAuto: false)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: iconName)
                    .font(.caption2.weight(.bold))
                Text(labelText)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background((isActive || isScheduled) ? Color.white.opacity(0.28) : Color.white.opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isActive ? "结束灵动岛日程提醒" : (isScheduled ? "取消预约上岛" : "预约或立即上岛"))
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
                    Text("仙小帮")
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
                    Text("陪伴交大日常的校园助手，整合全局超级搜索与首页快捷服务定制、Siri 与快捷指令（含下一节课与场馆预约播报）、课表色板自定义、课表日程/体育场馆预约自动同步与入场二维码/节假日/智能提醒、灵动岛与锁屏实时活动（开场前 30 分钟自动上岛）、教务处原图校历、四校区离线地图与步行导航、学期学业报告、全校开课与培养方案、电子成绩单、课程考勤与人脸签到流水、教材与学辅资料库、离线文件中心、成绩分项与绩点模拟、智慧教室实时人数与空闲教室（支持常用教学楼收藏）、图书馆选座与体育场馆、思源学堂、校园卡自动同步/加餐券/消费洞察与干饭人账单、校车黄页、电脑扫码登录、评教体测、校园消息活动、西交 GPA 2048 及情绪舒缓空间。")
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

struct HomeServiceCardLabel: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 42, height: 42)
                .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.campusInk).lineLimit(1)
                Text(subtitle).font(.caption2).foregroundStyle(Color.campusMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .padding(14)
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
            HomeServiceCardLabel(title: title, subtitle: subtitle, icon: icon, color: color)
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
                Text("立即登录")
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
