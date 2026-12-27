import CryptoKit
import Foundation
import SwiftUI
import WebKit

// MARK: - XJTU Winter/Summer Bell Schedule & Term Naming

enum XjtuBellTime {
    struct SectionSlot: Equatable {
        let section: Int
        let startHour: Int
        let startMinute: Int
        let endHour: Int
        let endMinute: Int

        var startText: String { String(format: "%02d:%02d", startHour, startMinute) }
        var endText: String { String(format: "%02d:%02d", endHour, endMinute) }
        var startMinuteOfDay: Int { startHour * 60 + startMinute }
        var endMinuteOfDay: Int { endHour * 60 + endMinute }
    }

    static var campusCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return cal
    }

    static func isSummerTime(now: Date = .now) -> Bool {
        let month = campusCalendar.component(.month, from: now)
        return (5...9).contains(month)
    }

    static func slot(for section: Int, summer: Bool = isSummerTime()) -> SectionSlot? {
        switch section {
        case 1: SectionSlot(section: 1, startHour: 8, startMinute: 0, endHour: 8, endMinute: 50)
        case 2: SectionSlot(section: 2, startHour: 9, startMinute: 0, endHour: 9, endMinute: 50)
        case 3: SectionSlot(section: 3, startHour: 10, startMinute: 10, endHour: 11, endMinute: 0)
        case 4: SectionSlot(section: 4, startHour: 11, startMinute: 10, endHour: 12, endMinute: 0)
        case 5: summer
            ? SectionSlot(section: 5, startHour: 14, startMinute: 30, endHour: 15, endMinute: 20)
            : SectionSlot(section: 5, startHour: 14, startMinute: 0, endHour: 14, endMinute: 50)
        case 6: summer
            ? SectionSlot(section: 6, startHour: 15, startMinute: 30, endHour: 16, endMinute: 20)
            : SectionSlot(section: 6, startHour: 15, startMinute: 0, endHour: 15, endMinute: 50)
        case 7: summer
            ? SectionSlot(section: 7, startHour: 16, startMinute: 40, endHour: 17, endMinute: 30)
            : SectionSlot(section: 7, startHour: 16, startMinute: 10, endHour: 17, endMinute: 0)
        case 8: summer
            ? SectionSlot(section: 8, startHour: 17, startMinute: 40, endHour: 18, endMinute: 30)
            : SectionSlot(section: 8, startHour: 17, startMinute: 10, endHour: 18, endMinute: 0)
        case 9: summer
            ? SectionSlot(section: 9, startHour: 19, startMinute: 40, endHour: 20, endMinute: 30)
            : SectionSlot(section: 9, startHour: 19, startMinute: 10, endHour: 20, endMinute: 0)
        case 10: summer
            ? SectionSlot(section: 10, startHour: 20, startMinute: 40, endHour: 21, endMinute: 30)
            : SectionSlot(section: 10, startHour: 20, startMinute: 10, endHour: 21, endMinute: 0)
        case 11: summer
            ? SectionSlot(section: 11, startHour: 21, startMinute: 40, endHour: 22, endMinute: 30)
            : SectionSlot(section: 11, startHour: 21, startMinute: 10, endHour: 22, endMinute: 0)
        default: nil
        }
    }

    static func timeRangeString(startSection: Int, endSection: Int, summer: Bool = isSummerTime()) -> String {
        guard let s = slot(for: startSection, summer: summer),
              let e = slot(for: max(startSection, endSection), summer: summer) else {
            return ""
        }
        return "\(s.startText)-\(e.endText)"
    }

    /// Returns the 2-section block currently in progress or coming up next today.
    static func currentRecommendedPair(now: Date = .now) -> (start: Int, end: Int) {
        let cal = campusCalendar
        let minute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let summer = isSummerTime(now: now)
        let pairs: [(Int, Int)] = [(1, 2), (3, 4), (5, 6), (7, 8), (9, 10)]
        for (s, e) in pairs {
            if let endSlot = slot(for: e, summer: summer), minute <= endSlot.endMinuteOfDay {
                return (s, e)
            }
        }
        return (9, 11)
    }

    static func displayTerm(_ code: String) -> String {
        let parts = code.split(separator: "-")
        guard parts.count == 3 else { return code }
        let season: String
        switch String(parts[2]) {
        case "1": season = "秋季学期"
        case "2": season = "春季学期"
        case "3": season = "小学期"
        case "4": season = "暑期"
        default: season = "第\(parts[2])学期"
        }
        return "\(parts[0])-\(parts[1]) \(season)"
    }

    private static let todayFormatterLock = NSLock()
    private static let todayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = campusCalendar
        formatter.timeZone = campusCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func campusTodayString(offsetDays: Int = 0, now: Date = .now) -> String {
        let cal = campusCalendar
        let date = cal.date(byAdding: .day, value: offsetDays, to: now) ?? now
        todayFormatterLock.lock()
        defer { todayFormatterLock.unlock() }
        return todayFormatter.string(from: date)
    }
}

// MARK: - Empty Classroom Service (CDN Daily Snapshot + JWXT Real-Time Direct)

enum EmptyRoomSourceMode: String, CaseIterable, Identifiable {
    case live
    case cdn
    case direct

    var id: String { rawValue }

    var label: String {
        switch self {
        case .live: "实时人数"
        case .cdn: "全天课表"
        case .direct: "教务直连"
        }
    }

    var shortLabel: String {
        switch self {
        case .live: "实时人数"
        case .cdn: "全天课表"
        case .direct: "教务直连"
        }
    }
}

struct EmptyRoomInfo: Identifiable, Codable, Equatable {
    var id: String { "\(building)-\(name)" }
    let name: String
    let building: String
    let seats: Int
    /// 11 elements for sections 1...11 (`0` = free, `1` = occupied)
    let status: [Int]

    func isFree(in sections: Set<Int>) -> Bool {
        guard !sections.isEmpty else { return true }
        for sec in sections {
            let idx = sec - 1
            if idx >= 0, idx < status.count, status[idx] != 0 {
                return false
            }
        }
        return true
    }

    var freeSectionCount: Int {
        status.filter { $0 == 0 }.count
    }
}

enum EmptyRoomCatalog {
    static let campuses: [String] = ["兴庆校区", "雁塔校区", "创新港校区", "曲江校区"]

    static let buildingsByCampus: [String: [String]] = [
        "兴庆校区": [
            "主楼A", "主楼B", "主楼C", "主楼D", "中2", "中3",
            "西2东", "西2西", "外文楼A", "外文楼B", "东1东", "东2",
            "仲英楼", "东1西", "教2楼", "中1", "主楼E座",
            "工程馆", "工程坊A区", "文管", "计教中心", "田家炳"
        ],
        "雁塔校区": [
            "东配楼", "微免楼", "综合楼", "教学楼", "药学楼", "解剖楼",
            "生化楼", "病理楼", "西配楼", "一附院科教楼", "二院教学楼",
            "护理楼", "卫法楼"
        ],
        "创新港校区": [
            "1号巨构", "2号巨构", "3号巨构", "4号巨构", "5号巨构",
            "9号巨构", "18号巨构", "19号巨构", "20号巨构", "21号巨构",
            "图书馆", "2号绿楔", "3号绿楔", "主楼运动场", "工程博物馆-创新港"
        ],
        "曲江校区": ["西一楼", "西五楼", "西四楼", "西六楼"]
    ]
}

struct EmptyRoomDateOption: Identifiable, Equatable {
    var id: String { value }
    let label: String
    let value: String
}

struct EmptyRoomCodeOption: Identifiable, Equatable {
    var id: String { code }
    let name: String
    let code: String
}

@MainActor
final class CampusFavoriteBuildingsStore: ObservableObject {
    static let shared = CampusFavoriteBuildingsStore()
    private static let storageKey = "campus.emptyRoom.favoriteBuildings.v1"

    @Published private(set) var favorites: Set<String>

    private init() {
        let saved = UserDefaults.standard.array(forKey: Self.storageKey) as? [String] ?? []
        self.favorites = Set(saved)
    }

    func isFavorite(_ building: String) -> Bool {
        favorites.contains(building)
    }

    func toggle(_ building: String) {
        guard !building.isEmpty, building != "全部" else { return }
        if favorites.contains(building) {
            favorites.remove(building)
        } else {
            favorites.insert(building)
        }
        UserDefaults.standard.set(Array(favorites).sorted(), forKey: Self.storageKey)
    }

    func sorted(_ buildings: [String]) -> [String] {
        let fav = buildings.filter { favorites.contains($0) }
        let rest = buildings.filter { !favorites.contains($0) }
        return fav + rest
    }
}

@MainActor
final class EmptyRoomStore: ObservableObject {
    @Published var mode: EmptyRoomSourceMode = .live
    @Published var selectedCampus: String = "兴庆校区"
    @Published var selectedBuilding: String = "主楼A"
    @Published var selectedDate: String = XjtuBellTime.campusTodayString()
    @Published var selectedSections: Set<Int>
    @Published var onlyShowFreeInSelectedSections = true

    @Published private(set) var cdnRooms: [EmptyRoomInfo] = []
    @Published private(set) var directRooms: [DirectEmptyRoomRow] = []
    @Published private(set) var directCampuses: [EmptyRoomCodeOption] = []
    @Published private(set) var directBuildings: [EmptyRoomCodeOption] = []
    @Published var selectedDirectCampusCode: String = ""
    @Published var selectedDirectBuildingCode: String = ""
    @Published var directStartSection: Int
    @Published var directEndSection: Int

    @Published private(set) var isLoading = false
    @Published private(set) var fullDayProgress: (done: Int, total: Int)?
    @Published private(set) var requiresLoginForFullDay = false
    @Published var errorMessage: String?

    private var memoryCdnCache: [String: Data] = [:]
    private var memoryDirectDayCache: [String: [EmptyRoomInfo]] = [:]
    private var cdnUnavailableDates: Set<String> = []
    private var cdnLoadGeneration = 0
    private var directLoadGeneration = 0

    init() {
        let pair = XjtuBellTime.currentRecommendedPair()
        selectedSections = [pair.start, pair.end]
        directStartSection = pair.start
        directEndSection = pair.end
    }

    var availableDates: [EmptyRoomDateOption] {
        let today = XjtuBellTime.campusTodayString(offsetDays: 0)
        let tomorrow = XjtuBellTime.campusTodayString(offsetDays: 1)
        return [
            EmptyRoomDateOption(label: "今天 (\(today.suffix(5)))", value: today),
            EmptyRoomDateOption(label: "明天 (\(tomorrow.suffix(5)))", value: tomorrow)
        ]
    }

    var buildingsForSelectedCampus: [String] {
        EmptyRoomCatalog.buildingsByCampus[selectedCampus] ?? []
    }

    var filteredCdnRooms: [EmptyRoomInfo] {
        if onlyShowFreeInSelectedSections {
            return cdnRooms.filter { $0.isFree(in: selectedSections) }
        }
        return cdnRooms
    }

    func syncDateIfStale() {
        let today = XjtuBellTime.campusTodayString()
        if selectedDate < today {
            selectedDate = today
        }
    }

