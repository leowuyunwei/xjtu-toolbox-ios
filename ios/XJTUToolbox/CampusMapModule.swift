import CoreLocation
import Foundation
import MapKit
import SwiftUI
import UIKit

// MARK: - Offline 4-Campus Map Models (OSM © OpenStreetMap contributors, ODbL 1.0)

enum CampusPlaceKind: String, CaseIterable, Identifiable {
    case building
    case canteen
    case library
    case dorm
    case gate
    case sport
    case shop
    case landmark
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .building: return "教学楼"
        case .canteen: return "食堂"
        case .library: return "图书馆"
        case .dorm: return "宿舍"
        case .gate: return "校门"
        case .sport: return "运动场"
        case .shop: return "商店"
        case .landmark: return "景点"
        case .other: return "其他"
        }
    }

    var icon: String {
        switch self {
        case .building: return "building.2.fill"
        case .canteen: return "fork.knife"
        case .library: return "books.vertical.fill"
        case .dorm: return "bed.double.fill"
        case .gate: return "door.left.hand.open"
        case .sport: return "figure.run"
        case .shop: return "bag.fill"
        case .landmark: return "sparkles"
        case .other: return "mappin.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .building: return Color.campusBlue
        case .canteen: return Color.campusOrange
        case .library: return Color.campusPurple
        case .dorm: return Color.campusSage
        case .gate: return Color.campusGreen
        case .sport: return Color.campusTeal
        case .shop: return Color.campusPink
        case .landmark: return Color.campusWarm
        case .other: return Color.campusMuted
        }
    }
}

struct CampusPlace: Identifiable, Equatable {
    var id: String { "\(name)-\(lat)-\(lon)" }
    let name: String
    let kind: CampusPlaceKind
    let lat: Double
    let lon: Double
    let outline: String

    init(_ name: String, _ kind: CampusPlaceKind, _ lat: Double, _ lon: Double, _ outline: String = "") {
        self.name = name
        self.kind = kind
        self.lat = lat
        self.lon = lon
        self.outline = outline
    }
}

struct CampusMapRegion: Identifiable {
    var id: String { campus }
    let campus: String
    let minLat: Double
    let minLon: Double
    let maxLat: Double
    let maxLon: Double
    let boundary: [String]
    let places: [CampusPlace]
    let paths: [String]
}

enum CampusMaps {
    static let attribution = "地图数据 © OpenStreetMap 贡献者（ODbL）"
    private static let walkDetour = 1.3
    private static let walkMetersPerMin = 75.0

    private static let supplements: [String: [CampusPlace]] = [
        "雁塔校区": [
            CampusPlace("一附院科教楼", .building, 34.22206, 108.93377)
        ]
    ]

    private static let aliases: [String: String] = [
        "主楼A": "主楼A座", "主楼B": "主楼B座", "主楼C": "主楼C座", "主楼D": "主楼D座", "主楼E": "主楼E座",
        "中1": "中心一楼", "中2": "中心二楼", "中3": "中心三楼",
        "东1东": "东一楼", "东1西": "东一楼", "东1": "东一楼", "东2": "东二楼", "东3": "东三楼",
        "西2东": "西二楼", "西2西": "西二楼", "西2": "西二楼",
        "教1楼": "教一楼", "教2楼": "教二楼", "教一": "教一楼", "教二": "教二楼",
        "工程坊A区": "工程坊", "计教中心": "计算机教学实验中心",
        "图书馆": "钱学森图书馆", "钱图": "钱学森图书馆",
        "外文楼A": "外国语学院", "外文楼B": "外国语学院", "外文楼": "外国语学院",
        "创新港图书馆": "创新港图书资料中心"
    ]

    private static let campusAliases: [String: [String: String]] = [
        "创新港校区": [
            "1号巨构": "敏行楼", "2号巨构": "力行楼", "3号巨构": "躬行楼", "4号巨构": "泓理楼",
            "5号巨构": "涵英楼", "20号巨构": "泓德楼",
            "图书馆": "创新港图书资料中心", "工程博物馆": "高等工程教育博物馆"
        ]
    ]

    static let all: [CampusMapRegion] = generatedRegions.map { region in
        guard let extra = supplements[region.campus] else { return region }
        return CampusMapRegion(
            campus: region.campus,
            minLat: region.minLat,
            minLon: region.minLon,
            maxLat: region.maxLat,
            maxLon: region.maxLon,
            boundary: region.boundary,
            places: region.places + extra,
            paths: region.paths
        )
    }

    static func of(_ campus: String) -> CampusMapRegion? {
        all.first { region in
            let core = region.campus.replacingOccurrences(of: "校区", with: "")
            return campus.contains(core)
        }
    }

    static func buildingOf(_ location: String) -> String {
        let trimmed = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let part = trimmed
            .split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let part2 = part
            .split(separator: "－", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? part
        let cleaned = part2.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? trimmed : cleaned
    }

    static func find(query: String, campus: String? = nil) -> (region: CampusMapRegion, place: CampusPlace)? {
        let q = buildingOf(query)
        guard !q.isEmpty else { return nil }
        let regions: [CampusMapRegion]
        if let campus, let matched = of(campus) {
            regions = [matched]
        } else {
            regions = all
        }
        for pass in 0...2 {
            for region in regions {
                let target = campusAliases[region.campus]?[q] ?? aliases[q] ?? q
                let lowerTarget = target.lowercased()
                let hit = region.places.first { p in
                    let lowerName = p.name.lowercased()
                    switch pass {
                    case 0:
                        return lowerName == lowerTarget
                    case 1:
                        let lastWord = lowerName.split(separator: " ").last.map(String.init) ?? lowerName
                        return lowerName.hasSuffix(lowerTarget) || lastWord == lowerTarget
                    default:
                        return target.count >= 2 && (lowerName.contains(lowerTarget) || lowerTarget.contains(lowerName))
                    }
                }
                if let hit {
                    return (region, hit)
                }
            }
        }
        return nil
    }

    static func distanceMeters(_ a: CampusPlace, _ b: CampusPlace) -> Double {
        distanceMeters(lat1: a.lat, lon1: a.lon, lat2: b.lat, lon2: b.lon)
    }

    static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let dLat = (lat1 - lat2) * 111_320.0
        let avgLatRad = (lat1 + lat2) / 2.0 * Double.pi / 180.0
        let dLon = (lon1 - lon2) * 111_320.0 * cos(avgLatRad)
        return sqrt(dLat * dLat + dLon * dLon)
    }

    struct CampusLocationMatch: Equatable {
        let campus: String
        let nearestPlace: CampusPlace?
        let distanceMeters: Double
    }

    static func locate(lat: Double, lon: Double, pad: Double = 0.003) -> CampusLocationMatch? {
        for region in all {
            if lat >= region.minLat - pad && lat <= region.maxLat + pad
                && lon >= region.minLon - pad && lon <= region.maxLon + pad {
                let preferredKinds: Set<CampusPlaceKind> = [.building, .library, .canteen, .dorm, .gate]
                let candidates = region.places.filter { preferredKinds.contains($0.kind) }
                let pool = candidates.isEmpty ? region.places : candidates
                var best: (place: CampusPlace, dist: Double)?
                for place in pool {
                    let dist = distanceMeters(lat1: lat, lon1: lon, lat2: place.lat, lon2: place.lon)
                    if let cur = best {
                        if dist < cur.dist { best = (place, dist) }
                    } else {
                        best = (place, dist)
                    }
                }
                return CampusLocationMatch(
                    campus: region.campus,
                    nearestPlace: best?.place,
                    distanceMeters: best?.dist ?? 0
                )
            }
        }
        return nil
    }

    static func nearestCampusDistance(lat: Double, lon: Double) -> (campus: String, distanceMeters: Double)? {
        var best: (campus: String, dist: Double)?
        for region in all {
            let midLat = (region.minLat + region.maxLat) / 2.0
            let midLon = (region.minLon + region.maxLon) / 2.0
            let dist = distanceMeters(lat1: lat, lon1: lon, lat2: midLat, lon2: midLon)
            if let cur = best {
                if dist < cur.dist { best = (region.campus, dist) }
            } else {
                best = (region.campus, dist)
            }
        }
        guard let best else { return nil }
        return (best.campus, best.dist)
    }

    static func walkMinutes(_ a: CampusPlace, _ b: CampusPlace) -> Int {
        max(1, Int((distanceMeters(a, b) * walkDetour / walkMetersPerMin).rounded()))
    }

    static func nearest(
        from: CampusPlace,
        in region: CampusMapRegion,
        kind: CampusPlaceKind,
        count: Int = 3
    ) -> [(place: CampusPlace, minutes: Int)] {
        region.places
            .filter { $0.kind == kind && $0.id != from.id }
            .map { (place: $0, minutes: walkMinutes(from, $0)) }
            .sorted { $0.minutes < $1.minutes }
            .prefix(count)
            .map { $0 }
    }

    static func bearing(from a: CampusPlace, to b: CampusPlace) -> String {
        let dy = b.lat - a.lat
        let dx = (b.lon - a.lon) * cos(a.lat * Double.pi / 180.0)
        let angle = atan2(dy, dx) * 180.0 / Double.pi
        if angle >= 157.5 || angle < -157.5 { return "西" }
        if angle >= 112.5 { return "西北" }
        if angle >= 67.5 { return "北" }
        if angle >= 22.5 { return "东北" }
        if angle >= -22.5 { return "东" }
        if angle >= -67.5 { return "东南" }
        if angle >= -112.5 { return "南" }
        return "西南"
    }

    static func decodePolyline(_ encoded: String) -> [(lat: Double, lon: Double)] {
        guard !encoded.isEmpty else { return [] }
        let bytes = Array(encoded.utf8)
        var out: [(lat: Double, lon: Double)] = []
        var i = 0
        var lat = 0
        var lon = 0

        func nextValue() -> Int {
            var shift = 0
            var result = 0
            while i < bytes.count {
                let b = Int(bytes[i]) - 63
                i += 1
                result |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20 { break }
            }
            return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
        }

        while i < bytes.count {
            lat += nextValue()
            guard i <= bytes.count else { break }
            lon += nextValue()
            out.append((lat: Double(lat) / 1e5, lon: Double(lon) / 1e5))
        }
        return out
    }

