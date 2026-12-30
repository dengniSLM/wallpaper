import Foundation
import AppKit
import SwiftUI
import QuickLookUI
import ImageIO

/// 选中预览锚点在宿主视图内的图像排版几何模式（用于精确驱动系统 Quick Look 飞出/缩回矩形与裁剪过渡图）
public enum QuickLookAnchorContentLayout: Equatable, Sendable {
    /// 图像按 `.fill` 居中（或视觉焦点）填满整个锚点视图并裁切溢出，支持独立指定顶/底圆角半径
    case aspectFill(topCornerRadius: CGFloat = 0, bottomCornerRadius: CGFloat = 0)
    /// 图像按 `.fit` 等比完整内接居中于锚点视图（扣除水平/垂直内边距），消除外层留白容器造成的缩回跳闪
    case aspectFit(horizontalInset: CGFloat = 0, verticalInset: CGFloat = 0, cornerRadius: CGFloat = 0)
}

// MARK: - 系统原生 Quick Look 预览数据项（纯值快照，跨线程安全零 SwiftData 隔离冲突）

public enum QuickLookPreviewSubject: Equatable {
    case localWallpaper(WallpaperItem, anchorKey: String)
    case localImageFile(url: URL, titleText: String, anchorKey: String)
    case discoverCandidate(RecommendationCandidate, anchorKey: String)
    case originalSearchMatch(OriginalSearchMatch, anchorKey: String)

    public var anchorKey: String {
        switch self {
        case .localWallpaper(_, let key),
             .localImageFile(_, _, let key),
             .discoverCandidate(_, let key),
             .originalSearchMatch(_, let key):
            return key
        }
    }

    /// 跨垫底预览与无损原图升级保持一致的逻辑主体标识
    public var logicalIdentityKey: String {
        switch self {
        case .localWallpaper(let wp, _):
            return "local_wp:\(wp.id.uuidString)"
        case .localImageFile(let url, _, _):
            return "local_file:\(url.standardizedFileURL.path)"
        case .discoverCandidate(let candidate, _):
            return "discover:\(candidate.uniqueKey)"
        case .originalSearchMatch(let match, _):
            return "orig_match:\(match.id)"
        }
    }

    public static func == (lhs: QuickLookPreviewSubject, rhs: QuickLookPreviewSubject) -> Bool {
        lhs.logicalIdentityKey == rhs.logicalIdentityKey && lhs.anchorKey == rhs.anchorKey
    }
}

public final class WallpaperQuickLookItem: NSObject, QLPreviewItem, @unchecked Sendable {
    public let anchorKey: String
    public let logicalIdentityKey: String
    public let wallpaperId: UUID
    public let fileURL: URL
    public let titleText: String
    public let pixelSizeHint: CGSize?
    public let focalPoint: CGPoint
    public let localFileHash: String?
    public let remotePreviewURLs: [String]

    public init(wallpaper: WallpaperItem, anchorKey: String? = nil) {
        self.anchorKey = anchorKey ?? wallpaper.id.uuidString
        self.logicalIdentityKey = "local_wp:\(wallpaper.id.uuidString)"
        self.wallpaperId = wallpaper.id
        self.fileURL = wallpaper.fileURL
        if wallpaper.pixelWidth > 0, wallpaper.pixelHeight > 0 {
            self.pixelSizeHint = CGSize(width: wallpaper.pixelWidth, height: wallpaper.pixelHeight)
        } else {
            self.pixelSizeHint = nil
        }
        self.focalPoint = wallpaper.resolvedFocalPoint
        self.localFileHash = wallpaper.fileHash
        self.remotePreviewURLs = []
        if let author = wallpaper.authorName, !author.isEmpty {
            self.titleText = "\(wallpaper.displayTitle) — @\(author) (\(wallpaper.formattedDimensions))"
        } else {
            self.titleText = "\(wallpaper.displayTitle) (\(wallpaper.formattedDimensions))"
        }
        super.init()
    }

    public init(
        anchorKey: String,
        logicalIdentityKey: String,
        wallpaperId: UUID = UUID(),
        fileURL: URL,
        titleText: String,
        pixelSizeHint: CGSize? = nil,
        focalPoint: CGPoint = CGPoint(x: 0.5, y: 0.5),
        localFileHash: String? = nil,
        remotePreviewURLs: [String] = []
    ) {
        self.anchorKey = anchorKey
        self.logicalIdentityKey = logicalIdentityKey
        self.wallpaperId = wallpaperId
        self.fileURL = fileURL
        self.titleText = titleText
        self.pixelSizeHint = pixelSizeHint
        self.focalPoint = focalPoint
        self.localFileHash = localFileHash
        self.remotePreviewURLs = remotePreviewURLs
        super.init()
    }

    public var previewItemURL: URL? { fileURL }
    public var previewItemTitle: String? { titleText }

    /// 零原图解码解析预览项真实宽高比（优先读取本地图像文件头以兼容 EXIF 旋转，其次回退元数据像素宽高提示）
    public func resolvedImageAspectRatio() -> CGFloat? {
        if let headerSize = Self.probeImageHeaderPixelSize(at: fileURL),
           headerSize.width > 1, headerSize.height > 1 {
            return headerSize.width / headerSize.height
        }
        if let hint = pixelSizeHint, hint.width > 1, hint.height > 1 {
            return hint.width / hint.height
        }
        return nil
    }

    /// 优先从一级内存缩略图缓存同步提取过渡源图像，未命中时走 `CGImageSource` 硬件一步降采样（严禁全尺寸解码 4K/8K 原图）
    public func resolveSourceThumbnailImage() -> NSImage? {
        if let hash = localFileHash, !hash.isEmpty {
            if let previewCached = ThumbnailCache.shared.cachedInMemory(fileHash: hash, tier: .preview) {
                return previewCached
            }
            if let gridCached = ThumbnailCache.shared.cachedInMemory(fileHash: hash, tier: .grid) {
                return gridCached
            }
        }
        for rawURL in remotePreviewURLs where !rawURL.isEmpty {
            for maxPx in [1600, 720, 480] {
                if let hit = ThumbnailCache.shared.cachedRemotePreview(url: rawURL, maxPixel: maxPx) {
                    return hit
                }
            }
        }
        return Self.fastDownsampledImage(at: fileURL, maxPixel: 720)
    }

    private static func probeImageHeaderPixelSize(at url: URL) -> CGSize? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        if (5...8).contains(orientation) {
            return CGSize(width: h, height: w)
        }
        return CGSize(width: w, height: h)
    }

    private static func fastDownsampledImage(at url: URL, maxPixel: Int) -> NSImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

/// 每个宿主窗口（含主窗口与图片类 `.sheet` 模态窗口）独立持有的响应者链桥接器，避免单一 NSResponder 跨窗口串链成环
@MainActor
private final class WindowQuickLookResponderBridge: NSResponder {
    weak var owner: QuickLookPreviewCoordinator?

    init(owner: QuickLookPreviewCoordinator) {
        self.owner = owner
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        owner?.acceptsPreviewPanelControl(panel) ?? false
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        owner?.beginPreviewPanelControl(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        owner?.endPreviewPanelControl(panel)
    }
}

// MARK: - macOS 原生系统级快速查看（Quick Look / 空格放大预览）协调器

@Observable
@MainActor
public final class QuickLookPreviewCoordinator: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = QuickLookPreviewCoordinator()

    /// 本地文件预览可用性状态（防范文件丢失与 CloudStorage 仅在线未下载占位符阻塞 IO）
    public enum PreviewFileAvailability: Equatable, Sendable {
        case ready
        case missing
        case cloudDataless
    }

    /// 常见按键虚拟键码常量
    public enum KeyCode {
        public static let z: UInt16 = 6
        public static let space: UInt16 = 49
        public static let escape: UInt16 = 53
        public static let leftArrow: UInt16 = 123
        public static let rightArrow: UInt16 = 124
        public static let downArrow: UInt16 = 125
        public static let upArrow: UInt16 = 126
    }

