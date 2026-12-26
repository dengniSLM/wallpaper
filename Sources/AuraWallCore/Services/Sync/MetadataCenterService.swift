import Foundation

// MARK: - 本地优先图片元数据记忆库 + 可选外部自部署 PostgreSQL 数据中心同步服务

/// 线程安全的元数据中心服务：
/// 1. 内存 O(1) 热字典支持数千张壁纸导入或换目录扫描时零等待毫秒级查询关联；
/// 2. 自动防抖原子持久化至本地 `MetadataCenterStore.json`（默认纯本地即可跨目录、跨重命名复用）；
/// 3. 支持导出/导入单文件快照（`.aurawallmeta.json`，不含原图）；
/// 4. 可选开启外部自建数据中心同步（Outbox 队列防抖批量 Push + `server_seq` 游标分页增量 Pull）。
public final class MetadataCenterService: @unchecked Sendable {
    public static let shared = MetadataCenterService()

    private struct DiskStorePayload: Codable {
        var schemaVersion: Int = 1
        var serverOriginKey: String = ""
        var lastPulledSeq: Int64 = 0
        var lastSyncAtMs: Int64? = nil
        var remoteTotalRecords: Int64 = 0
        var pendingOutboxHashes: [String] = []
        var records: [WallpaperMetadataRecord] = []
    }

    private let lock = NSLock()
    private let storeFileURL: URL?
    private let urlSession: URLSession
    public let deviceId: String
    public let deviceName: String

    private var recordsByHash: [String: WallpaperMetadataRecord] = [:]
    private var pendingOutboxHashes: Set<String> = []
    private var serverOriginKey: String = ""
    private var lastPulledSeq: Int64 = 0
    private var lastSyncAtMs: Int64? = nil
    private var remoteTotalRecords: Int64 = 0
    private var pendingSaveWorkItem: DispatchWorkItem?
    private let ioQueue = DispatchQueue(label: "com.aurawall.metadata-center.io", qos: .utility)

    /// 初始化元数据中心服务
    /// - Parameters:
    ///   - storeFileURL: 本地记忆库持久化 JSON 路径；传 `nil` 表示纯内存隔离模式（供自动化测试使用，不触碰真实用户磁盘）
    ///   - deviceId: 当前设备唯一标识
    ///   - urlSession: 自定义 HTTP 会话（便于测试注入 Mock 协议）
    public init(
        storeFileURL: URL? = StorageService.shared.appSupportDirectory.appendingPathComponent("MetadataCenterStore.json"),
        deviceId: String? = nil,
        deviceName: String? = nil,
        urlSession: URLSession? = nil
    ) {
        self.storeFileURL = storeFileURL
        if let explicitId = deviceId, !explicitId.isEmpty {
            self.deviceId = explicitId
        } else {
            let key = "AuraWall.MetadataCenterDeviceId"
            if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
                self.deviceId = saved
            } else {
                let generated = UUID().uuidString.lowercased()
                if storeFileURL != nil {
                    UserDefaults.standard.set(generated, forKey: key)
                }
                self.deviceId = generated
            }
        }
        self.deviceName = deviceName ?? (Host.current().localizedName ?? "Mac")

        if let customSession = urlSession {
            self.urlSession = customSession
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 45
            self.urlSession = URLSession(configuration: cfg)
        }

