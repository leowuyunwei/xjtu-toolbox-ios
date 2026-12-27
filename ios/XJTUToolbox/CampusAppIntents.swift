import AppIntents
import Foundation
import SwiftUI

// MARK: - Notification Bridge for AppIntents Deep Links

extension Notification.Name {
    static let campusOpenDeepLink = Notification.Name("cn.xjtu.toolbox.openDeepLink")
}

// MARK: - Native Siri & Shortcuts Intents (Wave 39, zero extra entitlements)

struct NextClassSummaryIntent: AppIntent {
    static var title: LocalizedStringResource = "查询下一节课"
    static var description = IntentDescription("读取本机已同步的课表与体育场馆预约，播报今天正在进行或即将开始的安排。")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let now = Date()
        let cal = ExamCountdown.campusCalendar
        let today = cal.startOfDay(for: now)
        let todayStr = XjtuBellTime.campusTodayString(offsetDays: 0, now: now)
        let weekday = (cal.component(.weekday, from: today) + 5) % 7 + 1
        let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)

        let venueSyncEnabled = UserDefaults.standard.object(forKey: "xjtu.venue.autoSyncAgenda.v1") == nil
            || UserDefaults.standard.bool(forKey: "xjtu.venue.autoSyncAgenda.v1")
        let nextVenue: VenueBookedSlot? = {
            guard venueSyncEnabled,
                  let vData = UserDefaults.standard.data(forKey: "xjtu.venue.cachedOrders.v1"),
                  let orders = try? JSONDecoder().decode([VenueOrderInfo].self, from: vData) else {
                return nil
            }
            return VenueBookedSlot.extractActiveSlots(from: orders)
                .filter { $0.dateString == todayStr && nowMin < $0.endMinute }
                .sorted { $0.startMinute < $1.startMinute }
                .first
        }()

        func venueSpeech(_ v: VenueBookedSlot) -> String {
            let place = [v.venueName, v.areaName].filter { !$0.isEmpty }.joined(separator: " ")
            let pending = v.isPendingPayment ? "（待支付）" : ""
            if nowMin >= v.startMinute {
                return "你有一场正在进行的体育场馆预约：\(place)\(pending)（\(v.timeRangeText)）。"
            }
            return "下一项体育场馆预约是\(place)\(pending)，\(v.startMinute - nowMin)分钟后开始（\(v.timeRangeText)）。"
        }

        let snap: CampusCachedSnapshot? = {
            guard let data = UserDefaults.standard.data(forKey: "campus.snapshot.v2") else { return nil }
            return try? JSONDecoder().decode(CampusCachedSnapshot.self, from: data)
        }()

        guard let snap, !snap.courses.isEmpty else {
            if let v = nextVenue {
                return .result(dialog: "\(venueSpeech(v))")
            }
            return .result(dialog: "还没有同步到课表哦，请先打开仙小帮登录一次。")
        }

        let week: Int? = {
            if let rawStart = snap.termStartDate, let startDate = ExamCountdown.parseDate(rawStart) {
                let startDay = cal.startOfDay(for: startDate)
                let wd = cal.component(.weekday, from: startDay)
                let offset = (wd + 5) % 7
                if let monday = cal.date(byAdding: .day, value: -offset, to: startDay) {
                    let diffDays = cal.dateComponents([.day], from: monday, to: today).day ?? 0
                    return Int(floor(Double(diffDays) / 7.0)) + 1
                }
            }
            return snap.currentWeek
        }()

        guard let activeWeek = week, activeWeek > 0 else {
            if let v = nextVenue {
                return .result(dialog: "当前不在教学周内。\(venueSpeech(v))")
            }
            return .result(dialog: "当前不在教学周内，好好享受假期吧。")
        }

        let summer = XjtuBellTime.isSummerTime(now: now)
        let todayCourses = snap.courses
            .filter { $0.weekday == weekday && $0.isActive(in: activeWeek) }
            .compactMap { c -> (course: Course, startMin: Int, endMin: Int, rangeText: String)? in
                guard let s = XjtuBellTime.slot(for: c.start, summer: summer),
                      let e = XjtuBellTime.slot(for: max(c.start, c.end), summer: summer) else {
                    return nil
                }
                return (c, s.startMinuteOfDay, e.endMinuteOfDay, "\(s.startText)-\(e.endText)")
            }
            .sorted { $0.startMin < $1.startMin }

        let nextCourse = todayCourses.first(where: { nowMin < $0.endMin })

        if let next = nextCourse {
            let locText = next.course.room.isEmpty ? "" : "，教室在\(next.course.room)"
            let courseMsg: String
            if nowMin >= next.startMin {
                courseMsg = "你正在上\(next.course.name)（\(next.rangeText)）\(locText)。"
            } else {
                let minsLeft = next.startMin - nowMin
                courseMsg = "下一节课是\(next.course.name)，\(minsLeft)分钟后开始（\(next.rangeText)）\(locText)。"
            }
            if let v = nextVenue {
                let courseOngoing = nowMin >= next.startMin
                let venueOngoing = nowMin >= v.startMinute
                if venueOngoing && !courseOngoing {
                    return .result(dialog: "\(venueSpeech(v)) 之后课程\(next.course.name)在\(next.rangeText)。")
                } else if !courseOngoing && v.startMinute < next.startMin {
                    return .result(dialog: "\(venueSpeech(v)) 下一节课\(next.course.name)在\(next.rangeText)。")
                } else {
                    return .result(dialog: "\(courseMsg) 之后还有体育场馆预约：\(v.venueName)（\(v.timeRangeText)）。")
                }
            }
            return .result(dialog: "\(courseMsg)")
        }

        if let v = nextVenue {
            let tail = todayCourses.isEmpty ? "今天没有课程安排。" : "今天的课程已经全部结束啦。"
            return .result(dialog: "\(tail)\(venueSpeech(v))")
        }

        let emptyMsg = todayCourses.isEmpty ? "今天没有课程安排，好好休息吧。" : "今天的课程已经全部结束啦。"
        return .result(dialog: "\(emptyMsg)")
    }
}

