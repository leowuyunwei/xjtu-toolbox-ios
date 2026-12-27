import ActivityKit
import SwiftUI
import WidgetKit

private enum LiveIslandPalette {
    static let blue = Color(red: 0.20, green: 0.44, blue: 0.96)
    static let teal = Color(red: 0.12, green: 0.60, blue: 0.72)
    static let purple = Color(red: 0.52, green: 0.40, blue: 0.88)
    static let green = Color(red: 0.20, green: 0.67, blue: 0.50)
    static let orange = Color(red: 0.97, green: 0.56, blue: 0.25)
    static let pink = Color(red: 0.89, green: 0.36, blue: 0.57)
    static let surface = Color(red: 0.09, green: 0.11, blue: 0.17)

    static func accent(for key: String) -> Color {
        switch key {
        case "teal": return teal
        case "purple": return purple
        case "green": return green
        case "orange": return orange
        case "pink": return pink
        default: return blue
        }
    }

    static func agendaIcon(for kind: String) -> String {
        switch kind {
        case "exam": return "pencil.and.list.clipboard"
        case "custom": return "calendar.badge.plus"
        case "venue": return "sportscourt.fill"
        default: return "book.fill"
        }
    }

    static func agendaBadge(kind: String, phase: String) -> String {
        if phase == "finished" { return "已结束" }
        if phase == "ongoing" {
            switch kind {
            case "exam": return "考试中"
            case "custom": return "进行中"
            case "venue": return "运动中"
            default: return "上课中"
            }
        }
        switch kind {
        case "exam": return "即将开考"
        case "custom": return "即将开始"
        case "venue": return "即将开场"
        default: return "即将上课"
        }
    }

    static func shortLocation(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        return String(trimmed.prefix(8))
    }

    static func safeRange(start: Date, end: Date) -> ClosedRange<Date> {
        let safeEnd = max(start.addingTimeInterval(1), end)
        return start...safeEnd
    }