    private static let generatedRegions: [CampusMapRegion] = [
    CampusMapRegion(
        campus: "兴庆校区",
        minLat: 34.24225, minLon: 108.97480, maxLat: 34.25239, maxLon: 108.98715,
        boundary: ["ej_pEszdxS@aUjG?tCtImEBChJqEA", "k|`pEsccxSAes@lw@HlArDAjPY??hD?LR?FT@dUaG@QHgq@C"],
        places: [
            CampusPlace("思源活动中心", .building, 34.24436, 108.97890, "_l_pE_{cxS@gDfC@?dDiC?"),
            CampusPlace("主楼E座", .building, 34.24619, 108.97894, "uv_pEc|cxS?uAbAA?vAcA?"),
            CampusPlace("主楼B座", .building, 34.24665, 108.97858, "yy_pEwycxS@mAtA??lAwA?"),
            CampusPlace("主楼A座", .building, 34.24665, 108.97928, "yy_pEy~cxS@kAvA?AjAwA?"),
            CampusPlace("主楼C座", .building, 34.24572, 108.97868, "it_pEe|cxSP?HJR@LKDK^??^U??p@mA@?iA"),
            CampusPlace("主楼D座", .building, 34.24572, 108.97926, "it_pE{~cxSNAHOLCLBDDDH@H`@??m@U?@e@qA??jA"),
            CampusPlace("钱学森图书馆", .library, 34.24857, 108.97896, "_i`pE{ycxS@qFZ??Mj@??X]?A~Af@A?[X??\\`@?@}@f@i@Al@S^?XV@@[V]N@?n@HK@UR??lBS??UKI?v@O?Ya@?]Y?@XT\\?n@i@k@?{@a@??\\W@A_@g@?@tA^??^m@??O]@"),
            CampusPlace("电子与信息学部", .building, 34.25197, 108.97651, "wz`pEwocxS@eAPWH??xAL??HJ??p@YZ?ZRAFL?vBY??oB]?@{@^c@?YY@IK"),
            CampusPlace("中心三楼", .building, 34.25153, 108.97775, "ay`pEatcxS\\A?mBnA?@lB\\@@wCoC??vC"),
            CampusPlace("中心一楼", .building, 34.25142, 108.97895, "kw`pEmycxS?uBM??e@L??yBb@@?`Cr@??Rs@??|Bc@?"),
            CampusPlace("中心二楼", .building, 34.25153, 108.98014, "_y`pEsbdxShC??sCW?CnBoA@AoB[??pC"),
            CampusPlace("理学院 数学与统计学院", .building, 34.25104, 108.97890, "mt`pEuzcxS^??aE]?A`E"),
            CampusPlace("东二楼", .building, 34.25098, 108.98184, "{u`pE{hdxS?wAX??t@pA?@kJoA?@g@lB?AvLkCA"),
            CampusPlace("西二楼", .building, 34.25095, 108.97617, "iu`pEsqcxS?[~BA@zLeC??g@hB??cDaA??`Ae@?AwDh@?@nA|@??kDeB?"),
            CampusPlace("东一楼", .building, 34.25179, 108.98174, "a{`pEshdxS~B??e@aB??cD`A??rAf@A@kEi@??pAaA?AiD~A?@c@{B?A~L"),
            CampusPlace("东三楼", .building, 34.25008, 108.98178, "em`pEckdxS\\??}E[?A|@u@?@wCt@??a@kA?C`L|A@?_@eAA?kDt@@?`C"),
            CampusPlace("康桥苑", .canteen, 34.24655, 108.98096, "yy_pEqhdxS?uBvC??tBwC?"),
            CampusPlace("彭康楼", .building, 34.24657, 108.97774, "uy_pEgscxSd@?@iB~AA?k@iCB@rC"),
            CampusPlace("逸夫科学馆", .building, 34.24776, 108.98009, "kb`pE{bdxSHQt@?HKb@A?Z\\_@j@@R^?gC}A??tA[??}@OTs@@ML?jA"),
            CampusPlace("信息与网络中心", .building, 34.24864, 108.97999, "ef`pEwbdxSpA??w@q@A?S_@??lA"),
            CampusPlace("教一楼", .building, 34.24868, 108.98026, "od`pEwddxS`@@?mAI??EgC??hC^??qBnA??x@"),
            CampusPlace("教二楼", .building, 34.24880, 108.97777, "ag`pE_ucxSJ??Sx@??wA`@?AxAF??f@oCA?_Cb@@AhB"),
            CampusPlace("逸夫工程馆", .building, 34.24805, 108.97781, "sb`pEgtcxSbA??a@i@??Yl@??c@k@??Il@??YiA??bC"),
            CampusPlace("工程坊", .building, 34.24755, 108.97662, "q_`pEklcxSR??QP??Zb@@?eA_@??iAK??Sj@?An@x@??iAqBAAp@M??`C"),
            CampusPlace("东田径场", .sport, 34.24812, 108.98142, "ye`pEyhdxS?aGzIAAbGyI?"),
            CampusPlace("东南足球场", .sport, 34.24471, 108.98022, "_o_pEqcdxS?mElE??nEmEA"),
            CampusPlace("网球场", .sport, 34.24465, 108.98117, "yl_pEkjdxS?iAz@??hA{@?"),
            CampusPlace("管理学院", .building, 34.24313, 108.97680, "ad_pEqkcxSv@??_@F?Gk@?uADQ?UF??eAM@?HK??l@m@?@tE"),
            CampusPlace("外国语学院", .building, 34.24330, 108.97544, "qd_pEkecxSfA??kDgA??jD"),
            CampusPlace("青年之家", .dorm, 34.24383, 108.97665, "ch_pEgncxS?eAfB??dAgB?"),
            CampusPlace("西篮球场", .sport, 34.24569, 108.97570, "gu_pE}dcxSpD@?iEoDAAhE"),
            CampusPlace("排球场", .sport, 34.24515, 108.97544, "uo_pEsdcxS?qEt@??pEu@?"),
            CampusPlace("西足球场", .sport, 34.24479, 108.97557, "_n_pEsdcxS|B?@qE_C??pE"),
            CampusPlace("篮球场", .sport, 34.24469, 108.97489, "{m_pEuccxS@]vB??\\yB?"),
            CampusPlace("南草坪", .landmark, 34.24386, 108.97777, "ai_pEaqcxSDiHd@@tAANCCjHmC@"),
            CampusPlace("西花园", .landmark, 34.25012, 108.97781, "yr`pEascxS?wD`HCAxD_H@"),
            CampusPlace("东花园", .landmark, 34.25008, 108.97997, "yr`pEgbdxS?oDbHAArDsB@mDC"),
            CampusPlace("四大发明广场", .other, 34.24775, 108.97895, "k_`pE{xcxS?cCG??IGAGJG?GCAEE??IDAFID?D@DFF??MF??k@FUAcAdB?AnHiBA"),
            CampusPlace("彭康书院 东18 19 20舍", .dorm, 34.24349, 108.98191, "ef_pE_ndxSbB??aC[??zAm@??kAY??pB"),
            CampusPlace("彭康书院 东17舍", .dorm, 34.24369, 108.98263, "of_pEordxSX??qCY??pC"),
            CampusPlace("南洋书院 东7舍", .dorm, 34.24524, 108.98019, "cp_pEmcdxS?mCZ??lC[?"),
            CampusPlace("南洋书院 东8舍", .dorm, 34.24524, 108.98099, "ap_pEohdxS?eCX??dCY?"),
            CampusPlace("南洋书院 东9舍", .dorm, 34.24523, 108.98187, "ap_pEandxS\\@@eC]?AbC"),
            CampusPlace("励志书院 东6舍", .dorm, 34.24584, 108.98096, "{s_pEmhdxS?{B\\??zB]?"),
            CampusPlace("崇实书院 西16舍", .dorm, 34.24473, 108.97666, "_m_pEgmcxSAuCf@??tCe@?"),
            CampusPlace("崇实书院 西17舍", .dorm, 34.24438, 108.97666, "yj_pEemcxS?yCb@??xCc@?"),
            CampusPlace("仲英书院 东3舍", .dorm, 34.24648, 108.98171, "gx_pEindxSA[|@A?\\{@?"),
            CampusPlace("仲英书院 东2舍", .dorm, 34.24677, 108.98192, "uy_pEkndxS?eC^?AfC]A"),
            CampusPlace("仲英书院 东1舍", .dorm, 34.24647, 108.98228, "ex_pE{qdxS~@??_@_A??^"),
            CampusPlace("仲英书院 东21舍", .dorm, 34.24617, 108.98194, "{u_pEkndxS?kCX??jCY?"),
            CampusPlace("梧桐苑", .canteen, 34.24642, 108.97649, "cx_pEykcxS?uDnA??tDoA?"),
            CampusPlace("西13舍", .dorm, 34.24579, 108.97655, "os_pEmmcxSX??oAY??nA"),
            CampusPlace("西1舍", .dorm, 34.24579, 108.97774, "os_pEktcxSV?@uBYA?vB"),
            CampusPlace("西5舍", .dorm, 34.24461, 108.97774, "gl_pEitcxS?_Cb@?A~Ba@?"),
            CampusPlace("西6舍", .dorm, 34.24430, 108.97774, "gj_pEgtcxSZ?@_C]A?`C"),
            CampusPlace("西4舍", .dorm, 34.24494, 108.97774, "in_pEitcxS`@??}Ba@??|B"),
            CampusPlace("西3舍", .dorm, 34.24526, 108.97773, "gp_pEitcxSZ??yB[??xB"),
            CampusPlace("西2舍", .dorm, 34.24552, 108.97773, "wq_pEgtcxST?@{BW??zB"),
            CampusPlace("西14舍", .dorm, 34.24543, 108.97667, "iq_pEgmcxS\\@@}C]?AzC"),
            CampusPlace("西15舍", .dorm, 34.24506, 108.97668, "}n_pEimcxSZ??{C[??zC"),
            CampusPlace("青年教师公寓1#", .dorm, 34.24582, 108.98022, "ys_pEycdxS^??}B]AA~B"),
            CampusPlace("励志书院 东26舍", .dorm, 34.24553, 108.98019, "_r_pEqcdxS`@??aC_@?A`C"),
            CampusPlace("温泉浴室", .building, 34.24558, 108.98248, "wr_pEasdxSP?BET?BFN??y@_AA?x@"),
            CampusPlace("校医院", .building, 34.24602, 108.98271, "gv_pEosdxSX??c@v@??b@T??{@K??S}@??k@]??zB"),
            CampusPlace("南二楼", .building, 34.24599, 108.98299, "gu_pEcvdxS~@??k@}@AAl@"),
            CampusPlace("东14舍", .dorm, 34.24422, 108.98256, "ui_pEaqdxS@{BB?KQLQNNMPL??|BW?"),
            CampusPlace("东13舍", .dorm, 34.24445, 108.98190, "ck_pEmndxSX??qBY??pB"),
            CampusPlace("东15舍", .dorm, 34.24398, 108.98188, "ch_pEmndxST??iBU??hB"),
            CampusPlace("东16舍", .dorm, 34.24397, 108.98268, "ch_pEgsdxSV??yBW??xB"),
            CampusPlace("东10舍", .dorm, 34.24495, 108.98188, "gn_pEindxS?uBX??vBYA"),
            CampusPlace("东11舍", .dorm, 34.24492, 108.98264, "gn_pEgsdxSX??sBW?ArB"),
            CampusPlace("东12舍", .dorm, 34.24473, 108.98256, "sl_pEaqdxST?@{BM?JQOQMPJLADAPY@?LX@?tA"),
            CampusPlace("体育部", .sport, 34.24798, 108.98234, "uc`pEyqdxS?[`@??g@hCA?l@X??TeE@"),
            CampusPlace("大学生文体教育中心", .building, 34.24742, 108.97560, "e``pEaecxS|C??wB_A??_Az@??GyCA?`E"),
            CampusPlace("西12舍", .dorm, 34.24677, 108.97602, "uy_pEsicxS\\??yB]@?vB"),
            CampusPlace("西11舍", .dorm, 34.24677, 108.97677, "uy_pEgncxSZ??}B[@?zB"),
            CampusPlace("西7 8 9 10舍", .dorm, 34.24324, 108.97780, "ad_pEwrcxSV?Ao@J?A_AJ?Au@P?AcAU??n@Q@@hAI?@z@M?@p@"),
            CampusPlace("青年教师公寓3#", .dorm, 34.24319, 108.98013, "}b_pEcadxSX??u@I?@gAG??kAM?@e@Y??^J@?rAJ??bAD?At@"),
            CampusPlace("材料学院 强度楼", .building, 34.25024, 108.97652, "uo`pE{kcxSn@??oAQ??x@IA?gC\\??s@}@?@~DH??R"),
            CampusPlace("出版大厦", .building, 34.24668, 108.98277, "yy_pEetdxStA??yAuA??xA"),
            CampusPlace("北二楼", .building, 34.24818, 108.98271, "}c`pEosdxSCMBICI?m@~A?As@hC??bBoEBAZG@IA"),
            CampusPlace("启光大厦", .building, 34.24719, 108.98284, "w|_pE{tdxS~@@@iA_A?AfA"),
            CampusPlace("北三楼", .building, 34.24849, 108.98284, "ge`pEetdxSV?@oAbBC?Y{B@AjB"),
            CampusPlace("旭邦大厦", .building, 34.24894, 108.98286, "gh`pEmvdxSh@??x@t@@@_BaB??b@"),
            CampusPlace("能源馆", .building, 34.24961, 108.98262, "sk`pEwqdxStA??yDcBA?\\X??|BM@@\\"),
            CampusPlace("电脑城", .other, 34.25077, 108.98301, "iu`pEqvdxSP??KzC??JbB@?e@qG??b@"),
            CampusPlace("多相流国家重点实验室", .building, 34.24958, 108.98094, "wk`pEshdxSfA??cBgA??bB"),
            CampusPlace("西迁纪念馆", .building, 34.24903, 108.98089, "oh`pEyhdxSX??a@Z??^R??aAiA??bA"),
            CampusPlace("气动实验室", .building, 34.24904, 108.98169, "oh`pEmmdxSfA??mBgA??lB"),
            CampusPlace("电力中心 校卫队", .building, 34.24905, 108.98129, "_h`pEgkdxSF??OJ@@NL?A]K??OL?AYq@??X^??NO??Z"),
            CampusPlace("电气绝缘楼", .dorm, 34.25213, 108.97511, "i{`pE}ccxSd@??uBe@@?rB"),
            CampusPlace("风雨操场", .sport, 34.24912, 108.97648, "oi`pEwlcxS\\??XlBA?{DkC??bD"),
            CampusPlace("低温实验室", .building, 34.24774, 108.97766, "{_`pEetcxSd@?@_Bg@@?|A"),
            CampusPlace("唐仲英艺术庭院", .building, 34.24824, 108.97670, "{a`pE_lcxSZ??{DaB??`@dA??xC"),
            CampusPlace("焊接楼", .building, 34.24809, 108.97540, "}a`pE}dcxS^??wD_@??vD"),
            CampusPlace("化学楼", .building, 34.24847, 108.97554, "}d`pEmfcxSnA??cCoA??bC"),
            CampusPlace("锅炉房", .other, 34.25028, 108.97532, "cp`pEaecxSlA??cAy@A?q@S??vB"),
            CampusPlace("东区水房 锅炉房", .other, 34.24499, 108.98117, "{n_pEmjdxSv@??eAw@??dA"),
            CampusPlace("西区水房", .other, 34.24626, 108.97732, "mv_pE{rcxSX??[Y??Z"),
            CampusPlace("饮食中心面屋", .canteen, 34.24652, 108.97731, "gx_pE}rcxSf@@?Wg@??T"),
            CampusPlace("教二100", .building, 34.24879, 108.97801, "of`pE_wcxSj@@?o@i@?Al@"),
            CampusPlace("中三1300", .building, 34.25151, 108.97771, "qw`pEktcxSh@?GqAUA?TK|@"),
            CampusPlace("中二1200", .building, 34.25153, 108.98015, "mw`pEkddxS\\??k@[?Aj@"),
            CampusPlace("软件学院北小楼", .building, 34.25230, 108.97806, "m|`pEkvcxSh@??sAi@??rA"),
            CampusPlace("邮局", .building, 34.25229, 108.97938, "a|`pEm~cxSH??aAF??w@S?@xB"),
            CampusPlace("招生办公室", .building, 34.25233, 108.97989, "m|`pEgbdxS\\??uA]??tA"),
            CampusPlace("体育教室", .sport, 34.24600, 108.97613, "yt_pEkkcxSX@?g@Y??d@"),
            CampusPlace("国防教育中心", .building, 34.24577, 108.97614, "ks_pEkkcxSV?@e@Y??d@"),
            CampusPlace("团委", .building, 34.24364, 108.97627, "gf_pEskcxSh@?@sAk@??rA"),
            CampusPlace("高电压教研室（北楼）", .building, 34.24913, 108.98246, "uh`pEyqdxSV??m@V??uAm@?AbC"),
            CampusPlace("仲英楼", .building, 34.24943, 108.97539, "}l`pEwhcxSnF??zBoF??{B"),
            CampusPlace("研究生宿舍", .dorm, 34.24644, 108.97533, "mu_pEmhcxS@~BsC?@_CnC?"),
            CampusPlace("软件学院西小楼", .building, 34.25174, 108.97701, "ky`pEkqcxSj@??h@XA?kAeA??b@"),
            CampusPlace("西迁博物馆", .building, 34.24381, 108.97976, "eh_pE_bdxS?i@lB@?h@mBA"),
            CampusPlace("数学教学实验中心", .building, 34.25129, 108.97916, "{u`pEe~cxS\\?@i@W??TG??R"),
            CampusPlace("高电压教研室（南楼）", .building, 34.24889, 108.98248, "{f`pEstdxS?xAT??yAU?"),
            CampusPlace("励志书院 东23舍", .dorm, 34.24527, 108.98265, "gp_pEurdxS?uBX?AtBW?"),
            CampusPlace("励志书院 东22舍", .dorm, 34.24545, 108.98300, "_p_pEkvdxS?_@cB??\\bB@"),
            CampusPlace("东5号楼B座", .building, 34.24566, 108.98167, "kq_pE}mdxS?a@cA??`@bA?"),
            CampusPlace("东5号楼A座", .building, 34.24583, 108.98196, "cs_pE_odxS@uBY?AtBX?"),
            CampusPlace("文治书院 西18舍", .dorm, 34.24415, 108.97528, "ki_pEwdcxS@mC\\?AlC]?"),
            CampusPlace("文治书院 西19舍", .dorm, 34.24396, 108.97578, "ii_pEeicxS?UL??MrA??LJ??TmB?"),
            CampusPlace("文治书院 西20舍", .dorm, 34.24376, 108.97529, "}f_pEydcxS@kC^?AjC_@?"),
            CampusPlace("动模楼", .building, 34.25109, 108.98251, "}t`pE{rdxS?}@p@??|@q@?"),
            CampusPlace("东南门", .gate, 34.24694, 108.98314, ""),
            CampusPlace("西北门", .gate, 34.25050, 108.97494, ""),
            CampusPlace("北门", .gate, 34.25231, 108.97895, ""),
            CampusPlace("华润万家", .shop, 34.24626, 108.98117, ""),
            CampusPlace("梧桐商城", .shop, 34.24722, 108.97707, ""),
            CampusPlace("南门", .gate, 34.24311, 108.97879, ""),
            CampusPlace("东北门", .gate, 34.25150, 108.98303, ""),
            CampusPlace("西南门", .gate, 34.24697, 108.97480, ""),
            CampusPlace("电机实验室", .building, 34.25171, 108.98185, ""),
            CampusPlace("钟兆琳实验室", .building, 34.25159, 108.98219, ""),
            CampusPlace("研究生电气技术创新实验室", .building, 34.25159, 108.98140, ""),
            CampusPlace("陕西省智能电器及CAD工程研究中心", .building, 34.25156, 108.98085, ""),
            CampusPlace("计算机教学实验中心", .building, 34.24727, 108.97688, ""),
            CampusPlace("航天航空学院", .building, 34.24903, 108.98047, ""),
            CampusPlace("档案馆", .library, 34.24915, 108.97952, ""),
            CampusPlace("能源与动力工程学院", .building, 34.24761, 108.98278, "")
        ],
        paths: [
            "oz_pE}gdxSg_@D", "qz_pEobcxS@eY", "gv`pEshcxSmA??VsA?AqHRs@", "sl_pEw`dxS?_A",
            "sl_pEizcxS?j@", "wz`pEascxS?uS", "yr`pEascxS?uS", "yr`pEgbdxS`H@",
            "yi`pEcscxSAbI", "yr`pEyxcxS`HC", "wz`pEebdxS|FA", "od_pEozcxSCjNgC?Eg@",
            "ai_pEaqcxSlCA", "}t_pE{xcxSA~JbFBLLjCA", "wz`pE_ycxS|FD", "qd_pEk`dxS?wK",
            "mz_pEuqdxSuMB?vH", "mt_pEubdxS?wH", "ic_pE__dxSGeB", "sf_pEyvdxS@tH",
            "{v`pEm{dxS?jF", "op_pEcmdxS?bI", "qz_pEurcxSvIC`@MvDA", "cr_pE{xcxSApDlB@",
            "{v`pEatdxSJh@A~I", "mp`pEovdxSEtM", "oh_pEcmdxS@yC", "op_pEchdxS}B@",
            "i``pEgkcxS@}F", "gv`pEydcxS@iM", "qp`pEikcxS~T@", "sp`pEkdcxS?uM",
            "wd`pEgkcxS?}F", "q``pEibdxS`EA", "ub`pEyxcxSdG?", "wi`pEebdxSxEA",
            "oz_pE}gdxS`EC", "wi`pE}xcxS`FBhA{A@uBWa@}@?BmF", "ac`pEyxcxSCrD", "qz_pEmxcxSrPE",
            "oz_pEsbdxSzLC", "qr_pEubdxS?kI", "qd_pEqadxSaGB", "qm_pEekcxSBaG",
            "ik_pEklcxS?{E", "{o_pEylcxS@_E", "uo_pEekcxSkA?@qF", "sl_pEwbdxS?I{LD",
            "_c_pE_~cxSI_@Y]a@WmFAAbC", "_d_pEeydxS?aTf@A", "_n`pEikcxS@yF", "wn_pEgscxS?uD",
            "wn_pEgscxSRUnB??wC", "ul_pE}scxS@_D", "sd_pEckcxSnA??`E_B?@_E", "_u_pE{lcxS?p@oB?BkF",
            "qz_pEymcxSjAA", "ad`pEsqdxS@m@\\A@a@tD??nA", "ci`pEqqdxSuAA?mC", "cl`pEygdxS?}Ac@Ai@u@iC?",
            "yk`pEmtdxSi@@a@r@sC?", "qv`pEqldxStB@@gEuB?", "ov`pEoodxStB?", "wz`pEascxS|OA",
            "yi`pEcscxSBuS", "yi`pEcscxSfNC", "wz`pEw|cxSx@@PWMY}@?", "gv`pEshcxSbCB",
            "gv`pEaocxSbCC", "ux`pEshcxSGmFWAA}A", "kt`pEascxS?yD", "ot`pEgbdxS@oD",
            "wa`pE}ycxSs@cA", "ag_pEizcxS@mE", "ys_pE_sdxS?c@o@??`@", "kt_pE_sdxSaC?A|D",
            "av_pEamdxS@_E", "mx_pEmodxSjA?", "mx_pEuqdxSlA?", "mz_pE_sdxSV?",
            "sn_pEcmdxS@wH", "{r_pEavdxSjA??lB`B?", "mm_pEsrdxSL??v@j@@", "uk_pEcmdxS@oDp@@?lD",
            "{r_pE_sdxS?aB", "qc`pEu~cxSPw@", "ai_pEklcxSD_M", "sp`pEascxSeAwC",
            "yr`pEmbdxSdAkD", "sm`pEyzcxSATPBDUIGKB", "um`pEuzcxSm@g@", "yp`pEyxcxSbBi@",
            "}l`pEuzcxSf@g@", "{l`pEkzcxSv@l@", "km`pE}xcxS?_@", "km`pE}zcxS?_@",
            "wi`pE}{cxSaH?", "yr`pE__dxS`HA", "gm`pEgadxSOLLRLMKS", "yo`pEgbdxS`Al@",
            "{l`pE}`dxSbAe@", "}l`pEm`dxSh@j@", "km`pEgadxS?[", "km`pEa_dxS@c@",
            "co`pE__dxSn@i@", "ut`pE{xcxS@kH", "sl_pE}xcxS{LB", "oz_pEsbdxSBmT",
            "qd_pEcmdxSmNB", "mt_pEsmdxS@kDn@?LJ|@??nD", "_u_pE_mdxSmDA", "i}_pEetdxSzAA",
            "cs`pEascxSg@cBh@sA", "cs`pEgbdxSi@{Aj@sA", "ey`pEascxSq@}Ap@}A?zD", "wz`pE_vcxSp@?",
            "wz`pE_ycxSh@k@CSe@o@", "yx`pE{xcxS@_@M??U?UH?Am@", "wx`pE{ycxSH??m@M@", "my`pEqzcxSF?",
            "wx`pEszcxS??", "wx`pE{ycxS?Q", "ey`pEqzcxSH?", "yx`pEszcxS?S",
            "ux`pEqzcxSF?", "wz`pEy~cxSb@k@BUg@a@", "}x`pEg~cxSG}AJ?", "wx`pEe~cxS?s@",
            "ux`pEo`dxSECDB", "oy`pEo`dxSR?", "wx`pEy_dxS?S", "ux`pEq`dxSH?",
            "ey`pEebdxS@qDs@xAp@vA", "wz`pE}ddxSp@A", "cx`pEwgdxSVv@Z?\\w@", "yt_pE_cdxSuD}C",
            "gy_pE{bdxSrAeD", "am`pE}xcxS@b@LFBPSVUGVi@", "wi`pEoucxSwB?[^WFUa@W?AfA", "qp`pEiucxSp@m@N[@g@",
            "on`pEuwcxS`@H", "_o`pEwvcxSf@F", "qk`pEoucxS_@i@", "om`pEoucxS@W",
            "wn`pEitcxS?d@", "oo`pEmvcxSEUVC", "yo`pEiucxShAE", "wi`pEuddxSw@@a@l@e@EOD?^",
            "ok`pEsddxSOw@MCc@RSSS@?k@", "qm`pEicdxSBK", "ml`pEoddxS[B", "wm`pEkcdxSHI",
            "gn`pEecdxSg@IK[Ju@TK", "oo`pEafdxSSQEe@", "_p_pEwbdxS@Tv@tAH\\ApAKp@", "sl_pEgbdxSq@b@e@BMV_@R",
            "in_pEs_dxSBo@", "ul_pEs|cxSg@k@UHWA", "_i_pEqscxSb@G^Y^Eh@X", "}h_pEgxcxSh@X",
            "ug_pEizcxSLz@AZIBHfB", "{e_pEytcxSIiARgB", "ut`pEmzcxSz@?", "ut`pE}`dxSz@?",
            "{l`pEwcdxSPe@PA", "mm`pEucdxSPA", "mm`pEucdxSCeA", "ed`pEgbdxSD`@",
            "yc`pEyxcxS?g@", "e_`pEibdxS@sD", "qv`pE}kdxS{@AWY[C", "iw`pEwgdxSVe@",
            "}x`pEkldxSDZ`@f@b@V", "qv`pE}kdxSg@j@GV", "wv`pEesdxSaABc@T", "sn_pEondxSF?",
            "mh_pEkvdxS?lChC?", "er_pEgxcxSp@A?~C", "er_pEiscxSAP", "}_`pE{xcxSGx@",
            "g``pEescxS@{B", "_d`pEasdxSCeBzAA?bA", "cd_pEe}cxS^V", "ad_pEy}cxS\\S",
            "cc_pEebdxSM?IsBU]", "mm_pEercxSjC?", "_u_pEopcxS`@?", "od_pEqycxSNCTYHN",
            "ic_pEozcxSGe@", "cb_pEckcxSJaHc@B?p@u@A", "{h_pEckcxSS?AdE", "ig_pEckcxS?H",
            "uf_pEckcxS@uA", "ov`pEwrdxS?kBl@?", "yk`pEavdxSUKoBB_@K}BAGR", "cd_pE}qdxS?jAe@??aD",
            "ig_pEqwcxSb@Lr@[", "yx`pEs`dxS?q@", "_y`pEy_dxSR??k@M?", "ux`pEi{cxSAo@",
            "_g_pEe|cxSdA?Vc@C]SSeAA", "iq`pEeocxST?", "cr`pEeocxSX?", "iq`pEqhcxST@",
            "cr`pEohcxSXA", "qc`pEo|cxS?eA", "kc`pEa|cxSEM", "oz_pEi~cxS?iC",
            "oz_pEu|cxS?s@", "{w_pEmtcxS?k@", "sv_pEmtcxSg@?", "av_pEmtcxSQ?",
            "sv_pEurcxS?w@", "{w_pEyucxSx@??j@", "_t_pE_mdxSMSQRDNJ@LQ", "sm`pEikcxS?hAhG??gA",
            "ul_pEs|cxS@hAbGEj@}@", "cc_pEm|cxSBq@", "ay_pE_sdxSR?", "uy_pE_sdxSR?",
            "qf_pEw`dxS?Y", "gh_pEw`dxS?Y", "}i_pEw`dxS?W", "wk_pEw`dxS?W",
            "sl_pEuycxSu@@?Uq@}@]?", "in_pE}xcxS?U", "{p_pE}xcxS@kFQa@qDA", "sq_pEkadxSAk@",
            "es_pEkadxS?i@", "wt_pEubdxS?`GO??v@", "}v_pEubdxS?xH", "}v_pEkycxSt@?",
            "}v_pEi{cxSdA?", "}v_pEo_dxSdA?", "yp_pEg}cxSeA??Zw@?", "_s_pEg}cxS?[w@?",
            "yp_pEq~cxSX?RXAVUV", "}v_pEg|cxSqBA", "}v_pEu~cxSqB?", "wz`pEwgdxS[K?wL",
            "s{`pEchdxSe@B", "wy`pE}ldxSA_A", "cx`pE_ldxSA}A", "ex`pEepdxS?}A",
            "k``pEuqdxS@X", "se`pEsqdxS?V", "q``pE}gdxS?[", "}b`pEgbdxSjAA",
            "sm`pE_icxS@|CfGC?yC", "{i`pE_icxSBzC"
        ]
    ),
    CampusMapRegion(
        campus: "雁塔校区",
        minLat: 34.21620, minLon: 108.93001, maxLat: 34.21962, maxLon: 108.94103,
        boundary: ["shzoEue{wSfMD?`XaMZG_C@cU", "enzoEwh{wS|R@Ewf@cTBB`e@f@n@"],
        places: [
            CampusPlace("篮球场", .sport, 34.21759, 108.93282, "}dzoEe|zwS`D??kAcD?@jA"),
            CampusPlace("网球场", .sport, 34.21686, 108.93283, "w_zoEg|zwSlB?AkAkB??jA"),
            CampusPlace("卫法楼", .building, 34.21936, 108.93509, "knzoEei{wSAkDZ?BjD]?"),
            CampusPlace("医学部", .building, 34.21877, 108.93641, "{jzoEkp{wS?]I?@}CF??a@t@@?^a@??|Cb@?A\\u@?"),
            CampusPlace("3号学生公寓", .dorm, 34.21837, 108.93308, "qgzoEc}zwSWA@}BX@C|B"),
            CampusPlace("病理楼", .building, 34.21874, 108.93525, "mgzoE}m{wS_@??zBV??ZuB@CSB??IdA??{BQ??n@F??p@K??a@C??OU??q@U??vAC??BM??CK??wAB??]z@??Db@??FV??M^A?`@"),
            CampusPlace("教师公寓", .dorm, 34.21834, 108.93393, "kgzoEcb{wS[ABuBT??VD?C~A"),
            CampusPlace("学生宿舍-7号楼", .dorm, 34.21811, 108.93128, "ofzoEorzwS?mAX??lAY?"),
            CampusPlace("护理楼", .building, 34.21802, 108.93685, "ydzoEmv{wSI??x@I?SGAMJY?W?AKAAC@CV??GT??`@C?"),
            CampusPlace("公卫楼", .building, 34.21786, 108.93523, "cdzoE}m{wS?xBB??^cA??]h@?A{B_@??_@`BA?`@i@?"),
            CampusPlace("小康桥食堂", .canteen, 34.21761, 108.93354, "cbzoEya{wS?nAgA??cBD??IfA??\\E?"),
            CampusPlace("学生宿舍-1号楼", .dorm, 34.21758, 108.93395, "mazoEwc{wSqBA?a@pB@?`@"),
            CampusPlace("学生活动中心", .building, 34.21752, 108.93076, "uazoE_ozwS?AM??Pe@?AMGC?oADABKP??GR@?EXA?~@H??l@U?"),
            CampusPlace("第一附属医院外科学基本技能训练中心", .building, 34.21692, 108.93553, "}~yoEyl{wS?aAD??IJ??jAQ?"),
            CampusPlace("505体育馆", .sport, 34.21708, 108.93380, "_azoEs`{wS?wBV??Oj@??NV??vB{A?"),
            CampusPlace("启德书院", .dorm, 34.21631, 108.93334, "ozyoEu|zwS[??mDV??KD?AxD"),
            CampusPlace("SPF实验动物楼", .building, 34.21646, 108.93483, "izyoE{h{wS?FK??IE??GcBA?J[??kAN??n@pABFCT??KKC@I?e@T??pAJ??HE?"),
            CampusPlace("基础医学实验教学中心", .building, 34.21739, 108.93498, "ibzoEei{wS?sBp@??rBq@?")
        ],
        paths: [
            "oezoEyf{wS@fS~DB", "oezoEy~zwSlHA", "oezoEic{wS|B@", "mezoEqrzwS?vCf@A?uC",
            "a|yoE}{zwSj@@", "_|yoEo_{wS_A??R", "_|yoEsb{wSAtE", "sazoE}~zwS@iC",
            "oezoEqd{wSq@?@vDn@?", "_gzoEy~zwS?hAO?", "kpzoEcs{wS|A@?rBrE@BuGkEBIZA~B", "wfzoEek{wSAdB",
            "mgzoE{k{wSHPR@HIBYIMSAM^", "yfzoEko{wS?lA", "afzoEcl{wSZ?", "yfzoEko{wSrEA@uGqE@AqA",
            "qkzoEmo{wS?oG", "adzoEme{wS?_B"
        ]
    ),
    CampusMapRegion(
        campus: "曲江校区",
        minLat: 34.22261, minLon: 108.99364, maxLat: 34.22837, maxLon: 108.99846,
        boundary: ["cz{oEmdgxSkF|CyCmIpEiCl@bBrCaBk@aBnHcEnCrHzD{BzChIcLxGN^gEfC}CeJ"],
        places: [
            CampusPlace("曲江景园", .landmark, 34.22543, 108.99700, "a{{oEgqgxShAzCtAy@p@nBVOEMDEACTMLb@OHJXh@[cAqDj@]\\Mp@a@JDeAqCoHbE"),
            CampusPlace("西五楼", .building, 34.22744, 108.99614, "s~{oEmigxSGLIBKCGMC@?DSL^dAJGFNKHFNQHPb@g@XGMDCQc@C@ACGQBCQe@C@ISBCM_@EBUu@BAEOn@c@FNTMAEC@CIPKCGLIJX@ABD@ABFDA@B@?Tn@A@BFC@DH?H"),
            CampusPlace("西四楼", .building, 34.22653, 108.99641, "gz{oEukgxS@JCVIJMFJVg@Xs@mBjBiAZx@]R"),
            CampusPlace("西一楼", .building, 34.22569, 108.99598, "sr{oEe`gxSWu@A@IQBAo@mB]R?@C@W{@A@CEBA@@\\Qo@iBKFBDC@Oc@z@c@AGFEFPUL@@NIHTA@h@|A@AHPFEJ\\GDFNA@nAtDm@Z"),
            CampusPlace("西二楼", .building, 34.22506, 108.99706, "ip{oEolgxS@F]Rm@cBC?CI@CGQf@YDRALCFBFBAXv@JEHXGD"),
            CampusPlace("曲江校区研究生公寓", .dorm, 34.22481, 108.99742, "op{oE_pgxSOc@p@a@Nb@q@`@"),
            CampusPlace("西六楼", .building, 34.22463, 108.99686, "{n{oEwlgxSACKFWs@l@]Xv@a@T")
        ],
        paths: [
            "k|{oE{sfxSeIiU", "wa|oE}_gxSvEoC", "gy{oEykgxSpFmD", "e|{oE_ggxSz@g@KUVWTcA",
            "ev{oE}mgxS`AzCnL}G", "ct{oEaigxSpDdK", "ko{oEclgxSwCuI", "gt{oEs{fxSr@c@Vm@",
            "}s{oE}zfxSb@U", "{p{oEw}fxSXz@"
        ]
    ),
    CampusMapRegion(
        campus: "创新港校区",
        minLat: 34.25172, minLon: 108.64598, maxLat: 34.26338, maxLon: 108.65832,
        boundary: ["ox`pEu}cvSFWGk[QcCSwAoA{ESCqd@nZeBaEmQeUIAyCvD?XpCtDL?NPATUXMCgGtHATpLlYzKzXVFjLcI`_@eV"],
        places: [
            CampusPlace("涵英楼", .building, 34.25757, 108.65072, "i}apEercvSxByAd@jAdAq@aAaCgC`B_CaGbC_BaAcCcAp@b@fAuBvAvDrJ"),
            CampusPlace("创新港图书资料中心", .library, 34.25684, 108.65228, "cxapEuadvS|@k@EKZU_AcC{@h@HT}@j@n@`BRMBFHGHP"),
            CampusPlace("中心绿地", .sport, 34.25883, 108.64987, "wcbpEcjcvShEsC?I}FaOOCaErC?HdGdO"),
            CampusPlace("朗清苑", .canteen, 34.26009, 108.65119, "ulbpEm{cvSr@e@o@cBs@d@n@bB"),
            CampusPlace("惠风苑", .canteen, 34.25832, 108.64782, "wabpEafcvSv@e@o@}Aw@b@n@~A"),
            CampusPlace("和鸣苑", .canteen, 34.25197, 108.65217, "ez`pE{advSN??X`@t@?uCe@@Ww@e@Vp@bB"),
            CampusPlace("篮球场", .sport, 34.26151, 108.65247, "ovbpEiedvSn@e@b@dAo@b@c@cA"),
            CampusPlace("泓德楼", .building, 34.26107, 108.65400, "qubpEeodvSVZvAkBHHJKdBzBCDDFkChDoCiDl@w@"),
            CampusPlace("足球场", .sport, 34.25886, 108.64967, "_ebpEwncvSeCkGpCiBdCjGqChB"),
            CampusPlace("高等工程教育博物馆", .building, 34.25604, 108.65088, "uuapEw{cvS`@WJVDEEOZSCEd@[Zv@MHN^FETl@k@^FNi@^Ys@YPYq@JGWq@"),
            CampusPlace("锦鲤池", .other, 34.25662, 108.65150, "}wapEs~cvSdAq@L\\cAp@O]"),
            CampusPlace("米兰楼", .building, 34.25526, 108.64918, "uoapEkmcvSxCsBy@wBkCfBj@bC"),
            CampusPlace("校车候车处", .building, 34.25701, 108.65114, "_yapEw{cvSFE_@aAIF`@~@"),
            CampusPlace("喷泉", .other, 34.25688, 108.65125, "wxapEe|cvSn@a@[u@o@`@Zt@"),
            CampusPlace("同和苑", .canteen, 34.25724, 108.65336, "i|apEcgdvSlCiB@QaAeCmCdB~@zC"),
            CampusPlace("保安亭", .building, 34.25695, 108.64768, "gyapEqfcvS^UGM]VDJ"),
            CampusPlace("网球场", .sport, 34.25934, 108.65103, "kjbpEczcvSnBqAP`@t@g@a@eAeD|BN^"),
            CampusPlace("羽毛球场", .sport, 34.25985, 108.65073, "ckbpEmycvSVOQc@WNPb@"),
            CampusPlace("瑞幸咖啡", .shop, 34.25705, 108.65011, ""),
            CampusPlace("中国西部创新港", .building, 34.25189, 108.65491, ""),
            CampusPlace("爱因斯坦", .landmark, 34.25687, 108.65180, ""),
            CampusPlace("兴华购物广场", .shop, 34.25677, 108.64983, ""),
            CampusPlace("涵英楼食堂", .canteen, 34.25789, 108.65207, ""),
            CampusPlace("校医院创新港门诊部", .building, 34.26050, 108.65403, ""),
            CampusPlace("德克士", .canteen, 34.25711, 108.65380, ""),
            CampusPlace("敏行楼", .building, 34.25312, 108.65604, "wdapEcodvSbEoCO]xByA[w@hA{@mBaFcEnCUi@bEoCk@{AoD~BTh@}E`DjEvK"),
            CampusPlace("力行楼", .building, 34.25589, 108.65471, "esapEqddvSdLsHmEyK_Al@Si@uBrAn@zArBsAEMLKt@fBiIlFq@eBNKFJvBuAm@}AyBvAXr@OJCGo@b@lEvK"),
            CampusPlace("躬行楼", .building, 34.25377, 108.65069, "kjapEescvSl@_@CGPMXt@vBuAo@aByBvAFLOJs@iBfIoFt@jBSLEMuBtAn@~AtBwA[u@RMBFj@_@mEwKaLrHjEtK"),
            CampusPlace("泓理楼", .building, 34.25988, 108.64884, "ajbpEwecvShD{BaG_OiDzB`G~N")
        ],
        paths: [
            "wucpEwyevStNdLnXv]zA`D|Ox`@", "uxapEkjbvSwEiUeRyd@yDkF", "ysbpEoucvSz[cT", "cnapEeycvS}[bT",
            "sx`pEucdvSr@?", "srbpEofdvS`QyT", "yz`pEkqdvSAGp@c@PAAmBsJfGh@tAhGaE", "ww`pEkvdvSa@Bq`@hW",
            "uw`pEyrdvSs@@y^jV", "i|apEuucvSzBuAyBwF}B~AzBlF", "cwapEy|cvSvBlF", "kxapEi_dvSyBmF",
            "wxapE}fcvS^lA", "wx`pEybdvSB[", "wz`pEe|cvSdAs@FQAmCK?", "kx`pE{~cvSH?",
            "ux`pEs}cvS?D", "cyapEk{cvSQJ"
        ]
    )
]
}

