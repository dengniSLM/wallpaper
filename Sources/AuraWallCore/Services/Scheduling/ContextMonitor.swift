import Foundation
import AppKit
import CoreGraphics
import CoreLocation
import Observation
import IOKit.ps

// MARK: - CoreLocation 异步委托桥接器

private final class LocationDelegateProxy: NSObject, CLLocationManagerDelegate {
    var onAuthorizationChanged: ((CLAuthorizationStatus) -> Void)?
    var onLocationsUpdated: (([CLLocation]) -> Void)?
    var onFailed: ((Error) -> Void)?

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.onAuthorizationChanged?(status)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !locations.isEmpty else { return }
        Task { @MainActor in
            self.onLocationsUpdated?(locations)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.onFailed?(error)
        }
    }
}

// MARK: - 多维系统环境实时感知器

@MainActor
@Observable
public final class ContextMonitor {
    /// 实时天气拉取缓存周期（30 分钟）
    public static let weatherRefreshIntervalSeconds: TimeInterval = 1800
    /// 系统自动定位坐标校准周期（7 天，期间直接复用本地缓存坐标刷新天气，零后台定位开销）
    public static let autoLocationRefreshIntervalSeconds: TimeInterval = 7 * 24 * 3600

    /// 常用国内外核心城市快捷候选（供手动指定城市模式一键快选）
    public static let popularCities: [(label: String, query: String)] = [
        ("北京", "北京"),
        ("上海", "上海"),
        ("广州", "广州"),
        ("深圳", "深圳"),
        ("杭州", "杭州"),
        ("成都", "成都"),
        ("南京", "南京"),
        ("武汉", "武汉"),
        ("西安", "西安"),
        ("东京", "Tokyo")
    ]

    @ObservationIgnored public let isInMemoryOnly: Bool
    public private(set) var currentSnapshot: EnvironmentSnapshot
    @ObservationIgnored public var onEnvironmentChanged: ((EnvironmentSnapshot, String) -> Void)?
    /// 当用户在 macOS 调度中心切换桌面空间（Spaces）时触发
    @ObservationIgnored public var onActiveSpaceChanged: (() -> Void)?

    /// 可选手动天气模拟覆盖（方便用户一键预览测试雨天/雪天等氛围规则，nil 表示使用真实天气）
    public var simulatedWeatherOverride: WeatherConditionType? {
        didSet { refreshSnapshot(reason: "天气状态更新") }
    }

    /// 可选测试/模拟用显示器列表覆盖（nil 表示实时探测真实连接的 NSScreen）
    public var simulatedScreensOverride: [ConnectedScreenInfo]? {
        didSet { refreshSnapshot(reason: "模拟显示器拓扑变更", forceCallback: true) }
    }

    /// 可选测试/模拟用各显示器桌面空间（Spaces）拓扑覆盖（Key: ConnectedScreenInfo.id）
    public var simulatedSpacesOverride: [String: [DesktopSpaceInfo]]? {
        didSet {
            currentSnapshot = buildSnapshot()
        }
    }

    /// 地理位置获取模式（默认优先自动定位，未授权前平滑使用备用城市兜底）
    public private(set) var locationMode: WeatherLocationMode = .autoLocation
    /// 当前 macOS 系统定位权限与服务可用状态
    public private(set) var locationAuthState: WeatherLocationAuthState = .notDetermined
    /// 当前实时天气拉取与定位运行状态
    public private(set) var weatherFetchStatus: WeatherFetchStatus = .idle

    private var manualCityStorage: String = "上海"

