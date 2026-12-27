import Foundation
import SwiftUI
import UIKit

// MARK: - Semester Study Review Report (pure local aggregation over real synced data)

struct CampusTermReportSummary {
    let termCode: String
    let displayTerm: String
    let gradeCount: Int
    let termCredits: Double
    let termGPA: Double
    let overallGPA: Double
    let termWeightedScore: Double?
    let highestGrade: Grade?
    let scoreBuckets: [(label: String, count: Int, tint: Color)]
    let courseCount: Int
    let weeklySlots: Int
    let morningEightCount: Int
    let weekdayCounts: [Int]
    let topBuildings: [(name: String, count: Int)]
    let examCount: Int
    let attendanceRate: Double?
    let fitnessSummary: String?
    let mealReport: CampusMealReport?

    var gpaDeltaText: String? {
        guard gradeCount > 0, overallGPA > 0 else { return nil }
        let delta = termGPA - overallGPA
        if abs(delta) < 0.005 { return "与总绩点持平" }
        return String(format: "%@总绩点 %.2f", delta > 0 ? "高于" : "低于", abs(delta))
    }

    @MainActor
    static func build(
        termCode: String,
        store: CampusStore
    ) -> CampusTermReportSummary {
        let termGrades = store.grades.filter { $0.termCode == termCode }
        let termGPA = CampusStore.calculateGPA(for: termGrades)
        let termScore = CampusStore.calculateWeightedScore(for: termGrades)
        let termCredits = termGrades.reduce(0.0) { $0 + $1.credits }
        let highest = termGrades
            .filter { $0.numericScore != nil }
            .max(by: { ($0.numericScore ?? 0) < ($1.numericScore ?? 0) })

        var b90 = 0
        var b80 = 0
        var b70 = 0
        var b60 = 0
        var bOther = 0
        for g in termGrades {
            if let s = g.numericScore {
                if s >= 90 { b90 += 1 }
                else if s >= 80 { b80 += 1 }
                else if s >= 70 { b70 += 1 }
                else if s >= 60 { b60 += 1 }
                else { bOther += 1 }
            } else {
                bOther += 1
            }
        }
        let buckets: [(label: String, count: Int, tint: Color)] = [
            ("90+", b90, Color.campusGreen),
            ("80-89", b80, Color.campusBlue),
            ("70-79", b70, Color.campusTeal),
            ("60-69", b60, Color.campusOrange),
            ("其他", bOther, Color.campusPurple)
        ]

        let matchesCurrentTerm = (store.termCode == termCode)
        let termCourses = matchesCurrentTerm ? store.courses : store.courses.filter { $0.termCode == termCode }
        let uniqueCourseNames = Set(termCourses.map(\.name))
        var weekdayCounts = Array(repeating: 0, count: 7)
        var morningEight = 0
        var buildingCounts: [String: Int] = [:]
        var weeklySlots = 0

        for c in termCourses {
            if (1...7).contains(c.weekday) {
                weekdayCounts[c.weekday - 1] += max(1, c.end - c.start + 1)
            }
            weeklySlots += max(1, c.end - c.start + 1)
            if c.start == 1 {
                morningEight += 1
            }
            let b = CampusMaps.buildingOf(c.room)
            if !b.isEmpty {
                buildingCounts[b, default: 0] += 1
            }
        }
        let topBuildings = buildingCounts
            .sorted { $0.value > $1.value }
            .prefix(3)
            .map { (name: $0.key, count: $0.value) }

        let examCount = store.exams.filter { $0.termCode == termCode || ($0.termCode.isEmpty && matchesCurrentTerm) }.count

        let attRate: Double?
        if matchesCurrentTerm {
            let attStats = store.attendance.courseStats
            let totalSessions = attStats.reduce(0) { $0 + $1.total }
            if totalSessions > 0 {
                let attended = attStats.reduce(0) { $0 + $1.attendedCount }
                attRate = Double(attended) / Double(totalSessions) * 100.0
            } else {
                attRate = nil
            }
        } else {
            attRate = nil
        }

        let fitnessSummary: String?
        if let f = store.fitness.score, !f.totalScore.isEmpty {
            fitnessSummary = f.totalGrade.isEmpty ? "\(f.totalScore) 分" : "\(f.totalScore) 分 · \(f.totalGrade)"
        } else {
            fitnessSummary = nil
        }

        let mealReport = matchesCurrentTerm ? CampusMealReport.build(from: store.card.transactions) : nil

        return CampusTermReportSummary(
            termCode: termCode,
            displayTerm: XjtuBellTime.displayTerm(termCode),
            gradeCount: termGrades.count,
            termCredits: termCredits,
            termGPA: termGPA,
            overallGPA: store.gpa,
            termWeightedScore: termScore,
            highestGrade: highest,
            scoreBuckets: buckets,
            courseCount: uniqueCourseNames.count,
            weeklySlots: weeklySlots,
            morningEightCount: morningEight,
            weekdayCounts: weekdayCounts,
            topBuildings: topBuildings,
            examCount: examCount,
            attendanceRate: attRate,
            fitnessSummary: fitnessSummary,
            mealReport: mealReport
        )
    }
}

