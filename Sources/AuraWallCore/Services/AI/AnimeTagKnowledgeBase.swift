import Foundation

// MARK: - 二次元角色汉化词库与桌面壁纸高审美标签语义知识库

public enum AnimeTagKnowledgeBase {

    /// 精选通用视觉标签规格（兼顾 UI 中文展示与主分类题材投票权重）
    public struct CuratedTagSpec: Sendable {
        public let chineseName: String
        public let category: WallpaperStyleCategory?
        public let weight: Double

        public init(_ chineseName: String, category: WallpaperStyleCategory? = nil, weight: Double = 1.0) {
            self.chineseName = chineseName
            self.category = category
            self.weight = weight
        }
    }

    /// 外部或原站标签解析出的多维题材信号
    public struct ExternalTagSignals: Sendable {
        public var categoryScores: [WallpaperStyleCategory: Double] = [:]
        public var hasExplicitNoHumans: Bool = false
        public var hasExplicitCharacterOrGirl: Bool = false
        public var hasExplicitPhotoReal: Bool = false
        public var hasExplicitAnimeMedium: Bool = false
        public var detectedCharacters: [String] = []
        public var detectedCopyrights: [String] = []
    }

    // MARK: - 1. 角色标签与游戏/番剧作品 IP 标签翻译（覆盖 11,000+ 角色及舰娘换装形态 + 1,830+ 作品）

    /// 将 Danbooru / Camie-v2 / WD-Tagger 原始角色标签（含《碧蓝航线》双括号皮肤形态如 "illustrious_(never-ending_tea_party)_(azur_lane)"）翻译为标准中文角色名
    public static func translateCharacterTag(_ rawTag: String) -> String {
        let normalized = rawTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")

        let lex = AnimeTagCompressedLexicon.characters

        if let exact = lex[normalized] ?? characterTranslations[normalized] {
            return stripSingleKanjiHarmonyParen(exact)
        }

        // 处理《碧蓝航线》/FGO 等多括号皮肤形态标签：例如 "illustrious_(never-ending_tea_party)_(azur_lane)" -> 优先尝试 "illustrious_(azur_lane)"，再尝试主名 "illustrious"
        if let firstParen = normalized.range(of: "_(") {
            let base = String(normalized[..<firstParen.lowerBound])
            if let lastParen = normalized.range(of: "_(", options: .backwards),
               lastParen.lowerBound != firstParen.lowerBound {
                let seriesSuffix = String(normalized[lastParen.lowerBound...])
                let baseWithSeries = base + seriesSuffix
                if let hit = lex[baseWithSeries] ?? characterTranslations[baseWithSeries] {
                    return stripSingleKanjiHarmonyParen(hit)
                }
            }
            if let baseHit = lex[base] ?? characterTranslations[base] {
                return stripSingleKanjiHarmonyParen(baseHit)
            }
            let parts = base.split(separator: "_")
            if parts.count == 2 {
                let swapped = "\(parts[1])_\(parts[0])"
                if let swapHit = lex[swapped] ?? characterTranslations[swapped] {
                    return stripSingleKanjiHarmonyParen(swapHit)
                }
            }
        } else {
            let parts = normalized.split(separator: "_")
            if parts.count == 2 {
                let swapped = "\(parts[1])_\(parts[0])"
                if let swapHit = lex[swapped] ?? characterTranslations[swapped] {
                    return stripSingleKanjiHarmonyParen(swapHit)
                }
            }
        }

        // 未命中中文词典时，剥离冗长作品/换装括号后缀并格式化为整洁的首字母大写角色名
        let cleanBase: String
        if let parenRange = normalized.range(of: "_(") {
            cleanBase = String(normalized[..<parenRange.lowerBound])
        } else {
            cleanBase = normalized
        }
        return formatReadableTitle(from: cleanBase)
    }

    /// 剥离舰娘译名末尾附带的单字动植物和谐括号，例如 "绫波(柚)" -> "绫波"、"阿武隈(貃)" -> "阿武隈"
    private static func stripSingleKanjiHarmonyParen(_ raw: String) -> String {
        guard raw.hasSuffix(")"), raw.count >= 4 else { return raw }
        let chars = Array(raw)
        let n = chars.count
        if chars[n - 3] == "(", chars[n - 1] == ")" {
            let inner = chars[n - 2]
            if inner.unicodeScalars.count == 1,
               let scalar = inner.unicodeScalars.first,
               (0x4E00...0x9FFF).contains(scalar.value) {
                return String(chars[0..<(n - 3)])
            }
        }
        return raw
    }

    /// 将 Camie-v2 / Danbooru 作品 IP 标签（如 "azur_lane"、"blue_archive"、"sousou_no_frieren"）翻译为标准中文游戏/番剧名
    public static func translateCopyrightTag(_ rawTag: String) -> String? {
        let normalized = rawTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")

        // 过滤泛用元标记（非具体游戏/番剧 IP 出处）
        let genericMetaCopyrights: Set<String> = [
            "original", "indie_virtual_youtuber", "virtual_youtuber", "twitch_streamer",
            "youtube", "bilibili", "pixiv", "pixiv_fantasia", "twitter"
        ]
        if genericMetaCopyrights.contains(normalized) {
            return nil
        }

        let copLex = AnimeTagCompressedLexicon.copyrights
        if let exact = copLex[normalized] {
            return exact
        }
        if let firstParen = normalized.range(of: "_(") {
            let base = String(normalized[..<firstParen.lowerBound])
            if let baseHit = copLex[base] {
                return baseHit
            }
        }
        return formatReadableTitle(from: normalized)
    }

    private static func formatReadableTitle(from snake: String) -> String {
        snake
            .split(separator: "_")
            .map { word in
                guard let first = word.first else { return "" }
                return String(first).uppercased() + word.dropFirst()
            }
            .joined(separator: " ")
    }

    // MARK: - 1b. 中英/日标签与角色名双向同义词相关搜索索引

    private static let searchAliasTable: [String: Set<String>] = buildSearchAliasTable()

    /// 获取给定标签或关键词的所有中英同义检索词（含原词本身，小写形式，O(1) 查询）
    public static func relatedSearchAliases(for rawQuery: String) -> Set<String> {
        let normalized = rawQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalized.isEmpty else { return [] }

        var result: Set<String> = [normalized]
        let snake = normalized.replacingOccurrences(of: " ", with: "_")
        let spaced = normalized.replacingOccurrences(of: "_", with: " ")
        result.insert(snake)
        result.insert(spaced)

        if let direct = searchAliasTable[normalized] {
            result.formUnion(direct)
        }
        if let bySnake = searchAliasTable[snake] {
            result.formUnion(bySnake)
        }
        if let bySpaced = searchAliasTable[spaced] {
            result.formUnion(bySpaced)
        }
        return result
    }

