import Foundation
import CryptoKit

// MARK: - 支持凭证配置与鉴权校验的第三方壁纸/搜源站点

public enum CredentialSite: String, CaseIterable, Identifiable, Codable, Sendable {
    case pixiv = "pixiv"
    case wallhaven = "wallhaven"
    case sauceNAO = "sauceNAO"
    case danbooru = "danbooru"
    case moebooru = "moebooru"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pixiv: return "Pixiv 插画社区"
        case .wallhaven: return "Wallhaven 高清壁纸库"
        case .sauceNAO: return "SauceNAO 搜原图引擎"
        case .danbooru: return "Danbooru 无损图站"
        case .moebooru: return "Konachan / Yande.re"
        }
    }

    public var shortName: String {
        switch self {
        case .pixiv: return "Pixiv"
        case .wallhaven: return "Wallhaven"
        case .sauceNAO: return "SauceNAO"
        case .danbooru: return "Danbooru"
        case .moebooru: return "Konachan"
        }
    }

    public var iconName: String {
        switch self {
        case .pixiv: return "paintbrush.pointed.fill"
        case .wallhaven: return "photo.artframe"
        case .sauceNAO: return "sparkle.magnifyingglass"
        case .danbooru: return "sparkles.rectangle.stack.fill"
        case .moebooru: return "wand.and.stars"
        }
    }

    public var accentColorHex: String {
        switch self {
        case .pixiv: return "#0096FA"
        case .wallhaven: return "#14B8A6"
        case .sauceNAO: return "#6366F1"
        case .danbooru: return "#F59E0B"
        case .moebooru: return "#EC4899"
        }
    }

    public var capabilitySubtitle: String {
        switch self {
        case .pixiv:
            return "支持直接粘贴完整浏览器 Cookie（或请求头 / cURL / JSON），软件自动提取 PHPSESSID 等会话信息；解锁免插件直链原图下载、多 P 图集抓取、受限作品中文标签补全与搜源穿透。"
        case .wallhaven:
            return "支持粘贴完整浏览器登录 Cookie 或 32 位官方 API Key（自动识别）；解锁 Sketchy / NSFW 受限分级 4K/8K 原图解析与更高请求配额。"
        case .sauceNAO:
            return "支持粘贴免费注册的 API Key（或含 api_key=... 的链接自动提取），在「全网搜原图」中激活亿级 Pixiv 与插画数据库精准直搜。获取方式：点击右上角「获取免费 Key」访问 saucenao.com/user.php?page=search-api，注册并登录后在 Account → api 页面免费复制。"
        case .danbooru:
            return "支持粘贴完整浏览器 Cookie（含 _danbooru2_session）或「用户名:APIKey」；解锁帖子直链无损原图下载并提升搜原图上游穿透率。"
        case .moebooru:
            return "支持粘贴 Konachan / Yande.re 完整浏览器 Cookie（含 login、pass_hash、cf_clearance）；绕过站点人机护盾并同步高清壁纸标签。"
        }
    }

    public var inputPlaceholder: String {
        switch self {
        case .pixiv:
            return "粘贴完整 Cookie 字符串（如 first_visit_datetime_pc=...; PHPSESSID=123456_xxx; ...）、Request Headers、cURL 或 JSON..."
        case .wallhaven:
            return "粘贴完整浏览器 Cookie（含 wallhaven_session=...）或 32 位 Wallhaven API Key..."
        case .sauceNAO:
            return "粘贴 SauceNAO 40 位 API Key（或包含 api_key=xxx 的完整请求链接）..."
        case .danbooru:
            return "粘贴完整浏览器 Cookie（含 _danbooru2_session=...）或 用户名:APIKey..."
        case .moebooru:
            return "粘贴 Konachan / Yande.re 完整浏览器 Cookie（如 login=...; pass_hash=...; cf_clearance=...）..."
        }
    }

    public var portalURL: URL {
        switch self {
        case .pixiv: return URL(string: "https://www.pixiv.net/")!
        case .wallhaven: return URL(string: "https://wallhaven.cc/settings/account")!
        case .sauceNAO: return URL(string: "https://saucenao.com/user.php?page=search-api")!
        case .danbooru: return URL(string: "https://danbooru.donmai.us/profile")!
        case .moebooru: return URL(string: "https://yande.re/user/home")!
        }
    }

    public var portalButtonLabel: String {
        switch self {
        case .pixiv: return "打开 Pixiv"
        case .wallhaven: return "账号与密钥页"
        case .sauceNAO: return "获取免费 Key"
        case .danbooru: return "打开个人页"
        case .moebooru: return "打开站点"
        }
    }

    /// 用于过滤 JSON / Netscape 多域导出 Cookie 时的域名关键字
    fileprivate var domainKeywords: [String] {
        switch self {
        case .pixiv: return ["pixiv.net", "pximg.net"]
        case .wallhaven: return ["wallhaven.cc"]
        case .sauceNAO: return ["saucenao.com"]
        case .danbooru: return ["donmai.us", "danbooru"]
        case .moebooru: return ["konachan", "yande.re"]
        }
    }
}

// MARK: - Pixiv 多图作品（多 P 插画集/漫画）原图解析策略

public enum PixivMultiPagePolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case firstPageOnly = "firstPageOnly"
    case upTo5Pages = "upTo5Pages"
    case allPages = "allPages"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .firstPageOnly: return "仅下载首张封面原图 (p0)"
        case .upTo5Pages: return "自动下载前 5 张原图 (p0 ~ p4)"
        case .allPages: return "下载作品全部原图 (单次上限 20 张)"
        }
    }

    public var maxPageCount: Int {
        switch self {
        case .firstPageOnly: return 1
        case .upTo5Pages: return 5
        case .allPages: return 20
        }
    }
}

// MARK: - 本地静态智能解析结果模型

public struct ParsedSiteCredential: Equatable, Sendable {
    public struct CookiePair: Equatable, Sendable {
        public let name: String
        public let value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public let site: CredentialSite
    public let isEmpty: Bool
    public let detectedFormat: String
    public let cookiePairs: [CookiePair]
    public let normalizedCookieHeader: String
    public let extractedApiKey: String?
    public let extractedUsername: String?
    public let extractedUserId: String?
    public let extractedUserAgent: String?
    public let recognizedBadges: [String]
    public let localWarning: String?
    public let maskedPreview: String

    public func cookieValue(for name: String, caseInsensitive: Bool = false) -> String? {
        if caseInsensitive {
            let target = name.lowercased()
            return cookiePairs.first(where: { $0.name.lowercased() == target })?.value
        }
        return cookiePairs.first(where: { $0.name == name })?.value
    }

    /// 是否具备至少一项可用于发起在线校验的有效核心信息
    public var hasUsablePayload: Bool {
        if isEmpty { return false }
        if let key = extractedApiKey, !key.isEmpty { return true }
        return !normalizedCookieHeader.isEmpty
    }
}

// MARK: - 在线可用性校验反馈模型

public struct CredentialValidationResult: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case notConfigured
        case parsedPending
        case checking
        case valid
        case invalid
        case networkError
    }

    public let state: State
    public let summary: String
    public let detail: String?
    public let accountLabel: String?
    public let discoveredApiKey: String?
    /// 站点在线校验确认的高级会员标识（如 Pixiv Premium 高级会员、Danbooru Gold/Platinum 会员）
    public let isPremiumAccount: Bool?
    /// 站点账号等级短标签（如 "Premium" / "Standard" / "Member" / "Gold" / "Platinum"）
    public let accountTier: String?
    public let checkedAt: Date?

    public init(
        state: State,
        summary: String,
        detail: String? = nil,
        accountLabel: String? = nil,
        discoveredApiKey: String? = nil,
        isPremiumAccount: Bool? = nil,
        accountTier: String? = nil,
        checkedAt: Date? = nil
    ) {
        self.state = state
        self.summary = summary
        self.detail = detail
        self.accountLabel = accountLabel
        self.discoveredApiKey = discoveredApiKey
        self.isPremiumAccount = isPremiumAccount
        self.accountTier = accountTier
        self.checkedAt = checkedAt
    }

    public static let unconfigured = CredentialValidationResult(
        state: .notConfigured,
        summary: "未配置"
    )
}

