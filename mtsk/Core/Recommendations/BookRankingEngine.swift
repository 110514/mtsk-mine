import Foundation

/// 排序权重：预测与价值分离，改权重即可调推荐性格，无需改引擎逻辑。
/// 默认值沿用历史权重（题材 3.0 / 作者 1.4 / 媒介 0.9），新增项量级刻意压在口味信号之下，
/// 负反馈则显著大于对应正信号（借鉴负反馈权重碾压正反馈的策略）。
struct BookRankingWeights: Equatable {
    var genre: Double = 3.0
    var author: Double = 1.4
    var media: Double = 0.9
    var heat: Double = 0.18
    var originCount: Double = 0.12
    var jitterPersonalized: Double = 0.25
    var jitterPlain: Double = 0.05
    /// 元数据完整度（封面 / 简介 / 分类 / 作者 / 章节字数）满分加成。
    var quality: Double = 0.6
    /// 连载 / 完结状态与字数区间的新鲜度加成上限。
    var freshness: Double = 0.5
    /// 书源换源评分每分加成（封顶见引擎内 clamp）。
    var sourceScore: Double = 0.08
    /// 曝光未点每次的衰减步长（封顶 1.2，14 天冷却恢复）。
    var exposurePenaltyStep: Double = 0.35
    /// 不感兴趣的作者 / 题材级负权重（30 天疲劳衰减）。
    var negativeAuthor: Double = 2.2
    var negativeGenre: Double = 1.6
    /// 同作者 / 同书源第 N 本的乘数衰减底数与下限。
    var authorDiversityDecay: Double = 0.6
    var authorDiversityFloor: Double = 0.25
    var sourceDiversityDecay: Double = 0.75
    var sourceDiversityFloor: Double = 0.4

    static let `default` = BookRankingWeights()
}