// MARK: - Pre-decoded Geometry Cache for Smooth 60fps Canvas Drawing

private struct DecodedCampusGeometry {
    let region: CampusMapRegion
    let boundaries: [[(lat: Double, lon: Double)]]
    let roads: [[(lat: Double, lon: Double)]]
    let outlines: [String: [(lat: Double, lon: Double)]]

    init(region: CampusMapRegion) {
        self.region = region
        self.boundaries = region.boundary.map { CampusMaps.decodePolyline($0) }
        self.roads = region.paths.map { CampusMaps.decodePolyline($0) }
        var map: [String: [(lat: Double, lon: Double)]] = [:]
        for p in region.places where !p.outline.isEmpty {
            map[p.id] = CampusMaps.decodePolyline(p.outline)
        }
        self.outlines = map
    }
}

private enum CampusGeometryStore {
    private static let cache: [String: DecodedCampusGeometry] = {
        var dict: [String: DecodedCampusGeometry] = [:]
        for region in CampusMaps.all {
            dict[region.campus] = DecodedCampusGeometry(region: region)
        }
        return dict
    }()

    static func geometry(for campus: String) -> DecodedCampusGeometry {
        cache[campus] ?? DecodedCampusGeometry(region: CampusMaps.all[0])
    }
}

// MARK: - CoreLocation Manager (WGS-84 matches OSM directly)

