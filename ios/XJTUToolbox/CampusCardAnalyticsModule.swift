import Foundation
import SwiftUI
import UIKit

// MARK: - Campus Card Local Analytics Engine (ported from upstream CampusCardAnalysis.kt & MealReport.kt)

struct CampusCardMealTimeStat: Identifiable, Equatable {
    var id: String { label }
    let label: String
    let count: Int
    let totalAmount: Double
    let avgPerDay: Double
}

struct CampusCardMerchantStat: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let totalAmount: Double
    let count: Int
}

struct CampusCardPersonaTag: Identifiable, Equatable {
    var id: String { title }
    let emoji: String
    let title: String
}

struct CampusCardDayTypeStat: Equatable {
    let label: String
    let activeDays: Int
    let totalAmount: Double
    let avgPerDay: Double
}

struct CampusCardAnalyticsReport: Equatable {
    let totalSpend: Double
    let totalIncome: Double
    let spendCount: Int
    let activeCampusDays: Int
    let categoryTotals: [(name: String, amount: Double)]
    let foodSubTotals: [(name: String, amount: Double)]
    let mealSlotStats: [CampusCardMealTimeStat]
    let hourlyMeals: [Int]
    let weekdayStat: CampusCardDayTypeStat
    let weekendStat: CampusCardDayTypeStat
    let topMerchants: [CampusCardMerchantStat]
    let perMealAvg: Double?
    let dailySpendRate: Double?
    let runwayDays: Int?
    let runwayText: String?
    let personaTags: [CampusCardPersonaTag]

    static func == (lhs: CampusCardAnalyticsReport, rhs: CampusCardAnalyticsReport) -> Bool {
        lhs.totalSpend == rhs.totalSpend
            && lhs.totalIncome == rhs.totalIncome
            && lhs.spendCount == rhs.spendCount
            && lhs.activeCampusDays == rhs.activeCampusDays
            && lhs.mealSlotStats == rhs.mealSlotStats
            && lhs.hourlyMeals == rhs.hourlyMeals
            && lhs.weekdayStat == rhs.weekdayStat
            && lhs.weekendStat == rhs.weekendStat
            && lhs.topMerchants == rhs.topMerchants
            && lhs.perMealAvg == rhs.perMealAvg
            && lhs.dailySpendRate == rhs.dailySpendRate
            && lhs.runwayDays == rhs.runwayDays
            && lhs.runwayText == rhs.runwayText
            && lhs.personaTags == rhs.personaTags
            && lhs.categoryTotals.count == rhs.categoryTotals.count
            && zip(lhs.categoryTotals, rhs.categoryTotals).allSatisfy { $0.name == $1.name && $0.amount == $1.amount }
            && lhs.foodSubTotals.count == rhs.foodSubTotals.count
            && zip(lhs.foodSubTotals, rhs.foodSubTotals).allSatisfy { $0.name == $1.name && $0.amount == $1.amount }
    }
}

enum CampusCardAnalyzer {
    private static let foodMerchantKeys: [String] = [
        "食", "餐", "食堂", "面", "饭", "粥", "菜", "吧台", "咖啡",
        "饮", "小面", "米线", "饸络", "凉皮", "卤", "削筋", "称量",
        "自助", "档口", "窗口", "烧烤", "奶茶", "豆浆", "包子", "饺子",
        "炒", "烩", "煮", "蒸", "时光", "美食", "小吃", "麻辣", "烤", "煎",
        "馒头", "饼", "糕", "果汁", "茶", "鸡", "鱼", "肉", "蛋",
        "苑", "粉", "粉丝", "瓦罐", "寿司", "日料", "小笼", "馄饨", "汤包",
        "饺", "自选", "豆花", "豆苗", "江记", "旧迹", "丸子", "肠粉",
        "迈德思客", "麦当劳", "肯德基", "汉堡", "披萨", "必胜客",
        "风味", "拉面", "米皮", "凉粉", "胡辣汤", "砂锅", "麻食",
        "瑞幸", "库迪", "蜜雪", "星巴克"
    ]

    private static let foodSubRules: [(label: String, keys: [String])] = [
        ("饺包", ["饺", "包子", "汤包", "小笼", "生煎", "馒头"]),
        ("汤粥", ["粥", "汤", "瓦罐", "砂锅", "胡辣", "馄饨", "丸子"]),
        ("自选", ["自选", "自助", "称量", "智盘", "菜组", "小碗菜", "蒸菜"]),
        ("米饭", ["饭", "盖浇", "烧腊", "煲"]),
        ("饮品", ["水吧", "吧台", "咖啡", "奶茶", "茶", "果汁", "豆浆", "饮品", "瑞幸", "库迪", "蜜雪", "星巴克"]),
        ("面食", ["面", "粉", "米线", "饸络", "凉皮", "米皮", "麻食", "削筋"]),
        ("小吃", ["小吃", "肉夹馍", "肠粉", "饼", "糕", "烧烤", "串", "寿司", "日料", "豆花", "快餐", "炒", "卤", "鱼", "迈德思客"])
    ]

    private static let utilityKeys = ["电控", "水控", "能源", "电量", "电费", "水费"]
    private static let orderedMealSlots: [(name: String, range: ClosedRange<Int>)] = [
        ("早餐", 5...10),
        ("午餐", 11...14),
        ("晚餐", 17...21)
    ]

