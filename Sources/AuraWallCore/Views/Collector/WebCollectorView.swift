import SwiftUI
import AppKit

// MARK: - 网页高清原图采集中心（浏览器插件联动 + URL/剪贴板解析下载 + 实时任务队列）

public struct WebCollectorView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var urlInput: String = ""

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    headerAndExtensionBanner
                    batchMetadataSyncCard
                    directURLDownloaderCard
                    downloadQueueSection
                }
                .padding(22)
            }
            .onChange(of: coordinator.collectorKeyboardScrollToken) { _, _ in
                if let selectedId = coordinator.selectedCollectorWallpaperId,
                   let targetTask = coordinator.downloadTasks.first(where: { $0.resultingWallpaperId == selectedId }) {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        scrollProxy.scrollTo("collector_task_\(targetTask.id.uuidString)")
                    }
                }
            }
        }
        .onAppear {
            coordinator.refreshClipboardDetection()
            if urlInput.isEmpty, let clip = coordinator.detectedClipboardURL {
                urlInput = clip.absoluteString
            }
        }
    }

    // MARK: - 1. 顶部服务状态与 Chromium 浏览器插件引导卡

    private var headerAndExtensionBanner: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        Text("网页高清原图采集中心")
                            .font(.system(size: 20, weight: .bold))

                        HStack(spacing: 6) {
                            PulseDotView(color: coordinator.isCollectorServerOnline ? .green : .red)
                            Text(coordinator.isCollectorServerOnline ? "本地接收服务在线 (127.0.0.1:\(String(coordinator.collectorServerPort)))" : "接收服务未启动")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(coordinator.isCollectorServerOnline ? .green : .red)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill((coordinator.isCollectorServerOnline ? Color.green : Color.red).opacity(0.13)))
                    }
                    Text("自动穿透网页压缩缩略图与 Referer 防盗链，一键抓取无损原始大图并自动完成 12 色提色、Vision 打标与画师标签归档。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()

                Button {
                    coordinator.refreshWebCollectorPage()
                    if urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let clip = coordinator.detectedClipboardURL {
                        urlInput = clip.absoluteString
                    }
                } label: {
                    Label("刷新状态", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                }
                .controlSize(.small)
                .disabled(coordinator.isRefreshingLibraryView)
                .help("重新检测剪贴板壁纸网址、校验本地接收服务状态并刷新平台作品统计 (⌘R)")
            }

            // Chromium 插件说明卡片
            HStack(spacing: 16) {
                ZStack(alignment: .bottomTrailing) {
                    AuraWallLogoView(size: 50)

                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Circle().fill(Color.accentColor))
                        .overlay(Circle().strokeBorder(AuraWallSurfaceColors.elevatedCardBackground, lineWidth: 1.5))
                        .offset(x: 3, y: 3)
                }
                .frame(width: 54, height: 54)

                VStack(alignment: .leading, spacing: 4) {
                    Text("配套 Chromium 浏览器原图采集插件（Chrome / Arc / Edge / Brave）")
                        .font(.system(size: 14, weight: .semibold))
                    Text("直接复用你在浏览器中已登录的 Pixiv / Wallhaven 会话，网页图片悬停或右键即可一键将 img-original 真原图（含多 P 作品、画师与原站标签）直传 AuraWall 入库。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text("安装方式：打开浏览器扩展管理页 (chrome://extensions) -> 开启右上角「开发者模式」 -> 点击右侧定位后，直接将该插件文件夹拖入扩展页（或在选择框按 ⌘+Shift+G 粘贴路径）。")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                }

                Spacer()

                Button {
                    coordinator.revealBrowserExtensionInFinder()
                } label: {
                    Label("在 Finder 定位插件目录", systemImage: "folder.fill")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(14)
            .glassCard(cornerRadius: 14)
        }
    }

    // MARK: - 1b. 本地已入库 Pixiv / Wallhaven / Konachan 作品原始标题与标签批量同步卡

    private var batchMetadataSyncCard: some View {
        let recognizedCount = coordinator.wallpapers.filter { $0.artworkId != nil }.count
        return HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.indigo.opacity(0.14))
                    .frame(width: 48, height: 48)
                Image(systemName: "tag.circle.fill")
                    .font(.system(size: 23))
                    .foregroundStyle(.indigo)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("原站原始命名、画师与中文标签自动补全（已识别 \(recognizedCount) 张平台作品）")
                    .font(.system(size: 14, weight: .semibold))
                Text("自动为本地按作品 ID 命名的 Pixiv、Wallhaven、Konachan/Yande.re 图片拉取原始作品标题、画师名与官方中文翻译标签。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if coordinator.metadataSyncRemainingCount > 0 {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("同步中 (剩余 \(coordinator.metadataSyncRemainingCount))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.indigo)
                }
            } else {
                Button {
                    coordinator.upgradeExistingLibraryPlatformInferences()
                    coordinator.startBackgroundPlatformMetadataSync(forceRetryAll: false)
                    coordinator.showToast("已启动未补全作品的原站标题与标签后台同步")
                } label: {
                    Label("同步未补全标签", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - 2. 网址与剪贴板直接解析下载卡片

    private var directURLDownloaderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("通过网页链接 / 剪贴板直接下载原始大图", systemImage: "link.badge.plus")
                    .font(.system(size: 14, weight: .semibold))

                Spacer()

                // 支持站点徽章
                HStack(spacing: 6) {
                    ForEach(["Pixiv", "Wallhaven", "Danbooru", "Unsplash", "Konachan", "X/Twitter", "高清直链"], id: \.self) { site in
                        Text(site)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 10) {
                TextField("粘贴作品详情页网址（如 https://www.pixiv.net/artworks/... 或 https://wallhaven.cc/w/...）或缩略图链接", text: $urlInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .onSubmit {
                        triggerURLDownload()
                    }

                Button {
                    if let str = NSPasteboard.general.string(forType: .string) {
                        urlInput = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } label: {
                    Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                }

                Button {
                    triggerURLDownload()
                } label: {
                    Label("解析并下载原图", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            // 站点鉴权状态概览与一键跳转设置中心（含 SauceNAO 免费 API Key 直达链接）
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("直链与搜源凭证：")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                ForEach([CredentialSite.pixiv, .wallhaven, .sauceNAO, .danbooru, .moebooru]) { site in
                    let st = coordinator.validationStatus(for: site).state
                    let dotColor: Color = (st == .valid) ? .green : (st == .parsedPending ? .blue : (st == .invalid ? .red : .secondary.opacity(0.45)))
                    HStack(spacing: 4) {
                        Circle().fill(dotColor).frame(width: 6, height: 6)
                        Text(site.shortName)
                            .font(.system(size: 10.5, weight: st == .valid ? .semibold : .regular))
                            .foregroundStyle(st == .notConfigured ? .secondary : .primary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.05)))
                }

                Spacer()

                Button {
                    NSWorkspace.shared.open(OriginalImageSearcher.sauceNAOApiKeyObtainURL)
                } label: {
                    Label("免费获取 SauceNAO Key ↗", systemImage: "arrow.up.right.square")
                        .font(.system(size: 11))
                }
                .controlSize(.small)

                Button {
                    coordinator.openSettings(tab: .credentials)
                } label: {
                    Label("配置 Cookie / 站点凭证", systemImage: "gearshape.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - 3. 实时采集与入库队列

    private var downloadQueueSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("采集与原图下载记录 (\(coordinator.downloadTasks.count))")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if !coordinator.downloadTasks.isEmpty {
                    Button("清理已完成记录") {
                        coordinator.clearFinishedDownloadTasks()
                    }
                    .controlSize(.small)
                }
            }

            if coordinator.downloadTasks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("暂无进行中的采集任务，通过浏览器插件一键采集或在上方粘贴链接后会在此实时显示进度")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(28)
                .glassCard(cornerRadius: 12)
            } else {
                let wallpapersLookup = Dictionary(
                    coordinator.wallpapers.map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                ForEach(coordinator.downloadTasks) { task in
                    let linkedWP = task.resultingWallpaperId.flatMap { wallpapersLookup[$0] }
                    let isSelectedForPreview = (linkedWP != nil && coordinator.selectedCollectorWallpaperId == linkedWP?.id)

                    HStack(spacing: 12) {
                        if let wp = linkedWP, !wp.isGlobalBlocked {
                            Color.clear
                                .frame(width: 56, height: 38)
                                .overlay {
                                    AsyncThumbnailView(
                                        fileURL: wp.fileURL,
                                        fileHash: wp.fileHash,
                                        primaryHex: wp.primaryHex,
                                        tier: .grid,
                                        contentMode: .fill,
                                        focalPoint: wp.resolvedFocalPoint
                                    )
                                }
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .background {
                                    if isSelectedForPreview {
                                        QuickLookSelectedCardAnchor(
                                            anchorKey: "collector:\(wp.id.uuidString)",
                                            layout: .aspectFill(topCornerRadius: 6, bottomCornerRadius: 6)
                                        )
                                    }
                                }
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
                                )
                        } else {
                            statusIcon(for: task.status)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(task.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Text(task.platform.displayName)
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                    .foregroundStyle(Color.accentColor)
                            }

                            Text(task.errorMessage ?? task.sourceUrl)
                                .font(.system(size: 11))
                                .foregroundStyle(task.status == .failed ? .red : .secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text(task.status.rawValue)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(statusColor(for: task.status))

                        if let wpId = task.resultingWallpaperId {
                            if task.status == .completed,
                               task.title.hasPrefix("覆盖原图："),
                               coordinator.canUndoOriginalOverwrite(for: wpId) {
                                Button {
                                    coordinator.undoOriginalOverwrite(forWallpaperId: wpId)
                                } label: {
                                    Label("撤回覆盖", systemImage: "arrow.uturn.backward")
                                }
                                .controlSize(.small)
                                .tint(.orange)
                                .disabled(coordinator.upgradingWallpaperIds.contains(wpId))
                            }

                            if let wp = linkedWP, !wp.isGlobalBlocked {
                                Button {
                                    QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                    coordinator.selectedCollectorWallpaperId = wp.id
                                    QuickLookPreviewCoordinator.shared.presentQuickLook(
                                        for: wp,
                                        anchorKey: "collector:\(wp.id.uuidString)"
                                    )
                                } label: {
                                    Label("预览", systemImage: "eye")
                                }
                                .controlSize(.small)
                                .help("快速预览已入库无损原图 (空格)")
                            }

                            Button("在图库查看") {
                                coordinator.selectedWallpaperId = wpId
                                coordinator.selectedSection = .allWallpapers
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .nativeCardClick(
                        isEnabled: linkedWP != nil && !(linkedWP?.isGlobalBlocked ?? true),
                        onSingleClick: {
                            guard let wp = linkedWP, !wp.isGlobalBlocked else { return }
                            QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.selectedCollectorWallpaperId = wp.id
                            }
                        },
                        onDoubleClick: {
                            guard let wp = linkedWP, !wp.isGlobalBlocked else { return }
                            QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                            coordinator.selectedCollectorWallpaperId = wp.id
                            QuickLookPreviewCoordinator.shared.presentQuickLook(
                                for: wp,
                                anchorKey: "collector:\(wp.id.uuidString)"
                            )
                        }
                    )
                    .glassCard(cornerRadius: 11, isHighlighted: isSelectedForPreview)
                    .overlay {
                        if isSelectedForPreview {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.88), lineWidth: 1.8)
                                .allowsHitTesting(false)
                        }
                    }
                    .id("collector_task_\(task.id.uuidString)")
                }
            }
        }
    }

    private func triggerURLDownload() {
        let target = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        coordinator.collectFromWebURLString(target)
        urlInput = ""
    }

    @ViewBuilder
    private func statusIcon(for status: CollectDownloadTaskItem.Status) -> some View {
        switch status {
        case .resolving, .downloading, .analyzing:
            ProgressView().controlSize(.small).frame(width: 22, height: 22)
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 18))
        case .duplicate:
            Image(systemName: "arrow.triangle.merge").foregroundStyle(.orange).font(.system(size: 16))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.system(size: 18))
        }
    }

    private func statusColor(for status: CollectDownloadTaskItem.Status) -> Color {
        switch status {
        case .resolving, .downloading, .analyzing: return .accentColor
        case .completed: return .green
        case .duplicate: return .orange
        case .failed: return .red
        }
    }
}
