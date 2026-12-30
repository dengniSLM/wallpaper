import SwiftUI
import AppKit

// MARK: - 智能视觉焦点防露白填充布局（单次同步数学布局，零 GeometryReader 二次刷新开销）

public struct FocalPointFillLayout: Layout {
    public let imageSize: CGSize
    public let focalPoint: CGPoint

    public init(imageSize: CGSize, focalPoint: CGPoint) {
        self.imageSize = imageSize
        self.focalPoint = focalPoint
    }

    /// 纯函数：计算将图像以 `.fill` 填满目标容器框并使归一化焦点 `(0...1)` 尽量对齐容器中心时的防露白放置矩形
    public static func computeClampedPlacement(
        boxSize: CGSize,
        imageSize: CGSize,
        focalPoint: CGPoint
    ) -> CGRect {
        let boxW = max(1.0, boxSize.width)
        let boxH = max(1.0, boxSize.height)
        let imgW = max(1.0, imageSize.width)
        let imgH = max(1.0, imageSize.height)

        let scale = max(boxW / imgW, boxH / imgH)
        let renderW = imgW * scale
        let renderH = imgH * scale

        let fx = min(1.0, max(0.0, focalPoint.x))
        let fy = min(1.0, max(0.0, focalPoint.y))

        let idealX = boxW * 0.5 - fx * renderW
        let idealY = boxH * 0.5 - fy * renderH

        let clampedX = min(0.0, max(boxW - renderW, idealX))
        let clampedY = min(0.0, max(boxH - renderH, idealY))

        return CGRect(x: clampedX, y: clampedY, width: renderW, height: renderH)
    }

    /// 对偶纯函数：给定全图 `.fit` 显示矩形与目标卡片宽高比，反推列表横屏卡片实际可见的取景亮窗矩形（供检视栏微调遮罩 1:1 可视化）
    public static func computeVisibleCropWindowInFitRect(
        fitRect: CGRect,
        targetCardAspect: CGFloat,
        focalPoint: CGPoint
    ) -> CGRect {
        guard fitRect.width > 2, fitRect.height > 2, targetCardAspect > 0.05 else {
            return fitRect
        }
        let imgAspect = fitRect.width / fitRect.height
        let fx = min(1.0, max(0.0, focalPoint.x))
        let fy = min(1.0, max(0.0, focalPoint.y))

        if imgAspect < targetCardAspect {
            // 图比卡片更高（如竖图在横卡中）：宽度占满，高度截取窗口上下滑动
            let winW = fitRect.width
            let winH = min(fitRect.height, fitRect.width / targetCardAspect)
            let idealY = fy * fitRect.height - winH * 0.5
            let clampedY = min(fitRect.height - winH, max(0.0, idealY))
            return CGRect(x: fitRect.minX, y: fitRect.minY + clampedY, width: winW, height: winH)
        } else {
            // 图比卡片更宽（如 21:9 超宽图在窄卡中）：高度占满，宽度截取窗口左右滑动
            let winH = fitRect.height
            let winW = min(fitRect.width, fitRect.height * targetCardAspect)
            let idealX = fx * fitRect.width - winW * 0.5
            let clampedX = min(fitRect.width - winW, max(0.0, idealX))
            return CGRect(x: fitRect.minX + clampedX, y: fitRect.minY, width: winW, height: winH)
        }
    }

    public func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let fallbackW = max(1.0, imageSize.width)
        let fallbackH = max(1.0, imageSize.height)
        return CGSize(
            width: proposal.width ?? fallbackW,
            height: proposal.height ?? fallbackH
        )
    }

    public func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        guard bounds.width > 1, bounds.height > 1 else {
            subview.place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: max(0, bounds.width), height: max(0, bounds.height))
            )
            return
        }
        let placement = Self.computeClampedPlacement(
            boxSize: bounds.size,
            imageSize: imageSize,
            focalPoint: focalPoint
        )
        subview.place(
            at: CGPoint(x: bounds.minX + placement.minX, y: bounds.minY + placement.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: placement.width, height: placement.height)
        )
    }
}

// MARK: - 异步硬件降采样缩略图视图（滚动自动取消 + 智能视觉焦点对齐 + 主色氛围骨架屏）

public struct AsyncThumbnailView: View {
    public let fileURL: URL
    public let fileHash: String
    public let primaryHex: String
    public let tier: ThumbnailCache.Tier
    public var contentMode: ContentMode = .fill
    public var focalPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)

    @State private var loadedCacheKey: String = ""
    @State private var loadedImage: NSImage? = nil

    public init(
        fileURL: URL,
        fileHash: String,
        primaryHex: String,
        tier: ThumbnailCache.Tier = .grid,
        contentMode: ContentMode = .fill,
        focalPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
    ) {
        self.fileURL = fileURL
        self.fileHash = fileHash
        self.primaryHex = primaryHex
        self.tier = tier
        self.contentMode = contentMode
        self.focalPoint = focalPoint
    }

    public var body: some View {
        let currentKey = "\(fileHash)_\(tier.rawValue)"
        let stateHit = (loadedCacheKey == currentKey) ? loadedImage : nil
        let memCached = stateHit ?? ThumbnailCache.shared.cachedInMemory(fileHash: fileHash, tier: tier)

        Group {
            if let img = memCached {
                if contentMode == .fill {
                    FocalPointFillLayout(imageSize: img.size, focalPoint: focalPoint) {
                        Image(nsImage: img)
                            .resizable()
                            .interpolation(tier == .grid ? .medium : .high)
                    }
                    .background(Color(hex: primaryHex).opacity(0.24))
                } else {
                    // 命中预光栅化缩略图时单层纹理直出，省去底层双色渐变与图标合成开销
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(tier == .grid ? .medium : .high)
                        .aspectRatio(contentMode: contentMode)
                        .background(Color(hex: primaryHex).opacity(0.24))
                }
            } else {
                BreathingTintPlaceholderView(
                    primaryHex: primaryHex,
                    systemIcon: "photo",
                    iconSize: 18
                )
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .task(id: currentKey) {
            if ThumbnailCache.shared.cachedInMemory(fileHash: fileHash, tier: tier) != nil {
                if loadedImage != nil && loadedCacheKey != currentKey {
                    loadedImage = nil
                    loadedCacheKey = ""
                }
                return
            }
            let result = await ThumbnailCache.shared.thumbnail(for: fileURL, fileHash: fileHash, tier: tier)
            if !Task.isCancelled, let result {
                loadedCacheKey = currentKey
                loadedImage = result
            }
        }
    }
}

// MARK: - 零跨窗口回读（Zero CABackdropLayer）高刷合成不透明分层表面色体系

public enum AuraWallSurfaceColors {
    /// 主画廊与内容主画布底色（100% 不透明，杜绝 WindowServer 跨窗口桌面帧缓冲回读；深色采用黑曜深空色阶提升壁纸通透度）
    public static let nsCanvasBackground = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.108, green: 0.114, blue: 0.133, alpha: 1.0)
            : NSColor(srgbRed: 0.961, green: 0.965, blue: 0.976, alpha: 1.0)
    }

    /// 左侧分类导航边栏底色（100% 不透明；深色采用最沉稳冷曜黑底座，衬托顶部品牌徽标与亮色选中胶囊）
    public static let nsSidebarBackground = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.078, green: 0.084, blue: 0.100, alpha: 1.0)
            : NSColor(srgbRed: 0.929, green: 0.935, blue: 0.953, alpha: 1.0)
    }

    /// 右侧详情检视栏底色（100% 不透明；深色介于侧边栏与主画布之间，形成「暗边栏 → 亮展厅 → 暗检视器」聚光层次）
    public static let nsInspectorBackground = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.090, green: 0.096, blue: 0.114, alpha: 1.0)
            : NSColor(srgbRed: 0.941, green: 0.947, blue: 0.963, alpha: 1.0)
    }

    /// 顶部筛选栏与弹窗头尾工具栏底色（100% 不透明；深色较主画布微抬升一级）
    public static let nsToolbarBackground = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.125, green: 0.132, blue: 0.154, alpha: 1.0)
            : NSColor(srgbRed: 0.976, green: 0.980, blue: 0.988, alpha: 1.0)
    }

    /// 浮层信息卡片表面色（100% 不透明，替代触发 .behindWindow 高斯模糊回读的 .regularMaterial；深色拉开 +5% 明度差清脆浮起）
    public static let nsElevatedCardBackground = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.158, green: 0.167, blue: 0.194, alpha: 1.0)
            : NSColor(srgbRed: 1.000, green: 1.000, blue: 1.000, alpha: 1.0)
    }

    public static var canvasBackground: Color { Color(nsColor: nsCanvasBackground) }
    public static var sidebarBackground: Color { Color(nsColor: nsSidebarBackground) }
    public static var inspectorBackground: Color { Color(nsColor: nsInspectorBackground) }
    public static var toolbarBackground: Color { Color(nsColor: nsToolbarBackground) }
    public static var elevatedCardBackground: Color { Color(nsColor: nsElevatedCardBackground) }
}

/// 宿主窗口 120Hz/144Hz 高刷拖拽合成与界面外观主题同步器（直接通过 AppKit `NSWindow.appearance` 驱动 SwiftUI `colorScheme`，彻底规避 macOS `.preferredColorScheme(nil)` 退回跟随系统时的视图树状态残留）
public struct HighRefreshWindowConfigurator: NSViewRepresentable {
    public var appearanceMode: AppAppearanceMode
    public var isRuntimeManaged: Bool
    public var syncCanvasBackground: Bool

    public init(
        appearanceMode: AppAppearanceMode = .system,
        isRuntimeManaged: Bool = true,
        syncCanvasBackground: Bool = true
    ) {
        self.appearanceMode = appearanceMode
        self.isRuntimeManaged = isRuntimeManaged
        self.syncCanvasBackground = syncCanvasBackground
    }

    public func makeNSView(context: Context) -> NSView {
        let view = WindowTuningProbeView()
        view.appearanceMode = appearanceMode
        view.isRuntimeManaged = isRuntimeManaged
        view.syncCanvasBackground = syncCanvasBackground
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let probe = nsView as? WindowTuningProbeView {
            probe.appearanceMode = appearanceMode
            probe.isRuntimeManaged = isRuntimeManaged
            probe.syncCanvasBackground = syncCanvasBackground
            probe.applyWindowOptimizations()
        }
    }

    private final class WindowTuningProbeView: NSView {
        var appearanceMode: AppAppearanceMode = .system
        var isRuntimeManaged: Bool = true
        var syncCanvasBackground: Bool = true
        private var didOverrideWindowAppearance: Bool = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowOptimizations()
        }

        func applyWindowOptimizations() {
            guard let window = self.window else { return }
            var appearanceChanged = false
            if let explicitAppearance = appearanceMode.resolvedNSAppearance {
                if window.appearance?.name != explicitAppearance.name {
                    window.appearance = explicitAppearance
                    appearanceChanged = true
                }
                didOverrideWindowAppearance = true
            } else if isRuntimeManaged || didOverrideWindowAppearance {
                if window.appearance != nil {
                    window.appearance = nil
                    appearanceChanged = true
                }
                didOverrideWindowAppearance = false
            }

            if syncCanvasBackground {
                if window.backgroundColor != AuraWallSurfaceColors.nsCanvasBackground {
                    window.backgroundColor = AuraWallSurfaceColors.nsCanvasBackground
                }
                window.contentView?.layerContentsRedrawPolicy = .onSetNeedsDisplay
            }
            if appearanceChanged {
                window.contentView?.needsDisplay = true
            }
        }
    }
}

// MARK: - 统一丝滑弹性动效曲线规范

