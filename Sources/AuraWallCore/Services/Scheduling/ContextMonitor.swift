import Foundation
import AppKit
import CoreGraphics
import IOKit.ps

// MARK: - 多维系统环境实时感知器

@MainActor
public final class ContextMonitor {
    public private(set) var currentSnapshot: EnvironmentSnapshot
    public var onEnvironmentChanged: ((EnvironmentSnapshot, String) -> Void)?
    /// 当用户在 macOS 调度中心切换桌面空间（Spaces）时触发
    public var onActiveSpaceChanged: (() -> Void)?

    /// 可选手动天气模拟覆盖（方便用户一键预览测试雨天/雪天等氛围规则，nil 表示使用真实天气）
    public var simulatedWeatherOverride: WeatherConditionType? {
        didSet { refreshSnapshot(reason: "天气状态更新") }
    }

    /// 天气查询城市名（可在偏好设置中自定义，默认 Beijing / Shanghai）
    public var weatherCityQuery: String {
        get { UserDefaults.standard.string(forKey: "AuraWall.WeatherCity") ?? "Shanghai" }
        set {
            UserDefaults.standard.set(newValue, forKey: "AuraWall.WeatherCity")
            Task { await fetchLiveWeather(force: true) }
        }
    }

    private var lastNonSelfAppName: String = ""
    private var lastNonSelfBundleId: String = ""
    private var appFocusDebounceTask: Task<Void, Never>?
    private var minuteHeartbeatTimer: Timer?

    private var cachedWeather: WeatherConditionType = .clear
    private var cachedTempCelsius: Double? = nil
    private var cachedLocationLabel: String = "上海"
    private var lastWeatherFetchTime: Date?

    private var observers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    public init() {
        self.currentSnapshot = EnvironmentSnapshot()
        self.captureInitialAppFocus()
        self.currentSnapshot = buildSnapshot()
    }