    private static func buildSearchAliasTable() -> [String: Set<String>] {
        var table: [String: Set<String>] = [:]
        table.reserveCapacity(characterTranslations.count * 2 + curatedGeneralTags.count * 2)

        func linkPair(_ englishForms: [String], _ chineseForms: [String]) {
            let validEn = englishForms
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            let validZh = chineseForms
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            let combined = Set(validEn + validZh)
            guard combined.count >= 2 else { return }

            for term in combined {
                table[term, default: []].formUnion(combined)
            }
        }

        for (rawKey, spec) in curatedGeneralTags {
            let lowerRaw = rawKey.lowercased()
            let spaced = lowerRaw.replacingOccurrences(of: "_", with: " ")
            linkPair([lowerRaw, spaced], [spec.chineseName])
        }

        for (rawKey, zhRaw) in characterTranslations {
            let lowerRaw = rawKey.lowercased()
            let spaced = lowerRaw.replacingOccurrences(of: "_", with: " ")
            var enForms: [String] = [lowerRaw, spaced]

            // 若带作品括号后缀（如 frieren_(sousou_no_frieren)），当主名足够长或含姓+名下划线时一并关联主名
            if let parenRange = lowerRaw.range(of: "_(") {
                let base = String(lowerRaw[..<parenRange.lowerBound])
                if base.contains("_") || base.count >= 6 {
                    enForms.append(base)
                    enForms.append(base.replacingOccurrences(of: "_", with: " "))
                }
            }

            let trimmedZh = zhRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let zhVariants = trimmedZh
                .split(separator: "|")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            for variant in (zhVariants.isEmpty ? [trimmedZh] : zhVariants) {
                var zhForms: [String] = [variant]
                if let asciiParen = variant.range(of: " (") {
                    let baseZh = String(variant[..<asciiParen.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if baseZh.count >= 2 { zhForms.append(baseZh) }
                } else if let cjkParen = variant.range(of: "（") {
                    let baseZh = String(variant[..<cjkParen.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if baseZh.count >= 2 { zhForms.append(baseZh) }
                }
                linkPair(enForms, zhForms)
            }
        }

        return table
    }

    // MARK: - 1c. 跨语种逆向权威检索词桥接（供个性化推荐引擎将本地中文标签还原为海外图站标准查询词）

    /// 中文/别名 -> 权威 Danbooru / Konachan 标准 snake_case 标签逆向索引（自动优选无换装后缀的主角色/主作品标签）
    private static let reverseBooruLookupTable: [String: String] = buildReverseBooruLookupTable()

    /// 中文/英文通用审美标签 -> Wallhaven 简洁英文搜索短语逆向索引
    private static let reverseWallhavenLookupTable: [String: String] = buildReverseWallhavenLookupTable()

    /// 中文/Danbooru 英文标签 -> Pixiv 官方高命中日文主标签逆向索引（覆盖热门作品 IP、高频角色与高审美场景词）
    private static let reversePixivLookupTable: [String: String] = buildReversePixivLookupTable()

    /// 跨语种（日文 Pixiv 标签 / 英文简称 / 中文别名）-> 权威配额对齐种子词表（确保同一标签在多图站推荐配额中 100% 合并计数）
    private static let quotaBridgeAliasTable: [String: String] = buildQuotaBridgeAliasTable()

    /// 结构性泛化大词集合（在图库中极高频出现但缺乏审美区分度，推荐画像中需执行 TF-IDF 先验降权）
    private static let structuralGenericTags: Set<String> = [
        "1girl", "1boy", "2girls", "multiple_girls", "solo", "highres", "absurdres",
        "looking_at_viewer", "simple_background", "white_background", "grey_background",
        "long_hair", "short_hair", "very_long_hair", "breasts", "large_breasts", "medium_breasts",
        "smile", "open_mouth", "blush", "bangs", "hair_ornament", "shirt", "skirt", "dress",
        "少女", "单人", "长发", "短发", "微笑", "镜头注视", "纯色背景", "壁纸", "图片", "高清",
        "默认", "未分类", "新建文件夹", "wallpaper", "wallpapers", "image", "images", "picture"
    ]

    /// 返回给定标签在审美画像中的先验特异性权重（结构泛词降权至 0.14，正常审美/角色/IP 标签保持 1.0+）
    public static func structuralGenericPenaltyFactor(for rawTag: String) -> Double {
        let cleaned = rawTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return 0.0 }
        let snake = cleaned.replacingOccurrences(of: " ", with: "_")
        if structuralGenericTags.contains(cleaned) || structuralGenericTags.contains(snake) {
            return 0.14
        }
        if let mapped = reverseBooruLookupTable[cleaned], structuralGenericTags.contains(mapped) {
            return 0.14
        }
        return 1.0
    }

    /// 将本地中英/日标签逆向还原为 Danbooru / Konachan 可直接检索的标准英文 snake_case 标签
    public static func reverseCanonicalBooruTag(for rawLocalTag: String) -> String? {
        let trimmed = rawLocalTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let snake = lower.replacingOccurrences(of: " ", with: "_")

        if let hit = reverseBooruLookupTable[lower] ?? reverseBooruLookupTable[snake] {
            return hit
        }

        // 若剥离末尾作品括号（如 "光辉 (碧蓝航线)" -> "光辉"）后可命中
        if let asciiParen = lower.range(of: " (") {
            let base = String(lower[..<asciiParen.lowerBound]).trimmingCharacters(in: .whitespaces)
            if let hit = reverseBooruLookupTable[base] { return hit }
        } else if let cjkParen = lower.range(of: "（") {
            let base = String(lower[..<cjkParen.lowerBound]).trimmingCharacters(in: .whitespaces)
            if let hit = reverseBooruLookupTable[base] { return hit }
        }

        // 若本身已是合法的英文 ASCII 标签（非纯数字 ID 且长度合理），直接规范化为 snake_case
        let isCleanASCII = snake.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" || $0 == "(" || $0 == ")" || $0 == ":" || $0 == "'"
        }
        if isCleanASCII && !snake.allSatisfy(\.isNumber) && snake.count >= 2 && snake.count <= 48 {
            return snake
        }
        return nil
    }

    /// 将本地中英文标签转换为适合 Wallhaven 搜索的英文关键词短语
    public static func reverseWallhavenQueryTerm(for rawLocalTag: String) -> String? {
        let trimmed = rawLocalTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let snake = lower.replacingOccurrences(of: " ", with: "_")

        if let hit = reverseWallhavenLookupTable[lower] ?? reverseWallhavenLookupTable[snake] {
            return hit
        }
        if let booru = reverseCanonicalBooruTag(for: trimmed) {
            // 剥离 Danbooru 特有的作品消歧义括号后缀（如 "frieren_(sousou_no_frieren)" -> "frieren"）以适配 Wallhaven 词表
            let base: String
            if let paren = booru.range(of: "_(") {
                base = String(booru[..<paren.lowerBound])
            } else {
                base = booru
            }
            let spaced = base
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: ":", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if spaced.count >= 2 {
                return spaced
            }
        }
        return nil
    }

    private static func buildReverseBooruLookupTable() -> [String: String] {
        var map: [String: String] = [:]
        map.reserveCapacity(16384)

        // 优先保留括号嵌套更少、字符更紧凑的主标签（避免皮肤形态标签覆盖主角色标签）
        func registerCandidate(zhKey: String, booruTag: String) {
            let cleanKey = zhKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cleanTag = booruTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard cleanKey.count >= 1, !cleanTag.isEmpty else { return }

            if let existing = map[cleanKey] {
                let existingParens = existing.filter { $0 == "(" }.count
                let newParens = cleanTag.filter { $0 == "(" }.count
                if newParens < existingParens || (newParens == existingParens && cleanTag.count < existing.count) {
                    map[cleanKey] = cleanTag
                }
            } else {
                map[cleanKey] = cleanTag
            }
        }

        // 1. 高审美通用壁纸视觉标签
        for (rawTag, spec) in curatedGeneralTags {
            registerCandidate(zhKey: spec.chineseName, booruTag: rawTag)
            registerCandidate(zhKey: rawTag, booruTag: rawTag)
        }

        // 2. 游戏/番剧作品 IP 压缩词表（1,830+ 作品）
        for (rawTag, zhVal) in AnimeTagCompressedLexicon.copyrights {
            for variant in zhVal.split(separator: "|") {
                let v = variant.trimmingCharacters(in: .whitespacesAndNewlines)
                registerCandidate(zhKey: v, booruTag: rawTag)
            }
            registerCandidate(zhKey: rawTag, booruTag: rawTag)
        }

        // 3. 二次元角色压缩词表 + 内置角色词表（11,000+ 角色）
        for sourceDict in [AnimeTagCompressedLexicon.characters, characterTranslations] {
            for (rawTag, zhVal) in sourceDict {
                let cleanZh = stripSingleKanjiHarmonyParen(zhVal)
                for variant in cleanZh.split(separator: "|") {
                    let v = variant.trimmingCharacters(in: .whitespacesAndNewlines)
                    registerCandidate(zhKey: v, booruTag: rawTag)
                    if let asciiParen = v.range(of: " (") {
                        let base = String(v[..<asciiParen.lowerBound]).trimmingCharacters(in: .whitespaces)
                        if base.count >= 2 { registerCandidate(zhKey: base, booruTag: rawTag) }
                    } else if let cjkParen = v.range(of: "（") {
                        let base = String(v[..<cjkParen.lowerBound]).trimmingCharacters(in: .whitespaces)
                        if base.count >= 2 { registerCandidate(zhKey: base, booruTag: rawTag) }
                    }
                }
                registerCandidate(zhKey: rawTag, booruTag: rawTag)
            }
        }

        // 4. 9 大预设题材中文名兜底映射
        let categoryDefaults: [(String, String)] = [
            ("动漫插画", "scenery"),
            ("自然风景", "landscape"),
            ("城市建筑", "cityscape"),
            ("星空夜景", "starry_sky"),
            ("极简抽象", "minimalism"),
            ("人物肖像", "portrait"),
            ("动物植物", "nature"),
            ("科幻赛博", "cyberpunk")
        ]
        for (zh, en) in categoryDefaults {
            registerCandidate(zhKey: zh, booruTag: en)
        }

        return map
    }

    /// 判断字符串是否包含日文平假名或片假名（已属于原生 Pixiv 日文标签）
    public static func containsJapaneseKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3040...0x309F).contains(scalar.value) || (0x30A0...0x30FF).contains(scalar.value)
        }
    }

    /// 将本地中/英/日标签逆向还原为适合直接检索 Pixiv 高收藏 (`users入り`) 的权威日文/官方标签
    public static func reversePixivQueryTag(for rawLocalTag: String, booruTag: String? = nil) -> String? {
        var trimmed = rawLocalTag.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("#") {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, structuralGenericPenaltyFactor(for: trimmed) > 0.25 else {
            return nil
        }

        // 1. 若原词已包含日文假名，直接作为原生 Pixiv 日文标签使用
        if containsJapaneseKana(trimmed) {
            return trimmed
        }

        let lower = trimmed.lowercased()
        let snake = lower.replacingOccurrences(of: " ", with: "_")
        if let hit = reversePixivLookupTable[lower] ?? reversePixivLookupTable[snake] {
            return hit
        }

        // 2. 剥离中文括号消歧义（如 "芙宁娜 (原神)" -> "芙宁娜"）后查表
        if let asciiParen = lower.range(of: " (") {
            let base = String(lower[..<asciiParen.lowerBound]).trimmingCharacters(in: .whitespaces)
            if let hit = reversePixivLookupTable[base] { return hit }
        } else if let cjkParen = lower.range(of: "（") {
            let base = String(lower[..<cjkParen.lowerBound]).trimmingCharacters(in: .whitespaces)
            if let hit = reversePixivLookupTable[base] { return hit }
        }

        // 3. 通过标准 Danbooru snake_case 键（含剥离作品后缀的基名）查表
        let resolvedBooru = booruTag ?? reverseCanonicalBooruTag(for: trimmed)
        if let b = resolvedBooru?.lowercased() {
            if let hit = reversePixivLookupTable[b] {
                return hit
            }
            if let paren = b.range(of: "_(") {
                let base = String(b[..<paren.lowerBound])
                if let hit = reversePixivLookupTable[base] {
                    return hit
                }
            }
        }

        return nil
    }

    private static let pixivBridgeEntries: [(aliases: [String], pixivTag: String)] = [
            // --- 核心二次元游戏与番剧作品 IP ---
            (["touhou", "touhou_project", "东方", "东方project", "東方project"], "東方Project"),
            (["vocaloid", "vocaloid家族"], "VOCALOID"),
            (["genshin_impact", "genshin", "原神"], "原神"),
            (["honkai:_star_rail", "honkai_star_rail", "崩坏：星穹铁道", "崩坏:星穹铁道", "星穹铁道"], "崩壊:スターレイル"),
            (["honkai_impact_3rd", "honkai_impact", "崩坏3", "崩坏3rd"], "崩壊3rd"),
            (["zenless_zone_zero", "绝区零"], "ゼンレスゾーンゼロ"),
            (["blue_archive", "蔚蓝档案", "碧蓝档案"], "ブルーアーカイブ"),
            (["arknights", "明日方舟"], "アークナイツ"),
            (["azur_lane", "碧蓝航线"], "アズールレーン"),
            (["wuthering_waves", "鸣潮"], "鳴潮"),
            (["fate/grand_order", "fate_(series)", "fate", "fgo", "命运-冠位指定"], "Fate/GrandOrder"),
            (["fate/stay_night"], "Fate/staynight"),
            (["sousou_no_frieren", "葬送的芙莉莲"], "葬送のフリーレン"),
            (["goddess_of_victory:_nikke", "nikke", "胜利女神：妮姬", "胜利女神:妮姬", "妮姬"], "勝利の女神:NIKKE"),
            (["kantai_collection", "kancolle", "舰队collection", "舰c"], "艦これ"),
            (["umamusume", "uma_musume_pretty_derby", "赛马娘"], "ウマ娘"),
            (["girls'_frontline", "girls_frontline", "少女前线"], "ドールズフロントライン"),
            (["punishing:_gray_raven", "战双帕弥什"], "パニシング:グレイレイヴン"),
            (["reverse:1999", "重返未来：1999", "重返未来1999"], "リバース:1999"),
            (["project_sekai", "世界计划", "初音未来：缤纷舞台"], "プロセカ"),
            (["hololive", "hololive_english"], "ホロライブ"),
            (["nijisanji", "彩虹社"], "にじさんじ"),
            (["pokemon", "宝可梦", "精灵宝可梦", "口袋妖怪"], "ポケモン"),
            (["chainsaw_man", "链锯人", "电锯人"], "チェンソーマン"),
            (["jujutsu_kaisen", "咒术回战"], "呪術廻戦"),
            (["kimetsu_no_yaiba", "鬼灭之刃"], "鬼滅の刃"),
            (["spy_x_family", "间谍过家家"], "SPY×FAMILY"),
            (["bocchi_the_rock!", "孤独摇滚", "孤独摇滚!"], "ぼっち・ざ・ろっく!"),
            (["lycoris_recoil", "莉可丽丝"], "リコリス・リコイル"),
            (["oshi_no_ko", "我推的孩子"], "【推しの子】"),
            (["cyberpunk:_edgerunners", "赛博朋克：边缘行者", "边缘行者"], "サイバーパンク:エッジランナーズ"),
            (["neon_genesis_evangelion", "evangelion", "新世纪福音战士", "eva"], "エヴァンゲリオン"),
            (["nier:automata", "nier_(series)", "尼尔：机械纪元", "尼尔机械纪元"], "NieR:Automata"),
            (["final_fantasy", "final_fantasy_vii", "final_fantasy_xiv", "最终幻想"], "ファイナルファンタジー"),
            (["princess_connect!", "公主连结", "公主连结redive"], "プリコネR"),
            (["granblue_fantasy", "碧蓝幻想"], "グランブルーファンタジー"),
            (["idolmaster", "the_idolmaster", "偶像大师"], "アイドルマスター"),
            (["love_live!", "lovelive"], "ラブライブ!"),
            (["sword_art_online", "刀剑神域"], "ソードアート・オンライン"),
            (["re:zero_kara_hajimeru_isekai_seikatsu", "re:zero", "从零开始的异世界生活"], "Re:ゼロから始める異世界生活"),
            (["violet_evergarden", "紫罗兰永恒花园"], "ヴァイオレット・エヴァーガーデン"),
            (["majo_no_tabitabi", "魔女之旅"], "魔女の旅々"),
            (["dungeon_meshi", "迷宫饭"], "ダンジョン飯"),
            (["make_heroine_ga_oosugiru!", "败犬女主太多了"], "負けヒロインが多すぎる!"),
            (["girls_band_cry", "哭泣少女乐队"], "ガールズバンドクライ"),
            (["ave_mujica", "mygo!!!!!", "bang_dream!"], "BanG_Dream!"),
            (["madoka_magica", "mahou_shoujo_madoka_magica", "魔法少女小圆"], "魔法少女まどか☆マギカ"),
            (["steins;gate", "命运石之门"], "シュタインズ・ゲート"),
            (["kimi_no_na_wa.", "你的名字", "你的名字。"], "君の名は。"),
            (["tenki_no_ko", "天气之子"], "天気の子"),
            (["suzume_no_tojimari", "铃芽之旅"], "すずめの戸締まり"),
            (["studio_ghibli", "吉卜力"], "ジブリ"),

            // --- 高频顶流二次元角色 ---
            (["hatsune_miku", "初音未来", "miku"], "初音ミク"),
            (["hakurei_reimu", "博丽灵梦"], "博麗霊夢"),
            (["kirisame_marisa", "雾雨魔理沙"], "霧雨魔理沙"),
            (["remilia_scarlet", "蕾米莉亚", "蕾米莉亚·斯卡雷特"], "レミリア・スカーレット"),
            (["flandre_scarlet", "芙兰朵露", "芙兰朵露·斯卡雷特"], "フランドール・スカーレット"),
            (["izayoi_sakuya", "十六夜咲夜"], "十六夜咲夜"),
            (["komeiji_koishi", "koishi_komeiji", "古明地恋"], "古明地こいし"),
            (["komeiji_satori", "satori_komeiji", "古明地觉"], "古明地さとり"),
            (["konpaku_youmu", "魂魄妖梦"], "魂魄妖夢"),
            (["saigyouji_yuyuko", "西行寺幽幽子"], "西行寺幽々子"),
            (["yakumo_yukari", "八云紫"], "八雲紫"),
            (["alice_margatroid", "爱丽丝·玛格特洛依德"], "アリス・マーガトロイド"),
            (["patchouli_knowledge", "帕秋莉·诺蕾姬", "帕秋莉"], "パチュリー・ノーレッジ"),
            (["fujiwara_no_mokou", "藤原妹红"], "藤原妹紅"),
            (["cirno", "琪露诺"], "チルノ"),
            (["shameimaru_aya", "射命丸文"], "射命丸文"),
            (["frieren", "芙莉莲"], "フリーレン"),
            (["fern_(sousou_no_frieren)", "fern", "菲伦"], "フェルン"),
            (["furina_(genshin_impact)", "furina", "芙宁娜"], "フリーナ"),
            (["raiden_shogun", "雷电将军"], "雷電将軍"),
            (["nahida_(genshin_impact)", "nahida", "纳西妲"], "ナヒーダ"),
            (["hu_tao_(genshin_impact)", "hu_tao", "胡桃"], "胡桃(原神)"),
            (["ganyu_(genshin_impact)", "ganyu", "甘雨"], "甘雨(原神)"),
            (["kamisato_ayaka", "神里绫华"], "神里綾華"),
            (["yae_miko", "八重神子"], "八重神子"),
            (["arlecchino_(genshin_impact)", "阿蕾奇诺", "仆人"], "アルレッキーノ(原神)"),
            (["navia_(genshin_impact)", "娜维娅"], "ナヴィア"),
            (["columbina_(genshin_impact)", "哥伦比娅", "少女(原神)"], "コロンビーナ(原神)"),
            (["firefly_(honkai:_star_rail)", "firefly_(honkai_star_rail)", "hotaru_(honkai:_star_rail)", "流萤"], "ホタル(スターレイル)"),
            (["kafka_(honkai:_star_rail)", "卡芙卡"], "カフカ(スターレイル)"),
            (["acheron_(honkai:_star_rail)", "黄泉"], "黄泉(スターレイル)"),
            (["robin_(honkai:_star_rail)", "知更鸟"], "ロビン(スターレイル)"),
            (["black_swan_(honkai:_star_rail)", "黑天鹅"], "ブラックスワン(スターレイル)"),
            (["fu_xuan_(honkai:_star_rail)", "符玄"], "符玄(スターレイル)"),
            (["sparkle_(honkai:_star_rail)", "花火"], "花火(スターレイル)"),
            (["march_7th", "三月七"], "三月なのか"),
            (["stelle_(honkai:_star_rail)", "星 (星穹铁道)"], "星(スターレイル)"),
            (["elysia_(honkai_impact)", "爱莉希雅"], "エリシア"),
            (["hoshino_(blue_archive)", "小鸟游星野"], "小鳥遊ホシノ"),
            (["hina_(blue_archive)", "空崎日奈"], "空崎ヒナ"),
            (["shiroko_(blue_archive)", "sunaookami_shiroko", "砂狼白子"], "砂狼シロコ"),
            (["aris_(blue_archive)", "天童爱丽丝"], "天童アリス"),
            (["yuuka_(blue_archive)", "早濑优香"], "早瀬ユウカ"),
            (["mika_(blue_archive)", "misono_mika", "圣园未花"], "聖園ミカ"),
            (["toki_(blue_archive)", "飞鸟马时"], "飛鳥馬トキ"),
            (["azusa_(blue_archive)", "白洲梓"], "白洲アズサ"),
            (["aru_(blue_archive)", "陆八魔阿露"], "陸八魔アル"),
            (["rio_(blue_archive)", "调月莉音"], "調月リオ"),
            (["kisaki_(blue_archive)", "龙华妃咲"], "竜華キサキ"),
            (["amiya_(arknights)", "阿米娅"], "アーミヤ"),
            (["skadi_(arknights)", "斯卡蒂"], "スカジ(アークナイツ)"),
            (["texas_(arknights)", "德克萨斯"], "テキサス(アークナイツ)"),
            (["surtr_(arknights)", "史尔特尔"], "スルト(アークナイツ)"),
            (["w_(arknights)", "维什戴尔"], "W(アークナイツ)"),
            (["muelsyse_(arknights)", "缪尔赛思"], "ミュルジス(アークナイツ)"),
            (["artoria_pendragon_(fate)", "saber", "阿尔托莉雅"], "アルトリア・ペンドラゴン"),
            (["artoria_caster_(fate)", "阿尔托莉雅·卡斯特"], "アルトリア・キャスター"),
            (["morgan_(fate)", "摩根"], "モルガン(Fate)"),
            (["jeanne_d'arc_(fate)", "jeanne_d'arc_(alter)_(fate)", "贞德", "黑贞德"], "ジャンヌ・ダルク"),
            (["mash_kyrielight", "玛修"], "マシュ・キリエライト"),
            (["ereshkigal_(fate)", "埃列什基伽勒"], "エレシュキガル"),
            (["ishtar_(fate)", "伊什塔尔"], "イシュタル"),
            (["elaina_(majo_no_tabitabi)", "伊蕾娜"], "イレイナ"),
            (["chisato_nishikigi", "锦木千束"], "錦木千束"),
            (["takina_inoue", "井之上泷奈"], "井ノ上たきな"),
            (["gotoh_hitori", "后藤一里", "波奇酱"], "後藤ひとり"),
            (["rem_(re:zero)", "雷姆"], "レム(リゼロ)"),
            (["emilia_(re:zero)", "爱蜜莉雅"], "エミリア"),
            (["asuna_(sao)", "亚丝娜"], "アスナ"),
            (["2b_(nier:automata)", "2b (尼尔)", "2b"], "2B"),
            (["ellen_joe", "艾莲·乔"], "エレン・ジョー"),
            (["miyabi_(zenless_zone_zero)", "hoshimi_miyabi", "星见雅"], "星見雅"),
            (["changli_(wuthering_waves)", "长离"], "長離"),
            (["jinhsi_(wuthering_waves)", "今汐"], "今汐"),
            (["shorekeeper_(wuthering_waves)", "守岸人"], "ショアキーパー"),
            (["camellya_(wuthering_waves)", "椿 (鸣潮)"], "ツバキ(鳴潮)"),
            (["carlotta_(wuthering_waves)", "珂莱塔"], "カルロッタ(鳴潮)"),
            (["hoshimachi_suisei", "星街彗星"], "星街すいせい"),
            (["gawr_gura", "噶呜·古拉"], "がうる・ぐら"),
            (["houshou_marine", "宝钟玛琳"], "宝鐘マリン"),
            (["usada_pekora", "兔田佩克拉"], "兎田ぺこら"),
            (["shirakami_fubuki", "白上吹雪"], "白上フブキ"),
            (["minato_aqua", "凑阿库娅"], "湊あくあ"),
            (["tokoyami_towa", "常暗永远"], "常闇トワ"),

            // --- 桌面壁纸高审美场景、风景、光影与视觉特征 ---
            (["starry_sky", "night_sky", "璀璨星空", "静谧夜空", "星空夜景", "星空"], "星空"),
            (["milky_way", "galaxy", "nebula", "银河星云", "浩瀚星系", "绚丽星云"], "天の川"),
            (["aurora", "极光夜空"], "オーロラ"),
            (["shooting_star", "meteor_shower", "流星夜空", "流星雨"], "流れ星"),
            (["fireworks", "绚烂烟花"], "花火"),
            (["full_moon", "crescent_moon", "moonlight", "满月夜色", "弦月夜色", "月光如水"], "月夜"),
            (["landscape", "scenery", "mountainous_horizon", "自然风景", "远山天际", "山川奇景", "动漫插画"], "風景"),
            (["snowy_mountain", "皑皑雪山"], "雪山"),
            (["ocean", "sea", "underwater", "蔚蓝海洋", "碧海波涛", "深海秘境"], "海"),
            (["beach", "shore", "island", "阳光海滩", "海岸潮汐", "海岛风光"], "夏空"),
            (["sunset", "twilight", "日落晚霞", "暮色黄昏", "黄昏夕阳"], "夕焼け"),
            (["sunrise", "破晓日出"], "朝焼け"),
            (["cumulonimbus_cloud", "blue_sky", "cloudy_sky", "壮阔积雨云", "晴空万里", "流云天际"], "青空"),
            (["rain", "雨景氛围"], "雨"),
            (["snow", "snowing", "冬日雪景", "落雪纷飞"], "雪景色"),
            (["cityscape", "city", "architecture", "skyscraper", "street", "alley", "城市天际线", "都市风光", "城市建筑", "建筑美学", "街头巷尾"], "街並み"),
            (["city_lights", "都市华灯"], "夜景"),
            (["ruins", "post-apocalyptic", "废墟遗迹", "末世废土"], "廃墟"),
            (["castle", "palace", "fantasy", "magic_circle", "奇幻古堡", "奇幻冒险", "奇幻魔法阵"], "ファンタジー"),
            (["torii", "shrine", "east_asian_architecture", "神社鸟居", "古风神社", "东方古建"], "神社"),
            (["train_station", "railroad_tracks", "train_interior", "铁道车站", "铁道风景", "电车车厢"], "踏切"),
            (["cyberpunk", "neon_lights", "赛博朋克", "科幻赛博", "霓虹光影"], "サイバーパンク"),
            (["science_fiction", "spacecraft", "space_station", "space", "科幻未来", "星际飞船", "深空宇宙"], "SF"),
            (["mecha", "robot", "cyborg", "重装机甲", "机械智造"], "メカ"),
            (["steampunk", "蒸汽朋克"], "スチームパンク"),
            (["cherry_blossoms", "樱花烂漫"], "桜"),
            (["autumn_leaves", "maple_leaf", "红叶秋景", "枫叶"], "紅葉"),
            (["flower_field", "meadow", "绚丽花海", "花海草甸"], "花畑"),
            (["sunflower", "向日葵"], "向日葵"),
            (["hydrangea", "绣球花"], "紫陽花"),
            (["spider_lily", "彼岸花"], "彼岸花"),
            (["forest", "bamboo_forest", "静谧森林", "翠竹幽林"], "森"),
            (["cat", "black_cat", "white_cat", "calico_cat", "kitten", "喵星人", "黑猫", "白猫", "三花猫"], "猫"),
            (["shiba_inu", "dog", "puppy", "柴犬", "汪星人"], "柴犬"),
            (["whale", "深海巨鲸"], "鯨"),
            (["jellyfish", "梦幻水母"], "クラゲ"),
            (["white_hair", "silver_hair", "白发", "银发"], "白髪"),
            (["cat_ears", "猫耳"], "猫耳"),
            (["fox_ears", "狐耳"], "狐耳"),
            (["kimono", "yukata", "和服", "夏日浴衣"], "着物"),
            (["maid", "女仆装"], "メイド"),
            (["miko", "巫女服"], "巫女"),
            (["school_uniform", "serafuku", "校园制服", "水手服"], "セーラー服"),
            (["gothic_lolita", "哥特萝莉"], "ゴスロリ"),
            (["wings", "angel_wings", "羽翼翅膀", "天使羽翼"], "翼"),
            (["watercolor_(medium)", "水彩手绘"], "透明水彩")
    ]

    private static func buildReversePixivLookupTable() -> [String: String] {
        var map: [String: String] = [:]
        map.reserveCapacity(pixivBridgeEntries.count * 4)
        for item in pixivBridgeEntries {
            for alias in item.aliases {
                let lower = alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !lower.isEmpty else { continue }
                map[lower] = item.pixivTag
                map[lower.replacingOccurrences(of: " ", with: "_")] = item.pixivTag
            }
        }
        return map
    }

    private static func buildQuotaBridgeAliasTable() -> [String: String] {
        var map: [String: String] = [:]
        map.reserveCapacity(pixivBridgeEntries.count * 5)

        for item in pixivBridgeEntries {
            // 优先在该组同义词中寻找已在 reverseBooruLookupTable 注册过的权威键（如 "frieren_(sousou_no_frieren)"），确保简写/日文/中文收敛一致
            var canonicalTarget: String? = nil
            for alias in item.aliases {
                let lower = alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let snake = lower.replacingOccurrences(of: " ", with: "_")
                if let hit = reverseBooruLookupTable[lower] ?? reverseBooruLookupTable[snake] {
                    canonicalTarget = hit
                    break
                }
            }
            let resolvedTarget = canonicalTarget
                ?? item.aliases.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "_")
                ?? item.pixivTag.lowercased()

            let allTerms = item.aliases + [item.pixivTag]
            for term in allTerms {
                let lower = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !lower.isEmpty else { continue }
                if map[lower] == nil {
                    map[lower] = resolvedTarget
                }
                let snake = lower.replacingOccurrences(of: " ", with: "_")
                if map[snake] == nil {
                    map[snake] = resolvedTarget
                }
            }
        }
        return map
    }

    /// 推荐配额统计中始终忽略的分辨率、画质与平台泛元标记
    private static let nonQuotaMetaTokens: Set<String> = {
        var set: Set<String> = [
            "sd", "hd", "fhd", "qhd", "uhd", "720p", "1080p", "2k", "4k", "5k", "5k+", "8k",
            "4k超清", "2k高清", "超清", "高清", "highres", "absurdres",
            "wallpaper", "wallpapers", "壁纸", "图片", "插画", "illust", "illustration", "イラスト",
            "original", "オリジナル", "每日精选", "同画风推荐", "喜爱画师", "破茧探索",
            "pixiv", "wallhaven", "danbooru", "konachan", "safe", "general",
            "女の子", "男の子", "女子", "男子", "背景", "創作", "版権", "落書き", "らくがき", "練習"
        ]
        for tier in ResolutionTier.allCases {
            set.insert(tier.rawValue.lowercased())
        }
        return set
    }()

    /// 顶层宏观题材大类名与宽泛大词（非显式推荐锚点时豁免配额连坐，作为显式 anchorTag 时仍严格限流）
    private static let macroStyleBroadTokens: Set<String> = {
        var set: Set<String> = [
            "landscape", "scenery", "風景", "风景", "自然", "anime", "nature", "动漫"
        ]
        for style in WallpaperStyleCategory.allCases {
            set.insert(style.rawValue.lowercased())
        }
        return set
    }()

    /// 将候选壁纸的推荐锚点标签或内容标签（中/英/日）对齐为统一的「单次推荐配额键」（用于限制同一标签每次推荐最多 N 张）
    /// - Parameters:
    ///   - rawTag: 原始标签文本（如 `"芙莉莲"`、`"フリーレン"`、`"frieren"`、`"ブルーアーカイブ"`、`"璀璨星空"`）
    ///   - isExplicitAnchor: 是否为推荐卡片显式声明的 `reason.anchorTag`
    /// - Returns: 规范化配额键；若属于分辨率伪标签、结构泛词或非锚点次要外貌/大类泛词则返回 `nil`
    public static func canonicalRecommendationQuotaTagKey(
        for rawTag: String,
        isExplicitAnchor: Bool = false
    ) -> String? {
        var cleaned = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("#") {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return nil }

        let isASCIIOnly = cleaned.unicodeScalars.allSatisfy(\.isASCII)
        if isASCIIOnly && cleaned.count < 2 {
            return nil
        }

        let lower = cleaned.lowercased()
        let snake = lower.replacingOccurrences(of: " ", with: "_")

        if nonQuotaMetaTokens.contains(lower) || nonQuotaMetaTokens.contains(snake) {
            return nil
        }
        if lower.range(of: #"^\d+users入り$"#, options: .regularExpression) != nil {
            return nil
        }
        if structuralGenericPenaltyFactor(for: cleaned) <= 0.25 {
            return nil
        }

        if macroStyleBroadTokens.contains(lower) || macroStyleBroadTokens.contains(snake) {
            guard isExplicitAnchor else { return nil }
            let anchorKey = reverseCanonicalBooruTag(for: cleaned) ?? snake
            return "anchor:\(anchorKey)"
        }

        // 1. 跨语种同义桥接（将 Pixiv 日文标签、英文简称与中文名对齐至同一种子词）
        var lookupSeed = cleaned
        if let bridged = quotaBridgeAliasTable[lower] ?? quotaBridgeAliasTable[snake] {
            lookupSeed = bridged
        } else if let asciiParen = lower.range(of: "(") {
            let base = String(lower[..<asciiParen.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !base.isEmpty, let bridged = quotaBridgeAliasTable[base] {
                lookupSeed = bridged
            }
        } else if let cjkParen = lower.range(of: "（") {
            let base = String(lower[..<cjkParen.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !base.isEmpty, let bridged = quotaBridgeAliasTable[base] {
                lookupSeed = bridged
            }
        }

        // 2. 优先检查画风技法媒介词典
        let seedLower = lookupSeed.lowercased()
        let seedSnake = seedLower.replacingOccurrences(of: " ", with: "_")
        if let styleHit = artStyleMediumAliasTable[seedLower] ?? artStyleMediumAliasTable[seedSnake] ?? artStyleMediumAliasTable[lower] ?? artStyleMediumAliasTable[snake] {
            return "style:\(styleHit.booru)"
        }

        let booruCandidate = reverseCanonicalBooruTag(for: lookupSeed) ?? reverseCanonicalBooruTag(for: cleaned)

        if let booru = booruCandidate {
            if structuralGenericTags.contains(booru) || nonQuotaMetaTokens.contains(booru) {
                return nil
            }
            if !isExplicitAnchor && macroStyleBroadTokens.contains(booru) {
                return nil
            }
            if let styleHit = artStyleMediumAliasTable[booru] {
                return "style:\(styleHit.booru)"
            }

            // (a) 游戏/番剧作品 IP 统一按首译名归一
            let baseBooru = booru.range(of: "_(").map { String(booru[..<$0.lowerBound]) } ?? booru
            if booru != "original",
               let rawCopZh = AnimeTagCompressedLexicon.copyrights[booru] ?? AnimeTagCompressedLexicon.copyrights[baseBooru] {
                let primaryIP = rawCopZh
                    .split(separator: "|")
                    .first
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? booru
                return "ip:\(primaryIP)"
            }

            // (b) 精选通用视觉场景/特征标签（非显式锚点时豁免基础发色/瞳色/服饰零件与低权重背景陪衬词，避免不同 IP 角色无辜连坐）
            if let spec = curatedGeneralTags[booru] {
                if !isExplicitAnchor && (spec.category == nil || spec.weight < 1.0) {
                    return nil
                }
                return "tag:\(booru)"
            }

            // (c) 二次元角色统一按标准中文首译名归一（消除带作品后缀与无后缀变体差异）
            if AnimeTagCompressedLexicon.characters[booru] != nil
                || characterTranslations[booru] != nil
                || (baseBooru.count >= 3 && (AnimeTagCompressedLexicon.characters[baseBooru] != nil || characterTranslations[baseBooru] != nil)) {
                let translated = translateCharacterTag(booru)
                let primaryChar = translated
                    .split(separator: "|")
                    .first
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? baseBooru
                return "char:\(primaryChar)"
            }

            return "tag:\(booru)"
        }

        return "tag:\(seedSnake)"
    }

    private static func buildReverseWallhavenLookupTable() -> [String: String] {
        var map: [String: String] = [:]
        for (rawTag, spec) in curatedGeneralTags {
            let spaced = rawTag.replacingOccurrences(of: "_", with: " ").lowercased()
            map[spec.chineseName.lowercased()] = spaced
            map[rawTag.lowercased()] = spaced
        }
        let extraHighHitTerms: [(String, String)] = [
            ("自然风景", "landscape"),
            ("星空夜景", "night sky"),
            ("璀璨星空", "starry sky"),
            ("银河星云", "milky way"),
            ("极光夜空", "aurora"),
            ("城市建筑", "cityscape"),
            ("科幻赛博", "cyberpunk"),
            ("赛博朋克", "cyberpunk"),
            ("极简抽象", "minimalism"),
            ("动漫插画", "anime"),
            ("黄昏夕阳", "sunset"),
            ("皑皑雪山", "snowy mountain")
        ]
        for (zh, wh) in extraHighHitTerms {
            map[zh.lowercased()] = wh
        }
        return map
    }

    // MARK: - 1d. 画风媒介技法词解耦与跨语种统一负向概念解析（供「不喜欢」画风方向控制引擎使用）

    public struct CanonicalDislikeConcept: Equatable, Sendable {
        public let conceptKey: String
        public let displayName: String
        public let booruNegativeTag: String?
        public let wallhavenNegativeTerm: String?
        public let isArtStyleMedium: Bool

        public init(
            conceptKey: String,
            displayName: String,
            booruNegativeTag: String?,
            wallhavenNegativeTerm: String?,
            isArtStyleMedium: Bool
        ) {
            self.conceptKey = conceptKey
            self.displayName = displayName
            self.booruNegativeTag = booruNegativeTag
            self.wallhavenNegativeTerm = wallhavenNegativeTerm
            self.isArtStyleMedium = isArtStyleMedium
        }
    }

    /// 常见画风、笔触媒介与非常规构图词典（与角色/景物内容词解耦，在「不喜欢」归因中享有 1.8x 画风敏感度且不受角色护盾掩护）
    private static let artStyleMediumAliasTable: [String: (booru: String, wallhaven: String, zh: String)] = {
        let specs: [(aliases: [String], booru: String, wallhaven: String, zh: String)] = [
            (["chibi", "sd", "q版", "ちび", "二头身", "デフォルメ"], "chibi", "chibi", "Q版画风"),
            (["monochrome", "黑白", "单色", "黑白单色", "モノクロ", "白黒", "greyscale", "grayscale"], "monochrome", "monochrome", "黑白单色"),
            (["sketch", "lineart", "线稿", "草图", "落書き", "らくがき", "doodle", "rough_sketch"], "sketch", "sketch", "草图线稿"),
            (["3d", "3dcg", "cgi", "blender", "3d渲染", "3dモデル"], "3d", "3d", "3D渲染风"),
            (["realistic", "photorealistic", "写实", "真人写实", "リアル"], "realistic", "realistic", "写实画风"),
            (["pixel_art", "pixel art", "像素", "像素风", "ドット絵"], "pixel_art", "pixel art", "像素画风"),
            (["retro_artstyle", "1990s_(style)", "1980s_(style)", "古早画风", "复古画风"], "retro_artstyle", "retro", "复古画风"),
            (["flat_color", "flat color", "平涂", "扁平色块"], "flat_color", "flat", "扁平色块"),
            (["impasto", "厚涂", "厚塗り"], "impasto", "impasto", "厚涂质感"),
            (["watercolor_(medium)", "watercolor", "水彩", "水彩画风", "水彩風"], "watercolor_(medium)", "watercolor", "水彩画风"),
            (["oil_painting_(medium)", "油画", "油画质感"], "oil_painting_(medium)", "oil painting", "油画质感"),
            (["mecha", "机甲", "机械", "メカ"], "mecha", "mecha", "机甲元素"),
            (["horror_(theme)", "dark_persona", "猎奇", "暗黑恐怖", "ホラー"], "horror_(theme)", "horror", "暗黑恐怖")
        ]
        var dict: [String: (booru: String, wallhaven: String, zh: String)] = [:]
        for item in specs {
            for alias in item.aliases {
                dict[alias.lowercased()] = (item.booru, item.wallhaven, item.zh)
            }
        }
        return dict
    }()

    /// 将任意候选标签（中/英/日）对齐为统一的跨平台负向概念描述（结构性泛词返回 nil 不参与负向污染）
    public static func resolveCanonicalDislikeConcept(for rawTag: String) -> CanonicalDislikeConcept? {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        guard structuralGenericPenaltyFactor(for: trimmed) > 0.25 else { return nil }

        let lower = trimmed.lowercased()
        let snake = lower.replacingOccurrences(of: " ", with: "_")

        // 1. 优先命中显式画风技法与媒介词典
        if let styleHit = artStyleMediumAliasTable[lower] ?? artStyleMediumAliasTable[snake] {
            return CanonicalDislikeConcept(
                conceptKey: styleHit.booru,
                displayName: styleHit.zh,
                booruNegativeTag: styleHit.booru,
                wallhavenNegativeTerm: styleHit.wallhaven,
                isArtStyleMedium: true
            )
        }

        // 2. 跨语种还原为标准 Danbooru Tag 与 Wallhaven 检索词
        let booru = reverseCanonicalBooruTag(for: trimmed)
        let wh = reverseWallhavenQueryTerm(for: trimmed)

        if let booru, let styleHit = artStyleMediumAliasTable[booru] {
            return CanonicalDislikeConcept(
                conceptKey: styleHit.booru,
                displayName: styleHit.zh,
                booruNegativeTag: styleHit.booru,
                wallhavenNegativeTerm: styleHit.wallhaven,
                isArtStyleMedium: true
            )
        }

        let conceptKey = (booru ?? lower).lowercased()
        let displayLabel: String = {
            if let b = booru, let spec = curatedGeneralTags[b] {
                return spec.chineseName
            }
            return trimmed
        }()

        return CanonicalDislikeConcept(
            conceptKey: conceptKey,
            displayName: displayLabel,
            booruNegativeTag: booru,
            wallhavenNegativeTerm: wh,
            isArtStyleMedium: false
        )
    }

    /// 安全格式化 Wallhaven 负向排除语法：单词输出 `-word`，含空格的多词短语严格加双引号 `-"multi word"`（防止空格后单词变成正向搜索词！）
    public static func formatWallhavenNegativeQueryToken(_ rawTerm: String) -> String? {
        let cleaned = rawTerm
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\"", with: "")
            .lowercased()
        guard cleaned.count >= 2 else { return nil }
        if cleaned.contains(" ") {
            return "-\"\(cleaned)\""
        }
        return "-\(cleaned)"
    }

    // MARK: - 2. 桌面壁纸高审美通用标签中文词典（严格剔除低俗/解剖部位与生硬机翻词）

    public static let curatedGeneralTags: [String: CuratedTagSpec] = [
        // --- 星空夜景 ---
        "starry_sky": CuratedTagSpec("璀璨星空", category: .nightSky, weight: 1.45),
        "starry_sky_print": CuratedTagSpec("星空纹样", category: .nightSky, weight: 0.4),
        "milky_way": CuratedTagSpec("银河星云", category: .nightSky, weight: 1.55),
        "galaxy": CuratedTagSpec("浩瀚星系", category: .nightSky, weight: 1.50),
        "nebula": CuratedTagSpec("绚丽星云", category: .nightSky, weight: 1.45),
        "aurora": CuratedTagSpec("极光夜空", category: .nightSky, weight: 1.55),
        "shooting_star": CuratedTagSpec("流星夜空", category: .nightSky, weight: 1.35),
        "meteor_shower": CuratedTagSpec("流星雨", category: .nightSky, weight: 1.45),
        "constellation": CuratedTagSpec("星盘星座", category: .nightSky, weight: 1.25),
        "night_sky": CuratedTagSpec("静谧夜空", category: .nightSky, weight: 1.25),
        "full_moon": CuratedTagSpec("满月夜色", category: .nightSky, weight: 1.15),
        "crescent_moon": CuratedTagSpec("弦月夜色", category: .nightSky, weight: 1.15),
        "moonlight": CuratedTagSpec("月光如水", category: .nightSky, weight: 0.95),
        "moon": CuratedTagSpec("明月", category: .nightSky, weight: 0.85),
        "planet": CuratedTagSpec("行星天体", category: .nightSky, weight: 1.15),
        "eclipse": CuratedTagSpec("日食月食", category: .nightSky, weight: 1.25),
        "fireworks": CuratedTagSpec("绚烂烟花", category: .nightSky, weight: 1.10),

        // --- 自然风景 ---
        "mountain": CuratedTagSpec("山川奇景", category: .nature, weight: 1.25),
        "mountainous_horizon": CuratedTagSpec("远山天际", category: .nature, weight: 1.30),
        "snowy_mountain": CuratedTagSpec("皑皑雪山", category: .nature, weight: 1.40),
        "volcano": CuratedTagSpec("火山奇观", category: .nature, weight: 1.25),
        "valley": CuratedTagSpec("幽谷山涧", category: .nature, weight: 1.20),
        "cliff": CuratedTagSpec("悬崖峭壁", category: .nature, weight: 1.15),
        "ocean": CuratedTagSpec("蔚蓝海洋", category: .nature, weight: 1.30),
        "sea": CuratedTagSpec("碧海波涛", category: .nature, weight: 1.25),
        "beach": CuratedTagSpec("阳光海滩", category: .nature, weight: 1.20),
        "shore": CuratedTagSpec("海岸潮汐", category: .nature, weight: 1.15),
        "island": CuratedTagSpec("海岛风光", category: .nature, weight: 1.20),
        "lake": CuratedTagSpec("澄澈湖泊", category: .nature, weight: 1.25),
        "river": CuratedTagSpec("溪流河川", category: .nature, weight: 1.15),
        "waterfall": CuratedTagSpec("飞瀑流泉", category: .nature, weight: 1.35),
        "pond": CuratedTagSpec("荷塘池畔", category: .nature, weight: 1.00),
        "underwater": CuratedTagSpec("深海秘境", category: .nature, weight: 1.20),
        "sunset": CuratedTagSpec("日落晚霞", category: .nature, weight: 1.25),
        "sunrise": CuratedTagSpec("破晓日出", category: .nature, weight: 1.25),
        "twilight": CuratedTagSpec("暮色黄昏", category: .nature, weight: 1.10),
        "cumulonimbus_cloud": CuratedTagSpec("壮阔积雨云", category: .nature, weight: 1.35),
        "cloudy_sky": CuratedTagSpec("流云天际", category: .nature, weight: 1.05),
        "blue_sky": CuratedTagSpec("晴空万里", category: .nature, weight: 0.95),
        "cloud": CuratedTagSpec("云海浮云", category: .nature, weight: 0.80),
        "horizon": CuratedTagSpec("辽阔地平线", category: .nature, weight: 1.15),
        "rainbow": CuratedTagSpec("雨后彩虹", category: .nature, weight: 1.05),
        "rain": CuratedTagSpec("雨景氛围", category: .nature, weight: 0.85),
        "snow": CuratedTagSpec("冬日雪景", category: .nature, weight: 1.05),
        "snowing": CuratedTagSpec("落雪纷飞", category: .nature, weight: 1.00),
        "desert": CuratedTagSpec("大漠沙海", category: .nature, weight: 1.25),
        "field": CuratedTagSpec("旷野田园", category: .nature, weight: 1.15),
        "grassland": CuratedTagSpec("青青草原", category: .nature, weight: 1.20),
        "meadow": CuratedTagSpec("花海草甸", category: .nature, weight: 1.20),
        "rice_paddy": CuratedTagSpec("水田乡野", category: .nature, weight: 1.20),
        "reflection": CuratedTagSpec("镜面倒影", category: .nature, weight: 0.75),

        // --- 城市建筑与人文空间 ---
        "cityscape": CuratedTagSpec("城市天际线", category: .architecture, weight: 1.45),
        "city": CuratedTagSpec("都市风光", category: .architecture, weight: 1.30),
        "city_lights": CuratedTagSpec("都市华灯", category: .architecture, weight: 1.25),
        "skyscraper": CuratedTagSpec("摩天大楼", category: .architecture, weight: 1.40),
        "architecture": CuratedTagSpec("建筑美学", category: .architecture, weight: 1.40),
        "east_asian_architecture": CuratedTagSpec("东方古建", category: .architecture, weight: 1.35),
        "building": CuratedTagSpec("楼宇建筑", category: .architecture, weight: 1.15),
        "castle": CuratedTagSpec("奇幻古堡", category: .architecture, weight: 1.30),
        "palace": CuratedTagSpec("恢弘宫殿", category: .architecture, weight: 1.30),
        "ruins": CuratedTagSpec("废墟遗迹", category: .architecture, weight: 1.20),
        "tower": CuratedTagSpec("高塔地标", category: .architecture, weight: 1.15),
        "clock_tower": CuratedTagSpec("古典钟楼", category: .architecture, weight: 1.25),
        "lighthouse": CuratedTagSpec("海岸灯塔", category: .architecture, weight: 1.15),
        "windmill": CuratedTagSpec("风车景观", category: .architecture, weight: 1.10),
        "bridge": CuratedTagSpec("桥梁景观", category: .architecture, weight: 1.15),
        "street": CuratedTagSpec("街头巷尾", category: .architecture, weight: 1.25),
        "alley": CuratedTagSpec("静谧小巷", category: .architecture, weight: 1.25),
        "crosswalk": CuratedTagSpec("街口斑马线", category: .architecture, weight: 1.10),
        "train_station": CuratedTagSpec("铁道车站", category: .architecture, weight: 1.25),
        "railroad_tracks": CuratedTagSpec("铁道风景", category: .architecture, weight: 1.15),
        "train_interior": CuratedTagSpec("电车车厢", category: .architecture, weight: 1.10),
        "torii": CuratedTagSpec("神社鸟居", category: .architecture, weight: 1.25),
        "shrine": CuratedTagSpec("古风神社", category: .architecture, weight: 1.25),
        "temple": CuratedTagSpec("古刹寺院", category: .architecture, weight: 1.25),
        "church": CuratedTagSpec("教堂穹顶", category: .architecture, weight: 1.25),
        "cathedral": CuratedTagSpec("哥特大教堂", category: .architecture, weight: 1.35),
        "stained_glass": CuratedTagSpec("彩绘玻璃", category: .architecture, weight: 0.90),
        "classroom": CuratedTagSpec("校园教室", category: .architecture, weight: 1.15),
        "library": CuratedTagSpec("静谧图书馆", category: .architecture, weight: 1.15),
        "bookshelf": CuratedTagSpec("书架书房", category: nil, weight: 0.55),
        "cafe": CuratedTagSpec("街角咖啡馆", category: .architecture, weight: 1.15),
        "bar_(place)": CuratedTagSpec("深夜酒馆", category: .architecture, weight: 1.15),
        "shop": CuratedTagSpec("特色店铺", category: .architecture, weight: 1.05),
        "japanese_room": CuratedTagSpec("和风居室", category: nil, weight: 0.65),
        "bedroom": CuratedTagSpec("温馨卧室", category: nil, weight: 0.35),
        "living_room": CuratedTagSpec("日常居室", category: nil, weight: 0.40),

        // --- 动物植物（萌宠生灵 & 花卉森林） ---
        "animal_focus": CuratedTagSpec("萌宠主体", category: .floraFauna, weight: 1.80),
        "shiba_inu": CuratedTagSpec("柴犬", category: .floraFauna, weight: 1.75),
        "dog": CuratedTagSpec("汪星人", category: .floraFauna, weight: 1.55),
        "puppy": CuratedTagSpec("幼犬", category: .floraFauna, weight: 1.55),
        "cat": CuratedTagSpec("喵星人", category: .floraFauna, weight: 1.50),
        "black_cat": CuratedTagSpec("黑猫", category: .floraFauna, weight: 1.35),
        "white_cat": CuratedTagSpec("白猫", category: .floraFauna, weight: 1.35),
        "calico_cat": CuratedTagSpec("三花猫", category: .floraFauna, weight: 1.40),
        "kitten": CuratedTagSpec("幼猫", category: .floraFauna, weight: 1.50),
        "fox": CuratedTagSpec("灵狐", category: .floraFauna, weight: 1.40),
        "wolf": CuratedTagSpec("苍狼", category: .floraFauna, weight: 1.40),
        "rabbit": CuratedTagSpec("萌兔", category: .floraFauna, weight: 1.35),
        "bird": CuratedTagSpec("飞鸟灵禽", category: .floraFauna, weight: 1.25),
        "crow": CuratedTagSpec("渡鸦", category: .floraFauna, weight: 1.10),
        "owl": CuratedTagSpec("猫头鹰", category: .floraFauna, weight: 1.35),
        "dove": CuratedTagSpec("白鸽", category: .floraFauna, weight: 1.20),
        "swan": CuratedTagSpec("天鹅", category: .floraFauna, weight: 1.35),
        "penguin": CuratedTagSpec("企鹅", category: .floraFauna, weight: 1.40),
        "whale": CuratedTagSpec("深海巨鲸", category: .floraFauna, weight: 1.40),
        "dolphin": CuratedTagSpec("海豚", category: .floraFauna, weight: 1.35),
        "jellyfish": CuratedTagSpec("梦幻水母", category: .floraFauna, weight: 1.35),
        "goldfish": CuratedTagSpec("金鱼", category: .floraFauna, weight: 1.25),
        "fish": CuratedTagSpec("游鱼", category: .floraFauna, weight: 1.10),
        "butterfly": CuratedTagSpec("彩蝶", category: .floraFauna, weight: 0.95),
        "deer": CuratedTagSpec("林间小鹿", category: .floraFauna, weight: 1.40),
        "horse": CuratedTagSpec("骏马", category: .floraFauna, weight: 1.35),
        "bear": CuratedTagSpec("熊", category: .floraFauna, weight: 1.30),
        "panda": CuratedTagSpec("大熊猫", category: .floraFauna, weight: 1.50),
        "tiger": CuratedTagSpec("猛虎", category: .floraFauna, weight: 1.45),
        "lion": CuratedTagSpec("雄狮", category: .floraFauna, weight: 1.45),
        "squirrel": CuratedTagSpec("松鼠", category: .floraFauna, weight: 1.35),
        "hamster": CuratedTagSpec("仓鼠", category: .floraFauna, weight: 1.40),
        "dragon": CuratedTagSpec("奇幻巨龙", category: .floraFauna, weight: 1.20),
        "cherry_blossoms": CuratedTagSpec("樱花烂漫", category: .floraFauna, weight: 1.15),
        "autumn_leaves": CuratedTagSpec("红叶秋景", category: .floraFauna, weight: 1.15),
        "maple_leaf": CuratedTagSpec("枫叶", category: .floraFauna, weight: 1.00),
        "flower_field": CuratedTagSpec("绚丽花海", category: .floraFauna, weight: 1.30),
        "flower": CuratedTagSpec("花卉植物", category: .floraFauna, weight: 0.95),
        "rose": CuratedTagSpec("玫瑰", category: .floraFauna, weight: 1.00),
        "sunflower": CuratedTagSpec("向日葵", category: .floraFauna, weight: 1.15),
        "lotus": CuratedTagSpec("清荷莲花", category: .floraFauna, weight: 1.15),
        "hydrangea": CuratedTagSpec("绣球花", category: .floraFauna, weight: 1.15),
        "lily_(flower)": CuratedTagSpec("百合花", category: .floraFauna, weight: 1.05),
        "spider_lily": CuratedTagSpec("彼岸花", category: .floraFauna, weight: 1.15),
        "forest": CuratedTagSpec("静谧森林", category: .floraFauna, weight: 1.20),
        "bamboo_forest": CuratedTagSpec("翠竹幽林", category: .floraFauna, weight: 1.30),
        "bamboo": CuratedTagSpec("翠竹", category: .floraFauna, weight: 1.05),
        "potted_plant": CuratedTagSpec("绿植盆栽", category: .floraFauna, weight: 0.75),

        // --- 科幻赛博 ---
        "cyberpunk": CuratedTagSpec("赛博朋克", category: .sciFi, weight: 1.65),
        "science_fiction": CuratedTagSpec("科幻未来", category: .sciFi, weight: 1.50),
        "mecha": CuratedTagSpec("重装机甲", category: .sciFi, weight: 1.60),
        "robot": CuratedTagSpec("机械智造", category: .sciFi, weight: 1.45),
        "android": CuratedTagSpec("仿生机械", category: .sciFi, weight: 1.25),
        "cyborg": CuratedTagSpec("义体改造", category: .sciFi, weight: 1.35),
        "spacecraft": CuratedTagSpec("星际飞船", category: .sciFi, weight: 1.55),
        "space_station": CuratedTagSpec("太空站", category: .sciFi, weight: 1.55),
        "astronaut": CuratedTagSpec("宇航员", category: .sciFi, weight: 1.45),
        "space": CuratedTagSpec("深空宇宙", category: .sciFi, weight: 1.25),
        "neon_lights": CuratedTagSpec("霓虹光影", category: .sciFi, weight: 1.30),
        "neon_trim": CuratedTagSpec("霓虹机能", category: .sciFi, weight: 1.10),
        "hologram": CuratedTagSpec("全息投影", category: .sciFi, weight: 1.25),
        "steampunk": CuratedTagSpec("蒸汽朋克", category: .sciFi, weight: 1.40),
        "post-apocalyptic": CuratedTagSpec("末世废土", category: .sciFi, weight: 1.35),

        // --- 极简抽象与特殊艺术媒介 ---
        "minimalism": CuratedTagSpec("极简主义", category: .minimalist, weight: 1.55),
        "abstract": CuratedTagSpec("抽象艺术", category: .minimalist, weight: 1.40),
        "flat_color": CuratedTagSpec("扁平色块", category: .minimalist, weight: 0.90),
        "silhouette": CuratedTagSpec("光影剪影", category: .minimalist, weight: 0.95),
        "pixel_art": CuratedTagSpec("像素艺术", category: nil, weight: 0.85),
        "watercolor_(medium)": CuratedTagSpec("水彩手绘", category: nil, weight: 0.85),
        "oil_painting_(medium)": CuratedTagSpec("厚涂油画", category: nil, weight: 0.85),
        "ink_(medium)": CuratedTagSpec("水墨意境", category: nil, weight: 0.95),
        "monochrome": CuratedTagSpec("黑白单色", category: nil, weight: 0.70),
        "chibi": CuratedTagSpec("Q版萌系", category: .anime, weight: 0.95),

        // --- 二次元角色干净高辨识度审美特征（仅作为检索辅助标签，不带任何低俗部位词） ---
        "white_hair": CuratedTagSpec("白发"),
        "silver_hair": CuratedTagSpec("银发"),
        "black_hair": CuratedTagSpec("黑发"),
        "blonde_hair": CuratedTagSpec("金发"),
        "pink_hair": CuratedTagSpec("粉发"),
        "blue_hair": CuratedTagSpec("蓝发"),
        "purple_hair": CuratedTagSpec("紫发"),
        "red_hair": CuratedTagSpec("红发"),
        "green_hair": CuratedTagSpec("绿发"),
        "multicolored_hair": CuratedTagSpec("挑染渐变发"),
        "twintails": CuratedTagSpec("双马尾"),
        "ponytail": CuratedTagSpec("高马尾"),
        "braid": CuratedTagSpec("麻花辫"),
        "hime_cut": CuratedTagSpec("公主切"),
        "ahoge": CuratedTagSpec("呆毛"),
        "heterochromia": CuratedTagSpec("异色瞳"),
        "red_eyes": CuratedTagSpec("赤瞳"),
        "blue_eyes": CuratedTagSpec("碧瞳"),
        "golden_eyes": CuratedTagSpec("金瞳"),
        "cat_ears": CuratedTagSpec("猫耳"),
        "fox_ears": CuratedTagSpec("狐耳"),
        "rabbit_ears": CuratedTagSpec("兔耳"),
        "wolf_ears": CuratedTagSpec("狼耳"),
        "dog_ears": CuratedTagSpec("犬耳"),
        "animal_ears": CuratedTagSpec("兽耳"),
        "pointy_ears": CuratedTagSpec("精灵耳"),
        "horns": CuratedTagSpec("龙角/恶魔角"),
        "halo": CuratedTagSpec("天使光环"),
        "wings": CuratedTagSpec("羽翼翅膀"),
        "angel_wings": CuratedTagSpec("天使羽翼"),
        "demon_wings": CuratedTagSpec("恶魔之翼"),
        "butterfly_wings": CuratedTagSpec("蝶翼"),
        "glasses": CuratedTagSpec("眼镜"),
        "headphones": CuratedTagSpec("头戴耳机"),
        "kimono": CuratedTagSpec("和服"),
        "yukata": CuratedTagSpec("夏日浴衣"),
        "miko": CuratedTagSpec("巫女服"),
        "chinese_clothes": CuratedTagSpec("中华古风"),
        "hanfu": CuratedTagSpec("汉服古韵"),
        "china_dress": CuratedTagSpec("旗袍"),
        "school_uniform": CuratedTagSpec("校园制服"),
        "serafuku": CuratedTagSpec("水手服"),
        "maid": CuratedTagSpec("女仆装"),
        "gothic_lolita": CuratedTagSpec("哥特萝莉"),
        "wedding_dress": CuratedTagSpec("纯白婚纱"),
        "armor": CuratedTagSpec("骑士铠甲"),
        "hoodie": CuratedTagSpec("休闲卫衣"),
        "witch_hat": CuratedTagSpec("魔女帽"),
        "beret": CuratedTagSpec("贝雷帽"),
        "umbrella": CuratedTagSpec("执伞"),
        "oil-paper_umbrella": CuratedTagSpec("油纸伞"),
        "sword": CuratedTagSpec("刀剑"),
        "katana": CuratedTagSpec("日本刀"),
        "bow_(weapon)": CuratedTagSpec("弓箭"),
        "guitar": CuratedTagSpec("吉他"),
        "violin": CuratedTagSpec("小提琴"),
        "piano": CuratedTagSpec("钢琴"),
        "magic_circle": CuratedTagSpec("奇幻魔法阵"),
        "fantasy": CuratedTagSpec("奇幻冒险")
    ]

    // MARK: - 3. 原站标签 / 文件夹标签 / 手动标签的多维语义信号提取

    public static func evaluateExternalTagSignals(
        _ rawTags: [String],
        sourcePlatform: WallpaperSourcePlatform
    ) -> ExternalTagSignals {
        var sig = ExternalTagSignals()
        if sourcePlatform == .pixiv || sourcePlatform == .konachan {
            sig.hasExplicitAnimeMedium = true
        }

        for raw in rawTags {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            let snake = lower.replacingOccurrences(of: " ", with: "_")

            // 检查是否直接命中已知二次元游戏/番剧作品 IP 名
            if let zhCop = AnimeTagCompressedLexicon.copyrights[snake], snake != "original" {
                if !sig.detectedCopyrights.contains(zhCop) {
                    sig.detectedCopyrights.append(zhCop)
                }
                sig.hasExplicitAnimeMedium = true
            }

            // 检查是否直接命中已知二次元角色名（排除与通用词/作品词同名的短词）
            if curatedGeneralTags[snake] == nil,
               AnimeTagCompressedLexicon.copyrights[snake] == nil,
               let zhChar = AnimeTagCompressedLexicon.characters[snake] ?? characterTranslations[snake] {
                if !sig.detectedCharacters.contains(zhChar) {
                    sig.detectedCharacters.append(zhChar)
                }
                sig.hasExplicitCharacterOrGirl = true
                sig.hasExplicitAnimeMedium = true
            }

            // 检查精选词表
            if let spec = curatedGeneralTags[snake], let cat = spec.category {
                sig.categoryScores[cat, default: 0] += 0.55 * spec.weight
            }

            // 明确无人风景/纯背景提示词（Pixiv / Wallhaven 高频词）
            if snake == "no_humans" || snake == "scenery" || lower == "背景" || lower == "风景" || lower == "風景" {
                sig.hasExplicitNoHumans = true
            }

            // 明确二次元角色/美少女提示词
            if snake == "1girl" || snake == "1boy" || snake == "2girls" || snake == "multiple_girls" ||
               lower.contains("女の子") || lower.contains("少女") || lower.contains("女孩") ||
               lower.contains("角色") || lower.contains("character") || lower.contains("waifu") ||
               lower.contains("genshin") || lower.contains("原神") || lower.contains("星穹铁道") ||
               lower.contains("蔚蓝档案") || lower.contains("blue_archive") || lower.contains("blue archive") ||
               lower.contains("明日方舟") || lower.contains("arknights") || lower.contains("fate") ||
               lower.contains("东方") || lower.contains("touhou") || lower.contains("vocaloid") || lower.contains("初音") {
                sig.hasExplicitCharacterOrGirl = true
                sig.hasExplicitAnimeMedium = true
            }

            // 明确摄影实拍提示词
            if snake == "photo_(medium)" || snake == "real_life" || lower.contains("photography") || lower == "摄影" || lower == "实拍" {
                sig.hasExplicitPhotoReal = true
            }

            // 明确二次元媒介提示词
            if lower.contains("anime") || lower.contains("插画") || lower.contains("二次元") || lower.contains("illustration") || lower.contains("manga") {
                sig.hasExplicitAnimeMedium = true
            }

            // 中文与英文题材关键词加权
            if lower.contains("星空") || lower.contains("银河") || lower.contains("极光") || lower.contains("夜空") ||
               snake == "starry_sky" || snake == "night_sky" || snake == "aurora" || snake == "milky_way" || snake == "galaxy" {
                sig.categoryScores[.nightSky, default: 0] += 0.75
            }
            if lower.contains("赛博") || lower.contains("科幻") || lower.contains("机甲") ||
               snake == "cyberpunk" || snake == "mecha" || snake == "sci-fi" || snake == "science_fiction" {
                sig.categoryScores[.sciFi, default: 0] += 0.75
            }
            if lower.contains("柴犬") || lower.contains("狗") || lower.contains("猫") || lower.contains("宠物") || lower.contains("动物") ||
               snake == "dog" || snake == "shiba_inu" || snake == "cat" || snake == "animal" || snake == "wildlife" {
                sig.categoryScores[.floraFauna, default: 0] += 0.75
            }
            if lower.contains("建筑") || lower.contains("街景") || lower.contains("城市") || lower.contains("教室") ||
               lower.contains("神社") || lower.contains("古堡") || lower.contains("房间") || lower.contains("居酒屋") ||
               snake == "cityscape" || snake == "architecture" || snake == "townscape" || snake == "classroom" || snake == "street" {
                sig.categoryScores[.architecture, default: 0] += 0.65
            }
            if lower.contains("山") || lower.contains("海") || lower.contains("湖") || lower.contains("日落") ||
               lower.contains("晚霞") || lower.contains("云海") || lower.contains("自然") || lower.contains("风景") ||
               snake == "landscape" || snake == "mountain" || snake == "ocean" || snake == "sunset" || snake == "nature" {
                sig.categoryScores[.nature, default: 0] += 0.65
            }
            if lower.contains("极简") || lower.contains("抽象") || snake == "minimalism" || snake == "minimalist" || snake == "abstract" {
                sig.categoryScores[.minimalist, default: 0] += 0.75
            }
        }

        return sig
    }

    // MARK: - 4. 权威二次元角色中英对照词表（覆盖 2,300+ 核心角色）

    public static let characterTranslations: [String: String] = [
        "2b_(nier:automata)": "2B (尼尔)",
        "9a-91_(girls'_frontline)": "9A-91",
        "9s_(nier:automata)": "9S (尼尔)",
        "a2_(nier:automata)": "A2 (尼尔)",
        "abe_nana": "安部菜菜",
        "abigail_williams_(fate)": "阿比盖尔·威廉姆斯",
        "abigail_williams_(swimsuit_foreigner)_(fate)": "阿比盖尔·威廉姆斯",
        "abigail_williams_(swimsuit_foreigner)_(third_ascension)_(fate)": "阿比盖尔·威廉姆斯",
        "abigail_williams_(third_ascension)_(fate)": "阿比盖尔·威廉姆斯",
        "abigail_williams_(traveling_outfit)_(fate)": "阿比盖尔·威廉姆斯",
        "absol": "阿勃梭鲁",
        "abukuma_(kancolle)": "阿武隈(貃)",
        "accelerator_(toaru_majutsu_no_index)": "一方通行",
        "acerola_(pokemon)": "阿塞萝拉",
        "achilles_(fate)": "阿喀琉斯",
        "admiral_(kancolle)": "提督 (舰C)",
        "admiral_graf_spee_(azur_lane)": "斯佩伯爵海军上将",
        "admire_vega_(umamusume)": "爱慕织姬",
        "ado_(utaite)": "Ado",
        "aegir_(azur_lane)": "埃吉尔",
        "aegis_(persona)": "埃癸斯",
        "aerith_gainsborough": "艾瑞丝·盖恩斯巴勒",
        "aether_(genshin_impact)": "空 (原神)",
        "african_wild_dog_(kemono_friends)": "非洲野犬",
        "agano_(kancolle)": "阿贺野(豼)",
        "agatsuma_zenitsu": "我妻善逸",
        "agnes_digital_(umamusume)": "爱丽数码",
        "agnes_tachyon_(umamusume)": "爱丽速子",
        "ahri_(league_of_legends)": "阿狸（九尾妖狐）",
        "ai_hoshino": "星野爱",
        "aiba_yumi": "相叶夕美",
        "air_groove_(umamusume)": "气槽",
        "air_shakur_(umamusume)": "空中神宫",
        "aisaka_taiga": "逢坂大河",
        "aisha_landar": "爱莎",
        "ak-12_(girls'_frontline)": "AK-12 | 露契娅 | 克莱妲",
        "akaboshi_koume": "赤星小梅",
        "akagi_(azur_lane)": "赤城",
        "akagi_(kancolle)": "赤城",
        "akagi_miria": "赤城米莉亚",
        "akai_haato": "赤井心",
        "akai_haato_(1st_costume)": "赤井心",
        "akali": "阿卡丽（离群之刺）",
        "akamatsu_kaede": "赤松枫",
        "akane_(blue_archive)": "室笠茜",
        "akane_(bunny)_(blue_archive)": "室笠茜",
        "akari_(pokemon)": "小照",
        "akashi_(azur_lane)": "明石",
        "akashi_(kancolle)": "明石",
        "akatsuki_(kancolle)": "晓(枫)",
        "akatsuki_kirika": "晓切歌",
        "akaza_akari": "赤座灯里",
        "akebono_(kancolle)": "曙",
        "akemi_homura": "晓美焰",
        "aki_(girls_und_panzer)": "阿基",
        "aki_minoriko": "秋穰子",
        "aki_rosenthal": "亚绮·罗森塔尔",
        "aki_shizuha": "秋静叶",
        "akigumo_(kancolle)": "秋云",
        "akita_neru": "亚北音留",
        "akitsu_maru_(kancolle)": "秋津丸",
        "akitsushima_(kancolle)": "秋津洲",
        "akiyama_mio": "秋山澪",
        "akiyama_mizuki": "晓山瑞希",
        "akiyama_yukari": "秋山优花里",
        "akizuki_(kancolle)": "秋月",
        "akizuki_ritsuko": "秋月律子",
        "akizuki_ryo": "秋月凉",
        "ako_(blue_archive)": "天雨亚子",
        "albedo_(genshin_impact)": "雅儿贝德 | 阿贝多",
        "albedo_(overlord)": "雅儿贝德 | 阿贝多",
        "alear_(female)_(fire_emblem)": "琉尔",
        "alear_(fire_emblem)": "琉尔",
        "alena_(dq4)": "安莉娜",
        "alhaitham_(genshin_impact)": "艾尔海森",
        "alice_(alice_in_wonderland)": "爱丽丝",
        "alice_cartelet": "爱丽丝·卡塔雷特",
        "alice_margatroid": "爱丽丝·玛格特洛依德",
        "alice_margatroid_(pc-98)": "爱丽丝·玛格特洛依德",
        "alice_zuberg": "爱丽丝·滋贝鲁库",
        "alina_gray": "阿莉娜·格雷",
        "alisa_ilinichina_amiella": "亚莉莎·伊莉妮提娜·阿米耶拉",
        "allister_(pokemon)": "欧尼奥",
        "alpaca_suri_(kemono_friends)": "苏利羊驼",
        "altera_(fate)": "阿蒂拉",
        "amagi_(azur_lane)": "天城 | 鳐",
        "amagi_(kancolle)": "天城 | 鳐",
        "amagi_yukiko": "天城雪子",
        "amami_haruka": "天海春香",
        "amamiya_kokoro": "天宫心",
        "amamiya_ren": "小丑",
        "amane_kanata": "天音彼方",
        "amane_kanata_(1st_costume)": "天音彼方",
        "amane_kanata_(work)": "天音彼方",
        "amano_hina": "天野阳菜",
        "amatsukaze_(kancolle)": "天津风",
        "amber_(genshin_impact)": "安柏",
        "ame-chan_(needy_girl_overdose)": "糖糖",
        "amiya_(arknights)": "阿米娅",
        "amy_rose": "艾咪·罗斯",
        "an-94_(girls'_frontline)": "AN-94 | 埃芙 | 安提娅",
        "anastasia_(fate)": "安娜斯塔西娅",
        "anastasia_(idolmaster)": "安娜斯塔西娅",
        "anchovy_(girls_und_panzer)": "安斋千代美",
        "andira_(granblue_fantasy)": "安琪拉",
        "andou_(girls_und_panzer)": "安藤丽奈",
        "android_18": "人造人18号",
        "android_21": "人造人21号",
        "anegasaki_nene": "姐崎宁宁",
        "ange_katrina": "安洁·卡特莉娜",
        "angel_(kof)": "安吉尔",
        "angel_devil_(chainsaw_man)": "天使恶魔",
        "angela_(project_moon)": "安吉拉 | 安琪拉",
        "angela_balzac": "安吉拉·巴尔扎克",
        "angelina_(arknights)": "安洁莉娜",
        "anila_(granblue_fantasy)": "阿妮拉",
        "anis_(nikke)": "阿妮斯",
        "anjou_naruko": "安城鸣子",
        "anna_(frozen)": "安娜",
        "annette_fantine_dominic": "雅妮特·方提努·多米尼克",
        "annie_leonhart": "阿尼·利昂纳德",
        "anya_(spy_x_family)": "阿尼亚·福杰",
        "aoba_(kancolle)": "青叶(犹)",
        "aoba_moca": "青叶摩卡",
        "aoyagi_touya": "青柳冬弥",
        "aozaki_aoko": "苍崎青子",
        "apollo_justice": "王泥喜法介",
        "aqua_(konosuba)": "阿库娅",
        "aquila_(kancolle)": "天鹰",
        "ara_haan": "韩艾拉",
        "aragaki_ayase": "新垣绫濑",
        "araragi_karen": "阿良良木火怜",
        "araragi_koyomi": "阿良良木历",
        "araragi_tsukihi": "阿良良木月火",
        "arare_(kancolle)": "霰",
        "arashi_(kancolle)": "岚",
        "arashio_(kancolle)": "荒潮(栘)",
        "arataki_itto": "荒泷一斗",
        "archer_(fate)": "Archer",
        "arcueid_brunestud": "爱尔奎特·布伦史塔德",
        "arezu_(pokemon)": "火夏",
        "arima_kana": "有马加奈",
        "aris_(blue_archive)": "天童爱丽丝",
        "arisugawa_natsuha": "有栖川夏叶",
        "arjuna_(fate)": "阿周那",
        "ark_royal_(kancolle)": "皇家方舟",
        "arle_nadja": "阿露露",
        "arlecchino_(genshin_impact)": "阿蕾奇诺",
        "armin_arlert": "阿明·阿诺德",
        "arona_(blue_archive)": "阿罗娜",
        "arthur_pendragon_(fate)": "亚瑟·潘德拉贡",
        "artoria_caster_(fate)": "阿尔托莉雅·卡斯特",
        "artoria_caster_(second_ascension)_(fate)": "阿尔托莉雅·卡斯特",
        "artoria_pendragon_(alter_swimsuit_rider)_(fate)": "阿尔托莉雅·潘德拉贡",
        "artoria_pendragon_(alter_swimsuit_rider)_(second_ascension)_(fate)": "阿尔托莉雅·潘德拉贡",
        "artoria_pendragon_(fate)": "阿尔托莉雅",
        "artoria_pendragon_(lancer)_(fate)": "阿尔托莉雅 (枪)",
        "artoria_pendragon_(lancer_alter)_(fate)": "阿尔托莉雅·潘德拉贡·Alter",
        "artoria_pendragon_(swimsuit_ruler)_(fate)": "阿尔托莉雅·潘德拉贡",
        "aru_(blue_archive)": "陆八魔阿露",
        "asagumo_(kancolle)": "朝云",
        "asahina_aoi": "朝日奈葵",
        "asahina_mafuyu": "朝比奈真冬",
        "asahina_mikuru": "朝比奈实玖瑠",
        "asaka_karin": "朝香果林",
        "asakaze_(kancolle)": "朝风",
        "asakura_ryouko": "朝仓凉子",
        "asakura_toru": "浅仓透",
        "asashimo_(kancolle)": "朝霜",
        "asashio_(kancolle)": "朝潮(棹)",
        "asashio_kai_ni_(kancolle)": "朝潮(棹)改二",
        "ash_ketchum": "小智",
        "ashido_mina": "芦户三奈",
        "ashigara_(kancolle)": "足柄(狳)",
        "ashiya_douman_(fate)": "芦屋道满",
        "asirpa": "阿席莉帕",
        "assam_(girls_und_panzer)": "阿萨姆",
        "assassin_(fate/zero)": "Assassin",
        "astolfo_(fate)": "阿斯托尔福",
        "astolfo_(saber)_(fate)": "阿斯托尔福",
        "astolfo_(sailor_paladin)_(fate)": "阿斯托尔福",
        "aston_machan_(umamusume)": "真弓快车",
        "asui_tsuyu": "蛙吹梅雨",
        "asuka_(senran_kagura)": "飞鸟",
        "asuna_(blue_archive)": "一之濑明日奈",
        "asuna_(bunny)_(blue_archive)": "一之濑明日奈",
        "asuna_(sao)": "亚丝娜",
        "atago_(azur_lane)": "爱宕(犬)",
        "atago_(kancolle)": "爱宕(犬)",
        "atago_(stunning_speedster)_(azur_lane)": "爱宕(犬)",
        "atalanta_(fate)": "阿塔兰忒",
        "atlanta_(kancolle)": "亚特兰大",
        "atsuko_(blue_archive)": "秤亚津子",
        "aurora_(arknights)": "极光 | 奥萝拉",
        "ayanami_(azur_lane)": "绫波(柚)",
        "ayanami_(kancolle)": "绫波(柚)",
        "ayanami_rei": "绫波丽",
        "ayane_(doa)": "绫音",
        "ayase_eli": "绚濑绘里",
        "ayatsuji_tsukasa": "绚辻词",
        "azki_(hololive)": "AZKi",
        "azura_(fire_emblem)": "阿库娅",
        "azusa_(blue_archive)": "白洲梓",
        "bagpipe_(arknights)": "风笛",
        "baiken": "梅喧",
        "bakugou_katsuki": "爆豪胜己",
        "baltimore_(azur_lane)": "巴尔的摩",
        "baobhan_sith_(fate)": "芭万·希",
        "baobhan_sith_(first_ascension)_(fate)": "芭万·希",
        "barbara_(genshin_impact)": "芭芭菈",
        "barghest_(fate)": "巴格斯特",
        "barry_(pokemon)": "真珠 | 珍珠号",
        "bartz_klauser": "巴兹·克劳萨",
        "bayonetta": "贝优妮塔",
        "bazett_fraga_mcremitz": "巴洁特·法迦·克米兹",
        "bb_(fate)": "BB",
        "bb_(fate/extra)": "BB",
        "bb_(swimsuit_mooncancer)_(fate)": "BB",
        "bb_(swimsuit_mooncancer)_(second_ascension)_(fate)": "BB",
        "bb_(swimsuit_mooncancer)_(third_ascension)_(fate)": "BB",
        "bea_(pokemon)": "彩豆",
        "beatrice_(re:zero)": "碧翠丝 | 贝阿朵莉切",
        "beatrice_(umineko)": "碧翠丝 | 贝阿朵莉切",
        "beatrix_(granblue_fantasy)": "贝阿朵丽丝",
        "beidou_(genshin_impact)": "北斗",
        "belfast_(azur_lane)": "贝尔法斯特",
        "belle_(zenless_zone_zero)": "铃 (绝区零)",
        "bernadetta_von_varley": "贝尔娜提塔·冯·瓦立",
        "berserker_(fate/zero)": "Berserker",
        "bianca_(dq5)": "比安卡",
        "bianca_(pokemon)": "比安卡",
        "bismarck_(azur_lane)": "俾斯麦",
        "bismarck_(kancolle)": "俾斯麦",
        "biwa_hayahide_(umamusume)": "琵琶晨光",
        "black_heart_(neptunia)": "圣黑之心",
        "black_rock_shooter_(character)": "黑岩射手",
        "black_swan_(honkai:_star_rail)": "黑天鹅",
        "blade_(honkai:_star_rail)": "布莱德 | 刃",
        "blake_belladonna": "布蕾克·贝拉多娜",
        "blanc_(neptunia)": "布兰 | 布兰儿",
        "blaze_(arknights)": "煌",
        "blaze_the_cat": "布蕾姿",
        "blemishine_(arknights)": "瑕光",
        "blue_poison_(arknights)": "蓝毒",
        "blue_poison_(shoal_beat)_(arknights)": "蓝毒",
        "boa_hancock": "波雅·汉库克",
        "boo_(mario)": "布布",
        "boo_tao_(genshin_impact)": "胡桃幽灵",
        "boudica_(fate)": "布狄卡",
        "bowser": "库巴",
        "bowsette": "库巴姬",
        "bradamante_(fate)": "布拉达曼特",
        "braixen": "长尾火狐",
        "bremerton_(azur_lane)": "布莱默顿",
        "bremerton_(scorching-hot_training)_(azur_lane)": "布莱默顿",
        "brendan_(pokemon)": "小悠",
        "bridget_(guilty_gear)": "布里奇特",
        "bronya_rand": "布洛妮娅·兰德",
        "bronya_zaychik": "布洛妮娅·扎伊切克",
        "bronya_zaychik_(silverwing:_n-ex)": "布洛妮娅·扎伊切克",
        "brown_bear_(kemono_friends)": "棕熊",
        "brynhildr_(fate)": "布伦希尔德",
        "bulbasaur": "妙蛙种子",
        "burnice_white": "柏妮思",
        "byleth_(female)_(fire_emblem)": "贝雷丝",
        "byleth_(fire_emblem)": "贝雷特",
        "byleth_(male)_(fire_emblem)": "贝雷特",
        "c.c.": "C.C.",
        "caelus_(honkai:_star_rail)": "穹 (星穹铁道)",
        "caenis_(fate)": "凯妮斯",
        "caesar_anthonio_zeppeli": "西撒·齐贝林",
        "cagliostro_(granblue_fantasy)": "卡莉奥斯特萝",
        "calem_(pokemon)": "卡鲁穆",
        "camellya_(wuthering_waves)": "椿 (鸣潮)",
        "camilla_(fire_emblem)": "卡米拉",
        "cammy_white": "嘉米·怀特",
        "caren_hortensia": "卡莲·奥尔黛西亚",
        "carlotta_(wuthering_waves)": "珂莱塔",
        "carmilla_(fate)": "卡米拉",
        "carmine_(pokemon)": "丹瑜",
        "carpaccio_(girls_und_panzer)": "卡尔帕乔",
        "cc_(code_geass)": "C.C.",
        "cecilia_alcott": "塞西莉娅·奥尔卡特",
        "celes_chere": "塞蕾丝·谢尔",
        "ceobe_(arknights)": "刻俄柏",
        "cerberus_(helltaker)": "地狱犬",
        "ceres_fauna": "塞莱希·法娜",
        "ch'en_(arknights)": "橙",
        "changli_(wuthering_waves)": "长离",
        "char_aznable": "夏亚·阿兹纳布",
        "charizard": "喷火龙",
        "charlotte_(madoka_magica)": "夏洛特 | 夏洛蒂",
        "charlotte_dunois": "夏洛特·德诺阿",
        "charlotte_e._yeager": "夏洛特·E·叶格",
        "chen": "橙",
        "cheria_barnes": "谢莉亚·巴恩斯",
        "cheshire_(azur_lane)": "柴郡",
        "cheval_grand_(umamusume)": "高尚骏逸",
        "chi-chi_(dragon_ball)": "琪琪",
        "chikuma_(kancolle)": "筑摩(狘)",
        "chisato_nishikigi": "锦木千束",
        "chitanda_eru": "千反田爱瑠",
        "chitose_(kancolle)": "千岁(鹂)",
        "chiyoda_(kancolle)": "千代田(鹃)",
        "chiyoda_momo": "千代田桃",
        "chloe_(princess_connect!)": "克洛伊 | 小春 | 库洛尔",
        "chloe_von_einzbern": "克洛伊·冯·爱因兹贝伦",
        "chocola_(nekopara)": "巧克力",
        "chongyun_(genshin_impact)": "重云",
        "choukai_(kancolle)": "鸟海",
        "chouzetsusaikawa_tenshi-chan": "超绝最可爱天使酱",
        "chris_redfield": "克里斯·雷德菲尔德",
        "chrom_(fire_emblem)": "库洛姆（火焰之纹章）",
        "chun-li": "春丽",
        "ciel_(tsukihime)": "希耶尔",
        "cinderace": "闪焰王牌",
        "cirno": "琪露诺",
        "clarisse_(granblue_fantasy)": "克拉莉丝",
        "claude_von_riegan": "库罗德·冯·里刚",
        "cleveland_(azur_lane)": "克利夫兰",
        "clorinde_(genshin_impact)": "克洛琳德",
        "cloud_strife": "克劳德·史特莱夫",
        "clownpiece": "克劳恩皮丝",
        "collei_(genshin_impact)": "柯莱",
        "colorado_(kancolle)": "科罗拉多",
        "commandant_teste_(kancolle)": "特斯特长官",
        "commander_(azur_lane)": "指挥官",
        "commander_(girls'_frontline)": "指挥官",
        "common_raccoon_(kemono_friends)": "浣熊",
        "conte_di_cavour_(kancolle)": "加富尔伯爵",
        "copano_rickey_(umamusume)": "小林历奇",
        "corrin_(fire_emblem)": "卡姆依",
        "crow_(la+_darknesss)": "克拉乌",
        "cu_chulainn_(fate)": "库·丘林",
        "cu_chulainn_(fate/stay_night)": "Lancer",
        "cure_beauty": "青木丽华 (美丽天使)",
        "cure_black": "美墨渚 (黑天使)",
        "cure_blossom": "花咲蕾 (花蕾天使)",
        "cure_happy": "星空美幸 (快乐天使)",
        "cure_heart": "相田爱 (爱心天使)",
        "cure_lovely": "爱乃惠 (可爱天使)",
        "cure_march": "绿川直 (旋风天使)",
        "cure_marine": "来海绘里香 (海洋天使)",
        "cure_melody": "北条响 (旋律天使)",
        "cure_moonlight": "月影百合 (月光天使)",
        "cure_peace": "黄濑弥生 (和平天使)",
        "cure_peach": "桃园爱（蜜桃天使）",
        "cure_rhythm": "南野奏 (节奏天使)",
        "cure_sky": "索拉·哈雷瓦塔尔（天空天使）",
        "cure_sunny": "日野茜 (晴朗天使)",
        "cure_sunshine": "明堂院树 (阳光天使)",
        "cure_sword": "剑崎真琴 (圣剑天使)",
        "cure_white": "雪城穗乃香 (白天使)",
        "curren_chan_(umamusume)": "真机伶",
        "cutlass_(girls_und_panzer)": "卡特拉斯",
        "cyno_(genshin_impact)": "赛诺",
        "cynthia_(pokemon)": "竹兰 | 辛西娅",
        "d.va_(overwatch)": "D.VA",
        "daidouji_tomoyo": "大道寺知世",
        "daitaku_helios_(umamusume)": "大拓太阳神",
        "daiwa_scarlet_(umamusume)": "大和赤骥",
        "daiyousei": "大妖精",
        "damian_desmond": "达米安·德斯蒙",
        "dan_heng_(honkai:_star_rail)": "丹恒",
        "dan_heng_(imbibitor_lunae)_(honkai:_star_rail)": "丹恒",
        "dante_(devil_may_cry)": "但丁",
        "danua": "达奴娅",
        "darjeeling_(girls_und_panzer)": "大吉岭",
        "dark_magician_girl": "黑魔导女孩",
        "darkness_(konosuba)": "达克妮斯",
        "dawn_(pokemon)": "小光",
        "dehya_(genshin_impact)": "迪希雅",
        "denji_(chainsaw_man)": "电次",
        "dhole_(kemono_friends)": "豺",
        "diana_cavendish": "戴安娜·卡文迪什",
        "diarmuid_ua_duibhne_(lancer)_(fate)": "迪尔姆德·奥迪那",
        "dido_(azur_lane)": "黛朵",
        "diluc_(genshin_impact)": "迪卢克·莱艮芬德",
        "dimitri_alexandre_blaiddyd": "帝弥托利·亚历山大·布雷达德",
        "dio_brando": "迪奥·布兰度",
        "diona_(genshin_impact)": "迪奥娜",
        "ditto": "百变怪",
        "dizzy_(guilty_gear)": "蒂姬",
        "djeeta_(granblue_fantasy)": "姬塔",
        "doctor_(arknights)": "博士 (明日方舟)",
        "don_quixote_(project_moon)": "堂吉诃德",
        "doodle_sensei_(blue_archive)": "老师 (蔚蓝档案)",
        "doremy_sweet": "哆来咪·苏伊特",
        "dorothea_arnault": "多洛缇雅·雅尔诺尔德",
        "douki-chan_(douki-chan)": "同期",
        "dusk_(arknights)": "夕",
        "echidna_(re:zero)": "艾姬多娜",
        "edelgard_von_hresvelg": "艾黛尔贾特·冯·弗雷斯贝尔古",
        "edmond_dantes_(fate)": "爱德蒙·唐泰斯（岩窟王）",
        "eevee": "伊布",
        "eila_ilmatar_juutilainen": "艾拉·伊尔玛塔尔·尤蒂莱南",
        "eimi_(blue_archive)": "和泉元艾米",
        "eirika_(fire_emblem)": "艾瑞珂",
        "eishin_flash_(umamusume)": "荣进闪耀",
        "el_condor_pasa_(umamusume)": "神鹰",
        "elaina_(majo_no_tabitabi)": "伊蕾娜",
        "eldridge_(azur_lane)": "埃尔德里奇",
        "elesa_(pokemon)": "小菊儿",
        "elesis_(elsword)": "艾丽希斯",
        "elio_(pokemon)": "小阳",
        "elira_pendora": "Elira Pendora",
        "elise_(fire_emblem)": "伊莉丝 | 蜘蛛女皇",
        "elizabeth_bathory_(brave)_(fate)": "伊丽莎白·巴托里",
        "elizabeth_bathory_(fate)": "伊丽莎白·巴托里",
        "elizabeth_bathory_(fate/extra_ccc)": "伊丽莎白·巴托里",
        "elizabeth_bathory_(first_ascension)_(fate)": "伊丽莎白·巴托里",
        "ellen_joe": "艾莲·乔",
        "elphelt_valentine": "艾露菲鲁特·华伦泰",
        "elysia_(honkai_impact)": "爱莉希雅",
        "emilia_(re:zero)": "爱蜜莉雅",
        "emiya_kiritsugu": "卫宫切嗣",
        "emiya_shirou": "卫宫士郎",
        "emma_verde": "艾玛·维尔德",
        "emperor_penguin_(kemono_friends)": "帝企鹅",
        "endeavor_(boku_no_hero_academia)": "轰炎司",
        "enkidu_(fate)": "恩奇都",
        "enma_ai": "阎魔爱",
        "enna_alouette": "天堂鸟Enna",
        "enoshima_junko": "江之岛盾子",
        "enterprise_(azur_lane)": "企业",
        "eren_yeager": "艾伦·耶格尔",
        "ereshkigal_(fate)": "埃列什基伽勒",
        "erica_hartmann": "艾莉卡·哈特曼",
        "erika_(pokemon)": "莉佳 | 艾莉卡",
        "eris_boreas_greyrat": "艾莉丝·格雷拉特",
        "erwin_(girls_und_panzer)": "松本里子",
        "espeon": "太阳伊布",
        "estellise_sidos_heurassein": "艾丝缇莉洁·希戴斯·修拉赛因",
        "eternity_larva": "爱塔妮缇拉尔瓦",
        "ethan_(pokemon)": "伊桑",
        "etorofu_(kancolle)": "择捉",
        "eula_(genshin_impact)": "优菈·劳伦斯",
        "eunectes_(arknights)": "森蚺",
        "eunie_(xenoblade)": "优妮",
        "euryale_(fate)": "尤瑞艾莉",
        "eve_(elsword)": "伊芙",
        "evelynn_(league_of_legends)": "伊芙琳（痛苦之拥）",
        "ex-keine": "上白泽慧音 (白泽)",
        "exusiai_(arknights)": "能天使",
        "eyjafjalla_(arknights)": "艾雅法拉",
        "ezo_red_fox_(kemono_friends)": "北狐",
        "fairy_(kancolle)": "妖精 (舰C)",
        "falin_thorden": "法琳",
        "faris_scherwiz": "法里斯·夏尔威兹",
        "faruzan_(genshin_impact)": "珐露珊",
        "fate_testarossa": "菲特·泰斯特罗莎",
        "faust_(project_moon)": "浮士德",
        "feater_(arknights)": "食铁兽",
        "felicia_(vampire)": "菲莉西亚",
        "female_admiral_(kancolle)": "女提督 (舰C)",
        "female_protagonist_(pokemon_go)": "汐见琴音",
        "fennec_(kemono_friends)": "耳廓狐",
        "fern_(sousou_no_frieren)": "菲伦",
        "ferry_(granblue_fantasy)": "菲莉",
        "fiammetta_(arknights)": "菲亚梅塔",
        "fighter_(granblue_fantasy)": "格斗家",
        "finana_ryugu": "龍宮Finana",
        "fine_motion_(umamusume)": "美妙姿势",
        "firefly_(honkai:_star_rail)": "流萤",
        "firefly_(honkai_star_rail)": "流萤",
        "fischl_(genshin_impact)": "菲谢尔",
        "flandre_scarlet": "芙兰朵露·斯卡雷特",
        "flareon": "火伊布",
        "fletcher_(kancolle)": "弗莱彻",
        "florian_(pokemon)": "小春",
        "formidable_(azur_lane)": "可畏",
        "francesca_lucchini": "弗兰西斯卡·鲁奇尼",
        "frankenstein's_monster_(fate)": "弗兰肯斯坦",
        "frieren": "芙莉莲",
        "frisk_(undertale)": "弗里斯克",
        "frostleaf_(arknights)": "霜叶",
        "frostnova_(arknights)": "霜星",
        "fu_hua": "符华",
        "fu_hua_(herrscher_of_sentience)": "符华",
        "fu_xuan_(honkai:_star_rail)": "符玄",
        "fubuki_(kancolle)": "吹雪(桐)",
        "fubuki_(one-punch_man)": "吹雪(桐)",
        "fubuki_kai_ni_(kancolle)": "吹雪(桐)改二",
        "fudou_yuusei": "不动游星",
        "fuji_kiseki_(umamusume)": "富士奇迹",
        "fujibayashi_kyou": "藤林杏",
        "fujimaru_ritsuka_(female)": "汐见琴音",
        "fujimaru_ritsuka_(male)": "咕哒男",
        "fujinami_(kancolle)": "藤波",
        "fujisaki_chihiro": "不二咲千寻",
        "fujiwara_chika": "藤原千花",
        "fujiwara_no_mokou": "藤原妹红",
        "fukawa_toko": "腐川冬子",
        "fukumaru_koito": "福丸小糸",
        "fukuzawa_yumi": "福沢祐巳",
        "fumizuki_(kancolle)": "文月(橗)",
        "funami_yui": "船见结衣",
        "furina_(genshin_impact)": "芙宁娜",
        "furude_rika": "古手梨花",
        "furukawa_nagisa": "古河渚",
        "furutaka_(kancolle)": "古鹰(狼)",
        "furutani_himawari": "古谷向日葵",
        "fushiguro_megumi": "伏黑惠",
        "fusou_(kancolle)": "扶桑(魟)",
        "futaba_anzu": "双叶杏",
        "futami_ami": "双海亚美",
        "futami_mami": "双海真美",
        "futatsuiwa_mamizou": "二岩猯藏",
        "fuuka_(blue_archive)": "爱清枫香",
        "fuwawa_abyssgard": "软软·阿比斯加德",
        "fuwawa_abyssgard_(1st_costume)": "软软·阿比斯加德",
        "fuyutsuki_(kancolle)": "冬月",
        "g11_(girls'_frontline)": "G11 | 米什缇",
        "g36_(girls'_frontline)": "G36 | 桑朵莱希",
        "g41_(girls'_frontline)": "G41 | 芙铃",
        "galo_thymos": "加洛·提莫斯",
        "gamagoori_ira": "蟆郡苛",
        "gambier_bay_(kancolle)": "甘比尔湾",
        "ganaha_hibiki": "我那霸响",
        "gangut_(kancolle)": "甘古特",
        "ganondorf": "加侬多夫",
        "ganyu_(genshin_impact)": "甘雨",
        "garchomp": "烈咬陆鲨",
        "gardevoir": "沙奈朵",
        "garnet_til_alexandros_xvii": "加奈特·蒂·亚历山德罗斯17世",
        "gavial_(arknights)": "嘉维尔",
        "gawain_(fate)": "高文",
        "gawr_gura": "噶呜·古拉",
        "gawr_gura_(1st_costume)": "噶呜·古拉",
        "gawr_gura_(casual)": "噶呜·古拉",
        "gengar": "耿鬼",
        "gertrud_barkhorn": "歌尔特露特·巴克霍隆",
        "getou_suguru": "夏油杰",
        "gilgamesh_(caster)_(fate)": "吉尔伽美什",
        "gilgamesh_(fate)": "吉尔伽美什",
        "gilles_de_rais_(caster)_(fate)": "吉尔·德·莱斯",
        "giorno_giovanna": "乔鲁诺·乔巴拿",
        "glaceon": "冰伊布",
        "gladiia_(arknights)": "歌蕾蒂娅",
        "gloria_(pokemon)": "小优",
        "gojou_satoru": "五条悟",
        "gokotai": "五虎退",
        "gokou_ruri": "五更琉璃（黑猫）",
        "gold_city_(umamusume)": "黄金城市",
        "gold_ship_(umamusume)": "黄金船",
        "golden_snub-nosed_monkey_(kemono_friends)": "金丝猴",
        "goldenglow_(arknights)": "澄闪",
        "gon_freecss": "杰·富力士",
        "gorou_(genshin_impact)": "五郎",
        "gotland_(kancolle)": "哥特兰",
        "gotoh_hitori": "后藤一里",
        "goutokuji_mike": "豪德寺三花",
        "graf_zeppelin_(azur_lane)": "齐柏林伯爵",
        "graf_zeppelin_(kancolle)": "齐柏林伯爵",
        "gran_(granblue_fantasy)": "古兰",
        "grass_wonder_(umamusume)": "草上飞",
        "gravel_(arknights)": "砾",
        "gray_(fate)": "格蕾",
        "grecale_(kancolle)": "东北风",
        "greninja": "甲贺忍蛙",
        "gumi": "GUMI",
        "gwen_(league_of_legends)": "格温（灵罗娃娃）",
        "gwen_stacy": "格温·斯黛西",
        "hachikuji_mayoi": "八九寺真宵",
        "hachimiya_meguru": "八宫巡",
        "hadou_nejire": "波动螺卷",
        "hagikaze_(kancolle)": "萩风",
        "hagiwara_yukiho": "萩原雪步",
        "haguro_(kancolle)": "羽黑(犰)",
        "hakos_baelz": "哈珂斯·贝尔丝",
        "hakos_baelz_(1st_costume)": "哈珂斯·贝尔丝",
        "hakozaki_serika": "箱崎星梨花",
        "hakui_koyori": "博衣小夜璃",
        "hakui_koyori_(1st_costume)": "博衣小夜璃",
        "hakurei_reimu": "博丽灵梦",
        "hakurei_reimu_(pc-98)": "博丽灵梦",
        "hamakaze_(kancolle)": "滨风(樇)",
        "hamanami_(kancolle)": "滨波",
        "hammann_(azur_lane)": "哈曼",
        "han_juri": "韩蛛俐",
        "hanako_(blue_archive)": "浦和花子",
        "hanako_(swimsuit)_(blue_archive)": "浦和花子",
        "hanekawa_tsubasa": "羽川翼",
        "hange_zoe": "韩吉·佐耶",
        "haniyasushin_keiki": "埴安神袿姬",
        "hanyuu": "羽入",
        "haramura_nodoka": "原村和",
        "harime_nui": "针目缝",
        "haru_urara_(umamusume)": "春乌拉拉",
        "haruka_(blue_archive)": "伊草遥香",
        "harukawa_maki": "春川魔姬",
        "harukaze_(kancolle)": "春风",
        "haruna_(blue_archive)": "榛名(鲑) | 春奈",
        "haruna_(kancolle)": "榛名(鲑) | 春奈",
        "haruna_kai_ni_(kancolle)": "榛名(鲑) | 春奈改二",
        "haruno_sakura": "春野樱",
        "harusame_(kancolle)": "春雨",
        "hasegawa_kobato": "羽濑川小鸠",
        "hassan_of_serenity_(fate)": "静谧之哈桑",
        "hasumi_(blue_archive)": "羽川莲见",
        "hasumi_(track)_(blue_archive)": "羽川莲见",
        "hata_no_kokoro": "秦心",
        "hatoba_tsugu": "鸠羽伦",
        "hatsuharu_(kancolle)": "初春(梅)",
        "hatsukaze_(kancolle)": "初风",
        "hatsune_miku": "初音未来",
        "hatsune_miku_(append)": "初音未来",
        "hatsushimo_(kancolle)": "初霜(檨)",
        "hatsuyuki_(kancolle)": "初雪",
        "hatsuzuki_(kancolle)": "初月(檚)",
        "hayakawa_aki": "早川秋",
        "hayami_kanade": "速水奏",
        "hayasaka_ai": "早坂爱",
        "hayasaka_mirei": "早坂美玲",
        "hayashimo_(kancolle)": "早霜",
        "hayasui_(kancolle)": "速吸",
        "heanna_sumire": "平安名堇",
        "hecatia_lapislazuli": "赫卡提亚·拉碧斯拉祖利",
        "helena_blavatsky_(fate)": "海伦娜·布拉瓦茨基",
        "heracles_(fate)": "Berserker",
        "hestia_(danmachi)": "赫斯缇雅",
        "hex_maniac_(pokemon)": "灵异迷",
        "hibiki_(blue_archive)": "响(栀)",
        "hibiki_(cheer_squad)_(blue_archive)": "响(栀)",
        "hibiki_(kancolle)": "响(栀)",
        "hieda_no_akyuu": "稗田阿求",
        "hiei_(kancolle)": "比叡(鲟)",
        "hifumi_(blue_archive)": "阿慈谷日富美",
        "higashikata_josuke": "东方仗助",
        "higashiyama_kobeni": "东山小红",
        "higuchi_kaede": "樋口枫",
        "higuchi_madoka": "樋口圆香",
        "hiiragi_kagami": "柊镜",
        "hiiragi_tsukasa": "柊司",
        "hijiri_byakuren": "圣白莲",
        "hikawa_hina": "冰川日菜",
        "hikawa_sayo": "冰川纱夜",
        "hilbert_(pokemon)": "斗也",
        "hilda_(pokemon)": "斗子",
        "hilda_valentine_goneril": "希尔妲·凡伦汀·哥纳利尔",
        "hilichurl_(genshin_impact)": "丘丘人",
        "himari_(blue_archive)": "明星日鞠",
        "himejima_akeno": "姬岛朱乃",
        "himekaidou_hatate": "姬海棠果",
        "himekawa_yuki": "姬川友纪",
        "himeko_(honkai:_star_rail)": "姬子",
        "himemori_luna": "姬森璐娜",
        "himemushi_momoyo": "姬虫百百世",
        "himeno_(chainsaw_man)": "姬野",
        "himesaka_noa": "姬坂乃爱",
        "hina_(blue_archive)": "空崎日奈",
        "hina_(dress)_(blue_archive)": "日奈 | 雏",
        "hina_(swimsuit)_(blue_archive)": "日奈 | 雏",
        "hinaichigo": "雏莓",
        "hinanawi_tenshi": "比那名居天子",
        "hinata_(blue_archive)": "若叶日向",
        "hinata_hajime": "日向创",
        "hinata_hideki": "日向秀树",
        "hinatsuru_ai": "雏鹤爱",
        "hino_akane_(idolmaster)": "日野茜",
        "hino_akane_(smile_precure!)": "日野茜",
        "hirasawa_ui": "平泽忧",
        "hirasawa_yui": "平泽唯",
        "hiro_(darling_in_the_franxx)": "广",
        "hiroi_kikuri": "广井菊里",
        "hiryuu_(kancolle)": "飞龙(龙)",
        "hisakawa_hayate": "久川飒",
        "hisakawa_nagi": "久川凪",
        "hishi_amazon_(umamusume)": "菱亚马逊",
        "hishi_miracle_(umamusume)": "菱钻奇宝",
        "hisui_(tsukihime)": "翡翠 | 飞彗",
        "hiyou_(kancolle)": "飞鹰(鸱)",
        "hk416_(girls'_frontline)": "HK416 | 可露凯",
        "ho'olheyak_(arknights)": "霍尔海雅",
        "hojo_karen": "北条加莲",
        "hokko_tarumae_(umamusume)": "北港火山",
        "holo": "赫萝",
        "honda_mio": "本田未央",
        "honebami_toushirou": "骨喰藤四郎",
        "hong_meiling": "红美铃",
        "honma_himawari": "本间向日葵🌻",
        "honma_meiko": "本间芽衣子",
        "honolulu_(azur_lane)": "火奴鲁鲁",
        "hop_(pokemon)": "赫普",
        "horikawa_kunihiro": "堀川国广",
        "horikawa_raiko": "堀川雷鼓",
        "hornet_(kancolle)": "大黄蜂",
        "hoshi_syoko": "星辉子",
        "hoshiguma_(arknights)": "星熊",
        "hoshiguma_yuugi": "星熊勇仪",
        "hoshii_miki": "星井美希",
        "hoshikawa_sara": "星川莎拉",
        "hoshimachi_suisei": "星街彗星",
        "hoshimachi_suisei_(1st_costume)": "星街彗星",
        "hoshimachi_suisei_(school_uniform)": "星街彗星",
        "hoshimachi_suisei_(streetwear)": "星街彗星",
        "hoshimiya_ichigo": "星宫莓",
        "hoshino_(blue_archive)": "小鸟游星野",
        "hoshino_(swimsuit)_(blue_archive)": "小鸟游星野",
        "hoshino_ai": "星野爱",
        "hoshino_ai_(oshi_no_ko)": "星野爱",
        "hoshino_fumina": "星野文奈",
        "hoshino_ruby": "星野露比",
        "hoshino_ruri": "星野·琉璃",
        "hoshizora_rin": "星空凛",
        "hotaru_(honkai:_star_rail)": "流萤",
        "hotarumaru": "萤丸",
        "houjou_satoko": "北条沙都子",
        "houjuu_nue": "封兽鵺",
        "hourai_doll": "蓬莱人偶",
        "houraisan_kaguya": "蓬莱山辉夜",
        "houshou_(kancolle)": "凤翔",
        "houshou_marine": "宝钟玛琳",
        "houshou_marine_(1st_costume)": "宝钟玛琳",
        "houshou_marine_(summer)": "宝钟玛琳",
        "hozuki_kaede": "穗月枫",
        "hozuki_momiji": "穗月椛",
        "hu_tao_(genshin_impact)": "胡桃",
        "humboldt_penguin_(kemono_friends)": "汉波德企鹅",
        "hunter_(bloodborne)": "猎手",
        "hyakumantenbara_salome": "壹百满天原莎乐美",
        "hypno": "引梦貘人",
        "hyuuga_(kancolle)": "日向(螯)",
        "hyuuga_hinata": "日向雏田",
        "i-13_(kancolle)": "伊13",
        "i-14_(kancolle)": "伊14",
        "i-168_(kancolle)": "伊168(伊吕波)",
        "i-19_(kancolle)": "伊19",
        "i-26_(kancolle)": "伊26(双叶梦)",
        "i-401_(kancolle)": "伊401",
        "i-58_(kancolle)": "伊58(冴矢)",
        "i-8_(kancolle)": "伊8",
        "i-no": "茵诺",
        "ib_(ib)": "伊芙",
        "ibaraki_douji_(fate)": "茨木童子",
        "ibaraki_kasen": "茨木华扇",
        "ibuki_(blue_archive)": "伊吹",
        "ibuki_(street_fighter)": "伊吹",
        "ibuki_fuuko": "伊吹风子",
        "ibuki_suika": "伊吹萃香",
        "ibuki_tsubasa": "伊吹翼",
        "ichigo_(darling_in_the_franxx)": "莓",
        "ichigo_hitofuri": "一期一振",
        "ichihara_nina": "市原仁奈",
        "ichika_(blue_archive)": "仲正一花",
        "ichikawa_hinana": "市川雏菜",
        "ichinose_shiki": "一之濑志希",
        "ifrit_(arknights)": "伊芙利特",
        "igarashi_futaba_(shiromanta)": "五十岚双叶",
        "igarashi_kyoko": "五十岚响子",
        "iizunamaru_megumu": "饭纲丸龙",
        "ijichi_nijika": "伊地知虹夏",
        "ikamusume": "乌贼娘",
        "ikari_shinji": "碇真嗣",
        "ikazuchi_(kancolle)": "雷(梓)",
        "ike_(fire_emblem)": "艾克",
        "ikinari_asuka": "明日香",
        "ikuno_dictus_(umamusume)": "生野狄杜斯",
        "illustrious_(azur_lane)": "光辉",
        "illyasviel_von_einzbern": "伊莉雅丝菲尔·冯·爱因兹贝伦",
        "ilulu_(maidragon)": "伊露露",
        "imai_lisa": "今井莉莎",
        "imaizumi_kagerou": "今泉影狼",
        "implacable_(azur_lane)": "怨仇",
        "inaba_tewi": "因幡帝",
        "inazuma_(kancolle)": "电(柏)",
        "ingrid_(capcom)": "英格丽德",
        "ingrid_brandl_galatea": "英谷莉特·布兰多尔·贾拉提雅",
        "inkling_boy": "乌贼少年 (斯普拉遁)",
        "inkling_girl": "乌贼娘 (斯普拉遁)",
        "inkling_player_character": "斯普拉遁主角",
        "inoue_orihime": "井上织姬",
        "inoue_takina": "井之上泷奈",
        "intrepid_(kancolle)": "无畏",
        "inubashiri_momiji": "犬走椛",
        "inugami_korone": "戌神沁音",
        "inugami_korone_(1st_costume)": "戌神沁音",
        "inui_toko": "戌亥床",
        "inumuta_houka": "犬牟田宝火",
        "inuyama_aoi": "犬山葵",
        "iono_(pokemon)": "奇树",
        "iori_(blue_archive)": "银镜伊织",
        "iori_(swimsuit)_(blue_archive)": "银镜伊织",
        "iori_rinko": "伊织凛子",
        "iowa_(kancolle)": "衣阿华",
        "irene_(arknights)": "艾丽妮",
        "irida_(pokemon)": "珠贝",
        "iris_(pokemon)": "艾莉丝 | 爱丽丝",
        "irisviel_von_einzbern": "爱丽丝菲尔·冯·爱因兹贝伦",
        "iroha_(blue_archive)": "伊吕波",
        "iroha_(samurai_spirits)": "伊吕波",
        "irys_(hololive)": "IRyS",
        "isabelle_(animal_crossing)": "伊莎贝尔 | 西施惠",
        "ise_(kancolle)": "伊势(鳌)",
        "ishmael_(project_moon)": "以实玛利",
        "ishtar_(fate)": "伊什塔尔",
        "iskandar_(fate)": "伊斯坎达尔",
        "isobe_noriko": "矶边典子",
        "isokaze_(kancolle)": "矶风(柉)",
        "isonami_(kancolle)": "矶波",
        "isshiki_iroha": "一色伊吕波",
        "isuzu_(kancolle)": "五十铃(貉)",
        "isuzu_hana": "五十铃华",
        "itadori_yuuji": "虎杖悠仁",
        "itsumi_erika": "逸见艾丽卡",
        "iwato_suzume": "岩户铃芽",
        "izayoi_aki": "十六夜秋",
        "izayoi_sakuya": "十六夜咲夜",
        "izumi_konata": "泉此方",
        "izumi_mei": "和泉爱依",
        "izumi_sagiri": "和泉纱雾",
        "izuna_(blue_archive)": "久田泉奈",
        "izuna_(swimsuit)_(blue_archive)": "久田泉奈",
        "jack-o'_valentine": "杰克-O'瓦伦丁",
        "jack_the_ripper_(fate/apocrypha)": "开膛手杰克",
        "jakuzure_nonon": "蛇崩乃音",
        "james_(pokemon)": "小次郎",
        "jane_doe_(zenless_zone_zero)": "简·杜",
        "janus_(kancolle)": "雅努斯",
        "japanese_crested_ibis_(kemono_friends)": "朱鹮",
        "javelin_(azur_lane)": "标枪",
        "jean_(genshin_impact)": "琴",
        "jean_bart_(azur_lane)": "让·巴尔",
        "jeanne_d'arc_(fate)": "贞德",
        "jeanne_d'arc_(granblue_fantasy)": "圣女贞德",
        "jeanne_d'arc_(ruler)_(fate)": "贞德",
        "jeanne_d'arc_(swimsuit_archer)_(fate)": "圣女贞德",
        "jeanne_d'arc_(swimsuit_archer)_(first_ascension)_(fate)": "圣女贞德",
        "jeanne_d'arc_(swimsuit_archer)_(second_ascension)_(fate)": "圣女贞德",
        "jeanne_d'arc_(third_ascension)_(fate)": "圣女贞德",
        "jeanne_d'arc_alter_(avenger)_(fate)": "贞德·Alter",
        "jeanne_d'arc_alter_(fate)": "贞德·Alter",
        "jeanne_d'arc_alter_(swimsuit_berserker)_(fate)": "圣女贞德·Alter",
        "jervis_(kancolle)": "贾维斯 | 杰维斯",
        "jessica_(arknights)": "杰西卡",
        "jessie_(pokemon)": "武藏",
        "jill_stingray": "朱丽安·斯汀雷",
        "jill_valentine": "吉尔·瓦伦丁",
        "jingei_(kancolle)": "迅鲸",
        "jingliu_(honkai:_star_rail)": "镜流",
        "jinhsi_(wuthering_waves)": "今汐",
        "jintsuu_(kancolle)": "神通(貎)",
        "jintsuu_kai_ni_(kancolle)": "神通(貎)改二",
        "jinx_(league_of_legends)": "金克丝（暴走萝莉）",
        "jirachi": "基拉祈",
        "jirou_kyouka": "耳郎响香",
        "johnston_(kancolle)": "约翰斯顿",
        "jolteon": "雷伊布",
        "jonathan_joestar": "乔纳森·乔斯达",
        "joseph_joestar": "乔瑟夫·乔斯达",
        "joseph_joestar_(young)": "乔瑟夫·乔斯达",
        "jouga_maya": "条河麻耶",
        "jougasaki_mika": "城崎美嘉",
        "jougasaki_rika": "城崎莉嘉",
        "joutouguu_mayumi": "杖刀偶磨弓",
        "julia_(fire_emblem)": "茱莉亚",
        "juliana_(pokemon)": "小青",
        "jun'you_(kancolle)": "隼鹰(鸢)",
        "junko_(blue_archive)": "纯狐",
        "junko_(touhou)": "纯狐",
        "kaban_(kemono_friends)": "背包",
        "kadotani_anzu": "角谷杏",
        "kaedehara_kazuha": "枫原万叶",
        "kaenbyou_rin": "火焰猫燐",
        "kaenbyou_rin_(cat)": "火焰猫燐",
        "kaeya_(genshin_impact)": "凯亚·亚尔伯里奇",
        "kaf_(kamitsubaki_studio)": "花谱",
        "kafka_(honkai:_star_rail)": "卡芙卡",
        "kafuu_chino": "香风智乃",
        "kaga_(azur_lane)": "加贺",
        "kaga_(kancolle)": "加贺",
        "kagamihara_nadeshiko": "各务原抚子",
        "kagamine_len": "镜音连",
        "kagamine_rin": "镜音铃",
        "kagari_atsuko": "篝敦子",
        "kagemori_michiru": "影森满",
        "kagerou_(kancolle)": "阳炎(萩)",
        "kagiyama_hina": "键山雏",
        "kagura_(gintama)": "神乐",
        "kaguya_luna": "辉夜月",
        "kaho_(blue_archive)": "桑上果穗",
        "kaine_(nier)": "凯妮",
        "kaito_(vocaloid)": "KAITO",
        "kako_(kancolle)": "加古",
        "kaku_seiga": "霍青娥",
        "kakyoin_noriaki": "花京院典明",
        "kal'tsit_(arknights)": "凯尔希",
        "kalina_(girls'_frontline)": "格琳娜",
        "kama_(fate)": "迦摩",
        "kama_(first_ascension)_(fate)": "迦摩",
        "kamado_nezuko": "灶门祢豆子",
        "kamado_tanjirou": "灶门炭治郎",
        "kamijou_touma": "上条当麻",
        "kamikaze_(kancolle)": "神风(榊)",
        "kamina_(ttgl)": "卡米那",
        "kamio_misuzu": "神尾观铃",
        "kamisato_ayaka": "神里绫华",
        "kamisato_ayaka_(springbloom_missive)": "神里绫华",
        "kamisato_ayato": "神里绫人",
        "kamishirasawa_keine": "上白泽慧音",
        "kamishiro_rui": "神代类",
        "kamiya_nao": "神谷奈绪",
        "kamoi_(kancolle)": "神威",
        "kaname_madoka": "鹿目圆",
        "kanbaru_suruga": "神原骏河",
        "kanna_(blue_archive)": "神无",
        "kanna_kamui": "康娜卡姆依",
        "kano_shuuya": "鹿野修哉",
        "kanroji_mitsuri": "甘露寺蜜璃",
        "kanzaki_ranko": "神崎兰子",
        "karin_(blue_archive)": "角楯花凛",
        "karin_(bunny)_(blue_archive)": "观崎佳凛 | 神月卡琳",
        "karna_(fate)": "迦尔纳",
        "karyl_(princess_connect!)": "凯露",
        "kasaki_nozomi": "伞木希美",
        "kasane_teto": "重音teto",
        "kashima_(kancolle)": "鹿岛",
        "kashino_(azur_lane)": "㭴野",
        "kashiwazaki_sena": "柏崎星奈",
        "kashuu_kiyomitsu": "加州清光",
        "kasodani_kyouko": "幽谷响子",
        "kasugano_sakura": "春日野樱",
        "kasumi_(blue_archive)": "霞 | 蕸",
        "kasumi_(doa)": "霞 | 蕸",
        "kasumi_(kancolle)": "霞 | 蕸",
        "kasumi_kai_ni_(kancolle)": "霞 | 蕸改二",
        "kasumigaoka_utaha": "霞之丘诗羽",
        "katagiri_sanae": "片桐早苗",
        "katarina_(league_of_legends)": "Katarina",
        "katori_(kancolle)": "香取",
        "katou_asuka": "加藤明日香",
        "katou_megumi": "加藤惠",
        "katsura_hinagiku": "桂雏菊",
        "katsuragi_(kancolle)": "葛城(鹖)",
        "katsuragi_ace_(umamusume)": "葛城王牌",
        "katsuragi_misato": "葛城美里",
        "katsushika_hokusai_(fate)": "葛饰北斋",
        "katyusha_(girls_und_panzer)": "喀秋莎",
        "kaveh_(genshin_impact)": "卡维",
        "kawakami_mai": "川神舞",
        "kawakaze_(kancolle)": "江风",
        "kawashima_momo": "河岛桃",
        "kawashiro_nitori": "河城荷取",
        "kay_(girls_und_panzer)": "凯伊",
        "kayneth_el-melloi_archibald": "肯尼斯·埃尔梅罗·阿奇博尔德",
        "kayoko_(blue_archive)": "鬼方佳代子",
        "kazagumo_(kancolle)": "风云(枟)",
        "kazama_asuka": "风间飞鸟",
        "kazama_iroha": "风真伊吕波",
        "kazama_iroha_(1st_costume)": "风真伊吕波",
        "kazami_yuuka": "风见幽香",
        "kazami_yuuka_(pc-98)": "风见幽香",
        "kazanari_tsubasa": "风鸣翼",
        "kazano_hiori": "风野灯织",
        "kazusa_(blue_archive)": "杏山和纱",
        "ken_masters": "肯·马斯达斯",
        "keqing_(genshin_impact)": "刻晴",
        "keqing_(opulent_splendor)_(genshin_impact)": "刻晴",
        "kiana_kaslana": "琪亚娜·卡斯兰娜",
        "kicchou_yachie": "吉吊八千慧",
        "kido_tsubomi": "木户蕾",
        "kijin_seija": "鬼人正邪",
        "kiki_(majo_no_takkyuubin)": "琪琪",
        "kikuchi_makoto": "菊地真",
        "kikuzuki_(kancolle)": "菊月",
        "kikyou_(blue_archive)": "桔梗",
        "killua_zoldyck": "奇犽·揍敌客",
        "king_halo_(umamusume)": "圣王光环",
        "kinomoto_sakura": "木之本樱",
        "kinu_(kancolle)": "鬼怒(猤)",
        "kinugasa_(kancolle)": "衣笠",
        "kinugasa_kai_ni_(kancolle)": "衣笠改二",
        "kira_yoshikage": "吉良吉影",
        "kirara_(genshin_impact)": "绮良良 | 绮良",
        "kirby": "星之卡比",
        "kirigaya_suguha": "桐谷直叶",
        "kirigiri_kyoko": "雾切响子",
        "kirijou_mitsuru": "桐条美鹤",
        "kirima_syaro": "桐间纱路",
        "kirisame_marisa": "雾雨魔理沙",
        "kirishima_(kancolle)": "雾岛(鳗)",
        "kirishima_touka": "雾岛董香",
        "kirito": "桐谷和人",
        "kiriya_aoi": "雾矢葵",
        "kirlia": "奇鲁莉安",
        "kiryu_coco": "桐生可可",
        "kiryu_coco_(1st_costume)": "桐生可可",
        "kiryuuin_satsuki": "鬼龙院皋月",
        "kisaki_(blue_archive)": "龙华妃咲",
        "kisaragi_(azur_lane)": "如月(樟)",
        "kisaragi_(kancolle)": "如月(樟)",
        "kisaragi_chihaya": "如月千早",
        "kisaragi_shintarou": "如月伸太郎",
        "kishin_sagume": "稀神探女",
        "kishinami_(kancolle)": "岸波",
        "kishinami_hakuno_(female)": "岸波白野（男）",
        "kiso_(kancolle)": "木曾",
        "kiss-shot_acerola-orion_heart-under-blade": "姬丝秀忒·雅赛劳拉莉昂·刃下心",
        "kisume": "琪斯美",
        "kita_ikuyo": "喜多郁代",
        "kitagawa_marin": "喜多川海梦",
        "kitakami_(kancolle)": "北上",
        "kitasan_black_(umamusume)": "北部玄驹",
        "kitashirakawa_tamako": "北白川玉子",
        "kitazawa_shiho": "北泽志保",
        "kiyohime_(fate)": "清姬",
        "kiyohime_(swimsuit_lancer)_(fate)": "清姬",
        "kiyoshimo_(kancolle)": "清霜",
        "kizuna_ai": "绊爱",
        "kizuna_akari": "绁星灯",
        "klee_(genshin_impact)": "可莉",
        "koakuma": "小恶魔",
        "kobayakawa_sae": "小早川纱枝",
        "kobayashi_(maidragon)": "小林",
        "kochiya_sanae": "东风谷早苗",
        "kochou_shinobu": "胡蝶忍",
        "kochouran_shinobu": "胡蝶忍",
        "kogitsunemaru": "小狐丸",
        "kohaku_(tsukihime)": "琥珀",
        "koharu_(blue_archive)": "下江小春",
        "koharu_(swimsuit)_(blue_archive)": "下江小春",
        "kohinata_miho": "小日向美穗",
        "kohinata_miku": "小日向未来",
        "koizumi_hanayo": "小泉花阳",
        "koizumi_itsuki": "古泉一树",
        "koizumi_mahiru": "小泉真昼",
        "kokkoro_(princess_connect!)": "可可萝",
        "kokona_(blue_archive)": "春原心奈",
        "komaeda_nagito": "狛枝凪斗",
        "komaki_manaka": "小牧爱佳",
        "komano_aunn": "高丽野阿吽",
        "komeiji_koishi": "古明地恋",
        "komeiji_satori": "古明地觉",
        "komi_shouko": "古见硝子",
        "komiya_kaho": "小宫果穂",
        "kondou_taeko": "近藤妙子",
        "kongou_(kancolle)": "金刚(鲤)",
        "kongou_kai_ni_(kancolle)": "金刚(鲤)改二",
        "konjiki_no_yami": "金色暗影",
        "konno_junko": "绀野纯子",
        "konoe_kanata": "近江彼方",
        "konpaku_youmu": "魂魄妖梦",
        "konpaku_youmu_(ghost)": "魂魄妖梦",
        "kooh": "酷儿",
        "korra": "科拉",
        "kos-mos": "KOS-MOS",
        "koseki_bijou": "古石碧珠",
        "koshimizu_sachiko": "舆水幸子",
        "kotobuki_tsumugi": "琴吹紬",
        "kotomine_kirei": "言峰绮礼",
        "kotonoha_akane": "琴叶茜",
        "kotonoha_aoi": "琴叶葵",
        "kousaka_honoka": "高坂穗乃果",
        "kousaka_kirino": "高坂桐乃",
        "kousaka_kyousuke": "高坂京介",
        "kousaka_reina": "高坂丽奈",
        "kousaka_tamaki": "向坂环",
        "kouzuki_kallen": "卡莲·休坦菲尔特",
        "koyama_yuzu": "小山柚子",
        "koyanskaya_(fate)": "高扬斯卡娅",
        "koyuki_(blue_archive)": "恋雪",
        "kozakura_marry": "小樱茉莉",
        "krista_lenz": "希丝特莉亚·雷斯",
        "kuchiki_rukia": "朽木露琪亚",
        "kudamaki_tsukasa": "菅牧典",
        "kugisaki_nobara": "钉崎野蔷薇",
        "kujikawa_rise": "久慈川理世",
        "kujo_jolyne": "空条徐伦",
        "kujo_jotaro": "空条承太郎",
        "kujou_karen": "九条可怜",
        "kujou_sara": "九条裟罗",
        "kuki_shinobu": "久岐忍",
        "kula_diamond": "库拉·戴蒙德",
        "kuma_(kancolle)": "球磨",
        "kuma_(persona_4)": "球磨",
        "kumano_(kancolle)": "熊野",
        "kumoi_ichirin": "云居一轮",
        "kunikida_hanamaru": "国木田花丸",
        "kuradoberi_jam": "藏土缘纱梦",
        "kureiji_ollie": "克蕾西·奥莉",
        "kureiji_ollie_(1st_costume)": "克蕾西·奥莉",
        "kurodani_yamame": "黑谷山女",
        "kurokawa_akane": "黑川茜",
        "kuroki_tomoko": "黑木智子",
        "kurokoma_saki": "骊驹早鬼",
        "kurosaki_ichigo": "黑崎一护",
        "kurosawa_dia": "黑泽黛雅",
        "kurosawa_ruby": "黑泽露比",
        "kuroshio_(kancolle)": "黑潮(蓉)",
        "kururugi_suzaku": "枢木朱雀",
        "kusanagi_motoko": "草薙素子",
        "kusanagi_nene": "草薙宁宁",
        "kuwayama_chiyuki": "桑山千雪",
        "kuzuha_(nijisanji)": "葛叶",
        "kyon": "阿虚",
        "kyubey": "丘比",
        "la+_darknesss": "拉普拉斯·达克尼斯",
        "la_pluma_(arknights)": "羽毛笔",
        "laffey_(azur_lane)": "拉菲",
        "lain_paterson": "兰·帕特森",
        "laios_thorden": "莱欧斯",
        "lala_satalin_deviluke": "菈菈·萨塔琳·戴比路克",
        "lana_(pokemon)": "水莲",
        "lappland_(arknights)": "拉普兰德",
        "last_order_(toaru_majutsu_no_index)": "最后之作",
        "latias": "拉帝亚斯",
        "laura_bodewig": "拉芙拉·布迪威伊",
        "laura_la_mer": "松田劳拉",
        "lavinia_whateley_(fate)": "拉薇妮亚·沃特雷",
        "layla_(genshin_impact)": "莱拉 | 莱依拉",
        "le_malin_(azur_lane)": "恶毒",
        "le_malin_(listless_lapin)_(azur_lane)": "恶毒",
        "leaf_(pokemon)": "叶子",
        "leafeon": "叶伊布",
        "lelouch_vi_britannia": "鲁路修·VI·布里塔尼亚",
        "len_(tsukihime)": "莲",
        "lenna_charlotte_tycoon": "莱纳·夏洛特·提康",
        "leon_(pokemon)": "丹帝",
        "leon_s._kennedy": "里昂·斯科特·肯尼迪",
        "leona_heidern": "莉安娜·哈迪兰",
        "leonardo_da_vinci_(fate)": "莱昂纳多·达·芬奇",
        "leonardo_da_vinci_(rider)_(fate)": "莱昂纳多·达·芬奇",
        "letty_whiterock": "蕾迪·霍瓦特罗克",
        "libeccio_(kancolle)": "西南风",
        "lilith_aensland": "莉莉丝·安斯兰特",
        "lillie_(pokemon)": "莉莉艾",
        "lily_white": "莉莉霍瓦特",
        "lina_inverse": "莉娜·因巴斯",
        "ling_(arknights)": "令",
        "link": "林克",
        "lio_fotia": "里欧·弗提亚",
        "lion_(kemono_friends)": "狮",
        "lisa_(genshin_impact)": "丽莎·敏兹",
        "little_red_riding_hood_(grimm)": "小红帽",
        "littorio_(kancolle)": "利托里奥",
        "lize_helesta": "莉泽·赫露艾斯塔",
        "lopunny": "长耳兔",
        "louise_francoise_le_blanc_de_la_valliere": "露易丝",
        "lucario": "路卡利欧",
        "lucas_(pokemon)": "卢卡斯 | 明辉",
        "lucifer_(helltaker)": "路西法",
        "lucina_(fire_emblem)": "露琪娜",
        "lucoa_(maidragon)": "魁札尔科亚特尔",
        "lucy_(cyberpunk)": "小蓟",
        "lucy_heartfilia": "露西·哈特菲利亚",
        "luigi": "路易吉",
        "lulu_(league_of_legends)": "璐璐 | 露露",
        "lum": "拉姆",
        "lumine_(genshin_impact)": "荧 (原神)",
        "luna_child": "露娜切露德",
        "lunasa_prismriver": "露娜萨·普莉兹姆利巴",
        "luo_xiaohei": "罗小黑",
        "lusamine_(pokemon)": "露莎米奈",
        "lux_(league_of_legends)": "拉克丝（光辉女郎）",
        "lyn_(fire_emblem)": "琳迪斯",
        "lynette_(genshin_impact)": "琳妮特·雪奈茨芙娜",
        "lynette_bishop": "莉涅特·毕晓普",
        "lyney_(genshin_impact)": "林尼",
        "lyra_(pokemon)": "琴音",
        "lyria_(granblue_fantasy)": "露莉亚",
        "lyrica_prismriver": "莉莉卡·普莉兹姆利巴",
        "lysithea_von_ordelia": "莉丝缇亚·冯·科迪利亚",
        "m16a1_(girls'_frontline)": "M16A1 | 白烨戈",
        "m200_(girls'_frontline)": "M200 | 夏安",
        "m4_sopmod_ii_(girls'_frontline)": "M4 SOPMODII |  索普",
        "m4a1_(girls'_frontline)": "M4A1",
        "maebara_keiichi": "前原圭一",
        "maekawa_miku": "前川未来",
        "magallan_(arknights)": "麦哲伦",
        "maikaze_(kancolle)": "舞风",
        "maizono_sayaka": "舞园沙耶香",
        "maka_albarn": "玛嘉·阿尔邦",
        "makabe_mizuki": "真壁瑞希",
        "makaino_ririmu": "魔界之莉莉姆",
        "maki_(blue_archive)": "小涂真纪",
        "makigumo_(kancolle)": "卷云",
        "makima_(chainsaw_man)": "玛奇玛",
        "makinami_mari_illustrious": "真希波",
        "makise_kurisu": "牧濑红莉栖",
        "makoto_nanaya": "诚·七夜",
        "mallow_(pokemon)": "玛奥",
        "mamiya_(kancolle)": "间宫",
        "manabe_nodoka": "真锅和",
        "manaka_laala": "真中啦啦",
        "manhattan_cafe_(umamusume)": "曼城茶座",
        "manjuu_(azur_lane)": "蛮啾 (碧蓝航线)",
        "mankanshoku_mako": "满舰饰真子",
        "maou_(maoyuu)": "魔王（红玉之瞳）",
        "march_7th_(honkai:_star_rail)": "三月七",
        "marcille_donato": "玛露西尔",
        "mari_(blue_archive)": "伊落玛丽",
        "mari_(track)_(blue_archive)": "伊落玛丽",
        "maria_cadenzavna_eve": "玛丽亚·卡登扎夫娜·伊芙",
        "marianne_von_edmund": "玛莉安奴·冯·艾德蒙",
        "maribel_hearn": "玛艾露贝莉·赫恩",
        "marie_(girls_und_panzer)": "玛丽",
        "marie_(splatoon)": "玛丽",
        "marie_antoinette_(fate)": "玛丽·安托瓦内特",
        "marie_rose": "玛丽·萝丝",
        "marina_(splatoon)": "饭田",
        "mario": "马里奥",
        "marnie_(pokemon)": "玛俐 | 玛妮",
        "marth_(fire_emblem)": "马尔斯",
        "martha_(fate)": "玛尔达",
        "maru-yu_(kancolle)": "丸输",
        "maruyama_aya": "丸山彩",
        "maruzensky_(umamusume)": "丸善斯基",
        "mary_(ib)": "梅里 | 玛丽",
        "mash_kyrielight": "玛修·基列莱特",
        "matara_okina": "摩多罗隐岐奈",
        "matikanefukukitaru_(umamusume)": "待兼福来",
        "matoba_risa": "的场梨沙",
        "matoi_ryuuko": "缠流子",
        "matou_kariya": "间桐雁夜",
        "matou_sakura": "间桐樱",
        "matsubara_kanon": "松原花音",
        "matsumoto_rangiku": "松本乱菊",
        "matsuno_ichimatsu": "松野一松",
        "matsuno_karamatsu": "松野空松",
        "matsuura_kanan": "松浦果南",
        "matsuwa_(kancolle)": "松轮",
        "may_(guilty_gear)": "小遥 | 梅伊",
        "may_(pokemon)": "小遥 | 梅伊",
        "maya_(kancolle)": "摩耶(犮)",
        "maya_fey": "绫里真宵",
        "maya_kai_ni_(kancolle)": "摩耶(犮)改二",
        "mayano_top_gun_(umamusume)": "摩耶重炮",
        "mayuzumi_fuyuko": "黛冬优子",
        "medb_(fate)": "梅芙",
        "medea_(fate)": "Caster",
        "medicine_melancholy": "梅蒂欣·梅兰可莉",
        "medusa_(fate)": "美杜莎",
        "medusa_(lancer)_(fate)": "美杜莎",
        "medusa_(rider)_(fate)": "美杜莎",
        "meer_campbell": "米娅·坎贝尔",
        "megumin": "惠惠",
        "megurine_luka": "巡音流歌",
        "mei_(overwatch)": "美 | 梅依",
        "meiko_(vocaloid)": "MEIKO",
        "meisho_doto_(umamusume)": "名将怒涛",
        "mejiro_ardan_(umamusume)": "目白阿尔丹",
        "mejiro_dober_(umamusume)": "目白多伯",
        "mejiro_mcqueen_(umamusume)": "目白麦昆",
        "mejiro_palmer_(umamusume)": "目白善信",
        "melia_antiqua": "梅莉亚·安提古亚",
        "meltryllis_(fate)": "梅尔特莉莉丝",
        "meltryllis_(swimsuit_lancer)_(fate)": "梅尔特莉莉丝",
        "meltryllis_(swimsuit_lancer)_(first_ascension)_(fate)": "梅尔特莉莉丝",
        "meltryllis_(swimsuit_lancer)_(second_ascension)_(fate)": "梅尔特莉莉丝",
        "melusine_(fate)": "美露莘(梅柳齐娜)",
        "meowscarada": "魔幻假面喵",
        "meowth": "喵喵",
        "mercedes_von_martritz": "梅尔赛德司·冯·马尔特利兹",
        "mercy_(overwatch)": "天使（守望先锋）",
        "merlin_(fate)": "梅林 | 梅琳",
        "merlin_(fate/prototype)": "梅林 | 梅琳",
        "merlin_prismriver": "梅露兰·普莉兹姆利巴",
        "mew_(pokemon)": "梦幻",
        "mewtwo": "超梦",
        "micaiah_(fire_emblem)": "米卡娅",
        "michishio_(kancolle)": "满潮(樠)",
        "midare_toushirou": "乱藤四郎",
        "midna": "米多娜",
        "midori_(blue_archive)": "碧",
        "midoriya_izuku": "绿谷出久",
        "mifune_miyu": "三船美优",
        "mifune_shioriko": "三船栞子",
        "mihono_bourbon_(umamusume)": "美浦波旁",
        "miia_(monster_musume)": "米亚",
        "mika_(blue_archive)": "圣园未花",
        "mika_(girls_und_panzer)": "米卡",
        "mikasa_ackerman": "三笠·阿克曼",
        "mikazuki_(kancolle)": "三日月(檧)",
        "mikazuki_munechika": "三日月宗近",
        "miki_sayaka": "美树沙耶香",
        "mikko_(girls_und_panzer)": "米科",
        "mikuma_(kancolle)": "三隈(狻)",
        "milla_maxwell": "米拉·麦克斯威尔",
        "millia_rage": "米莉亚·蕾姬",
        "mima_(touhou)": "魅魔",
        "mimikyu": "谜拟丘",
        "mimura_kanako": "三村加奈子",
        "minami_kotori": "南小鸟",
        "minamoto_no_raikou_(fate)": "源赖光",
        "minamoto_no_raikou_(swimsuit_lancer)_(fate)": "源赖光",
        "minamoto_sakura": "源樱",
        "minase_iori": "水濑伊织",
        "minato_aqua": "凑阿库娅",
        "minato_aqua_(1st_costume)": "凑阿库娅",
        "minato_aqua_(sailor)": "凑阿库娅",
        "minato_yukina": "凑友希那",
        "minegumo_(kancolle)": "峰云",
        "minna-dietlinde_wilcke": "明娜·迪特林德·威尔克",
        "mio_(xenoblade)": "澪",
        "miorine_rembran": "米奥莉奈·伦布兰",
        "mirko": "兔山留美",
        "misaka_imouto": "御坂妹妹",
        "misaka_mikoto": "御坂美琴",
        "misty_(pokemon)": "小霞",
        "mitaka_asa": "三鹰朝",
        "mitake_ran": "美竹兰",
        "mitsuha_miyamizu": "宫水三叶",
        "mitsumine_yuika": "三峰结华",
        "miura_azusa": "三浦梓",
        "miyabi_(zenless_zone_zero)": "星见雅",
        "miyafuji_yoshika": "宫藤芳佳",
        "miyako_(blue_archive)": "月雪宫子",
        "miyako_(swimsuit)_(blue_archive)": "月雪宫子",
        "miyako_yoshika": "宫古芳香",
        "miyamizu_mitsuha": "宫水三叶",
        "miyamoto_frederica": "宫本芙蕾德莉卡",
        "miyamoto_musashi_(fate)": "宫本武藏",
        "miyamoto_musashi_(swimsuit_berserker)_(fate)": "宫本武藏",
        "miyamoto_musashi_(swimsuit_berserker)_(second_ascension)_(fate)": "宫本武藏",
        "miyanaga_saki": "宫永咲",
        "miyashita_ai": "宫下爱",
        "miyazono_kaori": "宫园薰",
        "miyu_(blue_archive)": "深优",
        "miyu_(swimsuit)_(blue_archive)": "深优",
        "miyu_edelfelt": "美游·艾德费尔特",
        "miyuki_(kancolle)": "深雪(梧)",
        "mizuhashi_parsee": "水桥帕露西",
        "mizuki_(arknights)": "水月",
        "mizunashi_akari": "水无灯里",
        "mizuno_ai": "水野爱",
        "mochizuki_(kancolle)": "望月",
        "mochizuki_anna": "望月杏奈",
        "mococo_abyssgard": "茸茸·阿比斯加德",
        "mococo_abyssgard_(1st_costume)": "茸茸·阿比斯加德",
        "modeus_(helltaker)": "墨狄斯",
        "moe_(blue_archive)": "风仓萌绘",
        "mogami_(kancolle)": "最上(猨)",
        "mogami_shizuka": "最上静香",
        "momo_velia_deviluke": "梦梦·贝莉雅·戴比路克",
        "momoe_nagisa": "百江渚",
        "momoi_(blue_archive)": "才羽桃井",
        "momosuzu_nene": "桃铃音音",
        "mona_(genshin_impact)": "米姆  | 莫娜",
        "monika_(doki_doki_literature_club)": "莫妮卡",
        "monkey_d._luffy": "蒙奇·D·路飞",
        "monokuma": "黑白熊",
        "mononobe_no_futo": "物部布都",
        "moona_hoshinova": "暮娜·惑星诺瓦",
        "moose_(kemono_friends)": "驼鹿",
        "mordred_(fate)": "莫德雷德",
        "mordred_(fate/apocrypha)": "莫德雷德",
        "mordred_(memories_at_trifas)_(fate)": "莫德雷德",
        "mordred_(swimsuit_rider)_(fate)": "莫德雷德",
        "morgan_le_fay_(fate)": "摩根·勒·菲",
        "morgana_(persona_5)": "莫甘娜（堕落天使）",
        "mori_calliope": "森美声",
        "mori_calliope_(1st_costume)": "森美声",
        "mori_calliope_(streetwear)": "森美声",
        "morichika_rinnosuke": "森近霖之助",
        "morikubo_nono": "森久保乃乃",
        "morinaka_kazaki": "森中花咲",
        "morino_rinze": "杜野凛世",
        "morishima_haruka": "森岛遥",
        "moriya_suwako": "洩矢诹访子",
        "moroboshi_kirari": "诸星琪拉莉",
        "morrigan_aensland": "莫莉卡·安斯兰特",
        "mostima_(arknights)": "莫斯提马",
        "motoori_kosuzu": "本居小铃",
        "mountain_(arknights)": "山",
        "mr._c.b._(umamusume)": "千明代表",
        "mudrock_(arknights)": "泥岩",
        "mudrock_(elite_ii)_(arknights)": "泥岩",
        "muelsyse_(arknights)": "缪尔赛思",
        "mukai_takumi": "向井拓海",
        "mumei_(kabaneri)": "无名",
        "murakumo_(kancolle)": "丛 | 丛云",
        "murakumo_kai_ni_(kancolle)": "丛 | 丛云改二",
        "murasa_minamitsu": "村纱水蜜",
        "murasaki_shikibu_(fate)": "紫式部",
        "murasaki_shion": "紫咲诗音",
        "murasaki_shion_(1st_costume)": "紫咲诗音",
        "murasaki_shion_(gothic_lolita)": "紫咲诗音",
        "murasame_(kancolle)": "丛雨 | 村雨",
        "murasame_kai_ni_(kancolle)": "丛雨 | 村雨改二",
        "murata_himeko": "无量塔姬子",
        "murosaki_miyo": "室崎美夜",
        "musashi_(kancolle)": "武藏(鳄)",
        "musashi_kai_ni_(kancolle)": "武藏(鳄)改二",
        "mutsu_(kancolle)": "陆奥(鲛)",
        "mutsuki_(blue_archive)": "浅黄睦月",
        "mutsuki_(kancolle)": "睦月(松)",
        "myoukou_(kancolle)": "妙高(獌)",
        "myrtle_(arknights)": "桃金娘",
        "mysterious_heroine_x_(fate)": "谜之女主角X",
        "mysterious_heroine_x_alter_(fate)": "谜之女主角X〔Alter〕",
        "mysterious_heroine_x_alter_(first_ascension)_(fate)": "谜之女主角X〔Alter〕",
        "mystia_lorelei": "米斯蒂娅·萝蕾拉",
        "mythra_(xenoblade)": "光",
        "nachi_(kancolle)": "那智(狏)",
        "nadia_la_arwall": "娜迪亚·拉·阿尔瓦",
        "naegi_makoto": "苗木诚",
        "nagae_iku": "永江衣玖",
        "naganami_(kancolle)": "长波(苌)",
        "naganami_kai_ni_(kancolle)": "长波(苌)改二",
        "nagara_(kancolle)": "长良(貊)",
        "nagato_(azur_lane)": "长门(鲨)",
        "nagato_(kancolle)": "长门(鲨)",
        "nagato_yuki": "长门有希",
        "nagatoro_hayase": "长瀞早濑",
        "nagatsuki_(kancolle)": "长月(枨)",
        "nagi_(kannagi)": "薙 | 凪",
        "nagisa_(blue_archive)": "桐藤渚",
        "nagisa_kaworu": "渚薰",
        "nahida_(genshin_impact)": "纳西妲",
        "naka_(kancolle)": "那珂(豻)",
        "nakagawa_natsuki": "中川夏纪",
        "nakamura_yuri": "仲村由理",
        "nakano_azusa": "中野梓",
        "nakano_ichika": "中野一花",
        "nakano_itsuki": "中野五月",
        "nakano_miku": "中野三玖",
        "nakano_nino": "中野二乃",
        "nakano_yotsuba": "中野四叶",
        "nakasu_kasumi": "中须霞",
        "nakiri_ayame": "百鬼绫目",
        "nakiri_ayame_(1st_costume)": "百鬼绫目",
        "nakiri_erina": "薙切绘理奈",
        "namazuo_toushirou": "鲶尾藤四郎",
        "nami_(one_piece)": "娜美 | 唤潮鲛姬",
        "nanachi_(made_in_abyss)": "娜娜奇",
        "nanami_chiaki": "七海千秋",
        "nanami_kento": "七海建人",
        "nanami_yachiyo": "七海八千代",
        "nanao_yuriko": "七尾百合子",
        "nanasaki_ai": "七咲逢",
        "nanashi_mumei": "七诗无铭",
        "nanashi_mumei_(1st_costume)": "七诗无铭",
        "naoe_riki": "直枝理树",
        "naomi_(girls_und_panzer)": "直美",
        "narita_brian_(umamusume)": "成田白仁",
        "narita_taishin_(umamusume)": "成田大进",
        "narita_top_road_(umamusume)": "成田路",
        "narmaya_(granblue_fantasy)": "娜尔梅亚",
        "narukami_yuu": "鸣上悠",
        "natalia_(idolmaster)": "娜塔莉亚",
        "natori_(kancolle)": "名取(猽)",
        "natori_sana": "名取纱那",
        "natsu_(blue_archive)": "柚鸟夏",
        "natsu_megumi": "奈津惠",
        "natsuiro_matsuri": "夏色祭",
        "natsuiro_matsuri_(1st_costume)": "夏色祭",
        "natsuki_(doki_doki_literature_club)": "夏树",
        "natsuki_subaru": "菜月昴",
        "natsume_rin": "枣铃",
        "navia_(genshin_impact)": "娜维娅",
        "nazrin": "纳兹琳",
        "nearl_(arknights)": "临光",
        "negev_(girls'_frontline)": "内格夫",
        "nekomata_okayu": "猫又小粥",
        "nekomata_okayu_(1st_costume)": "猫又小粥",
        "nekomata_okayu_(3rd_costume)": "猫又小粥",
        "nekomata_okayu_(oversized_shirt)": "猫又小粥",
        "nekomiya_hinata": "猫宫日向",
        "nelson_(kancolle)": "纳尔逊",
        "nemona_(pokemon)": "妮莫",
        "nemoto_hina": "根元阳菜",
        "nenohi_(kancolle)": "子日",
        "nepgear": "涅普姬雅",
        "neptune_(neptunia)": "涅普迪努",
        "nerissa_ravencroft": "纳瑞莎·雷文克罗夫特",
        "nero_claudius_(fate)": "尼禄·克劳狄乌斯",
        "nero_claudius_(fate/extra)": "尼禄·克劳狄乌斯",
        "neru_(blue_archive)": "美甘尼禄",
        "neru_(bunny)_(blue_archive)": "美甘尼禄",
        "nessa_(pokemon)": "露璃娜",
        "neuvillette_(genshin_impact)": "那维莱特",
        "new_jersey_(azur_lane)": "新泽西",
        "nia_(blade)_(xenoblade)": "尼娅",
        "nia_(xenoblade)": "尼娅",
        "nia_teppelin": "尼娅",
        "nian_(arknights)": "年",
        "nibutani_shinka": "丹生谷森夏",
        "nice_nature_(umamusume)": "优秀素质",
        "nico_robin": "妮可·罗宾",
        "niijima_makoto": "新岛真",
        "nijimura_okuyasu": "虹村亿泰",
        "nikaidou_saki": "二阶堂咲",
        "nikka_edvardine_katajainen": "妮卡·爱德华汀·卡塔雅南",
        "nilou_(genshin_impact)": "妮露",
        "nina_(fire_emblem)": "贝璐卡",
        "ningguang_(genshin_impact)": "凝光",
        "ninomae_ina'nis": "一伊那尔栖",
        "ninomae_ina'nis_(1st_costume)": "一伊那尔栖",
        "ninomiya_asuka": "二宫飞鸟",
        "nishi_kinuyo": "西绢代",
        "nishida_satono": "尔子田里乃",
        "nishikigi_chisato": "锦木千束",
        "nishikino_maki": "西木野真姬",
        "nishimiya_shouko": "西宫硝子",
        "nishino_flower_(umamusume)": "西野花",
        "nishizumi_maho": "西住真穗",
        "nishizumi_miho": "西住美穗",
        "nishizumi_shiho": "西住志穗",
        "nitocris_(fate)": "尼托克丽丝",
        "nitocris_(swimsuit_assassin)_(fate)": "尼托克丽丝",
        "nitta_minami": "新田美波",
        "niwatari_kutaka": "庭渡久侘歌",
        "noa_(blue_archive)": "生盐诺亚",
        "noel_vermillion": "诺爱儿·梵蜜莉欧",
        "noelle_(genshin_impact)": "诺艾尔",
        "noire_(neptunia)": "诺瓦尔",
        "nonna_(girls_und_panzer)": "农娜",
        "nonomi_(blue_archive)": "十六夜野宫",
        "nonomi_(swimsuit)_(blue_archive)": "十六夜野宫",
        "northern_ocean_princess": "北方栖姬",
        "noshiro_(kancolle)": "能代",
        "noumi_kudryavka": "能美·库特莉亚芙卡",
        "nowaki_(kancolle)": "野分",
        "nu-13": "ν-No.13-",
        "nui_sociere": "纽伊·索西艾瑞",
        "nursery_rhyme_(fate)": "童谣",
        "nyarlathotep_(nyaruko-san)": "奈亚子",
        "oberon_(fate)": "须乡伸之（奥伯龙）",
        "oberon_(third_ascension)_(fate)": "须乡伸之（奥伯龙）",
        "oboro_(kancolle)": "胧",
        "octoling_player_character": "章灵",
        "oda_nobukatsu_(fate)": "织田信胜",
        "oda_nobunaga_(fate)": "织田信长",
        "oda_nobunaga_(koha-ace)": "织田信长",
        "ogata_chieri": "绪方智绘里",
        "oguri_cap_(umamusume)": "小栗帽",
        "ohara_mari": "小原鞠莉",
        "ohtsuki_yui": "大槻唯",
        "oikawa_shizuku": "及川雫",
        "oka_asahi": "樱花朝日",
        "okabe_rintarou": "冈部伦太郎",
        "okada_izou_(fate)": "冈田以藏",
        "okazaki_yumemi": "冈崎梦美",
        "okinami_(kancolle)": "冲波",
        "okita_j._souji_(fate)": "冲田总司",
        "okita_souji_(fate)": "冲田总司",
        "okita_souji_(koha-ace)": "冲田总司",
        "okita_souji_alter_(fate)": "冲田总司〔Alter〕",
        "okumura_haru": "奥村春",
        "okusawa_misaki": "奥泽美咲",
        "olga_marie_animusphere": "奥尔加玛丽·阿尼姆斯菲亚",
        "oma_kokichi": "王马小吉",
        "omaru_polka": "尾丸波尔卡",
        "omaru_polka_(1st_costume)": "尾丸波尔卡",
        "onozuka_komachi": "小野塚小町",
        "ooi_(kancolle)": "大井",
        "ookami_mio": "大神澪",
        "ookami_mio_(1st_costume)": "大神澪",
        "ookami_mio_(3rd_costume)": "大神澪",
        "oomuro_sakurako": "大室樱子",
        "ooshio_(kancolle)": "大潮(荙)",
        "ootori_emu": "凤笑梦",
        "ooyodo_(kancolle)": "大淀",
        "oozora_subaru": "大空昴",
        "oozora_subaru_(1st_costume)": "大空昴",
        "oozora_subaru_(work)": "大空昴",
        "orange_pekoe_(girls_und_panzer)": "橙黄白毫",
        "oreki_houtarou": "折木奉太郎",
        "oribe_yasuna": "折部安奈",
        "osakabehime_(fate)": "刑部姬",
        "osaki_amana": "大崎甘奈",
        "osaki_tenka": "大崎甜花",
        "oshida_(girls_und_panzer)": "押田流歌",
        "oshino_ougi": "忍野扇",
        "oshino_shinobu": "忍野忍",
        "otokura_yuuki": "乙仓悠贵",
        "otomachi_una": "音街鳗",
        "otonashi_kotori": "音无小鸟",
        "oumae_kumiko": "黄前久美子",
        "ouro_kronii": "奥罗·克洛尼",
        "ouro_kronii_(1st_costume)": "奥罗·克洛尼",
        "ousaka_shizuku": "樱坂雫",
        "oyama_mahiro": "绪山真寻",
        "oyama_mihari": "绪山美波里",
        "oyashio_(kancolle)": "亲潮(藮)",
        "pachirisu": "帕奇利兹",
        "paimon_(genshin_impact)": "派蒙",
        "palutena": "帕露蒂娜",
        "panty_(psg)": "潘迪",
        "passionlip_(fate)": "帕森莉普",
        "patchouli_knowledge": "帕秋莉·诺蕾姬",
        "paul_bunyan_(fate)": "保罗·班扬",
        "pavolia_reine": "帕沃莉亚·蕾内",
        "pearl_(splatoon)": "真珠 | 珍珠号",
        "pecorine_(princess_connect!)": "佩可莉姆",
        "penny_(pokemon)": "牡丹 | 潘妮",
        "pepperoni_(girls_und_panzer)": "佩帕罗妮",
        "perona": "佩罗娜",
        "perrine_h._clostermann": "佩琳·H·克洛斯特曼",
        "perseus_(azur_lane)": "英仙座",
        "perth_(kancolle)": "珀斯",
        "petra_gurin": "佩特拉·古凛",
        "pharah_(overwatch)": "法老之鹰",
        "phoenix_wright": "成步堂龙一",
        "phosphophyllite": "磷叶石",
        "phosphophyllite_(ll)": "磷叶石",
        "piccolo": "比克",
        "pikachu": "皮卡丘",
        "pipimi": "PIPI美",
        "piplup": "波加曼",
        "pit_(kid_icarus)": "皮特",
        "plana_(blue_archive)": "普拉娜",
        "platelet_(hataraku_saibou)": "血小板",
        "platinum_(arknights)": "白金",
        "platinum_the_trinity": "白金·崔妮蒂",
        "pola_(kancolle)": "波拉",
        "popuko": "POP子",
        "power_(chainsaw_man)": "帕瓦",
        "pramanix_(arknights)": "初雪",
        "princess_daisy": "黛西公主",
        "princess_peach": "桃子公主",
        "princess_zelda": "塞尔达公主",
        "prinz_eugen_(azur_lane)": "欧根亲王",
        "prinz_eugen_(kancolle)": "欧根亲王",
        "prinz_eugen_(unfading_smile)_(azur_lane)": "欧根亲王",
        "producer_(idolmaster)": "制作人",
        "producer_(idolmaster_cinderella_girls_anime)": "制作人",
        "ptilopsis_(arknights)": "白面鸮",
        "purah": "普尔亚",
        "purple_heart_(neptunia)": "绀紫之心",
        "pyra_(pro_swimmer)_(xenoblade)": "焰",
        "pyra_(xenoblade)": "焰",
        "qiqi_(genshin_impact)": "七七",
        "quanxi_(chainsaw_man)": "光熙",
        "queen_elizabeth_(azur_lane)": "伊丽莎白女王",
        "rachel_alucard": "雷其儿·阿尔卡特",
        "ragna_the_bloodedge": "拉格纳·布莱德艾奇",
        "raiden_mei": "雷电芽衣",
        "raiden_mei_(herrscher_of_thunder)": "雷电芽衣",
        "raiden_shogun": "雷电将军",
        "raihan_(pokemon)": "奇巴纳",
        "rainbow_mika": "七川美华",
        "ram_(re:zero)": "拉姆",
        "ramlethal_valentine": "拉姆蕾萨尔·华伦泰",
        "ranka_lee": "兰花·李",
        "raphtalia": "拉芙塔莉雅",
        "raven_(dc)": "渡鸦",
        "razor_(genshin_impact)": "雷泽",
        "rebecca_(cyberpunk)": "蕾贝卡",
        "red_(pokemon)": "赤红",
        "regina_(dokidoki!_precure)": "蕾吉娜",
        "reines_el-melloi_archisorte": "莱妮丝·埃尔梅罗·阿奇佐尔缇",
        "reinforce_zwei": "琳芙斯II",
        "reisa_(blue_archive)": "宇泽玲纱",
        "reisalin_stout": "莱莎琳·斯托特",
        "reisen_udongein_inaba": "铃仙·优昙华院·因幡",
        "reiuji_utsuho": "灵乌路空",
        "reiuji_utsuho_(bird)": "灵乌路空",
        "reizei_mako": "冷泉麻子",
        "rem_(re:zero)": "雷姆",
        "remilia_scarlet": "蕾米莉亚·斯卡雷特",
        "rena_erindel": "蕾娜·艾琳黛尔",
        "rengoku_kyoujurou": "炼狱杏寿郎",
        "rensouhou-chan": "连装炮酱",
        "revy_(black_lagoon)": "莱薇",
        "rex_(xenoblade)": "莱克斯",
        "reze_(chainsaw_man)": "蕾塞",
        "rhea_(fire_emblem)": "蕾雅",
        "rias_gremory": "莉雅丝·吉蒙里",
        "rice_shower_(umamusume)": "米浴",
        "richelieu_(kancolle)": "黎塞留",
        "riesz": "莉斯",
        "rika_(pokemon)": "辛俐",
        "rimuru_tempest": "利姆鲁·特恩佩斯特",
        "rindou_mikoto": "龙胆尊",
        "ringo_(touhou)": "铃瑚",
        "rio_(blue_archive)": "调月莉音",
        "rita_mordio": "莉塔·莫尔帝欧",
        "rita_rossweisse": "丽塔·洛丝薇瑟",
        "riza_hawkeye": "莉莎·霍克艾",
        "ro-500_(kancolle)": "吕500",
        "ro635_(girls'_frontline)": "RO635 | 洛贝拉",
        "robin_(female)_(fire_emblem)": "知更鸟 | 鲁弗莱 | 罗宾",
        "robin_(fire_emblem)": "知更鸟 | 鲁弗莱 | 罗宾",
        "robin_(honkai:_star_rail)": "知更鸟",
        "robin_(male)_(fire_emblem)": "知更鸟 | 鲁弗莱 | 罗宾",
        "roma_(kancolle)": "罗马",
        "romani_archaman": "罗玛尼·阿其曼",
        "roon_(azur_lane)": "罗恩",
        "roronoa_zoro": "罗罗诺亚·索隆",
        "rosa_(arknights)": "鸣依",
        "rosa_(pokemon)": "鸣依",
        "rosa_(tears_of_themis)": "鸣依",
        "rosalina": "罗塞塔",
        "rosaria_(genshin_impact)": "罗莎莉亚",
        "rosehip_(girls_und_panzer)": "蔷薇果",
        "rosmontis_(arknights)": "迷迭香",
        "rouge_the_bat": "露姬",
        "roxie_(pokemon)": "霍米加",
        "roxy_migurdia": "洛琪希",
        "roy_(fire_emblem)": "罗伊",
        "roy_mustang": "罗伊·马斯坦",
        "rpk-16_(girls'_frontline)": "RPK-16 | 蕾娜特 | 恩布拉",
        "ruan_mei_(honkai:_star_rail)": "阮·梅",
        "ruby_rose": "露比·罗丝",
        "rumia": "露米娅",
        "rydia_(ff4)": "莉迪亚",
        "ryougi_shiki": "两仪式",
        "ryu_(street_fighter)": "隆",
        "ryuuguu_rena": "龙宫礼奈",
        "ryuujou_(kancolle)": "龙骧",
        "ryuzaki_kaoru": "龙崎薰",
        "saber_(fate)": "Saber",
        "saber_alter": "Saber Alter",
        "saber_alter_(ver._shinjuku_1999)_(fate)": "Saber Alter",
        "saber_lily": "阿尔托莉雅·潘德拉贡〔Lily〕",
        "sabrina_(pokemon)": "娜姿",
        "sado_(kancolle)": "佐渡",
        "saga_(arknights)": "嵯峨",
        "sage_(dq3)": "贤者",
        "sagiri_(kancolle)": "狭雾",
        "sagisawa_fumika": "鹭泽文香",
        "saigusa_haruka": "三枝叶留佳",
        "saigyouji_yuyuko": "西行寺幽幽子",
        "saihara_shuichi": "最原终一",
        "saijo_juri": "西城树里",
        "sailor_chibi_moon": "水手小月亮",
        "sailor_jupiter": "水手木星",
        "sailor_mars": "水手火星",
        "sailor_mercury": "水手水星",
        "sailor_moon": "水手月亮",
        "sailor_saturn": "水手土星",
        "sailor_venus": "水手金星",
        "saionji_hiyoko": "西园寺日寄子",
        "saitama_(one-punch_man)": "琦玉",
        "sajo_yukimi": "佐城雪美",
        "sakamata_chloe": "沙花叉库洛艾",
        "sakamata_chloe_(1st_costume)": "沙花叉库洛艾",
        "sakata_gintoki": "坂田银时",
        "sakata_kintoki_(fate)": "坂田金时",
        "sakawa_(kancolle)": "酒匂(貄)",
        "saki_(blue_archive)": "空井咲",
        "saki_(swimsuit)_(blue_archive)": "空井咲",
        "sakuma_mayu": "佐久间麻由",
        "sakura_bakushin_o_(umamusume)": "樱花进王",
        "sakura_chiyo": "佐仓千代",
        "sakura_chiyono_o_(umamusume)": "樱花千代王",
        "sakura_futaba": "佐仓双叶",
        "sakura_kyoko": "佐仓杏子",
        "sakura_miko": "樱巫女",
        "sakura_miko_(1st_costume)": "樱巫女",
        "sakura_miko_(casual)": "樱巫女",
        "sakuragi_mano": "樱木真乃",
        "sakurai_momoka": "樱井桃华",
        "sakurajima_mai": "樱岛麻衣",
        "sakurako_(blue_archive)": "歌住樱子",
        "sakuramori_kaori": "樱守歌织",
        "sakurauchi_riko": "樱内梨子",
        "samidare_(kancolle)": "五月雨",
        "samus_aran": "萨姆斯·亚兰",
        "sanageyama_uzu": "猿投山涡",
        "sangonomiya_kokomi": "珊瑚宫心海",
        "saniwa_(touken_ranbu)": "审神者",
        "santa_claus": "圣诞老人",
        "sanya_v._litvyak": "萨妮娅·V·利特维亚克",
        "saori_(blue_archive)": "锭前纱织",
        "saotome_alto": "早乙女阿尔特",
        "saotome_ranma": "早乙女乱马",
        "saratoga_(kancolle)": "萨拉托加",
        "saren_(princess_connect!)": "佐佐木咲恋",
        "saria_(arknights)": "塞雷娅",
        "sasaki_chie": "佐佐木千枝",
        "sasaki_saku": "笹木咲",
        "satake_minako": "佐竹美奈子",
        "satanichia_kurumizawa_mcdowell": "胡桃泽·萨塔妮娅·麦克道威尔",
        "saten_ruiko": "佐天泪子",
        "sato_shin": "佐藤心",
        "satonaka_chie": "里中千枝",
        "satono_diamond_(umamusume)": "里见光钻",
        "satou_kazuma": "佐藤和真",
        "satsuki_(kancolle)": "皋月",
        "sawa_azusa": "泽梓",
        "sawamura_spencer_eriri": "泽村·斯潘塞·英梨梨",
        "sayori_(doki_doki_literature_club)": "纱世里",
        "sayu_(genshin_impact)": "早柚",
        "sazanami_(kancolle)": "涟",
        "scaramouche_(genshin_impact)": "散兵",
        "scathach_(fate)": "斯卡哈（FGO）",
        "scathach_(piercing_bunny)_(fate)": "斯卡哈（FGO）",
        "scathach_(swimsuit_assassin)_(fate)": "斯卡哈（FGO）",
        "scathach_skadi_(fate)": "斯卡哈·斯卡蒂",
        "scheherazade_(fate)": "山鲁佐德",
        "schwarz_(arknights)": "黑",
        "scorbunny": "炎兔儿",
        "seaport_princess": "港湾栖姬",
        "seele_(honkai:_star_rail)": "希儿",
        "seele_vollerei": "希儿·芙乐艾",
        "sei_shounagon_(fate)": "清少纳言",
        "seia_(blue_archive)": "百合园圣娅",
        "seiran_(touhou)": "清兰",
        "seiren_(suite_precure)": "赛莲",
        "seiun_sky_(umamusume)": "青云天空",
        "sekibanki": "赤蛮奇",
        "selene_(pokemon)": "美月",
        "semiramis_(fate)": "赛米拉米斯",
        "sendai_(kancolle)": "川内(貆)",
        "sendai_hakurei_no_miko": "先代巫女",
        "sendai_kai_ni_(kancolle)": "川内(貆)改二",
        "sengoku_nadeko": "千石抚子",
        "senji_muramasa_(fate)": "千子村正",
        "senjougahara_hitagi": "战场原黑仪",
        "senkawa_chihiro": "千川千寻",
        "senketsu": "鲜血 (斩服少女)",
        "sensei_(blue_archive)": "老师 (蔚蓝档案)",
        "sento_isuzu": "千斗五十铃",
        "sephiroth": "萨菲罗斯",
        "serena_(pokemon)": "莎莉娜 | 瑟妮娅 | 塞瑞娜",
        "serika_(blue_archive)": "黑见芹香",
        "serina_(blue_archive)": "鹫见芹娜",
        "serizawa_asahi": "芹泽朝阳",
        "serval_(kemono_friends)": "薮猫",
        "sessyoin_kiara": "杀生院祈荒",
        "seto_kousuke": "濑户幸助",
        "shadow_the_hedgehog": "夏特",
        "shameimaru_aya": "射命丸文",
        "shampoo_(ranma_1/2)": "珊璞",
        "shana": "夏娜",
        "shanghai_doll": "上海人偶",
        "shantae": "桑塔",
        "sheffield_(azur_lane)": "谢菲尔德",
        "shenhe_(genshin_impact)": "申鹤",
        "sheryl_nome": "雪露·诺姆",
        "shibuya_kanon": "涩谷香音",
        "shibuya_rin": "涩谷凛",
        "shidare_hotaru": "枝垂萤",
        "shigure_(blue_archive)": "时雨",
        "shigure_(kancolle)": "时雨",
        "shigure_kai_ni_(kancolle)": "时雨改二",
        "shigure_ui_(vtuber)": "时雨羽衣",
        "shihouin_yoruichi": "四枫院夜一",
        "shiina_mashiro": "椎名真白",
        "shiina_yuika": "椎名唯华",
        "shijou_takane": "四条贵音",
        "shikanoin_heizou": "鹿野院平藏",
        "shiki_eiki": "四季映姬·亚玛萨那度",
        "shikinami_(kancolle)": "敷波",
        "shima_rin": "志摩凛",
        "shimada_arisu": "岛田爱里寿",
        "shimada_chiyo": "岛田千代",
        "shimakaze_(kancolle)": "岛风(芒)",
        "shimamura_uzuki": "岛村卯月",
        "shinano_(azur_lane)": "信浓",
        "shining_(arknights)": "闪灵",
        "shinjou_akane": "新条茜",
        "shinki_(touhou)": "神绮",
        "shinku": "真红",
        "shinomiya_kaguya": "四宫辉夜",
        "shinonome_akito": "东云彰人",
        "shinonome_ena": "东云绘名",
        "shinonome_nano": "东云名乃",
        "shinshuu_maru_(kancolle)": "神州丸",
        "shiomi_kotone": "汐见琴音",
        "shiomi_syuko": "盐见周子",
        "shiori_novella": "诗织·诺薇拉",
        "shiori_novella_(1st_costume)": "诗织·诺薇拉",
        "shirai_kuroko": "白井黑子",
        "shirakami_fubuki": "白上吹雪",
        "shirakami_fubuki_(1st_costume)": "白上吹雪",
        "shiranui_(kancolle)": "不知火(蒲)",
        "shiranui_flare": "不知火芙蕾雅",
        "shiranui_mai": "不知火舞",
        "shirasagi_chisato": "白鹭千圣",
        "shirasaka_koume": "白坂小梅",
        "shirase_sakuya": "白濑咲耶",
        "shiratsuyu_(kancolle)": "白露(梿)",
        "shiratsuyu_kai_ni_(kancolle)": "白露(梿)改二",
        "shirayuki_(kancolle)": "白雪(杉)",
        "shirayuki_chiyo": "白雪千夜",
        "shirogane_naoto": "白钟直斗",
        "shirogane_noel": "白银诺艾尔",
        "shirogane_noel_(1st_costume)": "白银诺艾尔",
        "shirogane_noel_(casual)": "白银诺艾尔",
        "shiroko_(blue_archive)": "砂狼白子",
        "shiroko_(swimsuit)_(blue_archive)": "砂狼白子",
        "shiroko_terror_(blue_archive)": "砂狼白子·色彩",
        "shishiro_botan": "狮白牡丹",
        "shishiro_botan_(1st_costume)": "狮白牡丹",
        "shiver_(splatoon)": "Shiver",
        "shizuka_rin": "静凛",
        "shoebill_(kemono_friends)": "鲸头鹳",
        "shokudaikiri_mitsutada": "烛台切光忠",
        "shokuhou_misaki": "食蜂操祈",
        "shorekeeper_(wuthering_waves)": "守岸人",
        "shouhou_(kancolle)": "祥凤(鹞)",
        "shoukaku_(azur_lane)": "翔鹤",
        "shoukaku_(kancolle)": "翔鹤",
        "shun_(blue_archive)": "春原瞬",
        "shun_(small)_(blue_archive)": "春原瞬",
        "shuro_(blue_archive)": "箭吹棕榈",
        "shuten_douji_(fate)": "酒吞童子",
        "siege_(arknights)": "推进之王",
        "signum": "希格纳姆",
        "silence_suzuka_(umamusume)": "无声铃鹿",
        "silva_(granblue_fantasy)": "席尔瓦",
        "silver_(pokemon)": "小银",
        "silver_fox_(kemono_friends)": "银狐",
        "silver_wolf_(honkai:_star_rail)": "银狼",
        "silverash_(arknights)": "银灰",
        "simon_(ttgl)": "西蒙",
        "sinon": "诗乃",
        "sirius_(azur_lane)": "天狼星",
        "sirius_(azure_horizons)_(azur_lane)": "天狼星",
        "sirius_(scorching-hot_seirios)_(azur_lane)": "天狼星",
        "sirius_symboli_(umamusume)": "天狼星象征",
        "siro_(dennou_shoujo_youtuber_siro)": "电脑少女小白",
        "sister_claire": "修女克蕾雅",
        "skadi_(arknights)": "斯卡蒂",
        "skadi_(waverider)_(arknights)": "斯卡蒂",
        "skyla_(pokemon)": "风露",
        "smart_falcon_(umamusume)": "醒目飞鹰",
        "soga_no_tojiko": "苏我屠自古",
        "sol_badguy": "索尔·巴得凯",
        "son_gohan": "孙悟饭",
        "son_goku": "孙悟空",
        "sona_(league_of_legends)": "娑娜（琴瑟仙女）",
        "sonia_(pokemon)": "索妮亚",
        "sonia_nevermind": "索尼娅·内瓦曼德",
        "sonic_the_hedgehog": "刺猬索尼克",
        "sonoda_chiyoko": "园田智代子",
        "sonoda_umi": "园田海未",
        "sonozaki_mion": "园崎魅音",
        "sonozaki_shion": "园崎诗音",
        "sonya_(kill_me_baby)": "索妮娅",
        "sora_(arknights)": "空 | 小空 | 索拉",
        "sora_(kingdom_hearts)": "空 | 小空 | 索拉",
        "sora_ginko": "空银子",
        "soraka_(league_of_legends)": "索拉卡（众星之子）",
        "sorceress_(dragon's_crown)": "女巫",
        "sothis_(fire_emblem)": "苏谛斯",
        "souryuu_(kancolle)": "苍龙(蛟)",
        "souryuu_asuka_langley": "惣流·明日香·兰格雷",
        "souseiseki": "苍星石",
        "south_dakota_(kancolle)": "南达科他",
        "sparkle_(honkai:_star_rail)": "花火",
        "special_week_(umamusume)": "特别周",
        "specter_(arknights)": "幽灵鲨",
        "spider-man": "蜘蛛侠",
        "springfield_(girls'_frontline)": "春田",
        "st._louis_(azur_lane)": "圣路易斯",
        "st._louis_(luxurious_wheels)_(azur_lane)": "圣路易斯",
        "st_ar-15_(girls'_frontline)": "ST AR-15 | 阿斯缇亚",
        "star_sapphire": "斯塔萨菲雅",
        "stark_(sousou_no_frieren)": "休塔尔克",
        "stelle_(honkai:_star_rail)": "星 (星穹铁道)",
        "steven_stone": "大吾",
        "stheno_(fate)": "斯忒诺",
        "stocking_(psg)": "史朵巾",
        "subaru_nakajima": "昴·中岛",
        "sucrose_(genshin_impact)": "砂糖",
        "sucy_manbavaran": "苏西·曼芭芭拉",
        "sugiura_ayano": "杉浦绫乃",
        "suigintou": "水银灯",
        "suiseiseki": "翠星石",
        "sukoya_kana": "健屋花那",
        "sukuna_shinmyoumaru": "少名针妙丸",
        "suletta_mercury": "斯莱塔·墨丘利",
        "sunazuka_akira": "砂冢明",
        "sunday_(honkai:_star_rail)": "星期日",
        "sunny_milk": "桑尼米尔克",
        "suomi_(girls'_frontline)": "索米",
        "suou_momoko": "周防桃子",
        "super_creek_(umamusume)": "超级溪流",
        "super_sonico": "超级索尼子",
        "surtr_(arknights)": "史尔特尔",
        "sussurro_(arknights)": "苏苏洛",
        "suzuhara_lulu": "铃原露露",
        "suzuka_gozen_(fate)": "铃鹿御前",
        "suzukaze_(kancolle)": "凉风",
        "suzukaze_aoba": "凉风青叶",
        "suzumiya_haruhi": "凉宫春日",
        "suzuran_(arknights)": "铃兰",
        "suzutsuki_(kancolle)": "凉月(栎)",
        "suzuya_(kancolle)": "铃谷(狺)",
        "sweep_tosho_(umamusume)": "东商变革",
        "swire_(arknights)": "诗怀雅",
        "sylphiette_(mushoku_tensei)": "希露菲叶特",
        "sylveon": "仙子伊布",
        "symboli_rudolf_(umamusume)": "鲁道夫象征",
        "t.m._opera_o_(umamusume)": "好歌剧",
        "ta-class_battleship": "战舰TA级",
        "tachibana_arisu": "橘爱丽丝",
        "tachibana_hibiki_(symphogear)": "立花响",
        "tachibana_kanade": "立华奏",
        "tada_riina": "多田李衣菜",
        "taigei_(kancolle)": "大鲸",
        "taihou_(azur_lane)": "大凤(鹩)",
        "taihou_(enraptured_companion)_(azur_lane)": "大凤(鹩)",
        "taihou_(kancolle)": "大凤(鹩)",
        "taiki_shuttle_(umamusume)": "大树快车",
        "tainaka_ritsu": "田井中律",
        "takagaki_kaede": "高垣枫",
        "takamachi_nanoha": "高町奈叶",
        "takamaki_anne": "高卷杏",
        "takami_chika": "高海千歌",
        "takamiya_rion": "鹰宫莉音",
        "takamori_aiko": "高森蓝子",
        "takanami_(kancolle)": "高波",
        "takanashi_kiara": "小鸟游琪亚拉",
        "takanashi_kiara_(1st_costume)": "小鸟游琪亚拉",
        "takanashi_kiara_(casual)": "小鸟游琪亚拉",
        "takanashi_rikka": "小鸟游六花",
        "takane_lui": "鹰岭露依",
        "takane_lui_(1st_costume)": "鹰岭露依",
        "takao_(azur_lane)": "高雄",
        "takao_(kancolle)": "高雄",
        "takara_miyuki": "高良美幸",
        "takarada_rikka": "宝多六花",
        "takasaki_yuu": "高咲侑",
        "takatsuki_yayoi": "高槻弥生",
        "takeba_yukari": "岳羽由加莉",
        "takebe_saori": "武部沙织",
        "takei_hisa": "竹井久",
        "takimoto_hifumi": "泷本日富美",
        "takina_inoue": "井之上泷奈",
        "takumi_(fire_emblem)": "拓海",
        "tama_(kancolle)": "多摩",
        "tamaki_iroha": "环彩羽",
        "tamamo_(fate)": "玉藻前",
        "tamamo_cat_(fate)": "玉藻猫",
        "tamamo_cross_(umamusume)": "玉藻十字",
        "tamamo_no_mae_(fate/extra)": "玉藻前",
        "tamamo_no_mae_(swimsuit_lancer)_(fate)": "玉藻前",
        "tamura_yuri": "田村百合",
        "tanaka_kotoha": "田中琴叶",
        "tanaka_mamimi": "田中摩美美",
        "taneshima_popura": "种岛白杨",
        "tang_keke": "唐可可",
        "tanikaze_(kancolle)": "谷风(栭)",
        "taokaka": "桃卡卡",
        "tartaglia_(genshin_impact)": "「公子」达达利亚",
        "tashkent_(kancolle)": "塔什干",
        "tatara_kogasa": "多多良小伞",
        "tateyama_ayano": "楯山文乃",
        "tatsumi_kanji": "巽完二",
        "tatsuta_(kancolle)": "龙田",
        "teana_lanster": "蒂安娜·兰斯达",
        "tedeza_rize": "天天座理世",
        "teireida_mai": "丁礼田舞",
        "tendou_akane": "天道茜",
        "tenjou_utena": "天上欧蒂娜",
        "tenjouin_asuka": "天上院明日香",
        "tenkyuu_chimata": "天弓千亦",
        "tenma_tsukasa": "天马司",
        "tennouji_rina": "天王寺璃奈",
        "tenryuu_(kancolle)": "天龙",
        "tenryuu_kai_ni_(kancolle)": "天龙改二",
        "terra_branford": "蒂娜",
        "teruzuki_(kancolle)": "照月",
        "texas_(arknights)": "德克萨斯",
        "tharja_(fire_emblem)": "萨利娅",
        "theresa_apocalypse": "德丽莎·阿波卡利斯",
        "thoma_(genshin_impact)": "托马",
        "tifa_lockhart": "蒂法·洛克哈特",
        "tighnari_(genshin_impact)": "提纳里",
        "tiki_(adult)_(fire_emblem)": "芝琪",
        "tiki_(fire_emblem)": "芝琪",
        "tiki_(young)_(fire_emblem)": "芝琪",
        "todo_yurika": "藤堂百合香",
        "todoroki_shouto": "轰焦冻",
        "toga_himiko": "渡我被身子",
        "tohno_akiha": "远野秋叶",
        "tohno_shiki": "远野志贵",
        "tohru_(maidragon)": "托尔",
        "tohsaka_rin": "远坂凛",
        "tohsaka_tokiomi": "远坂时臣",
        "tokai_teio_(umamusume)": "东海帝王",
        "toki_(blue_archive)": "飞鸟马时",
        "toki_(bunny)_(blue_archive)": "鸨",
        "tokiko_(touhou)": "朱鹭子",
        "tokino_sora": "时乃空",
        "tokisaki_kurumi": "时崎狂三",
        "tokitsukaze_(kancolle)": "时津风",
        "tokoro_megumi": "所惠美",
        "tokoyami_towa": "常暗永远",
        "tokoyami_towa_(1st_costume)": "常暗永远",
        "tokoyami_towa_(jirai_kei)": "常暗永远",
        "tomimi_(arknights)": "特米米",
        "tomioka_giyuu": "富冈义勇",
        "tomoe_gozen_(fate)": "巴御前",
        "tomoe_gozen_(swimsuit_saber)_(fate)": "巴御前",
        "tomoe_mami": "巴麻美",
        "tone_(kancolle)": "利根",
        "tony_tony_chopper": "多尼多尼·乔巴",
        "toramaru_shou": "寅丸星",
        "tosen_jordan_(umamusume)": "东瀛佐敦",
        "toshinou_kyouko": "岁纳京子",
        "totoki_airi": "十时爱梨",
        "toudou_shimako": "藤堂志摩子",
        "touhoku_kiritan": "东北切蒲英",
        "touhoku_zunko": "东北俊子",
        "toujou_nozomi": "东条希",
        "toutetsu_yuuma": "饕餮尤魔",
        "touwa_erio": "藤和艾莉欧",
        "toyokawa_fuka": "丰川风花",
        "toyosatomimi_no_miko": "丰聪耳神子",
        "tracer_(overwatch)": "猎空",
        "trafalgar_law": "特拉法尔加·罗",
        "trailblazer_(honkai:_star_rail)": "开拓者 (星穹铁道)",
        "trainer_(umamusume)": "训练员 (赛马娘)",
        "trish_una": "特里休·乌纳",
        "tsubaki_(blue_archive)": "春日椿",
        "tsujino_akari": "辻野朱里",
        "tsukino_mito": "月之美兔",
        "tsukino_mito_(1st_costume)": "月之美兔",
        "tsukino_usagi": "月野兔",
        "tsukioka_kogane": "月冈恋钟",
        "tsukumo_benben": "九十九弁弁",
        "tsukumo_sana": "九十九佐命",
        "tsukumo_yatsuhashi": "九十九八桥",
        "tsukuyomi_shirabe": "月读调",
        "tsumiki_mikan": "罪木蜜柑",
        "tsunade_(naruto)": "纲手",
        "tsunomaki_watame": "角卷绵芽",
        "tsunomaki_watame_(1st_costume)": "角卷绵芽",
        "tsurugi_(blue_archive)": "剑先鹤城",
        "tsurumaki_kokoro": "弦卷心",
        "tsurumaki_maki": "弦卷真纪",
        "tsurumaru_kuninaga": "鹤丸国永",
        "tsuruya": "鹤屋",
        "tsushima_(kancolle)": "对马",
        "tsushima_yoshiko": "津岛善子",
        "tsuyuri_kanao": "栗花落香奈乎",
        "twilight_(spy_x_family)": "红城永久（赤红天使）",
        "twin_turbo_(umamusume)": "双涡轮",
        "type_95_(girls'_frontline)": "95式 | 黛烟",
        "u-511_(kancolle)": "U-511",
        "uchi_emiri": "内笑美莉",
        "uchiha_sasuke": "宇智波佐助",
        "udagawa_tomoe": "宇田川巴",
        "uehara_ayumu": "上原步梦",
        "uehara_himari": "上原绯玛丽",
        "uesugi_fuutarou": "上杉风太郎",
        "ui_(blue_archive)": "古关忧",
        "ui_(swimsuit)_(blue_archive)": "古关忧",
        "uiharu_kazari": "初春饰利",
        "ujimatsu_chiya": "宇治松千夜",
        "ultimate_madoka": "圆神 (鹿目圆)",
        "umbreon": "月亮伊布",
        "umikaze_(kancolle)": "海风(菪)",
        "ump45_(girls'_frontline)": "UMP45 | 莱娅",
        "ump9_(girls'_frontline)": "UMP9 | 莱娜",
        "uni_(neptunia)": "优尼",
        "unicorn_(azur_lane)": "独角兽",
        "unryuu_(kancolle)": "云龙",
        "unzan": "云山",
        "urakaze_(kancolle)": "浦风(槆)",
        "uraraka_ochako": "丽日御茶子",
        "uruha_rushia": "润羽露西娅",
        "uruha_rushia_(1st_costume)": "润羽露西娅",
        "uruha_rushia_(3rd_costume)": "润羽露西娅",
        "uryuu_ryuunosuke": "雨生龙之介",
        "usada_hikaru": "拉比安露斯",
        "usada_pekora": "兔田佩克拉",
        "usada_pekora_(1st_costume)": "兔田佩克拉",
        "usami_renko": "宇佐见莲子",
        "usami_sumireko": "宇佐见堇子",
        "ushio_(kancolle)": "潮",
        "ushiromiya_battler": "右代宫战人",
        "ushiwakamaru_(fate)": "牛若丸",
        "ushizaki_urumi": "牛崎润美",
        "utage_(arknights)": "宴",
        "utsugi_yuuki": "宇津木优季",
        "utsumi_erice": "宇津见绘里濑",
        "uzaki_hana": "宇崎花",
        "uzaki_tsuki": "宇崎月",
        "uzuki_(kancolle)": "卯月(楙)",
        "uzumaki_naruto": "漩涡鸣人",
        "valkyrie_(fate)": "瓦尔基里",
        "vampy": "斑比",
        "van_gogh_(fate)": "梵高",
        "vaporeon": "水伊布",
        "vegeta": "贝吉塔",
        "venti_(genshin_impact)": "温迪",
        "verniy_(kancolle)": "信赖 (响改二)",
        "vert_(neptunia)": "贝露",
        "vi_(league_of_legends)": "蔚（皮城执法官）",
        "victor_(pokemon)": "小胜",
        "vikala_(granblue_fantasy)": "碧卡拉",
        "violet_evergarden": "薇尔莉特·伊芙加登",
        "vira_(granblue_fantasy)": "维拉",
        "vita_(nanoha)": "维塔 | 薇塔",
        "vivio": "高町薇薇欧",
        "vladilena_milize": "芙拉蒂蕾娜·米利杰",
        "vodka_(umamusume)": "伏特加",
        "vyrn_(granblue_fantasy)": "碧",
        "w_(arknights)": "维什戴尔",
        "wa2000_(girls'_frontline)": "WA2000 | 玛绮朵",
        "wakaba_(kancolle)": "若叶(楉)",
        "wakamo_(blue_archive)": "狐坂若藻",
        "wakasagihime": "若鹭姬",
        "wanderer_(genshin_impact)": "流浪者",
        "warrior_of_light_(ff14)": "光之战士 (FF14)",
        "warspite_(kancolle)": "厌战",
        "watanabe_you": "渡边曜",
        "watatsuki_no_toyohime": "绵月丰姬",
        "watatsuki_no_yorihime": "绵月依姬",
        "watson_amelia": "阿米莉亚·华生",
        "watson_amelia_(1st_costume)": "阿米莉亚·华生",
        "wattson_(apex_legends)": "沃特森",
        "waver_velvet": "韦伯·维尔维特",
        "weiss_schnee": "魏丝·雪倪",
        "whislash_(arknights)": "鞭刃",
        "widowmaker_(overwatch)": "黑百合",
        "winning_ticket_(umamusume)": "胜利奖券",
        "winry_rockbell": "温莉·洛克贝尔",
        "wise_(zenless_zone_zero)": "哲 (绝区零)",
        "wiz_(konosuba)": "维兹",
        "wo-class_aircraft_carrier": "空母WO级",
        "wraith_(apex_legends)": "恶灵",
        "wriggle_nightbug": "莉格露·奈特巴格",
        "wriothesley_(genshin_impact)": "莱欧斯利",
        "wu_zetian_(fate)": "武则天",
        "wuxian_(the_legend_of_luoxiaohei)": "无限",
        "xenovia_quarta": "洁诺薇亚·夸塔",
        "xiangling_(genshin_impact)": "香菱",
        "xianyun_(genshin_impact)": "闲云",
        "xiao_(genshin_impact)": "魈",
        "xingqiu_(genshin_impact)": "行秋",
        "xuangzang_sanzang_(fate)": "玄奘",
        "y'shtola_rhul": "雅·修特拉·路尔",
        "yae_miko": "八重神子",
        "yae_sakura": "八重樱",
        "yagami_hayate": "八神疾风",
        "yagen_toushirou": "药研藤四郎",
        "yagokoro_eirin": "八意永琳",
        "yahagi_(kancolle)": "矢矧",
        "yakumo_ran": "八云蓝",
        "yakumo_yukari": "八云紫",
        "yamada_anna": "山田杏奈",
        "yamada_elf": "山田妖精（艾蜜莉·格兰杰）",
        "yamada_ryo": "山田凉",
        "yamagishi_fuuka": "山岸风花",
        "yamagumo_(kancolle)": "山云",
        "yamakaze_(kancolle)": "山风(杣)",
        "yamamura_sadako": "山村贞子",
        "yamashiro_(azur_lane)": "山城(鲼)",
        "yamashiro_(kancolle)": "山城(鲼)",
        "yamato-no-kami_yasusada": "大和守安定",
        "yamato_(kancolle)": "大和",
        "yamato_(one_piece)": "大和",
        "yanfei_(genshin_impact)": "烟绯",
        "yang_guifei_(fate)": "杨贵妃",
        "yang_guifei_(second_ascension)_(fate)": "杨贵妃",
        "yang_xiao_long": "阳小龙",
        "yaoyorozu_momo": "八百万百",
        "yasaka_kanako": "八坂神奈子",
        "yatadera_narumi": "矢田寺成美",
        "yayoi_(kancolle)": "弥生",
        "yazawa_nico": "矢泽妮可",
        "yelan_(genshin_impact)": "夜兰",
        "yi_sang_(project_moon)": "李箱",
        "yin_(darker_than_black)": "银",
        "ymir_(shingeki_no_kyojin)": "优米尔",
        "yoimiya_(genshin_impact)": "宵宫",
        "yoisaki_kanade": "宵崎奏",
        "yoko_littner": "优子",
        "yokoyama_nao": "横山奈绪",
        "yor_briar": "约尔·福杰",
        "yorigami_jo'on": "依神女苑",
        "yorigami_shion": "依神紫苑",
        "yorita_yoshino": "依田芳乃",
        "yoroizuka_mizore": "铠冢霙",
        "yoru_(chainsaw_man)": "夜（战争恶魔）",
        "yorumi_rena": "夜见蕾娜",
        "yoshida_yuuko_(machikado_mazoku)": "吉田优子",
        "yoshikawa_chinatsu": "吉川千夏",
        "yoshikawa_yuuko": "吉川优子",
        "yoshizawa_kasumi": "芳泽霞",
        "yowane_haku": "弱音白",
        "yozora_mel": "夜空梅露",
        "yu_mei-ren_(fate)": "虞美人",
        "yuel_(granblue_fantasy)": "尤艾尔",
        "yuffie_kisaragi": "尤菲·如月",
        "yui_(angel_beats!)": "由依 | 结衣",
        "yui_(princess_connect!)": "由依 | 结衣",
        "yuigahama_yui": "由比滨结衣",
        "yukihana_lamy": "雪花菈米",
        "yukihana_lamy_(1st_costume)": "雪花菈米",
        "yukikaze_(kancolle)": "雪风(莲)",
        "yukimura_aoi": "雪村葵",
        "yukine_chris": "雪音克莉丝",
        "yukino_yukinoshita": "雪之下雪乃",
        "yukinoshita_yukino": "雪之下雪乃",
        "yukoku_kiriko": "幽谷雾子",
        "yumeko_(touhou)": "梦子",
        "yumemi_riamu": "梦见璃亚梦",
        "yumi_(senran_kagura)": "雪泉",
        "yun_jin_(genshin_impact)": "云堇",
        "yuna_(ff10)": "尤娜 | 优奈",
        "yuni_(princess_connect!)": "尤妮",
        "yunyun_(konosuba)": "悠悠",
        "yura_(kancolle)": "由良(㹨)",
        "yuri_(doki_doki_literature_club)": "优里",
        "yuri_lowell": "由利·罗威尔",
        "yuri_sakazaki": "坂崎百合",
        "yusa_kozue": "游佐梢",
        "yuubari_(kancolle)": "夕张(狐)",
        "yuudachi_(azur_lane)": "夕立",
        "yuudachi_(kancolle)": "夕立",
        "yuudachi_kai_ni_(kancolle)": "夕立改二",
        "yuugumo_(kancolle)": "夕云",
        "yuuka_(blue_archive)": "早濑优香",
        "yuuka_(track)_(blue_archive)": "早濑优香",
        "yuuki_(princess_connect!)": "佑树",
        "yuuki_(sao)": "佑树",
        "yuuki_asuna": "结城明日奈",
        "yuuki_haru": "结城晴",
        "yuuki_makoto_(persona_3)": "结城理",
        "yuuki_mikan": "结城美柑",
        "yuuki_setsuna_(love_live!)": "优木雪菜",
        "yuuri_(shoujo_shuumatsu_ryokou)": "优里",
        "yuzu_(blue_archive)": "柚",
        "yuzuki_choco": "癒月巧可",
        "yuzuki_yukari": "结月缘",
        "yuzuriha_inori": "楪祈",
        "z23_(azur_lane)": "Z23",
        "zara_(azur_lane)": "扎拉",
        "zara_(kancolle)": "扎拉",
        "zara_(poolside_coincidence)_(azur_lane)": "扎拉",
        "zero_two_(darling_in_the_franxx)": "02 (DARLING)",
        "zeta_(granblue_fantasy)": "泽塔",
        "zhongli_(genshin_impact)": "钟离",
        "zhu_yuan": "朱鸢",
        "zima_(arknights)": "凛冬",
        "zooey_(granblue_fantasy)": "佐伊",
        "zuihou_(kancolle)": "瑞凤",
        "zuikaku_(azur_lane)": "瑞鹤",
        "zuikaku_(kancolle)": "瑞鹤",
        "zundamon": "俊达萌"
    ]
}