@MainActor
final class CampusLocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var authorizationStatus: CLAuthorizationStatus
    @Published private(set) var currentCoordinate: CLLocationCoordinate2D?
    @Published private(set) var horizontalAccuracy: CLLocationAccuracy?
    @Published private(set) var campusMatch: CampusMaps.CampusLocationMatch?
    @Published private(set) var nearestCampusHint: (campus: String, distanceMeters: Double)?
    @Published private(set) var isLocating = false
    @Published private(set) var errorMessage: String?

    private let manager = CLLocationManager()
    private var pendingLocateAfterAuth = false
    private var timeoutTask: Task<Void, Never>?

    var isOutsideCampus: Bool {
        currentCoordinate != nil && campusMatch == nil
    }

    override init() {
        self.authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func requestLocation() {
        errorMessage = nil
        let status = manager.authorizationStatus
        authorizationStatus = status
        switch status {
        case .notDetermined:
            pendingLocateAfterAuth = true
            isLocating = true
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            beginUpdating()
        case .denied, .restricted:
            isLocating = false
            pendingLocateAfterAuth = false
            errorMessage = "定位权限未开启"
        @unknown default:
            isLocating = false
        }
    }

    func stopUpdating() {
        timeoutTask?.cancel()
        timeoutTask = nil
        manager.stopUpdatingLocation()
        isLocating = false
        pendingLocateAfterAuth = false
    }

    private func beginUpdating() {
        timeoutTask?.cancel()
        isLocating = true
        pendingLocateAfterAuth = false
        manager.startUpdatingLocation()
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.manager.stopUpdatingLocation()
            self.isLocating = false
            if self.currentCoordinate == nil {
                self.errorMessage = "暂未获取到定位信号，可移步室外重试"
            }
        }
    }

    private func applyLocation(_ location: CLLocation) {
        let coord = location.coordinate
        currentCoordinate = coord
        horizontalAccuracy = location.horizontalAccuracy
        let match = CampusMaps.locate(lat: coord.latitude, lon: coord.longitude)
        campusMatch = match
        nearestCampusHint = match == nil
            ? CampusMaps.nearestCampusDistance(lat: coord.latitude, lon: coord.longitude)
            : nil
        errorMessage = nil
        if location.horizontalAccuracy >= 0 && location.horizontalAccuracy < 65 {
            timeoutTask?.cancel()
            timeoutTask = nil
            manager.stopUpdatingLocation()
            isLocating = false
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.authorizationStatus = status
            switch status {
            case .authorizedWhenInUse, .authorizedAlways:
                if self.pendingLocateAfterAuth {
                    self.beginUpdating()
                }
            case .denied, .restricted:
                self.stopUpdating()
                self.errorMessage = "定位权限未开启"
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor [weak self] in
            self?.applyLocation(latest)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let clErr = error as? CLError, clErr.code == .locationUnknown {
                return
            }
            self.timeoutTask?.cancel()
            self.timeoutTask = nil
            self.manager.stopUpdatingLocation()
            self.isLocating = false
            self.errorMessage = "定位失败：\(message)"
        }
    }
}

