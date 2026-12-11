import AVFoundation
import SwiftUI
import UIKit

// MARK: - Humanistic Campus Care Content

struct ComfortNoteItem: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let title: String
    let message: String
    let sceneTag: String
}

enum CampusCareContent {
    static func greeting(now: Date = .now) -> (headline: String, subline: String, icon: String) {
        let cal = ExamCountdown.campusCalendar
        let hour = cal.component(.hour, from: now)
        switch hour {
        case 5..<8:
            return ("早安，新的一天缓缓启程", "梧桐道还带着晨露，不急着赶路，先照顾好今天的自己。", "sunrise.fill")
        case 8..<11:
            return ("上午好，保持自己的节奏", "一件事一件事慢慢来，专注当下就已经很棒了。", "sun.and.horizon.fill")
        case 11..<14:
            return ("午间了，记得好好吃饭与小憩", "离开屏幕活动一下肩颈，给大脑留二十分钟空白。", "cup.and.saucer.fill")
        case 14..<17:
            return ("午后微光，累了就喘口气", "效率高低都会波动，允许自己偶尔停下来喝口水。", "sun.max.fill")
        case 17..<21:
            return ("傍晚好，今天辛苦了", "腾飞塔与涵英楼的晚风刚好，把白天的紧绷慢慢卸下。", "sunset.fill")
        default:
            return ("夜深了，早点休息", "没做完的事可以留到明天，今晚你值得一场安心的睡眠。", "moon.stars.fill")
        }
    }

    static let comfortNotes: [ComfortNoteItem] = [
        ComfortNoteItem(
            id: "wutong-walk",
            title: "梧桐道的风不催人",
            message: "兴庆梧桐道一年四季都在换叶落叶，可它从不和谁比长势。你也有自己的花期，按自己的步子走就够了。",
            sceneTag: "兴庆 · 梧桐东道"
        ),
        ComfortNoteItem(
            id: "siyuan-lake",
            title: "思源湖也会有平静的傍晚",
            message: "那些让你反复回想的焦虑，大多还没有发生。像湖面托住落日那样，先把这一刻的自己轻轻接住吧。",
            sceneTag: "思源湖畔"
        ),
        ComfortNoteItem(
            id: "library-lamp",
            title: "合上书页也是认真生活",
            message: "钱学森图书馆的灯夜里十点半都会熄灭，人也一样。休息不是偷懒，而是为了明天还能眼睛有光地醒来。",
            sceneTag: "钱学森图书馆"
        ),
        ComfortNoteItem(
            id: "hanying-sunset",
            title: "涵英楼顶的晚霞从不白看",
            message: "如果在工位前卡壳很久，不妨起身看一眼窗外的天色。灵感和好心情，常常都在抬头那一秒出现。",
            sceneTag: "创新港 · 涵英楼"
        ),
        ComfortNoteItem(
            id: "cherry-blossom",
            title: "樱花只开十天，却让人记住一整年",
            message: "不必事事都追求满分，也不必每天都满格电。哪怕今天只完成了一件小事，也值得给自己一句“辛苦了”。",
            sceneTag: "樱花东道"
        ),
        ComfortNoteItem(
            id: "tengfei-breeze",
            title: "把紧绷交给夜风",
            message: "肩颈发紧时，试着把肩膀沉下来两厘米、把牙关松开。这一分钟里，没有什么比你的呼吸更紧急。",
            sceneTag: "腾飞塔广场"
        ),
        ComfortNoteItem(
            id: "yanta-night",
            title: "允许自己做回普通人",
            message: "优秀从来不是你的义务，快乐与平安才是人生的底色。感到累的时候，可以坦然承认“我需要休息一下”。",
            sceneTag: "雁塔 · 林荫小路"
        ),
        ComfortNoteItem(
            id: "slow-growth",
            title: "看不见的根都在悄悄生长",
            message: "那些看起来毫无起色的日子，其实都在默默积蓄力量。别因为一时的成绩或进度，否定了整段努力。",
            sceneTag: "四大发明广场"
        ),
        ComfortNoteItem(
            id: "warm-dinner",
            title: "好好吃一顿热饭",
            message: "康桥苑的烟火气、朗清苑的一碗热汤，总比脑海里无止境的假设更能治愈人。现在去吃口喜欢的吧。",
            sceneTag: "校园烟火"
        ),
        ComfortNoteItem(
            id: "rainy-day",
            title: "下雨天适合慢下来",
            message: "如果今天的心情有点阴雨连绵，也不用强迫自己马上放晴。撑好伞，等这一阵云慢慢飘过去。",
            sceneTag: "西迁大道"
        ),
        ComfortNoteItem(
            id: "tomorrow-fresh",
            title: "明天会是全新的一页",
            message: "哪怕今天有些遗憾，太阳升起后依然会有热腾腾的早餐和新的开始。先睡个好觉，剩下的明天再说。",
            sceneTag: "夜色校园"
        ),
        ComfortNoteItem(
            id: "kind-to-self",
            title: "像对待好友一样对待自己",
            message: "如果好朋友正像你现在这样疲惫自责，你一定会抱抱他并安慰他；今天，请把同样的温柔也留给自己。",
            sceneTag: "给此刻的你"
        )
    ]