public enum AuraWallAnimation {
    /// 画廊筛选、排序、比例变形与列表卡片重排的主弹簧曲线（与尺寸比例胶囊黄金手感同频，舒展顺滑且无过冲抖动）
    public static let galleryFilter = Animation.spring(response: 0.34, dampingFraction: 0.84)

    /// 胶囊按钮、动态筛选标签与数值徽章的微交互过渡曲线
    public static let pillMicro = Animation.spring(response: 0.24, dampingFraction: 0.82)

    /// 悬停与按压瞬态微反馈曲线
    public static let hoverQuick = Animation.easeOut(duration: 0.14)

    /// 壁纸删除阶段一：卡片原位向内微缩、柔和雾化与灵境消融遮罩曲线
    public static let cardDissolveOut = Animation.spring(response: 0.22, dampingFraction: 0.86)

    /// 壁纸删除阶段二：卡片移除后相邻网格卡片流体弹性滑移补位曲线
    public static let cardDeletionReflow = Animation.spring(response: 0.38, dampingFraction: 0.84)

    /// 壁纸撤回恢复：网格平滑让位与原卡片灵境重聚归位曲线
    public static let cardRestoreSpring = Animation.spring(response: 0.42, dampingFraction: 0.80)
}

/// 胶囊筛选按钮细腻按压微回弹样式（仅作用于视觉渲染变换矩阵，不影响流式布局测量）
public struct PressablePillButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

// MARK: - 12 标准色系圆点选择器组件

public struct ColorDotButton: View {
    @Environment(\.colorScheme) private var colorScheme
    public let category: StandardColorCategory
    public let isSelected: Bool
    public let action: () -> Void

    @State private var isHovering = false

    public init(category: StandardColorCategory, isSelected: Bool, action: @escaping () -> Void) {
        self.category = category
        self.isSelected = isSelected
        self.action = action
    }

    private var swatchRimColor: Color {
        if category == .white {
            return Color.primary.opacity(colorScheme == .dark ? 0.30 : 0.25)
        }
        if category == .black && colorScheme == .dark {
            return Color.white.opacity(0.42)
        }
        return Color.white.opacity(colorScheme == .dark ? 0.24 : 0.18)
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(category.swatchColor)
                    .frame(width: 15, height: 15)
                    .overlay(
                        Circle()
                            .strokeBorder(swatchRimColor, lineWidth: 1)
                    )

                if isSelected {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 1.8)
                        .frame(width: 20, height: 20)

                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(category == .white || category == .yellow ? .black : .white)
                }
            }
            .frame(width: 21, height: 21)
            .scaleEffect(isHovering ? 1.14 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isHovering)
            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: isSelected)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("\(category.displayName)系筛选")
    }
}

// MARK: - 现代胶囊筛选按钮

public struct FilterPillButton: View {
    @Environment(\.colorScheme) private var colorScheme
    public let title: String
    public var icon: String? = nil
    public let isSelected: Bool
    public let action: () -> Void

    @State private var isHovering = false

    public init(title: String, icon: String? = nil, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        let isDark = (colorScheme == .dark)
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(
                        isSelected
                        ? Color.accentColor.opacity(isDark ? 0.24 : 0.18)
                        : (isHovering ? Color.primary.opacity(isDark ? 0.105 : 0.07) : Color.primary.opacity(isDark ? 0.062 : 0.04))
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(isDark ? 0.75 : 0.65) : Color.primary.opacity(isDark ? 0.115 : 0.08),
                        lineWidth: 1
                    )
            )
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(isDark ? 0.88 : 0.82))
            .animation(AuraWallAnimation.pillMicro, value: isSelected)
            .animation(AuraWallAnimation.hoverQuick, value: isHovering)
        }
        .buttonStyle(PressablePillButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .onHover { isHovering = $0 }
    }
}

// MARK: - 现代高刷零回读分层卡片修饰器（消除 .behindWindow CABackdropLayer，深色模式配备顶部微高光玻璃切边）

public struct GlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    public var cornerRadius: CGFloat = 14
    public var isHighlighted: Bool = false

    public func body(content: Content) -> some View {
        let isDark = (colorScheme == .dark)
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(AuraWallSurfaceColors.elevatedCardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: isHighlighted
                                ? [Color.accentColor.opacity(isDark ? 0.86 : 0.74), Color.accentColor.opacity(isDark ? 0.66 : 0.68)]
                                : (isDark
                                    ? [Color.white.opacity(0.145), Color.white.opacity(0.075)]
                                    : [Color.primary.opacity(0.09), Color.primary.opacity(0.08)]),
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isHighlighted ? 1.5 : 1
                    )
                    .allowsHitTesting(false)
            )
    }
}

public extension View {
    func glassCard(cornerRadius: CGFloat = 14, isHighlighted: Bool = false) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, isHighlighted: isHighlighted))
    }
}

// MARK: - 静谧微光状态指示圆点（零循环动画污染，兼容 NSToolbar 与高频列表布局）

public struct PulseDotView: View {
    public let color: Color

    public init(color: Color = .green) {
        self.color = color
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.22))
                .frame(width: 11, height: 11)
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
        }
        .frame(width: 12, height: 12)
    }
}

// MARK: - 共享时钟高辨识度呼吸流光骨架体系（免疫父级弹簧事务覆盖 · 卸载即零开销）

/// 骨架呼吸与斜向流光连续相位纯函数计算器（支持跨卡片空间波浪错峰与单元测试确定性校验）
public enum SkeletonBreathingMath {
    /// 单次完整呼+吸往复周期（秒）
    public static let breathPeriod: Double = 1.65
    /// 单次对角丝绸流光扫掠周期（秒）
    public static let shimmerPeriod: Double = 1.85

    /// 计算指定时刻与相位延迟下的平滑余弦呼吸强度 ∈ [0.0, 1.0]
    public static func breathIntensity(at timestamp: TimeInterval, phaseDelay: Double = 0) -> Double {
        let shifted = timestamp - phaseDelay
        var mod = shifted.truncatingRemainder(dividingBy: breathPeriod)
        if mod < 0 { mod += breathPeriod }
        let ratio = mod / breathPeriod
        return 0.5 * (1.0 - cos(2.0 * .pi * ratio))
    }

    /// 计算指定时刻与相位延迟下的对角流光中心位置 ∈ [-0.65, 1.65]（后 24% 周期自然留白停顿）
    public static func shimmerCenter(at timestamp: TimeInterval, phaseDelay: Double = 0) -> Double {
        let shifted = timestamp - phaseDelay
        var mod = shifted.truncatingRemainder(dividingBy: shimmerPeriod)
        if mod < 0 { mod += shimmerPeriod }
        let ratio = mod / shimmerPeriod
        let activeRatio = min(1.0, max(0.0, ratio / 0.76))
        let smooth = activeRatio * activeRatio * (3.0 - 2.0 * activeRatio)
        return -0.65 + 2.30 * smooth
    }

    /// 计算多阶段/多通道检索胶囊的接力聚光点亮强度 ∈ [0.0, 1.0]
    public static func stageSpotlightIntensity(
        at timestamp: TimeInterval,
        stageIndex: Int,
        totalStages: Int
    ) -> Double {
        let count = max(1, totalStages)
        let cyclePeriod = max(1.80, Double(count) * 0.62)
        var mod = timestamp.truncatingRemainder(dividingBy: cyclePeriod)
        if mod < 0 { mod += cyclePeriod }
        let cursor = (mod / cyclePeriod) * Double(count)
        let idx = Double(max(0, stageIndex % count))
        let rawDist = abs(cursor - idx)
        let ringDist = min(rawDist, Double(count) - rawDist)
        let normalized = min(1.0, ringDist / 0.95)
        return 0.5 * (1.0 + cos(.pi * normalized))
    }
}

private struct SkeletonBreathingTimestampKey: EnvironmentKey {
    static let defaultValue: TimeInterval? = nil
}

public extension EnvironmentValues {
    var skeletonBreathingTimestamp: TimeInterval? {
        get { self[SkeletonBreathingTimestampKey.self] }
        set { self[SkeletonBreathingTimestampKey.self] = newValue }
    }
}

/// 共享呼吸时钟作用域：同屏骨架网格与检索横幅共用单一 30fps 时间源，免疫外层 withAnimation 覆盖且卸载后零 CPU 开销
public struct BreathingClockScope<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        if reduceMotion {
            content()
                .environment(\.skeletonBreathingTimestamp, 0.42)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                content()
                    .environment(\.skeletonBreathingTimestamp, context.date.timeIntervalSinceReferenceDate)
            }
        }
    }
}

/// 自适应呼吸时间戳读取器：优先复用父级 BreathingClockScope 单一时钟，独立挂载时自动回退局部 30fps 时钟
public struct BreathingTimeReader<Content: View>: View {
    @Environment(\.skeletonBreathingTimestamp) private var sharedTimestamp
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let content: (TimeInterval, Bool) -> Content

    public init(@ViewBuilder content: @escaping (_ timestamp: TimeInterval, _ reduceMotion: Bool) -> Content) {
        self.content = content
    }

    public var body: some View {
        if let sharedTimestamp {
            content(sharedTimestamp, reduceMotion)
        } else if reduceMotion {
            content(0.42, true)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                content(context.date.timeIntervalSinceReferenceDate, false)
            }
        }
    }
}

public struct BreathingSkeletonBlock: View {
    public enum Tone {
        case neutral
        case subtle
        case accent
        case cover
    }

    @Environment(\.colorScheme) private var colorScheme

    public var cornerRadius: CGFloat = 6
    public var isCapsule: Bool = false
    public var tone: Tone = .neutral
    public var phaseDelay: Double = 0
    public var showShimmer: Bool = true

    public init(
        cornerRadius: CGFloat = 6,
        isCapsule: Bool = false,
        tone: Tone = .neutral,
        phaseDelay: Double = 0,
        showShimmer: Bool = true
    ) {
        self.cornerRadius = cornerRadius
        self.isCapsule = isCapsule
        self.tone = tone
        self.phaseDelay = phaseDelay
        self.showShimmer = showShimmer
    }

