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

enum SchedulePaletteStyle: String, CaseIterable, Identifiable {
    case classic
    case morandi
    case pastel
    case vivid

    var id: String { rawValue }

    var label: String {
        switch self {
        case .classic: "经典交大"
        case .morandi: "莫兰迪"
        case .pastel: "马卡龙"
        case .vivid: "高对比"
        }
    }

    static let storageKey = "campus.schedulePalette.v1"

    static var current: SchedulePaletteStyle {
        let raw = UserDefaults.standard.string(forKey: storageKey) ?? ""
        return SchedulePaletteStyle(rawValue: raw) ?? .classic
    }

    var colors: [Color] {
        switch self {
        case .classic:
            return [
                Color.campusCourseBlue,
                Color.campusTeal,
                Color.campusPurple,
                Color.campusGreen,
                Color.campusOrange,
                Color.campusPink,
                Color.campusSage,
                Color(red: 0.35, green: 0.45, blue: 0.85)
            ]
        case .morandi:
            return [
                Color(red: 0.48, green: 0.56, blue: 0.66),
                Color(red: 0.53, green: 0.63, blue: 0.61),
                Color(red: 0.62, green: 0.55, blue: 0.65),
                Color(red: 0.58, green: 0.65, blue: 0.55),
                Color(red: 0.74, green: 0.60, blue: 0.51),
                Color(red: 0.73, green: 0.55, blue: 0.57),
                Color(red: 0.55, green: 0.61, blue: 0.60),
                Color(red: 0.64, green: 0.61, blue: 0.52)
            ]
        case .pastel:
            return [
                Color(red: 0.39, green: 0.62, blue: 0.94),
                Color(red: 0.34, green: 0.74, blue: 0.72),
                Color(red: 0.67, green: 0.54, blue: 0.92),
                Color(red: 0.45, green: 0.78, blue: 0.58),
                Color(red: 0.96, green: 0.64, blue: 0.40),
                Color(red: 0.93, green: 0.52, blue: 0.66),
                Color(red: 0.56, green: 0.76, blue: 0.68),
                Color(red: 0.91, green: 0.72, blue: 0.34)
            ]
        case .vivid:
            return [
                Color(red: 0.08, green: 0.34, blue: 0.88),
                Color(red: 0.02, green: 0.58, blue: 0.56),
                Color(red: 0.50, green: 0.16, blue: 0.86),
                Color(red: 0.10, green: 0.60, blue: 0.28),
                Color(red: 0.92, green: 0.40, blue: 0.06),
                Color(red: 0.86, green: 0.16, blue: 0.44),
                Color(red: 0.16, green: 0.46, blue: 0.74),
                Color(red: 0.72, green: 0.48, blue: 0.04)
            ]
        }
    }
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
    var jxbid: String = ""
    var courseCode: String = ""
    var courseType: String = ""

    enum CodingKeys: String, CodingKey {
        case name, teacher, room, start, end, weekday, weekBits, weeksText, termCode, jxbid, courseCode, courseType
    }

    init(
        name: String,
        teacher: String,
        room: String,
        start: Int,
        end: Int,
        weekday: Int,
        weekBits: String,
        weeksText: String,
        termCode: String,
        jxbid: String = "",
        courseCode: String = "",
        courseType: String = ""
    ) {
        self.name = name
        self.teacher = teacher
        self.room = room
        self.start = start
        self.end = end
        self.weekday = weekday
        self.weekBits = weekBits
        self.weeksText = weeksText
        self.termCode = termCode
        self.jxbid = jxbid
        self.courseCode = courseCode
        self.courseType = courseType
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        teacher = try c.decode(String.self, forKey: .teacher)
        room = try c.decode(String.self, forKey: .room)
        start = try c.decode(Int.self, forKey: .start)
        end = try c.decode(Int.self, forKey: .end)
        weekday = try c.decode(Int.self, forKey: .weekday)
        weekBits = try c.decode(String.self, forKey: .weekBits)
        weeksText = try c.decode(String.self, forKey: .weeksText)
        termCode = try c.decode(String.self, forKey: .termCode)
        jxbid = try c.decodeIfPresent(String.self, forKey: .jxbid) ?? ""
        courseCode = try c.decodeIfPresent(String.self, forKey: .courseCode) ?? ""
        courseType = try c.decodeIfPresent(String.self, forKey: .courseType) ?? ""
    }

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

    private static let weekSegmentRegex = try? NSRegularExpression(pattern: #"(\d+)(?:-(\d+))?(?:周)?(?:\(([单双])\))?"#)

    private static func weeks(from text: String) -> Set<Int> {
        guard let regex = weekSegmentRegex else { return [] }
        let normalized = text
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "、", with: ",")
        let tokens = normalized.split(separator: ",").map(String.init)
        var result = Set<Int>()
        for token in (tokens.isEmpty ? [normalized] : tokens) {
            let globalParity: String? = token.contains("(单)") ? "单" : (token.contains("(双)") ? "双" : nil)
            let range = NSRange(token.startIndex..<token.endIndex, in: token)
            for match in regex.matches(in: token, range: range) {
                guard let startRange = Range(match.range(at: 1), in: token),
                      let startVal = Int(token[startRange]) else { continue }
                let endVal = Range(match.range(at: 2), in: token).flatMap { Int(token[$0]) } ?? startVal
                let parity = Range(match.range(at: 3), in: token).map { String(token[$0]) } ?? globalParity
                guard endVal >= startVal else { continue }
                for value in startVal...endVal {
                    if parity == "单" && value.isMultiple(of: 2) { continue }
                    if parity == "双" && !value.isMultiple(of: 2) { continue }
                    result.insert(value)
                }
            }
        }
        return result
    }

    func activeWeeks(maxWeek: Int = 24) -> [Int] {
        let bits = weekBits.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bits.isEmpty, bits.allSatisfy({ $0 == "0" || $0 == "1" }) {
            return bits.enumerated().compactMap { idx, ch in
                let week = idx + 1
                return (ch == "1" && week <= maxWeek) ? week : nil
            }
        }
        return Self.weeks(from: weeksText).filter { (1...maxWeek).contains($0) }.sorted()
    }

