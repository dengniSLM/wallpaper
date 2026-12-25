import Foundation
import SwiftUI
import SwiftData
import AppKit
import ServiceManagement

// MARK: - 全局核心状态协调器（串联图库、离线分析、目录监听、规则引擎与网页采集）

@MainActor
@Observable
public final class AppCoordinator {
    // MARK: - 持久化容器与核心数据集
    public let modelContainer: ModelContainer
    public var modelContext: ModelContext { modelContainer.mainContext }

    public private(set) var wallpapers: [WallpaperItem] = []
    public private(set) var albums: [AlbumItem] = []
    public private(set) var watchedFolders: [SourceFolderItem] = []
    public private(set) var rules: [ScheduleRuleItem] = []

    // MARK: - 画廊筛选与导航状态
    public enum SidebarSection: Hashable {
        case allWallpapers
        case favorites
        case recentWeb
        case activeOnDesktop
        case blocked
        case style(WallpaperStyleCategory)
        case album(UUID)
        case folder(UUID)
        case rulesEngine
        case webCollector
        case settings
    }

    public enum SortOrder: String, CaseIterable, Identifiable {
        case newest = "最新入库"
        case highestRes = "最高分辨率"
        case titleAZ = "名称 A-Z"
        case random = "随机探索"

        public var id: String { rawValue }
    }

    public var selectedSection: SidebarSection = .allWallpapers
    public var galleryFilter = SmartFilterCriteria()
    public var sortOrder: SortOrder = .newest
    public var gridCardMinWidth: Double = 240
    public var selectedWallpaperId: UUID?
    public var isShowingInspector: Bool = true

    // MARK: - 环境感知与规则调度实时状态
    public let contextMonitor = ContextMonitor()
    public var environment: EnvironmentSnapshot { contextMonitor.currentSnapshot }

    public var isEnginePaused: Bool = false {
        didSet {
            UserDefaults.standard.set(isEnginePaused, forKey: "AuraWall.EnginePaused")
            if !isEnginePaused {
                evaluateAndApplyRules(reason: "恢复自动规则引擎", forceSwitch: false)
            } else {
                stopRotationTimer()
            }
        }
    }

    /// 临时锁定状态（支持限时锁定或持续锁定直到手动解锁）
    public var isIndefinitelyLocked: Bool = false
    public var lockUntilDate: Date? = nil

    public var isWallpaperLocked: Bool {
        if isIndefinitelyLocked { return true }
        if let until = lockUntilDate {
            if Date() < until { return true }
        }
        return false
    }

    public var lockStatusDescription: String? {
        if isIndefinitelyLocked {
            return "已锁定当前壁纸（暂停自动更换）"
        }
        if let until = lockUntilDate, Date() < until {
            let mins = max(1, Int(ceil(until.timeIntervalSinceNow / 60.0)))
            if mins >= 60 {
                return String(format: "已临时锁定（剩余约 %.1f 小时）", Double(mins) / 60.0)
            }
            return "已临时锁定（剩余 \(mins) 分钟）"
        }
        return nil
    }

    public private(set) var activeRuleId: UUID? = nil
    public private(set) var activeTriggerReason: String = "初始化就绪"
    public private(set) var nextRotationDate: Date? = nil
    /// 每块屏幕 ID -> 当前应用的 WallpaperItem ID
    public private(set) var activeScreenWallpapers: [String: UUID] = [:]

    /// 默认兜底池配置
    public var fallbackFollowAppearance: Bool = true {
        didSet { UserDefaults.standard.set(fallbackFollowAppearance, forKey: "AuraWall.FallbackFollowAppearance") }
    }
    public var fallbackRotationMinutes: Int = 45 {
        didSet {
            UserDefaults.standard.set(fallbackRotationMinutes, forKey: "AuraWall.FallbackRotationMinutes")
            if activeRuleId == nil { scheduleRotationTimer() }
        }
    }
    public var fallbackScalingMode: WallpaperScalingMode = .fill {
        didSet { UserDefaults.standard.set(fallbackScalingMode.rawValue, forKey: "AuraWall.FallbackScalingMode") }
    }
    public var batteryPowerSaverEnabled: Bool = true {
        didSet { UserDefaults.standard.set(batteryPowerSaverEnabled, forKey: "AuraWall.BatteryPowerSaver") }
    }
    public var pixivCookie: String = "" {
        didSet { UserDefaults.standard.set(pixivCookie, forKey: "AuraWall.PixivCookie") }
    }

    // MARK: - 后台分析进度、网页采集服务与轻提示
    public private(set) var analyzingCount: Int = 0
    public private(set) var isCollectorServerOnline: Bool = false
    public private(set) var downloadTasks: [CollectDownloadTaskItem] = []
    public private(set) var detectedClipboardURL: URL? = nil
    public private(set) var toastMessage: String? = nil

    private var folderMonitor: FolderMonitor?
    private var collectorServer: LocalCollectorServer?
    private var rotationTimer: Timer?
    private var sequentialCursor: Int = 0
    private var randomSeedMap: [UUID: Int] = [:]
    private var toastDismissTask: Task<Void, Never>?

    // MARK: - 初始化与引导

    public init(inMemoryOnly: Bool = false) {
        let schema = Schema([
            WallpaperItem.self,
            AlbumItem.self,
            SourceFolderItem.self,
            ScheduleRuleItem.self
        ])
        let config: ModelConfiguration
        if inMemoryOnly {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            let dbURL = StorageService.shared.appSupportDirectory.appendingPathComponent("AuraWallStore.sqlite")
            config = ModelConfiguration(schema: schema, url: dbURL)
        }

        do {
            self.modelContainer = try ModelContainer(for: schema, configurations: [config])
        } catch {
            // 数据库结构变更兜底内存容器防止启动崩溃
            self.modelContainer = try! ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
            )
        }