        loadFromDiskIfAvailable()
    }

    /// 创建纯内存隔离测试实例
    public static func makeInMemoryForTesting(
        deviceId: String = "test-mac-device",
        urlSession: URLSession? = nil
    ) -> MetadataCenterService {
        MetadataCenterService(
            storeFileURL: nil,
            deviceId: deviceId,
            deviceName: "Test Mac",
            urlSession: urlSession
        )
    }

    // MARK: - 同步 O(1) 本地记忆库读写接口

    /// 当前本地记忆库已沉淀的图片元数据总条数
    public var localRecordCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordsByHash.count
    }

    /// 当前等待推送至外部数据中心的本地变更条数
    public var pendingOutboxCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingOutboxHashes.count
    }

    /// 当前同步状态摘要快照
    public var syncMetadataSnapshot: (localCount: Int, outboxCount: Int, lastPulledSeq: Int64, lastSyncDate: Date?, remoteTotal: Int64) {
        lock.lock()
        defer { lock.unlock() }
        let syncDate = lastSyncAtMs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000.0) }
        return (recordsByHash.count, pendingOutboxHashes.count, lastPulledSeq, syncDate, remoteTotalRecords)
    }

    /// 按纯内容指纹 O(1) 极速查询已记忆的图片附属元数据
    public func record(forContentHash rawHash: String) -> WallpaperMetadataRecord? {
        let key = rawHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return recordsByHash[key]
    }

    /// 获取本地记忆库全部记录快照（按更新时间降序）
    public func allRecordsSnapshot() -> [WallpaperMetadataRecord] {
        lock.lock()
        let list = Array(recordsByHash.values)
        lock.unlock()
        return list.sorted {
            if $0.clientUpdatedAt != $1.clientUpdatedAt {
                return $0.clientUpdatedAt > $1.clientUpdatedAt
            }
            return $0.contentHash < $1.contentHash
        }
    }

    /// 将单张或批量在库壁纸的最新附属信息沉淀至本地记忆库，并自动排入待推送 Outbox
    /// - Returns: 实际新增或内容发生变更的记录条数
    @discardableResult
    public func upsertRecords(
        _ incomingList: [WallpaperMetadataRecord],
        enqueueForRemotePush: Bool = true,
        flushImmediately: Bool = false
    ) -> Int {
        guard !incomingList.isEmpty else { return 0 }
        var changedCount = 0

        lock.lock()
        for var incoming in incomingList {
            let key = incoming.contentHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard key.count >= 16 else { continue }
            incoming.contentHash = key
            incoming.tags = WallpaperMetadataRecord.sanitizePortableTags(incoming.tags)

            if let existing = recordsByHash[key] {
                let merged = WallpaperMetadataRecord.merge(existing: existing, incoming: incoming)
                if !isSemanticallyIdentical(existing, merged) || merged.clientUpdatedAt > existing.clientUpdatedAt {
                    recordsByHash[key] = merged
                    if enqueueForRemotePush {
                        pendingOutboxHashes.insert(key)
                    }
                    changedCount += 1
                }
            } else {
                recordsByHash[key] = incoming
                if enqueueForRemotePush {
                    pendingOutboxHashes.insert(key)
                }
                changedCount += 1
            }
        }
        lock.unlock()

        if changedCount > 0 {
            schedulePersistToDisk(immediate: flushImmediately)
        }
        return changedCount
    }

    /// 判断两条记录除同步游标与时间戳外的实质附属信息是否完全相同（避免重复无意义入队）
    private func isSemanticallyIdentical(_ a: WallpaperMetadataRecord, _ b: WallpaperMetadataRecord) -> Bool {
        a.contentHash == b.contentHash &&
        a.pixelWidth == b.pixelWidth &&
        a.pixelHeight == b.pixelHeight &&
        a.primaryHex == b.primaryHex &&
        a.paletteHexList == b.paletteHexList &&
        a.standardColor == b.standardColor &&
        a.brightness == b.brightness &&
        a.warmth == b.warmth &&
        a.styleCategory == b.styleCategory &&
        a.tags == b.tags &&
        a.isAnalyzed == b.isAnalyzed &&
        a.isFavorite == b.isFavorite &&
        a.isGlobalBlocked == b.isGlobalBlocked &&
        a.sourcePlatform == b.sourcePlatform &&
        a.sourcePageUrl == b.sourcePageUrl &&
        a.originalImageUrl == b.originalImageUrl &&
        a.originalTitle == b.originalTitle &&
        a.authorName == b.authorName &&
        a.authorId == b.authorId &&
        a.artworkId == b.artworkId &&
        a.metadataFetched == b.metadataFetched
    }

    /// 当用户切换了外部服务端地址时，重置增量游标并将本地记忆库全量排入 Outbox，确保与新数据中心完整双向对齐
    public func alignCursorForServerOrigin(_ rawServerURL: String) {
        guard let normalized = try? Self.normalizeServerBaseURL(rawServerURL).absoluteString else { return }
        var didChangeOrigin = false
        lock.lock()
        if serverOriginKey != normalized {
            serverOriginKey = normalized
            lastPulledSeq = 0
            remoteTotalRecords = 0
            pendingOutboxHashes = Set(recordsByHash.keys)
            didChangeOrigin = true
        }
        lock.unlock()
        if didChangeOrigin {
            schedulePersistToDisk(immediate: true)
        }
    }

    /// 将本机全部已记忆记录全部重新加入 Outbox（供首次对接空服务器或手动全量重推）
    public func markAllRecordsForFullPush() {
        lock.lock()
        pendingOutboxHashes = Set(recordsByHash.keys)
        lock.unlock()
        schedulePersistToDisk(immediate: false)
    }

    // MARK: - 离线单文件导出与导入 (.aurawallmeta.json)

    /// 导出本地记忆库全部图片附属元数据为标准 JSON Data（不含任何原图字节）
    public func exportSnapshotData() throws -> Data {
        let records = allRecordsSnapshot()
        let archive = MetadataSnapshotArchive(
            exportedFromDevice: deviceName,
            records: records
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(archive)
    }

    /// 将本地记忆库导出写入指定文件 URL
    @discardableResult
    public func exportSnapshotFile(to destinationURL: URL) throws -> Int {
        let records = allRecordsSnapshot()
        let archive = MetadataSnapshotArchive(
            exportedFromDevice: deviceName,
            records: records
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(archive)
        try data.write(to: destinationURL, options: .atomic)
        return records.count
    }

    /// 从外部元数据 JSON Data 解析并合并进本地记忆库（同时兼容标准封装对象与纯记录数组）
    public func importSnapshotData(_ data: Data, enqueueForRemotePush: Bool = true) throws -> (totalInFile: Int, updatedInStore: Int, importedRecords: [WallpaperMetadataRecord]) {
        let decoder = JSONDecoder()
        let incomingRecords: [WallpaperMetadataRecord]

        if let archive = try? decoder.decode(MetadataSnapshotArchive.self, from: data) {
            incomingRecords = archive.records
        } else if let directList = try? decoder.decode([WallpaperMetadataRecord].self, from: data) {
            incomingRecords = directList
        } else {
            throw MetadataCenterError.invalidArchiveFormat("不是有效的 AuraWall 元数据备份文件")
        }

        let validRecords = incomingRecords.filter {
            let trimmed = $0.contentHash.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count >= 16
        }
        let updatedCount = upsertRecords(
            validRecords,
            enqueueForRemotePush: enqueueForRemotePush,
            flushImmediately: true
        )

        // 返回合并后的最新权威记录列表供调用方立即刷新当前在库壁纸
        var authoritative: [WallpaperMetadataRecord] = []
        authoritative.reserveCapacity(validRecords.count)
        for rec in validRecords {
            if let latest = record(forContentHash: rec.contentHash) {
                authoritative.append(latest)
            }
        }
        return (validRecords.count, updatedCount, authoritative)
    }

    /// 从指定文件 URL 导入图片元数据快照
    public func importSnapshotFile(from sourceURL: URL, enqueueForRemotePush: Bool = true) throws -> (totalInFile: Int, updatedInStore: Int, importedRecords: [WallpaperMetadataRecord]) {
        let data = try Data(contentsOf: sourceURL)
        return try importSnapshotData(data, enqueueForRemotePush: enqueueForRemotePush)
    }

    // MARK: - 外部自部署 PostgreSQL 数据中心 HTTP 同步协议

    /// 规范化并校验服务端根 URL（自动剥离尾部斜杠与误填的子路径）
    public static func normalizeServerBaseURL(_ raw: String) throws -> URL {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MetadataCenterError.invalidServerURL("地址为空")
        }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        for suffix in ["/api/v1/status", "/api/v1/sync", "/api/v1", "/healthz"] where trimmed.lowercased().hasSuffix(suffix) {
            trimmed = String(trimmed.dropLast(suffix.count))
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            throw MetadataCenterError.invalidServerURL(raw)
        }
        return url
    }

    /// 测试外部自部署数据中心连通性与 API Token 有效性 (`GET /api/v1/status`)
    public func testConnection(serverURL rawURL: String, apiToken rawToken: String) async throws -> MetadataServerStatusDTO {
        let baseURL = try Self.normalizeServerBaseURL(rawURL)
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw MetadataCenterError.emptyAPIToken
        }

        let endpoint = baseURL.appendingPathComponent("api/v1/status")
        var req = URLRequest(url: endpoint)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await urlSession.data(for: req)
        try Self.validateHTTPResponse(resp, data: data)

        let status = try JSONDecoder().decode(MetadataServerStatusDTO.self, from: data)
        lock.withLock {
            remoteTotalRecords = status.totalRecords
        }
        return status
    }

    /// 执行一轮完整的双向增量同步：
    /// 1. 按 `lastPulledSeq` 游标分页增量拉取远端变更并合并进本地记忆库；
    /// 2. 将本地 Outbox 中的待推送记录分批推送至数据中心（并自动吸纳服务端返回的 LWW 冲突更新）。
    public func performSyncCycle(
        serverURL rawURL: String,
        apiToken rawToken: String,
        forceFullPush: Bool = false
    ) async throws -> MetadataSyncCycleReport {
        let baseURL = try Self.normalizeServerBaseURL(rawURL)
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw MetadataCenterError.emptyAPIToken
        }

        alignCursorForServerOrigin(baseURL.absoluteString)
        if forceFullPush {
            markAllRecordsForFullPush()
        }

        // 1. 分页增量 Pull
        var allPulled: [WallpaperMetadataRecord] = []
        var cursor: Int64 = lock.withLock { lastPulledSeq }
        var latestRemoteTotal: Int64 = 0
        var latestSeq: Int64 = cursor

        var safetyPages = 0
        while safetyPages < 500 {
            safetyPages += 1
            var comps = URLComponents(url: baseURL.appendingPathComponent("api/v1/sync/changes"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "since", value: String(cursor)),
                URLQueryItem(name: "limit", value: "300")
            ]
            var pullReq = URLRequest(url: comps.url!)
            pullReq.httpMethod = "GET"
            pullReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            pullReq.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, resp) = try await urlSession.data(for: pullReq)
            try Self.validateHTTPResponse(resp, data: data)
            let pullDTO = try JSONDecoder().decode(MetadataPullResponseDTO.self, from: data)

            if !pullDTO.items.isEmpty {
                // 仅吸收非本机刚推上去或内容更新的记录，且不把远端拉回的数据重新排入 Outbox 防止回声循环
                _ = upsertRecords(pullDTO.items, enqueueForRemotePush: false, flushImmediately: false)
                allPulled.append(contentsOf: pullDTO.items)
            }

            cursor = max(cursor, pullDTO.nextSeq)
            latestRemoteTotal = pullDTO.totalRecords
            latestSeq = max(cursor, pullDTO.highSeq)

            lock.withLock {
                lastPulledSeq = cursor
                remoteTotalRecords = latestRemoteTotal
            }

            if !pullDTO.hasMore || pullDTO.items.isEmpty {
                break
            }
        }

        // 2. 分批 Push Outbox
        let outboxRecords: [(hash: String, updatedAt: Int64, record: WallpaperMetadataRecord)] = lock.withLock {
            pendingOutboxHashes.compactMap { h in
                guard let rec = recordsByHash[h] else { return nil }
                return (h, rec.clientUpdatedAt, rec)
            }
        }

        var totalAccepted = 0
        var allConflicts: [WallpaperMetadataRecord] = []
        let batchSize = 150
        var idx = 0

        while idx < outboxRecords.count {
            let end = min(idx + batchSize, outboxRecords.count)
            let slice = Array(outboxRecords[idx..<end])
            idx = end

            let pushBody = MetadataPushRequestDTO(
                deviceId: deviceId,
                deviceName: deviceName,
                items: slice.map(\.record)
            )
            var pushReq = URLRequest(url: baseURL.appendingPathComponent("api/v1/sync/push"))
            pushReq.httpMethod = "POST"
            pushReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            pushReq.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            pushReq.setValue("application/json", forHTTPHeaderField: "Accept")
            pushReq.httpBody = try JSONEncoder().encode(pushBody)

            let (data, resp) = try await urlSession.data(for: pushReq)
            try Self.validateHTTPResponse(resp, data: data)
            let pushResp = try JSONDecoder().decode(MetadataPushResponseDTO.self, from: data)

            totalAccepted += pushResp.accepted
            latestRemoteTotal = pushResp.totalRecords
            latestSeq = max(latestSeq, pushResp.maxSeq)

            if let conflicts = pushResp.conflicts, !conflicts.isEmpty {
                _ = upsertRecords(conflicts, enqueueForRemotePush: false, flushImmediately: false)
                allConflicts.append(contentsOf: conflicts)
            }

            // 移除本批已成功送达（且在网络请求期间本地未产生更新修改）的 Outbox 键
            lock.withLock {
                for sent in slice {
                    if let current = recordsByHash[sent.hash], current.clientUpdatedAt <= sent.updatedAt {
                        pendingOutboxHashes.remove(sent.hash)
                    } else if recordsByHash[sent.hash] == nil {
                        pendingOutboxHashes.remove(sent.hash)
                    }
                }
                remoteTotalRecords = latestRemoteTotal
            }
        }

        let nowMs = WallpaperMetadataRecord.nowMilliseconds()
        lock.withLock {
            lastSyncAtMs = nowMs
        }
        schedulePersistToDisk(immediate: true)

        return MetadataSyncCycleReport(
            pulledRecords: allPulled,
            pushedCount: totalAccepted,
            conflictResolvedRecords: allConflicts,
            remoteTotalRecords: latestRemoteTotal,
            latestSeq: latestSeq
        )
    }

    private static func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            let errMsg: String = {
                if let parsed = try? JSONDecoder().decode(MetadataServerErrorDTO.self, from: data),
                   !parsed.message.isEmpty {
                    return parsed.message
                }
                return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "HTTP \(http.statusCode)"
            }()
            switch http.statusCode {
            case 401, 403:
                throw MetadataCenterError.unauthorized(errMsg)
            case 400, 422:
                throw MetadataCenterError.badRequest(errMsg)
            default:
                throw MetadataCenterError.serverError(http.statusCode, errMsg)
            }
        }
    }

    // MARK: - 本地磁盘防抖原子持久化

    private func loadFromDiskIfAvailable() {
        guard let url = storeFileURL,
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(DiskStorePayload.self, from: data) else {
            return
        }
        lock.lock()
        serverOriginKey = payload.serverOriginKey
        lastPulledSeq = payload.lastPulledSeq
        lastSyncAtMs = payload.lastSyncAtMs
        remoteTotalRecords = payload.remoteTotalRecords
        var map: [String: WallpaperMetadataRecord] = [:]
        map.reserveCapacity(payload.records.count)
        for var rec in payload.records {
            let k = rec.contentHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !k.isEmpty else { continue }
            rec.contentHash = k
            map[k] = rec
        }
        recordsByHash = map
        pendingOutboxHashes = Set(payload.pendingOutboxHashes.filter { map[$0] != nil })
        lock.unlock()
    }

    private func schedulePersistToDisk(immediate: Bool) {
        guard let url = storeFileURL else { return }

        lock.lock()
        pendingSaveWorkItem?.cancel()
        if immediate {
            pendingSaveWorkItem = nil
            let snapshot = buildDiskPayloadLocked()
            lock.unlock()
            writeDiskPayload(snapshot, to: url)
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let snapshot = self.buildDiskPayloadLocked()
            self.pendingSaveWorkItem = nil
            self.lock.unlock()
            self.writeDiskPayload(snapshot, to: url)
        }
        pendingSaveWorkItem = work
        lock.unlock()

        ioQueue.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func buildDiskPayloadLocked() -> DiskStorePayload {
        DiskStorePayload(
            schemaVersion: 1,
            serverOriginKey: serverOriginKey,
            lastPulledSeq: lastPulledSeq,
            lastSyncAtMs: lastSyncAtMs,
            remoteTotalRecords: remoteTotalRecords,
            pendingOutboxHashes: Array(pendingOutboxHashes).sorted(),
            records: Array(recordsByHash.values)
        )
    }

    private func writeDiskPayload(_ payload: DiskStorePayload, to url: URL) {
        do {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: url, options: .atomic)
        } catch {
            // 磁盘空间满等极端场景静默保底，内存热字典仍正常工作
        }
    }
}
