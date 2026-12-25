import Foundation
import AppKit

// MARK: - macOS 原生多显示器壁纸渲染器

@MainActor
public final class WallpaperApplier {
    public static let shared = WallpaperApplier()

    private init() {}

    /// 为单个 NSScreen 设置桌面壁纸（支持充满裁剪 / 完整适应+主色调氛围留白 / 居中）
    @discardableResult
    public func applyWallpaper(
        fileURL: URL,
        primaryHex: String,
        scalingMode: WallpaperScalingMode,
        preferDarkBackdrop: Bool,
        to screen: NSScreen
    ) -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return false
        }

        var options: [NSWorkspace.DesktopImageOptionKey: Any] = [:]
        let baseColor = NSColor(hexString: primaryHex) ?? NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1.0)
        let backdropColor = baseColor.ambientBackdropColor(preferDark: preferDarkBackdrop)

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

        let effectiveURL = resolveRefreshableURLIfNeeded(for: fileURL, screen: screen)

        do {
            try NSWorkspace.shared.setDesktopImageURL(effectiveURL, for: screen, options: options)
            return true
        } catch {
            return false
        }
    }

    /// 为所有当前连接的显示器统一应用同一张壁纸
    @discardableResult
    public func applyWallpaperToAllScreens(
        fileURL: URL,
        primaryHex: String,
        scalingMode: WallpaperScalingMode,
        preferDarkBackdrop: Bool
    ) -> Bool {
        var allSucceeded = true
        for screen in NSScreen.screens {
            let ok = applyWallpaper(
                fileURL: fileURL,
                primaryHex: primaryHex,
                scalingMode: scalingMode,
                preferDarkBackdrop: preferDarkBackdrop,
                to: screen
            )
            if !ok { allSucceeded = false }
        }
        return allSucceeded
    }

    /// 根据 ConnectedScreenInfo ID 查找对应的原生 NSScreen
    public func findNSScreen(matching info: ConnectedScreenInfo) -> NSScreen? {
        for (idx, screen) in NSScreen.screens.enumerated() {
            let screenNumber = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? UInt32(idx)
            let id = "\(screenNumber)_\(screen.localizedName)"
            if id == info.id {
                return screen
            }
        }
        return NSScreen.screens.first(where: { $0.localizedName == info.localizedName })
    }

    /// 规避 macOS Dock 缓存：当用户对当前正在显示的同一张图片切换缩放模式（如从充满切换为适应留白）时，
    /// 通过轻量软链接别名确保系统立即刷新渲染参数
    private func resolveRefreshableURLIfNeeded(for fileURL: URL, screen: NSScreen) -> URL {
        guard let currentURL = NSWorkspace.shared.desktopImageURL(for: screen) else {
            return fileURL
        }
        let currentStandard = currentURL.resolvingSymlinksInPath().standardizedFileURL
        let targetStandard = fileURL.resolvingSymlinksInPath().standardizedFileURL
        guard currentStandard == targetStandard else {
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
}
