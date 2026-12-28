import Foundation
import CoreGraphics
import AppKit
@preconcurrency import Vision

// MARK: - 端侧贝叶斯数量惯性护盾、三维画风排斥与多源上游搜索方向制导引擎

public enum DislikeSteeringEngine {

    /// 已反序列化的活跃排斥画风视觉原型封装（跨异步任务只读共享）
    public struct ResolvedVisualPrototype: @unchecked Sendable {
        public let proto: NegativeVisualStylePrototype
        public let print: VNFeaturePrintObservation?
        public let strength: Double

        public init(proto: NegativeVisualStylePrototype, print: VNFeaturePrintObservation?, strength: Double) {
            self.proto = proto
            self.print = print
            self.strength = strength
        }
    }

    /// 专用串行 Vision 特征提取队列：
    /// 彻底将 VNImageRequestHandler.perform 内部同步信号量（VNControlledCapacityTasksQueue）与 Swift Cooperative Thread Pool 隔离，
    /// 杜绝多任务并发阻塞协作式线程池引发全局 async/await 死锁。
    private static let visionFeaturePrintQueue = DispatchQueue(
        label: "com.aurawall.dislike.vision.featureprint",
        qos: .utility
    )

    // MARK: - 1. 基于本地壁纸数量与收藏质量的连续贝叶斯惯性护盾

    /// 根据某特征在本地图库中的真实正证据质量 M_pos (普通张数*1.0 + 收藏张数*3.0) 计算连续先验惯性护盾厚度
    /// - 本地 0 张: S_prior = 0.80（极敏锐，点 1~2 次即触发搜索绕行）
    /// - 本地 2 张普通图: S_prior ≈ 3.39
    /// - 本地 15 张含收藏: S_prior ≈ 9.2
    /// - 本地 50 张重度收藏: S_prior ≥ 14.5（深厚护盾，避免误伤本命角色并将排斥信号自动导向画风层）
    public static func bayesianPriorShield(positiveMass: Double) -> Double {
        let m = max(0.0, positiveMass)
        return 0.80 + 1.20 * log(1.0 + m) + 0.90 * sqrt(m)
    }

    /// 查询给定概念在本地正画像中的正证据质量 M_pos
    public static func lookupPositiveMass(
        for concept: AnimeTagKnowledgeBase.CanonicalDislikeConcept,
        in profile: UserTasteProfile
    ) -> Double {
        let keys = [
            concept.conceptKey.lowercased(),
            concept.displayName.lowercased(),
            concept.booruNegativeTag?.lowercased(),
            concept.wallhavenNegativeTerm?.lowercased()
        ].compactMap { $0 }

        var best: Double = 0
        for k in keys {
            if let val = profile.tagPositiveEvidence[k], val > best {
                best = val
            }
        }
        return best
    }