    private func baseFill(breath b: Double) -> LinearGradient {
        let isDark = (colorScheme == .dark)
        switch tone {
        case .neutral:
            if isDark {
                return LinearGradient(
                    colors: [
                        Color.white.opacity(0.060 + 0.125 * b),
                        Color.accentColor.opacity(0.030 + 0.085 * b),
                        Color.white.opacity(0.050 + 0.105 * b)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color.primary.opacity(0.058 + 0.112 * b),
                        Color.accentColor.opacity(0.025 + 0.075 * b),
                        Color.primary.opacity(0.048 + 0.096 * b)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        case .subtle:
            if isDark {
                return LinearGradient(
                    colors: [
                        Color.white.opacity(0.042 + 0.096 * b),
                        Color.white.opacity(0.030 + 0.072 * b)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color.primary.opacity(0.042 + 0.088 * b),
                        Color.accentColor.opacity(0.015 + 0.048 * b),
                        Color.primary.opacity(0.032 + 0.072 * b)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        case .accent:
            if isDark {
                return LinearGradient(
                    colors: [
                        Color.accentColor.opacity(0.115 + 0.245 * b),
                        Color.accentColor.opacity(0.075 + 0.185 * b)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color.accentColor.opacity(0.095 + 0.215 * b),
                        Color.accentColor.opacity(0.060 + 0.155 * b)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        case .cover:
            if isDark {
                return LinearGradient(
                    colors: [
                        Color.white.opacity(0.045 + 0.088 * b),
                        Color.accentColor.opacity(0.045 + 0.145 * b),
                        Color.white.opacity(0.035 + 0.070 * b)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else {
                return LinearGradient(
                    colors: [
                        Color.primary.opacity(0.048 + 0.076 * b),
                        Color.accentColor.opacity(0.034 + 0.118 * b),
                        Color.primary.opacity(0.036 + 0.064 * b)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    private func shimmerOverlay(center sweep: Double) -> LinearGradient {
        let isDark = (colorScheme == .dark)
        let peakWhite: Double = {
            if isDark {
                return tone == .accent ? 0.22 : 0.16
            } else {
                return tone == .accent ? 0.62 : 0.78
            }
        }()
        let wingWhite: Double = isDark ? 0.045 : 0.24
        let accentTail: Double = isDark ? 0.11 : 0.085

        return LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: Color.white.opacity(wingWhite), location: 0.28),
                .init(color: Color.white.opacity(peakWhite), location: 0.50),
                .init(color: Color.accentColor.opacity(accentTail), location: 0.72),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: UnitPoint(x: sweep - 0.48, y: 0.16 + (sweep - 0.5) * 0.20),
            endPoint: UnitPoint(x: sweep + 0.48, y: 0.84 + (sweep - 0.5) * 0.20)
        )
    }

    public var body: some View {
        BreathingTimeReader { timestamp, reduceMotion in
            let breath = SkeletonBreathingMath.breathIntensity(at: timestamp, phaseDelay: phaseDelay)
            let sweep = SkeletonBreathingMath.shimmerCenter(at: timestamp, phaseDelay: phaseDelay)

            if isCapsule {
                Capsule()
                    .fill(baseFill(breath: breath))
                    .overlay {
                        if showShimmer && !reduceMotion {
                            Capsule()
                                .fill(shimmerOverlay(center: sweep))
                        }
                    }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(baseFill(breath: breath))
                    .overlay {
                        if showShimmer && !reduceMotion {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(shimmerOverlay(center: sweep))
                        }
                    }
            }
        }
    }
}

/// 检索状态横幅与扫描页的双层同心呼吸脉冲光环指示器
public struct BreathingSpinnerBadge: View {
    public var size: CGFloat = 36
    public var controlSize: ControlSize = .small
    public var tint: Color = .accentColor
    public var phaseDelay: Double = 0

    public init(
        size: CGFloat = 36,
        controlSize: ControlSize = .small,
        tint: Color = .accentColor,
        phaseDelay: Double = 0
    ) {
        self.size = size
        self.controlSize = controlSize
        self.tint = tint
        self.phaseDelay = phaseDelay
    }

    public var body: some View {
        BreathingTimeReader { timestamp, reduceMotion in
            let b = SkeletonBreathingMath.breathIntensity(at: timestamp, phaseDelay: phaseDelay)
            let haloScale: CGFloat = reduceMotion ? 1.04 : (0.94 + 0.24 * b)

            ZStack {
                Circle()
                    .fill(tint.opacity(0.06 + 0.12 * (1.0 - b * 0.55)))
                    .frame(width: size, height: size)
                    .scaleEffect(haloScale)

                Circle()
                    .fill(tint.opacity(0.11 + 0.12 * b))
                    .frame(width: size, height: size)
                    .overlay(
                        Circle()
                            .strokeBorder(tint.opacity(0.18 + 0.30 * b), lineWidth: 1)
                    )

                ProgressView()
                    .controlSize(controlSize)
            }
            .frame(width: size, height: size)
        }
    }
}

/// 多阶段/多通道并发检索跑马灯接力呼吸状态胶囊
public struct BreathingStagePill: View {
    public let title: String
    public let stageIndex: Int
    public let totalStages: Int
    public var fontSize: CGFloat = 10.5
    public var horizontalPadding: CGFloat = 8.5
    public var verticalPadding: CGFloat = 3.5
    public var tint: Color = .accentColor

    public init(
        title: String,
        stageIndex: Int,
        totalStages: Int,
        fontSize: CGFloat = 10.5,
        horizontalPadding: CGFloat = 8.5,
        verticalPadding: CGFloat = 3.5,
        tint: Color = .accentColor
    ) {
        self.title = title
        self.stageIndex = stageIndex
        self.totalStages = totalStages
        self.fontSize = fontSize
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.tint = tint
    }

    public var body: some View {
        BreathingTimeReader { timestamp, reduceMotion in
            let spot = reduceMotion
                ? (stageIndex == 0 ? 1.0 : 0.45)
                : SkeletonBreathingMath.stageSpotlightIntensity(
                    at: timestamp,
                    stageIndex: stageIndex,
                    totalStages: totalStages
                )

            HStack(spacing: 4.5) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.24 * spot))
                        .frame(width: 9, height: 9)
                    Circle()
                        .fill(tint.opacity(0.36 + 0.64 * spot))
                        .frame(width: 5.5, height: 5.5)
                        .scaleEffect(0.86 + 0.24 * spot)
                }
                .frame(width: 8, height: 8)

                Text(title)
                    .font(.system(size: fontSize, weight: .semibold))
                    .opacity(0.72 + 0.28 * spot)
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                Capsule()
                    .fill(tint.opacity(0.07 + 0.14 * spot))
            )
            .overlay(
                Capsule()
                    .strokeBorder(tint.opacity(0.12 + 0.30 * spot), lineWidth: 0.9)
            )
            .foregroundStyle(tint)
            .fixedSize()
        }
    }
}

/// 缩略图异步加载/远程预览下载期间的主色调氛围呼吸流光占位图（加载就绪即销毁，不影响列表高刷滚动）
public struct BreathingTintPlaceholderView: View {
    public let primaryHex: String
    public var systemIcon: String = "sparkles"
    public var iconSize: CGFloat = 18
    public var phaseDelay: Double = 0

    public init(
        primaryHex: String,
        systemIcon: String = "sparkles",
        iconSize: CGFloat = 18,
        phaseDelay: Double = 0
    ) {
        self.primaryHex = primaryHex
        self.systemIcon = systemIcon
        self.iconSize = iconSize
        self.phaseDelay = phaseDelay
    }

    public var body: some View {
        let baseColor = Color(hex: primaryHex)
        BreathingTimeReader { timestamp, reduceMotion in
            let b = SkeletonBreathingMath.breathIntensity(at: timestamp, phaseDelay: phaseDelay)
            let sweep = SkeletonBreathingMath.shimmerCenter(at: timestamp, phaseDelay: phaseDelay)

            ZStack {
                LinearGradient(
                    colors: [
                        baseColor.opacity(0.46 + 0.22 * b),
                        baseColor.opacity(0.18 + 0.16 * b)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if !reduceMotion {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: Color.white.opacity(0.10), location: 0.32),
                            .init(color: Color.white.opacity(0.24), location: 0.50),
                            .init(color: Color.white.opacity(0.08), location: 0.68),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: UnitPoint(x: sweep - 0.45, y: 0.15),
                        endPoint: UnitPoint(x: sweep + 0.45, y: 0.85)
                    )
                }

                Image(systemName: systemIcon)
                    .font(.system(size: iconSize, weight: .light))
                    .foregroundStyle(.white.opacity(0.32 + 0.30 * b))
                    .scaleEffect(reduceMotion ? 1.0 : (0.90 + 0.15 * b))
            }
        }
    }
}

// MARK: - 全局悬浮轻提示 Toast 胶囊（灵境毛玻璃材质、微缩封面叠卡预览、悬停暂停消失与内联撤回操作）

private struct ToastWallpaperMiniThumbView: View {
    let fileURL: URL
    let fileHash: String
    let primaryHex: String
    let badgeSymbol: String
    let badgeTintHex: String
    let extraCount: Int

    @State private var asyncLoadedImage: NSImage? = nil
    @State private var asyncLoadedHash: String = ""

    var body: some View {
        let memCached = (asyncLoadedHash == fileHash ? asyncLoadedImage : nil)
            ?? ThumbnailCache.shared.cachedInMemory(fileHash: fileHash, tier: .grid)
        let badgeColor = Color(hex: badgeTintHex)
        let baseColor = Color(hex: primaryHex)

        ZStack(alignment: .bottomTrailing) {
            // 批量删除多张壁纸时在底层叠放错位微缩卡片层，营造精致叠卡立体感
            if extraCount > 0 {
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(baseColor.opacity(0.46))
                    .frame(width: 25, height: 25)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8)
                    )
                    .offset(x: 3, y: -2.5)
            }

            Color.clear
                .frame(width: 26, height: 26)
                .background(baseColor.opacity(0.36))
                .overlay {
                    if let img = memCached {
                        Image(nsImage: img)
                            .resizable()
                            .interpolation(.medium)
                            .scaledToFill()
                    } else {
                        LinearGradient(
                            colors: [baseColor.opacity(0.85), baseColor.opacity(0.45)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.8)
                )

            // 右下角语义操作微标（如珊瑚红废纸篓 / 靛蓝引用移除 / 琥珀屏蔽）
            ZStack {
                Circle()
                    .fill(badgeColor)
                    .frame(width: 13.5, height: 13.5)
                    .overlay(
                        Circle()
                            .strokeBorder(AuraWallSurfaceColors.elevatedCardBackground, lineWidth: 1.3)
                    )
                Image(systemName: badgeSymbol)
                    .font(.system(size: 6.8, weight: .bold))
                    .foregroundStyle(.white)
            }
            .offset(x: 3, y: 2.5)
        }
        .frame(width: extraCount > 0 ? 31 : 28, height: 28)
        .task(id: fileHash) {
            if ThumbnailCache.shared.cachedInMemory(fileHash: fileHash, tier: .grid) != nil {
                return
            }
            if let img = await ThumbnailCache.shared.thumbnail(for: fileURL, fileHash: fileHash, tier: .grid) {
                asyncLoadedHash = fileHash
                asyncLoadedImage = img
            }
        }
    }
}

public struct ToastBannerView: View {
    @Environment(\.colorScheme) private var colorScheme

    public let message: String
    public var leadingVisual: ToastLeadingVisual = .sparkle
    public var actionTitle: String? = nil
    public var actionIcon: String? = "arrow.uturn.backward"
    public var onAction: (() -> Void)? = nil
    public var onDismiss: (() -> Void)? = nil
    public var onHoverChanged: ((Bool) -> Void)? = nil

    @State private var isHovering = false
    @State private var isHoveringAction = false

    public init(
        message: String,
        leadingVisual: ToastLeadingVisual = .sparkle,
        actionTitle: String? = nil,
        actionIcon: String? = "arrow.uturn.backward",
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil,
        onHoverChanged: ((Bool) -> Void)? = nil
    ) {
        self.message = message
        self.leadingVisual = leadingVisual
        self.actionTitle = actionTitle
        self.actionIcon = actionIcon
        self.onAction = onAction
        self.onDismiss = onDismiss
        self.onHoverChanged = onHoverChanged
    }

    @ViewBuilder
    private var leadingVisualContent: some View {
        switch leadingVisual {
        case .sparkle:
            Image(systemName: "sparkles")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
        case .symbol(let name, let tintHex):
            Image(systemName: name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(hex: tintHex))
        case .wallpaperPreview(let fileURL, let fileHash, let primaryHex, let badgeSymbol, let badgeTintHex, let extraCount):
            ToastWallpaperMiniThumbView(
                fileURL: fileURL,
                fileHash: fileHash,
                primaryHex: primaryHex,
                badgeSymbol: badgeSymbol,
                badgeTintHex: badgeTintHex,
                extraCount: extraCount
            )
        }
    }

    private var hasPreviewThumb: Bool {
        if case .wallpaperPreview = leadingVisual { return true }
        return false
    }

    public var body: some View {
        let hasAction = (actionTitle != nil && onAction != nil)

        HStack(spacing: 10) {
            HStack(spacing: hasPreviewThumb ? 9 : 7) {
                leadingVisualContent

                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onDismiss?()
            }

            if let actionTitle, let onAction {
                Button {
                    onAction()
                } label: {
                    HStack(spacing: 4) {
                        if let actionIcon, !actionIcon.isEmpty {
                            Image(systemName: actionIcon)
                                .font(.system(size: 10, weight: .bold))
                        }
                        Text(actionTitle)
                            .font(.system(size: 11.5, weight: .bold))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(Color.accentColor.opacity(isHoveringAction ? 0.86 : 1.0))
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7)
                            )
                    )
                    .foregroundStyle(.white)
                }
                .buttonStyle(PressablePillButtonStyle())
                .fixedSize()
                .onHover { isHoveringAction = $0 }
                .help("撤回本次操作 (⌘Z)")
            }

            if let onDismiss {
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(isHovering ? .primary : .tertiary)
                        .padding(.leading, hasAction ? 1 : 2)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .help("关闭提示")
            }
        }
        .padding(.leading, hasPreviewThumb ? 9 : 14)
        .padding(.trailing, 13)
        .padding(.vertical, hasPreviewThumb ? 6 : (hasAction ? 6.5 : 7.5))
        .background(
            ZStack {
                Capsule()
                    .fill(.ultraThinMaterial)
                Capsule()
                    .fill(AuraWallSurfaceColors.elevatedCardBackground.opacity(colorScheme == .dark ? 0.82 : 0.88))
            }
            .shadow(color: .black.opacity(isHovering ? 0.24 : 0.16), radius: isHovering ? 14 : 10, x: 0, y: 4)
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.primary.opacity(isHovering ? 0.24 : 0.16),
                            Color.primary.opacity(isHovering ? 0.14 : 0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .padding(.horizontal, 32)
        .onHover { hovering in
            isHovering = hovering
            onHoverChanged?(hovering)
        }
        .help(!hasAction && onDismiss != nil ? "点击立即关闭提示" : "")
    }
}

// MARK: - AuraWall「灵境玻璃视窗 (Liquid Glass Portal)」原生矢量品牌徽标与菜单栏模板图标

@MainActor
public enum AuraWallBrandGraphics {
    public enum CanvasMode: String, Sendable {
        /// macOS 标准应用图标网格（遵循 Apple HIG ~80.5% 连续超椭圆主体占比 + 立体悬浮底阴影）
        case macOSApp
        /// 界面内嵌紧凑徽标（满幅高占比，确保侧边栏与弹窗小尺寸依然锐利饱满）
        case compactBadge
    }

    private static var logoCache: [String: NSImage] = [:]
    private static var appIconCache: [BrandLogoPalette: NSImage] = [:]
    private static var cachedMenuBarIcon: NSImage?

    /// 获取指定逻辑尺寸与色系调色板的 Retina (@2x) 灵境玻璃视窗品牌彩色徽标（内存缓存零重复渲染开销）
    public static func brandLogoImage(pointSize: CGFloat, palette: BrandLogoPalette = .dark) -> NSImage {
        let px = max(32, Int(round(pointSize * 2.0)))
        let cacheKey = "badge_\(palette.rawValue)_\(px)"
        if let cached = logoCache[cacheKey] {
            return cached
        }
        guard let cgImg = renderLiquidGlassCGImage(pixelSize: px, palette: palette, mode: .compactBadge) else {
            return NSImage(systemSymbolName: "sparkles.rectangle.stack.fill", accessibilityDescription: "AuraWall") ?? NSImage()
        }
        let img = NSImage(cgImage: cgImg, size: NSSize(width: pointSize, height: pointSize))
        logoCache[cacheKey] = img
        return img
    }

    /// 获取符合 Apple HIG 留白与立体悬浮阴影的 macOS 程序坞（Dock）应用图标（优先读取内置 .icns，回退同源矢量高清渲染）
    public static func appIconImage(palette: BrandLogoPalette, pointSize: CGFloat = 512) -> NSImage {
        if pointSize == 512, let cached = appIconCache[palette] {
            return cached
        }
        let resourceName = (palette == .light) ? "AppIconLight" : "AppIcon"
        if pointSize == 512,
           let icnsURL = Bundle.main.url(forResource: resourceName, withExtension: "icns"),
           let bundled = NSImage(contentsOf: icnsURL) {
            appIconCache[palette] = bundled
            return bundled
        }
        let px = max(64, Int(round(pointSize * 2.0)))
        let cacheKey = "app_\(palette.rawValue)_\(px)"
        if let cached = logoCache[cacheKey] {
            return cached
        }
        guard let cgImg = renderLiquidGlassCGImage(pixelSize: px, palette: palette, mode: .macOSApp) else {
            return brandLogoImage(pointSize: pointSize, palette: palette)
        }
        let img = NSImage(cgImage: cgImg, size: NSSize(width: pointSize, height: pointSize))
        logoCache[cacheKey] = img
        if pointSize == 512 {
            appIconCache[palette] = img
        }
        return img
    }

    /// 获取 macOS 顶部状态栏专属单色镂空 Template 图标（18×18pt，自适应浅色/深色系统菜单栏）
    public static func menuBarTemplateImage() -> NSImage {
        if let cached = cachedMenuBarIcon {
            return cached
        }
        let ptSize: CGFloat = 18
        let img = NSImage(size: NSSize(width: ptSize, height: ptSize), flipped: false) { bounds in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            let black = CGColor(gray: 0.0, alpha: 1.0)
            // 1. 灵境桌面视窗外框（主框几何中心对齐 18×18pt 画布垂直中轴线 y = 9.0pt，与家族状态栏光学网格统一）
            let winRect = CGRect(x: 1.7, y: 2.8, width: 13.6, height: 12.4)
            let winPath = RoundedRectangle(cornerRadius: 3.2, style: .continuous).path(in: winRect).cgPath

            ctx.addPath(winPath)
            ctx.setStrokeColor(black)
            ctx.setLineWidth(1.55)
            ctx.strokePath()

            // 2. 视窗内灵动极光波浪弧线（随主视窗外框同步居中舒展）
            let wave = CGMutablePath()
            wave.move(to: CGPoint(x: winRect.minX + 2.0, y: winRect.minY + 3.8))
            wave.addCurve(
                to: CGPoint(x: winRect.maxX - 2.2, y: winRect.minY + 6.2),
                control1: CGPoint(x: winRect.minX + 5.0, y: winRect.minY + 7.8),
                control2: CGPoint(x: winRect.minX + 8.6, y: winRect.minY + 3.1)
            )
            ctx.addPath(wave)
            ctx.setStrokeColor(black)
            ctx.setLineWidth(1.4)
            ctx.setLineCap(.round)
            ctx.strokePath()

            // 3. 右上角破框四角星芒（与 DiskLens 统一规格，使用等距圆角描边 .clear 擦除平滑呼吸间隙）
            let starCenter = CGPoint(x: 14.7, y: 14.4)
            let star = fourPointStarPath(center: starCenter, armX: 2.65, armY: 2.95, waist: 0.64)
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.addPath(star)
            ctx.fillPath()
            ctx.addPath(star)
            ctx.setLineWidth(2.2)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.strokePath()
            ctx.restoreGState()

            ctx.addPath(star)
            ctx.setFillColor(black)
            ctx.fillPath()

            return true
        }
        img.isTemplate = true
        cachedMenuBarIcon = img
        return img
    }

    // MARK: - 同源 Liquid Glass 核心矢量渲染管线

    private static func fourPointStarPath(center: CGPoint, armX: CGFloat, armY: CGFloat, waist: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: center.x, y: center.y + armY))
        p.addQuadCurve(to: CGPoint(x: center.x + armX, y: center.y), control: CGPoint(x: center.x + waist, y: center.y + waist))
        p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - armY), control: CGPoint(x: center.x + waist, y: center.y - waist))
        p.addQuadCurve(to: CGPoint(x: center.x - armX, y: center.y), control: CGPoint(x: center.x - waist, y: center.y - waist))
        p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + armY), control: CGPoint(x: center.x - waist, y: center.y + waist))
        p.closeSubpath()
        return p
    }

    private static func strokeLinearGradient(
        _ ctx: CGContext,
        path: CGPath,
        lineWidth: CGFloat,
        colors: [CGColor],
        locations: [CGFloat],
        start: CGPoint,
        end: CGPoint,
        colorSpace: CGColorSpace
    ) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setLineWidth(lineWidth)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        if let grad = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) {
            ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()
    }

    public static func renderLiquidGlassCGImage(
        pixelSize: Int,
        palette: BrandLogoPalette = .dark,
        mode: CanvasMode = .compactBadge
    ) -> CGImage? {
        let isLight = (palette == .light)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelSize,
                  height: pixelSize,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        let s = CGFloat(pixelSize)
        let isMicro = (pixelSize <= 48)
        let rect: CGRect
        switch mode {
        case .macOSApp:
            let pad = s * 0.09765625
            let yBias = s * 0.008
            rect = CGRect(x: pad, y: pad + yBias, width: s - pad * 2, height: s - pad * 2)
        case .compactBadge:
            let pad = max(1.0, round(s * 0.03))
            rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
        }
        let w = rect.width
        let h = rect.height
        let bgPath = RoundedRectangle(cornerRadius: w * 0.228, style: .continuous).path(in: rect).cgPath

        if mode == .macOSApp && pixelSize >= 32 {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -s * 0.018),
                blur: s * 0.036,
                color: isLight
                    ? CGColor(srgbRed: 0.16, green: 0.25, blue: 0.48, alpha: 0.26)
                    : CGColor(srgbRed: 0.02, green: 0.03, blue: 0.10, alpha: 0.50)
            )
            ctx.addPath(bgPath)
            ctx.setFillColor(
                isLight
                    ? CGColor(srgbRed: 0.90, green: 0.94, blue: 0.99, alpha: 1.0)
                    : CGColor(srgbRed: 0.04, green: 0.06, blue: 0.16, alpha: 1.0)
            )
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(bgPath)
        ctx.clip()

        // 1. 底板主渐变（深色黑曜午夜 vs 浅色珠光晴空冰雾） + 环境呼吸极光
        let baseColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.955, green: 0.978, blue: 1.000, alpha: 1.0),
            CGColor(srgbRed: 0.875, green: 0.928, blue: 0.995, alpha: 1.0),
            CGColor(srgbRed: 0.835, green: 0.872, blue: 0.972, alpha: 1.0)
        ] : [
            CGColor(srgbRed: 0.065, green: 0.095, blue: 0.235, alpha: 1.0),
            CGColor(srgbRed: 0.042, green: 0.058, blue: 0.155, alpha: 1.0),
            CGColor(srgbRed: 0.024, green: 0.030, blue: 0.085, alpha: 1.0)
        ]
        if let baseGrad = CGGradient(colorsSpace: colorSpace, colors: baseColors as CFArray, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(baseGrad, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
        }

        ctx.saveGState()
        ctx.setBlendMode(isLight ? .normal : .screen)
        let orbs: [(CGPoint, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = isLight ? [
            (CGPoint(x: rect.minX + w * 0.20, y: rect.maxY - h * 0.18), w * 0.65, 0.26, 0.80, 0.96, 0.34),
            (CGPoint(x: rect.maxX - w * 0.16, y: rect.maxY - h * 0.22), w * 0.70, 0.64, 0.50, 0.98, 0.30),
            (CGPoint(x: rect.maxX - w * 0.20, y: rect.minY + h * 0.16), w * 0.62, 0.98, 0.56, 0.74, 0.32),
            (CGPoint(x: rect.minX + w * 0.24, y: rect.minY + h * 0.18), w * 0.55, 0.36, 0.64, 0.98, 0.28)
        ] : [
            (CGPoint(x: rect.minX + w * 0.20, y: rect.maxY - h * 0.18), w * 0.65, 0.05, 0.74, 0.88, 0.44),
            (CGPoint(x: rect.maxX - w * 0.16, y: rect.maxY - h * 0.22), w * 0.70, 0.52, 0.24, 0.96, 0.50),
            (CGPoint(x: rect.maxX - w * 0.20, y: rect.minY + h * 0.16), w * 0.62, 0.95, 0.34, 0.58, 0.38),
            (CGPoint(x: rect.minX + w * 0.24, y: rect.minY + h * 0.18), w * 0.55, 0.14, 0.38, 0.94, 0.34)
        ]
        for (center, rad, r, g, b, a) in orbs {
            let cs = [
                CGColor(srgbRed: r, green: g, blue: b, alpha: a),
                CGColor(srgbRed: r, green: g, blue: b, alpha: a * 0.36),
                CGColor(srgbRed: r, green: g, blue: b, alpha: 0.0)
            ] as CFArray
            if let rg = CGGradient(colorsSpace: colorSpace, colors: cs, locations: [0.0, 0.48, 1.0]) {
                ctx.drawRadialGradient(rg, startCenter: center, startRadius: 0, endCenter: center, endRadius: rad, options: [])
            }
        }
        ctx.restoreGState()

        if pixelSize >= 128 {
            let tinyStars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (0.18, 0.84, 0.0045, 0.42),
                (0.28, 0.88, 0.0032, 0.28),
                (0.84, 0.26, 0.0040, 0.34),
                (0.15, 0.28, 0.0035, 0.26)
            ]
            for (sx, sy, sr, sa) in tinyStars {
                let dotRect = CGRect(x: rect.minX + w * sx - w * sr, y: rect.minY + h * sy - h * sr, width: w * sr * 2, height: h * sr * 2)
                ctx.setFillColor(
                    isLight
                        ? CGColor(srgbRed: 0.36, green: 0.54, blue: 0.86, alpha: sa * 0.85)
                        : CGColor(srgbRed: 0.92, green: 0.97, blue: 1.0, alpha: sa)
                )
                ctx.fillEllipse(in: dotRect)
            }
        }

        // 2. 后景倾斜水晶玻璃卡
        ctx.saveGState()
        let backW = w * 0.64
        let backH = h * 0.46
        ctx.translateBy(x: rect.midX + w * 0.105, y: rect.midY + h * 0.118)
        ctx.rotate(by: -7.0 * .pi / 180.0)
        let backRect = CGRect(x: -backW / 2, y: -backH / 2, width: backW, height: backH)
        let backPath = RoundedRectangle(cornerRadius: backW * 0.165, style: .continuous).path(in: backRect).cgPath

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -w * 0.018),
            blur: w * 0.038,
            color: isLight
                ? CGColor(srgbRed: 0.18, green: 0.28, blue: 0.54, alpha: 0.20)
                : CGColor(srgbRed: 0.01, green: 0.02, blue: 0.08, alpha: 0.52)
        )
        ctx.addPath(backPath)
        ctx.setFillColor(
            isLight
                ? CGColor(srgbRed: 0.95, green: 0.97, blue: 1.0, alpha: 0.72)
                : CGColor(srgbRed: 0.15, green: 0.16, blue: 0.36, alpha: 0.48)
        )
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(backPath)
        ctx.clip()
        let backColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.48, green: 0.80, blue: 1.00, alpha: 0.52),
            CGColor(srgbRed: 0.74, green: 0.56, blue: 0.98, alpha: 0.50),
            CGColor(srgbRed: 0.99, green: 0.60, blue: 0.72, alpha: 0.58)
        ] : [
            CGColor(srgbRed: 0.36, green: 0.72, blue: 0.98, alpha: 0.38),
            CGColor(srgbRed: 0.64, green: 0.36, blue: 0.96, alpha: 0.40),
            CGColor(srgbRed: 0.98, green: 0.48, blue: 0.58, alpha: 0.50)
        ]
        if let bg = CGGradient(colorsSpace: colorSpace, colors: backColors as CFArray, locations: [0.0, 0.48, 1.0]) {
            ctx.drawLinearGradient(bg, start: CGPoint(x: backRect.minX, y: backRect.maxY), end: CGPoint(x: backRect.maxX, y: backRect.minY), options: [])
        }
        let warmGlowColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 1.0, green: 0.84, blue: 0.46, alpha: 0.62),
            CGColor(srgbRed: 0.99, green: 0.58, blue: 0.74, alpha: 0.28),
            CGColor(srgbRed: 0.72, green: 0.52, blue: 0.96, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 1.0, green: 0.78, blue: 0.36, alpha: 0.62),
            CGColor(srgbRed: 0.98, green: 0.42, blue: 0.64, alpha: 0.25),
            CGColor(srgbRed: 0.62, green: 0.28, blue: 0.88, alpha: 0.0)
        ]
        if let warmRad = CGGradient(colorsSpace: colorSpace, colors: warmGlowColors as CFArray, locations: [0.0, 0.52, 1.0]) {
            let glowPt = CGPoint(x: backRect.maxX - backW * 0.20, y: backRect.maxY - backH * 0.24)
            ctx.drawRadialGradient(warmRad, startCenter: glowPt, startRadius: 0, endCenter: glowPt, endRadius: backW * 0.56, options: [])
        }
        ctx.restoreGState()

        strokeLinearGradient(
            ctx, path: backPath, lineWidth: max(1.0, w * 0.013),
            colors: isLight ? [
                CGColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.94),
                CGColor(srgbRed: 0.84, green: 0.74, blue: 1.00, alpha: 0.70),
                CGColor(srgbRed: 1.00, green: 0.78, blue: 0.72, alpha: 0.65)
            ] : [
                CGColor(srgbRed: 0.90, green: 0.97, blue: 1.0, alpha: 0.72),
                CGColor(srgbRed: 0.82, green: 0.64, blue: 1.0, alpha: 0.46),
                CGColor(srgbRed: 1.0, green: 0.72, blue: 0.62, alpha: 0.36)
            ],
            locations: [0.0, 0.52, 1.0],
            start: CGPoint(x: backRect.minX, y: backRect.maxY),
            end: CGPoint(x: backRect.maxX, y: backRect.minY),
            colorSpace: colorSpace
        )
        ctx.restoreGState()

        // 3. 前景悬浮 Liquid Glass 灵境视窗
        let winW = w * 0.755
        let winH = h * 0.565
        let winRect = CGRect(x: rect.midX - winW * 0.535, y: rect.midY - winH * 0.57, width: winW, height: winH)
        let winRadius = winW * 0.152
        let winPath = RoundedRectangle(cornerRadius: winRadius, style: .continuous).path(in: winRect).cgPath

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -w * 0.028),
            blur: w * 0.055,
            color: isLight
                ? CGColor(srgbRed: 0.12, green: 0.22, blue: 0.46, alpha: 0.32)
                : CGColor(srgbRed: 0.01, green: 0.015, blue: 0.06, alpha: 0.75)
        )
        ctx.addPath(winPath)
        ctx.setFillColor(
            isLight
                ? CGColor(srgbRed: 0.94, green: 0.97, blue: 1.00, alpha: 0.97)
                : CGColor(srgbRed: 0.08, green: 0.12, blue: 0.26, alpha: 0.96)
        )
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(winPath)
        ctx.clip()

        let frostColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.88),
            CGColor(srgbRed: 0.82, green: 0.90, blue: 0.99, alpha: 0.65),
            CGColor(srgbRed: 0.91, green: 0.85, blue: 0.99, alpha: 0.72)
        ] : [
            CGColor(srgbRed: 0.78, green: 0.92, blue: 1.0, alpha: 0.36),
            CGColor(srgbRed: 0.34, green: 0.46, blue: 0.80, alpha: 0.22),
            CGColor(srgbRed: 0.62, green: 0.44, blue: 0.88, alpha: 0.30)
        ]
        if let fg = CGGradient(colorsSpace: colorSpace, colors: frostColors as CFArray, locations: [0.0, 0.5, 1.0]) {
            ctx.drawLinearGradient(fg, start: CGPoint(x: winRect.minX, y: winRect.maxY), end: CGPoint(x: winRect.maxX, y: winRect.minY), options: [])
        }

        let sideBezel = winW * (isMicro ? 0.048 : 0.040)
        let topBezel = isMicro ? sideBezel : winW * 0.078

        if !isMicro {
            let dotY = winRect.maxY - topBezel * 0.50
            let dotR = winW * 0.012
            let dotStartX = winRect.minX + winRadius * 0.68
            let dotAlphas: [CGFloat] = isLight ? [0.76, 0.54, 0.36] : [0.82, 0.58, 0.38]
            for i in 0..<3 {
                let cx = dotStartX + CGFloat(i) * (winW * 0.035)
                ctx.setFillColor(
                    isLight
                        ? CGColor(srgbRed: 0.30, green: 0.45, blue: 0.72, alpha: dotAlphas[i])
                        : CGColor(srgbRed: 0.95, green: 0.98, blue: 1.0, alpha: dotAlphas[i])
                )
                ctx.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
            }
        }

        let artRect = CGRect(x: winRect.minX + sideBezel, y: winRect.minY + sideBezel, width: winW - sideBezel * 2, height: winH - sideBezel - topBezel)
        let artPath = RoundedRectangle(cornerRadius: max(2.0, winRadius - sideBezel * 0.72), style: .continuous).path(in: artRect).cgPath

        ctx.saveGState()
        ctx.addPath(artPath)
        ctx.clip()

        let aw = artRect.width
        let ah = artRect.height

        let skyColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.38, green: 0.68, blue: 0.97, alpha: 1.0),
            CGColor(srgbRed: 0.60, green: 0.78, blue: 0.99, alpha: 1.0),
            CGColor(srgbRed: 0.85, green: 0.73, blue: 0.96, alpha: 1.0)
        ] : [
            CGColor(srgbRed: 0.035, green: 0.060, blue: 0.19, alpha: 1.0),
            CGColor(srgbRed: 0.09, green: 0.14, blue: 0.39, alpha: 1.0),
            CGColor(srgbRed: 0.24, green: 0.14, blue: 0.44, alpha: 1.0)
        ]
        if let sg = CGGradient(colorsSpace: colorSpace, colors: skyColors as CFArray, locations: [0.0, 0.56, 1.0]) {
            ctx.drawLinearGradient(sg, start: CGPoint(x: artRect.midX, y: artRect.maxY), end: CGPoint(x: artRect.midX, y: artRect.minY), options: [])
        }

        let dawnCenter = CGPoint(x: artRect.minX + aw * 0.68, y: artRect.minY + ah * 0.28)
        let dawnColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 1.00, green: 0.90, blue: 0.58, alpha: 0.92),
            CGColor(srgbRed: 0.99, green: 0.58, blue: 0.76, alpha: 0.55),
            CGColor(srgbRed: 0.76, green: 0.56, blue: 0.94, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 1.0, green: 0.82, blue: 0.44, alpha: 0.86),
            CGColor(srgbRed: 0.96, green: 0.40, blue: 0.66, alpha: 0.50),
            CGColor(srgbRed: 0.46, green: 0.20, blue: 0.70, alpha: 0.0)
        ]
        if let dr = CGGradient(colorsSpace: colorSpace, colors: dawnColors as CFArray, locations: [0.0, 0.42, 1.0]) {
            ctx.drawRadialGradient(dr, startCenter: dawnCenter, startRadius: 0, endCenter: dawnCenter, endRadius: aw * 0.56, options: [])
        }

        // 多层丝绸极光帷幕流带（几何路径 100% 一致）
        ctx.saveGState()
        ctx.setBlendMode(isLight ? .normal : .screen)

        do {
            let p2 = CGMutablePath()
            p2.move(to: CGPoint(x: artRect.minX - aw * 0.08, y: artRect.minY + ah * 0.30))
            p2.addCurve(
                to: CGPoint(x: artRect.maxX + aw * 0.08, y: artRect.minY + ah * 0.82),
                control1: CGPoint(x: artRect.minX + aw * 0.28, y: artRect.minY + ah * 0.96),
                control2: CGPoint(x: artRect.minX + aw * 0.66, y: artRect.minY + ah * 0.30)
            )
            p2.addLine(to: CGPoint(x: artRect.maxX + aw * 0.08, y: artRect.maxY + ah * 0.08))
            p2.addCurve(
                to: CGPoint(x: artRect.minX - aw * 0.08, y: artRect.minY + ah * 0.72),
                control1: CGPoint(x: artRect.minX + aw * 0.58, y: artRect.minY + ah * 0.74),
                control2: CGPoint(x: artRect.minX + aw * 0.24, y: artRect.maxY + ah * 0.16)
            )
            p2.closeSubpath()

            ctx.saveGState()
            ctx.addPath(p2)
            ctx.clip()
            let ribbon2Colors: [CGColor] = isLight ? [
                CGColor(srgbRed: 0.95, green: 0.48, blue: 0.80, alpha: 0.55),
                CGColor(srgbRed: 0.68, green: 0.48, blue: 0.98, alpha: 0.45),
                CGColor(srgbRed: 0.44, green: 0.64, blue: 0.98, alpha: 0.0)
            ] : [
                CGColor(srgbRed: 0.96, green: 0.34, blue: 0.74, alpha: 0.66),
                CGColor(srgbRed: 0.64, green: 0.32, blue: 0.98, alpha: 0.52),
                CGColor(srgbRed: 0.32, green: 0.38, blue: 0.96, alpha: 0.0)
            ]
            if let g2 = CGGradient(colorsSpace: colorSpace, colors: ribbon2Colors as CFArray, locations: [0.0, 0.52, 1.0]) {
                ctx.drawLinearGradient(g2, start: CGPoint(x: artRect.midX + aw * 0.08, y: artRect.minY + ah * 0.30), end: CGPoint(x: artRect.midX - aw * 0.12, y: artRect.maxY), options: [])
            }
            ctx.restoreGState()
        }

        let startB = CGPoint(x: artRect.minX - aw * 0.06, y: artRect.minY + ah * 0.18)
        let endB = CGPoint(x: artRect.maxX + aw * 0.06, y: artRect.minY + ah * 0.76)
        let c1B = CGPoint(x: artRect.minX + aw * 0.26, y: artRect.minY + ah * 0.84)
        let c2B = CGPoint(x: artRect.minX + aw * 0.66, y: artRect.minY + ah * 0.20)

        let curtain = CGMutablePath()
        curtain.move(to: startB)
        curtain.addCurve(to: endB, control1: c1B, control2: c2B)
        curtain.addLine(to: CGPoint(x: artRect.maxX + aw * 0.06, y: artRect.maxY + ah * 0.04))
        curtain.addCurve(
            to: CGPoint(x: artRect.minX - aw * 0.06, y: artRect.minY + ah * 0.60),
            control1: CGPoint(x: artRect.minX + aw * 0.60, y: artRect.minY + ah * 0.64),
            control2: CGPoint(x: artRect.minX + aw * 0.22, y: artRect.maxY + ah * 0.12)
        )
        curtain.closeSubpath()

        ctx.saveGState()
        ctx.addPath(curtain)
        ctx.clip()
        let rColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.16, green: 0.90, blue: 0.84, alpha: 0.76),
            CGColor(srgbRed: 0.30, green: 0.76, blue: 1.00, alpha: 0.56),
            CGColor(srgbRed: 0.58, green: 0.62, blue: 1.00, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 0.18, green: 0.96, blue: 0.82, alpha: 0.92),
            CGColor(srgbRed: 0.22, green: 0.72, blue: 0.99, alpha: 0.66),
            CGColor(srgbRed: 0.62, green: 0.36, blue: 0.98, alpha: 0.0)
        ]
        if let rg = CGGradient(colorsSpace: colorSpace, colors: rColors as CFArray, locations: [0.0, 0.48, 1.0]) {
            ctx.drawLinearGradient(rg, start: CGPoint(x: artRect.midX, y: artRect.minY + ah * 0.24), end: CGPoint(x: artRect.midX, y: artRect.maxY), options: [])
        }
        ctx.restoreGState()

        let coreBand = CGMutablePath()
        coreBand.move(to: startB)
        coreBand.addCurve(to: endB, control1: c1B, control2: c2B)
        coreBand.addLine(to: CGPoint(x: endB.x, y: endB.y + ah * 0.16))
        coreBand.addCurve(
            to: CGPoint(x: startB.x, y: startB.y + ah * 0.15),
            control1: CGPoint(x: c2B.x - aw * 0.02, y: c2B.y + ah * 0.18),
            control2: CGPoint(x: c1B.x - aw * 0.02, y: c1B.y + ah * 0.17)
        )
        coreBand.closeSubpath()

        ctx.saveGState()
        ctx.addPath(coreBand)
        ctx.clip()
        let coreColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.90, green: 1.00, blue: 0.98, alpha: 0.82),
            CGColor(srgbRed: 0.80, green: 0.95, blue: 1.00, alpha: 0.38),
            CGColor(srgbRed: 0.84, green: 0.80, blue: 1.00, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 0.56, green: 1.0, blue: 0.92, alpha: 0.78),
            CGColor(srgbRed: 0.58, green: 0.90, blue: 1.0, alpha: 0.32),
            CGColor(srgbRed: 0.72, green: 0.65, blue: 1.0, alpha: 0.0)
        ]
        if let coreGrad = CGGradient(colorsSpace: colorSpace, colors: coreColors as CFArray, locations: [0.0, 0.48, 1.0]) {
            ctx.drawLinearGradient(coreGrad, start: CGPoint(x: artRect.midX, y: artRect.minY + ah * 0.24), end: CGPoint(x: artRect.midX - aw * 0.06, y: artRect.minY + ah * 0.74), options: [])
        }
        ctx.restoreGState()
        ctx.restoreGState()

        // 远近双层山峦地平线
        let farHill = CGMutablePath()
        farHill.move(to: CGPoint(x: artRect.minX, y: artRect.minY))
        farHill.addLine(to: CGPoint(x: artRect.minX, y: artRect.minY + ah * 0.20))
        farHill.addCurve(
            to: CGPoint(x: artRect.maxX, y: artRect.minY + ah * 0.30),
            control1: CGPoint(x: artRect.minX + aw * 0.36, y: artRect.minY + ah * 0.12),
            control2: CGPoint(x: artRect.minX + aw * 0.68, y: artRect.minY + ah * 0.40)
        )
        farHill.addLine(to: CGPoint(x: artRect.maxX, y: artRect.minY))
        farHill.closeSubpath()
        ctx.addPath(farHill)
        ctx.setFillColor(
            isLight
                ? CGColor(srgbRed: 0.44, green: 0.60, blue: 0.88, alpha: 0.85)
                : CGColor(srgbRed: 0.10, green: 0.16, blue: 0.36, alpha: 0.80)
        )
        ctx.fillPath()

        let nearRidgeTop = CGMutablePath()
        nearRidgeTop.move(to: CGPoint(x: artRect.minX, y: artRect.minY + ah * 0.25))
        nearRidgeTop.addCurve(
            to: CGPoint(x: artRect.maxX, y: artRect.minY + ah * 0.15),
            control1: CGPoint(x: artRect.minX + aw * 0.32, y: artRect.minY + ah * 0.34),
            control2: CGPoint(x: artRect.minX + aw * 0.66, y: artRect.minY + ah * 0.11)
        )
        let nearHill = CGMutablePath()
        nearHill.addPath(nearRidgeTop)
        nearHill.addLine(to: CGPoint(x: artRect.maxX, y: artRect.minY))
        nearHill.addLine(to: CGPoint(x: artRect.minX, y: artRect.minY))
        nearHill.closeSubpath()
        ctx.addPath(nearHill)
        ctx.setFillColor(
            isLight
                ? CGColor(srgbRed: 0.24, green: 0.38, blue: 0.70, alpha: 0.95)
                : CGColor(srgbRed: 0.032, green: 0.048, blue: 0.138, alpha: 0.96)
        )
        ctx.fillPath()

        strokeLinearGradient(
            ctx, path: nearRidgeTop, lineWidth: max(0.8, aw * 0.011),
            colors: isLight ? [
                CGColor(srgbRed: 0.82, green: 0.99, blue: 1.00, alpha: 0.86),
                CGColor(srgbRed: 0.82, green: 0.88, blue: 1.00, alpha: 0.58),
                CGColor(srgbRed: 1.00, green: 0.86, blue: 0.74, alpha: 0.68)
            ] : [
                CGColor(srgbRed: 0.36, green: 0.96, blue: 0.94, alpha: 0.58),
                CGColor(srgbRed: 0.56, green: 0.68, blue: 1.0, alpha: 0.32),
                CGColor(srgbRed: 0.98, green: 0.68, blue: 0.52, alpha: 0.36)
            ],
            locations: [0.0, 0.55, 1.0],
            start: CGPoint(x: artRect.minX, y: artRect.minY),
            end: CGPoint(x: artRect.maxX, y: artRect.minY),
            colorSpace: colorSpace
        )

        ctx.restoreGState() // artPath

        ctx.addPath(artPath)
        ctx.setStrokeColor(
            isLight
                ? CGColor(srgbRed: 0.42, green: 0.58, blue: 0.86, alpha: 0.24)
                : CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.18)
        )
        ctx.setLineWidth(max(0.8, w * 0.0055))
        ctx.strokePath()

        // 视窗表面柔和镜面掠光
        let sheenColors = [
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: isLight ? 0.38 : 0.19),
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: isLight ? 0.10 : 0.05),
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
        ]
        if let sheenGrad = CGGradient(colorsSpace: colorSpace, colors: sheenColors as CFArray, locations: [0.0, 0.42, 1.0]) {
            ctx.drawLinearGradient(sheenGrad, start: CGPoint(x: winRect.minX, y: winRect.maxY), end: CGPoint(x: winRect.minX + winW * 0.58, y: winRect.minY + winH * 0.25), options: [])
        }

        ctx.restoreGState() // winPath

        strokeLinearGradient(
            ctx, path: winPath, lineWidth: max(1.0, w * 0.017),
            colors: isLight ? [
                CGColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.98),
                CGColor(srgbRed: 0.62, green: 0.86, blue: 1.00, alpha: 0.82),
                CGColor(srgbRed: 0.60, green: 0.68, blue: 0.96, alpha: 0.52),
                CGColor(srgbRed: 0.98, green: 0.76, blue: 0.90, alpha: 0.75)
            ] : [
                CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.94),
                CGColor(srgbRed: 0.58, green: 0.94, blue: 1.0, alpha: 0.62),
                CGColor(srgbRed: 0.48, green: 0.54, blue: 0.96, alpha: 0.28),
                CGColor(srgbRed: 0.98, green: 0.70, blue: 0.88, alpha: 0.52)
            ],
            locations: [0.0, 0.35, 0.70, 1.0],
            start: CGPoint(x: winRect.minX, y: winRect.maxY),
            end: CGPoint(x: winRect.maxX, y: winRect.minY),
            colorSpace: colorSpace
        )

        // 4. 破框灵境星芒与伴生小星芒
        let starCenter = CGPoint(x: winRect.maxX - winW * 0.10, y: winRect.maxY - winH * 0.12)
        let armX = w * 0.102
        let armY = armX * 1.18
        let waist = armX * 0.155

        ctx.saveGState()
        ctx.setBlendMode(isLight ? .normal : .screen)
        let haloColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.75),
            CGColor(srgbRed: 0.36, green: 0.82, blue: 1.00, alpha: 0.32),
            CGColor(srgbRed: 0.62, green: 0.52, blue: 1.00, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 0.90, green: 0.99, blue: 1.0, alpha: 0.85),
            CGColor(srgbRed: 0.38, green: 0.88, blue: 1.0, alpha: 0.34),
            CGColor(srgbRed: 0.62, green: 0.46, blue: 1.0, alpha: 0.0)
        ]
        if let haloRad = CGGradient(colorsSpace: colorSpace, colors: haloColors as CFArray, locations: [0.0, 0.42, 1.0]) {
            ctx.drawRadialGradient(haloRad, startCenter: starCenter, startRadius: 0, endCenter: starCenter, endRadius: armY * 1.95, options: [])
        }
        ctx.restoreGState()

        let starPath = fourPointStarPath(center: starCenter, armX: armX, armY: armY, waist: waist)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -w * 0.009),
            blur: w * 0.024,
            color: isLight
                ? CGColor(srgbRed: 0.14, green: 0.32, blue: 0.68, alpha: 0.44)
                : CGColor(srgbRed: 0.03, green: 0.09, blue: 0.28, alpha: 0.62)
        )
        ctx.addPath(starPath)
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        if !isMicro {
            let subCenter = CGPoint(x: starCenter.x - armX * 1.15, y: starCenter.y - armY * 0.58)
            let subPath = fourPointStarPath(center: subCenter, armX: armX * 0.34, armY: armY * 0.34, waist: waist * 0.36)
            ctx.saveGState()
            if isLight {
                ctx.setShadow(
                    offset: CGSize(width: 0, height: -w * 0.005),
                    blur: w * 0.014,
                    color: CGColor(srgbRed: 0.14, green: 0.32, blue: 0.68, alpha: 0.36)
                )
            }
            ctx.addPath(subPath)
            ctx.setFillColor(
                isLight
                    ? CGColor(srgbRed: 0.96, green: 0.99, blue: 1.0, alpha: 0.96)
                    : CGColor(srgbRed: 0.88, green: 0.99, blue: 1.0, alpha: 0.92)
            )
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.restoreGState() // bgPath

        strokeLinearGradient(
            ctx, path: bgPath, lineWidth: max(1.0, w * 0.016),
            colors: isLight ? [
                CGColor(srgbRed: 0.66, green: 0.80, blue: 0.96, alpha: 0.62),
                CGColor(srgbRed: 0.56, green: 0.72, blue: 0.95, alpha: 0.50),
                CGColor(srgbRed: 0.74, green: 0.62, blue: 0.92, alpha: 0.58)
            ] : [
                CGColor(srgbRed: 0.88, green: 0.96, blue: 1.0, alpha: 0.52),
                CGColor(srgbRed: 0.45, green: 0.62, blue: 0.98, alpha: 0.22),
                CGColor(srgbRed: 0.72, green: 0.42, blue: 0.88, alpha: 0.30)
            ],
            locations: [0.0, 0.5, 1.0],
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY),
            colorSpace: colorSpace
        )

        return ctx.makeImage()
    }
}