    static func initialNoteIndex(now: Date = .now) -> Int {
        let day = ExamCountdown.campusCalendar.ordinality(of: .day, in: .year, for: now) ?? 0
        return day % max(1, comfortNotes.count)
    }
}

// MARK: - Home Warm Greeting Card

struct HomeHumanCareCard: View {
    @EnvironmentObject private var theme: ThemeStore
    @State private var noteIndex: Int = CampusCareContent.initialNoteIndex()

    var body: some View {
        let greeting = CampusCareContent.greeting()
        let note = CampusCareContent.comfortNotes[noteIndex % CampusCareContent.comfortNotes.count]
        let phaseGlow = CampusTheme.glowColor(for: theme.phase)
        let phaseAccent = CampusTheme.accentColor(for: theme.phase)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: greeting.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(phaseAccent)
                    .frame(width: 34, height: 34)
                    .background(phaseGlow.opacity(0.18), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(greeting.headline)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                    Text(greeting.subline)
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        noteIndex = (noteIndex + 1) % CampusCareContent.comfortNotes.count
                    }
                } label: {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(phaseAccent)
                        .padding(8)
                        .background(phaseGlow.opacity(0.16), in: Circle())
                }
                .accessibilityLabel("换一句暖心寄语")
            }

            NavigationLink(destination: CampusComfortNoteView()) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(note.sceneTag)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.campusSage)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.campusSage.opacity(0.13), in: Capsule())
                        Spacer()
                        Label("解忧签 · 查看更多", systemImage: "chevron.right")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.campusMuted)
                    }
                    Text(note.message)
                        .font(.caption)
                        .foregroundStyle(Color.campusInk.opacity(0.88))
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                }
                .padding(12)
                .background(
                    LinearGradient(
                        colors: [phaseGlow.opacity(0.14), Color.campusSage.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 14)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .campusCard()
    }
}

// MARK: - 1. Breathing Space View (慢呼吸减压)

enum BreathingPattern: String, CaseIterable, Identifiable {
    case relax478
    case box444
    case gentle46

    var id: String { rawValue }

    var title: String {
        switch self {
        case .relax478: "4-7-8 助眠放松"
        case .box444: "4-4-4 考前稳心"
        case .gentle46: "4-6 轻柔深呼吸"
        }
    }

    var subtitle: String {
        switch self {
        case .relax478: "吸气 4 秒 · 屏息 7 秒 · 慢呼 8 秒，适合焦虑失眠时平复心率"
        case .box444: "吸 4 · 停 4 · 呼 4 · 停 4，考前或上台前快速找回专注"
        case .gentle46: "吸气 4 秒 · 呼气 6 秒，久坐学习后释放胸闷与紧绷"
        }
    }

    var steps: [(label: String, seconds: Int, scale: CGFloat)] {
        switch self {
        case .relax478:
            return [("轻轻吸气", 4, 1.0), ("温和屏息", 7, 1.0), ("缓缓呼气", 8, 0.52)]
        case .box444:
            return [("深深吸气", 4, 1.0), ("保持平静", 4, 1.0), ("慢慢呼出", 4, 0.52), ("放松停留", 4, 0.52)]
        case .gentle46:
            return [("鼻尖吸气", 4, 1.0), ("沉肩呼气", 6, 0.52)]
        }
    }
}

struct BreathingSpaceView: View {
    @State private var pattern: BreathingPattern = .gentle46
    @State private var isRunning = false
    @State private var stepIndex = 0
    @State private var secondsLeft = 4
    @State private var completedCycles = 0
    @State private var haloScale: CGFloat = 0.56
    @State private var runnerTask: Task<Void, Never>?