// MARK: - Dedicated Gesture Overlay (Strictly Isolates Map Pan/Pinch from Outer ScrollView)

private struct MapGestureOverlay: UIViewRepresentable {
    @Binding var scale: CGFloat
    @Binding var offset: CGSize
    let onTap: (CGPoint) -> Void
    let onInteractionChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 2
        pan.cancelsTouchesInView = true
        pan.delegate = context.coordinator

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinch.cancelsTouchesInView = true
        pinch.delegate = context.coordinator

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = context.coordinator

        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: MapGestureOverlay
        private var panBaseOffset: CGSize = .zero
        private var pinchBaseScale: CGFloat = 1.0
        private var activeGestures = 0

        init(parent: MapGestureOverlay) {
            self.parent = parent
        }

        private func clamped(_ proposed: CGSize, in size: CGSize, scale: CGFloat) -> CGSize {
            let maxX = max(size.width * 0.28, (size.width * (scale - 1)) / 2 + size.width * 0.12)
            let maxY = max(size.height * 0.28, (size.height * (scale - 1)) / 2 + size.height * 0.12)
            return CGSize(
                width: min(maxX, max(-maxX, proposed.width)),
                height: min(maxY, max(-maxY, proposed.height))
            )
        }

        private func setActive(delta: Int) {
            activeGestures = max(0, activeGestures + delta)
            parent.onInteractionChanged(activeGestures > 0)
        }

