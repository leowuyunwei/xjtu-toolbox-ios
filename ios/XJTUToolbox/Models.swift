import Foundation
import SwiftUI
import UIKit
import WebKit

enum LoginTarget: String, Identifiable, Hashable, CaseIterable {
    case jwxt
    case library
    case lms
    case campusCard

    var id: String { rawValue }
}

struct Course: Identifiable, Codable, Equatable {
    var id: String { "\(termCode)-\(weekday)-\(start)-\(end)-\(name)-\(room)-\(teacher)-\(weekBits)-\(weeksText)" }
    let name: String
    let teacher: String
    let room: String
    let start: Int
    let end: Int
    let weekday: Int
    let weekBits: String
    let weeksText: String
    let termCode: String
    var courseCode: String = ""
    var courseType: String = ""

    var timeRangeText: String {
        XjtuBellTime.timeRangeString(startSection: start, endSection: end)
    }

    func isActive(in week: Int) -> Bool {
        guard week > 0 else { return false }
        let bits = weekBits.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bits.isEmpty, bits.allSatisfy({ $0 == "0" || $0 == "1" }) {
            let index = bits.index(bits.startIndex, offsetBy: week - 1, limitedBy: bits.endIndex)
            guard let index, index < bits.endIndex else { return false }
            return bits[index] == "1"
        }
        return Self.weeks(from: weeksText).contains(week)
    }

    private static func weeks(from text: String) -> Set<Int> {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+)(?:-(\d+))?周(?:\(([单双])\))?"#) else { return [] }
        let compact = text.replacingOccurrences(of: " ", with: "")
        let range = NSRange(compact.startIndex..<compact.endIndex, in: compact)
        var result = Set<Int>()
        for match in regex.matches(in: compact, range: range) {
            guard let startRange = Range(match.range(at: 1), in: compact),
                  let startVal = Int(compact[startRange]) else { continue }
            let endVal = Range(match.range(at: 2), in: compact).flatMap { Int(compact[$0]) } ?? startVal
            let parity = Range(match.range(at: 3), in: compact).map { String(compact[$0]) }
            guard endVal >= startVal else { continue }
            for value in startVal...endVal {
                if parity == "单" && value.isMultiple(of: 2) { continue }
                if parity == "双" && !value.isMultiple(of: 2) { continue }
                result.insert(value)
            }
        }
        return result
    }

    var color: Color {
        let palette: [Color] = [Color.campusBlue, Color.campusOrange, Color.campusPurple, Color.campusGreen, Color.campusPink]
        return palette[max(0, (weekday - 1) % palette.count)]
    }
}

struct Grade: Identifiable, Codable, Equatable {
    var id: String { "\(termCode)-\(courseCode)-\(name)-\(score)-\(credits)" }
    let name: String
    var courseCode: String = ""
    let termCode: String
    let score: String
    var numericScore: Double? = nil
    let credits: Double
    let points: Double
    var regularScore: Double? = nil
    var regularRatio: String? = nil
    var finalScore: Double? = nil
    var finalRatio: String? = nil
    var category: String = ""
    var examProp: String = ""
    var passed: Bool = true

    var hasDetailBreakdown: Bool {
        regularScore != nil || finalScore != nil || !category.isEmpty || !examProp.isEmpty || !courseCode.isEmpty
    }
}

struct Exam: Identifiable, Codable, Equatable {
    var id: String { "\(termCode)-\(courseCode)-\(courseName)-\(examDate)-\(examTime)-\(location)" }
    let courseName: String
    let courseCode: String
    let examDate: String
    let examTime: String
    let location: String
    let seatNumber: String
    let termCode: String
}

enum ExamCountdown {
    static let soonDays = 3

    enum Phase: Equatable {
        case today
        case soon
        case later
        case ended
        case undated
    }

    struct Upcoming: Equatable {
        let exam: Exam
        let daysLeft: Int