    private static let foodPersonaMap: [String: (emoji: String, title: String)] = [
        ("面食", ("🍜", "面食派")),
        ("米饭", ("🍚", "米饭党")),
        ("自选", ("🥗", "自选党")),
        ("汤粥", ("🥣", "汤粥党")),
        ("饺包", ("🥟", "饺子包子党")),
        ("小吃", ("🍢", "小吃党")),
        ("饮品", ("🧋", "奶茶续命"))
    ]

    static func displayMerchant(for tx: CampusCardTransaction) -> String {
        let m = tx.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        if !m.isEmpty { return m }
        let d = tx.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return d.isEmpty ? "未知商户" : d
    }

    static func datePart(of time: String) -> String {
        if let idx = time.firstIndex(of: " ") {
            return String(time[..<idx])
        }
        return String(time.prefix(10))
    }

    static func hourOf(_ time: String) -> Int? {
        guard let spaceIdx = time.firstIndex(of: " ") else { return nil }
        let after = time[time.index(after: spaceIdx)...]
        let hourText = after.prefix { $0 != ":" }
        guard let h = Int(hourText), (0...23).contains(h) else { return nil }
        return h
    }

    static func minuteClockOf(_ time: String) -> Int? {
        guard let spaceIdx = time.firstIndex(of: " ") else { return nil }
        let after = String(time[time.index(after: spaceIdx)...])
        let parts = after.prefix(5).split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else {
            return nil
        }
        let adjustedHour = h < 4 ? h + 24 : h
        return adjustedHour * 60 + m
    }

    static func mealSlot(for hour: Int) -> String? {
        for (name, range) in orderedMealSlots where range.contains(hour) {
            return name
        }
        if hour >= 22 || hour <= 4 {
            return "夜宵"
        }
        return nil
    }

    private static func isMealHour(_ time: String) -> Bool {
        guard let h = hourOf(time) else { return false }
        return (6...9).contains(h) || (11...13).contains(h) || (17...19).contains(h)
    }

    static func detailedCategory(for tx: CampusCardTransaction) -> String {
        let m = displayMerchant(for: tx).lowercased()
        let d = tx.description.lowercased()
        func hit(_ text: String, _ keys: [String]) -> Bool {
            keys.contains { text.contains($0) }
        }
        if hit(m, ["浴室", "澡堂", "淋浴", "浴池"]) { return "洗浴" }
        if hit(m, ["能源", "电控", "水控", "电量"]) || hit(d, ["电费", "水费", "能源"]) { return "水电" }
        if hit(m, ["超市", "超级市场", "便利", "商店", "售卖", "小卖", "便民", "百货", "卖场"]) { return "超市" }
        if hit(m, ["图书", "打印", "复印", "文印", "书店", "文具"]) { return "学习" }
        if hit(m, ["洗衣", "洗涤", "干洗", "洗鞋"]) { return "洗衣" }
        if hit(m, ["班车", "通勤", "校车"]) { return "交通" }
        if hit(m, foodMerchantKeys) { return "餐饮" }
        if hit(m, ["医院", "药", "诊所", "卫生"]) { return "医疗" }
        if hit(d, ["圈存", "充值", "转账"]) { return "充值" }
        if hit(m, ["电子账户"]) && isMealHour(tx.time) { return "餐饮" }
        return "其他"
    }

