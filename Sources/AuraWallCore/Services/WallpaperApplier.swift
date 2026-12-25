import Foundation
import AppKit
import QuartzCore
import ImageIO

// MARK: - macOS 原生多显示器壁纸渲染器（零主线程阻塞 · 后台最新状态合并同步 · 桌面夹层防回闪交叉渐变引擎）

@MainActor
public final class WallpaperApplier {
    public static let shared = WallpaperApplier()

    /// 全局壁纸切换渐变过渡档位（由 AppCoordinator 偏好设置实时同步，默认 0.45 秒柔和渐变）
    public var transitionStyle: WallpaperTransitionStyle = .smooth

    /// 是否处于单元测试环境（测试运行期间跳过真实全屏过渡窗口与宿主系统桌面篡改，避免污染宿主桌面）
    private let isRunningTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
    }()

    /// 各显示器最近一次已请求应用的目标壁纸轻量元数据（常驻零图像字节，用于高频连点与防延迟误判）
    private var lastAppliedByScreen: [UInt32: LastAppliedMetadata] = [:]
    /// 各显示器对应的桌面夹层过渡状态（Key: NSScreenNumber，底层稳定就位后自动隐藏并释放全部纹理显存）
    private var transitionStates: [UInt32: ScreenTransitionState] = [:]

    /// 全局单调递增的切换世代号（用于防回闪回收门控校验）
    private var latestGlobalGeneration: UInt64 = 0
    /// 待后台提交给 NSWorkspace 的每块显示器最新作业（高频连点时自动原地覆盖合并，避免 WallpaperAgent 积压队列）
    private var pendingJobsByScreen: [UInt32: PendingSystemWallpaperJob] = [:]
    private var pendingScreenOrder: [UInt32] = []
    private var isSystemSyncWorkerRunning: Bool = false
    private var activeAnimationEndDeadline: Date = .distantPast
    private var globalOverlayRecycleTask: Task<Void, Never>?
    private var screenParamsObserver: NSObjectProtocol?

    private init() {
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.pruneDisconnectedScreenOverlays()
            }
        }
    }

    /// 为单个 NSScreen 设置桌面壁纸（主线程 0ms 瞬时启动 GPU 交叉渐变，后台异步合并提交系统壁纸并在底层就位后防回闪回收）
    @discardableResult
    public func applyWallpaper(
        fileURL: URL,
        primaryHex: String,
        scalingMode: WallpaperScalingMode,
        preferDarkBackdrop: Bool,
        to screen: NSScreen,
        transition overrideTransition: WallpaperTransitionStyle? = nil
    ) -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return false
        }

        let screenNum = Self.extractScreenNumber(from: screen)
        let targetStandard = fileURL.resolvingSymlinksInPath().standardizedFileURL
        let baseColor = NSColor(hexString: primaryHex) ?? NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1.0)
        let backdropColor = baseColor.ambientBackdropColor(preferDark: preferDarkBackdrop)
        let options = Self.buildDesktopImageOptions(scalingMode: scalingMode, backdropColor: backdropColor)

        if isRunningTests {
            lastAppliedByScreen[screenNum] = LastAppliedMetadata(
                standardizedFileURL: targetStandard,
                scalingMode: scalingMode,
                backdropColor: backdropColor
            )
            return true
        }

        latestGlobalGeneration &+= 1
        let currentGen = latestGlobalGeneration
        globalOverlayRecycleTask?.cancel()
        globalOverlayRecycleTask = nil

        let effectiveStyle = overrideTransition ?? transitionStyle
        let shouldAnimate = shouldPerformCrossfade(
            targetStandardURL: targetStandard,
            targetScalingMode: scalingMode,
            targetOptions: options,
            style: effectiveStyle,
            screenNumber: screenNum,
            on: screen
        )

        // 1. 第 0 毫秒立即在桌面与桌面图标夹层呈现双层纹理并启动 GPU 交叉淡出，主线程绝不等待慢速 XPC
        if shouldAnimate,
           let specs = prepareCrossfadeSpecs(
               targetFileURL: targetStandard,
               targetScalingMode: scalingMode,
               targetBackdropColor: backdropColor,
               screenNumber: screenNum,
               on: screen
           ) {
            presentAndStartCrossfade(
                oldSpec: specs.oldSpec,
                newSpec: specs.newSpec,
                duration: effectiveStyle.durationSeconds,
                screenNumber: screenNum,
                on: screen
            )
        }

        // 2. 计算刷新 URL（仅当同一张图变更缩放模式时生成滚动保留软链接）并更新内存最新目标记录
        let effectiveURL = resolveRefreshableURLIfNeeded(
            for: fileURL,
            targetStandardURL: targetStandard,
            scalingMode: scalingMode,
            screenNumber: screenNum,
            screen: screen
        )
        lastAppliedByScreen[screenNum] = LastAppliedMetadata(
            standardizedFileURL: targetStandard,
            scalingMode: scalingMode,
            backdropColor: backdropColor
        )

        // 3. 推入后台最新状态合并队列（若 WallpaperAgent 因系统设置打开而慢达数秒，中间连点自动合并为最新一张）
        let job = PendingSystemWallpaperJob(
            screenNumber: screenNum,
            screen: screen,
            effectiveURL: effectiveURL,
            options: options,
            generation: currentGen
        )
        if pendingJobsByScreen[screenNum] == nil {
            pendingScreenOrder.append(screenNum)
        }
        pendingJobsByScreen[screenNum] = job
        ensureSystemSyncWorkerRunning()

        return true
    }

    /// 为所有当前连接的显示器统一应用同一张壁纸
    @discardableResult
    public func applyWallpaperToAllScreens(
        fileURL: URL,
        primaryHex: String,
        scalingMode: WallpaperScalingMode,
        preferDarkBackdrop: Bool,
        transition overrideTransition: WallpaperTransitionStyle? = nil
    ) -> Bool {
        var allSucceeded = true
        for screen in NSScreen.screens {
            let ok = applyWallpaper(
                fileURL: fileURL,
                primaryHex: primaryHex,
                scalingMode: scalingMode,
                preferDarkBackdrop: preferDarkBackdrop,
                to: screen,
                transition: overrideTransition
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

    /// 判断指定显示器当前正在显示的壁纸文件是否与目标文件一致（自动解析 ActiveLinks 软链接）
    public func isScreenDisplayingWallpaper(fileURL: URL, on screen: NSScreen) -> Bool {
        guard let currentURL = NSWorkspace.shared.desktopImageURL(for: screen) else {
            return false
        }
        let currentStandard = currentURL.resolvingSymlinksInPath().standardizedFileURL
        let targetStandard = fileURL.resolvingSymlinksInPath().standardizedFileURL
        return currentStandard == targetStandard
    }

    // MARK: - 软链接防缓存、后台合并同步队列与桌面夹层防回闪控制

    /// 规避 macOS Dock 缓存：仅当对当前屏幕正在显示的同一张图片变更缩放模式时，创建轻量软链接别名并保留最近历史软链接（防止异步读取期内被误删）
    private func resolveRefreshableURLIfNeeded(
        for fileURL: URL,
        targetStandardURL: URL,
        scalingMode: WallpaperScalingMode,
        screenNumber: UInt32,
        screen: NSScreen
    ) -> URL {
        let isSameImage: Bool
        if let last = lastAppliedByScreen[screenNumber] {
            isSameImage = (last.standardizedFileURL == targetStandardURL && last.scalingMode != scalingMode)
        } else {
            isSameImage = isScreenDisplayingWallpaper(fileURL: fileURL, on: screen)
        }
        guard isSameImage else {
            return fileURL
        }

        let aliasDir = StorageService.shared.appSupportDirectory.appendingPathComponent("ActiveLinks", isDirectory: true)
        try? FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)

        // 滚动保留最近 12 个软链接，避免删除 WallpaperAgent 后台仍在异步读取的软链接文件
        if let existingFiles = try? FileManager.default.contentsOfDirectory(
            at: aliasDir,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ), existingFiles.count > 12 {
            let sorted = existingFiles.sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return da < db
            }
            for stale in sorted.prefix(existingFiles.count - 12) {
                try? FileManager.default.removeItem(at: stale)
            }
        }

        let ext = fileURL.pathExtension.isEmpty ? "jpg" : fileURL.pathExtension
        let uniqueSuffix = "\(Int(Date().timeIntervalSince1970 * 1000))_\(screenNumber)"
        let aliasURL = aliasDir.appendingPathComponent("refresh_\(uniqueSuffix).\(ext)")
        do {
            try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: fileURL)
            return aliasURL
        } catch {
            return fileURL
        }
    }

    private static func extractScreenNumber(from screen: NSScreen, fallbackIndex: Int = 0) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? UInt32(fallbackIndex)
    }

    /// 判定本次壁纸切换是否应当执行桌面夹层渐变动画
    private func shouldPerformCrossfade(
        targetStandardURL: URL,
        targetScalingMode: WallpaperScalingMode,
        targetOptions: [NSWorkspace.DesktopImageOptionKey: Any],
        style: WallpaperTransitionStyle,
        screenNumber: UInt32,
        on screen: NSScreen
    ) -> Bool {
        guard !isRunningTests else { return false }
        guard style != .none, style.durationSeconds > 0.05 else { return false }
        // 尊重 macOS 辅助功能「减弱动态效果」系统偏好
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }

        if let last = lastAppliedByScreen[screenNumber] {
            if last.standardizedFileURL == targetStandardURL && last.scalingMode == targetScalingMode {
                return false
            }
            return true
        }

        // 首次切换回退检查系统当前壁纸与缩放参数
        if isScreenDisplayingWallpaper(fileURL: targetStandardURL, on: screen) {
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

    /// 构建切换前旧画面与目标新画面的双层硬件降采样渲染规格
    private func prepareCrossfadeSpecs(
        targetFileURL: URL,
        targetScalingMode: WallpaperScalingMode,
        targetBackdropColor: NSColor,
        screenNumber: UInt32,
        on screen: NSScreen
    ) -> (oldSpec: BackdropRenderSpec, newSpec: BackdropRenderSpec)? {
        // 1. 解析旧画面：
        //    - 若上一轮夹层仍在屏幕上（高频连点或正在等待后台 WallpaperAgent 落盘），直接复用内存中的 activeTargetSpec 无缝接力；
        //    - 否则优先读取本进程准确记录的 lastAppliedByScreen（规避 WallpaperAgent 跨空间或延迟返回旧路径）；
        //    - 首次运行回退读取 NSWorkspace.shared.desktopImageURL。
        var resolvedOldSpec: BackdropRenderSpec? = nil
        if let activeState = transitionStates[screenNumber],
           activeState.window.isVisible,
           let inFlightSpec = activeState.activeTargetSpec {
            resolvedOldSpec = inFlightSpec
        } else if let last = lastAppliedByScreen[screenNumber],
                  let oldLoaded = Self.loadScreenSizedImage(from: last.standardizedFileURL, for: screen) {
            let (scaling, clip) = Self.nsScalingAndClipping(for: last.scalingMode)
            resolvedOldSpec = BackdropRenderSpec(
                cgImage: oldLoaded.cgImage,
                dpiPointScale: oldLoaded.dpiPointScale,
                scaling: scaling,
                allowClipping: clip,
                fillColor: last.backdropColor
            )
        } else if let currentURL = NSWorkspace.shared.desktopImageURL(for: screen),
                  let oldLoaded = Self.loadScreenSizedImage(from: currentURL, for: screen) {
            let opts = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            let rawScaling = (opts[.imageScaling] as? NSNumber)?.uintValue
                ?? NSImageScaling.scaleProportionallyUpOrDown.rawValue
            let scaling = NSImageScaling(rawValue: rawScaling) ?? .scaleProportionallyUpOrDown
            let allowClipping = (opts[.allowClipping] as? NSNumber)?.boolValue
                ?? (scaling == .scaleProportionallyUpOrDown)
            let fillColor = (opts[.fillColor] as? NSColor) ?? .black

            resolvedOldSpec = BackdropRenderSpec(
                cgImage: oldLoaded.cgImage,
                dpiPointScale: oldLoaded.dpiPointScale,
                scaling: scaling,
                allowClipping: allowClipping,
                fillColor: fillColor
            )
        }

        guard let oldSpec = resolvedOldSpec else { return nil }

        // 2. 解析新画面（使用 ImageIO 一步硬件降采样至显示器物理像素上限）
        guard let newLoaded = Self.loadScreenSizedImage(from: targetFileURL, for: screen) else {
            return nil
        }

        let (newScaling, newAllowClipping) = Self.nsScalingAndClipping(for: targetScalingMode)
        let newSpec = BackdropRenderSpec(
            cgImage: newLoaded.cgImage,
            dpiPointScale: newLoaded.dpiPointScale,
            scaling: newScaling,
            allowClipping: newAllowClipping,
            fillColor: targetBackdropColor
        )
        return (oldSpec, newSpec)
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

    /// 第 0 毫秒将双层夹层窗口铺设于桌面与桌面图标之间并立即启动 GPU Core Animation 交叉淡出
    private func presentAndStartCrossfade(
        oldSpec: BackdropRenderSpec,
        newSpec: BackdropRenderSpec,
        duration: TimeInterval,
        screenNumber: UInt32,
        on screen: NSScreen
    ) {
        let state: ScreenTransitionState
        if let existing = transitionStates[screenNumber] {
            state = existing
        } else {
            let created = ScreenTransitionState(screenFrame: screen.frame)
            transitionStates[screenNumber] = created
            state = created
        }

        state.activeTargetSpec = newSpec
        state.window.setFrame(screen.frame, display: false)
        // 若上一轮正在执行末尾窗口隐退动画，立即中断恢复完全不透明
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            state.window.animator().alphaValue = 1.0
        }
        state.window.alphaValue = 1.0

        state.backdropView.configureLayers(
            oldSpec: oldSpec,
            newSpec: newSpec,
            bounds: CGRect(origin: .zero, size: screen.frame.size),
            backingScale: screen.backingScaleFactor
        )
        state.window.orderFrontRegardless()
        CATransaction.flush()

        state.backdropView.startOldLayerFadeOut(duration: duration)
        let deadline = Date().addingTimeInterval(duration)
        if deadline > activeAnimationEndDeadline {
            activeAnimationEndDeadline = deadline
        }
    }

    /// 启动后台单通道串行合并工作者：将耗时的 NSWorkspace.setDesktopImageURL 隔离在后台线程，不卡主线程且自动合并高频连点
    private func ensureSystemSyncWorkerRunning() {
        guard !isSystemSyncWorkerRunning else { return }
        isSystemSyncWorkerRunning = true

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            while !self.pendingScreenOrder.isEmpty {
                let nextScreenNum = self.pendingScreenOrder.removeFirst()
                guard let job = self.pendingJobsByScreen.removeValue(forKey: nextScreenNum) else {
                    continue
                }
                let box = SystemWallpaperXPCBox(
                    url: job.effectiveURL,
                    screen: job.screen,
                    options: job.options
                )
                await Task.detached(priority: .utility) {
                    try? NSWorkspace.shared.setDesktopImageURL(box.url, for: box.screen, options: box.options)
                }.value
            }

            self.isSystemSyncWorkerRunning = false
            self.scheduleOverlayRecycleWhenSafe(settledGeneration: self.latestGlobalGeneration)
        }
    }

    /// 防回闪安全回收门控：必须等待前台渐变结束 + 所有后台 setDesktopImageURL 彻底排空 + 1.5s 底层渲染稳定期后，
    /// 才将夹层窗口柔和淡出并释放全部 CGImage 显存，彻底杜绝 WallpaperAgent 慢速响应期内撤窗闪回旧壁纸
    private func scheduleOverlayRecycleWhenSafe(settledGeneration: UInt64) {
        globalOverlayRecycleTask?.cancel()
        globalOverlayRecycleTask = Task { @MainActor [weak self] in
            guard let self = self else { return }

            let remainingAnim = self.activeAnimationEndDeadline.timeIntervalSinceNow
            if remainingAnim > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remainingAnim * 1_000_000_000))
            }
            guard !Task.isCancelled,
                  self.latestGlobalGeneration == settledGeneration,
                  !self.isSystemSyncWorkerRunning,
                  self.pendingJobsByScreen.isEmpty else { return }

            // 等待 macOS WallpaperImageExtension 完成底层 acquire -> Displaying image 桌面图层渲染
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled,
                  self.latestGlobalGeneration == settledGeneration,
                  !self.isSystemSyncWorkerRunning,
                  self.pendingJobsByScreen.isEmpty else { return }

            let visibleStates = self.transitionStates.values.filter { $0.window.isVisible }
            guard !visibleStates.isEmpty else { return }

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for st in visibleStates {
                    st.window.animator().alphaValue = 0.0
                }
            }, completionHandler: nil)

            try? await Task.sleep(nanoseconds: 240_000_000)
            guard !Task.isCancelled,
                  self.latestGlobalGeneration == settledGeneration,
                  !self.isSystemSyncWorkerRunning,
                  self.pendingJobsByScreen.isEmpty else { return }

            for st in self.transitionStates.values {
                st.window.orderOut(nil)
                st.window.alphaValue = 1.0
                st.backdropView.releaseLayerContents()
                st.activeTargetSpec = nil
            }
        }
    }

    private func pruneDisconnectedScreenOverlays() {
        let liveNumbers = Set(NSScreen.screens.enumerated().map { idx, sc in
            Self.extractScreenNumber(from: sc, fallbackIndex: idx)
        })
        let staleKeys = transitionStates.keys.filter { !liveNumbers.contains($0) }
        for key in staleKeys {
            lastAppliedByScreen.removeValue(forKey: key)
            pendingJobsByScreen.removeValue(forKey: key)
            if let removed = transitionStates.removeValue(forKey: key) {
                removed.window.orderOut(nil)
                removed.backdropView.releaseLayerContents()
                removed.window.close()
            }
        }
    }

    /// 按屏幕物理分辨率硬件一步降采样解码图像（遵循 CloudStorage SF_DATALESS 安全红线，严禁直接解码超大原图）
    private static func loadScreenSizedImage(
        from rawURL: URL,
        for screen: NSScreen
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

        let screenMaxPixel = Int(ceil(max(screen.frame.width, screen.frame.height) * max(1.0, screen.backingScaleFactor)))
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

// MARK: - 后台 XPC 传输盒、桌面夹层渲染规格与无边框穿透过渡窗口

private struct LastAppliedMetadata {
    let standardizedFileURL: URL
    let scalingMode: WallpaperScalingMode
    let backdropColor: NSColor
}

private struct PendingSystemWallpaperJob {
    let screenNumber: UInt32
    let screen: NSScreen
    let effectiveURL: URL
    let options: [NSWorkspace.DesktopImageOptionKey: Any]
    let generation: UInt64
}

private struct SystemWallpaperXPCBox: @unchecked Sendable {
    let url: URL
    let screen: NSScreen
    let options: [NSWorkspace.DesktopImageOptionKey: Any]
}

private struct BackdropRenderSpec {
    let cgImage: CGImage
    let dpiPointScale: CGFloat
    let scaling: NSImageScaling
    let allowClipping: Bool
    let fillColor: NSColor
}

@MainActor
private final class ScreenTransitionState {
    let window: NSWindow
    let backdropView: DesktopCrossfadeBackdropView
    var activeTargetSpec: BackdropRenderSpec?

    init(screenFrame: NSRect) {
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
        // 精准卡位在系统真实壁纸正上方、桌面文件图标 (.desktopIconWindow) 与所有应用窗口正下方
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        win.level = NSWindow.Level(rawValue: min(desktopLevel + 1, max(desktopLevel, iconLevel - 1)))
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        win.animationBehavior = .none
        win.contentView = view

        self.window = win
        self.backdropView = view
    }
}

@MainActor
private final class DesktopCrossfadeBackdropView: NSView {
    private let newContainerLayer = CALayer()
    private let newImageLayer = CALayer()
    private let oldContainerLayer = CALayer()
    private let oldImageLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        if let root = self.layer {
            newContainerLayer.masksToBounds = true
            newImageLayer.masksToBounds = true
            newContainerLayer.addSublayer(newImageLayer)

            oldContainerLayer.masksToBounds = true
            oldImageLayer.masksToBounds = true
            oldContainerLayer.addSublayer(oldImageLayer)

            root.addSublayer(newContainerLayer)
            root.addSublayer(oldContainerLayer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configureLayers(
        oldSpec: BackdropRenderSpec,
        newSpec: BackdropRenderSpec,
        bounds: CGRect,
        backingScale: CGFloat
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        self.frame = bounds
        oldContainerLayer.removeAllAnimations()
        newContainerLayer.removeAllAnimations()

        applySpec(newSpec, toContainer: newContainerLayer, imageLayer: newImageLayer, bounds: bounds, backingScale: backingScale)
        newContainerLayer.opacity = 1.0

        applySpec(oldSpec, toContainer: oldContainerLayer, imageLayer: oldImageLayer, bounds: bounds, backingScale: backingScale)
        oldContainerLayer.opacity = 1.0

        CATransaction.commit()
    }

    func startOldLayerFadeOut(duration: TimeInterval) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        oldContainerLayer.opacity = 0.0
        CATransaction.commit()

        oldContainerLayer.add(fade, forKey: "crossfadeOpacity")
    }

    func releaseLayerContents() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        oldContainerLayer.removeAllAnimations()
        newContainerLayer.removeAllAnimations()
        oldImageLayer.contents = nil
        newImageLayer.contents = nil
        oldContainerLayer.opacity = 0.0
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
