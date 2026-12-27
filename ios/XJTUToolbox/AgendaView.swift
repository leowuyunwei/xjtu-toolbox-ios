import SwiftUI

struct AgendaView: View {
    @EnvironmentObject private var store: CampusStore
    @EnvironmentObject private var theme: ThemeStore
    @State private var viewMode: Int = 0
    @State private var selectedDate: Date = .now
    @State private var showCreateSheet = false
    @State private var editingEvent: CustomScheduleEvent?
    @State private var deletingEvent: CustomScheduleEvent?
    @State private var selectedCourse: Course?
    @State private var showVenueOrders = false
    @State private var entryQRTarget: VenueEntryQRPayload?

    private let weekdayShort = ["一", "二", "三", "四", "五", "六", "日"]

    private var campusCal: Calendar {
        ExamCountdown.campusCalendar
    }

    private var weekDaysForSelected: [Date] {
        let dayStart = campusCal.startOfDay(for: selectedDate)
        let wd = campusCal.component(.weekday, from: dayStart)
        let offsetFromMonday = (wd + 5) % 7
        guard let monday = campusCal.date(byAdding: .day, value: -offsetFromMonday, to: dayStart) else {
            return [dayStart]
        }
        var days: [Date] = []
        for idx in 0..<7 {
            if let d = campusCal.date(byAdding: .day, value: idx, to: monday) {
                days.append(d)
            }
        }
        return days
    }

    private var selectedDateItems: [AgendaItem] {
        store.agendaItems(on: selectedDate)
    }