    /// 手动指定或自动定位未授权时的备用天气城市名（支持中文、拼音与英文）
    public var weatherCityQuery: String {
        get { manualCityStorage }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            manualCityStorage = trimmed
            if !isInMemoryOnly {
                UserDefaults.standard.set(trimmed, forKey: "AuraWall.WeatherCity")
            }
            if locationMode == .manualCity || !locationAuthState.isAuthorized {
                Task { _ = await fetchLiveWeather(force: true) }
            }
        }
    }

    @ObservationIgnored private var lastNonSelfAppName: String = ""
    @ObservationIgnored private var lastNonSelfBundleId: String = ""
    @ObservationIgnored private var appFocusDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var minuteHeartbeatTimer: Timer?

    private var cachedWeather: WeatherConditionType = .clear
    private var cachedTempCelsius: Double? = nil
    private var cachedApparentTempCelsius: Double? = nil
    private var cachedHumidityPercent: Int? = nil
    private var cachedIsDaytime: Bool? = true
    private var cachedIsAutoLocated: Bool = false
    private var cachedLocationLabel: String = "上海"
    private var cachedWeatherUpdatedAt: Date? = nil
    public private(set) var lastAutoLocationUpdatedAt: Date? = nil
    @ObservationIgnored private var cachedAutoCoordinate: (lat: Double, lon: Double, label: String)? = nil
    @ObservationIgnored private var lastWeatherFetchTime: Date?

    @ObservationIgnored private var locationManager: CLLocationManager?
    @ObservationIgnored private var locationDelegate: LocationDelegateProxy?
    @ObservationIgnored private var activeLocationContinuation: CheckedContinuation<CLLocation, Error>?
    @ObservationIgnored private var locationTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var isAwaitingPermissionPrompt: Bool = false

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var distributedObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []

    public init(inMemoryOnly: Bool = false) {
        self.isInMemoryOnly = inMemoryOnly
        self.currentSnapshot = EnvironmentSnapshot()
        if inMemoryOnly {
            self.locationMode = .autoLocation
            self.locationAuthState = .notDetermined
            self.manualCityStorage = "上海"
            self.cachedLocationLabel = "上海"
            self.cachedTempCelsius = 22.0
            self.cachedApparentTempCelsius = 21.0
            self.cachedHumidityPercent = 56
            self.cachedIsDaytime = true
            self.cachedIsAutoLocated = false
            self.cachedWeatherUpdatedAt = Date()
            self.weatherFetchStatus = .succeeded(Date())
        } else {
            self.restorePersistedWeatherPreferences()
            self.setupLocationManagerIfNeeded()
        }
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

        // 6. 监听 macOS 多桌面空间（Spaces）切换，实时刷新当前激活空间快照并通知协调器
        let spaceObs = wsCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.refreshSpacesTopologyOnly()
                self.onActiveSpaceChanged?()
            }
        }
        workspaceObservers.append(spaceObs)

        // 7. 每 30 秒轻量心跳：检测时间段跨界、桌面空间增删、电源切换与定期天气更新
        minuteHeartbeatTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                let prevSpaceIdsByScreen = self.currentSnapshot.spacesByScreenId.mapValues { $0.map(\.spaceNumber) }
                self.refreshSnapshot(reason: "定时环境巡检", alwaysNotifyOnMinuteChange: true)
                let newSpaceIdsByScreen = self.currentSnapshot.spacesByScreenId.mapValues { $0.map(\.spaceNumber) }
                if prevSpaceIdsByScreen != newSpaceIdsByScreen {
                    self.onActiveSpaceChanged?()
                }
                await self.fetchLiveWeather(force: false)
            }
        }

        // 首次异步获取实时天气
        Task {
            _ = await fetchLiveWeather(force: true)
        }
    }

    public func stopMonitoring() {
        minuteHeartbeatTimer?.invalidate()
        minuteHeartbeatTimer = nil
        appFocusDebounceTask?.cancel()
        appFocusDebounceTask = nil
        finishLocationRequest(with: .failure(CancellationError()))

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

    /// 仅轻量刷新各显示器的 macOS 桌面空间（Spaces）拓扑与当前激活空间（零规则重抽副作用）
    public func refreshSpacesTopologyOnly() {
        var snap = currentSnapshot
        let screens = simulatedScreensOverride ?? Self.detectConnectedScreens()
        snap.screens = screens
        snap.spacesByScreenId = simulatedSpacesOverride ?? Self.detectSpacesByScreen(for: screens)
        currentSnapshot = snap
    }

    private func buildSnapshot() -> EnvironmentSnapshot {
        let appearance = Self.detectSystemAppearance()
        let screens = simulatedScreensOverride ?? Self.detectConnectedScreens()
        let spacesByScreen = simulatedSpacesOverride ?? Self.detectSpacesByScreen(for: screens)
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
            spacesByScreenId: spacesByScreen,
            activeTopologies: topologies,
            frontmostAppName: lastNonSelfAppName,
            frontmostBundleId: lastNonSelfBundleId,
            runningAppNames: runningNames,
            runningBundleIds: runningBundles,
            weather: effectiveWeather,
            temperatureCelsius: cachedTempCelsius,
            apparentTemperatureCelsius: cachedApparentTempCelsius,
            humidityPercent: cachedHumidityPercent,
            isDaytime: cachedIsDaytime,
            isAutoLocated: cachedIsAutoLocated,
            weatherUpdatedAt: cachedWeatherUpdatedAt,
            weatherLocationName: simulatedWeatherOverride != nil ? "\(cachedLocationLabel) (模拟)" : cachedLocationLabel,
            powerMode: powerMode,
            batteryPercentage: batteryPct
        )
    }

    // MARK: - macOS 原生硬件与系统状态探测

    public static func detectSystemAppearance() -> SystemAppearanceMode {
        if let globalStyle = CFPreferencesCopyAppValue(
            "AppleInterfaceStyle" as CFString,
            kCFPreferencesAnyApplication
        ) as? String {
            return globalStyle.lowercased() == "dark" ? .dark : .light
        }
        if let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle"),
           style.lowercased() == "dark" {
            return .dark
        }
        // 仅当应用自身未覆盖 NSApp.appearance（即跟随系统）时，才回退参考 effectiveAppearance，避免应用内深色主题污染系统环境感知
        if let app = NSApp, app.appearance == nil {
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
            let pw = max(1, Int(round(screen.frame.width * scale)))
            let ph = max(1, Int(round(screen.frame.height * scale)))
            let nativePx = detectNativeHardwarePixels(for: screenNumber)
            let id = "\(screenNumber)_\(screen.localizedName)"
            list.append(ConnectedScreenInfo(
                id: id,
                localizedName: screen.localizedName,
                pixelWidth: pw,
                pixelHeight: ph,
                nativePixelWidth: nativePx?.width,
                nativePixelHeight: nativePx?.height,
                isBuiltIn: isBuiltIn
            ))
        }
        return list
    }

    /// 探测显示器物理面板的真实原生像素分辨率（通过 CoreGraphics `kDisplayModeNativeFlag` 标记，防止 macOS HiDPI 2x 缩放虚拟帧缓冲将 4K 屏虚高误判为 5K+ 或将 2K 屏虚高误判为 4K）
    nonisolated public static func detectNativeHardwarePixels(
        for displayID: CGDirectDisplayID
    ) -> (width: Int, height: Int)? {
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, nil) as? [CGDisplayMode],
              !modes.isEmpty else {
            return nil
        }
        let nativeFlag = UInt32(kDisplayModeNativeFlag)
        var best: (width: Int, height: Int, area: Int64)? = nil
        for mode in modes where (mode.ioFlags & nativeFlag) != 0 {
            let w = max(mode.width, mode.pixelWidth)
            let h = max(mode.height, mode.pixelHeight)
            guard w > 0, h > 0 else { continue }
            let area = Int64(w) * Int64(h)
            if best == nil || area > best!.area {
                best = (w, h, area)
            }
        }
        if let best = best {
            return (best.width, best.height)
        }
        return nil
    }

    // MARK: - macOS 多桌面空间（Spaces）双通道实时拓扑探测

    /// 为当前连接的每台显示器探测其桌面空间（桌面 1 / 桌面 2 / 桌面 3…）列表及当前激活空间
    nonisolated public static func detectSpacesByScreen(
        for screens: [ConnectedScreenInfo]
    ) -> [String: [DesktopSpaceInfo]] {
        guard !screens.isEmpty else { return [:] }

        let mainDisplayId = CGMainDisplayID()
        var metaByScreenId: [String: (displayUUID: String?, isMain: Bool)] = [:]
        for (idx, sc) in screens.enumerated() {
            let num = extractScreenNumber(fromScreenId: sc.id)
            let uuidStr: String? = num.flatMap { n in
                guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(n)?.takeRetainedValue(),
                      let str = CFUUIDCreateString(nil, cfUUID) as String? else {
                    return nil
                }
                return str.uppercased()
            }
            let isMain = (num != nil && num == mainDisplayId) || idx == 0
            metaByScreenId[sc.id] = (displayUUID: uuidStr, isMain: isMain)
        }

        let rawMonitors = queryCGSManagedDisplaySpaces() ?? queryPreferencesDisplaySpaces() ?? []
        return parseSpacesByScreen(
            fromRawMonitors: rawMonitors,
            screens: screens,
            screenMetaById: metaByScreenId
        )
    }

    /// 实时查询指定 NSScreen 当前正处于激活态的常规桌面空间编号（若当前切在全屏应用空间或不可判定则返回 nil）
    nonisolated public static func liveActiveNormalSpaceNumber(for screen: NSScreen) -> UInt64? {
        guard let screenNum = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {
            return nil
        }
        let uuidStr: String? = {
            guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(screenNum)?.takeRetainedValue(),
                  let str = CFUUIDCreateString(nil, cfUUID) as String? else {
                return nil
            }
            return str.uppercased()
        }()
        let isMain = (screenNum == CGMainDisplayID())
        let dummyInfo = ConnectedScreenInfo(
            id: "\(screenNum)_\(screen.localizedName)",
            localizedName: screen.localizedName,
            pixelWidth: Int(max(1, screen.frame.width)),
            pixelHeight: Int(max(1, screen.frame.height)),
            isBuiltIn: CGDisplayIsBuiltin(screenNum) != 0
        )
        let rawMonitors = queryCGSManagedDisplaySpaces() ?? queryPreferencesDisplaySpaces() ?? []
        let parsed = parseSpacesByScreen(
            fromRawMonitors: rawMonitors,
            screens: [dummyInfo],
            screenMetaById: [dummyInfo.id: (displayUUID: uuidStr, isMain: isMain)]
        )
        guard let list = parsed[dummyInfo.id] else { return nil }
        // 若该显示器此刻正激活在一个全屏应用空间上，返回 nil 以避免在全屏应用内误触发桌面壁纸 XPC
        if list.contains(where: { $0.isFullScreenApp && $0.isActive }) {
            return nil
        }
        return list.first(where: { !$0.isFullScreenApp && $0.isActive })?.spaceNumber
    }

    /// 纯函数：将 WindowServer / com.apple.spaces 原始 Monitor 字典数组对齐解析为各显示器的结构化桌面空间列表
    nonisolated public static func parseSpacesByScreen(
        fromRawMonitors rawMonitors: [[String: Any]],
        screens: [ConnectedScreenInfo],
        screenMetaById: [String: (displayUUID: String?, isMain: Bool)]
    ) -> [String: [DesktopSpaceInfo]] {
        // 过滤出真正承载活跃 Spaces 数组的在线显示器条目（跳过仅含 "Collapsed Space" 的历史离线屏幕记录）
        let activeMonitors = rawMonitors.filter { dict in
            if let spaces = dict["Spaces"] as? [[String: Any]], !spaces.isEmpty {
                return true
            }
            return false
        }

        var usedMonitorIndices = Set<Int>()
        var matchedMonitorByScreenId: [String: [String: Any]] = [:]

        // 第 1 轮：按硬件 Display UUID 精确匹配
        for sc in screens {
            guard let targetUUID = screenMetaById[sc.id]?.displayUUID?.uppercased(),
                  !targetUUID.isEmpty else { continue }
            if let idx = activeMonitors.indices.first(where: { i in
                !usedMonitorIndices.contains(i) &&
                ((activeMonitors[i]["Display Identifier"] as? String)?.uppercased() == targetUUID)
            }) {
                usedMonitorIndices.insert(idx)
                matchedMonitorByScreenId[sc.id] = activeMonitors[idx]
            }
        }

        // 第 2 轮：兼容 com.apple.spaces 将主屏幕标记为 "Main" 的情况
        for sc in screens where matchedMonitorByScreenId[sc.id] == nil {
            guard screenMetaById[sc.id]?.isMain == true else { continue }
            if let idx = activeMonitors.indices.first(where: { i in
                !usedMonitorIndices.contains(i) &&
                ((activeMonitors[i]["Display Identifier"] as? String)?.caseInsensitiveCompare("Main") == .orderedSame)
            }) {
                usedMonitorIndices.insert(idx)
                matchedMonitorByScreenId[sc.id] = activeMonitors[idx]
            }
        }

        // 第 3 轮：对剩余未匹配屏幕按顺序兜底配对剩余在线 Monitor
        for sc in screens where matchedMonitorByScreenId[sc.id] == nil {
            if let idx = activeMonitors.indices.first(where: { !usedMonitorIndices.contains($0) }) {
                usedMonitorIndices.insert(idx)
                matchedMonitorByScreenId[sc.id] = activeMonitors[idx]
            }
        }

        var result: [String: [DesktopSpaceInfo]] = [:]
        for (screenIdx, sc) in screens.enumerated() {
            guard let monitor = matchedMonitorByScreenId[sc.id],
                  let rawSpaces = monitor["Spaces"] as? [[String: Any]],
                  !rawSpaces.isEmpty else {
                let fallbackSpaceNum = UInt64(10_000 + screenIdx + 1)
                result[sc.id] = [
                    DesktopSpaceInfo(
                        spaceNumber: fallbackSpaceNum,
                        spaceUUID: "",
                        ordinalIndex: 1,
                        isActive: true,
                        isFullScreenApp: false
                    )
                ]
                continue
            }

            let currentDict = monitor["Current Space"] as? [String: Any]
            let currentSpaceNum = extractUInt64(from: currentDict?["ManagedSpaceID"] ?? currentDict?["id64"])

            var parsedList: [DesktopSpaceInfo] = []
            var normalOrdinal = 0
            var fullScreenOrdinal = 0

            for spDict in rawSpaces {
                guard let spNum = extractUInt64(from: spDict["ManagedSpaceID"] ?? spDict["id64"]),
                      spNum > 0 else { continue }
                let uuid = (spDict["uuid"] as? String) ?? ""
                let typeVal = extractInt(from: spDict["type"]) ?? 0
                let isFullScreen = (typeVal == 4)
                let ordinal: Int
                if isFullScreen {
                    fullScreenOrdinal += 1
                    ordinal = fullScreenOrdinal
                } else {
                    normalOrdinal += 1
                    ordinal = normalOrdinal
                }
                let isActive = (currentSpaceNum != nil && spNum == currentSpaceNum)
                parsedList.append(
                    DesktopSpaceInfo(
                        spaceNumber: spNum,
                        spaceUUID: uuid,
                        ordinalIndex: ordinal,
                        isActive: isActive,
                        isFullScreenApp: isFullScreen
                    )
                )
            }

            // 确保至少存在 1 个常规桌面记录；若无任何激活标记且不在全屏空间，默认将第 1 个常规桌面置为激活
            if !parsedList.contains(where: { !$0.isFullScreenApp }) {
                let fallbackNum = currentSpaceNum ?? UInt64(10_000 + screenIdx + 1)
                parsedList.insert(
                    DesktopSpaceInfo(
                        spaceNumber: fallbackNum,
                        spaceUUID: "",
                        ordinalIndex: 1,
                        isActive: true,
                        isFullScreenApp: false
                    ),
                    at: 0
                )
            } else if !parsedList.contains(where: \.isActive),
                      let firstNormalIdx = parsedList.firstIndex(where: { !$0.isFullScreenApp }) {
                let first = parsedList[firstNormalIdx]
                parsedList[firstNormalIdx] = DesktopSpaceInfo(
                    spaceNumber: first.spaceNumber,
                    spaceUUID: first.spaceUUID,
                    ordinalIndex: first.ordinalIndex,
                    isActive: true,
                    isFullScreenApp: false
                )
            }

            result[sc.id] = parsedList
        }

        return result
    }

    nonisolated private static func extractScreenNumber(fromScreenId screenId: String) -> UInt32? {
        guard let underscore = screenId.firstIndex(of: "_") else {
            return UInt32(screenId)
        }
        return UInt32(screenId[..<underscore])
    }

    nonisolated private static func extractUInt64(from raw: Any?) -> UInt64? {
        if let num = raw as? NSNumber {
            return num.uint64Value
        }
        if let u = raw as? UInt64 { return u }
        if let i = raw as? Int, i >= 0 { return UInt64(i) }
        if let i64 = raw as? Int64, i64 >= 0 { return UInt64(i64) }
        if let str = raw as? String, let parsed = UInt64(str) { return parsed }
        return nil
    }

    nonisolated private static func extractInt(from raw: Any?) -> Int? {
        if let num = raw as? NSNumber { return num.intValue }
        if let i = raw as? Int { return i }
        if let str = raw as? String, let parsed = Int(str) { return parsed }
        return nil
    }

    /// 通道 1（首选 0ms 实时内存直读）：从 WindowServer 动态查询当前各显示器的 Spaces 列表
    nonisolated private static func queryCGSManagedDisplaySpaces() -> [[String: Any]]? {
        typealias MainConnFn = @convention(c) () -> Int32
        typealias CopySpacesFn = @convention(c) (Int32) -> CFArray?

        guard let handle = dlopen(nil, RTLD_LAZY),
              let mainSym = dlsym(handle, "CGSMainConnectionID"),
              let copySym = dlsym(handle, "CGSCopyManagedDisplaySpaces") else {
            return nil
        }
        let mainFn = unsafeBitCast(mainSym, to: MainConnFn.self)
        let copyFn = unsafeBitCast(copySym, to: CopySpacesFn.self)
        let cid = mainFn()
        guard cid != 0, let cfArr = copyFn(cid) as? [[String: Any]], !cfArr.isEmpty else {
            return nil
        }
        return cfArr
    }

    /// 通道 2（公开偏好设置兜底）：从 com.apple.spaces 读取显示器空间配置
    nonisolated private static func queryPreferencesDisplaySpaces() -> [[String: Any]]? {
        CFPreferencesAppSynchronize("com.apple.spaces" as CFString)
        guard let config = CFPreferencesCopyAppValue(
            "SpacesDisplayConfiguration" as CFString,
            "com.apple.spaces" as CFString
        ) as? [String: Any],
              let mgmt = config["Management Data"] as? [String: Any],
              let monitors = mgmt["Monitors"] as? [[String: Any]],
              !monitors.isEmpty else {
            return nil
        }
        return monitors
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

    // MARK: - CoreLocation 自动定位权限管理与双引擎天气感知（Open-Meteo + CLGeocoder，30 分钟缓存）

    private struct ResolvedWeatherPlace: Sendable {
        let displayName: String
        let latitude: Double
        let longitude: Double
        let isAutoLocated: Bool
    }

    public struct OpenMeteoGeoCandidate: Decodable, Sendable, Equatable {
        public let name: String
        public let latitude: Double
        public let longitude: Double
        public let admin1: String?
        public let country: String?
        public let population: Int?

        public init(
            name: String,
            latitude: Double,
            longitude: Double,
            admin1: String? = nil,
            country: String? = nil,
            population: Int? = nil
        ) {
            self.name = name
            self.latitude = latitude
            self.longitude = longitude
            self.admin1 = admin1
            self.country = country
            self.population = population
        }
    }

    private func restorePersistedWeatherPreferences() {
        let defaults = UserDefaults.standard
        if let savedModeRaw = defaults.string(forKey: "AuraWall.WeatherLocationMode"),
           let savedMode = WeatherLocationMode(rawValue: savedModeRaw) {
            self.locationMode = savedMode
        } else {
            self.locationMode = .autoLocation
        }

        if let savedCity = defaults.string(forKey: "AuraWall.WeatherCity")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !savedCity.isEmpty {
            self.manualCityStorage = savedCity
        } else {
            self.manualCityStorage = "上海"
        }

        if let cachedLabel = defaults.string(forKey: "AuraWall.WeatherCachedLabel"), !cachedLabel.isEmpty {
            self.cachedLocationLabel = cachedLabel
        } else {
            self.cachedLocationLabel = self.manualCityStorage
        }

        if let rawCode = defaults.string(forKey: "AuraWall.WeatherCachedCode"),
           let cond = WeatherConditionType(rawValue: rawCode) {
            self.cachedWeather = cond
        }
        if defaults.object(forKey: "AuraWall.WeatherCachedTemp") != nil {
            self.cachedTempCelsius = defaults.double(forKey: "AuraWall.WeatherCachedTemp")
        }
        if defaults.object(forKey: "AuraWall.WeatherCachedApparentTemp") != nil {
            self.cachedApparentTempCelsius = defaults.double(forKey: "AuraWall.WeatherCachedApparentTemp")
        }
        if defaults.object(forKey: "AuraWall.WeatherCachedHumidity") != nil {
            self.cachedHumidityPercent = defaults.integer(forKey: "AuraWall.WeatherCachedHumidity")
        }
        if defaults.object(forKey: "AuraWall.WeatherCachedIsDay") != nil {
            self.cachedIsDaytime = defaults.bool(forKey: "AuraWall.WeatherCachedIsDay")
        }
        if defaults.object(forKey: "AuraWall.WeatherCachedAutoFlag") != nil {
            self.cachedIsAutoLocated = defaults.bool(forKey: "AuraWall.WeatherCachedAutoFlag")
        }
        if defaults.object(forKey: "AuraWall.WeatherCachedTimestamp") != nil {
            let ts = defaults.double(forKey: "AuraWall.WeatherCachedTimestamp")
            if ts > 0 {
                let date = Date(timeIntervalSince1970: ts)
                self.cachedWeatherUpdatedAt = date
                self.weatherFetchStatus = .succeeded(date)
            }
        }
        if defaults.object(forKey: "AuraWall.WeatherCachedAutoLat") != nil,
           defaults.object(forKey: "AuraWall.WeatherCachedAutoLon") != nil,
           let autoLabel = defaults.string(forKey: "AuraWall.WeatherCachedAutoLabel"),
           !autoLabel.isEmpty {
            self.cachedAutoCoordinate = (
                lat: defaults.double(forKey: "AuraWall.WeatherCachedAutoLat"),
                lon: defaults.double(forKey: "AuraWall.WeatherCachedAutoLon"),
                label: autoLabel
            )
            let locTs = defaults.double(forKey: "AuraWall.WeatherCachedAutoLocatedAt")
            if locTs > 0 {
                self.lastAutoLocationUpdatedAt = Date(timeIntervalSince1970: locTs)
            }
        }
    }

    private func persistCachedWeatherSnapshot() {
        guard !isInMemoryOnly else { return }
        let defaults = UserDefaults.standard
        defaults.set(cachedLocationLabel, forKey: "AuraWall.WeatherCachedLabel")
        defaults.set(cachedWeather.rawValue, forKey: "AuraWall.WeatherCachedCode")
        defaults.set(cachedIsAutoLocated, forKey: "AuraWall.WeatherCachedAutoFlag")
        if let temp = cachedTempCelsius {
            defaults.set(temp, forKey: "AuraWall.WeatherCachedTemp")
        }
        if let apparent = cachedApparentTempCelsius {
            defaults.set(apparent, forKey: "AuraWall.WeatherCachedApparentTemp")
        }
        if let hum = cachedHumidityPercent {
            defaults.set(hum, forKey: "AuraWall.WeatherCachedHumidity")
        }
        if let isDay = cachedIsDaytime {
            defaults.set(isDay, forKey: "AuraWall.WeatherCachedIsDay")
        }
        if let updated = cachedWeatherUpdatedAt {
            defaults.set(updated.timeIntervalSince1970, forKey: "AuraWall.WeatherCachedTimestamp")
        }
        if let autoCoord = cachedAutoCoordinate {
            defaults.set(autoCoord.lat, forKey: "AuraWall.WeatherCachedAutoLat")
            defaults.set(autoCoord.lon, forKey: "AuraWall.WeatherCachedAutoLon")
            defaults.set(autoCoord.label, forKey: "AuraWall.WeatherCachedAutoLabel")
        }
        if let autoLocAt = lastAutoLocationUpdatedAt {
            defaults.set(autoLocAt.timeIntervalSince1970, forKey: "AuraWall.WeatherCachedAutoLocatedAt")
        }
    }

    private static var hasLocationUsageDescriptionInBundle: Bool {
        Bundle.main.bundlePath.hasSuffix(".app") ||
        Bundle.main.object(forInfoDictionaryKey: "NSLocationUsageDescription") != nil ||
        Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") != nil
    }

    private func setupLocationManagerIfNeeded() {
        guard !isInMemoryOnly else { return }
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.distanceFilter = 1000

        let proxy = LocationDelegateProxy()
        proxy.onAuthorizationChanged = { [weak self] status in
            guard let self else { return }
            self.handleLocationAuthorizationChanged(status)
        }
        proxy.onLocationsUpdated = { [weak self] locations in
            guard let self, let best = locations.last else { return }
            self.finishLocationRequest(with: .success(best))
        }
        proxy.onFailed = { [weak self] error in
            guard let self else { return }
            if let clErr = error as? CLError, clErr.code == .locationUnknown {
                // locationUnknown 为 CoreLocation 临时搜星过渡态，继续等待直到超时或拿到坐标
                return
            }
            self.finishLocationRequest(with: .failure(error))
        }

        manager.delegate = proxy
        self.locationDelegate = proxy
        self.locationManager = manager
        self.syncLocationAuthorizationState()
    }

    public func syncLocationAuthorizationState() {
        guard !isInMemoryOnly else { return }
        guard Self.hasLocationUsageDescriptionInBundle, let manager = locationManager else {
            locationAuthState = .serviceDisabled
            return
        }
        locationAuthState = Self.mapCLAuthorizationStatus(manager.authorizationStatus)
    }

    public static func mapCLAuthorizationStatus(_ status: CLAuthorizationStatus) -> WeatherLocationAuthState {
        switch status {
        case .authorizedAlways, .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .restricted:
            return .serviceDisabled
        @unknown default:
            return .notDetermined
        }
    }

    private func handleLocationAuthorizationChanged(_ status: CLAuthorizationStatus) {
        let mapped = Self.hasLocationUsageDescriptionInBundle
            ? Self.mapCLAuthorizationStatus(status)
            : .serviceDisabled
        let previous = locationAuthState
        locationAuthState = mapped

        guard isAwaitingPermissionPrompt || previous != mapped else { return }
        if mapped == .authorized {
            isAwaitingPermissionPrompt = false
            if locationMode == .autoLocation {
                Task { _ = await fetchLiveWeather(force: true, forceLocationRefresh: true) }
            }
        } else if mapped == .denied || mapped == .serviceDisabled {
            isAwaitingPermissionPrompt = false
            finishLocationRequest(with: .failure(CLError(.denied)))
            if locationMode == .autoLocation {
                Task { _ = await fetchLiveWeather(force: true) }
            }
        }
    }

    /// 切换天气地理位置模式（自动定位 vs 手动指定城市）
    public func setLocationMode(_ mode: WeatherLocationMode, requestPermissionIfNeeded: Bool = true) {
        locationMode = mode
        if !isInMemoryOnly {
            UserDefaults.standard.set(mode.rawValue, forKey: "AuraWall.WeatherLocationMode")
        }
        if mode == .autoLocation {
            syncLocationAuthorizationState()
            if locationAuthState == .notDetermined && requestPermissionIfNeeded && !isInMemoryOnly {
                requestLocationPermissionAndRefresh()
                return
            }
        }
        Task { _ = await fetchLiveWeather(force: true) }
    }

    /// 主动请求 macOS 系统定位权限并在授权后立即自动定位刷新天气
    public func requestLocationPermissionAndRefresh() {
        if locationMode != .autoLocation {
            locationMode = .autoLocation
            if !isInMemoryOnly {
                UserDefaults.standard.set(WeatherLocationMode.autoLocation.rawValue, forKey: "AuraWall.WeatherLocationMode")
            }
        }

        if isInMemoryOnly {
            locationAuthState = .authorized
            cachedIsAutoLocated = true
            let now = Date()
            lastAutoLocationUpdatedAt = now
            cachedWeatherUpdatedAt = now
            weatherFetchStatus = .succeeded(now)
            refreshSnapshot(reason: "测试环境模拟开启自动定位")
            return
        }

        syncLocationAuthorizationState()
        guard Self.hasLocationUsageDescriptionInBundle, let manager = locationManager else {
            locationAuthState = .serviceDisabled
            weatherFetchStatus = .fallbackWithNotice("当前未运行于签名应用包中，暂按备用城市「\(cachedLocationLabel)」查询天气")
            Task { _ = await fetchLiveWeather(force: true) }
            return
        }

        switch locationAuthState {
        case .authorized:
            Task { _ = await fetchLiveWeather(force: true, forceLocationRefresh: true) }
        case .notDetermined:
            isAwaitingPermissionPrompt = true
            weatherFetchStatus = .locating
            manager.requestWhenInUseAuthorization()
            // 后台检测系统全局「定位服务」总开关是否关闭（避免总开关关闭时系统不弹窗而一直悬停在定位中）
            Task { [weak self] in
                let servicesOn = await Self.checkSystemLocationServicesEnabled()
                guard let self, !servicesOn else { return }
                self.isAwaitingPermissionPrompt = false
                self.locationAuthState = .serviceDisabled
                _ = await self.fetchLiveWeather(force: true)
            }
        case .denied, .serviceDisabled:
            Task { _ = await fetchLiveWeather(force: true) }
        }
    }

    private nonisolated static func checkSystemLocationServicesEnabled() async -> Bool {
        await Task.detached(priority: .utility) {
            CLLocationManager.locationServicesEnabled()
        }.value
    }

    /// 打开 macOS「系统设置 -> 隐私与安全性 -> 定位服务」面板
    public func openSystemLocationPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 保存手动指定的城市并立即校验刷新实时天气（返回是否成功解析并更新）
    @discardableResult
    public func applyManualCityAndRefresh(_ rawCity: String) async -> Bool {
        let trimmed = rawCity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        manualCityStorage = trimmed
        locationMode = .manualCity
        if !isInMemoryOnly {
            UserDefaults.standard.set(trimmed, forKey: "AuraWall.WeatherCity")
            UserDefaults.standard.set(WeatherLocationMode.manualCity.rawValue, forKey: "AuraWall.WeatherLocationMode")
        }
        return await fetchLiveWeather(force: true)
    }

    private func finishLocationRequest(with result: Result<CLLocation, Error>) {
        locationTimeoutTask?.cancel()
        locationTimeoutTask = nil
        locationManager?.stopUpdatingLocation()
        guard let cont = activeLocationContinuation else { return }
        activeLocationContinuation = nil
        cont.resume(with: result)
    }

    private func obtainCurrentSystemLocation() async throws -> CLLocation {
        guard let manager = locationManager else {
            throw CLError(.locationUnknown)
        }
        // 若系统已有 10 分钟内的新鲜缓存定位点，直接零延迟复用
        if let recent = manager.location,
           recent.horizontalAccuracy >= 0,
           recent.horizontalAccuracy <= 15_000,
           abs(recent.timestamp.timeIntervalSinceNow) < 600 {
            return recent
        }

        // 取消可能残余的上一次单次定位续体
        finishLocationRequest(with: .failure(CancellationError()))

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CLLocation, Error>) in
            self.activeLocationContinuation = continuation
            manager.startUpdatingLocation()
            self.locationTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled, let self else { return }
                if let fallbackLoc = self.locationManager?.location, fallbackLoc.horizontalAccuracy >= 0 {
                    self.finishLocationRequest(with: .success(fallbackLoc))
                } else {
                    self.finishLocationRequest(with: .failure(CLError(.network)))
                }
            }
        }
    }

    /// 判定当前缓存的系统自动定位坐标是否仍在 7 天有效期内（有效期内直接复用经纬度查天气，免唤醒定位）
    public static func shouldReuseCachedAutoLocation(
        hasCachedCoordinate: Bool,
        locatedAt: Date?,
        now: Date = Date(),
        forceLocationRefresh: Bool
    ) -> Bool {
        guard !forceLocationRefresh, hasCachedCoordinate, let locatedAt else {
            return false
        }
        let elapsed = now.timeIntervalSince(locatedAt)
        return elapsed >= 0 && elapsed < autoLocationRefreshIntervalSeconds
    }

    @discardableResult
    public func fetchLiveWeather(force: Bool, forceLocationRefresh: Bool = false) async -> Bool {
        if isInMemoryOnly {
            cachedLocationLabel = (locationMode == .manualCity) ? manualCityStorage : cachedLocationLabel
            cachedIsAutoLocated = (locationMode == .autoLocation && locationAuthState.isAuthorized)
            let now = Date()
            if cachedIsAutoLocated && (forceLocationRefresh || lastAutoLocationUpdatedAt == nil) {
                lastAutoLocationUpdatedAt = now
            }
            cachedWeatherUpdatedAt = now
            weatherFetchStatus = .succeeded(now)
            refreshSnapshot(reason: "内存模式刷新天气")
            return true
        }

        if !force && !forceLocationRefresh,
           let last = lastWeatherFetchTime,
           Date().timeIntervalSince(last) < Self.weatherRefreshIntervalSeconds {
            return true
        }
        lastWeatherFetchTime = Date()
        syncLocationAuthorizationState()

        var fallbackNotice: String? = nil
        var targetPlace: ResolvedWeatherPlace? = nil

        // 1. 自动定位模式：系统位置每 7 天更新一次，有效期内零定位开销直接复用缓存坐标刷新天气
        if locationMode == .autoLocation {
            if locationAuthState == .authorized {
                if let cachedAuto = cachedAutoCoordinate,
                   Self.shouldReuseCachedAutoLocation(
                       hasCachedCoordinate: true,
                       locatedAt: lastAutoLocationUpdatedAt,
                       forceLocationRefresh: forceLocationRefresh
                   ) {
                    targetPlace = ResolvedWeatherPlace(
                        displayName: cachedAuto.label,
                        latitude: cachedAuto.lat,
                        longitude: cachedAuto.lon,
                        isAutoLocated: true
                    )
                } else {
                    weatherFetchStatus = .locating
                    do {
                        let loc = try await obtainCurrentSystemLocation()
                        let label = await reverseGeocodeLocationName(
                            latitude: loc.coordinate.latitude,
                            longitude: loc.coordinate.longitude
                        )
                        cachedAutoCoordinate = (loc.coordinate.latitude, loc.coordinate.longitude, label)
                        lastAutoLocationUpdatedAt = Date()
                        targetPlace = ResolvedWeatherPlace(
                            displayName: label,
                            latitude: loc.coordinate.latitude,
                            longitude: loc.coordinate.longitude,
                            isAutoLocated: true
                        )
                    } catch {
                        if let lastAuto = cachedAutoCoordinate {
                            targetPlace = ResolvedWeatherPlace(
                                displayName: lastAuto.label,
                                latitude: lastAuto.lat,
                                longitude: lastAuto.lon,
                                isAutoLocated: true
                            )
                            fallbackNotice = "实时定位暂时超时，已沿用上次定位位置「\(lastAuto.label)」刷新天气"
                        } else {
                            fallbackNotice = "暂时无法获取 Wi-Fi 定位，已按备用城市「\(manualCityStorage)」查询天气"
                        }
                    }
                }
            } else if locationAuthState == .notDetermined {
                if !isAwaitingPermissionPrompt {
                    fallbackNotice = "尚未开启位置权限，当前暂按备用城市「\(manualCityStorage)」查询"
                }
            } else {
                fallbackNotice = "系统定位权限未开启，当前暂按备用城市「\(manualCityStorage)」查询"
            }
        }

        // 2. 手动指定城市模式或自动定位未授权兜底：支持中文、拼音与英文双通道解析
        if targetPlace == nil {
            let city = manualCityStorage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !city.isEmpty else {
                weatherFetchStatus = .failed("请输入有效的城市名称")
                return false
            }
            weatherFetchStatus = .fetchingWeather(city)
            if let resolved = await resolveManualCityCoordinate(query: city) {
                targetPlace = resolved
            } else {
                weatherFetchStatus = .failed("未找到「\(city)」对应的城市位置，请尝试输入标准城市名（如 北京 / 上海 / Tokyo）")
                return false
            }
        }

        guard let place = targetPlace else { return false }
        weatherFetchStatus = .fetchingWeather(place.displayName)

        // 3. 根据精确经纬度拉取 Open-Meteo 实时天气、气温、体感、湿度与昼夜指标
        do {
            let urlStr = String(
                format: "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,is_day&timezone=auto",
                place.latitude,
                place.longitude
            )
            guard let weatherURL = URL(string: urlStr) else {
                weatherFetchStatus = .failed("天气服务地址构造异常")
                return false
            }
            var wReq = URLRequest(url: weatherURL)
            wReq.timeoutInterval = 7.0
            let (wData, _) = try await URLSession.shared.data(for: wReq)

            struct ForecastResp: Decodable {
                struct Current: Decodable {
                    let temperature_2m: Double
                    let apparent_temperature: Double?
                    let relative_humidity_2m: Int?
                    let weather_code: Int
                    let is_day: Int?
                }
                let current: Current
            }

            let forecast = try JSONDecoder().decode(ForecastResp.self, from: wData)
            let now = Date()
            self.cachedLocationLabel = place.displayName
            self.cachedIsAutoLocated = place.isAutoLocated
            self.cachedTempCelsius = forecast.current.temperature_2m
            self.cachedApparentTempCelsius = forecast.current.apparent_temperature
            self.cachedHumidityPercent = forecast.current.relative_humidity_2m
            if let dayFlag = forecast.current.is_day {
                self.cachedIsDaytime = (dayFlag == 1)
            }
            self.cachedWeather = Self.mapWMOWeatherCode(forecast.current.weather_code)
            self.cachedWeatherUpdatedAt = now
            self.persistCachedWeatherSnapshot()

            if let notice = fallbackNotice {
                self.weatherFetchStatus = .fallbackWithNotice(notice)
            } else {
                self.weatherFetchStatus = .succeeded(now)
            }
            self.refreshSnapshot(reason: "实时天气更新 (\(place.displayName))")
            return true
        } catch {
            // 离线无网络环境保持上次缓存天气，并在状态栏温和提示
            if cachedWeatherUpdatedAt != nil {
                weatherFetchStatus = .fallbackWithNotice("当前网络连接受限，暂继续使用本地缓存的「\(cachedLocationLabel)」天气快照")
            } else {
                weatherFetchStatus = .failed("网络连接失败，暂时无法获取实时天气")
            }
            return false
        }
    }

    /// 反向地理编码：将经纬度转换为清爽的中文「城市 · 区县」标签
    private func reverseGeocodeLocationName(latitude: Double, longitude: Double) async -> String {
        let geocoder = CLGeocoder()
        let location = CLLocation(latitude: latitude, longitude: longitude)
        do {
            let placemarks = try await geocoder.reverseGeocodeLocation(
                location,
                preferredLocale: Locale(identifier: "zh_CN")
            )
            if let pm = placemarks.first {
                return Self.formatPlacemarkDisplayName(
                    city: pm.locality,
                    district: pm.subLocality,
                    adminArea: pm.administrativeArea,
                    country: pm.country
                )
            }
        } catch {
            // 反向地理编码失败时回退到上次定位标签或通用文案
        }
        return cachedAutoCoordinate?.label ?? "当前定位"
    }

    /// 双引擎城市解析：优先 Open-Meteo 多候选人口优选，无结果时回退 macOS 原生 CLGeocoder（支持中文具体区县）
    private func resolveManualCityCoordinate(query: String) async -> ResolvedWeatherPlace? {
        // 通道 1：Open-Meteo Geocoding API（按人口降序选核心主城）
        if let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let geoURL = URL(string: "https://geocoding-api.open-meteo.com/v1/search?name=\(encoded)&count=5&language=zh&format=json") {
            var geoReq = URLRequest(url: geoURL)
            geoReq.timeoutInterval = 6.0
            if let (geoData, _) = try? await URLSession.shared.data(for: geoReq) {
                struct GeoResp: Decodable {
                    let results: [OpenMeteoGeoCandidate]?
                }
                if let resp = try? JSONDecoder().decode(GeoResp.self, from: geoData),
                   let best = Self.selectBestOpenMeteoCandidate(from: resp.results ?? [], query: query) {
                    let cleanName = Self.cleanChineseCityName(best.name)
                    return ResolvedWeatherPlace(
                        displayName: cleanName,
                        latitude: best.latitude,
                        longitude: best.longitude,
                        isAutoLocated: false
                    )
                }
            }
        }

        // 通道 2：macOS 原生 CLGeocoder 正向地址解析（无需定位权限，可精准解析“深圳南山”、“杭州西湖区”等中文地名）
        let geocoder = CLGeocoder()
        if let placemarks = try? await geocoder.geocodeAddressString(
            query,
            in: nil,
            preferredLocale: Locale(identifier: "zh_CN")
        ),
           let pm = placemarks.first,
           let loc = pm.location {
            let label = Self.formatPlacemarkDisplayName(
                city: pm.locality ?? query,
                district: pm.subLocality,
                adminArea: pm.administrativeArea,
                country: pm.country
            )
            return ResolvedWeatherPlace(
                displayName: label,
                latitude: loc.coordinate.latitude,
                longitude: loc.coordinate.longitude,
                isAutoLocated: false
            )
        }

        return nil
    }

    /// 从 Open-Meteo 候选列表中挑选最佳城市（优先精确匹配名称，其次按人口规模降序避免命中同名偏远村镇）
    public static func selectBestOpenMeteoCandidate(
        from candidates: [OpenMeteoGeoCandidate],
        query: String
    ) -> OpenMeteoGeoCandidate? {
        guard !candidates.isEmpty else { return nil }
        let normalizedQuery = cleanChineseCityName(query).lowercased()
        return candidates.max { lhs, rhs in
            let lhsExact = cleanChineseCityName(lhs.name).lowercased() == normalizedQuery
            let rhsExact = cleanChineseCityName(rhs.name).lowercased() == normalizedQuery
            if lhsExact != rhsExact {
                return !lhsExact && rhsExact
            }
            return (lhs.population ?? 0) < (rhs.population ?? 0)
        }
    }

    /// 去除 3 字及以上中文城市名末尾冗余的「市」字（如「上海市」->「上海」，保留「沙市」等两字地名）
    public static func cleanChineseCityName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 3 && trimmed.hasSuffix("市") {
            return String(trimmed.dropLast())
        }
        return trimmed
    }

    /// 将地理编码省市区字段组合为优雅的「城市 · 区县」显示标签
    public static func formatPlacemarkDisplayName(
        city: String?,
        district: String?,
        adminArea: String?,
        country: String?
    ) -> String {
        let cleanCity = city.map(cleanChineseCityName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanDistrict = district?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanAdmin = adminArea.map(cleanChineseCityName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanCountry = country?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !cleanCity.isEmpty {
            if !cleanDistrict.isEmpty && cleanDistrict != cleanCity && cleanDistrict != city {
                return "\(cleanCity) · \(cleanDistrict)"
            }
            return cleanCity
        }
        if !cleanDistrict.isEmpty {
            if !cleanAdmin.isEmpty && cleanAdmin != cleanDistrict {
                return "\(cleanAdmin) · \(cleanDistrict)"
            }
            return cleanDistrict
        }
        if !cleanAdmin.isEmpty {
            return cleanAdmin
        }
        if !cleanCountry.isEmpty {
            return cleanCountry
        }
        return "当前定位"
    }

    /// 仅供单元测试与 UI 快照注入确定性天气与定位状态
    public func configureMockWeatherForTesting(
        locationMode: WeatherLocationMode,
        authState: WeatherLocationAuthState,
        locationLabel: String,
        weather: WeatherConditionType,
        tempCelsius: Double?,
        apparentTempCelsius: Double? = nil,
        humidityPercent: Int? = nil,
        isDaytime: Bool? = true,
        isAutoLocated: Bool? = nil,
        status: WeatherFetchStatus = .succeeded(Date())
    ) {
        self.locationMode = locationMode
        self.locationAuthState = authState
        self.cachedLocationLabel = locationLabel
        if locationMode == .manualCity {
            self.manualCityStorage = locationLabel
        }
        self.cachedWeather = weather
        self.cachedTempCelsius = tempCelsius
        self.cachedApparentTempCelsius = apparentTempCelsius
        self.cachedHumidityPercent = humidityPercent
        self.cachedIsDaytime = isDaytime
        self.cachedIsAutoLocated = isAutoLocated ?? (locationMode == .autoLocation && authState.isAuthorized)
        self.cachedWeatherUpdatedAt = Date()
        self.weatherFetchStatus = status
        self.refreshSnapshot(reason: "测试注入模拟实时天气")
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
