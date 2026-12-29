import Foundation
import AppKit
import QuartzCore
import ImageIO
import UniformTypeIdentifiers

// MARK: - macOS 原生多显示器壁纸渲染器（kCGDesktopWindowLevel 永驻单层托底 · 零撕裂 GPU 淡入 · 本地桥接防抖系统通知引擎）

@MainActor
public final class WallpaperApplier {
    public static let shared = WallpaperApplier()

    /// 全局壁纸切换渐变过渡档位（由 AppCoordinator 偏好设置实时同步，默认 0.45 秒柔和渐变）
    public var transitionStyle: WallpaperTransitionStyle = .smooth

    /// 向 macOS WallpaperAgent 通知同步底层壁纸的防抖静默等待秒数（合并连续切图，保护系统慢队列）
    public static let systemSyncDebounceSeconds: TimeInterval = 3.2
    /// 切换 macOS 多桌面空间（Spaces）后向系统补发新空间壁纸通知的静默防抖秒数
    public static let spaceSyncDebounceSeconds: TimeInterval = 2.5
    /// 多桌面独立壁纸模式下首次切入尚未同步缩略图的空间时的轻快防抖秒数
    public static let perSpaceSyncDebounceSeconds: TimeInterval = 0.95

    /// 只读检测 macOS「系统设置 -> 墙纸」是否开启了「在所有空间中显示」：
    /// 当系统 Index.plist 顶层 `AllSpacesAndDisplays` 下存在 `Desktop` 配置（或 Type 为 all/linked）时代表开启了全空间联动。
    nonisolated public static func isSystemShowOnAllSpacesEnabled(plistURL: URL? = nil) -> Bool {
        let targetURL = plistURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        guard FileManager.default.fileExists(atPath: targetURL.path),
              let data = try? Data(contentsOf: targetURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let allSpaces = plist["AllSpacesAndDisplays"] as? [String: Any] else {
            return false
        }
        if allSpaces["Desktop"] != nil {
            return true
        }
        if let rawType = (allSpaces["Type"] as? String)?.lowercased(),
           rawType == "all" || rawType == "linked" || rawType == "desktop" {
            return true
        }
        return false
    }

    /// 综合环境变量、XCTest 运行时类与进程/参数特征，可靠识别所有测试运行器（含 SwiftPM `swift test`）
    nonisolated public static func detectTestEnvironment(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        processName: String = ProcessInfo.processInfo.processName,
        arguments: [String] = CommandLine.arguments,
        hasXCTestCaseClass: Bool = (NSClassFromString("XCTestCase") != nil)
    ) -> Bool {
        if hasXCTestCaseClass {
            return true
        }
        let testEnvKeys = [
            "XCTestConfigurationFilePath",
            "XCTestBundlePath",
            "XCTestSessionIdentifier",
            "SWIFT_TESTING_ENABLED"
        ]
        if testEnvKeys.contains(where: { environment[$0] != nil }) {
            return true
        }
        let lowerProc = processName.lowercased()
        if lowerProc == "xctest" || lowerProc.contains("swiftpm-testing-helper") || lowerProc.hasSuffix("packagetests") {
            return true
        }
        if arguments.contains(where: { $0.contains(".xctest") }) {
            return true
        }
        return false
    }

    /// 判断目标路径是否为本地已落盘的常规图像文件（自动解析符号链接，并跳过 CloudStorage `SF_DATALESS` 仅在线未下载占位符）
    nonisolated public static func isLocalRegularImageFileAvailable(at rawURL: URL) -> Bool {
        let resolvedURL = rawURL.resolvingSymlinksInPath()
        var st = stat()
        guard lstat(resolvedURL.path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return false }
        if (st.st_flags & 0x40000000) != 0 {
            return false
        }
        return st.st_size > 0
    }

    /// 是否处于单元测试环境（测试运行期间跳过真实全屏桌面层窗口与宿主系统桌面篡改，避免污染宿主桌面）
    public let isRunningTests: Bool = WallpaperApplier.detectTestEnvironment()

    /// 专属高优桌面图像解码队列（与全局 Swift Cooperative Thread Pool 物理隔离，确保后台任意推荐/AI 负载下点击「换一张」依然毫秒级即刻响应）
    private static let desktopDecodeQueue = DispatchQueue(
        label: "com.aurawall.desktop.decode",
        qos: .userInteractive,
        attributes: .concurrent
    )

    /// 桌面承载表面复合键（spaceNumber == nil 代表跨所有空间统一层；非 nil 代表专属绑定至该桌面空间的单空间层）
    public struct DesktopSurfaceKey: Hashable, Sendable {
        public let screenNumber: UInt32
        public let spaceNumber: UInt64?

        public init(screenNumber: UInt32, spaceNumber: UInt64? = nil) {
            self.screenNumber = screenNumber
            self.spaceNumber = spaceNumber
        }
    }

    /// 各桌面表面最近一次已请求应用的目标壁纸轻量元数据（内存 O(1) 权威状态，避免跨进程轮询 NSWorkspace）
    private var lastAppliedBySurface: [DesktopSurfaceKey: LastAppliedMetadata] = [:]
    /// 各桌面表面最近一次已通知 macOS WallpaperAgent 落盘成功的记录（按空间幂等去重并复用本地桥接图）
    private var lastSystemSyncedBySurface: [DesktopSurfaceKey: SystemSyncedRecord] = [:]
    /// 各桌面表面对应的原生桌面层窗口状态（动画完毕立即原子落底释放旧纹理，仅保留单层静态 CALayer）
    private var transitionStates: [DesktopSurfaceKey: ScreenTransitionState] = [:]
    /// 各桌面表面异步解码请求代际序号（防止极速连点时慢盘旧解码结果晚到覆盖新请求）
    private var renderGenerationBySurface: [DesktopSurfaceKey: UInt64] = [:]

    /// 待防抖稳定后通知 NSWorkspace（更新锁屏、系统设置墙纸面板与调度中心空间缩略图）的每块显示器最终作业
    private var pendingJobsByScreen: [UInt32: PendingSystemWallpaperJob] = [:]
    private var pendingScreenOrder: [UInt32] = []
    private var debouncedSystemSyncTask: Task<Void, Never>?
    private var isSystemSyncWorkerRunning: Bool = false
    private var isReleasingOverlays: Bool = false
    /// 当前 macOS 激活桌面空间（Space）切换代数（每次切换空间递增，用于按需将该空间旧文件夹轮播覆盖为当前静态壁纸）
    private var currentSpaceEpoch: UInt64 = 1

    private var appObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    /// 当前是否有处于显示状态的 AuraWall 原生桌面托底层
    public var hasActiveDesktopOverlays: Bool {
        transitionStates.values.contains { $0.window.isVisible && $0.activeTargetSpec != nil }
    }

    private init() {
        let nc = NotificationCenter.default
        appObservers.append(
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.handleScreenParametersChanged()
                }
            }
        )

