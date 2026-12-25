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
            DuplicatePairZoomComparisonSheet(
                coordinator: coordinator,
                group: ctx.group,
                initialMasterId: ctx.masterId,
                initialSecondaryId: ctx.initialCompareTargetId,
                wallpapersById: lookup
            )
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
            Text("每组将保留已选定的最佳画质主图，并 100% 自动继承组内全部副本的收藏状态、多源标签、原站画师/作品 ID 以及固定相册与规则关联。\n\n\(disposalNote)")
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

                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(coordinator.duplicateGroups) { group in
                            let masterId = coordinator.effectiveMasterId(for: group)
                            let isChecked = coordinator.checkedDuplicateGroupIds.contains(group.id)

                            DuplicateGroupCardView(
                                coordinator: coordinator,
                                group: group,
                                selectedMasterId: masterId,
                                isChecked: isChecked,
                                showBatchCheckbox: true,
                                wallpapersById: lookup,
                                folderNamesById: folderLookup,
                                onToggleCheck: {
                                    coordinator.toggleDuplicateGroupChecked(group.id)
                                },
                                onSelectMaster: { newMasterId in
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
                                        _ = coordinator.mergeDuplicateGroup(group, masterId: masterId)
                                    }
                                }
                            )
                        }
                    }
                    .padding(20)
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
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 78, height: 78)
                ProgressView()
                    .controlSize(.large)
            }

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
    let isChecked: Bool
    let showBatchCheckbox: Bool
    let wallpapersById: [UUID: WallpaperItem]
    let folderNamesById: [UUID: String]
    let onToggleCheck: () -> Void
    let onSelectMaster: (UUID) -> Void
    let onOpenZoomCompare: (UUID) -> Void
    let onIgnoreGroup: (() -> Void)?
    let onMergeSingleGroup: () -> Void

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
    }

    var body: some View {
        let previewGain = DuplicateDetectionService.previewMergeGain(
            group: group,
            selectedMasterId: selectedMasterId,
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

                Text("共 \(group.members.count) 个版本（点击下方任意卡片可改选保留主图）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if let secondId = defaultSecondaryCompareId {
                    Button {
                        onOpenZoomCompare(secondId)
                    } label: {
                        Label("放大对比细节", systemImage: "rectangle.split.2x1.fill")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .controlSize(.small)
                    .help("并排放大 1.75× / 2.5× 检视画质细节与表情微差分")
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
                    Label("合并此组", systemImage: "arrow.triangle.merge")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            // 2. 无损合并资产继承与空间释放预览胶囊流（FlowTagLayout 零截断自适应换行）
            mergeGainPreviewRow(gain: previewGain)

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
                            isRecommendedBest: member.wallpaperId == group.recommendedMasterId,
                            isHighestResInGroup: member.quality.totalPixels >= maxPixelsInGroup
                        )
                    }
                }
            }
        }
        .padding(15)
        .glassCard(cornerRadius: 14, isHighlighted: showBatchCheckbox && isChecked)
    }

    @ViewBuilder
    private func mergeGainPreviewRow(gain: DuplicateMergePreviewSummary) -> some View {
        FlowTagLayout(spacing: 6) {
            if gain.reclaimableBytes > 0 {
                let formatted = ByteCountFormatter.string(fromByteCount: gain.reclaimableBytes, countStyle: .file)
                gainBadge(icon: "internaldrive", text: "预计释放 \(formatted)", color: .green)
            } else {
                gainBadge(icon: "eye.slash", text: "清理冗余图库引用（保留外部文件）", color: .secondary)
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

            if !gain.hasMetadataGain {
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
        isRecommendedBest: Bool,
        isHighestResInGroup: Bool
    ) -> some View {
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
            // 顶部角色状态行：主图绿色高光徽章 vs 待移除次要徽章 + 快捷打开 Finder / 放大对比
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: isMaster ? "star.fill" : "minus.circle")
                        .font(.system(size: 10, weight: .bold))
                    Text(
                        isMaster
                            ? (isRecommendedBest ? "保留主图（最佳推荐）" : "已手动指定保留")
                            : "合并后淘汰移除"
                    )
                    .font(.system(size: 11, weight: .bold))
                    .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(isMaster ? Color.green.opacity(0.18) : Color.primary.opacity(0.06))
                )
                .foregroundStyle(isMaster ? .green : .secondary)

                Spacer(minLength: 4)

                if !isMaster {
                    Button {
                        onOpenZoomCompare(wallpaper.id)
                    } label: {
                        Image(systemName: "magnifyingglass.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("将此副本与当前保留主图并排放大对比")
                }

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([wallpaper.fileURL])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("在 Finder 中定位此文件：\(wallpaper.filePath)")
            }

            // 严格锁定边界的缩略图容器（Color.clear + overlay + clipped 防超长竖图或带鱼屏溢出）
            Color.clear
                .frame(height: 146)
                .overlay {
                    AsyncThumbnailView(
                        fileURL: wallpaper.fileURL,
                        fileHash: wallpaper.fileHash,
                        primaryHex: wallpaper.primaryHex,
                        tier: .preview,
                        contentMode: .fill
                    )
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if wallpaper.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.pink)
                            .padding(5)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .padding(7)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )

            // 作品标题与原始文件名
            VStack(alignment: .leading, spacing: 2) {
                Text(wallpaper.displayTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(isMaster ? .primary : .secondary)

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

                if member.tagCount > 0 {
                    specChip(
                        text: "\(member.tagCount) 标签",
                        tint: .secondary,
                        highlighted: false
                    )
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isMaster ? Color.green.opacity(0.055) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isMaster ? Color.green.opacity(0.68) : Color.primary.opacity(0.09),
                    lineWidth: isMaster ? 1.8 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture {
            onSelectMaster(wallpaper.id)
        }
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

// MARK: - 画廊手动多选壁纸对比与无损合并模态弹窗

public struct ManualDuplicateMergeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let initialGroup: DuplicateGroup

    @State private var selectedMasterId: UUID
    @State private var comparingSecondId: UUID? = nil

    public init(coordinator: AppCoordinator, group: DuplicateGroup) {
        self.coordinator = coordinator
        self.initialGroup = group
        self._selectedMasterId = State(initialValue: group.recommendedMasterId)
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

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.merge")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                Text("对比并无损合并所选的 \(initialGroup.members.count) 张壁纸")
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
                    group: initialGroup,
                    selectedMasterId: selectedMasterId,
                    isChecked: true,
                    showBatchCheckbox: false,
                    wallpapersById: lookup,
                    folderNamesById: folderLookup,
                    onToggleCheck: {},
                    onSelectMaster: { newId in
                        withAnimation(AuraWallAnimation.pillMicro) {
                            selectedMasterId = newId
                        }
                    },
                    onOpenZoomCompare: { secondId in
                        comparingSecondId = secondId
                    },
                    onIgnoreGroup: nil,
                    onMergeSingleGroup: {
                        performConfirmMerge()
                    }
                )
                .padding(18)
            }

            Divider()

            HStack {
                Text("提示：合并后将仅保留绿色标记的 1 张主图文件，其余所选壁纸的标签、收藏、画师出处与所属相册将全部汇总至主图。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button("取消") { dismiss() }
                    .controlSize(.regular)

                Button {
                    performConfirmMerge()
                } label: {
                    Label("确认无损合并", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .padding(14)
            .background(AuraWallSurfaceColors.toolbarBackground)
        }
        .frame(width: 860, height: 560)
        .sheet(
            isPresented: Binding(
                get: { comparingSecondId != nil },
                set: { if !$0 { comparingSecondId = nil } }
            )
        ) {
            if let secId = comparingSecondId {
                DuplicatePairZoomComparisonSheet(
                    coordinator: coordinator,
                    group: initialGroup,
                    initialMasterId: selectedMasterId,
                    initialSecondaryId: secId,
                    wallpapersById: lookup
                )
            }
        }
    }

    private func performConfirmMerge() {
        _ = coordinator.mergeDuplicateGroup(initialGroup, masterId: selectedMasterId)
        coordinator.clearMultiSelection()
        dismiss()
    }
}

// MARK: - 保留主图 vs 待合并副本 多倍率（1× / 1.75× / 2.5×）并排细节纹理对比弹窗

private struct DuplicatePairZoomComparisonSheet: View {
    private enum ZoomScaleOption: CGFloat, CaseIterable, Identifiable {
        case fit = 1.0
        case zoom175x = 1.75
        case zoom25x = 2.5

        var id: CGFloat { rawValue }
        var label: String {
            switch self {
            case .fit: return "适应窗口"
            case .zoom175x: return "1.75× 细节"
            case .zoom25x: return "2.5× 纹理"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let group: DuplicateGroup
    @State private var leftMasterId: UUID
    @State private var rightCandidateId: UUID
    @State private var zoomOption: ZoomScaleOption = .fit
    let wallpapersById: [UUID: WallpaperItem]

    init(
        coordinator: AppCoordinator,
        group: DuplicateGroup,
        initialMasterId: UUID,
        initialSecondaryId: UUID,
        wallpapersById: [UUID: WallpaperItem]
    ) {
        self.coordinator = coordinator
        self.group = group
        self._leftMasterId = State(initialValue: initialMasterId)
        self._rightCandidateId = State(initialValue: initialSecondaryId)
        self.wallpapersById = wallpapersById
    }

    var body: some View {
        let leftItem = wallpapersById[leftMasterId]
        let rightItem = wallpapersById[rightCandidateId]
        let leftEval = group.members.first(where: { $0.wallpaperId == leftMasterId })
        let rightEval = group.members.first(where: { $0.wallpaperId == rightCandidateId })

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("重复/差分壁纸画质与细节并排对比", systemImage: "rectangle.split.2x1.fill")
                    .font(.system(size: 14, weight: .bold))

                Spacer()

                Picker("缩放倍率", selection: $zoomOption) {
                    ForEach(ZoomScaleOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 228)
                .controlSize(.small)

                Button {
                    let tmp = leftMasterId
                    leftMasterId = rightCandidateId
                    rightCandidateId = tmp
                    coordinator.selectCustomMaster(leftMasterId, forGroup: group.id)
                } label: {
                    Label("交换主从保留关系", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 11.5))
                }
                .controlSize(.small)

                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
            .background(AuraWallSurfaceColors.toolbarBackground)

            Divider()

            HStack(spacing: 14) {
                if let leftItem {
                    zoomPane(
                        wallpaper: leftItem,
                        evaluation: leftEval,
                        badgeTitle: "★ 当前保留主图",
                        badgeColor: .green
                    )
                }
                if let rightItem {
                    zoomPane(
                        wallpaper: rightItem,
                        evaluation: rightEval,
                        badgeTitle: "待合并淘汰副本",
                        badgeColor: .orange
                    )
                }
            }
            .padding(16)

            Divider()

            HStack(spacing: 10) {
                if group.members.count > 2 {
                    Text("切换右侧对比副本：")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    ForEach(group.members.filter { $0.wallpaperId != leftMasterId }) { other in
                        if let wp = wallpapersById[other.wallpaperId] {
                            Button {
                                rightCandidateId = other.wallpaperId
                            } label: {
                                Text(wp.localFileName)
                                    .font(.system(size: 11, weight: rightCandidateId == other.wallpaperId ? .bold : .regular))
                                    .lineLimit(1)
                            }
                            .controlSize(.mini)
                        }
                    }
                } else {
                    Text("提示：若发现两张图片为希望同时保留的画师表情/换装差分，可点击「均保留（加入白名单）」。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if group.matchKind != .manualSelection {
                    Button {
                        coordinator.ignoreDuplicateGroup(group)
                        dismiss()
                    } label: {
                        Label("均保留（加入白名单）", systemImage: "hand.raised")
                    }
                    .controlSize(.small)
                }

                Button {
                    coordinator.selectCustomMaster(leftMasterId, forGroup: group.id)
                    _ = coordinator.mergeDuplicateGroup(group, masterId: leftMasterId)
                    dismiss()
                } label: {
                    Label("保留左图并立即合并此组", systemImage: "arrow.triangle.merge")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(14)
            .background(AuraWallSurfaceColors.toolbarBackground)
        }
        .frame(width: 900, height: 580)
    }

    private func zoomPane(
        wallpaper: WallpaperItem,
        evaluation: DuplicateMemberEvaluation?,
        badgeTitle: String,
        badgeColor: Color
    ) -> some View {
        let encText = evaluation?.quality.encoding.badgeLabel ?? wallpaper.fileURL.pathExtension.uppercased()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(badgeTitle)
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(badgeColor.opacity(0.16)))
                    .foregroundStyle(badgeColor)

                Text(wallpaper.localFileName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Text("\(wallpaper.formattedDimensions) · \(encText) · \(wallpaper.formattedFileSize)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            GeometryReader { geo in
                if zoomOption == .fit {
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
                            .padding(8)
                        }
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        Color.clear
                            .frame(
                                width: geo.size.width * zoomOption.rawValue,
                                height: geo.size.height * zoomOption.rawValue
                            )
                            .overlay {
                                AsyncThumbnailView(
                                    fileURL: wallpaper.fileURL,
                                    fileHash: wallpaper.fileHash,
                                    primaryHex: wallpaper.primaryHex,
                                    tier: .preview,
                                    contentMode: .fit
                                )
                            }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(badgeColor.opacity(0.42), lineWidth: 1.2)
            )
        }
    }
}