    var color: Color {
        let key = courseCode.isEmpty ? name : courseCode
        var hash: UInt64 = 14695981039346656037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let palette = SchedulePaletteStyle.current.colors
        let idx = Int(hash % UInt64(palette.count))
        return palette[idx]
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
    var countsTowardGPA: Bool = true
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

    init(
        name: String,
        courseCode: String = "",
        termCode: String,
        score: String,
        numericScore: Double? = nil,
        credits: Double,
        points: Double,
        countsTowardGPA: Bool = true,
        regularScore: Double? = nil,
        regularRatio: String? = nil,
        finalScore: Double? = nil,
        finalRatio: String? = nil,
        category: String = "",
        examProp: String = "",
        passed: Bool = true
    ) {
        self.name = name
        self.courseCode = courseCode
        self.termCode = termCode
        self.score = score
        self.numericScore = numericScore
        self.credits = credits
        self.points = points
        self.countsTowardGPA = countsTowardGPA
        self.regularScore = regularScore
        self.regularRatio = regularRatio
        self.finalScore = finalScore
        self.finalRatio = finalRatio
        self.category = category
        self.examProp = examProp
        self.passed = passed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        courseCode = try c.decodeIfPresent(String.self, forKey: .courseCode) ?? ""
        termCode = try c.decode(String.self, forKey: .termCode)
        score = try c.decode(String.self, forKey: .score)
        numericScore = try c.decodeIfPresent(Double.self, forKey: .numericScore)
        credits = try c.decode(Double.self, forKey: .credits)
        points = try c.decode(Double.self, forKey: .points)
        regularScore = try c.decodeIfPresent(Double.self, forKey: .regularScore)
        regularRatio = try c.decodeIfPresent(String.self, forKey: .regularRatio)
        finalScore = try c.decodeIfPresent(Double.self, forKey: .finalScore)
        finalRatio = try c.decodeIfPresent(String.self, forKey: .finalRatio)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        examProp = try c.decodeIfPresent(String.self, forKey: .examProp) ?? ""
        passed = try c.decodeIfPresent(Bool.self, forKey: .passed) ?? true
        if let decodedFlag = try c.decodeIfPresent(Bool.self, forKey: .countsTowardGPA) {
            countsTowardGPA = decodedFlag
        } else {
            let trimmedScore = score.trimmingCharacters(in: .whitespacesAndNewlines)
            let isNonGpaLevel = ["通过", "合格", "免修", "缓考", "不通过", "不合格", "P", "NP"].contains(trimmedScore)
            countsTowardGPA = !(isNonGpaLevel && points == 0 && numericScore == nil)
        }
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

    static func extractNormalizedDateString(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"(\d{4})\s*[-/\.年]\s*(\d{1,2})\s*[-/\.月]\s*(\d{1,2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
              let yR = Range(match.range(at: 1), in: trimmed),
              let mR = Range(match.range(at: 2), in: trimmed),
              let dR = Range(match.range(at: 3), in: trimmed),
              let year = Int(trimmed[yR]),
              let month = Int(trimmed[mR]),
              let day = Int(trimmed[dR]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func parseDate(_ raw: String) -> Date? {
        guard let normalized = extractNormalizedDateString(from: raw) else { return nil }
        let parts = normalized.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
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

    /// Resolves the exam date from `exam.examDate`, falling back to `exam.examTime` when JWXT
    /// places the date inside `KSSJMS` while leaving `KSRQ` empty or decorated.
    static func examDate(for exam: Exam) -> Date? {
        parseDate(exam.examDate) ?? parseDate(exam.examTime)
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
        guard let examDay = examDate(for: exam).map({ cal.startOfDay(for: $0) }) else {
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
        guard let examDay = examDate(for: exam).map({ cal.startOfDay(for: $0) }) else { return nil }
        let today = cal.startOfDay(for: now)
        return cal.dateComponents([.day], from: today, to: examDay).day
    }

    static func nextUpcoming(in exams: [Exam], now: Date = .now) -> Upcoming? {
        var bestExam: Exam?
        var bestDate: Date?
        var bestStart = Int.max
        var bestDays = Int.max
        let cal = campusCalendar
        let today = cal.startOfDay(for: now)

        for item in exams {
            let p = phase(of: item, now: now)
            if p == .ended || p == .undated { continue }
            guard let date = examDate(for: item).map({ cal.startOfDay(for: $0) }) else { continue }
            let days = cal.dateComponents([.day], from: today, to: date).day ?? 0
            let startMin = startMinuteOfDay(for: item) ?? Int.max
            if let currentBest = bestDate {
                if date < currentBest || (date == currentBest && startMin < bestStart) {
                    bestDate = date
                    bestStart = startMin
                    bestExam = item
                    bestDays = days
                }
            } else {
                bestDate = date
                bestStart = startMin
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
            let ld = examDate(for: lhs) ?? .distantFuture
            let rd = examDate(for: rhs) ?? .distantFuture
            if ld != rd { return ld < rd }
            let lm = startMinuteOfDay(for: lhs) ?? Int.max
            let rm = startMinuteOfDay(for: rhs) ?? Int.max
            if lm != rm { return lm < rm }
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

    static func startMinuteOfDay(for exam: Exam) -> Int? {
        let pattern = #"(\d{1,2})[:：](\d{2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: exam.examTime, range: NSRange(exam.examTime.startIndex..<exam.examTime.endIndex, in: exam.examTime)),
              let hRange = Range(match.range(at: 1), in: exam.examTime),
              let mRange = Range(match.range(at: 2), in: exam.examTime),
              let h = Int(exam.examTime[hRange]),
              let m = Int(exam.examTime[mRange]),
              (0...23).contains(h), (0...59).contains(m) else {
            return nil
        }
        return h * 60 + m
    }
}

// MARK: - Unified Agenda & Custom Schedule Events

enum CustomEventColor: String, Codable, CaseIterable, Identifiable {
    case blue
    case green
    case orange
    case purple
    case pink
    case teal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blue: "蓝"
        case .green: "绿"
        case .orange: "橙"
        case .purple: "紫"
        case .pink: "粉"
        case .teal: "青"
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .blue: Color.campusBlue
        case .green: Color.campusGreen
        case .orange: Color.campusOrange
        case .purple: Color.campusPurple
        case .pink: Color.campusPink
        case .teal: Color.campusTeal
        }
    }
}

struct CustomScheduleEvent: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var title: String
    /// Campus date in `yyyy-MM-dd` format (Asia/Shanghai)
    var dateString: String
    var isAllDay: Bool = false
    /// Minutes since midnight (0...1439)
    var startMinute: Int = 9 * 60
    /// Minutes since midnight (0...1439)
    var endMinute: Int = 10 * 60
    var location: String = ""
    var notes: String = ""
    var colorTag: CustomEventColor = .green

    var timeRangeText: String {
        if isAllDay { return "全天" }
        let sh = max(0, min(23, startMinute / 60))
        let sm = max(0, min(59, startMinute % 60))
        let eh = max(0, min(23, endMinute / 60))
        let em = max(0, min(59, endMinute % 60))
        return String(format: "%02d:%02d-%02d:%02d", sh, sm, eh, em)
    }
}

struct AgendaItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case course(Course)
        case exam(Exam)
        case custom(CustomScheduleEvent)
        case venue(VenueBookedSlot)
    }

    let id: String
    let title: String
    let subtitle: String
    let location: String
    let timeRangeText: String
    let sortMinute: Int
    /// End time in minutes since midnight (0...1440); all-day items use 24 * 60.
    let endMinute: Int
    let isAllDay: Bool
    let badgeLabel: String
    let accentColor: Color
    let kind: Kind

    func isOngoing(at minuteOfDay: Int) -> Bool {
        if isAllDay { return true }
        return sortMinute <= minuteOfDay && minuteOfDay < endMinute
    }

    func hasEnded(at minuteOfDay: Int) -> Bool {
        if isAllDay { return false }
        return endMinute <= minuteOfDay
    }

    func statusText(at minuteOfDay: Int) -> String {
        if isAllDay { return "全天日程" }
        if minuteOfDay < sortMinute {
            let diff = sortMinute - minuteOfDay
            if diff < 60 { return "\(diff) 分钟后开始" }
            let h = diff / 60
            let m = diff % 60
            return m == 0 ? "\(h) 小时后开始" : "\(h) 小时 \(m) 分钟后开始"
        }
        if minuteOfDay < endMinute {
            let remain = endMinute - minuteOfDay
            if remain < 60 { return "正在进行 · 余 \(remain) 分钟" }
            let h = remain / 60
            let m = remain % 60
            return m == 0 ? "正在进行 · 余 \(h) 小时" : "正在进行 · 余 \(h) 小时 \(m) 分钟"
        }
        return "已结束"
    }
}

struct AgendaDayGroup: Identifiable, Equatable {
    var id: String { dateString }
    let date: Date
    let dateString: String
    let items: [AgendaItem]
}

struct AgendaDayIndicators: Equatable {
    let hasCourse: Bool
    let hasExam: Bool
    let hasCustom: Bool
    let hasVenue: Bool
}

enum ScheduleChangeKind: String, Codable, Equatable {
    case moved
    case cancelled
    case added

    var label: String {
        switch self {
        case .moved: "调课"
        case .cancelled: "停课"
        case .added: "补课"
        }
    }
}

struct ScheduleChangeEvent: Identifiable, Codable, Equatable {
    var id: String { "\(kind.rawValue)-\(courseCode)-\(fromDay)-\(fromStart)-\(toDay)-\(toStart)-\(appliedAt)" }
    let kind: ScheduleChangeKind
    let courseName: String
    let courseCode: String
    let fromDay: Int
    let fromStart: Int
    let fromEnd: Int
    let fromLocation: String
    let toDay: Int
    let toStart: Int
    let toEnd: Int
    let toLocation: String
    let appliedAt: String
}

struct UnscheduledCourse: Identifiable, Codable, Equatable {
    var id: String { "\(courseCode)-\(courseName)-\(teacher)" }
    let courseName: String
    let courseCode: String
    let teacher: String
    let weeksText: String
    let credits: String
}

struct CampusCachedSnapshot: Codable {
    let courses: [Course]
    let grades: [Grade]
    let exams: [Exam]
    let termCode: String?
    let termStartDate: String?
    let currentWeek: Int?
    let totalWeeks: Int
    let lastUpdated: Date?
    var scheduleChanges: [ScheduleChangeEvent] = []
    var unscheduledCourses: [UnscheduledCourse] = []

    init(
        courses: [Course],
        grades: [Grade],
        exams: [Exam],
        termCode: String?,
        termStartDate: String?,
        currentWeek: Int?,
        totalWeeks: Int,
        lastUpdated: Date?,
        scheduleChanges: [ScheduleChangeEvent],
        unscheduledCourses: [UnscheduledCourse]
    ) {
        self.courses = courses
        self.grades = grades
        self.exams = exams
        self.termCode = termCode
        self.termStartDate = termStartDate
        self.currentWeek = currentWeek
        self.totalWeeks = totalWeeks
        self.lastUpdated = lastUpdated
        self.scheduleChanges = scheduleChanges
        self.unscheduledCourses = unscheduledCourses
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        courses = try c.decode([Course].self, forKey: .courses)
        grades = try c.decode([Grade].self, forKey: .grades)
        exams = try c.decode([Exam].self, forKey: .exams)
        termCode = try c.decodeIfPresent(String.self, forKey: .termCode)
        termStartDate = try c.decodeIfPresent(String.self, forKey: .termStartDate)
        currentWeek = try c.decodeIfPresent(Int.self, forKey: .currentWeek)
        totalWeeks = try c.decode(Int.self, forKey: .totalWeeks)
        lastUpdated = try c.decodeIfPresent(Date.self, forKey: .lastUpdated)
        scheduleChanges = try c.decodeIfPresent([ScheduleChangeEvent].self, forKey: .scheduleChanges) ?? []
        unscheduledCourses = try c.decodeIfPresent([UnscheduledCourse].self, forKey: .unscheduledCourses) ?? []
    }
}

@MainActor
final class CampusStore: ObservableObject {
    @Published private(set) var courses: [Course] = []
    @Published private(set) var grades: [Grade] = []
    @Published private(set) var exams: [Exam] = []
    @Published private(set) var scheduleChanges: [ScheduleChangeEvent] = []
    @Published private(set) var unscheduledCourses: [UnscheduledCourse] = []
    @Published private(set) var customEvents: [CustomScheduleEvent] = []
    @Published private(set) var termCode: String?
    @Published private(set) var termStartDate: String?
    @Published private(set) var currentWeek: Int?
    @Published private(set) var totalWeeks: Int = 20
    @Published private(set) var isAuthenticated = false
    @Published private(set) var isCardPortalConnected = false
    @Published private(set) var isLoading = false
    @Published private(set) var isSyncingAfterLogin = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var examStatusMessage: String?
    @Published private(set) var savedAccountName: String?
    @Published private(set) var hasAutoReloginEnabled = false
    @Published private(set) var liveWeatherSymbol: String?
    @Published var loginRequest: LoginTarget?
    @Published var statusMessage: String?
    @Published var activeAttendanceBanner: CampusAttendanceAlertBanner?

    private var activeRefreshTask: Task<Void, Never>?
    private var activeRefreshToken: UUID?
    private var keepAliveLoopTask: Task<Void, Never>?
    private var lastKeepAliveAt: Date?
    private var authGeneration = 0
    private var activeBackgroundFlushTask: UIBackgroundTaskIdentifier = .invalid
    private var alertedAttendanceCheckpoints: Set<String> = []

    private static let cacheKey = "campus.snapshot.v2"
    private static let customEventsKey = "campus.customEvents.v1"

    let api = CampusAPI()
    let library = LibraryStore()
    let lms = LmsStore()
    let emptyRoom = EmptyRoomStore()
    let calendar = SchoolCalendarStore()
    let card = CampusCardStore()
    let bus = CampusBusStore()
    let yellowPage = CampusYellowPageStore()
    let evaluation = QmsEvaluationStore()
    let faculty = FacultyStore()
    let inbox = YwtbInboxStore()
    let activities = SsActivityStore()
    let fitness = FitnessStore()
    let jwappScore = JwappScoreStore()
    let transcript = DzTranscriptStore()
    let attendance = CampusAttendanceStore()
    let degree = DegreeAuditStore()
    let textbook = CampusTextbookStore()
    let venue = CampusVenueStore()
    let schoolCourse = CampusSchoolCourseStore()
    let coupon = CampusCouponStore()
    let liveRoom = CampusLiveRoomStore()
    let iclassface = CampusIclassfaceStore()
    let studyArchive = StudyArchiveStore()
    let holidays = CampusHolidayStore()
    let reminders = CampusReminderStore()
    let liveActivity = CampusLiveActivityStore()

    var gpa: Double {
        Self.calculateGPA(for: grades)
    }

    var weightedAverageScore: Double? {
        Self.calculateWeightedScore(for: grades)
    }

    static func calculateGPA(for list: [Grade]) -> Double {
        let eligible = list.filter { $0.countsTowardGPA && $0.credits > 0 }
        let credits = eligible.reduce(0.0) { $0 + $1.credits }
        guard credits > 0 else { return 0 }
        return eligible.reduce(0.0) { $0 + $1.points * $1.credits } / credits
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
        restoreCustomEvents()
        refreshSavedAccountSummary()
        liveWeatherSymbol = CampusWeatherService.cachedSymbol()

        library.onRequestLogin = { [weak self] in
            self?.loginRequest = .library
        }
        library.onPersistCookies = { [weak self] in
            await self?.api.persistCookies()
        }
        library.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        lms.onRequestLogin = { [weak self] in
            self?.loginRequest = .lms
        }
        lms.onPersistCookies = { [weak self] in
            await self?.api.persistCookies()
        }
        lms.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        lms.onTodosUpdated = { [weak self] in
            self?.resyncRemindersIfEnabled()
        }
        card.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        evaluation.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        inbox.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        activities.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        fitness.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        jwappScore.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        transcript.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        attendance.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        degree.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        textbook.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        venue.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        venue.onOrdersUpdated = { [weak self] in
            guard let self else { return }
            self.objectWillChange.send()
            self.resyncRemindersIfEnabled()
            self.syncAgendaLiveActivityIfEnabled()
        }
        schoolCourse.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        coupon.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        liveRoom.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        iclassface.onAttemptSilentCasRenewal = { [weak self] in
            await self?.api.attemptSilentCasRenewal() ?? false
        }
        liveActivity.onAgendaDidExpire = { [weak self] in
            self?.syncAgendaLiveActivityIfEnabled()
        }
        liveActivity.onAgendaActivationReady = { [weak self] in
            self?.syncAgendaLiveActivityIfEnabled()
        }

        startKeepAliveLoop()
        Task {
            await self.refreshWeather(force: false)
        }
        Task {
            await api.restorePersistedCookies()
            await checkExistingSession()
        }
    }

    func refreshWeather(force: Bool = false) async {
        guard force || liveWeatherSymbol == nil || CampusWeatherService.needsRefresh() else { return }
        if let symbol = await CampusWeatherService.fetchLiveSymbol() {
            liveWeatherSymbol = symbol
        }
    }

    func refreshSavedAccountSummary() {
        if let saved = CampusCredentialVault.load(), !saved.username.isEmpty {
            savedAccountName = saved.maskedUsername
            hasAutoReloginEnabled = saved.autoReloginEnabled && !saved.passwordInvalidated
        } else {
            savedAccountName = nil
            hasAutoReloginEnabled = false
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
        scheduleChanges = snap.scheduleChanges
        unscheduledCourses = snap.unscheduledCourses
        termCode = snap.termCode
        termStartDate = snap.termStartDate
        totalWeeks = max(1, snap.totalWeeks)
        if let start = snap.termStartDate, !start.isEmpty {
            currentWeek = teachingWeek(for: .now) ?? 0
        } else {
            currentWeek = snap.currentWeek
        }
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
            lastUpdated: lastUpdated,
            scheduleChanges: scheduleChanges,
            unscheduledCourses: unscheduledCourses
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
        let generation = authGeneration
        let hasSavedCookies = !SessionCookieVault.load().isEmpty
        guard isAuthenticated || lms.isAuthenticated || library.activeBooking != nil || hasSavedCookies else {
            return
        }
        let alive = await api.keepAlive()
        guard generation == authGeneration else { return }
        if alive {
            if !isAuthenticated {
                isAuthenticated = true
                await refresh(force: false)
                guard generation == authGeneration else { return }
            }
            lastKeepAliveAt = Date()
            Task { await self.card.refreshIfStale(minInterval: 8 * 60, silent: true) }
        }
        await lms.keepAliveIfConnected()
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            startKeepAliveLoop()
            refreshSavedAccountSummary()
            liveActivity.refreshState()
            if let start = termStartDate, !start.isEmpty {
                currentWeek = teachingWeek(for: .now) ?? 0
            }
            syncAgendaLiveActivityIfEnabled()
            Task {
                await self.refreshWeather(force: false)
            }
            if isAuthenticated {
                Task {
                    await self.syncTodayAttendanceAndAlerts(force: false)
                }
                Task {
                    await self.card.refreshIfStale(minInterval: 90, silent: true)
                }
            }
            Task {
                await api.restoreMissingCookiesIfNeeded()
                let now = Date()
                let hasSavedAuth = !SessionCookieVault.load().isEmpty || CampusCredentialVault.load() != nil
                if !isAuthenticated, hasSavedAuth {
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
            CampusBackgroundKeepAlive.scheduleNext()

        case .inactive:
            break

        @unknown default:
            break
        }
    }

    private func flushCookiesInBackgroundTask() {
        if activeBackgroundFlushTask != .invalid {
            UIApplication.shared.endBackgroundTask(activeBackgroundFlushTask)
            activeBackgroundFlushTask = .invalid
        }
        activeBackgroundFlushTask = UIApplication.shared.beginBackgroundTask(withName: "PersistCampusSessionCookies") { [weak self] in
            Task { @MainActor in
                guard let self, self.activeBackgroundFlushTask != .invalid else { return }
                UIApplication.shared.endBackgroundTask(self.activeBackgroundFlushTask)
                self.activeBackgroundFlushTask = .invalid
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.api.persistCookies()
            if self.activeBackgroundFlushTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.activeBackgroundFlushTask)
                self.activeBackgroundFlushTask = .invalid
            }
        }
    }

    // MARK: - Login Completion & Auto-Refresh

    func checkExistingSession() async {
        let generation = authGeneration
        refreshSavedAccountSummary()
        let status = await api.checkSessionStatus()
        guard generation == authGeneration else { return }
        switch status {
        case .valid:
            isAuthenticated = true
            lastKeepAliveAt = Date()
            await refresh(force: false)
            guard generation == authGeneration else { return }
            Task { await self.lms.refreshTodosSilently() }
            Task { await self.inbox.load(force: false) }
            Task { await self.syncTodayAttendanceAndAlerts(force: false) }
            Task { await self.venue.refreshOrdersSilently() }
            Task { await self.card.refreshIfStale(minInterval: 120, silent: true) }
        case .loginRequired:
            isAuthenticated = false
            refreshSavedAccountSummary()
        case .transientError:
            let hasCachedOrSaved = !courses.isEmpty || !grades.isEmpty || !exams.isEmpty || CampusCredentialVault.load() != nil
            if hasCachedOrSaved {
                isAuthenticated = true
            }
        }
    }

    func completeLogin(cookies: [HTTPCookie]) async {
        let generation = authGeneration
        isSyncingAfterLogin = true
        defer { if generation == authGeneration { isSyncingAfterLogin = false } }
        refreshSavedAccountSummary()
        await api.importCookies(cookies)
        guard generation == authGeneration else { return }
        statusMessage = nil
        examStatusMessage = nil
        await refresh(force: true, rerunIfInFlight: true)
        guard generation == authGeneration else { return }
        if isAuthenticated {
            lastKeepAliveAt = Date()
            Task { await self.lms.refreshTodosSilently() }
            Task { await self.inbox.load(force: false) }
            Task { await self.syncTodayAttendanceAndAlerts(force: false) }
            Task { await self.venue.refreshOrdersSilently() }
            Task { await self.card.refreshIfStale(minInterval: 0, silent: true) }
        }
    }

    func logout() async {
        authGeneration += 1
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
        activeRefreshToken = nil
        isLoading = false
        isSyncingAfterLogin = false
        await api.clearAllSessionData()
        lms.resetForLogout()
        library.resetForLogout()
        emptyRoom.resetForLogout()
        card.resetForLogout()
        evaluation.resetForLogout()
        inbox.resetForLogout()
        activities.resetForLogout()
        fitness.resetForLogout()
        jwappScore.resetForLogout()
        transcript.resetForLogout()
        attendance.resetForLogout()
        degree.resetForLogout()
        textbook.resetForLogout()
        venue.resetForLogout()
        schoolCourse.resetForLogout()
        coupon.resetForLogout()
        liveRoom.resetForLogout()
        iclassface.resetForLogout()
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
        courses = []
        grades = []
        exams = []
        scheduleChanges = []
        unscheduledCourses = []
        termCode = nil
        termStartDate = nil
        currentWeek = nil
        lastUpdated = nil
        lastKeepAliveAt = nil
        statusMessage = nil
        examStatusMessage = nil
        activeAttendanceBanner = nil
        alertedAttendanceCheckpoints.removeAll()
        isAuthenticated = false
        isCardPortalConnected = false
        refreshSavedAccountSummary()
        Task { await self.reminders.clearAllReminders() }
        Task { await self.liveActivity.endAllActivities() }
    }

    func completeLibraryLogin(cookies: [HTTPCookie]) async {
        let generation = authGeneration
        isSyncingAfterLogin = true
        defer { if generation == authGeneration { isSyncingAfterLogin = false } }
        refreshSavedAccountSummary()
        await api.importCookies(cookies)
        guard generation == authGeneration else { return }
        statusMessage = nil
        examStatusMessage = nil
        await library.handleLoginCompleted()
        guard generation == authGeneration else { return }
        // Shared CAS TGC also unlocks JWXT & LMS on HomeView!
        await refresh(force: true, rerunIfInFlight: true)
        guard generation == authGeneration else { return }
        if isAuthenticated {
            Task { await self.lms.refreshTodosSilently() }
        }
    }

    func completeLmsLogin(cookies: [HTTPCookie]) async {
        let generation = authGeneration
        isSyncingAfterLogin = true
        defer { if generation == authGeneration { isSyncingAfterLogin = false } }
        refreshSavedAccountSummary()
        await api.importCookies(cookies)
        guard generation == authGeneration else { return }
        statusMessage = nil
        examStatusMessage = nil
        await lms.handleLoginCompleted()
        guard generation == authGeneration else { return }
        await refresh(force: true, rerunIfInFlight: true)
    }

    func completeCardPortal(cookies: [HTTPCookie]) async {
        let generation = authGeneration
        await api.importCookies(cookies)
        guard generation == authGeneration else { return }
        isCardPortalConnected = true
        statusMessage = nil
        await refresh(force: true, rerunIfInFlight: true)
        guard generation == authGeneration else { return }
        Task { await self.card.refresh(silent: false) }
    }

    /// Safety net when the user closes or swipes down the login sheet after authenticating in WebKit:
    /// harvests all cookies from `WKWebsiteDataStore.default()`, persists them, and refreshes Home if needed.
    func syncAfterLoginSheetDismissed() async {
        guard !isSyncingAfterLogin else { return }
        let generation = authGeneration
        let store = WKWebsiteDataStore.default().httpCookieStore
        let allCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        guard generation == authGeneration else { return }
        let campusCookies = allCookies.filter { SessionCookieVault.isCampusDomain($0.domain) }
        guard !campusCookies.isEmpty else { return }

        await api.importCookies(campusCookies)
        guard generation == authGeneration else { return }

        let recentlyRefreshed: Bool = {
            guard let updated = lastUpdated else { return false }
            return Date().timeIntervalSince(updated) < 12
        }()

        if !isAuthenticated && !isSyncingAfterLogin {
            let valid = await api.hasValidJwxtSession()
            guard generation == authGeneration else { return }
            if valid {
                isAuthenticated = true
                await refresh(force: true)
                guard generation == authGeneration else { return }
                Task { await self.lms.refreshTodosSilently() }
            }
        } else if isAuthenticated && !recentlyRefreshed && !isLoading && !isSyncingAfterLogin {
            await refresh(force: true)
        }
    }

    // MARK: - Full Campus Data Refresh

    /// Canonical refresh entry point shared by pull-to-refresh and toolbar refresh buttons.
    /// Runs in an unstructured task inside `CampusStore` so SwiftUI `.refreshable` task cancellation
    /// never aborts in-flight JWXT HTTP requests.
    func refreshFromUserAction() async {
        Task { await self.refreshWeather(force: true) }
        await refresh(force: false, rerunIfInFlight: false)
        if isAuthenticated {
            Task { await self.lms.refreshTodosSilently() }
            Task { await self.inbox.load(force: false) }
            Task { await self.syncTodayAttendanceAndAlerts(force: true) }
        }
    }

    func refresh(force: Bool = false, rerunIfInFlight: Bool = false) async {
        if let existing = activeRefreshTask {
            await existing.value
            if !(force && rerunIfInFlight) || activeRefreshTask != nil {
                return
            }
        }

        let token = UUID()
        activeRefreshToken = token
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefresh()
            if self.activeRefreshToken == token {
                self.activeRefreshTask = nil
                self.activeRefreshToken = nil
            }
        }
        activeRefreshTask = task
        await task.value
    }

    private func performRefresh() async {
        let generation = authGeneration
        isLoading = true
        defer { if generation == authGeneration { isLoading = false } }
        statusMessage = nil

        await api.restoreMissingCookiesIfNeeded()
        guard generation == authGeneration, !Task.isCancelled else { return }

        let term: String
        do {
            term = try await api.currentTerm()
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard generation == authGeneration else { return }
            isAuthenticated = false
            refreshSavedAccountSummary()
            if CampusCredentialVault.load()?.passwordInvalidated == true {
                statusMessage = "统一身份认证密码可能已变更，请重新登录更新密码。"
            } else {
                statusMessage = "教务会话已过期，请重新登录统一身份认证。"
            }
            return
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard generation == authGeneration else { return }
            statusMessage = "暂时无法连接教务系统：\(error.localizedDescription)"
            return
        }

        guard generation == authGeneration, !Task.isCancelled else { return }
        termCode = term
        isAuthenticated = true
        lastKeepAliveAt = Date()
        refreshSavedAccountSummary()
        var failures: [String] = []

        do {
            let meta = try await api.termMeta(term: term)
            guard generation == authGeneration else { return }
            currentWeek = meta.currentWeek
            totalWeeks = meta.totalWeeks
            termStartDate = meta.startDate
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            failures.append("当前教学周计算失败：\(error.localizedDescription)")
        }

        await api.persistCookies()
        guard generation == authGeneration, !Task.isCancelled else { return }

        do {
            let bundle = try await api.scheduleWithChanges(term: term)
            guard generation == authGeneration else { return }
            courses = bundle.courses
            scheduleChanges = bundle.changes
            unscheduledCourses = bundle.unscheduled
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            failures.append("课表获取失败：\(error.localizedDescription)")
        }

        do {
            let fetchedGrades = try await api.grades()
            guard generation == authGeneration else { return }
            grades = fetchedGrades
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            failures.append("成绩获取失败：\(error.localizedDescription)")
        }

        do {
            let fetchedExams = try await api.exams(term: term)
            guard generation == authGeneration else { return }
            exams = ExamCountdown.sorted(fetchedExams)
            examStatusMessage = nil
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            examStatusMessage = "考试安排同步失败：\(error.localizedDescription)"
        }

        guard generation == authGeneration, !Task.isCancelled else { return }
        await api.persistCookies()
        lastUpdated = Date()
        saveCachedSnapshot()
        resyncRemindersIfEnabled()
        syncAgendaLiveActivityIfEnabled()
        Task { await self.syncTodayAttendanceAndAlerts(force: false) }
        Task { await self.venue.refreshOrdersSilently() }
        Task { await self.card.refreshIfStale(minInterval: 60, silent: true) }

        if !failures.isEmpty {
            statusMessage = failures.joined(separator: "；")
        }
    }

    func refreshExamsIfNeeded(force: Bool = false) async {
        guard isAuthenticated, !isLoading else { return }
        if !force, !exams.isEmpty { return }
        let generation = authGeneration
        do {
            let activeTerm: String
            if let existing = termCode, !existing.isEmpty {
                activeTerm = existing
            } else {
                activeTerm = try await api.currentTerm()
                guard generation == authGeneration else { return }
                termCode = activeTerm
            }
            let fetched = try await api.exams(term: activeTerm)
            guard generation == authGeneration else { return }
            exams = ExamCountdown.sorted(fetched)
            examStatusMessage = nil
            saveCachedSnapshot()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard generation == authGeneration else { return }
            examStatusMessage = "考试安排同步失败：\(error.localizedDescription)"
        }
    }

    func courses(on weekday: Int, week: Int? = nil) -> [Course] {
        let activeWeek = week ?? currentWeek ?? 0
        guard activeWeek > 0 else { return [] }
        return courses.filter { $0.weekday == weekday && $0.isActive(in: activeWeek) }
            .sorted { $0.start < $1.start }
    }

    // MARK: - Custom Events & Unified Agenda Aggregation

    private func restoreCustomEvents() {
        guard let data = UserDefaults.standard.data(forKey: Self.customEventsKey),
              let decoded = try? JSONDecoder().decode([CustomScheduleEvent].self, from: data) else {
            return
        }
        customEvents = sortCustomEvents(decoded)
    }

    private func saveCustomEvents() {
        if let data = try? JSONEncoder().encode(customEvents) {
            UserDefaults.standard.set(data, forKey: Self.customEventsKey)
        }
    }

    private func sortCustomEvents(_ list: [CustomScheduleEvent]) -> [CustomScheduleEvent] {
        list.sorted { lhs, rhs in
            if lhs.dateString != rhs.dateString { return lhs.dateString < rhs.dateString }
            if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
            if lhs.startMinute != rhs.startMinute { return lhs.startMinute < rhs.startMinute }
            return lhs.title < rhs.title
        }
    }

    func addCustomEvent(_ event: CustomScheduleEvent) {
        var next = customEvents
        next.append(event)
        customEvents = sortCustomEvents(next)
        saveCustomEvents()
        resyncRemindersIfEnabled()
        syncAgendaLiveActivityIfEnabled()
    }

    func updateCustomEvent(_ event: CustomScheduleEvent) {
        var next = customEvents
        if let idx = next.firstIndex(where: { $0.id == event.id }) {
            next[idx] = event
        } else {
            next.append(event)
        }
        customEvents = sortCustomEvents(next)
        saveCustomEvents()
        resyncRemindersIfEnabled()
        syncAgendaLiveActivityIfEnabled()
    }

    func deleteCustomEvent(id: String) {
        customEvents.removeAll { $0.id == id }
        saveCustomEvents()
        resyncRemindersIfEnabled()
        syncAgendaLiveActivityIfEnabled()
    }

    func resyncRemindersIfEnabled() {
        guard reminders.settings.isEnabled else { return }
        Task { await self.resyncRemindersNow() }
    }

    func resyncRemindersNow() async {
        await reminders.resync(
            courses: courses,
            exams: exams,
            termMonday: termMondayDate(),
            totalWeeks: totalWeeks,
            lmsTodos: lms.todos,
            customEvents: customEvents,
            venueBookings: venue.activeBookedSlots
        )
    }

    func syncAgendaLiveActivityIfEnabled(now: Date = .now) {
        guard liveActivity.autoSyncAgenda else { return }
        let remaining = remainingAgendaItemsToday(now: now).filter { !$0.isAllDay }
        guard let next = remaining.first else {
            Task { await self.liveActivity.endAgendaActivities() }
            return
        }
        let after = remaining.count > 1 ? remaining[1] : nil
        Task { await self.liveActivity.startOrUpdateAgenda(item: next, nextItem: after, now: now, isAuto: true) }
    }

    func todayCourses(at now: Date = .now) -> [Course] {
        agendaItems(on: now).compactMap { item in
            if case .course(let course) = item.kind {
                return course
            }
            return nil
        }
    }

    func syncTodayAttendanceAndAlerts(force: Bool = false, now: Date = .now) async {
        guard isAuthenticated else { return }
        let todayStr = Self.campusDateString(from: now)
        alertedAttendanceCheckpoints = alertedAttendanceCheckpoints.filter { $0.hasPrefix("\(todayStr)|") }

        let coursesToday = todayCourses(at: now)
        guard !coursesToday.isEmpty else {
            activeAttendanceBanner = nil
            await reminders.syncTodayAttendanceCheckInAlerts(coursesToday: [], isCheckedIn: { _ in true }, now: now)
            return
        }

        await attendance.refreshTodayStatus(force: force)
        await reminders.syncTodayAttendanceCheckInAlerts(
            coursesToday: coursesToday,
            isCheckedIn: { attendance.isCourseCheckedInToday($0, now: now) },
            now: now
        )

        guard let next = remainingAgendaItemsToday(now: now).first,
              case .course(let course) = next.kind else {
            activeAttendanceBanner = nil
            return
        }

        if attendance.isCourseCheckedInToday(course, now: now) {
            if activeAttendanceBanner?.courseName == course.name {
                activeAttendanceBanner = nil
            }
            return
        }

        guard reminders.settings.attendanceCheckInEnabled,
              attendance.lastTodaySyncAt != nil,
              attendance.todayDateString == todayStr else {
            return
        }

        let cal = ExamCountdown.campusCalendar
        let nowMinute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let delta = nowMinute - next.sortMinute
        let checkpoint: String?
        if (-5...2).contains(delta) {
            checkpoint = "pre5"
        } else if (3...15).contains(delta) {
            checkpoint = "post3"
        } else {
            checkpoint = nil
        }

        guard let checkpoint else { return }
        let key = "\(todayStr)|\(course.id)|\(checkpoint)"
        guard !alertedAttendanceCheckpoints.contains(key) else { return }
        alertedAttendanceCheckpoints.insert(key)

        let isPostStart = (checkpoint == "post3")
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        activeAttendanceBanner = CampusAttendanceAlertBanner(
            id: key,
            courseName: course.name,
            room: course.room,
            title: isPostStart ? "开课 3 分钟仍未考勤" : "课前 5 分钟未考勤",
            detail: isPostStart
                ? "\(course.name) 已开课超过 3 分钟，尚未检测到考勤打卡"
                : "\(course.name) 即将上课，尚未检测到考勤打卡",
            isPostStart: isPostStart
        )
        await reminders.sendImmediateAttendanceAlert(course: course, isPostStart: isPostStart)
    }

    private static let campusDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = ExamCountdown.campusCalendar
        formatter.timeZone = ExamCountdown.campusCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func campusDateString(from date: Date) -> String {
        campusDayFormatter.string(from: date)
    }

    func termMondayDate() -> Date? {
        let cal = ExamCountdown.campusCalendar
        if let rawStart = termStartDate, let startDate = ExamCountdown.parseDate(rawStart) {
            let startDay = cal.startOfDay(for: startDate)
            let wd = cal.component(.weekday, from: startDay)
            let daysSinceMonday = (wd + 5) % 7
            return cal.date(byAdding: .day, value: -daysSinceMonday, to: startDay)
        }
        if let cw = currentWeek, cw > 0 {
            let today = cal.startOfDay(for: .now)
            let wdToday = cal.component(.weekday, from: today)
            let todayMondayOffset = (wdToday + 5) % 7
            guard let thisMonday = cal.date(byAdding: .day, value: -todayMondayOffset, to: today) else { return nil }
            return cal.date(byAdding: .day, value: -(cw - 1) * 7, to: thisMonday)
        }
        return nil
    }

    func teachingWeek(for date: Date) -> Int? {
        let cal = ExamCountdown.campusCalendar
        let targetDay = cal.startOfDay(for: date)

        if let rawStart = termStartDate, let startDate = ExamCountdown.parseDate(rawStart) {
            let startDay = cal.startOfDay(for: startDate)
            let wd = cal.component(.weekday, from: startDay)
            let daysSinceMonday = (wd + 5) % 7
            guard let termMonday = cal.date(byAdding: .day, value: -daysSinceMonday, to: startDay) else { return nil }
            let diffDays = cal.dateComponents([.day], from: termMonday, to: targetDay).day ?? 0
            let week = Int(floor(Double(diffDays) / 7.0)) + 1
            return (1...max(1, totalWeeks)).contains(week) ? week : nil
        }

        if let cw = currentWeek, cw > 0 {
            let today = cal.startOfDay(for: .now)
            let wdToday = cal.component(.weekday, from: today)
            let todayMondayOffset = (wdToday + 5) % 7
            guard let thisMonday = cal.date(byAdding: .day, value: -todayMondayOffset, to: today) else { return nil }
            let diffDays = cal.dateComponents([.day], from: thisMonday, to: targetDay).day ?? 0
            let weekDelta = Int(floor(Double(diffDays) / 7.0))
            let week = cw + weekDelta
            return (1...max(1, totalWeeks)).contains(week) ? week : nil
        }

        return nil
    }

    func agendaItems(on date: Date) -> [AgendaItem] {
        let cal = ExamCountdown.campusCalendar
        let dateKey = Self.campusDateString(from: date)
        let weekday = (cal.component(.weekday, from: date) + 5) % 7 + 1
        let summer = XjtuBellTime.isSummerTime(now: date)
        var result: [AgendaItem] = []

        // 1. Courses scheduled on this calendar date
        if let wk = teachingWeek(for: date) {
            let dayCourses = courses(on: weekday, week: wk)
            for c in dayCourses {
                let startMin = XjtuBellTime.slot(for: c.start, summer: summer)?.startMinuteOfDay ?? (c.start * 60)
                let endMin = XjtuBellTime.slot(for: max(c.start, c.end), summer: summer)?.endMinuteOfDay ?? (startMin + 50)
                let timeText = XjtuBellTime.timeRangeString(startSection: c.start, endSection: c.end, summer: summer)
                let subParts = [
                    "第 \(c.start)-\(c.end) 节",
                    c.teacher.isEmpty ? nil : c.teacher,
                    c.courseType.isEmpty ? nil : c.courseType
                ].compactMap { $0 }
                result.append(AgendaItem(
                    id: "course-\(dateKey)-\(c.id)",
                    title: c.name,
                    subtitle: subParts.joined(separator: " · "),
                    location: c.room,
                    timeRangeText: timeText.isEmpty ? "第 \(c.start)-\(c.end) 节" : timeText,
                    sortMinute: startMin,
                    endMinute: endMin,
                    isAllDay: false,
                    badgeLabel: "课程",
                    accentColor: c.color,
                    kind: .course(c)
                ))
            }
        }

        // 2. Exams on this calendar date
        for exam in exams {
            guard let examDate = ExamCountdown.examDate(for: exam),
                  Self.campusDateString(from: examDate) == dateKey else { continue }
            let parsedStart = ExamCountdown.startMinuteOfDay(for: exam)
            let isAllDayExam = (parsedStart == nil)
            let startMin = parsedStart ?? -1
            let endMin = isAllDayExam ? (24 * 60) : (ExamCountdown.endMinuteOfDay(for: exam) ?? (parsedStart! + 120))
            let seatText = exam.seatNumber.isEmpty ? nil : "座位 \(exam.seatNumber)"
            let sub = [exam.examTime.isEmpty ? "考试时间待定" : exam.examTime, seatText].compactMap { $0 }.joined(separator: " · ")
            result.append(AgendaItem(
                id: "exam-\(dateKey)-\(exam.id)",
                title: exam.courseName,
                subtitle: sub,
                location: exam.location,
                timeRangeText: exam.examTime.isEmpty ? "考试" : exam.examTime,
                sortMinute: startMin,
                endMinute: endMin,
                isAllDay: isAllDayExam,
                badgeLabel: "考试",
                accentColor: Color.campusPink,
                kind: .exam(exam)
            ))
        }

        // 3. User-created custom schedule events on this calendar date
        for ev in customEvents where ev.dateString == dateKey {
            let resolvedEnd = ev.isAllDay ? (24 * 60) : max(ev.startMinute + 1, ev.endMinute)
            result.append(AgendaItem(
                id: "custom-\(ev.id)",
                title: ev.title,
                subtitle: ev.notes,
                location: ev.location,
                timeRangeText: ev.timeRangeText,
                sortMinute: ev.isAllDay ? -1 : ev.startMinute,
                endMinute: resolvedEnd,
                isAllDay: ev.isAllDay,
                badgeLabel: "自建",
                accentColor: ev.colorTag.swiftUIColor,
                kind: .custom(ev)
            ))
        }

        // 4. Sports venue bookings auto-synced from orders
        for slot in venue.activeBookedSlots where slot.dateString == dateKey {
            result.append(AgendaItem(
                id: "venue-\(slot.id)",
                title: slot.venueName,
                subtitle: slot.isPendingPayment ? "待支付 · 请前往体育场馆完成付款" : "体育场馆已预订 · 自动同步",
                location: slot.areaName.isEmpty ? slot.venueName : slot.areaName,
                timeRangeText: slot.timeRangeText,
                sortMinute: slot.startMinute,
                endMinute: slot.endMinute,
                isAllDay: false,
                badgeLabel: "场馆",
                accentColor: slot.isPendingPayment ? Color.campusOrange : Color.campusTeal,
                kind: .venue(slot)
            ))
        }

        return result.sorted { lhs, rhs in
            if lhs.sortMinute != rhs.sortMinute { return lhs.sortMinute < rhs.sortMinute }
            return lhs.title < rhs.title
        }
    }

    /// Returns today's agenda items that have not ended at `now`, sorting timed ongoing/upcoming
    /// items before all-day items so the Home hero card highlights the most actionable next item.
    func remainingAgendaItemsToday(now: Date = .now) -> [AgendaItem] {
        let cal = ExamCountdown.campusCalendar
        let nowMinute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let allToday = agendaItems(on: now)
        let active = allToday.filter { !$0.hasEnded(at: nowMinute) }
        return active.sorted { lhs, rhs in
            if lhs.isAllDay != rhs.isAllDay { return !lhs.isAllDay }
            if lhs.sortMinute != rhs.sortMinute { return lhs.sortMinute < rhs.sortMinute }
            return lhs.title < rhs.title
        }
    }

    func firstAgendaItemTomorrow(now: Date = .now) -> AgendaItem? {
        let cal = ExamCountdown.campusCalendar
        guard let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) else { return nil }
        return agendaItems(on: tomorrow).first
    }

    func agendaIndicators(on date: Date) -> AgendaDayIndicators {
        let cal = ExamCountdown.campusCalendar
        let dateKey = Self.campusDateString(from: date)
        let weekday = (cal.component(.weekday, from: date) + 5) % 7 + 1

        var hasCourse = false
        if let wk = teachingWeek(for: date) {
            hasCourse = !courses(on: weekday, week: wk).isEmpty
        }
        let hasExam = exams.contains { exam in
            guard let d = ExamCountdown.examDate(for: exam) else { return false }
            return Self.campusDateString(from: d) == dateKey
        }
        let hasCustom = customEvents.contains { $0.dateString == dateKey }
        let hasVenue = venue.activeBookedSlots.contains { $0.dateString == dateKey }
        return AgendaDayIndicators(hasCourse: hasCourse, hasExam: hasExam, hasCustom: hasCustom, hasVenue: hasVenue)
    }

    func upcomingAgendaGroups(daysAhead: Int = 14) -> [AgendaDayGroup] {
        let cal = ExamCountdown.campusCalendar
        let today = cal.startOfDay(for: .now)
        var groups: [AgendaDayGroup] = []
        var seenDates = Set<String>()

        for offset in 0..<max(1, daysAhead) {
            guard let day = cal.date(byAdding: .day, value: offset, to: today) else { continue }
            let key = Self.campusDateString(from: day)
            seenDates.insert(key)
            let items = agendaItems(on: day)
            if !items.isEmpty {
                groups.append(AgendaDayGroup(date: day, dateString: key, items: items))
            }
        }

        // Also include any future exams or custom events beyond the 14-day window
        var extraDates: [Date] = []
        for exam in exams {
            if let d = ExamCountdown.examDate(for: exam) {
                let day = cal.startOfDay(for: d)
                let key = Self.campusDateString(from: day)
                if day >= today && !seenDates.contains(key) {
                    seenDates.insert(key)
                    extraDates.append(day)
                }
            }
        }
        for ev in customEvents {
            if let d = ExamCountdown.parseDate(ev.dateString) {
                let day = cal.startOfDay(for: d)
                let key = Self.campusDateString(from: day)
                if day >= today && !seenDates.contains(key) {
                    seenDates.insert(key)
                    extraDates.append(day)
                }
            }
        }
        for slot in venue.activeBookedSlots {
            if let d = ExamCountdown.parseDate(slot.dateString) {
                let day = cal.startOfDay(for: d)
                let key = Self.campusDateString(from: day)
                if day >= today && !seenDates.contains(key) {
                    seenDates.insert(key)
                    extraDates.append(day)
                }
            }
        }
        for day in extraDates.sorted() {
            let key = Self.campusDateString(from: day)
            let items = agendaItems(on: day)
            if !items.isEmpty {
                groups.append(AgendaDayGroup(date: day, dateString: key, items: items))
            }
        }

        return groups.sorted { $0.date < $1.date }
    }
}

struct CampusAttendanceAlertBanner: Identifiable, Equatable {
    let id: String
    let courseName: String
    let room: String
    let title: String
    let detail: String
    let isPostStart: Bool
}

extension Color {
    /// Primary accent — shifts with the time-of-day emotional phase (see `CampusTheme`).
    static var campusBlue: Color { Color(uiColor: CampusTheme.dynamicAccent) }
    /// Stable brand blue used for course category coloring.
    static let campusCourseBlue = Color(red: 0.20, green: 0.36, blue: 0.91)
    static var campusInk: Color { Color(uiColor: CampusTheme.dynamicInk) }
    static var campusMuted: Color { Color(uiColor: CampusTheme.dynamicMuted) }
    static var campusCanvas: Color { Color(uiColor: CampusTheme.dynamicCanvas) }
    static var campusSurface: Color { Color(uiColor: CampusTheme.dynamicSurface) }
    static var campusHairline: Color { Color(uiColor: CampusTheme.dynamicHairline) }
    static var campusTabBar: Color { Color(uiColor: CampusTheme.dynamicTabBar) }
    static let campusOrange = Color(red: 0.97, green: 0.56, blue: 0.25)
    static let campusPurple = Color(red: 0.52, green: 0.40, blue: 0.88)
    static let campusGreen = Color(red: 0.20, green: 0.67, blue: 0.50)
    static let campusPink = Color(red: 0.89, green: 0.36, blue: 0.57)
    static let campusTeal = Color(red: 0.12, green: 0.60, blue: 0.72)
    static let campusWarm = Color(red: 0.94, green: 0.64, blue: 0.42)
    static let campusSage = Color(red: 0.34, green: 0.66, blue: 0.56)
}