    /// 计算候选单次被点击「👎 不喜欢」时，各特征的残差嫌疑度与画风归因放大倍数，并原子写入反馈账本（返回可 100% 逆向撤销的事务快照）
    @discardableResult
    public static func recordDislike(
        into store: inout RecommendationFeedbackStore,
        candidate: RecommendationCandidate,
        profile: UserTasteProfile,
        thumbnailCGImage: CGImage? = nil,
        actionStrength: Double = 1.0,
        now: Date = Date()
    ) -> DislikeReversalTransaction? {
        // 幂等防重：若当前卡片已处于高斯模糊蒙版不喜欢态，不重复累加
        guard !store.softDislikedCandidateKeys.contains(candidate.uniqueKey) else {
            return store.reversalTransactions[candidate.uniqueKey]
        }

        store.softDislikedCandidateKeys.insert(candidate.uniqueKey)

        // 1. 解析候选携带的所有有效概念，并依据本地拥有壁纸数量计算各自的贝叶斯残差嫌疑度
        struct WeightedConceptSuspect {
            let concept: AnimeTagKnowledgeBase.CanonicalDislikeConcept
            let posMass: Double
            let susceptibility: Double
        }

        var suspects: [WeightedConceptSuspect] = []
        var seenConceptKeys = Set<String>()
        var maxContentPositiveMass: Double = 0

        for rawTag in candidate.tags {
            guard let resolved = AnimeTagKnowledgeBase.resolveCanonicalDislikeConcept(for: rawTag),
                  seenConceptKeys.insert(resolved.conceptKey).inserted else {
                continue
            }
            let posMass = lookupPositiveMass(for: resolved, in: profile)
            if !resolved.isArtStyleMedium && posMass > maxContentPositiveMass {
                maxContentPositiveMass = posMass
            }

            // 画风技法词（Q版/黑白线稿/3D渲染/像素等）享有 1.8x 先天敏感度；本地存量越多的心头好嫌疑度越低 (1 / (1 + M_pos))
            let susceptibility: Double
            if resolved.isArtStyleMedium {
                susceptibility = 1.80 / (1.0 + 0.45 * posMass)
            } else {
                susceptibility = 1.00 / (1.0 + posMass)
            }
            suspects.append(WeightedConceptSuspect(concept: resolved, posMass: posMass, susceptibility: susceptibility))
        }

        // 2. 「内容无罪 -> 画风归因放大律」：当候选主体标签在本地拥有大量壁纸/收藏，用户却依然点不喜欢，说明大概率是画风/笔触/配色不对胃口！
        let styleAmplification: Double = {
            if maxContentPositiveMass >= 3.0 {
                return min(1.90, 1.0 + 0.30 * log(1.0 + maxContentPositiveMass))
            }
            return 1.0
        }()

        var tx = DislikeReversalTransaction(candidateKey: candidate.uniqueKey, createdAt: now)

        // 3. 按贝叶斯嫌疑度分配概念负证据增量（带底数正则项 0.55，防止整张图仅有 1 个本命标签时把 100% 火力硬砸在该本命标签上！）
        let totalSusceptibility = suspects.reduce(0.0) { $0 + $1.susceptibility }
        let denominator = max(0.75, totalSusceptibility + 0.45)

        for item in suspects {
            let key = item.concept.conceptKey
            // 每个概念获得的负证据质量：画风词额外享受画风放大增益
            let styleBoost = item.concept.isArtStyleMedium ? styleAmplification : 1.0
            let delta = actionStrength * (item.susceptibility / denominator) * 1.15 * styleBoost
            guard delta >= 0.015 else { continue }

            if var existing = store.softDislikedConcepts[key] {
                tx.conceptPreviousTimestamps[key] = existing.updatedAt
                // 先将旧记录衰减至当前时刻再叠加新证据
                let decayed = existing.effectiveNegativeMass(at: now)
                let newTotal = decayed + delta
                let effectiveDelta = newTotal - existing.rawNegativeMass
                existing.rawNegativeMass = newTotal
                existing.hitCount += 1
                existing.updatedAt = now
                store.softDislikedConcepts[key] = existing
                tx.conceptMassDeltas[key] = effectiveDelta
            } else {
                tx.newlyCreatedConceptKeys.insert(key)
                tx.conceptMassDeltas[key] = delta
                store.softDislikedConcepts[key] = SoftDislikeConceptEntry(
                    conceptKey: key,
                    displayName: item.concept.displayName,
                    booruNegativeTag: item.concept.booruNegativeTag,
                    wallhavenNegativeTerm: item.concept.wallhavenNegativeTerm,
                    isArtStyleMedium: item.concept.isArtStyleMedium,
                    rawNegativeMass: delta,
                    hitCount: 1,
                    updatedAt: now
                )
            }
        }

        // 4. 画师软降权（同样受该画师在本地图库的实际壁纸数量惯性护盾保护！）
        if let artistKey = candidate.normalizedArtistKey {
            let artistPosMass = profile.artistPositiveEvidence[artistKey] ?? 0.0
            let artistSusceptibility = 1.0 / (1.0 + 0.85 * artistPosMass)
            let artistDelta = actionStrength * 0.85 * artistSusceptibility * styleAmplification
            if artistDelta >= 0.03 {
                tx.artistKey = artistKey
                if var existingArtist = store.softDislikedArtists[artistKey] {
                    let decayed = existingArtist.effectiveNegativeMass(at: now)
                    let newTotal = decayed + artistDelta
                    tx.artistMassDelta = newTotal - existingArtist.rawNegativeMass
                    existingArtist.rawNegativeMass = newTotal
                    existingArtist.hitCount += 1
                    existingArtist.updatedAt = now
                    store.softDislikedArtists[artistKey] = existingArtist
                } else {
                    tx.wasArtistNewlyCreated = true
                    tx.artistMassDelta = artistDelta
                    store.softDislikedArtists[artistKey] = SoftDislikeArtistEntry(
                        artistKey: artistKey,
                        authorName: candidate.authorName ?? artistKey,
                        rawNegativeMass: artistDelta,
                        hitCount: 1,
                        updatedAt: now
                    )
                }
            }
        }

        // 5. 协同画风种子与兴趣子簇 Beta 老虎机负反馈转向
        if let seedId = candidate.sourceSeedId, !seedId.isEmpty {
            let seedBetaDelta = 1.35 * actionStrength * styleAmplification
            var stats = store.seedBanditStats[seedId] ?? BanditArmStats(updatedAt: now)
            stats.betaDislike += seedBetaDelta
            stats.updatedAt = now
            store.seedBanditStats[seedId] = stats
            tx.seedId = seedId
            tx.seedBetaDelta = seedBetaDelta
        }

        if let clusterId = candidate.matchedClusterId, !clusterId.isEmpty, clusterId != "serendipity" {
            let clusterBetaDelta = 0.65 * actionStrength
            var cStats = store.clusterBanditStats[clusterId] ?? BanditArmStats(updatedAt: now)
            cStats.betaDislike += clusterBetaDelta
            cStats.updatedAt = now
            store.clusterBanditStats[clusterId] = cStats
            tx.clusterId = clusterId
            tx.clusterBetaDelta = clusterBetaDelta
        }

        // 6. 提取端侧纯视觉画风原型（Vision VNFeaturePrintObservation + 色彩明暗影调向量）
        let prototype = extractVisualStylePrototype(
            candidateKey: candidate.uniqueKey,
            cgImage: thumbnailCGImage,
            fallbackHex: candidate.primaryHexHint,
            styleAmplification: styleAmplification,
            now: now
        )
        store.negativeVisualPrototypes.removeAll { $0.candidateKey == candidate.uniqueKey }
        store.negativeVisualPrototypes.append(prototype)
        if store.negativeVisualPrototypes.count > 32 {
            store.negativeVisualPrototypes = Array(store.negativeVisualPrototypes.suffix(32))
        }
        tx.visualPrototypeId = prototype.id

        // 色彩与明暗影调软排斥微调（若该色调并非用户本地排名前 2 的最爱主色，则温和累积影调排斥）
        if !profile.preferredColors.prefix(2).contains(prototype.standardColor) {
            let cDelta = 0.35 * actionStrength * styleAmplification
            store.softColorPenalties[prototype.standardColor, default: 0] += cDelta
            tx.colorCategory = prototype.standardColor
            tx.colorPenaltyDelta = cDelta
        }
        if prototype.brightness != profile.preferredBrightness {
            let bDelta = 0.30 * actionStrength
            store.softBrightnessPenalties[prototype.brightness, default: 0] += bDelta
            tx.brightnessLevel = prototype.brightness
            tx.brightnessPenaltyDelta = bDelta
        }

        store.reversalTransactions[candidate.uniqueKey] = tx
        return tx
    }

