import SwiftUI

// MARK: - Global Campus Search Sheet (Wave 35)

struct CampusGlobalSearchSheet: View {
    @EnvironmentObject private var store: CampusStore
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var showPaySheet = false
    @State private var selectedCourse: Course?
    @State private var webTarget: GlobalSearchWebTarget?
    @FocusState private var isSearchFocused: Bool

    private let quickChips = ["课表", "空教室", "付款码", "校园卡", "考勤", "成绩", "校车", "地图", "图书馆", "思源"]

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var detectedURL: URL? {
        Self.detectURL(from: trimmedQuery)
    }

    private var matchedTools: [ToolEntry] {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return [] }
        return CampusToolCatalog.all.filter { entry in
            entry.title.lowercased().contains(q)
                || entry.subtitle.lowercased().contains(q)
                || entry.keywords.lowercased().contains(q)
        }
    }

    private var matchesPayCodeShortcut: Bool {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return false }
        if q.allSatisfy(\.isASCII) {
            guard q.count >= 2 else { return false }
            return ["pay", "barcode"].contains(where: { $0.hasPrefix(q) || q.contains($0) })
        }
        if q.count == 1 { return ["付", "码"].contains(q) }
        return ["付款码", "二维码", "条形码", "付钱", "刷饭卡"].contains(where: { $0.contains(q) || q.contains($0) })
    }

    private var matchesMealReportShortcut: Bool {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty, q.count >= 2 else { return false }
        return ["干饭人", "账单", "消费洞察", "吃啥", "食堂统计"].contains(where: { $0.contains(q) || q.contains($0) })
    }

    private var matchedVenueBookings: [VenueBookedSlot] {
        let q = trimmedQuery.lowercased()
        guard q.count >= 2 else { return [] }
        return Array(store.venue.activeBookedSlots.filter {
            $0.venueName.lowercased().contains(q)
                || $0.areaName.lowercased().contains(q)
                || $0.dateString.contains(q)
                || "场馆预约".contains(q)
        }.prefix(5))
    }

    private var matchedCourses: [Course] {
        let q = trimmedQuery.lowercased()
        guard q.count >= 1 else { return [] }
        var seen = Set<String>()
        var result: [Course] = []
        for c in store.courses {
            let hit = c.name.lowercased().contains(q)
                || c.teacher.lowercased().contains(q)
                || c.room.lowercased().contains(q)
                || c.courseCode.lowercased().contains(q)
            if hit && seen.insert("\(c.name)-\(c.weekday)-\(c.start)-\(c.room)").inserted {
                result.append(c)
            }
            if result.count >= 8 { break }
        }
        return result
    }

    private var matchedExams: [Exam] {
        let q = trimmedQuery.lowercased()
        guard q.count >= 1 else { return [] }
        return Array(store.exams.filter {
            $0.courseName.lowercased().contains(q) || $0.location.lowercased().contains(q)
        }.prefix(5))
    }

    private var matchedTodos: [LmsTodoItem] {
        let q = trimmedQuery.lowercased()
        guard q.count >= 1 else { return [] }
        return Array(store.lms.todos.filter {
            $0.title.lowercased().contains(q) || $0.courseName.lowercased().contains(q)
        }.prefix(5))
    }

    private var matchedCustomEvents: [CustomScheduleEvent] {
        let q = trimmedQuery.lowercased()
        guard q.count >= 1 else { return [] }
        return Array(store.customEvents.filter {
            $0.title.lowercased().contains(q) || $0.location.lowercased().contains(q) || $0.notes.lowercased().contains(q)
        }.prefix(5))
    }

    private var matchedGrades: [Grade] {
        let q = trimmedQuery.lowercased()
        guard q.count >= 1 else { return [] }
        return Array(store.grades.filter {
            $0.name.lowercased().contains(q) || $0.termCode.lowercased().contains(q)
        }.prefix(6))
    }

    private var matchedPlaces: [(campus: String, place: CampusPlace)] {
        let q = trimmedQuery.lowercased()
        guard q.count >= 2 else { return [] }
        var list: [(String, CampusPlace)] = []
        let aliasMatch = CampusMaps.find(query: trimmedQuery, campus: nil)
        if let aliasMatch {
            list.append((aliasMatch.region.campus, aliasMatch.place))
        }
        for region in CampusMaps.all {
            for place in region.places {
                if place.name.lowercased().contains(q) || place.kind.label.contains(q) {
                    if !list.contains(where: { $0.0 == region.campus && $0.1.id == place.id }) {
                        list.append((region.campus, place))
                    }
                }
                if list.count >= 8 { return list }
            }
        }
        return list
    }

    private var hasAnyResults: Bool {
        detectedURL != nil
            || matchesPayCodeShortcut
            || matchesMealReportShortcut
            || !matchedTools.isEmpty
            || !matchedCourses.isEmpty
            || !matchedExams.isEmpty
            || !matchedTodos.isEmpty
            || !matchedCustomEvents.isEmpty
            || !matchedVenueBookings.isEmpty
            || !matchedGrades.isEmpty
            || !matchedPlaces.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    searchFieldCard

                    if trimmedQuery.isEmpty {
                        quickSuggestionsSection
                    } else if !hasAnyResults {
                        EmptyState(
                            icon: "magnifyingglass",
                            title: "未找到与「\(trimmedQuery)」相关的结果",
                            detail: "可尝试搜索功能名、课程、教室、老师、成绩或四校区建筑，或直接输入校内网址。"
                        )
                    } else {
                        if let url = detectedURL {
                            urlActionSection(url: url)
                        }
                        if matchesPayCodeShortcut || matchesMealReportShortcut {
                            shortcutsSection
                        }
                        if !matchedTools.isEmpty {
                            toolsSection
                        }
                        if !matchedCourses.isEmpty {
                            coursesSection
                        }
                        if !matchedExams.isEmpty || !matchedTodos.isEmpty || !matchedCustomEvents.isEmpty || !matchedVenueBookings.isEmpty {
                            scheduleAndTodosSection
                        }
                        if !matchedPlaces.isEmpty {
                            placesSection
                        }
                        if !matchedGrades.isEmpty {
                            gradesSection
                        }
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("全局搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                isSearchFocused = true
            }
            .sheet(isPresented: $showPaySheet) {
                PaymentBarcodeSheet(card: store.card)
                    .environmentObject(store)
                    .environmentObject(theme)
            }
            .sheet(item: $selectedCourse) { course in
                CourseDetailSheet(
                    course: course,
                    scheduleChanges: store.scheduleChanges,
                    lms: store.lms
                )
                .environmentObject(store)
                .environmentObject(theme)
            }
            .sheet(item: $webTarget) { target in
                SharedSessionWebSheet(url: target.url, title: target.title)
            }
        }
    }

    private var searchFieldCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.campusBlue)
            TextField("搜索工具、课程、教室、成绩、建筑或网址…", text: $query)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .focused($isSearchFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.campusMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .campusCard()
    }

    private var quickSuggestionsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "大家都在搜", subtitle: "点击关键词一键直达功能或校园数据")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 8)], spacing: 8) {
                ForEach(quickChips, id: \.self) { chip in
                    Button {
                        query = chip
                    } label: {
                        Text(chip)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.campusSurface, in: Capsule())
                            .overlay(Capsule().stroke(Color.campusHairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            if store.isAuthenticated {
                SectionTitle(title: "常用快捷操作", subtitle: "少点两步，直达高频场景")
                HStack(spacing: 12) {
                    Button {
                        showPaySheet = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "barcode.viewfinder")
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.campusOrange, in: RoundedRectangle(cornerRadius: 10))
                            Text("校园卡付款码")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                        }
                        .padding(12)
                        .campusCard()
                    }
                    .buttonStyle(.plain)

                    NavigationLink(destination: CampusMapView()) {
                        HStack(spacing: 8) {
                            Image(systemName: "map.fill")
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.campusTeal, in: RoundedRectangle(cornerRadius: 10))
                            Text("四校区地图")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                        }
                        .padding(12)
                        .campusCard()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func urlActionSection(url: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "打开网址", subtitle: url.host ?? url.absoluteString)
            let vpnURL = URL(string: WebVPNCodec.toVpnURL(url.absoluteString))
            if let vpnURL, !WebVPNCodec.isWebVpnURL(url.absoluteString) {
                Button {
                    webTarget = GlobalSearchWebTarget(title: url.host ?? "WebVPN 网页", url: vpnURL)
                } label: {
                    searchRow(
                        icon: "network.badge.shield.half.filled",
                        color: Color.campusPurple,
                        title: "通过 WebVPN 打开",
                        subtitle: url.absoluteString
                    )
                }
                .buttonStyle(.plain)
            }
            Button {
                webTarget = GlobalSearchWebTarget(title: url.host ?? "网页预览", url: url)
            } label: {
                searchRow(
                    icon: "safari.fill",
                    color: Color.campusBlue,
                    title: "直接打开网址",
                    subtitle: url.absoluteString
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "高频快捷动作", subtitle: "一步直达")
            if matchesPayCodeShortcut {
                Button {
                    showPaySheet = true
                } label: {
                    searchRow(icon: "barcode.viewfinder", color: Color.campusOrange, title: "打开校园卡付款码", subtitle: "自动提亮屏幕 · 支持加餐券切换")
                }
                .buttonStyle(.plain)
            }
            if matchesMealReportShortcut {
                NavigationLink(destination: CampusCardAnalyticsView(card: store.card)) {
                    searchRow(icon: "chart.pie.fill", color: Color.campusOrange, title: "消费洞察与干饭人账单", subtitle: "类别占比 · 饮食画像 · 海报分享")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "校园工具", subtitle: "匹配 \(matchedTools.count) 项")
            ForEach(matchedTools.prefix(10)) { item in
                NavigationLink(destination: CampusToolCatalog.destinationView(for: item.destination, store: store)) {
                    searchRow(icon: item.icon, color: item.color, title: item.title, subtitle: item.subtitle)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var coursesSection: some View {
        let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "本学期课程", subtitle: "匹配 \(matchedCourses.count) 门")
            ForEach(matchedCourses) { course in
                Button {
                    selectedCourse = course
                } label: {
                    let wd = (1...7).contains(course.weekday) ? "周\(weekdays[course.weekday - 1])" : ""
                    let detail = [wd, course.timeRangeText, course.room, course.teacher].filter { !$0.isEmpty }.joined(separator: " · ")
                    searchRow(icon: "book.fill", color: course.color, title: course.name, subtitle: detail)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var scheduleAndTodosSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "考试 · 待办 · 日程 · 场馆", subtitle: "匹配 \(matchedExams.count + matchedTodos.count + matchedCustomEvents.count + matchedVenueBookings.count) 项")
            ForEach(matchedVenueBookings) { slot in
                NavigationLink(destination: CampusVenueView(venueStore: store.venue, initialTab: 1)) {
                    let sub = [slot.dateString, slot.timeRangeText, slot.areaName].filter { !$0.isEmpty }.joined(separator: " · ")
                    searchRow(icon: "sportscourt.fill", color: slot.isPendingPayment ? Color.campusOrange : Color.campusTeal, title: slot.venueName, subtitle: sub)
                }
                .buttonStyle(.plain)
            }
            ForEach(matchedExams) { exam in
                NavigationLink(destination: ExamScheduleView()) {
                    let sub = [exam.examDate, exam.examTime, exam.location].filter { !$0.isEmpty }.joined(separator: " · ")
                    searchRow(icon: "pencil.and.list.clipboard", color: Color.campusPink, title: exam.courseName, subtitle: sub)
                }
                .buttonStyle(.plain)
            }
            ForEach(matchedTodos) { todo in
                NavigationLink(destination: LmsView(lms: store.lms)) {
                    searchRow(icon: "book.pages.fill", color: Color.campusTeal, title: todo.title, subtitle: "\(todo.courseName) · \(todo.remainingText)")
                }
                .buttonStyle(.plain)
            }
            ForEach(matchedCustomEvents) { ev in
                NavigationLink(destination: AgendaView()) {
                    let sub = [ev.dateString, ev.timeRangeText, ev.location].filter { !$0.isEmpty }.joined(separator: " · ")
                    searchRow(icon: "calendar.badge.plus", color: ev.colorTag.swiftUIColor, title: ev.title, subtitle: sub)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var placesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "校园地图地点", subtitle: "匹配 \(matchedPlaces.count) 处")
            ForEach(matchedPlaces, id: \.place.id) { item in
                NavigationLink(destination: CampusMapView(initialQuery: item.place.name, initialCampus: item.campus)) {
                    searchRow(icon: item.place.kind.icon, color: item.place.kind.tint, title: item.place.name, subtitle: "\(item.campus) · \(item.place.kind.label)")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var gradesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "成绩记录", subtitle: "匹配 \(matchedGrades.count) 条")
            ForEach(matchedGrades) { g in
                NavigationLink(destination: GradeView()) {
                    searchRow(
                        icon: "graduationcap.fill",
                        color: Color.campusPurple,
                        title: g.name,
                        subtitle: "\(XjtuBellTime.displayTerm(g.termCode)) · 成绩 \(g.score) · 绩点 \(String(format: "%.1f", g.points))"
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func searchRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 36, height: 36)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.campusMuted.opacity(0.7))
        }
        .padding(12)
        .campusCard()
    }

    private static func detectURL(from raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }
        if text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://") {
            guard let u = URL(string: text), let host = u.host, !host.isEmpty else { return nil }
            return u
        }
        let hostPart = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        let pattern = #"^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}(:\d{1,5})?$"#
        if hostPart.range(of: pattern, options: .regularExpression) != nil {
            return URL(string: "https://\(text)")
        }
        return nil
    }
}

private struct GlobalSearchWebTarget: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
}