private struct ExportedTermReportFile: Identifiable {
    var id: String { url.absoluteString }
    let url: URL
}

struct CampusTermReportView: View {
    @EnvironmentObject private var store: CampusStore
    @State private var selectedTerm: String = ""
    @State private var showPosterSheet = false

    private var availableTerms: [String] {
        var set = Set(store.grades.map(\.termCode).filter { !$0.isEmpty })
        if let cur = store.termCode, !cur.isEmpty {
            set.insert(cur)
        }
        return set.sorted(by: >)
    }

    private var activeTerm: String {
        if !selectedTerm.isEmpty && availableTerms.contains(selectedTerm) {
            return selectedTerm
        }
        if let firstWithGrades = availableTerms.first(where: { t in store.grades.contains { $0.termCode == t } }) {
            return firstWithGrades
        }
        return availableTerms.first ?? ""
    }

    var body: some View {
        let terms = availableTerms
        let term = activeTerm

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !store.isAuthenticated && terms.isEmpty {
                    LoginPrompt(
                        title: "登录查看学期学业报告",
                        detail: "报告将纯本地聚合你已同步的成绩、课表、考试、考勤与校园卡记录。",
                        target: .jwxt
                    )
                } else if terms.isEmpty {
                    EmptyState(
                        icon: "doc.text.image",
                        title: "暂无可汇总的学期数据",
                        detail: "请先下拉刷新同步课表与成绩后再生成学期报告。"
                    )
                } else {
                    let summary = CampusTermReportSummary.build(termCode: term, store: store)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(terms, id: \.self) { t in
                                let active = t == term
                                Button {
                                    selectedTerm = t
                                } label: {
                                    Text(XjtuBellTime.displayTerm(t))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(active ? .white : Color.campusInk)
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 8)
                                        .background(active ? Color.campusPurple : Color.campusSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    heroCard(summary)

                    Button {
                        showPosterSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles.rectangle.stack.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .background(Color.campusPurple, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("生成高清「学期报告」海报")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text("纯离线渲染 3× PNG 图片，一键保存或分享")
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
                            }
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(Color.campusPurple)
                        }
                        .padding(15)
                        .campusCard()
                    }
                    .buttonStyle(.plain)

                    if summary.gradeCount > 0 {
                        scoreDistributionCard(summary)
                    }

                    if summary.courseCount > 0 {
                        scheduleDensityCard(summary)
                    }

                    footprintCard(summary)

                    Text("报告完全基于本机已同步的真实校园数据生成，未拉取的模块不作估算或填充。")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await store.refreshFromUserAction()
        }
        .task {
            await store.refreshExamsIfNeeded()
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("学期报告")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPosterSheet) {
            if !activeTerm.isEmpty {
                TermReportPosterSheet(summary: CampusTermReportSummary.build(termCode: activeTerm, store: store))
            }
        }
    }

    private func heroCard(_ s: CampusTermReportSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(s.displayTerm, systemImage: "graduationcap.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let delta = s.gpaDeltaText {
                    Text(delta)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.20), in: Capsule())
                }
            }

            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Text(s.gradeCount > 0 ? String(format: "%.2f", s.termGPA) : "—")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("学期 GPA")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.86))
            }

            HStack(spacing: 10) {
                heroPill(label: "已出分", value: "\(s.gradeCount) 门")
                heroPill(label: "总学分", value: String(format: "%.1f", s.termCredits))
                if let avg = s.termWeightedScore {
                    heroPill(label: "加权均分", value: String(format: "%.1f", avg))
                }
            }

            if let best = s.highestGrade {
                HStack(spacing: 6) {
                    Image(systemName: "trophy.fill")
                    Text("最高分：\(best.name)（\(best.score)）")
                        .lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.18), in: Capsule())
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color.campusPurple, Color.campusBlue],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private func heroPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.80))
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
    }

    private func scoreDistributionCard(_ s: CampusTermReportSummary) -> some View {
        let maxCount = max(1, s.scoreBuckets.map(\.count).max() ?? 1)
        return VStack(alignment: .leading, spacing: 12) {
            Text("成绩分布")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(s.scoreBuckets, id: \.label) { bucket in
                    let h = bucket.count == 0 ? 4.0 : max(14.0, Double(bucket.count) / Double(maxCount) * 90.0)
                    VStack(spacing: 5) {
                        Text("\(bucket.count)")
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(Color.campusInk)
                        RoundedRectangle(cornerRadius: 6)
                            .fill(bucket.count > 0 ? bucket.tint : Color.campusHairline)
                            .frame(height: h)
                        Text(bucket.label)
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 126, alignment: .bottom)
        }
        .padding(16)
        .campusCard()
    }

    private func scheduleDensityCard(_ s: CampusTermReportSummary) -> some View {
        let days = ["一", "二", "三", "四", "五", "六", "日"]
        let maxVal = max(1, s.weekdayCounts.max() ?? 1)
        let busiestIdx = s.weekdayCounts.firstIndex(of: maxVal)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("课表节奏画像")
                    .font(.headline)
                    .foregroundStyle(Color.campusInk)
                Spacer()
                if let busiestIdx, (s.weekdayCounts.max() ?? 0) > 0 {
                    Text("周\(days[busiestIdx])最忙")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                miniStat(label: "课程门数", value: "\(s.courseCount)", tint: Color.campusBlue)
                miniStat(label: "周节次", value: "\(s.weeklySlots) 节", tint: Color.campusTeal)
                miniStat(label: "早八次数", value: "\(s.morningEightCount) 次", tint: Color.campusOrange)
            }

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<7, id: \.self) { idx in
                    let val = s.weekdayCounts[idx]
                    let h = val == 0 ? 4.0 : max(12.0, Double(val) / Double(maxVal) * 70.0)
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(idx == busiestIdx && val > 0 ? Color.campusBlue : Color.campusTeal.opacity(0.6))
                            .frame(height: h)
                        Text("周\(days[idx])")
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 92, alignment: .bottom)

            if !s.topBuildings.isEmpty {
                HStack(spacing: 8) {
                    Text("常去教学楼")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusMuted)
                    ForEach(s.topBuildings, id: \.name) { item in
                        NavigationLink(destination: CampusMapView(initialQuery: item.name)) {
                            Text("\(item.name)(\(item.count))")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.campusTeal)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.campusTeal.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .campusCard()
    }

    private func footprintCard(_ s: CampusTermReportSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("校园多元足迹")
                .font(.headline)
                .foregroundStyle(Color.campusInk)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                miniStat(label: "已发布考试", value: s.examCount > 0 ? "\(s.examCount) 场" : "暂无", tint: Color.campusPink)
                miniStat(
                    label: "课程出勤率",
                    value: s.attendanceRate.map { String(format: "%.1f%%", $0) } ?? "未同步",
                    tint: Color.campusGreen
                )
                miniStat(
                    label: "体测成绩",
                    value: s.fitnessSummary ?? "未同步",
                    tint: Color.campusTeal
                )
                miniStat(
                    label: "干饭人设",
                    value: s.mealReport.map { $0.persona.title } ?? "未同步",
                    tint: Color.campusOrange
                )
            }
        }
        .padding(16)
        .campusCard()
    }

    private func miniStat(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Color.campusMuted)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct TermReportPosterSheet: View {
    let summary: CampusTermReportSummary
    @Environment(\.dismiss) private var dismiss
    @State private var exportedFile: ExportedTermReportFile?
    @State private var renderError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    TermReportPosterCard(summary: summary)
                        .shadow(color: Color.black.opacity(0.14), radius: 18, y: 8)

                    if let renderError {
                        InlineMessage(text: renderError, icon: "exclamationmark.triangle.fill")
                    }

                    Button {
                        exportPoster()
                    } label: {
                        Label("生成高清图片并分享 / 保存", systemImage: "square.and.arrow.up.fill")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.campusPurple, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("学期报告海报")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $exportedFile) { file in
                ActivityShareSheet(activityItems: [file.url])
            }
        }
    }

    @MainActor
    private func exportPoster() {
        renderError = nil
        let renderView = TermReportPosterCard(summary: summary)
            .padding(16)
            .background(Color(red: 0.95, green: 0.95, blue: 0.99))
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: renderView)
        renderer.scale = 3.0
        guard let image = renderer.uiImage, let data = image.pngData() else {
            renderError = "生成海报图片失败，请重试。"
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xjtu-term-report.png")
        do {
            try data.write(to: url, options: .atomic)
            exportedFile = ExportedTermReportFile(url: url)
        } catch {
            renderError = "保存临时图片失败：\(error.localizedDescription)"
        }
    }
}