    private var isSelectedToday: Bool {
        CampusStore.campusDateString(from: selectedDate) == CampusStore.campusDateString(from: .now)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("视图模式", selection: $viewMode) {
                    Text("按日日程").tag(0)
                    Text("近期总览").tag(1)
                }
                .pickerStyle(.segmented)

                if viewMode == 0 {
                    dayAgendaSection
                } else {
                    upcomingOverviewSection
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await store.refreshFromUserAction()
            await store.venue.refreshOrdersSilently(force: true)
        }
        .task {
            await store.refreshExamsIfNeeded()
            await store.holidays.loadIfNeeded()
            Task { await store.venue.refreshOrdersSilently(force: false) }
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("我的日程")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink(destination: CampusReminderSettingsView()) {
                    Image(systemName: store.reminders.settings.isEnabled ? "bell.badge.fill" : "bell")
                }
                .accessibilityLabel("智能日程提醒")
                Button {
                    showCreateSheet = true
                } label: {
                    Label("新建日程", systemImage: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            CustomEventEditorSheet(
                initialDate: selectedDate,
                existingEvent: nil,
                onSave: { event in store.addCustomEvent(event) },
                onDelete: nil
            )
        }
        .sheet(item: $editingEvent) { event in
            CustomEventEditorSheet(
                initialDate: ExamCountdown.parseDate(event.dateString) ?? selectedDate,
                existingEvent: event,
                onSave: { updated in store.updateCustomEvent(updated) },
                onDelete: { id in store.deleteCustomEvent(id: id) }
            )
        }
        .sheet(item: $selectedCourse) { course in
            CourseDetailSheet(course: course, scheduleChanges: store.scheduleChanges, lms: store.lms)
        }
        .navigationDestination(isPresented: $showVenueOrders) {
            CampusVenueView(venueStore: store.venue, initialTab: 1)
        }
        .sheet(item: $entryQRTarget) { payload in
            VenueEntryQRSheet(payload: payload, venueAPI: store.venue.api)
        }
        .alert("确认删除日程？", isPresented: Binding(
            get: { deletingEvent != nil },
            set: { if !$0 { deletingEvent = nil } }
        )) {
            Button("取消", role: .cancel) { deletingEvent = nil }
            Button("删除", role: .destructive) {
                if let target = deletingEvent {
                    store.deleteCustomEvent(id: target.id)
                }
                deletingEvent = nil
            }
        } message: {
            Text("删除「\(deletingEvent?.title ?? "")」后无法恢复。")
        }
    }

    // MARK: - Day View

    private var dayAgendaSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            daySummaryCard
            if let upcoming = store.upcomingExam,
               let examDate = ExamCountdown.examDate(for: upcoming.exam) {
                let isAlreadyOnExamDay = CampusStore.campusDateString(from: selectedDate) == CampusStore.campusDateString(from: examDate)
                if !isAlreadyOnExamDay {
                    Button {
                        selectedDate = examDate
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "pencil.and.list.clipboard")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.campusPink)
                                .frame(width: 28, height: 28)
                                .background(Color.campusPink.opacity(0.12), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text("最近考试 · \(upcoming.exam.courseName)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                                    .lineLimit(1)
                                Text("\(upcoming.exam.examDate.isEmpty ? CampusStore.campusDateString(from: examDate) : upcoming.exam.examDate) · \(upcoming.label)")
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                            }
                            Spacer()
                            Text("查看当日")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.campusPink)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.campusPink.opacity(0.75))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .campusCard()
                    }
                    .buttonStyle(.plain)
                }
            }
            weekStripCard
            dayTimelineList
        }
    }

    private var daySummaryCard: some View {
        let items = selectedDateItems
        var courseCount = 0
        var examCount = 0
        var customCount = 0
        var venueCount = 0
        for item in items {
            switch item.kind {
            case .course: courseCount += 1
            case .exam: examCount += 1
            case .custom: customCount += 1
            case .venue: venueCount += 1
            }
        }
        let weekLabel = store.teachingWeek(for: selectedDate).map { "第 \($0) 周" } ?? "非授课周"
        let holidayName = store.holidays.holidayName(for: selectedDate)
        let venueSuffix = venueCount > 0 ? " · 场馆 \(venueCount)" : ""

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.fullDateLabel(selectedDate))
                        .font(.title3.bold())
                        .foregroundStyle(Color.white)
                    HStack(spacing: 6) {
                        Text("\(weekLabel) · 课程 \(courseCount) · 考试 \(examCount) · 自建 \(customCount)\(venueSuffix)")
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.86))
                        if let holidayName {
                            Label(holidayName, systemImage: "sparkles")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.22), in: Capsule())
                        }
                    }
                }
                Spacer(minLength: 8)
                DatePicker(
                    "",
                    selection: $selectedDate,
                    displayedComponents: .date
                )
                .labelsHidden()
                .colorScheme(.dark)
                .tint(Color.white)
            }

            HStack(spacing: 10) {
                Button {
                    showCreateSheet = true
                } label: {
                    Label("新建自建日程", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.white, in: Capsule())
                }

                if !isSelectedToday {
                    Button {
                        selectedDate = .now
                    } label: {
                        Text("回到今天")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.20), in: Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            LinearGradient(
                colors: [Color.campusBlue, Color.campusTeal],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private var weekStripCard: some View {
        let selectedKey = CampusStore.campusDateString(from: selectedDate)
        let todayKey = CampusStore.campusDateString(from: .now)

        return VStack(spacing: 10) {
            HStack {
                Button {
                    if let prev = campusCal.date(byAdding: .day, value: -7, to: selectedDate) {
                        selectedDate = prev
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                        .padding(8)
                        .background(Color.campusCanvas, in: Circle())
                }
                Spacer()
                HStack(spacing: 10) {
                    legendDot(color: Color.campusBlue, label: "课程")
                    legendDot(color: Color.campusPink, label: "考试")
                    legendDot(color: Color.campusGreen, label: "自建")
                    legendDot(color: Color.campusTeal, label: "场馆")
                }
                Spacer()
                Button {
                    if let next = campusCal.date(byAdding: .day, value: 7, to: selectedDate) {
                        selectedDate = next
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                        .padding(8)
                        .background(Color.campusCanvas, in: Circle())
                }
            }

            HStack(spacing: 4) {
                ForEach(Array(weekDaysForSelected.enumerated()), id: \.offset) { idx, day in
                    let dayKey = CampusStore.campusDateString(from: day)
                    let isSelected = (dayKey == selectedKey)
                    let isToday = (dayKey == todayKey)
                    let indicators = store.agendaIndicators(on: day)
                    let dayNum = campusCal.component(.day, from: day)
                    let isHoliday = store.holidays.holidayName(for: day) != nil

                    Button {
                        selectedDate = day
                    } label: {
                        VStack(spacing: 5) {
                            HStack(spacing: 2) {
                                Text(weekdayShort[idx % 7])
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : (isHoliday ? Color.campusOrange : Color.campusMuted))
                                if isHoliday {
                                    Text("休")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(isSelected ? Color.white : Color.campusOrange)
                                }
                            }
                            Text("\(dayNum)")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(isSelected ? Color.white : (isToday ? Color.campusBlue : Color.campusInk))
                            HStack(spacing: 3) {
                                if indicators.hasCourse {
                                    Circle().fill(isSelected ? Color.white : Color.campusBlue).frame(width: 4, height: 4)
                                }
                                if indicators.hasExam {
                                    Circle().fill(isSelected ? Color.white : Color.campusPink).frame(width: 4, height: 4)
                                }
                                if indicators.hasCustom {
                                    Circle().fill(isSelected ? Color.white : Color.campusGreen).frame(width: 4, height: 4)
                                }
                                if indicators.hasVenue {
                                    Circle().fill(isSelected ? Color.white : Color.campusTeal).frame(width: 4, height: 4)
                                }
                            }
                            .frame(height: 5)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            isSelected
                                ? Color.campusBlue
                                : (isToday ? Color.campusBlue.opacity(0.09) : Color.clear),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .campusCard()
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.caption2).foregroundStyle(Color.campusMuted)
        }
    }

    @ViewBuilder
    private var dayTimelineList: some View {
        let items = selectedDateItems
        if items.isEmpty {
            VStack(spacing: 12) {
                EmptyState(
                    icon: "calendar.badge.plus",
                    title: "这一天暂时没有日程安排",
                    detail: store.isAuthenticated
                        ? "当天无排课和考试，可点击下方按钮添加自建日程。"
                        : "连接教务账号后会自动填入课程与考试，也可直接新建自建日程。"
                )
                Button {
                    showCreateSheet = true
                } label: {
                    Label("为这一天添加日程", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Color.campusBlue, in: Capsule())
                }
            }
            .frame(maxWidth: .infinity)
        } else {
            ForEach(items) { item in
                AgendaItemCard(
                    item: item,
                    onSelectCourse: { course in selectedCourse = course },
                    onEditCustom: { ev in editingEvent = ev },
                    onDeleteCustom: { ev in deletingEvent = ev },
                    onSelectVenue: { showVenueOrders = true },
                    onShowVenueQR: { slot in entryQRTarget = VenueEntryQRPayload(slot: slot) }
                )
            }
            .id(theme.schedulePalette)
        }
    }

    // MARK: - Upcoming Overview

    private var upcomingOverviewSection: some View {
        let groups = store.upcomingAgendaGroups(daysAhead: 14)
        let undatedExams = store.exams.filter { ExamCountdown.examDate(for: $0) == nil }
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                SectionTitle(
                    title: "近期日程总览",
                    subtitle: "自动汇总未来 14 天课程、全部待考科目与自建日程"
                )
                Spacer()
                Button {
                    showCreateSheet = true
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.campusBlue, in: Capsule())
                }
            }

            if groups.isEmpty && undatedExams.isEmpty {
                EmptyState(
                    icon: "calendar",
                    title: "近期暂无日程",
                    detail: "登录后会自动填入教务课程与考试，也可点击右上角「+」创建个人日程。"
                )
            } else {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(Self.relativeDayHeader(group.date))
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            if let wk = store.teachingWeek(for: group.date) {
                                Text("第 \(wk) 周")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.campusBlue)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.campusBlue.opacity(0.09), in: Capsule())
                            }
                            if let holidayName = store.holidays.holidayName(for: group.date) {
                                Text(holidayName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.campusOrange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.campusOrange.opacity(0.11), in: Capsule())
                            }
                            Spacer()
                            Text("\(group.items.count) 项")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                        .padding(.top, 4)

                        ForEach(group.items) { item in
                            AgendaItemCard(
                                item: item,
                                onSelectCourse: { course in selectedCourse = course },
                                onEditCustom: { ev in editingEvent = ev },
                                onDeleteCustom: { ev in deletingEvent = ev },
                                onSelectVenue: { showVenueOrders = true },
                                onShowVenueQR: { slot in entryQRTarget = VenueEntryQRPayload(slot: slot) }
                            )
                        }
                        .id(theme.schedulePalette)
                    }
                }

                if !undatedExams.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("待公布时间的考试")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                            Text("\(undatedExams.count) 场")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                        .padding(.top, 4)

                        ForEach(undatedExams) { exam in
                            AgendaItemCard(
                                item: AgendaItem(
                                    id: "undated-exam-\(exam.id)",
                                    title: exam.courseName,
                                    subtitle: exam.examTime.isEmpty ? "具体时间以教务通知为准" : exam.examTime,
                                    location: exam.location,
                                    timeRangeText: "待定",
                                    sortMinute: 0,
                                    endMinute: 1440,
                                    isAllDay: true,
                                    badgeLabel: "考试",
                                    accentColor: Color.campusPink,
                                    kind: .exam(exam)
                                ),
                                onSelectCourse: { _ in },
                                onEditCustom: { _ in },
                                onDeleteCustom: { _ in },
                                onSelectVenue: {}
                            )
                        }
                    }
                }
            }
        }
    }

    private static let fullDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = ExamCountdown.campusCalendar.timeZone
        formatter.dateFormat = "yyyy年M月d日 EEEE"
        return formatter
    }()

    private static let shortWeekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = ExamCountdown.campusCalendar.timeZone
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    private static func fullDateLabel(_ date: Date) -> String {
        fullDateFormatter.string(from: date)
    }

    private static func relativeDayHeader(_ date: Date) -> String {
        let cal = ExamCountdown.campusCalendar
        let today = cal.startOfDay(for: .now)
        let target = cal.startOfDay(for: date)
        let diff = cal.dateComponents([.day], from: today, to: target).day ?? 0
        let base = shortWeekdayFormatter.string(from: date)
        switch diff {
        case 0: return "今天 · \(base)"
        case 1: return "明天 · \(base)"
        case 2: return "后天 · \(base)"
        default: return base
        }
    }
}

