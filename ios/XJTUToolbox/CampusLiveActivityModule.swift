import ActivityKit
import Foundation
import SwiftUI
import UIKit

// MARK: - Live Activity Controller (Dynamic Island & Lock Screen)

@MainActor
final class CampusLiveActivityStore: ObservableObject {
    private static let autoAgendaKey = "campus.liveActivity.autoAgenda.v1"
    private static let autoFocusKey = "campus.liveActivity.autoFocus.v1"
    private static let autoLibraryKey = "campus.liveActivity.autoLibrary.v1"

    @Published var autoSyncAgenda: Bool {
        didSet { UserDefaults.standard.set(autoSyncAgenda, forKey: Self.autoAgendaKey) }
    }
    @Published var autoSyncFocus: Bool {
        didSet { UserDefaults.standard.set(autoSyncFocus, forKey: Self.autoFocusKey) }
    }
    @Published var autoSyncLibrary: Bool {
        didSet { UserDefaults.standard.set(autoSyncLibrary, forKey: Self.autoLibraryKey) }
    }

    static let agendaLeadWindowSeconds: TimeInterval = 30 * 60

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "HH:mm"
        return f
    }()

    @Published private(set) var areActivitiesEnabled: Bool = false
    @Published private(set) var activeAgendaTitle: String?
    @Published private(set) var activeAgendaLocation: String?
    @Published private(set) var activeAgendaKind: String?
    @Published private(set) var scheduledAgendaTitle: String?
    @Published private(set) var scheduledAgendaStartDate: Date?
    @Published private(set) var activeFocusTitle: String?
    @Published private(set) var activeLibrarySeat: String?
    @Published private(set) var activeLibraryStatus: String?
    @Published var statusMessage: String?

    var scheduledAgendaActivationDate: Date? {
        scheduledAgendaStartDate?.addingTimeInterval(-Self.agendaLeadWindowSeconds)
    }

    var onAgendaDidExpire: (() -> Void)?
    var onAgendaActivationReady: (() -> Void)?
    private var agendaAutoEndTask: Task<Void, Never>?
    private var agendaActivationTask: Task<Void, Never>?
    private var focusAutoEndTask: Task<Void, Never>?
    private var isPruningExpired = false

    init() {
        autoSyncAgenda = UserDefaults.standard.object(forKey: Self.autoAgendaKey) as? Bool ?? false
        autoSyncFocus = UserDefaults.standard.object(forKey: Self.autoFocusKey) as? Bool ?? true
        autoSyncLibrary = UserDefaults.standard.object(forKey: Self.autoLibraryKey) as? Bool ?? false
        refreshState()
    }

    var activeCount: Int {
        Activity<CampusAgendaActivityAttributes>.activities.count
            + Activity<CampusFocusActivityAttributes>.activities.count
            + Activity<CampusLibraryActivityAttributes>.activities.count
    }

    static func pruneExpiredActivitiesGlobal(now: Date = .now) async {
        for activity in Activity<CampusAgendaActivityAttributes>.activities {
            if now >= activity.content.state.endDate {
                var finishedState = activity.content.state
                finishedState.phase = "finished"
                await activity.end(ActivityContent(state: finishedState, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
        for activity in Activity<CampusFocusActivityAttributes>.activities {
            if !activity.content.state.isPaused && now >= activity.content.state.endDate {
                await activity.end(ActivityContent(state: activity.content.state, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
    }

    func pruneExpiredActivities(now: Date = .now) async {
        guard !isPruningExpired else { return }
        isPruningExpired = true
        defer { isPruningExpired = false }
        await Self.pruneExpiredActivitiesGlobal(now: now)
        refreshState()
    }

    func refreshState() {
        let now = Date()
        areActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let hasExpiredAgenda = Activity<CampusAgendaActivityAttributes>.activities.contains {
            now >= $0.content.state.endDate
        }
        let hasExpiredFocus = Activity<CampusFocusActivityAttributes>.activities.contains {
            !$0.content.state.isPaused && now >= $0.content.state.endDate
        }
        if (hasExpiredAgenda || hasExpiredFocus) && !isPruningExpired {
            Task { @MainActor [weak self] in
                await self?.pruneExpiredActivities()
            }
        }

        if let agenda = Activity<CampusAgendaActivityAttributes>.activities.first(where: { now < $0.content.state.endDate }) {
            activeAgendaTitle = agenda.attributes.title
            activeAgendaLocation = agenda.attributes.location
            activeAgendaKind = agenda.attributes.kind
            if agendaAutoEndTask == nil {
                scheduleAgendaAutoEnd(at: agenda.content.state.endDate)
            }
        } else {
            activeAgendaTitle = nil
            activeAgendaLocation = nil
            activeAgendaKind = nil
        }

        if let focus = Activity<CampusFocusActivityAttributes>.activities.first(where: {
            $0.content.state.isPaused || now < $0.content.state.endDate
        }) {
            activeFocusTitle = focus.attributes.sessionTitle
            if !focus.content.state.isPaused && focusAutoEndTask == nil {
                scheduleFocusAutoEnd(at: focus.content.state.endDate, isPaused: false)
            }
        } else {
            activeFocusTitle = nil
        }

        if let lib = Activity<CampusLibraryActivityAttributes>.activities.first {
            activeLibrarySeat = lib.attributes.seatId
            activeLibraryStatus = lib.content.state.statusText
        } else {
            activeLibrarySeat = nil
            activeLibraryStatus = nil
        }
    }

    private func scheduleAgendaAutoEnd(at endDate: Date) {
        agendaAutoEndTask?.cancel()
        let deadline = endDate.addingTimeInterval(1.5)
        agendaAutoEndTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { break }
                let chunk = min(remaining, 3600.0)
                try? await Task.sleep(nanoseconds: UInt64(chunk * 1_000_000_000))
            }
            guard let self, !Task.isCancelled else { return }
            self.agendaAutoEndTask = nil
            await self.handleAgendaExpired()
        }
    }

    private func handleAgendaExpired() async {
        await Self.pruneExpiredActivitiesGlobal()
        refreshState()
        if autoSyncAgenda, let onAgendaDidExpire {
            onAgendaDidExpire()
        }
    }

    private func scheduleFocusAutoEnd(at endDate: Date, isPaused: Bool) {
        focusAutoEndTask?.cancel()
        focusAutoEndTask = nil
        guard !isPaused else { return }
        let deadline = endDate.addingTimeInterval(2.0)
        focusAutoEndTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { break }
                let chunk = min(remaining, 3600.0)
                try? await Task.sleep(nanoseconds: UInt64(chunk * 1_000_000_000))
            }
            guard let self, !Task.isCancelled else { return }
            self.focusAutoEndTask = nil
            await self.endFocusActivities()
        }
    }

    // MARK: - Agenda (Courses / Exams / Custom Events)

    static func agendaWindowDates(for item: AgendaItem, now: Date = .now) -> (start: Date, end: Date)? {
        guard !item.isAllDay else { return nil }
        let cal = ExamCountdown.campusCalendar
        let dayStart = cal.startOfDay(for: now)
        let sHour = max(0, min(23, item.sortMinute / 60))
        let sMin = max(0, min(59, item.sortMinute % 60))
        guard let startDate = cal.date(bySettingHour: sHour, minute: sMin, second: 0, of: dayStart),
              let rawEnd = cal.date(byAdding: .minute, value: max(item.sortMinute + 1, min(24 * 60, item.endMinute)), to: dayStart) else {
            return nil
        }
        return (startDate, max(startDate.addingTimeInterval(60), rawEnd))
    }

    static func isWithinAgendaLeadWindow(startDate: Date, endDate: Date, now: Date = .now) -> Bool {
        now < endDate && startDate.timeIntervalSince(now) <= agendaLeadWindowSeconds
    }

    static func activationTimeText(for startDate: Date) -> String {
        clockFormatter.string(from: startDate.addingTimeInterval(-agendaLeadWindowSeconds))
    }

    static func waitMessage(for title: String, startDate: Date, now: Date = .now) -> String {
        let totalMin = max(1, Int(ceil(startDate.timeIntervalSince(now) / 60.0)))
        let hours = totalMin / 60
        let mins = totalMin % 60
        let remainText: String
        if hours > 0 && mins > 0 {
            remainText = "\(hours) 小时 \(mins) 分钟"
        } else if hours > 0 {
            remainText = "\(hours) 小时"
        } else {
            remainText = "\(mins) 分钟"
        }
        let activateTime = activationTimeText(for: startDate)
        return "「\(title)」距开始还有 \(remainText)，已预约在 \(activateTime)（开场前 30 分钟）自动上岛。"
    }

    func cancelScheduledAgendaActivation() {
        agendaActivationTask?.cancel()
        agendaActivationTask = nil
        scheduledAgendaTitle = nil
        scheduledAgendaStartDate = nil
    }

    private func scheduleAgendaActivation(
        title: String,
        startDate: Date,
        fireAction: @escaping @MainActor () async -> Void
    ) {
        agendaActivationTask?.cancel()
        scheduledAgendaTitle = title
        scheduledAgendaStartDate = startDate
        let activateAt = startDate.addingTimeInterval(-Self.agendaLeadWindowSeconds)
        agendaActivationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let remaining = activateAt.timeIntervalSinceNow
                if remaining <= 0 { break }
                let chunk = min(remaining, 3600.0)
                try? await Task.sleep(nanoseconds: UInt64(chunk * 1_000_000_000))
            }
            guard let self, !Task.isCancelled else { return }
            self.agendaActivationTask = nil
            self.scheduledAgendaTitle = nil
            self.scheduledAgendaStartDate = nil
            await fireAction()
        }
    }

    private func endAgendaActivitiesOnly() async {
        agendaAutoEndTask?.cancel()
        agendaAutoEndTask = nil
        for activity in Activity<CampusAgendaActivityAttributes>.activities {
            var finalState = activity.content.state
            finalState.phase = "finished"
            await activity.end(ActivityContent(state: finalState, staleDate: nil), dismissalPolicy: .immediate)
        }
    }

    func startOrUpdateAgenda(item: AgendaItem, nextItem: AgendaItem?, now: Date = .now, isAuto: Bool = false) async {
        refreshState()
        guard areActivitiesEnabled else {
            if !isAuto {
                statusMessage = "请先在「系统设置 → 仙小帮 → 实时活动」中开启权限。"
            }
            return
        }
        guard !item.isAllDay else {
            if !isAuto {
                statusMessage = "全天日程不含起止时刻，暂不支持倒计时上岛。"
            }
            return
        }
        guard let window = Self.agendaWindowDates(for: item, now: now), now < window.end else {
            if isAuto {
                await endAgendaActivitiesOnly()
                refreshState()
            }
            return
        }
        let startDate = window.start
        let endDate = window.end

        if !Self.isWithinAgendaLeadWindow(startDate: startDate, endDate: endDate, now: now) {
            if isAuto {
                await endAgendaActivitiesOnly()
                scheduleAgendaActivation(title: item.title, startDate: startDate) { [weak self] in
                    self?.onAgendaActivationReady?()
                }
            } else {
                statusMessage = Self.waitMessage(for: item.title, startDate: startDate, now: now)
                scheduleAgendaActivation(title: item.title, startDate: startDate) { [weak self] in
                    guard let self else { return }
                    await self.startOrUpdateAgenda(item: item, nextItem: nextItem, now: Date(), isAuto: false)
                }
            }
            refreshState()
            return
        }

        cancelScheduledAgendaActivation()
        let phase = Self.phaseLabel(now: now, start: startDate, end: endDate)
        let (kind, accentKey) = Self.agendaKindAndAccent(for: item)

        let state = CampusAgendaActivityAttributes.ContentState(
            phase: phase,
            startDate: startDate,
            endDate: endDate,
            nextTitle: nextItem?.title,
            nextLocation: nextItem?.location
        )
        let attrs = CampusAgendaActivityAttributes(
            kind: kind,
            title: item.title,
            location: item.location,
            detailLine: item.subtitle,
            accentKey: accentKey
        )
        await applyAgenda(attrs: attrs, state: state, staleDate: endDate)
    }

    func startOrUpdateCourse(
        _ course: Course,
        termMonday: Date?,
        totalWeeks: Int,
        now: Date = .now
    ) async {
        refreshState()
        guard areActivitiesEnabled else {
            statusMessage = "请先在「系统设置 → 仙小帮 → 实时活动」中开启权限。"
            return
        }
        let cal = ExamCountdown.campusCalendar
        let todayStart = cal.startOfDay(for: now)
        let maxDays = 14
        let cappedWeeks = max(1, totalWeeks)

        for offset in 0..<maxDays {
            guard let candidateDay = cal.date(byAdding: .day, value: offset, to: todayStart) else { continue }
            let wd = (cal.component(.weekday, from: candidateDay) + 5) % 7 + 1
            guard wd == course.weekday else { continue }
            if let termMonday {
                let diffDays = cal.dateComponents([.day], from: termMonday, to: candidateDay).day ?? -1
                let wk = Int(floor(Double(diffDays) / 7.0)) + 1
                guard (1...cappedWeeks).contains(wk), course.isActive(in: wk) else { continue }
            }
            let summer = XjtuBellTime.isSummerTime(now: candidateDay)
            guard let startSlot = XjtuBellTime.slot(for: course.start, summer: summer),
                  let endSlot = XjtuBellTime.slot(for: max(course.start, course.end), summer: summer),
                  let startDate = cal.date(bySettingHour: startSlot.startHour, minute: startSlot.startMinute, second: 0, of: candidateDay),
                  let endDate = cal.date(bySettingHour: endSlot.endHour, minute: endSlot.endMinute, second: 0, of: candidateDay),
                  endDate > now else {
                continue
            }
            let safeEnd = max(startDate.addingTimeInterval(60), endDate)
            if !Self.isWithinAgendaLeadWindow(startDate: startDate, endDate: safeEnd, now: now) {
                statusMessage = Self.waitMessage(for: course.name, startDate: startDate, now: now)
                scheduleAgendaActivation(title: course.name, startDate: startDate) { [weak self] in
                    guard let self else { return }
                    await self.startOrUpdateCourse(course, termMonday: termMonday, totalWeeks: totalWeeks, now: Date())
                }
                refreshState()
                return
            }

            cancelScheduledAgendaActivation()
            let detail = [
                "第 \(course.start)-\(course.end) 节",
                course.teacher.isEmpty ? nil : course.teacher
            ].compactMap { $0 }.joined(separator: " · ")

            let attrs = CampusAgendaActivityAttributes(
                kind: "course",
                title: course.name,
                location: course.room,
                detailLine: detail,
                accentKey: "blue"
            )
            let state = CampusAgendaActivityAttributes.ContentState(
                phase: Self.phaseLabel(now: now, start: startDate, end: safeEnd),
                startDate: startDate,
                endDate: safeEnd,
                nextTitle: nil,
                nextLocation: nil
            )
            await applyAgenda(attrs: attrs, state: state, staleDate: safeEnd)
            statusMessage = "已将「\(course.name)」固定到灵动岛与锁屏。"
            return
        }
        statusMessage = "未来两周内未找到「\(course.name)」的排课时间。"
    }

    private func applyAgenda(
        attrs: CampusAgendaActivityAttributes,
        state: CampusAgendaActivityAttributes.ContentState,
        staleDate: Date
    ) async {
        let content = ActivityContent(state: state, staleDate: staleDate)
        let existing = Activity<CampusAgendaActivityAttributes>.activities
        if let first = existing.first,
           first.attributes.title == attrs.title,
           first.attributes.location == attrs.location,
           first.attributes.kind == attrs.kind {
            await first.update(content)
            for extra in existing.dropFirst() {
                await extra.end(content, dismissalPolicy: .immediate)
            }
            scheduleAgendaAutoEnd(at: state.endDate)
            refreshState()
            statusMessage = "已更新灵动岛日程：\(attrs.title)"
            return
        }
        for old in existing {
            await old.end(ActivityContent(state: old.content.state, staleDate: nil), dismissalPolicy: .immediate)
        }
        do {
            _ = try Activity.request(attributes: attrs, content: content, pushType: nil)
            scheduleAgendaAutoEnd(at: state.endDate)
            refreshState()
            statusMessage = "已固定到灵动岛：\(attrs.title)"
        } catch {
            statusMessage = "启动灵动岛失败：\(error.localizedDescription)"
        }
    }

    func endAgendaActivities() async {
        cancelScheduledAgendaActivation()
        await endAgendaActivitiesOnly()
        refreshState()
    }

    // MARK: - Focus / White Noise

    func startOrUpdateFocus(
        sessionTitle: String,
        totalSeconds: Int,
        startDate: Date,
        endDate: Date,
        isPaused: Bool,
        remainingSecondsWhenPaused: Int,
        soundLabel: String,
        soundIcon: String,
        force: Bool = false
    ) async {
        refreshState()
        guard force || autoSyncFocus else { return }
        guard areActivitiesEnabled else { return }
        let safeEnd = max(startDate.addingTimeInterval(1), endDate)
        let attrs = CampusFocusActivityAttributes(sessionTitle: sessionTitle, totalSeconds: max(1, totalSeconds))
        let state = CampusFocusActivityAttributes.ContentState(
            startDate: startDate,
            endDate: safeEnd,
            isPaused: isPaused,
            remainingSecondsWhenPaused: max(0, remainingSecondsWhenPaused),
            soundLabel: soundLabel,
            soundIcon: soundIcon
        )
        let content = ActivityContent(state: state, staleDate: isPaused ? nil : safeEnd)
        let existing = Activity<CampusFocusActivityAttributes>.activities
        if let first = existing.first, first.attributes.sessionTitle == sessionTitle {
            await first.update(content)
            for extra in existing.dropFirst() {
                await extra.end(content, dismissalPolicy: .immediate)
            }
            scheduleFocusAutoEnd(at: safeEnd, isPaused: isPaused)
            refreshState()
            return
        }
        for old in existing {
            await old.end(ActivityContent(state: old.content.state, staleDate: nil), dismissalPolicy: .immediate)
        }
        do {
            _ = try Activity.request(attributes: attrs, content: content, pushType: nil)
            scheduleFocusAutoEnd(at: safeEnd, isPaused: isPaused)
            refreshState()
        } catch {
            statusMessage = "启动专注灵动岛失败：\(error.localizedDescription)"
        }
    }

    func endFocusActivities() async {
        focusAutoEndTask?.cancel()
        focusAutoEndTask = nil
        for activity in Activity<CampusFocusActivityAttributes>.activities {
            await activity.end(ActivityContent(state: activity.content.state, staleDate: nil), dismissalPolicy: .immediate)
        }
        refreshState()
    }

    // MARK: - Library Seat Booking

    func startOrUpdateLibrary(booking: LibraryMyBooking, force: Bool = false) async {
        refreshState()
        guard force || autoSyncLibrary else { return }
        guard areActivitiesEnabled else {
            if force {
                statusMessage = "请先在「系统设置 → 仙小帮 → 实时活动」中开启权限。"
            }
            return
        }
        guard let seatId = booking.seatId?.trimmingCharacters(in: .whitespacesAndNewlines), !seatId.isEmpty else {
            return
        }
        let attrs = CampusLibraryActivityAttributes(
            seatId: seatId,
            area: booking.area ?? ""
        )
        let resolvedStatus = booking.statusText.flatMap { $0.isEmpty ? nil : $0 } ?? "已预约"
        let state = CampusLibraryActivityAttributes.ContentState(
            statusText: resolvedStatus,
            needsUrgentAction: booking.hasUrgentAction,
            updatedAt: Date()
        )
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(6 * 3600))
        let existing = Activity<CampusLibraryActivityAttributes>.activities
        if let first = existing.first, first.attributes.seatId == seatId {
            await first.update(content)
            for extra in existing.dropFirst() {
                await extra.end(content, dismissalPolicy: .immediate)
            }
            refreshState()
            if force { statusMessage = "已更新灵动岛座位：\(seatId)" }
            return
        }
        for old in existing {
            await old.end(ActivityContent(state: old.content.state, staleDate: nil), dismissalPolicy: .immediate)
        }
        do {
            _ = try Activity.request(attributes: attrs, content: content, pushType: nil)
            refreshState()
            if force { statusMessage = "已固定图书馆座位 \(seatId) 到灵动岛。" }
        } catch {
            if force { statusMessage = "启动图书馆灵动岛失败：\(error.localizedDescription)" }
        }
    }

    func endLibraryActivities() async {
        for activity in Activity<CampusLibraryActivityAttributes>.activities {
            await activity.end(ActivityContent(state: activity.content.state, staleDate: nil), dismissalPolicy: .immediate)
        }
        refreshState()
    }

    func endAllActivities() async {
        await endAgendaActivities()
        await endFocusActivities()
        await endLibraryActivities()
        statusMessage = "已结束全部灵动岛实时活动。"
    }

    // MARK: - Helpers

    private static func phaseLabel(now: Date, start: Date, end: Date) -> String {
        if now >= end { return "finished" }
        if now >= start { return "ongoing" }
        return "upcoming"
    }

    private static func agendaKindAndAccent(for item: AgendaItem) -> (kind: String, accentKey: String) {
        switch item.kind {
        case .course:
            return ("course", "blue")
        case .exam:
            return ("exam", "pink")
        case .custom(let ev):
            return ("custom", ev.colorTag.rawValue)
        case .venue:
            return ("venue", "teal")
        }
    }
}

