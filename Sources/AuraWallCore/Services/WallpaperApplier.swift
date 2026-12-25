import Foundation
import AppKit
import QuartzCore
import ImageIO

// MARK: - macOS 原生多显示器壁纸渲染器（含桌面夹层零闪烁交叉渐变引擎）

@MainActor
public final class WallpaperApplier {
    public static let shared = WallpaperApplier()

    /// 全局壁纸切换渐变过渡档位（由 AppCoordinator 偏好设置实时同步，默认 0.45 秒柔和渐变）
    public var transitionStyle: WallpaperTransitionStyle = .smooth

    /// 是否处于单元测试环境（测试运行期间自动跳过真实全屏过渡窗口弹出，避免干扰宿主桌面）
    private let isRunningTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
    }()

    /// 各显示器对应的桌面夹层过渡状态（Key: NSScreenNumber，动画结束后自动隐藏并释放全部纹理显存）
    private var transitionStates: [UInt32: ScreenTransitionState] = [:]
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

    /// 为单个 NSScreen 设置桌面壁纸（支持充满裁剪 / 完整适应+主色调氛围留白 / 居中，以及桌面夹层平滑交叉渐变）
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

        let baseColor = NSColor(hexString: primaryHex) ?? NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1.0)
        let backdropColor = baseColor.ambientBackdropColor(preferDark: preferDarkBackdrop)
        let options = Self.buildDesktopImageOptions(scalingMode: scalingMode, backdropColor: backdropColor)

        let effectiveStyle = overrideTransition ?? transitionStyle
        let shouldAnimate = shouldPerformCrossfade(
            targetFileURL: fileURL,
            targetOptions: options,
            style: effectiveStyle,
            on: screen
        )

        // 若启用渐变，在替换底层系统壁纸前先捕获当前旧桌面视觉规格与目标新桌面规格
        var preparedCrossfade: (oldSpec: BackdropRenderSpec, newSpec: BackdropRenderSpec)? = nil
        if shouldAnimate {
            preparedCrossfade = prepareCrossfadeSpecs(
                targetFileURL: fileURL,
                targetScalingMode: scalingMode,
                targetBackdropColor: backdropColor,
                on: screen
            )
        }

        // 若有可用双层规格，先将夹层窗口无感贴合在系统壁纸正上方、桌面图标正下方，遮蔽底层解码跳变
        if let specs = preparedCrossfade {
            presentOverlayBeforeSwitch(oldSpec: specs.oldSpec, newSpec: specs.newSpec, on: screen)
        }

        let effectiveURL = resolveRefreshableURLIfNeeded(for: fileURL, screen: screen)

        do {
            try NSWorkspace.shared.setDesktopImageURL(effectiveURL, for: screen, options: options)
            if preparedCrossfade != nil {
                animateOverlayCrossfadeAndRecycle(duration: effectiveStyle.durationSeconds, on: screen)
            }
            return true
        } catch {
            if preparedCrossfade != nil {
                teardownOverlayImmediately(on: screen)
            }
            return false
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

    // MARK: - 软链接防缓存与桌面夹层交叉渐变实现

    /// 规避 macOS Dock 缓存：当用户对当前正在显示的同一张图片切换缩放模式（如从充满切换为适应留白）时，
    /// 通过轻量软链接别名确保系统立即刷新渲染参数
    private func resolveRefreshableURLIfNeeded(for fileURL: URL, screen: NSScreen) -> URL {
        guard isScreenDisplayingWallpaper(fileURL: fileURL, on: screen) else {
            return fileURL
        }

        let aliasDir = StorageService.shared.appSupportDirectory.appendingPathComponent("ActiveLinks", isDirectory: true)
        try? FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)

        // 清理旧软链接
        if let oldFiles = try? FileManager.default.contentsOfDirectory(at: aliasDir, includingPropertiesForKeys: nil) {
            for old in oldFiles {
                try? FileManager.default.removeItem(at: old)
            }
        }

        let ext = fileURL.pathExtension.isEmpty ? "jpg" : fileURL.pathExtension
        let aliasURL = aliasDir.appendingPathComponent("refresh_\(Int(Date().timeIntervalSince1970 * 1000)).\(ext)")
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
        targetFileURL: URL,
        targetOptions: [NSWorkspace.DesktopImageOptionKey: Any],
        style: WallpaperTransitionStyle,
        on screen: NSScreen
    ) -> Bool {
        guard !isRunningTests else { return false }
        guard style != .none, style.durationSeconds > 0.05 else { return false }
        // 尊重 macOS 辅助功能「减弱动态效果」系统偏好
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }

        // 若目标图片与当前屏幕正在显示的图片完全相同，且缩放裁剪参数也一致，则画面无变化，跳过冗余过渡
        if isScreenDisplayingWallpaper(fileURL: targetFileURL, on: screen) {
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
        on screen: NSScreen
    ) -> (oldSpec: BackdropRenderSpec, newSpec: BackdropRenderSpec)? {
        let screenNum = Self.extractScreenNumber(from: screen)

        // 1. 解析旧画面：若上一轮过渡动画尚未结束（用户高频连续点击切图），直接复用上一轮的目标画面接力，杜绝跳帧
        var resolvedOldSpec: BackdropRenderSpec? = nil
        if let activeState = transitionStates[screenNum],
           activeState.window.isVisible,
           let inFlightSpec = activeState.activeTargetSpec {
            resolvedOldSpec = inFlightSpec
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

        // 2. 解析新画面（同样使用 ImageIO 一步硬件降采样至显示器物理像素上限）
        guard let newLoaded = Self.loadScreenSizedImage(from: targetFileURL, for: screen) else {
            return nil
        }

        let newScaling: NSImageScaling
        let newAllowClipping: Bool
        switch targetScalingMode {
        case .fill:
            newScaling = .scaleProportionallyUpOrDown
            newAllowClipping = true
        case .fitWithDominantColor:
            newScaling = .scaleProportionallyUpOrDown
            newAllowClipping = false
        case .center:
            newScaling = .scaleNone
            newAllowClipping = false
        }

        let newSpec = BackdropRenderSpec(
            cgImage: newLoaded.cgImage,
            dpiPointScale: newLoaded.dpiPointScale,
            scaling: newScaling,
            allowClipping: newAllowClipping,
            fillColor: targetBackdropColor
        )
        return (oldSpec, newSpec)
    }

    /// 在系统替换壁纸前将双层夹层窗口静态铺设于桌面与桌面图标之间
    private func presentOverlayBeforeSwitch(
        oldSpec: BackdropRenderSpec,
        newSpec: BackdropRenderSpec,
        on screen: NSScreen
    ) {
        let screenNum = Self.extractScreenNumber(from: screen)
        let state: ScreenTransitionState
        if let existing = transitionStates[screenNum] {
            existing.cleanupTask?.cancel()
            existing.cleanupTask = nil
            state = existing
        } else {
            let created = ScreenTransitionState(screenFrame: screen.frame)
            transitionStates[screenNum] = created
            state = created
        }

        state.activeTargetSpec = newSpec
        state.window.setFrame(screen.frame, display: false)
        state.backdropView.configureLayers(
            oldSpec: oldSpec,
            newSpec: newSpec,
            bounds: CGRect(origin: .zero, size: screen.frame.size),
            backingScale: screen.backingScaleFactor
        )
        state.window.alphaValue = 1.0
        state.window.orderFrontRegardless()
        CATransaction.flush()
    }

    /// 执行 GPU Core Animation 交叉淡出并在底层壁纸稳定就位后彻底清空纹理显存
    private func animateOverlayCrossfadeAndRecycle(duration: TimeInterval, on screen: NSScreen) {
        let screenNum = Self.extractScreenNumber(from: screen)
        guard let state = transitionStates[screenNum] else { return }

        state.backdropView.startOldLayerFadeOut(duration: duration)

        // 预留 120ms 收尾缓冲确保 macOS WallpaperAgent 已完成底层高清原图合成，随后隐藏夹层并释放 CGImage
        let holdNanoseconds = UInt64(max(0.1, duration + 0.12) * 1_000_000_000)
        state.cleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: holdNanoseconds)
            guard !Task.isCancelled, let self = self else { return }
            guard let active = self.transitionStates[screenNum] else { return }
            active.window.orderOut(nil)
            active.backdropView.releaseLayerContents()
            active.activeTargetSpec = nil
            active.cleanupTask = nil
        }
    }

    private func teardownOverlayImmediately(on screen: NSScreen) {
        let screenNum = Self.extractScreenNumber(from: screen)
        guard let state = transitionStates[screenNum] else { return }
        state.cleanupTask?.cancel()
        state.cleanupTask = nil
        state.window.orderOut(nil)
        state.backdropView.releaseLayerContents()
        state.activeTargetSpec = nil
    }

    private func pruneDisconnectedScreenOverlays() {
        let liveNumbers = Set(NSScreen.screens.enumerated().map { idx, sc in
            Self.extractScreenNumber(from: sc, fallbackIndex: idx)
        })
        let staleKeys = transitionStates.keys.filter { !liveNumbers.contains($0) }
        for key in staleKeys {
            if let removed = transitionStates.removeValue(forKey: key) {
                removed.cleanupTask?.cancel()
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

// MARK: - 桌面夹层渲染规格与无边框穿透过渡窗口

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
    var cleanupTask: Task<Void, Never>?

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