private struct AgendaItemCard: View {
    let item: AgendaItem
    let onSelectCourse: (Course) -> Void
    let onEditCustom: (CustomScheduleEvent) -> Void
    let onDeleteCustom: (CustomScheduleEvent) -> Void
    let onSelectVenue: () -> Void
    var onShowVenueQR: (VenueBookedSlot) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 13) {
            VStack(spacing: 4) {
                Text(item.timeRangeText)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.campusInk)
                    .multilineTextAlignment(.center)
                Text(item.badgeLabel)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(item.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(item.accentColor.opacity(0.12), in: Capsule())
            }
            .frame(width: 78)

            RoundedRectangle(cornerRadius: 2)
                .fill(item.accentColor)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.headline)
                    .foregroundStyle(Color.campusInk)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(2)
                }
                if !item.location.isEmpty {
                    Label(item.location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                }
            }

            Spacer(minLength: 0)

            if case .custom(let ev) = item.kind {
                Menu {
                    Button {
                        onEditCustom(ev)
                    } label: {
                        Label("编辑日程", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        onDeleteCustom(ev)
                    } label: {
                        Label("删除日程", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(Color.campusMuted)
                        .padding(4)
                }
            } else if case .course = item.kind {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted.opacity(0.65))
            } else if case .venue(let slot) = item.kind {
                HStack(spacing: 8) {
                    if slot.canShowEntryQR {
                        Button {
                            onShowVenueQR(slot)
                        } label: {
                            Label("入场码", systemImage: "qrcode")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.campusTeal, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("出示\(slot.venueName)入场二维码")
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusMuted.opacity(0.65))
                }
            }
        }
        .padding(15)
        .campusCard()
        .contentShape(Rectangle())
        .onTapGesture {
            switch item.kind {
            case .custom(let ev):
                onEditCustom(ev)
            case .course(let course):
                onSelectCourse(course)
            case .venue:
                onSelectVenue()
            case .exam:
                break
            }
        }
    }
}