    func resetForLogout() {
        cdnLoadGeneration += 1
        directLoadGeneration += 1
        directRooms = []
        directCampuses = []
        directBuildings = []
        requiresLoginForFullDay = false
        fullDayProgress = nil
        isLoading = false
        errorMessage = nil
    }

    func selectCampus(_ campus: String) {
        selectedCampus = campus
        let list = EmptyRoomCatalog.buildingsByCampus[campus] ?? []
        if !list.contains(selectedBuilding), let first = list.first {
            selectedBuilding = first
        }
    }

    func toggleSection(_ section: Int) {
        if selectedSections.contains(section) {
            if selectedSections.count > 1 {
                selectedSections.remove(section)
            }
        } else {
            selectedSections.insert(section)
        }
    }

    func loadCdnRooms(using api: CampusAPI, isAuthenticated: Bool, force: Bool = false) async {
        cdnLoadGeneration += 1
        let gen = cdnLoadGeneration
        isLoading = true
        errorMessage = nil
        requiresLoginForFullDay = false
        fullDayProgress = nil
        defer {
            if gen == cdnLoadGeneration {
                isLoading = false
                fullDayProgress = nil
            }
        }

        let targetCampus = selectedCampus
        let targetBuilding = selectedBuilding
        let targetDate = selectedDate
        let directCacheKey = "\(targetCampus)|\(targetBuilding)|\(targetDate)"

        if !force {
            if let cached = memoryDirectDayCache[directCacheKey], !cached.isEmpty {
                cdnRooms = cached
                return
            }
            if let diskCached = readDirectDayCache(campus: targetCampus, building: targetBuilding, date: targetDate), !diskCached.isEmpty {
                memoryDirectDayCache[directCacheKey] = diskCached
                cdnRooms = diskCached
                return
            }
        }

        // 1. Try public daily CDN snapshot unless this date already returned 404 in the current session
        if force || !cdnUnavailableDates.contains(targetDate) {
            do {
                let rawData = try await fetchCdnDayData(date: targetDate, force: force)
                guard gen == cdnLoadGeneration else { return }
                let parsed = try parseCdnRooms(from: rawData, campus: targetCampus, building: targetBuilding)
                cdnUnavailableDates.remove(targetDate)
                cdnRooms = parsed
                return
            } catch let err as CdnFetchError {
                guard gen == cdnLoadGeneration else { return }
                if case .notFound = err {
                    cdnUnavailableDates.insert(targetDate)
                }
            } catch {
                guard gen == cdnLoadGeneration else { return }
                // Fall through to JWXT full-day timetable fallback
            }
        }

        // 2. Fallback: build the full 1...11 section timetable directly from JWXT `cxkxjs.do`
        let canTryJwxt = isAuthenticated || !SessionCookieVault.load().isEmpty || CampusCredentialVault.load() != nil
        guard canTryJwxt else {
            guard gen == cdnLoadGeneration else { return }
            cdnRooms = []
            requiresLoginForFullDay = true
            return
        }

        do {
            let rooms = try await api.queryFullDayEmptyRooms(
                campusName: targetCampus,
                buildingName: targetBuilding,
                date: targetDate
            ) { [weak self] done, total in
                guard let self, self.cdnLoadGeneration == gen else { return }
                self.fullDayProgress = (done, total)
            }
            guard gen == cdnLoadGeneration else { return }
            cdnRooms = rooms
            if !rooms.isEmpty {
                memoryDirectDayCache[directCacheKey] = rooms
                writeDirectDayCache(rooms, campus: targetCampus, building: targetBuilding, date: targetDate)
            }
            await api.persistCookies()
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == cdnLoadGeneration else { return }
            cdnRooms = []
            requiresLoginForFullDay = true
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == cdnLoadGeneration else { return }
            cdnRooms = []
            errorMessage = error.localizedDescription
        }
    }

    private enum CdnFetchError: Error {
        case notFound
        case httpStatus(Int)
    }

    private func parseCdnRooms(from rawData: Data, campus: String, building: String) throws -> [EmptyRoomInfo] {
        guard let root = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw CampusAPIError.invalidResponse("空闲教室数据格式无法解析。")
        }
        guard let campusObj = root[campus] as? [String: Any],
              let buildingObj = campusObj[building] as? [String: Any] else {
            return []
        }
        var parsed: [EmptyRoomInfo] = []
        for (roomName, rawVal) in buildingObj {
            let cleanName = roomName.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanName.isEmpty || cleanName == "null" { continue }
            guard let dict = rawVal as? [String: Any],
                  let rawStatus = dict["status"] as? [Any] else { continue }
            let statusInts = rawStatus.map { item -> Int in
                if let n = item as? NSNumber { return n.intValue }
                if let s = item as? String, let i = Int(s) { return i }
                return 0
            }
            let seats = (dict["size"] as? NSNumber)?.intValue
                ?? (dict["size"] as? String).flatMap(Int.init) ?? 0
            parsed.append(EmptyRoomInfo(
                name: cleanName,
                building: building,
                seats: seats,
                status: statusInts
            ))
        }
        return parsed.sorted { $0.name < $1.name }
    }

    func loadDirectRooms(using api: CampusAPI) async {
        directLoadGeneration += 1
        let gen = directLoadGeneration
        isLoading = true
        errorMessage = nil
        defer {
            if gen == directLoadGeneration {
                isLoading = false
            }
        }

        do {
            let codes = try await api.fetchDirectEmptyRoomCodes()
            guard gen == directLoadGeneration else { return }
            directCampuses = codes.campuses.map { EmptyRoomCodeOption(name: $0.name, code: $0.code) }
            directBuildings = codes.buildings.map { EmptyRoomCodeOption(name: $0.name, code: $0.code) }

            if selectedDirectCampusCode.isEmpty || !codes.campuses.contains(where: { $0.code == selectedDirectCampusCode }) {
                let matched = codes.campuses.first { $0.name.contains(selectedCampus.replacingOccurrences(of: "校区", with: "")) }
                selectedDirectCampusCode = matched?.code ?? codes.campuses.first?.code ?? ""
            }
            if selectedDirectBuildingCode.isEmpty || !codes.buildings.contains(where: { $0.code == selectedDirectBuildingCode }) {
                let matchedB = codes.buildings.first { $0.name == selectedBuilding || $0.name.contains(selectedBuilding) }
                selectedDirectBuildingCode = matchedB?.code ?? codes.buildings.first?.code ?? ""
            }

            let startSec = min(directStartSection, directEndSection)
            let endSec = max(directStartSection, directEndSection)
            let rooms = try await api.queryDirectEmptyRooms(
                campusCode: selectedDirectCampusCode,
                buildingCode: selectedDirectBuildingCode,
                date: selectedDate,
                startSection: startSec,
                endSection: endSec
            )
            guard gen == directLoadGeneration else { return }
            directRooms = rooms
            await api.persistCookies()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == directLoadGeneration else { return }
            directRooms = []
            errorMessage = error.localizedDescription
        }
    }

    private func fetchCdnDayData(date: String, force: Bool) async throws -> Data {
        if !force, let mem = memoryCdnCache[date] {
            return mem
        }
        let cacheURL = cdnCacheFileURL(for: date)
        if !force,
           let cacheURL,
           let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
           let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < 8 * 3600,
           let disk = try? Data(contentsOf: cacheURL),
           !disk.isEmpty {
            memoryCdnCache[date] = disk
            return disk
        }

        var comps = URLComponents(string: "https://gh-release.xjtutoolbox.com/")!
        comps.queryItems = [URLQueryItem(name: "file", value: "static/empty_room/\(date).json")]
        guard let url = comps.url else {
            throw CampusAPIError.invalidResponse("空闲教室数据源地址无效。")
        }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 {
                throw CdnFetchError.notFound
            }
            guard (200..<300).contains(http.statusCode) else {
                throw CdnFetchError.httpStatus(http.statusCode)
            }
        }
        memoryCdnCache[date] = data
        if let cacheURL {
            try? data.write(to: cacheURL, options: .atomic)
        }
        return data
    }

    private func cdnCacheFileURL(for date: String) -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("empty-room-cdn", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = date.replacingOccurrences(of: "/", with: "-")
        return dir.appendingPathComponent("rooms-\(safe).json")
    }

    private func directDayCacheURL(campus: String, building: String, date: String) -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("empty-room-direct-day", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let raw = "\(campus)_\(building)_\(date)"
        let safe = raw.replacingOccurrences(of: "/", with: "-")
        return dir.appendingPathComponent("\(safe).json")
    }

    private func readDirectDayCache(campus: String, building: String, date: String) -> [EmptyRoomInfo]? {
        guard let url = directDayCacheURL(campus: campus, building: building, date: date),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < 6 * 3600,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode([EmptyRoomInfo].self, from: data)
    }

    private func writeDirectDayCache(_ rooms: [EmptyRoomInfo], campus: String, building: String, date: String) {
        guard let url = directDayCacheURL(campus: campus, building: building, date: date),
              let data = try? JSONEncoder().encode(rooms) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Official XJTU School Calendar Service

struct SchoolHolidayEvent: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    let startDate: String
    let endDate: String
    let days: Int
    let remark: String
}

struct SchoolCalendarTerm: Identifiable, Codable, Equatable {
    let id: String
    let termName: String
    let yearName: String
    let startDate: String
    let endDate: String
    let totalWeeks: Int
    let workDays: Int
    let events: [SchoolHolidayEvent]

    func progress(now: Date = .now) -> Double? {
        let cal = ExamCountdown.campusCalendar
        guard let s = ExamCountdown.parseDate(startDate).map({ cal.startOfDay(for: $0) }),
              let e = ExamCountdown.parseDate(endDate).map({ cal.startOfDay(for: $0) }),
              e > s else { return nil }
        let today = cal.startOfDay(for: now)
        if today <= s { return 0 }
        if today >= e { return 1 }
        let elapsed = cal.dateComponents([.day], from: s, to: today).day ?? 0
        let total = max(1, cal.dateComponents([.day], from: s, to: e).day ?? 1)
        return min(1, max(0, Double(elapsed) / Double(total)))
    }

    func contains(now: Date = .now) -> Bool {
        let cal = ExamCountdown.campusCalendar
        guard let s = ExamCountdown.parseDate(startDate).map({ cal.startOfDay(for: $0) }),
              let e = ExamCountdown.parseDate(endDate).map({ cal.startOfDay(for: $0) }) else { return false }
        let today = cal.startOfDay(for: now)
        return today >= s && today <= e
    }
}

@MainActor
final class SchoolCalendarStore: ObservableObject {
    @Published private(set) var terms: [SchoolCalendarTerm] = []
    @Published var selectedTermId: String = ""
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private static let endpoint = URL(string: "https://workflow.xjtu.edu.cn/selectpage/site/calendar/getData")!

    var selectedTerm: SchoolCalendarTerm? {
        terms.first(where: { $0.id == selectedTermId }) ?? terms.last
    }