    // MARK: - 2. 防手抖「点回来」100% 零误差逆向事务回滚

    /// 当用户在高斯模糊蒙版卡片上再次点击取消「不喜欢」时，精确回滚本次产生的全部权重与视觉画风原型
    @discardableResult
    public static func revertDislike(
        in store: inout RecommendationFeedbackStore,
        candidateKey: String
    ) -> Bool {
        let wasMarked = store.softDislikedCandidateKeys.remove(candidateKey) != nil
        guard let tx = store.reversalTransactions.removeValue(forKey: candidateKey) else {
            return wasMarked
        }

        // 1. 精确回滚概念账本
        for (conceptKey, delta) in tx.conceptMassDeltas {
            if tx.newlyCreatedConceptKeys.contains(conceptKey) {
                if let current = store.softDislikedConcepts[conceptKey], current.hitCount <= 1 {
                    store.softDislikedConcepts.removeValue(forKey: conceptKey)
                    continue
                }
            }
            if var entry = store.softDislikedConcepts[conceptKey] {
                entry.rawNegativeMass = max(0, entry.rawNegativeMass - delta)
                entry.hitCount = max(0, entry.hitCount - 1)
                if let prevDate = tx.conceptPreviousTimestamps[conceptKey] {
                    entry.updatedAt = prevDate
                }
                if entry.rawNegativeMass < 0.001 || entry.hitCount == 0 {
                    store.softDislikedConcepts.removeValue(forKey: conceptKey)
                } else {
                    store.softDislikedConcepts[conceptKey] = entry
                }
            }
        }

        // 2. 精确回滚画师软负分
        if let ak = tx.artistKey {
            if tx.wasArtistNewlyCreated,
               let cur = store.softDislikedArtists[ak], cur.hitCount <= 1 {
                store.softDislikedArtists.removeValue(forKey: ak)
            } else if var entry = store.softDislikedArtists[ak] {
                entry.rawNegativeMass = max(0, entry.rawNegativeMass - tx.artistMassDelta)
                entry.hitCount = max(0, entry.hitCount - 1)
                if entry.rawNegativeMass < 0.001 || entry.hitCount == 0 {
                    store.softDislikedArtists.removeValue(forKey: ak)
                } else {
                    store.softDislikedArtists[ak] = entry
                }
            }
        }

        // 3. 精确回滚种子与子簇老虎机 beta 值
        if let sid = tx.seedId, var sStats = store.seedBanditStats[sid] {
            sStats.betaDislike = max(0, sStats.betaDislike - tx.seedBetaDelta)
            if sStats.alphaAccept < 0.001 && sStats.betaDislike < 0.001 {
                store.seedBanditStats.removeValue(forKey: sid)
            } else {
                store.seedBanditStats[sid] = sStats
            }
        }

        if let cid = tx.clusterId, var cStats = store.clusterBanditStats[cid] {
            cStats.betaDislike = max(0, cStats.betaDislike - tx.clusterBetaDelta)
            if cStats.alphaAccept < 0.001 && cStats.betaDislike < 0.001 {
                store.clusterBanditStats.removeValue(forKey: cid)
            } else {
                store.clusterBanditStats[cid] = cStats
            }
        }

        // 4. 精确回滚色彩/明暗软惩罚与排斥画风视觉原型
        if let col = tx.colorCategory {
            let rem = (store.softColorPenalties[col] ?? 0) - tx.colorPenaltyDelta
            if rem <= 0.001 {
                store.softColorPenalties.removeValue(forKey: col)
            } else {
                store.softColorPenalties[col] = rem
            }
        }
        if let br = tx.brightnessLevel {
            let rem = (store.softBrightnessPenalties[br] ?? 0) - tx.brightnessPenaltyDelta
            if rem <= 0.001 {
                store.softBrightnessPenalties.removeValue(forKey: br)
            } else {
                store.softBrightnessPenalties[br] = rem
            }
        }
        if let protoId = tx.visualPrototypeId {
            store.negativeVisualPrototypes.removeAll { $0.id == protoId }
        } else {
            store.negativeVisualPrototypes.removeAll { $0.candidateKey == candidateKey }
        }

        return true
    }

