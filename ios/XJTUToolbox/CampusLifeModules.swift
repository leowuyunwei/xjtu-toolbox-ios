import Foundation
import SwiftUI
import UIKit

// MARK: - 1. Campus Bus Schedule (`xjbus.xjtu.edu.cn`, Zero-Auth)

struct CampusBusStop: Identifiable, Equatable, Hashable {
    var id: String { "\(index)-\(name)-\(timeText ?? "")" }
    let index: Int
    let name: String
    let timeText: String?
    let remark: String
}

struct CampusBusRun: Identifiable, Equatable, Hashable {
    var id: String { "\(lineName)-\(time)-\(from)-\(to)-\(plate)" }
    let lineName: String
    let time: String
    let category: String
    let seats: Int
    let usedSeats: Int
    let plate: String
    let from: String
    let to: String
    let stops: [CampusBusStop]

    var remainingSeats: Int { max(0, seats - usedSeats) }
}

@MainActor
final class CampusBusStore: ObservableObject {
    @Published private(set) var runs: [CampusBusRun] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    @Published var selectedDate: Date = ExamCountdown.campusCalendar.startOfDay(for: .now)

    private var requestGeneration = 0
    private var loadedDateString: String?

    func syncTodayIfStale() {
        let today = ExamCountdown.campusCalendar.startOfDay(for: .now)
        if selectedDate < today {
            selectedDate = today
        }
    }

    func load(force: Bool = false) async {
        let dateStr = CampusStore.campusDateString(from: selectedDate)
        if !force && !runs.isEmpty && loadedDateString == dateStr { return }
        requestGeneration += 1
        let gen = requestGeneration
        isLoading = true
        errorMessage = nil
        if loadedDateString != dateStr {
            runs = []
        }
        defer { if gen == requestGeneration { isLoading = false } }

        var comps = URLComponents(string: "https://xjbus.xjtu.edu.cn/api/school/bus/line/bus4driver")!
        comps.queryItems = [
            URLQueryItem(name: "date", value: dateStr),
            URLQueryItem(name: "lineId", value: ""),
            URLQueryItem(name: "busLabelId", value: ""),
            URLQueryItem(name: "keyWord", value: "")
        ]
        guard let url = comps.url else { return }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://xjbus.xjtu.edu.cn/h5/", forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard gen == requestGeneration else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(status) else {
                errorMessage = "校车时刻接口暂不可用（HTTP \(status)）。"
                return
            }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (root["success"] as? Bool) == true,
                  let list = root["data"] as? [[String: Any]] else {
                errorMessage = "校车时刻数据格式异常。"
                return
            }

            // Explicitly ignore `stationUserMap` (passenger names) — extract public schedule fields only.
            runs = list.compactMap { row in
                guard let lineName = Self.str(row["lineName"])?.trimmingCharacters(in: .whitespacesAndNewlines), !lineName.isEmpty,
                      let rawTime = Self.str(row["runTime"])?.trimmingCharacters(in: .whitespacesAndNewlines), rawTime.count >= 5 else {
                    return nil
                }
                let time = String(rawTime.prefix(5))
                let rawStops = row["wayStationTimes"] as? [[String: Any]] ?? []
                let stops: [CampusBusStop] = rawStops.enumerated().compactMap { idx, s in
                    guard let name = Self.str(s["wayStation"])?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                        return nil
                    }
                    let rawStopTime = Self.str(s["wayStationTime"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let at: String? = (rawStopTime == "00:00" || rawStopTime?.isEmpty != false)
                        ? (idx == 0 ? time : nil)
                        : rawStopTime
                    let remark = Self.cleanRemark(station: name, raw: Self.str(s["remark"]) ?? "")
                    return CampusBusStop(index: idx, name: name, timeText: at, remark: remark)
                }
                let dep = Self.str(row["departureStation"]) ?? stops.first?.name ?? ""
                let arr = Self.str(row["arrivalStation"]) ?? stops.last?.name ?? ""
                return CampusBusRun(
                    lineName: lineName,
                    time: time,
                    category: Self.str(row["busLabelIdLabel"]) ?? "",
                    seats: Self.int(row["seatCount"]),
                    usedSeats: Self.int(row["usedSeatCount"]),
                    plate: Self.str(row["busNumber"]) ?? "",
                    from: dep,
                    to: arr,
                    stops: stops
                )
            }.sorted { $0.time < $1.time }
            loadedDateString = dateStr
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == requestGeneration else { return }
            errorMessage = "获取校车时刻失败：\(error.localizedDescription)"
        }
    }

    private static func cleanRemark(station: String, raw: String) -> String {
        var r = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.hasPrefix(station) {
            r = String(r.dropFirst(station.count))
        }
        return r.trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
    }

    private static func str(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private static func int(_ any: Any?) -> Int {
        guard let any, !(any is NSNull) else { return 0 }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        return 0
    }
}