    public func startMonitoring() {
        stopMonitoring()

        // 1. 监听 macOS 浅色 / 深色外观切换
        let themeObs = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshSnapshot(reason: "系统深浅色外观切换")
            }
        }
        distributedObservers.append(themeObs)

        // 2. 监听多显示器热插拔与分辨率变化
        let screenObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshSnapshot(reason: "显示器连接状态变更")
            }
        }
        observers.append(screenObs)

        let wsCenter = NSWorkspace.shared.notificationCenter

        // 3. 监听系统睡眠唤醒
        let wakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshSnapshot(reason: "系统唤醒")
                await self?.fetchLiveWeather(force: false)
            }
        }
        workspaceObservers.append(wakeObs)

        // 4. 监听前台应用切换（内置 3.5 秒驻留防抖，且忽略切换到 AuraWall 自身，杜绝 Cmd+Tab 闪烁）
        let appActivateObs = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.activationPolicy == .regular else { return }
            let name = app.localizedName ?? ""
            let bundleId = app.bundleIdentifier ?? ""
            Task { @MainActor in
                self?.handleFrontmostAppActivated(name: name, bundleId: bundleId)
            }
        }
        workspaceObservers.append(appActivateObs)

        // 5. 监听应用启动与退出（供“应用正在运行期间”条件判定）
        for noteName in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let obs = wsCenter.addObserver(forName: noteName, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshSnapshot(reason: "运行中应用列表变更")
                }
            }
            workspaceObservers.append(obs)
        }

        // 6. 监听 macOS 多桌面空间（Spaces）切换，在未开启系统「在所有空间中显示」时自动同步接管壁纸
        let spaceObs = wsCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onActiveSpaceChanged?()
            }
        }
        workspaceObservers.append(spaceObs)

        // 7. 每 30 秒轻量心跳：检测时间段跨界、电源切换与定期天气更新
        minuteHeartbeatTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshSnapshot(reason: "定时环境巡检", alwaysNotifyOnMinuteChange: true)
                await self?.fetchLiveWeather(force: false)
            }
        }

        // 首次异步获取实时天气
        Task {
            await fetchLiveWeather(force: true)
        }
    }

    public func stopMonitoring() {
        minuteHeartbeatTimer?.invalidate()
        minuteHeartbeatTimer = nil
        appFocusDebounceTask?.cancel()
        appFocusDebounceTask = nil

        for obs in observers { NotificationCenter.default.removeObserver(obs) }
        observers.removeAll()

        for obs in distributedObservers { DistributedNotificationCenter.default().removeObserver(obs) }
        distributedObservers.removeAll()

        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { wsCenter.removeObserver(obs) }
        workspaceObservers.removeAll()
    }

    /// 强制刷新一次当前环境快照
    public func forceRefresh() {
        refreshSnapshot(reason: "手动刷新", forceCallback: true)
    }

    // MARK: - 内部状态采集与防抖

    private func captureInitialAppFocus() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.activationPolicy == .regular {
            let myBundle = Bundle.main.bundleIdentifier ?? "com.aurawall.macos"
            let ignoredSystemApps: Set<String> = ["UserNotificationCenter", "ControlCenter", "NotificationCenter"]
            let name = front.localizedName ?? ""
            if front.bundleIdentifier != myBundle && name != "AuraWall" && !ignoredSystemApps.contains(name) {
                lastNonSelfAppName = name
                lastNonSelfBundleId = front.bundleIdentifier ?? ""
            }
        }
    }

    private func handleFrontmostAppActivated(name: String, bundleId: String) {
        let myBundle = Bundle.main.bundleIdentifier ?? "com.aurawall.macos"
        let ignoredSystemApps: Set<String> = ["UserNotificationCenter", "ControlCenter", "NotificationCenter"]
        // 若用户只是点开 AuraWall 菜单栏、主窗口或系统权限弹窗，保持上一个工作软件焦点
        guard bundleId != myBundle && name != "AuraWall" && !ignoredSystemApps.contains(name) else { return }
        guard name != lastNonSelfAppName || bundleId != lastNonSelfBundleId else { return }

        appFocusDebounceTask?.cancel()
        appFocusDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000) // 3.5 秒防抖驻留确认
            guard !Task.isCancelled, let self = self else { return }
            self.lastNonSelfAppName = name
            self.lastNonSelfBundleId = bundleId
            self.refreshSnapshot(reason: "前台焦点切换至 \(name)")
        }
    }

    private func refreshSnapshot(
        reason: String,
        alwaysNotifyOnMinuteChange: Bool = false,
        forceCallback: Bool = false
    ) {
        let previous = currentSnapshot
        let updated = buildSnapshot()
        currentSnapshot = updated

        let calendar = Calendar.current
        let prevMinute = calendar.component(.hour, from: previous.timestamp) * 60 + calendar.component(.minute, from: previous.timestamp)
        let newMinute = calendar.component(.hour, from: updated.timestamp) * 60 + calendar.component(.minute, from: updated.timestamp)

        var semanticDiffers: Bool {
            previous.appearance != updated.appearance ||
            previous.screens != updated.screens ||
            previous.activeTopologies != updated.activeTopologies ||
            previous.frontmostAppName != updated.frontmostAppName ||
            previous.frontmostBundleId != updated.frontmostBundleId ||
            previous.runningAppNames != updated.runningAppNames ||
            previous.weather != updated.weather ||
            previous.powerMode != updated.powerMode
        }

        if forceCallback || semanticDiffers || (alwaysNotifyOnMinuteChange && prevMinute != newMinute) {
            onEnvironmentChanged?(updated, reason)
        }
    }

    private func buildSnapshot() -> EnvironmentSnapshot {
        let appearance = Self.detectSystemAppearance()
        let screens = Self.detectConnectedScreens()
        let topologies = Self.deriveTopologies(from: screens)
        let (powerMode, batteryPct) = Self.detectPowerState()

        var runningNames = Set<String>()
        var runningBundles = Set<String>()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let n = app.localizedName, !n.isEmpty { runningNames.insert(n) }
            if let b = app.bundleIdentifier, !b.isEmpty { runningBundles.insert(b) }
        }

        let effectiveWeather = simulatedWeatherOverride ?? cachedWeather

        return EnvironmentSnapshot(
            timestamp: Date(),
            appearance: appearance,
            screens: screens,
            activeTopologies: topologies,
            frontmostAppName: lastNonSelfAppName,
            frontmostBundleId: lastNonSelfBundleId,
            runningAppNames: runningNames,
            runningBundleIds: runningBundles,
            weather: effectiveWeather,
            temperatureCelsius: cachedTempCelsius,
            weatherLocationName: simulatedWeatherOverride != nil ? "\(cachedLocationLabel) (模拟)" : cachedLocationLabel,
            powerMode: powerMode,
            batteryPercentage: batteryPct
        )
    }

    // MARK: - macOS 原生硬件与系统状态探测

    public static func detectSystemAppearance() -> SystemAppearanceMode {
        if let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle"),
           style.lowercased() == "dark" {
            return .dark
        }
        if let app = NSApp {
            let match = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            if match == .darkAqua { return .dark }
        }
        return .light
    }

    public static func detectConnectedScreens() -> [ConnectedScreenInfo] {
        var list: [ConnectedScreenInfo] = []
        for (idx, screen) in NSScreen.screens.enumerated() {
            let screenNumber = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? UInt32(idx)
            let isBuiltIn = CGDisplayIsBuiltin(screenNumber) != 0
            let scale = screen.backingScaleFactor
            let pw = Int(round(screen.frame.width * scale))
            let ph = Int(round(screen.frame.height * scale))
            let id = "\(screenNumber)_\(screen.localizedName)"
            list.append(ConnectedScreenInfo(
                id: id,
                localizedName: screen.localizedName,
                pixelWidth: max(1, pw),
                pixelHeight: max(1, ph),
                isBuiltIn: isBuiltIn
            ))
        }
        return list
    }

    public static func deriveTopologies(from screens: [ConnectedScreenInfo]) -> Set<DisplayTopologyMode> {
        var modes = Set<DisplayTopologyMode>()
        if screens.isEmpty {
            modes.insert(.builtInOnly)
            return modes
        }
        if screens.count == 1 && screens[0].isBuiltIn {
            modes.insert(.builtInOnly)
        }
        if screens.contains(where: { !$0.isBuiltIn }) {
            modes.insert(.externalConnected)
        }
        if screens.contains(where: { $0.aspectCategory == .ultrawide }) {
            modes.insert(.ultrawideConnected)
        }
        if screens.count >= 2 {
            modes.insert(.multiDisplay)
        }
        return modes
    }

    public static func detectPowerState() -> (PowerSourceMode, Int?) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
              !sources.isEmpty else {
            return (.acPower, nil)
        }

        var mode: PowerSourceMode = .acPower
        var percentage: Int? = nil

        for ps in sources {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                if state == (kIOPSBatteryPowerValue as String) {
                    mode = .battery
                }
            }
            if let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
               let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
               maxCap > 0 {
                percentage = Int(round(Double(cur) * 100.0 / Double(maxCap)))
            }
        }
        return (mode, percentage)
    }

    // MARK: - 免 Key 轻量实时天气获取（Open-Meteo，30 分钟缓存）

    public func fetchLiveWeather(force: Bool) async {
        if !force, let last = lastWeatherFetchTime, Date().timeIntervalSince(last) < 1800 {
            return
        }
        lastWeatherFetchTime = Date()
        let city = weatherCityQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !city.isEmpty else { return }

        do {
            let encodedCity = city.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "Shanghai"
            guard let geoURL = URL(string: "https://geocoding-api.open-meteo.com/v1/search?name=\(encodedCity)&count=1&language=zh&format=json") else {
                return
            }
            var geoReq = URLRequest(url: geoURL)
            geoReq.timeoutInterval = 6.0

            let (geoData, _) = try await URLSession.shared.data(for: geoReq)
            struct GeoResp: Decodable {
                struct Item: Decodable {
                    let name: String
                    let latitude: Double
                    let longitude: Double
                }
                let results: [Item]?
            }
            guard let geo = try? JSONDecoder().decode(GeoResp.self, from: geoData),
                  let loc = geo.results?.first else { return }

            guard let weatherURL = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(loc.latitude)&longitude=\(loc.longitude)&current=temperature_2m,weather_code") else {
                return
            }
            var wReq = URLRequest(url: weatherURL)
            wReq.timeoutInterval = 6.0
            let (wData, _) = try await URLSession.shared.data(for: wReq)

            struct ForecastResp: Decodable {
                struct Current: Decodable {
                    let temperature_2m: Double
                    let weather_code: Int
                }
                let current: Current
            }
            if let forecast = try? JSONDecoder().decode(ForecastResp.self, from: wData) {
                self.cachedLocationLabel = loc.name
                self.cachedTempCelsius = forecast.current.temperature_2m
                self.cachedWeather = Self.mapWMOWeatherCode(forecast.current.weather_code)
                self.refreshSnapshot(reason: "实时天气更新 (\(loc.name))")
            }
        } catch {
            // 离线无网络环境静默保持上次天气，不影响任何本地功能
        }
    }

    public static func mapWMOWeatherCode(_ code: Int) -> WeatherConditionType {
        switch code {
        case 0, 1:
            return .clear
        case 2, 3:
            return .cloudy
        case 45, 48:
            return .foggy
        case 71...77, 85, 86:
            return .snowy
        case 51...67, 80...82, 95...99:
            return .rainy
        default:
            return .clear
        }
    }
}