private struct AppLogoStyleEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppLogoStyle = .dark
}

public extension EnvironmentValues {
    var appLogoStyle: AppLogoStyle {
        get { self[AppLogoStyleEnvironmentKey.self] }
        set { self[AppLogoStyleEnvironmentKey.self] = newValue }
    }
}

public struct AuraWallLogoView: View {
    @Environment(\.appLogoStyle) private var appLogoStyle
    @Environment(\.colorScheme) private var colorScheme
    public var size: CGFloat = 24
    public var paletteOverride: BrandLogoPalette? = nil

    public init(size: CGFloat = 24, paletteOverride: BrandLogoPalette? = nil) {
        self.size = size
        self.paletteOverride = paletteOverride
    }

    private var effectivePalette: BrandLogoPalette {
        if let paletteOverride {
            return paletteOverride
        }
        return appLogoStyle.resolvedPalette(isDarkInterface: colorScheme == .dark)
    }

    public var body: some View {
        Image(nsImage: AuraWallBrandGraphics.brandLogoImage(pointSize: size, palette: effectivePalette))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

// MARK: - 全局模态弹窗（Sheet）点击外部空白区域自动收起桥接器

public enum SheetOutsideClickEvaluator {
    /// 纯函数判定：给定鼠标点击的全局屏幕坐标，是否属于对当前顶层 Sheet 弹窗外部父窗口遮罩区的有效收起点击
    public static func isOutsideClickEligibleForDismiss(
        mouseScreenLocation: CGPoint,
        sheetFrame: CGRect,
        rootParentWindowFrame: CGRect,
        hasAttachedChildSheet: Bool,
        hasAttachedChildPopover: Bool
    ) -> Bool {
        // 1. 若当前 Sheet 上方还挂载着二级子 Sheet 或 Alert，仅允许最顶层子 Sheet 响应，父级按兵不动
        guard !hasAttachedChildSheet else { return false }
        // 2. 若当前 Sheet 上正挂载着展开的 NSPopover 子浮窗，优先收起浮窗，不误关底层 Sheet
        guard !hasAttachedChildPopover else { return false }
        // 3. 点击必须落在根宿主主窗口范围内（覆盖整个半透明灰白遮罩区，仅避开左上角红黄绿系统窗口控制钮区域）
        guard rootParentWindowFrame.contains(mouseScreenLocation) else { return false }
        let trafficLightsRect = CGRect(
            x: rootParentWindowFrame.minX,
            y: rootParentWindowFrame.maxY - 34,
            width: 92,
            height: 34
        )
        if trafficLightsRect.contains(mouseScreenLocation) {
            return false
        }
        // 4. 点击必须严格位于当前 Sheet 卡片矩形框外部（外扩 2pt 缓冲，防边缘圆角描边误触）
        return !sheetFrame.insetBy(dx: -2, dy: -2).contains(mouseScreenLocation)
    }

    /// 判断事件目标窗口是否归属于当前主窗口家族树（涵盖主窗口自身、_NSSheetDimmingWindow 遮罩子窗口及各级 Sheet）
    @MainActor
    public static func belongsToWindowFamily(target: NSWindow, rootParent: NSWindow) -> Bool {
        var cursor: NSWindow? = target
        var visited = Set<ObjectIdentifier>()
        while let current = cursor {
            let oid = ObjectIdentifier(current)
            if !visited.insert(oid).inserted { break }
            if current === rootParent {
                return true
            }
            cursor = current.sheetParent ?? current.parent
        }
        return false
    }
}

private struct SheetOutsideClickMonitorRepresentable: NSViewRepresentable {
    var onOutsideClick: () -> Void

    func makeNSView(context: Context) -> SheetOutsideClickProbeNSView {
        let view = SheetOutsideClickProbeNSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        view.onOutsideClick = onOutsideClick
        return view
    }

    func updateNSView(_ nsView: SheetOutsideClickProbeNSView, context: Context) {
        nsView.onOutsideClick = onOutsideClick
        nsView.ensureMonitorInstalledIfAttached()
    }
}

private final class SheetOutsideClickProbeNSView: NSView {
    var onOutsideClick: (() -> Void)?
    private var localEventMonitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            removeMonitor()
        }
    }

