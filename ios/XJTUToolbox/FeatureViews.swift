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
    @State private var searchText: String = ""
    @State private var sortOption: GradeSortOption = .defaultOrder
    @State private var showSimulator = false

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

    private var effectiveSelectedTerm: String {
        if selectedTerm != "ALL" && !availableTerms.contains(selectedTerm) {
            return "ALL"
        }
        return selectedTerm
    }

    private var termScopedGrades: [Grade] {
        if effectiveSelectedTerm == "ALL" {
            return store.grades
        }
        return store.grades.filter { $0.termCode == effectiveSelectedTerm }
    }

    private var displayedGrades: [Grade] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = q.isEmpty ? termScopedGrades : termScopedGrades.filter { g in
            g.name.localizedCaseInsensitiveContains(q)
                || g.courseCode.localizedCaseInsensitiveContains(q)
                || g.category.localizedCaseInsensitiveContains(q)
                || g.score.localizedCaseInsensitiveContains(q)
        }
        switch sortOption {
        case .defaultOrder:
            return filtered
        case .pointsDesc:
            return filtered.sorted { lhs, rhs in
                if lhs.points != rhs.points { return lhs.points > rhs.points }
                return (lhs.numericScore ?? -1) > (rhs.numericScore ?? -1)
            }
        case .scoreDesc:
            return filtered.sorted { lhs, rhs in
                let ls = lhs.numericScore ?? -1
                let rs = rhs.numericScore ?? -1
                if ls != rs { return ls > rs }
                return lhs.points > rhs.points
            }
        case .creditsDesc:
            return filtered.sorted { lhs, rhs in
                if lhs.credits != rhs.credits { return lhs.credits > rhs.credits }
                return lhs.points > rhs.points
            }
        }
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
                        title: effectiveSelectedTerm == "ALL" ? "全部课程成绩" : XjtuBellTime.displayTerm(effectiveSelectedTerm),
                        subtitle: "共 \(displayedGrades.count) 门 · \(totalCredits.formatted()) 学分"
                    )
                    Spacer()
                    Button {
                        Task { await store.refreshFromUserAction() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isLoading)
                    .accessibilityLabel("刷新成绩")
                }

                if !store.isAuthenticated {
                    LoginPrompt(title: "连接教务系统查看成绩", detail: "使用学校统一身份认证登录。", target: .jwxt)
                } else if store.grades.isEmpty && store.isLoading {
                    ProgressView("正在读取成绩…").frame(maxWidth: .infinity).padding(24)
                } else if store.grades.isEmpty {
                    EmptyState(icon: "graduationcap", title: "暂时没有成绩记录", detail: "请稍后刷新，或确认教务系统已发布成绩。")
                } else if displayedGrades.isEmpty {
                    EmptyState(icon: "magnifyingglass", title: "没有匹配的成绩记录", detail: "可清空搜索词或切换「全部学期」查看全部成绩。")
                } else {
                    ForEach(displayedGrades) { grade in
                        GradeItemCard(
                            grade: grade,
                            isExpanded: expandedIds.contains(grade.id),
                            jwappScore: store.jwappScore,
                            onToggle: {
                                withAnimation(.snappy(duration: 0.22)) {
                                    if expandedIds.contains(grade.id) {
                                        expandedIds.remove(grade.id)
                                    } else {
                                        expandedIds.insert(grade.id)
                                    }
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
        .searchable(text: $searchText, prompt: "搜索课程名、课程号或类别")
        .safeRefreshable { await store.refreshFromUserAction() }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("成绩与 GPA")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    NavigationLink(destination: TranscriptGeneratorView(transcriptStore: store.transcript)) {
                        Image(systemName: "doc.richtext")
                    }
                    .accessibilityLabel("电子成绩单")

                    Menu {
                        ForEach(GradeSortOption.allCases) { option in
                            Button {
                                sortOption = option
                            } label: {
                                if sortOption == option {
                                    Label(option.label, systemImage: "checkmark")
                                } else {
                                    Text(option.label)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("成绩排序")

                    Button {
                        showSimulator = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("GPA 模拟")
                }
            }
        }
        .sheet(isPresented: $showSimulator) {
            GpaSimulatorSheet(grades: store.grades)
        }
        .onChange(of: availableTerms) { _, newTerms in
            if selectedTerm != "ALL" && !newTerms.contains(selectedTerm) {
                selectedTerm = "ALL"
            }
        }
    }

    private var summaryHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(effectiveSelectedTerm == "ALL" ? "全部学期成绩" : XjtuBellTime.displayTerm(effectiveSelectedTerm))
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
        let active = effectiveSelectedTerm == value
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
    @ObservedObject var jwappScore: JwappScoreStore
    let onToggle: () -> Void

    var body: some View {
        let breakdownState = jwappScore.detailsByGradeId[grade.id]

        VStack(alignment: .leading, spacing: 10) {
            Button(action: onToggle) {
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
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.campusMuted.opacity(0.75))
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if grade.hasDetailBreakdown {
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
                    }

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

                    switch breakdownState {
                    case .loading:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在查询移动教务分项成绩…")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                    case .loaded(let components):
                        VStack(alignment: .leading, spacing: 6) {
                            Text("移动教务分项组成")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.campusBlue)
                            ForEach(components) { item in
                                HStack(spacing: 8) {
                                    Text(item.name)
                                        .font(.caption)
                                        .foregroundStyle(Color.campusInk)
                                    Text(item.percentText)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(Color.campusMuted)
                                    Spacer()
                                    Text(item.scoreText.isEmpty ? "—" : item.scoreText)
                                        .font(.caption.bold().monospacedDigit())
                                        .foregroundStyle(Color.campusInk)
                                }
                                GeometryReader { barGeo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.campusCanvas)
                                        Capsule().fill(Color.campusBlue.opacity(0.65))
                                            .frame(width: barGeo.size.width * item.percent)
                                    }
                                }
                                .frame(height: 4)
                            }
                        }
                        .padding(10)
                        .background(Color.campusBlue.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    case .empty(let msg):
                        Text(msg)
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    case .failed(let msg):
                        HStack(spacing: 8) {
                            Text(msg)
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                            Spacer(minLength: 4)
                            Button("重试") {
                                Task { await jwappScore.loadBreakdown(for: grade) }
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                        }
                    case nil:
                        Button {
                            Task { await jwappScore.loadBreakdown(for: grade) }
                        } label: {
                            Label("查询移动教务多维分项（平时/实验/期中/期末）", systemImage: "chart.pie.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusBlue)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .campusCard()
    }
}

struct CampusCardView: View {
    @EnvironmentObject private var store: CampusStore

    var body: some View {
        CampusCardContentView(store: store, card: store.card)
    }
}

private struct CampusCardContentView: View {
    @ObservedObject var store: CampusStore
    @ObservedObject var card: CampusCardStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var showBarcodeSheet = false
    @State private var selectedCategory: CampusCardCategory? = nil
    @State private var searchQuery: String = ""

    private var filteredTransactions: [CampusCardTransaction] {
        let kw = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return card.transactions.filter { tx in
            if let selectedCategory, tx.category != selectedCategory {
                return false
            }
            if kw.isEmpty { return true }
            return tx.merchant.lowercased().contains(kw)
                || tx.type.lowercased().contains(kw)
                || tx.description.lowercased().contains(kw)
                || tx.category.rawValue.lowercased().contains(kw)
        }
    }

    private var cardRunwayText: String? {
        let rate = CampusCardAnalyzer.dailySpendRate(transactions: card.transactions)
        return CampusCardAnalyzer.runwayInfo(balance: card.cardInfo?.balance, rate: rate)?.text
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                balanceHeroCard

                if !store.isAuthenticated && card.cardInfo == nil {
                    LoginPrompt(title: "登录校园账号", detail: "实时查看校园卡余额、交易流水与付款码。", target: .jwxt)
                }

                if let err = card.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if !card.transactions.isEmpty || card.cardInfo != nil {
                    HStack(spacing: 12) {
                        SummaryTile(
                            title: "\(card.selectedRange.label)支出",
                            value: String(format: "¥%.2f", card.totalExpense),
                            caption: "共 \(card.transactions.filter { $0.amount < 0 }.count) 笔消费",
                            icon: "arrow.up.right.circle.fill",
                            color: Color.campusOrange
                        )
                        SummaryTile(
                            title: "\(card.selectedRange.label)充值",
                            value: String(format: "¥%.2f", card.totalIncome),
                            caption: card.isLoadingAllPages
                                ? "正在补全 \(card.transactions.count)/\(card.totalCount) 条…"
                                : "共 \(card.transactions.filter { $0.amount > 0 }.count) 笔入账",
                            icon: "arrow.down.left.circle.fill",
                            color: Color.campusGreen
                        )
                    }

                    NavigationLink(destination: CampusCardAnalyticsView(card: card)) {
                        HStack(spacing: 12) {
                            Image(systemName: "chart.pie.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .background(Color.campusOrange, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("消费洞察与「干饭人账单」")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text("类别占比 · 饮食画像 · 24 小时分布 · 海报分享")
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

                    NavigationLink(destination: CampusCouponView(couponStore: store.coupon)) {
                        HStack(spacing: 12) {
                            Image(systemName: "ticket.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .background(Color.campusWarm, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("校园加餐券 / 餐补券")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text("一键领取活动餐券 · 余额与使用规则查看")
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

                Picker("查询时间范围", selection: $card.selectedRange) {
                    ForEach(CampusCardRange.allCases) { r in
                        Text(r.label).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: card.selectedRange) { _, _ in
                    guard store.isAuthenticated || card.cardInfo != nil else { return }
                    Task { await card.refresh() }
                }

                HStack {
                    SectionTitle(
                        title: "交易流水",
                        subtitle: card.isLoadingAllPages
                            ? "正在补全 \(card.transactions.count)/\(card.totalCount) 条记录…"
                            : (card.totalCount > 0 ? "共 \(card.totalCount) 条记录（已加载 \(card.transactions.count)）" : "消费与充值明细")
                    )
                    Spacer()
                    if card.isLoading || card.isLoadingAllPages {
                        ProgressView().controlSize(.small)
                    } else {
                        Button {
                            Task { await card.refresh() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("刷新校园卡")
                    }
                }

                if !card.transactions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            categoryFilterChip(title: "全部 (\(card.transactions.count))", active: selectedCategory == nil) {
                                selectedCategory = nil
                            }
                            ForEach(CampusCardCategory.allCases, id: \.self) { cat in
                                let cnt = card.transactions.filter { $0.category == cat }.count
                                if cnt > 0 {
                                    categoryFilterChip(title: "\(cat.rawValue) (\(cnt))", active: selectedCategory == cat) {
                                        selectedCategory = (selectedCategory == cat) ? nil : cat
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(Color.campusMuted)
                        TextField("筛选商户、类别或交易类型…", text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.subheadline)
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(Color.campusMuted)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清空筛选")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .campusCard()
                }

                if card.isLoading && card.transactions.isEmpty {
                    ProgressView("正在同步校园卡流水…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if card.transactions.isEmpty {
                    EmptyState(icon: "creditcard", title: "暂无交易记录", detail: "切换时间范围或下拉刷新查看近期账单。")
                } else if filteredTransactions.isEmpty {
                    EmptyState(icon: "magnifyingglass", title: "无匹配流水", detail: "可尝试清除搜索关键词或切换「全部」分类。")
                } else {
                    ForEach(filteredTransactions) { tx in
                        HStack(spacing: 12) {
                            Image(systemName: tx.category.icon)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(tx.category.tint)
                                .frame(width: 38, height: 38)
                                .background(tx.category.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(tx.merchant)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                                    .lineLimit(1)
                                Text("\(tx.time) · 余额 ¥\(String(format: "%.2f", tx.balance))")
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(tx.formattedAmount)
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(tx.amount >= 0 ? Color.campusGreen : Color.campusInk)
                        }
                        .padding(14)
                        .campusCard()
                    }

                    if card.canLoadMore {
                        Button {
                            Task { await card.loadMore() }
                        } label: {
                            HStack(spacing: 8) {
                                if card.isLoadingMore { ProgressView().controlSize(.small) }
                                Text(card.isLoadingMore ? "正在加载…" : "加载更多流水")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color.campusBlue)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.campusBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(card.isLoadingMore)
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await card.refresh()
        }
        .onAppear {
            if store.isAuthenticated {
                Task { await card.refreshIfStale(minInterval: 20, silent: card.cardInfo != nil) }
            }
        }
        .task(id: store.isAuthenticated) {
            guard store.isAuthenticated else { return }
            await card.refreshIfStale(minInterval: 15, silent: card.cardInfo != nil)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 180 * 1_000_000_000)
                if Task.isCancelled { break }
                if scenePhase == .active {
                    await card.refreshIfStale(minInterval: 150, silent: true)
                }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active && store.isAuthenticated {
                Task { await card.refreshIfStale(minInterval: 10, silent: card.cardInfo != nil) }
            }
        }
        .sheet(isPresented: $showBarcodeSheet, onDismiss: {
            guard store.isAuthenticated else { return }
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await card.refresh(silent: true)
            }
        }) {
            PaymentBarcodeSheet(card: card)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("校园卡")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var balanceHeroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(card.cardInfo?.cardType ?? "校园卡", systemImage: "wave.3.right")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let info = card.cardInfo {
                    if info.lostFlag {
                        Text("已挂失")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.red.opacity(0.85), in: Capsule())
                    } else if info.frozenFlag {
                        Text("已冻结")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.red.opacity(0.85), in: Capsule())
                    } else {
                        Text("状态正常")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.white.opacity(0.20), in: Capsule())
                    }
                }
            }

            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Text(card.cardInfo.map { String(format: "¥%.2f", $0.balance) } ?? "¥—")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                if let pending = card.cardInfo?.pendingAmount, pending > 0 {
                    Text(String(format: "待圈存 ¥%.2f", pending))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.9))
                }
            }

            if let info = card.cardInfo, !info.account.isEmpty || !info.expireDate.isEmpty {
                Text([info.account.isEmpty ? nil : "卡号 \(info.account)", info.expireDate.isEmpty ? nil : "有效期 \(info.expireDate)"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.86))
            } else {
                Text("查看余额、动态付款码与消费流水")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.86))
            }

            if let runway = cardRunwayText {
                Label(runway, systemImage: "hourglass")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.20), in: Capsule())
            }

            if card.isLoading || card.isLoadingAllPages {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(.white)
                    Text("正在自动同步…")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.86))
                }
            } else if let updated = card.lastUpdatedAt {
                Text("自动同步 · 更新于 \(updated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.86))
            }

            HStack(spacing: 10) {
                Button {
                    showBarcodeSheet = true
                } label: {
                    Label("付款码", systemImage: "barcode.viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(red: 0.94, green: 0.39, blue: 0.35))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.white, in: Capsule())
                }
                .disabled(!store.isAuthenticated && card.cardInfo == nil)

                Button {
                    store.loginRequest = .campusCard
                } label: {
                    Label("网页充值 / 挂失", systemImage: "arrow.up.right.square")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.20), in: Capsule())
                }
            }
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
    }

    private func categoryFilterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : Color.campusInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(active ? Color.campusOrange : Color.campusSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