        self.loadUserPreferences()
        self.reloadAllDataFromStore()

        if !inMemoryOnly {
            self.bootstrapFirstLaunchExperienceIfNeeded()
            self.setupFolderMonitoring()
            self.setupEnvironmentAndRuleEngine()
            self.setupLocalCollectorServer()
            self.resumePendingImageAnalyses()
            self.refreshClipboardDetection()
        }
    }

    private func loadUserPreferences() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "AuraWall.FallbackFollowAppearance") != nil {
            fallbackFollowAppearance = defaults.bool(forKey: "AuraWall.FallbackFollowAppearance")
        }
        if let mins = defaults.object(forKey: "AuraWall.FallbackRotationMinutes") as? Int {
            fallbackRotationMinutes = mins
        }
        if let rawScale = defaults.string(forKey: "AuraWall.FallbackScalingMode"),
           let mode = WallpaperScalingMode(rawValue: rawScale) {
            fallbackScalingMode = mode
        }
        if defaults.object(forKey: "AuraWall.BatteryPowerSaver") != nil {
            batteryPowerSaverEnabled = defaults.bool(forKey: "AuraWall.BatteryPowerSaver")
        }
        isEnginePaused = defaults.bool(forKey: "AuraWall.EnginePaused")
        pixivCookie = defaults.string(forKey: "AuraWall.PixivCookie") ?? ""
    }

    public func reloadAllDataFromStore() {
        let wpDesc = FetchDescriptor<WallpaperItem>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        self.wallpapers = (try? modelContext.fetch(wpDesc)) ?? []

        let albumDesc = FetchDescriptor<AlbumItem>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)])
        self.albums = (try? modelContext.fetch(albumDesc)) ?? []

        let folderDesc = FetchDescriptor<SourceFolderItem>(sortBy: [SortDescriptor(\.displayName)])
        self.watchedFolders = (try? modelContext.fetch(folderDesc)) ?? []

        let ruleDesc = FetchDescriptor<ScheduleRuleItem>(sortBy: [SortDescriptor(\.priority), SortDescriptor(\.createdAt)])
        self.rules = (try? modelContext.fetch(ruleDesc)) ?? []
        syncServerStatusSnapshot()
    }

    private func syncServerStatusSnapshot() {
        collectorServer?.updateStatusSnapshot(
            wallpaperCount: wallpapers.filter { !$0.isGlobalBlocked }.count,
            activeRuleName: activeRule?.name ?? "默认兜底池"
        )
    }

    private func saveStore() {
        try? modelContext.save()
        reloadAllDataFromStore()
    }

    /// 首次启动开箱即用：自动生成精选多色系 4K 艺术演示集与 3 条实用自动化规则
    private func bootstrapFirstLaunchExperienceIfNeeded() {
        let initKey = "AuraWall.HasBootstrappedV1"
        guard !UserDefaults.standard.bool(forKey: initKey) else { return }
        UserDefaults.standard.set(true, forKey: initKey)

        if wallpapers.isEmpty {
            importBuiltInDemoWallpapers(applyFirstToDesktop: false, silent: true)
        }

        if rules.isEmpty {
            let templates = RuleEngine.builtInRuleTemplates()
            // 默认预置：1. 专注编码沉浸空间（高优临时覆盖） 2. 夜间深色护眼 3. 日间明亮清新
            let selectedIndices = [2, 0, 1]
            for (rank, tplIdx) in selectedIndices.enumerated() where tplIdx < templates.count {
                let rule = templates[tplIdx].builder(rank * 10)
                // 默认将编码专注规则设为可选待开启，日夜规则默认开启，避免首次打开直接因 IDE 抢占日常展示
                if tplIdx == 2 {
                    rule.isEnabled = false
                }
                modelContext.insert(rule)
            }
            saveStore()
        }
    }

    // MARK: - 画廊动态过滤计算

    public var activeRule: ScheduleRuleItem? {
        guard let id = activeRuleId else { return nil }
        return rules.first(where: { $0.id == id })
    }

    public var activeDesktopWallpaperIds: Set<UUID> {
        Set(activeScreenWallpapers.values)
    }

    /// 当前正在主屏幕或第一块屏幕上使用的壁纸对象
    public var primaryActiveWallpaper: WallpaperItem? {
        if let firstScreen = environment.screens.first,
           let wpId = activeScreenWallpapers[firstScreen.id],
           let found = wallpapers.first(where: { $0.id == wpId }) {
            return found
        }
        if let anyId = activeScreenWallpapers.values.first {
            return wallpapers.first(where: { $0.id == anyId })
        }
        return wallpapers.first(where: { !$0.isGlobalBlocked })
    }

    public var selectedWallpaper: WallpaperItem? {
        guard let id = selectedWallpaperId else { return nil }
        return wallpapers.first(where: { $0.id == id })
    }

    /// 根据左侧边栏分区与顶部多维筛选栏实时计算可见壁纸列表
    public var filteredWallpapers: [WallpaperItem] {
        var base: [WallpaperItem]

        switch selectedSection {
        case .allWallpapers, .rulesEngine, .webCollector, .settings:
            base = wallpapers.filter { !$0.isGlobalBlocked }
        case .favorites:
            base = wallpapers.filter { $0.isFavorite && !$0.isGlobalBlocked }
        case .recentWeb:
            base = wallpapers.filter { $0.sourcePlatform != .local && !$0.isGlobalBlocked }
        case .activeOnDesktop:
            let activeIds = activeDesktopWallpaperIds
            base = wallpapers.filter { activeIds.contains($0.id) }
        case .blocked:
            base = wallpapers.filter { $0.isGlobalBlocked }
        case .style(let styleCat):
            base = wallpapers.filter { $0.styleCategory == styleCat && !$0.isGlobalBlocked }
        case .album(let albumId):
            if let album = albums.first(where: { $0.id == albumId }) {
                let set = Set(album.wallpaperIds)
                base = wallpapers.filter { set.contains($0.id) && !$0.isGlobalBlocked }
            } else {
                base = []
            }
        case .folder(let folderId):
            base = wallpapers.filter { $0.sourceFolderId == folderId && !$0.isGlobalBlocked }
        }

        if !galleryFilter.isEmpty {
            base = base.filter { $0.matches(criteria: galleryFilter) }
        }

        switch sortOrder {
        case .newest:
            return base.sorted { $0.createdAt > $1.createdAt }
        case .highestRes:
            return base.sorted { ($0.pixelWidth * $0.pixelHeight) > ($1.pixelWidth * $1.pixelHeight) }
        case .titleAZ:
            return base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .random:
            return base.sorted { (randomSeedMap[$0.id] ?? $0.id.hashValue) < (randomSeedMap[$1.id] ?? $1.id.hashValue) }
        }
    }

    public func reshuffleRandomSort() {
        var map: [UUID: Int] = [:]
        for wp in wallpapers {
            map[wp.id] = Int.random(in: Int.min...Int.max)
        }
        randomSeedMap = map
        sortOrder = .random
    }

    /// 统计各样式分类下的可用壁纸数量（供左侧导航边栏徽章显示）
    public var styleCounts: [WallpaperStyleCategory: Int] {
        var dict: [WallpaperStyleCategory: Int] = [:]
        for wp in wallpapers where !wp.isGlobalBlocked {
            dict[wp.styleCategory, default: 0] += 1
        }
        return dict
    }

    // MARK: - 图库导入、生成演示集与异步分析

    /// 一键生成并导入内置 8 张多色系 4K/超宽/竖屏演示壁纸
    public func importBuiltInDemoWallpapers(applyFirstToDesktop: Bool = false, silent: Bool = false) {
        let generated = DemoWallpaperGenerator.generateDemoWallpapers()
        var newlyAdded = 0
        let existingHashes = Set(wallpapers.map(\.fileHash))

        for (url, spec) in generated {
            guard let (hash, size) = try? StorageService.shared.computeFastFileHash(for: url),
                  !existingHashes.contains(hash) else { continue }

            let analysis = ImageAnalyzer.performSyncAnalysis(
                at: url,
                sourcePlatform: .local,
                hintTags: spec.presetTags
            )
            var tags = spec.presetTags.map { WallpaperTagEntry(name: $0, source: .manual) }
            if let vTags = analysis?.visionTags {
                tags.append(contentsOf: vTags)
            }

            let item = WallpaperItem(
                title: spec.title,
                filePath: url.path,
                fileHash: hash,
                fileSizeBytes: size,
                storageType: .managed,
                pixelWidth: analysis?.pixelWidth ?? spec.width,
                pixelHeight: analysis?.pixelHeight ?? spec.height,
                primaryHex: analysis?.primaryHex ?? "#2B303C",
                paletteHexList: analysis?.paletteHexList ?? ["#2B303C"],
                standardColor: analysis?.standardColor ?? .blue,
                brightness: analysis?.brightness ?? .neutral,
                warmth: analysis?.warmth ?? .neutral,
                styleCategory: spec.presetStyle,
                tags: tags,
                isAnalyzed: true,
                sourcePlatform: .local
            )
            modelContext.insert(item)
            newlyAdded += 1
        }

        if newlyAdded > 0 {
            saveStore()
            if !silent {
                showToast("已生成并导入 \(newlyAdded) 张精选 4K 演示壁纸")
            }
            if applyFirstToDesktop, let first = wallpapers.first {
                applyWallpaperManually(first)
            }
        } else if !silent {
            showToast("演示壁纸集已在图库中")
        }
    }

    /// 导入拖拽或文件选择器选中的散图/文件夹至托管图库
    public func importURLsToManagedLibrary(_ urls: [URL]) {
        Task { @MainActor in
            var imageURLs: [URL] = []
            for url in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                    if isDir.boolValue {
                        imageURLs.append(contentsOf: StorageService.shared.scanImageFiles(in: url, includeSubfolders: true))
                    } else if StorageService.shared.isSupportedImageFile(url) {
                        imageURLs.append(url)
                    }
                }
            }

            guard !imageURLs.isEmpty else {
                showToast("未发现支持的图片文件")
                return
            }

            var existingHashes = Set(wallpapers.map(\.fileHash))
            var newlyInserted: [WallpaperItem] = []

            for srcURL in imageURLs {
                guard let (hash, size) = try? StorageService.shared.computeFastFileHash(for: srcURL) else { continue }
                if existingHashes.contains(hash) { continue }

                // 如果文件已经在托管目录下则原位纳管，否则复制到托管目录
                let managedRoot = StorageService.shared.managedLibraryDirectory.standardizedFileURL.path
                let finalURL: URL
                if srcURL.standardizedFileURL.path.hasPrefix(managedRoot) {
                    finalURL = srcURL
                } else {
                    guard let copied = try? StorageService.shared.copyToManagedLibrary(from: srcURL) else { continue }
                    finalURL = copied
                }

                let dims = StorageService.shared.readImageDimensions(at: finalURL) ?? (1920, 1080)
                let title = srcURL.deletingPathExtension().lastPathComponent
                let item = WallpaperItem(
                    title: title,
                    filePath: finalURL.path,
                    fileHash: hash,
                    fileSizeBytes: size,
                    storageType: .managed,
                    pixelWidth: dims.width,
                    pixelHeight: dims.height,
                    isAnalyzed: false,
                    sourcePlatform: .local
                )
                modelContext.insert(item)
                existingHashes.insert(hash)
                newlyInserted.append(item)
            }

            if !newlyInserted.isEmpty {
                saveStore()
                showToast("已导入 \(newlyInserted.count) 张壁纸，后台智能识别中...")
                enqueueAnalysis(for: newlyInserted)
            } else {
                showToast("所选图片已存在于图库中（已自动跳过重复项）")
            }
        }
    }

    private func resumePendingImageAnalyses() {
        let pending = wallpapers.filter { !$0.isAnalyzed }
        if !pending.isEmpty {
            enqueueAnalysis(for: pending)
        }
    }

    private func enqueueAnalysis(for items: [WallpaperItem]) {
        guard !items.isEmpty else { return }
        analyzingCount += items.count

        for item in items {
            let itemId = item.id
            let fileURL = item.fileURL
            let platform = item.sourcePlatform
            let hintTags = item.tags.map(\.name)

            Task { @MainActor [weak self] in
                let result = await ImageAnalyzer.shared.analyzeImage(
                    at: fileURL,
                    sourcePlatform: platform,
                    hintTags: hintTags
                )
                guard let self = self else { return }
                self.analyzingCount = max(0, self.analyzingCount - 1)

                if let res = result,
                   let target = self.wallpapers.first(where: { $0.id == itemId }) {
                    target.pixelWidth = res.pixelWidth
                    target.pixelHeight = res.pixelHeight
                    target.aspectCategory = res.aspectCategory
                    target.resolutionTier = res.resolutionTier
                    target.primaryHex = res.primaryHex
                    target.paletteHexList = res.paletteHexList
                    target.standardColor = res.standardColor
                    target.brightnessLevel = res.brightness
                    target.warmthLevel = res.warmth
                    target.styleCategory = res.styleCategory

                    var mergedTags = target.tags
                    mergedTags.append(contentsOf: res.visionTags)
                    target.tags = mergedTags
                    target.isAnalyzed = true
                    try? self.modelContext.save()
                }
            }
        }
    }

    // MARK: - 外部文件夹绑定与 FSEvents 实时增量同步

    private func setupFolderMonitoring() {
        folderMonitor = FolderMonitor { [weak self] changedRoots in
            Task { @MainActor in
                self?.syncWatchedFolders(matchingPaths: changedRoots)
            }
        }
        refreshWatchedFolderStream()
        // 启动时做一次静默增量对账
        syncAllWatchedFolders(silent: true)
    }

    private func refreshWatchedFolderStream() {
        let activePaths = watchedFolders.filter(\.isEnabled).map(\.folderPath)
        folderMonitor?.updateWatchedFolders(activePaths)
    }

    public func addWatchedFolder(url: URL) {
        let standardizedPath = url.standardizedFileURL.path
        if watchedFolders.contains(where: { $0.folderPath == standardizedPath }) {
            showToast("该文件夹已在监听列表中")
            return
        }

        let folder = SourceFolderItem(
            displayName: url.lastPathComponent,
            folderPath: standardizedPath,
            isEnabled: true,
            includeSubfolders: true,
            mapSubfolderToTag: true
        )
        modelContext.insert(folder)
        saveStore()
        refreshWatchedFolderStream()
        syncSingleWatchedFolder(folder, silent: false)
    }

    public func removeWatchedFolder(_ folder: SourceFolderItem, removeIndexedWallpapers: Bool = true) {
        let folderId = folder.id
        if removeIndexedWallpapers {
            for wp in wallpapers where wp.sourceFolderId == folderId {
                modelContext.delete(wp)
            }
        }
        if case .folder(let selectedId) = selectedSection, selectedId == folderId {
            selectedSection = .allWallpapers
        }
        modelContext.delete(folder)
        saveStore()
        refreshWatchedFolderStream()
        showToast("已解绑监听目录")
    }

    public func syncAllWatchedFolders(silent: Bool = false) {
        for folder in watchedFolders where folder.isEnabled {
            syncSingleWatchedFolder(folder, silent: silent)
        }
    }

    private func syncWatchedFolders(matchingPaths paths: [String]) {
        let pathSet = Set(paths)
        for folder in watchedFolders where folder.isEnabled && pathSet.contains(folder.folderPath) {
            syncSingleWatchedFolder(folder, silent: true)
        }
    }

    public func syncSingleWatchedFolder(_ folder: SourceFolderItem, silent: Bool) {
        let rootURL = URL(fileURLWithPath: folder.folderPath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: rootURL.path) else { return }

        let scannedURLs = StorageService.shared.scanImageFiles(in: rootURL, includeSubfolders: folder.includeSubfolders)
        let scannedPathSet = Set(scannedURLs.map { $0.standardizedFileURL.path })

        // 1. 清理该监听目录下已被外部删除的原文件索引
        var removedCount = 0
        for wp in wallpapers where wp.sourceFolderId == folder.id {
            let stdPath = URL(fileURLWithPath: wp.filePath).standardizedFileURL.path
            if !scannedPathSet.contains(stdPath) && !FileManager.default.fileExists(atPath: wp.filePath) {
                modelContext.delete(wp)
                removedCount += 1
            }
        }

        // 2. 增量发现新图片入库（原位引用，不复制原图）
        var existingPaths = Set(wallpapers.map { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path })
        var existingHashes = Set(wallpapers.map(\.fileHash))
        var newlyIndexed: [WallpaperItem] = []

        for fileURL in scannedURLs {
            let stdPath = fileURL.standardizedFileURL.path
            if existingPaths.contains(stdPath) { continue }
            guard let (hash, size) = try? StorageService.shared.computeFastFileHash(for: fileURL) else { continue }
            if existingHashes.contains(hash) { continue }

            var initialTags: [WallpaperTagEntry] = []
            if folder.mapSubfolderToTag {
                let parentName = fileURL.deletingLastPathComponent().lastPathComponent
                if !parentName.isEmpty && parentName != rootURL.lastPathComponent {
                    initialTags.append(WallpaperTagEntry(name: parentName, source: .folder))
                }
            }

            let dims = StorageService.shared.readImageDimensions(at: fileURL) ?? (1920, 1080)
            let wp = WallpaperItem(
                title: fileURL.deletingPathExtension().lastPathComponent,
                filePath: stdPath,
                fileHash: hash,
                fileSizeBytes: size,
                storageType: .external,
                pixelWidth: dims.width,
                pixelHeight: dims.height,
                tags: initialTags,
                isAnalyzed: false,
                sourcePlatform: .local,
                sourceFolderId: folder.id
            )
            modelContext.insert(wp)
            existingPaths.insert(stdPath)
            existingHashes.insert(hash)
            newlyIndexed.append(wp)
        }

        folder.lastSyncedAt = Date()
        let folderItemCount = wallpapers.filter { $0.sourceFolderId == folder.id }.count + newlyIndexed.count - removedCount
        folder.indexedCount = max(0, folderItemCount)
        saveStore()

        if !newlyIndexed.isEmpty {
            enqueueAnalysis(for: newlyIndexed)
            if !silent {
                showToast("已从「\(folder.displayName)」同步 \(newlyIndexed.count) 张新壁纸")
            }
        } else if !silent {
            showToast("目录「\(folder.displayName)」已是最新状态")
        }
    }

    // MARK: - 壁纸与相册增删改管理

    public func toggleFavorite(_ item: WallpaperItem) {
        item.isFavorite.toggle()
        saveStore()
        showToast(item.isFavorite ? "已加入收藏 ❤️" : "已取消收藏")
    }

    public func toggleGlobalBlock(_ item: WallpaperItem) {
        item.isGlobalBlocked.toggle()
        saveStore()
        if item.isGlobalBlocked && activeDesktopWallpaperIds.contains(item.id) {
            switchNextWallpaper(reason: "当前壁纸被移入屏蔽列表")
        } else {
            showToast(item.isGlobalBlocked ? "已移入屏蔽图库" : "已恢复至正常图库")
        }
    }

    public func deleteWallpaper(_ item: WallpaperItem, alsoTrashManagedFile: Bool = true) {
        if alsoTrashManagedFile && item.storageType == .managed {
            try? FileManager.default.trashItem(at: item.fileURL, resultingItemURL: nil)
        }
        let deletedId = item.id
        if selectedWallpaperId == deletedId {
            selectedWallpaperId = nil
        }
        for album in albums where album.wallpaperIds.contains(deletedId) {
            album.wallpaperIds.removeAll { $0 == deletedId }
        }
        modelContext.delete(item)
        saveStore()
        showToast("已删除壁纸")
    }

    public func addManualTag(_ tagName: String, to item: WallpaperItem) {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = item.tags
        list.insert(WallpaperTagEntry(name: trimmed, source: .manual), at: 0)
        item.tags = list
        saveStore()
    }

    public func removeTag(_ entry: WallpaperTagEntry, from item: WallpaperItem) {
        item.tags = item.tags.filter { $0.id != entry.id }
        saveStore()
    }

    public func createAlbum(name: String, iconName: String = "photo.stack.fill") {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let album = AlbumItem(name: trimmed, iconName: iconName, sortOrder: albums.count)
        modelContext.insert(album)
        saveStore()
        showToast("已创建相册「\(trimmed)」")
    }

    public func deleteAlbum(_ album: AlbumItem) {
        if case .album(let id) = selectedSection, id == album.id {
            selectedSection = .allWallpapers
        }
        modelContext.delete(album)
        saveStore()
        showToast("已删除相册")
    }

    public func toggleWallpaper(_ item: WallpaperItem, inAlbum album: AlbumItem) {
        if let idx = album.wallpaperIds.firstIndex(of: item.id) {
            album.wallpaperIds.remove(at: idx)
            showToast("已从「\(album.name)」移除")
        } else {
            album.wallpaperIds.append(item.id)
            showToast("已添加至相册「\(album.name)」")
        }
        saveStore()
    }

    // MARK: - 自动化规则引擎编排与桌面壁纸应用

    private func setupEnvironmentAndRuleEngine() {
        contextMonitor.onEnvironmentChanged = { [weak self] _, reason in
            guard let self = self else { return }
            self.evaluateAndApplyRules(reason: reason, forceSwitch: false)
        }
        contextMonitor.startMonitoring()

        // 初始化读取当前屏幕状态并执行首次规则评估（不强行覆盖用户当前桌面，除非规则状态明确命中且未暂停）
        evaluateCurrentWinningRuleOnly()
        scheduleRotationTimer()
    }

    private func evaluateCurrentWinningRuleOnly() {
        let winner = RuleEngine.evaluateWinningRule(rules: rules, snapshot: environment)
        activeRuleId = winner?.id
        activeTriggerReason = winner.map { "命中规则：\($0.name)" } ?? "默认兜底壁纸池"
        syncServerStatusSnapshot()
    }

    /// 评估所有规则优先级并在规则发生变化或主动触发时应用壁纸
    public func evaluateAndApplyRules(reason: String, forceSwitch: Bool) {
        let previousRuleId = activeRuleId
        let winner = RuleEngine.evaluateWinningRule(rules: rules, snapshot: environment)
        activeRuleId = winner?.id
        activeTriggerReason = reason
        syncServerStatusSnapshot()

        if isEnginePaused || isWallpaperLocked {
            if !forceSwitch {
                return
            }
        }

        let ruleChanged = (previousRuleId != winner?.id)
        if forceSwitch || ruleChanged || activeScreenWallpapers.isEmpty {
            dispatchWallpapers(for: winner)
            scheduleRotationTimer()
        }
    }

    /// 一键在当前生效规则下换下一张壁纸
    public func switchNextWallpaper(reason: String = "手动切换下一张") {
        let winner = RuleEngine.evaluateWinningRule(rules: rules, snapshot: environment)
        activeRuleId = winner?.id
        activeTriggerReason = reason
        dispatchWallpapers(for: winner)
        scheduleRotationTimer()
    }

    /// 手动在画廊或详情页将指定壁纸应用到桌面
    public func applyWallpaperManually(
        _ item: WallpaperItem,
        toScreen targetScreenInfo: ConnectedScreenInfo? = nil,
        scalingMode overrideScaling: WallpaperScalingMode? = nil
    ) {
        let scaling = overrideScaling ?? activeRule?.scalingMode ?? fallbackScalingMode
        let preferDark = (environment.appearance == .dark)

        if let screenInfo = targetScreenInfo,
           let nsScreen = WallpaperApplier.shared.findNSScreen(matching: screenInfo) {
            let ok = WallpaperApplier.shared.applyWallpaper(
                fileURL: item.fileURL,
                primaryHex: item.primaryHex,
                scalingMode: scaling,
                preferDarkBackdrop: preferDark,
                to: nsScreen
            )
            if ok {
                activeScreenWallpapers[screenInfo.id] = item.id
                item.lastUsedAt = Date()
                try? modelContext.save()
                showToast("已应用至「\(screenInfo.localizedName)」")
            }
        } else {
            let ok = WallpaperApplier.shared.applyWallpaperToAllScreens(
                fileURL: item.fileURL,
                primaryHex: item.primaryHex,
                scalingMode: scaling,
                preferDarkBackdrop: preferDark
            )
            if ok {
                for sc in environment.screens {
                    activeScreenWallpapers[sc.id] = item.id
                }
                item.lastUsedAt = Date()
                try? modelContext.save()
                showToast("已设为桌面壁纸 (\(scaling.shortName))")
            }
        }
    }

    /// 根据某条规则（或默认兜底池 nil）向各连接的显示器分发并渲染壁纸
    private func dispatchWallpapers(for rule: ScheduleRuleItem?) {
        let screens = environment.screens
        guard !screens.isEmpty else { return }

        let dispatchMode = rule?.multiScreenMode ?? .independentMatch
        let scalingMode = rule?.scalingMode ?? fallbackScalingMode
        let shuffle = rule?.shuffleOrder ?? true
        let preferDark = (environment.appearance == .dark)

        switch dispatchMode {
        case .syncSame:
            let primaryScreen = screens.first
            let candidates = RuleEngine.candidateWallpapers(
                for: rule,
                screen: primaryScreen,
                allWallpapers: wallpapers,
                albums: albums,
                fallbackFollowAppearance: fallbackFollowAppearance,
                currentAppearance: environment.appearance
            )
            let currentId = primaryScreen.flatMap { activeScreenWallpapers[$0.id] }
            guard let chosen = RuleEngine.pickNextWallpaper(
                from: candidates,
                currentWallpaperId: currentId,
                shuffle: shuffle,
                sequentialCursor: &sequentialCursor
            ) else { return }

            if WallpaperApplier.shared.applyWallpaperToAllScreens(
                fileURL: chosen.fileURL,
                primaryHex: chosen.primaryHex,
                scalingMode: scalingMode,
                preferDarkBackdrop: preferDark
            ) {
                for sc in screens {
                    activeScreenWallpapers[sc.id] = chosen.id
                }
                chosen.lastUsedAt = Date()
                try? modelContext.save()
            }

        case .independentMatch, .specificScreen:
            var usedInThisRound = Set<UUID>()
            for sc in screens {
                if dispatchMode == .specificScreen,
                   let targetName = rule?.targetScreenName,
                   !targetName.isEmpty,
                   !sc.localizedName.localizedCaseInsensitiveContains(targetName) {
                    continue
                }
                guard let nsScreen = WallpaperApplier.shared.findNSScreen(matching: sc) else { continue }

                var candidates = RuleEngine.candidateWallpapers(
                    for: rule,
                    screen: sc,
                    allWallpapers: wallpapers,
                    albums: albums,
                    fallbackFollowAppearance: fallbackFollowAppearance,
                    currentAppearance: environment.appearance
                )
                // 多屏同时独立抽图时，若候选充足，尽量让左右两块屏幕抽到不同壁纸更具层次感
                let nonDuplicate = candidates.filter { !usedInThisRound.contains($0.id) }
                if !nonDuplicate.isEmpty {
                    candidates = nonDuplicate
                }

                let currentId = activeScreenWallpapers[sc.id]
                guard let chosen = RuleEngine.pickNextWallpaper(
                    from: candidates,
                    currentWallpaperId: currentId,
                    shuffle: shuffle,
                    sequentialCursor: &sequentialCursor
                ) else { continue }

                if WallpaperApplier.shared.applyWallpaper(
                    fileURL: chosen.fileURL,
                    primaryHex: chosen.primaryHex,
                    scalingMode: scalingMode,
                    preferDarkBackdrop: preferDark,
                    to: nsScreen
                ) {
                    activeScreenWallpapers[sc.id] = chosen.id
                    usedInThisRound.insert(chosen.id)
                    chosen.lastUsedAt = Date()
                }
            }
            try? modelContext.save()
        }
    }

    // MARK: - 定时轮换计时器与锁定/屏蔽控制

    private func scheduleRotationTimer() {
        stopRotationTimer()
        guard !isEnginePaused else { return }

        var baseMinutes = activeRule?.rotationIntervalMinutes ?? fallbackRotationMinutes
        guard baseMinutes > 0 else {
            nextRotationDate = nil
            return
        }

        // 电池供电省电策略：自动延长 2 倍轮换间隔
        if batteryPowerSaverEnabled && environment.powerMode == .battery {
            baseMinutes *= 2
        }

        let interval = TimeInterval(baseMinutes * 60)
        nextRotationDate = Date().addingTimeInterval(interval)

        rotationTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if !self.isEnginePaused && !self.isWallpaperLocked {
                    self.switchNextWallpaper(reason: "定时轮换触发")
                } else {
                    self.nextRotationDate = Date().addingTimeInterval(interval)
                }
            }
        }
    }

    private func stopRotationTimer() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        nextRotationDate = nil
    }

    /// 锁定当前桌面壁纸（minutes == nil 表示持续锁定直到手动解锁）
    public func lockCurrentWallpaper(forMinutes minutes: Int?) {
        if let mins = minutes {
            isIndefinitelyLocked = false
            lockUntilDate = Date().addingTimeInterval(TimeInterval(mins * 60))
            showToast("已临时锁定当前壁纸 \(mins >= 60 ? "\(mins / 60) 小时" : "\(mins) 分钟") 🔒")
        } else {
            isIndefinitelyLocked = true
            lockUntilDate = nil
            showToast("已持续锁定当前壁纸 🔒")
        }
    }

    public func unlockWallpaper() {
        isIndefinitelyLocked = false
        lockUntilDate = nil
        showToast("已解除壁纸锁定 🔓")
        scheduleRotationTimer()
    }

    /// 菜单栏快捷负反馈：在当前生效规则中屏蔽当前壁纸并立即换下一张
    public func blockCurrentWallpaperInActiveRule() {
        guard let current = primaryActiveWallpaper else { return }
        if let rule = activeRule {
            if !rule.excludedWallpaperIds.contains(current.id) {
                rule.excludedWallpaperIds.append(current.id)
            }
            saveStore()
            showToast("已从规则「\(rule.name)」中屏蔽此图")
        } else {
            current.isGlobalBlocked = true
            saveStore()
            showToast("已将此图移入屏蔽列表")
        }
        if isWallpaperLocked {
            isIndefinitelyLocked = false
            lockUntilDate = nil
        }
        switchNextWallpaper(reason: "屏蔽当前图片后自动切换")
    }

    // MARK: - 规则增删改与优先级排序

    public func addOrUpdateRule(_ rule: ScheduleRuleItem, isNew: Bool) {
        if isNew {
            modelContext.insert(rule)
        }
        normalizeRulePriorities()
        saveStore()
        evaluateAndApplyRules(reason: "更新自动化规则「\(rule.name)」", forceSwitch: false)
        showToast(isNew ? "已添加规则「\(rule.name)」" : "已保存规则「\(rule.name)」")
    }

    public func deleteRule(_ rule: ScheduleRuleItem) {
        let name = rule.name
        modelContext.delete(rule)
        saveStore()
        normalizeRulePriorities()
        saveStore()
        evaluateAndApplyRules(reason: "删除规则「\(name)」", forceSwitch: false)
        showToast("已删除规则「\(name)」")
    }

    public func moveRule(_ rule: ScheduleRuleItem, direction: Int) {
        var ordered = rules.sorted { $0.priority < $1.priority }
        guard let idx = ordered.firstIndex(where: { $0.id == rule.id }) else { return }
        let targetIdx = idx + direction
        guard targetIdx >= 0 && targetIdx < ordered.count else { return }
        ordered.swapAt(idx, targetIdx)
        for (i, item) in ordered.enumerated() {
            item.priority = i * 10
        }
        saveStore()
        evaluateAndApplyRules(reason: "调整规则优先级", forceSwitch: false)
    }

    private func normalizeRulePriorities() {
        let ordered = rules.sorted { $0.priority < $1.priority }
        for (i, item) in ordered.enumerated() {
            item.priority = i * 10
        }
    }

    // MARK: - 网页原图采集服务（本地 127.0.0.1 API + 剪贴板 URL 解析）

    private func setupLocalCollectorServer() {
        let server = LocalCollectorServer(
            onCollectPayloads: { [weak self] payloads in
                Task { @MainActor in
                    self?.enqueueWebCollectPayloads(payloads)
                }
            }
        )
        server.start(port: LocalCollectorServer.defaultPort)
        self.collectorServer = server
        self.isCollectorServerOnline = true
        syncServerStatusSnapshot()
    }

    /// 检测剪贴板中是否含有 Pixiv / Wallhaven / Unsplash / Konachan 等可采集链接
    public func refreshClipboardDetection() {
        if let str = NSPasteboard.general.string(forType: .string),
           let url = SiteURLParser.extractCandidateURL(from: str) {
            detectedClipboardURL = url
        } else {
            detectedClipboardURL = nil
        }
    }

    /// 从任意作品页网址或图片 URL 解析并下载高清原图入库
    public func collectFromWebURLString(_ rawString: String) {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = SiteURLParser.extractCandidateURL(from: trimmed) ?? URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            showToast("请输入有效的 http/https 作品页或图片网址")
            return
        }

        let host = (url.host ?? "").lowercased()
        let platform: WallpaperSourcePlatform =
            host.contains("pixiv") || host.contains("pximg") ? .pixiv :
            host.contains("wallhaven") ? .wallhaven :
            host.contains("unsplash") ? .unsplash :
            host.contains("konachan") || host.contains("yande.re") ? .konachan : .web

        let placeholderTask = CollectDownloadTaskItem(
            title: url.lastPathComponent.isEmpty ? (url.host ?? "网页原图") : url.lastPathComponent,
            sourceUrl: url.absoluteString,
            platform: platform,
            status: .resolving
        )
        downloadTasks.insert(placeholderTask, at: 0)
        let placeholderId = placeholderTask.id
        let cookieSnapshot = self.pixivCookie

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let payloads = try await SiteURLParser.shared.resolveOriginalPayloads(from: url, pixivCookie: cookieSnapshot)
                self.downloadTasks.removeAll { $0.id == placeholderId }
                self.enqueueWebCollectPayloads(payloads)
            } catch {
                if let idx = self.downloadTasks.firstIndex(where: { $0.id == placeholderId }) {
                    self.downloadTasks[idx].status = .failed
                    self.downloadTasks[idx].errorMessage = error.localizedDescription
                }
                self.showToast("解析失败：\(error.localizedDescription)")
            }
        }
    }

    /// 执行原图下载、哈希去重、落盘托管与离线提色/Vision 打标
    public func enqueueWebCollectPayloads(_ payloads: [WebCollectRequestPayload]) {
        for payload in payloads {
            let platform = WallpaperSourcePlatform(rawValue: payload.platform ?? "") ?? (
                payload.imageUrl.contains("pximg") ? .pixiv :
                payload.imageUrl.contains("wallhaven") ? .wallhaven :
                payload.imageUrl.contains("unsplash") ? .unsplash :
                payload.imageUrl.contains("konachan") ? .konachan : .web
            )
            let displayTitle = (payload.title?.isEmpty == false)
                ? payload.title!
                : (URL(string: payload.imageUrl)?.deletingPathExtension().lastPathComponent ?? "采集原图")

            let taskItem = CollectDownloadTaskItem(
                title: displayTitle,
                sourceUrl: payload.pageUrl ?? payload.imageUrl,
                platform: platform,
                status: .downloading
            )
            downloadTasks.insert(taskItem, at: 0)
            let taskId = taskItem.id

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                do {
                    let (data, ext) = try await LocalCollectorServer.downloadOriginalImageData(for: payload)

                    let savedURL = try StorageService.shared.saveDownloadedDataToManagedLibrary(
                        data: data,
                        suggestedName: displayTitle,
                        fileExtension: ext,
                        platform: platform
                    )

                    let (hash, size) = try StorageService.shared.computeFastFileHash(for: savedURL)
                    if let existing = self.wallpapers.first(where: { $0.fileHash == hash }) {
                        // 已存在相同原图，删除刚写入的冗余文件并标记去重跳过
                        try? FileManager.default.removeItem(at: savedURL)
                        self.updateDownloadTask(id: taskId, status: .duplicate, resultingWallpaperId: existing.id)
                        self.showToast("图库已存在该原图，已自动去重")
                        return
                    }

                    self.updateDownloadTask(id: taskId, status: .analyzing)
                    let webTagNames = payload.tags ?? []
                    let analysis = await ImageAnalyzer.shared.analyzeImage(
                        at: savedURL,
                        sourcePlatform: platform,
                        hintTags: webTagNames
                    )

                    var combinedTags = webTagNames.map { WallpaperTagEntry(name: $0, source: .web) }
                    if let vTags = analysis?.visionTags {
                        combinedTags.append(contentsOf: vTags)
                    }

                    let dims = (analysis?.pixelWidth ?? 1920, analysis?.pixelHeight ?? 1080)
                    let wp = WallpaperItem(
                        title: displayTitle,
                        filePath: savedURL.path,
                        fileHash: hash,
                        fileSizeBytes: size,
                        storageType: .managed,
                        pixelWidth: dims.0,
                        pixelHeight: dims.1,
                        primaryHex: analysis?.primaryHex ?? "#2B303C",
                        paletteHexList: analysis?.paletteHexList ?? ["#2B303C"],
                        standardColor: analysis?.standardColor ?? .blue,
                        brightness: analysis?.brightness ?? .neutral,
                        warmth: analysis?.warmth ?? .neutral,
                        styleCategory: analysis?.styleCategory ?? (platform == .pixiv ? .anime : .other),
                        tags: combinedTags,
                        isAnalyzed: true,
                        sourcePlatform: platform,
                        sourcePageUrl: payload.pageUrl,
                        originalImageUrl: payload.imageUrl,
                        authorName: payload.author,
                        artworkId: payload.artworkId
                    )
                    self.modelContext.insert(wp)
                    self.saveStore()

                    self.updateDownloadTask(id: taskId, status: .completed, resultingWallpaperId: wp.id)
                    self.showToast("已采集原图入库：\(displayTitle)")
                } catch {
                    self.updateDownloadTask(id: taskId, status: .failed, error: error.localizedDescription)
                    self.showToast("原图下载失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func updateDownloadTask(
        id: UUID,
        status: CollectDownloadTaskItem.Status,
        error: String? = nil,
        resultingWallpaperId: UUID? = nil
    ) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }) else { return }
        downloadTasks[idx].status = status
        if let err = error { downloadTasks[idx].errorMessage = err }
        if let wpId = resultingWallpaperId { downloadTasks[idx].resultingWallpaperId = wpId }
    }

    public func clearFinishedDownloadTasks() {
        downloadTasks.removeAll {
            $0.status == .completed || $0.status == .duplicate || $0.status == .failed
        }
    }

    // MARK: - 登录开机自启控制 (SMAppService)

    public var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
                showToast("已开启登录时自动启动")
            } else {
                try SMAppService.mainApp.unregister()
                showToast("已关闭登录时自动启动")
            }
        } catch {
            showToast("开机自启需要在打包为 .app 应用后生效")
        }
    }

    // MARK: - 全局丝滑轻提示 Toast

    public func showToast(_ message: String) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            toastMessage = message
        }
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.toastMessage = nil
            }
        }
    }
}
