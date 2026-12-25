import SwiftUI
import AppKit

// MARK: - 全网逆向「搜原图」与原始出处高清升级面板

public struct OriginalSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let wallpaper: WallpaperItem
    private let hasPresetMatches: Bool

    @State private var isSearchingInternal: Bool = false
    @State private var matches: [OriginalSearchMatch]
    @State private var searchError: String? = nil
    @State private var launchingEngine: ExternalVisualSearchEngine? = nil
    @State private var showApiKeyConfig: Bool
    @State private var comparingMatch: OriginalSearchMatch? = nil

    public init(
        coordinator: AppCoordinator,
        wallpaper: WallpaperItem,
        presetMatches: [OriginalSearchMatch]? = nil,
        initialShowApiKeyConfig: Bool = false
    ) {
        self.coordinator = coordinator
        self.wallpaper = wallpaper
        self.hasPresetMatches = (presetMatches != nil)
        self._matches = State(initialValue: presetMatches ?? [])
        self._showApiKeyConfig = State(initialValue: initialShowApiKeyConfig)
    }

    public var body: some View {
        let localQuality = LocalImageQualitySummary.from(wallpaper: wallpaper)

        VStack(spacing: 0) {
            topHeaderBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    currentLocalImageSummaryCard(localQuality: localQuality)
                    inAppAutomatedMatchesSection(localQuality: localQuality)
                    externalVisualEnginesSection
                }
                .padding(18)
            }
        }
        .frame(width: 760, height: 680)
        .sheet(item: $comparingMatch) { selectedMatch in
            OriginalMatchComparisonSheet(
                coordinator: coordinator,
                wallpaper: wallpaper,
                localQuality: localQuality,
                match: selectedMatch
            )
        }
        .task {
            if !hasPresetMatches {
                await performInAppDeepSearch()
            }
        }
    }

    // MARK: - 1. 顶部标题栏

    private var topHeaderBar: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("全网搜高清原图与原始出处溯源")
                    .font(.system(size: 16, weight: .bold))
            }

            Spacer()

            let hasSauceKey = !coordinator.parsedCredential(for: .sauceNAO).isEmpty
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showApiKeyConfig.toggle() }
            } label: {
                Label(
                    hasSauceKey ? "SauceNAO 已就绪" : "SauceNAO 密钥",
                    systemImage: hasSauceKey ? "checkmark.seal.fill" : "key.fill"
                )
                .font(.system(size: 11))
            }
            .controlSize(.small)

            Button {
                Task { await performInAppDeepSearch() }
            } label: {
                Label("重新检索", systemImage: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .controlSize(.small)
            .disabled(isSearchingInternal)

            Button("关闭") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(15)
        .background(.ultraThinMaterial)
    }

    // MARK: - 2. 当前本地图片信息对照卡片

    private func currentLocalImageSummaryCard(localQuality: LocalImageQualitySummary) -> some View {
        let isUpgradingThis = coordinator.upgradingWallpaperIds.contains(wallpaper.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Color.clear
                    .frame(width: 104, height: 68)
                    .overlay {
                        AsyncThumbnailView(
                            fileURL: wallpaper.fileURL,
                            fileHash: wallpaper.fileHash,
                            primaryHex: wallpaper.primaryHex,
                            tier: .grid,
                            contentMode: .fill
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("当前本地图片：\(wallpaper.displayTitle)")
                            .font(.system(size: 13, weight: .bold))
                            .lineLimit(1)

                        if localQuality.encoding != .unknown {
                            Text(localQuality.encoding.badgeLabel)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule().fill(
                                        localQuality.encoding.isLossless
                                        ? Color.green.opacity(0.15)
                                        : Color.orange.opacity(0.15)
                                    )
                                )
                                .foregroundStyle(localQuality.encoding.isLossless ? .green : .orange)
                        }
                    }

                    Text("本地文件：\(wallpaper.localFileName)（下载新原图将直接原位覆盖，不产生重复图）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 10) {
                        Label("当前分辨率 \(wallpaper.formattedDimensions) (\(wallpaper.resolutionTier.rawValue))", systemImage: "aspectratio")
                        Text("•")
                        Text("文件体积 \(wallpaper.formattedFileSize)")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }

                Spacer()

                if isUpgradingThis {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在下载并覆盖...")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }

            if showApiKeyConfig {
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                        Text("可选配置 SauceNAO API Key（激活亿级 Pixiv / 插画原图库直搜）：")
                            .font(.system(size: 11, weight: .semibold))

                        Spacer()

                        Button {
                            NSWorkspace.shared.open(OriginalImageSearcher.sauceNAOApiKeyObtainURL)
                        } label: {
                            Label("免费获取 API Key ↗", systemImage: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(.accentColor)

                        Button {
                            dismiss()
                            coordinator.openSettings(tab: .credentials)
                        } label: {
                            Label("多站点凭证中心", systemImage: "gearshape")
                                .font(.system(size: 11))
                        }
                        .controlSize(.small)
                    }

                    HStack(spacing: 8) {
                        SecureField("粘贴 SauceNAO 免费 api_key（或包含 api_key=... 的链接）...", text: $coordinator.sauceNAOApiKey)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)

                        Button("保存并重新检索") {
                            Task { await performInAppDeepSearch() }
                        }
                        .controlSize(.small)
                        .disabled(isSearchingInternal)
                    }

                    Text("获取方式：点击右上角「免费获取 API Key ↗」打开 saucenao.com/user.php?page=search-api，注册/登录账号后在 Account → api 页面即可直接复制 api_key。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 3. App 内置自动化无损原图直搜结果区

    private func inAppAutomatedMatchesSection(localQuality: LocalImageQualitySummary) -> some View {
        let missingSauceKey = coordinator.sauceNAOApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("内置多图站穿透检索与画质诊断（IQDB / Danbooru / Yande.re / Konachan -> Pixiv / SauceNAO）", systemImage: "bolt.badge.clock.fill")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                if isSearchingInternal {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在跨库检索并预检远端原图画质...")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }

            if isSearchingInternal && matches.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在生成 25KB 视觉特征并并发检索高清无损图站、预检远端原图规格...")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(28)
                .glassCard(cornerRadius: 12)
            } else if matches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(searchError ?? "内置插画图站未命中直接无损源（若为三次元摄影、风景或游戏壁纸，请直接点击下方 Yandex / Google Lens 一键全网搜大图）")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)

                    if missingSauceKey {
                        HStack(spacing: 8) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { showApiKeyConfig = true }
                            } label: {
                                Label("填入 SauceNAO 密钥解锁亿级 Pixiv 库", systemImage: "key.fill")
                                    .font(.system(size: 11))
                            }
                            .controlSize(.small)

                            Button {
                                NSWorkspace.shared.open(OriginalImageSearcher.sauceNAOApiKeyObtainURL)
                            } label: {
                                Label("免费获取 SauceNAO Key ↗", systemImage: "arrow.up.right.square")
                                    .font(.system(size: 11))
                            }
                            .controlSize(.small)
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .glassCard(cornerRadius: 12)
            } else {
                ForEach(matches) { match in
                    matchResultCard(match, localQuality: localQuality)
                }
            }
        }
    }

    private func matchResultCard(_ match: OriginalSearchMatch, localQuality: LocalImageQualitySummary) -> some View {
        let assessment = match.assessQuality(against: localQuality)
        let isUpgrade = (assessment.recommendation == .upgradeRecommended)
        let shouldSkip = (assessment.recommendation == .skipDownload)
        let isDownloadingThisMatch = coordinator.upgradingOriginalMatchIds.contains(match.id)
        let isUpgradingAnyForThisWP = coordinator.upgradingWallpaperIds.contains(wallpaper.id)

        return HStack(alignment: .top, spacing: 14) {
            // 左侧：来源图可视化缩略预览（点击可弹出大图并排对比）
            Button {
                comparingMatch = match
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Color.clear
                        .frame(width: 124, height: 88)
                        .overlay {
                            RemoteMatchPreviewView(
                                primaryURL: match.previewImageUrl ?? match.hdImageUrl,
                                fallbackURL: match.fallbackPreviewUrl,
                                referer: match.referer,
                                maxPixel: 480
                            )
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    isUpgrade ? Color.green.opacity(0.55) : Color.primary.opacity(0.12),
                                    lineWidth: isUpgrade ? 1.5 : 1
                                )
                        )

                    HStack(spacing: 3) {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 9, weight: .bold))
                        Text("对比预览")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .foregroundStyle(.primary)
                    .padding(5)
                }
            }
            .buttonStyle(.plain)
            .help("点击放大并与本地原图并排对比画幅与细节")

            // 右侧：来源元数据、下载前画质诊断与智能操作栏
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(match.engineBadge)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)

                    Text("相似度 \(match.similarityPercent)%")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .foregroundStyle(.secondary)

                    Text(assessment.badgeText)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule().fill(
                                isUpgrade
                                ? Color.green.opacity(0.17)
                                : (shouldSkip ? Color.secondary.opacity(0.12) : Color.blue.opacity(0.12))
                            )
                        )
                        .foregroundStyle(isUpgrade ? .green : (shouldSkip ? .secondary : .blue))

                    Spacer(minLength: 4)

                    if let dims = match.formattedDimensions {
                        Text(dims)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(isUpgrade ? .green : .secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(match.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)

                    if let author = match.authorName, !author.isEmpty {
                        Text("画师 / 作者：\(author)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                // 画质评估具体依据提示行
                HStack(spacing: 5) {
                    Image(systemName: isUpgrade ? "sparkles" : (shouldSkip ? "checkmark.circle.fill" : "info.circle"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isUpgrade ? .green : .secondary)
                    Text(assessment.reasonDetail)
                        .font(.system(size: 11, weight: isUpgrade ? .medium : .regular))
                        .foregroundStyle(isUpgrade ? .green : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !match.tags.isEmpty {
                    FlowTagLayout(spacing: 5) {
                        ForEach(Array(match.tags.prefix(9)), id: \.self) { tag in
                            Button {
                                dismiss()
                                coordinator.searchByTag(tag, anchorItem: wallpaper)
                            } label: {
                                Text("#\(tag)")
                                    .font(.system(size: 10))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.blue.opacity(0.10)))
                                    .foregroundStyle(.blue)
                            }
                            .buttonStyle(.plain)
                            .help("点击在本地图库中搜索「\(tag)」相关壁纸")
                        }
                    }
                }

                HStack(spacing: 8) {
                    // 仅当来源画质更优（或远端规格未知但有直链）时才提供下载覆盖按钮；若画质不如本地或已持平则直接省去下载按钮
                    if match.hdImageUrl != nil && !shouldSkip {
                        if isDownloadingThisMatch {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("正在下载并覆盖原图...")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.trailing, 4)
                        } else if isUpgrade {
                            Button {
                                coordinator.downloadHDOriginalFromMatch(match, replaceItem: wallpaper)
                            } label: {
                                Label("下载并覆盖本地原图", systemImage: "arrow.down.circle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isUpgradingAnyForThisWP)
                        } else {
                            Button {
                                coordinator.downloadHDOriginalFromMatch(match, replaceItem: wallpaper)
                            } label: {
                                Label("按需下载覆盖原图", systemImage: "arrow.down.circle")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isUpgradingAnyForThisWP)
                        }
                    }

                    Button {
                        coordinator.adoptSearchMatchMetadata(match, for: wallpaper)
                    } label: {
                        Label("仅采纳原始命名与标签", systemImage: "tag.fill")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        comparingMatch = match
                    } label: {
                        Label("大图对比", systemImage: "eye")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if let pageURL = URL(string: match.sourcePageUrl) {
                        Button {
                            NSWorkspace.shared.open(pageURL)
                        } label: {
                            Label("原网页", systemImage: "safari")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
        }
        .padding(13)
        .glassCard(cornerRadius: 12, isHighlighted: isUpgrade)
    }

    // MARK: - 4. 五大全球视觉搜索引擎一键浏览器直达区

    private var externalVisualEnginesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label("全网通用视觉引擎一键搜大图（无需手动上传选图，自动直达浏览器结果页）", systemImage: "globe.americas.fill")
                    .font(.system(size: 13, weight: .bold))
                Text("非常适合自然风景、摄影照片、游戏壁纸或被裁剪壁纸。在网页中找到 4K/8K 原图后，悬停点击 AuraWall 浏览器插件按钮即可一键收进图库。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(ExternalVisualSearchEngine.allCases) { engine in
                    let isLaunching = (launchingEngine == engine)
                    Button {
                        launchExternalEngine(engine)
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.13))
                                    .frame(width: 34, height: 34)
                                if isLaunching {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: engine.iconName)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(engine.rawValue)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(engine.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .glassCard(cornerRadius: 11)
                    }
                    .buttonStyle(.plain)
                    .disabled(launchingEngine != nil)
                }
            }
        }
    }

    // MARK: - 搜索执行动作

    private func performInAppDeepSearch() async {
        isSearchingInternal = true
        searchError = nil
        do {
            let found = try await OriginalImageSearcher.shared.searchOriginalSources(
                for: wallpaper.fileURL,
                auth: coordinator.currentSiteAuthBundle
            )
            matches = found
        } catch {
            searchError = "检索异常：\(error.localizedDescription)"
        }
        isSearchingInternal = false
    }

    private func launchExternalEngine(_ engine: ExternalVisualSearchEngine) {
        launchingEngine = engine
        let fileURL = wallpaper.fileURL
        Task { @MainActor in
            defer { launchingEngine = nil }
            do {
                let targetURL = try await OriginalImageSearcher.shared.buildExternalEngineSearchURL(
                    engine: engine,
                    for: fileURL
                )
                NSWorkspace.shared.open(targetURL)
                coordinator.showToast("已在浏览器打开 \(engine.rawValue)")
            } catch {
                coordinator.showToast("启动外部搜图失败：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - 携带防盗链 Referer 且硬件降采样的远程匹配预览图组件

public struct RemoteMatchPreviewView: View {
    public let primaryURL: String?
    public var fallbackURL: String? = nil
    public var referer: String? = nil
    public var maxPixel: Int = 720
    public var contentMode: ContentMode = .fill

    @State private var loadedImage: NSImage? = nil
    @State private var isLoading: Bool = false

    public init(
        primaryURL: String?,
        fallbackURL: String? = nil,
        referer: String? = nil,
        maxPixel: Int = 720,
        contentMode: ContentMode = .fill
    ) {
        self.primaryURL = primaryURL
        self.fallbackURL = fallbackURL
        self.referer = referer
        self.maxPixel = maxPixel
        self.contentMode = contentMode
    }

    public var body: some View {
        let effectiveURL = primaryURL ?? fallbackURL
        // 支持本地 file:// 路径（便于离线测试与视觉快照核验）或远程缓存命中直出
        let cached: NSImage? = loadedImage ?? effectiveURL.flatMap { ThumbnailCache.shared.cachedRemotePreview(url: $0, maxPixel: maxPixel) }

        ZStack {
            LinearGradient(
                colors: [
                    Color.primary.opacity(0.08),
                    Color.primary.opacity(0.03)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let img = cached {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                VStack(spacing: 3) {
                    Image(systemName: "photo")
                        .font(.system(size: 16, weight: .light))
                    Text("无预览图")
                        .font(.system(size: 9))
                }
                .foregroundStyle(.secondary.opacity(0.7))
            }
        }
        .task(id: "\(effectiveURL ?? "none")_\(maxPixel)") {
            guard let urlStr = effectiveURL, !urlStr.isEmpty else { return }
            if ThumbnailCache.shared.cachedRemotePreview(url: urlStr, maxPixel: maxPixel) != nil {
                return
            }

            isLoading = true
            let fetched = await ThumbnailCache.shared.remotePreviewImage(
                primaryURL: primaryURL,
                fallbackURL: fallbackURL,
                referer: referer,
                maxPixel: maxPixel
            )
            if !Task.isCancelled {
                loadedImage = fetched
                isLoading = false
            }
        }
    }
}

// MARK: - 本地图 vs 搜出原图 并排大图预览对比弹窗

private struct OriginalMatchComparisonSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let wallpaper: WallpaperItem
    let localQuality: LocalImageQualitySummary
    let match: OriginalSearchMatch

    var body: some View {
        let assessment = match.assessQuality(against: localQuality)
        let isUpgrade = (assessment.recommendation == .upgradeRecommended)
        let shouldSkip = (assessment.recommendation == .skipDownload)
        let isUpgrading = coordinator.upgradingWallpaperIds.contains(wallpaper.id)

        VStack(spacing: 0) {
            HStack {
                Label("本地图片 vs 全网搜源结果 并排预览对比", systemImage: "rectangle.split.2x1.fill")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Text(assessment.badgeText)
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(isUpgrade ? Color.green.opacity(0.17) : Color.secondary.opacity(0.13)))
                    .foregroundStyle(isUpgrade ? .green : .secondary)
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
            .background(.ultraThinMaterial)

            Divider()

            HStack(spacing: 14) {
                // 左栏：当前本地图片
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("当前本地图片")
                            .font(.system(size: 12, weight: .bold))
                        Spacer()
                        Text("\(wallpaper.formattedDimensions) · \(localQuality.encoding.badgeLabel) · \(wallpaper.formattedFileSize)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                // 右栏：搜出的远端来源图
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(match.engineBadge)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        Text(match.formattedDimensions ?? "尺寸待定")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(isUpgrade ? .green : .secondary)
                    }

                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            RemoteMatchPreviewView(
                                primaryURL: match.previewImageUrl ?? match.hdImageUrl,
                                fallbackURL: match.fallbackPreviewUrl,
                                referer: match.referer,
                                maxPixel: 1400,
                                contentMode: .fit
                            )
                            .padding(8)
                        }
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(16)

            Divider()

            HStack(spacing: 10) {
                Image(systemName: isUpgrade ? "sparkles" : "checkmark.circle.fill")
                    .foregroundStyle(isUpgrade ? .green : .secondary)
                Text(assessment.reasonDetail)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isUpgrade ? .green : .secondary)

                Spacer()

                Button("仅采纳标题与标签") {
                    coordinator.adoptSearchMatchMetadata(match, for: wallpaper)
                }
                .controlSize(.small)

                if match.hdImageUrl != nil && !shouldSkip {
                    Button {
                        coordinator.downloadHDOriginalFromMatch(match, replaceItem: wallpaper)
                        dismiss()
                    } label: {
                        Label(
                            isUpgrading ? "正在覆盖..." : "下载并覆盖本地原图",
                            systemImage: "arrow.down.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isUpgrading)
                }
            }
            .padding(14)
            .background(.ultraThinMaterial)
        }
        .frame(width: 820, height: 520)
    }
}
