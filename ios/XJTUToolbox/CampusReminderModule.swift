import Foundation
import SwiftUI
import UIKit
import UserNotifications

// MARK: - Smart Local Reminder Models & Settings

enum CampusReminderCategory: String, CaseIterable, Identifiable {
    case course = "课程"
    case exam = "考试"
    case lms = "思源待办"
    case custom = "自建日程"
    case venue = "场馆预约"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .course: return "book.fill"
        case .exam: return "pencil.and.list.clipboard"
        case .lms: return "doc.text.fill"
        case .custom: return "calendar.badge.plus"
        case .venue: return "sportscourt.fill"
        }
    }

    var tint: Color {
        switch self {
        case .course: return Color.campusBlue
        case .exam: return Color.campusPink
        case .lms: return Color.campusTeal
        case .custom: return Color.campusGreen
        case .venue: return Color.campusTeal
        }
    }
}

struct CampusReminderSettings: Codable, Equatable {
    var isEnabled: Bool = false
    var courseEnabled: Bool = true
    var courseLeadMinutes: Int = 15
    var examEnabled: Bool = true
    var lmsEnabled: Bool = true
    var customEventEnabled: Bool = true
    var venueEnabled: Bool = true
    var attendanceCheckInEnabled: Bool = true

    enum CodingKeys: String, CodingKey {
        case isEnabled
        case courseEnabled
        case courseLeadMinutes
        case examEnabled
        case lmsEnabled
        case customEventEnabled
        case venueEnabled
        case attendanceCheckInEnabled
    }

    init(
        isEnabled: Bool = false,
        courseEnabled: Bool = true,
        courseLeadMinutes: Int = 15,
        examEnabled: Bool = true,
        lmsEnabled: Bool = true,
        customEventEnabled: Bool = true,
        venueEnabled: Bool = true,
        attendanceCheckInEnabled: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.courseEnabled = courseEnabled
        self.courseLeadMinutes = courseLeadMinutes
        self.examEnabled = examEnabled
        self.lmsEnabled = lmsEnabled
        self.customEventEnabled = customEventEnabled
        self.venueEnabled = venueEnabled
        self.attendanceCheckInEnabled = attendanceCheckInEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        courseEnabled = try c.decodeIfPresent(Bool.self, forKey: .courseEnabled) ?? true
        courseLeadMinutes = try c.decodeIfPresent(Int.self, forKey: .courseLeadMinutes) ?? 15
        examEnabled = try c.decodeIfPresent(Bool.self, forKey: .examEnabled) ?? true
        lmsEnabled = try c.decodeIfPresent(Bool.self, forKey: .lmsEnabled) ?? true
        customEventEnabled = try c.decodeIfPresent(Bool.self, forKey: .customEventEnabled) ?? true
        venueEnabled = try c.decodeIfPresent(Bool.self, forKey: .venueEnabled) ?? true
        attendanceCheckInEnabled = try c.decodeIfPresent(Bool.self, forKey: .attendanceCheckInEnabled) ?? true
    }
}

struct CampusScheduledReminderPreview: Identifiable, Equatable {
    let id: String
    let category: CampusReminderCategory
    let title: String
    let body: String
    let fireDate: Date
}

// MARK: - Smart Reminder Store (`UNUserNotificationCenter`)

@MainActor
final class CampusReminderStore: ObservableObject {
    static let idPrefix = "cn.xjtu.toolbox.reminder."
    static let attendanceIdPrefix = "cn.xjtu.toolbox.attendance."
    private static let testNotificationId = "cn.xjtu.toolbox.reminder.test"
    private static let settingsKey = "campus.reminders.settings.v1"
    private static let maxScheduledCount = 56

    @Published var settings: CampusReminderSettings {
        didSet {
            saveSettings()
        }
    }
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var plannedReminders: [CampusScheduledReminderPreview] = []
    @Published private(set) var pendingSystemCount: Int = 0
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var isSyncing = false
    @Published var statusMessage: String?