        var label: String {
            switch daysLeft {
            case ..<1: "今天考试"
            case 1: "明天就考"
            default: "还有 \(daysLeft) 天"
            }
        }
    }

    static var campusCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return cal
    }

    static func parseDate(_ raw: String) -> Date? {
        let cleaned = raw
            .replacingOccurrences(of: "年", with: "-")
            .replacingOccurrences(of: "月", with: "-")
            .replacingOccurrences(of: "日", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = campusCalendar
        comps.timeZone = campusCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        return comps.date
    }

    static func endMinuteOfDay(for exam: Exam) -> Int? {
        let pattern = #"(\d{1,2})[:：](\d{2})\s*[-~～—–至到]+\s*(\d{1,2})[:：](\d{2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: exam.examTime, range: NSRange(exam.examTime.startIndex..<exam.examTime.endIndex, in: exam.examTime)),
              let hRange = Range(match.range(at: 3), in: exam.examTime),
              let mRange = Range(match.range(at: 4), in: exam.examTime),
              let h = Int(exam.examTime[hRange]),
              let m = Int(exam.examTime[mRange]),
              (0...23).contains(h), (0...59).contains(m) else {
            return nil
        }
        return h * 60 + m
    }

    static func phase(of exam: Exam, now: Date = .now) -> Phase {
        let cal = campusCalendar
        guard let examDay = parseDate(exam.examDate).map({ cal.startOfDay(for: $0) }) else {
            return .undated
        }
        let today = cal.startOfDay(for: now)
        let diff = cal.dateComponents([.day], from: today, to: examDay).day ?? 0
        if diff < 0 {
            return .ended
        }
        if diff == 0 {
            if let endMin = endMinuteOfDay(for: exam) {
                let hour = cal.component(.hour, from: now)
                let minute = cal.component(.minute, from: now)
                if hour * 60 + minute > endMin {
                    return .ended
                }
            }
            return .today
        }
        if diff <= soonDays {
            return .soon
        }
        return .later
    }

    static func daysUntil(_ exam: Exam, now: Date = .now) -> Int? {
        let cal = campusCalendar
        guard let examDay = parseDate(exam.examDate).map({ cal.startOfDay(for: $0) }) else { return nil }
        let today = cal.startOfDay(for: now)
        return cal.dateComponents([.day], from: today, to: examDay).day
    }

    static func nextUpcoming(in exams: [Exam], now: Date = .now) -> Upcoming? {
        var bestExam: Exam?
        var bestDate: Date?
        var bestDays = Int.max
        let cal = campusCalendar
        let today = cal.startOfDay(for: now)

        for item in exams {
            let p = phase(of: item, now: now)
            if p == .ended || p == .undated { continue }
            guard let date = parseDate(item.examDate).map({ cal.startOfDay(for: $0) }) else { continue }
            let days = cal.dateComponents([.day], from: today, to: date).day ?? 0
            if let currentBest = bestDate {
                if date < currentBest {
                    bestDate = date
                    bestExam = item
                    bestDays = days
                }
            } else {
                bestDate = date
                bestExam = item
                bestDays = days
            }
        }
        guard let winner = bestExam else { return nil }
        return Upcoming(exam: winner, daysLeft: max(0, bestDays))
    }

    static func sorted(_ exams: [Exam], now: Date = .now) -> [Exam] {
        exams.sorted { lhs, rhs in
            let lp = phaseRank(phase(of: lhs, now: now))
            let rp = phaseRank(phase(of: rhs, now: now))
            if lp != rp { return lp < rp }
            let ld = parseDate(lhs.examDate) ?? .distantFuture
            let rd = parseDate(rhs.examDate) ?? .distantFuture
            if ld != rd { return ld < rd }
            return lhs.examTime < rhs.examTime
        }
    }

    private static func phaseRank(_ phase: Phase) -> Int {
        switch phase {
        case .today: 0
        case .soon: 1
        case .later: 2
        case .undated: 3
        case .ended: 4
        }
    }
}