        // 守护原生桌面层：当用户按 ⌘+H 隐藏应用、隐藏其他应用或前后台切换时，确保桌面壁纸层绝不随之隐藏而裸露系统旧壁纸
        let guardNotifications: [Notification.Name] = [
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification
        ]
        for name in guardNotifications {
            appObservers.append(
                nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.ensureDesktopOverlaysVisible()
                    }
                }
            )
        }

        let wsnc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            wsnc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self = self else { return }
                    self.currentSpaceEpoch &+= 1
                    self.ensureDesktopOverlaysVisible()
                }
            }
        )
    }

    /// 判断指定物理显示器（及可选特定桌面空间）当前是否已挂载可见的 AuraWall 原生桌面托底层
    public func hasVisibleOverlay(for screen: NSScreen, spaceNumber: UInt64? = nil) -> Bool {
        guard !isReleasingOverlays else { return false }
        let screenNum = Self.extractScreenNumber(from: screen)
        let effectiveSpace = (spaceNumber != nil && SpaceWindowBinder.isAvailable) ? spaceNumber : nil
        let key = DesktopSurfaceKey(screenNumber: screenNum, spaceNumber: effectiveSpace)
        guard let state = transitionStates[key] else { return false }
        return state.window.isVisible && state.activeTargetSpec != nil
    }

    /// 清理用户在调度中心已关闭的失效桌面空间窗口与纹理缓存，防止显存残留
    public func pruneStaleSpaceOverlays(validSpacesByScreen: [(screen: NSScreen, spaceNumbers: Set<UInt64>)]) {
        var validMap: [UInt32: Set<UInt64>] = [:]
        for entry in validSpacesByScreen {
            let num = Self.extractScreenNumber(from: entry.screen)
            validMap[num] = entry.spaceNumbers
        }

        let staleKeys = transitionStates.keys.filter { key in
            guard let sp = key.spaceNumber else { return false }
            guard let allowed = validMap[key.screenNumber] else { return false }
            return !allowed.contains(sp)
        }

        for key in staleKeys {
            removeAndCloseSurface(forKey: key)
        }
    }

    private func removeAndCloseSurface(forKey key: DesktopSurfaceKey) {
        lastAppliedBySurface.removeValue(forKey: key)
        lastSystemSyncedBySurface.removeValue(forKey: key)
        renderGenerationBySurface[key] = (renderGenerationBySurface[key] ?? 0) &+ 1
        if let removed = transitionStates.removeValue(forKey: key) {
            removed.settleTask?.cancel()
            removed.settleTask = nil
            removed.window.orderOut(nil)
            removed.backdropView.releaseLayerContents()
            removed.activeTargetSpec = nil
            removed.window.close()
        }
    }

    /// 确保所有已激活的原生桌面托底层保持可见并稳居 kCGDesktopWindowLevel（不受应用隐藏、关闭主窗口切 .accessory 或空间切换影响）
    public func ensureDesktopOverlaysVisible() {
        guard !isRunningTests, !isReleasingOverlays else { return }
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let targetLevel = NSWindow.Level(rawValue: min(desktopLevel, iconLevel - 1))

        for (key, state) in transitionStates where state.activeTargetSpec != nil {
            if state.window.level != targetLevel {
                state.window.level = targetLevel
            }
            if state.window.alphaValue < 0.99 {
                state.window.alphaValue = 1.0
            }
            state.window.orderFrontRegardless()
            if let sp = key.spaceNumber {
                SpaceWindowBinder.bindWindow(
                    state.window,
                    exclusivelyTo: sp,
                    knownSiblingSpaces: state.knownSiblingSpaces
                )
            }
        }
    }

    /// 为单个 NSScreen（或该屏幕下的指定桌面空间 Space）设置桌面壁纸：
    /// 1. 后台高优硬件降采样解码（不阻塞主线程 UI），随后在 kCGDesktopWindowLevel 执行零撕裂 GPU 柔和淡入并单层静态常驻托底；
    /// 2. 当指定了 `targetSpaceNumber` 时，创建并精确绑定专属该桌面空间的原生托底层（后台空间零闪烁静默就位，三指滑动原生视差跟随）；
    /// 3. 对当前激活桌面空间采用防抖节流 + 本地高速实体桥接图通知 macOS WallpaperAgent（同步更新锁屏与调度中心各空间独立缩略图）。
    @discardableResult
    public func applyWallpaper(
        fileURL: URL,
        primaryHex: String,
        scalingMode: WallpaperScalingMode,
        preferDarkBackdrop: Bool,
        to screen: NSScreen,
        targetSpaceNumber: UInt64? = nil,
        isTargetSpaceCurrentlyActive: Bool = true,
        siblingSpaceNumbersOnScreen: [UInt64] = [],
        transition overrideTransition: WallpaperTransitionStyle? = nil,
        syncToSystem: Bool = true
    ) -> Bool {
        guard Self.isLocalRegularImageFileAvailable(at: fileURL) else {
            return false
        }

        isReleasingOverlays = false
        let screenNum = Self.extractScreenNumber(from: screen)
        let canBindPerSpace = SpaceWindowBinder.isAvailable
        let effectiveSurfaceSpace: UInt64? = (targetSpaceNumber != nil && canBindPerSpace) ? targetSpaceNumber : nil
        let logicalKey = DesktopSurfaceKey(screenNumber: screenNum, spaceNumber: targetSpaceNumber)
        let surfaceKey = DesktopSurfaceKey(screenNumber: screenNum, spaceNumber: effectiveSurfaceSpace)

        let targetStandard = fileURL.resolvingSymlinksInPath().standardizedFileURL
        let baseColor = NSColor(hexString: primaryHex) ?? NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1.0)
        let backdropColor = baseColor.ambientBackdropColor(preferDark: preferDarkBackdrop)
        let options = Self.buildDesktopImageOptions(scalingMode: scalingMode, backdropColor: backdropColor)
        let previousApplied = lastAppliedBySurface[surfaceKey] ?? lastAppliedBySurface[logicalKey]

        let newAppliedMeta = LastAppliedMetadata(
            standardizedFileURL: targetStandard,
            scalingMode: scalingMode,
            backdropColor: backdropColor
        )
        lastAppliedBySurface[logicalKey] = newAppliedMeta
        lastAppliedBySurface[surfaceKey] = newAppliedMeta

        if isRunningTests {
            return true
        }

        // 极端兜底：若运行环境不支持跨空间窗口绑定且目标空间并非当前激活空间，仅记录元数据，待用户切入该空间时即时渲染
        if targetSpaceNumber != nil && !canBindPerSpace && !isTargetSpaceCurrentlyActive {
            return true
        }

        let effectiveStyle = overrideTransition ?? transitionStyle
        let shouldAnimate = isTargetSpaceCurrentlyActive && shouldPerformCrossfade(
            targetStandardURL: targetStandard,
            targetScalingMode: scalingMode,
            targetOptions: options,
            style: effectiveStyle,
            previousApplied: previousApplied,
            screenNumber: screenNum,
            on: screen
        )
        let duration = shouldAnimate ? effectiveStyle.durationSeconds : 0

        let generation = (renderGenerationBySurface[surfaceKey] ?? 0) &+ 1
        renderGenerationBySurface[surfaceKey] = generation

        let screenSize = screen.frame.size
        let backingScale = screen.backingScaleFactor

        // 专属高优 GCD 通道硬件降采样解码：既不阻塞 @MainActor 主线程，又彻底与全局 Swift 协作式线程池物理隔离
        Self.desktopDecodeQueue.async { [weak self] in
            let loaded = Self.loadScreenSizedImage(
                from: targetStandard,
                screenSize: screenSize,
                backingScale: backingScale
            )

            DispatchQueue.main.async { [weak self] in
                // 若目标显示器在异步解码期间已离线或编号重排，直接丢弃本次过时渲染（严禁回退至 NSScreen.screens.first 导致副屏壁纸错位覆盖主屏幕引发二次跳变）
                guard let self = self,
                      self.renderGenerationBySurface[surfaceKey] == generation,
                      !self.isReleasingOverlays,
                      let liveScreen = Self.findLiveScreen(forNumber: screenNum),
                      let newLoaded = loaded else {
                    return
                }

                let (newScaling, newClip) = Self.nsScalingAndClipping(for: scalingMode)
                let newSpec = BackdropRenderSpec(
                    cgImage: newLoaded.cgImage,
                    dpiPointScale: newLoaded.dpiPointScale,
                    scaling: newScaling,
                    allowClipping: newClip,
                    fillColor: backdropColor
                )
                let oldSpec: BackdropRenderSpec? = duration > 0.05
                    ? self.resolveOldBackdropSpec(
                        surfaceKey: surfaceKey,
                        previousApplied: previousApplied,
                        on: liveScreen
                    )
                    : nil

                self.presentDesktopLayer(
                    oldSpec: oldSpec,
                    newSpec: newSpec,
                    duration: duration,
                    surfaceKey: surfaceKey,
                    isTargetSpaceActive: isTargetSpaceCurrentlyActive,
                    siblingSpaceNumbers: siblingSpaceNumbersOnScreen,
                    on: liveScreen
                )

                // 模式切换衔接：当独立空间窗口就位后自动撤除旧的全空间统一遮挡层；反之切回统一模式后撤除所有旧独立空间子窗口
                if effectiveSurfaceSpace != nil {
                    let unifiedKey = DesktopSurfaceKey(screenNumber: screenNum, spaceNumber: nil)
                    if self.transitionStates[unifiedKey] != nil {
                        self.removeAndCloseSurface(forKey: unifiedKey)
                    }
                } else {
                    let perSpaceKeys = self.transitionStates.keys.filter {
                        $0.screenNumber == screenNum && $0.spaceNumber != nil
                    }
                    for k in perSpaceKeys {
                        self.removeAndCloseSurface(forKey: k)
                    }
                }

                if syncToSystem && isTargetSpaceCurrentlyActive {
                    self.enqueuePendingSystemSyncJob(
                        screenNumber: screenNum,
                        targetSpaceNumber: targetSpaceNumber,
                        screen: liveScreen,
                        sourceStandardURL: targetStandard,
                        scalingMode: scalingMode,
                        renderedCGImage: newLoaded.cgImage,
                        options: options,
                        debounceSeconds: Self.systemSyncDebounceSeconds
                    )
                }
            }
        }

        return true
    }

    /// 切换 macOS 桌面空间（Spaces）时（全空间统一模式兼容入口）
    public func scheduleCurrentSpaceSystemSync(
        targets: [(screen: NSScreen, fileURL: URL, primaryHex: String, scalingMode: WallpaperScalingMode)],
        preferDarkBackdrop: Bool
    ) {
        let mapped = targets.map { (screen: $0.screen, spaceNumber: nil as UInt64?, fileURL: $0.fileURL, primaryHex: $0.primaryHex, scalingMode: $0.scalingMode) }
        scheduleCurrentSpaceSystemSync(targets: mapped, preferDarkBackdrop: preferDarkBackdrop)
    }

    /// 切换 macOS 桌面空间（Spaces）时：第 0ms 零闪烁守护桌面层，并在稳定驻留新空间后后台静默通知系统更新该空间的调度中心缩略图
    public func scheduleCurrentSpaceSystemSync(
        targets: [(screen: NSScreen, spaceNumber: UInt64?, fileURL: URL, primaryHex: String, scalingMode: WallpaperScalingMode)],
        preferDarkBackdrop: Bool
    ) {
        guard !isRunningTests, !isReleasingOverlays, !targets.isEmpty else { return }
        ensureDesktopOverlaysVisible()

        var queuedAny = false
        var hasPerSpaceTarget = false

        for entry in targets {
            guard Self.isLocalRegularImageFileAvailable(at: entry.fileURL) else { continue }
            let screenNum = Self.extractScreenNumber(from: entry.screen)
            let targetStandard = entry.fileURL.resolvingSymlinksInPath().standardizedFileURL
            let syncKey = DesktopSurfaceKey(screenNumber: screenNum, spaceNumber: entry.spaceNumber)

            if entry.spaceNumber != nil {
                hasPerSpaceTarget = true
                // 极端环境不支持跨空间窗口绑定时，在切入该空间瞬间即时切换单窗口画面
                if !SpaceWindowBinder.isAvailable {
                    _ = applyWallpaper(
                        fileURL: entry.fileURL,
                        primaryHex: entry.primaryHex,
                        scalingMode: entry.scalingMode,
                        preferDarkBackdrop: preferDarkBackdrop,
                        to: entry.screen,
                        targetSpaceNumber: entry.spaceNumber,
                        isTargetSpaceCurrentlyActive: true,
                        transition: WallpaperTransitionStyle.none,
                        syncToSystem: true
                    )
                    continue
                }
                // 多桌面独立模式下：若该具体桌面空间已向系统同步过同一张壁纸与缩放模式，直接跳过，零重复 XPC 开销
                if let synced = lastSystemSyncedBySurface[syncKey],
                   synced.standardizedSourceURL == targetStandard,
                   synced.scalingMode == entry.scalingMode {
                    continue
                }
            } else {
                // 全空间统一模式下：按空间切换代数检查当前空间是否已同步过该壁纸
                if let synced = lastSystemSyncedBySurface[syncKey],
                   synced.spaceEpoch == currentSpaceEpoch,
                   synced.standardizedSourceURL == targetStandard,
                   synced.scalingMode == entry.scalingMode {
                    continue
                }
            }

            let baseColor = NSColor(hexString: entry.primaryHex) ?? NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1.0)
            let backdropColor = baseColor.ambientBackdropColor(preferDark: preferDarkBackdrop)
            let options = Self.buildDesktopImageOptions(scalingMode: entry.scalingMode, backdropColor: backdropColor)
            let surfaceKey = DesktopSurfaceKey(
                screenNumber: screenNum,
                spaceNumber: (entry.spaceNumber != nil && SpaceWindowBinder.isAvailable) ? entry.spaceNumber : nil
            )
            let existingCGImage = transitionStates[surfaceKey]?.activeTargetSpec?.cgImage

            if pendingJobsByScreen[screenNum] == nil {
                pendingScreenOrder.append(screenNum)
            }
            pendingJobsByScreen[screenNum] = PendingSystemWallpaperJob(
                screenNumber: screenNum,
                targetSpaceNumber: entry.spaceNumber,
                screen: entry.screen,
                standardizedSourceURL: targetStandard,
                scalingMode: entry.scalingMode,
                renderedCGImage: existingCGImage,
                options: options
            )
            queuedAny = true
        }

        if queuedAny {
            let delay = hasPerSpaceTarget ? Self.perSpaceSyncDebounceSeconds : Self.spaceSyncDebounceSeconds
            scheduleDebouncedSystemSync(delaySeconds: delay)
        }
    }

    /// 柔和淡出并释放所有 AuraWall 原生桌面托底层（供用户希望临时交还给 macOS 系统原生动态视频壁纸时调用）
    public func releaseDesktopOverlays() {
        isReleasingOverlays = true
        debouncedSystemSyncTask?.cancel()
        debouncedSystemSyncTask = nil
        pendingJobsByScreen.removeAll()
        pendingScreenOrder.removeAll()
        for key in Array(renderGenerationBySurface.keys) {
            renderGenerationBySurface[key] = (renderGenerationBySurface[key] ?? 0) &+ 1
        }

        let visibleStates = transitionStates.values.filter { $0.window.isVisible }
        guard !visibleStates.isEmpty else {
            for st in transitionStates.values {
                st.settleTask?.cancel()
                st.settleTask = nil
                st.backdropView.releaseLayerContents()
                st.activeTargetSpec = nil
            }
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for st in visibleStates {
                st.window.animator().alphaValue = 0.0
            }
        }, completionHandler: nil)

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 240_000_000)
            guard let self = self, self.isReleasingOverlays else { return }
            for st in self.transitionStates.values {
                st.settleTask?.cancel()
                st.settleTask = nil
                st.window.orderOut(nil)
                st.window.alphaValue = 1.0
                st.backdropView.releaseLayerContents()
                st.activeTargetSpec = nil
            }
        }
    }

    /// 为所有当前连接的显示器统一应用同一张壁纸
    @discardableResult
    public func applyWallpaperToAllScreens(
        fileURL: URL,
        primaryHex: String,
        scalingMode: WallpaperScalingMode,
        preferDarkBackdrop: Bool,
        transition overrideTransition: WallpaperTransitionStyle? = nil,
        syncToSystem: Bool = true
    ) -> Bool {
        var allSucceeded = true
        for screen in NSScreen.screens {
            let ok = applyWallpaper(
                fileURL: fileURL,
                primaryHex: primaryHex,
                scalingMode: scalingMode,
                preferDarkBackdrop: preferDarkBackdrop,
                to: screen,
                transition: overrideTransition,
                syncToSystem: syncToSystem
            )
            if !ok { allSucceeded = false }
        }
        return allSucceeded
    }

    /// 根据缩放策略与氛围底色构造 NSWorkspace 壁纸选项字典
    public static func buildDesktopImageOptions(
        scalingMode: WallpaperScalingMode,
        backdropColor: NSColor
    ) -> [NSWorkspace.DesktopImageOptionKey: Any] {
        var options: [NSWorkspace.DesktopImageOptionKey: Any] = [:]
        switch scalingMode {
        case .fill:
            options[.imageScaling] = NSImageScaling.scaleProportionallyUpOrDown.rawValue
            options[.allowClipping] = true
            options[.fillColor] = backdropColor
        case .fitWithDominantColor:
            options[.imageScaling] = NSImageScaling.scaleProportionallyUpOrDown.rawValue
            options[.allowClipping] = false
            options[.fillColor] = backdropColor
        case .center:
            options[.imageScaling] = NSImageScaling.scaleNone.rawValue
            options[.allowClipping] = false
            options[.fillColor] = backdropColor
        }
        return options
    }

    /// 根据 ConnectedScreenInfo ID 查找对应的原生 NSScreen
    public func findNSScreen(matching info: ConnectedScreenInfo) -> NSScreen? {
        for (idx, screen) in NSScreen.screens.enumerated() {
            let screenNumber = Self.extractScreenNumber(from: screen, fallbackIndex: idx)
            let id = "\(screenNumber)_\(screen.localizedName)"
            if id == info.id {
                return screen
            }
        }
        return NSScreen.screens.first(where: { $0.localizedName == info.localizedName })
    }

    /// 判断指定显示器（或可选特定桌面空间）当前正在显示的壁纸文件是否与目标文件一致（优先走内存 O(1) 状态，避免跨进程 NSWorkspace 阻塞）
    public func isScreenDisplayingWallpaper(fileURL: URL, on screen: NSScreen, spaceNumber: UInt64? = nil) -> Bool {
        let targetStandard = fileURL.resolvingSymlinksInPath().standardizedFileURL
        let screenNum = Self.extractScreenNumber(from: screen)
        let key = DesktopSurfaceKey(screenNumber: screenNum, spaceNumber: spaceNumber)
        if let last = lastAppliedBySurface[key] {
            return last.standardizedFileURL == targetStandard
        }
        if spaceNumber == nil,
           let liveSpace = ContextMonitor.liveActiveNormalSpaceNumber(for: screen),
           let perSpaceLast = lastAppliedBySurface[DesktopSurfaceKey(screenNumber: screenNum, spaceNumber: liveSpace)] {
            return perSpaceLast.standardizedFileURL == targetStandard
        }
        guard let currentURL = NSWorkspace.shared.desktopImageURL(for: screen) else {
            return false
        }
        let currentStandard = currentURL.resolvingSymlinksInPath().standardizedFileURL
        return currentStandard == targetStandard
    }

    // MARK: - 屏幕定位、防抖本地桥接系统通知队列与零撕裂桌面层控制

    private static func extractScreenNumber(from screen: NSScreen, fallbackIndex: Int = 0) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? UInt32(fallbackIndex)
    }

    private static func findLiveScreen(forNumber targetNumber: UInt32) -> NSScreen? {
        for (idx, sc) in NSScreen.screens.enumerated() {
            if extractScreenNumber(from: sc, fallbackIndex: idx) == targetNumber {
                return sc
            }
        }
        return nil
    }

    /// 判定本次壁纸切换是否应当执行桌面夹层渐变动画
    private func shouldPerformCrossfade(
        targetStandardURL: URL,
        targetScalingMode: WallpaperScalingMode,
        targetOptions: [NSWorkspace.DesktopImageOptionKey: Any],
        style: WallpaperTransitionStyle,
        previousApplied: LastAppliedMetadata?,
        screenNumber: UInt32,
        on screen: NSScreen
    ) -> Bool {
        guard !isRunningTests else { return false }
        guard style != .none, style.durationSeconds > 0.05 else { return false }
        // 尊重 macOS 辅助功能「减弱动态效果」系统偏好
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }

        if let prev = previousApplied {
            if prev.standardizedFileURL == targetStandardURL && prev.scalingMode == targetScalingMode {
                return false
            }
            return true
        }

        // 首次尚无内存记录时，回退检查系统当前壁纸与缩放参数
        if let currentURL = NSWorkspace.shared.desktopImageURL(for: screen),
           currentURL.resolvingSymlinksInPath().standardizedFileURL == targetStandardURL {
            let currentOpts = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            let curScaling = (currentOpts[.imageScaling] as? NSNumber)?.uintValue
                ?? NSImageScaling.scaleProportionallyUpOrDown.rawValue
            let curClip = (currentOpts[.allowClipping] as? NSNumber)?.boolValue
                ?? (curScaling == NSImageScaling.scaleProportionallyUpOrDown.rawValue)

            let newScaling = (targetOptions[.imageScaling] as? UInt)
                ?? (targetOptions[.imageScaling] as? NSNumber)?.uintValue
                ?? NSImageScaling.scaleProportionallyUpOrDown.rawValue
            let newClip = (targetOptions[.allowClipping] as? Bool) ?? true

            if curScaling == newScaling && curClip == newClip {
                return false
            }
        }
        return true
    }

    /// 解析切换前用于垫底过渡的旧画面渲染规格（优先复用当前已上屏显存纹理，包括跨统一/独立模式切换时的同屏旧窗口纹理，零二次 I/O）
    private func resolveOldBackdropSpec(
        surfaceKey: DesktopSurfaceKey,
        previousApplied: LastAppliedMetadata?,
        on screen: NSScreen
    ) -> BackdropRenderSpec? {
        if let activeState = transitionStates[surfaceKey],
           activeState.window.isVisible,
           let inFlightSpec = activeState.activeTargetSpec {
            return inFlightSpec
        }
        // 跨模式平滑过渡：若当前正在从统一模式切换到每空间独立模式（或反之），优先复用同屏幕正在展示的旧桌面窗口纹理
        let unifiedFallbackKey = DesktopSurfaceKey(screenNumber: surfaceKey.screenNumber, spaceNumber: nil)
        if surfaceKey.spaceNumber != nil,
           let unifiedState = transitionStates[unifiedFallbackKey],
           unifiedState.window.isVisible,
           let unifiedSpec = unifiedState.activeTargetSpec {
            return unifiedSpec
        }
        if surfaceKey.spaceNumber == nil,
           let liveSpace = ContextMonitor.liveActiveNormalSpaceNumber(for: screen),
           let perSpaceState = transitionStates[DesktopSurfaceKey(screenNumber: surfaceKey.screenNumber, spaceNumber: liveSpace)],
           perSpaceState.window.isVisible,
           let perSpaceSpec = perSpaceState.activeTargetSpec {
            return perSpaceSpec
        }
        if let prev = previousApplied,
           let oldLoaded = Self.loadScreenSizedImage(
               from: prev.standardizedFileURL,
               screenSize: screen.frame.size,
               backingScale: screen.backingScaleFactor
           ) {
            let (scaling, clip) = Self.nsScalingAndClipping(for: prev.scalingMode)
            return BackdropRenderSpec(
                cgImage: oldLoaded.cgImage,
                dpiPointScale: oldLoaded.dpiPointScale,
                scaling: scaling,
                allowClipping: clip,
                fillColor: prev.backdropColor
            )
        }
        if let currentURL = NSWorkspace.shared.desktopImageURL(for: screen),
           let oldLoaded = Self.loadScreenSizedImage(
               from: currentURL,
               screenSize: screen.frame.size,
               backingScale: screen.backingScaleFactor
           ) {
            let opts = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            let rawScaling = (opts[.imageScaling] as? NSNumber)?.uintValue
                ?? NSImageScaling.scaleProportionallyUpOrDown.rawValue
            let scaling = NSImageScaling(rawValue: rawScaling) ?? .scaleProportionallyUpOrDown
            let allowClipping = (opts[.allowClipping] as? NSNumber)?.boolValue
                ?? (scaling == .scaleProportionallyUpOrDown)
            let fillColor = (opts[.fillColor] as? NSColor) ?? .black

            return BackdropRenderSpec(
                cgImage: oldLoaded.cgImage,
                dpiPointScale: oldLoaded.dpiPointScale,
                scaling: scaling,
                allowClipping: allowClipping,
                fillColor: fillColor
            )
        }
        return nil
    }

    private static func nsScalingAndClipping(for mode: WallpaperScalingMode) -> (NSImageScaling, Bool) {
        switch mode {
        case .fill:
            return (.scaleProportionallyUpOrDown, true)
        case .fitWithDominantColor:
            return (.scaleProportionallyUpOrDown, false)
        case .center:
            return (.scaleNone, false)
        }
    }

    /// 在 kCGDesktopWindowLevel 原生桌面层呈现新壁纸：
    /// 采用「旧图底层恒定 1.0 + 新图顶层 Model 0.0 配合 CABasicAnimation(0 -> 1, fillMode: .forwards) + 完成后单事务原子落底释放」，
    /// 当 `surfaceKey.spaceNumber` 非空时，将窗口唯一投递至目标桌面空间（后台空间先以 0 透明度绑定迁移再亮起，当前桌面彻底零闪动）。
    private func presentDesktopLayer(
        oldSpec: BackdropRenderSpec?,
        newSpec: BackdropRenderSpec,
        duration: TimeInterval,
        surfaceKey: DesktopSurfaceKey,
        isTargetSpaceActive: Bool,
        siblingSpaceNumbers: [UInt64],
        on screen: NSScreen
    ) {
        let state: ScreenTransitionState
        if let existing = transitionStates[surfaceKey] {
            existing.settleTask?.cancel()
            existing.settleTask = nil
            existing.knownSiblingSpaces = siblingSpaceNumbers
            state = existing
        } else {
            let created = ScreenTransitionState(
                screenFrame: screen.frame,
                joinsAllSpaces: (surfaceKey.spaceNumber == nil),
                knownSiblingSpaces: siblingSpaceNumbers
            )
            transitionStates[surfaceKey] = created
            state = created
        }

        let wasVisible = state.window.isVisible
        state.activeTargetSpec = newSpec
        state.window.setFrame(screen.frame, display: false)
        let localBounds = CGRect(origin: .zero, size: screen.frame.size)
        let backingScale = screen.backingScaleFactor

        // 后台非激活桌面空间：先以 alpha=0 置顶分配 windowNumber 并绑定到后台空间（从当前激活空间摘除），再恢复 alpha=1.0，杜绝当前桌面任何一帧闪影
        if let targetSpace = surfaceKey.spaceNumber, !isTargetSpaceActive {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0
                state.window.animator().alphaValue = 0.0
            }, completionHandler: nil)
            state.window.alphaValue = 0.0
            state.backdropView.configureSingleStaticLayer(
                newSpec: newSpec,
                bounds: localBounds,
                backingScale: backingScale
            )
            state.window.orderFrontRegardless()
            SpaceWindowBinder.bindWindow(
                state.window,
                exclusivelyTo: targetSpace,
                knownSiblingSpaces: siblingSpaceNumbers
            )
            state.window.alphaValue = 1.0
            return
        }

        if let validOldSpec = oldSpec, duration > 0.05 {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0
                state.window.animator().alphaValue = 1.0
            }, completionHandler: nil)
            state.window.alphaValue = 1.0

            state.backdropView.startZeroTearCrossfade(
                oldSpec: validOldSpec,
                newSpec: newSpec,
                duration: duration,
                bounds: localBounds,
                backingScale: backingScale
            )
            state.window.orderFrontRegardless()
            if let targetSpace = surfaceKey.spaceNumber {
                SpaceWindowBinder.bindWindow(
                    state.window,
                    exclusivelyTo: targetSpace,
                    knownSiblingSpaces: siblingSpaceNumbers
                )
            }

            // 动画完成后在单次禁用隐式动画事务内原子将新图落入底层并释放旧纹理（0% 常驻 CPU、零额外显存）
            let settleDelayNs = UInt64((duration + 0.06) * 1_000_000_000)
            state.settleTask = Task { @MainActor [weak state] in
                try? await Task.sleep(nanoseconds: settleDelayNs)
                guard !Task.isCancelled, let state = state else { return }
                let target = state.activeTargetSpec ?? newSpec
                state.backdropView.configureSingleStaticLayer(
                    newSpec: target,
                    bounds: CGRect(origin: .zero, size: state.window.frame.size),
                    backingScale: state.window.backingScaleFactor
                )
                state.settleTask = nil
            }
        } else if duration > 0.05 && !wasVisible {
            // 首次从系统动态视频壁纸切入（无可读静态旧图）时，令新桌面层从透明柔和淡入至完全覆盖
            state.backdropView.configureSingleStaticLayer(
                newSpec: newSpec,
                bounds: localBounds,
                backingScale: backingScale
            )
            state.window.alphaValue = 0.0
            state.window.orderFrontRegardless()
            if let targetSpace = surfaceKey.spaceNumber {
                SpaceWindowBinder.bindWindow(
                    state.window,
                    exclusivelyTo: targetSpace,
                    knownSiblingSpaces: siblingSpaceNumbers
                )
            }

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                state.window.animator().alphaValue = 1.0
            }, completionHandler: nil)
        } else {
            // 无动画立即切换（如应用启动第 0 秒静默挂载托底层、休眠唤醒恢复）
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0
                state.window.animator().alphaValue = 1.0
            }, completionHandler: nil)
            state.window.alphaValue = 1.0
            state.backdropView.configureSingleStaticLayer(
                newSpec: newSpec,
                bounds: localBounds,
                backingScale: backingScale
            )
            state.window.orderFrontRegardless()
            if let targetSpace = surfaceKey.spaceNumber {
                SpaceWindowBinder.bindWindow(
                    state.window,
                    exclusivelyTo: targetSpace,
                    knownSiblingSpaces: siblingSpaceNumbers
                )
            }
        }
    }

    private func enqueuePendingSystemSyncJob(
        screenNumber: UInt32,
        targetSpaceNumber: UInt64?,
        screen: NSScreen,
        sourceStandardURL: URL,
        scalingMode: WallpaperScalingMode,
        renderedCGImage: CGImage?,
        options: [NSWorkspace.DesktopImageOptionKey: Any],
        debounceSeconds: TimeInterval
    ) {
        let job = PendingSystemWallpaperJob(
            screenNumber: screenNumber,
            targetSpaceNumber: targetSpaceNumber,
            screen: screen,
            standardizedSourceURL: sourceStandardURL,
            scalingMode: scalingMode,
            renderedCGImage: renderedCGImage,
            options: options
        )
        if pendingJobsByScreen[screenNumber] == nil {
            pendingScreenOrder.append(screenNumber)
        }
        pendingJobsByScreen[screenNumber] = job
        scheduleDebouncedSystemSync(delaySeconds: debounceSeconds)
    }

    /// 防抖通知 macOS WallpaperAgent：高频切图或连续滑动桌面空间期间绝不触发 XPC 风暴，停手稳定后仅同步最终壁纸
    private func scheduleDebouncedSystemSync(delaySeconds: TimeInterval) {
        debouncedSystemSyncTask?.cancel()
        let debounceNs = UInt64(max(0.2, delaySeconds) * 1_000_000_000)
        debouncedSystemSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, let self = self else { return }
            self.flushPendingSystemSyncJobs()
        }
    }

    private func flushPendingSystemSyncJobs() {
        guard !isSystemSyncWorkerRunning, !pendingScreenOrder.isEmpty, !isReleasingOverlays else { return }
        isSystemSyncWorkerRunning = true

        let targetSpaceEpoch = currentSpaceEpoch
        let batchOrder = pendingScreenOrder
        pendingScreenOrder.removeAll()
        var batchBoxes: [SystemWallpaperXPCBox] = []

        for num in batchOrder {
            guard let job = pendingJobsByScreen.removeValue(forKey: num) else { continue }
            let syncKey = DesktopSurfaceKey(screenNumber: num, spaceNumber: job.targetSpaceNumber)
            let previousSync = lastSystemSyncedBySurface[syncKey]

            if job.targetSpaceNumber != nil {
                // 多桌面独立模式：若该具体桌面空间已同步过同一张壁纸，跳过重复 XPC
                if let prev = previousSync,
                   prev.standardizedSourceURL == job.standardizedSourceURL,
                   prev.scalingMode == job.scalingMode {
                    continue
                }
            } else {
                // 全空间统一模式：同一空间切换代数下同一张壁纸跳过重复 XPC
                if let prev = previousSync,
                   prev.spaceEpoch == targetSpaceEpoch,
                   prev.standardizedSourceURL == job.standardizedSourceURL,
                   prev.scalingMode == job.scalingMode {
                    continue
                }
            }

            let reusableBridgeURL: URL? = {
                if let prev = previousSync,
                   prev.standardizedSourceURL == job.standardizedSourceURL,
                   prev.scalingMode == job.scalingMode,
                   FileManager.default.fileExists(atPath: prev.bridgeFileURL.path) {
                    return prev.bridgeFileURL
                }
                return nil
            }()

            batchBoxes.append(SystemWallpaperXPCBox(
                screenNumber: num,
                targetSpaceNumber: job.targetSpaceNumber,
                screen: job.screen,
                standardizedSourceURL: job.standardizedSourceURL,
                scalingMode: job.scalingMode,
                renderedCGImage: job.renderedCGImage,
                reusableBridgeURL: reusableBridgeURL,
                options: job.options,
                spaceEpoch: targetSpaceEpoch
            ))
        }

        guard !batchBoxes.isEmpty else {
            isSystemSyncWorkerRunning = false
            return
        }

        let bridgeDir = StorageService.shared.appSupportDirectory.appendingPathComponent("SystemDesktopSync", isDirectory: true)

        Task { @MainActor [weak self] in
            for (index, box) in batchBoxes.enumerated() {
                if self?.isReleasingOverlays == true { break }

                // 防竞态锁：在每空间独立模式下，若用户在防抖期间已滑向其他空间（或进入全屏空间），跳过过期写入以免误写其他桌面缩略图
                if let expectedSpace = box.targetSpaceNumber {
                    guard let liveSpace = ContextMonitor.liveActiveNormalSpaceNumber(for: box.screen),
                          liveSpace == expectedSpace else {
                        continue
                    }
                }

                let syncedBridgeURL = await Task.detached(priority: .utility) { () -> URL in
                    let effectiveURL: URL
                    if let existingBridge = box.reusableBridgeURL {
                        effectiveURL = existingBridge
                    } else if let cgImg = box.renderedCGImage,
                              let localBridge = Self.writeSystemSyncBridgeImage(
                                  cgImage: cgImg,
                                  bridgeDirectory: bridgeDir,
                                  screenNumber: box.screenNumber,
                                  spaceNumber: box.targetSpaceNumber
                              ) {
                        effectiveURL = localBridge
                    } else {
                        effectiveURL = box.standardizedSourceURL
                    }
                    try? NSWorkspace.shared.setDesktopImageURL(effectiveURL, for: box.screen, options: box.options)
                    return effectiveURL
                }.value

                if let self = self {
                    let syncKey = DesktopSurfaceKey(screenNumber: box.screenNumber, spaceNumber: box.targetSpaceNumber)
                    self.lastSystemSyncedBySurface[syncKey] = SystemSyncedRecord(
                        standardizedSourceURL: box.standardizedSourceURL,
                        scalingMode: box.scalingMode,
                        spaceEpoch: box.spaceEpoch,
                        bridgeFileURL: syncedBridgeURL
                    )
                }

                // 多显示器通知之间保持 350ms 礼貌串行间隔，防止并发压垮沙盒 WallpaperImageExtension 引发 XPC 4099 断连
                if index + 1 < batchBoxes.count {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                }
            }

            guard let self = self else { return }
            self.isSystemSyncWorkerRunning = false
            if !self.pendingScreenOrder.isEmpty && !self.isReleasingOverlays {
                self.scheduleDebouncedSystemSync(delaySeconds: Self.systemSyncDebounceSeconds)
            }
        }
    }

    /// 将已硬件降采样对齐屏幕像素的 CGImage 写入本地高速 APFS 实体桥接文件：
    /// 彻底规避 WallpaperImageExtension 读取 OneDrive 云盘大文件超时、软链接跨沙盒无权限以及同名文件 Dock 缓存不刷新三大系统级隐患
    nonisolated private static func writeSystemSyncBridgeImage(
        cgImage: CGImage,
        bridgeDirectory: URL,
        screenNumber: UInt32,
        spaceNumber: UInt64? = nil
    ) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: bridgeDirectory, withIntermediateDirectories: true)

        let prefix: String
        if let sp = spaceNumber {
            prefix = "screen_\(screenNumber)_space_\(sp)_"
        } else {
            prefix = "screen_\(screenNumber)_unified_"
        }
        let uniqueTs = Int64(Date().timeIntervalSince1970 * 1000)
        let targetURL = bridgeDirectory.appendingPathComponent("\(prefix)\(uniqueTs).jpg")

        guard let dest = CGImageDestinationCreateWithURL(
            targetURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: targetURL)
            return nil
        }

        // 每块显示器滚动保留最近 4 个本地桥接文件，确保 WallpaperAgent 后台异步读取期间绝不遭遇 fileExists == false
        if let files = try? fm.contentsOfDirectory(
            at: bridgeDirectory,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let matching = files.filter { $0.lastPathComponent.hasPrefix(prefix) }
            if matching.count > 4 {
                let sorted = matching.sorted { a, b in
                    let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                    return da < db
                }
                for stale in sorted.prefix(matching.count - 4) where stale != targetURL {
                    try? fm.removeItem(at: stale)
                }
            }
        }

        return targetURL
    }

    /// 显示器插拔或分辨率缩放变更时：清理离线屏幕窗口，并实时对齐所有在线屏幕（含各桌面空间）托底层边界与层级
    private func handleScreenParametersChanged() {
        var liveScreensByNum: [UInt32: NSScreen] = [:]
        for (idx, sc) in NSScreen.screens.enumerated() {
            let num = Self.extractScreenNumber(from: sc, fallbackIndex: idx)
            liveScreensByNum[num] = sc
        }

        let staleKeys = transitionStates.keys.filter { liveScreensByNum[$0.screenNumber] == nil }
        for key in staleKeys {
            pendingJobsByScreen.removeValue(forKey: key.screenNumber)
            removeAndCloseSurface(forKey: key)
        }

        for (key, state) in transitionStates {
            guard let screen = liveScreensByNum[key.screenNumber],
                  let spec = state.activeTargetSpec else { continue }
            state.window.setFrame(screen.frame, display: true)
            state.backdropView.configureSingleStaticLayer(
                newSpec: spec,
                bounds: CGRect(origin: .zero, size: screen.frame.size),
                backingScale: screen.backingScaleFactor
            )
            if !isReleasingOverlays {
                state.window.orderFrontRegardless()
                if let sp = key.spaceNumber {
                    SpaceWindowBinder.bindWindow(
                        state.window,
                        exclusivelyTo: sp,
                        knownSiblingSpaces: state.knownSiblingSpaces
                    )
                }
            }
        }
    }

    /// 按屏幕物理分辨率硬件一步降采样解码图像（纯线程安全 nonisolated，遵循 CloudStorage SF_DATALESS 安全红线）
    nonisolated private static func loadScreenSizedImage(
        from rawURL: URL,
        screenSize: CGSize,
        backingScale: CGFloat
    ) -> (cgImage: CGImage, dpiPointScale: CGFloat)? {
        let resolvedURL = rawURL.resolvingSymlinksInPath()
        var st = stat()
        guard lstat(resolvedURL.path, &st) == 0 else { return nil }
        // 仅读取常规本地已下载文件，跳过目录与云盘仅在线未下载占位文件 (SF_DATALESS = 0x40000000)
        guard (st.st_mode & S_IFMT) == S_IFREG,
              (st.st_flags & 0x40000000) == 0,
              st.st_size > 128 else {
            return nil
        }

        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(resolvedURL as CFURL, srcOpts as CFDictionary) else {
            return nil
        }

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let origWidth = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let origHeight = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let dpiWidth = (props?[kCGImagePropertyDPIWidth] as? CGFloat) ?? 72.0
        let dpiPointScale = max(1.0, dpiWidth / 72.0)

        let screenMaxPixel = Int(ceil(max(screenSize.width, screenSize.height) * max(1.0, backingScale)))
        let clampedScreenPixel = max(1280, min(screenMaxPixel, 5120))
        let origMaxEdge = max(origWidth, origHeight)
        // 若原图小于屏幕像素，保持原图原始像素上限，防止原尺寸居中模式被意外放大
        let targetMaxPixel = origMaxEdge > 0 ? min(clampedScreenPixel, origMaxEdge) : clampedScreenPixel

        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixel
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return (cgImage, dpiPointScale)
    }
}