    private var currentStep: (label: String, seconds: Int, scale: CGFloat) {
        let list = pattern.steps
        return list[stepIndex % list.count]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Picker("呼吸节奏", selection: $pattern) {
                    ForEach(BreathingPattern.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: pattern) { _, _ in
                    stopBreathing()
                }

                Text(pattern.subtitle)
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)

                ZStack {
                    Circle()
                        .fill(Color.campusSage.opacity(0.12))
                        .frame(width: 248, height: 248)
                        .scaleEffect(haloScale * 1.06)

                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.campusTeal.opacity(0.65), Color.campusSage.opacity(0.85)],
                                center: .center,
                                startRadius: 12,
                                endRadius: 115
                            )
                        )
                        .frame(width: 205, height: 205)
                        .scaleEffect(haloScale)
                        .shadow(color: Color.campusSage.opacity(0.28), radius: 22, y: 8)

                    VStack(spacing: 6) {
                        Text(isRunning ? currentStep.label : "准备好了吗")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(Color.white)
                        Text(isRunning ? "\(secondsLeft)" : "轻触开始")
                            .font(.system(size: isRunning ? 38 : 18, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.95))
                    }
                }
                .frame(height: 270)
                .contentShape(Circle())
                .onTapGesture {
                    if isRunning { stopBreathing() } else { startBreathing() }
                }

                HStack(spacing: 14) {
                    Button {
                        if isRunning { stopBreathing() } else { startBreathing() }
                    } label: {
                        Label(isRunning ? "暂停练习" : "开始 1 分钟呼吸", systemImage: isRunning ? "pause.fill" : "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 13)
                            .background(isRunning ? Color.campusMuted : Color.campusSage, in: Capsule())
                    }
                }

                VStack(spacing: 6) {
                    Text("本次已完成 \(completedCycles) 轮呼吸")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                    Text("双肩自然下垂，把注意力轻轻放回胸口与腹部的起伏。")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(16)
                .campusCard()
            }
            .padding(20)
        }
        .onDisappear {
            stopBreathing()
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("慢呼吸减压")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func startBreathing() {
        runnerTask?.cancel()
        isRunning = true
        stepIndex = 0
        let first = pattern.steps[0]
        secondsLeft = first.seconds
        triggerSoftHaptic()
        withAnimation(.easeInOut(duration: TimeInterval(first.seconds))) {
            haloScale = first.scale
        }

        runnerTask = Task { @MainActor in
            while !Task.isCancelled && isRunning {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled && isRunning else { break }
                if secondsLeft > 1 {
                    secondsLeft -= 1
                } else {
                    let steps = pattern.steps
                    let nextIdx = (stepIndex + 1) % steps.count
                    if nextIdx == 0 {
                        completedCycles += 1
                    }
                    stepIndex = nextIdx
                    let nextStep = steps[nextIdx]
                    secondsLeft = nextStep.seconds
                    triggerSoftHaptic()
                    withAnimation(.easeInOut(duration: TimeInterval(nextStep.seconds))) {
                        haloScale = nextStep.scale
                    }
                }
            }
        }
    }

    private func stopBreathing() {
        isRunning = false
        runnerTask?.cancel()
        runnerTask = nil
        withAnimation(.easeOut(duration: 0.35)) {
            haloScale = 0.56
        }
    }

    private func triggerSoftHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .soft)
        generator.impactOccurred()
    }
}

// MARK: - 2. Mood Journal & Worry Release View (情绪树洞 · 烦恼放飞 & 心情微记)

enum MoodFeeling: String, Codable, CaseIterable, Identifiable {
    case calm
    case bright
    case tired
    case tense
    case down

    var id: String { rawValue }

    var label: String {
        switch self {
        case .calm: "平静"
        case .bright: "明朗"
        case .tired: "疲惫"
        case .tense: "紧绷"
        case .down: "低落"
        }
    }

    var icon: String {
        switch self {
        case .calm: "leaf.fill"
        case .bright: "sun.max.fill"
        case .tired: "cup.and.saucer.fill"
        case .tense: "wind"
        case .down: "cloud.rain.fill"
        }
    }

    var tint: Color {
        switch self {
        case .calm: Color.campusSage
        case .bright: Color.campusWarm
        case .tired: Color.campusTeal
        case .tense: Color.campusOrange
        case .down: Color.campusPurple
        }
    }

