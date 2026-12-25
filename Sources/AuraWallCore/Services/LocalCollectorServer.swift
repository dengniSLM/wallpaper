import Foundation
import Network

// MARK: - 本地 127.0.0.1:27182 原图采集 HTTP 服务与防盗链下载器

public final class LocalCollectorServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 27182

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.aurawall.localcollector", qos: .userInitiated)
    public private(set) var isRunning: Bool = false

    private var cachedWallpaperCount: Int = 0
    private var cachedActiveRuleName: String = "默认兜底池"
    private let onCollectPayloads: @Sendable ([WebCollectRequestPayload]) -> Void

    public init(
        onCollectPayloads: @escaping @Sendable ([WebCollectRequestPayload]) -> Void
    ) {
        self.onCollectPayloads = onCollectPayloads
    }

    public func updateStatusSnapshot(wallpaperCount: Int, activeRuleName: String) {
        queue.async { [weak self] in
            self?.cachedWallpaperCount = wallpaperCount
            self?.cachedActiveRuleName = activeRuleName
        }
    }

    deinit {
        stop()
    }

    public func start(port: UInt16 = LocalCollectorServer.defaultPort) {
        queue.async { [weak self] in
            guard let self = self, !self.isRunning else { return }
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                // 严格限制仅本地回环接口 127.0.0.1 访问，确保零局域网暴露安全
                params.requiredLocalEndpoint = NWEndpoint.hostPort(
                    host: NWEndpoint.Host("127.0.0.1"),
                    port: NWEndpoint.Port(rawValue: port)!
                )

                let nwListener = try NWListener(using: params)
                nwListener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        self?.isRunning = true
                    case .failed, .cancelled:
                        self?.isRunning = false
                    default:
                        break
                    }
                }
                nwListener.newConnectionHandler = { [weak self] connection in
                    self?.handleConnection(connection)
                }
                nwListener.start(queue: self.queue)
                self.listener = nwListener
            } catch {
                self.isRunning = false
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.listener?.cancel()
            self?.listener = nil
            self?.isRunning = false
        }
    }

    // MARK: - HTTP 连接与分片读取处理

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveFullHTTPRequest(on: connection, accumulated: Data())
    }

    private func receiveFullHTTPRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] content, _, isComplete, error in
            guard let self = self else {
                connection.cancel()
                return
            }

            var buffer = accumulated
            if let chunk = content {
                buffer.append(chunk)
            }

            // 保护上限 25MB（防止异常大包，同时足够承载单张插件回传的 Base64 原图兜底）
            if buffer.count > 25 * 1024 * 1024 {
                self.sendJSONResponse(on: connection, status: "413 Payload Too Large", json: #"{"ok":false,"error":"payload_too_large"}"#)
                return
            }

            if let parsed = Self.tryParseHTTPRequest(from: buffer) {
                self.routeHTTPRequest(method: parsed.method, path: parsed.path, body: parsed.body, on: connection)
                return
            }

            if isComplete || error != nil {
                connection.cancel()
                return
            }

            self.receiveFullHTTPRequest(on: connection, accumulated: buffer)
        }
    }

    private static func tryParseHTTPRequest(from data: Data) -> (method: String, path: String, body: Data)? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEndRange = data.range(of: separator) else {
            return nil
        }

        let headerData = data.subdata(in: 0..<headerEndRange.lowerBound)
        guard let headerStr = String(data: headerData, encoding: .utf8) else {
            return nil
        }

        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2 && kv[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                contentLength = Int(kv[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }

        let bodyStart = headerEndRange.upperBound
        let receivedBodyCount = data.count - bodyStart
        guard receivedBodyCount >= contentLength else {
            // Body 尚未接收完整，继续读取下一个 TCP 分片
            return nil
        }

        let body = data.subdata(in: bodyStart..<(bodyStart + contentLength))
        return (method, path, body)
    }

    // MARK: - 路由分发（支持 Chromium MV3 Private Network CORS）

    private func routeHTTPRequest(method: String, path: String, body: Data, on connection: NWConnection) {
        if method == "OPTIONS" {
            sendJSONResponse(on: connection, status: "204 No Content", json: "")
            return
        }

        let cleanPath = path.components(separatedBy: "?").first ?? path

        if method == "GET" && cleanPath == "/api/v1/status" {
            let escapedRule = cachedActiveRuleName.replacingOccurrences(of: "\"", with: "\\\"")
            let json = """
            {"ok":true,"app":"AuraWall","version":"1.0.0","wallpaperCount":\(cachedWallpaperCount),"activeRule":"\(escapedRule)"}
            """
            sendJSONResponse(on: connection, status: "200 OK", json: json)
            return
        }

        if method == "POST" && cleanPath == "/api/v1/collect" {
            struct BatchWrapper: Decodable {
                let items: [WebCollectRequestPayload]
            }

            let decoder = JSONDecoder()
            if let batch = try? decoder.decode(BatchWrapper.self, from: body), !batch.items.isEmpty {
                onCollectPayloads(batch.items)
                sendJSONResponse(on: connection, status: "202 Accepted", json: #"{"ok":true,"accepted":\#(batch.items.count)}"#)
            } else if let single = try? decoder.decode(WebCollectRequestPayload.self, from: body) {
                onCollectPayloads([single])
                sendJSONResponse(on: connection, status: "202 Accepted", json: #"{"ok":true,"accepted":1}"#)
            } else {
                sendJSONResponse(on: connection, status: "400 Bad Request", json: #"{"ok":false,"error":"invalid_json"}"#)
            }
            return
        }

        sendJSONResponse(on: connection, status: "404 Not Found", json: #"{"ok":false,"error":"not_found"}"#)
    }

    private func sendJSONResponse(on connection: NWConnection, status: String, json: String) {
        let bodyBytes = Data(json.utf8)
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(bodyBytes.count)",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type",
            "Access-Control-Allow-Private-Network: true",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var packet = Data(headers.utf8)
        packet.append(bodyBytes)

        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - 防盗链原图下载（支持 Pixiv .png -> .jpg -> .webp 自动扩展名探测回退）

    public static func downloadOriginalImageData(for payload: WebCollectRequestPayload) async throws -> (data: Data, ext: String) {
        // 1. 若浏览器插件已直接抓取回传了 Base64 原图数据，直接解码秒入库
        if let b64 = payload.imageBase64, !b64.isEmpty {
            let cleanB64 = b64.components(separatedBy: ",").last ?? b64
            if let decoded = Data(base64Encoded: cleanB64, options: .ignoreUnknownCharacters), decoded.count > 256 {
                return (decoded, StorageService.detectImageExtension(from: decoded))
            }
        }

        // 2. 构建候选原图地址（针对 Pixiv / Wallhaven 缩略图升级后的不确定扩展名做无缝回退）
        var candidateURLs: [String] = [payload.imageUrl]
        if payload.imageUrl.contains("i.pximg.net/img-original/") || payload.imageUrl.contains("w.wallhaven.cc/full/") {
            let baseWithoutExt = (payload.imageUrl as NSString).deletingPathExtension
            for ext in ["png", "jpg", "webp"] {
                let candidate = "\(baseWithoutExt).\(ext)"
                if !candidateURLs.contains(candidate) {
                    candidateURLs.append(candidate)
                }
            }
        }

        var lastError: Error = URLError(.cannotLoadFromNetwork)
        for urlStr in candidateURLs {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 30.0
            req.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15",
                forHTTPHeaderField: "User-Agent"
            )
            if let referer = payload.referer, !referer.isEmpty {
                req.setValue(referer, forHTTPHeaderField: "Referer")
            } else if urlStr.contains("pximg.net") {
                req.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
            }

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let httpResp = resp as? HTTPURLResponse, !(200...299).contains(httpResp.statusCode) {
                    lastError = NSError(
                        domain: "OriginalDownloader",
                        code: httpResp.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResp.statusCode)"]
                    )
                    continue
                }
                guard data.count >= 512 else {
                    continue
                }
                let ext = StorageService.detectImageExtension(from: data)
                return (data, ext)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