        @objc func handlePan(_ gr: UIPanGestureRecognizer) {
            guard let view = gr.view else { return }
            let t = gr.translation(in: view)
            switch gr.state {
            case .began:
                panBaseOffset = parent.offset
                setActive(delta: 1)
            case .changed:
                let proposed = CGSize(width: panBaseOffset.width + t.x, height: panBaseOffset.height + t.y)
                parent.offset = clamped(proposed, in: view.bounds.size, scale: parent.scale)
            case .ended, .cancelled, .failed:
                parent.offset = clamped(parent.offset, in: view.bounds.size, scale: parent.scale)
                setActive(delta: -1)
            default:
                break
            }
        }

        @objc func handlePinch(_ gr: UIPinchGestureRecognizer) {
            guard let view = gr.view else { return }
            switch gr.state {
            case .began:
                pinchBaseScale = parent.scale
                setActive(delta: 1)
            case .changed:
                let nextScale = min(5.0, max(1.0, pinchBaseScale * gr.scale))
                parent.scale = nextScale
                parent.offset = clamped(parent.offset, in: view.bounds.size, scale: nextScale)
            case .ended, .cancelled, .failed:
                if parent.scale <= 1.02 {
                    withAnimation(.easeOut(duration: 0.2)) {
                        parent.scale = 1.0
                        parent.offset = .zero
                    }
                } else {
                    parent.offset = clamped(parent.offset, in: view.bounds.size, scale: parent.scale)
                }
                setActive(delta: -1)
            default:
                break
            }
        }

        @objc func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard let view = gr.view else { return }
            parent.onTap(gr.location(in: view))
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard let view = gr.view else { return }
            let size = view.bounds.size
            withAnimation(.easeOut(duration: 0.22)) {
                if parent.scale > 1.35 {
                    parent.scale = 1.0
                    parent.offset = .zero
                } else {
                    let nextScale: CGFloat = 2.4
                    let pt = gr.location(in: view)
                    let dx = (size.width / 2 - pt.x) * (nextScale - 1)
                    let dy = (size.height / 2 - pt.y) * (nextScale - 1)
                    parent.scale = nextScale
                    parent.offset = clamped(CGSize(width: dx, height: dy), in: size, scale: nextScale)
                }
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            let isPanPinch = (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
                || (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
            return isPanPinch
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            return true
        }
    }
}

// MARK: - Offline Vector Campus Map View

struct CampusMapView: View {
    var initialQuery: String? = nil
    var initialCampus: String? = nil

    @StateObject private var locationManager = CampusLocationManager()
    @State private var selectedCampusName: String = "兴庆校区"
    @State private var selectedKind: CampusPlaceKind? = nil
    @State private var searchText: String = ""
    @State private var selectedPlace: CampusPlace? = nil
    @State private var didApplyInitial = false
    @State private var userSelectedCampusManually = false
    @State private var mapScale: CGFloat = 1.0
    @State private var mapOffset: CGSize = .zero
    @State private var isInteractingWithMap = false
    @State private var showFullscreenMap = false

    private var currentRegion: CampusMapRegion {
        CampusMaps.all.first(where: { $0.campus == selectedCampusName }) ?? CampusMaps.all[0]
    }

