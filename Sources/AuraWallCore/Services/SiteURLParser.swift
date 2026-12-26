import Foundation

// MARK: - 网页原图 URL 智能解析与穿透提取器

public actor SiteURLParser {
    public static let shared = SiteURLParser()

    private static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    private init() {}

    /// 检测剪贴板字符串是否包含可采集的壁纸网站或图片链接
    public static func extractCandidateURL(from rawText: String) -> URL? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count < 2048 else { return nil }

        // 提取第一段 http/https URL
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let matchedURL = detector?.firstMatch(in: trimmed, options: [], range: range)?.url ?? URL(string: trimmed)

        guard let url = matchedURL,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.lowercased() else {
            return nil
        }

        let knownHosts = ["pixiv.net", "pximg.net", "wallhaven.cc", "unsplash.com", "konachan.com", "konachan.net", "yande.re", "danbooru.donmai.us", "twimg.com"]
        if knownHosts.contains(where: { host.contains($0) }) {
            return url
        }

        let ext = url.pathExtension.lowercased()
        if StorageService.supportedExtensions.contains(ext) {
            return url
        }
        return nil
    }

    /// 根据输入网页或缩略图 URL 解析出高清原图下载载荷列表（全面接入多站点 Cookie / API Key 与 Pixiv 多 P 策略）
    public func resolveOriginalPayloads(
        from inputURL: URL,
        pixivCookie: String? = nil,
        auth: SiteAuthBundle? = nil
    ) async throws -> [WebCollectRequestPayload] {
        let resolvedAuth = auth ?? SiteAuthBundle(pixivRaw: pixivCookie ?? "")
        let host = (inputURL.host ?? "").lowercased()
        let abs = inputURL.absoluteString

        // 1. Pixiv 作品详情页或 pximg 缩略图链接
        if host.contains("pixiv.net") || host.contains("pximg.net") {
            return try await resolvePixiv(url: inputURL, auth: resolvedAuth)
        }

        // 2. Wallhaven 详情页或缩略图链接
        if host.contains("wallhaven.cc") {
            return try await resolveWallhaven(url: inputURL, auth: resolvedAuth)
        }

        // 3. Unsplash 照片页或图片 CDN 链接
        if host.contains("unsplash.com") {
            return try await resolveUnsplash(url: inputURL, auth: resolvedAuth)
        }

        // 4. Konachan / Yande.re 二次元壁纸图站
        if host.contains("konachan.") || host.contains("yande.re") {
            return try await resolveMoebooru(url: inputURL, auth: resolvedAuth)
        }

        // 5. Danbooru 二次元无损原图站
        if host.contains("danbooru.donmai.us") {
            return try await resolveDanbooru(url: inputURL, auth: resolvedAuth)
        }

        // 6. Twitter / X 图片 CDN 自动升级为 :orig 原图
        if host.contains("twimg.com") && abs.contains("/media/") {
            let upgraded = Self.upgradeTwitterImageURL(inputURL)
            return [WebCollectRequestPayload(
                imageUrl: upgraded,
                pageUrl: abs,
                referer: "https://x.com/",
                title: inputURL.deletingPathExtension().lastPathComponent,
                platform: WallpaperSourcePlatform.web.rawValue,
                tags: ["Twitter原图"]
            )]
        }

        // 7. 通用图片直链或普通网页嗅探兜底
        let ext = inputURL.pathExtension.lowercased()
        if StorageService.supportedExtensions.contains(ext) {
            let originReferer = "\(inputURL.scheme ?? "https")://\(host)/"
            return [WebCollectRequestPayload(
                imageUrl: abs,
                pageUrl: abs,
                referer: originReferer,
                title: inputURL.deletingPathExtension().lastPathComponent,
                platform: WallpaperSourcePlatform.web.rawValue
            )]
        }

        return try await resolveGenericWebPage(url: inputURL, auth: resolvedAuth)
    }

    // MARK: - 各大壁纸站专项原图穿透逻辑

    /// Pixiv 缩略图 URL 直接升级为 img-original 无损原图链接（供同步解析与单元测试）
    public static func upgradePixivThumbnailToOriginal(_ thumbURLString: String) -> String? {
        guard thumbURLString.contains("pximg.net") else { return nil }
        if thumbURLString.contains("/img-original/") {
            return thumbURLString
        }
        // 示例: https://i.pximg.net/c/540x540_70/img-master/img/2024/05/12/00/00/00/118654321_p0_master1200.jpg
        // 目标: https://i.pximg.net/img-original/img/2024/05/12/00/00/00/118654321_p0.png
        let pattern = #"https?://i\.pximg\.net/(?:c/[^/]+/)?(?:img-master|custom-thumb)/img/(\d{4}/\d{2}/\d{2}/\d{2}/\d{2}/\d{2}/\d+_p\d+)(?:_[^.]+)?\.[a-zA-Z]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: thumbURLString, range: NSRange(thumbURLString.startIndex..., in: thumbURLString)),
              let pathRange = Range(match.range(at: 1), in: thumbURLString) else {
            return nil
        }
        let corePath = String(thumbURLString[pathRange])
        return "https://i.pximg.net/img-original/img/\(corePath).png"
    }

    /// Wallhaven 缩略图或短链提取作品 6 位 ID
    public static func extractWallhavenId(from urlString: String) -> String? {
        if let regex = try? NSRegularExpression(pattern: #"wallhaven\.cc/w/([a-z0-9]{4,8})"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: urlString, range: NSRange(urlString.startIndex..., in: urlString)),
           let r = Range(m.range(at: 1), in: urlString) {
            return String(urlString[r]).lowercased()
        }
        if let regex = try? NSRegularExpression(pattern: #"(?:wallhaven-|/)([a-z0-9]{6})\.(?:jpg|png|webp)"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: urlString, range: NSRange(urlString.startIndex..., in: urlString)),
           let r = Range(m.range(at: 1), in: urlString) {
            return String(urlString[r]).lowercased()
        }
        return nil
    }

    /// Twitter / X 媒体图片升级为 name=orig 无损尺寸
    public static func upgradeTwitterImageURL(_ url: URL) -> String {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        var items = comps.queryItems ?? []
        if items.contains(where: { $0.name == "name" }) {
            items = items.map { $0.name == "name" ? URLQueryItem(name: "name", value: "orig") : $0 }
        } else {
            items.append(URLQueryItem(name: "name", value: "orig"))
        }
        if !items.contains(where: { $0.name == "format" }) {
            let ext = url.pathExtension.lowercased()
            if !ext.isEmpty {
                items.append(URLQueryItem(name: "format", value: ext))
            }
        }
        comps.queryItems = items
        return comps.url?.absoluteString ?? url.absoluteString
    }

    private func resolvePixiv(url: URL, auth: SiteAuthBundle) async throws -> [WebCollectRequestPayload] {
        let abs = url.absoluteString

        // 若直接传入 pximg 缩略图或原图链接
        if url.host?.contains("pximg.net") == true {
            let upgraded = Self.upgradePixivThumbnailToOriginal(abs) ?? abs
            let artId = Self.extractPixivIllustId(from: upgraded)
            let pageUrl = artId.map { "https://www.pixiv.net/artworks/\($0)" } ?? "https://www.pixiv.net/"
            return [WebCollectRequestPayload(
                imageUrl: upgraded,
                pageUrl: pageUrl,
                referer: "https://www.pixiv.net/",
                title: artId.map { "Pixiv_\($0)" } ?? url.deletingPathExtension().lastPathComponent,
                artworkId: artId,
                platform: WallpaperSourcePlatform.pixiv.rawValue,
                tags: ["Pixiv"]
            )]
        }

        // 从作品详情页 URL 提取 illustId
        guard let illustId = Self.extractPixivIllustId(from: abs) else {
            throw URLError(.badURL)
        }

        let meta = try await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: illustId, auth: auth)
        let maxPages = auth.pixivMultiPagePolicy.maxPageCount
        let multiURLs = await PlatformMetadataFetcher.shared.fetchPixivOriginalPageURLs(
            illustId: illustId,
            maxPages: maxPages,
            auth: auth
        )

        let baseTitle = meta.originalTitle ?? "Pixiv_\(illustId)"
        if multiURLs.count > 1 {
            return multiURLs.enumerated().map { idx, pageImgURL in
                WebCollectRequestPayload(
                    imageUrl: pageImgURL,
                    pageUrl: meta.sourcePageUrl,
                    referer: "https://www.pixiv.net/",
                    title: "\(baseTitle) (p\(idx))",
                    author: meta.authorName,
                    authorId: meta.authorId,
                    artworkId: illustId,
                    platform: WallpaperSourcePlatform.pixiv.rawValue,
                    tags: meta.tags
                )
            }
        }

        guard let origUrl = multiURLs.first ?? meta.originalImageUrl else {
            throw NSError(domain: "SiteURLParser", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "无法直接读取该 Pixiv 作品原图（可能为登录受限作品），请在「设置 -> 站点凭证」填入 Pixiv Cookie 或使用浏览器插件采集"
            ])
        }

        return [WebCollectRequestPayload(
            imageUrl: origUrl,
            pageUrl: meta.sourcePageUrl,
            referer: "https://www.pixiv.net/",
            title: baseTitle,
            author: meta.authorName,
            authorId: meta.authorId,
            artworkId: illustId,
            platform: WallpaperSourcePlatform.pixiv.rawValue,
            tags: meta.tags
        )]
    }

    private static func extractPixivIllustId(from str: String) -> String? {
        let patterns = [
            #"artworks/(\d+)"#,
            #"illust_id=(\d+)"#,
            #"/(\d+)_p\d+"#
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat),
               let m = regex.firstMatch(in: str, range: NSRange(str.startIndex..., in: str)),
               let r = Range(m.range(at: 1), in: str) {
                return String(str[r])
            }
        }
        return nil
    }

    private func resolveWallhaven(url: URL, auth: SiteAuthBundle) async throws -> [WebCollectRequestPayload] {
        let abs = url.absoluteString
        if abs.contains("w.wallhaven.cc/full/") {
            return [WebCollectRequestPayload(
                imageUrl: abs,
                pageUrl: abs,
                referer: "https://wallhaven.cc/",
                title: url.deletingPathExtension().lastPathComponent,
                platform: WallpaperSourcePlatform.wallhaven.rawValue
            )]
        }

        guard let whId = Self.extractWallhavenId(from: abs) else {
            throw URLError(.badURL)
        }

        let meta = try await PlatformMetadataFetcher.shared.fetchWallhavenMetadata(wallhavenId: whId, auth: auth)
        guard let imgUrl = meta.originalImageUrl else {
            throw URLError(.cannotParseResponse)
        }

        return [WebCollectRequestPayload(
            imageUrl: imgUrl,
            pageUrl: meta.sourcePageUrl,
            referer: "https://wallhaven.cc/",
            title: meta.originalTitle ?? "Wallhaven_\(whId)",
            author: meta.authorName,
            authorId: meta.authorId,
            artworkId: whId,
            platform: WallpaperSourcePlatform.wallhaven.rawValue,
            tags: meta.tags
        )]
    }

    private func resolveUnsplash(url: URL, auth: SiteAuthBundle) async throws -> [WebCollectRequestPayload] {
        let abs = url.absoluteString
        if url.host?.contains("images.unsplash.com") == true {
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            // 移除尺寸裁剪限制参数以获取最高清原图
            let blockedParams: Set<String> = ["w", "h", "fit", "crop", "q", "auto"]
            let cleanItems = (comps?.queryItems ?? []).filter { !blockedParams.contains($0.name.lowercased()) }
            comps?.queryItems = cleanItems.isEmpty ? nil : cleanItems
            let rawFullURL = comps?.url?.absoluteString ?? abs
            return [WebCollectRequestPayload(
                imageUrl: rawFullURL,
                pageUrl: abs,
                referer: "https://unsplash.com/",
                title: "Unsplash_\(Int(Date().timeIntervalSince1970))",
                platform: WallpaperSourcePlatform.unsplash.rawValue,
                tags: ["Unsplash", "摄影"]
            )]
        }

        // Unsplash 照片详情页提取照片 ID 并通过公开页面抓取原图地址
        return try await resolveGenericWebPage(url: url, overridePlatform: .unsplash, auth: auth)
    }

    private func resolveMoebooru(url: URL, auth: SiteAuthBundle) async throws -> [WebCollectRequestPayload] {
        let abs = url.absoluteString
        guard let regex = try? NSRegularExpression(pattern: #"/post/show/(\d+)"#),
              let match = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
              let idRange = Range(match.range(at: 1), in: abs) else {
            return try await resolveGenericWebPage(url: url, overridePlatform: .konachan, auth: auth)
        }
        let postId = String(abs[idRange])
        let scheme = url.scheme ?? "https"
        let host = url.host ?? "konachan.com"
        guard let apiURL = URL(string: "\(scheme)://\(host)/post.json?tags=id:\(postId)") else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: apiURL)
        auth.applyMoebooruHeaders(to: &req, host: host)
        let (data, _) = try await URLSession.shared.data(for: req)

        struct MoePost: Decodable {
            let id: Int
            let author: String?
            let file_url: String?
            let jpeg_url: String?
            let tags: String?
        }

        let posts = try JSONDecoder().decode([MoePost].self, from: data)
        guard let post = posts.first, let fileUrl = post.file_url ?? post.jpeg_url else {
            throw URLError(.cannotParseResponse)
        }
        let tagList = (post.tags ?? "").split(separator: " ").prefix(10).map { String($0) }

        return [WebCollectRequestPayload(
            imageUrl: fileUrl,
            pageUrl: abs,
            referer: "\(scheme)://\(host)/",
            title: "Konachan_\(postId)",
            author: post.author,
            authorId: post.author,
            artworkId: postId,
            platform: WallpaperSourcePlatform.konachan.rawValue,
            tags: tagList
        )]
    }

    private func resolveDanbooru(url: URL, auth: SiteAuthBundle) async throws -> [WebCollectRequestPayload] {
        let abs = url.absoluteString
        guard let regex = try? NSRegularExpression(pattern: #"/post(?:s|/show)/(\d+)"#),
              let match = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
              let idRange = Range(match.range(at: 1), in: abs) else {
            return try await resolveGenericWebPage(url: url, overridePlatform: .web, auth: auth)
        }
        let postId = String(abs[idRange])
        guard let apiURL = URL(string: "https://danbooru.donmai.us/posts/\(postId).json") else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: apiURL)
        req.timeoutInterval = 12.0
        auth.applyDanbooruHeaders(to: &req)

        let (data, _) = try await URLSession.shared.data(for: req)
        struct DanbooruPost: Decodable {
            let id: Int
            let file_url: String?
            let large_file_url: String?
            let pixiv_id: Int?
            let tag_string_artist: String?
            let tag_string_character: String?
            let tag_string_copyright: String?
            let tag_string_general: String?
        }

        let post = try JSONDecoder().decode(DanbooruPost.self, from: data)
        guard let fileUrl = post.file_url ?? post.large_file_url else {
            throw NSError(domain: "SiteURLParser", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "该 Danbooru 帖子原图直链受限，请在「设置 -> 站点凭证」配置 Danbooru 登录凭证"
            ])
        }

        let rawFirstArtistTag = post.tag_string_artist?.split(separator: " ").first.map(String.init)
        let artist = post.tag_string_artist?.replacingOccurrences(of: "_", with: " ")
        var tags: [String] = []
        for rawGroup in [post.tag_string_copyright, post.tag_string_character, post.tag_string_general] {
            if let g = rawGroup {
                for tok in g.split(separator: " ").prefix(4) {
                    let clean = String(tok).replacingOccurrences(of: "_", with: " ")
                    if !clean.isEmpty && !tags.contains(clean) { tags.append(clean) }
                }
            }
        }

        let charPart = post.tag_string_character?.split(separator: " ").first.map { String($0).replacingOccurrences(of: "_", with: " ") }
        let copyPart = post.tag_string_copyright?.split(separator: " ").first.map { String($0).replacingOccurrences(of: "_", with: " ") }
        let nameParts = [charPart, copyPart].compactMap { $0 }.filter { !$0.isEmpty }
        var title = nameParts.isEmpty ? "Danbooru_\(postId)" : "\(nameParts.joined(separator: " · ").capitalized) (#\(postId))"

        if let pxId = post.pixiv_id,
           let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: String(pxId), auth: auth) {
            if let pxTitle = pxMeta.originalTitle, !pxTitle.isEmpty {
                title = pxTitle
            }
            if !pxMeta.tags.isEmpty {
                tags = pxMeta.tags
            }
        }

        return [WebCollectRequestPayload(
            imageUrl: fileUrl,
            pageUrl: "https://danbooru.donmai.us/posts/\(postId)",
            referer: "https://danbooru.donmai.us/",
            title: title,
            author: artist,
            authorId: rawFirstArtistTag,
            artworkId: postId,
            platform: WallpaperSourcePlatform.web.rawValue,
            tags: tags
        )]
    }

    private func resolveGenericWebPage(
        url: URL,
        overridePlatform: WallpaperSourcePlatform = .web,
        auth: SiteAuthBundle = .empty
    ) async throws -> [WebCollectRequestPayload] {
        var req = URLRequest(url: url)
        req.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10.0

        let (data, response) = try await URLSession.shared.data(for: req)
        if let mime = response.mimeType?.lowercased(), mime.hasPrefix("image/") {
            return [WebCollectRequestPayload(
                imageUrl: url.absoluteString,
                pageUrl: url.absoluteString,
                referer: url.absoluteString,
                title: url.deletingPathExtension().lastPathComponent,
                platform: overridePlatform.rawValue
            )]
        }

        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw URLError(.cannotDecodeContentData)
        }

        // 提取 og:image 或 twitter:image
        let metaPattern = #"<meta[^>]+(?:property|name)=["'](?:og:image|twitter:image)["'][^>]+content=["']([^"']+)["']"#
        if let regex = try? NSRegularExpression(pattern: metaPattern, options: .caseInsensitive),
           let m = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let r = Range(m.range(at: 1), in: html) {
            var imgStr = String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
            if imgStr.hasPrefix("//") {
                imgStr = "https:" + imgStr
            } else if imgStr.hasPrefix("/"), let host = url.host {
                imgStr = "\(url.scheme ?? "https")://\(host)\(imgStr)"
            }
            return [WebCollectRequestPayload(
                imageUrl: imgStr,
                pageUrl: url.absoluteString,
                referer: url.absoluteString,
                title: url.host ?? "WebWallpaper",
                platform: overridePlatform.rawValue
            )]
        }

        throw NSError(domain: "SiteURLParser", code: 404, userInfo: [
            NSLocalizedDescriptionKey: "未在该页面找到可提取的高清原图地址"
        ])
    }
}