// MARK: - 后台 XPC 传输盒、桌面夹层渲染规格与永不隐藏无边框穿透桌面窗口

private struct LastAppliedMetadata {
    let standardizedFileURL: URL
    let scalingMode: WallpaperScalingMode
    let backdropColor: NSColor
}

private struct SystemSyncedRecord {
    let standardizedSourceURL: URL
    let scalingMode: WallpaperScalingMode
    let spaceEpoch: UInt64
    let bridgeFileURL: URL
}

private struct PendingSystemWallpaperJob {
    let screenNumber: UInt32
    let targetSpaceNumber: UInt64?
    let screen: NSScreen
    let standardizedSourceURL: URL
    let scalingMode: WallpaperScalingMode
    let renderedCGImage: CGImage?
    let options: [NSWorkspace.DesktopImageOptionKey: Any]
}

private struct SystemWallpaperXPCBox: @unchecked Sendable {
    let screenNumber: UInt32
    let targetSpaceNumber: UInt64?
    let screen: NSScreen
    let standardizedSourceURL: URL
    let scalingMode: WallpaperScalingMode
    let renderedCGImage: CGImage?
    let reusableBridgeURL: URL?
    let options: [NSWorkspace.DesktopImageOptionKey: Any]
    let spaceEpoch: UInt64
}

