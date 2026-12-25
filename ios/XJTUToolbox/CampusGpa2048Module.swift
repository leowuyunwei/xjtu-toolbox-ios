import SwiftUI
import UIKit

// MARK: - XJTU GPA 2048 Mini-Game (Wave 38, ported from upstream GpaScale.kt / Gpa2048Screen.kt)

struct Gpa2048Level: Equatable {
    let gpa: Double
    let letter: String
}

enum Gpa2048Scale {
    static let levels: [Gpa2048Level] = [
        Gpa2048Level(gpa: 0.0, letter: "F"),
        Gpa2048Level(gpa: 1.3, letter: "D"),
        Gpa2048Level(gpa: 1.7, letter: "C-"),
        Gpa2048Level(gpa: 2.0, letter: "C"),
        Gpa2048Level(gpa: 2.3, letter: "C+"),
        Gpa2048Level(gpa: 2.7, letter: "B-"),
        Gpa2048Level(gpa: 3.0, letter: "B"),
        Gpa2048Level(gpa: 3.3, letter: "B+"),
        Gpa2048Level(gpa: 3.7, letter: "A-"),
        Gpa2048Level(gpa: 4.0, letter: "A"),
        Gpa2048Level(gpa: 4.3, letter: "A+")
    ]

    static let winIndex = levels.count - 1

    static func color(for level: Int) -> Color {
        switch level {
        case 0: return Color(red: 0.56, green: 0.60, blue: 0.67) // F
        case 1: return Color(red: 0.58, green: 0.52, blue: 0.48) // D
        case 2: return Color(red: 0.90, green: 0.58, blue: 0.36) // C-
        case 3: return Color(red: 0.94, green: 0.52, blue: 0.25) // C
        case 4: return Color(red: 0.90, green: 0.42, blue: 0.32) // C+
        case 5: return Color(red: 0.26, green: 0.64, blue: 0.68) // B-
        case 6: return Color(red: 0.16, green: 0.58, blue: 0.72) // B
        case 7: return Color(red: 0.22, green: 0.46, blue: 0.88) // B+
        case 8: return Color(red: 0.44, green: 0.38, blue: 0.86) // A-
        case 9: return Color(red: 0.62, green: 0.34, blue: 0.82) // A
        default: return Color(red: 0.92, green: 0.68, blue: 0.12) // A+
        }
    }
}

enum Gpa2048Direction {
    case up, down, left, right
}

struct Gpa2048State: Equatable {
    var cells: [Int?] // 16 elements (row-major 4x4)
    var score: Int
    var hasWon: Bool
    var isGameOver: Bool

    var maxLevel: Int {
        cells.compactMap { $0 }.max() ?? 0
    }

    var boardGpa: Double {
        let filled = cells.compactMap { $0 }
        guard !filled.isEmpty else { return 0 }
        let sum = filled.reduce(0.0) { $0 + Gpa2048Scale.levels[min($1, Gpa2048Scale.winIndex)].gpa }
        return sum / Double(filled.count)
    }
}

enum Gpa2048Engine {
    static let size = 4

    static func newGame() -> Gpa2048State {
        var cells = Array<Int?>(repeating: nil, count: size * size)
        cells = spawnRandom(in: cells)
        cells = spawnRandom(in: cells)
        return Gpa2048State(cells: cells, score: 0, hasWon: false, isGameOver: false)
    }

    static func spawnRandom(in cells: [Int?]) -> [Int?] {
        let empties = cells.indices.filter { cells[$0] == nil }
        guard let idx = empties.randomElement() else { return cells }
        var next = cells
        next[idx] = Double.random(in: 0..<1) < 0.1 ? 1 : 0
        return next
    }

    static func move(_ state: Gpa2048State, direction: Gpa2048Direction) -> (next: Gpa2048State, moved: Bool, gained: Int) {
        var nextCells = state.cells
        var totalGained = 0
        var anyMoved = false

        for lineIndex in 0..<size {
            let indices = lineIndices(for: lineIndex, direction: direction)
            let rawValues = indices.map { state.cells[$0] }
            let merged = mergeLine(rawValues)
            if merged.values != rawValues {
                anyMoved = true
            }
            totalGained += merged.gained
            for (pos, cellIdx) in indices.enumerated() {
                nextCells[cellIdx] = merged.values[pos]
            }
        }

        guard anyMoved else {
            return (state, false, 0)
        }

        nextCells = spawnRandom(in: nextCells)
        let newScore = state.score + totalGained
        let won = state.hasWon || nextCells.compactMap { $0 }.contains(where: { $0 >= Gpa2048Scale.winIndex })
        let over = !canMove(nextCells)
        return (
            Gpa2048State(cells: nextCells, score: newScore, hasWon: won, isGameOver: over),
            true,
            totalGained
        )
    }