    static func foodSubCategory(for tx: CampusCardTransaction) -> String? {
        guard detailedCategory(for: tx) == "餐饮" else { return nil }
        let m = displayMerchant(for: tx).lowercased()
        for rule in foodSubRules where rule.keys.contains(where: { m.contains($0) }) {
            return rule.label
        }
        return nil
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func dailySpendRate(transactions: [CampusCardTransaction], today: Date = .now) -> Double? {
        let cal = ExamCountdown.campusCalendar
        let todayStart = cal.startOfDay(for: today)
        guard let sinceDate = cal.date(byAdding: .day, value: -29, to: todayStart) else { return nil }
        let since = dayFormatter.string(from: sinceDate)
        let until = dayFormatter.string(from: todayStart)

        let spends = transactions.filter { tx in
            guard tx.amount < 0 else { return false }
            let day = String(tx.time.prefix(10))
            guard day >= since && day <= until else { return false }
            return !utilityKeys.contains { tx.merchant.contains($0) || tx.description.contains($0) }
        }
        let activeDays = Set(spends.map { String($0.time.prefix(10)) }).count
        guard activeDays >= 7 else { return nil }
        let sum = spends.reduce(0.0) { $0 + abs($1.amount) }
        return sum / Double(activeDays)
    }

    static func runwayInfo(balance: Double?, rate: Double?) -> (days: Int, text: String)? {
        guard let balance, let rate, rate > 0, balance >= 0 else { return nil }
        let days = Int(balance / rate)
        let text = days <= 2 ? "照现在的吃法撑不过 3 天" : "照现在的吃法约够 \(days) 天"
        return (days, text)
    }

    static func slotRegular(transactions: [CampusCardTransaction]) -> (slot: String, name: String)? {
        var bySlot: [String: [String: Int]] = [:]
        var slotTotals: [String: Int] = [:]
        for tx in transactions where tx.amount < 0 && detailedCategory(for: tx) == "餐饮" {
            let m = displayMerchant(for: tx)
            guard !m.contains("电子账户"), let h = hourOf(tx.time), let slot = mealSlot(for: h) else { continue }
            bySlot[slot, default: [:]][m, default: 0] += 1
            slotTotals[slot, default: 0] += 1
        }

        var best: (slot: String, name: String, share: Double)?
        for (slot, total) in slotTotals where total >= 20 {
            guard let top = bySlot[slot]?.max(by: { $0.value < $1.value }) else { continue }
            let share = Double(top.value) / Double(total)
            if share >= 0.25 {
                if let current = best {
                    if share > current.share { best = (slot, top.key, share) }
                } else {
                    best = (slot, top.key, share)
                }
            }
        }
        return best.map { ($0.slot, $0.name) }
    }

    static func analyze(transactions: [CampusCardTransaction], balance: Double?) -> CampusCardAnalyticsReport {
        var totalSpend = 0.0
        var totalIncome = 0.0
        var spendCount = 0
        var categories: [String: Double] = [:]
        var foodSubs: [String: Double] = [:]
        var hourly = Array(repeating: 0, count: 24)
        var merchantTotals: [String: (amount: Double, count: Int)] = [:]
        var mealBySlotAndDay: [String: [String: Double]] = [
            "早餐": [:],
            "午餐": [:],
            "晚餐": [:],
            "夜宵": [:]
        ]
        var weekdayTotals: [String: Double] = [:]
        var weekendTotals: [String: Double] = [:]
        let cal = ExamCountdown.campusCalendar

        for tx in transactions {
            if tx.amount > 0 {
                totalIncome += tx.amount
                continue
            }
            guard tx.amount < 0 else { continue }
            let spend = abs(tx.amount)
            totalSpend += spend
            spendCount += 1

            let cat = detailedCategory(for: tx)
            categories[cat, default: 0] += spend

            let merch = displayMerchant(for: tx)
            if merch != "未知商户" {
                var entry = merchantTotals[merch] ?? (0, 0)
                entry.amount += spend
                entry.count += 1
                merchantTotals[merch] = entry
            }

            let dateStr = datePart(of: tx.time)
            if let d = ExamCountdown.parseDate(dateStr) {
                let isoDay = (cal.component(.weekday, from: d) + 5) % 7 + 1
                if (1...5).contains(isoDay) {
                    weekdayTotals[dateStr, default: 0] += spend
                } else {
                    weekendTotals[dateStr, default: 0] += spend
                }
            }

            if cat == "餐饮" {
                if let sub = foodSubCategory(for: tx) {
                    foodSubs[sub, default: 0] += spend
                }
                if let h = hourOf(tx.time) {
                    hourly[h] += 1
                    if let slot = mealSlot(for: h) {
                        mealBySlotAndDay[slot, default: [:]][dateStr, default: 0] += spend
                    }
                }
            }
        }

        let orderedCategoryTotals = categories
            .sorted { $0.value > $1.value }
            .map { (name: $0.key, amount: $0.value) }
        let orderedFoodSubTotals = foodSubs
            .sorted { $0.value > $1.value }
            .map { (name: $0.key, amount: $0.value) }

        var activeDates = Set<String>()
        for slot in ["早餐", "午餐", "晚餐"] {
            activeDates.formUnion(mealBySlotAndDay[slot]?.keys.map { $0 } ?? [])
        }
        let activeCampusDays = activeDates.count

        let mealSlotStats: [CampusCardMealTimeStat] = ["早餐", "午餐", "晚餐", "夜宵"].compactMap { slot in
            guard let dayMap = mealBySlotAndDay[slot], !dayMap.isEmpty else { return nil }
            let dayCount = dayMap.count
            let total = dayMap.values.reduce(0, +)
            return CampusCardMealTimeStat(
                label: slot,
                count: dayCount,
                totalAmount: total,
                avgPerDay: total / Double(dayCount)
            )
        }

        let totalMealDays = mealSlotStats.reduce(0) { $0 + $1.count }
        let perMealAvg: Double? = totalMealDays > 0
            ? mealSlotStats.reduce(0.0) { $0 + $1.totalAmount } / Double(totalMealDays)
            : nil

        let weekdaySum = weekdayTotals.values.reduce(0, +)
        let weekendSum = weekendTotals.values.reduce(0, +)
        let weekdayStat = CampusCardDayTypeStat(
            label: "工作日",
            activeDays: weekdayTotals.count,
            totalAmount: weekdaySum,
            avgPerDay: weekdayTotals.isEmpty ? 0 : weekdaySum / Double(weekdayTotals.count)
        )
        let weekendStat = CampusCardDayTypeStat(
            label: "周末",
            activeDays: weekendTotals.count,
            totalAmount: weekendSum,
            avgPerDay: weekendTotals.isEmpty ? 0 : weekendSum / Double(weekendTotals.count)
        )

        let topMerchants = merchantTotals
            .map { CampusCardMerchantStat(name: $0.key, totalAmount: $0.value.amount, count: $0.value.count) }
            .sorted { $0.totalAmount > $1.totalAmount }
            .prefix(8)
            .map { $0 }

        let rate = dailySpendRate(transactions: transactions)
        let runway = runwayInfo(balance: balance, rate: rate)
        let regular = slotRegular(transactions: transactions)

        var tags: [CampusCardPersonaTag] = []
        if activeCampusDays >= 7 {
            let foodTotal = foodSubs.values.reduce(0, +)
            if foodTotal > 0, let top = orderedFoodSubTotals.first {
                if top.amount / foodTotal >= 0.3, let mapped = foodPersonaMap[top.name] {
                    tags.append(CampusCardPersonaTag(emoji: mapped.emoji, title: mapped.title))
                } else if orderedFoodSubTotals.filter({ $0.amount / foodTotal >= 0.08 }).count >= 4 {
                    tags.append(CampusCardPersonaTag(emoji: "🍽️", title: "什么都吃"))
                }
            }
            let breakfastDays = mealBySlotAndDay["早餐"]?.count ?? 0
            let breakfastRate = Double(breakfastDays) / Double(activeCampusDays)
            if breakfastRate >= 0.6 {
                tags.append(CampusCardPersonaTag(emoji: "🌅", title: "早饭从不落"))
            } else if breakfastRate <= 0.2 {
                tags.append(CampusCardPersonaTag(emoji: "😴", title: "基本不吃早饭"))
            }
            let nightCount = mealBySlotAndDay["夜宵"]?.count ?? 0
            if nightCount >= 5 && Double(nightCount) >= Double(activeCampusDays) * 0.15 {
                tags.append(CampusCardPersonaTag(emoji: "🌙", title: "夜宵常客"))
            }
            if let avg = perMealAvg, totalMealDays >= 10 {
                if avg < 9 {
                    tags.append(CampusCardPersonaTag(emoji: "🪙", title: "精打细算"))
                } else if avg > 20 {
                    tags.append(CampusCardPersonaTag(emoji: "🍱", title: "吃得不含糊"))
                }
            }
            let shares: [Double] = orderedMealSlots.compactMap { (_, range) in
                let total = range.reduce(0) { $0 + hourly[$1] }
                guard total >= 10 else { return nil }
                let maxHour = range.map { hourly[$0] }.max() ?? 0
                return Double(maxHour) / Double(total)
            }
            if shares.count >= 2 && (shares.reduce(0, +) / Double(shares.count)) >= 0.6 {
                tags.append(CampusCardPersonaTag(emoji: "⏰", title: "饭点很准"))
            }
            if let regular {
                let shortName = String(regular.name.prefix(6))
                tags.append(CampusCardPersonaTag(emoji: "📌", title: "\(regular.slot)常去「\(shortName)」"))
            }
            if tags.count > 4 {
                tags = Array(tags.prefix(4))
            }
        }

        return CampusCardAnalyticsReport(
            totalSpend: totalSpend,
            totalIncome: totalIncome,
            spendCount: spendCount,
            activeCampusDays: activeCampusDays,
            categoryTotals: orderedCategoryTotals,
            foodSubTotals: orderedFoodSubTotals,
            mealSlotStats: mealSlotStats,
            hourlyMeals: hourly,
            weekdayStat: weekdayStat,
            weekendStat: weekendStat,
            topMerchants: topMerchants,
            perMealAvg: perMealAvg,
            dailySpendRate: rate,
            runwayDays: runway?.days,
            runwayText: runway?.text,
            personaTags: tags
        )
    }

    static func color(forCategory name: String) -> Color {
        switch name {
        case "餐饮": return Color.campusOrange
        case "超市": return Color.campusTeal
        case "水电": return Color.campusPurple
        case "洗浴": return Color.campusBlue
        case "学习": return Color.campusGreen
        case "洗衣": return Color.campusSage
        case "交通": return Color.campusCourseBlue
        case "医疗": return Color.campusPink
        case "充值": return Color.campusGreen
        default: return Color.campusMuted
        }
    }
}

struct CampusMealReport: Equatable {
    static let noodlePrice = 15.0
    private static let canteenRegex = try? NSRegularExpression(pattern: #"[一-龥]{1,4}(?:苑|食堂|餐厅|美食城|餐饮中心)"#)

    let fromDate: String
    let toDate: String
    let meals: Int
    let mealSpend: Double
    let totalSpend: Double
    let days: Int
    let canteenName: String?
    let canteenCount: Int
    let stallName: String?
    let stallCount: Int
    let earliest: CampusCardTransaction?
    let latest: CampusCardTransaction?
    let breakfastDays: Int
    let lateNights: Int
    let drinks: Int
    let priciest: CampusCardTransaction?
    let hourlyCounts: [Int]
    let favoriteMerchants: [(name: String, count: Int)]

    static func == (lhs: CampusMealReport, rhs: CampusMealReport) -> Bool {
        lhs.fromDate == rhs.fromDate
            && lhs.toDate == rhs.toDate
            && lhs.meals == rhs.meals
            && lhs.mealSpend == rhs.mealSpend
            && lhs.totalSpend == rhs.totalSpend
            && lhs.days == rhs.days
            && lhs.canteenName == rhs.canteenName
            && lhs.canteenCount == rhs.canteenCount
            && lhs.stallName == rhs.stallName
            && lhs.stallCount == rhs.stallCount
            && lhs.earliest == rhs.earliest
            && lhs.latest == rhs.latest
            && lhs.breakfastDays == rhs.breakfastDays
            && lhs.lateNights == rhs.lateNights
            && lhs.drinks == rhs.drinks
            && lhs.priciest == rhs.priciest
            && lhs.hourlyCounts == rhs.hourlyCounts
            && lhs.favoriteMerchants.count == rhs.favoriteMerchants.count
            && zip(lhs.favoriteMerchants, rhs.favoriteMerchants).allSatisfy { $0.name == $1.name && $0.count == $1.count }
    }

    var dateRangeText: String {
        fromDate == toDate ? fromDate : "\(fromDate) 至 \(toDate)"
    }

    var avgMeal: Double {
        meals == 0 ? 0 : mealSpend / Double(meals)
    }

    var mealShare: Double {
        totalSpend <= 0 ? 0 : mealSpend / totalSpend
    }

    var noodleBowls: Int {
        Int(mealSpend / Self.noodlePrice)
    }

    var persona: (title: String, line: String) {
        if days > 0 && Double(breakfastDays) / Double(days) >= 0.6 {
            return ("早八战神", "七点的食堂，有你的固定机位")
        }
        if meals > 0 && Double(lateNights) / Double(meals) >= 0.15 {
            return ("深夜食堂常客", "月亮不睡你不睡，夜宵摊都记得你")
        }
        if meals > 0 && Double(drinks) / Double(meals) >= 0.2 {
            return ("续命饮品依赖者", "血液成分：咖啡因、糖，和一点点 ddl")
        }
        if let canteenName, meals > 0 && Double(canteenCount) / Double(meals) >= 0.6 {
            return ("\(canteenName)钉子户", "打饭阿姨大概已经认得你了")
        }
        return ("规律干饭人", "按时吃饭，是最朴素的自律")
    }

    var peak: (hour: Int, quip: String)? {
        guard let maxVal = hourlyCounts.max(), maxVal > 0,
              let hour = hourlyCounts.firstIndex(of: maxVal) else {
            return nil
        }
        let quip: String
        switch hour {
        case 5...9: quip = "早起的人有早饭吃"
        case 11...12: quip = "和全校一起抢饭，手速是练出来的"
        case 17...18: quip = "晚饭一顿不落"
        case 21...23, 0...3: quip = "夜色正浓，饭点正好"
        default: quip = "错峰干饭，不用排队"
        }
        return (hour, quip)
    }

    static func canteenOf(_ tx: CampusCardTransaction) -> String? {
        guard let regex = canteenRegex else { return nil }
        for text in [CampusCardAnalyzer.displayMerchant(for: tx), tx.description] {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               let r = Range(match.range, in: text) {
                return String(text[r])
            }
        }
        return nil
    }

    static func build(from transactions: [CampusCardTransaction]) -> CampusMealReport? {
        let spends = transactions.filter { $0.amount < 0 && $0.time.count >= 10 }
        let meals = spends.filter { CampusCardAnalyzer.detailedCategory(for: $0) == "餐饮" }
        guard !meals.isEmpty else { return nil }

        let dates = spends.map { String($0.time.prefix(10)) }.sorted()
        guard let fromDate = dates.first, let toDate = dates.last else { return nil }

        let clocked: [(tx: CampusCardTransaction, minute: Int)] = meals.compactMap { tx in
            guard let min = CampusCardAnalyzer.minuteClockOf(tx.time) else { return nil }
            return (tx, min)
        }

        var canteenCounts: [String: Int] = [:]
        var canteenHits = 0
        var stallCounts: [String: Int] = [:]
        var hourly = Array(repeating: 0, count: 24)
        var mealDays = Set<String>()
        var drinks = 0

        for tx in meals {
            mealDays.insert(String(tx.time.prefix(10)))
            if let c = canteenOf(tx) {
                canteenCounts[c, default: 0] += 1
                canteenHits += 1
            }
            let m = CampusCardAnalyzer.displayMerchant(for: tx)
            if !m.isEmpty && m != "未知商户" {
                stallCounts[m, default: 0] += 1
            }
            if CampusCardAnalyzer.foodSubCategory(for: tx) == "饮品" {
                drinks += 1
            }
            if let h = CampusCardAnalyzer.hourOf(tx.time) {
                hourly[h] += 1
            }
        }

        let topCanteen: (name: String, count: Int)? = (canteenHits * 2 >= meals.count)
            ? canteenCounts.max(by: { $0.value < $1.value }).map { ($0.key, $0.value) }
            : nil
        let sortedStalls = stallCounts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        let topStall = sortedStalls.first.map { ($0.key, $0.value) }
        let favorites = Array(sortedStalls.prefix(3).map { (name: $0.key, count: $0.value) })

        let earliest = clocked.filter { $0.minute >= 5 * 60 }.min(by: { $0.minute < $1.minute })?.tx
        let latest = clocked.max(by: { $0.minute < $1.minute })?.tx
        let breakfastDays = Set(
            clocked
                .filter { $0.minute >= 5 * 60 && $0.minute < 10 * 60 }
                .map { String($0.tx.time.prefix(10)) }
        ).count
        let lateNights = clocked.filter { $0.minute >= 22 * 60 }.count
        let priciest = meals.min(by: { $0.amount < $1.amount })

        return CampusMealReport(
            fromDate: fromDate,
            toDate: toDate,
            meals: meals.count,
            mealSpend: meals.reduce(0.0) { $0 + abs($1.amount) },
            totalSpend: spends.reduce(0.0) { $0 + abs($1.amount) },
            days: mealDays.count,
            canteenName: topCanteen?.name,
            canteenCount: topCanteen?.count ?? 0,
            stallName: topStall?.0,
            stallCount: topStall?.1 ?? 0,
            earliest: earliest,
            latest: latest,
            breakfastDays: breakfastDays,
            lateNights: lateNights,
            drinks: drinks,
            priciest: priciest,
            hourlyCounts: hourly,
            favoriteMerchants: favorites
        )
    }
}

// MARK: - Analytics Dashboard View

struct CampusCardAnalyticsView: View {
    @ObservedObject var card: CampusCardStore
    @State private var showMealReportSheet = false