/// 端侧排序引擎：候选来自全部已启用书源的全源搜索结果，不联网抓正文。
/// 无画像 / 用户关闭个性化时，退化为稳定的热度榜单排序（质量 / 新鲜度 / 去重仍生效）。
enum BookRankingEngine {
    /// - Parameter runtimeKinds: 运行期按书记录的类型（BookRuntimeKindStore），key 为 `SearchBookItem.id`，
    ///   value 为 comic / audio / video 等；用于修正聚合源里漫画、听书条目 sourceType 仍是 text 的情况。
    /// - Parameter feedback: 曝光 / 负反馈 / 书源评分快照；未授权个性化时传 `.empty`。
    static func rank(
        candidates: [SearchBookItem],
        profile: UserTasteProfile?,
        excludedTitles: Set<String>,
        dismissedIDs: Set<String>,
        mediaFilter: RecommendationMediaFilter = .all,
        seed: Int = 0,
        limit: Int = 40,
        runtimeKinds: [String: String] = [:],
        feedback: RecommendationFeedback = .empty,
        weights: BookRankingWeights = .default,
        lanes: [String: RecommendationLane] = [:],
        quota: RecommendationMixQuota = .default,
        now: Date = Date()
    ) -> [RecommendedBook] {
        let personalized = profile.map { !$0.isEmpty } ?? false
        let maxGenre = max(1.0, profile?.genreWeights.values.max() ?? 1.0)
        let maxAuthor = max(1.0, profile?.authorWeights.values.max() ?? 1.0)
        let maxMedia = max(1.0, profile?.mediaWeights.values.max() ?? 1.0)
        let topTitle = profile?.representativeTitles.first

        let scored: [RecommendedBook] = deduplicated(candidates)
            .map { (item: $0, kind: RecommendationMediaResolver.kind(for: $0, runtimeType: runtimeKinds[$0.id])) }
            .filter { mediaFilter.matches($0.kind) }
            .filter { entry in
                let item = entry.item
                let title = normalized(item.bookName)
                if excludedTitles.contains(title) { return false }
                if dismissedIDs.contains(item.id) || dismissedIDs.contains(item.searchResultID) { return false }
                if dismissedIDs.contains(title) { return false }
                return true
            }
            .map { entry in
                let item = entry.item
                let kind = entry.kind
                let genreMatches = BookRecommendationGenre.match(category: item.category, description: item.desc)
                let genre = genreMatches.first?.name
                var score = 0.0
                var reason = String(localized: "来自全源热门榜单")

                if personalized, let profile {
                    var genreHit = 0.0
                    var authorHit = 0.0
                    // 多标签：各题材按置信度加权求和，封顶为单题材满分，避免标签堆叠刷分。
                    var weightedGenre = 0.0
                    for match in genreMatches {
                        if let weight = profile.genreWeights[match.name] {
                            weightedGenre += match.confidence * (weight / maxGenre)
                        }
                    }
                    genreHit = min(1.0, weightedGenre)
                    score += genreHit * weights.genre
                    if let author = item.author, let weight = profile.authorWeights[author] {
                        authorHit = weight / maxAuthor
                        score += authorHit * weights.author
                    }
                    if let mediaKey = mediaKey(for: kind), let weight = profile.mediaWeights[mediaKey] {
                        score += (weight / maxMedia) * weights.media
                    }
                    if genreHit > 0.15, let topTitle, let genre {
                        reason = String(localized: "与你常读的《\(topTitle)》同题材 · \(genre)")
                    } else if authorHit > 0.15, let topTitle {
                        reason = String(localized: "你读过《\(topTitle)》作者的作品")
                    } else if let genre {
                        reason = String(localized: "探索新题材 · \(genre)")
                    }
                } else if let genre {
                    reason = String(localized: "热门 · \(genre)")
                }

                // 热度与来源数提供稳定基线；探索扰动让「换一批」有可见变化，但不压过口味信号。
                score += log1p(Double(max(0, item.weight))) * weights.heat
                score += log1p(Double(max(1, item.originCount))) * weights.originCount
                score += stableJitter(item.id, seed: seed) * (personalized ? weights.jitterPersonalized : weights.jitterPlain)
                // 质量与新鲜度：完整元数据、正常连载 / 完结、字数适中的书优先，低质聚合条目自然沉底。
                score += qualityScore(item) * weights.quality
                score += freshnessScore(item) * weights.freshness
                if let sourceScore = feedback.sourceScores[item.sourceID] {
                    score += Double(max(-5, min(5, sourceScore))) * weights.sourceScore
                }
                // 曝光衰减与负反馈疲劳：只在授权个性化后有数据，未授权时 feedback 为空、恒为 0。
                score -= exposurePenalty(item, feedback: feedback, weights: weights, now: now)
                score -= negativePenalty(item, genre: genre, feedback: feedback, weights: weights, now: now)

                if item.originCount > 1 {
                    reason += String(localized: " · \(item.originCount) 个书源可读")
                }
                return RecommendedBook(item: item, score: score, reason: reason, genre: genre, mediaKind: kind)
            }
            .sorted { $0.score > $1.score }

        let diversified = applyDiversityDecay(scored, weights: weights)

        // 配额混排：有通道信息时先取较大池再按 50/30/20 配额选入并交错，
        // 探索位理由标注「换个口味」；无通道信息时保持原排序语义。
        if !lanes.isEmpty {
            let pool = selectScattered(diversified, limit: min(diversified.count, limit * 2))
            return applyQuotaMix(pool, lanes: lanes, quota: quota, limit: limit)
        }
        return selectScattered(diversified, limit: limit)
    }