    // MARK: - 3. 正向入库/收藏自愈（Self-Healing）与老虎机正奖励

    /// 当用户将某张推荐壁纸正式下载入库或收藏时：奖励对应源种子信誉，并自动冲抵自愈相关概念/画师的软负分
    public static func recordPositiveSaveAndSelfHeal(
        in store: inout RecommendationFeedbackStore,
        candidate: RecommendationCandidate,
        isFavorite: Bool,
        now: Date = Date()
    ) {
        // 若此前该卡片曾被误点过不喜欢，先彻底清除不喜欢态
        if store.softDislikedCandidateKeys.contains(candidate.uniqueKey) {
            _ = revertDislike(in: &store, candidateKey: candidate.uniqueKey)
        }

        let acceptReward: Double = isFavorite ? 2.6 : 1.8
        if let seedId = candidate.sourceSeedId, !seedId.isEmpty {
            var stats = store.seedBanditStats[seedId] ?? BanditArmStats(updatedAt: now)
            stats.alphaAccept += acceptReward
            stats.updatedAt = now
            store.seedBanditStats[seedId] = stats
        }

        if let clusterId = candidate.matchedClusterId, !clusterId.isEmpty {
            var cStats = store.clusterBanditStats[clusterId] ?? BanditArmStats(updatedAt: now)
            cStats.alphaAccept += acceptReward * 0.65
            cStats.updatedAt = now
            store.clusterBanditStats[clusterId] = cStats
        }

        // 软负分自愈：主动收藏入库了带某特征的图，对应软负分立即消减 65%
        for rawTag in candidate.tags {
            guard let resolved = AnimeTagKnowledgeBase.resolveCanonicalDislikeConcept(for: rawTag),
                  var entry = store.softDislikedConcepts[resolved.conceptKey] else {
                continue
            }
            entry.rawNegativeMass *= 0.35
            if entry.rawNegativeMass < 0.08 {
                store.softDislikedConcepts.removeValue(forKey: resolved.conceptKey)
            } else {
                store.softDislikedConcepts[resolved.conceptKey] = entry
            }
        }

        if let ak = candidate.normalizedArtistKey, var artistEntry = store.softDislikedArtists[ak] {
            artistEntry.rawNegativeMass *= 0.30
            if artistEntry.rawNegativeMass < 0.08 {
                store.softDislikedArtists.removeValue(forKey: ak)
            } else {
                store.softDislikedArtists[ak] = artistEntry
            }
        }
    }

    // MARK: - 4. 上游多图站搜索语法级负向制导（依据本地数量惯性护盾动态破盾，零硬编码次数）

    /// 判断某个软负向概念是否已累积突破其本地图库贝叶斯数量护盾、可晋升为上游搜索 `-tag` 排除词
    public static func activeSteeredConcepts(
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        now: Date = Date()
    ) -> [(entry: SoftDislikeConceptEntry, netRepulsionScore: Double)] {
        var combinedKeys = Set(feedback.softDislikedConcepts.keys)
        for legacyRaw in feedback.dislikedTags {
            if let c = AnimeTagKnowledgeBase.resolveCanonicalDislikeConcept(for: legacyRaw) {
                combinedKeys.insert(c.conceptKey)
            }
        }
        for priorKey in profile.blockedPriorConceptWeights.keys {
            combinedKeys.insert(priorKey)
        }

        var output: [(SoftDislikeConceptEntry, Double)] = []

        for key in combinedKeys {
            let baseEntry: SoftDislikeConceptEntry
            if let soft = feedback.softDislikedConcepts[key] {
                baseEntry = soft
            } else if let resolved = AnimeTagKnowledgeBase.resolveCanonicalDislikeConcept(for: key) {
                baseEntry = SoftDislikeConceptEntry(
                    conceptKey: resolved.conceptKey,
                    displayName: resolved.displayName,
                    booruNegativeTag: resolved.booruNegativeTag,
                    wallhavenNegativeTerm: resolved.wallhavenNegativeTerm,
                    isArtStyleMedium: resolved.isArtStyleMedium,
                    rawNegativeMass: 0,
                    hitCount: 0,
                    updatedAt: now
                )
            } else {
                continue
            }

            let legacyExplicitBoost: Double = (
                feedback.dislikedTags.contains(key) ||
                feedback.dislikedTags.contains(baseEntry.displayName.lowercased())
            ) ? 3.8 : 0.0

            let blockedLibraryPrior = profile.blockedPriorConceptWeights[key] ?? 0.0
            let effNegMass = baseEntry.effectiveNegativeMass(at: now) + legacyExplicitBoost + blockedLibraryPrior
            guard effNegMass > 0.15 else { continue }

            let posMass = profile.tagPositiveEvidence[key]
                ?? profile.tagPositiveEvidence[baseEntry.displayName.lowercased()]
                ?? 0.0
            let priorShield = bayesianPriorShield(positiveMass: posMass)

            // 画风技法词突破门槛更灵敏 (0.48 * S_prior)，普通内容词要求突破 (0.78 * S_prior)
            let breakThreshold = baseEntry.isArtStyleMedium ? (0.48 * priorShield) : (0.78 * priorShield)
            if effNegMass >= breakThreshold {
                let netRepulsion = effNegMass / max(0.5, priorShield)
                output.append((baseEntry, netRepulsion))
            }
        }

        output.sort { $0.1 > $1.1 }
        return output
    }