// MARK: - Dynamic Island Control Center View

struct CampusDynamicIslandView: View {
    @EnvironmentObject private var store: CampusStore

    var body: some View {
        CampusDynamicIslandContent(store: store, live: store.liveActivity, library: store.library)
    }
}

private struct CampusDynamicIslandContent: View {
    @ObservedObject var store: CampusStore
    @ObservedObject var live: CampusLiveActivityStore
    @ObservedObject var library: LibraryStore

    var body: some View {
        let remainingToday = store.remainingAgendaItemsToday(now: .now).filter { !$0.isAllDay }
        let nextItem = remainingToday.first
        let afterItem = remainingToday.count > 1 ? remainingToday[1] : nil
        let nextWithinLeadWindow: Bool = {
            guard let nextItem, let win = CampusLiveActivityStore.agendaWindowDates(for: nextItem) else { return false }
            return CampusLiveActivityStore.isWithinAgendaLeadWindow(startDate: win.start, endDate: win.end)
        }()

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerStatusCard
                islandPreviewCapsule(nextItem: nextItem)

                if let msg = live.statusMessage {
                    InlineMessage(text: msg, icon: "info.circle.fill")
                }

                // 1. Agenda / Course Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("课程 / 考试 / 日程上岛", systemImage: "calendar.badge.clock")
                            .font(.headline)
                            .foregroundStyle(Color.campusInk)
                        Spacer()
                        if live.activeAgendaTitle != nil {
                            activeBadge("显示中", color: Color.campusBlue)
                        }
                    }