// MARK: - 跨服务线程安全站点鉴权快照包

public struct SiteAuthBundle: Sendable {
    public let pixivParsed: ParsedSiteCredential
    public let pixivMultiPagePolicy: PixivMultiPagePolicy
    /// 站点在线校验识别出的 Pixiv Premium 高级会员状态（nil 表示尚未探测，推荐引擎将按需实时补探并缓存）
    public let isPixivPremium: Bool?
    public let wallhavenParsed: ParsedSiteCredential
    public let wallhavenDiscoveredApiKey: String?
    public let sauceNAOParsed: ParsedSiteCredential
    public let danbooruParsed: ParsedSiteCredential
    /// Danbooru 在线校验识别出的账号等级（如 "Member" / "Gold" / "Platinum"）
    public let danbooruAccountTier: String?
    public let moebooruParsed: ParsedSiteCredential
    public let customUserAgent: String?

    public static let empty = SiteAuthBundle()

    public init(
        pixivRaw: String = "",
        pixivMultiPagePolicy: PixivMultiPagePolicy = .firstPageOnly,
        isPixivPremium: Bool? = nil,
        wallhavenRaw: String = "",
        wallhavenDiscoveredApiKey: String? = nil,
        sauceNAORaw: String = "",
        danbooruRaw: String = "",
        danbooruAccountTier: String? = nil,
        moebooruRaw: String = "",
        customUserAgent: String? = nil
    ) {
        self.pixivParsed = SiteCredentialService.parse(rawInput: pixivRaw, for: .pixiv)
        self.pixivMultiPagePolicy = pixivMultiPagePolicy
        self.isPixivPremium = isPixivPremium
        self.wallhavenParsed = SiteCredentialService.parse(rawInput: wallhavenRaw, for: .wallhaven)
        self.wallhavenDiscoveredApiKey = wallhavenDiscoveredApiKey
        self.sauceNAOParsed = SiteCredentialService.parse(rawInput: sauceNAORaw, for: .sauceNAO)
        self.danbooruParsed = SiteCredentialService.parse(rawInput: danbooruRaw, for: .danbooru)
        self.danbooruAccountTier = danbooruAccountTier
        self.moebooruParsed = SiteCredentialService.parse(rawInput: moebooruRaw, for: .moebooru)
        self.customUserAgent = customUserAgent
    }

    /// Danbooru 单次查询可携带的最大普通标签（非 Metatag）配额（Member/访客严格为 2，Gold 为 6，Platinum 为 12）
    public var danbooruMaxRegularTags: Int {
        guard let tier = danbooruAccountTier?.lowercased() else { return 2 }
        if tier.contains("platinum") || tier.contains("builder") || tier.contains("moderator") || tier.contains("admin") {
            return 12
        }
        if tier.contains("gold") {
            return 6
        }
        return 2
    }

    public var effectiveUserAgent: String {
        SiteCredentialService.effectiveUserAgent(
            custom: customUserAgent,
            extracted: pixivParsed.extractedUserAgent
                ?? wallhavenParsed.extractedUserAgent
                ?? danbooruParsed.extractedUserAgent
                ?? moebooruParsed.extractedUserAgent
        )
    }

    public var pixivCookieHeader: String? {
        pixivParsed.normalizedCookieHeader.isEmpty ? nil : pixivParsed.normalizedCookieHeader
    }

    public var effectiveWallhavenApiKey: String? {
        if let k = wallhavenParsed.extractedApiKey, !k.isEmpty { return k }
        if let d = wallhavenDiscoveredApiKey, !d.isEmpty { return d }
        return nil
    }

    public var effectiveSauceNAOApiKey: String? {
        sauceNAOParsed.extractedApiKey
    }

