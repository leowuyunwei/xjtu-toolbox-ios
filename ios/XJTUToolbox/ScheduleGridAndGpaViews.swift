import Foundation
import SwiftUI
import UIKit

// MARK: - 1. Weekly 7x11 Schedule Grid

struct WeeklyScheduleGridView: View {
    let courses: [Course]
    let week: Int
    let termMonday: Date?
    var holidays: [String: String] = [:]
    let onSelectCourse: (Course) -> Void

    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]
    private let sectionCount = 11
    private let gutterWidth: CGFloat = 34
    private let rowHeight: CGFloat = 54

    private struct PlacedCourse: Identifiable {
        var id: String { "\(course.id)-\(laneIndex)-\(laneCount)" }
        let course: Course
        let laneIndex: Int
        let laneCount: Int
    }

    private var weekDates: [Date?] {
        guard let termMonday else { return Array(repeating: nil, count: 7) }
        let cal = ExamCountdown.campusCalendar
        let baseOffset = max(0, week - 1) * 7
        return (0..<7).map { dayOffset in
            cal.date(byAdding: .day, value: baseOffset + dayOffset, to: termMonday)
        }
    }

    private func placedCourses(for weekday: Int) -> [PlacedCourse] {
        let dayList = courses
            .filter { $0.weekday == weekday }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                return lhs.name < rhs.name
            }
        guard !dayList.isEmpty else { return [] }

        // Partition into connected overlap clusters so non-overlapping slots keep full column width.
        var clusters: [[Course]] = []
        var currentCluster: [Course] = []
        var clusterMaxEnd = 0
        for item in dayList {
            if currentCluster.isEmpty || item.start <= clusterMaxEnd {
                currentCluster.append(item)
                clusterMaxEnd = max(clusterMaxEnd, item.end)
            } else {
                clusters.append(currentCluster)
                currentCluster = [item]
                clusterMaxEnd = item.end
            }
        }
        if !currentCluster.isEmpty { clusters.append(currentCluster) }

        var placed: [PlacedCourse] = []
        for cluster in clusters {
            var laneEnds: [Int] = []
            var assigned: [(Course, Int)] = []
            for item in cluster {
                if let reusable = laneEnds.firstIndex(where: { $0 < item.start }) {
                    laneEnds[reusable] = item.end
                    assigned.append((item, reusable))
                } else {
                    laneEnds.append(item.end)
                    assigned.append((item, laneEnds.count - 1))
                }
            }
            let totalLanes = max(1, laneEnds.count)
            for (item, lane) in assigned {
                placed.append(PlacedCourse(course: item, laneIndex: lane, laneCount: totalLanes))
            }
        }
        return placed
    }

    var body: some View {
        let dates = weekDates
        let cal = ExamCountdown.campusCalendar
        let isSummer = dates.first.flatMap { $0 }.map { XjtuBellTime.isSummerTime(now: $0) } ?? XjtuBellTime.isSummerTime()
        let uniqueCourseCount = Set(courses.map { $0.courseCode.isEmpty ? $0.name : $0.courseCode }).count
        let totalSections = courses.reduce(0) { acc, c in
            let s = min(max(1, c.start), sectionCount)
            let e = min(max(s, c.end), sectionCount)
            return acc + (e - s + 1)
        }

        VStack(spacing: 0) {
            // Day-of-week header
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: gutterWidth, height: 38)
                ForEach(0..<7, id: \.self) { idx in
                    let dt = dates[idx]
                    let isToday = dt.map { cal.isDate($0, inSameDayAs: .now) } ?? false
                    let holidayName = dt.flatMap { holidays[CampusStore.campusDateString(from: $0)] }
                    let compactHoliday = holidayName.map { $0.replacingOccurrences(of: "节", with: "") }
                    VStack(spacing: 2) {
                        Text("周\(weekdayNames[idx])")
                            .font(.system(size: 11, weight: isToday ? .bold : .semibold))
                            .foregroundStyle(isToday ? Color.campusBlue : (holidayName != nil ? Color.campusOrange : Color.campusInk))
                        if let dt {
                            Text(Self.shortDayMonth(dt))
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(isToday ? Color.campusBlue : Color.campusMuted)
                        }
                        if let compactHoliday, !compactHoliday.isEmpty {
                            Text(String(compactHoliday.prefix(3)))
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Color.campusOrange)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        isToday
                            ? Color.campusBlue.opacity(0.10)
                            : (holidayName != nil ? Color.campusOrange.opacity(0.08) : Color.clear),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(Color.campusSurface)

            Divider()

            GeometryReader { geo in
                let colWidth = max(24, (geo.size.width - gutterWidth) / 7.0)
                let totalHeight = CGFloat(sectionCount) * rowHeight

                ZStack(alignment: .topLeading) {
                    // Horizontal section grid lines + left gutter labels
                    ForEach(1...sectionCount, id: \.self) { sec in
                        let y = CGFloat(sec - 1) * rowHeight
                        let slot = XjtuBellTime.slot(for: sec, summer: isSummer)
                        HStack(spacing: 0) {
                            VStack(spacing: 1) {
                                Text("\(sec)")
                                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                                    .foregroundStyle(Color.campusInk)
                                if let startText = slot?.startText {
                                    Text(startText)
                                        .font(.system(size: 8.5, design: .monospaced))
                                        .foregroundStyle(Color.campusMuted)
                                }
                            }
                            .frame(width: gutterWidth, height: rowHeight)

                            Rectangle()
                                .fill(Color.campusHairline)
                                .frame(height: (sec == 5 || sec == 9) ? 1.5 : 0.6)
                                .frame(maxWidth: .infinity, maxHeight: rowHeight, alignment: .top)
                        }
                        .offset(y: y)
                    }

                    // Course cards overlay
                    ForEach(1...7, id: \.self) { weekday in
                        let xCol = gutterWidth + CGFloat(weekday - 1) * colWidth
                        ForEach(placedCourses(for: weekday)) { item in
                            let c = item.course
                            let clampedStart = min(max(1, c.start), sectionCount)
                            let clampedEnd = min(max(clampedStart, c.end), sectionCount)
                            let span = clampedEnd - clampedStart + 1
                            let y = CGFloat(clampedStart - 1) * rowHeight + 1.5
                            let h = max(26, CGFloat(span) * rowHeight - 3)
                            let laneW = colWidth / CGFloat(item.laneCount)
                            let x = xCol + CGFloat(item.laneIndex) * laneW + 1.5
                            let w = max(16, laneW - 3)

                            Button {
                                onSelectCourse(c)
                            } label: {
                                HStack(spacing: 0) {
                                    Rectangle()
                                        .fill(c.color)
                                        .frame(width: 2.5)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(c.name)
                                            .font(.system(size: span >= 2 ? 10.5 : 9.5, weight: .semibold))
                                            .foregroundStyle(Color.campusInk)
                                            .lineLimit(span >= 2 ? 3 : 2)
                                            .multilineTextAlignment(.leading)
                                        if !c.room.isEmpty {
                                            Text(c.room)
                                                .font(.system(size: 8.5, weight: .medium))
                                                .foregroundStyle(Color.campusMuted)
                                                .lineLimit(span >= 2 ? 2 : 1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 3.5)
                                    .padding(.vertical, 4)
                                    Spacer(minLength: 0)
                                }
                                .frame(width: w, height: h, alignment: .topLeading)
                                .background(c.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .stroke(c.color.opacity(0.28), lineWidth: 0.6)
                                )
                            }
                            .buttonStyle(.plain)
                            .offset(x: x, y: y)
                        }
                    }

                    // Live current-time indicator (only re-evaluates this thin overlay every 60s)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        if let todayIdx = dates.firstIndex(where: { $0.map { cal.isDate($0, inSameDayAs: context.date) } ?? false }),
                           let y = currentTimeIndicatorOffset(now: context.date, isSummer: isSummer) {
                            let xToday = gutterWidth + CGFloat(todayIdx) * colWidth
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.campusPink.opacity(0.22))
                                    .frame(width: max(0, geo.size.width - gutterWidth), height: 1)
                                    .offset(x: gutterWidth, y: 0)

                                Rectangle()
                                    .fill(Color.campusPink)
                                    .frame(width: colWidth, height: 2)
                                    .offset(x: xToday, y: 0)

                                Circle()
                                    .fill(Color.campusPink)
                                    .frame(width: 6, height: 6)
                                    .offset(x: xToday - 3, y: 0)
                            }
                            .offset(y: y)
                            .allowsHitTesting(false)
                        }
                    }
                }
                .frame(width: geo.size.width, height: totalHeight, alignment: .topLeading)
            }
            .frame(height: CGFloat(sectionCount) * rowHeight)
            .padding(.horizontal, 6)
            .padding(.bottom, 6)

            Divider()

            HStack {
                Text("本周共 \(uniqueCourseCount) 门课 · \(totalSections) 节")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.campusMuted)
                Spacer()
                Text(isSummer ? "夏季作息" : "冬季作息")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.campusMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.campusSurface)
        }
        .campusCard()
    }

    private func currentTimeIndicatorOffset(now: Date, isSummer: Bool) -> CGFloat? {
        let cal = ExamCountdown.campusCalendar
        let comps = cal.dateComponents([.hour, .minute], from: now)
        let nowMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        guard let first = XjtuBellTime.slot(for: 1, summer: isSummer),
              let last = XjtuBellTime.slot(for: sectionCount, summer: isSummer),
              nowMinutes >= first.startMinuteOfDay,
              nowMinutes <= last.endMinuteOfDay else {
            return nil
        }
        for sec in 1...sectionCount {
            guard let slot = XjtuBellTime.slot(for: sec, summer: isSummer) else { continue }
            if nowMinutes >= slot.startMinuteOfDay && nowMinutes <= slot.endMinuteOfDay {
                let duration = max(1, slot.endMinuteOfDay - slot.startMinuteOfDay)
                let progress = CGFloat(nowMinutes - slot.startMinuteOfDay) / CGFloat(duration)
                return (CGFloat(sec - 1) + progress) * rowHeight
            }
            if nowMinutes < slot.startMinuteOfDay {
                return CGFloat(sec - 1) * rowHeight
            }
        }
        return nil
    }

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "M/d"
        return f
    }()

    private static func shortDayMonth(_ date: Date) -> String {
        shortDateFormatter.string(from: date)
    }
}

