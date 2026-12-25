import SwiftUI
import AppKit

// MARK: - 偏好设置与存储/目录/缓存管理页

public struct SettingsView: View {
    @Bindable var coordinator: AppCoordinator
    public var onRequestBindFolder: () -> Void

    @State private var managedPathDisplay: String = StorageService.shared.managedLibraryDirectory.path
    @State private var weatherCityInput: String = ""
    @State private var cacheBytes: Int64 = 0
    @State private var launchAtLogin: Bool = false

    public init(coordinator: AppCoordinator, onRequestBindFolder: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onRequestBindFolder = onRequestBindFolder
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("偏好设置与存储管理")
                    .font(.system(size: 20, weight: .bold))

                generalAndPowerSection
                storageAndFoldersSection
                weatherAndPerformanceSection
            }
            .padding(22)
        }
        .onAppear {
            weatherCityInput = coordinator.contextMonitor.weatherCityQuery
            launchAtLogin = coordinator.launchAtLoginEnabled
            refreshCacheSize()
        }
    }

    // MARK: - 1. 常规启动与续航策略

    private var generalAndPowerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("常规与电源续航", systemImage: "gearshape.2.fill")
                .font(.system(size: 14, weight: .semibold))

            Toggle("登录 macOS 时自动启动并驻留顶部菜单栏", isOn: Binding(
                get: { launchAtLogin },
                set: { val in
                    launchAtLogin = val
                    coordinator.setLaunchAtLogin(val)
                }
            ))
            .font(.system(size: 13))

            Toggle("使用电池供电时智能延长 2 倍自动轮换间隔（降低后台能耗）", isOn: $coordinator.batteryPowerSaverEnabled)
                .font(.system(size: 13))

            HStack {
                Text("补充或恢复内置精选 4K 艺术演示壁纸集：")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    coordinator.importBuiltInDemoWallpapers(applyFirstToDesktop: false)
                } label: {
                    Label("生成/导入精选 4K 演示集", systemImage: "wand.and.stars")
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - 2. 混合存储：托管图库目录与外部实时监听目录

    private var storageAndFoldersSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("混合图库目录管理", systemImage: "externaldrive.fill.badge.checkmark")
                .font(.system(size: 14, weight: .semibold))

            // 托管目录
            VStack(alignment: .leading, spacing: 6) {
                Text("托管图库目录（存放拖拽导入与网页插件下载的原图）：")
                    .font(.system(size: 12, weight: .medium))
                HStack(spacing: 8) {
                    Text(managedPathDisplay)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))

                    Button("在 Finder 打开") {
                        NSWorkspace.shared.open(StorageService.shared.managedLibraryDirectory)
                    }
                    .controlSize(.small)

                    Button("更改目录...") {
                        chooseCustomManagedDirectory()
                    }
                    .controlSize(.small)
                }
            }

            Divider().opacity(0.5)

            // 外部绑定监听目录
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("外部实时监听壁纸文件夹（FSEvents 零空间占用原位引用）")
                            .font(.system(size: 12, weight: .medium))
                        Text("文件夹内新增或删除图片时自动同步至图库，并将子目录名映射为标签。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        coordinator.syncAllWatchedFolders(silent: false)
                    } label: {
                        Label("立即全量同步", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)

                    Button {
                        onRequestBindFolder()
                    } label: {
                        Label("添加监听目录", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if coordinator.watchedFolders.isEmpty {
                    Text("暂未绑定外部壁纸文件夹")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(coordinator.watchedFolders, id: \.id) { folder in
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                Text(folder.folderPath)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text("已索引 \(folder.indexedCount) 张")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)

                            Button("打开") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: folder.folderPath))
                            }
                            .controlSize(.mini)

                            Button("解绑", role: .destructive) {
                                coordinator.removeWatchedFolder(folder)
                            }
                            .controlSize(.mini)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
                    }
                }
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - 3. 实时天气定位与缩略图缓存清理

    private var weatherAndPerformanceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("实时天气地区与缩略图性能缓存", systemImage: "bolt.shield.fill")
                .font(.system(size: 14, weight: .semibold))

            HStack(spacing: 10) {
                Text("天气感知城市（英文或拼音，如 Shanghai / Beijing / Shenzhen）：")
                    .font(.system(size: 12))
                TextField("城市名", text: $weatherCityInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .controlSize(.small)
                    .onSubmit {
                        saveWeatherCity()
                    }
                Button("更新并刷新天气") {
                    saveWeatherCity()
                }
                .controlSize(.small)
                Spacer()
            }

            Divider().opacity(0.5)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("硬件降采样缩略图磁盘缓存")
                        .font(.system(size: 12, weight: .medium))
                    Text("当前磁盘缓存占用：\(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))（清理后浏览时将按需重新极速生成）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("清理缩略图缓存") {
                    Task {
                        await ThumbnailCache.shared.clearAllCaches()
                        refreshCacheSize()
                        await MainActor.run {
                            coordinator.showToast("已清理所有缩略图缓存")
                        }
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    private func saveWeatherCity() {
        let trimmed = weatherCityInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.contextMonitor.weatherCityQuery = trimmed
        coordinator.showToast("正在刷新「\(trimmed)」实时天气...")
    }

    private func refreshCacheSize() {
        Task {
            let bytes = await ThumbnailCache.shared.diskCacheSizeBytes()
            await MainActor.run {
                cacheBytes = bytes
            }
        }
    }

    private func chooseCustomManagedDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择托管壁纸图库存储文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            StorageService.shared.setCustomManagedLibraryDirectory(url)
            managedPathDisplay = StorageService.shared.managedLibraryDirectory.path
            coordinator.showToast("已更新托管图库目录")
        }
    }
}