                    if let title = live.activeAgendaTitle {
                        Text("当前在岛：\(title)" + (live.activeAgendaLocation.map { $0.isEmpty ? "" : " · \($0)" } ?? ""))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.campusBlue)
                    } else if let schedTitle = live.scheduledAgendaTitle,
                              let schedStart = live.scheduledAgendaStartDate {
                        HStack(alignment: .center, spacing: 8) {
                            Text("已预约上岛：\(schedTitle) · 将于 \(CampusLiveActivityStore.activationTimeText(for: schedStart))（开场前 30 分钟）自动上岛")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.campusOrange)
                            Spacer(minLength: 4)
                            Button("取消预约") {
                                live.cancelScheduledAgendaActivation()
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.campusOrange)
                            .buttonStyle(.plain)
                        }
                    } else if let nextItem {
                        Text("今日下一项：\(nextItem.timeRangeText) · \(nextItem.title)")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    } else {
                        Text("今日暂无可上岛的定时日程，可在课程详情中手动预约任意课程。")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }

                    Toggle("开始前 30 分钟内自动同步今日日程上岛", isOn: $live.autoSyncAgenda)
                        .font(.subheadline)
                        .tint(Color.campusBlue)

                    HStack(spacing: 10) {
                        Button {
                            guard let nextItem else { return }
                            Task { await live.startOrUpdateAgenda(item: nextItem, nextItem: afterItem, isAuto: false) }
                        } label: {
                            let btnLabel: String = {
                                if live.activeAgendaTitle != nil { return "更新日程" }
                                return nextWithinLeadWindow ? "将下一项日程上岛" : "预约开场前 30 分钟上岛"
                            }()
                            Text(btnLabel)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(nextItem == nil ? Color.campusMuted.opacity(0.45) : Color.campusBlue, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(nextItem == nil || !live.areActivitiesEnabled)

                        if live.activeAgendaTitle != nil {
                            Button("结束") {
                                Task { await live.endAgendaActivities() }
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.campusPink)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.campusPink.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
                .campusCard()

                // 2. Focus / White Noise Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("白噪音与小憩专注倒计时", systemImage: "headphones")
                            .font(.headline)
                            .foregroundStyle(Color.campusInk)
                        Spacer()
                        if live.activeFocusTitle != nil {
                            activeBadge("显示中", color: Color.campusTeal)
                        }
                    }
                    Text(live.activeFocusTitle.map { "当前计时：\($0)" } ?? "开启白噪音与小憩计时后，将在灵动岛与锁屏实时倒数。")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                    Toggle("启动白噪音计时时自动上岛", isOn: $live.autoSyncFocus)
                        .font(.subheadline)
                        .tint(Color.campusTeal)
                    HStack(spacing: 10) {
                        NavigationLink(destination: MindfulFocusView()) {
                            Text("前往白噪音与小憩")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.campusTeal, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        if live.activeFocusTitle != nil {
                            Button("结束") {
                                Task { await live.endFocusActivities() }
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.campusPink)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.campusPink.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
                .campusCard()

                // 3. Library Seat Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("图书馆座位状态上岛", systemImage: "chair.lounge.fill")
                            .font(.headline)
                            .foregroundStyle(Color.campusInk)
                        Spacer()
                        if live.activeLibrarySeat != nil {
                            activeBadge("显示中", color: Color.campusGreen)
                        }
                    }
                    if let seat = live.activeLibrarySeat {
                        Text("当前在岛：座位 \(seat)" + (live.activeLibraryStatus.map { " · \($0)" } ?? ""))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.campusGreen)
                    } else if let booking = library.activeBooking, let seatId = booking.seatId {
                        Text("当前预约：座位 \(seatId) · \(booking.statusText ?? "已预约")")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    } else {
                        Text("当前暂无有效图书馆座位预约。")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    Toggle("刷新图书馆预约时自动同步灵动岛", isOn: $live.autoSyncLibrary)
                        .font(.subheadline)
                        .tint(Color.campusGreen)
                    HStack(spacing: 10) {
                        Button {
                            guard let booking = library.activeBooking else { return }
                            Task { await live.startOrUpdateLibrary(booking: booking, force: true) }
                        } label: {
                            Text(live.activeLibrarySeat == nil ? "将当前座位上岛" : "更新座位状态")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(library.activeBooking == nil ? Color.campusMuted.opacity(0.45) : Color.campusGreen, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(library.activeBooking == nil || !live.areActivitiesEnabled)

                        if live.activeLibrarySeat != nil {
                            Button("结束") {
                                Task { await live.endLibraryActivities() }
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.campusPink)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.campusPink.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
                .campusCard()

                if live.activeCount > 0 {
                    Button {
                        Task { await live.endAllActivities() }
                    } label: {
                        Label("一键结束全部灵动岛活动（\(live.activeCount)）", systemImage: "xmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusPink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.campusPink.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }

                Text("日程仅在开始前 30 分钟内或进行中上岛；更早操作会预约在开场前 30 分钟自动激活。前台到点立即结束（开启自动同步时自动衔接下一项）；若应用在后台，系统到达结束时刻会自动将灵动岛切换为「已结束」，下次打开应用或后台刷新时立即清除。由于 iOS 限制，无推送服务器时系统无法在完全休眠状态下强制移除实时活动卡片。")
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("灵动岛")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            live.refreshState()
        }
    }

    private var headerStatusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    live.areActivitiesEnabled ? "实时活动已就绪" : "系统实时活动已关闭",
                    systemImage: live.areActivitiesEnabled ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                Spacer()
                Text("活跃 \(live.activeCount) 项")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.20), in: Capsule())
            }
            Text("灵动岛与锁屏实时活动")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("无需后台服务器，全部由系统本地实时倒计时与进度驱动。")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.86))

            if !live.areActivitiesEnabled {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("前往系统设置开启实时活动", systemImage: "arrow.up.right.square")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.campusOrange)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            LinearGradient(
                colors: live.areActivitiesEnabled
                    ? [Color.campusBlue, Color.campusPurple]
                    : [Color.campusOrange, Color.campusPink],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private func islandPreviewCapsule(nextItem: AgendaItem?) -> some View {
        let previewTitle = live.activeAgendaTitle
            ?? live.activeFocusTitle
            ?? live.activeLibrarySeat.map { "座位 \($0)" }
            ?? nextItem?.title
            ?? "当前暂无活跃活动"
        let previewBadge = live.activeCount > 0 ? "实况显示中" : (nextItem != nil ? "待上岛" : "空闲")
        let previewIcon = live.activeAgendaTitle != nil ? "book.fill"
            : (live.activeFocusTitle != nil ? "headphones"
               : (live.activeLibrarySeat != nil ? "chair.lounge.fill" : "dot.radiowaves.left.and.right"))

        return HStack(spacing: 10) {
            Image(systemName: previewIcon)
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.campusTeal)
            Text(previewTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer()
            Text(previewBadge)
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.campusTeal)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(Color.black, in: Capsule())
        .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
    }

    private func activeBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }
}