    func ensureMonitorInstalledIfAttached() {
        if window != nil {
            installMonitorIfNeeded()
        }
    }

    deinit {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    private func installMonitorIfNeeded() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self = self else { return event }
            if self.handleMouseDown(event) {
                // 吞掉遮罩外部空白点击，防止穿透误触父窗口底下的壁纸卡片或按钮
                return nil
            }
            return event
        }
    }

    private func removeMonitor() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    private func handleMouseDown(_ event: NSEvent) -> Bool {
        guard let sheetWin = self.window,
              sheetWin.isVisible,
              let directParent = sheetWin.sheetParent,
              directParent.isVisible else {
            return false
        }

        // 向上追溯最底层根宿主主窗口（兼容二级子 Sheet 点最外圈主窗口空白遮罩同样丝滑收起最顶层子 Sheet）
        var rootParent = directParent
        while let upper = rootParent.sheetParent {
            rootParent = upper
        }

        // 若事件携带了明确窗口引用：
        // - 若点击在该 Sheet 自身挂载的 NSPopover 上，不关 Sheet；
        // - 若点击在主窗口家族树之外的独立窗口（如顶部菜单栏 MenuBarExtraWindow / NSStatusBarWindow / NSOpenPanel），不关 Sheet；
        // - 若点击在 rootParent 自身或 AppKit 自动生成的 _NSSheetDimmingWindow 遮罩子窗口上，belongsToWindowFamily 返回 true 正常进入坐标裁决！
        if let evWin = event.window {
            let cls = evWin.className
            if cls.contains("Popover")
                || cls.contains("StatusBar")
                || cls.contains("MenuBar")
                || evWin.level >= .statusBar
                || (evWin is NSSavePanel) {
                return false
            }
            let inFamily = SheetOutsideClickEvaluator.belongsToWindowFamily(target: evWin, rootParent: rootParent)
            let isDimmingOverlayOnRoot = cls.contains("Dimming")
                || cls.contains("Sheet")
                || rootParent.frame.insetBy(dx: -4, dy: -4).contains(evWin.frame)
            if !inFamily && !isDimmingOverlayOnRoot {
                return false
            }
        }

        let hasChildPopover = (sheetWin.childWindows ?? []).contains { child in
            child.isVisible && child.className.contains("Popover")
        }

        let mouseScreenPt = NSEvent.mouseLocation
        guard SheetOutsideClickEvaluator.isOutsideClickEligibleForDismiss(
            mouseScreenLocation: mouseScreenPt,
            sheetFrame: sheetWin.frame,
            rootParentWindowFrame: rootParent.frame,
            hasAttachedChildSheet: sheetWin.attachedSheet != nil,
            hasAttachedChildPopover: hasChildPopover
        ) else {
            return false
        }

        let callback = self.onOutsideClick
        DispatchQueue.main.async { [weak sheetWin] in
            callback?()
            // 120ms 兜底保护：若外层未显式清空绑定且 Sheet 仍挂在父窗口上，调用原生关闭
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                if let sw = sheetWin, sw.isVisible, let parent = sw.sheetParent {
                    parent.endSheet(sw)
                }
            }
        }
        return true
    }
}

private struct SheetOutsideClickDismissModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let customAction: (() -> Void)?

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            SheetOutsideClickMonitorRepresentable {
                if let customAction {
                    customAction()
                } else {
                    dismiss()
                }
            }
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .opacity(0.001)
        }
    }
}

public extension View {
    /// 使 macOS SwiftUI `.sheet` 模态弹窗支持点击弹窗四周的父窗口空白遮罩区域自动收起
    func dismissSheetOnOutsideClick(_ customDismiss: (() -> Void)? = nil) -> some View {
        modifier(SheetOutsideClickDismissModifier(customAction: customDismiss))
    }

    /// 为复杂图文卡片挂载零侵入 AppKit 原生单双击手势桥接：
    /// - 穿透前景纯展示图像、文本及带 `.help` 悬停提示的徽章胶囊，100% 覆盖整张卡片热区；
    /// - 自动精准避让卡片内所有前景交互控件（`Button`、`Menu`、`NSControl`），确保按钮零延迟响应且连点不误触卡片双击；
    /// - 单击在松开瞬间 0ms 响应（消除 SwiftUI 双手势并存时的 ~355ms 等待粘滞），双击同时采信系统 `NSEvent.clickCount` 与 `doubleClickInterval` 时间窗双保险，完美兼容触控板「三指拖移 + 轻点来点按」。
    func nativeCardClick(
        isEnabled: Bool = true,
        identifier: String? = nil,
        onSingleClick: (() -> Void)? = nil,
        onDoubleClick: (() -> Void)? = nil
    ) -> some View {
        background {
            NativeCardClickProbeRepresentable(
                isEnabled: isEnabled,
                probeIdentifier: identifier,
                onSingleClick: onSingleClick,
                onDoubleClick: onDoubleClick
            )
        }
    }
}

