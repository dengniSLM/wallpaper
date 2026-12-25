import SwiftUI
import AppKit

// MARK: - 异步硬件降采样缩略图视图（滚动自动取消 + 主色氛围骨架屏）

public struct AsyncThumbnailView: View {
    public let fileURL: URL
    public let fileHash: String
    public let primaryHex: String
    public let tier: ThumbnailCache.Tier
    public var contentMode: ContentMode = .fill

    @State private var loadedImage: NSImage? = nil

    public init(
        fileURL: URL,
        fileHash: String,
        primaryHex: String,
        tier: ThumbnailCache.Tier = .grid,
        contentMode: ContentMode = .fill
    ) {
        self.fileURL = fileURL
        self.fileHash = fileHash
        self.primaryHex = primaryHex
        self.tier = tier
        self.contentMode = contentMode
    }

    public var body: some View {
        let memCached = loadedImage ?? ThumbnailCache.shared.cachedInMemory(fileHash: fileHash, tier: tier)
        ZStack {
            // 主色调柔和渐变骨架底色，杜绝加载白屏闪烁
            LinearGradient(
                colors: [
                    Color(hex: primaryHex).opacity(0.55),
                    Color(hex: primaryHex).opacity(0.22)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let img = memCached {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .task(id: "\(fileHash)_\(tier.rawValue)") {
            if ThumbnailCache.shared.cachedInMemory(fileHash: fileHash, tier: tier) != nil {
                return
            }
            let result = await ThumbnailCache.shared.thumbnail(for: fileURL, fileHash: fileHash, tier: tier)
            if !Task.isCancelled {
                loadedImage = result
            }
        }
    }
}

// MARK: - 12 标准色系圆点选择器组件

public struct ColorDotButton: View {
    public let category: StandardColorCategory
    public let isSelected: Bool
    public let action: () -> Void

    @State private var isHovering = false

    public init(category: StandardColorCategory, isSelected: Bool, action: @escaping () -> Void) {
        self.category = category
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(category.swatchColor)
                    .frame(width: 15, height: 15)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                category == .white ? Color.primary.opacity(0.25) : Color.white.opacity(0.18),
                                lineWidth: 1
                            )
                    )
                    .shadow(
                        color: isSelected ? category.swatchColor.opacity(0.65) : .clear,
                        radius: 4, x: 0, y: 1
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
                        ? Color.accentColor.opacity(0.18)
                        : (isHovering ? Color.primary.opacity(0.07) : Color.primary.opacity(0.04))
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                        lineWidth: 1
                    )
            )
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.82))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { isHovering = $0 }
    }
}

// MARK: - 毛玻璃微立体卡片修饰器

public struct GlassCardModifier: ViewModifier {
    public var cornerRadius: CGFloat = 14
    public var isHighlighted: Bool = false

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isHighlighted ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.09),
                        lineWidth: isHighlighted ? 1.5 : 1
                    )
            )
            .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 3)
    }
}

public extension View {
    func glassCard(cornerRadius: CGFloat = 14, isHighlighted: Bool = false) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, isHighlighted: isHighlighted))
    }
}

// MARK: - 状态呼吸指示圆点

public struct PulseDotView: View {
    public let color: Color
    @State private var pulsing = false

    public init(color: Color = .green) {
        self.color = color
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.28))
                .frame(width: 12, height: 12)
                .scaleEffect(pulsing ? 1.25 : 0.85)
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }
}

// MARK: - 全局悬浮轻提示 Toast 胶囊

public struct ToastBannerView: View {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(.ultraThickMaterial)
                .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 6)
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }
}
