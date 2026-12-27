import CommonCrypto
import Foundation
import SwiftUI

// MARK: - Campuses & Areas

enum LibraryCampus: String, CaseIterable, Identifiable, Codable {
    case xingqing = "east"
    case yanta = "west"
    case innovation = "inno"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .xingqing: "兴庆"
        case .yanta: "雁塔"
        case .innovation: "创新港"
        }
    }

    var floorCodes: [String] {
        switch self {
        case .xingqing: ["xingqing2floor", "xingqing3floor", "xingqing4floor"]
        case .yanta: ["yanta1floor", "yanta2floor", "yanta3floor", "yanta4floor"]
        case .innovation: ["inno1floor", "inno2floor"]
        }
    }

    func floorLabel(_ floorCode: String) -> String {
        let digits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        if let range = floorCode.range(of: #"(\d+)floor"#, options: .regularExpression) {
            let sub = floorCode[range].replacingOccurrences(of: "floor", with: "")
            if let number = Int(sub) {
                let text = (0..<digits.count).contains(number) ? digits[number] : "\(number)"
                return "\(text)楼"
            }
        }
        return floorCode
    }

    static let `default`: LibraryCampus = .xingqing

    static func byId(_ raw: String?) -> LibraryCampus? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return LibraryCampus(rawValue: trimmed)
    }
}

struct LibraryQrArea: Equatable {
    let code: String
    let campus: LibraryCampus
    let floorCode: String
    let areaLabel: String

    var displayName: String {
        campus == .yanta ? "雁塔 \(areaLabel)" : areaLabel
    }

    static let all: [LibraryQrArea] = [
        .init(code: "north2east", campus: .xingqing, floorCode: "xingqing2floor", areaLabel: "北楼二层外文库（东）"),
        .init(code: "north2elian", campus: .xingqing, floorCode: "xingqing2floor", areaLabel: "二层连廊及流通大厅"),
        .init(code: "north2west", campus: .xingqing, floorCode: "xingqing2floor", areaLabel: "北楼二层外文库（西）"),
        .init(code: "south2", campus: .xingqing, floorCode: "xingqing2floor", areaLabel: "南楼二层大厅"),
        .init(code: "west3B", campus: .xingqing, floorCode: "xingqing3floor", areaLabel: "北楼三层ILibrary-B（西）"),
        .init(code: "eastnorthda", campus: .xingqing, floorCode: "xingqing3floor", areaLabel: "大屏辅学空间"),
        .init(code: "east3A", campus: .xingqing, floorCode: "xingqing3floor", areaLabel: "北楼三层ILibrary-A（东）"),
        .init(code: "south3middle", campus: .xingqing, floorCode: "xingqing3floor", areaLabel: "南楼三层中段"),
        .init(code: "north4west", campus: .xingqing, floorCode: "xingqing4floor", areaLabel: "北楼四层西侧"),
        .init(code: "north4middle", campus: .xingqing, floorCode: "xingqing4floor", areaLabel: "北楼四层中间"),
        .init(code: "north4east", campus: .xingqing, floorCode: "xingqing4floor", areaLabel: "北楼四层东侧"),
        .init(code: "north4southwest", campus: .xingqing, floorCode: "xingqing4floor", areaLabel: "北楼四层西南侧"),
        .init(code: "north4southeast", campus: .xingqing, floorCode: "xingqing4floor", areaLabel: "北楼四层东南侧"),
        .init(code: "yanta1floor", campus: .yanta, floorCode: "yanta1floor", areaLabel: "一楼"),
        .init(code: "yanta2floor165", campus: .yanta, floorCode: "yanta2floor", areaLabel: "2楼165-236"),
        .init(code: "yanta2floor001", campus: .yanta, floorCode: "yanta2floor", areaLabel: "2楼001-164"),
        .init(code: "yanta3floor001", campus: .yanta, floorCode: "yanta3floor", areaLabel: "3楼001-207"),
        .init(code: "yanta3floor208", campus: .yanta, floorCode: "yanta3floor", areaLabel: "3楼208-279"),
        .init(code: "yanta4floor169", campus: .yanta, floorCode: "yanta4floor", areaLabel: "4楼169-240"),
        .init(code: "yanta4floor001", campus: .yanta, floorCode: "yanta4floor", areaLabel: "4楼001-168"),
        .init(code: "inno1central", campus: .innovation, floorCode: "inno1floor", areaLabel: "创新港图书资料中心一层阅览区（中）"),
        .init(code: "inno1west", campus: .innovation, floorCode: "inno1floor", areaLabel: "创新港图书资料中心一层阅览区（西）"),
        .init(code: "inno1digital", campus: .innovation, floorCode: "inno1floor", areaLabel: "创新港图书资料中心一层电子阅览区"),
        .init(code: "inno1east", campus: .innovation, floorCode: "inno1floor", areaLabel: "创新港图书资料中心一层阅览区（东）"),
        .init(code: "inno1south2", campus: .innovation, floorCode: "inno1floor", areaLabel: "创新港图书资料中心一层阅览区（南2）"),
        .init(code: "inno1south1", campus: .innovation, floorCode: "inno1floor", areaLabel: "创新港图书资料中心一层阅览区（南1）"),
        .init(code: "inno2north2", campus: .innovation, floorCode: "inno2floor", areaLabel: "创新港图书资料中心二层阅览区（北2）"),
        .init(code: "inno2north3", campus: .innovation, floorCode: "inno2floor", areaLabel: "创新港图书资料中心二层阅览区（北3）"),
        .init(code: "inno2north1", campus: .innovation, floorCode: "inno2floor", areaLabel: "创新港图书资料中心二层阅览区（北1）"),
        .init(code: "inno2south1", campus: .innovation, floorCode: "inno2floor", areaLabel: "创新港图书资料中心二层阅览区（南1）"),
        .init(code: "inno2south2", campus: .innovation, floorCode: "inno2floor", areaLabel: "创新港图书资料中心二层阅览区（南2）"),
        .init(code: "inno2central", campus: .innovation, floorCode: "inno2floor", areaLabel: "创新港图书资料中心二层阅览区（中）"),
        .init(code: "inno2west", campus: .innovation, floorCode: "inno2floor", areaLabel: "创新港图书资料中心二层阅览区（西）")
    ]