    private var resyncGeneration = 0

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(CampusReminderSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = CampusReminderSettings()
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    var isAuthorizedForAlerts: Bool {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }

    var authorizationLabel: String {
        switch authorizationStatus {
        case .authorized: return "已开启通知权限"
        case .provisional: return "临时通知权限"
        case .ephemeral: return "应用片段通知权限"
        case .denied: return "通知权限已被关闭"
        case .notDetermined: return "尚未申请通知权限"
        @unknown default: return "状态未知"
        }
    }

    func refreshAuthorizationStatus() async {
        let center = UNUserNotificationCenter.current()
        let notifSettings = await center.notificationSettings()
        authorizationStatus = notifSettings.authorizationStatus
        let pending = await center.pendingNotificationRequests()
        let own = pending.filter { $0.identifier.hasPrefix(Self.idPrefix) && $0.identifier != Self.testNotificationId }
        pendingSystemCount = own.count
    }

    func requestAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let current = await center.notificationSettings()
        authorizationStatus = current.authorizationStatus
        if isAuthorizedForAlerts { return true }
        if current.authorizationStatus == .denied { return false }
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            let updated = await center.notificationSettings()
            authorizationStatus = updated.authorizationStatus
            return granted || isAuthorizedForAlerts
        } catch {
            statusMessage = "申请通知权限失败：\(error.localizedDescription)"
            return false
        }
    }

    func resync(
        courses: [Course],
        exams: [Exam],
        termMonday: Date?,
        totalWeeks: Int,
        lmsTodos: [LmsTodoItem],
        customEvents: [CustomScheduleEvent],
        venueBookings: [VenueBookedSlot] = []
    ) async {
        resyncGeneration += 1
        let gen = resyncGeneration
        isSyncing = true
        defer { if gen == resyncGeneration { isSyncing = false } }

        let center = UNUserNotificationCenter.current()
        let existing = await center.pendingNotificationRequests()
        guard gen == resyncGeneration else { return }
        let staleIds = existing
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.idPrefix) && $0 != Self.testNotificationId }
        if !staleIds.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: staleIds)
        }

        guard settings.isEnabled else {
            plannedReminders = []
            pendingSystemCount = 0
            lastSyncedAt = Date()
            return
        }

        let notifSettings = await center.notificationSettings()
        guard gen == resyncGeneration else { return }
        authorizationStatus = notifSettings.authorizationStatus
        guard isAuthorizedForAlerts else {
            plannedReminders = []
            pendingSystemCount = 0
            return
        }

        let now = Date()
        let earliestAllowed = now.addingTimeInterval(30)
        let cal = ExamCountdown.campusCalendar
        let todayStart = cal.startOfDay(for: now)
        let candidates = buildCandidates(
            now: now,
            todayStart: todayStart,
            cal: cal,
            courses: courses,
            exams: exams,
            termMonday: termMonday,
            totalWeeks: max(1, totalWeeks),
            lmsTodos: lmsTodos,
            customEvents: customEvents,
            venueBookings: venueBookings
        )
        .filter { $0.fireDate > earliestAllowed }
        .sorted { lhs, rhs in
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            return lhs.title < rhs.title
        }

        let selected = Array(candidates.prefix(Self.maxScheduledCount))
        var scheduledCount = 0
        for item in selected {
            guard gen == resyncGeneration else { return }
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default

            var comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.fireDate)
            comps.calendar = cal
            comps.timeZone = cal.timeZone
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let req = UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
            do {
                try await center.add(req)
                scheduledCount += 1
            } catch {
                // Continue scheduling remaining reminders
            }
        }

        guard gen == resyncGeneration else { return }
        plannedReminders = selected
        pendingSystemCount = scheduledCount
        lastSyncedAt = Date()
    }

    func sendTestNotification() async {
        statusMessage = nil
        let granted = await requestAuthorizationIfNeeded()
        guard granted else {
            statusMessage = "请在系统设置中开启通知权限后再试。"
            return
        }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.testNotificationId])
        let content = UNMutableNotificationContent()
        content.title = "仙小帮 · 提醒测试成功"
        content.body = "智能日程提醒已就绪，将在课前、考前及作业截止前为你轻声提醒。"
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        let req = UNNotificationRequest(identifier: Self.testNotificationId, content: content, trigger: trigger)
        do {
            try await center.add(req)
            statusMessage = "已安排 5 秒后的测试通知，可切到桌面或锁屏体验。"
        } catch {
            statusMessage = "发送测试通知失败：\(error.localizedDescription)"
        }
    }

    func clearAllReminders() async {
        resyncGeneration += 1
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter {
            $0.hasPrefix(Self.idPrefix) || $0.hasPrefix(Self.attendanceIdPrefix)
        }
        if !ids.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
        plannedReminders = []
        pendingSystemCount = 0
        lastSyncedAt = nil
    }

    func syncTodayAttendanceCheckInAlerts(
        coursesToday: [Course],
        isCheckedIn: (Course) -> Bool,
        now: Date = .now
    ) async {
        let center = UNUserNotificationCenter.current()
        let existing = await center.pendingNotificationRequests()
        let staleIds = existing.map(\.identifier).filter { $0.hasPrefix(Self.attendanceIdPrefix) }
        if !staleIds.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: staleIds)
        }

        let notifSettings = await center.notificationSettings()
        authorizationStatus = notifSettings.authorizationStatus
        guard settings.attendanceCheckInEnabled, isAuthorizedForAlerts else { return }

        let cal = ExamCountdown.campusCalendar
        let todayStart = cal.startOfDay(for: now)
        let summer = XjtuBellTime.isSummerTime(now: now)
        let dayKey = CampusStore.campusDateString(from: now)
        let earliest = now.addingTimeInterval(5)

        for course in coursesToday where !isCheckedIn(course) {
            guard let slot = XjtuBellTime.slot(for: course.start, summer: summer),
                  let startAt = cal.date(bySettingHour: slot.startHour, minute: slot.startMinute, second: 0, of: todayStart) else {
                continue
            }
            let loc = course.room.trimmingCharacters(in: .whitespacesAndNewlines)
            let locSuffix = loc.isEmpty ? "" : " · \(loc)"
            let hash = stableHash("att|\(dayKey)|\(course.id)")

            if let pre5 = cal.date(byAdding: .minute, value: -5, to: startAt), pre5 > earliest {
                let content = UNMutableNotificationContent()
                content.title = "课前考勤提醒 · \(course.name)"
                content.body = "距上课还有 5 分钟，尚未检测到考勤打卡\(locSuffix)"
                content.sound = .default
                var comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: pre5)
                comps.calendar = cal
                comps.timeZone = cal.timeZone
                let req = UNNotificationRequest(
                    identifier: "\(Self.attendanceIdPrefix)pre5.\(hash)",
                    content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                )
                try? await center.add(req)
            }

            if let post3 = cal.date(byAdding: .minute, value: 3, to: startAt), post3 > earliest {
                let content = UNMutableNotificationContent()
                content.title = "开课未考勤提醒 · \(course.name)"
                content.body = "已开课 3 分钟仍未检测到考勤记录，请尽快打卡\(locSuffix)"
                content.sound = .default
                var comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: post3)
                comps.calendar = cal
                comps.timeZone = cal.timeZone
                let req = UNNotificationRequest(
                    identifier: "\(Self.attendanceIdPrefix)post3.\(hash)",
                    content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                )
                try? await center.add(req)
            }
        }
    }

    func sendImmediateAttendanceAlert(course: Course, isPostStart: Bool) async {
        let center = UNUserNotificationCenter.current()
        let notifSettings = await center.notificationSettings()
        authorizationStatus = notifSettings.authorizationStatus
        guard settings.attendanceCheckInEnabled, isAuthorizedForAlerts else { return }

        let dayKey = CampusStore.campusDateString(from: .now)
        let tag = isPostStart ? "post3" : "pre5"
        let id = "\(Self.attendanceIdPrefix)now.\(tag).\(stableHash("\(dayKey)|\(course.id)"))"
        let loc = course.room.trimmingCharacters(in: .whitespacesAndNewlines)
        let locSuffix = loc.isEmpty ? "" : " · \(loc)"

        let content = UNMutableNotificationContent()
        content.title = isPostStart ? "开课未考勤提醒 · \(course.name)" : "课前考勤提醒 · \(course.name)"
        content.body = isPostStart
            ? "已开课 3 分钟仍未检测到考勤记录，请尽快打卡\(locSuffix)"
            : "距上课不足 5 分钟，尚未检测到考勤打卡\(locSuffix)"
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        try? await center.add(req)
    }

    private func buildCandidates(
        now: Date,
        todayStart: Date,
        cal: Calendar,
        courses: [Course],
        exams: [Exam],
        termMonday: Date?,
        totalWeeks: Int,
        lmsTodos: [LmsTodoItem],
        customEvents: [CustomScheduleEvent],
        venueBookings: [VenueBookedSlot]
    ) -> [CampusScheduledReminderPreview] {
        var list: [CampusScheduledReminderPreview] = []
        let horizon30 = cal.date(byAdding: .day, value: 30, to: todayStart) ?? now.addingTimeInterval(30 * 86_400)

        // 1. Next 7 days of scheduled courses
        if settings.courseEnabled, let termMonday, !courses.isEmpty {
            let lead = max(5, min(60, settings.courseLeadMinutes))
            for dayOffset in 0..<7 {
                guard let day = cal.date(byAdding: .day, value: dayOffset, to: todayStart) else { continue }
                let diffDays = cal.dateComponents([.day], from: termMonday, to: day).day ?? -1
                let week = Int(floor(Double(diffDays) / 7.0)) + 1
                guard (1...totalWeeks).contains(week) else { continue }
                let weekday = (cal.component(.weekday, from: day) + 5) % 7 + 1
                let summer = XjtuBellTime.isSummerTime(now: day)
                for course in courses where course.weekday == weekday && course.isActive(in: week) {
                    guard let slot = XjtuBellTime.slot(for: course.start, summer: summer),
                          let startAt = cal.date(bySettingHour: slot.startHour, minute: slot.startMinute, second: 0, of: day),
                          let fireAt = cal.date(byAdding: .minute, value: -lead, to: startAt) else {
                        continue
                    }
                    let loc = course.room.trimmingCharacters(in: .whitespacesAndNewlines)
                    let bodyParts = [
                        "\(lead) 分钟后上课（\(slot.startText)）",
                        loc.isEmpty ? nil : loc
                    ].compactMap { $0 }
                    let seed = stableHash("course|\(dayOffset)|\(course.id)")
                    list.append(CampusScheduledReminderPreview(
                        id: "\(Self.idPrefix)course.\(seed)",
                        category: .course,
                        title: course.name,
                        body: bodyParts.joined(separator: " · "),
                        fireDate: fireAt
                    ))
                }
            }
        }

        // 2. Next 30 days of exams (24h and 2h before)
        if settings.examEnabled {
            for exam in exams {
                guard let examDay = ExamCountdown.examDate(for: exam), examDay <= horizon30 else { continue }
                let startMin = ExamCountdown.startMinuteOfDay(for: exam) ?? (9 * 60)
                guard let examAt = cal.date(bySettingHour: startMin / 60, minute: startMin % 60, second: 0, of: examDay) else {
                    continue
                }
                let seatLoc = [
                    exam.location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : exam.location,
                    exam.seatNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "座位 \(exam.seatNumber)"
                ].compactMap { $0 }.joined(separator: " · ")
                let examHash = stableHash("exam|\(exam.id)")

                if let fire24 = cal.date(byAdding: .hour, value: -24, to: examAt) {
                    list.append(CampusScheduledReminderPreview(
                        id: "\(Self.idPrefix)exam24.\(examHash)",
                        category: .exam,
                        title: "明日考试：\(exam.courseName)",
                        body: seatLoc.isEmpty ? (exam.examTime.isEmpty ? "请提前确认考场与证件" : exam.examTime) : seatLoc,
                        fireDate: fire24
                    ))
                }
                if let fire2 = cal.date(byAdding: .hour, value: -2, to: examAt) {
                    list.append(CampusScheduledReminderPreview(
                        id: "\(Self.idPrefix)exam2.\(examHash)",
                        category: .exam,
                        title: "2 小时后开考：\(exam.courseName)",
                        body: seatLoc.isEmpty ? "请带上校园卡与必要文具" : seatLoc,
                        fireDate: fire2
                    ))
                }
            }
        }

        // 3. Next 30 days of LMS pending deadlines (24h and 3h before)
        if settings.lmsEnabled {
            for todo in lmsTodos {
                guard let due = todo.deadlineDate, due <= horizon30 else { continue }
                let todoHash = stableHash("lms|\(todo.id)")
                if let fire24 = cal.date(byAdding: .hour, value: -24, to: due) {
                    list.append(CampusScheduledReminderPreview(
                        id: "\(Self.idPrefix)lms24.\(todoHash)",
                        category: .lms,
                        title: "思源待办（剩 24 小时）：\(todo.title)",
                        body: "\(todo.courseName) · 截止 \(todo.formattedDeadline)",
                        fireDate: fire24
                    ))
                }
                if let fire3 = cal.date(byAdding: .hour, value: -3, to: due) {
                    list.append(CampusScheduledReminderPreview(
                        id: "\(Self.idPrefix)lms3.\(todoHash)",
                        category: .lms,
                        title: "思源待办（剩 3 小时）：\(todo.title)",
                        body: "\(todo.courseName) · 请记得及时提交",
                        fireDate: fire3
                    ))
                }
            }
        }

        // 4. Next 30 days of custom schedule events
        if settings.customEventEnabled {
            for ev in customEvents {
                guard let day = ExamCountdown.parseDate(ev.dateString), day <= horizon30 else { continue }
                let fireAt: Date?
                let bodyPrefix: String
                if ev.isAllDay {
                    fireAt = cal.date(bySettingHour: 8, minute: 30, second: 0, of: day)
                    bodyPrefix = "今日全天日程"
                } else {
                    let sh = max(0, min(23, ev.startMinute / 60))
                    let sm = max(0, min(59, ev.startMinute % 60))
                    if let startAt = cal.date(bySettingHour: sh, minute: sm, second: 0, of: day) {
                        fireAt = cal.date(byAdding: .minute, value: -15, to: startAt)
                    } else {
                        fireAt = nil
                    }
                    bodyPrefix = "15 分钟后开始（\(ev.timeRangeText)）"
                }
                guard let fireAt else { continue }
                let loc = ev.location.trimmingCharacters(in: .whitespacesAndNewlines)
                let body = loc.isEmpty ? bodyPrefix : "\(bodyPrefix) · \(loc)"
                let evHash = stableHash("custom|\(ev.id)")
                list.append(CampusScheduledReminderPreview(
                    id: "\(Self.idPrefix)custom.\(evHash)",
                    category: .custom,
                    title: ev.title,
                    body: body,
                    fireDate: fireAt
                ))
            }
        }

        // 5. Next 30 days of sports venue bookings (30 min before start)
        if settings.venueEnabled {
            for booking in venueBookings {
                guard let day = ExamCountdown.parseDate(booking.dateString), day <= horizon30 else { continue }
                let sh = max(0, min(23, booking.startMinute / 60))
                let sm = max(0, min(59, booking.startMinute % 60))
                guard let startAt = cal.date(bySettingHour: sh, minute: sm, second: 0, of: day),
                      let fireAt = cal.date(byAdding: .minute, value: -30, to: startAt) else {
                    continue
                }
                let areaSuffix = booking.areaName.isEmpty ? "" : " · \(booking.areaName)"
                let venueHash = stableHash("venue|\(booking.id)")
                list.append(CampusScheduledReminderPreview(
                    id: "\(Self.idPrefix)venue.\(venueHash)",
                    category: .venue,
                    title: "场馆预约：\(booking.venueName)",
                    body: "30 分钟后开始（\(booking.timeRangeText)）\(areaSuffix)",
                    fireDate: fireAt
                ))
            }
        }

        return list
    }

    private func stableHash(_ seed: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }
}