    private var report: CampusCardAnalyticsReport {
        CampusCardAnalyzer.analyze(transactions: card.transactions, balance: card.cardInfo?.balance)
    }

    private var mealReport: CampusMealReport? {
        CampusMealReport.build(from: card.transactions)
    }

    var body: some View {
        let analytics = report
        let diningReport = mealReport

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("查询时间范围", selection: $card.selectedRange) {
                    ForEach(CampusCardRange.allCases) { r in
                        Text(r.label).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: card.selectedRange) { _, _ in
                    Task { await card.refresh() }
                }

                if card.canLoadMore {
                    loadAllBanner
                }

                if let err = card.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if card.isLoading && card.transactions.isEmpty {
                    ProgressView("正在分析校园卡流水…")
                        .frame(maxWidth: .infinity)
                        .padding(30)
                } else if analytics.spendCount == 0 {
                    EmptyState(
                        icon: "chart.pie",
                        title: "当前范围暂无消费数据",
                        detail: "切换更长时间范围或先刷新校园卡流水后再查看消费洞察。"
                    )
                } else {
                    summaryHeroCard(analytics)

                    if let diningReport {
                        mealReportBanner(diningReport)
                    }

                    if !analytics.personaTags.isEmpty {
                        personaCard(analytics.personaTags)
                    }

                    if !analytics.categoryTotals.isEmpty {
                        categoryBreakdownCard(analytics)
                    }

                    if !analytics.foodSubTotals.isEmpty {
                        foodSubBreakdownCard(analytics)
                    }

                    if !analytics.mealSlotStats.isEmpty {
                        mealSlotsCard(analytics)
                    }

                    if analytics.hourlyMeals.contains(where: { $0 > 0 }) {
                        hourlyDistributionCard(analytics.hourlyMeals)
                    }

                    weekdayWeekendCard(analytics)

                    if !analytics.topMerchants.isEmpty {
                        topMerchantsCard(analytics)
                    }

                    Text("统计仅基于本机已拉取的 \(card.transactions.count) 条校园卡真实流水本地计算，不上传任何数据。")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 4)
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("消费洞察")
        .navigationBarTitleDisplayMode(.inline)
        .safeRefreshable {
            await card.refresh()
        }
        .sheet(isPresented: $showMealReportSheet) {
            if let diningReport {
                MealReportPosterSheet(report: diningReport, rangeLabel: card.selectedRange.label)
            }
        }
    }

    private var loadAllBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray.full.fill")
                .foregroundStyle(Color.campusBlue)
            VStack(alignment: .leading, spacing: 2) {
                Text("当前已载入 \(card.transactions.count) / \(card.totalCount) 条流水")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
                Text("加载全部流水可获得更准确的分类与干饭画像")
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
            }
            Spacer(minLength: 6)
            Button {
                Task { await card.loadAllPagesForCurrentRange() }
            } label: {
                if card.isLoadingAllPages {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.small)
                        Text("\(card.loadedAllPagesProgress)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.campusBlue)
                    }
                } else {
                    Text("加载全部")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.campusBlue, in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .disabled(card.isLoadingAllPages)
        }
        .padding(14)
        .background(Color.campusBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private func summaryHeroCard(_ r: CampusCardAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("\(card.selectedRange.label)支出概览", systemImage: "chart.pie.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(r.spendCount) 笔消费")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.20), in: Capsule())
            }