struct CustomEventEditorSheet: View {
    let initialDate: Date
    let existingEvent: CustomScheduleEvent?
    let onSave: (CustomScheduleEvent) -> Void
    let onDelete: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var date: Date
    @State private var isAllDay: Bool
    @State private var startTime: Date
    @State private var endTime: Date
    @State private var location: String
    @State private var notes: String
    @State private var colorTag: CustomEventColor
    @State private var showDeleteConfirm = false

    init(
        initialDate: Date,
        existingEvent: CustomScheduleEvent?,
        onSave: @escaping (CustomScheduleEvent) -> Void,
        onDelete: ((String) -> Void)?
    ) {
        self.initialDate = initialDate
        self.existingEvent = existingEvent
        self.onSave = onSave
        self.onDelete = onDelete

        let cal = ExamCountdown.campusCalendar
        let baseDate = existingEvent.flatMap { ExamCountdown.parseDate($0.dateString) } ?? initialDate
        let defaultStartMin = existingEvent?.startMinute ?? 9 * 60
        let defaultEndMin = existingEvent?.endMinute ?? 10 * 60

        _title = State(initialValue: existingEvent?.title ?? "")
        _date = State(initialValue: baseDate)
        _isAllDay = State(initialValue: existingEvent?.isAllDay ?? false)
        _startTime = State(initialValue: cal.date(bySettingHour: defaultStartMin / 60, minute: defaultStartMin % 60, second: 0, of: baseDate) ?? baseDate)
        _endTime = State(initialValue: cal.date(bySettingHour: defaultEndMin / 60, minute: defaultEndMin % 60, second: 0, of: baseDate) ?? baseDate)
        _location = State(initialValue: existingEvent?.location ?? "")
        _notes = State(initialValue: existingEvent?.notes ?? "")
        _colorTag = State(initialValue: existingEvent?.colorTag ?? .green)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("日程标题（如：组会、社团活动、自习计划）", text: $title)
                    TextField("地点（选填）", text: $location)
                }

