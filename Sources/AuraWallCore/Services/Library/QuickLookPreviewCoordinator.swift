import Foundation
import AppKit
import SwiftUI
import QuickLookUI

// MARK: - 系统原生 Quick Look 预览数据项（纯值快照，跨线程安全零 SwiftData 隔离冲突）

public final class WallpaperQuickLookItem: NSObject, QLPreviewItem {
    public let wallpaperId: UUID
    public let fileURL: URL
    public let titleText: String

    public init(wallpaper: WallpaperItem) {
        self.wallpaperId = wallpaper.id
        self.fileURL = wallpaper.fileURL
        if let author = wallpaper.authorName, !author.isEmpty {
            self.titleText = "\(wallpaper.displayTitle) — @\(author) (\(wallpaper.formattedDimensions))"
        } else {
            self.titleText = "\(wallpaper.displayTitle) (\(wallpaper.formattedDimensions))"
        }
        super.init()
    }

    public var previewItemURL: URL? { fileURL }
    public var previewItemTitle: String? { titleText }
}

// MARK: - macOS 原生系统级快速查看（Quick Look / 空格放大预览）协调器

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
        public static let space: UInt16 = 49
        public static let leftArrow: UInt16 = 123
        public static let rightArrow: UInt16 = 124
        public static let downArrow: UInt16 = 125
        public static let upArrow: UInt16 = 126
    }

    public weak var coordinator: AppCoordinator?

    private let itemLock = NSLock()
    private nonisolated(unsafe) var lockedPreviewItem: WallpaperQuickLookItem?

    private var localKeyMonitor: Any?
    private weak var selectedCardAnchorView: NSView?
    private var selectedCardAnchorId: UUID?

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

    /// 判断指定窗口当前的键盘第一响应者是否停留在任意文本输入框内
    public static func isTextInputFocused(in window: NSWindow?) -> Bool {
        isTextInputResponder(window?.firstResponder)
    }

    /// 若当前焦点停留在文本输入框内则主动释放输入光标（用于用户在搜索后单击画廊卡片时无缝衔接空格预览）
    public static func resignTextInputFocusIfNeeded(in window: NSWindow? = nil) {
        let targetWindow = window ?? NSApp?.keyWindow
        guard let targetWindow, isTextInputFocused(in: targetWindow) else { return }
        targetWindow.makeFirstResponder(nil)
    }

    /// 判断给定窗口是否为合格的画廊主管理宿主窗口（排除状态栏 NSPanel 浮窗、无标题栏弹层与挂载了 Sheet 的窗口）
    public static func isEligibleGalleryHostWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        if window.isSheet || window.sheetParent != nil { return false }
        if window.attachedSheet != nil { return false }
        return window.styleMask.contains(.titled)
    }

    /// 检查目标原图文件是否安全就绪（利用 lstat 零 IO 识别 SF_DATALESS 云端占位文件）
    public static func checkFileAvailability(at url: URL) -> PreviewFileAvailability {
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

        // 2. 避让任何系统模态窗口（如 NSOpenPanel / Alert）或挂载的 Sheet 弹窗，排除状态栏 MenuBarExtra 浮窗
        if NSApp?.modalWindow != nil { return false }
        if let window, !Self.isEligibleGalleryHostWindow(window) {
            return false
        }

        // 3. 必须处于画廊网格分区且无业务弹窗/二次确认框
        guard let coordinator else { return false }
        guard coordinator.isInGallerySection,
              coordinator.searchingOriginalWallpaper == nil,
              coordinator.manualMergeSheetGroup == nil,
              coordinator.pendingMetadataMutation == nil else {
            return false
        }

        // 4. 核心条件：焦点绝不能停留在任何文本输入框内
        guard !Self.isTextInputFocused(in: window) else { return false }

        // 5. 若预览面板已打开则允许按空格关闭；否则必须在当前画廊可见列表中选中了某张壁纸
        let panelOpen = panelVisibleOverride ?? isPreviewPanelVisible
        if panelOpen {
            return true
        }
        return coordinator.activeGallerySelectedWallpaper != nil
    }

    /// 校验在主管理窗口画廊中是否允许通过左右方向键切换相邻选中壁纸
    public func canNavigateSelectionWithArrows(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags = [],
        in window: NSWindow?
    ) -> Bool {
        guard keyCode == KeyCode.leftArrow || keyCode == KeyCode.rightArrow else { return false }
        let disallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        guard modifierFlags.intersection(disallowedModifiers).isEmpty else { return false }

        if NSApp?.modalWindow != nil { return false }
        if let window, !Self.isEligibleGalleryHostWindow(window) {
            return false
        }

        guard let coordinator,
              coordinator.isInGallerySection,
              coordinator.searchingOriginalWallpaper == nil,
              coordinator.manualMergeSheetGroup == nil,
              coordinator.pendingMetadataMutation == nil,
              !Self.isTextInputFocused(in: window) else {
            return false
        }
        return coordinator.activeGallerySelectedWallpaper != nil
    }

    // MARK: - 2. 键盘监听挂载与预览唤起/收起/联动

    /// 绑定全局协调器并启动主窗口局部键盘监听
    public func attach(to coordinator: AppCoordinator) {
        self.coordinator = coordinator
        startMonitoringIfNeeded()
    }

    /// 主窗口卸载时停止键盘监听并自动回收系统预览面板
    public func detach() {
        closePreviewPanelIfVisible()
        stopMonitoring()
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
        // 若当前焦点已经在系统 Quick Look 面板上，直接放行由面板原生处理空格/Esc 缩回动画与 delegate 方向键转发
        if QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared(),
           event.window === panel {
            return event
        }

        let targetWindow = event.window ?? NSApp?.keyWindow ?? NSApp?.mainWindow

        // 空格键：唤起或收起系统原生放大预览（拦截返回 nil 消除 macOS 默认无响应按键警告音）
        if canTriggerSpacebarQuickLook(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            isARepeat: event.isARepeat,
            in: targetWindow
        ) {
            toggleQuickLookPreview()
            return nil
        }

        // 左右方向键：在画廊已选中图片且非输入框聚焦时丝滑切换上一张/下一张（若预览面板打开则同步刷新大图）
        if canNavigateSelectionWithArrows(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            in: targetWindow
        ) {
            let step = (event.keyCode == KeyCode.leftArrow) ? -1 : 1
            _ = stepPreviewSelection(by: step)
            return nil
        }

        return event
    }

    /// 切换系统 Quick Look 预览面板开关状态
    public func toggleQuickLookPreview() {
        if isPreviewPanelVisible {
            closePreviewPanelIfVisible()
            return
        }
        guard let item = coordinator?.activeGallerySelectedWallpaper else { return }
        presentQuickLook(for: item)
    }

    /// 指定壁纸立即唤起或刷新系统 Quick Look 放大预览
    public func presentQuickLook(for wallpaper: WallpaperItem) {
        switch Self.checkFileAvailability(at: wallpaper.fileURL) {
        case .missing:
            coordinator?.showToast("原图文件不存在或已被移动，无法预览")
            return
        case .cloudDataless:
            coordinator?.showToast("该壁纸为云盘仅在线文件，请先下载至本地后再预览")
            return
        case .ready:
            break
        }

        currentPreviewItem = WallpaperQuickLookItem(wallpaper: wallpaper)

        guard let panel = QLPreviewPanel.shared() else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.updateController()
        if panel.dataSource == nil {
            panel.dataSource = self
        }
        if panel.delegate == nil {
            panel.delegate = self
        }
        panel.reloadData()
        panel.refreshCurrentPreviewItem()
    }

    /// 若系统预览面板处于可见状态则平滑收起关闭
    public func closePreviewPanelIfVisible() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(),
              panel.isVisible else {
            return
        }
        panel.orderOut(nil)
    }

    /// 当画廊选中壁纸、左侧导航分区或过滤结果发生变化时同步已打开的预览面板
    public func syncWithCoordinatorState() {
        guard isPreviewPanelVisible else { return }
        guard let coordinator,
              coordinator.isInGallerySection,
              let activeItem = coordinator.activeGallerySelectedWallpaper else {
            closePreviewPanelIfVisible()
            return
        }

        guard currentPreviewItem?.wallpaperId != activeItem.id else { return }
        guard Self.checkFileAvailability(at: activeItem.fileURL) == .ready else {
            closePreviewPanelIfVisible()
            return
        }

        currentPreviewItem = WallpaperQuickLookItem(wallpaper: activeItem)
        if let panel = QLPreviewPanel.shared() {
            if panel.dataSource == nil { panel.dataSource = self }
            if panel.delegate == nil { panel.delegate = self }
            panel.reloadData()
            panel.refreshCurrentPreviewItem()
        }
    }

    /// 按步长在当前画廊可见列表中切换选中壁纸，并在预览面板开启时即时刷新预览大图
    @discardableResult
    public func stepPreviewSelection(by step: Int) -> Bool {
        guard let coordinator,
              let nextWallpaper = coordinator.selectAdjacentWallpaperInGallery(step: step) else {
            return false
        }
        if isPreviewPanelVisible {
            if Self.checkFileAvailability(at: nextWallpaper.fileURL) == .ready {
                currentPreviewItem = WallpaperQuickLookItem(wallpaper: nextWallpaper)
                if let panel = QLPreviewPanel.shared() {
                    panel.reloadData()
                    panel.refreshCurrentPreviewItem()
                }
            }
        }
        return true
    }

    // MARK: - 3. 选中卡片屏幕锚点注册（驱动原生从缩略图飞出与缩回缩放动画）

    public func registerSelectedCardView(_ view: NSView, for wallpaperId: UUID) {
        selectedCardAnchorView = view
        selectedCardAnchorId = wallpaperId
    }

    public func unregisterSelectedCardView(_ view: NSView, for wallpaperId: UUID) {
        if selectedCardAnchorView === view || selectedCardAnchorId == wallpaperId {
            selectedCardAnchorView = nil
            selectedCardAnchorId = nil
        }
    }

    private func computeSelectedCardScreenFrame() -> NSRect {
        guard let anchorView = selectedCardAnchorView,
              let anchorId = selectedCardAnchorId,
              anchorId == currentPreviewItem?.wallpaperId,
              let window = anchorView.window,
              window.isVisible,
              !anchorView.isHiddenOrHasHiddenAncestor else {
            return .zero
        }

        var rectInWindow = anchorView.convert(anchorView.bounds, to: nil)
        // 若卡片位于画廊滚动容器内，裁剪至可见视口；完全滚出视口外时返回 .zero 走系统默认居中缩放动画
        if let scrollView = anchorView.enclosingScrollView {
            let visibleClipInWindow = scrollView.contentView.convert(scrollView.contentView.bounds, to: nil)
            rectInWindow = rectInWindow.intersection(visibleClipInWindow)
            if rectInWindow.isNull || rectInWindow.width < 24 || rectInWindow.height < 24 {
                return .zero
            }
        }

        return window.convertToScreen(rectInWindow)
    }

    // MARK: - 4. QLPreviewPanelController & DataSource & Delegate

    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        guard let coordinator else { return isPreviewPanelVisible }
        return coordinator.isInGallerySection && (coordinator.activeGallerySelectedWallpaper != nil || isPreviewPanelVisible)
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
        let code = event.keyCode
        let step: Int
        switch code {
        case KeyCode.leftArrow, KeyCode.upArrow:
            step = -1
        case KeyCode.rightArrow, KeyCode.downArrow:
            step = 1
        default:
            return false
        }

        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                self.stepPreviewSelection(by: step)
            }
        }
        return false
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                self.computeSelectedCardScreenFrame()
            }
        }
        return .zero
    }
}