            Text(String(format: "¥%.2f", r.totalSpend))
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .monospacedDigit()

            HStack(spacing: 14) {
                statPill(label: "入账充值", value: String(format: "¥%.2f", r.totalIncome))
                if let avgMeal = r.perMealAvg {
                    statPill(label: "每顿均价", value: String(format: "¥%.1f", avgMeal))
                }
                if r.activeCampusDays > 0 {
                    statPill(label: "干饭天数", value: "\(r.activeCampusDays) 天")
                }
            }

            if let runwayText = r.runwayText {
                Label(runwayText, systemImage: "hourglass")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.20), in: Capsule())
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.99, green: 0.56, blue: 0.25), Color(red: 0.91, green: 0.35, blue: 0.38)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private func statPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.80))
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
    }

    private func mealReportBanner(_ report: CampusMealReport) -> some View {
        Button {
            showMealReportSheet = true
        } label: {
            HStack(spacing: 12) {
                Text("🍜")
                    .font(.title)
                    .frame(width: 48, height: 48)
                    .background(Color.campusOrange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 3) {
                    Text("生成「干饭人账单」海报")
                        .font(.headline)
                        .foregroundStyle(Color.campusInk)
                    Text("人设：\(report.persona.title) · 共 \(report.meals) 顿 · 约 \(report.noodleBowls) 碗牛肉面")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusOrange)
            }
            .padding(16)
            .campusCard()
        }
        .buttonStyle(.plain)
    }

    private func personaCard(_ tags: [CampusCardPersonaTag]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("饮食画像")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(tags) { tag in
                    HStack(spacing: 6) {
                        Text(tag.emoji)
                        Text(tag.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.campusOrange.opacity(0.10), in: Capsule())
                }
            }
        }
        .padding(16)
        .campusCard()
    }

    private func categoryBreakdownCard(_ r: CampusCardAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("消费类别占比")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            ForEach(r.categoryTotals, id: \.name) { item in
                let ratio = r.totalSpend > 0 ? item.amount / r.totalSpend : 0
                let tint = CampusCardAnalyzer.color(forCategory: item.name)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                        Spacer()
                        Text(String(format: "¥%.2f · %.0f%%", item.amount, ratio * 100))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.campusMuted)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.campusCanvas)
                            Capsule()
                                .fill(tint)
                                .frame(width: max(6, geo.size.width * min(1, max(0, ratio))))
                        }
                    }
                    .frame(height: 8)
                }
            }
        }
        .padding(16)
        .campusCard()
    }

    private func foodSubBreakdownCard(_ r: CampusCardAnalyticsReport) -> some View {
        let subTotal = r.foodSubTotals.reduce(0.0) { $0 + $1.amount }
        return VStack(alignment: .leading, spacing: 12) {
            Text("主食偏好分布")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            ForEach(r.foodSubTotals, id: \.name) { item in
                let ratio = subTotal > 0 ? item.amount / subTotal : 0
                HStack(spacing: 10) {
                    Text(item.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                        .frame(width: 40, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.campusCanvas)
                            Capsule()
                                .fill(Color.campusOrange.opacity(0.85))
                                .frame(width: max(6, geo.size.width * min(1, max(0, ratio))))
                        }
                    }
                    .frame(height: 8)
                    Text(String(format: "¥%.0f (%.0f%%)", item.amount, ratio * 100))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.campusMuted)
                        .frame(width: 82, alignment: .trailing)
                }
            }
        }
        .padding(16)
        .campusCard()
    }

    private func mealSlotsCard(_ r: CampusCardAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("用餐时段统计")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(r.mealSlotStats) { slot in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(slot.label)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                            Text("\(slot.count) 天")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.campusOrange)
                        }
                        Text(String(format: "合计 ¥%.1f", slot.totalAmount))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.campusMuted)
                        Text(String(format: "均价 ¥%.1f / 天", slot.avgPerDay))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.campusBlue)
                    }
                    .padding(12)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(16)
        .campusCard()
    }

    private func hourlyDistributionCard(_ hourly: [Int]) -> some View {
        let maxCount = max(1, hourly.max() ?? 1)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("24 小时干饭分布")
                    .font(.headline)
                    .foregroundStyle(Color.campusInk)
                Spacer()
                if let peakIdx = hourly.firstIndex(of: maxCount), (hourly.max() ?? 0) > 0 {
                    Text("高峰 \(peakIdx):00")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusOrange)
                }
            }

            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<24, id: \.self) { hour in
                    let count = hourly[hour]
                    let barHeight = count == 0 ? 3.0 : max(8.0, Double(count) / Double(maxCount) * 86.0)
                    let isPeak = count > 0 && count == maxCount
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(isPeak ? Color.campusOrange : (count > 0 ? Color.campusBlue.opacity(0.65) : Color.campusHairline))
                            .frame(height: barHeight)
                        Text(hour % 6 == 0 ? "\(hour)" : "")
                            .font(.system(size: 8).monospacedDigit())
                            .foregroundStyle(Color.campusMuted)
                            .frame(height: 10)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 104, alignment: .bottom)
        }
        .padding(16)
        .campusCard()
    }

    private func weekdayWeekendCard(_ r: CampusCardAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("工作日 vs 周末")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            HStack(spacing: 12) {
                dayTypeTile(r.weekdayStat, tint: Color.campusBlue)
                dayTypeTile(r.weekendStat, tint: Color.campusTeal)
            }
        }
        .padding(16)
        .campusCard()
    }

    private func dayTypeTile(_ stat: CampusCardDayTypeStat, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(stat.label)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(tint)
            Text(String(format: "¥%.1f / 天", stat.avgPerDay))
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(Color.campusInk)
            Text("活跃 \(stat.activeDays) 天 · 共 ¥\(String(format: "%.0f", stat.totalAmount))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color.campusMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func topMerchantsCard(_ r: CampusCardAnalyticsReport) -> some View {
        let maxAmt = max(1.0, r.topMerchants.first?.totalAmount ?? 1.0)
        return VStack(alignment: .leading, spacing: 12) {
            Text("常去档口与商户 TOP \(r.topMerchants.count)")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            ForEach(Array(r.topMerchants.enumerated()), id: \.element.id) { idx, merchant in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(idx + 1). \(merchant.name)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.campusInk)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(String(format: "¥%.1f · %d 笔", merchant.totalAmount, merchant.count))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.campusMuted)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.campusCanvas)
                            Capsule()
                                .fill(idx == 0 ? Color.campusOrange : Color.campusBlue.opacity(0.55))
                                .frame(width: max(6, geo.size.width * min(1, merchant.totalAmount / maxAmt)))
                        }
                    }
                    .frame(height: 6)
                }
            }
        }
        .padding(16)
        .campusCard()
    }
}