                Section("时间安排") {
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                    Toggle("全天日程", isOn: $isAllDay)
                    if !isAllDay {
                        DatePicker("开始时间", selection: $startTime, displayedComponents: .hourAndMinute)
                            .onChange(of: startTime) { _, newStart in
                                if endTime < newStart {
                                    let cal = ExamCountdown.campusCalendar
                                    let dayEnd = cal.date(bySettingHour: 23, minute: 59, second: 0, of: newStart) ?? newStart
                                    endTime = min(dayEnd, newStart.addingTimeInterval(3600))
                                }
                            }
                        DatePicker("结束时间", selection: $endTime, displayedComponents: .hourAndMinute)
                            .onChange(of: endTime) { _, newEnd in
                                let cal = ExamCountdown.campusCalendar
                                let startMin = cal.component(.hour, from: startTime) * 60 + cal.component(.minute, from: startTime)
                                let endMin = cal.component(.hour, from: newEnd) * 60 + cal.component(.minute, from: newEnd)
                                if endMin < startMin {
                                    endTime = cal.date(bySettingHour: startMin / 60, minute: startMin % 60, second: 0, of: date) ?? startTime
                                }
                            }
                        Text(durationHintText)
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }
                }

                Section("标签颜色") {
                    HStack(spacing: 14) {
                        ForEach(CustomEventColor.allCases) { tag in
                            let selected = (colorTag == tag)
                            Button {
                                colorTag = tag
                            } label: {
                                Circle()
                                    .fill(tag.swiftUIColor)
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.campusInk, lineWidth: selected ? 2.5 : 0)
                                            .padding(-3)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("备注") {
                    TextField("补充说明（选填）", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                }

                if let existing = existingEvent, let onDelete {
                    Section {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            HStack {
                                Spacer()
                                Label("删除此日程", systemImage: "trash")
                                Spacer()
                            }
                        }
                    }
                    .alert("确认删除日程？", isPresented: $showDeleteConfirm) {
                        Button("取消", role: .cancel) {}
                        Button("删除", role: .destructive) {
                            onDelete(existing.id)
                            dismiss()
                        }
                    } message: {
                        Text("删除「\(existing.title)」后无法恢复。")
                    }
                }
            }
            .navigationTitle(existingEvent == nil ? "新建日程" : "编辑日程")
            .environment(\.timeZone, ExamCountdown.campusCalendar.timeZone)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveAndDismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
        }
    }

    private var durationHintText: String {
        let cal = ExamCountdown.campusCalendar
        let startMin = cal.component(.hour, from: startTime) * 60 + cal.component(.minute, from: startTime)
        let endMin = cal.component(.hour, from: endTime) * 60 + cal.component(.minute, from: endTime)
        let diff = max(0, endMin - startMin)
        if diff == 0 { return "开始与结束时间相同" }
        let hours = diff / 60
        let mins = diff % 60
        if hours > 0 && mins > 0 { return "时长 \(hours) 小时 \(mins) 分钟" }
        if hours > 0 { return "时长 \(hours) 小时" }
        return "时长 \(mins) 分钟"
    }

    private func saveAndDismiss() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        let cal = ExamCountdown.campusCalendar
        let startMin = cal.component(.hour, from: startTime) * 60 + cal.component(.minute, from: startTime)
        let rawEndMin = cal.component(.hour, from: endTime) * 60 + cal.component(.minute, from: endTime)
        let endMin = max(startMin, rawEndMin)

        let event = CustomScheduleEvent(
            id: existingEvent?.id ?? UUID().uuidString,
            title: trimmedTitle,
            dateString: CampusStore.campusDateString(from: date),
            isAllDay: isAllDay,
            startMinute: startMin,
            endMinute: endMin,
            location: location.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            colorTag: colorTag
        )
        onSave(event)
        dismiss()
    }
}