    /// 列表与多列网格键盘方向键二维框选方向
    public enum ArrowNavigationDirection: Equatable, Sendable {
        case left
        case right
        case up
        case down

        public init?(keyCode: UInt16) {
            switch keyCode {
            case KeyCode.leftArrow:
                self = .left
            case KeyCode.rightArrow:
                self = .right
            case KeyCode.upArrow:
                self = .up
            case KeyCode.downArrow:
                self = .down
            default:
                return nil
            }
        }

        /// 单列垂直列表或一维线性序列的等价步长（↑ / ← 为 -1，↓ / → 为 +1）
        public var linearStep: Int {
            switch self {
            case .left, .up:
                return -1
            case .right, .down:
                return 1
            }
        }
    }

    /// 根据 SwiftUI `LazyVGrid` 容器真实内部宽度、`GridItem(.adaptive(minimum: ...))` 最小列宽与列间距，精确解算当前每行实际列数
    public nonisolated static func adaptiveGridColumnCount(
        containerWidth: CGFloat,
        minItemWidth: CGFloat,
        spacing: CGFloat
    ) -> Int {
        guard containerWidth > 0, minItemWidth > 0 else { return 1 }
        let safeSpacing = max(0, spacing)
        let rawCount = Int(floor((containerWidth + safeSpacing + 0.001) / (minItemWidth + safeSpacing)))
        return max(1, rawCount)
    }

    /// 二维多列网格方向键框选目标索引纯函数：
    /// - `← / →`：按流式顺序左右移动 1 格，抵达首尾停驻；
    /// - `↑`：移动至正上方上一行同列（`currentIndex - columns`），位于首行时严格停驻原位，绝不误变成向左框选；
    /// - `↓`：移动至正下方下一行同列（若下方存在短尾末行但列数不足则吸附至末行末尾项），位于末行时严格停驻原位，绝不误变成向右框选。
    public nonisolated static func computeGridNavigationIndex(
        currentIndex: Int,
        itemCount: Int,
        columns: Int,
        direction: ArrowNavigationDirection
    ) -> Int? {
        guard itemCount > 0, (0..<itemCount).contains(currentIndex) else { return nil }
        let cols = max(1, columns)

        switch direction {
        case .left:
            return currentIndex > 0 ? (currentIndex - 1) : nil

        case .right:
            return (currentIndex + 1 < itemCount) ? (currentIndex + 1) : nil

        case .up:
            let currentRow = currentIndex / cols
            guard currentRow > 0 else { return nil }
            return currentIndex - cols

        case .down:
            let currentRow = currentIndex / cols
            let lastRow = (itemCount - 1) / cols
            guard currentRow < lastRow else { return nil }
            return min(currentIndex + cols, itemCount - 1)
        }
    }

    /// 图片浏览/对比类 Sheet 弹窗注册的独立空格预览与方向键导航会话（按后进先出栈顶优先响应，支持嵌套二级 Sheet）
    public struct SheetPreviewSession {
        public let id: UUID
        public let resolveSubject: @MainActor () -> QuickLookPreviewSubject?
        public let stepSelection: @MainActor (Int) -> Bool
        public let navigateSelection: @MainActor (ArrowNavigationDirection) -> Bool

        public init(
            id: UUID = UUID(),
            resolveSubject: @escaping @MainActor () -> QuickLookPreviewSubject?,
            navigateSelection: @escaping @MainActor (ArrowNavigationDirection) -> Bool
        ) {
            self.id = id
            self.resolveSubject = resolveSubject
            self.navigateSelection = navigateSelection
            self.stepSelection = { step in
                guard step != 0 else { return false }
                return navigateSelection(step < 0 ? .left : .right)
            }
        }

        public init(
            id: UUID = UUID(),
            resolveSubject: @escaping @MainActor () -> QuickLookPreviewSubject?,
            stepSelection: @escaping @MainActor (Int) -> Bool
        ) {
            self.id = id
            self.resolveSubject = resolveSubject
            self.stepSelection = stepSelection
            self.navigateSelection = { direction in
                stepSelection(direction.linearStep)
            }
        }
    }

    @ObservationIgnored public weak var coordinator: AppCoordinator?

    /// 当前正在后台拉取无损原图的逻辑主体标识（供详情弹窗等 UI 按需显示轻量加载状态）
    public private(set) var loadingRemoteOriginalIdentityKey: String? = nil

    /// 可选的远程原图下载注入钩子（默认 nil 走真实生产下载与临时缓存管线；供离线单元测试确定性验证垫底秒开与原图热升级）
    @ObservationIgnored public var customRemoteOriginalResolver: (@MainActor (QuickLookPreviewSubject) async throws -> (url: URL, isOriginal: Bool))? = nil

    @ObservationIgnored private let itemLock = NSLock()
    @ObservationIgnored private nonisolated(unsafe) var lockedPreviewItem: WallpaperQuickLookItem?

    @ObservationIgnored private var localKeyMonitor: Any?
    @ObservationIgnored private var anchorViewsByKey: [String: WeakNSViewBox] = [:]
    @ObservationIgnored private var sheetSessionStack: [SheetPreviewSession] = []
    @ObservationIgnored private var blockingModalSheetIds: Set<UUID> = []
    @ObservationIgnored private var remoteOriginalLoadTask: Task<Void, Never>? = nil

    private struct WeakNSViewBox {
        weak var view: NSView?
    }

    public override init() {
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 当前正在提供给系统 Quick Look 面板的壁纸预览快照
    public private(set) var currentPreviewItem: WallpaperQuickLookItem? {
        get {
            itemLock.lock()
            defer { itemLock.unlock() }
            return lockedPreviewItem
        }
        set {
            itemLock.lock()
            lockedPreviewItem = newValue
            itemLock.unlock()
        }
    }

    /// 系统 Quick Look 面板当前是否已创建并处于可见打开状态（未曾打开过时不触发单例初始化）
    public var isPreviewPanelVisible: Bool {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared() else {
            return false
        }
        return panel.isVisible
    }

    // MARK: - 1. 输入框焦点检测与安全触发守卫

    /// 判断给定响应者是否为正在接收文本输入的编辑控件（覆盖 SwiftUI TextField / SecureField / TextEditor 的 Field Editor 及 AppKit NSTextField / NSTextView）
    public static func isTextInputResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if responder is NSText {
            return true
        }
        if let textField = responder as? NSTextField, textField.isEditable {
            return true
        }
        if responder is NSTextInputClient, !(responder is NSWindow) {
            return true
        }
        return false
    }

    /// 判断给定窗口或挂载其上的最顶层 Sheet 当前的键盘第一响应者是否停留在任意文本输入框内
    public static func isTextInputFocused(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        let topmost = topmostActiveWindow(from: window)
        if isTextInputResponder(topmost.firstResponder) {
            return true
        }
        if topmost !== window, isTextInputResponder(window.firstResponder) {
            return true
        }
        return false
    }

    /// 沿着 `attachedSheet` 链条解析给定宿主窗口上当前处于最顶层接收交互的活跃窗口
    public static func topmostActiveWindow(from window: NSWindow) -> NSWindow {
        var current = window
        var visited = Set<ObjectIdentifier>()
        while let sheet = current.attachedSheet, visited.insert(ObjectIdentifier(sheet)).inserted {
            current = sheet
        }
        return current
    }

    /// 若当前焦点停留在文本输入框内则主动释放输入光标（用于用户在搜索后单击卡片时无缝衔接空格预览）
    public static func resignTextInputFocusIfNeeded(in window: NSWindow? = nil) {
        let baseWindow = window ?? NSApp?.keyWindow
        guard let baseWindow else { return }
        let targetWindow = topmostActiveWindow(from: baseWindow)
        if isTextInputFocused(in: targetWindow) {
            targetWindow.makeFirstResponder(nil)
        }
        if targetWindow !== baseWindow, isTextInputFocused(in: baseWindow) {
            baseWindow.makeFirstResponder(nil)
        }
    }