    /// 多样性打散：同一题材连续不超过 2 本，避免整页被单一题材刷屏；同时保证不重复、不丢候选。
    /// 从待选集合逐项选出：优先取排序最靠前且不违反连续上限者；无可行候选时
    /// （剩余全部同题材）取最靠前者，保证唯一候选全部保留到 limit。
    private static func selectScattered(_ diversified: [RecommendedBook], limit: Int) -> [RecommendedBook] {
        var pending: [RecommendedBook] = []
        var seen = Set<String>()
        for candidate in diversified where seen.insert(candidate.item.id).inserted {
            pending.append(candidate)
        }
        var result: [RecommendedBook] = []
        var recentGenres: [String] = []
        while result.count < limit, !pending.isEmpty {
            let streakGenre = recentGenres.last
            let streak = streakGenre.map { genre in
                recentGenres.reversed().prefix(while: { $0 == genre }).count
            } ?? 0
            let index: Int
            if streak >= 2, let streakGenre, !streakGenre.isEmpty,
               let alternative = pending.firstIndex(where: { ($0.genre ?? "") != streakGenre }) {
                index = alternative
            } else {
                index = 0
            }
            let candidate = pending.remove(at: index)
            result.append(candidate)
            recentGenres.append(candidate.genre ?? "")
        }
        return result
    }

    /// 按配额从池中选入并交错排列：每轮按份额取整分配名额，通道不足时其余补位，
    /// 通道内保持原排序。探索通道的理由前缀「换个口味」，让用户知道为何出现。
    private static func applyQuotaMix(
        _ pool: [RecommendedBook],
        lanes: [String: RecommendationLane],
        quota: RecommendationMixQuota,
        limit: Int
    ) -> [RecommendedBook] {
        var buckets: [RecommendationLane: [RecommendedBook]] = [.personalized: [], .popular: [], .explore: []]
        for entry in pool {
            buckets[lanes[entry.item.id] ?? .popular, default: []].append(entry)
        }
        let order: [RecommendationLane] = [.personalized, .popular, .explore]
        // 第一阶段：各通道先取目标名额（向上取整保证小列表也有探索位），不足的通道全取。
        var counts: [RecommendationLane: Int] = [:]
        for lane in order {
            let allowance = max(1, Int((Double(limit) * quota.share(for: lane)).rounded(.up)))
            counts[lane] = min(allowance, buckets[lane]?.count ?? 0)
        }
        // 第二阶段：某通道为空 / 不足留下的空位，按池中原排序从其余通道剩余候选补足，
        // 直到 min(limit, pool.count)，不因彼此让位提前结束。
        var selected = counts.values.reduce(0, +)
        while selected > limit {
            // 各路名额向上取整之和可能超过 limit，从名额最多的通道回收，保住小列表的探索位。
            guard let lane = order.max(by: { (counts[$0] ?? 0) < (counts[$1] ?? 0) }),
                  (counts[lane] ?? 0) > 0 else { break }
            counts[lane] = (counts[lane] ?? 0) - 1
            selected -= 1
        }
        if selected < limit {
            var takenPerLane = counts
            for entry in pool where selected < limit {
                let lane = lanes[entry.item.id] ?? .popular
                let taken = takenPerLane[lane] ?? 0
                // 池中该条目在所属桶内的序号 = 已见同通道条目数；仅补目标名额之外的剩余候选。
                if taken >= (counts[lane] ?? 0), taken < (buckets[lane]?.count ?? 0) {
                    counts[lane] = taken + 1
                    selected += 1
                }
                takenPerLane[lane] = taken + 1
            }
        }
        // 交错输出：每轮按通道顺序各取一本，通道内保持原排序。
        var result: [RecommendedBook] = []
        var emitted: [RecommendationLane: Int] = [:]
        while result.count < selected {
            var progressed = false
            for lane in order {
                let index = emitted[lane] ?? 0
                guard index < (counts[lane] ?? 0), let bucket = buckets[lane], index < bucket.count else { continue }
                var entry = bucket[index]
                emitted[lane] = index + 1
                progressed = true
                if lane == .explore, !entry.reason.hasPrefix("换个口味") {
                    entry = RecommendedBook(
                        item: entry.item, score: entry.score,
                        reason: String(localized: "换个口味 · \(entry.reason)"),
                        genre: entry.genre, mediaKind: entry.mediaKind
                    )
                }
                result.append(entry)
            }
            if !progressed { break }
        }
        return result
    }