struct CampusBusView: View {
    @ObservedObject var busStore: CampusBusStore
    @State private var searchText = ""
    @State private var selectedCampusFilter = "全部"
    @State private var onlyUpcoming = true
    @State private var expandedRunIds: Set<String> = []

    private let campusFilters = ["全部", "兴庆", "创新港", "雁塔", "曲江"]

    private var nowHHmm: String {
        let cal = ExamCountdown.campusCalendar
        let h = cal.component(.hour, from: .now)
        let m = cal.component(.minute, from: .now)
        return String(format: "%02d:%02d", h, m)
    }

    private var isTodaySelected: Bool {
        ExamCountdown.campusCalendar.isDate(busStore.selectedDate, inSameDayAs: .now)
    }

    private var filteredRuns: [CampusBusRun] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return busStore.runs.filter { run in
            if onlyUpcoming && isTodaySelected && run.time < nowHHmm {
                return false
            }
            if selectedCampusFilter != "全部" {
                let text = "\(run.lineName) \(run.from) \(run.to) \(run.stops.map(\.name).joined(separator: " "))"
                if !text.contains(selectedCampusFilter) { return false }
            }
            if !q.isEmpty {
                let hay = "\(run.lineName) \(run.from) \(run.to) \(run.category) \(run.stops.map(\.name).joined(separator: " "))"
                if !hay.localizedCaseInsensitiveContains(q) { return false }
            }
            return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                dateQuickStrip
                campusFilterStrip

                HStack {
                    Toggle("仅看未发车班次", isOn: $onlyUpcoming)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.campusInk)
                        .tint(Color.campusBlue)
                        .disabled(!isTodaySelected)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .campusCard()

                HStack {
                    SectionTitle(
                        title: CampusStore.campusDateString(from: busStore.selectedDate) + " 班次",
                        subtitle: "共 \(filteredRuns.count) 趟校车"
                    )
                    Spacer()
                    if busStore.isLoading { ProgressView().controlSize(.small) }
                }

                if let err = busStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if busStore.isLoading && busStore.runs.isEmpty {
                    ProgressView("正在查询校车时刻…").frame(maxWidth: .infinity).padding(28)
                } else if filteredRuns.isEmpty {
                    EmptyState(icon: "bus.fill", title: "暂无符合条件的校车班次", detail: "可关闭「仅看未发车」或切换日期与校区筛选条件。")
                } else {
                    ForEach(filteredRuns) { run in
                        busRunCard(run)
                    }
                }
            }
            .padding(20)
        }
        .searchable(text: $searchText, prompt: "搜索路线、站点或校区")
        .safeRefreshable {
            await busStore.load(force: true)
        }
        .task {
            busStore.syncTodayIfStale()
            await busStore.load(force: false)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("校车时刻")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var dateQuickStrip: some View {
        let cal = ExamCountdown.campusCalendar
        let today = cal.startOfDay(for: .now)
        let presets: [(String, Date)] = [
            ("今天", today),
            ("明天", cal.date(byAdding: .day, value: 1, to: today) ?? today),
            ("后天", cal.date(byAdding: .day, value: 2, to: today) ?? today)
        ]
        return HStack(spacing: 8) {
            ForEach(presets, id: \.0) { title, dt in
                let active = cal.isDate(busStore.selectedDate, inSameDayAs: dt)
                Button {
                    busStore.selectedDate = dt
                    Task { await busStore.load(force: true) }
                } label: {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(active ? Color.white : Color.campusInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            DatePicker(
                "",
                selection: Binding(
                    get: { busStore.selectedDate },
                    set: { newDate in
                        busStore.selectedDate = newDate
                        Task { await busStore.load(force: true) }
                    }
                ),
                displayedComponents: .date
            )
            .labelsHidden()
            .environment(\.timeZone, ExamCountdown.campusCalendar.timeZone)
        }
    }

    private var campusFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(campusFilters, id: \.self) { label in
                    let active = selectedCampusFilter == label
                    Button {
                        selectedCampusFilter = label
                    } label: {
                        Text(label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(active ? Color.white : Color.campusInk)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func busRunCard(_ run: CampusBusRun) -> some View {
        let expanded = expandedRunIds.contains(run.id)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if expanded { expandedRunIds.remove(run.id) } else { expandedRunIds.insert(run.id) }
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(spacing: 3) {
                        Text(run.time)
                            .font(.title3.bold().monospacedDigit())
                            .foregroundStyle(Color.campusBlue)
                        if !run.category.isEmpty {
                            Text(run.category)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                    .frame(width: 60)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(run.from) → \(run.to)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.campusInk)
                            .multilineTextAlignment(.leading)
                        Text([run.lineName, run.plate.isEmpty ? nil : run.plate].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                            .lineLimit(2)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        if run.seats > 0 {
                            Text("余 \(run.remainingSeats)/\(run.seats)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(run.remainingSeats > 0 ? Color.campusGreen : Color.campusOrange)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background((run.remainingSeats > 0 ? Color.campusGreen : Color.campusOrange).opacity(0.11), in: Capsule())
                        }
                        if !run.stops.isEmpty {
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            if expanded && !run.stops.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(run.stops) { stop in
                        HStack(alignment: .top, spacing: 10) {
                            Circle()
                                .fill(Color.campusBlue)
                                .frame(width: 7, height: 7)
                                .padding(.top, 5)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(stop.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.campusInk)
                                    if let t = stop.timeText, !t.isEmpty {
                                        Text(t)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(Color.campusBlue)
                                    }
                                }
                                if !stop.remark.isEmpty {
                                    Text(stop.remark)
                                        .font(.caption2)
                                        .foregroundStyle(Color.campusMuted)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(15)
        .campusCard()
    }
}

// MARK: - 2. Campus Yellow Pages (`workflow.xjtu.edu.cn`, Zero-Auth)

struct YellowPageCategory: Identifiable, Codable, Equatable {
    let id: Int
    let name: String
    let sort: Int
}

struct YellowPageDepartment: Identifiable, Codable, Equatable {
    let id: Int
    let categoryId: Int
    let name: String
    let phone: String
    let sort: Int

    var phoneItems: [String] {
        let separators = CharacterSet(charactersIn: "/、,，;；")
        return phone.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

@MainActor
final class CampusYellowPageStore: ObservableObject {
    @Published private(set) var categories: [YellowPageCategory] = []
    @Published private(set) var departments: [YellowPageDepartment] = []
    @Published private(set) var updateTimeText = ""
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private static let cacheKey = "campus.yellowpage.v1"

    private struct CachePayload: Codable {
        let categories: [YellowPageCategory]
        let departments: [YellowPageDepartment]
        let updateTimeText: String
        let fetchedAt: Date
    }

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode(CachePayload.self, from: d) {
            categories = cached.categories
            departments = cached.departments
            updateTimeText = cached.updateTimeText
        }
    }

    func load(force: Bool = false) async {
        if !force,
           let d = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode(CachePayload.self, from: d),
           Date().timeIntervalSince(cached.fetchedAt) < 24 * 3600,
           !cached.departments.isEmpty {
            return
        }
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            guard let listURL = URL(string: "https://workflow.xjtu.edu.cn/selectpage/site/schoolePage/getList") else { return }
            var req = URLRequest(url: listURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("https://workflow.xjtu.edu.cn/selectpage/page/site/yellowPage", forHTTPHeaderField: "Referer")
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")

            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(status),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let d = root["d"] as? [String: Any] else {
                throw CampusAPIError.invalidResponse("校园黄页数据格式异常。")
            }

            let cats: [YellowPageCategory] = (d["categories"] as? [[String: Any]] ?? []).compactMap { row in
                guard Self.int(row["status"]) == 1,
                      let id = row["id"].flatMap({ Self.optInt($0) }),
                      let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty else { return nil }
                return YellowPageCategory(id: id, name: name, sort: Self.int(row["sort"]))
            }.sorted { ($0.sort, $0.id) < ($1.sort, $1.id) }

            let depts: [YellowPageDepartment] = (d["departments"] as? [[String: Any]] ?? []).compactMap { row in
                guard Self.int(row["status"]) == 1,
                      let id = row["id"].flatMap({ Self.optInt($0) }),
                      let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty else { return nil }
                return YellowPageDepartment(
                    id: id,
                    categoryId: Self.int(row["categoryId"]),
                    name: name,
                    phone: (row["phone"] as? String) ?? "",
                    sort: Self.int(row["sort"])
                )
            }.sorted { ($0.sort, $0.id) < ($1.sort, $1.id) }

            var updText = updateTimeText
            if let timeURL = URL(string: "https://workflow.xjtu.edu.cn/selectpage/site/schoolePage/getUpdateTime") {
                var tReq = URLRequest(url: timeURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                tReq.setValue("application/json", forHTTPHeaderField: "Accept")
                tReq.setValue("https://workflow.xjtu.edu.cn/selectpage/page/site/yellowPage", forHTTPHeaderField: "Referer")
                if let (tData, _) = try? await URLSession.shared.data(for: tReq),
                   let tRoot = try? JSONSerialization.jsonObject(with: tData) as? [String: Any],
                   let td = tRoot["d"] as? [String: Any],
                   let rawTime = td["page_update_time"] as? String, rawTime.count >= 10 {
                    updText = String(rawTime.prefix(10))
                }
            }

            categories = cats
            departments = depts
            updateTimeText = updText
            let payload = CachePayload(categories: cats, departments: depts, updateTimeText: updText, fetchedAt: Date())
            if let encoded = try? JSONEncoder().encode(payload) {
                UserDefaults.standard.set(encoded, forKey: Self.cacheKey)
            }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            if departments.isEmpty {
                errorMessage = "获取校园黄页失败：\(error.localizedDescription)"
            }
        }
    }

    private static func optInt(_ any: Any) -> Int? {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func int(_ any: Any?) -> Int {
        guard let any else { return 0 }
        return optInt(any) ?? 0
    }
}

struct CampusYellowPageView: View {
    @ObservedObject var store: CampusYellowPageStore
    @State private var searchText = ""
    @State private var selectedCategoryId: Int? = nil
    @State private var copiedPhone: String?
    @State private var copyDismissTask: Task<Void, Never>?

    private var filteredDepartments: [YellowPageDepartment] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.departments.filter { dept in
            if let selectedCategoryId, dept.categoryId != selectedCategoryId {
                return false
            }
            if !q.isEmpty {
                return dept.name.localizedCaseInsensitiveContains(q)
                    || dept.phone.localizedCaseInsensitiveContains(q)
            }
            return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !store.categories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            categoryChip(title: "全部", id: nil)
                            ForEach(store.categories) { cat in
                                categoryChip(title: cat.name, id: cat.id)
                            }
                        }
                    }
                }

                HStack {
                    SectionTitle(
                        title: "部门通讯录",
                        subtitle: store.updateTimeText.isEmpty ? "共 \(filteredDepartments.count) 个部门" : "共 \(filteredDepartments.count) 个部门 · 更新于 \(store.updateTimeText)"
                    )
                    Spacer()
                    if store.isLoading { ProgressView().controlSize(.small) }
                }

                if let copiedPhone {
                    InlineMessage(text: "已复制电话：\(copiedPhone)", icon: "checkmark.circle.fill")
                }

                if let err = store.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if store.isLoading && store.departments.isEmpty {
                    ProgressView("正在同步校园黄页…").frame(maxWidth: .infinity).padding(28)
                } else if filteredDepartments.isEmpty {
                    EmptyState(icon: "phone.fill", title: "没有匹配的部门", detail: "换个关键词或分类试试看。")
                } else {
                    ForEach(filteredDepartments) { dept in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dept.name)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            ForEach(dept.phoneItems, id: \.self) { phone in
                                HStack(spacing: 8) {
                                    Image(systemName: "phone.fill")
                                        .font(.caption)
                                        .foregroundStyle(Color.campusBlue)
                                    Text(phone)
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(Color.campusInk)
                                    Spacer()
                                    Button {
                                        UIPasteboard.general.string = phone
                                        copiedPhone = phone
                                        copyDismissTask?.cancel()
                                        copyDismissTask = Task {
                                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                                            if !Task.isCancelled {
                                                copiedPhone = nil
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.caption)
                                            .foregroundStyle(Color.campusMuted)
                                            .padding(7)
                                            .background(Color.campusCanvas, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("复制电话 \(phone)")

                                    if let telURL = dialableURL(from: phone) {
                                        Button {
                                            UIApplication.shared.open(telURL)
                                        } label: {
                                            Text("拨打")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color.white)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(Color.campusGreen, in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(15)
                        .campusCard()
                    }
                }
            }
            .padding(20)
        }
        .searchable(text: $searchText, prompt: "搜索部门名称或电话号码")
        .safeRefreshable {
            await store.load(force: true)
        }
        .task {
            await store.load(force: false)
        }
        .onDisappear {
            copyDismissTask?.cancel()
            copyDismissTask = nil
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("校园黄页")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func categoryChip(title: String, id: Int?) -> some View {
        let active = selectedCategoryId == id
        return Button {
            selectedCategoryId = id
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : Color.campusInk)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func dialableURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let extRegex = try? NSRegularExpression(pattern: "(?:转|分机|ext\\.?)", options: [.caseInsensitive])
        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let mainPart: String
        let extPart: String
        if let match = extRegex?.firstMatch(in: trimmed, range: fullRange),
           let range = Range(match.range, in: trimmed) {
            mainPart = String(trimmed[..<range.lowerBound])
            extPart = String(trimmed[range.upperBound...])
        } else {
            mainPart = trimmed
            extPart = ""
        }
        let cleanedMain = mainPart.filter { $0.isNumber || $0 == "+" || $0 == "-" }
        let mainDigits = cleanedMain.filter(\.isNumber)
        guard mainDigits.count >= 4 else { return nil }
        let extDigits = extPart.filter(\.isNumber)
        let dialString = extDigits.isEmpty ? cleanedMain : "\(cleanedMain),\(extDigits)"
        return URL(string: "tel://\(dialString)")
    }
}

// MARK: - 3. Schedule Changes & Unscheduled Courses Sheet

struct ScheduleExtrasSheet: View {
    let changes: [ScheduleChangeEvent]
    let unscheduled: [UnscheduledCourse]
    @Environment(\.dismiss) private var dismiss

    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !changes.isEmpty {
                        SectionTitle(title: "调课 / 停课 / 补课记录", subtitle: "以下变更已自动合并至你的课表")
                        ForEach(changes) { ev in
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Text(ev.kind.label)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(ev.kind == .cancelled ? Color.campusOrange : (ev.kind == .added ? Color.campusGreen : Color.campusBlue))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background((ev.kind == .cancelled ? Color.campusOrange : (ev.kind == .added ? Color.campusGreen : Color.campusBlue)).opacity(0.12), in: Capsule())
                                    Text(ev.courseName)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Color.campusInk)
                                    Spacer()
                                }
                                if (1...7).contains(ev.fromDay), ev.fromStart > 0 {
                                    Text("原安排：星期\(weekdayNames[ev.fromDay - 1]) 第\(ev.fromStart)-\(ev.fromEnd)节 \(ev.fromLocation)")
                                        .font(.caption)
                                        .foregroundStyle(Color.campusMuted)
                                }
                                if (1...7).contains(ev.toDay), ev.toStart > 0, ev.kind != .cancelled {
                                    Text("新安排：星期\(weekdayNames[ev.toDay - 1]) 第\(ev.toStart)-\(ev.toEnd)节 \(ev.toLocation)")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(Color.campusBlue)
                                }
                                if !ev.appliedAt.isEmpty {
                                    Text("申请时间：\(ev.appliedAt)")
                                        .font(.caption2)
                                        .foregroundStyle(Color.campusMuted)
                                }
                            }
                            .padding(14)
                            .campusCard()
                        }
                    }

                    if !unscheduled.isEmpty {
                        SectionTitle(title: "未排固定时间课程", subtitle: "如实验、实践、毕业设计或慕课等")
                        ForEach(unscheduled) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.courseName)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Color.campusInk)
                                    Spacer()
                                    if !item.credits.isEmpty {
                                        Text("\(item.credits) 学分")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Color.campusPurple)
                                    }
                                }
                                Text([item.teacher, item.weeksText, item.courseCode].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
                            }
                            .padding(14)
                            .campusCard()
                        }
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("调停课与未排课")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Statutory Holiday Calendar (`HolidayApi.kt`)

@MainActor
final class CampusHolidayStore: ObservableObject {
    @Published private(set) var holidays: [String: String] = [:]

    private let mapKey = "xjtu.holidays.map.v1"
    private let fetchedAtKey = "xjtu.holidays.fetchedAt.v1"
    private let ttlSeconds: TimeInterval = 7 * 86400
    private var isLoading = false

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        return URLSession(configuration: cfg)
    }()

    init() {
        if let saved = UserDefaults.standard.dictionary(forKey: mapKey) as? [String: String] {
            holidays = saved
        }
    }

    func holidayName(for date: Date) -> String? {
        holidays[CampusStore.campusDateString(from: date)]
    }

    func loadIfNeeded(force: Bool = false) async {
        guard !isLoading else { return }
        let fetchedAt = UserDefaults.standard.double(forKey: fetchedAtKey)
        if !force, !holidays.isEmpty, Date().timeIntervalSince1970 - fetchedAt < ttlSeconds {
            return
        }
        isLoading = true
        defer { isLoading = false }

        var result: [String: String] = [:]
        if let primary = try? await fetchPrimary() {
            result = primary
        }
        if result.isEmpty, let fallback = try? await fetchFallback() {
            result = fallback
        }
        guard !result.isEmpty else { return }

        holidays = result
        UserDefaults.standard.set(result, forKey: mapKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: fetchedAtKey)
    }

    private func fetchPrimary() async throws -> [String: String] {
        guard let url = URL(string: "https://www.shuyz.com/githubfiles/china-holiday-calender/master/holidayAPI.json") else {
            return [:]
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let years = root["Years"] as? [String: Any] else {
            return [:]
        }

        let cal = ExamCountdown.campusCalendar
        var map: [String: String] = [:]
        for (_, value) in years {
            guard let list = value as? [[String: Any]] else { continue }
            for ev in list {
                guard let rawName = ev["Name"] as? String,
                      let startStr = ev["StartDate"] as? String,
                      let endStr = ev["EndDate"] as? String,
                      let startDate = Self.dayFormatter.date(from: startStr),
                      let endDate = Self.dayFormatter.date(from: endStr) else {
                    continue
                }
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                var curr = startDate
                var guardCount = 0
                while curr <= endDate && guardCount < 40 {
                    map[Self.dayFormatter.string(from: curr)] = name
                    guard let next = cal.date(byAdding: .day, value: 1, to: curr) else { break }
                    curr = next
                    guardCount += 1
                }
            }
        }
        return map
    }

    private func fetchFallback() async throws -> [String: String] {
        let currentYear = ExamCountdown.campusCalendar.component(.year, from: Date())
        var map: [String: String] = [:]
        for year in [currentYear, currentYear + 1] {
            guard let url = URL(string: "https://cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master/\(year).json"),
                  let (data, response) = try? await session.data(from: url),
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let days = root["days"] as? [[String: Any]] else {
                continue
            }
            for item in days {
                let isOffDay = (item["isOffDay"] as? Bool) ?? false
                guard isOffDay, let dateStr = item["date"] as? String else { continue }
                let rawName = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                map[dateStr] = rawName.isEmpty ? "节假日" : rawName
            }
        }
        return map
    }
}