    static func byCode(_ code: String) -> LibraryQrArea? {
        all.first { $0.code == code }
    }

    static func campus(of code: String) -> LibraryCampus {
        if let known = byCode(code) { return known.campus }
        if code.hasPrefix("yanta") { return .yanta }
        if code.hasPrefix("inno") { return .innovation }
        return .xingqing
    }

    static var xingqingAreaMap: [(name: String, code: String)] {
        all.filter { $0.campus == .xingqing }.map { ($0.areaLabel, $0.code) }
    }
}

func guessLibraryAreaCode(seatId: String) -> String? {
    guard let prefix = seatId.first?.uppercased().first else { return nil }
    switch prefix {
    case "A", "B": return "north2elian"
    case "D", "E": return "north2east"
    case "C": return "south2"
    case "N": return "north2west"
    case "Y": return "west3B"
    case "P": return "eastnorthda"
    case "X": return "east3A"
    case "K", "L", "M": return "north4west"
    case "J": return "north4middle"
    case "H", "F", "G": return "north4east"
    case "Q": return "north4southwest"
    case "T": return "north4southeast"
    default: return nil
    }
}

// MARK: - Core Data Models

struct LibrarySeatInfo: Identifiable, Equatable {
    var id: String { seatId }
    let seatId: String
    let available: Bool
}

struct LibraryAreaStats: Equatable {
    let available: Int
    let total: Int

    var isOpen: Bool { total > 0 }
    var label: String { "\(available)/\(total)" }
}

struct LibraryBookResult: Equatable {
    let success: Bool
    let message: String
    var finalURL: String = ""
}

struct LibraryActionItem: Identifiable, Equatable {
    var id: String { label }
    let label: String
    let url: String
}

struct LibraryMyBooking: Equatable {
    let seatId: String?
    let area: String?
    let statusText: String?
    let actions: [LibraryActionItem]

    var isInactive: Bool {
        guard let statusText else { return false }
        return Self.inactiveStatuses.contains(statusText)
    }

    var hasUrgentAction: Bool {
        actions.contains { $0.label == "入馆签到" || $0.label == "中途返回" }
    }

    static let inactiveStatuses: Set<String> = [
        "已取消", "已完成", "已过期", "已失效", "已违约",
        "超时取消", "超时未入馆", "超时", "已离馆"
    ]
}

struct LibraryPlanSeat: Identifiable, Equatable {
    var id: String { seatId }
    let seatId: String
    let left: CGFloat
    let top: CGFloat
    let width: CGFloat
    let height: CGFloat
    let status: Int

    var available: Bool { status == Self.free }
    var right: CGFloat { left + width }
    var bottom: CGFloat { top + height }
    var rect: CGRect { CGRect(x: left, y: top, width: width, height: height) }
    var center: CGPoint { CGPoint(x: left + width / 2, y: top + height / 2) }

    var statusLabel: String {
        switch status {
        case Self.free: "空闲"
        case Self.booked: "已被预约"
        case Self.inside: "使用中"
        case Self.leave: "暂离"
        case Self.cancelled: "不可用"
        default: "不可预约"
        }
    }

    static let free = 2
    static let booked = 0
    static let inside = 1
    static let leave = 3
    static let cancelled = -1
}

struct LibrarySeatLayout: Equatable {
    let seats: [LibraryPlanSeat]
}

struct LibrarySeatQr: Equatable, Identifiable {
    var id: String { "\(areaCode)|\(seat)" }
    let seat: String
    let areaCode: String

    var area: LibraryQrArea? { LibraryQrArea.byCode(areaCode) }
    var areaName: String { area?.displayName ?? areaCode }
    var campus: LibraryCampus { LibraryQrArea.campus(of: areaCode) }