// MARK: - Reminder Settings View

struct CampusReminderSettingsView: View {
    @EnvironmentObject private var store: CampusStore
    private let leadOptions = [10, 15, 20, 30]

    var body: some View {
        CampusReminderSettingsContent(store: store, reminders: store.reminders, leadOptions: leadOptions)
    }
}

private struct CampusReminderSettingsContent: View {
    @ObservedObject var store: CampusStore
    @ObservedObject var reminders: CampusReminderStore
    let leadOptions: [Int]

    private static let previewDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                statusHeaderCard

                if let msg = reminders.statusMessage {
                    InlineMessage(text: msg, icon: "info.circle.fill")
                }

                VStack(alignment: .leading, spacing: 14) {
                    Toggle(isOn: Binding(
                        get: { reminders.settings.isEnabled },
                        set: { enabled in
                            Task { await handleMasterToggle(enabled) }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开启智能日程提醒")
                                .font(.headline)
                                .foregroundStyle(Color.campusInk)
                            Text("自动同步课前、考前、思源待办与自建日程通知")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                    .tint(Color.campusBlue)

                    if reminders.settings.isEnabled {
                        Divider()

                        Toggle("课前提醒", isOn: $reminders.settings.courseEnabled)
                            .tint(Color.campusBlue)

                        if reminders.settings.courseEnabled {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("提前通知时间（分钟）")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusMuted)
                                Picker("提前分钟", selection: $reminders.settings.courseLeadMinutes) {
                                    ForEach(leadOptions, id: \.self) { m in
                                        Text("\(m) 分钟").tag(m)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                        }

                        Divider()

                        Toggle(isOn: $reminders.settings.examEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("考试提醒")
                                Text("开考前 24 小时与前 2 小时提醒（含考场座位）")
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                            }
                        }
                        .tint(Color.campusPink)

                        Divider()

                        Toggle(isOn: $reminders.settings.lmsEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("思源学堂 DDL 提醒")
                                Text("未交作业与在线测试截止前 24 小时 / 3 小时提醒")
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                            }
                        }
                        .tint(Color.campusTeal)

                        Divider()

                        Toggle(isOn: $reminders.settings.customEventEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("自建日程提醒")
                                Text("定时日程提前 15 分钟，全天日程当日 08:30")
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                            }
                        }
                        .tint(Color.campusGreen)

                        Divider()

                        Toggle(isOn: $reminders.settings.venueEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("体育场馆预约提醒")
                                Text("开场前 30 分钟提醒（含场地与时段）")
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                            }
                        }
                        .tint(Color.campusTeal)
                    }
                }
                .padding(16)
                .campusCard()
                .onChange(of: reminders.settings) { _, _ in
                    store.resyncRemindersIfEnabled()
                }

                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { reminders.settings.attendanceCheckInEnabled },
                        set: { enabled in
                            Task {
                                if enabled {
                                    _ = await reminders.requestAuthorizationIfNeeded()
                                }
                                reminders.settings.attendanceCheckInEnabled = enabled
                                if !enabled {
                                    store.activeAttendanceBanner = nil
                                }
                                await store.syncTodayAttendanceAndAlerts(force: false)
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("课堂未考勤提醒")
                                .font(.headline)
                                .foregroundStyle(Color.campusInk)
                            Text("课前 5 分钟与开课 3 分钟未检测到打卡时弹窗提醒；已打卡自动取消")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                    .tint(Color.campusOrange)
                }
                .padding(16)
                .campusCard()

                HStack(spacing: 12) {
                    Button {
                        Task { await store.resyncRemindersNow() }
                    } label: {
                        HStack(spacing: 6) {
                            if reminders.isSyncing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text("立即同步")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .disabled(reminders.isSyncing || !reminders.settings.isEnabled)

                    Button {
                        Task { await reminders.sendTestNotification() }
                    } label: {
                        Label("5 秒测试通知", systemImage: "bell.badge")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusOrange)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.campusOrange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }

                SectionTitle(
                    title: "即将触发的提醒",
                    subtitle: reminders.settings.isEnabled ? "已排程 \(reminders.pendingSystemCount) 条（受系统 64 条上限保护，优先排最近 56 条）" : "开启后自动计算未来课程、考试与 DDL"
                )

                if !reminders.settings.isEnabled {
                    EmptyState(icon: "bell.slash", title: "提醒尚未开启", detail: "打开上方开关即可自动根据真实课表、考试和思源学堂 DDL 生成本地通知。")
                } else if reminders.plannedReminders.isEmpty {
                    EmptyState(icon: "bell", title: "近期暂无待发提醒", detail: "请确认已登录并同步课表、考试或思源学堂数据，然后点击「立即同步」。")
                } else {
                    ForEach(reminders.plannedReminders.prefix(20)) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.category.icon)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(item.category.tint)
                                .frame(width: 34, height: 34)
                                .background(item.category.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(item.category.rawValue)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(item.category.tint)
                                    Spacer()
                                    Text(Self.previewDateFormatter.string(from: item.fireDate))
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(Color.campusMuted)
                                }
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                                    .lineLimit(1)
                                Text(item.body)
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                                    .lineLimit(1)
                            }
                        }
                        .padding(13)
                        .campusCard()
                    }
                    if reminders.plannedReminders.count > 20 {
                        Text("仅预览最近 20 条，共已向系统排程 \(reminders.pendingSystemCount) 条提醒。")
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("智能提醒")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await reminders.refreshAuthorizationStatus()
            if reminders.settings.isEnabled && reminders.plannedReminders.isEmpty {
                await store.resyncRemindersNow()
            }
        }
    }

    private var statusHeaderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(reminders.authorizationLabel, systemImage: reminders.isAuthorizedForAlerts ? "checkmark.seal.fill" : "bell.badge.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                if let synced = reminders.lastSyncedAt {
                    Text(synced.formatted(date: .omitted, time: .shortened))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.84))
                }
            }
            Text(reminders.settings.isEnabled ? "已排程 \(reminders.pendingSystemCount) 条本地通知" : "纯本地离线通知，无需后台服务器")
                .font(.title3.bold())
                .foregroundStyle(.white)
            if reminders.authorizationStatus == .denied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("前往系统设置开启通知", systemImage: "arrow.up.right.square")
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
                colors: reminders.authorizationStatus == .denied
                    ? [Color.campusOrange, Color.campusPink]
                    : [Color.campusBlue, Color.campusTeal],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private func handleMasterToggle(_ enabled: Bool) async {
        reminders.statusMessage = nil
        if enabled {
            let granted = await reminders.requestAuthorizationIfNeeded()
            if granted {
                reminders.settings.isEnabled = true
                await store.resyncRemindersNow()
            } else {
                reminders.settings.isEnabled = false
                reminders.statusMessage = "未获得系统通知权限，请先在「系统设置 → 仙小帮 → 通知」中开启。"
            }
        } else {
            reminders.settings.isEnabled = false
            await reminders.clearAllReminders()
        }
    }
}