    /// 生成注入 Konachan `/post.json` 的负向标签数组（如 `["-chibi", "-monochrome"]`，严格控制在 2 个词元预算内以留足 Moebooru 6 词元上限）
    public static func buildKonachanNegativeTokens(
        positiveBooruTag: String,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        maxTokens: Int = 2,
        now: Date = Date()
    ) -> [String] {
        let posClean = positiveBooruTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let active = activeSteeredConcepts(profile: profile, feedback: feedback, now: now)
        var tokens: [String] = []
        for (entry, _) in active {
            guard let bt = entry.booruNegativeTag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !bt.isEmpty,
                  !bt.contains(" "),
                  bt != posClean else {
                continue
            }
            let negToken = "-\(bt)"
            if !tokens.contains(negToken) {
                tokens.append(negToken)
            }
            if tokens.count >= maxTokens { break }
        }
        return tokens
    }

    /// 生成注入 Danbooru `/posts.json` 的负向标签数组（匿名免登录严格返回 `[]` 防止超出 2-tag 上限报 422；已配账号凭证时最多注入 2 个）
    public static func buildDanbooruNegativeTokens(
        positiveBooruTag: String,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        maxTokensWhenAuthenticated: Int = 2,
        now: Date = Date()
    ) -> [String] {
        guard auth.danbooruParsed.hasUsablePayload else {
            return []
        }
        return buildKonachanNegativeTokens(
            positiveBooruTag: positiveBooruTag,
            profile: profile,
            feedback: feedback,
            maxTokens: maxTokensWhenAuthenticated,
            now: now
        )
    }

    /// 生成注入 Wallhaven `q` 参数的负向排除词数组（单词输出 `-chibi`，多词短语自动加双引号 `-"pixel art"` 防方向反转！）
    public static func buildWallhavenNegativeTokens(
        positiveKeyword: String?,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        maxTokens: Int = 3,
        now: Date = Date()
    ) -> [String] {
        let posLower = positiveKeyword?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let active = activeSteeredConcepts(profile: profile, feedback: feedback, now: now)
        var tokens: [String] = []
        for (entry, _) in active {
            guard let rawTerm = entry.wallhavenNegativeTerm?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !rawTerm.isEmpty,
                  rawTerm != posLower,
                  let formatted = AnimeTagKnowledgeBase.formatWallhavenNegativeQueryToken(rawTerm) else {
                continue
            }
            if !tokens.contains(formatted) {
                tokens.append(formatted)
            }
            if tokens.count >= maxTokens { break }
        }
        return tokens
    }

    /// 为审美子簇智能挑选正向查询锚点标签（若簇内榜首标签近期已被突破护盾进入排斥态，自动切换至簇内次席健康正标签，助力 Danbooru 匿名端转向！）
    public static func selectSteeredPositiveTag(
        for cluster: TasteInterestCluster,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        pageOffset: Int,
        now: Date = Date()
    ) -> TagAffinity? {
        guard !cluster.coreTags.isEmpty else { return nil }
        let steeredKeys = Set(activeSteeredConcepts(profile: profile, feedback: feedback, now: now).map(\.entry.conceptKey))

        let healthyTags = cluster.coreTags.filter { tag in
            let ck = (tag.booruQueryTag ?? tag.displayName).lowercased()
            return !steeredKeys.contains(ck)
        }
        let pool = healthyTags.isEmpty ? cluster.coreTags : healthyTags
        if pageOffset == 0 || pool.count == 1 {
            return pool[0]
        }
        return pool[pageOffset % min(3, pool.count)]
    }

    /// 判断某个色系是否已在近期被用户显著排斥（用于在 Wallhaven 请求中停止主动锁定该色号）
    public static func isColorSoftPenalized(
        _ color: StandardColorCategory,
        in feedback: RecommendationFeedbackStore
    ) -> Bool {
        (feedback.softColorPenalties[color] ?? 0) >= 0.85
    }

    // MARK: - 5. 端侧 Vision 神经视觉画风指纹提取与排斥距离评估

    /// 从内存缩略图提取 Vision VNFeaturePrintObservation 归档与色彩影调画风指纹（无图时安全回退主色 HEX）
    public static func extractVisualStylePrototype(
        candidateKey: String,
        cgImage: CGImage?,
        fallbackHex: String,
        styleAmplification: Double,
        now: Date = Date()
    ) -> NegativeVisualStylePrototype {
        if let cg = cgImage {
            let colorMetrics = ImageAnalyzer.extractColorMetrics(from: cg)
            let fpData = computeArchivedFeaturePrint(from: cg)
            return NegativeVisualStylePrototype(
                candidateKey: candidateKey,
                featurePrintArchive: fpData,
                standardColor: colorMetrics.standardColor,
                brightness: colorMetrics.brightness,
                warmth: colorMetrics.warmth,
                isLowComplexityOrFlat: colorMetrics.isLowComplexity,
                styleAmplification: styleAmplification,
                createdAt: now
            )
        }

        // 无缩略图 CGImage 时从 HEX 色彩提示安全推断色系与明暗
        let fallbackMetrics = inferColorAndBrightness(fromHex: fallbackHex)
        return NegativeVisualStylePrototype(
            candidateKey: candidateKey,
            featurePrintArchive: nil,
            standardColor: fallbackMetrics.color,
            brightness: fallbackMetrics.brightness,
            warmth: .neutral,
            isLowComplexityOrFlat: false,
            styleAmplification: styleAmplification,
            createdAt: now
        )
    }