    /// 生成供搜原图缓存校验的不可逆凭证签名（当用户新增/更换 SauceNAO Key 或图站凭证时自动刷新缓存，不落盘明文密钥）
    public var searchCacheAuthFingerprint: String {
        let rawSignature = [
            "sauce:\(effectiveSauceNAOApiKey ?? "")",
            "pixiv:\(pixivCookieHeader ?? "")",
            "danbooru:\(danbooruParsed.extractedUsername ?? "")|\(danbooruParsed.extractedApiKey ?? "")|\(danbooruParsed.normalizedCookieHeader)",
            "moebooru:\(moebooruParsed.normalizedCookieHeader)"
        ].joined(separator: ";")
        let digest = SHA256.hash(data: Data(rawSignature.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public func applyPixivHeaders(to request: inout URLRequest, referer: String = "https://www.pixiv.net/") {
        request.setValue(effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        if let cookie = pixivCookieHeader {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
    }

    public func applyWallhavenHeaders(to request: inout URLRequest) {
        request.setValue(effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        SiteCredentialService.applyWallhavenAuth(
            parsed: wallhavenParsed,
            discoveredApiKey: wallhavenDiscoveredApiKey,
            to: &request
        )
    }

    public func applyDanbooruHeaders(to request: inout URLRequest) {
        let danbooruUA = SiteCredentialService.effectiveDanbooruUserAgent(
            parsed: danbooruParsed,
            custom: customUserAgent
        )
        request.setValue(danbooruUA, forHTTPHeaderField: "User-Agent")
        SiteCredentialService.applyDanbooruAuth(parsed: danbooruParsed, to: &request)
    }

    public func applyMoebooruHeaders(to request: inout URLRequest, host: String) {
        request.setValue(effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://\(host)/", forHTTPHeaderField: "Referer")
        if !moebooruParsed.normalizedCookieHeader.isEmpty {
            request.setValue(moebooruParsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")
        }
    }

    /// 下载原图文件时按目标 CDN / 站点域名安全匹配注入 Cookie（绝不跨域泄露凭证）
    public func applyScopedDownloadAuth(to request: inout URLRequest, targetURL: URL) {
        let host = (targetURL.host ?? "").lowercased()
        if host.contains("donmai.us") {
            let danbooruUA = SiteCredentialService.effectiveDanbooruUserAgent(
                parsed: danbooruParsed,
                custom: customUserAgent
            )
            request.setValue(danbooruUA, forHTTPHeaderField: "User-Agent")
            SiteCredentialService.applyDanbooruAuth(parsed: danbooruParsed, to: &request)
            return
        }

        request.setValue(effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        if host.contains("pixiv.net") || host.contains("pximg.net") {
            if let c = pixivCookieHeader {
                request.setValue(c, forHTTPHeaderField: "Cookie")
            }
        } else if host.contains("wallhaven.cc") {
            SiteCredentialService.applyWallhavenAuth(
                parsed: wallhavenParsed,
                discoveredApiKey: wallhavenDiscoveredApiKey,
                to: &request
            )
        } else if host.contains("konachan.") || host.contains("yande.re") {
            if request.value(forHTTPHeaderField: "Referer") == nil {
                let refHost = host.contains("yande.re") ? "yande.re" : "konachan.com"
                request.setValue("https://\(refHost)/", forHTTPHeaderField: "Referer")
            }
            if !moebooruParsed.normalizedCookieHeader.isEmpty {
                request.setValue(moebooruParsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")
            }
        }
    }
}

// MARK: - 多站点全格式 Cookie 智能解析与在线校验核心服务

public actor SiteCredentialService {
    public static let shared = SiteCredentialService()

    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    /// 面向要求非浏览器标识的公开 JSON API（如 Danbooru API / CDN）的标准客户端 User-Agent
    public static let apiClientUserAgent = "AuraWall/1.0 (macOS Wallpaper Manager)"

    /// Danbooru 专用 User-Agent 选择策略：仅在携带浏览器 cf_clearance Cookie 时保持对应浏览器 UA，其余 API / CDN 请求一律使用规范客户端 UA 以避免 403 拦截
    public static func effectiveDanbooruUserAgent(parsed: ParsedSiteCredential, custom: String? = nil) -> String {
        if let c = custom?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            return c
        }
        let hasCloudflareClearance = parsed.cookiePairs.contains { $0.name.lowercased() == "cf_clearance" }
        if hasCloudflareClearance {
            if let e = parsed.extractedUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty {
                return e
            }
            return defaultUserAgent
        }
        return apiClientUserAgent
    }

    /// Set-Cookie 响应头中常见的非键值对属性名（当用户误粘贴 Set-Cookie 时自动剥离）
    private static let ignoredCookieAttributeNames: Set<String> = [
        "path", "domain", "expires", "max-age", "secure", "httponly", "samesite", "partitioned", "priority"
    ]

    private init() {}

    // MARK: - 1. 全格式智能同步解析（纯函数，可在 UI 输入时即时调用）

    public static func parse(rawInput: String, for site: CredentialSite) -> ParsedSiteCredential {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedSiteCredential(
                site: site,
                isEmpty: true,
                detectedFormat: "空",
                cookiePairs: [],
                normalizedCookieHeader: "",
                extractedApiKey: nil,
                extractedUsername: nil,
                extractedUserId: nil,
                extractedUserAgent: nil,
                recognizedBadges: [],
                localWarning: nil,
                maskedPreview: ""
            )
        }

        var detectedFormat = "Cookie 字符串"
        var cookieCandidates: [ParsedSiteCredential.CookiePair] = []
        var extractedApiKey: String? = nil
        var extractedUsername: String? = nil
        var extractedUserAgent: String? = nil

        // 通道 A：检测 JSON 格式（Cookie-Editor / EditThisCookie 导出的 JSON 数组或键值字典）
        if (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) || (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")),
           let jsonData = trimmed.data(using: .utf8),
           let jsonPairs = tryParseJSONCookies(jsonData, domainKeywords: site.domainKeywords),
           !jsonPairs.isEmpty {
            detectedFormat = "JSON Cookie 导出格式"
            cookieCandidates = jsonPairs
        }
        // 通道 B：检测 Copy as cURL 命令格式
        else if let curlParsed = tryParseCurlCommand(trimmed) {
            detectedFormat = "cURL 请求命令"
            cookieCandidates = parseSemicolonCookieString(curlParsed.cookieString)
            extractedUserAgent = curlParsed.userAgent
            extractedApiKey = curlParsed.apiKey
        }
        // 通道 C：检测 Netscape cookies.txt 制表符格式（含 #HttpOnly_ 兼容）
        else if let netscapePairs = tryParseNetscapeCookies(trimmed, domainKeywords: site.domainKeywords),
                !netscapePairs.isEmpty {
            detectedFormat = "Netscape cookies.txt"
            cookieCandidates = netscapePairs
        }
        // 通道 D：检测多行 HTTP Request Headers 格式
        else if trimmed.contains("\n") && hasHTTPHeaderLines(trimmed) {
            detectedFormat = "HTTP 请求头 (Headers)"
            let headerParsed = parseHTTPHeadersBlock(trimmed)
            cookieCandidates = parseSemicolonCookieString(headerParsed.cookieString)
            extractedUserAgent = headerParsed.userAgent
            extractedApiKey = headerParsed.apiKey
        }
        // 通道 E：站点专属单值 / API Key / URL 参数 / 用户名:密钥 识别
        else {
            switch site {
            case .sauceNAO:
                if let urlKey = firstRegexCapture(#"api_key=([A-Za-z0-9]{16,64})"#, in: trimmed) {
                    detectedFormat = "URL 提取 API Key"
                    extractedApiKey = urlKey
                } else if !trimmed.contains(";") && !trimmed.contains("=") {
                    detectedFormat = "SauceNAO API Key"
                    extractedApiKey = trimmed
                } else {
                    cookieCandidates = parseSemicolonCookieString(trimmed)
                    extractedApiKey = cookieCandidates.first(where: { $0.name.lowercased() == "api_key" })?.value
                }

            case .wallhaven:
                if let urlKey = firstRegexCapture(#"apikey=([A-Za-z0-9]{20,48})"#, in: trimmed) {
                    detectedFormat = "URL 提取 API Key"
                    extractedApiKey = urlKey
                } else if !trimmed.contains(";") && !trimmed.contains("=") && !trimmed.contains(" ") && trimmed.count >= 24 && trimmed.count <= 48 {
                    detectedFormat = "Wallhaven API Key"
                    extractedApiKey = trimmed
                } else {
                    cookieCandidates = parseSemicolonCookieString(trimmed)
                    if let keyInCookie = cookieCandidates.first(where: {
                        $0.name.lowercased() == "apikey" || $0.name.lowercased() == "x-api-key"
                    })?.value {
                        extractedApiKey = keyInCookie
                    }
                }

            case .danbooru:
                if let login = firstRegexCapture(#"login=([^&\s;]+)"#, in: trimmed),
                   let key = firstRegexCapture(#"api_key=([^&\s;]+)"#, in: trimmed),
                   !trimmed.contains(";") {
                    detectedFormat = "URL 登录参数 (login + api_key)"
                    extractedUsername = login.removingPercentEncoding ?? login
                    extractedApiKey = key.removingPercentEncoding ?? key
                } else if !trimmed.contains(";") && !trimmed.contains("=") && !trimmed.contains(" "),
                          !trimmed.lowercased().hasPrefix("cookie:"),
                          let colonIdx = trimmed.firstIndex(of: ":") {
                    let userPart = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespaces)
                    let keyPart = String(trimmed[trimmed.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
                    if !userPart.isEmpty && keyPart.count >= 12 {
                        detectedFormat = "账号 + API Key"
                        extractedUsername = userPart
                        extractedApiKey = keyPart
                    }
                }
                if extractedApiKey == nil {
                    cookieCandidates = parseSemicolonCookieString(trimmed)
                }

            case .pixiv:
                if !trimmed.contains("=") && !trimmed.contains(";") && !trimmed.contains(" ") {
                    // 用户仅直接粘贴了 PHPSESSID 的裸值（例如 12345678_abcdef...）
                    detectedFormat = "单字段 PHPSESSID 值"
                    cookieCandidates = [.init(name: "PHPSESSID", value: trimmed)]
                } else {
                    cookieCandidates = parseSemicolonCookieString(trimmed)
                }

            case .moebooru:
                cookieCandidates = parseSemicolonCookieString(trimmed)
            }
        }

        // 去重（若同名 Cookie 出现多次，后出现的有效非空值覆盖前者，同时保持整体顺序）
        let deduplicatedPairs = deduplicateCookiePairs(cookieCandidates)
        let normalizedHeader = deduplicatedPairs
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")

        // 站点专项元信息提取、徽章组装与本地静态诊断
        var extractedUserId: String? = nil
        var badges: [String] = []
        var warning: String? = nil

        switch site {
        case .pixiv:
            if let sess = deduplicatedPairs.first(where: { $0.name == "PHPSESSID" })?.value
                ?? deduplicatedPairs.first(where: { $0.name.lowercased() == "phpsessid" })?.value {
                badges.append("PHPSESSID ✓")
                if let uid = firstRegexCapture(#"^(\d{3,15})_"#, in: sess) {
                    extractedUserId = uid
                    badges.append("UID: \(uid)")
                }
            } else {
                warning = "未检测到核心登录字段 PHPSESSID（因该字段为 HttpOnly，请从浏览器开发者工具 Network 请求头的 Cookie 行复制，不要使用控制台 document.cookie）"
            }
            if deduplicatedPairs.contains(where: { $0.name == "cf_clearance" || $0.name == "__cf_bm" }) {
                badges.append("Cloudflare 凭证 ✓")
            }
            if deduplicatedPairs.contains(where: { $0.name == "device_token" }) {
                badges.append("device_token ✓")
            }
            if !deduplicatedPairs.isEmpty {
                badges.append("共 \(deduplicatedPairs.count) 项 Cookie")
            }

        case .wallhaven:
            if let apiKey = extractedApiKey, !apiKey.isEmpty {
                badges.append("API Key 模式 (\(apiKey.count) 位)")
            } else {
                let hasSession = deduplicatedPairs.contains {
                    $0.name == "wallhaven_session" || $0.name.hasPrefix("remember_web_")
                }
                if hasSession {
                    badges.append("登录会话 Cookie ✓")
                } else {
                    warning = "未检测到 wallhaven_session / remember_web 登录字段或 32 位 API Key"
                }
                if !deduplicatedPairs.isEmpty {
                    badges.append("共 \(deduplicatedPairs.count) 项 Cookie")
                }
            }

        case .sauceNAO:
            if let apiKey = extractedApiKey, !apiKey.isEmpty {
                badges.append("API Key 已提取 (\(apiKey.count) 位)")
                if apiKey.count < 20 {
                    warning = "API Key 长度偏短（通常为 40 位十六进制字符），请确认是否复制完整"
                }
            } else {
                warning = "未能从输入中识别出有效的 SauceNAO API Key"
            }

        case .danbooru:
            if let user = extractedUsername, let key = extractedApiKey, !key.isEmpty {
                badges.append("Basic API 鉴权")
                badges.append("账号: \(user)")
            } else {
                if deduplicatedPairs.contains(where: { $0.name.contains("danbooru") && $0.name.contains("session") }) {
                    badges.append("会话 Cookie ✓")
                } else {
                    warning = "未检测到 _danbooru2_session 会话 Cookie 或「用户名:APIKey」"
                }
                if deduplicatedPairs.contains(where: { $0.name == "cf_clearance" }) {
                    badges.append("cf_clearance ✓")
                }
                if !deduplicatedPairs.isEmpty {
                    badges.append("共 \(deduplicatedPairs.count) 项 Cookie")
                }
            }

        case .moebooru:
            if let loginUser = deduplicatedPairs.first(where: { $0.name == "login" })?.value, !loginUser.isEmpty {
                let decodedUser = loginUser.removingPercentEncoding ?? loginUser
                extractedUsername = decodedUser
                badges.append("login: \(decodedUser)")
            }
            if deduplicatedPairs.contains(where: { $0.name == "pass_hash" }) {
                badges.append("pass_hash ✓")
            }
            if deduplicatedPairs.contains(where: { $0.name == "cf_clearance" }) {
                badges.append("cf_clearance ✓")
            }
            if deduplicatedPairs.isEmpty {
                warning = "未能解析出有效的 Cookie 键值对"
            } else {
                badges.append("共 \(deduplicatedPairs.count) 项 Cookie")
            }
        }

        if extractedUserAgent != nil {
            badges.append("附带浏览器 UA ✓")
        }

        let preview: String
        if let key = extractedApiKey, !key.isEmpty {
            preview = maskSecret(key)
        } else if let sess = deduplicatedPairs.first(where: { $0.name.lowercased() == "phpsessid" })?.value {
            preview = "PHPSESSID=\(maskSecret(sess))" + (deduplicatedPairs.count > 1 ? " (+其余 \(deduplicatedPairs.count - 1) 项)" : "")
        } else if let first = deduplicatedPairs.first {
            preview = "\(first.name)=\(maskSecret(first.value))" + (deduplicatedPairs.count > 1 ? " (+其余 \(deduplicatedPairs.count - 1) 项)" : "")
        } else {
            preview = maskSecret(trimmed)
        }

        return ParsedSiteCredential(
            site: site,
            isEmpty: false,
            detectedFormat: detectedFormat,
            cookiePairs: deduplicatedPairs,
            normalizedCookieHeader: normalizedHeader,
            extractedApiKey: extractedApiKey,
            extractedUsername: extractedUsername,
            extractedUserId: extractedUserId,
            extractedUserAgent: extractedUserAgent,
            recognizedBadges: badges,
            localWarning: warning,
            maskedPreview: preview
        )
    }

    // MARK: - 2. 在线真实可用性校验（全部采用无状态 Ephemeral URLSession 隔离测试）

    public func validateCredential(
        for site: CredentialSite,
        rawInput: String,
        customUserAgent: String? = nil
    ) async -> CredentialValidationResult {
        let parsed = Self.parse(rawInput: rawInput, for: site)
        guard !parsed.isEmpty else {
            return .unconfigured
        }
        guard parsed.hasUsablePayload else {
            return CredentialValidationResult(
                state: .invalid,
                summary: "无法解析出有效凭证",
                detail: parsed.localWarning ?? "请检查粘贴的内容是否包含完整的 Cookie 或 API Key。",
                checkedAt: Date()
            )
        }

        let effectiveUA = Self.effectiveUserAgent(custom: customUserAgent, extracted: parsed.extractedUserAgent)
        let session = Self.makeIsolatedEphemeralSession()
        defer { session.finishTasksAndInvalidate() }

        switch site {
        case .pixiv:
            return await validatePixiv(parsed: parsed, userAgent: effectiveUA, session: session)
        case .wallhaven:
            return await validateWallhaven(parsed: parsed, userAgent: effectiveUA, session: session)
        case .sauceNAO:
            return await validateSauceNAO(parsed: parsed, userAgent: effectiveUA, session: session)
        case .danbooru:
            return await validateDanbooru(parsed: parsed, userAgent: effectiveUA, session: session)
        case .moebooru:
            return await validateMoebooru(parsed: parsed, userAgent: effectiveUA, session: session)
        }
    }

    // MARK: - 各站点专项在线验证实现

    private func validatePixiv(
        parsed: ParsedSiteCredential,
        userAgent: String,
        session: URLSession
    ) async -> CredentialValidationResult {
        guard parsed.cookieValue(for: "PHPSESSID", caseInsensitive: true) != nil else {
            return CredentialValidationResult(
                state: .invalid,
                summary: "缺少核心登录字段 PHPSESSID",
                detail: parsed.localWarning ?? "请打开已登录的 Pixiv 页面 -> 开发者工具 (F12) -> Network -> 点击任意请求复制 Request Headers 中的完整 Cookie。",
                checkedAt: Date()
            )
        }

        // 调用仅登录态可成功返回 error:false 的关注画师动态轻量接口
        guard let checkURL = URL(string: "https://www.pixiv.net/ajax/follow_latest/illust?p=1&mode=all&lang=zh") else {
            return CredentialValidationResult(state: .invalid, summary: "内部校验地址异常", checkedAt: Date())
        }

        var req = URLRequest(url: checkURL)
        req.timeoutInterval = 12.0
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
        req.setValue("zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(parsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")

        do {
            let (data, resp) = try await session.data(for: req)
            let http = resp as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 0

            struct PixivAuthCheckResp: Decodable {
                let error: Bool
                let message: String?
            }

            if (200...299).contains(statusCode),
               let decoded = try? JSONDecoder().decode(PixivAuthCheckResp.self, from: data),
               !decoded.error {
                // 提取 UID（优先响应头 x-userid，其次从 PHPSESSID 前缀提取）
                let headerUid = http?.value(forHTTPHeaderField: "x-userid")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let uid = (headerUid?.isEmpty == false) ? headerUid : parsed.extractedUserId

                // 同步查询当前登录账号昵称与 Pixiv Premium 高级会员状态（full=1 零额外请求返回 body.premium）
                var nickname: String? = nil
                var detectedPremium: Bool? = nil
                if let uid = uid,
                   let profileURL = URL(string: "https://www.pixiv.net/ajax/user/\(uid)?full=1&lang=zh") {
                    var profReq = URLRequest(url: profileURL)
                    profReq.timeoutInterval = 8.0
                    profReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                    profReq.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
                    profReq.setValue(parsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")
                    struct UserResp: Decodable {
                        struct Body: Decodable {
                            let name: String?
                            let premium: Bool?
                        }
                        let error: Bool
                        let body: Body?
                    }
                    if let (uData, _) = try? await session.data(for: profReq),
                       let uParsed = try? JSONDecoder().decode(UserResp.self, from: uData),
                       !uParsed.error {
                        nickname = uParsed.body?.name
                        detectedPremium = uParsed.body?.premium
                    }
                }

                let accountText: String
                if let nick = nickname, !nick.isEmpty, let uid = uid {
                    accountText = "\(nick) (UID: \(uid))"
                } else if let uid = uid {
                    accountText = "UID: \(uid)"
                } else {
                    accountText = "已登录会话"
                }

                let isPremium = (detectedPremium == true)
                let summaryText = isPremium
                    ? "Pixiv Cookie 验证可用 · Premium 会员 · \(accountText)"
                    : "Pixiv Cookie 验证可用 · \(accountText)"
                let detailText = isPremium
                    ? "已识别为 Pixiv Premium 高级会员：灵感推荐已自动解锁全站热度直排 (order=popular_d) 与真实高收藏筛选 (blt)，同时支持无损原图直下与受限作品中文标签。"
                    : "已成功解析 \(parsed.cookiePairs.count) 项 Cookie 并通过在线登录态校验，支持直链下载无损原图、多 P 图集与受限作品中文标签。"

                return CredentialValidationResult(
                    state: .valid,
                    summary: summaryText,
                    detail: detailText,
                    accountLabel: accountText,
                    isPremiumAccount: detectedPremium,
                    accountTier: isPremium ? "Premium" : (detectedPremium == false ? "Standard" : nil),
                    checkedAt: Date()
                )
            }

            // 区分 Cloudflare 质询拦截 vs 会话过期
            let rawBody = String(data: data, encoding: .utf8) ?? ""
            if statusCode == 403 && (rawBody.contains("Just a moment") || http?.value(forHTTPHeaderField: "cf-mitigated") != nil) {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "触发 Cloudflare 人机校验拦截 (HTTP 403)",
                    detail: "建议在浏览器打开 Pixiv 后，使用 Network 面板「Copy as cURL」粘贴（软件会自动同步匹配的浏览器 User-Agent 与 cf_clearance）。",
                    checkedAt: Date()
                )
            }

            let serverMsg = (try? JSONDecoder().decode(PixivAuthCheckResp.self, from: data))?.message
            return CredentialValidationResult(
                state: .invalid,
                summary: "Pixiv 登录会话无效或已过期 (HTTP \(statusCode))",
                detail: serverMsg.map { "服务端响应：\($0)。请确认在浏览器中已登录 Pixiv 并重新复制最新 Cookie。" }
                    ?? "当前 PHPSESSID 未处于有效登录态，请重新从已登录的浏览器请求头复制完整 Cookie。",
                checkedAt: Date()
            )
        } catch {
            return CredentialValidationResult(
                state: .networkError,
                summary: "无法连接 Pixiv 验证接口",
                detail: "本地已成功解析 Cookie（\(parsed.cookiePairs.count) 项），但当前网络请求失败：\(error.localizedDescription)",
                checkedAt: Date()
            )
        }
    }

    private func validateWallhaven(
        parsed: ParsedSiteCredential,
        userAgent: String,
        session: URLSession
    ) async -> CredentialValidationResult {
        // 模式 1：已提取到 API Key -> 直接校验受保护的 purity=001 接口（仅有效 API Key 返回 200，无效必返 401）
        if let apiKey = parsed.extractedApiKey, !apiKey.isEmpty {
            return await verifyWallhavenApiKey(apiKey, userAgent: userAgent, session: session, viaCookieDiscovery: false, username: nil)
        }

        // 模式 2：用户粘贴的是完整浏览器 Cookie -> 校验 /settings/account 登录态并尝试自动提取官方 API Key
        guard let accountURL = URL(string: "https://wallhaven.cc/settings/account") else {
            return CredentialValidationResult(state: .invalid, summary: "内部校验地址异常", checkedAt: Date())
        }

        var req = URLRequest(url: accountURL)
        req.timeoutInterval = 12.0
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://wallhaven.cc/", forHTTPHeaderField: "Referer")
        req.setValue(parsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")

        do {
            let (data, resp) = try await session.data(for: req)
            let http = resp as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 0
            let finalPath = http?.url?.path.lowercased() ?? ""
            let html = String(data: data, encoding: .utf8) ?? ""

            if finalPath.contains("/login") || statusCode == 401 || html.contains("form action=\"https://wallhaven.cc/auth/login\"") {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "Wallhaven 登录 Cookie 无效或已过期",
                    detail: "访问账号页被重定向至登录页。请从已登录的 wallhaven.cc 复制完整 Cookie，或直接填入账号设置页中的 32 位 API Key。",
                    checkedAt: Date()
                )
            }

            guard (200...299).contains(statusCode) else {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "Wallhaven 返回 HTTP \(statusCode)",
                    detail: "可能触发了 Cloudflare 防护，建议直接填入 Wallhaven 账号设置页的 32 位官方 API Key。",
                    checkedAt: Date()
                )
            }

            let username = Self.firstRegexCapture(#"class=["']username["'][^>]*>([^<]+)<"#, in: html)?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // 尝试从账号设置页自动提取用户的 32 位官方 API Key
            let autoKey = Self.firstRegexCapture(#"id=["']apikey["'][^>]*value=["']([A-Za-z0-9]{24,48})["']"#, in: html)
                ?? Self.firstRegexCapture(#"value=["']([A-Za-z0-9]{32})["'][^>]*readonly"#, in: html)
                ?? Self.firstRegexCapture(#"readonly[^>]*value=["']([A-Za-z0-9]{32})["']"#, in: html)

            if let discoveredKey = autoKey, !discoveredKey.isEmpty {
                return await verifyWallhavenApiKey(
                    discoveredKey,
                    userAgent: userAgent,
                    session: session,
                    viaCookieDiscovery: true,
                    username: username
                )
            }

            let userLabel = (username?.isEmpty == false) ? username! : "已登录账号"
            return CredentialValidationResult(
                state: .valid,
                summary: "Wallhaven 登录 Cookie 可用 · \(userLabel)",
                detail: "已通过网页会话校验，支持直接穿透解析需要登录权限的 Wallhaven 壁纸详情页原图。",
                accountLabel: userLabel,
                checkedAt: Date()
            )
        } catch {
            return CredentialValidationResult(
                state: .networkError,
                summary: "无法连接 Wallhaven",
                detail: "本地已解析凭证，但网络校验超时或受阻：\(error.localizedDescription)",
                checkedAt: Date()
            )
        }
    }

    private func verifyWallhavenApiKey(
        _ apiKey: String,
        userAgent: String,
        session: URLSession,
        viaCookieDiscovery: Bool,
        username: String?
    ) async -> CredentialValidationResult {
        guard let url = URL(string: "https://wallhaven.cc/api/v1/search?purity=001&page=1") else {
            return CredentialValidationResult(state: .invalid, summary: "校验地址异常", checkedAt: Date())
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(apiKey, forHTTPHeaderField: "X-API-Key")

        do {
            let (_, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                let userSuffix = (username?.isEmpty == false) ? " · 账号：\(username!)" : ""
                let summary = viaCookieDiscovery
                    ? "Cookie 可用并已自动提取官方 API Key\(userSuffix)"
                    : "Wallhaven API Key 验证可用"
                return CredentialValidationResult(
                    state: .valid,
                    summary: summary,
                    detail: "已解锁 Wallhaven 官方 API 全分级（SFW / Sketchy / NSFW）无损原图直链与标签同步权限。",
                    accountLabel: username ?? "API Key 已认证",
                    discoveredApiKey: viaCookieDiscovery ? apiKey : nil,
                    checkedAt: Date()
                )
            } else if code == 401 {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "Wallhaven API Key 无效 (HTTP 401)",
                    detail: "服务端拒绝了该密钥，请在 wallhaven.cc/settings/account 核对最新的 API Key。",
                    checkedAt: Date()
                )
            } else {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "Wallhaven 接口返回 HTTP \(code)",
                    detail: "请稍后重试或检查网络代理配置。",
                    checkedAt: Date()
                )
            }
        } catch {
            return CredentialValidationResult(
                state: .networkError,
                summary: "无法连接 Wallhaven API",
                detail: "网络请求失败：\(error.localizedDescription)",
                checkedAt: Date()
            )
        }
    }

    private func validateSauceNAO(
        parsed: ParsedSiteCredential,
        userAgent: String,
        session: URLSession
    ) async -> CredentialValidationResult {
        guard let key = parsed.extractedApiKey, !key.isEmpty else {
            return CredentialValidationResult(
                state: .invalid,
                summary: "未识别到有效的 SauceNAO API Key",
                detail: "请粘贴在 SauceNAO 账户后台获取的 40 位 api_key。",
                checkedAt: Date()
            )
        }

        let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
        guard let url = URL(string: "https://saucenao.com/search.php?output_type=2&numres=1&api_key=\(encodedKey)&url=https://saucenao.com/images/static/banner.gif") else {
            return CredentialValidationResult(state: .invalid, summary: "校验地址异常", checkedAt: Date())
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 14.0
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0

            struct SauceVerifyResp: Decodable {
                struct Header: Decodable {
                    let status: Int?
                    let message: String?
                    let long_remaining: Int?
                    let short_remaining: Int?
                    let long_limit: String?
                }
                let header: Header?
            }

            let decoded = try? JSONDecoder().decode(SauceVerifyResp.self, from: data)
            let apiStatus = decoded?.header?.status ?? -1
            let message = decoded?.header?.message

            if (200...299).contains(code) && apiStatus >= 0 {
                let remaining = decoded?.header?.long_remaining
                let limit = decoded?.header?.long_limit
                let quotaText: String
                if let rem = remaining, let lim = limit {
                    quotaText = "今日剩余额度 \(rem)/\(lim) 次"
                } else if let rem = remaining {
                    quotaText = "今日剩余额度 \(rem) 次"
                } else {
                    quotaText = "配额正常"
                }

                return CredentialValidationResult(
                    state: .valid,
                    summary: "SauceNAO API Key 可用 · \(quotaText)",
                    detail: "全网搜原图已激活 SauceNAO 亿级 Pixiv / 插画库直搜通道。",
                    accountLabel: quotaText,
                    checkedAt: Date()
                )
            }

            return CredentialValidationResult(
                state: .invalid,
                summary: "SauceNAO API Key 无效或受限 (HTTP \(code))",
                detail: message ?? "请确认 API Key 是否正确，或今日免费配额是否已耗尽。",
                checkedAt: Date()
            )
        } catch {
            return CredentialValidationResult(
                state: .networkError,
                summary: "无法连接 SauceNAO 接口",
                detail: "网络请求失败：\(error.localizedDescription)",
                checkedAt: Date()
            )
        }
    }

    private func validateDanbooru(
        parsed: ParsedSiteCredential,
        userAgent: String,
        session: URLSession
    ) async -> CredentialValidationResult {
        guard let url = URL(string: "https://danbooru.donmai.us/profile.json") else {
            return CredentialValidationResult(state: .invalid, summary: "校验地址异常", checkedAt: Date())
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        let effectiveUA = (userAgent == Self.defaultUserAgent)
            ? Self.effectiveDanbooruUserAgent(parsed: parsed)
            : userAgent
        req.setValue(effectiveUA, forHTTPHeaderField: "User-Agent")
        Self.applyDanbooruAuth(parsed: parsed, to: &req)

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0

            if code == 401 {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "Danbooru 鉴权失败 (HTTP 401)",
                    detail: "用户名或 API Key 不正确，请在 Danbooru 个人资料页核对 API Key。",
                    checkedAt: Date()
                )
            }
            if code == 403 {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "Danbooru 访问被拦截 (HTTP 403)",
                    detail: "可能触发了 Cloudflare 验证，建议从浏览器 Network 面板使用「Copy as cURL」粘贴完整请求头。",
                    checkedAt: Date()
                )
            }

            struct ProfileResp: Decodable {
                let id: Int?
                let name: String?
                let level: Int?
                let level_string: String?
            }

            if let prof = try? JSONDecoder().decode(ProfileResp.self, from: data),
               let uid = prof.id,
               let name = prof.name,
               name.lowercased() != "anonymous" {
                let level = prof.level_string ?? "Member"
                let levelNum = prof.level ?? 20
                let isGoldOrAbove = levelNum >= 30
                    || level.lowercased().contains("gold")
                    || level.lowercased().contains("platinum")
                let label = "\(name) (\(level))"
                return CredentialValidationResult(
                    state: .valid,
                    summary: "Danbooru 验证可用 · 已登录：\(label)",
                    detail: "账号 ID: \(uid)（等级：\(level)）。已在灵感推荐、搜原图穿透及无损原图直连中启用该认证会话。",
                    accountLabel: label,
                    isPremiumAccount: isGoldOrAbove,
                    accountTier: level,
                    checkedAt: Date()
                )
            }

            return CredentialValidationResult(
                state: .invalid,
                summary: "当前凭证未处于登录状态（返回 Anonymous 访客态）",
                detail: "请确认粘贴的 Cookie 中包含有效的 _danbooru2_session，或改用「用户名:APIKey」格式。",
                checkedAt: Date()
            )
        } catch {
            return CredentialValidationResult(
                state: .networkError,
                summary: "无法连接 Danbooru",
                detail: "网络请求失败：\(error.localizedDescription)",
                checkedAt: Date()
            )
        }
    }

    private func validateMoebooru(
        parsed: ParsedSiteCredential,
        userAgent: String,
        session: URLSession
    ) async -> CredentialValidationResult {
        // 自动判定优先校验 Konachan 还是 Yande.re
        let prefersKonachan = parsed.cookiePairs.contains { $0.name.lowercased().contains("konachan") }
        let primaryHost = prefersKonachan ? "konachan.com" : "yande.re"

        guard let homeURL = URL(string: "https://\(primaryHost)/user/home") else {
            return CredentialValidationResult(state: .invalid, summary: "校验地址异常", checkedAt: Date())
        }

        var req = URLRequest(url: homeURL)
        req.timeoutInterval = 12.0
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://\(primaryHost)/", forHTTPHeaderField: "Referer")
        if !parsed.normalizedCookieHeader.isEmpty {
            req.setValue(parsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")
        }

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let html = String(data: data, encoding: .utf8) ?? ""

            if code == 403 {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "\(primaryHost) 返回 HTTP 403 (Cloudflare 拦截)",
                    detail: "请从浏览器访问站点通过验证后，使用 Network 面板「Copy as cURL」粘贴含最新 cf_clearance 的完整 Cookie。",
                    checkedAt: Date()
                )
            }

            if (200...299).contains(code) && !html.contains("You are not logged in") {
                let detectedUser = Self.firstRegexCapture(#"Logged in as[^<]*<a[^>]*>([^<]+)<"#, in: html)
                    ?? parsed.extractedUsername
                let label = (detectedUser?.isEmpty == false) ? detectedUser! : "\(primaryHost) 已登录"
                return CredentialValidationResult(
                    state: .valid,
                    summary: "\(primaryHost) 登录会话验证可用 · \(label)",
                    detail: "已成功解析 \(parsed.cookiePairs.count) 项 Cookie 并通过账号登录态检验。",
                    accountLabel: label,
                    checkedAt: Date()
                )
            }

            // 若用户填写了 login / pass_hash 却显示未登录，明确指出登录失效
            let hasLoginFields = parsed.cookieValue(for: "pass_hash") != nil || parsed.cookieValue(for: "login") != nil
            if hasLoginFields {
                return CredentialValidationResult(
                    state: .invalid,
                    summary: "\(primaryHost) 账号登录 Cookie 已失效",
                    detail: "访问 /user/home 显示未登录（You are not logged in），请在浏览器重新登录后复制完整 Cookie。",
                    checkedAt: Date()
                )
            }

            // 若仅填写了 cf_clearance 等通行 Cookie，测试 post.json API 连通性
            if let apiURL = URL(string: "https://\(primaryHost)/post.json?limit=1") {
                var apiReq = URLRequest(url: apiURL)
                apiReq.timeoutInterval = 10.0
                apiReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                apiReq.setValue(parsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")
                let (apiData, apiResp) = try await session.data(for: apiReq)
                let apiCode = (apiResp as? HTTPURLResponse)?.statusCode ?? 0
                if (200...299).contains(apiCode),
                   let arr = try? JSONSerialization.jsonObject(with: apiData) as? [Any],
                   !arr.isEmpty {
                    return CredentialValidationResult(
                        state: .valid,
                        summary: "\(primaryHost) 接口通行可用（访客 Cookie 模式）",
                        detail: "站点原图 JSON 接口访问正常（当前 Cookie 未包含账号登录字段 login/pass_hash，以访客通行凭证运行）。",
                        accountLabel: "访客通行",
                        checkedAt: Date()
                    )
                }
            }

            return CredentialValidationResult(
                state: .invalid,
                summary: "\(primaryHost) 会话未生效 (HTTP \(code))",
                detail: "请检查粘贴的 Cookie 是否来自已登录的 \(primaryHost) 页面。",
                checkedAt: Date()
            )
        } catch {
            return CredentialValidationResult(
                state: .networkError,
                summary: "无法连接 \(primaryHost)",
                detail: "网络请求失败：\(error.localizedDescription)",
                checkedAt: Date()
            )
        }
    }

    // MARK: - 3. 请求鉴权注入辅助工具（供 SiteURLParser / PlatformMetadataFetcher / OriginalImageSearcher 统一调用）

    public static func effectiveUserAgent(custom: String?, extracted: String? = nil) -> String {
        if let c = custom?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            return c
        }
        if let e = extracted?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty {
            return e
        }
        return defaultUserAgent
    }

    public static func applyDanbooruAuth(parsed: ParsedSiteCredential, to request: inout URLRequest) {
        if let user = parsed.extractedUsername, !user.isEmpty,
           let key = parsed.extractedApiKey, !key.isEmpty {
            let token = Data("\(user):\(key)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        if !parsed.normalizedCookieHeader.isEmpty {
            request.setValue(parsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")
        }
    }

    public static func applyWallhavenAuth(
        parsed: ParsedSiteCredential,
        discoveredApiKey: String? = nil,
        to request: inout URLRequest
    ) {
        if let key = parsed.extractedApiKey ?? discoveredApiKey, !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "X-API-Key")
        }
        if !parsed.normalizedCookieHeader.isEmpty {
            request.setValue(parsed.normalizedCookieHeader, forHTTPHeaderField: "Cookie")
        }
    }

    private static func makeIsolatedEphemeralSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }

    // MARK: - 4. 底层多格式解析子程序

    private static func tryParseJSONCookies(
        _ data: Data,
        domainKeywords: [String]
    ) -> [ParsedSiteCredential.CookiePair]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }

        // 格式 1：Cookie-Editor / EditThisCookie 数组 [{"name": "...", "value": "...", "domain": "..."}]
        if let arr = obj as? [[String: Any]] {
            var allPairs: [ParsedSiteCredential.CookiePair] = []
            var domainMatchedPairs: [ParsedSiteCredential.CookiePair] = []

            for item in arr {
                guard let name = (item["name"] as? String ?? item["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty,
                      let rawVal = item["value"] else { continue }
                let valStr = String(describing: rawVal).trimmingCharacters(in: .whitespacesAndNewlines)
                let pair = ParsedSiteCredential.CookiePair(name: name, value: valStr)
                allPairs.append(pair)

                if let domain = (item["domain"] as? String)?.lowercased() {
                    if domainKeywords.contains(where: { domain.contains($0) }) {
                        domainMatchedPairs.append(pair)
                    }
                }
            }
            let chosen = domainMatchedPairs.isEmpty ? allPairs : domainMatchedPairs
            return chosen.isEmpty ? nil : chosen
        }

        // 格式 2：扁平键值对象 {"PHPSESSID": "xxx", "cf_clearance": "yyy"}
        if let dict = obj as? [String: Any] {
            if let cookiesSub = dict["cookies"] as? [[String: Any]],
               let subData = try? JSONSerialization.data(withJSONObject: cookiesSub) {
                return tryParseJSONCookies(subData, domainKeywords: domainKeywords)
            }
            var pairs: [ParsedSiteCredential.CookiePair] = []
            for key in dict.keys.sorted() {
                guard let val = dict[key], !(val is [Any]), !(val is [String: Any]) else { continue }
                let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanVal = String(describing: val).trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanKey.isEmpty && !cleanVal.isEmpty {
                    pairs.append(.init(name: cleanKey, value: cleanVal))
                }
            }
            return pairs.isEmpty ? nil : pairs
        }
        return nil
    }

    private static func tryParseCurlCommand(
        _ text: String
    ) -> (cookieString: String, userAgent: String?, apiKey: String?)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("curl ") || trimmed.contains(" -H ") || trimmed.contains(" --header ") || trimmed.contains(" -b ") || trimmed.contains(" --cookie ") else {
            return nil
        }

        // 将反斜杠续行合并为单行以便稳定提取所有引号参数
        let joined = trimmed.replacingOccurrences(of: "\\\r\n", with: " ").replacingOccurrences(of: "\\\n", with: " ")

        var cookieParts: [String] = []
        var extractedUA: String? = nil
        var extractedKey: String? = nil

        // 提取 -b / --cookie 参数
        let bPatterns = [
            #"(?:^|\s)(?:-b|--cookie)\s+'([^']+)'"#,
            #"(?:^|\s)(?:-b|--cookie)\s+"([^"]+)""#,
            #"(?:^|\s)(?:-b|--cookie)\s+\$'([^']+)'"#
        ]
        for pat in bPatterns {
            for cap in allRegexCaptures(pat, in: joined) {
                cookieParts.append(cap)
            }
        }

        // 提取 -A / --user-agent 参数
        let uaPatterns = [
            #"(?:^|\s)(?:-A|--user-agent)\s+'([^']+)'"#,
            #"(?:^|\s)(?:-A|--user-agent)\s+"([^"]+)""#
        ]
        for pat in uaPatterns where extractedUA == nil {
            extractedUA = firstRegexCapture(pat, in: joined)
        }

        // 提取所有 -H / --header 参数
        let hPatterns = [
            #"(?:^|\s)(?:-H|--header)\s+'([^']+)'"#,
            #"(?:^|\s)(?:-H|--header)\s+"([^"]+)""#,
            #"(?:^|\s)(?:-H|--header)\s+\$'([^']+)'"#
        ]
        for pat in hPatterns {
            for headerLine in allRegexCaptures(pat, in: joined) {
                guard let colon = headerLine.firstIndex(of: ":") else { continue }
                let hName = headerLine[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let hVal = headerLine[headerLine.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if hName == "cookie" {
                    cookieParts.append(hVal)
                } else if hName == "user-agent" && extractedUA == nil {
                    extractedUA = hVal
                } else if hName == "x-api-key" && extractedKey == nil {
                    extractedKey = hVal
                }
            }
        }

        if cookieParts.isEmpty && extractedUA == nil && extractedKey == nil {
            return nil
        }
        return (cookieParts.joined(separator: "; "), extractedUA, extractedKey)
    }

    private static func tryParseNetscapeCookies(
        _ text: String,
        domainKeywords: [String]
    ) -> [ParsedSiteCredential.CookiePair]? {
        guard text.contains("\t") else { return nil }
        let lines = text.components(separatedBy: .newlines)
        var allPairs: [ParsedSiteCredential.CookiePair] = []
        var domainMatched: [ParsedSiteCredential.CookiePair] = []

        for rawLine in lines {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            // 重要：Netscape 格式中 HttpOnly Cookie 以 "#HttpOnly_.pixiv.net\t..." 开头，不能当作普通注释跳过！
            if line.hasPrefix("#HttpOnly_") {
                line = String(line.dropFirst("#HttpOnly_".count))
            } else if line.hasPrefix("#") {
                continue
            }

            let cols = line.components(separatedBy: "\t")
            guard cols.count >= 7 else { continue }
            let domain = cols[0].lowercased()
            let name = cols[5].trimmingCharacters(in: .whitespaces)
            let value = cols[6].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }

            let pair = ParsedSiteCredential.CookiePair(name: name, value: value)
            allPairs.append(pair)
            if domainKeywords.contains(where: { domain.contains($0) }) {
                domainMatched.append(pair)
            }
        }

        let chosen = domainMatched.isEmpty ? allPairs : domainMatched
        return chosen.isEmpty ? nil : chosen
    }

    private static func hasHTTPHeaderLines(_ text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines)
        for raw in lines {
            let lower = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if lower.hasPrefix("cookie:") || lower.hasPrefix("user-agent:") || lower.hasPrefix("accept:") || lower.hasPrefix("referer:") || lower.hasPrefix(":authority:") || lower.hasPrefix("host:") || lower.hasPrefix("x-api-key:") {
                return true
            }
        }
        return false
    }

    private static func parseHTTPHeadersBlock(
        _ text: String
    ) -> (cookieString: String, userAgent: String?, apiKey: String?) {
        var cookies: [String] = []
        var ua: String? = nil
        var apiKey: String? = nil

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix(":") { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "cookie" || name == "set-cookie" {
                cookies.append(val)
            } else if name == "user-agent" && ua == nil {
                ua = val
            } else if name == "x-api-key" && apiKey == nil {
                apiKey = val
            }
        }
        return (cookies.joined(separator: "; "), ua, apiKey)
    }

    public static func parseSemicolonCookieString(_ raw: String) -> [ParsedSiteCredential.CookiePair] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("cookie:") {
            cleaned = String(cleaned.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if cleaned.lowercased().hasPrefix("set-cookie:") {
            cleaned = String(cleaned.dropFirst("set-cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 剥离最外层不小心带入的整段引号
        if (cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"")) || (cleaned.hasPrefix("'") && cleaned.hasSuffix("'")) {
            if cleaned.count >= 2 {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
        }

        // 支持分号或换行分隔
        let segments = cleaned
            .replacingOccurrences(of: "\r\n", with: ";")
            .replacingOccurrences(of: "\n", with: ";")
            .components(separatedBy: ";")

        var result: [ParsedSiteCredential.CookiePair] = []
        for seg in segments {
            let item = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            guard let eqIndex = item.firstIndex(of: "=") else { continue }

            var name = String(item[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            var value = String(item[item.index(after: eqIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)

            // 处理多行中可能重复带有的 "Cookie: " 前缀
            if name.lowercased().hasPrefix("cookie:") {
                name = String(name.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespaces)
            }
            guard !name.isEmpty, !name.contains(" "), !name.contains("\t") else { continue }
            if ignoredCookieAttributeNames.contains(name.lowercased()) {
                continue
            }

            if (value.hasPrefix("\"") && value.hasSuffix("\"")) && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            guard !value.isEmpty else { continue }
            result.append(.init(name: name, value: value))
        }
        return result
    }

    private static func deduplicateCookiePairs(
        _ pairs: [ParsedSiteCredential.CookiePair]
    ) -> [ParsedSiteCredential.CookiePair] {
        var indexByName: [String: Int] = [:]
        var ordered: [ParsedSiteCredential.CookiePair] = []

        for pair in pairs {
            if let existingIdx = indexByName[pair.name] {
                ordered[existingIdx] = pair
            } else {
                indexByName[pair.name] = ordered.count
                ordered.append(pair)
            }
        }
        return ordered
    }

    private static func maskSecret(_ secret: String) -> String {
        let s = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count > 8 else {
            return String(repeating: "•", count: max(4, s.count))
        }
        let prefix = s.prefix(4)
        let suffix = s.suffix(4)
        return "\(prefix)••••\(suffix)"
    }

    private static func firstRegexCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func allRegexCaptures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { m -> String? in
            guard m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }
}