    /// 判断给定窗口是否为合格的主管理宿主窗口（排除状态栏 NSPanel 浮窗、无标题栏弹层与挂载了非图片 Sheet 的窗口）
    public static func isEligibleGalleryHostWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        if window.isSheet || window.sheetParent != nil { return false }
        if window.attachedSheet != nil { return false }
        return window.styleMask.contains(.titled)
    }

    /// 判断给定窗口是否为受支持的预览宿主窗口（主管理窗口，或当且仅当存在已注册的图片预览 Sheet 上下文时的对应 Sheet 窗口）
    public func isEligiblePreviewWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        if window.isSheet || window.sheetParent != nil || window.attachedSheet != nil {
            guard hasActiveImageSheetContext else { return false }
            let rootHost = rootHostWindow(from: window)
            if rootHost is NSPanel { return false }
            return rootHost.styleMask.contains(.titled)
        }
        return window.styleMask.contains(.titled)
    }

    private func rootHostWindow(from window: NSWindow) -> NSWindow {
        var current = window
        var visited = Set<ObjectIdentifier>()
        while let parent = current.sheetParent, visited.insert(ObjectIdentifier(parent)).inserted {
            current = parent
        }
        return current
    }

    // MARK: - 1B. 图片类 Sheet 会话栈与阻塞型输入子弹窗守卫

    /// 注册一个支持空格原图预览与方向键切图的图片类 Sheet 会话（支持二级嵌套 Sheet 自动栈顶接管）
    public func pushSheetPreviewSession(_ session: SheetPreviewSession) {
        sheetSessionStack.removeAll { $0.id == session.id }
        sheetSessionStack.append(session)
        if isPreviewPanelVisible {
            syncWithCoordinatorState()
        }
    }

    /// 卸载指定的图片类 Sheet 会话，并在需要时同步或收起预览面板
    public func popSheetPreviewSession(id: UUID) {
        let removed = sheetSessionStack.contains { $0.id == id }
        sheetSessionStack.removeAll { $0.id == id }
        if removed {
            syncWithCoordinatorState()
        }
    }

    /// 标记弹出了纯表单输入或非图片阻塞型子 Sheet（如「新建相册」输入弹窗），在此期间严格禁止拦截空格键
    @discardableResult
    public func pushBlockingModalSheet(id: UUID = UUID()) -> UUID {
        blockingModalSheetIds.insert(id)
        closePreviewPanelIfVisible()
        return id
    }

    public func popBlockingModalSheet(id: UUID) {
        blockingModalSheetIds.remove(id)
    }

    /// 当前是否处于已显式授权空格看图的图片类 Sheet 上下文中
    public var hasActiveImageSheetContext: Bool {
        guard blockingModalSheetIds.isEmpty else { return false }
        if !sheetSessionStack.isEmpty {
            return true
        }
        guard let coordinator else { return false }
        return coordinator.inspectingDiscoverCandidate != nil
            || coordinator.manualMergeSheetGroup != nil
            || coordinator.searchingOriginalWallpaper != nil
    }

    /// 解析当前上下文（从最顶层活跃图片 Sheet 到主窗口各分区）对应的唯一有效预览目标
    public func resolveActivePreviewSubject() -> QuickLookPreviewSubject? {
        guard blockingModalSheetIds.isEmpty else { return nil }

        // 1. 栈顶显式注册的图片类 Sheet 会话最高优先级（如二级放大对比弹窗、搜原图及并排对比弹窗、规则单图聚焦等）
        if let topSession = sheetSessionStack.last {
            return topSession.resolveSubject()
        }

        guard let coordinator else { return nil }

        // 2. 协调器直接托管的一级图片类 Sheet 状态
        if let candidate = coordinator.inspectingDiscoverCandidate {
            return .discoverCandidate(candidate, anchorKey: "discover_sheet:\(candidate.uniqueKey)")
        }

        if let manualGroup = coordinator.manualMergeSheetGroup {
            guard let wp = coordinator.activeDuplicatePreviewWallpaper(in: manualGroup) else {
                return nil
            }
            return .localWallpaper(wp, anchorKey: "dup_manual:\(wp.id.uuidString)")
        }

        if let searchingWP = coordinator.searchingOriginalWallpaper {
            return .localWallpaper(searchingWP, anchorKey: "orig_local:\(searchingWP.id.uuidString)")
        }

        // 3. 主窗口常规分区路由
        if coordinator.isInGallerySection {
            guard let wp = coordinator.activeGallerySelectedWallpaper else { return nil }
            return .localWallpaper(wp, anchorKey: wp.id.uuidString)
        }

        switch coordinator.selectedSection {
        case .discover:
            return coordinator.activeDiscoverQuickLookSubject

        case .duplicateMerger:
            guard let wp = coordinator.activeDuplicatePreviewWallpaper() else { return nil }
            return .localWallpaper(wp, anchorKey: "dup:\(wp.id.uuidString)")

        case .webCollector:
            guard let wp = coordinator.activeCollectorPreviewWallpaper else { return nil }
            return .localWallpaper(wp, anchorKey: "collector:\(wp.id.uuidString)")

        default:
            return nil
        }
    }

    /// 检查目标原图文件是否安全就绪（利用 lstat 零 IO 识别 SF_DATALESS 云端占位文件）
    public nonisolated static func checkFileAvailability(at url: URL) -> PreviewFileAvailability {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return .missing
        }
        // SF_DATALESS = 0x40000000：跳过 iCloud / OneDrive 仅在线未下载占位文件，避免阻塞主线程
        if (st.st_flags & 0x40000000) != 0 {
            return .cloudDataless
        }
        return .ready
    }

    /// 校验当前按键与窗口/协调器上下文是否满足「空格唤起或收起系统快速预览」条件
    public func canTriggerSpacebarQuickLook(
        keyCode: UInt16 = KeyCode.space,
        modifierFlags: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false,
        in window: NSWindow?,
        panelVisibleOverride: Bool? = nil
    ) -> Bool {
        // 1. 必须是纯空格键且非长按重复事件，不含 ⌘ / ⌃ / ⌥ 组合快捷键
        guard keyCode == KeyCode.space, !isARepeat else { return false }
        let disallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        guard modifierFlags.intersection(disallowedModifiers).isEmpty else { return false }

        // 2. 避让系统级模态窗口（如 NSOpenPanel / Alert）、二次确认框与阻塞型表单输入子 Sheet，排除状态栏 NSPanel 浮窗
        if NSApp?.modalWindow != nil { return false }
        guard blockingModalSheetIds.isEmpty else { return false }
        guard let coordinator, coordinator.pendingMetadataMutation == nil else { return false }

        if let window, !isEligiblePreviewWindow(window) {
            return false
        }

        // 3. 核心红线：焦点绝不能停留在任何文本输入框（含挂载在窗口上的活跃 Sheet 内的输入框）
        guard !Self.isTextInputFocused(in: window) else { return false }

        // 4. 若预览面板已打开则允许按空格关闭；否则当前上下文必须存在明确选中的可预览图片目标
        let panelOpen = panelVisibleOverride ?? isPreviewPanelVisible
        if panelOpen {
            return true
        }
        return resolveActivePreviewSubject() != nil
    }

    /// 校验当前页面或图片对比弹窗中是否允许通过上下左右方向键移动图片框选焦点
    public func canNavigateSelectionWithArrows(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags = [],
        in window: NSWindow?
    ) -> Bool {
        guard ArrowNavigationDirection(keyCode: keyCode) != nil else { return false }
        let disallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        guard modifierFlags.intersection(disallowedModifiers).isEmpty else { return false }

        if NSApp?.modalWindow != nil { return false }
        guard blockingModalSheetIds.isEmpty else { return false }
        guard let coordinator, coordinator.pendingMetadataMutation == nil else { return false }

        if let window, !isEligiblePreviewWindow(window) {
            return false
        }
        guard !Self.isTextInputFocused(in: window) else { return false }

        return resolveActivePreviewSubject() != nil
    }

    /// 校验当前按键与窗口/协调器上下文是否满足「按 Esc 键取消检视栏预览焦点编辑」条件
    public func canCancelInspectorFocalPointEditingWithEscape(
        keyCode: UInt16 = KeyCode.escape,
        modifierFlags: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false,
        in window: NSWindow?,
        panelVisibleOverride: Bool? = nil
    ) -> Bool {
        // 1. 必须是纯 Esc 键且非长按重复事件，不含 ⌘ / ⌃ / ⌥ 组合修饰键
        guard keyCode == KeyCode.escape, !isARepeat else { return false }
        let disallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        guard modifierFlags.intersection(disallowedModifiers).isEmpty else { return false }

        // 2. 若系统 Quick Look 预览浮窗正打开，第一下 Esc 必须优先关闭 Quick Look 而非取消下方定焦编辑
        let panelOpen = panelVisibleOverride ?? isPreviewPanelVisible
        guard !panelOpen else { return false }

        // 3. 避让系统级模态窗口、任何子 Sheet 弹窗（含阻塞型输入 Sheet 与图片预览 Sheet）及二次确认框
        if NSApp?.modalWindow != nil { return false }
        guard blockingModalSheetIds.isEmpty, !hasActiveImageSheetContext else { return false }
        guard let coordinator, coordinator.pendingMetadataMutation == nil else { return false }

        if let window, !Self.isEligibleGalleryHostWindow(window) {
            return false
        }

        // 4. 焦点不得停留在任何文本输入框内（确保不影响搜索框或标题/标签输入编辑）
        guard !Self.isTextInputFocused(in: window) else { return false }

        // 5. 必须正处于画廊分区且右侧检视栏可见并开启了预览焦点编辑模式
        return coordinator.isInGallerySection &&
            coordinator.isShowingInspector &&
            coordinator.isEditingInspectorFocalPoint
    }

    /// 校验当前按键与窗口焦点是否满足「在非文本输入框状态下按 ⌘Z 快捷撤回最近一次删除/浮窗动作」条件
    public func canTriggerUndoShortcut(
        keyCode: UInt16 = KeyCode.z,
        modifierFlags: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = "z",
        isARepeat: Bool = false,
        in window: NSWindow?
    ) -> Bool {
        guard !isARepeat else { return false }
        let isZKey = (keyCode == KeyCode.z) || (charactersIgnoringModifiers?.lowercased() == "z")
        guard isZKey else { return false }

        let relevantModifiers = modifierFlags.intersection([.command, .shift, .option, .control])
        guard relevantModifiers == [.command] else { return false }

        if NSApp?.modalWindow != nil { return false }
        guard blockingModalSheetIds.isEmpty else { return false }
        guard let coordinator, coordinator.pendingMetadataMutation == nil else { return false }

        // 任何文本输入框聚焦时严格放行给系统 NSTextView 原生编辑撤销
        guard !Self.isTextInputFocused(in: window) else { return false }

        return coordinator.toastAction != nil || coordinator.canUndoWallpaperDeletion
    }

    // MARK: - 2. 键盘监听挂载与预览唤起/收起/联动

    /// 绑定全局协调器并启动主窗口局部键盘监听
    public func attach(to coordinator: AppCoordinator) {
        self.coordinator = coordinator
        startMonitoringIfNeeded()
    }

    /// 主窗口卸载时停止键盘监听并自动回收系统预览面板
    public func detach() {
        cancelInFlightRemoteOriginalLoad()
        closePreviewPanelIfVisible()
        stopMonitoring()
    }

    private func cancelInFlightRemoteOriginalLoad() {
        remoteOriginalLoadTask?.cancel()
        remoteOriginalLoadTask = nil
        loadingRemoteOriginalIdentityKey = nil
    }

    /// 将轻量响应者桥接器按需挂载到宿主窗口或活跃 Sheet 窗口上，确保 AppKit `QLPreviewPanel.updateController()` 正式授予控制权
    private func installResponderBridgeIfNeeded(into window: NSWindow?) {
        guard let base = window else { return }
        let target = Self.topmostActiveWindow(from: base)
        installSingleWindowBridge(into: target)
        if target !== base {
            installSingleWindowBridge(into: base)
        }
    }

    private func installSingleWindowBridge(into window: NSWindow) {
        guard !(window is NSPanel) else { return }
        var cursor = window.nextResponder
        var visited = Set<ObjectIdentifier>()
        while let current = cursor, visited.insert(ObjectIdentifier(current)).inserted {
            if let existing = current as? WindowQuickLookResponderBridge, existing.owner === self {
                return
            }
            cursor = current.nextResponder
        }
        let bridge = WindowQuickLookResponderBridge(owner: self)
        bridge.nextResponder = window.nextResponder
        window.nextResponder = bridge
    }

    private func startMonitoringIfNeeded() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleInterceptedKeyDown(event)
        }
    }

    private func stopMonitoring() {
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    private func handleInterceptedKeyDown(_ event: NSEvent) -> NSEvent? {
        // 若当前焦点已经在系统 Quick Look 面板上，放行空格/Esc 触发原生缩回锚点动画，方向键由 panel delegate (及此处兜底) 接管
        if QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared(),
           event.window === panel {
            if panel.delegate !== self {
                panel.dataSource = self
                panel.delegate = self
            }
            return event
        }

        let targetWindow = event.window ?? NSApp?.keyWindow ?? NSApp?.mainWindow

        // 若 Quick Look 浮窗正处于打开可见态，但键盘焦点落在了下方的 Sheet 弹窗或主窗口上，按 Esc 优先平滑收起 Quick Look 浮窗而非连带关闭下方 Sheet
        if event.keyCode == KeyCode.escape,
           !event.isARepeat,
           isPreviewPanelVisible,
           !Self.isTextInputFocused(in: targetWindow) {
            closePreviewPanelIfVisible(animated: true)
            return nil
        }

        // 若主窗口画廊右侧检视栏正处于「预览焦点可视化微调」模式，按 Esc 一键回滚取消本次焦点编辑并消费按键（避免无响应按键警告音）
        if canCancelInspectorFocalPointEditingWithEscape(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            isARepeat: event.isARepeat,
            in: targetWindow
        ) {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                coordinator?.cancelInspectorFocalPointEditing()
            }
            return nil
        }

        // 空格键：唤起或收起系统原生放大预览（拦截返回 nil 消除 macOS 默认无响应按键警告音）
        if canTriggerSpacebarQuickLook(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            isARepeat: event.isARepeat,
            in: targetWindow
        ) {
            installResponderBridgeIfNeeded(into: targetWindow)
            toggleQuickLookPreview()
            return nil
        }

        // 上下左右方向键：在当前列表/多列网格或对比弹窗已聚焦图片且非输入框聚焦时，按二维布局上下跨行或左右相邻框选（若预览面板打开则同步刷新大图）
        if canNavigateSelectionWithArrows(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            in: targetWindow
        ), let direction = ArrowNavigationDirection(keyCode: event.keyCode) {
            _ = navigatePreviewSelection(direction: direction)
            return nil
        }

        // ⌘Z 快捷键：非输入框聚焦时，一键触发底部撤回浮窗或还原最近一次删除的壁纸
        if canTriggerUndoShortcut(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            isARepeat: event.isARepeat,
            in: targetWindow
        ), let coordinator {
            if coordinator.toastAction != nil {
                coordinator.triggerToastAction()
            } else if coordinator.canUndoWallpaperDeletion {
                _ = coordinator.undoWallpaperDeletion()
            }
            return nil
        }

        return event
    }

    /// 切换系统 Quick Look 预览面板开关状态
    public func toggleQuickLookPreview() {
        if isPreviewPanelVisible {
            cancelInFlightRemoteOriginalLoad()
            closePreviewPanelIfVisible(animated: true)
            return
        }
        // 若正在后台拉取尚未弹窗的远程原图，再次按空格即取消拉取
        if loadingRemoteOriginalIdentityKey != nil {
            cancelInFlightRemoteOriginalLoad()
            return
        }
        guard let subject = resolveActivePreviewSubject() else { return }
        presentQuickLook(subject: subject)
    }

    /// 指定本地壁纸立即唤起或刷新系统 Quick Look 放大预览
    public func presentQuickLook(for wallpaper: WallpaperItem, anchorKey: String? = nil) {
        presentQuickLook(subject: .localWallpaper(wallpaper, anchorKey: anchorKey ?? wallpaper.id.uuidString))
    }

    /// 指定灵感推荐候选作品立即唤起或刷新系统 Quick Look 无损原图预览（零污染临时缓存 + 0ms 垫底秒开热升级）
    public func presentQuickLook(for candidate: RecommendationCandidate, anchorKey: String? = nil) {
        let resolvedAnchor = anchorKey ?? (
            coordinator?.inspectingDiscoverCandidate?.uniqueKey == candidate.uniqueKey
                ? "discover_sheet:\(candidate.uniqueKey)"
                : "discover:\(candidate.uniqueKey)"
        )
        presentQuickLook(subject: .discoverCandidate(candidate, anchorKey: resolvedAnchor))
    }

    /// 指定全网搜原图远端命中项立即唤起或刷新系统 Quick Look 原图预览
    public func presentQuickLook(for match: OriginalSearchMatch, anchorKey: String? = nil) {
        presentQuickLook(subject: .originalSearchMatch(match, anchorKey: anchorKey ?? "orig_match:\(match.id)"))
    }

    /// 统一预览分发入口（兼容本地实体、外部临时图片与远程图站无损原图异步热升级）
    public func presentQuickLook(subject: QuickLookPreviewSubject, openPanel: Bool = true) {
        cancelInFlightRemoteOriginalLoad()
        installResponderBridgeIfNeeded(into: NSApp?.keyWindow ?? NSApp?.mainWindow)

        switch subject {
        case .localWallpaper(let wallpaper, let anchorKey):
            switch Self.checkFileAvailability(at: wallpaper.fileURL) {
            case .missing:
                if openPanel {
                    coordinator?.showToast("原图文件不存在或已被移动，无法预览")
                }
                return
            case .cloudDataless:
                if openPanel {
                    coordinator?.showToast("该壁纸为云盘仅在线文件，请先下载至本地后再预览")
                }
                return
            case .ready:
                break
            }
            let item = WallpaperQuickLookItem(wallpaper: wallpaper, anchorKey: anchorKey)
            applyPreviewItemAndRefreshPanel(item, forceOrderFront: openPanel)

        case .localImageFile(let url, let titleText, let anchorKey):
            switch Self.checkFileAvailability(at: url) {
            case .missing:
                if openPanel {
                    coordinator?.showToast("本地临时图片不存在或已被清理，无法预览")
                }
                return
            case .cloudDataless:
                if openPanel {
                    coordinator?.showToast("该图片为云盘仅在线文件，请先下载至本地后再预览")
                }
                return
            case .ready:
                break
            }
            let item = WallpaperQuickLookItem(
                anchorKey: anchorKey,
                logicalIdentityKey: subject.logicalIdentityKey,
                fileURL: url,
                titleText: titleText
            )
            applyPreviewItemAndRefreshPanel(item, forceOrderFront: openPanel)

        case .discoverCandidate(let candidate, let anchorKey):
            presentDiscoverCandidateQuickLook(candidate, anchorKey: anchorKey, subject: subject, openPanel: openPanel)

        case .originalSearchMatch(let match, let anchorKey):
            presentOriginalSearchMatchQuickLook(match, anchorKey: anchorKey, subject: subject, openPanel: openPanel)
        }
    }

    private static func makeCandidatePreviewTitle(_ candidate: RecommendationCandidate, suffix: String? = nil) -> String {
        let base: String
        if let author = candidate.authorName, !author.isEmpty {
            base = "\(candidate.title) — @\(author) (\(candidate.formattedDimensions))"
        } else {
            base = "\(candidate.title) (\(candidate.formattedDimensions))"
        }
        if let suffix, !suffix.isEmpty {
            return "\(base) · \(suffix)"
        }
        return base
    }

    private static func makeSearchMatchPreviewTitle(_ match: OriginalSearchMatch, suffix: String? = nil) -> String {
        let dims = match.formattedDimensions ?? match.platform.displayName
        let base: String
        if let author = match.authorName, !author.isEmpty {
            base = "\(match.title) — @\(author) (\(dims))"
        } else {
            base = "\(match.title) (\(dims))"
        }
        if let suffix, !suffix.isEmpty {
            return "\(base) · \(suffix)"
        }
        return base
    }

    private func presentDiscoverCandidateQuickLook(
        _ candidate: RecommendationCandidate,
        anchorKey: String,
        subject: QuickLookPreviewSubject,
        openPanel: Bool
    ) {
        // 1. 已在本地可用图库中：0ms 直接打开本地无损原图！
        if let existingWP = coordinator?.existingLibraryWallpaper(for: candidate),
           Self.checkFileAvailability(at: existingWP.fileURL) == .ready {
            let item = WallpaperQuickLookItem(wallpaper: existingWP, anchorKey: anchorKey)
            applyPreviewItemAndRefreshPanel(item, forceOrderFront: openPanel)
            return
        }

        // 2. 零污染临时缓存目录已存在无损真原图（如先前预览或桌面试映已缓存）：0ms 直接秒开！
        let candidateSizeHint: CGSize? = (candidate.pixelWidth > 0 && candidate.pixelHeight > 0)
            ? CGSize(width: candidate.pixelWidth, height: candidate.pixelHeight)
            : nil
        let candidateRemoteURLs = [candidate.previewImageUrl, candidate.fallbackPreviewUrl, candidate.originalImageUrl]
            .compactMap { $0 }
            .filter { !$0.isEmpty }

        if customRemoteOriginalResolver == nil,
           let cachedOrig = AppCoordinator.existingCachedLosslessOriginalURL(for: candidate) {
            let item = WallpaperQuickLookItem(
                anchorKey: anchorKey,
                logicalIdentityKey: subject.logicalIdentityKey,
                fileURL: cachedOrig,
                titleText: Self.makeCandidatePreviewTitle(candidate, suffix: "无损原图"),
                pixelSizeHint: candidateSizeHint,
                remotePreviewURLs: candidateRemoteURLs
            )
            applyPreviewItemAndRefreshPanel(item, forceOrderFront: openPanel)
            return
        }

        // 3. 尚未缓存无损原图：先用内存/磁盘已就绪的高清缩略图 0 延迟垫底秒开面板，后台并行拉取真原图并在完成后无感热升级！
        let safeToken = candidate.uniqueKey
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
        let stageDestination = StorageService.shared.trialPreviewCacheDirectory
            .appendingPathComponent("ql_stage_\(safeToken).jpg")

        if let stagedURL = ThumbnailCache.shared.exportFastStagedPreviewFileIfAvailable(
            urls: [candidate.previewImageUrl, candidate.fallbackPreviewUrl, candidate.originalImageUrl],
            destinationURL: stageDestination
        ) {
            let stagedItem = WallpaperQuickLookItem(
                anchorKey: anchorKey,
                logicalIdentityKey: subject.logicalIdentityKey,
                fileURL: stagedURL,
                titleText: Self.makeCandidatePreviewTitle(candidate, suffix: "正在加载无损原图..."),
                pixelSizeHint: candidateSizeHint,
                remotePreviewURLs: candidateRemoteURLs
            )
            applyPreviewItemAndRefreshPanel(stagedItem, forceOrderFront: openPanel)
        } else if openPanel {
            coordinator?.showToast("正在拉取《\(candidate.title)》无损原图预览...")
        }

        startAsyncRemoteOriginalUpgrade(
            for: subject,
            openPanelWhenReady: openPanel,
            titleBuilder: { isOriginal in
                Self.makeCandidatePreviewTitle(candidate, suffix: isOriginal ? "无损原图" : "高清预览")
            }
        )
    }

    private func presentOriginalSearchMatchQuickLook(
        _ match: OriginalSearchMatch,
        anchorKey: String,
        subject: QuickLookPreviewSubject,
        openPanel: Bool
    ) {
        let matchSizeHint: CGSize? = {
            if let w = match.pixelWidth, let h = match.pixelHeight, w > 0, h > 0 {
                return CGSize(width: w, height: h)
            }
            return nil
        }()
        let matchRemoteURLs = [match.previewImageUrl, match.hdImageUrl, match.fallbackPreviewUrl]
            .compactMap { $0 }
            .filter { !$0.isEmpty }

        if customRemoteOriginalResolver == nil,
           let cachedOrig = AppCoordinator.existingCachedLosslessOriginalURL(for: match) {
            let item = WallpaperQuickLookItem(
                anchorKey: anchorKey,
                logicalIdentityKey: subject.logicalIdentityKey,
                fileURL: cachedOrig,
                titleText: Self.makeSearchMatchPreviewTitle(match, suffix: "候选源原图"),
                pixelSizeHint: matchSizeHint,
                remotePreviewURLs: matchRemoteURLs
            )
            applyPreviewItemAndRefreshPanel(item, forceOrderFront: openPanel)
            return
        }

        let safeHash = String(match.id.hashValue.magnitude)
        let stageDestination = StorageService.shared.trialPreviewCacheDirectory
            .appendingPathComponent("ql_match_stage_\(safeHash).jpg")

        if let stagedURL = ThumbnailCache.shared.exportFastStagedPreviewFileIfAvailable(
            urls: [match.previewImageUrl, match.hdImageUrl, match.fallbackPreviewUrl],
            destinationURL: stageDestination
        ) {
            let stagedItem = WallpaperQuickLookItem(
                anchorKey: anchorKey,
                logicalIdentityKey: subject.logicalIdentityKey,
                fileURL: stagedURL,
                titleText: Self.makeSearchMatchPreviewTitle(match, suffix: "正在加载候选源原图..."),
                pixelSizeHint: matchSizeHint,
                remotePreviewURLs: matchRemoteURLs
            )
            applyPreviewItemAndRefreshPanel(stagedItem, forceOrderFront: openPanel)
        } else if openPanel {
            coordinator?.showToast("正在拉取候选源《\(match.title)》原图预览...")
        }

        startAsyncRemoteOriginalUpgrade(
            for: subject,
            openPanelWhenReady: openPanel,
            titleBuilder: { isOriginal in
                Self.makeSearchMatchPreviewTitle(match, suffix: isOriginal ? "候选源原图" : "高清预览")
            }
        )
    }

    private func startAsyncRemoteOriginalUpgrade(
        for subject: QuickLookPreviewSubject,
        openPanelWhenReady: Bool,
        titleBuilder: @escaping @MainActor (Bool) -> String
    ) {
        let targetIdentity = subject.logicalIdentityKey
        let targetAnchor = subject.anchorKey
        let authSnap = coordinator?.currentSiteAuthBundle ?? SiteAuthBundle()
        let customResolver = customRemoteOriginalResolver
        loadingRemoteOriginalIdentityKey = targetIdentity

        remoteOriginalLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.loadingRemoteOriginalIdentityKey == targetIdentity {
                    self.loadingRemoteOriginalIdentityKey = nil
                }
            }

            do {
                let resolved: (url: URL, isOriginal: Bool)
                if let customResolver {
                    resolved = try await customResolver(subject)
                } else {
                    switch subject {
                    case .discoverCandidate(let candidate, _):
                        let res = try await AppCoordinator.resolveOrDownloadOriginalPreviewFile(for: candidate, auth: authSnap)
                        resolved = (res.fileURL, res.isLosslessOriginal)
                    case .originalSearchMatch(let match, _):
                        let res = try await AppCoordinator.resolveOrDownloadOriginalPreviewFile(for: match, auth: authSnap)
                        resolved = (res.fileURL, res.isLosslessOriginal)
                    default:
                        return
                    }
                }

                guard !Task.isCancelled else { return }
                guard Self.checkFileAvailability(at: resolved.url) == .ready else { return }

                // 确保用户在此期间没有切走焦点或关掉预览面板
                let activeNow = self.resolveActivePreviewSubject()
                let stillFocusedOnSame = (activeNow?.logicalIdentityKey == targetIdentity)
                    || (self.currentPreviewItem?.logicalIdentityKey == targetIdentity)
                guard stillFocusedOnSame else { return }

                let effectiveAnchor = activeNow?.logicalIdentityKey == targetIdentity
                    ? (activeNow?.anchorKey ?? targetAnchor)
                    : targetAnchor
                let upgradedSizeHint: CGSize?
                let upgradedRemoteURLs: [String]
                switch subject {
                case .discoverCandidate(let cand, _):
                    upgradedSizeHint = (cand.pixelWidth > 0 && cand.pixelHeight > 0)
                        ? CGSize(width: cand.pixelWidth, height: cand.pixelHeight)
                        : nil
                    upgradedRemoteURLs = [cand.previewImageUrl, cand.fallbackPreviewUrl, cand.originalImageUrl]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                case .originalSearchMatch(let m, _):
                    if let w = m.pixelWidth, let h = m.pixelHeight, w > 0, h > 0 {
                        upgradedSizeHint = CGSize(width: w, height: h)
                    } else {
                        upgradedSizeHint = nil
                    }
                    upgradedRemoteURLs = [m.previewImageUrl, m.hdImageUrl, m.fallbackPreviewUrl]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                default:
                    upgradedSizeHint = nil
                    upgradedRemoteURLs = []
                }
                let upgradedItem = WallpaperQuickLookItem(
                    anchorKey: effectiveAnchor,
                    logicalIdentityKey: targetIdentity,
                    fileURL: resolved.url,
                    titleText: titleBuilder(resolved.isOriginal),
                    pixelSizeHint: upgradedSizeHint,
                    remotePreviewURLs: upgradedRemoteURLs
                )

                if self.isPreviewPanelVisible {
                    self.applyPreviewItemAndRefreshPanel(upgradedItem, forceOrderFront: false)
                } else if openPanelWhenReady && self.currentPreviewItem == nil {
                    self.applyPreviewItemAndRefreshPanel(upgradedItem, forceOrderFront: true)
                } else {
                    self.currentPreviewItem = upgradedItem
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !self.isPreviewPanelVisible && openPanelWhenReady {
                    self.coordinator?.showToast("原图预览拉取失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func applyPreviewItemAndRefreshPanel(_ item: WallpaperQuickLookItem, forceOrderFront: Bool) {
        currentPreviewItem = item

        if !forceOrderFront {
            guard isPreviewPanelVisible, let panel = QLPreviewPanel.shared() else { return }
            if panel.dataSource !== self { panel.dataSource = self }
            if panel.delegate !== self { panel.delegate = self }
            panel.reloadData()
            panel.refreshCurrentPreviewItem()
            return
        }

        guard let panel = QLPreviewPanel.shared() else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.updateController()
        if panel.dataSource !== self {
            panel.dataSource = self
        }
        if panel.delegate !== self {
            panel.delegate = self
        }
        panel.reloadData()
        panel.refreshCurrentPreviewItem()
    }

    /// 若系统预览面板处于可见状态则收起关闭（用户按键主动关闭时 `animated = true` 走原生缩回锚点动画，窗口卸载/切页无目标时瞬时隐藏）
    public func closePreviewPanelIfVisible(animated: Bool = false) {
        cancelInFlightRemoteOriginalLoad()
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(),
              panel.isVisible else {
            return
        }
        if animated {
            panel.close()
        } else {
            panel.orderOut(nil)
        }
    }

    /// 当选中图片、左侧导航分区、过滤结果或顶层 Sheet 上下文发生变化时同步已打开的预览面板
    public func syncWithCoordinatorState() {
        guard isPreviewPanelVisible else { return }
        guard let activeSubject = resolveActivePreviewSubject() else {
            closePreviewPanelIfVisible()
            return
        }

        if currentPreviewItem?.logicalIdentityKey == activeSubject.logicalIdentityKey,
           currentPreviewItem?.anchorKey == activeSubject.anchorKey {
            return
        }

        presentQuickLook(subject: activeSubject, openPanel: false)
    }

    /// 按二维方向（↑ 上一行同列 / ↓ 下一行同列 / ← 左一张 / → 右一张）在当前活跃上下文中移动选中焦点，并在预览面板开启时即时刷新预览大图
    @discardableResult
    public func navigatePreviewSelection(direction: ArrowNavigationDirection) -> Bool {
        guard blockingModalSheetIds.isEmpty else { return false }

        let didNavigate: Bool
        if let topSession = sheetSessionStack.last {
            didNavigate = topSession.navigateSelection(direction)
        } else if let coordinator {
            if coordinator.inspectingDiscoverCandidate != nil {
                didNavigate = coordinator.navigateDiscoverPreviewSelection(direction: direction)
            } else if let manualGroup = coordinator.manualMergeSheetGroup {
                didNavigate = coordinator.navigateDuplicatePreviewFocus(direction: direction, in: manualGroup) != nil
            } else if coordinator.searchingOriginalWallpaper != nil {
                didNavigate = false
            } else if coordinator.isInGallerySection {
                didNavigate = coordinator.navigateGallerySelection(direction: direction) != nil
            } else {
                switch coordinator.selectedSection {
                case .discover:
                    didNavigate = coordinator.navigateDiscoverPreviewSelection(direction: direction)
                case .duplicateMerger:
                    didNavigate = coordinator.navigateDuplicatePreviewFocus(direction: direction) != nil
                case .webCollector:
                    didNavigate = coordinator.navigateCollectorPreviewSelection(direction: direction) != nil
                default:
                    didNavigate = false
                }
            }
        } else {
            didNavigate = false
        }

        if didNavigate, isPreviewPanelVisible, let nextSubject = resolveActivePreviewSubject() {
            presentQuickLook(subject: nextSubject, openPanel: false)
        }
        return didNavigate
    }

    /// 按线性步长在当前活跃上下文（顶层对比弹窗 / 推荐列表 / 合并列表 / 画廊网格）中切换选中图片，并在预览面板开启时即时刷新预览大图
    @discardableResult
    public func stepPreviewSelection(by step: Int) -> Bool {
        guard step != 0, blockingModalSheetIds.isEmpty else { return false }
        if step == -1 {
            return navigatePreviewSelection(direction: .left)
        }
        if step == 1 {
            return navigatePreviewSelection(direction: .right)
        }

        let didStep: Bool
        if let topSession = sheetSessionStack.last {
            didStep = topSession.stepSelection(step)
        } else if let coordinator {
            if coordinator.inspectingDiscoverCandidate != nil {
                didStep = coordinator.stepDiscoverPreviewSelection(by: step)
            } else if let manualGroup = coordinator.manualMergeSheetGroup {
                didStep = coordinator.stepDuplicatePreviewFocus(by: step, in: manualGroup) != nil
            } else if coordinator.searchingOriginalWallpaper != nil {
                didStep = false
            } else if coordinator.isInGallerySection {
                didStep = coordinator.selectAdjacentWallpaperInGallery(step: step) != nil
            } else {
                switch coordinator.selectedSection {
                case .discover:
                    didStep = coordinator.stepDiscoverPreviewSelection(by: step)
                case .duplicateMerger:
                    didStep = coordinator.stepDuplicatePreviewFocus(by: step) != nil
                case .webCollector:
                    didStep = coordinator.stepCollectorPreviewSelection(by: step) != nil
                default:
                    didStep = false
                }
            }
        } else {
            didStep = false
        }

        if didStep, isPreviewPanelVisible, let nextSubject = resolveActivePreviewSubject() {
            presentQuickLook(subject: nextSubject, openPanel: false)
        }
        return didStep
    }

    // MARK: - 3. 选中卡片屏幕锚点注册（驱动原生从缩略图飞出与缩回缩放动画）

    public func registerSelectedCardView(_ view: NSView, for anchorKey: String) {
        anchorViewsByKey[anchorKey] = WeakNSViewBox(view: view)
    }

    public func registerSelectedCardView(_ view: NSView, for wallpaperId: UUID) {
        registerSelectedCardView(view, for: wallpaperId.uuidString)
    }

    public func unregisterSelectedCardView(_ view: NSView, for anchorKey: String) {
        if let existing = anchorViewsByKey[anchorKey]?.view {
            if existing === view {
                anchorViewsByKey.removeValue(forKey: anchorKey)
            }
        } else {
            anchorViewsByKey.removeValue(forKey: anchorKey)
        }
    }

    public func unregisterSelectedCardView(_ view: NSView, for wallpaperId: UUID) {
        unregisterSelectedCardView(view, for: wallpaperId.uuidString)
    }

    /// 纯几何计算：根据锚点在窗口内的完整矩形、滚动裁剪视口、排版模式（`.aspectFill` / `.aspectFit`）与图像真实宽高比，解析精确缩放目标矩形
    public static func computeTargetAnchorRectInWindow(
        anchorBoundsInWindow: NSRect,
        visibleClipInWindow: NSRect?,
        layout: QuickLookAnchorContentLayout,
        imageAspectRatio: CGFloat?
    ) -> NSRect {
        guard anchorBoundsInWindow.width >= 20, anchorBoundsInWindow.height >= 20 else {
            return .zero
        }

        let targetUnclipped: NSRect
        switch layout {
        case .aspectFill:
            targetUnclipped = anchorBoundsInWindow

        case .aspectFit(let hInset, let vInset, _):
            let avail = anchorBoundsInWindow.insetBy(dx: max(0, hInset), dy: max(0, vInset))
            guard avail.width >= 16, avail.height >= 16 else {
                return .zero
            }
            if let aspect = imageAspectRatio, aspect > 0.02 {
                let availAspect = avail.width / avail.height
                let fitW: CGFloat
                let fitH: CGFloat
                if aspect > availAspect {
                    fitW = avail.width
                    fitH = max(12, fitW / aspect)
                } else {
                    fitH = avail.height
                    fitW = max(12, fitH * aspect)
                }
                targetUnclipped = NSRect(
                    x: avail.midX - fitW * 0.5,
                    y: avail.midY - fitH * 0.5,
                    width: fitW,
                    height: fitH
                )
            } else {
                targetUnclipped = avail
            }
        }

        if let clip = visibleClipInWindow {
            let clipped = targetUnclipped.intersection(clip)
            if clipped.isNull || clipped.width < 24 || clipped.height < 24 {
                return .zero
            }
            let fullArea = max(1.0, targetUnclipped.width * targetUnclipped.height)
            let visibleRatio = (clipped.width * clipped.height) / fullArea
            // 若图片框超过 45% 已被滚出视口外，直接返回 .zero 触发系统优雅居中淡出，防止缩向残缺细长条造成画面压扁
            if visibleRatio < 0.55 {
                return .zero
            }
            return clipped
        }

        return targetUnclipped
    }

    private func resolveActiveAnchorTarget(
        for item: WallpaperQuickLookItem?
    ) -> (anchorView: QuickLookSelectedCardAnchor.AnchorProbeNSView, windowRect: NSRect, fullUnclippedRect: NSRect)? {
        let activeItem = item ?? currentPreviewItem
        guard let activeItem,
              let rawView = anchorViewsByKey[activeItem.anchorKey]?.view as? QuickLookSelectedCardAnchor.AnchorProbeNSView,
              let window = rawView.window,
              window.isVisible,
              !rawView.isHiddenOrHasHiddenAncestor else {
            return nil
        }

        let boundsInWin = rawView.convert(rawView.bounds, to: nil)
        let scrollClip: NSRect? = rawView.enclosingScrollView.map { sv in
            sv.contentView.convert(sv.contentView.bounds, to: nil)
        }
        let aspect = activeItem.resolvedImageAspectRatio()
        let unclipped = Self.computeTargetAnchorRectInWindow(
            anchorBoundsInWindow: boundsInWin,
            visibleClipInWindow: nil,
            layout: rawView.contentLayout,
            imageAspectRatio: aspect
        )
        let finalRect = Self.computeTargetAnchorRectInWindow(
            anchorBoundsInWindow: boundsInWin,
            visibleClipInWindow: scrollClip,
            layout: rawView.contentLayout,
            imageAspectRatio: aspect
        )
        guard finalRect != .zero else { return nil }
        return (rawView, finalRect, unclipped)
    }

    private func computeSelectedCardScreenFrame(for item: WallpaperQuickLookItem? = nil) -> NSRect {
        guard let resolved = resolveActiveAnchorTarget(for: item),
              let window = resolved.anchorView.window else {
            return .zero
        }
        return window.convertToScreen(resolved.windowRect)
    }

    /// 构建与屏幕上缩略图框像素对齐（含 `.fill` 焦点裁剪、`.fit` 等比对齐与顶底圆角裁切）的平滑交叉淡化过渡图像
    public func buildTransitionImage(
        for item: WallpaperQuickLookItem? = nil
    ) -> (image: NSImage, contentRect: NSRect)? {
        let activeItem = item ?? currentPreviewItem
        guard let activeItem,
              let resolved = resolveActiveAnchorTarget(for: activeItem),
              let sourceImg = activeItem.resolveSourceThumbnailImage() else {
            return nil
        }

        let targetSize = resolved.windowRect.size
        guard targetSize.width >= 16, targetSize.height >= 16 else { return nil }

        let layout = resolved.anchorView.contentLayout
        let unclippedRect = resolved.fullUnclippedRect
        let clippedRect = resolved.windowRect
        let focal = activeItem.focalPoint

        // 计算在 flipped 坐标系（y=0 为顶部）中可见裁剪窗口相对于完整未滚出目标框的偏移
        // 注意：AppKit 窗口坐标系 y=0 在底部，故顶部被裁掉的像素量为 unclippedRect.maxY - clippedRect.maxY
        let topTrim = max(0, unclippedRect.maxY - clippedRect.maxY)
        let leftTrim = max(0, clippedRect.minX - unclippedRect.minX)
        let fullBoxSize = unclippedRect.size

        let rendered = NSImage(size: targetSize, flipped: true) { drawBounds in
            guard let cgCtx = NSGraphicsContext.current?.cgContext else { return false }

            let topR: CGFloat
            let bottomR: CGFloat
            switch layout {
            case .aspectFill(let tR, let bR):
                topR = topTrim < 1.0 ? tR : 0
                bottomR = (clippedRect.minY - unclippedRect.minY) < 1.0 ? bR : 0
            case .aspectFit(_, _, let cR):
                topR = topTrim < 1.0 ? cR : 0
                bottomR = (clippedRect.minY - unclippedRect.minY) < 1.0 ? cR : 0
            }

            if topR > 0.5 || bottomR > 0.5 {
                let clipPath = Self.makeAsymmetricRoundedPath(
                    in: drawBounds,
                    topRadius: topR,
                    bottomRadius: bottomR
                )
                cgCtx.addPath(clipPath)
                cgCtx.clip()
            }

            switch layout {
            case .aspectFill:
                let fullPlacement = FocalPointFillLayout.computeClampedPlacement(
                    boxSize: fullBoxSize,
                    imageSize: sourceImg.size,
                    focalPoint: focal
                )
                let shiftedPlacement = CGRect(
                    x: fullPlacement.minX - leftTrim,
                    y: fullPlacement.minY - topTrim,
                    width: fullPlacement.width,
                    height: fullPlacement.height
                )
                sourceImg.draw(
                    in: shiftedPlacement,
                    from: .zero,
                    operation: .copy,
                    fraction: 1.0,
                    respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high]
                )

            case .aspectFit:
                let shiftedFit = CGRect(
                    x: -leftTrim,
                    y: -topTrim,
                    width: fullBoxSize.width,
                    height: fullBoxSize.height
                )
                sourceImg.draw(
                    in: shiftedFit,
                    from: .zero,
                    operation: .copy,
                    fraction: 1.0,
                    respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high]
                )
            }
            return true
        }

        let contentBox = NSRect(origin: .zero, size: targetSize)
        return (rendered, contentBox)
    }

    private static func makeAsymmetricRoundedPath(
        in rect: CGRect,
        topRadius: CGFloat,
        bottomRadius: CGFloat
    ) -> CGPath {
        let maxR = min(rect.width, rect.height) * 0.5
        let tR = min(maxR, max(0, topRadius))
        let bR = min(maxR, max(0, bottomRadius))

        let path = CGMutablePath()
        // flipped == true 坐标系：minY 为顶边，maxY 为底边
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
            tangent2End: CGPoint(x: rect.maxX, y: rect.midY),
            radius: tR
        )
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.midX, y: rect.maxY),
            radius: bR
        )
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX, y: rect.midY),
            radius: bR
        )
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.minY),
            tangent2End: CGPoint(x: rect.midX, y: rect.minY),
            radius: tR
        )
        path.closeSubpath()
        return path
    }

    // MARK: - 4. QLPreviewPanelController & DataSource & Delegate

    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        guard coordinator != nil else { return isPreviewPanelVisible }
        return isPreviewPanelVisible || resolveActivePreviewSubject() != nil
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if panel.dataSource === self {
            panel.dataSource = nil
        }
        if panel.delegate === self {
            panel.delegate = nil
        }
    }

    public nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        itemLock.lock()
        defer { itemLock.unlock() }
        return lockedPreviewItem == nil ? 0 : 1
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard index == 0 else { return nil }
        itemLock.lock()
        defer { itemLock.unlock() }
        return lockedPreviewItem
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        guard let direction = ArrowNavigationDirection(keyCode: event.keyCode) else {
            return false
        }

        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                self.navigatePreviewSelection(direction: direction)
            }
        }
        return false
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                self.computeSelectedCardScreenFrame(for: item as? WallpaperQuickLookItem)
            }
        }
        return .zero
    }

    public nonisolated func previewPanel(
        _ panel: QLPreviewPanel!,
        transitionImageFor item: (any QLPreviewItem)!,
        contentRect: UnsafeMutablePointer<NSRect>!
    ) -> Any! {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            guard let built = self.buildTransitionImage(for: item as? WallpaperQuickLookItem) else {
                return nil
            }
            if let contentRect {
                contentRect.pointee = built.contentRect
            }
            return built.image
        }
    }
}