    private var filteredPlaces: [CampusPlace] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAlias = kw.isEmpty ? "" : (CampusMaps.find(query: kw, campus: selectedCampusName)?.place.name ?? "")
        let lowerKw = kw.lowercased()
        let buildingKw = CampusMaps.buildingOf(kw).lowercased()

        return currentRegion.places.filter { p in
            if let selectedKind, p.kind != selectedKind { return false }
            if kw.isEmpty { return true }
            let lowerName = p.name.lowercased()
            return lowerName.contains(lowerKw)
                || (buildingKw.count >= 2 && lowerName.contains(buildingKw))
                || (!resolvedAlias.isEmpty && p.name == resolvedAlias)
                || p.kind.label.contains(kw)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                campusPicker
                locationStatusCard
                searchBar
                kindFilterRow
                vectorMapCard

                if let place = selectedPlace {
                    selectedPlaceCard(place)
                }

                SectionTitle(
                    title: "\(currentRegion.campus)地点列表",
                    subtitle: "共匹配 \(filteredPlaces.count) 个真实 OSM 地点"
                )

                if filteredPlaces.isEmpty {
                    EmptyState(
                        icon: "map",
                        title: "当前筛选暂无匹配地点",
                        detail: "可清除搜索词或点击「跨校区查找」定位到其他校区建筑。"
                    )
                } else {
                    ForEach(filteredPlaces.prefix(60)) { place in
                        let isSelected = selectedPlace?.id == place.id
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedPlace = place
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: place.kind.icon)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(isSelected ? .white : place.kind.tint)
                                    .frame(width: 34, height: 34)
                                    .background(isSelected ? place.kind.tint : place.kind.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.campusInk)
                                        .lineLimit(1)
                                    Text(place.kind.label)
                                        .font(.caption2)
                                        .foregroundStyle(Color.campusMuted)
                                }
                                Spacer()
                                if let anchor = selectedPlace, anchor.id != place.id {
                                    Text("约 \(CampusMaps.walkMinutes(anchor, place)) 分钟")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(Color.campusBlue)
                                }
                            }
                            .padding(13)
                            .background(isSelected ? place.kind.tint.opacity(0.08) : Color.campusSurface, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(isSelected ? place.kind.tint.opacity(0.45) : Color.campusHairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    if filteredPlaces.count > 60 {
                        Text("仅展示前 60 项，可输入关键词或筛选类型精确查找。")
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }

                Text(CampusMaps.attribution)
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 4)
            }
            .padding(20)
        }
        .scrollDisabled(isInteractingWithMap)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("校园地图")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !didApplyInitial else { return }
            didApplyInitial = true
            applyInitialSelection()
            locationManager.requestLocation()
        }
        .onDisappear {
            locationManager.stopUpdating()
        }
        .onChange(of: locationManager.campusMatch) { _, match in
            guard let match, !userSelectedCampusManually, initialQuery == nil, initialCampus == nil else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                if selectedCampusName != match.campus {
                    selectedPlace = nil
                }
                selectedCampusName = match.campus
                resetMapTransform()
            }
        }
        .sheet(isPresented: $showFullscreenMap) {
            CampusFullscreenMapSheet(
                region: currentRegion,
                placesToDraw: filteredPlaces,
                selectedPlace: $selectedPlace,
                locationManager: locationManager
            )
        }
    }

    private var locationStatusCard: some View {
        HStack(spacing: 10) {
            if locationManager.isLocating {
                ProgressView()
                    .controlSize(.small)
                Text("正在获取当前定位…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.campusMuted)
                Spacer()
            } else if let match = locationManager.campusMatch {
                Image(systemName: "location.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Color.campusGreen, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前位于：\(match.campus)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                    if let nearest = match.nearestPlace {
                        Text("距 \(nearest.name) 约 \(Int(match.distanceMeters.rounded())) m")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.campusMuted)
                    }
                }
                Spacer()
                if match.campus != selectedCampusName {
                    Button("切换") {
                        userSelectedCampusManually = true
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedCampusName = match.campus
                            selectedPlace = nil
                            resetMapTransform()
                        }
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.campusGreen, in: Capsule())
                    .buttonStyle(.plain)
                }
            } else if locationManager.isOutsideCampus {
                Image(systemName: "location.slash.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Color.campusOrange, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("不在校区内")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.campusOrange)
                    if let hint = locationManager.nearestCampusHint {
                        Text(String(format: "距最近校区（%@）约 %.1f km", hint.campus, hint.distanceMeters / 1000.0))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.campusMuted)
                    } else {
                        Text("可继续自由浏览四校区离线地图")
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }
                }
                Spacer()
            } else if locationManager.authorizationStatus == .denied || locationManager.authorizationStatus == .restricted {
                Image(systemName: "location.slash")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.campusOrange)
                Text("未开启定位权限，无法判断所在校区")
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
                Spacer()
                Button("去设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.campusOrange, in: Capsule())
                .buttonStyle(.plain)
            } else {
                Image(systemName: "location")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.campusBlue)
                Text(locationManager.errorMessage ?? "点击定位以查看当前所在校区与步行距离")
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
                    .lineLimit(1)
                Spacer()
            }

            if !locationManager.isLocating && locationManager.authorizationStatus != .denied && locationManager.authorizationStatus != .restricted {
                Button {
                    locationManager.requestLocation()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .frame(width: 28, height: 28)
                        .background(Color.campusBlue.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重新定位")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .campusCard()
    }

    private var campusPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CampusMaps.all) { region in
                    let active = selectedCampusName == region.campus
                    Button {
                        userSelectedCampusManually = true
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedCampusName = region.campus
                            selectedPlace = nil
                            resetMapTransform()
                        }
                    } label: {
                        Text(region.campus.replacingOccurrences(of: "校区", with: ""))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(active ? .white : Color.campusInk)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(active ? Color.campusTeal : Color.campusSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.campusMuted)
            TextField("输入楼名或教室，如 主楼A-403、5号巨构、钱图…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .submitLabel(.search)
                .onSubmit {
                    locateAcrossCampuses(query: searchText)
                }
            if !searchText.isEmpty {
                Button("定位") {
                    locateAcrossCampuses(query: searchText)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.campusBlue, in: Capsule())
                .buttonStyle(.plain)

                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.campusMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .campusCard()
    }

    private var kindFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                filterChip(title: "全部", active: selectedKind == nil, tint: Color.campusBlue) {
                    selectedKind = nil
                }
                ForEach(CampusPlaceKind.allCases) { kind in
                    if currentRegion.places.contains(where: { $0.kind == kind }) {
                        filterChip(title: kind.label, active: selectedKind == kind, tint: kind.tint) {
                            selectedKind = (selectedKind == kind) ? nil : kind
                        }
                    }
                }
            }
        }
    }

    private var vectorMapCard: some View {
        let geom = CampusGeometryStore.geometry(for: currentRegion.campus)
        let placesToDraw = filteredPlaces

        return VStack(spacing: 0) {
            CampusVectorMapCanvasView(
                region: currentRegion,
                geometry: geom,
                placesToDraw: placesToDraw,
                selectedPlace: $selectedPlace,
                locationManager: locationManager,
                scale: $mapScale,
                offset: $mapOffset,
                onInteractionChanged: { isInteractingWithMap = $0 },
                onExpandFullscreen: { showFullscreenMap = true }
            )
            .frame(height: 320)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.campusHairline, lineWidth: 1))
    }

    private func selectedPlaceCard(_ place: CampusPlace) -> some View {
        let nearestCanteen = CampusMaps.nearest(from: place, in: currentRegion, kind: .canteen, count: 1).first
        let nearestLib = CampusMaps.nearest(from: place, in: currentRegion, kind: .library, count: 1).first
        let nearestGate = CampusMaps.nearest(from: place, in: currentRegion, kind: .gate, count: 1).first

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: place.kind.icon)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(place.kind.tint, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name)
                        .font(.headline)
                        .foregroundStyle(Color.campusInk)
                    Text("\(currentRegion.campus) · \(place.kind.label) · \(String(format: "%.5f, %.5f", place.lat, place.lon))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.campusMuted)
                    if let userCoord = locationManager.currentCoordinate {
                        let dist = CampusMaps.distanceMeters(
                            lat1: userCoord.latitude,
                            lon1: userCoord.longitude,
                            lat2: place.lat,
                            lon2: place.lon
                        )
                        if dist <= 3000 {
                            let mins = max(1, Int((dist * 1.3 / 75.0).rounded()))
                            Text("距你当前位置约 \(Int(dist.rounded())) m · 步行约 \(mins) 分钟")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color.campusGreen)
                        } else if locationManager.isOutsideCampus {
                            Text(String(format: "你当前不在校区内 · 直线距离约 %.1f km", dist / 1000.0))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Color.campusOrange)
                        }
                    }
                }
                Spacer()
            }

            if nearestCanteen != nil || nearestLib != nil || nearestGate != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if let c = nearestCanteen {
                        nearbyRow(title: "最近食堂", target: c.place, minutes: c.minutes, from: place)
                    }
                    if let l = nearestLib {
                        nearbyRow(title: "最近图书馆", target: l.place, minutes: l.minutes, from: place)
                    }
                    if let g = nearestGate {
                        nearbyRow(title: "最近校门", target: g.place, minutes: g.minutes, from: place)
                    }
                }
                .padding(11)
                .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
            }

            Button {
                openInAppleMaps(place)
            } label: {
                Label("在苹果地图中步行导航", systemImage: "figure.walk.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .campusCard()
    }

    private func nearbyRow(title: String, target: CampusPlace, minutes: Int, from: CampusPlace) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedPlace = target
            }
        } label: {
            HStack {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.campusMuted)
                    .frame(width: 66, alignment: .leading)
                Text(target.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
                    .lineLimit(1)
                Spacer()
                Text("\(CampusMaps.bearing(from: from, to: target)) · 约 \(minutes) 分钟")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Color.campusTeal)
            }
        }
        .buttonStyle(.plain)
    }

    private func filterChip(title: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? .white : Color.campusInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(active ? tint : Color.campusSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func applyInitialSelection() {
        if let initialCampus, let region = CampusMaps.of(initialCampus) {
            selectedCampusName = region.campus
        }
        if let q = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            searchText = CampusMaps.buildingOf(q)
            if let found = CampusMaps.find(query: q, campus: initialCampus) {
                selectedCampusName = found.region.campus
                selectedPlace = found.place
            } else if let foundAny = CampusMaps.find(query: q, campus: nil) {
                selectedCampusName = foundAny.region.campus
                selectedPlace = foundAny.place
            }
        }
    }

    private func locateAcrossCampuses(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let found = CampusMaps.find(query: trimmed, campus: selectedCampusName)
            ?? CampusMaps.find(query: trimmed, campus: nil) {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedCampusName = found.region.campus
                selectedPlace = found.place
                resetMapTransform()
            }
        }
    }

    private func openInAppleMaps(_ place: CampusPlace) {
        let coord = CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon)
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coord))
        item.name = "\(place.name)（\(currentRegion.campus)）"
        item.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking
        ])
    }

    private func resetMapTransform() {
        mapScale = 1.0
        mapOffset = .zero
    }
}