private struct CampusCachedSnapshot: Codable {
    let courses: [Course]
    let grades: [Grade]
    let exams: [Exam]
    let termCode: String?
    let termStartDate: String?
    let currentWeek: Int?
    let totalWeeks: Int
    let lastUpdated: Date?
}

@MainActor
final class CampusStore: ObservableObject {
    @Published private(set) var courses: [Course] = []
    @Published private(set) var grades: [Grade] = []
    @Published private(set) var exams: [Exam] = []
    @Published private(set) var termCode: String?
    @Published private(set) var termStartDate: String?
    @Published private(set) var currentWeek: Int?
    @Published private(set) var totalWeeks: Int = 20
    @Published private(set) var isAuthenticated = false
    @Published private(set) var isCardPortalConnected = false
    @Published private(set) var isLoading = false
    @Published private(set) var isSyncingAfterLogin = false
    @Published private(set) var lastUpdated: Date?
    @Published var loginRequest: LoginTarget?
    @Published var statusMessage: String?

    private var refreshPending = false
    private var keepAliveLoopTask: Task<Void, Never>?
    private var lastKeepAliveAt: Date?

    private static let cacheKey = "campus.snapshot.v2"

    let api = CampusAPI()
    let library = LibraryStore()
    let lms = LmsStore()
    let emptyRoom = EmptyRoomStore()
    let calendar = SchoolCalendarStore()

    var gpa: Double {
        Self.calculateGPA(for: grades)
    }

    var weightedAverageScore: Double? {
        Self.calculateWeightedScore(for: grades)
    }

    static func calculateGPA(for list: [Grade]) -> Double {
        let credits = list.reduce(0.0) { $0 + $1.credits }
        guard credits > 0 else { return 0 }
        return list.reduce(0.0) { $0 + $1.points * $1.credits } / credits
    }

    static func calculateWeightedScore(for list: [Grade]) -> Double? {
        var totalWeighted = 0.0
        var totalCredits = 0.0
        for item in list {
            guard let numeric = item.numericScore, item.credits > 0 else { continue }
            totalWeighted += numeric * item.credits
            totalCredits += item.credits
        }
        guard totalCredits > 0 else { return nil }
        return totalWeighted / totalCredits
    }

    var upcomingExam: ExamCountdown.Upcoming? {
        ExamCountdown.nextUpcoming(in: exams)
    }