private struct BackdropRenderSpec {
    let cgImage: CGImage
    let dpiPointScale: CGFloat
    let scaling: NSImageScaling
    let allowClipping: Bool
    let fillColor: NSColor
}

/// 动态解析 WindowServer 空间窗口绑定符号，将每空间专属桌面托底层唯一锁定到目标桌面空间
private enum SpaceWindowBinder {
    typealias MainConnFn = @convention(c) () -> Int32
    typealias CopyWinSpacesFn = @convention(c) (Int32, Int32, CFArray) -> CFArray?
    typealias AddWinFn = @convention(c) (Int32, CFArray, CFArray) -> Int32
    typealias RemWinFn = @convention(c) (Int32, CFArray, CFArray) -> Int32

    private struct Symbols {
        let mainConn: MainConnFn
        let copyWinSpaces: CopyWinSpacesFn
        let addWin: AddWinFn
        let remWin: RemWinFn
    }

    private static let loadedSymbols: Symbols? = {
        guard let handle = dlopen(nil, RTLD_LAZY),
              let mainSym = dlsym(handle, "CGSMainConnectionID"),
              let copySym = dlsym(handle, "CGSCopySpacesForWindows"),
              let addSym = dlsym(handle, "CGSAddWindowsToSpaces"),
              let remSym = dlsym(handle, "CGSRemoveWindowsFromSpaces") else {
            return nil
        }
        return Symbols(
            mainConn: unsafeBitCast(mainSym, to: MainConnFn.self),
            copyWinSpaces: unsafeBitCast(copySym, to: CopyWinSpacesFn.self),
            addWin: unsafeBitCast(addSym, to: AddWinFn.self),
            remWin: unsafeBitCast(remSym, to: RemWinFn.self)
        )
    }()

