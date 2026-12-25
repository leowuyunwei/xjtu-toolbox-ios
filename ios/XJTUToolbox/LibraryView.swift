import AVFoundation
import SwiftUI
import UIKit

struct LibraryView: View {
    @EnvironmentObject private var store: CampusStore
    @ObservedObject private var library: LibraryStore

    @State private var selectedSeatId: String?
    @State private var heatEnabled = false
    @State private var cachedHeat: LibrarySeatComfort.HeatData?
    @State private var floorMapExpanded = false
    @State private var showFullscreenPlan = false
    @State private var showQRScanner = false
    @State private var seatScope: SeatListScope = .available
    @State private var seatSearchText = ""
    @State private var pendingConfirmation: ConfirmationItem?

    init(library: LibraryStore) {
        self.library = library
    }

    private enum SeatListScope: String, CaseIterable, Identifiable {
        case available = "可用"
        case favorites = "收藏"
        case all = "全部"
        var id: String { rawValue }
    }

    private struct ConfirmationItem: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let confirmLabel: String
        let destructive: Bool
        let action: () -> Void
    }

    private var planMode: Bool { library.viewMode == .plan }

    private var availableCount: Int {
        if planMode {
            return library.planLayout?.seats.filter(\.available).count ?? 0
        }
        return library.seats.filter(\.available).count
    }

    private var totalCount: Int {
        if planMode {
            return library.planLayout?.seats.count ?? 0
        }
        return library.seats.count
    }

    private var filteredListSeats: [LibrarySeatInfo] {
        let base: [LibrarySeatInfo]
        switch seatScope {
        case .available:
            base = library.seats.filter(\.available)
        case .favorites:
            base = library.seats.filter { library.favorites.contains($0.seatId) }
        case .all:
            base = library.seats
        }
        let query = seatSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let searched = query.isEmpty ? base : base.filter { $0.seatId.localizedCaseInsensitiveContains(query) }
        return searched.sorted { lhs, rhs in
            let lf = library.favorites.contains(lhs.seatId)
            let rf = library.favorites.contains(rhs.seatId)
            if lf != rf { return lf && !rf }
            return LibraryPages.compareSeatIds(lhs.seatId, rhs.seatId)
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    myBookingCard

                    if library.requiresLogin {
                        LoginPrompt(
                            title: "登录图书馆选座",
                            detail: "登录后即可查看实时座位并进行预约与签到。",
                            target: .library
                        )
                    } else {
                        floorAndAreaCard

                        if planMode {
                            seatPlanSection
                        } else {
                            seatListSection
                        }
                    }

                    if let error = library.errorMessage, !library.requiresLogin {
                        VStack(alignment: .leading, spacing: 10) {
                            InlineMessage(text: error, icon: "exclamationmark.triangle.fill")
                            HStack(spacing: 10) {
                                Button {
                                    Task { await library.reloadAll() }
                                } label: {
                                    Label("重试", systemImage: "arrow.clockwise")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(Color.campusBlue, in: Capsule())
                                }
                                Button {
                                    store.loginRequest = .library
                                } label: {
                                    Label("重新认证", systemImage: "person.badge.key.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.campusBlue)
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(Color.campusBlue.opacity(0.10), in: Capsule())
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 84)
            }
            .safeRefreshable {
                await library.reloadAll()
            }

            if let banner = library.bannerResult {
                resultBanner(banner)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: library.bannerResult)
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("\(library.campus.displayName)图书馆")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if library.isSwitchingCampus {
                    ProgressView().controlSize(.small)
                }
                Button {
                    showQRScanner = true
                } label: {
                    Image(systemName: "qrcode.viewfinder")
                }
                .accessibilityLabel("扫描桌面座位码")

                Menu {
                    Section("校区（切换会更新图书馆个人资料）") {
                        ForEach(LibraryCampus.allCases) { item in
                            Button {
                                library.switchCampus(item)
                            } label: {
                                if item == library.campus {
                                    Label("\(item.displayName)校区", systemImage: "checkmark")
                                } else {
                                    Text("\(item.displayName)校区")
                                }
                            }
                            .disabled(library.isSwitchingCampus)
                        }
                    }
                    Section("选座视图") {
                        ForEach(LibraryViewMode.allCases) { mode in
                            Button {
                                library.setViewMode(mode)
                            } label: {
                                if mode == library.viewMode {
                                    Label(mode.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(mode.rawValue)
                                }
                            }
                        }
                    }
                    Section("接入方式（当前：\(library.transportLabel)）") {
                        ForEach(LibraryAccessPreference.allCases) { pref in
                            Button {
                                library.setAccessPreference(pref)
                            } label: {
                                if pref == library.accessPreference {
                                    Label(pref.label, systemImage: "checkmark")
                                } else {
                                    Text(pref.label)
                                }
                            }
                        }
                    }
                    Section {
                        Button {
                            store.loginRequest = .library
                        } label: {
                            Label("重新登录图书馆", systemImage: "person.badge.key")
                        }
                        Button {
                            library.showFirstUseHint = true
                        } label: {
                            Label("选座规则与状态说明", systemImage: "info.circle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("图书馆更多选项")
            }
        }
        .task {
            recomputeHeat()
            await library.ensureLoaded()
        }
        .onChange(of: heatEnabled) { _, _ in
            recomputeHeat()
        }
        .onChange(of: library.planLayout) { _, _ in
            recomputeHeat()
        }
        .onChange(of: library.selectedAreaCode) { _, _ in
            selectedSeatId = nil
        }
        .onChange(of: library.highlightedSeatId) { _, target in
            guard let target else { return }
            selectedSeatId = target
        }
        .onDisappear {
            if !showFullscreenPlan && !showQRScanner {
                library.restoreHomeCampusOnExitIfNeeded()
            }
        }
        .alert(item: $pendingConfirmation) { item in
            Alert(
                title: Text(item.title),
                message: Text(item.message),
                primaryButton: item.destructive
                    ? .destructive(Text(item.confirmLabel), action: item.action)
                    : .default(Text(item.confirmLabel), action: item.action),
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .sheet(isPresented: $library.showFirstUseHint, onDismiss: {
            library.markFirstUseHintSeen()
        }) {
            LibraryRulesSheet {
                library.markFirstUseHintSeen()
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $library.scanPrompt) { prompt in
            LibraryScanConfirmSheet(
                prompt: prompt,
                isBooking: library.isBookingActionRunning,
                onCancel: { library.scanPrompt = nil },
                onConfirm: {
                    let qr = prompt.qr
                    library.scanPrompt = nil
                    requestBookOrSwap(seatId: qr.seat, areaOverride: qr.areaCode)
                }
            )
            .presentationDetents([.height(270)])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showQRScanner) {
            LibraryQRScannerSheet { qr in
                showQRScanner = false
                library.handleScannedQR(qr)
            }
        }
        .onChange(of: library.activeBooking) { _, booking in
            if let booking {
                if store.liveActivity.autoSyncLibrary || store.liveActivity.activeLibrarySeat != nil {
                    Task { await store.liveActivity.startOrUpdateLibrary(booking: booking, force: false) }
                }
            } else if store.liveActivity.activeLibrarySeat != nil {
                Task { await store.liveActivity.endLibraryActivities() }
            }
        }
        .fullScreenCover(isPresented: $showFullscreenPlan) {
            if let layout = library.planLayout, let images = library.planImages {
                LibraryPlanFullscreenView(
                    areaName: library.selectedAreaName,
                    freeText: totalCount > 0 ? "空闲 \(availableCount) / \(totalCount)" : nil,
                    layout: layout,
                    images: images,
                    selectedSeatId: $selectedSeatId,
                    heatEnabled: $heatEnabled,
                    favorites: library.favorites,
                    isBooking: library.isBookingActionRunning,
                    onToggleFavorite: { library.toggleFavorite($0) },
                    onBook: { seatId in
                        showFullscreenPlan = false
                        requestBookOrSwap(seatId: seatId, areaOverride: nil)
                    },
                    onClose: { showFullscreenPlan = false }
                )
            }
        }
    }

    // MARK: - My Booking Card

    private var myBookingCard: some View {
        let active = library.activeBooking
        let unknown = !library.myBookingKnown && library.myBookingFailed
        let accent: Color = {
            if unknown { return .campusOrange }
            if let active { return active.hasUrgentAction ? .campusOrange : .campusBlue }
            return .campusMuted
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: active != nil ? "chair.lounge.fill" : "chair.lounge")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 40, height: 40)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))

                VStack(alignment: .leading, spacing: 4) {
                    if let active {
                        HStack(spacing: 8) {
                            Text("当前预约：\(active.seatId ?? "—")")
                                .font(.headline)
                                .foregroundStyle(Color.campusInk)
                            if let status = active.statusText, !status.isEmpty {
                                Text(status)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(accent.opacity(0.12), in: Capsule())
                            }
                        }
                        if let area = active.area, !area.isEmpty {
                            Text(area)
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                    } else if unknown {
                        Text("预约状态暂未获取")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                        Text("下拉刷新或检查校园网 / WebVPN 连接")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    } else {
                        Text("当前暂无座位预约")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                        if let suggestion = library.lastSeatSuggestion {
                            lastSeatHintView(suggestion)
                        } else {
                            Text("\(library.campus.displayName)校区 · \(library.transportLabel)")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                }
                Spacer(minLength: 0)
                if library.isLoadingBooking {
                    ProgressView().controlSize(.small)
                } else if !library.requiresLogin {
                    Button {
                        Task { await library.refreshMyBooking() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusMuted)
                            .padding(8)
                            .background(Color.campusCanvas, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("刷新预约状态")
                }
            }

            if let active, !active.actions.isEmpty {
                let visibleActions = active.actions.filter { !$0.label.contains("换座") }
                if !visibleActions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(visibleActions) { item in
                            let isCancel = item.label.contains("取消")
                            let isLeave = item.label.contains("离开")
                            let isUrgent = item.label == "入馆签到" || item.label == "中途返回"
                            Button {
                                if isCancel || isLeave {
                                    pendingConfirmation = ConfirmationItem(
                                        title: "确认操作",
                                        message: "确定要执行「\(item.label)」吗？\(isCancel ? "\n注意：取消预约后 30 分钟内不可再次线上预约。" : "")",
                                        confirmLabel: item.label,
                                        destructive: isCancel
                                    ) {
                                        library.executeBookingAction(label: item.label, url: item.url)
                                    }
                                } else {
                                    library.executeBookingAction(label: item.label, url: item.url)
                                }
                            } label: {
                                Text(item.label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isUrgent ? .white : (isCancel ? Color.red : Color.campusBlue))
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 8)
                                    .background(
                                        isUrgent
                                            ? Color.campusBlue
                                            : (isCancel ? Color.red.opacity(0.10) : Color.campusBlue.opacity(0.10)),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(library.isBookingActionRunning)
                        }
                    }
                }
            }
            if let active {
                LibraryLiveActivityToggleButton(live: store.liveActivity, booking: active)
            }
        }
        .padding(16)
        .campusCard()
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(active != nil ? accent.opacity(0.25) : .clear, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func lastSeatHintView(_ suggestion: LibrarySeatSuggestion) -> some View {
        switch suggestion {
        case .otherCampus(let seat, let otherCampus):
            Text("上次预约 \(seat.seatId)（位于\(otherCampus.displayName)校区）")
                .font(.caption).foregroundStyle(Color.campusMuted)
        case .unknown(let seat):
            Text("上次预约座位：\(seat.seatId)")
                .font(.caption).foregroundStyle(Color.campusMuted)
        case .free(let seat):
            HStack(spacing: 6) {
                Text("上次预约 \(seat.seatId) 当前空闲")
                    .font(.caption).foregroundStyle(Color.campusMuted)
                Button("定位该座") {
                    library.jumpToSuggestedSeat(areaCode: seat.areaCode, seatId: seat.seatId)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.campusBlue)
            }
        case .taken(let seat, let occ, let nearby):
            if nearby.isEmpty {
                Text("上次预约 \(seat.seatId)（\(occ.label)），附近暂无空位")
                    .font(.caption).foregroundStyle(Color.campusMuted)
            } else {
                HStack(spacing: 4) {
                    Text("上次 \(seat.seatId) \(occ.label)，邻近空位：")
                        .font(.caption).foregroundStyle(Color.campusMuted)
                    ForEach(nearby, id: \.self) { candidate in
                        Button(candidate) {
                            library.jumpToSuggestedSeat(areaCode: seat.areaCode, seatId: candidate)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                    }
                }
            }
        }
    }

    // MARK: - Floor & Area Selector Card

    private var floorAndAreaCard: some View {
        let floors = library.campus.floorCodes
        let areas = library.openFloorAreas
        let hasFloorMap = library.floorPlan != nil && areas.count > 1

        return VStack(alignment: .leading, spacing: 12) {
            if !floors.isEmpty {
                HStack(spacing: 6) {
                    ForEach(floors, id: \.self) { code in
                        let selected = (code == library.selectedFloorCode)
                        Button {
                            floorMapExpanded = false
                            Task { await library.loadFloor(code) }
                        } label: {
                            Text(library.campus.floorLabel(code))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(selected ? .white : Color.campusInk)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(selected ? Color.campusBlue : Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !areas.isEmpty {
                HStack(spacing: 10) {
                    if areas.count > 1 {
                        if hasFloorMap && planMode {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    floorMapExpanded.toggle()
                                }
                            } label: {
                                areaHeaderLabel(expandable: true, expanded: floorMapExpanded)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Menu {
                                ForEach(areas, id: \.code) { item in
                                    Button {
                                        library.selectArea(item.code)
                                    } label: {
                                        let statText = library.areaStatsMap[item.code].map { " (\($0.label))" } ?? ""
                                        if item.code == library.selectedAreaCode {
                                            Label(item.name + statText, systemImage: "checkmark")
                                        } else {
                                            Text(item.name + statText)
                                        }
                                    }
                                }
                            } label: {
                                areaHeaderLabel(expandable: true, expanded: false)
                            }
                        }
                    } else {
                        areaHeaderLabel(expandable: false, expanded: false)
                    }

                    Spacer(minLength: 4)

                    if planMode, library.planLayout != nil, library.planImages != nil, library.planError == nil {
                        Button {
                            heatEnabled.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "flame.fill")
                                    .font(.caption2)
                                Text(heatEnabled ? "热力已开" : "舒适热力")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(heatEnabled ? .white : Color.campusGreen)
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background(
                                heatEnabled ? Color.campusGreen : Color.campusGreen.opacity(0.10),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if floorMapExpanded, let floorPlan = library.floorPlan, areas.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("点击楼层分区切换区域")
                            .font(.caption2).foregroundStyle(Color.campusMuted)
                        Spacer()
                        Menu("列表选择区域") {
                            ForEach(areas, id: \.code) { item in
                                Button(item.name) {
                                    floorMapExpanded = false
                                    library.selectArea(item.code)
                                }
                            }
                        }
                        .font(.caption2.weight(.semibold))
                    }
                    FloorPlanOverviewCanvas(
                        layout: floorPlan.layout,
                        images: floorPlan.images,
                        pickableCodes: Set(areas.map(\.code)),
                        selectedAreaCode: library.selectedAreaCode
                    ) { pickedCode in
                        floorMapExpanded = false
                        library.selectArea(pickedCode)
                    }
                    .frame(height: 185)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }

            if !planMode && !library.seats.isEmpty {
                HStack(spacing: 8) {
                    ForEach(SeatListScope.allCases) { scope in
                        let count: Int = {
                            switch scope {
                            case .available: return availableCount
                            case .favorites: return library.seats.filter { library.favorites.contains($0.seatId) }.count
                            case .all: return totalCount
                            }
                        }()
                        let isSelected = (seatScope == scope)
                        Button {
                            seatScope = scope
                        } label: {
                            Text("\(scope.rawValue) \(count)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isSelected ? Color.campusBlue : Color.campusMuted)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    isSelected ? Color.campusBlue.opacity(0.11) : Color.campusCanvas,
                                    in: RoundedRectangle(cornerRadius: 10)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                    TextField("搜索座位号（如 A01、056）", text: $seatSearchText)
                        .font(.caption)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    if !seatSearchText.isEmpty {
                        Button {
                            seatSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(14)
        .campusCard()
    }

    private func areaHeaderLabel(expandable: Bool, expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(library.selectedAreaName.isEmpty ? "正在加载区域…" : library.selectedAreaName)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.campusInk)
                    .lineLimit(1)
                if expandable {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.campusBlue)
                }
            }
            if totalCount > 0 {
                Text("空闲 \(availableCount) / \(totalCount)")
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
            }
        }
    }

    // MARK: - Seat Plan Section

    @ViewBuilder
    private var seatPlanSection: some View {
        if let planError = library.planError {
            VStack(spacing: 12) {
                Image(systemName: "map")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.campusOrange)
                Text(planError)
                    .font(.subheadline)
                    .foregroundStyle(Color.campusInk)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button {
                        Task { await library.loadPlan(areaCode: library.selectedAreaCode, force: true) }
                    } label: {
                        Text("重试")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Color.campusBlue, in: Capsule())
                    }
                    Button {
                        library.setViewMode(.list)
                    } label: {
                        Text("切换列表选座")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Color.campusBlue.opacity(0.10), in: Capsule())
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .campusCard()
        } else if let layout = library.planLayout, let images = library.planImages {
            let heat = heatEnabled ? cachedHeat : nil
            let selectedSeat = layout.seats.first { $0.seatId == selectedSeatId }
            VStack(spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    InteractiveSeatPlanCanvas(
                        layout: layout,
                        images: images,
                        selectedSeatId: selectedSeatId,
                        favorites: library.favorites,
                        heat: heat,
                        onSelect: { seat in
                            selectedSeatId = seat?.seatId
                        }
                    )
                    .frame(height: 360)
                    .background(Color(red: 0.54, green: 0.42, blue: 0.27))
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    Button {
                        showFullscreenPlan = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.black.opacity(0.42), in: Circle())
                    }
                    .padding(10)
                    .accessibilityLabel("全屏查看平面图")
                }
                .padding(10)

                PlanSelectionBar(
                    seat: selectedSeat,
                    isFavorite: selectedSeat.map { library.favorites.contains($0.seatId) } ?? false,
                    heat: heat,
                    isBooking: library.isBookingActionRunning || library.isPlanLoading,
                    onToggleFavorite: { seatId in library.toggleFavorite(seatId) },
                    onPickRecommended: { seatId in selectedSeatId = seatId },
                    onBook: { seatId in requestBookOrSwap(seatId: seatId, areaOverride: nil) }
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
            .campusCard()
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在加载区域平面图与实时座位状态…")
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 240)
            .campusCard()
        }
    }

    private func recomputeHeat() {
        guard heatEnabled, let seats = library.planLayout?.seats else {
            cachedHeat = nil
            return
        }
        cachedHeat = LibrarySeatComfort.compute(seats: seats)
    }

    // MARK: - Seat List Section

    @ViewBuilder
    private var seatListSection: some View {
        if library.isLoading && library.seats.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在查询实时座位…")
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
            .campusCard()
        } else if library.seats.isEmpty {
            EmptyState(
                icon: "chair.lounge",
                title: "该区域暂无座位数据",
                detail: "可尝试切换其他区域或下拉刷新。"
            )
        } else if filteredListSeats.isEmpty {
            EmptyState(
                icon: "magnifyingglass",
                title: seatScope == .favorites ? "该区域暂无收藏座位" : "没有符合条件的座位",
                detail: seatScope == .favorites ? "长按任意座位即可收藏常用位置。" : "可切换到「全部」查看该区域所有座位。"
            )
        } else {
            let columns = [GridItem(.adaptive(minimum: 64), spacing: 8)]
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(filteredListSeats) { seat in
                    let isFav = library.favorites.contains(seat.seatId)
                    let isHighlighted = (library.highlightedSeatId == seat.seatId)
                    SeatChipView(
                        seat: seat,
                        isFavorite: isFav,
                        isHighlighted: isHighlighted,
                        disabled: library.isBookingActionRunning
                    ) {
                        if seat.available {
                            requestBookOrSwap(seatId: seat.seatId, areaOverride: nil)
                        }
                    } onToggleFavorite: {
                        library.toggleFavorite(seat.seatId)
                    }
                }
            }
            .padding(14)
            .campusCard()
        }
    }

    // MARK: - Booking / Swap Dispatcher

    private func requestBookOrSwap(seatId: String, areaOverride: String?) {
        guard let active = library.activeBooking, let existingSeat = active.seatId else {
            library.bookSeat(seatId, areaOverride: areaOverride)
            return
        }
        if library.api.isForeignArea(active.area) {
            let areaLabel = active.area ?? "其他校区"
            pendingConfirmation = ConfirmationItem(
                title: "跨校区已有预约",
                message: "你当前在「\(areaLabel)」已预约座位 \(existingSeat)，不在\(library.campus.displayName)校区。\n跨校区不支持直接换座，需要先取消原预约。是否现在取消原预约？",
                confirmLabel: "取消原预约",
                destructive: true
            ) {
                if let cancelItem = active.actions.first(where: { $0.label == "取消预约" }) {
                    library.executeBookingAction(label: "取消预约", url: cancelItem.url)
                } else {
                    library.showBanner(LibraryBookResult(success: false, message: "未找到取消按钮，请在顶部预约卡片刷新后手动取消"))
                }
            }
            return
        }
        let areaSuffix = active.area.map { "（\($0)）" } ?? ""
        pendingConfirmation = ConfirmationItem(
            title: "确认换座",
            message: "你已预约座位 \(existingSeat)\(areaSuffix)，是否直接换座到 \(seatId)？",
            confirmLabel: "确认换座",
            destructive: false
        ) {
            library.swapSeat(seatId, areaOverride: areaOverride)
        }
    }

    private func resultBanner(_ result: LibraryBookResult) -> some View {
        HStack(spacing: 10) {
            Image(systemName: result.success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(result.success ? Color.campusGreen : Color.red)
            Text(result.message)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.campusInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke((result.success ? Color.campusGreen : Color.red).opacity(0.28), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        .onTapGesture {
            library.bannerResult = nil
        }
    }
}

// MARK: - Subviews: Seat Chip & Plan Info Bar

private struct SeatChipView: View {
    let seat: LibrarySeatInfo
    let isFavorite: Bool
    let isHighlighted: Bool
    let disabled: Bool
    let onTap: () -> Void
    let onToggleFavorite: () -> Void

    var body: some View {
        let bg: Color = {
            if isFavorite && seat.available { return Color.campusPurple.opacity(0.15) }
            if seat.available { return Color.campusBlue.opacity(0.10) }
            return Color.campusMuted.opacity(0.09)
        }()
        let fg: Color = {
            if isFavorite && seat.available { return Color.campusPurple }
            if seat.available { return Color.campusBlue }
            return Color.campusMuted.opacity(0.55)
        }()

        VStack(spacing: 2) {
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.campusPurple)
            }
            Text(seat.seatId)
                .font(.caption.weight(seat.available ? .bold : .regular).monospacedDigit())
                .foregroundStyle(fg)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 40)
        .padding(.horizontal, 4)
        .background(bg, in: RoundedRectangle(cornerRadius: 11))
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .stroke(isHighlighted ? Color.campusBlue : .clear, lineWidth: 1.8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 11))
        .onTapGesture {
            guard !disabled else { return }
            onTap()
        }
        .onLongPressGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onToggleFavorite()
        }
    }
}

private struct PlanSelectionBar: View {
    let seat: LibraryPlanSeat?
    let isFavorite: Bool
    let heat: LibrarySeatComfort.HeatData?
    let isBooking: Bool
    let onToggleFavorite: (String) -> Void
    let onPickRecommended: (String) -> Void
    let onBook: (String) -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let seat {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("座位 \(seat.seatId)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.campusInk)
                        Button {
                            onToggleFavorite(seat.seatId)
                        } label: {
                            Image(systemName: isFavorite ? "star.fill" : "star")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isFavorite ? Color.campusOrange : Color.campusMuted)
                        }
                        .buttonStyle(.plain)
                    }
                    let comfortText = seat.available ? heat?.comfort[seat.seatId]?.label : nil
                    Text(seat.statusLabel + (comfortText.map { " · \($0)" } ?? ""))
                        .font(.caption)
                        .foregroundStyle(seat.available ? Color.campusBlue : Color.campusMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if seat.available {
                    Button {
                        onBook(seat.seatId)
                    } label: {
                        Text(isBooking ? "提交中…" : "预约此座")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Color.campusBlue, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBooking)
                }
            } else if let topPick = heat?.picks.first {
                VStack(alignment: .leading, spacing: 3) {
                    Button {
                        onPickRecommended(topPick.seatId)
                    } label: {
                        Text("推荐好座：\(topPick.seatId)（点此选中）")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.campusGreen)
                    }
                    .buttonStyle(.plain)
                    Text((heat?.comfort[topPick.seatId]?.label ?? "") + " · 绿框越深越舒适")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text("点选图中座位查看状态，双指捏合或双击缩放")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                    HStack(spacing: 10) {
                        legendDot(color: .campusGreen, text: "空闲")
                        legendDot(color: .campusOrange, text: "已预约")
                        legendDot(color: .red, text: "使用中")
                        legendDot(color: .campusBlue, text: "暂离")
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.caption2).foregroundStyle(Color.campusMuted)
        }
    }
}

// MARK: - Interactive Seat Plan Canvas (Zoom, Pan, Crop Tiles, Heatmap)

struct InteractiveSeatPlanCanvas: View {
    let layout: LibrarySeatLayout
    let images: LibraryPlanImages
    let selectedSeatId: String?
    let favorites: Set<String>
    let heat: LibrarySeatComfort.HeatData?
    let onSelect: (LibraryPlanSeat?) -> Void

    @State private var viewportSize: CGSize = .zero
    @State private var scale: CGFloat = 1.0
    @State private var homeScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var gestureBaseScale: CGFloat?
    @State private var gestureBaseOffset: CGSize?

    private var zoomedIn: Bool { scale > homeScale * 1.03 }
    private var planResetKey: String {
        "\(images.origWidth)x\(images.origHeight)-\(layout.seats.count)-\(layout.seats.first?.seatId ?? "")"
    }

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, _ in
                guard viewportSize.width > 0, viewportSize.height > 0, scale > 0 else { return }
                var ctx = context
                ctx.translateBy(x: offset.width, y: offset.height)
                ctx.scaleBy(x: scale, y: scale)

                let fullRect = CGRect(x: 0, y: 0, width: images.origWidth, height: images.origHeight)
                ctx.draw(Image(decorative: images.base, scale: 1.0, orientation: .up), in: fullRect)

                for seat in layout.seats {
                    if seat.available {
                        if favorites.contains(seat.seatId) {
                            ctx.stroke(
                                Path(seat.rect),
                                with: .color(Color.campusPurple),
                                lineWidth: 2.0 / scale
                            )
                        }
                        continue
                    }
                    if let cropped = images.croppedTile(status: seat.status, seat: seat) {
                        ctx.draw(Image(decorative: cropped, scale: 1.0, orientation: .up), in: seat.rect)
                    } else {
                        ctx.fill(Path(seat.rect), with: .color(fallbackColor(for: seat.status).opacity(0.42)))
                    }
                }

                if let heat {
                    for zone in heat.zones {
                        let color = blendColor(from: .campusGreen, to: .red, t: zone.ratio)
                            .opacity(Double(0.10 + 0.16 * zone.ratio))
                        ctx.fill(Path(roundedRect: zone.rect, cornerRadius: 6.0 / scale), with: .color(color))
                    }
                    for seat in layout.seats where seat.available {
                        if let score = heat.comfort[seat.seatId]?.score {
                            let borderColor = blendColor(from: .campusOrange, to: .campusGreen, t: score)
                            ctx.stroke(Path(seat.rect), with: .color(borderColor), lineWidth: 1.6 / scale)
                        }
                    }
                    let pad = 3.0 / scale
                    let badgeRadius = 8.0 / scale
                    for (idx, pick) in heat.picks.enumerated() {
                        let highlightRect = pick.rect.insetBy(dx: -pad, dy: -pad)
                        ctx.stroke(Path(highlightRect), with: .color(Color.campusBlue), lineWidth: 2.8 / scale)
                        let badgeCenter = CGPoint(x: highlightRect.maxX, y: highlightRect.minY)
                        let outer = CGRect(
                            x: badgeCenter.x - badgeRadius - 1.5 / scale,
                            y: badgeCenter.y - badgeRadius - 1.5 / scale,
                            width: (badgeRadius + 1.5 / scale) * 2,
                            height: (badgeRadius + 1.5 / scale) * 2
                        )
                        let inner = CGRect(
                            x: badgeCenter.x - badgeRadius,
                            y: badgeCenter.y - badgeRadius,
                            width: badgeRadius * 2,
                            height: badgeRadius * 2
                        )
                        ctx.fill(Path(ellipseIn: outer), with: .color(Color.white))
                        ctx.fill(Path(ellipseIn: inner), with: .color(Color.campusBlue))
                        let label: Text = Text("\(idx + 1)")
                            .font(.system(size: max(8, 10.0 / scale), weight: .bold))
                            .foregroundStyle(Color.white)
                        ctx.draw(label, at: badgeCenter, anchor: .center)
                    }
                }

                if let selectedSeatId, let seat = layout.seats.first(where: { $0.seatId == selectedSeatId }) {
                    let pad = 2.2 / scale
                    let rect = seat.rect.insetBy(dx: -pad, dy: -pad)
                    ctx.stroke(Path(rect), with: .color(Color.campusBlue), lineWidth: 2.6 / scale)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { location in
                withAnimation(.easeOut(duration: 0.25)) {
                    if scale > homeScale * 1.3 {
                        resetTransform(for: proxy.size)
                    } else {
                        zoom(to: min(homeScale * 8.0, scale * 2.4), around: location, viewport: proxy.size)
                    }
                }
            }
            .onTapGesture(count: 1) { location in
                onSelect(seatAt(screenPoint: location))
            }
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let start = gestureBaseScale ?? scale
                        gestureBaseScale = start
                        let anchor = CGPoint(
                            x: value.startAnchor.x * proxy.size.width,
                            y: value.startAnchor.y * proxy.size.height
                        )
                        zoom(to: start * value.magnification, around: anchor, viewport: proxy.size)
                    }
                    .onEnded { _ in
                        gestureBaseScale = nil
                        if scale < homeScale {
                            withAnimation(.easeOut(duration: 0.2)) {
                                resetTransform(for: proxy.size)
                            }
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: zoomedIn ? 4 : 10_000)
                    .onChanged { value in
                        guard zoomedIn else { return }
                        let start = gestureBaseOffset ?? offset
                        gestureBaseOffset = start
                        offset = clampOffset(
                            CGSize(
                                width: start.width + value.translation.width,
                                height: start.height + value.translation.height
                            ),
                            scale: scale,
                            viewport: proxy.size
                        )
                    }
                    .onEnded { _ in
                        gestureBaseOffset = nil
                    }
            )
            .onAppear {
                viewportSize = proxy.size
                resetTransform(for: proxy.size)
            }
            .onChange(of: proxy.size) { _, newSize in
                viewportSize = newSize
                resetTransform(for: newSize)
            }
            .onChange(of: planResetKey) { _, _ in
                resetTransform(for: proxy.size)
            }
        }
    }

    private func resetTransform(for viewport: CGSize) {
        guard viewport.width > 0, viewport.height > 0, images.origWidth > 0, images.origHeight > 0 else { return }
        let sx = viewport.width / CGFloat(images.origWidth)
        let sy = viewport.height / CGFloat(images.origHeight)
        let fit = min(sx, sy)
        homeScale = fit
        scale = fit
        offset = CGSize(
            width: (viewport.width - CGFloat(images.origWidth) * fit) / 2,
            height: (viewport.height - CGFloat(images.origHeight) * fit) / 2
        )
    }

    private func zoom(to target: CGFloat, around center: CGPoint, viewport: CGSize) {
        let clamped = min(max(target, homeScale * 0.95), homeScale * 8.0)
        guard scale > 0 else { return }
        let ratio = clamped / scale
        let rawOffset = CGSize(
            width: center.x - (center.x - offset.width) * ratio,
            height: center.y - (center.y - offset.height) * ratio
        )
        scale = clamped
        offset = clampOffset(rawOffset, scale: clamped, viewport: viewport)
    }

    private func clampOffset(_ raw: CGSize, scale: CGFloat, viewport: CGSize) -> CGSize {
        let contentW = CGFloat(images.origWidth) * scale
        let contentH = CGFloat(images.origHeight) * scale
        let x: CGFloat
        if contentW <= viewport.width {
            x = (viewport.width - contentW) / 2
        } else {
            x = min(0, max(viewport.width - contentW, raw.width))
        }
        let y: CGFloat
        if contentH <= viewport.height {
            y = (viewport.height - contentH) / 2
        } else {
            y = min(0, max(viewport.height - contentH, raw.height))
        }
        return CGSize(width: x, height: y)
    }

    private func seatAt(screenPoint: CGPoint) -> LibraryPlanSeat? {
        guard scale > 0 else { return nil }
        let ix: CGFloat = (screenPoint.x - offset.width) / scale
        let iy: CGFloat = (screenPoint.y - offset.height) / scale
        let imagePoint = CGPoint(x: ix, y: iy)
        if let direct = layout.seats.first(where: { $0.rect.contains(imagePoint) }) {
            return direct
        }
        let tolerance: CGFloat = 18.0 / scale
        var bestSeat: LibraryPlanSeat?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for seat in layout.seats {
            let dx = Double(ix - seat.center.x)
            let dy = Double(iy - seat.center.y)
            let dist = CGFloat(Foundation.hypot(dx, dy))
            let maxRadius = tolerance + max(seat.width, seat.height) * 0.5
            if dist <= maxRadius && dist < bestDist {
                bestDist = dist
                bestSeat = seat
            }
        }
        return bestSeat
    }

    private func fallbackColor(for status: Int) -> Color {
        switch status {
        case LibraryPlanSeat.booked: .campusOrange
        case LibraryPlanSeat.inside: .red
        case LibraryPlanSeat.leave: .campusBlue
        default: .gray
        }
    }

    private func blendColor(from: Color, to: Color, t: CGFloat) -> Color {
        let clamped = min(1, max(0, t))
        let c1 = UIColor(from)
        let c2 = UIColor(to)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        c1.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        c2.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(
            red: Double(r1 + (r2 - r1) * clamped),
            green: Double(g1 + (g2 - g1) * clamped),
            blue: Double(b1 + (b2 - b1) * clamped)
        )
    }
}

// MARK: - Floor Overview Map Canvas

private struct FloorPlanOverviewCanvas: View {
    let layout: LibrarySeatLayout
    let images: LibraryPlanImages
    let pickableCodes: Set<String>
    let selectedAreaCode: String
    let onPickArea: (String) -> Void

    private var boundsRect: CGRect {
        guard !layout.seats.isEmpty else {
            return CGRect(x: 0, y: 0, width: max(1, images.origWidth), height: max(1, images.origHeight))
        }
        let minX = layout.seats.map(\.left).min() ?? 0
        let minY = layout.seats.map(\.top).min() ?? 0
        let maxX = layout.seats.map(\.right).max() ?? CGFloat(images.origWidth)
        let maxY = layout.seats.map(\.bottom).max() ?? CGFloat(images.origHeight)
        let pad = max(maxX - minX, maxY - minY) * 0.06
        return CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
    }

    var body: some View {
        GeometryReader { proxy in
            let rect = boundsRect
            let s: CGFloat = min(proxy.size.width / max(1.0, rect.width), proxy.size.height / max(1.0, rect.height))
            let ox: CGFloat = proxy.size.width * 0.5 - rect.midX * s
            let oy: CGFloat = proxy.size.height * 0.5 - rect.midY * s
            let areas = layout.seats.filter { pickableCodes.contains($0.seatId) }

            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.white))
                var ctx = context
                ctx.translateBy(x: ox, y: oy)
                ctx.scaleBy(x: s, y: s)

                let fullRect = CGRect(x: 0, y: 0, width: images.origWidth, height: images.origHeight)
                ctx.draw(
                    Image(decorative: images.base, scale: 1.0, orientation: .up),
                    in: fullRect
                )
                let strokeScale: CGFloat = max(0.01, s)
                for area in areas {
                    ctx.stroke(Path(area.rect), with: .color(Color.campusBlue.opacity(0.4)), lineWidth: 1.2 / strokeScale)
                }
                if let active = areas.first(where: { $0.seatId == selectedAreaCode }) {
                    ctx.fill(Path(active.rect), with: .color(Color.campusBlue.opacity(0.22)))
                    ctx.stroke(Path(active.rect), with: .color(Color.campusBlue), lineWidth: 2.2 / strokeScale)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                handleTap(at: point, scale: s, offsetX: ox, offsetY: oy, areas: areas)
            }
        }
    }

    private func handleTap(at point: CGPoint, scale s: CGFloat, offsetX ox: CGFloat, offsetY oy: CGFloat, areas: [LibraryPlanSeat]) {
        guard s > 0 else { return }
        let ix: CGFloat = (point.x - ox) / s
        let iy: CGFloat = (point.y - oy) / s
        let p = CGPoint(x: ix, y: iy)
        if let hit = areas.first(where: { $0.rect.contains(p) }) {
            onPickArea(hit.seatId)
            return
        }
        let tol: CGFloat = 22.0 / s
        var bestArea: LibraryPlanSeat?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for area in areas {
            let dist = CGFloat(Foundation.hypot(Double(ix - area.center.x), Double(iy - area.center.y)))
            let limit = max(area.width, area.height) * 0.5 + tol
            if dist <= limit && dist < bestDist {
                bestDist = dist
                bestArea = area
            }
        }
        if let bestArea {
            onPickArea(bestArea.seatId)
        }
    }
}

// MARK: - Fullscreen Seat Plan View

private struct LibraryPlanFullscreenView: View {
    let areaName: String
    let freeText: String?
    let layout: LibrarySeatLayout
    let images: LibraryPlanImages
    @Binding var selectedSeatId: String?
    @Binding var heatEnabled: Bool
    let favorites: Set<String>
    let isBooking: Bool
    let onToggleFavorite: (String) -> Void
    let onBook: (String) -> Void
    let onClose: () -> Void

    @State private var cachedHeat: LibrarySeatComfort.HeatData?

    private func recomputeHeat() {
        cachedHeat = heatEnabled ? LibrarySeatComfort.compute(seats: layout.seats) : nil
    }

    var body: some View {
        let heat = heatEnabled ? cachedHeat : nil
        let selectedSeat = layout.seats.first { $0.seatId == selectedSeatId }

        NavigationStack {
            VStack(spacing: 0) {
                InteractiveSeatPlanCanvas(
                    layout: layout,
                    images: images,
                    selectedSeatId: selectedSeatId,
                    favorites: favorites,
                    heat: heat,
                    onSelect: { selectedSeatId = $0?.seatId }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.54, green: 0.42, blue: 0.27))

                PlanSelectionBar(
                    seat: selectedSeat,
                    isFavorite: selectedSeat.map { favorites.contains($0.seatId) } ?? false,
                    heat: heat,
                    isBooking: isBooking,
                    onToggleFavorite: onToggleFavorite,
                    onPickRecommended: { selectedSeatId = $0 },
                    onBook: onBook
                )
                .padding(16)
                .background(Color.campusSurface)
            }
            .onAppear { recomputeHeat() }
            .onChange(of: heatEnabled) { _, _ in recomputeHeat() }
            .onChange(of: layout) { _, _ in recomputeHeat() }
            .navigationTitle(areaName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        heatEnabled.toggle()
                    } label: {
                        Label(heatEnabled ? "关闭热力" : "舒适热力", systemImage: "flame.fill")
                            .foregroundStyle(heatEnabled ? Color.campusGreen : Color.campusMuted)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { onClose() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - Rules & Scan Sheets

private struct LibraryRulesSheet: View {
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.title3)
                        .foregroundStyle(Color.campusOrange)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("30 分钟入馆签到")
                            .font(.headline).foregroundStyle(Color.campusInk)
                        Text("预约成功后请在 30 分钟内到馆刷卡或线上入馆签到；超时未签到或取消预约后 30 分钟内不可再次线上预约。")
                            .font(.subheadline).foregroundStyle(Color.campusMuted)
                    }
                }

                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "map.fill")
                        .font(.title3)
                        .foregroundStyle(Color.campusBlue)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("平面图与状态说明")
                            .font(.headline).foregroundStyle(Color.campusInk)
                        Text("「空闲」可点击预约；「已预约」为待签到保留；「使用中」为已入馆就座；「暂离」为中途离开保留中。长按列表座位或点击星标可收藏常用位置。")
                            .font(.subheadline).foregroundStyle(Color.campusMuted)
                    }
                }

                Spacer(minLength: 0)

                Button {
                    onClose()
                } label: {
                    Text("知道了")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(22)
            .navigationTitle("图书馆座位预约说明")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct LibraryScanConfirmSheet: View {
    let prompt: LibraryScanPrompt
    let isBooking: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var isBlocked: Bool {
        switch prompt.status {
        case .notFound:
            return true
        case .known(let text):
            return !text.contains("空闲")
        case nil:
            return false
        }
    }

    private var statusDescription: String {
        if prompt.checking { return "正在核验座位实时状态…" }
        switch prompt.status {
        case .known(let text) where text.contains("空闲"):
            return "\(text)，可直接预约入座"
        case .known(let text):
            return "\(text)，可关闭后在平面图选择邻近空位"
        case .notFound:
            return "图书馆系统未找到该座位，请确认桌面二维码是否有效"
        case nil:
            return "暂未获取到实时状态，仍可尝试直接提交预约"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("扫码预约座位")
                    .font(.headline).foregroundStyle(Color.campusInk)
                Text("\(prompt.qr.areaName) · \(prompt.qr.seat) 号")
                    .font(.title3.bold()).foregroundStyle(Color.campusBlue)
            }

            Text(statusDescription)
                .font(.subheadline)
                .foregroundStyle(isBlocked ? Color.red : Color.campusMuted)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Button {
                    onCancel()
                } label: {
                    Text("取消")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 14))
                }

                Button {
                    onConfirm()
                } label: {
                    Text(isBooking ? "提交中…" : "确认预约")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(isBlocked ? Color.gray : Color.campusBlue, in: RoundedRectangle(cornerRadius: 14))
                }
                .disabled(isBlocked || isBooking)
            }
        }
        .padding(22)
    }
}

private struct LibraryQRScannerSheet: View {
    let onDetected: (LibrarySeatQr) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var manualInput = ""
    @State private var errorHint: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                QRScannerRepresentable(
                    shouldAccept: { raw in
                        if let parsed = LibrarySeatQr.parse(raw) {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            onDetected(parsed)
                            return true
                        }
                        errorHint = "识别到的二维码不是交大图书馆座位码，请对准桌面座位码重试。"
                        return false
                    }
                )
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.campusBlue.opacity(0.35), lineWidth: 1.5)
                )

                Text("对准图书馆书桌上的座位二维码（rg.lib.xjtu.edu.cn/qavail/…）自动识别")
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
                    .multilineTextAlignment(.center)

                VStack(alignment: .leading, spacing: 8) {
                    Text("或粘贴座位二维码链接")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                    HStack(spacing: 8) {
                        TextField("http://rg.lib.xjtu.edu.cn:8086/qavail/?seat=...", text: $manualInput)
                            .font(.caption)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(Color.campusSurface, in: RoundedRectangle(cornerRadius: 10))
                        Button("识别") {
                            if let parsed = LibrarySeatQr.parse(manualInput) {
                                onDetected(parsed)
                            } else {
                                errorHint = "链接格式不正确，需包含 seat 与 sp 参数。"
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(14)
                .campusCard()

                if let errorHint {
                    InlineMessage(text: errorHint, icon: "exclamationmark.triangle.fill")
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("扫桌面座位码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let shouldAccept: (String) -> Bool

    func makeUIViewController(context: Context) -> ScannerViewController {
        let vc = ScannerViewController()
        vc.shouldAccept = shouldAccept
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {
        uiViewController.shouldAccept = shouldAccept
    }

    final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var shouldAccept: ((String) -> Bool)?
        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "cn.xjtu.toolbox.qr.session")
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var didEmit = false
        private var isSessionConfigured = false
        private var lastInvalidRejectAt: Date = .distantPast
        private let messageLabel = UILabel()

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = UIColor(red: 0.08, green: 0.11, blue: 0.18, alpha: 1)
            messageLabel.textColor = UIColor.white.withAlphaComponent(0.8)
            messageLabel.font = .preferredFont(forTextStyle: .footnote)
            messageLabel.numberOfLines = 0
            messageLabel.textAlignment = .center
            messageLabel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(messageLabel)
            NSLayoutConstraint.activate([
                messageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
                messageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
                messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            configureCamera()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if isSessionConfigured && !didEmit {
                sessionQueue.async { [session] in
                    if !session.isRunning {
                        session.startRunning()
                    }
                }
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            sessionQueue.async { [session] in
                if session.isRunning {
                    session.stopRunning()
                }
            }
        }

        private func configureCamera() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                setupSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted { self?.setupSession() }
                        else { self?.messageLabel.text = "未授予相机权限，请在系统设置中开启相机访问或使用下方链接输入。" }
                    }
                }
            default:
                messageLabel.text = "相机不可用或未授权，请在系统设置中允许相机权限。"
            }
        }

        private func setupSession() {
            guard !isSessionConfigured else { return }
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                messageLabel.text = "当前设备无法启用摄像头扫码，请使用下方输入框。"
                return
            }
            let output = AVCaptureMetadataOutput()
            session.beginConfiguration()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                messageLabel.text = "当前设备无法启用摄像头扫码，请使用下方输入框。"
                return
            }
            session.addInput(input)
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
            session.commitConfiguration()
            isSessionConfigured = true

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.insertSublayer(preview, at: 0)
            previewLayer = preview
            messageLabel.isHidden = true

            sessionQueue.async { [session] in
                if !session.isRunning {
                    session.startRunning()
                }
            }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !didEmit,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue,
                  !value.isEmpty else { return }
            if shouldAccept?(value) == true {
                didEmit = true
                sessionQueue.async { [session] in
                    if session.isRunning {
                        session.stopRunning()
                    }
                }
            } else {
                let now = Date()
                guard now.timeIntervalSince(lastInvalidRejectAt) >= 1.5 else { return }
                lastInvalidRejectAt = now
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }
    }
}

private struct LibraryLiveActivityToggleButton: View {
    @ObservedObject var live: CampusLiveActivityStore
    let booking: LibraryMyBooking

    var body: some View {
        let isActive = (live.activeLibrarySeat != nil && live.activeLibrarySeat == booking.seatId)
        Button {
            Task {
                if isActive {
                    await live.endLibraryActivities()
                } else {
                    await live.startOrUpdateLibrary(booking: booking, force: true)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isActive ? "dot.radiowaves.left.and.right" : "rectangle.topthird.inset.filled")
                    .font(.caption2.weight(.bold))
                Text(isActive ? "灵动岛显示中 · 点击结束" : "将当前座位固定到灵动岛")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(isActive ? Color.campusGreen : Color.campusBlue)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background((isActive ? Color.campusGreen : Color.campusBlue).opacity(0.10), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
