import SwiftUI

struct CourseRow: View {
    let course: Course

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("第 \(course.start)-\(course.end) 节")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.campusInk)
                if !course.timeRangeText.isEmpty {
                    Text(course.timeRangeText)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.campusBlue)
                }
                if !course.weeksText.isEmpty {
                    Text(course.weeksText)
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(width: 72)

            RoundedRectangle(cornerRadius: 2)
                .fill(course.color)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(course.name)
                        .font(.headline)
                        .foregroundStyle(Color.campusInk)
                    if !course.courseType.isEmpty {
                        Text(course.courseType)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(course.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(course.color.opacity(0.11), in: Capsule())
                    }
                }
                if !course.room.isEmpty || !course.teacher.isEmpty {
                    HStack(spacing: 12) {
                        if !course.room.isEmpty {
                            Label(course.room, systemImage: "mappin.and.ellipse")
                        }
                        if !course.teacher.isEmpty {
                            Label(course.teacher, systemImage: "person")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(15)
        .campusCard()
    }
}

struct GradeView: View {
    @EnvironmentObject private var store: CampusStore
    @State private var selectedTerm: String = "ALL"
    @State private var expandedIds: Set<String> = []

    private var availableTerms: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for g in store.grades {
            if !seen.contains(g.termCode) {
                seen.insert(g.termCode)
                result.append(g.termCode)
            }
        }
        return result.sorted(by: >)
    }

    private var displayedGrades: [Grade] {
        if selectedTerm == "ALL" {
            return store.grades
        }
        return store.grades.filter { $0.termCode == selectedTerm }
    }

    private var filteredGPA: Double {
        CampusStore.calculateGPA(for: displayedGrades)
    }

    private var filteredWeightedScore: Double? {
        CampusStore.calculateWeightedScore(for: displayedGrades)
    }

    private var totalCredits: Double {
        displayedGrades.reduce(0.0) { $0 + $1.credits }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                summaryHeaderCard

                if !availableTerms.isEmpty {
                    termFilterStrip
                }

                HStack {
                    SectionTitle(
                        title: selectedTerm == "ALL" ? "全部课程成绩" : XjtuBellTime.displayTerm(selectedTerm),
                        subtitle: "共 \(displayedGrades.count) 门 · \(totalCredits.formatted()) 学分"
                    )
                    Spacer()
                    Button {
                        Task { await store.refreshFromUserAction() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isLoading)
                }

                if !store.isAuthenticated {
                    LoginPrompt(title: "连接教务系统查看成绩", detail: "使用学校统一身份认证登录。", target: .jwxt)
                } else if store.grades.isEmpty && store.isLoading {
                    ProgressView("正在读取成绩…").frame(maxWidth: .infinity).padding(24)
                } else if displayedGrades.isEmpty {
                    EmptyState(icon: "graduationcap", title: "暂时没有成绩记录", detail: "请稍后刷新，或确认教务系统已发布成绩。")
                } else {
                    ForEach(displayedGrades) { grade in
                        GradeItemCard(
                            grade: grade,
                            isExpanded: expandedIds.contains(grade.id),
                            onToggle: {
                                if expandedIds.contains(grade.id) {
                                    expandedIds.remove(grade.id)
                                } else {
                                    expandedIds.insert(grade.id)
                                }
                            }
                        )
                    }
                }

                if let message = store.statusMessage {
                    InlineMessage(text: message, icon: "exclamationmark.triangle.fill")
                }
            }
            .padding(20)
        }
        .refreshable { await store.refreshFromUserAction() }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("成绩与 GPA")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var summaryHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(selectedTerm == "ALL" ? "全部学期成绩" : XjtuBellTime.displayTerm(selectedTerm))
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.86))

            HStack(alignment: .lastTextBaseline, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(displayedGrades.isEmpty ? "—" : String(format: "%.2f", filteredGPA))
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white)
                    Text("加权平均绩点 (GPA)")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.82))
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(filteredWeightedScore.map { String(format: "%.2f", $0) } ?? "—")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white)
                    Text("百分制加权均分")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.82))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(
            LinearGradient(
                colors: [Color.campusBlue, Color.campusPurple],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private var termFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                termChip(label: "全部学期", value: "ALL")
                ForEach(availableTerms, id: \.self) { code in
                    termChip(label: XjtuBellTime.displayTerm(code), value: code)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func termChip(label: String, value: String) -> some View {
        let active = selectedTerm == value
        return Button {
            selectedTerm = value
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : Color.campusInk)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct GradeItemCard: View {
    let grade: Grade
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(grade.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            if !grade.passed {
                                Text("未通过")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color.campusOrange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.campusOrange.opacity(0.12), in: Capsule())
                            }
                        }
                        Text("\(XjtuBellTime.displayTerm(grade.termCode)) · \(grade.credits.formatted()) 学分")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    Spacer(minLength: 8)
                    Text(grade.countsTowardGPA ? String(format: "%.2f", grade.points) : "不计绩点")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(grade.countsTowardGPA ? Color.campusBlue : Color.campusMuted)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background((grade.countsTowardGPA ? Color.campusBlue : Color.campusMuted).opacity(0.09), in: Capsule())
                    Text(grade.score)
                        .font(.title3.bold().monospacedDigit())
                        .foregroundStyle(grade.passed ? Color.campusInk : Color.campusOrange)
                        .frame(minWidth: 40, alignment: .trailing)
                    if grade.hasDetailBreakdown {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.campusMuted.opacity(0.75))
                    }
                }

                if isExpanded && grade.hasDetailBreakdown {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 14) {
                            if let reg = grade.regularScore {
                                let ratioPart = grade.regularRatio.map { " (\($0)%)" } ?? ""
                                Label("平时 \(reg.formatted())\(ratioPart)", systemImage: "checklist")
                            }
                            if let fin = grade.finalScore {
                                let ratioPart = grade.finalRatio.map { " (\($0)%)" } ?? ""
                                Label("期末 \(fin.formatted())\(ratioPart)", systemImage: "doc.text")
                            }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.campusInk)

                        let tags = [
                            grade.category.isEmpty ? nil : grade.category,
                            grade.examProp.isEmpty ? nil : grade.examProp,
                            grade.courseCode.isEmpty ? nil : "课程号 \(grade.courseCode)"
                        ].compactMap { $0 }

                        if !tags.isEmpty {
                            Text(tags.joined(separator: " · "))
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                }
            }
            .padding(16)
            .campusCard()
        }
        .buttonStyle(.plain)
    }
}

struct CampusCardView: View {
    @EnvironmentObject private var store: CampusStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Label("校园卡", systemImage: "wave.3.right").font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "creditcard.fill")
                }
                Text("校园卡余额与流水")
                    .font(.title2.bold())
                Text("查看实时余额与消费流水")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.86))
            }
            .foregroundStyle(Color.white)
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.99, green: 0.61, blue: 0.30), Color(red: 0.94, green: 0.39, blue: 0.35)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 24)
            )

            VStack(alignment: .leading, spacing: 12) {
                Text("进入校园卡服务")
                    .font(.headline)
                    .foregroundStyle(Color.campusInk)
                Text("查看校园卡余额、近期消费账单及在线充值。")
                    .font(.subheadline)
                    .foregroundStyle(Color.campusMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    store.loginRequest = .campusCard
                } label: {
                    Label(store.isCardPortalConnected ? "继续查看校园卡" : "打开校园卡", systemImage: "arrow.up.right.square")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(Color.campusBlue, in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .campusCard()

            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("校园卡")
        .navigationBarTitleDisplayMode(.inline)
    }
}