    var todayWeekday: Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return (cal.component(.weekday, from: .now) + 5) % 7 + 1
    }

    var currentWeekLabel: String {
        guard let currentWeek else { return "周次未知" }
        return currentWeek > 0 ? "第 \(currentWeek) 周" : "非授课周"
    }

    var displayTermName: String {
        guard let termCode, !termCode.isEmpty else { return "当前学期" }
        return XjtuBellTime.displayTerm(termCode)
    }

    init() {
        restoreCachedSnapshot()

        library.onRequestLogin = { [weak self] in
            self?.loginRequest = .library
        }
        library.onPersistCookies = { [weak self] in
            await self?.api.persistCookies()
        }
        lms.onRequestLogin = { [weak self] in
            self?.loginRequest = .lms
        }
        lms.onPersistCookies = { [weak self] in
            await self?.api.persistCookies()
        }

        startKeepAliveLoop()
        Task {
            await api.restorePersistedCookies()
            await checkExistingSession()
        }
    }

    // MARK: - Snapshot Cache

    private func restoreCachedSnapshot() {
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let snap = try? JSONDecoder().decode(CampusCachedSnapshot.self, from: data) else {
            return
        }
        courses = snap.courses
        grades = snap.grades
        exams = snap.exams
        termCode = snap.termCode
        termStartDate = snap.termStartDate
        currentWeek = snap.currentWeek
        totalWeeks = max(1, snap.totalWeeks)
        lastUpdated = snap.lastUpdated
    }

    private func saveCachedSnapshot() {
        let snap = CampusCachedSnapshot(
            courses: courses,
            grades: grades,
            exams: exams,
            termCode: termCode,
            termStartDate: termStartDate,
            currentWeek: currentWeek,
            totalWeeks: totalWeeks,
            lastUpdated: lastUpdated
        )
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }

    // MARK: - Session Keep-Alive & Lifecycle

    private func startKeepAliveLoop() {
        keepAliveLoopTask?.cancel()
        keepAliveLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8 * 60 * 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.performSilentKeepAlive()
            }
        }
    }

    private func performSilentKeepAlive() async {
        let hasSavedCookies = !SessionCookieVault.load().isEmpty
        guard isAuthenticated || lms.isAuthenticated || library.activeBooking != nil || hasSavedCookies else {
            return
        }
        let alive = await api.keepAlive()
        if alive {
            if !isAuthenticated {
                isAuthenticated = true
                await refresh(force: false)
            }
            lastKeepAliveAt = Date()
        }
        await lms.keepAliveIfConnected()
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            startKeepAliveLoop()
            Task {
                await api.restoreMissingCookiesIfNeeded()
                let now = Date()
                if !isAuthenticated, !SessionCookieVault.load().isEmpty {
                    await checkExistingSession()
                    return
                }
                if isAuthenticated {
                    if let updated = lastUpdated, now.timeIntervalSince(updated) > 20 * 60 {
                        await refresh(force: false)
                    } else if lastKeepAliveAt == nil || now.timeIntervalSince(lastKeepAliveAt ?? .distantPast) > 3 * 60 {
                        await performSilentKeepAlive()
                    }
                }
            }

        case .background:
            keepAliveLoopTask?.cancel()
            keepAliveLoopTask = nil
            flushCookiesInBackgroundTask()

        case .inactive:
            break

        @unknown default:
            break
        }
    }

    private func flushCookiesInBackgroundTask() {
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "PersistCampusSessionCookies") {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        Task { @MainActor in
            await self.api.persistCookies()
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
    }

    // MARK: - Login Completion & Auto-Refresh

    func checkExistingSession() async {
        let valid = await api.hasValidJwxtSession()
        isAuthenticated = valid
        if valid {
            lastKeepAliveAt = Date()
            await refresh(force: false)
            Task { await self.lms.refreshTodosSilently() }
        }
    }

    func completeLogin(cookies: [HTTPCookie]) async {
        isSyncingAfterLogin = true
        defer { isSyncingAfterLogin = false }
        await api.importCookies(cookies)
        statusMessage = nil
        await refresh(force: true)
        if isAuthenticated {
            lastKeepAliveAt = Date()
            Task { await self.lms.refreshTodosSilently() }
        }
    }

    func completeLibraryLogin(cookies: [HTTPCookie]) async {
        isSyncingAfterLogin = true
        defer { isSyncingAfterLogin = false }
        await api.importCookies(cookies)
        statusMessage = nil
        await library.handleLoginCompleted()
        // Shared CAS TGC also unlocks JWXT & LMS on HomeView!
        await refresh(force: true)
        if isAuthenticated {
            Task { await self.lms.refreshTodosSilently() }
        }
    }

    func completeLmsLogin(cookies: [HTTPCookie]) async {
        isSyncingAfterLogin = true
        defer { isSyncingAfterLogin = false }
        await api.importCookies(cookies)
        statusMessage = nil
        await lms.handleLoginCompleted()
        await refresh(force: true)
    }

    func completeCardPortal(cookies: [HTTPCookie]) async {
        await api.importCookies(cookies)
        isCardPortalConnected = true
        statusMessage = nil
        await refresh(force: true)
    }

    /// Safety net when the user closes or swipes down the login sheet after authenticating in WebKit:
    /// harvests all cookies from `WKWebsiteDataStore.default()`, persists them, and refreshes Home if needed.
    func syncAfterLoginSheetDismissed() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let allCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let campusCookies = allCookies.filter { SessionCookieVault.isCampusDomain($0.domain) }
        guard !campusCookies.isEmpty else { return }

        await api.persistCookies()

        let recentlyRefreshed: Bool = {
            guard let updated = lastUpdated else { return false }
            return Date().timeIntervalSince(updated) < 12
        }()

        if !isAuthenticated && !isSyncingAfterLogin {
            let valid = await api.hasValidJwxtSession()
            if valid {
                isAuthenticated = true
                await refresh(force: true)
                Task { await self.lms.refreshTodosSilently() }
            }
        } else if isAuthenticated && !recentlyRefreshed && !isLoading && !isSyncingAfterLogin {
            await refresh(force: true)
        }
    }

    // MARK: - Full Campus Data Refresh

    func refresh(force: Bool = false) async {
        if isLoading {
            if force {
                while isLoading {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                }
            } else {
                refreshPending = true
                return
            }
        }

        isLoading = true
        defer {
            isLoading = false
            if refreshPending {
                refreshPending = false
                Task { await self.refresh(force: false) }
            }
        }
        statusMessage = nil

        await api.restoreMissingCookiesIfNeeded()

        let term: String
        do {
            term = try await api.currentTerm()
        } catch CampusAPIError.loginRequired {
            isAuthenticated = false
            statusMessage = "教务会话已过期，请重新登录统一身份认证。"
            return
        } catch {
            statusMessage = "无法验证教务会话：\(error.localizedDescription)"
            return
        }

        termCode = term
        isAuthenticated = true
        lastKeepAliveAt = Date()
        var failures: [String] = []

        do {
            let meta = try await api.termMeta(term: term)
            currentWeek = meta.currentWeek
            totalWeeks = meta.totalWeeks
            termStartDate = meta.startDate
        } catch {
            failures.append("当前教学周计算失败：\(error.localizedDescription)")
        }

        await api.persistCookies()

        do {
            courses = try await api.schedule(term: term)
        } catch {
            failures.append("课表获取失败：\(error.localizedDescription)")
        }

        do {
            grades = try await api.grades()
        } catch {
            failures.append("成绩获取失败：\(error.localizedDescription)")
        }

        do {
            let fetchedExams = try await api.exams(term: term)
            exams = ExamCountdown.sorted(fetchedExams)
        } catch {
            // 考试安排在部分学期初期可能未开放，不阻断课表和成绩主流程
        }

        await api.persistCookies()
        lastUpdated = Date()
        saveCachedSnapshot()

        if !failures.isEmpty {
            statusMessage = failures.joined(separator: "；")
        }
    }

    func courses(on weekday: Int, week: Int? = nil) -> [Course] {
        let activeWeek = week ?? currentWeek ?? 0
        guard activeWeek > 0 else { return [] }
        return courses.filter { $0.weekday == weekday && $0.isActive(in: activeWeek) }
            .sorted { $0.start < $1.start }
    }
}

extension Color {
    static let campusBlue = Color(red: 0.20, green: 0.36, blue: 0.91)
    static let campusInk = Color(red: 0.10, green: 0.15, blue: 0.25)
    static let campusMuted = Color(red: 0.46, green: 0.51, blue: 0.61)
    static let campusCanvas = Color(red: 0.96, green: 0.97, blue: 0.99)
    static let campusOrange = Color(red: 0.97, green: 0.56, blue: 0.25)
    static let campusPurple = Color(red: 0.52, green: 0.40, blue: 0.88)
    static let campusGreen = Color(red: 0.20, green: 0.67, blue: 0.50)
    static let campusPink = Color(red: 0.89, green: 0.36, blue: 0.57)
    static let campusTeal = Color(red: 0.12, green: 0.60, blue: 0.72)
}