// MARK: - 2. Course Detail Sheet + Siyuan LMS Course Linking

struct CourseDetailSheet: View {
    let course: Course
    let scheduleChanges: [ScheduleChangeEvent]
    @ObservedObject var lms: LmsStore
    @EnvironmentObject private var store: CampusStore
    @Environment(\.dismiss) private var dismiss
    @State private var isSyncingLms = false

    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]

    private var matchingChanges: [ScheduleChangeEvent] {
        scheduleChanges.filter { ev in
            (!course.courseCode.isEmpty && ev.courseCode == course.courseCode) || ev.courseName == course.name
        }
    }

    private var matchedLmsCourse: LmsCourseItem? {
        let targetCode = course.courseCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetName = Self.normalizeCourseName(course.name)
        if !targetCode.isEmpty,
           let byCode = lms.courses.first(where: { $0.courseCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == targetCode }) {
            return byCode
        }
        if !targetName.isEmpty {
            if let exact = lms.courses.first(where: { Self.normalizeCourseName($0.name) == targetName }) {
                return exact
            }
            if let fuzzy = lms.courses.first(where: {
                let n = Self.normalizeCourseName($0.name)
                return n.contains(targetName) || targetName.contains(n)
            }) {
                return fuzzy
            }
        }
        return nil
    }

    private static func normalizeCourseName(_ raw: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: #"（[^）]*）"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var cleanedTextbookQuery: String {
        let stripped = course.name
            .replacingOccurrences(of: #"（[^）]*）"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? course.name : stripped
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            if !course.courseType.isEmpty {
                                Text(course.courseType)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.22), in: Capsule())
                            }
                            if !course.courseCode.isEmpty {
                                Text(course.courseCode)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(Color.white.opacity(0.88))
                            }
                        }

                        Text(course.name)
                            .font(.title2.bold())
                            .foregroundStyle(Color.white)

                        if !course.teacher.isEmpty {
                            Label(course.teacher, systemImage: "person.fill")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color.white.opacity(0.95))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .background(
                        LinearGradient(
                            colors: [course.color, course.color.opacity(0.76)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 22)
                    )

                    VStack(alignment: .leading, spacing: 12) {
                        detailRow(
                            icon: "clock.fill",
                            title: "上课时间",
                            value: "星期\(weekdayNames[max(0, min(6, course.weekday - 1))]) 第 \(course.start)-\(course.end) 节" + (course.timeRangeText.isEmpty ? "" : "（\(course.timeRangeText)）")
                        )
                        Divider()
                        detailRow(
                            icon: "mappin.and.ellipse",
                            title: "上课地点",
                            value: course.room.isEmpty ? "未公布教室" : course.room
                        )
                        Divider()
                        detailRow(
                            icon: "calendar",
                            title: "教学周次",
                            value: course.weeksText.isEmpty ? "未知周次" : course.weeksText
                        )
                    }
                    .padding(16)
                    .campusCard()

                    // Siyuan LMS Course Link
                    if let lmsCourse = matchedLmsCourse {
                        NavigationLink {
                            LmsCourseDetailView(
                                lms: lms,
                                courseId: lmsCourse.id,
                                courseTitle: lmsCourse.name,
                                initialHighlightActivityId: nil
                            )
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "book.pages.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.white)
                                    .frame(width: 42, height: 42)
                                    .background(Color.campusTeal, in: RoundedRectangle(cornerRadius: 12))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("直达思源学堂课程")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Color.campusInk)
                                    Text(lmsCourse.name)
                                        .font(.caption)
                                        .foregroundStyle(Color.campusMuted)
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
                    } else if lms.courses.isEmpty {
                        Button {
                            Task {
                                isSyncingLms = true
                                await lms.refreshAll()
                                isSyncingLms = false
                            }
                        } label: {
                            HStack(spacing: 10) {
                                if isSyncingLms {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "book.pages")
                                        .foregroundStyle(Color.campusTeal)
                                }
                                Text(isSyncingLms ? "正在匹配思源学堂课程…" : "尝试匹配思源学堂对应课程")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusBlue)
                                Spacer()
                            }
                            .padding(15)
                            .campusCard()
                        }
                        .buttonStyle(.plain)
                        .disabled(isSyncingLms)
                    }

                    NavigationLink {
                        CampusTextbookView(textbookStore: store.textbook, initialQuery: cleanedTextbookQuery)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "books.vertical.fill")
                                .font(.title3)
                                .foregroundStyle(Color.white)
                                .frame(width: 42, height: 42)
                                .background(Color.campusOrange, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("查找本课程电子教材")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text("在交大教材教参库检索「\(cleanedTextbookQuery)」")
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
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

                    NavigationLink {
                        StudyArchiveView(archiveStore: store.studyArchive, initialQuery: cleanedTextbookQuery)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.title3)
                                .foregroundStyle(Color.white)
                                .frame(width: 42, height: 42)
                                .background(Color.campusTeal, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("查找复习资料与历年卷")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text("在学辅资料库检索「\(cleanedTextbookQuery)」")
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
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

                    if !course.room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        NavigationLink {
                            CampusMapView(initialQuery: course.room)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "map.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.white)
                                    .frame(width: 42, height: 42)
                                    .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 12))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("在校园地图中查看教室位置")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Color.campusInk)
                                    Text("定位「\(course.room)」· 步行参考与苹果地图导航")
                                        .font(.caption)
                                        .foregroundStyle(Color.campusMuted)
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

                    Button {
                        Task {
                            await store.liveActivity.startOrUpdateCourse(
                                course,
                                termMonday: store.termMondayDate(),
                                totalWeeks: store.totalWeeks
                            )
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .background(Color.campusPurple, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("固定本课程到灵动岛")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text(store.liveActivity.statusMessage ?? "开场前 30 分钟内立即上岛，更早则自动预约 30 分钟前上岛")
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(Color.campusPurple)
                        }
                        .padding(15)
                        .campusCard()
                    }
                    .buttonStyle(.plain)

                    if !matchingChanges.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("相关调停补课记录")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            ForEach(matchingChanges) { ev in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(ev.kind.label)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(ev.kind == .cancelled ? Color.campusOrange : Color.campusBlue)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background((ev.kind == .cancelled ? Color.campusOrange : Color.campusBlue).opacity(0.12), in: Capsule())
                                    VStack(alignment: .leading, spacing: 3) {
                                        if (1...7).contains(ev.fromDay), ev.fromStart > 0 {
                                            Text("原：周\(weekdayNames[ev.fromDay - 1]) 第\(ev.fromStart)-\(ev.fromEnd)节 \(ev.fromLocation)")
                                                .font(.caption)
                                                .foregroundStyle(Color.campusMuted)
                                        }
                                        if (1...7).contains(ev.toDay), ev.toStart > 0, ev.kind != .cancelled {
                                            Text("新：周\(weekdayNames[ev.toDay - 1]) 第\(ev.toStart)-\(ev.toEnd)节 \(ev.toLocation)")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(Color.campusInk)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(16)
                        .campusCard()
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("课程详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func detailRow(icon: String, title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(course.color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
                Text(value)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.campusInk)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 3. RFC 5545 `.ics` Calendar Exporter & Share Sheet

struct ExportedIcsFile: Identifiable {
    var id: String { url.absoluteString }
    let url: URL
}

enum ScheduleICSExporter {
    enum ExportError: LocalizedError {
        case missingTermStartDate
        case emptySchedule

        var errorDescription: String? {
            switch self {
            case .missingTermStartDate: "暂无学期开学日期，请先刷新教务课表后再导出日历。"
            case .emptySchedule: "当前没有可导出的课程或考试。"
            }
        }
    }

    private static let icsDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f
    }()

    private static let icsDateOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    private static let utcStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    static func exportURL(
        courses: [Course],
        exams: [Exam],
        termMonday: Date?,
        termCode: String?,
        totalWeeks: Int
    ) throws -> URL {
        guard !courses.isEmpty || !exams.isEmpty else {
            throw ExportError.emptySchedule
        }
        if !courses.isEmpty && termMonday == nil {
            throw ExportError.missingTermStartDate
        }

        let cal = ExamCountdown.campusCalendar
        let dtStamp = utcStampFormatter.string(from: Date())
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//XJTU Toolbox iOS//Schedule Export//CN",
            "CALSCALE:GREGORIAN",
            "X-WR-CALNAME:西交课表与考试",
            "X-WR-TIMEZONE:Asia/Shanghai",
            "BEGIN:VTIMEZONE",
            "TZID:Asia/Shanghai",
            "BEGIN:STANDARD",
            "TZOFFSETFROM:+0800",
            "TZOFFSETTO:+0800",
            "TZNAME:CST",
            "DTSTART:19700101T000000",
            "END:STANDARD",
            "END:VTIMEZONE"
        ]

        if let termMonday {
            let cappedWeeks = max(1, totalWeeks)
            for c in courses {
                let weeks = c.activeWeeks(maxWeek: cappedWeeks)
                for wk in weeks {
                    let dayOffset = (wk - 1) * 7 + (c.weekday - 1)
                    guard let occurrenceDay = cal.date(byAdding: .day, value: dayOffset, to: termMonday) else { continue }
                    let summer = XjtuBellTime.isSummerTime(now: occurrenceDay)
                    let startSlot = XjtuBellTime.slot(for: c.start, summer: summer)
                    let endSlot = XjtuBellTime.slot(for: max(c.start, c.end), summer: summer)
                    let startMin = startSlot?.startMinuteOfDay ?? (c.start * 60)
                    let endMin = endSlot?.endMinuteOfDay ?? (startMin + 50)
                    guard let dtStart = cal.date(bySettingHour: startMin / 60, minute: startMin % 60, second: 0, of: occurrenceDay),
                          let dtEnd = cal.date(bySettingHour: endMin / 60, minute: endMin % 60, second: 0, of: occurrenceDay) else {
                        continue
                    }
                    let uid = stableUID(seed: "course|\(c.id)|w\(wk)")
                    let descParts = [
                        "第 \(wk) 周 · 第 \(c.start)-\(c.end) 节",
                        c.teacher.isEmpty ? nil : "教师：\(c.teacher)",
                        c.courseType.isEmpty ? nil : c.courseType
                    ].compactMap { $0 }
                    lines.append("BEGIN:VEVENT")
                    lines.append("UID:\(uid)")
                    lines.append("DTSTAMP:\(dtStamp)")
                    lines.append("DTSTART;TZID=Asia/Shanghai:\(icsDateTimeFormatter.string(from: dtStart))")
                    lines.append("DTEND;TZID=Asia/Shanghai:\(icsDateTimeFormatter.string(from: dtEnd))")
                    lines.append("SUMMARY:\(escapeICS(c.name))")
                    if !c.room.isEmpty {
                        lines.append("LOCATION:\(escapeICS(c.room))")
                    }
                    lines.append("DESCRIPTION:\(escapeICS(descParts.joined(separator: " | ")))")
                    lines.append("END:VEVENT")
                }
            }
        }

        for exam in exams {
            guard let examDay = ExamCountdown.examDate(for: exam) else { continue }
            let uid = stableUID(seed: "exam|\(exam.id)")
            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(uid)")
            lines.append("DTSTAMP:\(dtStamp)")
            var wroteTimedEvent = false
            if let sMin = ExamCountdown.startMinuteOfDay(for: exam) {
                let eMin = max(sMin + 30, ExamCountdown.endMinuteOfDay(for: exam) ?? (sMin + 120))
                if let dtStart = cal.date(bySettingHour: sMin / 60, minute: sMin % 60, second: 0, of: examDay),
                   let dtEnd = cal.date(bySettingHour: min(23 * 60 + 59, eMin) / 60, minute: min(23 * 60 + 59, eMin) % 60, second: 0, of: examDay) {
                    lines.append("DTSTART;TZID=Asia/Shanghai:\(icsDateTimeFormatter.string(from: dtStart))")
                    lines.append("DTEND;TZID=Asia/Shanghai:\(icsDateTimeFormatter.string(from: dtEnd))")
                    wroteTimedEvent = true
                }
            }
            if !wroteTimedEvent {
                lines.append("DTSTART;VALUE=DATE:\(icsDateOnlyFormatter.string(from: examDay))")
                if let nextDay = cal.date(byAdding: .day, value: 1, to: examDay) {
                    lines.append("DTEND;VALUE=DATE:\(icsDateOnlyFormatter.string(from: nextDay))")
                }
            }
            lines.append("SUMMARY:\(escapeICS("考试：\(exam.courseName)"))")
            let seatLoc = [exam.location, exam.seatNumber.isEmpty ? nil : "座位 \(exam.seatNumber)"].compactMap { $0 }.joined(separator: " · ")
            if !seatLoc.isEmpty {
                lines.append("LOCATION:\(escapeICS(seatLoc))")
            }
            if !exam.examTime.isEmpty {
                lines.append("DESCRIPTION:\(escapeICS(exam.examTime))")
            }
            lines.append("END:VEVENT")
        }

        lines.append("END:VCALENDAR")
        let content = lines.joined(separator: "\r\n") + "\r\n"
        let cleanTerm = (termCode?.isEmpty == false ? termCode! : "current")
            .replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xjtu-schedule-\(cleanTerm).ics")
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func escapeICS(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func stableUID(seed: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "xjtu-%016llx@toolbox.ios", hash)
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 4. GPA Simulator Sheet

struct SimulatedGradeItem: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let credits: Double
    let points: Double
    let label: String
}

enum GradeSortOption: String, CaseIterable, Identifiable {
    case defaultOrder
    case pointsDesc
    case scoreDesc
    case creditsDesc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .defaultOrder: "默认顺序"
        case .pointsDesc: "绩点由高到低"
        case .scoreDesc: "分数由高到低"
        case .creditsDesc: "学分由高到低"
        }
    }
}

struct GpaSimulatorSheet: View {
    let grades: [Grade]
    @Environment(\.dismiss) private var dismiss

    @State private var excludedIds: Set<String> = []
    @State private var simulatedItems: [SimulatedGradeItem] = []
    @State private var draftName: String = ""
    @State private var draftCredits: Double = 2.0
    @State private var selectedPresetIndex: Int = 1 // A (4.0)
    @State private var useNumericScore = false
    @State private var draftNumericScore: String = "90"

    private let presets: [(label: String, points: Double)] = [
        ("A+ (4.3)", 4.3),
        ("A (4.0)", 4.0),
        ("A- (3.7)", 3.7),
        ("B+ (3.3)", 3.3),
        ("B (3.0)", 3.0),
        ("B- (2.7)", 2.7),
        ("C+ (2.3)", 2.3),
        ("C (2.0)", 2.0),
        ("D (1.0)", 1.0)
    ]

    private var eligibleRealGrades: [Grade] {
        grades.filter { $0.countsTowardGPA && $0.credits > 0 }
    }

    private var baselineGPA: Double {
        CampusStore.calculateGPA(for: grades)
    }

    private var parsedNumericScore: Double? {
        let trimmed = draftNumericScore.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), (0...100).contains(value) else { return nil }
        return value
    }

    private var canAddSimulatedCourse: Bool {
        !useNumericScore || parsedNumericScore != nil
    }

    private var simulatedResult: (gpa: Double, credits: Double) {
        var totalPoints = 0.0
        var totalCredits = 0.0
        for g in eligibleRealGrades where !excludedIds.contains(g.id) {
            totalPoints += g.points * g.credits
            totalCredits += g.credits
        }
        for s in simulatedItems where s.credits > 0 {
            totalPoints += s.points * s.credits
            totalCredits += s.credits
        }
        guard totalCredits > 0 else { return (0, 0) }
        return (totalPoints / totalCredits, totalCredits)
    }

    var body: some View {
        let sim = simulatedResult
        let delta = sim.gpa - baselineGPA

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Comparison card
                    VStack(alignment: .leading, spacing: 12) {
                        Text("GPA 模拟测算")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.88))

                        HStack(alignment: .lastTextBaseline) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(sim.credits > 0 ? String(format: "%.3f", sim.gpa) : "—")
                                    .font(.system(size: 40, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.white)
                                Text("模拟后 GPA · 共 \(sim.credits.formatted()) 学分")
                                    .font(.caption)
                                    .foregroundStyle(Color.white.opacity(0.85))
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(String(format: "当前 %.3f", baselineGPA))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.white.opacity(0.9))
                                if abs(delta) >= 0.0005 {
                                    Text(String(format: "%@%.3f", delta >= 0 ? "+" : "", delta))
                                        .font(.caption.bold().monospacedDigit())
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(Color.white.opacity(0.24), in: Capsule())
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .background(
                        LinearGradient(
                            colors: [Color.campusPurple, Color.campusBlue],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 22)
                    )

                    // Add hypothetical course
                    VStack(alignment: .leading, spacing: 12) {
                        Text("添加预估课程")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.campusInk)

                        TextField("课程名称（如：概率论与数理统计）", text: $draftName)
                            .padding(10)
                            .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))

                        HStack {
                            Text("学分：\(draftCredits, specifier: "%.1f")")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                            Stepper("", value: $draftCredits, in: 0.5...12.0, step: 0.5)
                                .labelsHidden()
                        }

                        Toggle("按百分制分数换算绩点", isOn: $useNumericScore)
                            .font(.caption.weight(.medium))
                            .tint(Color.campusBlue)

                        if useNumericScore {
                            HStack {
                                TextField("分数 (0-100)", text: $draftNumericScore)
                                    .keyboardType(.decimalPad)
                                    .padding(10)
                                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
                                if let scoreVal = parsedNumericScore {
                                    let pts = Self.xjtuPoints(forScore: scoreVal)
                                    Text("约 \(String(format: "%.1f", pts)) 绩点")
                                        .font(.caption.bold())
                                        .foregroundStyle(Color.campusBlue)
                                        .padding(.horizontal, 10)
                                } else {
                                    Text("请输入 0–100 分")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.campusOrange)
                                        .padding(.horizontal, 10)
                                }
                            }
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 7) {
                                    ForEach(presets.indices, id: \.self) { idx in
                                        let active = selectedPresetIndex == idx
                                        Button {
                                            selectedPresetIndex = idx
                                        } label: {
                                            Text(presets[idx].label)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(active ? Color.white : Color.campusInk)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 7)
                                                .background(active ? Color.campusBlue : Color.campusCanvas, in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }

                        Button {
                            addSimulatedCourse()
                        } label: {
                            Label("加入模拟列表", systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(canAddSimulatedCourse ? Color.campusBlue : Color.campusBlue.opacity(0.45), in: Capsule())
                        }
                        .disabled(!canAddSimulatedCourse)
                    }
                    .padding(16)
                    .campusCard()

                    if !simulatedItems.isEmpty {
                        SectionTitle(title: "已添加模拟课程", subtitle: "共 \(simulatedItems.count) 门")
                        ForEach(simulatedItems) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.campusInk)
                                    Text("\(item.credits.formatted()) 学分 · \(item.label)")
                                        .font(.caption)
                                        .foregroundStyle(Color.campusMuted)
                                }
                                Spacer()
                                Button {
                                    simulatedItems.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(Color.campusOrange)
                                        .padding(6)
                                }
                            }
                            .padding(13)
                            .campusCard()
                        }
                    }

                    if !eligibleRealGrades.isEmpty {
                        HStack {
                            SectionTitle(title: "已有成绩权重调整", subtitle: "取消勾选可试算剔除该课后的 GPA")
                            Spacer()
                            if !excludedIds.isEmpty {
                                Button("全选") { excludedIds.removeAll() }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusBlue)
                            }
                        }

                        ForEach(eligibleRealGrades) { g in
                            let included = !excludedIds.contains(g.id)
                            Button {
                                if included { excludedIds.insert(g.id) } else { excludedIds.remove(g.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: included ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(included ? Color.campusBlue : Color.campusMuted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(g.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(included ? Color.campusInk : Color.campusMuted)
                                            .lineLimit(1)
                                        Text("\(g.credits.formatted()) 学分 · 绩点 \(String(format: "%.2f", g.points))")
                                            .font(.caption2)
                                            .foregroundStyle(Color.campusMuted)
                                    }
                                    Spacer()
                                    Text(g.score)
                                        .font(.subheadline.bold().monospacedDigit())
                                        .foregroundStyle(included ? Color.campusInk : Color.campusMuted)
                                }
                                .padding(13)
                                .campusCard()
                                .opacity(included ? 1.0 : 0.65)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("GPA 模拟器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !excludedIds.isEmpty || !simulatedItems.isEmpty {
                        Button("重置") {
                            excludedIds.removeAll()
                            simulatedItems.removeAll()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func addSimulatedCourse() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "模拟课程 #\(simulatedItems.count + 1)" : trimmed
        let pts: Double
        let label: String
        if useNumericScore {
            guard let s = parsedNumericScore else { return }
            pts = Self.xjtuPoints(forScore: s)
            label = String(format: "%.0f 分 (%.1f)", s, pts)
        } else {
            let preset = presets[selectedPresetIndex]
            pts = preset.points
            label = preset.label
        }
        simulatedItems.append(SimulatedGradeItem(name: title, credits: draftCredits, points: pts, label: label))
        draftName = ""
    }

    private static func xjtuPoints(forScore score: Double) -> Double {
        switch score {
        case 95...: return 4.3
        case 90..<95: return 4.0
        case 85..<90: return 3.7
        case 81..<85: return 3.3
        case 78..<81: return 3.0
        case 75..<78: return 2.7
        case 72..<75: return 2.3
        case 68..<72: return 2.0
        case 64..<68: return 1.7
        case 60..<64: return 1.0
        default: return 0.0
        }
    }
}
