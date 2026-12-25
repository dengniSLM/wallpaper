import SwiftUI
import AppKit

// MARK: - 全网逆向「搜原图」与原始出处高清升级面板

public struct OriginalSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let wallpaper: WallpaperItem

    @State private var isSearchingInternal: Bool = false
    @State private var matches: [OriginalSearchMatch] = []
    @State private var searchError: String? = nil
    @State private var launchingEngine: ExternalVisualSearchEngine? = nil
    @State private var showApiKeyConfig: Bool = false

    public init(coordinator: AppCoordinator, wallpaper: WallpaperItem) {
        self.coordinator = coordinator
        self.wallpaper = wallpaper
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    currentLocalImageSummaryCard
                    inAppAutomatedMatchesSection
                    externalVisualEnginesSection
                }
                .padding(18)
            }
        }
        .frame(width: 700, height: 640)
        .task {
            await performInAppDeepSearch()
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

            Button {
                withAnimation { showApiKeyConfig.toggle() }
            } label: {
                Label("SauceNAO 密钥", systemImage: "key.fill")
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

    private var currentLocalImageSummaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Color.clear
                    .frame(width: 96, height: 64)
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
                    Text("当前本地图片：\(wallpaper.displayTitle)")
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)

                    Text("本地文件：\(wallpaper.localFileName)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 10) {
                        Label("当前分辨率 \(wallpaper.formattedDimensions) (\(wallpaper.resolutionTier.rawValue))", systemImage: "aspectratio")
                        Text("•")
                        Text("大小 \(wallpaper.formattedFileSize)")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }

                Spacer()
            }

            if showApiKeyConfig {
                Divider().opacity(0.5)
                HStack(spacing: 8) {
                    Text("可选 SauceNAO API Key（免费注册获取，配置后激活亿级 Pixiv 直搜）：")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    SecureField("粘贴 SauceNAO api_key...", text: $coordinator.sauceNAOApiKey)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 3. App 内置自动化无损原图直搜结果区

    private var inAppAutomatedMatchesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("内置多图站深度穿透检索（IQDB / Danbooru / Yande.re / Konachan -> Pixiv / Trace.moe）", systemImage: "bolt.badge.clock.fill")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                if isSearchingInternal {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在跨库比对视觉指纹并追查原画师...")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }

            if isSearchingInternal && matches.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在生成 25KB 视觉特征并并发检索高清无损图站...")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(28)
                .glassCard(cornerRadius: 12)
            } else if matches.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(searchError ?? "内置插画图站未命中直接无损源（若为三次元摄影、风景或游戏壁纸，请直接点击下方 Yandex / Google Lens 一键全网搜大图）")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .glassCard(cornerRadius: 12)
            } else {
                ForEach(matches) { match in
                    matchResultCard(match)
                }
            }
        }
    }

    private func matchResultCard(_ match: OriginalSearchMatch) -> some View {
        let isHigherRes = match.isHigherResolution(than: wallpaper.pixelWidth, localHeight: wallpaper.pixelHeight)

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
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

                if isHigherRes {
                    Label("发现更高清无损原图", systemImage: "sparkles")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.green.opacity(0.16)))
                        .foregroundStyle(.green)
                }

                Spacer()

                if let dims = match.formattedDimensions {
                    Text(dims)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isHigherRes ? .green : .secondary)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(match.title)
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)

                if let author = match.authorName, !author.isEmpty {
                    Text("画师 / 作者：\(author)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if !match.tags.isEmpty {
                FlowTagLayout(spacing: 5) {
                    ForEach(Array(match.tags.prefix(10)), id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.system(size: 10))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.blue.opacity(0.10)))
                            .foregroundStyle(.blue)
                    }
                }
            }

            HStack(spacing: 10) {
                if match.hdImageUrl != nil {
                    Button {
                        coordinator.downloadHDOriginalFromMatch(match, replaceItem: wallpaper)
                        dismiss()
                    } label: {
                        Label(isHigherRes ? "下载高清无损原图入库并同步标签" : "下载此无损原图副本", systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button {
                    coordinator.adoptSearchMatchMetadata(match, for: wallpaper)
                } label: {
                    Label("仅采纳原始命名、画师与标签", systemImage: "tag.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let pageURL = URL(string: match.sourcePageUrl) {
                    Button {
                        NSWorkspace.shared.open(pageURL)
                    } label: {
                        Label("打开原出处网页", systemImage: "safari")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(13)
        .glassCard(cornerRadius: 12, isHighlighted: isHigherRes)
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
                sauceNAOApiKey: coordinator.sauceNAOApiKey,
                pixivCookie: coordinator.pixivCookie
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