    static func canMove(_ cells: [Int?]) -> Bool {
        if cells.contains(where: { $0 == nil }) { return true }
        for r in 0..<size {
            for c in 0..<size {
                let v = cells[r * size + c]
                if c + 1 < size && cells[r * size + c + 1] == v { return true }
                if r + 1 < size && cells[(r + 1) * size + c] == v { return true }
            }
        }
        return false
    }

    private static func lineIndices(for i: Int, direction: Gpa2048Direction) -> [Int] {
        switch direction {
        case .left: return (0..<size).map { i * size + $0 }
        case .right: return (0..<size).reversed().map { i * size + $0 }
        case .up: return (0..<size).map { $0 * size + i }
        case .down: return (0..<size).reversed().map { $0 * size + i }
        }
    }

    private static func mergeLine(_ line: [Int?]) -> (values: [Int?], gained: Int) {
        let compact = line.compactMap { $0 }
        var out: [Int] = []
        var gained = 0
        var i = 0
        while i < compact.count {
            if i + 1 < compact.count && compact[i] == compact[i + 1] {
                let upgraded = min(Gpa2048Scale.winIndex, compact[i] + 1)
                out.append(upgraded)
                gained += 1 << (upgraded + 1)
                i += 2
            } else {
                out.append(compact[i])
                i += 1
            }
        }
        var padded = out.map { Optional($0) }
        while padded.count < size { padded.append(nil) }
        return (padded, gained)
    }
}

struct Gpa2048View: View {
    private static let bestScoreKey = "campus.gpa2048.bestScore.v1"
    private static let bestLevelKey = "campus.gpa2048.bestLevel.v1"
    private static let undoLimit = 3

    @State private var state: Gpa2048State = Gpa2048Engine.newGame()
    @State private var history: [Gpa2048State] = []
    @State private var undoLeft: Int = undoLimit
    @State private var bestScore: Int = UserDefaults.standard.integer(forKey: bestScoreKey)
    @State private var bestLevel: Int = UserDefaults.standard.integer(forKey: bestLevelKey)
    @State private var showWinAlert = false
    @State private var showGameOverAlert = false
    @State private var winAcknowledged = false
    @State private var showRestartConfirm = false