private struct CampusVectorMapCanvasView: View {
    let region: CampusMapRegion
    let geometry: DecodedCampusGeometry
    let placesToDraw: [CampusPlace]
    @Binding var selectedPlace: CampusPlace?
    @ObservedObject var locationManager: CampusLocationManager
    @Binding var scale: CGFloat
    @Binding var offset: CGSize
    let onInteractionChanged: (Bool) -> Void
    var onExpandFullscreen: (() -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let userCoordInRegion: CLLocationCoordinate2D? = {
                guard let match = locationManager.campusMatch,
                      match.campus == region.campus,
                      let coord = locationManager.currentCoordinate else {
                    return nil
                }
                return coord
            }()

            ZStack {
                Color.campusTeal.opacity(0.05)
                Canvas { ctx, canvasSize in
                    let projector = MapProjector(region: region, size: canvasSize)

                    for ring in geometry.boundaries where ring.count >= 3 {
                        var path = Path()
                        for (idx, pt) in ring.enumerated() {
                            let p = projector.point(lat: pt.lat, lon: pt.lon)
                            if idx == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                        path.closeSubpath()
                        ctx.fill(path, with: .color(Color.campusGreen.opacity(0.08)))
                        ctx.stroke(path, with: .color(Color.campusGreen.opacity(0.35)), lineWidth: 1.5)
                    }

                    for road in geometry.roads where road.count >= 2 {
                        var path = Path()
                        for (idx, pt) in road.enumerated() {
                            let p = projector.point(lat: pt.lat, lon: pt.lon)
                            if idx == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                        ctx.stroke(path, with: .color(Color.campusMuted.opacity(0.28)), lineWidth: 1.2)
                    }

                    let visibleIds = Set(placesToDraw.map(\.id))
                    for place in region.places {
                        guard let outline = geometry.outlines[place.id], outline.count >= 3 else { continue }
                        var path = Path()
                        for (idx, pt) in outline.enumerated() {
                            let p = projector.point(lat: pt.lat, lon: pt.lon)
                            if idx == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                        path.closeSubpath()
                        let isSelected = (selectedPlace?.id == place.id)
                        let isVisible = visibleIds.contains(place.id)
                        if isSelected {
                            ctx.fill(path, with: .color(place.kind.tint.opacity(0.55)))
                            ctx.stroke(path, with: .color(place.kind.tint), lineWidth: 2.2)
                        } else if isVisible {
                            ctx.fill(path, with: .color(place.kind.tint.opacity(0.24)))
                            ctx.stroke(path, with: .color(place.kind.tint.opacity(0.65)), lineWidth: 0.9)
                        } else {
                            ctx.fill(path, with: .color(Color.campusMuted.opacity(0.10)))
                        }
                    }

                    for place in placesToDraw {
                        let pt = projector.point(lat: place.lat, lon: place.lon)
                        let isSelected = (selectedPlace?.id == place.id)
                        let r: CGFloat = isSelected ? 7.0 : (place.outline.isEmpty ? 4.2 : 3.0)
                        let circle = Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                        ctx.fill(circle, with: .color(place.kind.tint))
                        if isSelected {
                            ctx.stroke(circle, with: .color(.white), lineWidth: 2.0)
                        }
                    }

                    if let userCoord = userCoordInRegion {
                        let pt = projector.point(lat: userCoord.latitude, lon: userCoord.longitude)
                        let haloR: CGFloat = 15.0
                        let halo = Path(ellipseIn: CGRect(x: pt.x - haloR, y: pt.y - haloR, width: haloR * 2, height: haloR * 2))
                        ctx.fill(halo, with: .color(Color.campusBlue.opacity(0.22)))
                        let dotR: CGFloat = 6.5
                        let dot = Path(ellipseIn: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2))
                        ctx.fill(dot, with: .color(Color.campusBlue))
                        ctx.stroke(dot, with: .color(.white), lineWidth: 2.2)
                    }
                }
                .scaleEffect(scale)
                .offset(offset)

                MapGestureOverlay(
                    scale: $scale,
                    offset: $offset,
                    onTap: { location in
                        let projector = MapProjector(region: region, size: size)
                        let unscaled = CGPoint(
                            x: (location.x - size.width / 2 - offset.width) / scale + size.width / 2,
                            y: (location.y - size.height / 2 - offset.height) / scale + size.height / 2
                        )
                        if let hit = nearestPlace(to: unscaled, in: placesToDraw, projector: projector) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedPlace = hit
                            }
                        }
                    },
                    onInteractionChanged: onInteractionChanged
                )

                VStack {
                    HStack(spacing: 6) {
                        Text("\(region.campus) · 离线简图")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.campusSurface.opacity(0.92), in: Capsule())

                        if locationManager.isOutsideCampus {
                            Text("不在校区内")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.campusOrange, in: Capsule())
                        }

                        Spacer()

                        if scale > 1.05 || abs(offset.width) > 4 || abs(offset.height) > 4 {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    scale = 1.0
                                    offset = .zero
                                }
                            } label: {
                                Label("复位", systemImage: "arrow.counterclockwise")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Color.black.opacity(0.65), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer()

                    HStack(alignment: .bottom) {
                        if let place = selectedPlace {
                            Text("已选中：\(place.name)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(place.kind.tint, in: Capsule())
                        } else {
                            Text("单指拖拽 · 双指缩放 · 点选建筑")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.campusSurface.opacity(0.90), in: Capsule())
                        }

                        Spacer()

                        VStack(spacing: 6) {
                            hudIconButton(systemName: "plus", label: "放大地图") {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    scale = min(5.0, scale * 1.4)
                                }
                            }
                            hudIconButton(systemName: "minus", label: "缩小地图") {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    let next = max(1.0, scale / 1.4)
                                    scale = next
                                    if next <= 1.02 { offset = .zero }
                                }
                            }
                            hudIconButton(systemName: "location.fill", label: "定位当前位置") {
                                locationManager.requestLocation()
                                if let coord = userCoordInRegion {
                                    let projector = MapProjector(region: region, size: size)
                                    let pt = projector.point(lat: coord.latitude, lon: coord.longitude)
                                    let targetScale = max(scale, 2.2)
                                    let maxX = max(size.width * 0.28, (size.width * (targetScale - 1)) / 2 + size.width * 0.12)
                                    let maxY = max(size.height * 0.28, (size.height * (targetScale - 1)) / 2 + size.height * 0.12)
                                    let dx = (size.width / 2 - pt.x) * (targetScale - 1)
                                    let dy = (size.height / 2 - pt.y) * (targetScale - 1)
                                    withAnimation(.easeOut(duration: 0.25)) {
                                        scale = targetScale
                                        offset = CGSize(
                                            width: min(maxX, max(-maxX, dx)),
                                            height: min(maxY, max(-maxY, dy))
                                        )
                                    }
                                }
                            }
                            if let onExpandFullscreen {
                                hudIconButton(systemName: "arrow.up.left.and.arrow.down.right", label: "全屏查看地图", action: onExpandFullscreen)
                            }
                        }
                    }
                }
                .padding(12)
            }
        }
    }

    private func hudIconButton(systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.campusInk)
                .frame(width: 30, height: 30)
                .background(Color.campusSurface.opacity(0.94), in: Circle())
                .overlay(Circle().stroke(Color.campusHairline, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func nearestPlace(to pt: CGPoint, in places: [CampusPlace], projector: MapProjector) -> CampusPlace? {
        var best: (place: CampusPlace, dist: CGFloat)?
        for p in places {
            let pp = projector.point(lat: p.lat, lon: p.lon)
            let d = hypot(pp.x - pt.x, pp.y - pt.y)
            if d <= 24 {
                if let current = best {
                    if d < current.dist { best = (p, d) }
                } else {
                    best = (p, d)
                }
            }
        }
        return best?.place
    }
}

private struct CampusFullscreenMapSheet: View {
    let region: CampusMapRegion
    let placesToDraw: [CampusPlace]
    @Binding var selectedPlace: CampusPlace?
    @ObservedObject var locationManager: CampusLocationManager
    @Environment(\.dismiss) private var dismiss

    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero

    var body: some View {
        NavigationStack {
            CampusVectorMapCanvasView(
                region: region,
                geometry: CampusGeometryStore.geometry(for: region.campus),
                placesToDraw: placesToDraw,
                selectedPlace: $selectedPlace,
                locationManager: locationManager,
                scale: $scale,
                offset: $offset,
                onInteractionChanged: { _ in }
            )
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(region.campus)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct MapProjector {
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double
    let scale: CGFloat
    let offsetX: CGFloat
    let offsetY: CGFloat
    let cosLat: Double

    init(region: CampusMapRegion, size: CGSize, padding: CGFloat = 18) {
        self.minLat = region.minLat
        self.maxLat = region.maxLat
        self.minLon = region.minLon
        self.maxLon = region.maxLon
        self.cosLat = cos((minLat + maxLat) / 2.0 * Double.pi / 180.0)

        let spanLon = max(0.0001, (maxLon - minLon) * cosLat)
        let spanLat = max(0.0001, maxLat - minLat)
        let availW = max(1, size.width - padding * 2)
        let availH = max(1, size.height - padding * 2)
        let s = min(availW / CGFloat(spanLon), availH / CGFloat(spanLat))
        self.scale = s
        let drawnW = CGFloat(spanLon) * s
        let drawnH = CGFloat(spanLat) * s
        self.offsetX = (size.width - drawnW) / 2
        self.offsetY = (size.height - drawnH) / 2
    }

    func point(lat: Double, lon: Double) -> CGPoint {
        let x = offsetX + CGFloat((lon - minLon) * cosLat) * scale
        let y = offsetY + CGFloat(maxLat - lat) * scale
        return CGPoint(x: x, y: y)
    }
}