// MARK: - 仅挂载于当前选中卡片上的零重绘屏幕坐标锚点探针

public struct QuickLookSelectedCardAnchor: NSViewRepresentable {
    public let wallpaperId: UUID

    public init(wallpaperId: UUID) {
        self.wallpaperId = wallpaperId
    }

    public func makeNSView(context: Context) -> AnchorProbeNSView {
        let view = AnchorProbeNSView()
        view.wallpaperId = wallpaperId
        return view
    }

    public func updateNSView(_ nsView: AnchorProbeNSView, context: Context) {
        if nsView.wallpaperId != wallpaperId {
            if let oldId = nsView.wallpaperId {
                QuickLookPreviewCoordinator.shared.unregisterSelectedCardView(nsView, for: oldId)
            }
            nsView.wallpaperId = wallpaperId
        }
        if nsView.window != nil {
            QuickLookPreviewCoordinator.shared.registerSelectedCardView(nsView, for: wallpaperId)
        }
    }

    public static func dismantleNSView(_ nsView: AnchorProbeNSView, coordinator: ()) {
        if let id = nsView.wallpaperId {
            QuickLookPreviewCoordinator.shared.unregisterSelectedCardView(nsView, for: id)
        }
    }

    public final class AnchorProbeNSView: NSView {
        var wallpaperId: UUID?

        public override var isOpaque: Bool { false }

        public override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let id = wallpaperId else { return }
            if window != nil {
                QuickLookPreviewCoordinator.shared.registerSelectedCardView(self, for: id)
            } else {
                QuickLookPreviewCoordinator.shared.unregisterSelectedCardView(self, for: id)
            }
        }
    }
}