struct OpenCampusPayCodeIntent: AppIntent {
    static var title: LocalizedStringResource = "打开校园卡付款码"
    static var description = IntentDescription("直达仙小帮校园卡动态付款码页面，适合绑定 iPhone 操作按钮。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: .campusOpenDeepLink, object: "pay")
        }
        return .result()
    }
}

struct OpenCampusMapIntent: AppIntent {
    static var title: LocalizedStringResource = "打开校园地图"
    static var description = IntentDescription("直达四校区离线校园地图与当前定位。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: .campusOpenDeepLink, object: "map")
        }
        return .result()
    }
}

struct OpenLibrarySeatIntent: AppIntent {
    static var title: LocalizedStringResource = "打开图书馆选座"
    static var description = IntentDescription("直达兴庆/雁塔/创新港图书馆选座页面。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: .campusOpenDeepLink, object: "library")
        }
        return .result()
    }
}

struct CampusAppShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NextClassSummaryIntent(),
            phrases: [
                "用\(.applicationName)查下一节课",
                "\(.applicationName)今天还有什么课"
            ],
            shortTitle: "查下一节课",
            systemImageName: "calendar.badge.clock"
        )
        AppShortcut(
            intent: OpenCampusPayCodeIntent(),
            phrases: [
                "打开\(.applicationName)付款码",
                "用\(.applicationName)刷饭卡"
            ],
            shortTitle: "校园卡付款码",
            systemImageName: "barcode.viewfinder"
        )
        AppShortcut(
            intent: OpenCampusMapIntent(),
            phrases: [
                "打开\(.applicationName)校园地图"
            ],
            shortTitle: "校园地图",
            systemImageName: "map.fill"
        )
        AppShortcut(
            intent: OpenLibrarySeatIntent(),
            phrases: [
                "打开\(.applicationName)图书馆选座"
            ],
            shortTitle: "图书馆选座",
            systemImageName: "chair.lounge.fill"
        )
    }
}

struct CampusShortcutsGuideView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Siri 与快捷指令已就绪", systemImage: "mic.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("无需额外配置权限，打开系统「快捷指令」App 即可添加仙小帮指令，或将其绑定到 iPhone 操作按钮与轻点背面。")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.9))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(
                    LinearGradient(colors: [Color.campusPurple, Color.campusBlue], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22)
                )

                shortcutRow(icon: "calendar.badge.clock", color: .campusBlue, title: "查询下一节课", phrase: "“嘿 Siri，用仙小帮查下一节课”", note: "无需打开 App，直接语音播报今日当前/下一节课与教室。")
                shortcutRow(icon: "barcode.viewfinder", color: .campusOrange, title: "打开校园卡付款码", phrase: "“嘿 Siri，打开仙小帮付款码”", note: "强烈推荐绑定到 iPhone 15 Pro+ 操作按钮，食堂秒开付款码。")
                shortcutRow(icon: "map.fill", color: .campusTeal, title: "打开校园地图", phrase: "“嘿 Siri，打开仙小帮校园地图”", note: "直达四校区离线地图并判断当前所在校区。")
                shortcutRow(icon: "chair.lounge.fill", color: .campusGreen, title: "打开图书馆选座", phrase: "“嘿 Siri，打开仙小帮图书馆选座”", note: "一键直达三校区图书馆实时平面图选座。")
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("Siri 与快捷指令")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func shortcutRow(icon: String, color: Color, title: String, phrase: String, note: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(color)
                .frame(width: 38, height: 38)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(Color.campusInk)
                Text(phrase).font(.caption.weight(.semibold)).foregroundStyle(color)
                Text(note).font(.caption2).foregroundStyle(Color.campusMuted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(14)
        .campusCard()
    }
}