    /// 提取 macOS Vision 深度卷积视觉特征向量并归档为紧凑二进制 Data（锁定 Revision 1 保持跨系统距离尺度恒定）
    public static func computeArchivedFeaturePrint(from cgImage: CGImage) -> Data? {
        visionFeaturePrintQueue.sync {
            computeArchivedFeaturePrintOnVisionQueue(from: cgImage)
        }
    }

    /// 异步非阻塞提取 macOS Vision 深度卷积视觉特征归档（经专用串行队列隔离，零占用 Swift 协作式线程池）
    public static func computeArchivedFeaturePrintAsync(from cgImage: CGImage) async -> Data? {
        await withCheckedContinuation { continuation in
            visionFeaturePrintQueue.async {
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                let archived = computeArchivedFeaturePrintOnVisionQueue(from: cgImage)
                continuation.resume(returning: archived)
            }
        }
    }

    private static func computeArchivedFeaturePrintOnVisionQueue(from cgImage: CGImage) -> Data? {
        let req = VNGenerateImageFeaturePrintRequest()
        req.revision = VNGenerateImageFeaturePrintRequestRevision1
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([req])
            guard let obs = req.results?.first as? VNFeaturePrintObservation else { return nil }
            return try NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
        } catch {
            return nil
        }
    }

    public static func unarchiveFeaturePrint(from data: Data) -> VNFeaturePrintObservation? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
    }

    /// 计算候选壁纸在文本概念、画师、种子信誉与色调层面的综合 Rocchio 负向惩罚分 (0...62)
    public static func computeMetadataRocchioDislikePenalty(
        for candidate: RecommendationCandidate,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        now: Date = Date()
    ) -> Double {
        var totalPenalty: Double = 0.0

        // 1. 跨语种概念负向排斥（按贝叶斯护盾归一化：陌生讨厌词重罚，本命高收藏词豁免防误伤）
        for rawTag in candidate.tags {
            if feedback.dislikedTags.contains(rawTag.lowercased()) {
                totalPenalty += 18.0
                continue
            }
            guard let resolved = AnimeTagKnowledgeBase.resolveCanonicalDislikeConcept(for: rawTag) else {
                continue
            }
            let softMass = feedback.softDislikedConcepts[resolved.conceptKey]?.effectiveNegativeMass(at: now) ?? 0.0
            let blockedPrior = profile.blockedPriorConceptWeights[resolved.conceptKey] ?? 0.0
            let combinedNeg = softMass + blockedPrior
            guard combinedNeg > 0.05 else { continue }

            let posMass = lookupPositiveMass(for: resolved, in: profile)
            let shield = bayesianPriorShield(positiveMass: posMass)
            let styleFactor: Double = resolved.isArtStyleMedium ? 1.45 : 1.0
            totalPenalty += min(26.0, (combinedNeg / max(0.6, shield)) * 16.0 * styleFactor)
        }

        // 2. 画师软降权惩罚
        if let ak = candidate.normalizedArtistKey,
           let artistSoft = feedback.softDislikedArtists[ak] {
            let effArtistNeg = artistSoft.effectiveNegativeMass(at: now)
            let artistPos = profile.artistPositiveEvidence[ak] ?? 0.0
            let artistShield = bayesianPriorShield(positiveMass: artistPos)
            totalPenalty += min(24.0, (effArtistNeg / max(0.6, artistShield)) * 18.0)
        }

        // 3. 源裂变种子或子簇近期低信誉软降权
        if let sid = candidate.sourceSeedId,
           let seedStats = feedback.seedBanditStats[sid] {
            let mult = seedStats.trustMultiplier(at: now)
            if mult < 0.85 {
                totalPenalty += (0.85 - mult) * 18.0
            }
        }

        // 4. 色彩与明暗软排斥
        let hintColor = inferColorAndBrightness(fromHex: candidate.primaryHexHint)
        if let cPen = feedback.softColorPenalties[hintColor.color], cPen > 0.2 {
            totalPenalty += min(8.0, cPen * 3.2)
        }
        if let bPen = feedback.softBrightnessPenalties[hintColor.brightness], bPen > 0.2 {
            totalPenalty += min(6.0, bPen * 2.8)
        }

        return min(62.0, totalPenalty)
    }

    /// 候选缩略图单次解码综合视觉评估结果（同时输出负向排斥画风惩罚 + 相对种子图的端侧神经视觉与影调相似度）
    public struct CandidateVisualEvaluation: Sendable, Equatable {
        public let dislikePenalty: Double
        public let seedVisualSimilarity: Double // 0.0 ... 1.0
        public let colorMoodSimilarity: Double  // 0.0 ... 1.0

        public init(
            dislikePenalty: Double = 0.0,
            seedVisualSimilarity: Double = 0.0,
            colorMoodSimilarity: Double = 0.0
        ) {
            self.dislikePenalty = dislikePenalty
            self.seedVisualSimilarity = seedVisualSimilarity
            self.colorMoodSimilarity = colorMoodSimilarity
        }
    }

    /// 计算两个十六进制色号在感知加权 sRGB 空间中的连续相似度 (0.0 ... 1.0)
    public static func computeHexColorSimilarity(_ hexA: String, _ hexB: String) -> Double {
        guard let cA = NSColor(hexString: hexA)?.usingColorSpace(.sRGB),
              let cB = NSColor(hexString: hexB)?.usingColorSpace(.sRGB) else {
            return 0.0
        }
        let dr = Double(cA.redComponent - cB.redComponent)
        let dg = Double(cA.greenComponent - cB.greenComponent)
        let db = Double(cA.blueComponent - cB.blueComponent)
        let rMean = Double(cA.redComponent + cB.redComponent) * 0.5
        // Redmean 低开销人眼感知色差近似公式，最大理论距离约为 3.0
        let weightedSq = (2.0 + rMean) * dr * dr + 4.0 * dg * dg + (3.0 - rMean) * db * db
        let normDist = sqrt(max(0.0, weightedSq)) / 3.0
        return max(0.0, min(1.0, 1.0 - normDist * 1.35))
    }

    /// 将 Vision FeaturePrint (Revision 1) 距离映射为 [0.0, 1.0] 连续视觉画风相似度
    public static func normalizeFeaturePrintSimilarity(distance: Float) -> Double {
        let d = Double(distance)
        guard d.isFinite, d >= 0 else { return 0.0 }
        if d <= 2.2 {
            // 归一化欧氏距离空间 [0, 2]
            return max(0.0, min(1.0, (1.35 - d) / 1.15))
        }
        // 未归一化 Revision 1 特征距离空间（同图 ~0，相近画风笔触 ~7..14，无关图 >21）
        if d <= 5.0 { return 1.0 }
        if d >= 22.0 { return 0.0 }
        return max(0.0, min(1.0, (22.0 - d) / 17.0))
    }

    /// 单次 Vision 特征提取同时完成「负向排斥原型惩罚」与「以图寻觅正向种子视觉+色调契合度」评估（串行队列隔离零死锁、零重复推理）
    public static func evaluateCandidateVisualsAsync(
        for cgImage: CGImage,
        resolvedPrototypes: [ResolvedVisualPrototype],
        seedPrint: VNFeaturePrintObservation? = nil,
        seedColor: StandardColorCategory? = nil,
        seedBrightness: BrightnessLevel? = nil,
        seedWarmth: WarmthLevel? = nil,
        seedPrimaryHex: String? = nil
    ) async -> CandidateVisualEvaluation {
        let colorMetrics = ImageAnalyzer.extractColorMetrics(from: cgImage)
        let colorMoodSim: Double = {
            guard let sColor = seedColor else { return 0.0 }
            var score = 0.0
            if colorMetrics.standardColor == sColor {
                score += 0.44
            }
            if let sHex = seedPrimaryHex {
                score += computeHexColorSimilarity(colorMetrics.primaryHex, sHex) * 0.28
            } else if colorMetrics.standardColor == sColor {
                score += 0.18
            }
            if let sBr = seedBrightness, colorMetrics.brightness == sBr {
                score += 0.16
            }
            if let sWm = seedWarmth, colorMetrics.warmth == sWm {
                score += 0.12
            }
            return max(0.0, min(1.0, score))
        }()

        let needsVisionPrint = (seedPrint != nil) || resolvedPrototypes.contains(where: { $0.print != nil })
        guard needsVisionPrint else {
            let pen = resolvedPrototypes.isEmpty
                ? 0.0
                : evaluatePrototypeSimilarityPenalty(
                    colorMetrics: colorMetrics,
                    candidatePrint: nil,
                    prototypes: resolvedPrototypes
                )
            return CandidateVisualEvaluation(
                dislikePenalty: pen,
                seedVisualSimilarity: 0.0,
                colorMoodSimilarity: colorMoodSim
            )
        }

        return await withCheckedContinuation { continuation in
            visionFeaturePrintQueue.async {
                if Task.isCancelled {
                    continuation.resume(returning: CandidateVisualEvaluation(colorMoodSimilarity: colorMoodSim))
                    return
                }
                let req = VNGenerateImageFeaturePrintRequest()
                req.revision = VNGenerateImageFeaturePrintRequestRevision1
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                try? handler.perform([req])
                let candidatePrint = req.results?.first as? VNFeaturePrintObservation

                let penalty = resolvedPrototypes.isEmpty
                    ? 0.0
                    : evaluatePrototypeSimilarityPenalty(
                        colorMetrics: colorMetrics,
                        candidatePrint: candidatePrint,
                        prototypes: resolvedPrototypes
                    )

                var seedVisSim = 0.0
                if let cPrint = candidatePrint, let sPrint = seedPrint {
                    var dist: Float = 999.0
                    if (try? cPrint.computeDistance(&dist, to: sPrint)) != nil {
                        seedVisSim = normalizeFeaturePrintSimilarity(distance: dist)
                    }
                }

                continuation.resume(
                    returning: CandidateVisualEvaluation(
                        dislikePenalty: penalty,
                        seedVisualSimilarity: seedVisSim,
                        colorMoodSimilarity: colorMoodSim
                    )
                )
            }
        }
    }

    /// 异步非阻塞计算已解码候选缩略图与「排斥画风视觉原型池」的纯视觉画风排斥惩罚分 (0...28)：
    /// 通过 withCheckedContinuation 投递至独立串行 visionFeaturePrintQueue，零占用 Swift Cooperative Thread Pool 线程，彻底根治高并发死锁。
    public static func computeVisualStylePrototypePenaltyAsync(
        for cgImage: CGImage,
        resolvedPrototypes: [ResolvedVisualPrototype]
    ) async -> Double {
        let eval = await evaluateCandidateVisualsAsync(
            for: cgImage,
            resolvedPrototypes: resolvedPrototypes
        )
        return eval.dislikePenalty
    }

    /// 同步计算已解码候选缩略图与「排斥画风视觉原型池」之间的纯视觉画风排斥惩罚分 (0...28，内部经串行队列保护)
    public static func computeVisualStylePrototypePenalty(
        for cgImage: CGImage,
        deserializedPrototypes: [(proto: NegativeVisualStylePrototype, print: VNFeaturePrintObservation?, strength: Double)]
    ) -> Double {
        guard !deserializedPrototypes.isEmpty else { return 0.0 }
        let resolved = deserializedPrototypes.map {
            ResolvedVisualPrototype(proto: $0.proto, print: $0.print, strength: $0.strength)
        }
        let colorMetrics = ImageAnalyzer.extractColorMetrics(from: cgImage)
        guard resolved.contains(where: { $0.print != nil }) else {
            return evaluatePrototypeSimilarityPenalty(
                colorMetrics: colorMetrics,
                candidatePrint: nil,
                prototypes: resolved
            )
        }
        let candidatePrint: VNFeaturePrintObservation? = visionFeaturePrintQueue.sync {
            let req = VNGenerateImageFeaturePrintRequest()
            req.revision = VNGenerateImageFeaturePrintRequestRevision1
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([req])
            return req.results?.first as? VNFeaturePrintObservation
        }
        return evaluatePrototypeSimilarityPenalty(
            colorMetrics: colorMetrics,
            candidatePrint: candidatePrint,
            prototypes: resolved
        )
    }

    private static func evaluatePrototypeSimilarityPenalty(
        colorMetrics: ImageAnalyzer.ColorMetricsResult,
        candidatePrint: VNFeaturePrintObservation?,
        prototypes: [ResolvedVisualPrototype]
    ) -> Double {
        var maxVisualPenalty: Double = 0.0

        for item in prototypes where item.strength > 0.05 {
            var simScore: Double = 0.0

            // (a) Vision 神经视觉特征距离比对（Revision 1 空间：同图距离 ~0，高度相近画风纹理通常 < 11.5，完全不同画风 > 16.5）
            if let cPrint = candidatePrint, let pPrint = item.print {
                var dist: Float = 999.0
                if (try? cPrint.computeDistance(&dist, to: pPrint)) != nil {
                    let d = Double(dist)
                    // 兼容归一化 [0, 2] 与未归一化 [0, 30] 两种特征尺度
                    if d <= 2.2 {
                        if d < 0.72 {
                            simScore += max(0.0, (0.72 - d) / 0.72) * 22.0
                        }
                    } else if d < 14.5 {
                        simScore += max(0.0, (14.5 - d) / 14.5) * 22.0
                    }
                }
            }

            // (b) 色彩、明暗与扁平复杂度影调共现惩罚
            var toneMatches = 0
            if colorMetrics.standardColor == item.proto.standardColor { toneMatches += 1 }
            if colorMetrics.brightness == item.proto.brightness { toneMatches += 1 }
            if colorMetrics.warmth == item.proto.warmth { toneMatches += 1 }
            if colorMetrics.isLowComplexity && item.proto.isLowComplexityOrFlat { toneMatches += 1 }
            if toneMatches >= 3 {
                simScore += Double(toneMatches) * 1.4
            }

            let weightedPenalty = simScore * item.strength
            if weightedPenalty > maxVisualPenalty {
                maxVisualPenalty = weightedPenalty
            }
        }

        return min(28.0, maxVisualPenalty)
    }

    public static func inferColorAndBrightness(fromHex hex: String) -> (color: StandardColorCategory, brightness: BrightnessLevel) {
        guard let nsColor = NSColor(hexString: hex)?.usingColorSpace(.sRGB) else {
            return (.blue, .neutral)
        }
        let r = Double(nsColor.redComponent)
        let g = Double(nsColor.greenComponent)
        let b = Double(nsColor.blueComponent)
        let cat = ImageAnalyzer.classifyStandardColor(r: r, g: g, b: b)
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let br: BrightnessLevel = lum >= 0.60 ? .light : (lum <= 0.34 ? .dark : .neutral)
        return (cat, br)
    }
}