    var body: some View {
        ViewThatFits(in: .vertical) {
            gameBody
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            ScrollView {
                gameBody
                    .padding(20)
            }
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("西交 GPA 2048")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showRestartConfirm = true
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .accessibilityLabel("重新开始")
            }
        }
        .alert("拿到 A+ 了！", isPresented: $showWinAlert) {
            Button("继续冲分") { winAcknowledged = true }
            Button("再来一局") { restart() }
        } message: {
            Text("满绩点 4.3 达成！你还可以继续合并更多 A+ 冲击更高分。")
        }
        .alert("确认重新开始？", isPresented: $showRestartConfirm) {
            Button("取消", role: .cancel) {}
            Button("重开", role: .destructive) { restart() }
        } message: {
            Text("当前棋盘进度将被重置。")
        }
        .alert("本局结束 · 绩点定格在 \(String(format: "%.2f", state.boardGpa))", isPresented: $showGameOverAlert) {
            Button("再来一局") { restart() }
            Button("看看盘面", role: .cancel) {}
        } message: {
            Text("本局得分 \(state.score)，最高合并到 \(Gpa2048Scale.levels[state.maxLevel].letter)。")
        }
    }

    private var gameBody: some View {
        VStack(spacing: 12) {
            headerScoresCard

            Text("滑动合并，两个 F 合成 D，一路冲刺 A+（4.3）")
                .font(.caption)
                .foregroundStyle(Color.campusMuted)
                .multilineTextAlignment(.center)

            boardView

            controlsRow

            ladderCard
        }
    }

    private var headerScoresCard: some View {
        HStack(spacing: 10) {
            scoreTile(title: "分数", value: "\(state.score)", tint: Color.campusBlue)
            scoreTile(title: "最高分", value: "\(bestScore)", tint: Color.campusPurple)
            scoreTile(title: "盘面绩点", value: String(format: "%.2f", state.boardGpa), tint: Color.campusGreen)
        }
    }

    private func scoreTile(title: String, value: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.campusMuted)
            Text(value)
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .campusCard()
    }

    private var boardView: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, 336)
            let gap: CGFloat = 10
            let cellSize = (side - gap * 5) / 4

            ZStack {
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color.campusInk.opacity(0.08))

                VStack(spacing: gap) {
                    ForEach(0..<4, id: \.self) { row in
                        HStack(spacing: gap) {
                            ForEach(0..<4, id: \.self) { col in
                                let lvl = state.cells[row * 4 + col]
                                tileView(level: lvl, size: cellSize)
                            }
                        }
                    }
                }
                .padding(gap)
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .frame(maxWidth: .infinity)
            .highPriorityGesture(
                DragGesture(minimumDistance: 16)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if abs(dx) > abs(dy) {
                            applyMove(dx > 0 ? .right : .left)
                        } else {
                            applyMove(dy > 0 ? .down : .up)
                        }
                    }
            )
        }
        .frame(height: 336)
    }

    private func tileView(level: Int?, size: CGFloat) -> some View {
        ZStack {
            if let level {
                let info = Gpa2048Scale.levels[min(level, Gpa2048Scale.winIndex)]
                RoundedRectangle(cornerRadius: 13)
                    .fill(Gpa2048Scale.color(for: level))
                VStack(spacing: 2) {
                    Text(info.letter)
                        .font(.system(size: level >= 10 ? 22 : 26, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                    Text(String(format: "%.1f", info.gpa))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.88))
                }
                .transition(.scale(scale: 0.75).combined(with: .opacity))
            } else {
                RoundedRectangle(cornerRadius: 13)
                    .fill(Color.campusSurface.opacity(0.65))
            }
        }
        .frame(width: size, height: size)
        .animation(.spring(response: 0.18, dampingFraction: 0.8), value: level)
    }

    private var controlsRow: some View {
        HStack(spacing: 12) {
            Button {
                undo()
            } label: {
                Label("撤销（剩 \(undoLeft)）", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(undoLeft > 0 && !history.isEmpty ? Color.campusBlue : Color.campusMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .campusCard()
            }
            .buttonStyle(.plain)
            .disabled(undoLeft <= 0 || history.isEmpty)

            Button {
                showRestartConfirm = true
            } label: {
                Label("再来一局", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 20))
            }
            .buttonStyle(.plain)
        }
    }

    private var ladderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("绩点阶梯（历史最高：\(Gpa2048Scale.levels[min(bestLevel, Gpa2048Scale.winIndex)].letter)）")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.campusMuted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(0..<Gpa2048Scale.levels.count, id: \.self) { idx in
                        let lvl = Gpa2048Scale.levels[idx]
                        let unlocked = idx <= max(state.maxLevel, bestLevel)
                        Text(lvl.letter)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(unlocked ? .white : Color.campusMuted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(unlocked ? Gpa2048Scale.color(for: idx) : Color.campusCanvas, in: Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .campusCard()
    }

    private func applyMove(_ direction: Gpa2048Direction) {
        let res = Gpa2048Engine.move(state, direction: direction)
        guard res.moved else { return }
        history.append(state)
        if history.count > 10 { history.removeFirst() }
        state = res.next

        let impact = UIImpactFeedbackGenerator(style: res.gained > 0 ? .light : .soft)
        impact.impactOccurred()

        if state.score > bestScore {
            bestScore = state.score
            UserDefaults.standard.set(bestScore, forKey: Self.bestScoreKey)
        }
        if state.maxLevel > bestLevel {
            bestLevel = state.maxLevel
            UserDefaults.standard.set(bestLevel, forKey: Self.bestLevelKey)
        }
        if state.hasWon && !winAcknowledged {
            showWinAlert = true
        }
        if state.isGameOver {
            showGameOverAlert = true
        }
    }

    private func undo() {
        guard undoLeft > 0, let prev = history.popLast() else { return }
        undoLeft -= 1
        state = prev
        showGameOverAlert = false
    }

    private func restart() {
        state = Gpa2048Engine.newGame()
        history.removeAll()
        undoLeft = Self.undoLimit
        winAcknowledged = false
        showGameOverAlert = false
    }
}