    var response: String {
        switch self {
        case .calm: "守住这份平静，今天也顺顺利利。"
        case .bright: "把这份明朗记下来，以后低落时翻出来暖一暖。"
        case .tired: "累了说明你已经很努力了，今晚别再和自己较劲。"
        case .tense: "深呼一口气，你不需要一个人把所有重担扛到天亮。"
        case .down: "允许自己慢下来、允许难过一会儿，我会一直在这儿。"
        }
    }
}

struct MoodJournalEntry: Identifiable, Codable, Equatable {
    let id: String
    let mood: MoodFeeling
    let text: String
    let createdAt: Date
}

struct MoodJournalView: View {
    @State private var modeIndex = 0
    @State private var selectedMood: MoodFeeling = .tense
    @State private var worryText = ""
    @State private var journalText = ""
    @State private var isFlyingAway = false
    @State private var releaseMessage: String?
    @State private var entries: [MoodJournalEntry] = []

    private static let entriesKey = "campus.moodEntries.v1"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("此处仅有你自己的声音", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusSage)
                    Text("所有写下的内容仅保存在本机或随纸飞机散去，不上传任何服务器。")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.campusSage.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))

                Picker("树洞模式", selection: $modeIndex) {
                    Text("放飞烦恼（不留痕）").tag(0)
                    Text("心情微记（本机保存）").tag(1)
                }
                .pickerStyle(.segmented)

                moodSelectorStrip

                if modeIndex == 0 {
                    worryReleaseSection
                } else {
                    moodDiarySection
                }
            }
            .padding(20)
        }
        .onAppear(perform: loadEntries)
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("情绪树洞")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var moodSelectorStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("此刻的心情像哪一种？")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.campusInk)
            HStack(spacing: 8) {
                ForEach(MoodFeeling.allCases) { mood in
                    let active = (selectedMood == mood)
                    Button {
                        selectedMood = mood
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: mood.icon)
                                .font(.subheadline)
                            Text(mood.label)
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(active ? Color.white : mood.tint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(active ? mood.tint : mood.tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .campusCard()
    }

    private var worryReleaseSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("把压在心头的事写下来")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.campusInk)

            ZStack(alignment: .topLeading) {
                TextEditor(text: $worryText)
                    .frame(minHeight: 130)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 14))
                    .opacity(isFlyingAway ? 0.15 : 1.0)
                    .scaleEffect(isFlyingAway ? 0.85 : 1.0)
                    .offset(y: isFlyingAway ? -40 : 0)

                if worryText.isEmpty && !isFlyingAway {
                    Text("比如：实验进度慢、害怕考不好、觉得自己很累……写完点下面，让它彻底飘走。")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted.opacity(0.75))
                        .padding(16)
                        .allowsHitTesting(false)
                }
            }

            Button {
                flyAwayWorry()
            } label: {
                HStack {
                    Image(systemName: "paperplane.fill")
                    Text("折成纸飞机放飞")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(worryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.campusMuted.opacity(0.5) : Color.campusWarm, in: Capsule())
            }
            .disabled(worryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isFlyingAway)

            if let releaseMessage {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(Color.campusPink)
                    Text(releaseMessage)
                        .font(.subheadline)
                        .foregroundStyle(Color.campusInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.campusWarm.opacity(0.11), in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .padding(16)
        .campusCard()
    }

    private var moodDiarySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("写给今天的一句短记")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
                TextField("记下此刻的感受或一件微小的好事…", text: $journalText, axis: .vertical)
                    .lineLimit(2...5)
                    .padding(12)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
                Button {
                    saveMoodEntry()
                } label: {
                    Label("保存到本机树洞", systemImage: "bookmark.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(journalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.campusMuted.opacity(0.5) : Color.campusSage, in: Capsule())
                }
                .disabled(journalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
            .campusCard()

            SectionTitle(title: "过往微记", subtitle: "仅存于当前设备（共 \(entries.count) 条）")

            if entries.isEmpty {
                EmptyState(icon: "book.closed", title: "树洞里还没有记录", detail: "写下开心的小事或情绪起伏，过一段时间回看会更有力量。")
            } else {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(entry.mood.label, systemImage: entry.mood.icon)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(entry.mood.tint)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(entry.mood.tint.opacity(0.12), in: Capsule())
                            Spacer()
                            Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                            Button {
                                deleteEntry(id: entry.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
                            }
                        }
                        Text(entry.text)
                            .font(.subheadline)
                            .foregroundStyle(Color.campusInk)
                    }
                    .padding(15)
                    .campusCard()
                }
            }
        }
    }

    private func flyAwayWorry() {
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(.success)
        withAnimation(.easeInOut(duration: 0.45)) {
            isFlyingAway = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            worryText = ""
            releaseMessage = "烦恼已经带着风飞远了。\(selectedMood.response)"
            withAnimation(.easeOut(duration: 0.25)) {
                isFlyingAway = false
            }
        }
    }

    private func saveMoodEntry() {
        let clean = journalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let entry = MoodJournalEntry(id: UUID().uuidString, mood: selectedMood, text: clean, createdAt: Date())
        entries.insert(entry, at: 0)
        journalText = ""
        persistEntries()
    }

    private func deleteEntry(id: String) {
        entries.removeAll { $0.id == id }
        persistEntries()
    }

    private func loadEntries() {
        guard let data = UserDefaults.standard.data(forKey: Self.entriesKey),
              let decoded = try? JSONDecoder().decode([MoodJournalEntry].self, from: data) else { return }
        entries = decoded
    }

    private func persistEntries() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.entriesKey)
        }
    }
}

