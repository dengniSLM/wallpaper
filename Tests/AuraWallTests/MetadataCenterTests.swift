import XCTest
import AppKit
import CoreGraphics
@testable import AuraWallCore

final class MetadataCenterTests: XCTestCase {

    // MARK: - 测试辅助：生成确定性且字节内容唯一的有效 PNG 文件

    private func writeDeterministicPNG(
        to url: URL,
        width: Int = 640,
        height: Int = 360,
        rgb: (CGFloat, CGFloat, CGFloat)
    ) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("创建 CGContext 失败")
            return
        }
        ctx.setFillColor(CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        guard let cgImg = ctx.makeImage(),
              let pngData = NSBitmapImageRep(cgImage: cgImg).representation(using: .png, properties: [:]) else {
            XCTFail("编码 PNG 数据失败")
            return
        }
        try pngData.write(to: url, options: .atomic)
    }

    // MARK: - 1. 文件夹映射标签剥离、动态刷新与防白板冲刷合并测试

    func testMetadataRecordSanitizesFolderTagsAndProtectsAnalyzedFields() {
        let hash = String(repeating: "a1b2", count: 16)
        let sourceItem = WallpaperItem(
            title: "70695030_p0",
            filePath: "/Users/alice/Wallpapers/二次元精选/70695030_p0.png",
            fileHash: "ext:mock",
            contentHash: hash,
            fileSizeBytes: 5_242_880,
            storageType: .external,
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#1E40AF",
            paletteHexList: ["#1E40AF", "#60A5FA"],
            standardColor: .blue,
            brightness: .dark,
            warmth: .cool,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "二次元精选", source: .folder),
                WallpaperTagEntry(name: "芙宁娜", source: .character),
                WallpaperTagEntry(name: "原神", source: .copyright),
                WallpaperTagEntry(name: "主屏最爱", source: .manual),
                WallpaperTagEntry(name: "水神", source: .web),
                WallpaperTagEntry(name: "蓝发", source: .vision)
            ],
            isFavorite: true,
            isGlobalBlocked: false,
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/70695030",
            originalTitle: "フリーナ",
            authorName: "テスト絵師",
            authorId: "998877",
            artworkId: "70695030",
            metadataFetched: true
        )

        let record = WallpaperMetadataRecord.from(
            item: sourceItem,
            contentHash: hash,
            deviceId: "mac-a",
            updatedAtMs: 1_000
        )

        // 导出的可移植记录必须自动剔除旧目录耦合的 .folder 标签
        XCTAssertFalse(record.tags.contains(where: { $0.source == .folder }))
        XCTAssertEqual(record.tags.count, 5)

        // 模拟在另一台电脑的不同目录结构 + 更改文件名后刚入库的新条目（带有新子目录生成的 .folder 标签）
        let targetItem = WallpaperItem(
            title: "换了新名字的水神壁纸",
            filePath: "/Volumes/ExternalSSD/原神角色集/换了新名字的水神壁纸.png",
            fileHash: "ext:new_machine_fp",
            contentHash: hash,
            fileSizeBytes: 5_242_880,
            storageType: .external,
            tags: [
                WallpaperTagEntry(name: "原神角色集", source: .folder)
            ],
            isAnalyzed: false
        )

        let didMutate = record.apply(to: targetItem, additiveMergeWithLocal: false)
        XCTAssertTrue(didMutate)
        XCTAssertTrue(targetItem.isAnalyzed)
        XCTAssertTrue(targetItem.isMetadataFetched)
        XCTAssertTrue(targetItem.isFavorite)
        XCTAssertEqual(targetItem.styleCategory, .anime)
        XCTAssertEqual(targetItem.standardColor, .blue)
        XCTAssertEqual(targetItem.originalTitle, "フリーナ")
        XCTAssertEqual(targetItem.authorName, "テスト絵師")
        XCTAssertEqual(targetItem.authorId, "998877")
        XCTAssertEqual(targetItem.artworkId, "70695030")

        // 验证：旧目录名「二次元精选」不残留，新目录名「原神角色集」完整保留，其余 5 类标签全数复原
        let folderTags = targetItem.tags.filter { $0.source == .folder }.map(\.name)
        XCTAssertEqual(folderTags, ["原神角色集"])
        XCTAssertTrue(targetItem.tags.contains(where: { $0.name == "芙宁娜" && $0.source == .character }))
        XCTAssertTrue(targetItem.tags.contains(where: { $0.name == "主屏最爱" && $0.source == .manual }))

        // 验证防白板冲刷合并：新时间戳但未分析的修改不会冲掉已完成的色彩与原站信息
        let partialNewer = WallpaperMetadataRecord(
            contentHash: hash,
            tags: [WallpaperTagEntry(name: "新增标签", source: .manual)],
            isAnalyzed: false,
            isFavorite: false,
            isGlobalBlocked: true,
            metadataFetched: false,
            clientUpdatedAt: 2_000
        )
        let merged = WallpaperMetadataRecord.merge(existing: record, incoming: partialNewer)
        XCTAssertTrue(merged.isAnalyzed)
        XCTAssertTrue(merged.metadataFetched)
        XCTAssertFalse(merged.isFavorite)
        XCTAssertTrue(merged.isGlobalBlocked)
        XCTAssertEqual(merged.originalTitle, "フリーナ")
        XCTAssertTrue(merged.tags.contains(where: { $0.name == "新增标签" }))
        XCTAssertTrue(merged.tags.contains(where: { $0.name == "芙宁娜" }))
    }

    // MARK: - 2. 监听文件夹内重命名文件与移动子目录原位无感认领测试

    @MainActor
    func testWatchedFolderRenameAndSubfolderMoveReclaimsInPlace() async throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("aurawall_rename_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let oldFile = sandbox.appendingPathComponent("旧子目录/initial_name_1001.png")
        try writeDeterministicPNG(to: oldFile, width: 1280, height: 720, rgb: (0.18, 0.45, 0.88))

        let coord = AppCoordinator(inMemoryOnly: true)
        coord.addWatchedFolder(url: sandbox)

        // 等待异步扫描入库完成
        for _ in 0..<30 {
            if !coord.wallpapers.isEmpty { break }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        XCTAssertEqual(coord.wallpapers.count, 1)

        let originalWp = try XCTUnwrap(coord.wallpapers.first)
        let originalUUID = originalWp.id
        originalWp.styleCategory = .sciFi
        originalWp.originalTitle = "星海航路"
        originalWp.authorName = "极光画师"
        originalWp.isAnalyzed = true
        originalWp.isMetadataFetched = true
        coord.toggleFavorite(originalWp)
        coord.addManualTag("珍藏壁纸", to: originalWp)

        // 将该壁纸放入手动相册以验证重命名后相册 UUID 引用不丢失
        coord.createAlbum(name: "桌面精选集")
        let album = try XCTUnwrap(coord.albums.first)
        album.wallpaperIds = [originalUUID]

        // 在磁盘上将文件移动到新的子文件夹并彻底改名
        let newDir = sandbox.appendingPathComponent("赛博新目录", isDirectory: true)
        try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
        let renamedFile = newDir.appendingPathComponent("completely_renamed_cyber.png")
        try fm.moveItem(at: oldFile, to: renamedFile)

        let watchedFolder = try XCTUnwrap(coord.watchedFolders.first)
        coord.syncSingleWatchedFolder(watchedFolder, silent: true)

        for _ in 0..<30 {
            if coord.wallpapers.first?.filePath == renamedFile.standardizedFileURL.path { break }
            try await Task.sleep(nanoseconds: 80_000_000)
        }

        XCTAssertEqual(coord.wallpapers.count, 1)
        let reclaimed = try XCTUnwrap(coord.wallpapers.first)
        XCTAssertEqual(reclaimed.id, originalUUID, "重命名与移动子目录应原位认领同一条 WallpaperItem 记录")
        XCTAssertEqual(reclaimed.title, "completely_renamed_cyber")
        XCTAssertTrue(reclaimed.isFavorite)
        XCTAssertTrue(reclaimed.isAnalyzed)
        XCTAssertEqual(reclaimed.styleCategory, .sciFi)
        XCTAssertEqual(reclaimed.originalTitle, "星海航路")
        XCTAssertTrue(reclaimed.tags.contains(where: { $0.name == "珍藏壁纸" && $0.source == .manual }))
        XCTAssertEqual(reclaimed.tags.filter { $0.source == .folder }.map(\.name), ["赛博新目录"])
        XCTAssertEqual(album.wallpaperIds, [originalUUID], "手动相册引用应 100% 完好保留")
    }

    // MARK: - 3. 跨设备/换目录纯元数据导出与双向无序导入关联测试（不含原图）

    @MainActor
    func testCrossMachineMetadataExportAndOrderIndependentImport() async throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("aurawall_export_import_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let macADir = sandbox.appendingPathComponent("MacA_Library/动漫", isDirectory: true)
        let imgA = macADir.appendingPathComponent("88112233_p0.png")
        try writeDeterministicPNG(to: imgA, width: 1920, height: 1080, rgb: (0.85, 0.32, 0.56))
        let (fastHash, fileSize) = try StorageService.shared.computeFastFileHash(for: imgA)
        let (extFpA, _) = try XCTUnwrap(StorageService.shared.computeExternalReferenceFingerprint(for: imgA))

        // 1. 电脑 A：已有完整分析结果、标签、原站信息与收藏状态，导出纯元数据备份文件
        let coordA = AppCoordinator(inMemoryOnly: true)
        let wpA = WallpaperItem(
            title: "88112233_p0",
            filePath: imgA.path,
            fileHash: extFpA,
            contentHash: fastHash,
            fileSizeBytes: fileSize,
            storageType: .external,
            pixelWidth: 1920,
            pixelHeight: 1080,
            primaryHex: "#D9528F",
            paletteHexList: ["#D9528F", "#F9A8D4"],
            standardColor: .pink,
            brightness: .light,
            warmth: .warm,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "动漫", source: .folder),
                WallpaperTagEntry(name: "爱莉希雅", source: .character),
                WallpaperTagEntry(name: "崩坏3", source: .copyright),
                WallpaperTagEntry(name: "粉色妖精", source: .manual)
            ],
            isFavorite: true,
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/88112233",
            originalTitle: "エリシア",
            authorName: "楽園画師",
            artworkId: "88112233",
            metadataFetched: true
        )
        coordA.modelContext.insert(wpA)
        coordA.saveStore()

        let exportedJSONURL = sandbox.appendingPathComponent("backup.aurawallmeta.json")
        let exportedCount = try await coordA.exportMetadataArchive(to: exportedJSONURL)
        XCTAssertEqual(exportedCount, 1)
        XCTAssertTrue(fm.fileExists(atPath: exportedJSONURL.path))

        // 在模拟新电脑目录中拷贝同一张图片，但彻底更改目录名与文件名
        let macBDir = sandbox.appendingPathComponent("MacB_NewDisk/角色壁纸", isDirectory: true)
        try fm.createDirectory(at: macBDir, withIntermediateDirectories: true)
        let renamedOnMacB = macBDir.appendingPathComponent("粉色少女_改名后无ID.png")
        try fm.copyItem(at: imgA, to: renamedOnMacB)

        // 2. 场景一（先导入元数据包预载记忆库 -> 后绑定改名后的新目录）：入库瞬间即完成全套关联且跳过重复 AI 分析
        let coordB = AppCoordinator(inMemoryOnly: true)
        let preloadSummary = try await coordB.importMetadataArchive(from: exportedJSONURL)
        XCTAssertEqual(preloadSummary.totalRecordsInSource, 1)
        XCTAssertEqual(preloadSummary.appliedToLibraryCount, 0)
        XCTAssertEqual(coordB.metadataCenterMemorizedCount, 1)

        coordB.addWatchedFolder(url: sandbox.appendingPathComponent("MacB_NewDisk"))
        for _ in 0..<30 {
            if !coordB.wallpapers.isEmpty { break }
            try await Task.sleep(nanoseconds: 80_000_000)
        }

        let wpB = try XCTUnwrap(coordB.wallpapers.first)
        XCTAssertTrue(wpB.isAnalyzed, "命中预载记忆库后应直接标记为已分析，免除重复 AI 推理")
        XCTAssertEqual(coordB.analyzingCount, 0)
        XCTAssertTrue(wpB.isFavorite)
        XCTAssertEqual(wpB.styleCategory, .anime)
        XCTAssertEqual(wpB.standardColor, .pink)
        XCTAssertEqual(wpB.originalTitle, "エリシア")
        XCTAssertEqual(wpB.authorName, "楽園画師")
        XCTAssertEqual(wpB.artworkId, "88112233")
        XCTAssertEqual(wpB.tags.filter { $0.source == .folder }.map(\.name), ["角色壁纸"])
        XCTAssertTrue(wpB.tags.contains(where: { $0.name == "爱莉希雅" && $0.source == .character }))
        XCTAssertTrue(wpB.tags.contains(where: { $0.name == "粉色妖精" && $0.source == .manual }))

        // 3. 场景二（新电脑先导入了改名后的未分析图片 -> 后导入元数据包）：当场反哺刷新已在库壁纸
        let coordC = AppCoordinator(inMemoryOnly: true)
        let (extFpC, _) = try XCTUnwrap(StorageService.shared.computeExternalReferenceFingerprint(for: renamedOnMacB))
        let unanalyzedWpC = WallpaperItem(
            title: "粉色少女_改名后无ID",
            filePath: renamedOnMacB.path,
            fileHash: extFpC,
            contentHash: nil, // 模拟甚至尚未跑完后台哈希回填的外部引用条目
            fileSizeBytes: fileSize,
            storageType: .external,
            tags: [WallpaperTagEntry(name: "角色壁纸", source: .folder)],
            isAnalyzed: false
        )
        coordC.modelContext.insert(unanalyzedWpC)
        coordC.saveStore()

        let applySummary = try await coordC.importMetadataArchive(from: exportedJSONURL)
        XCTAssertEqual(applySummary.appliedToLibraryCount, 1)
        XCTAssertTrue(unanalyzedWpC.isAnalyzed)
        XCTAssertTrue(unanalyzedWpC.isFavorite)
        XCTAssertEqual(unanalyzedWpC.originalTitle, "エリシア")
        XCTAssertTrue(unanalyzedWpC.tags.contains(where: { $0.name == "爱莉希雅" }))
        XCTAssertEqual(unanalyzedWpC.tags.filter { $0.source == .folder }.map(\.name), ["角色壁纸"])
    }

    // MARK: - 4. 可选外部自部署 PostgreSQL 数据中心 HTTP 增量同步协议端到端测试

    private final class MockMetadataServerProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var expectedToken = "secret-sync-token"
        private static let lock = NSLock()
        nonisolated(unsafe) private static var seq: Int64 = 0
        nonisolated(unsafe) private static var store: [String: WallpaperMetadataRecord] = [:]

        static func reset() {
            lock.lock()
            seq = 0
            store = [:]
            lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else { return }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if url.path != "/healthz" && auth != "Bearer \(Self.expectedToken)" {
                respond(statusCode: 401, body: MetadataServerErrorDTO(code: "ERR_UNAUTHORIZED", message: "API Token 无效"))
                return
            }

            switch (request.httpMethod ?? "GET", url.path) {
            case ("GET", "/api/v1/status"):
                Self.lock.lock()
                let total = Int64(Self.store.count)
                let high = Self.seq
                Self.lock.unlock()
                respond(statusCode: 200, body: MetadataServerStatusDTO(
                    status: "ok",
                    service: "aurawall-metadata-center",
                    version: "1.0.0",
                    totalRecords: total,
                    highSeq: high,
                    serverTimeMs: WallpaperMetadataRecord.nowMilliseconds()
                ))

            case ("POST", "/api/v1/sync/push"):
                let bodyData = readBody(from: request)
                guard let reqDTO = try? JSONDecoder().decode(MetadataPushRequestDTO.self, from: bodyData) else {
                    respond(statusCode: 400, body: MetadataServerErrorDTO(code: "ERR_BAD_REQUEST", message: "JSON 错误"))
                    return
                }
                Self.lock.lock()
                var accepted = 0
                var conflicts: [WallpaperMetadataRecord] = []
                for var item in reqDTO.items {
                    let key = item.contentHash.lowercased()
                    if let existing = Self.store[key] {
                        if item.clientUpdatedAt >= existing.clientUpdatedAt {
                            var merged = WallpaperMetadataRecord.merge(existing: existing, incoming: item)
                            Self.seq += 1
                            merged.serverSeq = Self.seq
                            Self.store[key] = merged
                            accepted += 1
                        } else {
                            conflicts.append(existing)
                        }
                    } else {
                        Self.seq += 1
                        item.serverSeq = Self.seq
                        Self.store[key] = item
                        accepted += 1
                    }
                }
                let maxSeq = Self.seq
                let total = Int64(Self.store.count)
                Self.lock.unlock()

                respond(statusCode: 200, body: MetadataPushResponseDTO(
                    accepted: accepted,
                    maxSeq: maxSeq,
                    totalRecords: total,
                    conflicts: conflicts.isEmpty ? nil : conflicts
                ))

            case ("GET", "/api/v1/sync/changes"):
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let since = Int64(comps?.queryItems?.first(where: { $0.name == "since" })?.value ?? "0") ?? 0
                Self.lock.lock()
                let items = Self.store.values
                    .filter { ($0.serverSeq ?? 0) > since }
                    .sorted { ($0.serverSeq ?? 0) < ($1.serverSeq ?? 0) }
                let high = Self.seq
                let total = Int64(Self.store.count)
                Self.lock.unlock()
                let nextSeq = items.last?.serverSeq ?? since
                respond(statusCode: 200, body: MetadataPullResponseDTO(
                    items: items,
                    nextSeq: nextSeq,
                    hasMore: false,
                    highSeq: high,
                    totalRecords: total
                ))

            default:
                respond(statusCode: 404, body: MetadataServerErrorDTO(code: "NOT_FOUND", message: "未找到路由"))
            }
        }

        override func stopLoading() {}

        private func readBody(from req: URLRequest) -> Data {
            if let data = req.httpBody { return data }
            guard let stream = req.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var out = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n > 0 { out.append(buf, count: n) } else { break }
            }
            return out
        }

        private func respond<T: Encodable>(statusCode: Int, body: T) {
            let data = (try? JSONEncoder().encode(body)) ?? Data()
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    @MainActor
    func testExternalSelfHostedServerBidirectionalSyncAndAuthHandling() async throws {
        MockMetadataServerProtocol.reset()
        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.protocolClasses = [MockMetadataServerProtocol.self]
        let mockSession = URLSession(configuration: sessionCfg)

        let centerA = MetadataCenterService.makeInMemoryForTesting(deviceId: "mac-studio", urlSession: mockSession)
        let centerB = MetadataCenterService.makeInMemoryForTesting(deviceId: "macbook-pro", urlSession: mockSession)

        let coordA = AppCoordinator(inMemoryOnly: true, customMetadataCenter: centerA)
        let coordB = AppCoordinator(inMemoryOnly: true, customMetadataCenter: centerB)

        // 1. 验证错误 Token 触发 .authFailed 状态反馈
        coordA.externalMetadataCenterEnabled = true
        coordA.externalMetadataServerURL = "https://sync.aurawall.local"
        coordA.externalMetadataAPIToken = "wrong-token"
        let badAuth = await coordA.testExternalMetadataCenterConnection(silentToast: true)
        XCTAssertFalse(badAuth)
        if case .authFailed = coordA.metadataCenterSyncState {
            // 符合预期
        } else {
            XCTFail("错误 Token 应将状态置为 .authFailed，实际为 \(coordA.metadataCenterSyncState)")
        }

        // 2. 配置正确 Token，在设备 A 产生已分析壁纸并推送至自建数据中心
        coordA.externalMetadataAPIToken = MockMetadataServerProtocol.expectedToken
        let sharedHash = String(repeating: "c3d4", count: 16)
        let itemOnA = WallpaperItem(
            title: "original_on_a",
            filePath: "/tmp/a.png",
            fileHash: sharedHash,
            contentHash: sharedHash,
            fileSizeBytes: 3_145_728,
            storageType: .managed,
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#0EA5E9",
            standardColor: .cyan,
            styleCategory: .nightSky,
            tags: [
                WallpaperTagEntry(name: "流萤", source: .character),
                WallpaperTagEntry(name: "崩坏：星穹铁道", source: .copyright)
            ],
            isFavorite: true,
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            originalTitle: "ホタルの夜空",
            authorName: "星穹画师",
            artworkId: "11998877",
            metadataFetched: true
        )
        coordA.modelContext.insert(itemOnA)
        coordA.saveStore()
        coordA.memorizeWallpaperMetadata(itemOnA)
        XCTAssertEqual(coordA.metadataCenterPendingOutboxCount, 1)

        let pushOK = await coordA.syncWithExternalMetadataCenter(forceFullPush: false, silent: true)
        XCTAssertTrue(pushOK)
        XCTAssertEqual(coordA.metadataCenterPendingOutboxCount, 0)
        XCTAssertEqual(coordA.metadataCenterRemoteTotalCount, 1)
        XCTAssertEqual(coordA.metadataCenterSyncState, .idle)

        // 3. 设备 B 先存在同内容但不同文件名且未分析的图片，连接同一数据中心同步后当场自动补齐附属信息
        let itemOnB = WallpaperItem(
            title: "renamed_on_macbook_b",
            filePath: "/Users/bob/Pictures/renamed_on_macbook_b.png",
            fileHash: sharedHash,
            contentHash: sharedHash,
            fileSizeBytes: 3_145_728,
            storageType: .managed,
            isAnalyzed: false
        )
        coordB.modelContext.insert(itemOnB)
        coordB.saveStore()

        coordB.externalMetadataCenterEnabled = true
        coordB.externalMetadataServerURL = "https://sync.aurawall.local"
        coordB.externalMetadataAPIToken = MockMetadataServerProtocol.expectedToken

        let pullOK = await coordB.syncWithExternalMetadataCenter(forceFullPush: false, silent: true)
        XCTAssertTrue(pullOK)
        XCTAssertEqual(coordB.metadataCenterMemorizedCount, 1)
        XCTAssertTrue(itemOnB.isAnalyzed)
        XCTAssertTrue(itemOnB.isFavorite)
        XCTAssertEqual(itemOnB.styleCategory, .nightSky)
        XCTAssertEqual(itemOnB.originalTitle, "ホタルの夜空")
        XCTAssertEqual(itemOnB.authorName, "星穹画师")
        XCTAssertTrue(itemOnB.tags.contains(where: { $0.name == "流萤" && $0.source == .character }))
    }

    @MainActor
    func testContentRatingAndManualOverridePreservedAcrossMergeAndApply() {
        let hash = String(repeating: "e5f6", count: 16)

        // 设备 A 用户手动将某张被误判的泳装图解除 R-18（锁定为 safe + manualOverride）
        let manualSafeRec = WallpaperMetadataRecord(
            contentHash: hash,
            isAnalyzed: true,
            contentRating: WallpaperContentRating.safe.rawValue,
            isRatingManuallyOverridden: true,
            clientUpdatedAt: 1_000,
            originDeviceId: "mac-a"
        )

        // 设备 B 稍后自动跑完 AI 误推送了非手动的 r18 记录（时间戳更新 2_000，但非手动锁定）
        let autoR18Rec = WallpaperMetadataRecord(
            contentHash: hash,
            isAnalyzed: true,
            contentRating: WallpaperContentRating.r18.rawValue,
            isRatingManuallyOverridden: nil,
            clientUpdatedAt: 2_000,
            originDeviceId: "mac-b"
        )

        let merged = WallpaperMetadataRecord.merge(existing: manualSafeRec, incoming: autoR18Rec)
        XCTAssertEqual(merged.contentRating, WallpaperContentRating.safe.rawValue, "用户手动覆盖的分级应优先于其他设备的自动推理结果")
        XCTAssertEqual(merged.isRatingManuallyOverridden, true)

        let targetItem = WallpaperItem(
            title: "test_apply_rating",
            filePath: "/tmp/test_apply_rating.png",
            fileHash: hash,
            contentHash: hash,
            contentRating: .r18
        )
        merged.apply(to: targetItem, additiveMergeWithLocal: false)
        XCTAssertFalse(targetItem.isR18)
        XCTAssertTrue(targetItem.isContentRatingLockedByUser)
    }

    @MainActor
    func testFocalPointAndManualOverridePreservedAcrossMergeAndApply() {
        let hash = String(repeating: "a7c9", count: 16)

        // 设备 A 用户在检视栏手动微调锁定了竖图预览焦点 (0.46, 0.19)
        let manualFocalRec = WallpaperMetadataRecord(
            contentHash: hash,
            isAnalyzed: true,
            focalPointX: 0.46,
            focalPointY: 0.19,
            isFocalPointManuallyOverridden: true,
            clientUpdatedAt: 1_000,
            originDeviceId: "mac-a"
        )

        // 设备 B 稍后自动跑出默认/自动焦点 (0.50, 0.34) 并推送更高时间戳
        let autoFocalRec = WallpaperMetadataRecord(
            contentHash: hash,
            isAnalyzed: true,
            focalPointX: 0.50,
            focalPointY: 0.34,
            isFocalPointManuallyOverridden: nil,
            clientUpdatedAt: 2_500,
            originDeviceId: "mac-b"
        )

        let merged = WallpaperMetadataRecord.merge(existing: manualFocalRec, incoming: autoFocalRec)
        XCTAssertEqual(merged.isFocalPointManuallyOverridden, true, "手动微调锁定的预览焦点在多端同步中必须优先保留")
        XCTAssertEqual(merged.focalPointX ?? 0, 0.46, accuracy: 0.001)
        XCTAssertEqual(merged.focalPointY ?? 0, 0.19, accuracy: 0.001)

        let targetItem = WallpaperItem(
            title: "test_apply_focal",
            filePath: "/tmp/test_apply_focal.png",
            fileHash: hash,
            contentHash: hash,
            pixelWidth: 1280,
            pixelHeight: 2560,
            focalPointX: 0.50,
            focalPointY: 0.50
        )
        merged.apply(to: targetItem, additiveMergeWithLocal: false)
        XCTAssertTrue(targetItem.isFocalPointLockedByUser)
        XCTAssertEqual(targetItem.resolvedFocalPoint.x, 0.46, accuracy: 0.001)
        XCTAssertEqual(targetItem.resolvedFocalPoint.y, 0.19, accuracy: 0.001)
    }
}