private struct TermReportPosterCard: View {
    let summary: CampusTermReportSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("仙小帮 · 学期学业报告")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.white.opacity(0.9))
                    Text(summary.displayTerm)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.8))
                }
                Spacer()
                Text("XJTU")
                    .font(.caption.weight(.black))
                    .foregroundStyle(Color.campusPurple)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(summary.gradeCount > 0 ? String(format: "%.2f", summary.termGPA) : "—")
                    .font(.system(size: 46, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                Text(summary.gpaDeltaText ?? "学期加权平均绩点")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.9))
            }

            HStack(spacing: 10) {
                posterStat(label: "已出分", value: "\(summary.gradeCount) 门")
                posterStat(label: "修读学分", value: String(format: "%.1f", summary.termCredits))
                posterStat(
                    label: "加权均分",
                    value: summary.termWeightedScore.map { String(format: "%.1f", $0) } ?? "—"
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                if let best = summary.highestGrade {
                    posterLine(title: "最高分课程", value: "\(best.name)（\(best.score)）")
                }
                if summary.courseCount > 0 {
                    posterLine(title: "课表强度", value: "\(summary.courseCount) 门 · 每周 \(summary.weeklySlots) 节 · 早八 \(summary.morningEightCount) 次")
                }
                if !summary.topBuildings.isEmpty {
                    posterLine(title: "常去教学楼", value: summary.topBuildings.map(\.name).joined(separator: " / "))
                }
                if let att = summary.attendanceRate {
                    posterLine(title: "课程出勤率", value: String(format: "%.1f%%", att))
                }
                if let fit = summary.fitnessSummary {
                    posterLine(title: "体测总评", value: fit)
                }
                if let meal = summary.mealReport {
                    posterLine(title: "干饭人设", value: "\(meal.persona.title) · \(meal.meals) 顿")
                }
            }
            .padding(14)
            .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 16))

            Divider().overlay(Color.white.opacity(0.28))

            HStack {
                Text("基于本机真实同步数据生成 · 不上传")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.76))
                Spacer()
                Text("仙小帮 iOS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
            }
        }
        .padding(22)
        .frame(width: 350)
        .background(
            LinearGradient(
                colors: [Color(red: 0.42, green: 0.34, blue: 0.88), Color(red: 0.18, green: 0.42, blue: 0.90)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 26)
        )
    }

    private func posterStat(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.82))
            Text(value)
                .font(.subheadline.weight(.black).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
    }

    private func posterLine(title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.78))
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }
}