    static func parse(_ raw: String) -> LibrarySeatQr? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = WebVPNCodec.fromVpnURL(trimmed) ?? trimmed
        guard let components = URLComponents(string: candidate),
              components.host?.lowercased() == "rg.lib.xjtu.edu.cn" else { return nil }
        let firstSegment = components.path.split(separator: "/").first.map(String.init)
        guard firstSegment == "qavail" else { return nil }
        let items = components.queryItems ?? []
        let seat = items.first(where: { $0.name == "seat" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sp = items.first(where: { $0.name == "sp" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !seat.isEmpty, !sp.isEmpty,
              seat.range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil,
              sp.range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil else { return nil }
        return LibrarySeatQr(seat: seat, areaCode: sp)
    }
}

enum LibrarySeatStatus: Equatable {
    case known(String)
    case notFound

    var isFree: Bool {
        if case .known(let text) = self { return text.contains("空闲") }
        return false
    }
}

struct LibraryScanPrompt: Identifiable, Equatable {
    var id: String { qr.id }
    let qr: LibrarySeatQr
    var status: LibrarySeatStatus?
    var checking: Bool = true
}

// MARK: - Last Seat Recommendation & Seat Comfort

struct LibraryLastSeatRecord: Equatable {
    let campusId: String
    let areaCode: String
    let seatId: String

    func encoded() -> String { "\(campusId)|\(areaCode)|\(seatId)" }

    static func decode(_ raw: String?) -> LibraryLastSeatRecord? {
        guard let raw else { return nil }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        return LibraryLastSeatRecord(campusId: parts[0], areaCode: parts[1], seatId: parts[2])
    }
}

enum LibrarySeatOccupancy: Equatable {
    case free, inUse, booked, taken

    var label: String {
        switch self {
        case .free: "可用"
        case .inUse: "使用中"
        case .booked: "已被预约"
        case .taken: "不可用"
        }
    }

    static func of(_ seat: LibraryPlanSeat) -> LibrarySeatOccupancy {
        switch seat.status {
        case LibraryPlanSeat.free: .free
        case LibraryPlanSeat.inside, LibraryPlanSeat.leave: .inUse
        case LibraryPlanSeat.booked: .booked
        default: .taken
        }
    }

    static func of(_ seat: LibrarySeatInfo) -> LibrarySeatOccupancy {
        seat.available ? .free : .taken
    }
}

enum LibrarySeatSuggestion: Equatable {
    case otherCampus(LibraryLastSeatRecord, LibraryCampus)
    case unknown(LibraryLastSeatRecord)
    case free(LibraryLastSeatRecord)
    case taken(LibraryLastSeatRecord, LibrarySeatOccupancy, [String])

    var seat: LibraryLastSeatRecord {
        switch self {
        case .otherCampus(let s, _), .unknown(let s), .free(let s), .taken(let s, _, _): s
        }
    }

    static func build(
        last: LibraryLastSeatRecord,
        campus: LibraryCampus?,
        states: [String: LibrarySeatOccupancy]?
    ) -> LibrarySeatSuggestion {
        if let campus, let lastCampus = LibraryCampus.byId(last.campusId), lastCampus != campus {
            return .otherCampus(last, lastCampus)
        }
        guard campus != nil, let states, !states.isEmpty else {
            return .unknown(last)
        }
        let state = states[last.seatId] ?? .taken
        if state == .free { return .free(last) }
        return .taken(last, state, nearbyFreeSeats(seatId: last.seatId, states: states))
    }

    private static func nearbyFreeSeats(seatId: String, states: [String: LibrarySeatOccupancy], limit: Int = 3) -> [String] {
        guard let split = splitSeatNumber(seatId) else { return [] }
        let candidates: [(id: String, num: Int)] = states.compactMap { id, state in
            guard state == .free, id != seatId, let other = splitSeatNumber(id), other.prefix == split.prefix else { return nil }
            return (id, other.number)
        }
        return candidates
            .sorted { lhs, rhs in
                let dl = abs(lhs.num - split.number)
                let dr = abs(rhs.num - split.number)
                return dl != dr ? dl < dr : lhs.num < rhs.num
            }
            .prefix(limit)
            .map(\.id)
    }

    private static func splitSeatNumber(_ seatId: String) -> (prefix: String, number: Int)? {
        let chars = Array(seatId)
        var splitIdx = chars.count
        while splitIdx > 0 && chars[splitIdx - 1].isNumber {
            splitIdx -= 1
        }
        guard splitIdx < chars.count, let num = Int(String(chars[splitIdx...])) else { return nil }
        return (String(chars[..<splitIdx]), num)
    }
}

enum LibrarySeatComfort {
    struct Comfort: Equatable {
        let score: CGFloat
        let wallSides: Int
        let aisleSides: Int
        let crowd: CGFloat

        var label: String {
            var parts: [String] = []
            if wallSides >= 2 { parts.append("角落") }
            else if wallSides == 1 { parts.append("靠边") }
            if aisleSides > 0 { parts.append("临过道") }
            if crowd < 0.3 { parts.append("周围没人") }
            else if crowd < 1.2 { parts.append("周围人少") }
            else if crowd < 2.5 { parts.append("周围有人") }
            else { parts.append("周围挺满") }
            return parts.joined(separator: "、")
        }
    }

    struct Zone: Equatable {
        let rect: CGRect
        let ratio: CGFloat
    }

    struct HeatData: Equatable {
        let comfort: [String: Comfort]
        let picks: [LibraryPlanSeat]
        let zones: [Zone]
    }

    static func compute(seats: [LibraryPlanSeat]) -> HeatData? {
        let valid = seats.filter { $0.width > 0 && $0.height > 0 }
        guard !valid.isEmpty else { return nil }
        let sortedUnits = valid.map { min($0.width, $0.height) }.sorted()
        let unit = sortedUnits[valid.count / 2]
        guard unit > 0 else { return nil }

        var comfortMap: [String: Comfort] = [:]
        comfortMap.reserveCapacity(valid.count)
        for seat in valid {
            comfortMap[seat.seatId] = comfortOf(seat, all: valid, unit: unit)
        }

        let picks = valid
            .filter { $0.available && comfortMap[$0.seatId] != nil }
            .sorted { (comfortMap[$0.seatId]?.score ?? 0) > (comfortMap[$1.seatId]?.score ?? 0) }
            .prefix(3)

        let cell = unit * 4
        let pad = unit * 0.25
        var grouped: [String: [LibraryPlanSeat]] = [:]
        for seat in valid {
            let gx = Int(floor(seat.center.x / cell))
            let gy = Int(floor(seat.center.y / cell))
            grouped["\(gx),\(gy)", default: []].append(seat)
        }
        let zones: [Zone] = grouped.values.compactMap { group in
            guard group.count >= 2 else { return nil }
            let left = (group.map(\.left).min() ?? 0) - pad
            let top = (group.map(\.top).min() ?? 0) - pad
            let right = (group.map(\.right).max() ?? 0) + pad
            let bottom = (group.map(\.bottom).max() ?? 0) + pad
            let weightSum = group.reduce(CGFloat(0)) { $0 + occupiedWeight($1.status) }
            return Zone(
                rect: CGRect(x: left, y: top, width: right - left, height: bottom - top),
                ratio: min(1, max(0, weightSum / CGFloat(group.count)))
            )
        }

        return HeatData(comfort: comfortMap, picks: Array(picks), zones: zones)
    }

    private static func occupiedWeight(_ status: Int) -> CGFloat {
        switch status {
        case LibraryPlanSeat.booked, LibraryPlanSeat.inside: 1.0
        case LibraryPlanSeat.leave: 0.5
        default: 0.0
        }
    }

    private static func comfortOf(_ s: LibraryPlanSeat, all: [LibraryPlanSeat], unit: CGFloat) -> Comfort {
        var walls = 0
        var aisles = 0
        for dir in 0..<4 {
            if let gap = gapToward(s, all: all, dir: dir, unit: unit) {
                if gap > 0.9 { aisles += 1 }
            } else {
                walls += 1
            }
        }
        var crowd: CGFloat = 0
        for other in all where other.seatId != s.seatId {
            let w = occupiedWeight(other.status)
            guard w > 0 else { continue }
            let d = hypot(other.center.x - s.center.x, other.center.y - s.center.y) / unit
            if d <= 6.0 {
                crowd += w * CGFloat(Foundation.exp(Double(-d / 2.2)))
            }
        }
        let wallBonus = 0.17 * CGFloat(min(walls, 2)) - 0.14 * CGFloat(min(aisles, 2))
        let crowdPenalty = 0.42 * (1.0 - CGFloat(Foundation.exp(Double(-crowd / 1.6))))
        let rawScore: CGFloat = 0.55 + wallBonus - crowdPenalty
        return Comfort(score: min(1, max(0, rawScore)), wallSides: walls, aisleSides: aisles, crowd: crowd)
    }

    private static func gapToward(_ s: LibraryPlanSeat, all: [LibraryPlanSeat], dir: Int, unit: CGFloat) -> CGFloat? {
        let slack = 0.3 * unit
        var best: CGFloat?
        for o in all where o.seatId != s.seatId {
            let gap: CGFloat
            if dir == 0 || dir == 1 {
                if o.top >= s.bottom + slack || o.bottom <= s.top - slack { continue }
                gap = (dir == 0) ? (s.left - o.right) : (o.left - s.right)
            } else {
                if o.left >= s.right + slack || o.right <= s.left - slack { continue }
                gap = (dir == 2) ? (s.top - o.bottom) : (o.top - s.bottom)
            }
            if gap < -slack { continue }
            let normalized = max(0, gap) / unit
            if best == nil || normalized < best! {
                best = normalized
            }
        }
        return best
    }
}

// MARK: - XJTU WebVPN Codec (AES-128-CFB)

enum WebVPNCodec {
    static let institution = "webvpn.xjtu.edu.cn"
    static let gatewayOrigin = "https://\(institution)"
    static let loginURL = URL(string: "https://\(institution)/login?cas_login=true")!

    private static let keyBytes = Array("wrdvpnisthebest!".utf8)
    private static let ivBytes = Array("wrdvpnisthebest!".utf8)
    private static let ivHex = ivBytes.map { String(format: "%02x", $0) }.joined()

    static func isWebVpnURL(_ urlString: String) -> Bool {
        guard let host = URLComponents(string: urlString)?.host?.lowercased() else {
            return urlString.lowercased().hasPrefix("https://\(institution)/")
                || urlString.lowercased().hasPrefix("http://\(institution)/")
        }
        return host == institution
    }

    static func isLoginLanding(_ url: URL) -> Bool {
        guard url.host?.lowercased() == institution else { return false }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard path == "login" else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let hasCasLogin = items.contains { $0.name == "cas_login" && $0.value != nil }
        let hasTicket = items.contains { $0.name == "ticket" && $0.value != nil }
        return !hasCasLogin && !hasTicket
    }

    static func isAtTargetSite(_ finalURL: String, targetHost: String) -> Bool {
        if finalURL.localizedCaseInsensitiveContains("login.xjtu.edu.cn/cas/login") { return false }
        if finalURL.localizedCaseInsensitiveContains(targetHost),
           !finalURL.localizedCaseInsensitiveContains("login.xjtu.edu.cn") {
            return true
        }
        if isWebVpnURL(finalURL), let original = fromVpnURL(finalURL) {
            return original.localizedCaseInsensitiveContains(targetHost)
                && !original.localizedCaseInsensitiveContains("login.xjtu.edu.cn")
        }
        return false
    }

    static func toVpnURL(_ urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if isWebVpnURL(trimmed) { return trimmed }
        guard let schemeSplit = trimmed.range(of: "://") else { return trimmed }
        let proto = String(trimmed[..<schemeSplit.lowerBound]).lowercased()
        let rest = String(trimmed[schemeSplit.upperBound...])

        let slashIndex = rest.firstIndex(of: "/")
        let authority = slashIndex.map { String(rest[..<$0]) } ?? rest
        let suffix = slashIndex.map { String(rest[rest.index(after: $0)...]) } ?? ""
        let cleanAuthority = authority.split(separator: "?", maxSplits: 1).first.map(String.init) ?? authority
        let hostPort = cleanAuthority.split(separator: "#", maxSplits: 1).first.map(String.init) ?? cleanAuthority

        let domain: String
        let portPart: String
        if let colon = hostPort.lastIndex(of: ":") {
            domain = String(hostPort[..<colon])
            portPart = "-\(hostPort[hostPort.index(after: colon)...])"
        } else {
            domain = hostPort
            portPart = ""
        }
        guard !domain.isEmpty else { return trimmed }
        let encryptedHex = cfb128(Array(domain.utf8), decrypt: false)
            .map { String(format: "%02x", $0) }
            .joined()
        return "https://\(institution)/\(proto)\(portPart)/\(ivHex)\(encryptedHex)/\(suffix)"
    }

    static func fromVpnURL(_ vpnURLString: String) -> String? {
        guard isWebVpnURL(vpnURLString) else { return nil }
        var path = vpnURLString
        for prefix in ["https://\(institution)/", "http://\(institution)/"] {
            if path.lowercased().hasPrefix(prefix) {
                path = String(path.dropFirst(prefix.count))
                break
            }
        }
        guard !path.isEmpty else { return nil }
        let segments = path.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard segments.count >= 2 else { return nil }
        let protoPort = segments[0]
        let hexPart = segments[1]
        let restPath = segments.count > 2 ? segments[2] : ""

        let proto: String
        let port: String
        if let dash = protoPort.firstIndex(of: "-") {
            proto = String(protoPort[..<dash])
            port = ":\(protoPort[protoPort.index(after: dash)...])"
        } else {
            proto = protoPort
            port = ""
        }

        guard hexPart.count > 32 else { return nil }
        let encryptedHex = String(hexPart.dropFirst(32))
        guard encryptedHex.count.isMultiple(of: 2) else { return nil }
        var cipherBytes: [UInt8] = []
        cipherBytes.reserveCapacity(encryptedHex.count / 2)
        var idx = encryptedHex.startIndex
        while idx < encryptedHex.endIndex {
            let next = encryptedHex.index(idx, offsetBy: 2)
            guard let byte = UInt8(encryptedHex[idx..<next], radix: 16) else { return nil }
            cipherBytes.append(byte)
            idx = next
        }
        let plainBytes = cfb128(cipherBytes, decrypt: true)
        guard let domain = String(bytes: plainBytes, encoding: .utf8), !domain.isEmpty else { return nil }
        let suffix = restPath.isEmpty ? "" : "/\(restPath)"
        return "\(proto)://\(domain)\(port)\(suffix)"
    }

    private static func cfb128(_ input: [UInt8], decrypt: Bool) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: input.count)
        var feedback = ivBytes
        var offset = 0
        while offset < input.count {
            let encryptedBlock = aes128ECBEncryptBlock(feedback)
            let blockLen = min(16, input.count - offset)
            for j in 0..<blockLen {
                result[offset + j] = input[offset + j] ^ encryptedBlock[j]
            }
            if offset + 16 <= input.count {
                if decrypt {
                    feedback = Array(input[offset..<(offset + 16)])
                } else {
                    feedback = Array(result[offset..<(offset + 16)])
                }
            }
            offset += 16
        }
        return result
    }

    private static func aes128ECBEncryptBlock(_ block: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
        var outLength: size_t = 0
        _ = keyBytes.withUnsafeBytes { keyPtr in
            block.withUnsafeBytes { inPtr in
                out.withUnsafeMutableBytes { outPtr in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress, kCCKeySizeAES128,
                        nil,
                        inPtr.baseAddress, kCCBlockSizeAES128,
                        outPtr.baseAddress, kCCBlockSizeAES128,
                        &outLength
                    )
                }
            }
        }
        return out
    }
}