// MARK: - 原生 AppKit 卡片鼠标单双击协调器（穿透前景文本/徽章 · 自动避让子按钮 · 兼容触控板三指拖移双击）

@MainActor
public final class NativeCardClickCoordinator {
    public static let shared = NativeCardClickCoordinator()

    fileprivate struct WeakProbeBox {
        weak var probe: NativeCardClickProbeNSView?
    }

    private var registeredProbes: [ObjectIdentifier: WeakProbeBox] = [:]
    private var localMouseMonitor: Any?

    private weak var activeDownProbe: NativeCardClickProbeNSView?
    private var activeDownLocation: NSPoint = .zero
    private var activeDownClickCount: Int = 0
    private var activeDownModifierFlags: NSEvent.ModifierFlags = []

    /// 当前正在分发的原生卡片点击事件所携带的修饰键（兼容真实键鼠按下/抬起修饰键合并及离线合成 NSEvent 单元测试）
    public private(set) var activeEventModifierFlags: NSEvent.ModifierFlags = []

    private weak var lastClickedProbe: NativeCardClickProbeNSView?
    private var lastClickUpTimestamp: TimeInterval = -100
    private var lastClickUpLocation: NSPoint = .zero
    private var lastClickWasOnChildControl: Bool = false

    private init() {}