// MARK: - 3. Mindful White Noise & Rest Timer (白噪音与小憩计时)

enum AmbientSoundKind: String, CaseIterable, Identifiable {
    case rain
    case wave
    case warmWind

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rain: "梧桐夜雨"
        case .wave: "温柔海浪"
        case .warmWind: "晚风褐噪"
        }
    }

    var subtitle: String {
        switch self {
        case .rain: "细腻柔和的粉红雨声，遮蔽周边杂音"
        case .wave: "缓慢起伏的潮汐节律，适合闭目小憩"
        case .warmWind: "低频温暖的微风白噪，不刺耳、更助眠"
        }
    }
}

/// Lock-free / plain-reference synthesizer core so real-time audio rendering touches no actor-isolated state.
private final class AmbientRenderCore: @unchecked Sendable {
    var mode: Int = 0
    var volume: Float = 0.28
    var seed: UInt32 = 0x1357_9BDF
    var b0: Float = 0
    var b1: Float = 0
    var b2: Float = 0
    var lp: Float = 0
    var wavePhase: Float = 0

    func nextWhite() -> Float {
        seed = seed &* 1664525 &+ 1013904223
        let bits = (seed >> 9) | 0x3F80_0000
        let val = Float(bitPattern: bits) - 1.5
        return val * 2.0
    }

    func nextSample() -> Float {
        let white = nextWhite()
        b0 = 0.99765 * b0 + white * 0.0990460
        b1 = 0.96300 * b1 + white * 0.2965164
        b2 = 0.57000 * b2 + white * 1.0526913
        let pink = (b0 + b1 + b2 + white * 0.1848) * 0.11

        switch mode {
        case 0:
            // Soft filtered rain
            lp = lp * 0.55 + pink * 0.45
            return max(-0.85, min(0.85, lp * volume))
        case 1:
            // Gentle ocean wave envelope (~8s cycle)
            wavePhase += 0.000018
            if wavePhase > 1.0 { wavePhase -= 1.0 }
            let env = 0.32 + 0.68 * (0.5 - 0.5 * cos(wavePhase * 2.0 * Float.pi))
            lp = lp * 0.82 + pink * 0.18
            return max(-0.85, min(0.85, lp * env * volume * 1.35))
        default:
            // Warm brown noise
            lp = (lp + white * 0.025) / 1.025
            return max(-0.85, min(0.85, lp * 2.6 * volume))
        }
    }
}