    static func normalized(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
            .lowercased()
    }

    /// 曝光 / 点击记录的键：归一化书名 + 作者，跨书源同一本书共享。
    static func feedbackKey(for item: SearchBookItem) -> String {
        normalized(item.bookName) + "\u{1F}" + normalized(item.author ?? "")
    }

    // MARK: - 同书跨源去重

    /// 同名同作者只保留一条：优先元数据完整、书源权重高者，合并 origins 与缺失字段。
    private static func deduplicated(_ candidates: [SearchBookItem]) -> [SearchBookItem] {
        var best: [String: SearchBookItem] = [:]
        var order: [String] = []
        for item in candidates {
            let key = feedbackKey(for: item)
            guard let existing = best[key] else {
                best[key] = item
                order.append(key)
                continue
            }
            let winner = isBetter(item, than: existing) ? item : existing
            let loser = winner.id == item.id ? existing : item
            best[key] = merging(winner, fillingFrom: loser)
        }
        return order.compactMap { best[$0] }
    }

    private static func isBetter(_ lhs: SearchBookItem, than rhs: SearchBookItem) -> Bool {
        let leftQuality = qualityScore(lhs)
        let rightQuality = qualityScore(rhs)
        if leftQuality != rightQuality { return leftQuality > rightQuality }
        if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
        return lhs.originCount > rhs.originCount
    }