    fileprivate func register(_ probe: NativeCardClickProbeNSView) {
        let key = ObjectIdentifier(probe)
        registeredProbes[key] = WeakProbeBox(probe: probe)
        pruneDeadProbesIfNeeded()
        installMonitorIfNeeded()
    }

    fileprivate func unregister(_ probe: NativeCardClickProbeNSView) {
        let key = ObjectIdentifier(probe)
        registeredProbes.removeValue(forKey: key)
        if activeDownProbe === probe {
            activeDownProbe = nil
        }
        if lastClickedProbe === probe {
            lastClickedProbe = nil
        }
        if registeredProbes.isEmpty {
            removeMonitor()
        }
    }

    private func pruneDeadProbesIfNeeded() {
        registeredProbes = registeredProbes.filter { $0.value.probe?.window != nil }
    }

    private func installMonitorIfNeeded() {
        guard localMouseMonitor == nil else { return }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.processMouseEvent(event)
            return event
        }
    }

    private func removeMonitor() {
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
    }

    /// 处理鼠标左键按下与抬起事件（供系统 `localMonitor` 自动回调及离线单元测试确定性调用）
    public func processMouseEvent(_ event: NSEvent) {
        // Control + 左键在 macOS 上等价于唤起右键上下文菜单，绝不当作卡片左键点击
        if event.modifierFlags.contains(.control) {
            activeDownProbe = nil
            return
        }

        guard let window = event.window else { return }
        // 若该窗口当前挂载了模态 Sheet，忽略底层被遮挡父窗口的卡片
        guard window.attachedSheet == nil else {
            activeDownProbe = nil
            return
        }

        // 若窗口上正弹出可见的 NSPopover 子浮窗，主窗口上的首次点击用于收起浮窗，不误触发卡片双击
        let hasVisiblePopover = (window.childWindows ?? []).contains { child in
            child.isVisible && child.className.contains("Popover")
        }
        if hasVisiblePopover {
            activeDownProbe = nil
            return
        }

        let pt = event.locationInWindow

        switch event.type {
        case .leftMouseDown:
            guard let (probe, visibleRect, fullRect) = resolveTargetProbe(at: pt, in: window) else {
                activeDownProbe = nil
                lastClickWasOnChildControl = false
                return
            }
            if isPointInsideInteractiveChildControl(pt, in: window, cardVisibleRect: visibleRect, cardFullRect: fullRect) {
                activeDownProbe = nil
                lastClickWasOnChildControl = true
                return
            }
            activeDownProbe = probe
            activeDownLocation = pt
            activeDownClickCount = event.clickCount
            activeDownModifierFlags = event.modifierFlags

        case .leftMouseUp:
            guard let downProbe = activeDownProbe else { return }
            let downModifiers = activeDownModifierFlags
            activeDownProbe = nil
            activeDownModifierFlags = []

            // 按下与松开之间的位移超过阈值视为拖拽或取消点击
            guard hypot(pt.x - activeDownLocation.x, pt.y - activeDownLocation.y) <= 14.0 else {
                return
            }
            guard let (upProbe, visibleRect, fullRect) = resolveTargetProbe(at: pt, in: window),
                  upProbe === downProbe else {
                return
            }
            if isPointInsideInteractiveChildControl(pt, in: window, cardVisibleRect: visibleRect, cardFullRect: fullRect) {
                lastClickWasOnChildControl = true
                return
            }

            let combinedModifiers = downModifiers.union(event.modifierFlags)
            let isCommandToggle = combinedModifiers.contains(.command)
            let systemDoubleInterval = max(NSEvent.doubleClickInterval, 0.52)
            let isHardwareDouble = !isCommandToggle
                && (event.clickCount >= 2 || activeDownClickCount >= 2)
                && !lastClickWasOnChildControl
            let isTimingDouble = !isCommandToggle
                && (lastClickedProbe === upProbe)
                && !lastClickWasOnChildControl
                && (event.timestamp - lastClickUpTimestamp) >= 0
                && (event.timestamp - lastClickUpTimestamp) <= systemDoubleInterval
                && hypot(pt.x - lastClickUpLocation.x, pt.y - lastClickUpLocation.y) <= 18.0

            activeEventModifierFlags = combinedModifiers
            defer { activeEventModifierFlags = [] }

            if let doubleAction = upProbe.onDoubleClick, (isHardwareDouble || isTimingDouble) {
                lastClickedProbe = nil
                lastClickUpTimestamp = -100
                lastClickWasOnChildControl = false
                upProbe.onSingleClick?()
                doubleAction()
            } else {
                lastClickedProbe = isCommandToggle ? nil : upProbe
                lastClickUpTimestamp = isCommandToggle ? -100 : event.timestamp
                lastClickUpLocation = pt
                lastClickWasOnChildControl = false
                upProbe.onSingleClick?()
            }

        default:
            break
        }
    }

    private func resolveTargetProbe(
        at pointInWindow: NSPoint,
        in window: NSWindow
    ) -> (probe: NativeCardClickProbeNSView, visibleRect: NSRect, fullRect: NSRect)? {
        var bestMatch: (probe: NativeCardClickProbeNSView, visibleRect: NSRect, fullRect: NSRect, area: CGFloat)?

        for (_, box) in registeredProbes {
            guard let probe = box.probe,
                  probe.isClickEnabled,
                  probe.window === window,
                  !probe.isHiddenOrHasHiddenAncestor else {
                continue
            }
            let vis = probe.visibleRect.intersection(probe.bounds)
            guard !vis.isNull, vis.width > 2, vis.height > 2 else { continue }
            let visInWin = probe.convert(vis, to: nil)
            guard visInWin.contains(pointInWindow) else { continue }

            let fullInWin = probe.convert(probe.bounds, to: nil)
            let area = fullInWin.width * fullInWin.height
            if let currentBest = bestMatch {
                if area < currentBest.area {
                    bestMatch = (probe, visInWin, fullInWin, area)
                }
            } else {
                bestMatch = (probe, visInWin, fullInWin, area)
            }
        }

        guard let hit = bestMatch else { return nil }
        return (hit.probe, hit.visibleRect, hit.fullRect)
    }

    /// 精准识别点击坐标是否落在卡片内部的前景交互控件（SwiftUI `Button` / `Menu` / `Toggle` 或 AppKit `NSControl`）上
    private func isPointInsideInteractiveChildControl(
        _ pt: NSPoint,
        in window: NSWindow,
        cardVisibleRect: NSRect,
        cardFullRect: NSRect
    ) -> Bool {
        guard let rootView = window.contentView else { return false }

        // 1. 检查直接 hitTest 命中的原生 AppKit 控件链
        if let hitView = rootView.hitTest(pt) {
            var cursor: NSView? = hitView
            while let current = cursor, current !== rootView {
                if let tf = current as? NSTextField {
                    if tf.isEditable || tf.isSelectable { return true }
                } else if current is NSControl || current is NSTextView {
                    return true
                }
                cursor = current.superview
            }
        }

        // 2. 检查 SwiftUI 在 NSHostingView 内为所有 Button / Menu / Picker 生成的精确焦点框代理视图
        let expandedCardBox = cardFullRect.insetBy(dx: -4, dy: -4)
        func searchInteractiveProxy(in view: NSView) -> Bool {
            guard !view.isHidden else { return false }
            let frameInWin = view.convert(view.bounds, to: nil)
            if frameInWin.width > 0 && frameInWin.height > 0 && !frameInWin.intersects(cardVisibleRect) {
                return false
            }

            let clsName = String(describing: type(of: view))
            let isInteractiveProxy = clsName.contains("FocusRingView")
                || clsName.contains("KeyViewProxy")
                || (view is NSControl && !((view as? NSTextField)?.isEditable == false && !(view is NSButton)))

            if isInteractiveProxy,
               frameInWin.width > 2,
               frameInWin.height > 2,
               expandedCardBox.contains(frameInWin),
               (frameInWin.width < cardFullRect.width - 6 || frameInWin.height < cardFullRect.height - 6),
               frameInWin.insetBy(dx: -2, dy: -2).contains(pt) {
                return true
            }

            for sub in view.subviews {
                if searchInteractiveProxy(in: sub) {
                    return true
                }
            }
            return false
        }

        return searchInteractiveProxy(in: rootView)
    }
}

public final class NativeCardClickProbeNSView: NSView {
    var isClickEnabled: Bool = true
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    public override var isOpaque: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            NativeCardClickCoordinator.shared.register(self)
        } else {
            NativeCardClickCoordinator.shared.unregister(self)
        }
    }
}

private struct NativeCardClickProbeRepresentable: NSViewRepresentable {
    let isEnabled: Bool
    let probeIdentifier: String?
    let onSingleClick: (() -> Void)?
    let onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> NativeCardClickProbeNSView {
        let view = NativeCardClickProbeNSView()
        view.identifier = probeIdentifier.map { NSUserInterfaceItemIdentifier($0) }
        view.isClickEnabled = isEnabled
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: NativeCardClickProbeNSView, context: Context) {
        nsView.identifier = probeIdentifier.map { NSUserInterfaceItemIdentifier($0) }
        nsView.isClickEnabled = isEnabled
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
        if nsView.window != nil {
            NativeCardClickCoordinator.shared.register(nsView)
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: NativeCardClickProbeNSView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else {
            return .zero
        }
        return CGSize(width: max(0, width), height: max(0, height))
    }

    static func dismantleNSView(_ nsView: NativeCardClickProbeNSView, coordinator: ()) {
        NativeCardClickCoordinator.shared.unregister(nsView)
    }
}

// MARK: - 零命中干扰的轻量自适应网格容器内宽探针（供二维方向键跨行框选实时解算真实列数）

public struct GridContainerWidthProbe: View {
    public let onWidthChange: (CGFloat) -> Void
    @State private var lastReportedWidth: CGFloat = 0

    public init(onWidthChange: @escaping (CGFloat) -> Void) {
        self.onWidthChange = onWidthChange
    }

    public var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear {
                    reportIfNeeded(proxy.size.width)
                }
                .onChange(of: proxy.size.width) { _, newWidth in
                    reportIfNeeded(newWidth)
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func reportIfNeeded(_ width: CGFloat) {
        guard width > 1, abs(width - lastReportedWidth) > 0.5 else { return }
        lastReportedWidth = width
        onWidthChange(width)
    }
}
