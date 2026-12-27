import SwiftUI
import UIKit
import WebKit

// MARK: - 1. Exam Schedule & Countdown View (考试安排与倒计时)

private enum ExamPhaseFilter: String, CaseIterable, Identifiable {
    case all
    case upcoming
    case ended

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "全部"
        case .upcoming: "待考"
        case .ended: "已结束"
        }
    }
}

struct ExamScheduleView: View {
    @EnvironmentObject private var store: CampusStore
    @State private var phaseFilter: ExamPhaseFilter = .all
    @State private var exportedIcsFile: ExportedIcsFile?
    @State private var exportError: String?

    private var displayedExams: [Exam] {
        switch phaseFilter {
        case .all:
            return store.exams
        case .upcoming:
            return store.exams.filter { ExamCountdown.phase(of: $0) != .ended }
        case .ended:
            return store.exams.filter { ExamCountdown.phase(of: $0) == .ended }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let upcoming = store.upcomingExam {
                    ExamHeroCard(upcoming: upcoming)
                } else {
                    defaultExamHeader
                }

                HStack {
                    SectionTitle(
                        title: "本学期考试列表",
                        subtitle: store.termCode.map(XjtuBellTime.displayTerm) ?? "教务系统考试安排"
                    )
                    Spacer()
                    Button {
                        Task { await store.refreshFromUserAction() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isLoading)
                    .accessibilityLabel("刷新考试安排")
                }

                if store.isAuthenticated && !store.exams.isEmpty {
                    Picker("考试筛选", selection: $phaseFilter) {
                        ForEach(ExamPhaseFilter.allCases) { f in
                            Text(f.label).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if !store.isAuthenticated {
                    LoginPrompt(title: "连接教务系统查看考试安排", detail: "自动拉取考场、考试时间、座位号与倒计时。", target: .jwxt)
                } else {
                    if let examErr = store.examStatusMessage {
                        InlineMessage(text: examErr, icon: "exclamationmark.triangle.fill")
                    }
                    if store.isLoading && store.exams.isEmpty {
                        ProgressView("正在查询考试安排…").frame(maxWidth: .infinity).padding(24)
                    } else if store.exams.isEmpty {
                        EmptyState(
                            icon: "pencil.and.list.clipboard",
                            title: "暂无已发布的考试安排",
                            detail: "本学期考试场次公布后下拉刷新即可查看。"
                        )
                    } else if displayedExams.isEmpty {
                        EmptyState(
                            icon: "checkmark.circle",
                            title: phaseFilter == .upcoming ? "没有待考科目" : "暂无已结束考试",
                            detail: "可切换上方筛选查看其他考试记录。"
                        )
                    } else {
                        ForEach(displayedExams) { exam in
                            ExamRowCard(exam: exam)
                        }
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable { await store.refreshFromUserAction() }
        .task { await store.refreshExamsIfNeeded() }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("考试安排")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.isAuthenticated && !store.exams.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        exportExams()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出考试日历")
                }
            }
        }
        .sheet(item: $exportedIcsFile) { file in
            ActivityShareSheet(activityItems: [file.url])
        }
        .alert("无法导出日历", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("好", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
    }

    private func exportExams() {
        guard store.exams.contains(where: { ExamCountdown.examDate(for: $0) != nil }) else {
            exportError = "当前考试尚未公布具体日期，暂无法导出日历。"
            return
        }
        do {
            let url = try ScheduleICSExporter.exportURL(
                courses: [],
                exams: store.exams,
                termMonday: nil,
                termCode: store.termCode,
                totalWeeks: store.totalWeeks
            )
            exportedIcsFile = ExportedIcsFile(url: url)
        } catch {
            exportError = error.localizedDescription
        }
    }

    private var defaultExamHeader: some View {
        let hasUndated = store.exams.contains { ExamCountdown.examDate(for: $0) == nil }
        let titleText: String = {
            if store.exams.isEmpty { return "暂无待考科目" }
            if hasUndated { return "部分考试时间待公布" }
            return "本学期考试已全部结束"
        }()
        return VStack(alignment: .leading, spacing: 10) {
            Label("期末与课程考试", systemImage: "calendar.badge.clock")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            Text(titleText)
                .font(.title2.bold())
                .foregroundStyle(Color.white)
            Text("祝你考试顺利，从容发挥。")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.82))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(
            LinearGradient(colors: [Color.campusBlue, Color.campusTeal], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }
}

private struct ExamHeroCard: View {
    let upcoming: ExamCountdown.Upcoming

    var body: some View {
        let urgent = upcoming.daysLeft <= ExamCountdown.soonDays
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("最近一场考试", systemImage: "bell.badge.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.90))
                Spacer()
                Text(upcoming.label)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(urgent ? Color.campusOrange : Color.campusBlue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white, in: Capsule())
            }
            Text(upcoming.exam.courseName)
                .font(.title2.bold())
                .foregroundStyle(Color.white)
            HStack(spacing: 14) {
                Label(upcoming.exam.examDate.isEmpty ? "日期待定" : upcoming.exam.examDate, systemImage: "calendar")
                if !upcoming.exam.examTime.isEmpty {
                    Label(upcoming.exam.examTime, systemImage: "clock")
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.white.opacity(0.94))

            if !upcoming.exam.location.isEmpty || !upcoming.exam.seatNumber.isEmpty {
                HStack(spacing: 12) {
                    if !upcoming.exam.location.isEmpty {
                        Label(upcoming.exam.location, systemImage: "mappin.and.ellipse")
                    }
                    if !upcoming.exam.seatNumber.isEmpty {
                        Label("座位 \(upcoming.exam.seatNumber)", systemImage: "chair.fill")
                    }
                }
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.86))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(
            LinearGradient(
                colors: urgent
                    ? [Color.campusOrange, Color.campusPink]
                    : [Color.campusBlue, Color.campusPurple],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }
}

private struct ExamRowCard: View {
    let exam: Exam

    private var phase: ExamCountdown.Phase {
        ExamCountdown.phase(of: exam)
    }

    private var badgeInfo: (text: String, color: Color) {
        switch phase {
        case .today:
            return ("今天考试", Color.campusPink)
        case .soon:
            let d = ExamCountdown.daysUntil(exam) ?? 1
            return (d == 1 ? "明天就考" : "还有 \(d) 天", Color.campusOrange)
        case .later:
            let d = ExamCountdown.daysUntil(exam) ?? 0
            return ("还有 \(d) 天", Color.campusBlue)
        case .ended:
            return ("已结束", Color.campusMuted)
        case .undated:
            return ("时间待定", Color.campusPurple)
        }
    }

    var body: some View {
        let info = badgeInfo
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(exam.courseName)
                        .font(.headline)
                        .foregroundStyle(phase == .ended ? Color.campusMuted : Color.campusInk)
                    if !exam.courseCode.isEmpty {
                        Text(exam.courseCode)
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }
                }
                Spacer(minLength: 8)
                Text(info.text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(info.color)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(info.color.opacity(0.11), in: Capsule())
            }

            HStack(spacing: 14) {
                Label(exam.examDate.isEmpty ? "日期待定" : exam.examDate, systemImage: "calendar")
                if !exam.examTime.isEmpty {
                    Label(exam.examTime, systemImage: "clock")
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.campusInk.opacity(phase == .ended ? 0.6 : 0.88))

            if !exam.location.isEmpty || !exam.seatNumber.isEmpty {
                HStack(spacing: 14) {
                    if !exam.location.isEmpty {
                        Label(exam.location, systemImage: "building.2")
                    }
                    if !exam.seatNumber.isEmpty {
                        Label("座位号：\(exam.seatNumber)", systemImage: "number")
                    }
                }
                .font(.caption)
                .foregroundStyle(Color.campusMuted)
            }
        }
        .padding(16)
        .campusCard()
        .opacity(phase == .ended ? 0.72 : 1.0)
    }
}

// MARK: - 2. Empty Classroom Query View (空闲教室查询：CDN 全天快照 + 教务直连)

struct EmptyClassroomView: View {
    @EnvironmentObject private var store: CampusStore
    @ObservedObject var roomStore: EmptyRoomStore
    @ObservedObject private var favBuildings = CampusFavoriteBuildingsStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("查询模式", selection: $roomStore.mode) {
                    ForEach(EmptyRoomSourceMode.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: roomStore.mode) { _, newMode in
                    Task { await reloadRooms(for: newMode, force: false) }
                }

                switch roomStore.mode {
                case .live:
                    LiveRoomSectionView(liveStore: store.liveRoom)
                case .cdn:
                    cdnFilterPanel
                    cdnResultSection
                case .direct:
                    directFilterPanel
                    directResultSection
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await reloadRooms(for: roomStore.mode, force: true)
        }
        .task {
            roomStore.syncDateIfStale()
            if roomStore.mode == .live && store.isAuthenticated && store.liveRoom.snapshot == nil {
                await store.liveRoom.load(force: false)
            } else if roomStore.cdnRooms.isEmpty && roomStore.mode == .cdn {
                await roomStore.loadCdnRooms(using: store.api, isAuthenticated: store.isAuthenticated, force: false)
            }
        }
        .onChange(of: store.isAuthenticated) { _, authed in
            if authed {
                Task { await reloadRooms(for: roomStore.mode, force: false) }
            }
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("空闲教室")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func reloadRooms(for mode: EmptyRoomSourceMode, force: Bool) async {
        switch mode {
        case .live:
            guard store.isAuthenticated else { return }
            await store.liveRoom.load(force: force)
        case .cdn:
            await roomStore.loadCdnRooms(using: store.api, isAuthenticated: store.isAuthenticated, force: force)
        case .direct:
            guard store.isAuthenticated else { return }
            await roomStore.loadDirectRooms(using: store.api)
        }
    }

    private var cdnFilterPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                ForEach(roomStore.availableDates) { item in
                    let active = roomStore.selectedDate == item.value
                    Button {
                        roomStore.selectedDate = item.value
                        Task { await roomStore.loadCdnRooms(using: store.api, isAuthenticated: store.isAuthenticated, force: false) }
                    } label: {
                        Text(item.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(active ? Color.white : Color.campusInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(active ? Color.campusBlue : Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(EmptyRoomCatalog.campuses, id: \.self) { c in
                        let active = roomStore.selectedCampus == c
                        Button {
                            roomStore.selectCampus(c)
                            Task { await roomStore.loadCdnRooms(using: store.api, isAuthenticated: store.isAuthenticated, force: false) }
                        } label: {
                            Text(c)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(active ? Color.white : Color.campusInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(active ? Color.campusTeal : Color.campusCanvas, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    NavigationLink(destination: CampusMapView(initialQuery: roomStore.selectedBuilding, initialCampus: roomStore.selectedCampus)) {
                        Label("地图查看", systemImage: "map.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusTeal)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.campusTeal.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Button {
                        favBuildings.toggle(roomStore.selectedBuilding)
                    } label: {
                        let isFav = favBuildings.isFavorite(roomStore.selectedBuilding)
                        Image(systemName: isFav ? "star.fill" : "star")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isFav ? Color.campusOrange : Color.campusMuted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(isFav ? Color.campusOrange.opacity(0.14) : Color.campusCanvas, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(favBuildings.isFavorite(roomStore.selectedBuilding) ? "取消收藏\(roomStore.selectedBuilding)" : "收藏\(roomStore.selectedBuilding)")
                    ForEach(favBuildings.sorted(roomStore.buildingsForSelectedCampus), id: \.self) { b in
                        let active = roomStore.selectedBuilding == b
                        let starred = favBuildings.isFavorite(b)
                        Button {
                            roomStore.selectedBuilding = b
                            Task { await roomStore.loadCdnRooms(using: store.api, isAuthenticated: store.isAuthenticated, force: false) }
                        } label: {
                            HStack(spacing: 4) {
                                if starred {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color.campusOrange)
                                }
                                Text(b)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(active ? Color.campusBlue : Color.campusMuted)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(active ? Color.campusBlue.opacity(0.12) : Color.campusCanvas, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("自习节次筛选（多选）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                    Spacer()
                    Toggle("仅看全空", isOn: $roomStore.onlyShowFreeInSelectedSections)
                        .labelsHidden()
                        .tint(Color.campusGreen)
                    Text("仅看选中节次全空")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                    ForEach(1...11, id: \.self) { sec in
                        let active = roomStore.selectedSections.contains(sec)
                        Button {
                            roomStore.toggleSection(sec)
                        } label: {
                            Text("第\(sec)节")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(active ? Color.white : Color.campusInk)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(active ? Color.campusGreen : Color.campusCanvas, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .campusCard()
    }

    @ViewBuilder
    private var cdnResultSection: some View {
        HStack {
            SectionTitle(
                title: "\(roomStore.selectedBuilding) 教室状态",
                subtitle: "绿格空闲 · 灰格有课（共 \(roomStore.filteredCdnRooms.count) 间）"
            )
            Spacer()
            if roomStore.isLoading { ProgressView().controlSize(.small) }
        }

        if roomStore.requiresLoginForFullDay {
            LoginPrompt(
                title: "登录教务查看全天教室",
                detail: "登录后即可按教学楼查看全天 1–11 节空闲状态。",
                target: .jwxt
            )
        } else {
            if let err = roomStore.errorMessage {
                InlineMessage(text: err, icon: "info.circle.fill")
            }

            if roomStore.isLoading && roomStore.cdnRooms.isEmpty {
                let loadingText: String = {
                    if let p = roomStore.fullDayProgress {
                        return "正在查询 \(roomStore.selectedBuilding) 全天课表（\(p.done)/\(p.total)）…"
                    }
                    return "正在加载 \(roomStore.selectedBuilding) 教室状态…"
                }()
                ProgressView(loadingText).frame(maxWidth: .infinity).padding(24)
            } else if roomStore.filteredCdnRooms.isEmpty && roomStore.errorMessage == nil {
                EmptyState(
                    icon: "building.2",
                    title: "没有符合所选节次的空闲教室",
                    detail: "可减少选中的节次、切换相邻教学楼，或关闭「仅看选中节次全空」查看全楼状态。"
                )
            } else {
                ForEach(roomStore.filteredCdnRooms) { room in
                    CdnRoomCard(room: room, highlightedSections: roomStore.selectedSections)
                }
            }
        }
    }

    private var directFilterPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !store.isAuthenticated {
                LoginPrompt(title: "登录教务实时查询", detail: "按校区、教学楼与节次查看空闲教室。", target: .jwxt)
            } else {
                HStack {
                    ForEach(roomStore.availableDates) { item in
                        let active = roomStore.selectedDate == item.value
                        Button {
                            roomStore.selectedDate = item.value
                            Task { await roomStore.loadDirectRooms(using: store.api) }
                        } label: {
                            Text(item.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(active ? Color.white : Color.campusInk)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(active ? Color.campusBlue : Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if !roomStore.directCampuses.isEmpty {
                    HStack {
                        Text("校区").font(.caption.weight(.semibold)).foregroundStyle(Color.campusMuted)
                        Spacer()
                        Picker("校区", selection: $roomStore.selectedDirectCampusCode) {
                            ForEach(roomStore.directCampuses) { item in
                                Text(item.name).tag(item.code)
                            }
                        }
                    }
                }
                if !roomStore.directBuildings.isEmpty {
                    HStack {
                        Text("教学楼").font(.caption.weight(.semibold)).foregroundStyle(Color.campusMuted)
                        Spacer()
                        Picker("教学楼", selection: $roomStore.selectedDirectBuildingCode) {
                            ForEach(roomStore.directBuildings) { item in
                                Text(item.name).tag(item.code)
                            }
                        }
                    }
                }
                HStack {
                    Stepper("起始：第 \(roomStore.directStartSection) 节", value: $roomStore.directStartSection, in: 1...11)
                        .font(.caption.weight(.medium))
                        .onChange(of: roomStore.directStartSection) { _, newStart in
                            if roomStore.directEndSection < newStart {
                                roomStore.directEndSection = newStart
                            }
                        }
                }
                HStack {
                    Stepper("结束：第 \(roomStore.directEndSection) 节", value: $roomStore.directEndSection, in: 1...11)
                        .font(.caption.weight(.medium))
                        .onChange(of: roomStore.directEndSection) { _, newEnd in
                            if roomStore.directStartSection > newEnd {
                                roomStore.directStartSection = newEnd
                            }
                        }
                }
                Button {
                    Task { await roomStore.loadDirectRooms(using: store.api) }
                } label: {
                    HStack {
                        Image(systemName: "magnifyingglass")
                        Text("查询教务实时空教室")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(roomStore.isLoading)
            }
        }
        .padding(16)
        .campusCard()
        .task {
            if store.isAuthenticated && roomStore.directCampuses.isEmpty {
                await roomStore.loadDirectRooms(using: store.api)
            }
        }
    }

    @ViewBuilder
    private var directResultSection: some View {
        if store.isAuthenticated {
            HStack {
                SectionTitle(title: "教务直查结果", subtitle: "共 \(roomStore.directRooms.count) 间空闲教室")
                Spacer()
                if roomStore.isLoading { ProgressView().controlSize(.small) }
            }
            if let err = roomStore.errorMessage {
                InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
            } else if !roomStore.isLoading && roomStore.directRooms.isEmpty {
                EmptyState(icon: "building.2", title: "当前时段暂无空闲教室", detail: "可尝试调整校区、教学楼、日期或节次后重新查询。")
            }
            ForEach(roomStore.directRooms) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                        Text("\(row.buildingName) · \(row.roomType)")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    Spacer()
                    if row.capacity > 0 {
                        Text("\(row.capacity) 座")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusGreen)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.campusGreen.opacity(0.11), in: Capsule())
                    }
                }
                .padding(15)
                .campusCard()
            }
        }
    }
}

private struct CdnRoomCard: View {
    let room: EmptyRoomInfo
    let highlightedSections: Set<Int>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(room.name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.campusInk)
                Spacer()
                if room.seats > 0 {
                    Text("\(room.seats) 座")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.campusBlue.opacity(0.09), in: Capsule())
                }
                Text("全天余 \(room.freeSectionCount)/\(max(1, room.status.count)) 节")
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
            }

            HStack(spacing: 4) {
                ForEach(1...11, id: \.self) { sec in
                    let isFree = (sec - 1 < room.status.count) ? (room.status[sec - 1] == 0) : true
                    let isSelected = highlightedSections.contains(sec)
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(isFree ? Color.campusGreen : Color.campusMuted.opacity(0.25))
                            .frame(height: 18)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(isSelected ? Color.campusBlue : Color.clear, lineWidth: 1.5)
                            )
                        Text("\(sec)")
                            .font(.system(size: 9, weight: isSelected ? .bold : .regular))
                            .foregroundStyle(isSelected ? Color.campusBlue : Color.campusMuted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(15)
        .campusCard()
    }
}

// MARK: - 3. Siyuan LMS View (思源学堂：待交作业 DDL + 课程活动与公告)

struct LmsView: View {
    @EnvironmentObject private var store: CampusStore
    @ObservedObject var lms: LmsStore
    @State private var tabIndex = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                lmsHeroBanner

                Picker("栏目", selection: $tabIndex) {
                    Text("待办 DDL (\(lms.todos.count))").tag(0)
                    Text("我的课程 (\(lms.courses.count))").tag(1)
                }
                .pickerStyle(.segmented)

                if lms.isLoading && lms.todos.isEmpty && lms.courses.isEmpty {
                    ProgressView("正在同步思源学堂…").frame(maxWidth: .infinity).padding(24)
                } else if !lms.isAuthenticated && lms.todos.isEmpty && lms.courses.isEmpty {
                    LoginPrompt(
                        title: "登录思源学堂",
                        detail: "查看作业截止提醒、课程活动与公告。",
                        target: .lms
                    )
                } else if tabIndex == 0 {
                    if lms.isScanningDeadlines {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在扫描本学期课程作业与待办 DDL…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusTeal)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(Color.campusTeal.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    }
                    todosSection
                } else {
                    coursesSection
                }

                if let err = lms.errorMessage {
                    VStack(alignment: .leading, spacing: 10) {
                        InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                        if !lms.isAuthenticated {
                            Button {
                                store.loginRequest = .lms
                            } label: {
                                Text("打开思源学堂登录页")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(Color.campusBlue, in: Capsule())
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await lms.refreshAll()
        }
        .task {
            if !lms.isAuthenticated {
                await lms.refreshAll()
            }
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("思源学堂")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await lms.refreshAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(lms.isLoading)
                .accessibilityLabel("刷新思源学堂")
            }
        }
    }

    private var lmsHeroBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("思源学堂 LMS", systemImage: "book.pages.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                Spacer()
                if lms.isAuthenticated {
                    Text("已连接")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.campusTeal)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white, in: Capsule())
                }
            }
            Text(lms.isScanningDeadlines ? "正在汇总本学期待交任务…" : (lms.todos.isEmpty ? "当前没有待交作业" : "共有 \(lms.todos.count) 项待完成任务"))
                .font(.title2.bold())
                .foregroundStyle(Color.white)
            Text("作业截止提醒、课程资料与课程公告")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.84))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(
            LinearGradient(colors: [Color.campusTeal, Color.campusBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    @ViewBuilder
    private var todosSection: some View {
        if lms.todos.isEmpty {
            EmptyState(
                icon: "checkmark.seal.fill",
                title: "太棒了，近期没有未交作业或测试",
                detail: "老师发布新作业或在线测试后，下拉刷新即可同步截止提醒。"
            )
        } else {
            ForEach(lms.todos) { todo in
                NavigationLink(
                    destination: LmsCourseDetailView(
                        lms: lms,
                        courseId: todo.courseId,
                        courseTitle: todo.courseName,
                        initialHighlightActivityId: todo.activityId
                    )
                ) {
                    LmsTodoCard(todo: todo)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var coursesSection: some View {
        if lms.courses.isEmpty {
            EmptyState(
                icon: "books.vertical",
                title: "暂未读取到课程列表",
                detail: "下拉刷新或重新登录后查看。"
            )
        } else {
            ForEach(lms.courses) { course in
                NavigationLink(
                    destination: LmsCourseDetailView(
                        lms: lms,
                        courseId: course.id,
                        courseTitle: course.name,
                        initialHighlightActivityId: nil
                    )
                ) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(course.name)
                                .font(.headline)
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusMuted)
                        }
                        Text("\(course.semesterName) · \(course.instructorNames)")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                        if !course.departmentName.isEmpty {
                            Text(course.departmentName)
                                .font(.caption2)
                                .foregroundStyle(Color.campusBlue)
                        }
                    }
                    .padding(16)
                    .campusCard()
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct LmsTodoCard: View {
    let todo: LmsTodoItem

    var body: some View {
        let badgeColor = todo.isUrgent ? Color.campusOrange : Color.campusBlue
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(todo.typeLabel)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(badgeColor.opacity(0.11), in: Capsule())
                Text(todo.courseName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.campusMuted)
                    .lineLimit(1)
                Spacer()
                Text(todo.remainingText)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(todo.isUrgent ? Color.campusOrange : Color.campusTeal)
            }
            Text(todo.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.campusInk)
            Label("截止时间：\(todo.formattedDeadline)", systemImage: "clock")
                .font(.caption2)
                .foregroundStyle(Color.campusMuted)
        }
        .padding(16)
        .campusCard()
    }
}

struct LmsCourseDetailView: View {
    @ObservedObject var lms: LmsStore
    let courseId: Int
    let courseTitle: String
    let initialHighlightActivityId: Int?

    @State private var sectionIndex = 0
    @State private var activities: [LmsActivityItem] = []
    @State private var bulletins: [LmsBulletinItem] = []
    @State private var isLoading = true
    @State private var errorText: String?
    @State private var selectedActivity: LmsActivityItem?
    @State private var didApplyInitialHighlight = false
    @State private var previewFile: PreviewableLocalFile?
    @State private var downloadingUploadId: Int?
    @State private var downloadError: String?
    @State private var loadGeneration = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("课程内容", selection: $sectionIndex) {
                    Text("活动与作业 (\(activities.count))").tag(0)
                    Text("课程公告 (\(bulletins.count))").tag(1)
                }
                .pickerStyle(.segmented)

                if isLoading {
                    ProgressView("正在加载课程内容…").frame(maxWidth: .infinity).padding(28)
                } else if let errorText {
                    InlineMessage(text: errorText, icon: "exclamationmark.triangle.fill")
                } else if sectionIndex == 0 {
                    if activities.isEmpty {
                        EmptyState(icon: "tray", title: "暂无课程活动", detail: "任课教师尚未在该课程下发布作业、课件或录播活动。")
                    } else {
                        ForEach(activities) { act in
                            Button {
                                selectedActivity = act
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: act.typeIcon)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Color.campusBlue)
                                        .frame(width: 38, height: 38)
                                        .background(Color.campusBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(act.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color.campusInk)
                                            .multilineTextAlignment(.leading)
                                        HStack(spacing: 8) {
                                            Text(act.typeLabel)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color.campusTeal)
                                            if let due = act.dueFormatted {
                                                Text("截止 \(due)")
                                                    .font(.caption2)
                                                    .foregroundStyle(Color.campusMuted)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(Color.campusMuted)
                                }
                                .padding(14)
                                .campusCard()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    if bulletins.isEmpty {
                        EmptyState(icon: "megaphone", title: "暂无课程公告", detail: "教师发布的课程通知会显示在这里。")
                    } else {
                        ForEach(bulletins) { b in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(b.title)
                                    .font(.headline)
                                    .foregroundStyle(Color.campusInk)
                                Text("\(b.authorName) · \(b.createdAt)")
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                                if !b.contentText.isEmpty {
                                    Text(b.contentText)
                                        .font(.subheadline)
                                        .foregroundStyle(Color.campusInk.opacity(0.9))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if !b.uploads.isEmpty {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(b.uploads) { file in
                                            LmsUploadActionRow(
                                                upload: file,
                                                isDownloading: downloadingUploadId == file.id,
                                                isDownloadingMarked: false,
                                                onOpen: { Task { await downloadAndPreview(file) } },
                                                onOpenMarked: nil
                                            )
                                        }
                                    }
                                    .padding(.top, 4)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .campusCard()
                        }
                    }
                    if let downloadError {
                        InlineMessage(text: downloadError, icon: "exclamationmark.triangle.fill")
                    }
                }
            }
            .padding(20)
        }
        .sheet(item: $selectedActivity) { brief in
            LmsActivityDetailSheet(lms: lms, brief: brief)
        }
        .sheet(item: $previewFile) { item in
            QuickLookPreviewSheet(url: item.url)
                .ignoresSafeArea()
        }
        .task { await loadCourseData() }
        .safeRefreshable {
            await loadCourseData()
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle(courseTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func downloadAndPreview(_ upload: LmsUploadItem) async {
        guard downloadingUploadId == nil else { return }
        downloadingUploadId = upload.id
        downloadError = nil
        defer { downloadingUploadId = nil }
        do {
            let localURL = try await lms.api.downloadUploadFile(upload: upload)
            previewFile = PreviewableLocalFile(url: localURL, title: upload.name)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            downloadError = error.localizedDescription
        }
    }

    private func loadCourseData() async {
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorText = nil
        defer { if gen == loadGeneration { isLoading = false } }
        do {
            let acts = try await lms.api.fetchCourseActivities(courseId: courseId)
            guard gen == loadGeneration else { return }
            activities = acts
            if let buls = try? await lms.api.fetchCourseBulletins(courseId: courseId) {
                guard gen == loadGeneration else { return }
                bulletins = buls
            }
            if !didApplyInitialHighlight,
               let highlight = initialHighlightActivityId,
               selectedActivity == nil,
               let target = acts.first(where: { $0.id == highlight }) {
                didApplyInitialHighlight = true
                selectedActivity = target
            }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorText = error.localizedDescription
        }
    }
}

private struct LmsActivityDetailSheet: View {
    @ObservedObject var lms: LmsStore
    let brief: LmsActivityItem
    @Environment(\.dismiss) private var dismiss

    @State private var detail: LmsActivityItem?
    @State private var submissions: [LmsSubmissionSummary] = []
    @State private var replayVideos: [LmsReplayVideo] = []
    @State private var studentId: Int?
    @State private var isLoading = true
    @State private var isLoadingVideos = false
    @State private var errorText: String?
    @State private var downloadError: String?
    @State private var downloadingUploadId: Int?
    @State private var downloadingMarkedId: Int?
    @State private var previewFile: PreviewableLocalFile?
    @State private var h5Target: IdentifiableURL?
    @State private var mediaTarget: PlayableMediaItem?
    @State private var showForumSheet = false
    @State private var loadGeneration = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let current = detail ?? brief
                    VStack(alignment: .leading, spacing: 8) {
                        Text(current.typeLabel)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.campusBlue)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.campusBlue.opacity(0.10), in: Capsule())
                        Text(current.title)
                            .font(.title3.bold())
                            .foregroundStyle(Color.campusInk)
                        if let due = current.dueFormatted {
                            Label("截止时间：\(due)", systemImage: "clock.badge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(Color.campusOrange)
                        }
                        if current.type == "homework" {
                            Text(current.submitByGroup ? "小组作业 · 已交 \(current.userSubmitCount) 次" : "个人作业 · 已交 \(current.userSubmitCount) 次")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }

                        if current.type == "homework" && !current.isClosed,
                           let submitURL = LmsSubmissionUrlHelper.homeworkSubmissionURL(activity: current, studentId: studentId) {
                            Button {
                                h5Target = IdentifiableURL(url: submitURL)
                            } label: {
                                Label(current.userSubmitCount > 0 ? "修改 / 重新提交作业" : "去提交作业（支持选附件与正文）", systemImage: "square.and.arrow.up.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        } else if current.type == "exam",
                                  let examURL = LmsSubmissionUrlHelper.examURL(activity: current) {
                            Button {
                                h5Target = IdentifiableURL(url: examURL)
                            } label: {
                                Label("在内置网页中打开测试", systemImage: "pencil.and.list.clipboard")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        } else if current.type == "forum", let catId = current.forumCategoryId, catId > 0 {
                            Button {
                                showForumSheet = true
                            } label: {
                                Label("查看讨论区话题与回复", systemImage: "bubble.left.and.bubble.right.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .campusCard()

                    if isLoading {
                        ProgressView("正在读取活动详情…").frame(maxWidth: .infinity).padding(20)
                    } else if let errorText {
                        VStack(alignment: .leading, spacing: 8) {
                            InlineMessage(text: errorText, icon: "exclamationmark.triangle.fill")
                            Button("重新加载") {
                                Task { await reloadActivity() }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                        }
                    }

                    if let downloadError {
                        InlineMessage(text: downloadError, icon: "exclamationmark.triangle.fill")
                    }

                    if !current.liveStreams.isEmpty || !replayVideos.isEmpty || isLoadingVideos {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(current.type == "lecture_live" && !current.liveStreams.isEmpty ? "课堂直播与回放" : "课堂录像回放")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            if isLoadingVideos {
                                ProgressView("正在读取视频清晰度列表…").controlSize(.small)
                            }
                            ForEach(current.liveStreams) { stream in
                                if let streamURL = stream.url {
                                    Button {
                                        mediaTarget = PlayableMediaItem(title: "\(current.title) · \(stream.label)", url: streamURL)
                                    } label: {
                                        HStack {
                                            Label("观看直播：\(stream.label)", systemImage: "dot.radiowaves.left.and.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(Color.campusOrange)
                                            Spacer()
                                            Image(systemName: "play.circle.fill")
                                                .foregroundStyle(Color.campusOrange)
                                        }
                                        .padding(11)
                                        .background(Color.campusOrange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            ForEach(replayVideos) { video in
                                if let videoURL = video.preferredPlayURL {
                                    Button {
                                        mediaTarget = PlayableMediaItem(title: "\(current.title) · \(video.displayLabel)", url: videoURL)
                                    } label: {
                                        HStack {
                                            Label("观看回放：\(video.displayLabel)", systemImage: "play.rectangle.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(Color.campusBlue)
                                            Spacer()
                                            Image(systemName: "play.circle.fill")
                                                .foregroundStyle(Color.campusBlue)
                                        }
                                        .padding(11)
                                        .background(Color.campusBlue.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .campusCard()
                    }

                    if let desc = (detail ?? brief).descriptionText, !desc.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("内容说明")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Text(desc)
                                .font(.subheadline)
                                .foregroundStyle(Color.campusInk.opacity(0.9))
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .campusCard()
                    }

                    if let d = detail, (d.averageScore != nil || d.highestScore != nil || d.lowestScore != nil) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("班级成绩统计")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            HStack(spacing: 18) {
                                if let avg = d.averageScore { Text("均分 \(String(format: "%.1f", avg))") }
                                if let hi = d.highestScore { Text("最高 \(String(format: "%.1f", hi))") }
                                if let lo = d.lowestScore { Text("最低 \(String(format: "%.1f", lo))") }
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.campusBlue)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .campusCard()
                    }

                    if !submissions.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("我的提交与批改记录")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            ForEach(submissions) { sub in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(sub.statusLabel)
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(sub.isDraft ? Color.campusOrange : Color.campusGreen)
                                        if !sub.submitterName.isEmpty {
                                            Text("· \(sub.submitterName)")
                                                .font(.caption2)
                                                .foregroundStyle(Color.campusMuted)
                                        }
                                        Spacer()
                                        Text("得分：\(sub.scoreDisplay)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.campusInk)
                                    }
                                    if let at = sub.submittedAt {
                                        Text("提交于 \(at)")
                                            .font(.caption2)
                                            .foregroundStyle(Color.campusMuted)
                                    }
                                    if !sub.contentText.isEmpty {
                                        Text(sub.contentText)
                                            .font(.caption)
                                            .foregroundStyle(Color.campusInk.opacity(0.88))
                                            .padding(.top, 2)
                                    }
                                    if !sub.instructorComment.isEmpty {
                                        Text("教师评语：\(sub.instructorComment)")
                                            .font(.caption)
                                            .foregroundStyle(Color.campusBlue)
                                    }
                                    if !sub.uploads.isEmpty {
                                        ForEach(sub.uploads) { file in
                                            LmsUploadActionRow(
                                                upload: file,
                                                isDownloading: downloadingUploadId == file.id,
                                                isDownloadingMarked: downloadingMarkedId == file.id,
                                                onOpen: { Task { await downloadAndPreview(file, marked: false) } },
                                                onOpenMarked: file.attachmentUrl != nil ? {
                                                    Task { await downloadAndPreview(file, marked: true) }
                                                } : nil
                                            )
                                        }
                                    }
                                    if !sub.teacherUploads.isEmpty {
                                        Text("教师反馈附件")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Color.campusMuted)
                                            .padding(.top, 2)
                                        ForEach(sub.teacherUploads) { file in
                                            LmsUploadActionRow(
                                                upload: file,
                                                isDownloading: downloadingUploadId == file.id,
                                                isDownloadingMarked: false,
                                                onOpen: { Task { await downloadAndPreview(file, marked: false) } },
                                                onOpenMarked: nil
                                            )
                                        }
                                    }
                                }
                                .padding(12)
                                .background(Color.campusSurface, in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .campusCard()
                    }

                    if let uploads = detail?.uploads, !uploads.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("课件与附件 (\(uploads.count))")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            ForEach(uploads) { file in
                                LmsUploadActionRow(
                                    upload: file,
                                    isDownloading: downloadingUploadId == file.id,
                                    isDownloadingMarked: false,
                                    onOpen: { Task { await downloadAndPreview(file, marked: false) } },
                                    onOpenMarked: nil
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .campusCard()
                    }
                }
                .padding(20)
            }
            .sheet(item: $previewFile) { item in
                QuickLookPreviewSheet(url: item.url)
                    .ignoresSafeArea()
            }
            .sheet(item: $h5Target) { target in
                LmsH5WebSheet(
                    title: brief.type == "exam" ? "在线测试" : "提交作业",
                    url: target.url,
                    lms: lms
                ) {
                    await reloadActivity()
                    await lms.refreshTodosSilently()
                }
            }
            .sheet(item: $mediaTarget) { item in
                LmsMediaPlayerSheet(media: item)
                    .ignoresSafeArea()
            }
            .sheet(isPresented: $showForumSheet) {
                if let catId = (detail ?? brief).forumCategoryId {
                    LmsForumSheet(lms: lms, title: (detail ?? brief).title, categoryId: catId)
                }
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("活动详情")
            .navigationBarTitleDisplayMode(.inline)
            .safeRefreshable {
                await reloadActivity()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await reloadActivity()
            }
        }
    }

    private func reloadActivity() async {
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorText = nil
        defer {
            if gen == loadGeneration {
                isLoading = false
                isLoadingVideos = false
            }
        }
        do {
            let loaded = try await lms.api.fetchActivityDetail(activityId: brief.id, brief: brief)
            guard gen == loadGeneration else { return }
            detail = loaded.detail
            submissions = loaded.submissions
            if loaded.detail.type == "homework", !loaded.detail.isClosed {
                let sid = await lms.api.resolvedStudentId()
                guard gen == loadGeneration else { return }
                studentId = sid
            }
            if !loaded.detail.inlineReplayVideos.isEmpty {
                replayVideos = loaded.detail.inlineReplayVideos
            } else if let rc = loaded.detail.replayCode, !rc.isEmpty {
                isLoadingVideos = true
                let videos = (try? await lms.api.fetchReplayVideos(activityId: loaded.detail.id, replayCode: rc)) ?? []
                guard gen == loadGeneration else { return }
                replayVideos = videos
            }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorText = error.localizedDescription
        }
    }

    private func downloadAndPreview(_ upload: LmsUploadItem, marked: Bool) async {
        guard downloadingUploadId == nil && downloadingMarkedId == nil else { return }
        if marked { downloadingMarkedId = upload.id } else { downloadingUploadId = upload.id }
        downloadError = nil
        defer {
            if marked { downloadingMarkedId = nil } else { downloadingUploadId = nil }
        }
        do {
            let localURL = try await lms.api.downloadUploadFile(upload: upload, preferMarked: marked)
            previewFile = PreviewableLocalFile(url: localURL, title: upload.name)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            downloadError = error.localizedDescription
        }
    }
}

// MARK: - 4. Official School Calendar & Bell Schedule View (校历、节假日与作息时间表)

struct SchoolCalendarView: View {
    @ObservedObject var calendarStore: SchoolCalendarStore
    @State private var showBellSheet = false
    @State private var showCalendarImagesSheet = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let term = calendarStore.selectedTerm {
                    termProgressCard(term)
                }

                if !calendarStore.terms.isEmpty {
                    ScrollViewReader { termProxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(calendarStore.terms) { term in
                                    let active = calendarStore.selectedTerm?.id == term.id
                                    Button {
                                        calendarStore.selectedTermId = term.id
                                    } label: {
                                        Text(term.termName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(active ? Color.white : Color.campusInk)
                                            .padding(.horizontal, 13)
                                            .padding(.vertical, 8)
                                            .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .id(term.id)
                                }
                            }
                        }
                        .onAppear {
                            if let id = calendarStore.selectedTerm?.id {
                                termProxy.scrollTo(id, anchor: .center)
                            }
                        }
                        .onChange(of: calendarStore.selectedTermId) { _, target in
                            if !target.isEmpty {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    termProxy.scrollTo(target, anchor: .center)
                                }
                            }
                        }
                    }
                }

                Button {
                    showBellSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bell.and.waves.left.and.right.fill")
                            .foregroundStyle(Color.campusPurple)
                            .frame(width: 38, height: 38)
                            .background(Color.campusPurple.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("冬夏季课堂作息时间表")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Text(XjtuBellTime.isSummerTime() ? "当前执行：夏季作息（5月–9月）" : "当前执行：冬季作息（10月–次年4月）")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    .padding(15)
                    .campusCard()
                }
                .buttonStyle(.plain)

                Button {
                    showCalendarImagesSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .foregroundStyle(Color.campusBlue)
                            .frame(width: 38, height: 38)
                            .background(Color.campusBlue.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("教务处官方高清原图校历")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Text("查看、双指缩放与保存历年整学年官方校历图")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    .padding(15)
                    .campusCard()
                }
                .buttonStyle(.plain)

                if calendarStore.isLoading && calendarStore.terms.isEmpty {
                    ProgressView("正在同步学校官方校历…").frame(maxWidth: .infinity).padding(24)
                } else if let err = calendarStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                } else if let term = calendarStore.selectedTerm {
                    SectionTitle(title: "节假日与校历节点", subtitle: "\(term.startDate) 至 \(term.endDate)")
                    if term.events.isEmpty {
                        EmptyState(icon: "calendar", title: "该学期暂无单独节假日条目", detail: "寒暑假与考试周已计入上方学期起止范围。")
                    } else {
                        ForEach(term.events) { ev in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(ev.name)
                                        .font(.headline)
                                        .foregroundStyle(Color.campusInk)
                                    Spacer()
                                    Text("\(ev.days) 天")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(Color.campusGreen)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(Color.campusGreen.opacity(0.11), in: Capsule())
                                }
                                Text(ev.startDate == ev.endDate ? ev.startDate : "\(ev.startDate) 至 \(ev.endDate)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.campusBlue)
                                if !ev.remark.isEmpty {
                                    Text(ev.remark)
                                        .font(.caption)
                                        .foregroundStyle(Color.campusMuted)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .campusCard()
                        }
                    }
                }
            }
            .padding(20)
        }
        .sheet(isPresented: $showBellSheet) {
            BellScheduleSheet()
        }
        .sheet(isPresented: $showCalendarImagesSheet) {
            SchoolCalendarImageViewerSheet()
        }
        .task { await calendarStore.loadIfNeeded(force: false) }
        .safeRefreshable {
            await calendarStore.loadIfNeeded(force: true)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("校历与作息")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await calendarStore.loadIfNeeded(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(calendarStore.isLoading)
                .accessibilityLabel("刷新校历")
            }
        }
    }

    private func termProgressCard(_ term: SchoolCalendarTerm) -> some View {
        let pct = term.progress() ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            Text(term.termName)
                .font(.title2.bold())
                .foregroundStyle(Color.white)
            Text("起止日期：\(term.startDate) ~ \(term.endDate)")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.86))

            ProgressView(value: pct)
                .tint(Color.white)

            HStack {
                Text("共 \(term.totalWeeks) 教学周 · \(term.workDays) 个工作日")
                Spacer()
                Text("进度 \(Int((pct * 100).rounded()))%")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.white.opacity(0.92))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(
            LinearGradient(colors: [Color.campusGreen, Color.campusTeal], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }
}

private struct BellScheduleSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showSummer = XjtuBellTime.isSummerTime()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("季节", selection: $showSummer) {
                        Text("冬季（10月–4月）").tag(false)
                        Text("夏季（5月–9月）").tag(true)
                    }
                    .pickerStyle(.segmented)

                    ForEach(1...11, id: \.self) { sec in
                        if let slot = XjtuBellTime.slot(for: sec, summer: showSummer) {
                            HStack {
                                Text("第 \(sec) 节")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                                Spacer()
                                Text("\(slot.startText) – \(slot.endText)")
                                    .font(.subheadline.monospacedDigit().weight(.medium))
                                    .foregroundStyle(Color.campusBlue)
                            }
                            .padding(14)
                            .campusCard()
                        }
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("西安交大作息时间表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct ExportedCalendarImageFile: Identifiable {
    var id: String { url.absoluteString }
    let url: URL
}

struct SchoolCalendarImageViewerSheet: View {
    @StateObject private var imageStore = SchoolCalendarImageStore()
    @Environment(\.dismiss) private var dismiss

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var exportedFile: ExportedCalendarImageFile?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !imageStore.images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(imageStore.images) { item in
                                let active = imageStore.selectedImage?.url == item.url
                                Button {
                                    resetZoom()
                                    Task { await imageStore.selectImage(item) }
                                } label: {
                                    Text(item.label)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(active ? .white : Color.campusInk)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    Divider()
                }

                ZStack {
                    Color.campusCanvas.ignoresSafeArea()
                    if (imageStore.isLoadingList || imageStore.isLoadingImage) && imageStore.currentImageData == nil {
                        ProgressView("正在加载教务处校历原图…")
                    } else if let data = imageStore.currentImageData, let uiImage = UIImage(data: data) {
                        GeometryReader { geo in
                            Image(uiImage: uiImage)
                                .resizable()
                                .scaledToFit()
                                .frame(width: geo.size.width, height: geo.size.height)
                                .scaleEffect(scale)
                                .offset(offset)
                                .gesture(
                                    MagnificationGesture()
                                        .onChanged { value in
                                            let next = min(4.0, max(1.0, lastScale * value))
                                            scale = next
                                            if next <= 1.01 {
                                                offset = .zero
                                                lastOffset = .zero
                                            }
                                        }
                                        .onEnded { _ in
                                            lastScale = scale
                                            if scale <= 1.01 {
                                                resetZoom()
                                            } else {
                                                offset = clampedOffset(offset, in: geo.size, scale: scale)
                                                lastOffset = offset
                                            }
                                        }
                                )
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: 6)
                                        .onChanged { value in
                                            guard scale > 1.01 else { return }
                                            let proposed = CGSize(
                                                width: lastOffset.width + value.translation.width,
                                                height: lastOffset.height + value.translation.height
                                            )
                                            offset = clampedOffset(proposed, in: geo.size, scale: scale)
                                        }
                                        .onEnded { _ in
                                            lastOffset = offset
                                        }
                                )
                                .onTapGesture(count: 2) {
                                    withAnimation(.easeInOut(duration: 0.22)) {
                                        if scale > 1.1 {
                                            resetZoom()
                                        } else {
                                            scale = 2.5
                                            lastScale = 2.5
                                        }
                                    }
                                }
                        }
                        if scale > 1.05 {
                            VStack {
                                Spacer()
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) { resetZoom() }
                                } label: {
                                    Label("复位缩放", systemImage: "arrow.counterclockwise")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Color.black.opacity(0.65), in: Capsule())
                                }
                                .padding(.bottom, 16)
                            }
                        }
                    } else if let err = imageStore.errorMessage {
                        VStack(spacing: 12) {
                            InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                                .padding(.horizontal, 20)
                            Button("重试") {
                                Task { await imageStore.loadList(force: true) }
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Color.campusBlue, in: Capsule())
                        }
                    } else {
                        EmptyState(icon: "photo", title: "暂无校历原图", detail: "请点击右上角刷新重试。")
                            .padding(20)
                    }
                }
            }
            .navigationTitle(imageStore.selectedImage?.label ?? "教务处原图校历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let selected = imageStore.selectedImage, imageStore.currentImageData != nil {
                        Button {
                            if let url = imageStore.temporaryShareURL(for: selected) {
                                exportedFile = ExportedCalendarImageFile(url: url)
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("分享或保存校历原图")
                    }
                    Button {
                        resetZoom()
                        Task { await imageStore.loadList(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(imageStore.isLoadingList || imageStore.isLoadingImage)
                    .accessibilityLabel("刷新校历原图")
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $exportedFile) { file in
                ActivityShareSheet(activityItems: [file.url])
            }
            .task {
                await imageStore.loadList(force: false)
            }
        }
    }

    private func resetZoom() {
        scale = 1.0
        lastScale = 1.0
        offset = .zero
        lastOffset = .zero
    }

    private func clampedOffset(_ proposed: CGSize, in size: CGSize, scale: CGFloat) -> CGSize {
        let maxX = max(0, (size.width * (scale - 1)) / 2)
        let maxY = max(0, (size.height * (scale - 1)) / 2)
        return CGSize(
            width: min(maxX, max(-maxX, proposed.width)),
            height: min(maxY, max(-maxY, proposed.height))
        )
    }
}

// MARK: - 5. WebVPN URL Converter & Off-Campus Portal (校外 WebVPN 链接转换与直达)

private struct WebVPNPresetSite: Identifiable {
    var id: String { url }
    let name: String
    let url: String
}

struct WebVPNToolView: View {
    @State private var inputText: String = ""
    @State private var copiedHint = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var previewURL: IdentifiableURL?

    private let presets: [WebVPNPresetSite] = [
        WebVPNPresetSite(name: "教务系统 (JWXT)", url: "https://jwxt.xjtu.edu.cn/"),
        WebVPNPresetSite(name: "思源学堂 (LMS)", url: "https://lms.xjtu.edu.cn/"),
        WebVPNPresetSite(name: "图书馆座位预约", url: "http://rg.lib.xjtu.edu.cn:8086/seat/"),
        WebVPNPresetSite(name: "交大教材中心", url: "https://jiaocai.lib.xjtu.edu.cn/"),
        WebVPNPresetSite(name: "课程考勤系统", url: "https://kq.xjtu.edu.cn/"),
        WebVPNPresetSite(name: "研究生信息系统", url: "https://gs.xjtu.edu.cn/"),
        WebVPNPresetSite(name: "师生综合服务大厅", url: "https://one2020.xjtu.edu.cn/"),
        WebVPNPresetSite(name: "正版软件服务平台", url: "https://ms.xjtu.edu.cn/")
    ]

    private var convertedResult: (modeLabel: String, url: String)? {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if WebVPNCodec.isWebVpnURL(trimmed) {
            if let plain = WebVPNCodec.fromVpnURL(trimmed) {
                return ("还原为校内直连地址", plain)
            }
            return nil
        }
        let normalized = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        let vpn = WebVPNCodec.toVpnURL(normalized)
        guard vpn != normalized else { return nil }
        return ("转换为校外 WebVPN 地址", vpn)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("校外免客户端访问内网", systemImage: "network.badge.shield.half.filled")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                    Text("WebVPN 链接互转与内网直达")
                        .font(.title2.bold())
                        .foregroundStyle(Color.white)
                    Text("校内网址与校外 WebVPN 链接双向转换。")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.85))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
                .background(
                    LinearGradient(colors: [Color.campusPurple, Color.campusBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 24)
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text("输入校内网址或 WebVPN 链接")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                    HStack(spacing: 8) {
                        TextField("例如 http://rg.lib.xjtu.edu.cn:8086/seat/", text: $inputText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline)
                        if inputText.isEmpty {
                            Button("粘贴") {
                                if let pasted = UIPasteboard.general.string {
                                    inputText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.campusBlue.opacity(0.10), in: Capsule())
                        } else {
                            Button {
                                inputText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(Color.campusMuted)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清空网址")
                        }
                    }
                    .padding(12)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))

                    if !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && convertedResult == nil {
                        Text("请输入有效的校内网址（如 jwxt.xjtu.edu.cn）或 WebVPN 链接")
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }

                    if let res = convertedResult {
                        Divider()
                        Text(res.modeLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                        Text(res.url)
                            .font(.caption.monospaced())
                            .foregroundStyle(Color.campusInk)
                            .textSelection(.enabled)

                        HStack(spacing: 10) {
                            Button {
                                UIPasteboard.general.string = res.url
                                copiedHint = true
                                copyResetTask?.cancel()
                                copyResetTask = Task {
                                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                                    if !Task.isCancelled {
                                        copiedHint = false
                                    }
                                }
                            } label: {
                                Label(copiedHint ? "已复制" : "复制链接", systemImage: copiedHint ? "checkmark" : "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(Color.campusBlue, in: Capsule())
                            }
                            if let target = URL(string: res.url) {
                                Button {
                                    previewURL = IdentifiableURL(url: target)
                                } label: {
                                    Label("直接打开", systemImage: "safari")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.campusBlue)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 9)
                                        .background(Color.campusBlue.opacity(0.10), in: Capsule())
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .campusCard()
                .onChange(of: inputText) { _, _ in
                    copyResetTask?.cancel()
                    copyResetTask = nil
                    copiedHint = false
                }

                SectionTitle(title: "常用校内站点", subtitle: "校外一键访问")

                ForEach(presets) { item in
                    let vpnString = WebVPNCodec.toVpnURL(item.url)
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Text(item.url)
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                        Spacer()
                        Button("填入") {
                            inputText = item.url
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.campusCanvas, in: Capsule())

                        if let u = URL(string: vpnString) {
                            Button("WebVPN打开") {
                                previewURL = IdentifiableURL(url: u)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.campusBlue, in: Capsule())
                        }
                    }
                    .padding(14)
                    .campusCard()
                }
            }
            .padding(20)
        }
        .sheet(item: $previewURL) { item in
            SharedSessionWebSheet(url: item.url)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("WebVPN 工具")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }
}

private struct IdentifiableURL: Identifiable {
    var id: String { url.absoluteString }
    let url: URL
}

struct SharedSessionWebSheet: View {
    let url: URL
    var title: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var isPageLoading = true
    @State private var pageError: String?
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var navCommand = SharedWebNavCommand.none
    @State private var navTrigger = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isPageLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.campusBlue)
                }
                if let pageError {
                    InlineMessage(text: pageError, icon: "exclamationmark.triangle.fill")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                SimpleSharedWebView(
                    url: url,
                    navCommand: navCommand,
                    navTrigger: navTrigger,
                    onLoadingChanged: { isPageLoading = $0 },
                    onNavigationStateChanged: { back, fwd in
                        canGoBack = back
                        canGoForward = fwd
                    },
                    onError: { pageError = $0 }
                )
                .ignoresSafeArea(edges: .bottom)
            }
            .navigationTitle(title ?? url.host ?? "校园网页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        navCommand = .goBack
                        navTrigger += 1
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .disabled(!canGoBack)
                    .accessibilityLabel("后退")

                    Button {
                        navCommand = .goForward
                        navTrigger += 1
                    } label: {
                        Image(systemName: "chevron.forward")
                    }
                    .disabled(!canGoForward)
                    .accessibilityLabel("前进")

                    Button {
                        pageError = nil
                        navCommand = .reload
                        navTrigger += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("重新加载")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private enum SharedWebNavCommand {
    case none
    case goBack
    case goForward
    case reload
}

private struct SimpleSharedWebView: UIViewRepresentable {
    let url: URL
    let navCommand: SharedWebNavCommand
    let navTrigger: Int
    let onLoadingChanged: (Bool) -> Void
    let onNavigationStateChanged: (Bool, Bool) -> Void
    let onError: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        // Match CAS-bound User-Agent so opening links never invalidates the user's shared TGC session.
        wv.customUserAgent = CampusHTTPConstants.userAgent
        wv.allowsBackForwardNavigationGestures = true
        wv.navigationDelegate = context.coordinator
        context.coordinator.loadWithPersistedCookies(url: url, on: wv)
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.lastHandledTrigger != navTrigger else { return }
        context.coordinator.lastHandledTrigger = navTrigger
        switch navCommand {
        case .none:
            break
        case .goBack:
            if uiView.canGoBack { uiView.goBack() }
        case .goForward:
            if uiView.canGoForward { uiView.goForward() }
        case .reload:
            uiView.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private static let intranetOnlyHosts: Set<String> = [
            "kq.xjtu.edu.cn",
            "bk-kq.xjtu.edu.cn",
            "yjs-kq.xjtu.edu.cn",
            "iclassface.xjtu.edu.cn",
            "jiaocai.lib.xjtu.edu.cn",
            "jiaocai1.lib.xjtu.edu.cn",
            "rg.lib.xjtu.edu.cn",
            "202.117.17.144"
        ]

        var parent: SimpleSharedWebView
        var lastHandledTrigger = 0
        private var didFallbackToWebVPN = false
        private var didWarmGateway = false

        init(parent: SimpleSharedWebView) {
            self.parent = parent
        }

        private func isFallbackEligibleError(_ error: Error) -> Bool {
            let nsErr = error as NSError
            if nsErr.domain != NSURLErrorDomain { return false }
            let code = nsErr.code
            if (-1206 ... -1200).contains(code) { return true }
            return code == NSURLErrorTimedOut
                || code == NSURLErrorCannotFindHost
                || code == NSURLErrorCannotConnectToHost
                || code == NSURLErrorNetworkConnectionLost
                || code == NSURLErrorDNSLookupFailed
        }

        private func attemptWebVPNFallbackIfEligible(on webView: WKWebView, error: Error) -> Bool {
            guard !didFallbackToWebVPN, isFallbackEligibleError(error) else { return false }
            let failingURL = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
                ?? webView.url
                ?? parent.url
            let abs = failingURL.absoluteString
            guard let host = failingURL.host?.lowercased(),
                  SessionCookieVault.isCampusDomain(host),
                  !WebVPNCodec.isWebVpnURL(abs),
                  let vpnURL = URL(string: WebVPNCodec.toVpnURL(abs)) else {
                return false
            }
            didFallbackToWebVPN = true
            Task { @MainActor [weak self, weak webView] in
                _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
                guard let self, let webView else { return }
                self.loadWithPersistedCookies(url: vpnURL, on: webView)
            }
            return true
        }

        func loadWithPersistedCookies(url: URL, on webView: WKWebView) {
            let targetURL: URL
            if let host = url.host?.lowercased(),
               Self.intranetOnlyHosts.contains(host),
               !WebVPNCodec.isWebVpnURL(url.absoluteString),
               let vpnURL = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
                targetURL = vpnURL
                didFallbackToWebVPN = true
            } else {
                targetURL = url
            }
            if WebVPNCodec.isWebVpnURL(targetURL.absoluteString) && !didWarmGateway {
                didWarmGateway = true
                Task { @MainActor [weak self, weak webView] in
                    _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
                    guard let self, let webView else { return }
                    self.injectPersistedCookiesAndLoad(url: targetURL, on: webView)
                }
                return
            }
            injectPersistedCookiesAndLoad(url: targetURL, on: webView)
        }

        private func injectPersistedCookiesAndLoad(url: URL, on webView: WKWebView) {
            let saved = SessionCookieVault.load()
            let store = webView.configuration.websiteDataStore.httpCookieStore
            guard !saved.isEmpty else {
                webView.load(URLRequest(url: url))
                return
            }
            let group = DispatchGroup()
            for cookie in saved {
                group.enter()
                store.setCookie(cookie) { group.leave() }
            }
            group.notify(queue: .main) {
                webView.load(URLRequest(url: url))
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.onLoadingChanged(true)
            parent.onError(nil)
            parent.onNavigationStateChanged(webView.canGoBack, webView.canGoForward)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onLoadingChanged(false)
            parent.onNavigationStateChanged(webView.canGoBack, webView.canGoForward)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            if attemptWebVPNFallbackIfEligible(on: webView, error: error) { return }
            parent.onLoadingChanged(false)
            parent.onNavigationStateChanged(webView.canGoBack, webView.canGoForward)
            parent.onError("页面加载失败：\(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            if attemptWebVPNFallbackIfEligible(on: webView, error: error) { return }
            parent.onLoadingChanged(false)
            parent.onNavigationStateChanged(webView.canGoBack, webView.canGoForward)
            parent.onError("页面加载中断：\(error.localizedDescription)")
        }
    }
}