// MARK: - 仅挂载于当前选中卡片/图片框上的零重绘屏幕坐标锚点探针

public struct QuickLookSelectedCardAnchor: NSViewRepresentable {
    public let anchorKey: String
    public let layout: QuickLookAnchorContentLayout

    public init(
        anchorKey: String,
        layout: QuickLookAnchorContentLayout = .aspectFill()
    ) {
        self.anchorKey = anchorKey
        self.layout = layout
    }

    public init(
        wallpaperId: UUID,
        layout: QuickLookAnchorContentLayout = .aspectFill(topCornerRadius: 11, bottomCornerRadius: 11)
    ) {
        self.anchorKey = wallpaperId.uuidString
        self.layout = layout
    }

    public func makeNSView(context: Context) -> AnchorProbeNSView {
        let view = AnchorProbeNSView()
        view.anchorKey = anchorKey
        view.contentLayout = layout
        return view
    }

    public func updateNSView(_ nsView: AnchorProbeNSView, context: Context) {
        nsView.contentLayout = layout
        if nsView.anchorKey != anchorKey {
            if let oldKey = nsView.anchorKey {
                QuickLookPreviewCoordinator.shared.unregisterSelectedCardView(nsView, for: oldKey)
            }
            nsView.anchorKey = anchorKey
        }
        if nsView.window != nil {
            QuickLookPreviewCoordinator.shared.registerSelectedCardView(nsView, for: anchorKey)
        }
    }

    public static func dismantleNSView(_ nsView: AnchorProbeNSView, coordinator: ()) {
        if let key = nsView.anchorKey {
            QuickLookPreviewCoordinator.shared.unregisterSelectedCardView(nsView, for: key)
        }
    }

    public final class AnchorProbeNSView: NSView {
        var anchorKey: String?
        public var contentLayout: QuickLookAnchorContentLayout = .aspectFill()

        public override var isOpaque: Bool { false }

        public override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let key = anchorKey else { return }
            if window != nil {
                QuickLookPreviewCoordinator.shared.registerSelectedCardView(self, for: key)
            } else {
                QuickLookPreviewCoordinator.shared.unregisterSelectedCardView(self, for: key)
            }
        }
    }
}