    static func mmss(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - 1. Agenda Live Activity (Courses / Exams / Custom Events)

struct CampusAgendaLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CampusAgendaActivityAttributes.self) { context in
            agendaLockScreenView(context: context)
                .widgetURL(URL(string: "xjtu-toolbox://agenda"))
                .activityBackgroundTint(LiveIslandPalette.surface.opacity(0.94))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let now = Date()
            let isFinished = context.state.phase == "finished" || context.isStale || now >= context.state.endDate
            let effectivePhase = isFinished ? "finished" : (now >= context.state.startDate ? "ongoing" : context.state.phase)
            let accent = LiveIslandPalette.accent(for: context.attributes.accentKey)
            let icon = LiveIslandPalette.agendaIcon(for: context.attributes.kind)
            let badge = LiveIslandPalette.agendaBadge(kind: context.attributes.kind, phase: effectivePhase)
            let targetDate = effectivePhase == "ongoing" ? context.state.endDate : context.state.startDate
            let countdownRange = LiveIslandPalette.safeRange(start: now, end: targetDate)
            let sessionRange = LiveIslandPalette.safeRange(start: context.state.startDate, end: context.state.endDate)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(isFinished ? .secondary : accent)
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(isFinished ? .secondary : accent)
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if effectivePhase == "finished" {
                            Text("已结束")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(timerInterval: countdownRange, countsDown: true)
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .frame(maxWidth: 88, alignment: .trailing)
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.attributes.title)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            if !context.attributes.location.isEmpty {
                                Label(context.attributes.location, systemImage: "mappin.and.ellipse")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.86))
                                    .lineLimit(1)
                            }
                            if !context.attributes.detailLine.isEmpty {
                                Text(context.attributes.detailLine)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.68))
                                    .lineLimit(1)
                            }
                        }
                        if effectivePhase == "ongoing" {
                            ProgressView(timerInterval: sessionRange, countsDown: false) {
                                EmptyView()
                            } currentValueLabel: {
                                EmptyView()
                            }
                            .tint(accent)
                        }
                        if let next = context.state.nextTitle, !next.isEmpty {
                            Text("接下来：\(next)" + (context.state.nextLocation.map { $0.isEmpty ? "" : " · \($0)" } ?? ""))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isFinished ? .secondary : accent)
                    Text(LiveIslandPalette.shortLocation(
                        context.attributes.location,
                        fallback: context.attributes.kind == "exam" ? "考试" : (context.attributes.kind == "venue" ? "场馆" : "日程")
                    ))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                }
            } compactTrailing: {
                Group {
                    if effectivePhase == "finished" {
                        Text("结束")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(timerInterval: countdownRange, countsDown: true)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(accent)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .frame(maxWidth: 54, alignment: .trailing)
            } minimal: {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(isFinished ? .secondary : accent)
            }
            .widgetURL(URL(string: "xjtu-toolbox://agenda"))
            .keylineTint(isFinished ? .secondary : accent)
        }
    }

    private func agendaLockScreenView(context: ActivityViewContext<CampusAgendaActivityAttributes>) -> some View {
        let now = Date()
        let isFinished = context.state.phase == "finished" || context.isStale || now >= context.state.endDate
        let effectivePhase = isFinished ? "finished" : (now >= context.state.startDate ? "ongoing" : context.state.phase)
        let accent = LiveIslandPalette.accent(for: context.attributes.accentKey)
        let icon = LiveIslandPalette.agendaIcon(for: context.attributes.kind)
        let badge = LiveIslandPalette.agendaBadge(kind: context.attributes.kind, phase: effectivePhase)
        let targetDate = effectivePhase == "ongoing" ? context.state.endDate : context.state.startDate
        let countdownRange = LiveIslandPalette.safeRange(start: now, end: targetDate)
        let sessionRange = LiveIslandPalette.safeRange(start: context.state.startDate, end: context.state.endDate)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(isFinished ? Color.secondary.opacity(0.6) : accent, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(isFinished ? .secondary : accent)
                        if !context.attributes.detailLine.isEmpty {
                            Text(context.attributes.detailLine)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                    }
                    Text(context.attributes.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    if effectivePhase == "finished" {
                        Text("已结束")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white.opacity(0.75))
                    } else {
                        Text(effectivePhase == "ongoing" ? "距结束" : "距开始")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                        Text(timerInterval: countdownRange, countsDown: true)
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(accent)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }

            if effectivePhase == "ongoing" {
                ProgressView(timerInterval: sessionRange, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .tint(accent)
            }

            HStack(spacing: 10) {
                if !context.attributes.location.isEmpty {
                    Label(context.attributes.location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let next = context.state.nextTitle, !next.isEmpty {
                    Text("下节：\(next)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
            }
        }
        .padding(16)
    }
}

// MARK: - 2. Focus / White Noise Live Activity

struct CampusFocusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CampusFocusActivityAttributes.self) { context in
            focusLockScreenView(context: context)
                .widgetURL(URL(string: "xjtu-toolbox://focus"))
                .activityBackgroundTint(LiveIslandPalette.surface.opacity(0.94))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let isFinished = !context.state.isPaused && (context.isStale || Date() >= context.state.endDate)
            let range = LiveIslandPalette.safeRange(start: context.state.startDate, end: context.state.endDate)
            let icon = context.state.soundIcon.isEmpty ? "cloud.rain.fill" : context.state.soundIcon
            let accent = isFinished ? LiveIslandPalette.green : (context.state.isPaused ? LiveIslandPalette.orange : LiveIslandPalette.teal)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .foregroundStyle(accent)
                        Text(context.state.soundLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if isFinished {
                            Text("已完成")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(LiveIslandPalette.green)
                        } else if context.state.isPaused {
                            Text(LiveIslandPalette.mmss(context.state.remainingSecondsWhenPaused))
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(LiveIslandPalette.orange)
                        } else {
                            Text(timerInterval: range, countsDown: true)
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(LiveIslandPalette.teal)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .frame(maxWidth: 88, alignment: .trailing)
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(context.attributes.sessionTitle)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer()
                            Text(isFinished ? "已完成" : (context.state.isPaused ? "已暂停" : "专注中"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(accent)
                        }
                        if isFinished {
                            ProgressView(value: 1.0, total: 1.0)
                                .tint(LiveIslandPalette.green)
                        } else if context.state.isPaused {
                            let done = max(0, context.attributes.totalSeconds - context.state.remainingSecondsWhenPaused)
                            ProgressView(value: Double(done), total: Double(max(1, context.attributes.totalSeconds)))
                                .tint(LiveIslandPalette.orange)
                        } else {
                            ProgressView(timerInterval: range, countsDown: false) {
                                EmptyView()
                            } currentValueLabel: {
                                EmptyView()
                            }
                            .tint(LiveIslandPalette.teal)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
            } compactTrailing: {
                Group {
                    if isFinished {
                        Text("完成")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(LiveIslandPalette.green)
                    } else if context.state.isPaused {
                        Text(LiveIslandPalette.mmss(context.state.remainingSecondsWhenPaused))
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(LiveIslandPalette.orange)
                    } else {
                        Text(timerInterval: range, countsDown: true)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(LiveIslandPalette.teal)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .frame(maxWidth: 50, alignment: .trailing)
            } minimal: {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: "xjtu-toolbox://focus"))
            .keylineTint(accent)
        }
    }

    private func focusLockScreenView(context: ActivityViewContext<CampusFocusActivityAttributes>) -> some View {
        let isFinished = !context.state.isPaused && (context.isStale || Date() >= context.state.endDate)
        let range = LiveIslandPalette.safeRange(start: context.state.startDate, end: context.state.endDate)
        let icon = context.state.soundIcon.isEmpty ? "cloud.rain.fill" : context.state.soundIcon
        let accent = isFinished ? LiveIslandPalette.green : (context.state.isPaused ? LiveIslandPalette.orange : LiveIslandPalette.teal)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(accent, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.sessionTitle)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(context.state.soundLabel) · \(isFinished ? "计时已完成" : (context.state.isPaused ? "已暂停" : "白噪音陪伴中"))")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer(minLength: 8)
                if isFinished {
                    Text("已完成")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(accent)
                } else if context.state.isPaused {
                    Text(LiveIslandPalette.mmss(context.state.remainingSecondsWhenPaused))
                        .font(.title2.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent)
                } else {
                    Text(timerInterval: range, countsDown: true)
                        .font(.title2.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent)
                        .multilineTextAlignment(.trailing)
                }
            }
            if isFinished {
                ProgressView(value: 1.0, total: 1.0)
                    .tint(accent)
            } else if context.state.isPaused {
                let done = max(0, context.attributes.totalSeconds - context.state.remainingSecondsWhenPaused)
                ProgressView(value: Double(done), total: Double(max(1, context.attributes.totalSeconds)))
                    .tint(accent)
            } else {
                ProgressView(timerInterval: range, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .tint(accent)
            }
        }
        .padding(16)
    }
}

// MARK: - 3. Library Seat Live Activity

struct CampusLibraryLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CampusLibraryActivityAttributes.self) { context in
            libraryLockScreenView(context: context)
                .widgetURL(URL(string: "xjtu-toolbox://library"))
                .activityBackgroundTint(LiveIslandPalette.surface.opacity(0.94))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let accent = context.state.needsUrgentAction ? LiveIslandPalette.orange : LiveIslandPalette.green

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: "chair.lounge.fill")
                            .foregroundStyle(accent)
                        Text("图书馆")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.statusText)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accent.opacity(0.18), in: Capsule())
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("座位 \(context.attributes.seatId)")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                        HStack {
                            if !context.attributes.area.isEmpty {
                                Text(context.attributes.area)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.8))
                                    .lineLimit(1)
                            }
                            Spacer()
                            if context.state.needsUrgentAction {
                                Text("轻点前往签到/返回")
                                    .font(.caption2)
                                    .foregroundStyle(accent)
                            } else {
                                HStack(spacing: 3) {
                                    Text("更新于")
                                    Text(context.state.updatedAt, style: .time)
                                }
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: "chair.lounge.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
            } compactTrailing: {
                Text(String(context.attributes.seatId.prefix(6)))
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
            } minimal: {
                Image(systemName: "chair.lounge.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: "xjtu-toolbox://library"))
            .keylineTint(accent)
        }
    }

    private func libraryLockScreenView(context: ActivityViewContext<CampusLibraryActivityAttributes>) -> some View {
        let accent = context.state.needsUrgentAction ? LiveIslandPalette.orange : LiveIslandPalette.green

        return HStack(spacing: 12) {
            Image(systemName: "chair.lounge.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(accent, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                Text("图书馆座位 · \(context.attributes.seatId)")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(context.attributes.area.isEmpty ? "点击直达图书馆选座" : context.attributes.area)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text(context.state.statusText)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(accent.opacity(0.18), in: Capsule())
                Text(context.state.updatedAt, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
            }
        }
        .padding(16)
    }
}

@main
struct XJTUToolboxWidgetsBundle: WidgetBundle {
    var body: some Widget {
        CampusAgendaLiveActivity()
        CampusFocusLiveActivity()
        CampusLibraryLiveActivity()
    }
}