@MainActor
final class AmbientSoundController: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published var soundKind: AmbientSoundKind = .rain {
        didSet { core.mode = modeIndex(for: soundKind) }
    }
    @Published var volume: Double = 0.35 {
        didSet { core.volume = Float(volume) }
    }

    private let core = AmbientRenderCore()
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?

    private func modeIndex(for kind: AmbientSoundKind) -> Int {
        switch kind {
        case .rain: 0
        case .wave: 1
        case .warmWind: 2
        }
    }

    func togglePlay() {
        if isPlaying {
            stop()
        } else {
            start()
        }
    }

    func start() {
        stop()
        core.mode = modeIndex(for: soundKind)
        core.volume = Float(volume)

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        let newEngine = AVAudioEngine()
        let format = newEngine.outputNode.inputFormat(forBus: 0)
        let sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100.0
        guard let monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }

        let renderCore = core
        let node = AVAudioSourceNode(format: monoFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for frame in 0..<Int(frameCount) {
                let sample = renderCore.nextSample()
                for buffer in ablPointer {
                    if let mData = buffer.mData {
                        let ptr = mData.assumingMemoryBound(to: Float.self)
                        ptr[frame] = sample
                    }
                }
            }
            return noErr
        }

        newEngine.attach(node)
        newEngine.connect(node, to: newEngine.mainMixerNode, format: monoFormat)
        do {
            try newEngine.start()
            engine = newEngine
            sourceNode = node
            isPlaying = true
        } catch {
            isPlaying = false
        }
    }

    func stop() {
        engine?.stop()
        if let node = sourceNode {
            engine?.detach(node)
        }
        sourceNode = nil
        engine = nil
        isPlaying = false
    }
}

struct RestPresetOption: Identifiable {
    let id: Int
    let label: String
    let minutes: Int
    let hint: String
}

struct MindfulFocusView: View {
    @StateObject private var audio = AmbientSoundController()
    @State private var selectedMinutes: Int = 5
    @State private var remainingSeconds: Int = 5 * 60
    @State private var timerActive = false
    @State private var timerTask: Task<Void, Never>?

    private let presets: [RestPresetOption] = [
        RestPresetOption(id: 5, label: "5 分钟闭目远眺", minutes: 5, hint: "让眼睛和肩颈从屏幕前短暂休息"),
        RestPresetOption(id: 15, label: "15 分钟轻柔小憩", minutes: 15, hint: "不设闹钟的压迫感，安静闭上眼一会儿"),
        RestPresetOption(id: 25, label: "25 分钟柔和专注", minutes: 25, hint: "听着白噪音，只完成眼前这一件小事")
    ]

