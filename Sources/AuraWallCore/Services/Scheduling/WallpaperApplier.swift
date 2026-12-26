import Foundation
import AppKit
import QuartzCore
import ImageIO

// MARK: - macOS 原生多显示器壁纸渲染器（kCGDesktopWindowLevel 静态单层常驻托底 · GPU 丝滑渐变 · 2.8s 防抖系统同步引擎）

@MainActor
public final class WallpaperApplier {
    public static let shared = WallpaperApplier()

    /// 全局壁纸切换渐变过渡档位（由 AppCoordinator 偏好设置实时同步，默认 0.45 秒柔和渐变）
    public var transitionStyle: WallpaperTransitionStyle = .smooth

    /// 向 macOS WallpaperAgent 提交底层壁纸的防抖静默等待秒数（杜绝高频切图塞爆 WallpaperAgent 4.8s/张的慢队列）
    public static let systemSyncDebounceSeconds: TimeInterval = 2.8

    /// 是否处于单元测试环境（测试运行期间跳过真实全屏桌面层窗口与宿主系统桌面篡改，避免污染宿主桌面）
    private let isRunningTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
    }()

    /// 各显示器最近一次已请求应用的目标壁纸轻量元数据
    private var lastAppliedByScreen: [UInt32: LastAppliedMetadata] = [:]
    /// 各显示器对应的原生桌面层窗口状态（Key: NSScreenNumber，动画完毕立即释放旧图，仅保留当前单层静态 CALayer 零闪烁托底）
    private var transitionStates: [UInt32: ScreenTransitionState] = [:]

    /// 待防抖稳定后同步至 NSWorkspace（用于更新锁屏与调度中心顶部缩略图）的每块显示器最终作业
    private var pendingJobsByScreen: [UInt32: PendingSystemWallpaperJob] = [:]
    private var pendingScreenOrder: [UInt32] = []
    private var debouncedSystemSyncTask: Task<Void, Never>?
    private var isSystemSyncWorkerRunning: Bool = false
    private var screenParamsObserver: NSObjectProtocol?

    /// 当前是否有处于显示状态的 AuraWall 原生桌面托底层
    public var hasActiveDesktopOverlays: Bool {
        transitionStates.values.contains { $0.window.isVisible }
    }

    private init() {
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleScreenParametersChanged()
            }
        }
    }

    /// 为单个 NSScreen 设置桌面壁纸：
    /// 1. 第 0 毫秒在 kCGDesktopWindowLevel 原生桌面层启动 GPU 柔和渐变并常驻单层静态托底（彻底零回闪、免疫系统自带文件夹轮播冲突）；
    /// 2. 后台采用 2.8 秒防抖节流，仅在用户停手稳定后向 macOS WallpaperAgent 发送最终定格的唯一一张壁纸（杜绝系统队列积压每隔数秒自动跳图）。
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

        let effectiveStyle = overrideTransition ?? transitionStyle
        let shouldAnimate = shouldPerformCrossfade(
            targetStandardURL: targetStandard,
            targetScalingMode: scalingMode,
            targetOptions: options,
            style: effectiveStyle,
            screenNumber: screenNum,
            on: screen
        )
        let duration = shouldAnimate ? effectiveStyle.durationSeconds : 0

        // 1. 第 0 毫秒更新原生桌面层窗口：播放柔和交叉渐变（动画结束立即清空旧图纹理），随后保持单层静态 CALayer 零开销托底
        if let newLoaded = Self.loadScreenSizedImage(from: targetStandard, for: screen) {
            let (newScaling, newClip) = Self.nsScalingAndClipping(for: scalingMode)
            let newSpec = BackdropRenderSpec(
                cgImage: newLoaded.cgImage,
                dpiPointScale: newLoaded.dpiPointScale,
                scaling: newScaling,
                allowClipping: newClip,
                fillColor: backdropColor
            )
            let oldSpec: BackdropRenderSpec? = duration > 0
                ? resolveOldBackdropSpec(screenNumber: screenNum, on: screen)
                : nil

            presentDesktopLayer(
                oldSpec: oldSpec,
                newSpec: newSpec,
                duration: duration,
                screenNumber: screenNum,
                on: screen
            )
        }

        // 2. 计算刷新 URL（仅当同一张图变更缩放模式时生成滚动保留软链接）并记录当前屏幕最新目标元数据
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

        // 3. 写入防抖最新槽位并重置 2.8s 防抖计时器：高频切换期间绝不向 WallpaperAgent 发送中间请求
        let job = PendingSystemWallpaperJob(
            screenNumber: screenNum,
            screen: screen,
            effectiveURL: effectiveURL,
            options: options
        )
        if pendingJobsByScreen[screenNum] == nil {
            pendingScreenOrder.append(screenNum)
        }
        pendingJobsByScreen[screenNum] = job
        scheduleDebouncedSystemSync()

        return true
    }

    /// 柔和淡出并释放所有 AuraWall 原生桌面托底层（供用户希望临时交还给 macOS 系统原生动态视频壁纸时调用）
    public func releaseDesktopOverlays() {
        debouncedSystemSyncTask?.cancel()
        debouncedSystemSyncTask = nil
        pendingJobsByScreen.removeAll()
        pendingScreenOrder.removeAll()

        let visibleStates = transitionStates.values.filter { $0.window.isVisible }
        guard !visibleStates.isEmpty else {
            for st in transitionStates.values {
                st.oldLayerReleaseTask?.cancel()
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
            guard let self = self else { return }
            for st in self.transitionStates.values {
                st.oldLayerReleaseTask?.cancel()
                st.oldLayerReleaseTask = nil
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

    /// 解析切换前用于交叉淡出的旧画面渲染规格
    private func resolveOldBackdropSpec(
        screenNumber: UInt32,
        on screen: NSScreen
    ) -> BackdropRenderSpec? {
        if let activeState = transitionStates[screenNumber],
           activeState.window.isVisible,
           let inFlightSpec = activeState.activeTargetSpec {
            return inFlightSpec
        }
        if let last = lastAppliedByScreen[screenNumber],
           let oldLoaded = Self.loadScreenSizedImage(from: last.standardizedFileURL, for: screen) {
            let (scaling, clip) = Self.nsScalingAndClipping(for: last.scalingMode)
            return BackdropRenderSpec(
                cgImage: oldLoaded.cgImage,
                dpiPointScale: oldLoaded.dpiPointScale,
                scaling: scaling,
                allowClipping: clip,
                fillColor: last.backdropColor
            )
        }
        if let currentURL = NSWorkspace.shared.desktopImageURL(for: screen),
           let oldLoaded = Self.loadScreenSizedImage(from: currentURL, for: screen) {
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

    /// 第 0 毫秒在 kCGDesktopWindowLevel 原生桌面层呈现新壁纸（支持交叉渐变，动画完毕立即释放旧图显存并保持单层静态常驻托底）
    private func presentDesktopLayer(
        oldSpec: BackdropRenderSpec?,
        newSpec: BackdropRenderSpec,
        duration: TimeInterval,
        screenNumber: UInt32,
        on screen: NSScreen
    ) {
        let state: ScreenTransitionState
        if let existing = transitionStates[screenNumber] {
            existing.oldLayerReleaseTask?.cancel()
            existing.oldLayerReleaseTask = nil
            state = existing
        } else {
            let created = ScreenTransitionState(screenFrame: screen.frame)
            transitionStates[screenNumber] = created
            state = created
        }

        let wasVisible = state.window.isVisible
        state.activeTargetSpec = newSpec
        state.window.setFrame(screen.frame, display: false)
        let localBounds = CGRect(origin: .zero, size: screen.frame.size)

        if let validOldSpec = oldSpec, duration > 0.05 {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0
                state.window.animator().alphaValue = 1.0
            }, completionHandler: nil)
            state.window.alphaValue = 1.0

            state.backdropView.configureLayers(
                oldSpec: validOldSpec,
                newSpec: newSpec,
                bounds: localBounds,
                backingScale: screen.backingScaleFactor
            )
            state.window.orderFrontRegardless()
            CATransaction.flush()

            state.backdropView.startOldLayerFadeOut(duration: duration)

            // 交叉淡出完成后立即释放旧图 CGImage 纹理，仅保留当前新图单层静态 CALayer（零动画循环、0% 常驻 CPU）
            let releaseDelayNs = UInt64((duration + 0.08) * 1_000_000_000)
            state.oldLayerReleaseTask = Task { @MainActor [weak state] in
                try? await Task.sleep(nanoseconds: releaseDelayNs)
                guard !Task.isCancelled, let state = state else { return }
                state.backdropView.clearOldLayerContents()
                state.oldLayerReleaseTask = nil
            }
        } else if duration > 0.05 && !wasVisible {
            // 首次从系统动态视频壁纸切入（无可读静态旧图）时，令新桌面层从透明柔和淡入至完全覆盖
            state.backdropView.configureSingleStaticLayer(
                newSpec: newSpec,
                bounds: localBounds,
                backingScale: screen.backingScaleFactor
            )
            state.window.alphaValue = 0.0
            state.window.orderFrontRegardless()
            CATransaction.flush()

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                state.window.animator().alphaValue = 1.0
            }, completionHandler: nil)
        } else {
            // 无动画立即切换或同图静默刷新
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0
                state.window.animator().alphaValue = 1.0
            }, completionHandler: nil)
            state.window.alphaValue = 1.0
            state.backdropView.configureSingleStaticLayer(
                newSpec: newSpec,
                bounds: localBounds,
                backingScale: screen.backingScaleFactor
            )
            state.window.orderFrontRegardless()
            CATransaction.flush()
        }
    }

    /// 2.8 秒防抖系统同步：高频点击切图期间绝不触发 NSWorkspace XPC，仅在用户停手稳定后发送唯一一次最终壁纸更新锁屏与调度中心缩略图
    private func scheduleDebouncedSystemSync() {
        debouncedSystemSyncTask?.cancel()
        let debounceNs = UInt64(Self.systemSyncDebounceSeconds * 1_000_000_000)
        debouncedSystemSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, let self = self else { return }
            self.flushPendingSystemSyncJobs()
        }
    }

    private func flushPendingSystemSyncJobs() {
        guard !isSystemSyncWorkerRunning, !pendingScreenOrder.isEmpty else { return }
        isSystemSyncWorkerRunning = true

        // 原子提取当前批次作业，防止在后台发送的数毫秒内新增的点击请求被绕过 2.8s 防抖提前发出
        let batchOrder = pendingScreenOrder
        pendingScreenOrder.removeAll()
        var batchBoxes: [SystemWallpaperXPCBox] = []
        for num in batchOrder {
            if let job = pendingJobsByScreen.removeValue(forKey: num) {
                batchBoxes.append(SystemWallpaperXPCBox(
                    url: job.effectiveURL,
                    screen: job.screen,
                    options: job.options
                ))
            }
        }

        Task { @MainActor [weak self] in
            for box in batchBoxes {
                await Task.detached(priority: .utility) {
                    try? NSWorkspace.shared.setDesktopImageURL(box.url, for: box.screen, options: box.options)
                }.value
            }
            guard let self = self else { return }
            self.isSystemSyncWorkerRunning = false
            // 若在 WallpaperAgent 执行同步期间又产生了新的待同步屏幕作业，自动衔接续刷
            if !self.pendingScreenOrder.isEmpty {
                self.scheduleDebouncedSystemSync()
            }
        }
    }

    /// 显示器插拔或分辨率缩放变更时：清理离线屏幕窗口，并实时对齐所有在线屏幕托底层边界
    private func handleScreenParametersChanged() {
        var liveScreensByNum: [UInt32: NSScreen] = [:]
        for (idx, sc) in NSScreen.screens.enumerated() {
            let num = Self.extractScreenNumber(from: sc, fallbackIndex: idx)
            liveScreensByNum[num] = sc
        }

        let staleKeys = transitionStates.keys.filter { liveScreensByNum[$0] == nil }
        for key in staleKeys {
            lastAppliedByScreen.removeValue(forKey: key)
            pendingJobsByScreen.removeValue(forKey: key)
            if let removed = transitionStates.removeValue(forKey: key) {
                removed.oldLayerReleaseTask?.cancel()
                removed.window.orderOut(nil)
                removed.backdropView.releaseLayerContents()
                removed.window.close()
            }
        }

        for (num, screen) in liveScreensByNum {
            guard let state = transitionStates[num], state.window.isVisible else { continue }
            state.window.setFrame(screen.frame, display: true)
            if let spec = state.activeTargetSpec {
                state.backdropView.configureSingleStaticLayer(
                    newSpec: spec,
                    bounds: CGRect(origin: .zero, size: screen.frame.size),
                    backingScale: screen.backingScaleFactor
                )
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
    var oldLayerReleaseTask: Task<Void, Never>?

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
        // 精准定位于 macOS 官方桌面壁纸层 kCGDesktopWindowLevel (-2147483623)：
        // 紧贴在系统 WindowManager Wallpaper (-2147483624) 之上 1 层，位于 Finder 桌面文件图标 (-2147483603) 之下 20 层及桌面小组件/应用窗口之下
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        win.level = NSWindow.Level(rawValue: min(desktopLevel, iconLevel - 1))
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

    func configureSingleStaticLayer(
        newSpec: BackdropRenderSpec,
        bounds: CGRect,
        backingScale: CGFloat
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        self.frame = bounds
        oldContainerLayer.removeAllAnimations()
        newContainerLayer.removeAllAnimations()
        oldImageLayer.contents = nil
        oldContainerLayer.opacity = 0.0

        applySpec(newSpec, toContainer: newContainerLayer, imageLayer: newImageLayer, bounds: bounds, backingScale: backingScale)
        newContainerLayer.opacity = 1.0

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

    func clearOldLayerContents() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        oldContainerLayer.removeAllAnimations()
        oldImageLayer.contents = nil
        oldContainerLayer.opacity = 0.0
        CATransaction.commit()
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