    private static func merging(_ item: SearchBookItem, fillingFrom other: SearchBookItem) -> SearchBookItem {
        func fill(_ value: String?, _ fallback: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty ?? true) ? fallback : value
        }
        return SearchBookItem(
            sourceID: item.sourceID,
            sourceName: item.sourceName,
            sourceType: item.sourceType,
            weight: item.weight,
            bookName: item.bookName,
            author: fill(item.author, other.author),
            detailUrl: item.detailUrl,
            detailRequestUrl: item.detailRequestUrl,
            url: item.url,
            cover: fill(item.cover, other.cover),
            desc: fill(item.desc, other.desc),
            category: fill(item.category, other.category),
            status: fill(item.status, other.status),
            lastChapterTitle: fill(item.lastChapterTitle, other.lastChapterTitle),
            wordCount: fill(item.wordCount, other.wordCount),
            origins: Array(Set(item.origins + other.origins)).sorted(),
            infoHtml: item.infoHtml
        )
    }

    // MARK: - 质量 / 新鲜度 / 衰减

    /// 元数据完整度 0...1：封面与简介权重最高，聚合源垃圾条目通常两者皆缺。
    static func qualityScore(_ item: SearchBookItem) -> Double {
        func present(_ value: String?) -> Bool {
            !(value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        var score = 0.0
        if present(item.cover) { score += 0.3 }
        if present(item.desc) { score += 0.3 }
        if present(item.category) { score += 0.2 }
        if present(item.author) { score += 0.1 }
        if present(item.lastChapterTitle) || present(item.wordCount) { score += 0.1 }
        return score
    }

    /// 新鲜度 0...1：候选无更新时间字段，以连载状态与字数区间近似——
    /// 正常连载 / 已完结加分，断更 / 暂停不加分，字数适中（50 万–600 万字）再加分。
    static func freshnessScore(_ item: SearchBookItem) -> Double {
        var score = 0.0
        let status = item.status ?? ""
        if status.contains("完结") || status.contains("完本") || status.contains("已完") {
            score += 0.6
        } else if status.contains("连载") || status.contains("更新") {
            score += 0.5
        }
        if let words = wordCountValue(item.wordCount) {
            if (500_000...6_000_000).contains(words) {
                score += 0.4
            } else if words >= 100_000 {
                score += 0.2
            }
        }
        return min(1.0, score)
    }

    /// 解析「123万字 / 45.6万 / 890000字」等字数字符串，无法解析返回 nil。
    private static func wordCountValue(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let digits = raw.filter { $0.isNumber || $0 == "." }
        guard let value = Double(digits), value > 0 else { return nil }
        return raw.contains("万") ? value * 10_000 : value
    }

    /// 曝光多次未点击逐步降权；点击过的不罚，14 天冷却后衰减恢复。
    private static func exposurePenalty(
        _ item: SearchBookItem,
        feedback: RecommendationFeedback,
        weights: BookRankingWeights,
        now: Date
    ) -> Double {
        guard let record = feedback.exposures[feedbackKey(for: item)],
              !record.clicked, record.count >= 2 else { return 0 }
        let days = max(0, now.timeIntervalSince(record.lastExposedAt) / 86_400)
        let cooldown = exp(-days / 14)
        return min(1.2, weights.exposurePenaltyStep * Double(record.count - 1)) * cooldown
    }

    /// 反馈疲劳：不感兴趣后 30 天内同作者 / 同题材持续降权，强度随时间指数衰减。
    private static func negativePenalty(
        _ item: SearchBookItem,
        genre: String?,
        feedback: RecommendationFeedback,
        weights: BookRankingWeights,
        now: Date
    ) -> Double {
        func fatigue(_ date: Date?) -> Double {
            guard let date else { return 0 }
            let days = max(0, now.timeIntervalSince(date) / 86_400)
            return days >= 30 ? 0 : exp(-days / 30)
        }
        var penalty = 0.0
        if let author = item.author {
            penalty += weights.negativeAuthor * fatigue(feedback.negativeAuthors[author])
        }
        if let genre {
            penalty += weights.negativeGenre * fatigue(feedback.negativeGenres[genre])
        }
        return penalty
    }

    /// 作者 / 书源多样性：按已排序顺序对同作者、同书源的第 N 本乘衰减（下限保护），再重排。
    /// 负分不乘（避免惩罚被衰减放大或缩小），保持原分参与排序。
    private static func applyDiversityDecay(
        _ scored: [RecommendedBook],
        weights: BookRankingWeights
    ) -> [RecommendedBook] {
        var authorCounts: [String: Int] = [:]
        var sourceCounts: [String: Int] = [:]
        let adjusted = scored.map { entry -> RecommendedBook in
            let author = entry.item.author ?? ""
            let authorIndex = author.isEmpty ? 0 : (authorCounts[author] ?? 0)
            if !author.isEmpty { authorCounts[author] = authorIndex + 1 }
            let sourceIndex = sourceCounts[entry.item.sourceID] ?? 0
            sourceCounts[entry.item.sourceID] = sourceIndex + 1
            guard entry.score > 0, authorIndex > 0 || sourceIndex > 0 else { return entry }
            let authorFactor = max(weights.authorDiversityFloor, pow(weights.authorDiversityDecay, Double(authorIndex)))
            let sourceFactor = max(weights.sourceDiversityFloor, pow(weights.sourceDiversityDecay, Double(sourceIndex)))
            return RecommendedBook(
                item: entry.item,
                score: entry.score * authorFactor * sourceFactor,
                reason: entry.reason,
                genre: entry.genre,
                mediaKind: entry.mediaKind
            )
        }
        return adjusted.sorted { $0.score > $1.score }
    }

    /// 媒介权重表（ReadingMediaType.rawValue）使用的 key；视频不参与文字 / 漫画 / 听书画像加权。
    private static func mediaKey(for kind: RecommendationMediaKind) -> String? {
        switch kind {
        case .text: return ReadingMediaType.text.rawValue
        case .comic: return ReadingMediaType.comic.rawValue
        case .audio: return ReadingMediaType.audiobook.rawValue
        case .video: return nil
        }
    }

    /// 稳定伪随机：同一本书 + 同一 seed 永远返回同一扰动，不随刷新次序抖动。
    private static func stableJitter(_ id: String, seed: Int) -> Double {
        var hash = UInt64(bitPattern: Int64(seed)) &* 1_461_499_370_155_953_265
        for scalar in id.unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash = hash &* 1_461_499_370_155_953_265
        }
        return Double(hash % 10_000) / 10_000.0
    }
}