    private var formattedCountdown: String {
        let m = remainingSeconds / 60
        let s = remainingSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                timerHeroCard
                soundSelectorCard
                presetSelectorCard
            }
            .padding(20)
        }
        .onDisappear {
            stopTimer()
            audio.stop()
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("白噪音与小憩")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var timerHeroCard: some View {
        VStack(spacing: 14) {
            Text(audio.soundKind.label)
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.18), in: Capsule())

            Text(formattedCountdown)
                .font(.system(size: 52, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.white)

            Text(presets.first(where: { $0.minutes == selectedMinutes })?.hint ?? "放轻松，慢一点也没关系")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.86))
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button {
                    if timerActive || audio.isPlaying {
                        stopSession()
                    } else {
                        startSession()
                    }
                } label: {
                    Label((timerActive || audio.isPlaying) ? "暂停声景" : "开始播放与计时", systemImage: (timerActive || audio.isPlaying) ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusTeal)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Color.white, in: Capsule())
                }

                Button {
                    stopTimer()
                    remainingSeconds = selectedMinutes * 60
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(11)
                        .background(Color.white.opacity(0.20), in: Circle())
                }
                .accessibilityLabel("重置计时")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(
            LinearGradient(
                colors: [Color.campusTeal, Color.campusSage],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private var soundSelectorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("环境声景（纯本地合成，无需联网）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.campusInk)

            ForEach(AmbientSoundKind.allCases) { kind in
                let active = (audio.soundKind == kind)
                Button {
                    audio.soundKind = kind
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kind.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Text(kind.subtitle)
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                        Spacer()
                        Image(systemName: active ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(active ? Color.campusTeal : Color.campusMuted.opacity(0.5))
                    }
                    .padding(12)
                    .background(active ? Color.campusTeal.opacity(0.09) : Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.1.fill").foregroundStyle(Color.campusMuted)
                Slider(value: $audio.volume, in: 0.05...0.75)
                    .tint(Color.campusTeal)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(Color.campusMuted)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .campusCard()
    }

    private var presetSelectorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择时长")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.campusInk)
            HStack(spacing: 8) {
                ForEach(presets) { preset in
                    let active = (selectedMinutes == preset.minutes)
                    Button {
                        stopTimer()
                        selectedMinutes = preset.minutes
                        remainingSeconds = preset.minutes * 60
                    } label: {
                        Text("\(preset.minutes) 分钟")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(active ? Color.white : Color.campusInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(active ? Color.campusTeal : Color.campusCanvas, in: RoundedRectangle(cornerRadius: 11))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .campusCard()
    }

    private func startSession() {
        audio.start()
        timerActive = true
        timerTask?.cancel()
        if remainingSeconds <= 0 {
            remainingSeconds = selectedMinutes * 60
        }
        timerTask = Task { @MainActor in
            while !Task.isCancelled && timerActive && remainingSeconds > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled && timerActive else { break }
                if remainingSeconds > 1 {
                    remainingSeconds -= 1
                } else {
                    remainingSeconds = 0
                    stopSession()
                    let gen = UINotificationFeedbackGenerator()
                    gen.notificationOccurred(.success)
                    break
                }
            }
        }
    }

    private func stopSession() {
        stopTimer()
        audio.stop()
    }

    private func stopTimer() {
        timerActive = false
        timerTask?.cancel()
        timerTask = nil
    }
}

// MARK: - 4. Campus Comfort Note Drawer (交大解忧签与收藏)

struct CampusComfortNoteView: View {
    @State private var currentIndex: Int = CampusCareContent.initialNoteIndex()
    @State private var favoriteIds: Set<String> = []

    private static let favoritesKey = "campus.favoriteNotes.v1"

    private var currentNote: ComfortNoteItem {
        CampusCareContent.comfortNotes[currentIndex % CampusCareContent.comfortNotes.count]
    }

    private var favoriteNotes: [ComfortNoteItem] {
        CampusCareContent.comfortNotes.filter { favoriteIds.contains($0.id) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(currentNote.sceneTag)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.22), in: Capsule())
                        Spacer()
                        Button {
                            toggleFavorite(currentNote.id)
                        } label: {
                            Image(systemName: favoriteIds.contains(currentNote.id) ? "heart.fill" : "heart")
                                .font(.title3)
                                .foregroundStyle(Color.white)
                                .padding(6)
                        }
                        .accessibilityLabel("收藏此解忧签")
                    }

                    Text(currentNote.title)
                        .font(.title2.bold())
                        .foregroundStyle(Color.white)

                    Text(currentNote.message)
                        .font(.body)
                        .foregroundStyle(Color.white.opacity(0.95))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        drawNextNote()
                    } label: {
                        Label("再抽一张解忧签", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusWarm)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .background(Color.white, in: Capsule())
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
                .background(
                    LinearGradient(
                        colors: [Color.campusWarm, Color.campusPink],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 26)
                )

                SectionTitle(
                    title: "我收藏的温暖句子",
                    subtitle: favoriteNotes.isEmpty ? "点击卡片右上角爱心即可珍藏" : "共珍藏 \(favoriteNotes.count) 张卡片"
                )

                if favoriteNotes.isEmpty {
                    EmptyState(icon: "heart.text.square", title: "还没有收藏的句子", detail: "遇到击中你的那一句话时点亮爱心，低落时随时回来翻一翻。")
                } else {
                    ForEach(favoriteNotes) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.title)
                                    .font(.headline)
                                    .foregroundStyle(Color.campusInk)
                                Spacer()
                                Button {
                                    toggleFavorite(item.id)
                                } label: {
                                    Image(systemName: "heart.fill")
                                        .foregroundStyle(Color.campusPink)
                                }
                            }
                            Text(item.message)
                                .font(.subheadline)
                                .foregroundStyle(Color.campusMuted)
                                .lineSpacing(3)
                        }
                        .padding(16)
                        .campusCard()
                    }
                }
            }
            .padding(20)
        }
        .onAppear(perform: loadFavorites)
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("交大解忧签")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func drawNextNote() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
        withAnimation(.easeInOut(duration: 0.25)) {
            if CampusCareContent.comfortNotes.count > 1 {
                var candidate = (currentIndex + Int.random(in: 1..<CampusCareContent.comfortNotes.count)) % CampusCareContent.comfortNotes.count
                if candidate == currentIndex {
                    candidate = (currentIndex + 1) % CampusCareContent.comfortNotes.count
                }
                currentIndex = candidate
            }
        }
    }

    private func toggleFavorite(_ id: String) {
        if favoriteIds.contains(id) {
            favoriteIds.remove(id)
        } else {
            favoriteIds.insert(id)
        }
        UserDefaults.standard.set(Array(favoriteIds), forKey: Self.favoritesKey)
    }

    private func loadFavorites() {
        if let arr = UserDefaults.standard.stringArray(forKey: Self.favoritesKey) {
            favoriteIds = Set(arr)
        }
    }
}
