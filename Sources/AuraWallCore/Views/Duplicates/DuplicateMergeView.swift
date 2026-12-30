import SwiftUI
import AppKit

// MARK: - 重复图片智能检测、多维画质对比与无损合并主工作台

public struct DuplicateMergeView: View {
    @Bindable var coordinator: AppCoordinator

    @State private var showingBatchMergeConfirm: Bool = false
    @State private var comparingContext: ZoomCompareContext? = nil

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    fileprivate struct ZoomCompareContext: Identifiable {
        let id = UUID()
        let group: DuplicateGroup
        let masterId: UUID
        let initialCompareTargetId: UUID
    }

    private var wallpapersById: [UUID: WallpaperItem] {
        Dictionary(coordinator.wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var folderNamesById: [UUID: String] {
        Dictionary(coordinator.watchedFolders.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    public var body: some View {
        let lookup = wallpapersById
        let folderLookup = folderNamesById
        let summary = coordinator.checkedDuplicatesSummary

        VStack(spacing: 0) {
            topControlHeader(summary: summary, lookup: lookup)
            Divider().opacity(0.6)

            if let focusId = coordinator.duplicateFocusWallpaperId,
               let focusItem = lookup[focusId] {
                focusFilterBanner(for: focusItem)
                Divider().opacity(0.5)
            }

            mainContentBody(
                summary: summary,
                lookup: lookup,
                folderLookup: folderLookup
            )
        }
        .background(AuraWallSurfaceColors.canvasBackground)
        .onAppear {
            if !coordinator.hasCompletedDuplicateScan && !coordinator.isScanningDuplicates {
                coordinator.startDuplicateScan(focusWallpaperId: coordinator.duplicateFocusWallpaperId)
            }
        }
        .sheet(item: $comparingContext) { ctx in
            DuplicateMultiZoomComparisonSheet(
                coordinator: coordinator,
                initialGroup: ctx.group,
                initialFocusId: ctx.initialCompareTargetId,
                onDismissAllHostSheets: {
                    comparingContext = nil
                }
            )
        }
        .onChange(of: coordinator.selectedSection) { _, newSection in
            if newSection != .duplicateMerger, comparingContext != nil {
                comparingContext = nil
            }
        }
        .alert("确认批量无损合并已勾选的 \(summary.groupCount) 组重复壁纸？", isPresented: $showingBatchMergeConfirm) {
            Button("确认无损合并") {
                _ = coordinator.mergeCheckedDuplicateGroups()
            }
            Button("取消", role: .cancel) {}
        } message: {
            let sizeStr = ByteCountFormatter.string(fromByteCount: summary.reclaimableBytes, countStyle: .file)
            let disposalNote = coordinator.duplicateDisposalPolicy == .moveToTrash
                ? "淘汰的 \(summary.victimCount) 张冗余副本将安全移入 macOS 废纸篓（预计释放 \(sizeStr)，随时可放回还原）。"
                : "托管库冗余拷贝将移入废纸篓，外部监听目录原文件将保留在磁盘不变并自动隐藏防重扫。"
            Text("每组将保留已选定的主图（以及组内标记为「同样保留」的图片），并 100% 自动继承待淘汰副本的收藏状态、多源标签、原站画师/作品 ID 以及固定相册与规则关联。\n\n\(disposalNote)")
        }
    }

    // MARK: - 1. 顶部策略与批量操作控制栏

    private func topControlHeader(
        summary: (groupCount: Int, victimCount: Int, reclaimableBytes: Int64),
        lookup: [UUID: WallpaperItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("重复图片检测与无损合并")
                            .font(.system(size: 19, weight: .bold))

                        if !coordinator.duplicateGroups.isEmpty {
                            Text("\(coordinator.duplicateGroups.count) 组待处理")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    Text("自动留存最高清无损原图，全量融合收藏、多源标签、画师出处与相册关联。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button {
                    coordinator.startDuplicateScan(focusWallpaperId: coordinator.duplicateFocusWallpaperId)
                } label: {
                    Label(
                        coordinator.isScanningDuplicates ? "扫描中..." : "重新扫描",
                        systemImage: "arrow.clockwise"
                    )
                }
                .controlSize(.regular)
                .disabled(coordinator.isScanningDuplicates)

                Button {
                    showingBatchMergeConfirm = true
                } label: {
                    let reclaimText = summary.reclaimableBytes > 0
                        ? " · 释放 \(ByteCountFormatter.string(fromByteCount: summary.reclaimableBytes, countStyle: .file))"
                        : ""
                    Label(
                        summary.groupCount > 0
                            ? "一键合并已选 (\(summary.groupCount) 组\(reclaimText))"
                            : "一键合并已选",
                        systemImage: "sparkles"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(coordinator.isScanningDuplicates || summary.groupCount == 0)
            }

            // 第二行：三级严格度切换胶囊 + 同画质保留位置偏好 + 淘汰文件处置策略 + 白名单维护
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(DuplicateScanStrictness.allCases) { tier in
                        let selected = (coordinator.duplicateScanStrictness == tier)
                        Button {
                            guard coordinator.duplicateScanStrictness != tier else { return }
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.duplicateScanStrictness = tier
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tier.iconName)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(tier.rawValue)
                                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? Color.accentColor : Color.clear)
                            )
                            .foregroundStyle(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .help(tier.subtitle)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .fixedSize()

                Spacer(minLength: 6)

                // 同画质存储位置保留偏好（Menu 显式加 .fixedSize() 严防 macOS 拉伸）
                Menu {
                    Section("当两张壁纸画质完全一致时的默认主图偏好") {
                        ForEach(DuplicateStoragePreference.allCases) { pref in
                            Button {
                                coordinator.duplicateStoragePreference = pref
                            } label: {
                                if coordinator.duplicateStoragePreference == pref {
                                    Label(pref.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(pref.rawValue)
                                }
                            }
                        }
                    }
                } label: {
                    Label(coordinator.duplicateStoragePreference.shortLabel, systemImage: "externaldrive.badge.checkmark")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .controlSize(.small)
                .fixedSize()
                .help("当两张图片像素与无损编码完全一致时，优先保留外部目录原位文件还是托管图库文件")

                // 淘汰副本物理文件处置策略（Menu 显式加 .fixedSize()）
                Menu {
                    Section("被合并淘汰副本的物理文件处理方式") {
                        ForEach(DuplicateDisposalPolicy.allCases) { policy in
                            Button {
                                coordinator.duplicateDisposalPolicy = policy
                            } label: {
                                if coordinator.duplicateDisposalPolicy == policy {
                                    Label("\(policy.rawValue) — \(policy.detailDescription)", systemImage: "checkmark")
                                } else {
                                    Text("\(policy.rawValue) — \(policy.detailDescription)")
                                }
                            }
                        }
                    }
                } label: {
                    Label(
                        "淘汰处理：\(coordinator.duplicateDisposalPolicy.rawValue)",
                        systemImage: coordinator.duplicateDisposalPolicy == .moveToTrash ? "trash" : "eye.slash"
                    )
                    .font(.system(size: 11.5, weight: .medium))
                }
                .controlSize(.small)
                .fixedSize()
                .help(coordinator.duplicateDisposalPolicy.detailDescription)

                // 白名单与外部隐藏记录维护菜单
                if !coordinator.ignoredDuplicatePairKeys.isEmpty || !coordinator.mergedIgnoredExternalRecords.isEmpty {
                    Menu {
                        if !coordinator.ignoredDuplicatePairKeys.isEmpty {
                            Button {
                                coordinator.resetIgnoredDuplicatePairs()
                            } label: {
                                Label("重置「忽略此组」保留白名单并重扫", systemImage: "arrow.counterclockwise")
                            }
                        }
                        if !coordinator.mergedIgnoredExternalRecords.isEmpty {
                            Button {
                                coordinator.resetMergedIgnoredExternalRecords()
                            } label: {
                                Label("清空外部目录已隐藏副本记录 (\(coordinator.mergedIgnoredExternalRecords.count / 2) 项)", systemImage: "folder.badge.plus")
                            }
                        }
                    } label: {
                        Label("忽略记录", systemImage: "list.bullet.rectangle")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 13)
        .background(AuraWallSurfaceColors.toolbarBackground)
    }

    private func focusFilterBanner(for item: WallpaperItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "scope")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("当前仅筛选与《\(item.displayTitle)》重复或视觉相似的壁纸组")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Spacer()
            Button {
                coordinator.clearDuplicateFocusFilter()
            } label: {
                Label("显示全图库全部重复项", systemImage: "xmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.08))
    }

    // MARK: - 2. 主体状态分发（扫描进度 / 零重复健康态 / 分组对比列表）

    @ViewBuilder
    private func mainContentBody(
        summary: (groupCount: Int, victimCount: Int, reclaimableBytes: Int64),
        lookup: [UUID: WallpaperItem],
        folderLookup: [UUID: String]
    ) -> some View {
        if coordinator.isScanningDuplicates {
            scanningProgressStateView
        } else if coordinator.duplicateGroups.isEmpty {
            cleanEmptyStateView(lookup: lookup)
        } else {
            VStack(spacing: 0) {
                batchSelectionSubbar(summary: summary)
                Divider().opacity(0.45)

                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: 16) {
                            ForEach(coordinator.duplicateGroups) { group in
                                let masterId = coordinator.effectiveMasterId(for: group)
                                let extraKeptIds = coordinator.additionallyKeptIds(for: group)
                                let isChecked = coordinator.checkedDuplicateGroupIds.contains(group.id)

                                DuplicateGroupCardView(
                                    coordinator: coordinator,
                                    group: group,
                                    selectedMasterId: masterId,
                                    additionallyKeptIds: extraKeptIds,
                                    isChecked: isChecked,
                                    showBatchCheckbox: true,
                                    anchorNamespacePrefix: "dup",
                                    wallpapersById: lookup,
                                    folderNamesById: folderLookup,
                                    onToggleCheck: {
                                        coordinator.toggleDuplicateGroupChecked(group.id)
                                    },
                                    onSelectMaster: { newMasterId in
                                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                        withAnimation(AuraWallAnimation.pillMicro) {
                                            coordinator.selectCustomMaster(newMasterId, forGroup: group.id)
                                        }
                                    },
                                    onOpenZoomCompare: { targetSecondId in
                                        comparingContext = ZoomCompareContext(
                                            group: group,
                                            masterId: masterId,
                                            initialCompareTargetId: targetSecondId
                                        )
                                    },
                                    onIgnoreGroup: {
                                        withAnimation(AuraWallAnimation.galleryFilter) {
                                            coordinator.ignoreDuplicateGroup(group)
                                        }
                                    },
                                    onMergeSingleGroup: {
                                        withAnimation(AuraWallAnimation.galleryFilter) {
                                            _ = coordinator.mergeDuplicateGroup(
                                                group,
                                                masterId: masterId,
                                                additionallyKeptIds: extraKeptIds
                                            )
                                        }
                                    }
                                )
                            }
                        }
                        .padding(20)
                    }
                    .onChange(of: coordinator.duplicateKeyboardScrollToken) { _, _ in
                        if let focusedId = coordinator.focusedDuplicateWallpaperId {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                scrollProxy.scrollTo("dup_tile_\(focusedId.uuidString)")
                            }
                        }
                    }
                }
            }
        }
    }

    private func batchSelectionSubbar(
        summary: (groupCount: Int, victimCount: Int, reclaimableBytes: Int64)
    ) -> some View {
        let totalGroups = coordinator.duplicateGroups.count
        let variantGroupsCount = coordinator.duplicateGroups.filter { $0.matchKind == .nearVariantOrCrop }.count

        return HStack(spacing: 10) {
            Button {
                coordinator.setAllDuplicateGroupsChecked(true, includeNearVariants: false)
            } label: {
                Text("全选高把握重复组")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .controlSize(.small)

            if variantGroupsCount > 0 {
                Button {
                    coordinator.setAllDuplicateGroupsChecked(true, includeNearVariants: true)
                } label: {
                    Text("全选全部 (\(totalGroups) 组)")
                        .font(.system(size: 11.5))
                }
                .controlSize(.small)
            }

            if !coordinator.checkedDuplicateGroupIds.isEmpty {
                Button {
                    coordinator.setAllDuplicateGroupsChecked(false)
                } label: {
                    Text("取消全选")
                        .font(.system(size: 11.5))
                }
                .controlSize(.small)
            }

            if variantGroupsCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text("含 \(variantGroupsCount) 组疑似差分/局部裁切（默认未勾选以防误合画师套图）")
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
                .padding(.leading, 4)
            }

            Spacer()

            let sizeText = ByteCountFormatter.string(fromByteCount: summary.reclaimableBytes, countStyle: .file)
            Text("已勾选 \(summary.groupCount) / \(totalGroups) 组 · 清理 \(summary.victimCount) 张副本 · 预计释放 \(sizeText)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.02))
    }

    private var scanningProgressStateView: some View {
        let done = coordinator.duplicateScanProgress.processed
        let total = max(1, coordinator.duplicateScanProgress.total)
        let fraction = min(1.0, max(0.0, Double(done) / Double(total)))

        return VStack(spacing: 16) {
            Spacer()
            BreathingSpinnerBadge(size: 78, controlSize: .large)

            Text("正在扫描并比对图库图像特征...")
                .font(.system(size: 17, weight: .semibold))

            ProgressView(value: fraction)
                .frame(width: 320)

            Text("已完成 \(done) / \(coordinator.duplicateScanProgress.total) 张（零原图解码 · 自动跳过仅云端占位项）")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            Button("取消扫描") {
                coordinator.cancelDuplicateScan()
            }
            .controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func cleanEmptyStateView(lookup: [UUID: WallpaperItem]) -> some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.13))
                    .frame(width: 82, height: 82)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(.green)
            }

            if let focusId = coordinator.duplicateFocusWallpaperId,
               let focusItem = lookup[focusId] {
                Text("未发现与《\(focusItem.displayTitle)》重复或高度相似的图片")
                    .font(.system(size: 17, weight: .semibold))
                Text("该壁纸在当前图库中是独一无二的版本。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                Button {
                    coordinator.clearDuplicateFocusFilter()
                } label: {
                    Label("扫描全图库全部重复图片", systemImage: "photo.on.rectangle.angled")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Text("图库非常整洁，未发现重复壁纸")
                    .font(.system(size: 17, weight: .semibold))
                Text("当前检测档位：「\(coordinator.duplicateScanStrictness.rawValue)」（共核验 \(coordinator.availableWallpaperCount) 张可用壁纸）")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    if coordinator.duplicateScanStrictness != .includeVariants {
                        Button {
                            coordinator.duplicateScanStrictness = .includeVariants
                        } label: {
                            Label("放宽至「包含近似与差分」深度排查", systemImage: "square.on.square.dashed")
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button {
                        coordinator.selectedSection = .allWallpapers
                    } label: {
                        Label("返回壁纸画廊", systemImage: "photo.on.rectangle.angled")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 单组重复壁纸横向画质对比与无损收益预览卡片

struct DuplicateGroupCardView: View {
    let coordinator: AppCoordinator
    let group: DuplicateGroup
    let selectedMasterId: UUID
    var additionallyKeptIds: Set<UUID> = []
    let isChecked: Bool
    let showBatchCheckbox: Bool
    var anchorNamespacePrefix: String = "dup"
    let wallpapersById: [UUID: WallpaperItem]
    let folderNamesById: [UUID: String]
    let onToggleCheck: () -> Void
    let onSelectMaster: (UUID) -> Void
    let onOpenZoomCompare: (UUID) -> Void
    let onIgnoreGroup: (() -> Void)?
    let onMergeSingleGroup: () -> Void
    var onSearchOriginal: ((WallpaperItem) -> Void)? = nil
    var onDismissHostSheetsForNavigation: (() -> Void)? = nil

    private var kindTintColor: Color {
        switch group.matchKind {
        case .exactContent: return .green
        case .sameArtworkVersion: return .teal
        case .perceptualHighConfidence: return .indigo
        case .nearVariantOrCrop: return .orange
        case .manualSelection: return .accentColor
        }
    }

    private var maxPixelsInGroup: Int {
        group.members.map(\.quality.totalPixels).max() ?? 1
    }

    private var defaultSecondaryCompareId: UUID? {
        group.members.first(where: { $0.wallpaperId != selectedMasterId })?.wallpaperId
            ?? group.members.first?.wallpaperId
    }

    var body: some View {
        let keptTotalCount = 1 + additionallyKeptIds.count
        let victimCount = group.effectiveVictimCount(
            masterId: selectedMasterId,
            additionallyKeptIds: additionallyKeptIds
        )
        let previewGain = DuplicateDetectionService.previewMergeGain(
            group: group,
            selectedMasterId: selectedMasterId,
            additionallyKeptIds: additionallyKeptIds,
            wallpapersById: wallpapersById,
            albums: coordinator.albums,
            disposalPolicy: coordinator.duplicateDisposalPolicy
        )

        VStack(alignment: .leading, spacing: 12) {
            // 1. 组头部：勾选框 + 匹配成因胶囊 + 细节放大对比 / 忽略 / 合并此组
            HStack(spacing: 10) {
                if showBatchCheckbox {
                    Button(action: onToggleCheck) {
                        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isChecked ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(isChecked ? "取消勾选此组" : "勾选此组参与批量合并")
                }

                HStack(spacing: 5) {
                    Image(systemName: group.matchKind.iconName)
                        .font(.system(size: 11, weight: .bold))
                    Text(
                        group.matchKind == .exactContent || group.matchKind == .manualSelection
                            ? group.matchKind.rawValue
                            : "\(group.matchKind.rawValue) · \(group.similarityPercent)%"
                    )
                    .font(.system(size: 11.5, weight: .bold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(kindTintColor.opacity(0.14)))
                .foregroundStyle(kindTintColor)

                Text("共 \(group.members.count) 个版本（单击选主图 · 空格预览 · 方向键切图）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if let secondId = defaultSecondaryCompareId {
                    Button {
                        onOpenZoomCompare(secondId)
                    } label: {
                        Label(
                            group.members.count >= 3 ? "放大对比 (\(group.members.count) 张)" : "放大对比细节",
                            systemImage: group.members.count >= 3 ? "rectangle.3.group.fill" : "rectangle.split.2x1.fill"
                        )
                        .font(.system(size: 11.5, weight: .medium))
                    }
                    .controlSize(.small)
                    .help("同屏放大 1.75× / 2.5× 并联动拖拽检视组内全部图片的画质细节与微差分")
                }

                if let onIgnoreGroup {
                    Button(action: onIgnoreGroup) {
                        Label("忽略（均保留）", systemImage: "hand.raised")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                    .help("将此组加入白名单同时保留所有图片，以后扫描不再提示")
                }

                Button(action: onMergeSingleGroup) {
                    if victimCount == 0 {
                        Label("确认均保留", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                    } else if keptTotalCount >= 2 {
                        Label("合并 (留 \(keptTotalCount) 删 \(victimCount))", systemImage: "arrow.triangle.merge")
                            .font(.system(size: 11.5, weight: .semibold))
                    } else {
                        Label("合并此组", systemImage: "arrow.triangle.merge")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            // 2. 无损合并资产继承与空间释放预览胶囊流（FlowTagLayout 零截断自适应换行）
            mergeGainPreviewRow(
                gain: previewGain,
                keptTotalCount: keptTotalCount,
                victimCount: victimCount
            )

            // 3. 组内候选版本并排画质对比网格（双图严格对称双栏撑满，3 图及以上自适应流式网格）
            let columns: [GridItem] = group.members.count == 2
                ? [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
                : [GridItem(.adaptive(minimum: 256, maximum: 480), spacing: 12)]
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(group.members) { member in
                    if let wp = wallpapersById[member.wallpaperId] {
                        memberComparisonTile(
                            member: member,
                            wallpaper: wp,
                            isMaster: member.wallpaperId == selectedMasterId,
                            isAdditionallyKept: additionallyKeptIds.contains(member.wallpaperId),
                            isRecommendedBest: member.wallpaperId == group.recommendedMasterId,
                            isHighestResInGroup: member.quality.totalPixels >= maxPixelsInGroup
                        )
                    }
                }
            }
            .background {
                GridContainerWidthProbe { width in
                    coordinator.measuredDuplicateGroupGridInnerWidth = width
                }
            }
        }
        .padding(15)
        .glassCard(cornerRadius: 14, isHighlighted: showBatchCheckbox && isChecked)
    }

    @ViewBuilder
    private func mergeGainPreviewRow(
        gain: DuplicateMergePreviewSummary,
        keptTotalCount: Int,
        victimCount: Int
    ) -> some View {
        FlowTagLayout(spacing: 6) {
            if keptTotalCount >= 2 {
                gainBadge(
                    icon: "checkmark.shield.fill",
                    text: victimCount > 0
                        ? "同时保留 \(keptTotalCount) 张壁纸（仅淘汰 \(victimCount) 张冗余项）"
                        : "已标记全部 \(keptTotalCount) 张壁纸均保留",
                    color: .teal
                )
            }

            if victimCount > 0 {
                if gain.reclaimableBytes > 0 {
                    let formatted = ByteCountFormatter.string(fromByteCount: gain.reclaimableBytes, countStyle: .file)
                    gainBadge(icon: "internaldrive", text: "预计释放 \(formatted)", color: .green)
                } else {
                    gainBadge(icon: "eye.slash", text: "清理冗余图库引用（保留外部文件）", color: .secondary)
                }
            }

            if gain.willInheritFavorite {
                gainBadge(icon: "heart.fill", text: "继承收藏状态", color: .pink)
            }

            if let author = gain.backfilledAuthor {
                gainBadge(icon: "paintbrush.pointed.fill", text: "补全画师 @\(author)", color: .teal)
            }

            if let artId = gain.backfilledArtworkId {
                gainBadge(icon: "link", text: "补全作品 ID #\(artId)", color: .indigo)
            } else if let origTitle = gain.backfilledOriginalTitle {
                gainBadge(icon: "character.book.closed.fill", text: "补全原名「\(origTitle.prefix(14))」", color: .indigo)
            }

            if !gain.migratedAlbumNames.isEmpty {
                let albumDesc = gain.migratedAlbumNames.joined(separator: "、")
                gainBadge(icon: "rectangle.stack.fill", text: "汇总至相册「\(albumDesc)」", color: .purple)
            }

            if !gain.addedTagNames.isEmpty {
                let previewList = gain.addedTagNames.prefix(4).map { "#\($0)" }.joined(separator: " ")
                let moreSuffix = gain.addedTagNames.count > 4 ? " 等 +\(gain.addedTagNames.count) 标签" : " (+\(gain.addedTagNames.count) 互补标签)"
                gainBadge(icon: "tag.fill", text: "吸纳 \(previewList)\(moreSuffix)", color: .accentColor)
            }

            if victimCount > 0 && !gain.hasMetadataGain {
                gainBadge(icon: "checkmark.circle.fill", text: "所选主图已包含完整标签与收藏属性", color: .secondary)
            }
        }
    }

    private func gainBadge(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.12)))
        .foregroundStyle(color)
    }

    private func memberComparisonTile(
        member: DuplicateMemberEvaluation,
        wallpaper: WallpaperItem,
        isMaster: Bool,
        isAdditionallyKept: Bool,
        isRecommendedBest: Bool,
        isHighestResInGroup: Bool
    ) -> some View {
        let isKeptAny = isMaster || isAdditionallyKept
        let isPreviewFocused: Bool = {
            if let explicitFocus = coordinator.focusedDuplicateWallpaperId {
                return explicitFocus == wallpaper.id
            }
            if anchorNamespacePrefix == "dup_manual" {
                return isMaster
            }
            return coordinator.duplicateGroups.first?.id == group.id && isMaster
        }()
        let tileAnchorKey = "\(anchorNamespacePrefix):\(wallpaper.id.uuidString)"
        let roleColor: Color = isMaster ? .green : (isAdditionallyKept ? .teal : .secondary)
        let roleIcon: String = isMaster ? "star.fill" : (isAdditionallyKept ? "checkmark.circle.fill" : "minus.circle")
        let roleText: String = {
            if isMaster {
                return isRecommendedBest ? "保留主图（最佳推荐）" : "已手动指定主图"
            } else if isAdditionallyKept {
                return "同样保留（不淘汰）"
            } else {
                return "合并后淘汰移除"
            }
        }()

        let storageText: String = {
            if wallpaper.storageType == .external {
                if let fid = wallpaper.sourceFolderId, let fname = folderNamesById[fid] {
                    return "外部目录 · \(fname)"
                }
                return "外部监听目录"
            }
            return "托管图库"
        }()

        return VStack(alignment: .leading, spacing: 9) {
            // 顶部角色状态行：主图绿色高光 / 同样保留青色徽章 / 待淘汰次要徽章 + 快捷操作与更多下拉菜单
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: roleIcon)
                        .font(.system(size: 10, weight: .bold))
                    Text(roleText)
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(isKeptAny ? roleColor.opacity(0.18) : Color.primary.opacity(0.06))
                )
                .foregroundStyle(isKeptAny ? roleColor : .secondary)

                Spacer(minLength: 4)

                if !isMaster && group.members.count >= 3 {
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.toggleAdditionallyKept(wallpaper.id, forGroup: group)
                        }
                    } label: {
                        Image(systemName: isAdditionallyKept ? "checkmark.shield.fill" : "plus.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(isAdditionallyKept ? .teal : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(isAdditionallyKept ? "取消额外保留（恢复为合并淘汰项）" : "同样保留此图（合并本组时不淘汰此图）")
                }

                Button {
                    QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                    coordinator.focusedDuplicateWallpaperId = wallpaper.id
                    QuickLookPreviewCoordinator.shared.presentQuickLook(
                        for: wallpaper,
                        anchorKey: tileAnchorKey
                    )
                } label: {
                    Image(systemName: "eye")
                        .font(.system(size: 12.5))
                        .foregroundStyle(isPreviewFocused ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help("快速查看无损原图预览 (空格) — 不改变保留主图归属")

                Button {
                    onOpenZoomCompare(wallpaper.id)
                } label: {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(
                    group.members.count >= 3
                        ? "打开全部 \(group.members.count) 张图片同屏放大细节对比"
                        : "打开双图并排放大细节对比"
                )

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([wallpaper.fileURL])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("在 Finder 中定位此文件：\(wallpaper.filePath)")

                Menu {
                    DuplicateMemberActionMenuContent(
                        coordinator: coordinator,
                        group: group,
                        wallpaper: wallpaper,
                        selectedMasterId: selectedMasterId,
                        isAdditionallyKept: isAdditionallyKept,
                        onSelectMaster: onSelectMaster,
                        onOpenZoomCompare: onOpenZoomCompare,
                        onSearchOriginal: onSearchOriginal,
                        onDismissHostSheetsForNavigation: onDismissHostSheetsForNavigation
                    )
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("打开此图片的操作下拉菜单（也可直接在图片上点击右键）")
            }

            // 严格锁定边界的缩略图容器（Color.clear + overlay + clipped 防超长竖图或带鱼屏溢出；双击直接预览原图而不改变主图）
            Color.clear
                .frame(height: 146)
                .overlay {
                    AsyncThumbnailView(
                        fileURL: wallpaper.fileURL,
                        fileHash: wallpaper.fileHash,
                        primaryHex: wallpaper.primaryHex,
                        tier: .preview,
                        contentMode: .fill,
                        focalPoint: wallpaper.resolvedFocalPoint
                    )
                    .allowsHitTesting(false)
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .background {
                    if isPreviewFocused {
                        QuickLookSelectedCardAnchor(
                            anchorKey: tileAnchorKey,
                            layout: .aspectFill(topCornerRadius: 9, bottomCornerRadius: 9)
                        )
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if wallpaper.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.pink)
                            .padding(5)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .padding(7)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                        .allowsHitTesting(false)
                )

            // 作品标题与原始文件名
            VStack(alignment: .leading, spacing: 2) {
                Text(wallpaper.displayTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(isKeptAny ? .primary : .secondary)

                Text(wallpaper.localFileName)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            // 多维画质、存储来源与元数据规格胶囊流
            FlowTagLayout(spacing: 5) {
                // 1. 分辨率胶囊
                specChip(
                    text: "\(wallpaper.formattedDimensions) (\(wallpaper.resolutionTier.rawValue))",
                    tint: isHighestResInGroup ? .green : .secondary,
                    highlighted: isHighestResInGroup
                )

                // 2. 64 字节魔数真实无损/有损编码胶囊
                if member.quality.encoding != .unknown {
                    specChip(
                        text: member.quality.encoding.badgeLabel,
                        tint: member.quality.encoding.isLossless ? .green : .orange,
                        highlighted: member.quality.encoding.isLossless
                    )
                }

                // 3. 文件体积
                specChip(
                    text: wallpaper.formattedFileSize,
                    tint: .secondary,
                    highlighted: false
                )

                // 4. 存储位置（外部监听目录 vs 托管图库）
                specChip(
                    text: storageText,
                    tint: wallpaper.storageType == .external ? .blue : .secondary,
                    highlighted: wallpaper.storageType == .external
                )

                // 5. 原站溯源与标签数量微标
                if let artId = wallpaper.artworkId, !artId.isEmpty {
                    specChip(
                        text: "\(wallpaper.sourcePlatform.displayName) #\(artId)",
                        tint: .indigo,
                        highlighted: true
                    )
                }

                let liveTagCount = wallpaper.tags.count
                if liveTagCount > 0 {
                    specChip(
                        text: "\(liveTagCount) 标签",
                        tint: .secondary,
                        highlighted: false
                    )
                }
            }
        }
        .padding(11)
        .id("dup_tile_\(wallpaper.id.uuidString)")
        .nativeCardClick(
            onSingleClick: {
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                onSelectMaster(wallpaper.id)
            },
            onDoubleClick: {
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                coordinator.focusedDuplicateWallpaperId = wallpaper.id
                QuickLookPreviewCoordinator.shared.presentQuickLook(
                    for: wallpaper,
                    anchorKey: tileAnchorKey
                )
            }
        )
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isKeptAny ? roleColor.opacity(0.055) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isPreviewFocused
                        ? Color.accentColor.opacity(0.88)
                        : (isKeptAny ? roleColor.opacity(0.68) : Color.primary.opacity(0.09)),
                    lineWidth: isPreviewFocused ? 2.0 : (isMaster ? 1.8 : (isAdditionallyKept ? 1.55 : 1))
                )
                .allowsHitTesting(false)
        )
        .help("单击选为保留主图 · 双击或按空格快速查看原图细节")
        .contextMenu {
            DuplicateMemberActionMenuContent(
                coordinator: coordinator,
                group: group,
                wallpaper: wallpaper,
                selectedMasterId: selectedMasterId,
                isAdditionallyKept: isAdditionallyKept,
                onSelectMaster: onSelectMaster,
                onOpenZoomCompare: onOpenZoomCompare,
                onSearchOriginal: onSearchOriginal,
                onDismissHostSheetsForNavigation: onDismissHostSheetsForNavigation
            )
        }
        .opacity(coordinator.deletingWallpaperModes[wallpaper.id] != nil ? 0.08 : 1.0)
        .scaleEffect(coordinator.deletingWallpaperModes[wallpaper.id] != nil ? 0.86 : 1.0)
        .blur(radius: coordinator.deletingWallpaperModes[wallpaper.id] != nil ? 3.5 : 0)
        .allowsHitTesting(coordinator.deletingWallpaperModes[wallpaper.id] == nil)
    }

    private func specChip(text: String, tint: Color, highlighted: Bool) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: highlighted ? .semibold : .medium))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule().fill(highlighted ? tint.opacity(0.14) : Color.primary.opacity(0.055))
            )
            .foregroundStyle(highlighted ? tint : .secondary)
    }
}

// MARK: - 单张候选图片右键上下文菜单与快捷下拉菜单复用内容

private struct DuplicateMemberActionMenuContent: View {
    let coordinator: AppCoordinator
    let group: DuplicateGroup
    let wallpaper: WallpaperItem
    let selectedMasterId: UUID
    let isAdditionallyKept: Bool
    let onSelectMaster: (UUID) -> Void
    let onOpenZoomCompare: ((UUID) -> Void)?
    var onSearchOriginal: ((WallpaperItem) -> Void)? = nil
    var onDismissHostSheetsForNavigation: (() -> Void)? = nil

    private var isMaster: Bool {
        wallpaper.id == selectedMasterId
    }

    var body: some View {
        // 1. 去重保留决策与组内调整
        if !isMaster {
            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    onSelectMaster(wallpaper.id)
                }
            } label: {
                Label("设为主保留图（吸收淘汰项属性）", systemImage: "star.fill")
            }

            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.toggleAdditionallyKept(wallpaper.id, forGroup: group)
                }
            } label: {
                Label(
                    isAdditionallyKept ? "取消额外保留（恢复为待淘汰）" : "同样保留此图（合并时不淘汰）",
                    systemImage: isAdditionallyKept ? "minus.circle" : "checkmark.shield"
                )
            }
        }

        if group.members.count >= 3 {
            Button {
                withAnimation(AuraWallAnimation.galleryFilter) {
                    coordinator.excludeMemberFromDuplicateGroup(wallpaper.id, in: group)
                }
            } label: {
                Label("移出本组单独保留（不再与本组提示重复）", systemImage: "arrow.up.right.circle")
            }
        }

        Divider()

        // 2. 单张即时无损淘汰（精准满足“删掉这一张，保留另外几张”）
        if group.members.count >= 3 {
            let remainingCount = group.members.count - 1
            Button {
                withAnimation(AuraWallAnimation.galleryFilter) {
                    _ = coordinator.eliminateSingleDuplicateMember(
                        wallpaper.id,
                        in: group,
                        preferredMasterId: selectedMasterId,
                        keepAllRemainingAndFinishGroup: true
                    )
                }
            } label: {
                Label(
                    "仅淘汰此图，其余 \(remainingCount) 张全部保留",
                    systemImage: "checkmark.circle.fill"
                )
            }
        }

        Button {
            withAnimation(AuraWallAnimation.galleryFilter) {
                _ = coordinator.eliminateSingleDuplicateMember(
                    wallpaper.id,
                    in: group,
                    preferredMasterId: selectedMasterId,
                    keepAllRemainingAndFinishGroup: false
                )
            }
        } label: {
            Label(
                isMaster
                    ? "仅淘汰移除此图（属性转交次优保留图）"
                    : "仅淘汰移除此图（标签与收藏合并至主图）",
                systemImage: "arrow.triangle.merge"
            )
        }

        Divider()

        // 3. 多图放大对比与快速预览
        if let onOpenZoomCompare {
            Button {
                onOpenZoomCompare(wallpaper.id)
            } label: {
                Label(
                    group.members.count >= 3
                        ? "多图同屏放大对比细节 (\(group.members.count) 张)..."
                        : "并排放大对比细节...",
                    systemImage: group.members.count >= 3 ? "rectangle.3.group" : "rectangle.split.2x1"
                )
            }
        }

        Button {
            QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
            coordinator.focusedDuplicateWallpaperId = wallpaper.id
            coordinator.selectedWallpaperId = wallpaper.id
            let prefix = (coordinator.manualMergeSheetGroup?.id == group.id) ? "dup_manual" : "dup"
            QuickLookPreviewCoordinator.shared.presentQuickLook(
                for: wallpaper,
                anchorKey: "\(prefix):\(wallpaper.id.uuidString)"
            )
        } label: {
            Label("快速查看原图预览 (空格)", systemImage: "eye")
        }

        Divider()

        // 4. 常用壁纸操作与文件/画廊定位
        Button {
            coordinator.toggleFavorite(wallpaper)
        } label: {
            Label(
                wallpaper.isFavorite ? "取消收藏" : "加入收藏",
                systemImage: wallpaper.isFavorite ? "heart.slash" : "heart"
            )
        }

        Button {
            coordinator.applyWallpaperManually(wallpaper, scalingMode: .fill)
        } label: {
            Label("设为全部屏幕壁纸", systemImage: "desktopcomputer")
        }

        Button {
            NSWorkspace.shared.activateFileViewerSelecting([wallpaper.fileURL])
        } label: {
            Label("在 Finder 中显示原文件", systemImage: "folder")
        }

        Button {
            onDismissHostSheetsForNavigation?()
            coordinator.revealWallpaperInGallery(wallpaper)
        } label: {
            Label("在壁纸画廊中定位并查看详情", systemImage: "photo.on.rectangle.angled")
        }

        if let pageUrl = wallpaper.sourcePageUrl, let url = URL(string: pageUrl) {
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                Label("在浏览器打开来源网页", systemImage: "safari")
            }
        }

        Button {
            if let onSearchOriginal {
                onSearchOriginal(wallpaper)
            } else {
                coordinator.searchingOriginalWallpaper = wallpaper
            }
        } label: {
            Label("全网搜高清原图与原始出处...", systemImage: "sparkle.magnifyingglass")
        }

        Divider()

        // 5. 直接物理删除或仅移除引用（不向主图合并标签与收藏，带灵境消融退场动画与撤回支持）
        if wallpaper.storageType == .external {
            Button {
                coordinator.trashSingleWallpaperFromDuplicateViewAnimated(wallpaper, forceMoveToTrash: false)
            } label: {
                Label("仅移除此图引用（保留原文件，不合并属性）", systemImage: "minus.circle")
            }

            Button(role: .destructive) {
                coordinator.trashSingleWallpaperFromDuplicateViewAnimated(wallpaper, forceMoveToTrash: true)
            } label: {
                Label("直接删除原文件并移至废纸篓（不合并属性）", systemImage: "trash")
            }
        } else {
            Button(role: .destructive) {
                coordinator.trashSingleWallpaperFromDuplicateViewAnimated(wallpaper, forceMoveToTrash: true)
            } label: {
                Label("直接删除此图并移至废纸篓（不合并属性）", systemImage: "trash")
            }
        }
    }
}

// MARK: - 画廊手动多选壁纸对比与无损合并模态弹窗

public struct ManualDuplicateMergeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let initialGroup: DuplicateGroup

    @State private var comparingTargetId: UUID? = nil
    @State private var nestedSearchingOriginalWallpaper: WallpaperItem? = nil

    public init(coordinator: AppCoordinator, group: DuplicateGroup) {
        self.coordinator = coordinator
        self.initialGroup = group
    }

    private var activeGroup: DuplicateGroup {
        if let liveManual = coordinator.manualMergeSheetGroup, liveManual.id == initialGroup.id {
            return liveManual
        }
        return initialGroup
    }

    private var wallpapersById: [UUID: WallpaperItem] {
        Dictionary(coordinator.wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var folderNamesById: [UUID: String] {
        Dictionary(coordinator.watchedFolders.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    public var body: some View {
        let group = activeGroup
        let lookup = wallpapersById
        let folderLookup = folderNamesById
        let masterId = coordinator.effectiveMasterId(for: group)
        let extraKeptIds = coordinator.additionallyKeptIds(for: group)
        let keptTotal = 1 + extraKeptIds.count
        let victimCount = group.effectiveVictimCount(masterId: masterId, additionallyKeptIds: extraKeptIds)

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.merge")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                Text("对比并无损合并所选的 \(group.members.count) 张壁纸")
                    .font(.system(size: 15, weight: .bold))

                Spacer()

                Menu {
                    ForEach(DuplicateDisposalPolicy.allCases) { policy in
                        Button {
                            coordinator.duplicateDisposalPolicy = policy
                        } label: {
                            if coordinator.duplicateDisposalPolicy == policy {
                                Label(policy.rawValue, systemImage: "checkmark")
                            } else {
                                Text(policy.rawValue)
                            }
                        }
                    }
                } label: {
                    Label("淘汰处理：\(coordinator.duplicateDisposalPolicy.rawValue)", systemImage: "trash")
                        .font(.system(size: 11.5))
                }
                .controlSize(.small)
                .fixedSize()

                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(15)
            .background(AuraWallSurfaceColors.toolbarBackground)

            Divider()

            ScrollView {
                DuplicateGroupCardView(
                    coordinator: coordinator,
                    group: group,
                    selectedMasterId: masterId,
                    additionallyKeptIds: extraKeptIds,
                    isChecked: true,
                    showBatchCheckbox: false,
                    anchorNamespacePrefix: "dup_manual",
                    wallpapersById: lookup,
                    folderNamesById: folderLookup,
                    onToggleCheck: {},
                    onSelectMaster: { newId in
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.selectCustomMaster(newId, forGroup: group.id)
                        }
                    },
                    onOpenZoomCompare: { targetId in
                        comparingTargetId = targetId
                    },
                    onIgnoreGroup: nil,
                    onMergeSingleGroup: {
                        performConfirmMerge(group: group, masterId: masterId, extraKeptIds: extraKeptIds)
                    },
                    onSearchOriginal: { targetWP in
                        nestedSearchingOriginalWallpaper = targetWP
                    },
                    onDismissHostSheetsForNavigation: {
                        nestedSearchingOriginalWallpaper = nil
                        coordinator.manualMergeSheetGroup = nil
                        dismiss()
                    }
                )
                .padding(18)
            }

            Divider()

            HStack {
                Text(
                    keptTotal >= 2
                        ? "提示：将同时保留 \(keptTotal) 张已标记壁纸，仅清理其余 \(victimCount) 张副本并将其标签、收藏与相册汇总至主图。"
                        : "提示：合并后将保留绿色主图（右键图片可单独淘汰某张或标记多张同时保留），其余副本属性全部汇总至主图。"
                )
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)

                Spacer()

                Button("取消") { dismiss() }
                    .controlSize(.regular)

                Button {
                    performConfirmMerge(group: group, masterId: masterId, extraKeptIds: extraKeptIds)
                } label: {
                    Label(
                        victimCount == 0
                            ? "确认全部保留"
                            : (keptTotal >= 2 ? "保留 \(keptTotal) 张并合并" : "确认无损合并"),
                        systemImage: "checkmark.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .padding(14)
            .background(AuraWallSurfaceColors.toolbarBackground)
        }
        .overlay(alignment: .bottom) {
            if let message = coordinator.toastMessage {
                ToastBannerView(
                    message: message,
                    leadingVisual: coordinator.toastLeadingVisual,
                    actionTitle: coordinator.toastAction?.title,
                    actionIcon: coordinator.toastAction?.iconName,
                    onAction: coordinator.toastAction != nil ? {
                        coordinator.triggerToastAction()
                    } : nil,
                    onDismiss: {
                        coordinator.dismissToast()
                    },
                    onHoverChanged: { hovering in
                        coordinator.setToastHovered(hovering)
                    }
                )
                .padding(.bottom, 58)
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .bottom)
                            .combined(with: .scale(scale: 0.92, anchor: .bottom))
                            .combined(with: .opacity),
                        removal: .move(edge: .bottom)
                            .combined(with: .scale(scale: 0.95, anchor: .bottom))
                            .combined(with: .opacity)
                    )
                )
            }
        }
        .frame(width: 880, height: 570)
        .dismissSheetOnOutsideClick()
        .sheet(
            isPresented: Binding(
                get: { comparingTargetId != nil },
                set: { if !$0 { comparingTargetId = nil } }
            )
        ) {
            if let targetId = comparingTargetId {
                DuplicateMultiZoomComparisonSheet(
                    coordinator: coordinator,
                    initialGroup: group,
                    initialFocusId: targetId,
                    onDismissAllHostSheets: {
                        comparingTargetId = nil
                        coordinator.manualMergeSheetGroup = nil
                        dismiss()
                    }
                )
            }
        }
        .sheet(item: $nestedSearchingOriginalWallpaper) { targetWP in
            OriginalSearchSheet(
                coordinator: coordinator,
                wallpaper: targetWP,
                onNavigateToMainSection: {
                    nestedSearchingOriginalWallpaper = nil
                    coordinator.manualMergeSheetGroup = nil
                    dismiss()
                }
            )
        }
        .onChange(of: group.members.map(\.wallpaperId)) { _, currentIds in
            if let nested = nestedSearchingOriginalWallpaper, !lookup.keys.contains(nested.id) && !currentIds.contains(nested.id) {
                nestedSearchingOriginalWallpaper = nil
            }
        }
    }

    private func performConfirmMerge(group: DuplicateGroup, masterId: UUID, extraKeptIds: Set<UUID>) {
        _ = coordinator.mergeDuplicateGroup(
            group,
            masterId: masterId,
            additionallyKeptIds: extraKeptIds
        )
        coordinator.clearMultiSelection()
        dismiss()
    }
}

// MARK: - 多图同屏联动细节对比与单张灵活保留/淘汰工作台（支持 2~N 张同屏网格 & 双图专注 & 跨图同步缩放平移）

public struct DuplicateMultiZoomComparisonSheet: View {
    public enum ZoomScaleOption: CGFloat, CaseIterable, Identifiable {
        case fit = 1.0
        case zoom175x = 1.75
        case zoom25x = 2.5

        public var id: CGFloat { rawValue }
        public var label: String {
            switch self {
            case .fit: return "适应窗口"
            case .zoom175x: return "1.75× 细节"
            case .zoom25x: return "2.5× 纹理"
            }
        }
    }

    public enum ComparisonLayoutMode: String, CaseIterable, Identifiable {
        case allSimultaneous
        case pairFocus

        public var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let initialGroup: DuplicateGroup
    let wasTrackedInCoordinator: Bool
    private let onDismissAllHostSheets: (() -> Void)?

    @State private var layoutMode: ComparisonLayoutMode = .allSimultaneous
    @State private var zoomOption: ZoomScaleOption = .fit
    @State private var panOffset: CGSize = .zero
    @State private var dragBasePan: CGSize? = nil
    @State private var pairLeftId: UUID
    @State private var pairRightId: UUID
    @State private var focusedZoomWallpaperId: UUID
    @State private var quickLookSessionId: UUID = UUID()
    @State private var nestedSearchingOriginalWallpaper: WallpaperItem? = nil

    public init(
        coordinator: AppCoordinator,
        initialGroup: DuplicateGroup,
        initialFocusId: UUID? = nil,
        onDismissAllHostSheets: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.initialGroup = initialGroup
        self.onDismissAllHostSheets = onDismissAllHostSheets
        let tracked = coordinator.duplicateGroups.contains(where: { $0.id == initialGroup.id })
            || (coordinator.manualMergeSheetGroup?.id == initialGroup.id)
        self.wasTrackedInCoordinator = tracked

        let masterId = coordinator.effectiveMasterId(for: initialGroup)
        let defaultRight: UUID = {
            if let focus = initialFocusId, focus != masterId,
               initialGroup.members.contains(where: { $0.wallpaperId == focus }) {
                return focus
            }
            return initialGroup.members.first(where: { $0.wallpaperId != masterId })?.wallpaperId
                ?? masterId
        }()
        self._pairLeftId = State(initialValue: masterId)
        self._pairRightId = State(initialValue: defaultRight)
        self._focusedZoomWallpaperId = State(initialValue: initialFocusId ?? masterId)
    }

    private var liveGroupFromCoordinator: DuplicateGroup? {
        if let found = coordinator.duplicateGroups.first(where: { $0.id == initialGroup.id }) {
            return found
        }
        if let manual = coordinator.manualMergeSheetGroup, manual.id == initialGroup.id {
            return manual
        }
        return nil
    }

    private var activeGroup: DuplicateGroup {
        liveGroupFromCoordinator ?? initialGroup
    }

    private var wallpapersById: [UUID: WallpaperItem] {
        Dictionary(coordinator.wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public var body: some View {
        let lookup = wallpapersById
        let group = activeGroup
        let validMembers = group.members.filter { lookup[$0.wallpaperId] != nil }
        let masterId = coordinator.effectiveMasterId(for: group)
        let extraKeptIds = coordinator.additionallyKeptIds(for: group)
        let keptTotal = 1 + extraKeptIds.count
        let victimCount = group.effectiveVictimCount(masterId: masterId, additionallyKeptIds: extraKeptIds)
        let isMultiGroup = validMembers.count >= 3

        VStack(spacing: 0) {
            // 1. 顶部多图对比控制栏
            HStack(spacing: 10) {
                Label(
                    isMultiGroup
                        ? "多图同屏画质与微差分对比（共 \(validMembers.count) 张）"
                        : "重复/差分壁纸画质与细节并排对比",
                    systemImage: isMultiGroup ? "rectangle.3.group.fill" : "rectangle.split.2x1.fill"
                )
                .font(.system(size: 14, weight: .bold))
                .lineLimit(1)

                if isMultiGroup {
                    HStack(spacing: 3) {
                        layoutModeTabButton(
                            mode: .allSimultaneous,
                            title: "全部同屏 (\(validMembers.count) 张)",
                            icon: validMembers.count == 4 ? "square.grid.2x2.fill" : "rectangle.3.group.fill"
                        )
                        layoutModeTabButton(
                            mode: .pairFocus,
                            title: "双图专注",
                            icon: "rectangle.split.2x1.fill"
                        )
                    }
                    .padding(2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .fixedSize()
                }

                Spacer(minLength: 6)

                Picker("缩放倍率", selection: $zoomOption) {
                    ForEach(ZoomScaleOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 224)
                .controlSize(.small)
                .onChange(of: zoomOption) { _, newZoom in
                    if newZoom == .fit {
                        panOffset = .zero
                        dragBasePan = nil
                    }
                }

                if zoomOption != .fit && (abs(panOffset.width) > 0.01 || abs(panOffset.height) > 0.01) {
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            panOffset = .zero
                            dragBasePan = nil
                        }
                    } label: {
                        Label("重置居中", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 11))
                    }
                    .controlSize(.small)
                }

                if !isMultiGroup || layoutMode == .pairFocus {
                    Button {
                        let tmp = pairLeftId
                        pairLeftId = pairRightId
                        pairRightId = tmp
                        if group.members.contains(where: { $0.wallpaperId == pairLeftId }) {
                            coordinator.selectCustomMaster(pairLeftId, forGroup: group.id)
                        }
                    } label: {
                        Label("交换左右", systemImage: "arrow.left.arrow.right")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                }

                if let activePreviewWP = lookup[focusedZoomWallpaperId] ?? validMembers.first.flatMap({ lookup[$0.wallpaperId] }) {
                    Button {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        focusedZoomWallpaperId = activePreviewWP.id
                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                            for: activePreviewWP,
                            anchorKey: "dup_zoom:\(activePreviewWP.id.uuidString)"
                        )
                    } label: {
                        Label("预览原图 (空格)", systemImage: "eye")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                    .help("对当前高亮面板唤起 macOS 原生快速查看预览 100% 原图（支持 ← / → 切换面板）")
                }

                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(AuraWallSurfaceColors.toolbarBackground)

            Divider()

            // 2. 主对比视口（默认展示组内全部图片同屏并排/自适应网格；亦支持双图专注特写）
            Group {
                if isMultiGroup && layoutMode == .allSimultaneous {
                    simultaneousAllMembersCanvas(
                        members: validMembers,
                        group: group,
                        masterId: masterId,
                        extraKeptIds: extraKeptIds,
                        lookup: lookup
                    )
                } else {
                    pairFocusCanvas(
                        members: validMembers,
                        group: group,
                        masterId: masterId,
                        extraKeptIds: extraKeptIds,
                        lookup: lookup
                    )
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // 3. 底部提示、双图选片条与合并/保留动作栏
            HStack(spacing: 10) {
                if isMultiGroup && layoutMode == .pairFocus {
                    Text("切换右侧对比图：")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    ForEach(validMembers.filter { $0.wallpaperId != effectivePairLeftId(in: validMembers, masterId: masterId) }) { other in
                        if let wp = lookup[other.wallpaperId] {
                            let active = effectivePairRightId(in: validMembers, masterId: masterId) == other.wallpaperId
                            Button {
                                pairRightId = other.wallpaperId
                            } label: {
                                Text(wp.localFileName)
                                    .font(.system(size: 11, weight: active ? .bold : .regular))
                                    .lineLimit(1)
                                    .frame(maxWidth: 150)
                            }
                            .controlSize(.small)
                        }
                    }
                } else if zoomOption != .fit {
                    Label("按住任意放大画面拖拽可跨图同步平移视角；右键图片可单独淘汰该图或保留多张", systemImage: "hand.draw")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("当前将保留 \(keptTotal) 张、淘汰 \(victimCount) 张（在任意图片上右键可一键「仅淘汰此图并保留其余全部」）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if group.matchKind != .manualSelection {
                    Button {
                        coordinator.ignoreDuplicateGroup(group)
                        dismiss()
                    } label: {
                        Label("全部保留（加入白名单）", systemImage: "hand.raised")
                    }
                    .controlSize(.small)
                }

                Button {
                    _ = coordinator.mergeDuplicateGroup(
                        group,
                        masterId: masterId,
                        additionallyKeptIds: extraKeptIds
                    )
                    if group.matchKind == .manualSelection {
                        coordinator.clearMultiSelection()
                    }
                    dismiss()
                } label: {
                    if victimCount == 0 {
                        Label("确认全部保留 (\(keptTotal) 张)", systemImage: "checkmark.circle.fill")
                    } else if keptTotal >= 2 {
                        Label("保留 \(keptTotal) 张并合并淘汰 \(victimCount) 张", systemImage: "arrow.triangle.merge")
                    } else {
                        Label("保留主图并合并淘汰 \(victimCount) 张", systemImage: "arrow.triangle.merge")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(AuraWallSurfaceColors.toolbarBackground)
        }
        .frame(
            width: initialGroup.members.count >= 3 ? 1100 : 940,
            height: initialGroup.members.count >= 4 ? 680 : (initialGroup.members.count == 3 ? 640 : 590)
        )
        .dismissSheetOnOutsideClick()
        .sheet(item: $nestedSearchingOriginalWallpaper) { targetWP in
            OriginalSearchSheet(
                coordinator: coordinator,
                wallpaper: targetWP,
                onNavigateToMainSection: {
                    nestedSearchingOriginalWallpaper = nil
                    onDismissAllHostSheets?()
                    dismiss()
                }
            )
        }
        .onAppear {
            registerZoomQuickLookSession()
        }
        .onDisappear {
            QuickLookPreviewCoordinator.shared.popSheetPreviewSession(id: quickLookSessionId)
        }
        .onChange(of: focusedZoomWallpaperId) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: liveGroupFromCoordinator == nil) { _, isNowRemoved in
            if wasTrackedInCoordinator && isNowRemoved {
                dismiss()
            }
        }
        .onChange(of: validMembers.map(\.wallpaperId)) { _, currentIds in
            if let nested = nestedSearchingOriginalWallpaper,
               !lookup.keys.contains(nested.id) && !currentIds.contains(nested.id) {
                nestedSearchingOriginalWallpaper = nil
            }
            if currentIds.count < 2 && wasTrackedInCoordinator {
                dismiss()
                return
            }
            if !currentIds.contains(pairLeftId) {
                pairLeftId = masterId
            }
            if !currentIds.contains(pairRightId) || pairRightId == pairLeftId {
                pairRightId = currentIds.first(where: { $0 != pairLeftId }) ?? masterId
            }
            if !currentIds.contains(focusedZoomWallpaperId) {
                focusedZoomWallpaperId = currentIds.first ?? masterId
            }
        }
    }

    private func visibleOrderedZoomIds(
        members: [DuplicateMemberEvaluation],
        masterId: UUID,
        isMultiGroup: Bool
    ) -> [UUID] {
        if !isMultiGroup || layoutMode == .pairFocus {
            let left = effectivePairLeftId(in: members, masterId: masterId)
            let right = effectivePairRightId(in: members, masterId: masterId)
            return left == right ? [left] : [left, right]
        }
        return members.map(\.wallpaperId)
    }

    private func registerZoomQuickLookSession() {
        let sid = quickLookSessionId
        QuickLookPreviewCoordinator.shared.pushSheetPreviewSession(
            QuickLookPreviewCoordinator.SheetPreviewSession(
                id: sid,
                resolveSubject: {
                    let lookup = wallpapersById
                    let group = activeGroup
                    let validMembers = group.members.filter { lookup[$0.wallpaperId] != nil }
                    guard !validMembers.isEmpty else { return nil }
                    let masterId = coordinator.effectiveMasterId(for: group)
                    let visibleIds = visibleOrderedZoomIds(
                        members: validMembers,
                        masterId: masterId,
                        isMultiGroup: validMembers.count >= 3
                    )
                    let resolvedId = visibleIds.contains(focusedZoomWallpaperId)
                        ? focusedZoomWallpaperId
                        : (visibleIds.first ?? masterId)
                    guard let wp = lookup[resolvedId] else { return nil }
                    return .localWallpaper(wp, anchorKey: "dup_zoom:\(wp.id.uuidString)")
                },
                navigateSelection: { direction in
                    let lookup = wallpapersById
                    let group = activeGroup
                    let validMembers = group.members.filter { lookup[$0.wallpaperId] != nil }
                    let masterId = coordinator.effectiveMasterId(for: group)
                    let isMulti = validMembers.count >= 3
                    let visibleIds = visibleOrderedZoomIds(
                        members: validMembers,
                        masterId: masterId,
                        isMultiGroup: isMulti
                    )
                    guard !visibleIds.isEmpty else { return false }
                    let curIdx = visibleIds.firstIndex(of: focusedZoomWallpaperId) ?? 0
                    let columns: Int
                    if !isMulti || layoutMode == .pairFocus || visibleIds.count <= 3 {
                        columns = visibleIds.count
                    } else if visibleIds.count == 4 {
                        columns = 2
                    } else {
                        columns = 3
                    }
                    guard let nextIdx = QuickLookPreviewCoordinator.computeGridNavigationIndex(
                        currentIndex: curIdx,
                        itemCount: visibleIds.count,
                        columns: columns,
                        direction: direction
                    ) else {
                        return false
                    }
                    focusedZoomWallpaperId = visibleIds[nextIdx]
                    return true
                }
            )
        )
    }

    private func layoutModeTabButton(
        mode: ComparisonLayoutMode,
        title: String,
        icon: String
    ) -> some View {
        let selected = (layoutMode == mode)
        return Button {
            withAnimation(AuraWallAnimation.pillMicro) {
                layoutMode = mode
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Color.accentColor : Color.clear)
            )
            .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func effectivePairLeftId(in validMembers: [DuplicateMemberEvaluation], masterId: UUID) -> UUID {
        if validMembers.contains(where: { $0.wallpaperId == pairLeftId }) {
            return pairLeftId
        }
        return masterId
    }

    private func effectivePairRightId(in validMembers: [DuplicateMemberEvaluation], masterId: UUID) -> UUID {
        let leftId = effectivePairLeftId(in: validMembers, masterId: masterId)
        if pairRightId != leftId && validMembers.contains(where: { $0.wallpaperId == pairRightId }) {
            return pairRightId
        }
        return validMembers.first(where: { $0.wallpaperId != leftId })?.wallpaperId ?? leftId
    }

    @ViewBuilder
    private func pairFocusCanvas(
        members: [DuplicateMemberEvaluation],
        group: DuplicateGroup,
        masterId: UUID,
        extraKeptIds: Set<UUID>,
        lookup: [UUID: WallpaperItem]
    ) -> some View {
        let leftId = effectivePairLeftId(in: members, masterId: masterId)
        let rightId = effectivePairRightId(in: members, masterId: masterId)

        HStack(spacing: 12) {
            if let leftWP = lookup[leftId] {
                zoomPane(
                    wallpaper: leftWP,
                    evaluation: members.first(where: { $0.wallpaperId == leftId }),
                    group: group,
                    selectedMasterId: masterId,
                    isAdditionallyKept: extraKeptIds.contains(leftId)
                )
            }
            if rightId != leftId, let rightWP = lookup[rightId] {
                zoomPane(
                    wallpaper: rightWP,
                    evaluation: members.first(where: { $0.wallpaperId == rightId }),
                    group: group,
                    selectedMasterId: masterId,
                    isAdditionallyKept: extraKeptIds.contains(rightId)
                )
            }
        }
    }

    @ViewBuilder
    private func simultaneousAllMembersCanvas(
        members: [DuplicateMemberEvaluation],
        group: DuplicateGroup,
        masterId: UUID,
        extraKeptIds: Set<UUID>,
        lookup: [UUID: WallpaperItem]
    ) -> some View {
        let count = members.count
        if count <= 3 {
            // 2~3 张图：单行等宽全高并排同屏对比
            HStack(spacing: 12) {
                ForEach(members) { eval in
                    if let wp = lookup[eval.wallpaperId] {
                        zoomPane(
                            wallpaper: wp,
                            evaluation: eval,
                            group: group,
                            selectedMasterId: masterId,
                            isAdditionallyKept: extraKeptIds.contains(eval.wallpaperId)
                        )
                    }
                }
            }
        } else if count == 4 {
            // 4 张图：2×2 四宫格零滚动条全屏对比
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    ForEach(members.prefix(2)) { eval in
                        if let wp = lookup[eval.wallpaperId] {
                            zoomPane(
                                wallpaper: wp,
                                evaluation: eval,
                                group: group,
                                selectedMasterId: masterId,
                                isAdditionallyKept: extraKeptIds.contains(eval.wallpaperId)
                            )
                        }
                    }
                }
                HStack(spacing: 12) {
                    ForEach(members.suffix(2)) { eval in
                        if let wp = lookup[eval.wallpaperId] {
                            zoomPane(
                                wallpaper: wp,
                                evaluation: eval,
                                group: group,
                                selectedMasterId: masterId,
                                isAdditionallyKept: extraKeptIds.contains(eval.wallpaperId)
                            )
                        }
                    }
                }
            }
        } else if count <= 6 {
            // 5~6 张图：3×2 双行网格全屏同屏对比
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    ForEach(members.prefix(3)) { eval in
                        if let wp = lookup[eval.wallpaperId] {
                            zoomPane(
                                wallpaper: wp,
                                evaluation: eval,
                                group: group,
                                selectedMasterId: masterId,
                                isAdditionallyKept: extraKeptIds.contains(eval.wallpaperId)
                            )
                        }
                    }
                }
                HStack(spacing: 12) {
                    ForEach(members.dropFirst(3)) { eval in
                        if let wp = lookup[eval.wallpaperId] {
                            zoomPane(
                                wallpaper: wp,
                                evaluation: eval,
                                group: group,
                                selectedMasterId: masterId,
                                isAdditionallyKept: extraKeptIds.contains(eval.wallpaperId)
                            )
                        }
                    }
                }
            }
        } else {
            // 7 张及以上：3 列自适应网格滚动同屏对比
            ScrollView {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 12
                ) {
                    ForEach(members) { eval in
                        if let wp = lookup[eval.wallpaperId] {
                            zoomPane(
                                wallpaper: wp,
                                evaluation: eval,
                                group: group,
                                selectedMasterId: masterId,
                                isAdditionallyKept: extraKeptIds.contains(eval.wallpaperId)
                            )
                            .frame(height: 270)
                        }
                    }
                }
            }
        }
    }

    private func zoomPane(
        wallpaper: WallpaperItem,
        evaluation: DuplicateMemberEvaluation?,
        group: DuplicateGroup,
        selectedMasterId: UUID,
        isAdditionallyKept: Bool
    ) -> some View {
        let isMaster = (wallpaper.id == selectedMasterId)
        let isKeptAny = isMaster || isAdditionallyKept
        let isZoomFocused = (focusedZoomWallpaperId == wallpaper.id)
        let badgeColor: Color = isMaster ? .green : (isAdditionallyKept ? .teal : .orange)
        let badgeTitle: String = isMaster ? "★ 保留主图" : (isAdditionallyKept ? "✓ 同样保留" : "⊖ 待合并淘汰")
        let encText = evaluation?.quality.encoding.badgeLabel ?? wallpaper.fileURL.pathExtension.uppercased()

        return VStack(alignment: .leading, spacing: 6) {
            // 第 1 行：角色徽章 + 快捷保留/设主图按钮 + 更多操作下拉菜单
            HStack(spacing: 6) {
                Text(badgeTitle)
                    .font(.system(size: 11, weight: .bold))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(badgeColor.opacity(0.16)))
                    .foregroundStyle(badgeColor)

                Spacer(minLength: 4)

                if !isMaster {
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.toggleAdditionallyKept(wallpaper.id, forGroup: group)
                        }
                    } label: {
                        Text(isAdditionallyKept ? "取消保留" : "+ 同样保留")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(isAdditionallyKept ? Color.teal.opacity(0.16) : Color.primary.opacity(0.06))
                            )
                            .foregroundStyle(isAdditionallyKept ? .teal : .primary)
                    }
                    .buttonStyle(.plain)
                    .help(isAdditionallyKept ? "取消额外保留（恢复为待淘汰）" : "保留此图（合并时不淘汰）")

                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.selectCustomMaster(wallpaper.id, forGroup: group.id)
                            pairLeftId = wallpaper.id
                        }
                    } label: {
                        Text("设为主图")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .help("将此图设为主保留图")
                }

                Menu {
                    DuplicateMemberActionMenuContent(
                        coordinator: coordinator,
                        group: group,
                        wallpaper: wallpaper,
                        selectedMasterId: selectedMasterId,
                        isAdditionallyKept: isAdditionallyKept,
                        onSelectMaster: { newId in
                            coordinator.selectCustomMaster(newId, forGroup: group.id)
                            pairLeftId = newId
                        },
                        onOpenZoomCompare: nil,
                        onSearchOriginal: { targetWP in
                            nestedSearchingOriginalWallpaper = targetWP
                        },
                        onDismissHostSheetsForNavigation: {
                            nestedSearchingOriginalWallpaper = nil
                            onDismissAllHostSheets?()
                            dismiss()
                        }
                    )
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("打开此图片操作菜单（也可直接右键图片）")
            }

            // 第 2 行：文件名与画质编码规格（双行分层设计，三栏/四栏同屏下 100% 零截断）
            HStack(spacing: 6) {
                Text(wallpaper.localFileName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isKeptAny ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Text("\(wallpaper.formattedDimensions) · \(encText) · \(wallpaper.formattedFileSize)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            // 图像画布（支持多面板归一化同步缩放平移 + 严格边界裁切）
            GeometryReader { geo in
                let scale = zoomOption.rawValue
                let maxShiftX = max(1.0, geo.size.width * (scale - 1.0) / 2.0)
                let maxShiftY = max(1.0, geo.size.height * (scale - 1.0) / 2.0)

                Color.clear
                    .frame(width: geo.size.width, height: geo.size.height)
                    .overlay {
                        AsyncThumbnailView(
                            fileURL: wallpaper.fileURL,
                            fileHash: wallpaper.fileHash,
                            primaryHex: wallpaper.primaryHex,
                            tier: .preview,
                            contentMode: .fit
                        )
                        .padding(zoomOption == .fit ? 6 : 0)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(scale)
                        .offset(
                            x: zoomOption == .fit ? 0 : (-panOffset.width * maxShiftX),
                            y: zoomOption == .fit ? 0 : (-panOffset.height * maxShiftY)
                        )
                    }
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                guard zoomOption != .fit else { return }
                                let start = dragBasePan ?? panOffset
                                if dragBasePan == nil {
                                    dragBasePan = panOffset
                                }
                                let nextX = min(1.0, max(-1.0, start.width - value.translation.width / maxShiftX))
                                let nextY = min(1.0, max(-1.0, start.height - value.translation.height / maxShiftY))
                                panOffset = CGSize(width: nextX, height: nextY)
                            }
                            .onEnded { _ in
                                dragBasePan = nil
                            }
                    )
            }
            .background {
                if isZoomFocused {
                    QuickLookSelectedCardAnchor(
                        anchorKey: "dup_zoom:\(wallpaper.id.uuidString)",
                        layout: zoomOption == .fit
                            ? .aspectFit(horizontalInset: 6, verticalInset: 6, cornerRadius: 0)
                            : .aspectFill(topCornerRadius: 10, bottomCornerRadius: 10)
                    )
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isZoomFocused
                            ? Color.accentColor.opacity(0.9)
                            : badgeColor.opacity(isMaster ? 0.65 : (isAdditionallyKept ? 0.55 : 0.35)),
                        lineWidth: isZoomFocused ? 2.0 : (isKeptAny ? 1.5 : 1.0)
                    )
            )
            .onTapGesture {
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                withAnimation(AuraWallAnimation.pillMicro) {
                    focusedZoomWallpaperId = wallpaper.id
                }
            }
            .onTapGesture(count: 2) {
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                focusedZoomWallpaperId = wallpaper.id
                QuickLookPreviewCoordinator.shared.presentQuickLook(
                    for: wallpaper,
                    anchorKey: "dup_zoom:\(wallpaper.id.uuidString)"
                )
            }
        }
        .contextMenu {
            DuplicateMemberActionMenuContent(
                coordinator: coordinator,
                group: group,
                wallpaper: wallpaper,
                selectedMasterId: selectedMasterId,
                isAdditionallyKept: isAdditionallyKept,
                onSelectMaster: { newId in
                    coordinator.selectCustomMaster(newId, forGroup: group.id)
                    pairLeftId = newId
                },
                onOpenZoomCompare: nil,
                onSearchOriginal: { targetWP in
                    nestedSearchingOriginalWallpaper = targetWP
                },
                onDismissHostSheetsForNavigation: {
                    nestedSearchingOriginalWallpaper = nil
                    onDismissAllHostSheets?()
                    dismiss()
                }
            )
        }
    }
}