// MARK: - Pure HTML & JSON Parsers (Mirrors Android LibraryPages.kt)

enum LibraryPages {
    static let baseURL = "http://rg.lib.xjtu.edu.cn:8086"

    enum MyPageResult: Equatable {
        case booked(LibraryMyBooking)
        case noBooking
        case unrecognized
    }

    enum ActionVerdict: Equatable {
        case done, notDone, unknown
    }

    struct ModifyForm {
        let csrfToken: String
        let email: String
        let tel: String
        let selectedCampusId: String?
    }

    static func sameSeat(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(b.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    static func planBaseImageName(areaCode: String) -> String {
        "\(areaCode).jpg"
    }

    static func planTileImageNames(areaCode: String) -> [Int: String] {
        [
            LibraryPlanSeat.booked: "\(areaCode)-book.jpg",
            LibraryPlanSeat.inside: "\(areaCode)-inside.jpg",
            LibraryPlanSeat.leave: "\(areaCode)-leave.jpg",
            LibraryPlanSeat.cancelled: "blanket.jpg"
        ]
    }

    static func parseSeatLayout(_ body: String) throws -> LibrarySeatLayout {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.invalidResponse("图书馆平面图数据格式异常。")
        }
        var seats: [LibraryPlanSeat] = []
        seats.reserveCapacity(json.count)
        for (id, rawValue) in json {
            let trimmedId = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedId.isEmpty || trimmedId == "cancel" || trimmedId == "spacecancel" { continue }
            guard let array = rawValue as? [Any], array.count >= 4 else { continue }
            let coords = (0..<4).compactMap { scalarDouble(array[$0]) }
            guard coords.count == 4 else { continue }
            let (l, t, w, h) = (coords[0], coords[1], coords[2], coords[3])
            guard w > 0, h > 0 else { continue }
            let status: Int
            if array.count >= 5, let parsed = scalarInt(array[4]) {
                status = parsed
            } else {
                status = LibraryPlanSeat.free
            }
            seats.append(LibraryPlanSeat(
                seatId: trimmedId,
                left: CGFloat(l),
                top: CGFloat(t),
                width: CGFloat(w),
                height: CGFloat(h),
                status: status
            ))
        }
        seats.sort { lhs, rhs in compareSeatIds(lhs.seatId, rhs.seatId) }
        return LibrarySeatLayout(seats: seats)
    }

    static func compareSeatIds(_ a: String, _ b: String) -> Bool {
        let la = a.first(where: \.isLetter) ?? " "
        let lb = b.first(where: \.isLetter) ?? " "
        if la != lb { return la < lb }
        let na = Int(a.filter(\.isNumber)) ?? 0
        let nb = Int(b.filter(\.isNumber)) ?? 0
        if na != nb { return na < nb }
        return a < b
    }

    static func parseModifyForm(_ html: String) -> ModifyForm {
        let csrf = inputAttribute(in: html, matchingAttr: "name", matchingValue: "csrf_token", targetAttr: "value") ?? ""
        let email = inputAttribute(in: html, matchingAttr: "id", matchingValue: "email", targetAttr: "value")
            ?? inputAttribute(in: html, matchingAttr: "name", matchingValue: "email", targetAttr: "value") ?? ""
        let tel = inputAttribute(in: html, matchingAttr: "id", matchingValue: "tel", targetAttr: "value")
            ?? inputAttribute(in: html, matchingAttr: "name", matchingValue: "tel", targetAttr: "value") ?? ""

        var selectedCampus: String?
        if let selectBody = extractElementInnerHTML(html, tag: "select", attrName: "id", attrValue: "rplace") {
            let optionPattern = #"<option\b[^>]*>"#
            if let regex = try? NSRegularExpression(pattern: optionPattern, options: [.caseInsensitive]) {
                let nsRange = NSRange(selectBody.startIndex..<selectBody.endIndex, in: selectBody)
                for match in regex.matches(in: selectBody, range: nsRange) {
                    guard let range = Range(match.range, in: selectBody) else { continue }
                    let tagText = String(selectBody[range])
                    if tagText.range(of: #"\bselected\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
                        selectedCampus = attributeValue("value", inTag: tagText)
                        break
                    }
                }
            }
        }
        return ModifyForm(csrfToken: csrf, email: email, tel: tel, selectedCampusId: selectedCampus)
    }

    static func parseMyPage(html: String, finalURL: String, knownAreaNames: Set<String> = []) -> MyPageResult {
        guard html.count >= 50 else { return .unrecognized }
        let bodyText = plainText(fromHTML: html)
        if bodyText.contains("Not Found") && bodyText.count < 800 { return .unrecognized }

        let hasWell = hasDivWithClass(html, className: "well")
        let hasNotWell = hasDivWithClass(html, className: "notwell")
        if hasWell || hasNotWell {
            if let booking = parseBookingCard(html: html, finalURL: finalURL) {
                return .booked(booking)
            }
            return .noBooking
        }

        if ["暂无预约", "没有预约", "无预约"].contains(where: { bodyText.contains($0) }) {
            return .noBooking
        }
        let seatMatches = regexMatches(#"(?:[A-Z]\d{2,4}|\b\d{3}\b)"#, in: bodyText)
        if seatMatches.isEmpty {
            return bodyText.contains("暂无") ? .noBooking : .unrecognized
        }
        if let fallback = parseActiveBookingFallback(html: html, bodyText: bodyText, finalURL: finalURL, knownAreaNames: knownAreaNames) {
            return .booked(fallback)
        }
        return bodyText.contains("预约状态") ? .noBooking : .unrecognized
    }

    private static func parseBookingCard(html: String, finalURL: String) -> LibraryMyBooking? {
        guard let wellHTML = extractFirstDivWithClass(html, className: "well") else { return nil }
        guard let (area, seatId) = extractSeatLineAfterHR(in: wellHTML) else { return nil }
        let status = extractCardStatus(in: wellHTML)
        var actions = actionsFromConfirmModal(html: html, finalURL: finalURL)
        if actions.isEmpty {
            actions = parseActionsFromHTML(html: html)
        }
        return LibraryMyBooking(seatId: seatId, area: area, statusText: status, actions: actions)
    }

    private static func extractSeatLineAfterHR(in cardHTML: String) -> (String?, String)? {
        guard let hrRange = cardHTML.range(of: #"<hr\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let afterHR = cardHTML[hrRange.upperBound...]
        let nextTag = afterHR.firstIndex(of: "<") ?? afterHR.endIndex
        let rawTail = unescapeEntities(String(afterHR[..<nextTag]))
        let asciiWhitespace = CharacterSet(charactersIn: " \t\r\n")
        let trimmed = rawTail.trimmingCharacters(in: asciiWhitespace)
        guard !trimmed.isEmpty else { return nil }
        let nbsp: Character = "\u{00A0}"
        let sep: Character = trimmed.contains(nbsp) ? nbsp : " "
        if let splitIndex = trimmed.lastIndex(of: sep) {
            let areaRaw = String(trimmed[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let seatId = String(trimmed[trimmed.index(after: splitIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !seatId.isEmpty else { return nil }
            return (areaRaw.isEmpty ? nil : areaRaw, seatId)
        }
        let seatId = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        return seatId.isEmpty ? nil : (nil, seatId)
    }

    private static func extractCardStatus(in cardHTML: String) -> String? {
        let scope = extractFirstDivWithClass(cardHTML, className: "cta-button") ?? cardHTML
        guard let regex = try? NSRegularExpression(pattern: #"<h3(?![^>]*\bclass\s*=)[^>]*>([\s\S]*?)</h3>"#, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(scope.startIndex..<scope.endIndex, in: scope)
        guard let match = regex.firstMatch(in: scope, range: nsRange),
              let innerRange = Range(match.range(at: 1), in: scope) else { return nil }
        let text = plainText(fromHTML: String(scope[innerRange])).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func actionsFromConfirmModal(html: String, finalURL: String) -> [LibraryActionItem] {
        let unescaped = unescapeEntities(html)
        var result: [LibraryActionItem] = []
        let pattern = #"showConfirmModal\s*\(\s*['"][^'"]*['"]\s*,\s*['"](\w+)['"]\s*,\s*['"](\d+)['"]\s*\)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(unescaped.startIndex..<unescaped.endIndex, in: unescaped)
            for match in regex.matches(in: unescaped, range: range) {
                guard let actionRange = Range(match.range(at: 1), in: unescaped),
                      let idRange = Range(match.range(at: 2), in: unescaped) else { continue }
                let action = String(unescaped[actionRange])
                let reserveId = String(unescaped[idRange])
                guard let label = labelOfAction(action),
                      let url = buildActionURL(action: action, reserveId: reserveId) else { continue }
                if !result.contains(where: { $0.label == label }) {
                    result.append(LibraryActionItem(label: label, url: url))
                }
            }
        }
        if result.isEmpty,
           let regex = try? NSRegularExpression(pattern: #"[?&]ri=(\d+)"#),
           let match = regex.firstMatch(in: finalURL, range: NSRange(finalURL.startIndex..<finalURL.endIndex, in: finalURL)),
           let idRange = Range(match.range(at: 1), in: finalURL),
           let cancelURL = buildActionURL(action: "cancel", reserveId: String(finalURL[idRange])) {
            result.append(LibraryActionItem(label: "取消预约", url: cancelURL))
        }
        return result
    }

    private static func parseActionsFromHTML(html: String) -> [LibraryActionItem] {
        var result: [LibraryActionItem] = []
        let unescaped = unescapeEntities(html)
        let pattern = #"['"](/my/\?(?:cancel|firstruguan|midleave|midreturn)=1&ri=)\s*['"]?\s*\+?\s*['"]?(\d+)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(unescaped.startIndex..<unescaped.endIndex, in: unescaped)
            for match in regex.matches(in: unescaped, range: range) {
                guard let pathRange = Range(match.range(at: 1), in: unescaped),
                      let idRange = Range(match.range(at: 2), in: unescaped) else { continue }
                let fullURL = "\(baseURL)\(unescaped[pathRange])\(unescaped[idRange])"
                if let label = labelOfActionURL(fullURL), !result.contains(where: { $0.label == label }) {
                    result.append(LibraryActionItem(label: label, url: fullURL))
                }
            }
        }
        return result
    }

    private static func parseActiveBookingFallback(
        html: String,
        bodyText: String,
        finalURL: String,
        knownAreaNames: Set<String>
    ) -> LibraryMyBooking? {
        let actions = actionsFromConfirmModal(html: html, finalURL: finalURL).isEmpty
            ? parseActionsFromHTML(html: html)
            : actionsFromConfirmModal(html: html, finalURL: finalURL)

        guard let statusRegex = try? NSRegularExpression(pattern: #"预约状态[:：]\s*(\S+)"#) else { return nil }
        let nsRange = NSRange(bodyText.startIndex..<bodyText.endIndex, in: bodyText)
        let matches = statusRegex.matches(in: bodyText, range: nsRange)
        if matches.isEmpty {
            guard let seatId = regexMatches(#"(?:[A-Z]\d{2,4}|\b\d{3}\b)"#, in: bodyText).first else { return nil }
            let area = knownAreaNames.first { bodyText.contains($0) }
            return LibraryMyBooking(seatId: seatId, area: area, statusText: nil, actions: actions)
        }
        var blockStart = bodyText.startIndex
        for match in matches {
            guard let fullRange = Range(match.range, in: bodyText),
                  let statusRange = Range(match.range(at: 1), in: bodyText) else { continue }
            let status = String(bodyText[statusRange])
            let blockText = String(bodyText[blockStart..<fullRange.upperBound])
            blockStart = fullRange.upperBound
            if LibraryMyBooking.inactiveStatuses.contains(status) { continue }
            guard let seatId = regexMatches(#"(?:[A-Z]\d{2,4}|\b\d{3}\b)"#, in: blockText).last else { continue }
            let area = knownAreaNames.first { blockText.contains($0) }
            return LibraryMyBooking(seatId: seatId, area: area, statusText: status, actions: actions)
        }
        return nil
    }

    static func labelOfAction(_ action: String) -> String? {
        switch action {
        case "cancel": "取消预约"
        case "ruguan1": "入馆签到"
        case "leave", "midleave": "中途离开"
        case "return", "midreturn": "中途返回"
        default: nil
        }
    }

    static func buildActionURL(action: String, reserveId: String) -> String? {
        switch action {
        case "cancel": "\(baseURL)/my/?cancel=1&ri=\(reserveId)"
        case "ruguan1": "\(baseURL)/my/?firstruguan=1&ri=\(reserveId)"
        case "leave", "midleave": "\(baseURL)/my/?midleave=1&ri=\(reserveId)"
        case "return", "midreturn": "\(baseURL)/my/?midreturn=1&ri=\(reserveId)"
        default: nil
        }
    }

    static func labelOfActionURL(_ url: String) -> String? {
        if url.contains("cancel") { return "取消预约" }
        if url.contains("firstruguan") { return "入馆签到" }
        if url.contains("midleave") { return "中途离开" }
        if url.contains("midreturn") { return "中途返回" }
        return nil
    }

    static func actionVerdict(label: String?, after: LibraryMyBooking?, fetched: Bool) -> ActionVerdict {
        guard fetched, let label else { return .unknown }
        let active = after.flatMap { $0.isInactive ? nil : $0 }
        let actionLabels = Set(active?.actions.map(\.label) ?? [])
        switch label {
        case "取消预约":
            return active == nil ? .done : .notDone
        case "入馆签到":
            return (active == nil || actionLabels.contains("入馆签到")) ? .notDone : .done
        case "中途离开":
            if actionLabels.contains("中途返回") { return .done }
            if active == nil || actionLabels.contains("中途离开") { return .notDone }
            return .unknown
        case "中途返回":
            return (active == nil || actionLabels.contains("中途返回")) ? .notDone : .done
        default:
            return .unknown
        }
    }

    static func bookingFailureReason(_ html: String) -> String? {
        let alert = extractAlertText(html)
        if !alert.isEmpty { return alert }
        let body = plainText(fromHTML: html)
        if body.contains("30分钟") || body.contains("30 min") {
            return "30 分钟内不能重复预约（取消后 30 分钟内不可再次预约）"
        }
        if body.contains("已被预约") || body.contains("已被占") {
            return "该座位已被他人预约，已自动刷新座位状态"
        }
        if body.contains("已有预约") || body.contains("已预约") {
            return "您已有其他座位预约，如需更换请使用换座或先取消原预约"
        }
        if body.contains("不在预约时间") || body.contains("未开放") {
            return "当前不在预约开放时间"
        }
        if body.contains("维护") {
            return "图书馆座位系统维护中，请稍后再试"
        }
        return nil
    }

    static func extractAlertText(_ html: String) -> String {
        let strippedButtons = html.replacingOccurrences(
            of: #"<button\b[^>]*>[\s\S]*?</button>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        let alertClasses = ["alert", "error", "msg", "message", "warn", "notice", "tip"]
        var fragments: [String] = []
        for cls in alertClasses {
            if let div = extractFirstElementWithClass(strippedButtons, className: cls) {
                let text = plainText(fromHTML: div)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "×✕✗ \t\r\n"))
                if !text.isEmpty { fragments.append(text) }
            }
        }
        if fragments.isEmpty,
           let idMsg = extractElementInnerHTML(strippedButtons, tag: "[a-zA-Z0-9]+", attrName: "id", attrValue: "msg") {
            let text = plainText(fromHTML: idMsg).trimmingCharacters(in: CharacterSet(charactersIn: "×✕✗ \t\r\n"))
            if !text.isEmpty { fragments.append(text) }
        }
        return fragments.first ?? ""
    }

    static func parseSeatAvailability(_ html: String) -> LibrarySeatStatus? {
        guard html.contains("图书馆图书预约系统") else { return nil }
        guard html.contains("座位号") else { return .notFound }
        let cleaned = plainText(fromHTML: html).replacingOccurrences(of: "\u{00A0}", with: " ")
        guard let regex = try? NSRegularExpression(pattern: #"座位号：\S+\s+预约状态:\s*(\S+)"#),
              let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)),
              let statusRange = Range(match.range(at: 1), in: cleaned) else {
            return .notFound
        }
        return .known(String(cleaned[statusRange]))
    }

    static func pageTitleOrSummary(_ html: String) -> String {
        if let regex = try? NSRegularExpression(pattern: #"<title[^>]*>([\s\S]*?)</title>"#, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
           let range = Range(match.range(at: 1), in: html) {
            let title = plainText(fromHTML: String(html[range])).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return String(title.prefix(24)) }
        }
        let summary = plainText(fromHTML: html).trimmingCharacters(in: .whitespacesAndNewlines)
        return summary.isEmpty ? "空页面" : String(summary.prefix(24))
    }

    // MARK: - Low-level HTML Helpers

    private static func hasDivWithClass(_ html: String, className: String) -> Bool {
        let pattern = #"<div\b[^>]*\bclass\s*=\s*['"][^'"]*\b"# + NSRegularExpression.escapedPattern(for: className) + #"\b[^'"]*['"]"#
        return html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func extractFirstDivWithClass(_ html: String, className: String) -> String? {
        let openPattern = #"<div\b[^>]*\bclass\s*=\s*['"][^'"]*\b"# + NSRegularExpression.escapedPattern(for: className) + #"\b[^'"]*['"][^>]*>"#
        guard let openRange = html.range(of: openPattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        guard let tagRegex = try? NSRegularExpression(pattern: #"</?div\b[^>]*>"#, options: [.caseInsensitive]) else {
            return String(html[openRange.upperBound...])
        }
        let searchRange = NSRange(openRange.lowerBound..<html.endIndex, in: html)
        var depth = 0
        for match in tagRegex.matches(in: html, range: searchRange) {
            guard let r = Range(match.range, in: html) else { continue }
            let token = html[r].lowercased()
            if token.hasPrefix("</div") {
                depth -= 1
                if depth == 0 {
                    return String(html[openRange.upperBound..<r.lowerBound])
                }
            } else {
                depth += 1
            }
        }
        return String(html[openRange.upperBound...])
    }

    private static func extractFirstElementWithClass(_ html: String, className: String) -> String? {
        if let div = extractFirstDivWithClass(html, className: className) { return div }
        let pattern = #"<([a-zA-Z0-9]+)\b[^>]*\bclass\s*=\s*['"][^'"]*\b"#
            + NSRegularExpression.escapedPattern(for: className)
            + #"\b[^'"]*['"][^>]*>([\s\S]*?)</\1>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              let inner = Range(match.range(at: 2), in: html) else { return nil }
        return String(html[inner])
    }

    private static func extractElementInnerHTML(_ html: String, tag: String, attrName: String, attrValue: String) -> String? {
        let pattern = #"<("# + tag + #")\b[^>]*\b"#
            + NSRegularExpression.escapedPattern(for: attrName)
            + #"\s*=\s*['"]"# + NSRegularExpression.escapedPattern(for: attrValue) + #"['"][^>]*>([\s\S]*?)</\1>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              let inner = Range(match.range(at: 2), in: html) else { return nil }
        return String(html[inner])
    }

    private static func inputAttribute(
        in html: String,
        matchingAttr: String,
        matchingValue: String,
        targetAttr: String
    ) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"<input\b[^>]*>"#, options: [.caseInsensitive]) else { return nil }
        let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in regex.matches(in: html, range: nsRange) {
            guard let r = Range(match.range, in: html) else { continue }
            let tag = String(html[r])
            if attributeValue(matchingAttr, inTag: tag)?.caseInsensitiveCompare(matchingValue) == .orderedSame {
                return attributeValue(targetAttr, inTag: tag) ?? ""
            }
        }
        return nil
    }

    private static func attributeValue(_ name: String, inTag tag: String) -> String? {
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..<tag.endIndex, in: tag)) else { return nil }
        for group in 1...3 {
            if let r = Range(match.range(at: group), in: tag) {
                return unescapeEntities(String(tag[r]))
            }
        }
        return nil
    }

    static func plainText(fromHTML html: String) -> String {
        let withoutScripts = html
            .replacingOccurrences(of: #"<script\b[^>]*>[\s\S]*?</script>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<style\b[^>]*>[\s\S]*?</style>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let unescaped = unescapeEntities(withoutScripts)
        return unescaped.replacingOccurrences(of: #"[ \t\r\n]+"#, with: " ", options: .regularExpression)
    }

    static func unescapeEntities(_ text: String) -> String {
        var out = text
            .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}")
            .replacingOccurrences(of: "&#160;", with: "\u{00A0}")
            .replacingOccurrences(of: "&#xa0;", with: "\u{00A0}", options: .caseInsensitive)
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#34;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        if let numRegex = try? NSRegularExpression(pattern: #"&#(\d+);"#) {
            let matches = numRegex.matches(in: out, range: NSRange(out.startIndex..<out.endIndex, in: out)).reversed()
            for match in matches {
                if let full = Range(match.range, in: out),
                   let digits = Range(match.range(at: 1), in: out),
                   let code = UInt32(out[digits]),
                   let scalar = UnicodeScalar(code) {
                    out.replaceSubrange(full, with: String(Character(scalar)))
                }
            }
        }
        return out
    }

    private static func regexMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static func scalarDouble(_ any: Any) -> Double? {
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            return num.doubleValue
        }
        if let str = any as? String { return Double(str.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func scalarInt(_ any: Any) -> Int? {
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            return num.intValue
        }
        if let str = any as? String { return Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}