    func loadIfNeeded(force: Bool = false) async {
        if !force, !terms.isEmpty { return }
        if terms.isEmpty, let cached = readDiskCache() {
            applyTerms(cached)
            if !force { return }
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            var req = URLRequest(url: Self.endpoint, timeoutInterval: 15)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw CampusAPIError.service("校历服务返回 HTTP \(http.statusCode)。")
            }
            let parsed = try Self.parseCalendarJSON(data)
            guard !parsed.isEmpty else {
                throw CampusAPIError.invalidResponse("学校校历接口未返回有效学期数据。")
            }
            applyTerms(parsed)
            writeDiskCache(parsed)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            if terms.isEmpty {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func applyTerms(_ list: [SchoolCalendarTerm]) {
        terms = list
        if selectedTermId.isEmpty || !list.contains(where: { $0.id == selectedTermId }) {
            if let active = list.first(where: { $0.contains() }) {
                selectedTermId = active.id
            } else if let latest = list.last {
                selectedTermId = latest.id
            }
        }
    }

    private static func parseCalendarJSON(_ data: Data) throws -> [SchoolCalendarTerm] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.invalidResponse("校历响应不是合法 JSON。")
        }
        let code = (root["e"] as? NSNumber)?.intValue ?? -1
        guard code == 0 else {
            let msg = (root["m"] as? String) ?? "未知错误"
            throw CampusAPIError.service("校历接口异常：\(msg)")
        }
        guard let dObj = root["d"] as? [String: Any],
              let semesters = dObj["semesters"] as? [[String: Any]] else {
            return []
        }

        let cal = ExamCountdown.campusCalendar
        var out: [SchoolCalendarTerm] = []

        for sem in semesters {
            guard let startStr = validDateString(sem["start_date"]),
                  let startDate = ExamCountdown.parseDate(startStr) else { continue }
            let endStr = validDateString(sem["exam_end"])
                ?? validDateString(sem["term_end_date"])
                ?? validDateString(sem["end_date"])
            guard let endStr, let endDate = ExamCountdown.parseDate(endStr) else { continue }

            var specialByTitle: [String: String] = [:]
            if let specials = sem["specialEvents"] as? [[String: Any]] {
                for item in specials {
                    let t = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let c = (item["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !t.isEmpty { specialByTitle[t] = c }
                }
            }

            var holidays: [SchoolHolidayEvent] = []
            if let rawHolidays = sem["holidays"] as? [[String: Any]] {
                for h in rawHolidays {
                    guard let hs = validDateString(h["start_date"]),
                          let hStart = ExamCountdown.parseDate(hs) else { continue }
                    let he = validDateString(h["end_date"]) ?? hs
                    let hEnd = ExamCountdown.parseDate(he) ?? hStart
                    let title = (h["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "节假日"
                    let daySpan = max(1, (cal.dateComponents([.day], from: hStart, to: hEnd).day ?? 0) + 1)
                    holidays.append(SchoolHolidayEvent(
                        id: "\(title)-\(hs)",
                        name: title,
                        startDate: hs,
                        endDate: he,
                        days: daySpan,
                        remark: specialByTitle[title] ?? ""
                    ))
                }
            }
            holidays.sort { $0.startDate < $1.startDate }

            let totalDays = max(1, (cal.dateComponents([.day], from: startDate, to: endDate).day ?? 0) + 1)
            let totalWeeks = max(1, (totalDays + 6) / 7)
            let workDays = countWeekdays(from: startDate, to: endDate, calendar: cal)
            let year = (sem["year"] as? String) ?? ""
            let name = (sem["name"] as? String) ?? ""
            let rawId = (sem["id"] as? String) ?? (sem["id"] as? NSNumber)?.stringValue ?? "\(year)-\(name)-\(startStr)"

            out.append(SchoolCalendarTerm(
                id: rawId,
                termName: "\(year)学年\(name)",
                yearName: year,
                startDate: startStr,
                endDate: endStr,
                totalWeeks: totalWeeks,
                workDays: workDays,
                events: holidays
            ))
        }
        return out.sorted { $0.startDate < $1.startDate }
    }

    private static func validDateString(_ any: Any?) -> String? {
        guard let str = (any as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty,
              str != "0000-00-00" else { return nil }
        return str
    }

    private static func countWeekdays(from start: Date, to end: Date, calendar: Calendar) -> Int {
        var cur = calendar.startOfDay(for: start)
        let stop = calendar.startOfDay(for: end)
        var count = 0
        var guardLimit = 0
        while cur <= stop && guardLimit < 450 {
            let wd = calendar.component(.weekday, from: cur)
            if wd != 1 && wd != 7 { count += 1 }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cur) else { break }
            cur = next
            guardLimit += 1
        }
        return count
    }

    private var diskCacheURL: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("school-calendar-v1.json")
    }

    private func readDiskCache() -> [SchoolCalendarTerm]? {
        guard let url = diskCacheURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < 7 * 86_400,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([SchoolCalendarTerm].self, from: data)
    }

    private func writeDiskCache(_ list: [SchoolCalendarTerm]) {
        guard let url = diskCacheURL, let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Official Dean's Office School Calendar High-Res Images (`dean.xjtu.edu.cn/xxfw/xl.htm`)

struct SchoolCalendarImage: Identifiable, Equatable, Codable {
    var id: String { url }
    var year: String?
    let url: String

    var label: String {
        if let year, !year.isEmpty { return "\(year) 学年校历" }
        return "官方校历原图"
    }

    var fileExtension: String {
        let base = url.split(separator: "?").first.map(String.init) ?? url
        let ext = base.split(separator: ".").last?.lowercased() ?? "jpg"
        return ["jpg", "jpeg", "png"].contains(ext) ? ext : "jpg"
    }

    var fileName: String {
        "西安交通大学校历-\(year ?? "最新").\(fileExtension)"
    }
}

@MainActor
final class SchoolCalendarImageStore: ObservableObject {
    static let pageURL = URL(string: "https://dean.xjtu.edu.cn/xxfw/xl.htm")!

    @Published private(set) var images: [SchoolCalendarImage] = []
    @Published var selectedImageURL: String = ""
    @Published private(set) var loadedImageData: [String: Data] = [:]
    @Published private(set) var isLoadingList = false
    @Published private(set) var isLoadingImage = false
    @Published var errorMessage: String?

    private var listGeneration = 0
    private var imageGeneration = 0
    private var usingWebVPN = false

    private static let anchorRegex = try? NSRegularExpression(
        pattern: #"<a\b([^>]*href\s*=\s*["']([^"']+)["'][^>]*)>([\s\S]*?)</a>"#,
        options: [.caseInsensitive]
    )
    private static let imgTagRegex = try? NSRegularExpression(pattern: #"<img\b"#, options: [.caseInsensitive])
    private static let titleAttrRegex = try? NSRegularExpression(pattern: #"title\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive])
    private static let imageExtRegex = try? NSRegularExpression(pattern: #"\.(?:jpe?g|png)(?:\?|$)"#, options: [.caseInsensitive])
    private static let yearRegex = try? NSRegularExpression(pattern: #"(\d{4})-(\d{4})"#)

    private var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("school-calendar-images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var selectedImage: SchoolCalendarImage? {
        images.first(where: { $0.url == selectedImageURL }) ?? images.first
    }

    var currentImageData: Data? {
        guard let target = selectedImage else { return nil }
        return loadedImageData[target.url]
    }

    func loadList(force: Bool = false) async {
        if !force && !images.isEmpty {
            await loadSelectedImage(force: false)
            return
        }
        listGeneration += 1
        let gen = listGeneration
        isLoadingList = true
        errorMessage = nil
        defer { if gen == listGeneration { isLoadingList = false } }

        do {
            let (htmlData, _) = try await fetchData(url: Self.pageURL, referer: nil)
            guard gen == listGeneration, !Task.isCancelled else { return }
            let html = String(data: htmlData, encoding: .utf8)
                ?? String(data: htmlData, encoding: .isoLatin1)
                ?? ""
            let parsed = Self.parseImages(html: html, baseURL: Self.pageURL)
            guard !parsed.isEmpty else {
                errorMessage = "未在教务处页面找到可显示的校历原图。"
                return
            }
            images = parsed
            if !parsed.contains(where: { $0.url == selectedImageURL }), let first = parsed.first {
                selectedImageURL = first.url
            }
            await loadSelectedImage(force: false)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == listGeneration else { return }
            errorMessage = "加载校历目录失败：\(error.localizedDescription)"
        }
    }

    func selectImage(_ image: SchoolCalendarImage) async {
        selectedImageURL = image.url
        await loadSelectedImage(force: false)
    }

    func loadSelectedImage(force: Bool = false) async {
        guard let target = selectedImage else { return }
        if !force, loadedImageData[target.url] != nil { return }
        imageGeneration += 1
        let gen = imageGeneration
        isLoadingImage = true
        errorMessage = nil
        defer { if gen == imageGeneration { isLoadingImage = false } }

        let fileURL = cacheDirectory.appendingPathComponent("\(Self.sha256Hex(target.url)).img")
        if !force,
           let cached = try? Data(contentsOf: fileURL),
           cached.count > 256 {
            loadedImageData[target.url] = cached
            return
        }

        guard let imgURL = URL(string: target.url) else {
            errorMessage = "校历图片地址无效。"
            return
        }
        do {
            let (bytes, _) = try await fetchData(url: imgURL, referer: Self.pageURL.absoluteString)
            guard gen == imageGeneration, !Task.isCancelled else { return }
            guard bytes.count > 256 else {
                errorMessage = "教务处返回的校历图片内容为空。"
                return
            }
            loadedImageData[target.url] = bytes
            try? bytes.write(to: fileURL, options: .atomic)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == imageGeneration else { return }
            errorMessage = "加载校历原图失败：\(error.localizedDescription)"
        }
    }

    func temporaryShareURL(for image: SchoolCalendarImage) -> URL? {
        guard let data = loadedImageData[image.url] else { return nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(image.fileName)
        do {
            try data.write(to: out, options: .atomic)
            return out
        } catch {
            return nil
        }
    }

    private func fetchData(url: URL, referer: String?) async throws -> (Data, HTTPURLResponse?) {
        let candidates: [URL]
        if usingWebVPN {
            let vpn = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) ?? url
            candidates = [vpn]
        } else {
            let vpn = URL(string: WebVPNCodec.toVpnURL(url.absoluteString))
            candidates = vpn.map { [url, $0] } ?? [url]
        }

        var lastError: Error?
        for (idx, candidate) in candidates.enumerated() {
            var req = URLRequest(url: candidate, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let referer {
                let resolvedRef = (candidate.host?.lowercased().contains("webvpn") == true)
                    ? WebVPNCodec.toVpnURL(referer)
                    : referer
                req.setValue(resolvedRef, forHTTPHeaderField: "Referer")
            }
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                let http = response as? HTTPURLResponse
                if let code = http?.statusCode, !(200..<300).contains(code) {
                    throw CampusAPIError.service("教务处服务返回 HTTP \(code)")
                }
                if idx > 0 || candidate.host?.lowercased().contains("webvpn") == true {
                    usingWebVPN = true
                }
                return (data, http)
            } catch where CampusAPI.isCancellationError(error) {
                throw error
            } catch {
                lastError = error
            }
        }
        throw lastError ?? CampusAPIError.service("无法访问教务处校历页面。")
    }

    static func parseImages(html: String, baseURL: URL) -> [SchoolCalendarImage] {
        guard let anchorRegex, let imgTagRegex, let imageExtRegex else { return [] }
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        var seen = Set<String>()
        var rawList: [SchoolCalendarImage] = []

        for match in anchorRegex.matches(in: html, range: fullRange) {
            guard let attrsRange = Range(match.range(at: 1), in: html),
                  let hrefRange = Range(match.range(at: 2), in: html),
                  let innerRange = Range(match.range(at: 3), in: html) else {
                continue
            }
            let inner = String(html[innerRange])
            let innerNS = NSRange(inner.startIndex..<inner.endIndex, in: inner)
            guard imgTagRegex.firstMatch(in: inner, range: innerNS) != nil else { continue }

            let rawHref = String(html[hrefRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let resolved = URL(string: rawHref, relativeTo: baseURL)?.absoluteURL else { continue }
            var abs = resolved.absoluteString
            if abs.lowercased().hasPrefix("http://") {
                abs = "https://" + abs.dropFirst("http://".count)
            }
            let absNS = NSRange(abs.startIndex..<abs.endIndex, in: abs)
            guard imageExtRegex.firstMatch(in: abs, range: absNS) != nil else { continue }
            guard seen.insert(abs).inserted else { continue }

            let attrs = String(html[attrsRange])
            var titleText = ""
            if let titleAttrRegex,
               let tm = titleAttrRegex.firstMatch(in: attrs, range: NSRange(attrs.startIndex..<attrs.endIndex, in: attrs)),
               let tr = Range(tm.range(at: 1), in: attrs) {
                titleText = String(attrs[tr])
            }
            let fileNamePart = abs.split(separator: "?").first.map(String.init)?.split(separator: "/").last.map(String.init) ?? ""
            let matchedYear = extractYear(from: titleText) ?? extractYear(from: fileNamePart)
            rawList.append(SchoolCalendarImage(year: matchedYear, url: abs))
        }
        return inferYears(rawList)
    }

    static func inferYears(_ images: [SchoolCalendarImage]) -> [SchoolCalendarImage] {
        guard !images.isEmpty else { return [] }
        func shift(_ year: String, delta: Int) -> String? {
            let parts = year.split(separator: "-")
            guard parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) else { return nil }
            return "\(a + delta)-\(b + delta)"
        }
        var years = images.map(\.year)
        var expected: String?
        for idx in years.indices {
            if years[idx] == nil {
                years[idx] = expected
            }
            if let current = years[idx] {
                expected = shift(current, delta: -1)
            } else {
                expected = nil
            }
        }
        if let firstKnown = years.firstIndex(where: { $0 != nil }), firstKnown > 0 {
            for idx in stride(from: firstKnown - 1, through: 0, by: -1) {
                if let next = years[idx + 1] {
                    years[idx] = shift(next, delta: 1)
                }
            }
        }
        return images.enumerated().map { idx, img in
            SchoolCalendarImage(year: years[idx], url: img.url)
        }
    }

    private static func extractYear(from text: String) -> String? {
        guard let yearRegex, !text.isEmpty else { return nil }
        let ns = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = yearRegex.firstMatch(in: text, range: ns),
              let r1 = Range(m.range(at: 1), in: text),
              let r2 = Range(m.range(at: 2), in: text) else {
            return nil
        }
        return "\(text[r1])-\(text[r2])"
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Siyuan LMS (思源学堂 lms.xjtu.edu.cn) Models, API & Store

struct LmsTodoItem: Identifiable, Codable, Equatable {
    var id: String { "\(type)-\(courseId)-\(activityId)" }
    let activityId: Int
    let courseId: Int
    let courseName: String
    let title: String
    let type: String
    let endTime: String?

    var typeLabel: String {
        switch type {
        case "homework": "作业"
        case "exam": "在线测试"
        case "questionnaire": "问卷"
        default: "待办"
        }
    }

    var deadlineDate: Date? {
        LmsTimeFormatter.parseInstant(endTime)
    }

    var remainingText: String {
        guard let due = deadlineDate else { return "未设截止时间" }
        return LmsTimeFormatter.remainingLabel(until: due)
    }

    var formattedDeadline: String {
        guard let due = deadlineDate else { return "未设截止时间" }
        return LmsTimeFormatter.formatCampusDateTime(due)
    }

    var isUrgent: Bool {
        guard let due = deadlineDate else { return false }
        let hours = due.timeIntervalSinceNow / 3600
        return hours >= 0 && hours <= 48
    }
}

struct LmsCourseItem: Identifiable, Codable, Equatable, Hashable {
    let id: Int
    let name: String
    let courseCode: String
    let semesterName: String
    let departmentName: String
    let instructorNames: String
    let credit: String
    let startDate: String?
    var semesterCode: String? = nil
    var academicYearCode: String? = nil

    /// Mirrors Android `lmsTermOrder` (`2026-1` -> `202601`, larger = newer).
    var termSortOrder: Int? {
        if let sc = semesterCode?.trimmingCharacters(in: .whitespacesAndNewlines), !sc.isEmpty {
            let parts = sc.split(separator: "-")
            if parts.count >= 2, let year = Int(parts[0]), year >= 1900 {
                let term = Int(parts[1]) ?? 0
                return year * 100 + term
            }
        }
        if let ay = academicYearCode?.trimmingCharacters(in: .whitespacesAndNewlines), !ay.isEmpty {
            let parts = ay.split(separator: "-")
            if let year = parts.first.flatMap({ Int($0) }), year >= 1900 {
                let term = semesterCode.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
                return year * 100 + term
            }
        }
        if let sd = startDate?.trimmingCharacters(in: .whitespacesAndNewlines), sd.count >= 7 {
            let parts = sd.split(separator: "-")
            if parts.count >= 2, let y = Int(parts[0]), let m = Int(parts[1]) {
                return y * 100 + (m >= 8 ? 1 : 0)
            }
        }
        return nil
    }

    static func newestTermCourses(_ courses: [LmsCourseItem]) -> [LmsCourseItem] {
        let maxOrder = courses.compactMap(\.termSortOrder).max()
        guard let maxOrder else { return Array(courses.prefix(15)) }
        let matched = courses.filter { $0.termSortOrder == maxOrder }
        return matched.isEmpty ? Array(courses.prefix(15)) : matched
    }
}

struct LmsUploadItem: Identifiable, Codable, Equatable {
    let id: Int
    let name: String
    let size: Int
    var referenceId: Int = 0
    var attachmentUrl: String? = nil
    var downloadUrl: String? = nil

    var readableSize: String {
        if size <= 0 { return "" }
        if size < 1024 { return "\(size) B" }
        if size < 1024 * 1024 { return "\(size / 1024) KB" }
        return String(format: "%.1f MB", Double(size) / (1024.0 * 1024.0))
    }
}

struct LmsReplayVideo: Identifiable, Codable, Equatable {
    let id: Int
    let label: String
    let playUrl: String
    let downloadUrl: String
    let playType: String
    let size: Int
    let isBestAudio: Bool

    var displayLabel: String {
        switch label.lowercased() {
        case "instructor": "教师画面"
        case "encoder": "电脑屏幕"
        default: label.isEmpty ? "课堂视频 \(id)" : label
        }
    }

    var preferredPlayURL: URL? {
        if !playUrl.isEmpty, let u = URL(string: playUrl) { return u }
        if !downloadUrl.isEmpty, let u = URL(string: downloadUrl) { return u }
        return nil
    }
}

struct LmsLiveStream: Identifiable, Codable, Equatable {
    let id: String
    let label: String
    let streamUrl: String
    let type: String

    var url: URL? { URL(string: streamUrl) }
}

struct LmsForumReply: Identifiable, Equatable {
    let id: Int
    let contentText: String
    let authorName: String
    let createdAt: String
    let likeCount: Int
    let subReplies: [LmsForumReply]
}

struct LmsForumTopic: Identifiable, Equatable {
    let id: Int
    let title: String
    let contentText: String
    let authorName: String
    let createdAt: String
    let replyCount: Int
    let likeCount: Int
    let uploads: [LmsUploadItem]
}

struct LmsSubmissionSummary: Identifiable, Equatable {
    let id: Int
    let statusLabel: String
    let scoreDisplay: String
    let submittedAt: String?
    let instructorComment: String
    let isDraft: Bool
    var contentText: String = ""
    var uploads: [LmsUploadItem] = []
    var teacherUploads: [LmsUploadItem] = []
    var submitterName: String = ""
}

struct LmsActivityItem: Identifiable, Codable, Equatable {
    let id: Int
    let courseId: Int
    let type: String
    let title: String
    let startTime: String?
    let endTime: String?
    let deadline: String?
    let isClosed: Bool
    var descriptionText: String? = nil
    var userSubmitCount: Int = 0
    var submitByGroup: Bool = false
    var groupId: Int? = nil
    var averageScore: Double? = nil
    var highestScore: Double? = nil
    var lowestScore: Double? = nil
    var uploads: [LmsUploadItem] = []
    var replayCode: String? = nil
    var forumCategoryId: Int? = nil
    var liveStreams: [LmsLiveStream] = []
    var inlineReplayVideos: [LmsReplayVideo] = []

    var typeLabel: String {
        switch type {
        case "homework": "作业"
        case "material": "课件资料"
        case "lesson": "课堂录播"
        case "lecture_live": "课堂直播"
        case "exam": "在线测试"
        case "page": "课程页面"
        case "forum": "讨论区"
        case "questionnaire": "问卷"
        case "online_video": "在线视频"
        default: "课程活动"
        }
    }

    var typeIcon: String {
        switch type {
        case "homework": "doc.text.fill"
        case "material": "folder.fill"
        case "lesson", "online_video": "play.rectangle.fill"
        case "lecture_live": "dot.radiowaves.left.and.right"
        case "exam": "pencil.and.list.clipboard"
        case "forum": "bubble.left.and.bubble.right.fill"
        default: "doc.richtext"
        }
    }

    var effectiveDueString: String? {
        if let d = deadline, !d.isEmpty { return d }
        if type == "homework" || type == "exam", let e = endTime, !e.isEmpty { return e }
        return nil
    }

    var dueFormatted: String? {
        guard let raw = effectiveDueString, let dt = LmsTimeFormatter.parseInstant(raw) else { return nil }
        return LmsTimeFormatter.formatCampusDateTime(dt)
    }
}

struct LmsBulletinItem: Identifiable, Codable, Equatable {
    let id: Int
    let courseId: Int
    let title: String
    let contentText: String
    let authorName: String
    let createdAt: String
    var uploads: [LmsUploadItem] = []
}

enum LmsTimeFormatter {
    private static let lock = NSLock()
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let fallbackFormatters: [DateFormatter] = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss"].map { fmt in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = fmt
        return f
    }
    private static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    static func parseInstant(_ raw: String?) -> Date? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if let bracket = text.firstIndex(of: "[") {
            text = String(text[..<bracket])
        }
        lock.lock()
        defer { lock.unlock() }
        if let d = isoFrac.date(from: text) { return d }
        if let d = isoPlain.date(from: text) { return d }
        for formatter in fallbackFormatters {
            if let d = formatter.date(from: text) { return d }
        }
        return nil
    }

    static func formatCampusDateTime(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return displayFormatter.string(from: date)
    }

    static func remainingLabel(until deadline: Date, now: Date = .now) -> String {
        let totalMinutes = Int(deadline.timeIntervalSince(now) / 60.0)
        if totalMinutes < 0 { return "已截止" }
        if totalMinutes < 60 { return "不到 1 小时" }
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes / 60) % 24
        if days <= 0 { return "剩 \(hours) 小时" }
        if hours <= 0 { return "剩 \(days) 天" }
        return "剩 \(days) 天 \(hours) 小时"
    }

    static func htmlToPlainText(_ html: String?) -> String {
        guard let html, !html.isEmpty else { return "" }
        let newlineMark = "\u{0000}"
        let withBreaks = html
            .replacingOccurrences(of: #"<br\s*/?>"#, with: newlineMark, options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"</(p|div|li|h[1-6]|tr|blockquote)\s*>"#, with: newlineMark, options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<script\b[^>]*>[\s\S]*?</script>"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<style\b[^>]*>[\s\S]*?</style>"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let unescaped = LibraryPages.unescapeEntities(withBreaks)
        let lines = unescaped.components(separatedBy: newlineMark).map { line in
            line.replacingOccurrences(of: #"[ \t\r\n\u00A0]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
final class LmsAPI: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private let baseURL = URL(string: "https://lms.xjtu.edu.cn")!
    private let userIndexURL = URL(string: "https://lms.xjtu.edu.cn/user/index")!
    private let casEntryURL = URL(string: "https://lms.xjtu.edu.cn/api/cas-login")!

    private var pageWaiters: [CheckedContinuation<Void, Error>] = []
    private var isNavigating = false
    private var hasLoadedLmsPage = false
    private var didFallbackToCasEntry = false
    private var navigationGeneration = 0
    private var navigationTimeoutTask: Task<Void, Never>?
    private var cachedUserId: Int?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = CampusHTTPConstants.userAgent
        webView = wv
        super.init()
        webView.navigationDelegate = self
    }

    func resetNavigationState() {
        hasLoadedLmsPage = false
    }

    func resetForLogout() {
        navigationGeneration += 1
        cachedUserId = nil
        hasLoadedLmsPage = false
        didFallbackToCasEntry = false
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        if isNavigating {
            webView.stopLoading()
            finishNavigation(.failure(CampusAPIError.loginRequired))
        }
    }

    private func ensureLmsSession(forceReload: Bool = false) async throws {
        if !forceReload, hasLoadedLmsPage, webView.url?.host == baseURL.host {
            return
        }
        try await withCheckedThrowingContinuation { continuation in
            pageWaiters.append(continuation)
            guard !isNavigating else { return }
            isNavigating = true
            hasLoadedLmsPage = false
            didFallbackToCasEntry = forceReload
            startNavigationLoad(url: forceReload ? casEntryURL : userIndexURL)
        }
    }

    private func startNavigationLoad(url: URL) {
        navigationGeneration += 1
        let navGen = navigationGeneration
        navigationTimeoutTask?.cancel()
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        navigationTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 22_000_000_000)
            guard let self, !Task.isCancelled, self.isNavigating, self.navigationGeneration == navGen else { return }
            self.webView.stopLoading()
            self.finishNavigation(.failure(CampusAPIError.service("连接思源学堂超时，请稍后重试。")))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isNavigating, let url = webView.url else { return }
        let navGen = navigationGeneration

        if url.host == "login.xjtu.edu.cn" || url.path.contains("/cas/login") {
            Task { @MainActor in
                let hasLoginForm = (try? await webView.evaluateJavaScript(
                    "Boolean(document.getElementById('loginForm') || document.getElementById('fm1') || document.querySelector('input[name=\"execution\"]') || document.querySelector('input[name=\"secState\"]'))"
                ) as? Bool) ?? true
                guard self.isNavigating, self.navigationGeneration == navGen else { return }
                if hasLoginForm {
                    self.hasLoadedLmsPage = false
                    self.finishNavigation(.failure(CampusAPIError.loginRequired))
                }
            }
            return
        }

        if url.host == baseURL.host {
            let lowerPath = url.path.lowercased()
            if lowerPath.hasPrefix("/api/cas-login") {
                return
            }
            if lowerPath.hasPrefix("/login") || lowerPath == "/" {
                if !didFallbackToCasEntry {
                    didFallbackToCasEntry = true
                    startNavigationLoad(url: casEntryURL)
                } else {
                    hasLoadedLmsPage = false
                    finishNavigation(.failure(CampusAPIError.loginRequired))
                }
                return
            }

            // Probe actual LMS API authentication inside the loaded page before declaring session ready.
            Task { @MainActor in
                let apiStatus = (try? await webView.callAsyncJavaScript(
                    """
                    try {
                        const r = await fetch('/api/my-courses', {
                            method: 'POST',
                            headers: { 'Accept': 'application/json, text/plain, */*' },
                            credentials: 'include',
                            cache: 'no-store'
                        });
                        return r.status;
                    } catch (e) {
                        return 0;
                    }
                    """,
                    arguments: [:],
                    in: nil,
                    contentWorld: .page
                ) as? NSNumber)?.intValue ?? 0
                guard self.isNavigating, self.navigationGeneration == navGen else { return }
                if (200..<300).contains(apiStatus) {
                    self.hasLoadedLmsPage = true
                    self.finishNavigation(.success(()))
                } else if !self.didFallbackToCasEntry {
                    self.didFallbackToCasEntry = true
                    self.startNavigationLoad(url: self.casEntryURL)
                } else {
                    self.hasLoadedLmsPage = false
                    self.finishNavigation(.failure(CampusAPIError.loginRequired))
                }
            }
            return
        }

        if !didFallbackToCasEntry {
            didFallbackToCasEntry = true
            startNavigationLoad(url: casEntryURL)
        } else {
            hasLoadedLmsPage = false
            finishNavigation(.failure(CampusAPIError.loginRequired))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard isNavigating else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        finishNavigation(.failure(CampusAPIError.service("无法访问思源学堂：\(error.localizedDescription)")))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard isNavigating else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        finishNavigation(.failure(CampusAPIError.service("加载思源学堂中断：\(error.localizedDescription)")))
    }

    private func finishNavigation(_ result: Result<Void, Error>) {
        isNavigating = false
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        let waiters = pageWaiters
        pageWaiters.removeAll()
        waiters.forEach { $0.resume(with: result) }
    }

    // MARK: - LMS JSON Endpoints

    func fetchTodos() async throws -> [LmsTodoItem] {
        let data = try await sendJSON(path: "/api/todos?no-intercept=true", method: "GET")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let list: [[String: Any]] = (root["todo_list"] as? [[String: Any]])
            ?? ((root["data"] as? [String: Any])?["todo_list"] as? [[String: Any]])
            ?? (root["todos"] as? [[String: Any]])
            ?? []
        return list.compactMap { row in
            let title = strVal(row["title"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { return nil }
            return LmsTodoItem(
                activityId: intVal(row["id"]) ?? 0,
                courseId: intVal(row["course_id"]) ?? 0,
                courseName: strVal(row["course_name"]) ?? "",
                title: title,
                type: strVal(row["type"]) ?? "homework",
                endTime: strVal(row["end_time"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }.sorted { lhs, rhs in
            let ld = lhs.deadlineDate ?? .distantFuture
            let rd = rhs.deadlineDate ?? .distantFuture
            return ld < rd
        }
    }

    func fetchUserSubmitCount(activityId: Int) async throws -> Int {
        let data = try await sendJSON(path: "/api/activities/\(activityId)", method: "GET")
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 0 }
        return intVal(obj["user_submit_count"]) ?? 0
    }

    func fetchCourses() async throws -> [LmsCourseItem] {
        let data = try await sendJSON(path: "/api/my-courses", method: "POST")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["courses"] as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { obj in
            guard let id = intVal(obj["id"]), id > 0,
                  let name = strVal(obj["name"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            let instructors = (obj["instructors"] as? [[String: Any]] ?? [])
                .compactMap { strVal($0["name"])?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " / ")
            let ay = obj["academic_year"] as? [String: Any]
            let sem = obj["semester"] as? [String: Any]
            let dept = obj["department"] as? [String: Any]
            let ayName = strVal(ay?["name"]) ?? strVal(ay?["code"]) ?? ""
            let semReal = strVal(sem?["real_name"]) ?? strVal(sem?["name"]) ?? strVal(sem?["code"]) ?? ""
            let semCombined = [ayName, semReal].filter { !$0.isEmpty }.joined(separator: " ")

            return LmsCourseItem(
                id: id,
                name: name,
                courseCode: strVal(obj["course_code"]) ?? "",
                semesterName: semCombined.isEmpty ? "课程" : semCombined,
                departmentName: strVal(dept?["name"]) ?? "",
                instructorNames: instructors.isEmpty ? "任课教师" : instructors,
                credit: strVal(obj["credit"]) ?? "",
                startDate: strVal(obj["start_date"]),
                semesterCode: strVal(sem?["code"]),
                academicYearCode: strVal(ay?["code"])
            )
        }
    }

    func fetchCourseActivities(courseId: Int) async throws -> [LmsActivityItem] {
        let data = try await sendJSON(path: "/api/courses/\(courseId)/activities", method: "GET")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["activities"] as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { obj in
            guard let id = intVal(obj["id"]), id > 0 else { return nil }
            let title = strVal(obj["title"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "未命名活动"
            return LmsActivityItem(
                id: id,
                courseId: intVal(obj["course_id"]) ?? courseId,
                type: strVal(obj["type"]) ?? "unknown",
                title: title,
                startTime: strVal(obj["start_time"]),
                endTime: strVal(obj["end_time"]),
                deadline: strVal(obj["deadline"]),
                isClosed: boolVal(obj["is_closed"])
            )
        }
    }

    func fetchCourseBulletins(courseId: Int) async throws -> [LmsBulletinItem] {
        let data = try await sendJSON(path: "/api/courses/\(courseId)/bulletins", method: "GET")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["bulletins"] as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { obj in
            guard let id = intVal(obj["id"]), id > 0 else { return nil }
            let creator = obj["created_by"] as? [String: Any]
            let rawCreated = strVal(obj["created_at"]) ?? ""
            let displayCreated = LmsTimeFormatter.parseInstant(rawCreated).map(LmsTimeFormatter.formatCampusDateTime) ?? rawCreated
            let uploads = Self.parseUploads(obj["uploads"])
            return LmsBulletinItem(
                id: id,
                courseId: courseId,
                title: strVal(obj["title"]) ?? "课程公告",
                contentText: LmsTimeFormatter.htmlToPlainText(strVal(obj["content"])),
                authorName: strVal(creator?["name"]) ?? "教师",
                createdAt: displayCreated,
                uploads: uploads
            )
        }
    }

    func fetchActivityDetail(activityId: Int, brief: LmsActivityItem?) async throws -> (detail: LmsActivityItem, submissions: [LmsSubmissionSummary]) {
        if brief?.type == "exam", var copy = brief {
            copy.descriptionText = "在线测试需前往思源学堂网页端作答，此处展示截止与开放时间安排。"
            return (copy, [])
        }

        let data = try await sendJSON(path: "/api/activities/\(activityId)", method: "GET")
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.invalidResponse("活动详情格式异常。")
        }
        let type = strVal(obj["type"]) ?? brief?.type ?? "unknown"
        let dataObj = obj["data"] as? [String: Any]
        let rawBody = strVal(dataObj?["description"])?.nonEmptyTrimmed ?? strVal(dataObj?["content"])?.nonEmptyTrimmed
        let plainBody = LmsTimeFormatter.htmlToPlainText(rawBody)

        let uploads = Self.parseUploads(obj["uploads"])

        let endTime = strVal(obj["end_time"]) ?? brief?.endTime
        let mergedDeadline: String? = {
            if let d = strVal(obj["deadline"])?.nonEmptyTrimmed { return d }
            if let bd = brief?.deadline?.nonEmptyTrimmed { return bd }
            if type == "homework" { return endTime }
            return nil
        }()

        let lessonResource = obj["lesson_resource"] as? [String: Any]
        let lessonProps = lessonResource?["properties"] as? [String: Any]
        let extLive = dataObj?["external_live_detail"] as? [String: Any]
        let replayCode = strVal(obj["replay_code"])?.nonEmptyTrimmed
            ?? strVal(lessonProps?["replay_code"])?.nonEmptyTrimmed
            ?? strVal(extLive?["replay_id"])?.nonEmptyTrimmed
        let forumCatId = intVal(obj["topic_category_id"])
            ?? intVal(obj["category_id"])
            ?? intVal(dataObj?["topic_category_id"])
            ?? intVal(dataObj?["category_id"])

        let liveStreams: [LmsLiveStream] = (extLive?["streams"] as? [[String: Any]] ?? []).enumerated().compactMap { idx, s in
            let src = strVal(s["src"])?.nonEmptyTrimmed ?? strVal(s["stream_url"])?.nonEmptyTrimmed ?? ""
            guard !src.isEmpty else { return nil }
            let rawLabel = strVal(s["label"])?.nonEmptyTrimmed ?? "直播流 \(idx + 1)"
            let labelText: String = {
                switch rawLabel.lowercased() {
                case "instructor": return "教师画面"
                case "encoder": return "电脑屏幕"
                default: return rawLabel
                }
            }()
            return LmsLiveStream(id: "\(idx)-\(src)", label: labelText, streamUrl: src, type: strVal(s["type"]) ?? "")
        }

        let inlineReplays = Self.parseReplayVideos(extLive?["replay_videos"])

        let detail = LmsActivityItem(
            id: intVal(obj["id"]) ?? activityId,
            courseId: intVal(obj["course_id"]) ?? brief?.courseId ?? 0,
            type: type,
            title: strVal(obj["title"]) ?? brief?.title ?? "活动详情",
            startTime: strVal(obj["start_time"]) ?? brief?.startTime,
            endTime: endTime,
            deadline: mergedDeadline,
            isClosed: boolVal(obj["is_closed"]),
            descriptionText: plainBody.isEmpty ? nil : plainBody,
            userSubmitCount: intVal(obj["user_submit_count"]) ?? 0,
            submitByGroup: boolVal(obj["submit_by_group"]),
            groupId: intVal(obj["group_id"]),
            averageScore: dblVal(obj["average_score"]),
            highestScore: dblVal(obj["highest_score"]),
            lowestScore: dblVal(obj["lowest_score"]),
            uploads: uploads,
            replayCode: replayCode,
            forumCategoryId: forumCatId,
            liveStreams: liveStreams,
            inlineReplayVideos: inlineReplays
        )

        var submissions: [LmsSubmissionSummary] = []
        if type == "homework" {
            submissions = (try? await fetchHomeworkSubmissions(activityId: activityId, detailJSON: obj)) ?? []
        }
        return (detail, submissions)
    }

    private func fetchHomeworkSubmissions(activityId: Int, detailJSON: [String: Any]) async throws -> [LmsSubmissionSummary] {
        let byGroup = boolVal(detailJSON["submit_by_group"])
        let path: String
        if byGroup {
            guard let gid = intVal(detailJSON["group_id"]), gid > 0 else { return [] }
            path = "/api/activities/\(activityId)/groups/\(gid)/submission_list"
        } else {
            let uid = try await resolveCurrentUserId()
            guard uid > 0 else { return [] }
            path = "/api/activities/\(activityId)/students/\(uid)/submission_list"
        }
        let data = try await sendJSON(path: path, method: "GET")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["list"] as? [[String: Any]] else {
            return []
        }
        var parsed: [LmsSubmissionSummary] = []
        for item in rows {
            guard let sid = intVal(item["id"]) else { continue }
            let isDraft = boolVal(item["is_draft"])
            let rawStatus = strVal(item["status"]) ?? ""
            let statusLabel: String
            if isDraft {
                statusLabel = "草稿（未正式提交）"
            } else {
                switch rawStatus {
                case "submitted": statusLabel = "已提交"
                case "graded": statusLabel = "已批改"
                case "not_submitted": statusLabel = "未提交"
                case "returned": statusLabel = "已退回"
                default: statusLabel = rawStatus.isEmpty ? "提交记录" : rawStatus
                }
            }
            let rawScore = strVal(item["score"])?.nonEmptyTrimmed ?? strVal(item["final_score"])?.nonEmptyTrimmed
            let scoreText = (rawScore == nil || rawScore == "null") ? "未评分" : rawScore!
            let sc = item["submission_correct"] as? [String: Any]
            let comment = strVal(item["instructor_comment"])?.nonEmptyTrimmed
                ?? strVal(sc?["comment"])?.nonEmptyTrimmed ?? ""
            let subAt = strVal(item["submitted_at"]).flatMap(LmsTimeFormatter.parseInstant).map(LmsTimeFormatter.formatCampusDateTime)
            let creator = item["created_by"] as? [String: Any]
            let submitterName = strVal(creator?["name"]) ?? ""
            let contentText = LmsTimeFormatter.htmlToPlainText(strVal(item["content"]))
            var studentUploads = Self.parseUploads(item["uploads"])
            let teacherUploads = Self.parseUploads(sc?["uploads"])

            if !studentUploads.isEmpty, let markedMap = try? await fetchMarkedAttachmentMap(submissionId: sid), !markedMap.isEmpty {
                studentUploads = studentUploads.map { u in
                    var copy = u
                    copy.attachmentUrl = markedMap[u.name.lowercased()]
                    return copy
                }
            }

            parsed.append(LmsSubmissionSummary(
                id: sid,
                statusLabel: statusLabel,
                scoreDisplay: scoreText,
                submittedAt: subAt,
                instructorComment: LmsTimeFormatter.htmlToPlainText(comment),
                isDraft: isDraft,
                contentText: contentText,
                uploads: studentUploads,
                teacherUploads: teacherUploads,
                submitterName: submitterName
            ))
        }
        return parsed
    }

    private func fetchMarkedAttachmentMap(submissionId: Int) async throws -> [String: String] {
        let data = try await sendJSON(path: "/api/submissions/\(submissionId)/marked_attachments", method: "GET")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rules = root["rules"] as? [[String: Any]] else { return [:] }
        var map: [String: String] = [:]
        for r in rules {
            let name = strVal(r["origin_upload_name"])?.nonEmptyTrimmed
                ?? strVal(r["origin_name"])?.nonEmptyTrimmed
                ?? strVal(r["name"])?.nonEmptyTrimmed
            let url = strVal(r["marked_attachment_url"])?.nonEmptyTrimmed
                ?? strVal(r["attachment_url"])?.nonEmptyTrimmed
                ?? strVal(r["url"])?.nonEmptyTrimmed
            if let name, let url {
                map[name.lowercased()] = url
            }
        }
        return map
    }

    func resolvedStudentId() async -> Int? {
        guard let uid = try? await resolveCurrentUserId(), uid > 0 else { return nil }
        return uid
    }

    func warmUpH5Session() async {
        _ = try? await ensureLmsSession(forceReload: false)
        let saved = SessionCookieVault.load()
        let wkStore = WKWebsiteDataStore.default().httpCookieStore
        let existing: [HTTPCookie] = await withCheckedContinuation { continuation in
            wkStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let merged = SessionCookieVault.promoteSessionCookies(existing + saved)
        SessionCookieVault.save(merged)
        for cookie in merged {
            await withCheckedContinuation { continuation in
                wkStore.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    func downloadUploadFile(upload: LmsUploadItem, preferMarked: Bool = false) async throws -> URL {
        let targetURLString: String
        if preferMarked, let marked = upload.attachmentUrl, !marked.isEmpty {
            targetURLString = marked
        } else if let direct = upload.downloadUrl, !direct.isEmpty {
            targetURLString = direct
        } else if upload.id > 0 {
            targetURLString = "https://lms.xjtu.edu.cn/api/uploads/\(upload.id)/blob"
        } else if let fallback = upload.attachmentUrl, !fallback.isEmpty {
            targetURLString = fallback
        } else {
            throw CampusAPIError.invalidResponse("找不到附件下载地址。")
        }

        guard let url = URL(string: targetURLString) else {
            throw CampusAPIError.invalidResponse("附件地址无效。")
        }

        try await ensureLmsSession(forceReload: false)

        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let jar = CampusCookieJar()
        jar.setCookies(SessionCookieVault.load())
        jar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))

        let delegate = CampusRedirectDelegate(cookieJar: jar)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 120
        let dlSession = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { dlSession.invalidateAndCancel() }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://lms.xjtu.edu.cn/user/courses", forHTTPHeaderField: "Referer")
        if let header = jar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await dlSession.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        if status == 403 {
            throw CampusAPIError.service("该活动已结束或暂无权限下载此附件。")
        }
        if status == 401 || http?.url?.host?.lowercased() == "login.xjtu.edu.cn" {
            throw CampusAPIError.loginRequired
        }
        guard (200..<300).contains(status) else {
            throw CampusAPIError.service("下载附件失败（HTTP \(status)）。")
        }

        let cleanName = upload.name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = cleanName.isEmpty ? "attachment_\(upload.id)" : cleanName
        let baseDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = baseDir.appendingPathComponent("LmsAttachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destURL = dir.appendingPathComponent("\(upload.id)_\(fileName)")
        try data.write(to: destURL, options: .atomic)
        return destURL
    }

    func fetchReplayVideos(activityId: Int, replayCode: String) async throws -> [LmsReplayVideo] {
        let playerData = try await sendJSON(path: "/api/lessons/\(activityId)/player-url?from_page=course", method: "GET")
        guard let playerRoot = try JSONSerialization.jsonObject(with: playerData) as? [String: Any],
              let playerURLStr = strVal(playerRoot["url"])?.nonEmptyTrimmed,
              let playerToken = URLComponents(string: playerURLStr)?.queryItems?.first(where: { $0.name == "token" })?.value,
              !playerToken.isEmpty else {
            throw CampusAPIError.invalidResponse("未能获取课堂回放播放凭证。")
        }

        let encodedToken = playerToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? playerToken
        guard let embedURL = URL(string: "https://rms-v5.xjtu.edu.cn/api/v1/auth/embed-token?token=\(encodedToken)") else {
            throw CampusAPIError.invalidResponse("回放鉴权地址无效。")
        }
        var embedReq = URLRequest(url: embedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        embedReq.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        embedReq.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let (embedData, embedResp) = try await URLSession.shared.data(for: embedReq)
        let embedStatus = (embedResp as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(embedStatus) else {
            throw CampusAPIError.service("课堂回放鉴权服务返回 HTTP \(embedStatus)。")
        }
        guard let embedRoot = try JSONSerialization.jsonObject(with: embedData) as? [String: Any],
              let rmsToken = strVal(embedRoot["data"])?.nonEmptyTrimmed else {
            throw CampusAPIError.service("换取课堂视频令牌失败。")
        }

        guard let captureURL = URL(string: "https://rms-v5.xjtu.edu.cn/api/embed/lesson-activities/captures/\(replayCode)?lesson_activity_id=\(activityId)") else {
            throw CampusAPIError.invalidResponse("课堂视频地址无效。")
        }
        var capReq = URLRequest(url: captureURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        capReq.setValue("Bearer \(rmsToken)", forHTTPHeaderField: "Authorization")
        capReq.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        capReq.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        let (capData, capResp) = try await URLSession.shared.data(for: capReq)
        let capStatus = (capResp as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(capStatus) else {
            throw CampusAPIError.service("获取课堂回放列表失败（HTTP \(capStatus)）。")
        }
        guard let capRoot = try JSONSerialization.jsonObject(with: capData) as? [String: Any] else {
            return []
        }
        let rawList = (capRoot["lesson_videos"] as? [[String: Any]])
            ?? ((capRoot["data"] as? [String: Any])?["lesson_videos"] as? [[String: Any]])
            ?? []
        return Self.parseReplayVideos(rawList)
    }

    func fetchForumTopics(categoryId: Int, page: Int = 1) async throws -> [LmsForumTopic] {
        let cond = #"{"topic_sort_by":{"predicate":"lastUpdatedDate","reverse":true}}"#
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let fields = "id,title,created_by(id,name,nickname,comment),group_id,created_at,updated_at,content,reply_count,like_count,uploads"
        let path = "/api/forum/categories/\(categoryId)?conditions=\(cond)&fields=\(fields)&page=\(page)"
        let data = try await sendJSON(path: path, method: "GET")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let rows = result["topics"] as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { obj in
            guard let id = intVal(obj["id"]) else { return nil }
            let creator = obj["created_by"] as? [String: Any]
            let rawCreated = strVal(obj["created_at"]) ?? ""
            let formattedDate = LmsTimeFormatter.parseInstant(rawCreated).map(LmsTimeFormatter.formatCampusDateTime) ?? rawCreated
            return LmsForumTopic(
                id: id,
                title: strVal(obj["title"]) ?? "讨论话题",
                contentText: LmsTimeFormatter.htmlToPlainText(strVal(obj["content"])),
                authorName: strVal(creator?["name"]) ?? "同学",
                createdAt: formattedDate,
                replyCount: intVal(obj["reply_count"]) ?? 0,
                likeCount: intVal(obj["like_count"]) ?? 0,
                uploads: Self.parseUploads(obj["uploads"])
            )
        }
    }

    func fetchForumReplies(topicId: Int) async throws -> [LmsForumReply] {
        let data = try await sendJSON(path: "/api/forum/topics/\(topicId)/replies", method: "GET")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["result"] as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { Self.parseForumReply($0) }
    }

    private static func parseForumReply(_ obj: [String: Any]) -> LmsForumReply? {
        guard let id = intVal(obj["id"]) else { return nil }
        let creator = obj["created_by"] as? [String: Any]
        let rawCreated = strVal(obj["created_at"]) ?? ""
        let formattedDate = LmsTimeFormatter.parseInstant(rawCreated).map(LmsTimeFormatter.formatCampusDateTime) ?? rawCreated
        let subs = (obj["comments"] as? [[String: Any]] ?? []).compactMap { parseForumReply($0) }
        return LmsForumReply(
            id: id,
            contentText: LmsTimeFormatter.htmlToPlainText(strVal(obj["content"])),
            authorName: strVal(creator?["name"]) ?? "同学",
            createdAt: formattedDate,
            likeCount: intVal(obj["like_count"]) ?? 0,
            subReplies: subs
        )
    }

    private static func parseUploads(_ any: Any?) -> [LmsUploadItem] {
        guard let list = any as? [[String: Any]] else { return [] }
        return list.compactMap { u -> LmsUploadItem? in
            let uid = intVal(u["id"]) ?? 0
            let name = strVal(u["name"])?.nonEmptyTrimmed ?? "附件"
            guard uid > 0 || strVal(u["download_url"]) != nil else { return nil }
            return LmsUploadItem(
                id: uid,
                name: name,
                size: intVal(u["size"]) ?? 0,
                referenceId: intVal(u["reference_id"]) ?? 0,
                attachmentUrl: strVal(u["attachment_url"])?.nonEmptyTrimmed,
                downloadUrl: strVal(u["download_url"])?.nonEmptyTrimmed
            )
        }
    }

    private static func parseReplayVideos(_ any: Any?) -> [LmsReplayVideo] {
        guard let list = any as? [[String: Any]] else { return [] }
        return list.compactMap { v -> LmsReplayVideo? in
            guard let id = intVal(v["id"]) else { return nil }
            return LmsReplayVideo(
                id: id,
                label: strVal(v["label"]) ?? "",
                playUrl: strVal(v["play_url"]) ?? "",
                downloadUrl: strVal(v["download_url"]) ?? "",
                playType: strVal(v["play_type"]) ?? "",
                size: intVal(v["size"]) ?? 0,
                isBestAudio: boolVal(v["is_best_audio"])
            )
        }
    }

    private func resolveCurrentUserId() async throws -> Int {
        if let cachedUserId, cachedUserId > 0 { return cachedUserId }
        let html = try await fetchText(path: "/user/index")
        if let regex = try? NSRegularExpression(pattern: #"user\s*:\s*\{[\s\S]*?\bid\s*:\s*(\d+)"#),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
           let r = Range(match.range(at: 1), in: html),
           let uid = Int(html[r]), uid > 0 {
            cachedUserId = uid
            return uid
        }
        return 0
    }

    // MARK: - Transport + Silent CAS Renewal

    private func sendJSON(path: String, method: String) async throws -> Data {
        try await ensureLmsSession(forceReload: false)
        do {
            return try await performFetch(path: path, method: method, expectJSON: true)
        } catch let error as CampusAPIError {
            switch error {
            case .loginRequired, .authenticationFailure:
                hasLoadedLmsPage = false
                try await ensureLmsSession(forceReload: true)
                return try await performFetch(path: path, method: method, expectJSON: true)
            case .service(let msg) where msg.contains("无法读取"):
                hasLoadedLmsPage = false
                try await ensureLmsSession(forceReload: true)
                return try await performFetch(path: path, method: method, expectJSON: true)
            default:
                throw error
            }
        }
    }

    private func fetchText(path: String) async throws -> String {
        try await ensureLmsSession(forceReload: false)
        let data = try await performFetch(path: path, method: "GET", expectJSON: false)
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func performFetch(path: String, method: String, expectJSON: Bool) async throws -> Data {
        let fullURL = path.hasPrefix("http") ? path : "https://lms.xjtu.edu.cn\(path)"
        let result = try await webView.callAsyncJavaScript(
            """
            const headers = { 'Accept': 'application/json, text/plain, */*' };
            const opts = {
                method,
                headers,
                credentials: 'include',
                cache: 'no-store',
                referrer: 'https://lms.xjtu.edu.cn/user/courses'
            };
            try {
                const resp = await fetch(url, opts);
                return { status: resp.status, url: resp.url, body: await resp.text(), error: '' };
            } catch (e) {
                return { status: 0, url: location.href, body: '', error: String(e) };
            }
            """,
            arguments: ["url": fullURL, "method": method],
            in: nil,
            contentWorld: .page
        )
        guard let dict = result as? [String: Any],
              let status = (dict["status"] as? NSNumber)?.intValue,
              let finalURL = dict["url"] as? String,
              let body = dict["body"] as? String else {
            throw CampusAPIError.invalidResponse("思源学堂没有返回有效响应。")
        }
        if status == 403, body.contains("没有权限") {
            throw CampusAPIError.service("该思源学堂内容暂无访问权限。")
        }
        if finalURL.contains("login.xjtu.edu.cn") || status == 401 || status == 403 {
            throw CampusAPIError.authenticationFailure("思源学堂会话需要重新认证（HTTP \(status)）。")
        }
        if status == 0 {
            throw CampusAPIError.service("思源学堂无法读取接口响应。")
        }
        guard (200..<300).contains(status) else {
            throw CampusAPIError.service("思源学堂返回 HTTP \(status)。")
        }
        if expectJSON, body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
            throw CampusAPIError.authenticationFailure("思源学堂返回了登录网页而非 JSON 数据。")
        }
        return Data(body.utf8)
    }
}

@MainActor
final class LmsStore: ObservableObject {
    @Published private(set) var todos: [LmsTodoItem] = []
    @Published private(set) var courses: [LmsCourseItem] = []
    @Published private(set) var isAuthenticated = false
    @Published private(set) var isLoading = false
    @Published private(set) var isScanningDeadlines = false
    @Published var errorMessage: String?

    let api = LmsAPI()
    var onRequestLogin: (() -> Void)?
    var onPersistCookies: (() async -> Void)?
    var onAttemptSilentCasRenewal: (() async -> Bool)?
    var onTodosUpdated: (() -> Void)?

    private static let todosCacheKey = "campus.lms.todos.v1"
    private static let coursesCacheKey = "campus.lms.courses.v1"
    private var sessionGeneration = 0
    private var isSilentSyncing = false

    init() {
        if let td = UserDefaults.standard.data(forKey: Self.todosCacheKey),
           let decoded = try? JSONDecoder().decode([LmsTodoItem].self, from: td) {
            todos = decoded
        }
        if let cd = UserDefaults.standard.data(forKey: Self.coursesCacheKey),
           let decoded = try? JSONDecoder().decode([LmsCourseItem].self, from: cd) {
            courses = decoded
        }
    }

    func resetForLogout() {
        sessionGeneration += 1
        isLoading = false
        isScanningDeadlines = false
        isSilentSyncing = false
        todos = []
        courses = []
        isAuthenticated = false
        errorMessage = nil
        UserDefaults.standard.removeObject(forKey: Self.todosCacheKey)
        UserDefaults.standard.removeObject(forKey: Self.coursesCacheKey)
        api.resetForLogout()
    }

    func requestLogin() {
        onRequestLogin?()
    }

    func handleLoginCompleted() async {
        api.resetNavigationState()
        await refreshAll()
    }

    func refreshTodosSilently() async {
        guard !isLoading, !isSilentSyncing else { return }
        let gen = sessionGeneration
        isSilentSyncing = true
        defer { isSilentSyncing = false }
        do {
            let fetchedCourses = try await fetchCoursesWithSilentRenewal()
            guard gen == sessionGeneration else { return }
            courses = fetchedCourses
            isAuthenticated = true
            let merged = await collectMergedPendingDDLs(courses: fetchedCourses, generation: gen)
            guard gen == sessionGeneration else { return }
            todos = merged
            saveCache()
            onTodosUpdated?()
            await onPersistCookies?()
        } catch {
            // Silent background sync on Home — do not surface an intrusive alert
        }
    }

    private func fetchCoursesWithSilentRenewal() async throws -> [LmsCourseItem] {
        do {
            return try await api.fetchCourses()
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            if await onAttemptSilentCasRenewal?() == true {
                api.resetNavigationState()
                return try await api.fetchCourses()
            }
            throw CampusAPIError.loginRequired
        }
    }

    func keepAliveIfConnected() async {
        guard isAuthenticated else { return }
        do {
            _ = try await api.fetchCourses()
            await onPersistCookies?()
        } catch {
            // Ignore transient failure during background heartbeat
        }
    }

    func refreshAll() async {
        guard !isLoading else { return }
        let gen = sessionGeneration
        isLoading = true
        errorMessage = nil
        defer {
            if gen == sessionGeneration {
                isLoading = false
                isScanningDeadlines = false
            }
        }

        do {
            // 1. Courses endpoint is the authoritative LMS authentication probe.
            let fetchedCourses = try await fetchCoursesWithSilentRenewal()
            guard gen == sessionGeneration else { return }
            courses = fetchedCourses
            isAuthenticated = true
            saveCache()
            await onPersistCookies?()
            guard gen == sessionGeneration else { return }

            // 2. Collect pending DDLs from BOTH `/api/todos` (exams/tests/todos) and newest-term course homeworks!
            isScanningDeadlines = true
            let merged = await collectMergedPendingDDLs(courses: fetchedCourses, generation: gen)
            guard gen == sessionGeneration else { return }
            todos = merged
            saveCache()
            onTodosUpdated?()
            await onPersistCookies?()
        } catch let error as CampusAPIError {
            guard gen == sessionGeneration else { return }
            switch error {
            case .loginRequired, .authenticationFailure:
                isAuthenticated = false
                errorMessage = "请连接统一身份认证以同步思源学堂作业与课程。"
            default:
                errorMessage = error.localizedDescription
            }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == sessionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Mirrors Android `LmsDueCollector`: merges server `/api/todos` (which includes online exams/tests)
    /// with unsubmitted homework deadlines scanned from the newest semester's courses.
    private func collectMergedPendingDDLs(courses: [LmsCourseItem], generation: Int) async -> [LmsTodoItem] {
        var byKey: [String: LmsTodoItem] = [:]
        let now = Date()
        let recentPastCutoff = now.addingTimeInterval(-24 * 3600)

        // Source A: `/api/todos?no-intercept=true` (non-fatal if empty or temporarily unavailable)
        if let serverTodos = try? await api.fetchTodos() {
            guard generation == sessionGeneration else { return [] }
            for item in serverTodos {
                let key = "\(item.courseId)-\(item.activityId)"
                byKey[key] = item
            }
        }

        // Source B: Scan newest semester's courses for open homework/exam deadlines not yet submitted
        let targetCourses = LmsCourseItem.newestTermCourses(courses)
        for course in targetCourses {
            guard generation == sessionGeneration else { return [] }
            guard let acts = try? await api.fetchCourseActivities(courseId: course.id) else { continue }
            guard generation == sessionGeneration else { return [] }
            for act in acts {
                guard generation == sessionGeneration else { return [] }
                guard !act.isClosed, act.type == "homework" || act.type == "exam" else { continue }
                guard let rawDue = act.effectiveDueString,
                      let dueDate = LmsTimeFormatter.parseInstant(rawDue),
                      dueDate > recentPastCutoff else { continue }

                let key = "\(course.id)-\(act.id)"
                if byKey[key] != nil { continue }

                if act.type == "homework" {
                    // Check real submission count so submitted homeworks are excluded from pending DDLs
                    let submitCount = (try? await api.fetchUserSubmitCount(activityId: act.id)) ?? 0
                    guard generation == sessionGeneration else { return [] }
                    if submitCount > 0 { continue }
                }

                byKey[key] = LmsTodoItem(
                    activityId: act.id,
                    courseId: course.id,
                    courseName: course.name,
                    title: act.title,
                    type: act.type,
                    endTime: rawDue
                )
            }
        }

        return byKey.values.sorted { lhs, rhs in
            let ld = lhs.deadlineDate ?? .distantFuture
            let rd = rhs.deadlineDate ?? .distantFuture
            return ld < rd
        }
    }

    private func saveCache() {
        if let td = try? JSONEncoder().encode(todos) {
            UserDefaults.standard.set(td, forKey: Self.todosCacheKey)
        }
        if let cd = try? JSONEncoder().encode(courses) {
            UserDefaults.standard.set(cd, forKey: Self.coursesCacheKey)
        }
    }
}

// MARK: - Live Xi'an Weather Icon Service

enum CampusWeatherService {
    private struct CachedWeatherIcon: Codable {
        let symbolName: String
        let fetchedAt: Date
    }

    private static let cacheKey = "campus.weather.icon.v1"
    private static let refreshTTL: TimeInterval = 20 * 60
    private static let staleLimit: TimeInterval = 2 * 3600

    static func cachedSymbol(now: Date = .now) -> String? {
        guard let cached = loadCache() else { return nil }
        guard now.timeIntervalSince(cached.fetchedAt) < staleLimit else { return nil }
        return cached.symbolName
    }

    static func needsRefresh(now: Date = .now) -> Bool {
        guard let cached = loadCache() else { return true }
        return now.timeIntervalSince(cached.fetchedAt) >= refreshTTL
    }

    static func fetchLiveSymbol() async -> String? {
        let symbol: String?
        if let cnSymbol = await fetchFromChinaWeather() {
            symbol = cnSymbol
        } else {
            symbol = await fetchFromOpenMeteo()
        }
        if let symbol {
            saveCache(CachedWeatherIcon(symbolName: symbol, fetchedAt: Date()))
        }
        return symbol
    }

    private static func loadCache() -> CachedWeatherIcon? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        return try? JSONDecoder().decode(CachedWeatherIcon.self, from: data)
    }

    private static func saveCache(_ item: CachedWeatherIcon) {
        if let data = try? JSONEncoder().encode(item) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }

    private static func isCampusDaytime(_ now: Date = .now) -> Bool {
        let hour = XjtuBellTime.campusCalendar.component(.hour, from: now)
        return (6..<19).contains(hour)
    }

    private static func fetchFromChinaWeather() async -> String? {
        guard let url = URL(string: "https://d1.weather.com.cn/sk_2d/101110101.html") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("http://www.weather.com.cn/", forHTTPHeaderField: "Referer")
        request.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let raw = String(data: data, encoding: .utf8),
              let openBrace = raw.firstIndex(of: "{"),
              let closeBrace = raw.lastIndex(of: "}") else {
            return nil
        }

        let jsonSlice = String(raw[openBrace...closeBrace])
        guard let jsonData = jsonSlice.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }
        let code = (dict["weathercode"] as? String) ?? ""
        let text = (dict["weather"] as? String) ?? ""
        return symbolForChinaWeather(code: code, text: text)
    }

    private static func fetchFromOpenMeteo() async -> String? {
        guard let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=34.2468&longitude=108.9838&current=weather_code,is_day&timezone=Asia%2FShanghai") else {
            return nil
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = root["current"] as? [String: Any],
              let code = intVal(current["weather_code"]) else {
            return nil
        }
        let isDay: Bool
        if let rawDay = intVal(current["is_day"]) {
            isDay = rawDay != 0
        } else {
            isDay = isCampusDaytime()
        }
        return symbolForWMO(code: code, isDay: isDay)
    }

    private static func symbolForChinaWeather(code rawCode: String, text: String, now: Date = .now) -> String? {
        let lower = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isDay: Bool
        if lower.hasPrefix("d") {
            isDay = true
        } else if lower.hasPrefix("n") {
            isDay = false
        } else {
            isDay = isCampusDaytime(now)
        }

        let numeric = String(lower.drop(while: { !$0.isNumber }))
        switch numeric {
        case "00":
            return isDay ? "sun.max.fill" : "moon.stars.fill"
        case "01":
            return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case "02":
            return "cloud.fill"
        case "03":
            return isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case "04", "05":
            return "cloud.bolt.rain.fill"
        case "06", "19":
            return "cloud.sleet.fill"
        case "07", "21":
            return "cloud.drizzle.fill"
        case "08", "22":
            return "cloud.rain.fill"
        case "09", "10", "11", "12", "23", "24", "25":
            return "cloud.heavyrain.fill"
        case "13", "14", "15", "16", "17", "26", "27", "28":
            return "cloud.snow.fill"
        case "18", "32", "49", "57", "58":
            return "cloud.fog.fill"
        case "20", "29", "30", "31":
            return isDay ? "sun.dust.fill" : "wind"
        case "53", "54", "55", "56":
            return isDay ? "sun.haze.fill" : "cloud.fog.fill"
        default:
            break
        }

        if text.contains("雷") || text.contains("雹") { return "cloud.bolt.rain.fill" }
        if text.contains("雨夹雪") || text.contains("冻雨") { return "cloud.sleet.fill" }
        if text.contains("雪") { return "cloud.snow.fill" }
        if text.contains("暴雨") || text.contains("大雨") { return "cloud.heavyrain.fill" }
        if text.contains("小雨") { return "cloud.drizzle.fill" }
        if text.contains("阵雨") { return isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill" }
        if text.contains("雨") { return "cloud.rain.fill" }
        if text.contains("雾") { return "cloud.fog.fill" }
        if text.contains("霾") { return isDay ? "sun.haze.fill" : "cloud.fog.fill" }
        if text.contains("沙") || text.contains("尘") { return isDay ? "sun.dust.fill" : "wind" }
        if text.contains("阴") { return "cloud.fill" }
        if text.contains("多云") { return isDay ? "cloud.sun.fill" : "cloud.moon.fill" }
        if text.contains("晴") { return isDay ? "sun.max.fill" : "moon.stars.fill" }
        return nil
    }

    private static func symbolForWMO(code: Int, isDay: Bool) -> String {
        switch code {
        case 0:
            return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2:
            return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3:
            return "cloud.fill"
        case 45, 48:
            return "cloud.fog.fill"
        case 51, 53, 55, 61:
            return "cloud.drizzle.fill"
        case 56, 57, 66, 67:
            return "cloud.sleet.fill"
        case 63:
            return "cloud.rain.fill"
        case 65, 82:
            return "cloud.heavyrain.fill"
        case 71, 73, 75, 77, 85, 86:
            return "cloud.snow.fill"
        case 80, 81:
            return isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 95, 96, 99:
            return "cloud.bolt.rain.fill"
        default:
            return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        }
    }
}

// MARK: - Private Scalar Helpers

private func strVal(_ any: Any?) -> String? {
    guard let any else { return nil }
    if any is NSNull { return nil }
    if let s = any as? String { return s }
    if let n = any as? NSNumber { return n.stringValue }
    return nil
}

private func intVal(_ any: Any?) -> Int? {
    guard let any else { return nil }
    if any is NSNull { return nil }
    if let n = any as? NSNumber { return n.intValue }
    if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return nil
}

private func dblVal(_ any: Any?) -> Double? {
    guard let any else { return nil }
    if any is NSNull { return nil }
    if let n = any as? NSNumber { return n.doubleValue }
    if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return nil
}

private func boolVal(_ any: Any?) -> Bool {
    guard let any else { return false }
    if let b = any as? Bool { return b }
    if let n = any as? NSNumber { return n.boolValue }
    if let s = any as? String { return s.lowercased() == "true" || s == "1" }
    return false
}

private extension String {
    var nonEmptyTrimmed: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