    static var isAvailable: Bool {
        loadedSymbols != nil
    }

    @MainActor
    static func bindWindow(
        _ window: NSWindow,
        exclusivelyTo targetSpace: UInt64,
        knownSiblingSpaces: [UInt64]
    ) {
        guard window.windowNumber > 0, let syms = loadedSymbols else { return }
        let cid = syms.mainConn()
        guard cid != 0 else { return }

        let wid = NSNumber(value: window.windowNumber)
        let winArr = [wid] as CFArray
        _ = syms.addWin(cid, winArr, [NSNumber(value: targetSpace)] as CFArray)

        var currentSpaces = Set<UInt64>(knownSiblingSpaces)
        if let attached = syms.copyWinSpaces(cid, 0x7, winArr) as? [NSNumber] {
            for num in attached {
                currentSpaces.insert(num.uint64Value)
            }
        }
        currentSpaces.remove(targetSpace)
        if !currentSpaces.isEmpty {
            let removeArr = currentSpaces.map { NSNumber(value: $0) } as CFArray
            _ = syms.remWin(cid, winArr, removeArr)
        }
    }
}

@MainActor
private final class ScreenTransitionState {
    let window: NSWindow
    let backdropView: DesktopCrossfadeBackdropView
    var activeTargetSpec: BackdropRenderSpec?
    var settleTask: Task<Void, Never>?
    var knownSiblingSpaces: [UInt64]