// MARK: - Shareable Meal Report Poster Sheet

private struct ExportedMealPosterFile: Identifiable {
    var id: String { url.absoluteString }
    let url: URL
}

struct MealReportPosterSheet: View {
    let report: CampusMealReport
    let rangeLabel: String
    @Environment(\.dismiss) private var dismiss
    @State private var exportedFile: ExportedMealPosterFile?
    @State private var renderError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    MealReportPosterCard(report: report, rangeLabel: rangeLabel)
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
                            .background(Color.campusOrange, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)

                    Text("图片由本机纯离线渲染（3× 高清 PNG），不会上传任何消费数据。")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("干饭人账单")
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
        let renderView = MealReportPosterCard(report: report, rangeLabel: rangeLabel)
            .padding(16)
            .background(Color(red: 0.99, green: 0.96, blue: 0.93))
            .environment(\.colorScheme, .light)

        let renderer = ImageRenderer(content: renderView)
        renderer.scale = 3.0
        guard let image = renderer.uiImage, let data = image.pngData() else {
            renderError = "生成海报图片失败，请重试。"
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xjtu-meal-report.png")
        do {
            try data.write(to: url, options: .atomic)
            exportedFile = ExportedMealPosterFile(url: url)
        } catch {
            renderError = "保存临时图片失败：\(error.localizedDescription)"
        }
    }
}

