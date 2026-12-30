import SwiftUI
import AppKit
import QuickLookUI
import AuraWallCore

// MARK: - macOS 应用生命周期代理（实现关闭主窗口不退出后台，平时优雅驻留顶部菜单栏）

@MainActor
final class AuraWallAppDelegate: NSObject, NSApplicationDelegate {
    private var windowCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // 监听窗口关闭：当所有普通管理窗口关闭后，自动切换为菜单栏后台常驻模式（不占 Dock 图标）
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let hasVisibleMainWin = NSApp.windows.contains { win in
                    win.isVisible && win.canBecomeMain && win.level == .normal
                }
                if !hasVisibleMainWin {
                    QuickLookPreviewCoordinator.shared.closePreviewPanelIfVisible()
                    NSApp.setActivationPolicy(.accessory)
                    WallpaperApplier.shared.ensureDesktopOverlaysVisible()
                }
            }
        }
    }

    // MARK: - 转发 macOS 系统级 Quick Look (空格快速预览) 响应者链控制权

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        QuickLookPreviewCoordinator.shared.acceptsPreviewPanelControl(panel)
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        QuickLookPreviewCoordinator.shared.beginPreviewPanelControl(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        QuickLookPreviewCoordinator.shared.endPreviewPanelControl(panel)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭主管理窗口后继续在顶部菜单栏常驻执行自动壁纸规则与接收浏览器插件采集
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        WallpaperApplier.shared.ensureDesktopOverlaysVisible()
        return true
    }
}

// MARK: - AuraWall 原生应用主入口

@main
struct AuraWallMainApp: App {
    @NSApplicationDelegateAdaptor(AuraWallAppDelegate.self) private var appDelegate
    @State private var coordinator: AppCoordinator
    @Environment(\.openWindow) private var openWindow

    init() {
        Self.enforceSingleRunningInstanceIfNeeded()
        _coordinator = State(initialValue: AppCoordinator())
    }

    /// 单实例进程互斥守卫：防止双开产生多个后台定时轮播任务（预留 250ms 宽限期兼容 pkill 热重启切换）
    private static func enforceSingleRunningInstanceIfNeeded() {
        guard let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else { return }
        let currentPID = ProcessInfo.processInfo.processIdentifier

        let findOtherLiveInstances = {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).filter { app in
                app.processIdentifier != currentPID && !app.isTerminated
            }
        }

        var others = findOtherLiveInstances()
        guard !others.isEmpty else { return }

        Thread.sleep(forTimeInterval: 0.25)
        others = findOtherLiveInstances()
        guard let existing = others.first else { return }

        existing.activate(options: [.activateAllWindows])
        exit(0)
    }

    var body: some Scene {
        // 1. 独立主管理窗口（图库筛选、智能规则编排、网页原图采集中心、统一设置中心）
        Window("AuraWall · 灵境壁纸管理", id: "main-window") {
            MainWindowView(coordinator: coordinator)
        }
        .defaultSize(width: 1360, height: 840)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(after: .newItem) {
                Button("绑定本地监听文件夹...") {
                    bringMainWindowToFront()
                    coordinator.presentBindFolderPanel()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("导入图片到托管图库...") {
                    bringMainWindowToFront()
                    coordinator.presentImportImagesPanel()
                }
                .keyboardShortcut("i", modifiers: .command)
            }

            CommandGroup(after: .toolbar) {
                Button("刷新当前页面") {
                    bringMainWindowToFront()
                    coordinator.refreshCurrentPage()
                }
                .keyboardShortcut("r", modifiers: .command)
            }

            CommandGroup(replacing: .appSettings) {
                Button("设置...") {
                    coordinator.openSettings()
                    bringMainWindowToFront()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        // 2. 顶部菜单栏常驻快捷面板（采用专属单色镂空灵境视窗状态栏模板图标）
        MenuBarExtra {
            MenuBarPopoverView(
                coordinator: coordinator,
                onOpenMainWindow: {
                    bringMainWindowToFront()
                },
                onOpenSettings: {
                    coordinator.openSettings()
                    bringMainWindowToFront()
                }
            )
            .preferredColorScheme(coordinator.appAppearanceMode.preferredColorScheme)
            .environment(\.appLogoStyle, coordinator.appLogoStyle)
        } label: {
            Image(nsImage: AuraWallBrandGraphics.menuBarTemplateImage())
                .accessibilityLabel("AuraWall")
        }
        .menuBarExtraStyle(.window)
    }

    private func bringMainWindowToFront() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main-window")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NSApp.activate(ignoringOtherApps: true)
            for win in NSApp.windows where win.canBecomeMain {
                win.makeKeyAndOrderFront(nil)
            }
        }
    }
}