    init(
        screenFrame: NSRect,
        joinsAllSpaces: Bool = true,
        knownSiblingSpaces: [UInt64] = []
    ) {
        self.knownSiblingSpaces = knownSiblingSpaces
        let view = DesktopCrossfadeBackdropView(frame: NSRect(origin: .zero, size: screenFrame.size))
        let win = NSWindow(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.isOpaque = true
        win.backgroundColor = .black
        win.hasShadow = false
        win.ignoresMouseEvents = true
        // 核心防隐藏守护：禁止随 ⌘+H / 隐藏其他应用 / 关闭主窗口退居菜单栏而被系统隐藏，防止意外裸露底下系统旧壁纸
        win.canHide = false
        win.hidesOnDeactivate = false
        win.isExcludedFromWindowsMenu = true
        // 精准定位于 macOS 官方桌面壁纸层 kCGDesktopWindowLevel (-2147483623)：
        // 紧贴在系统 WindowManager Wallpaper (-2147483624) 之上 1 层，位于 Finder 桌面文件图标 (-2147483603) 之下 20 层及桌面小组件/应用窗口之下
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        win.level = NSWindow.Level(rawValue: min(desktopLevel, iconLevel - 1))
        if joinsAllSpaces {
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        } else {
            win.collectionBehavior = [.stationary, .ignoresCycle]
        }
        win.animationBehavior = .none
        win.contentView = view

        self.window = win
        self.backdropView = view
    }
}

@MainActor
private final class DesktopCrossfadeBackdropView: NSView {
    /// 底层静态承载层（渐变期间恒定 opacity = 1.0 托住旧图，平时单层静态托住当前壁纸）
    private let baseContainerLayer = CALayer()
    private let baseImageLayer = CALayer()
    /// 顶层淡入过渡层（Model Layer opacity 恒守 0.0，仅通过 fillMode = .forwards 显式动画从 0 平滑升至 1，彻底零帧撕裂）
    private let fadeContainerLayer = CALayer()
    private let fadeImageLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        if let root = self.layer {
            baseContainerLayer.masksToBounds = true
            baseImageLayer.masksToBounds = true
            baseContainerLayer.addSublayer(baseImageLayer)

            fadeContainerLayer.masksToBounds = true
            fadeImageLayer.masksToBounds = true
            fadeContainerLayer.opacity = 0.0
            fadeContainerLayer.addSublayer(fadeImageLayer)

            root.addSublayer(baseContainerLayer)
            root.addSublayer(fadeContainerLayer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 零撕裂单事务交叉淡入：
    /// 底层保持旧图 opacity = 1.0，顶层 Model opacity 严守 0.0 并挂载 0 -> 1 淡入动画（fillMode = .forwards），
    /// 确保无论 RenderServer 在当前或下一 VSync 锚定 beginTime，首帧恒为 100% 旧图、末帧恒为 100% 新图，物理杜绝提前闪现新图或跳回旧图。
    func startZeroTearCrossfade(
        oldSpec: BackdropRenderSpec,
        newSpec: BackdropRenderSpec,
        duration: TimeInterval,
        bounds: CGRect,
        backingScale: CGFloat
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        self.frame = bounds
        baseContainerLayer.removeAllAnimations()
        fadeContainerLayer.removeAllAnimations()

        applySpec(oldSpec, toContainer: baseContainerLayer, imageLayer: baseImageLayer, bounds: bounds, backingScale: backingScale)
        baseContainerLayer.opacity = 1.0

        applySpec(newSpec, toContainer: fadeContainerLayer, imageLayer: fadeImageLayer, bounds: bounds, backingScale: backingScale)
        fadeContainerLayer.opacity = 0.0

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        fadeContainerLayer.add(fade, forKey: "crossfadeIn")

        CATransaction.commit()
    }

    func configureSingleStaticLayer(
        newSpec: BackdropRenderSpec,
        bounds: CGRect,
        backingScale: CGFloat
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        self.frame = bounds
        baseContainerLayer.removeAllAnimations()
        fadeContainerLayer.removeAllAnimations()

        applySpec(newSpec, toContainer: baseContainerLayer, imageLayer: baseImageLayer, bounds: bounds, backingScale: backingScale)
        baseContainerLayer.opacity = 1.0

        fadeImageLayer.contents = nil
        fadeContainerLayer.opacity = 0.0

        CATransaction.commit()
    }

    func releaseLayerContents() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseContainerLayer.removeAllAnimations()
        fadeContainerLayer.removeAllAnimations()
        baseImageLayer.contents = nil
        fadeImageLayer.contents = nil
        fadeContainerLayer.opacity = 0.0
        CATransaction.commit()
    }

    private func applySpec(
        _ spec: BackdropRenderSpec,
        toContainer container: CALayer,
        imageLayer: CALayer,
        bounds: CGRect,
        backingScale: CGFloat
    ) {
        container.frame = bounds
        container.contentsScale = backingScale
        container.backgroundColor = spec.fillColor.cgColor

        imageLayer.frame = bounds
        imageLayer.contents = spec.cgImage

        switch spec.scaling {
        case .scaleProportionallyUpOrDown:
            imageLayer.contentsScale = backingScale
            imageLayer.contentsGravity = spec.allowClipping ? .resizeAspectFill : .resizeAspect
        case .scaleAxesIndependently:
            imageLayer.contentsScale = backingScale
            imageLayer.contentsGravity = .resize
        case .scaleNone:
            imageLayer.contentsScale = spec.dpiPointScale
            imageLayer.contentsGravity = .center
        case .scaleProportionallyDown:
            let pointW = CGFloat(spec.cgImage.width) / spec.dpiPointScale
            let pointH = CGFloat(spec.cgImage.height) / spec.dpiPointScale
            if pointW > bounds.width || pointH > bounds.height {
                imageLayer.contentsScale = backingScale
                imageLayer.contentsGravity = .resizeAspect
            } else {
                imageLayer.contentsScale = spec.dpiPointScale
                imageLayer.contentsGravity = .center
            }
        @unknown default:
            imageLayer.contentsScale = backingScale
            imageLayer.contentsGravity = .resizeAspectFill
        }
    }
}