private struct MealReportPosterCard: View {
    let report: CampusMealReport
    let rangeLabel: String

    var body: some View {
        let persona = report.persona
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("仙小帮 · 干饭人账单")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.white.opacity(0.9))
                    Text("\(rangeLabel) · \(report.dateRangeText)")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.78))
                }
                Spacer()
                Text("XJTU")
                    .font(.caption.weight(.black))
                    .foregroundStyle(Color(red: 0.90, green: 0.35, blue: 0.25))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(persona.title)
                    .font(.system(size: 30, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                Text(persona.line)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.92))
            }

            HStack(spacing: 10) {
                posterMetric(label: "累计干饭", value: "\(report.meals) 顿")
                posterMetric(label: "餐饮总计", value: String(format: "¥%.0f", report.mealSpend))
                posterMetric(label: "相当于牛肉面", value: "\(report.noodleBowls) 碗")
            }

            VStack(alignment: .leading, spacing: 10) {
                posterDetailRow(
                    title: "均价与占比",
                    value: String(format: "每顿 ¥%.1f · 占总消费 %.0f%%", report.avgMeal, report.mealShare * 100)
                )
                if let canteen = report.canteenName {
                    posterDetailRow(title: "常驻食堂", value: "\(canteen)（\(report.canteenCount) 次）")
                }
                if let earliest = report.earliest {
                    posterDetailRow(title: "最早一顿", value: "\(shortClock(earliest.time)) · \(CampusCardAnalyzer.displayMerchant(for: earliest))")
                }
                if let latest = report.latest {
                    posterDetailRow(title: "最晚一顿", value: "\(shortClock(latest.time)) · \(CampusCardAnalyzer.displayMerchant(for: latest))")
                }
                if let priciest = report.priciest {
                    posterDetailRow(title: "最豪横一顿", value: String(format: "¥%.2f · %@", abs(priciest.amount), CampusCardAnalyzer.displayMerchant(for: priciest)))
                }
                if let peak = report.peak {
                    posterDetailRow(title: "干饭高峰", value: "\(peak.hour):00 · \(peak.quip)")
                }
            }
            .padding(14)
            .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 16))

            if !report.favoriteMerchants.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("真爱档口 TOP \(report.favoriteMerchants.count)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.white.opacity(0.9))
                    ForEach(Array(report.favoriteMerchants.enumerated()), id: \.offset) { idx, item in
                        HStack {
                            Text("\(idx + 1). \(item.name)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer()
                            Text("\(item.count) 次")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Color.white.opacity(0.85))
                        }
                    }
                }
            }

            Divider().overlay(Color.white.opacity(0.28))

            HStack {
                Text("数据源自本机校园卡真实流水 · 纯本地生成")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.75))
                Spacer()
                Text("仙小帮 iOS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
            }
        }
        .padding(22)
        .frame(width: 350)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.99, green: 0.54, blue: 0.24),
                    Color(red: 0.90, green: 0.30, blue: 0.33)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 26)
        )
    }

    private func posterMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.82))
            Text(value)
                .font(.subheadline.weight(.black).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
    }

    private func posterDetailRow(title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.78))
                .frame(width: 66, alignment: .leading)
            Text(value)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    private func shortClock(_ time: String) -> String {
        guard let space = time.firstIndex(of: " ") else { return time }
        return String(time[time.index(after: space)...].prefix(5))
    }
}
