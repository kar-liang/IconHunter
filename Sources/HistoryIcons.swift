import Foundation
import ImageIO

enum IconSource: String, Codable {
    case legacy
    case wayback
    case current

    var title: String {
        switch self {
        case .legacy: return "Legacy 存档"
        case .wayback: return "Wayback 存档"
        case .current: return "当前版本"
        }
    }
}

struct HistoricalIcon: Identifiable, Codable, Hashable {
    var iconURLString: String
    /// 使用这张图标的全部版本（按时间先后）
    var versions: [String]
    var firstDate: Date?
    var lastDate: Date?
    var source: IconSource

    var id: String { "\(iconURLString)|\(firstDate?.timeIntervalSince1970 ?? 0)|\(versions.first ?? "")" }
    var iconURL: URL? { URL(string: iconURLString) }

    func sizedURL(_ size: Int) -> URL? {
        guard iconURLString.contains("mzstatic.com") else { return iconURL }
        let replaced = iconURLString.replacingOccurrences(
            of: #"\d+x\d+bb"#, with: "\(size)x\(size)bb", options: .regularExpression)
        return URL(string: replaced) ?? iconURL
    }

    var isResizable: Bool { iconURLString.contains("mzstatic.com") }

    var assetKey: String {
        iconURLString.replacingOccurrences(
            of: #"/\d+x\d+bb[^/]*$"#, with: "", options: .regularExpression)
    }

    var versionSpanText: String {
        guard let first = versions.first else { return "存档图标" }
        if versions.count == 1 { return "v\(first)" }
        return "v\(first) – v\(versions.last ?? first)"
    }

    var dateRangeText: String? {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        switch (firstDate, lastDate) {
        case let (f?, l?) where f != l:
            return "\(fmt.string(from: f)) ~ \(fmt.string(from: l))"
        case let (f?, _):
            return fmt.string(from: f)
        case let (nil, l?):
            return fmt.string(from: l)
        default:
            return nil
        }
    }

    var isRecentYear: Bool {
        guard let ref = lastDate ?? firstDate else { return false }
        return ref >= Date().addingTimeInterval(-366 * 24 * 3600)
    }
}

enum HistoryDateParser {
    static func parse(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: raw) { return d }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        for pattern in ["yyyy-MM-dd", "yyyy-MM-dd'T'HH:mm:ss", "yyyyMMddHHmmss"] {
            fmt.dateFormat = pattern
            if let d = fmt.date(from: raw) { return d }
        }
        return nil
    }
}

// MARK: - Legacy models

private struct LegacyVersionsResponse: Decodable {
    var data: [LegacyVersion]?
    var nextUrl: String?
}

private struct LegacyVersion: Decodable {
    var version: String?
    var releaseDate: String?
    var estimatedReleaseDate: String?
    var copies: [LegacyCopy]?

    var date: Date? {
        if let releaseDate, let d = HistoryDateParser.parse(releaseDate) { return d }
        if let estimatedReleaseDate, let d = HistoryDateParser.parse(estimatedReleaseDate) { return d }
        return nil
    }
}

private struct LegacyCopy: Decodable {
    var ipaId: String?
}

private struct LegacyCopyDetail: Decodable {
    var copy: LegacyCopyBody?
    var binary: LegacyBinary?
    var iconUrl: String?
}

private struct LegacyCopyBody: Decodable {
    var binary: LegacyBinary?
    var iconUrl: String?
}

private struct LegacyBinary: Decodable {
    var iconUrl: String?
}

// MARK: - Service

struct HistoryIconService {
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 8
        config.httpAdditionalHeaders = ["User-Agent": "IconHunter/1.2 (iOS; personal icon archive client)"]
        return URLSession(configuration: config)
    }()

    private struct Observation {
        var sortKey: Date
        var date: Date?
        var version: String?
        var assetKey: String
        var url: String
        var source: IconSource
    }

    func fetch(app: AppResult, country: String,
               progress: (@MainActor (Int, Int) -> Void)? = nil) async -> [HistoricalIcon] {
        // 先收集计划：Wayback 近一年快照 + 更早年份快照 + Legacy 版本列表
        let snapshots = await plannedSnapshots(app: app, country: country)
        let legacyVersions = await legacyVersionList(trackId: app.trackId)
        let copyPlan = plannedCopyFetches(versions: legacyVersions)
        let total = snapshots.count + copyPlan.count + 1
        var done = 0
        func tick() async {
            done += 1
            await progress?(done, total)
        }

        var observations: [Observation] = []
        // 各快照内嵌的「版本-发布日期」清单合并成的版本时间线（每快照 25 条，合并后覆盖整年）
        var timeline: [String: Date] = [:]

        // Wayback：逐快照提取（近一年每个存档到的版本都取）。
        // slug 形式加入后近一年快照可达一百多个，按 6 个一组并发抓取，
        // 每组之间留一点间隔，避免触发 Wayback 限流。
        let chunkSize = 6
        var index = 0
        while index < snapshots.count {
            let chunk = Array(snapshots[index..<min(index + chunkSize, snapshots.count)])
            let fetched = await withTaskGroup(of: (Observation, [(String, Date)])?.self) { group in
                for snap in chunk {
                    group.addTask {
                        guard let found = await self.artwork(from: snap), let date = snap.date else {
                            return nil
                        }
                        let obs = Observation(
                            sortKey: date, date: date, version: found.version,
                            assetKey: found.asset, url: found.url, source: .wayback)
                        return (obs, found.timeline)
                    }
                }
                var results: [(Observation, [(String, Date)])] = []
                for await item in group {
                    if let item { results.append(item) }
                }
                return results
            }
            for (obs, pairs) in fetched {
                observations.append(obs)
                for (version, date) in pairs where timeline[version] == nil {
                    timeline[version] = date
                }
            }
            for _ in chunk { await tick() }
            index += chunkSize
            if index < snapshots.count {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }

        // Legacy：逐版本取图标（覆盖到的 App 是真正的每版本图标）。
        // 每版两次请求（copy 详情 + 图片校验），串行时几十个版本要等很久，
        // 按 6 个一组并发。
        let waybackVersions = Set(observations.compactMap(\.version))
        var legacyIndex = 0
        while legacyIndex < copyPlan.count {
            let chunk = Array(copyPlan[legacyIndex..<min(legacyIndex + 6, copyPlan.count)])
            let fetched = await withTaskGroup(of: Observation?.self) { group in
                for item in chunk {
                    group.addTask {
                        if let version = item.version.version, waybackVersions.contains(version) {
                            return nil
                        }
                        guard let iconUrl = await self.legacyCopyIcon(copyId: item.copyId),
                              await self.isRealImage(iconUrl) else { return nil }
                        return Observation(
                            sortKey: item.sortKey, date: item.version.date,
                            version: item.version.version,
                            assetKey: iconUrl, url: iconUrl, source: .legacy)
                    }
                }
                var results: [Observation] = []
                for await item in group {
                    if let item { results.append(item) }
                }
                return results
            }
            observations += fetched
            for _ in chunk { await tick() }
            legacyIndex += 6
        }

        // 当前版本图标兜底
        if let rawArtwork = app.artworkUrl512 ?? app.artworkUrl100,
           let asset = Self.assetBase(from: rawArtwork) {
            let url = "https://is1-ssl.mzstatic.com/image/thumb/\(asset)/1024x1024bb.jpg"
            let date = app.currentVersionReleaseDate.flatMap { HistoryDateParser.parse($0) }
            observations.append(Observation(
                sortKey: date ?? Date(), date: date, version: app.version,
                assetKey: asset, url: url, source: .current))
        }
        await tick()

        // 快照没直接标出版本的，按版本时间线的日期窗口补标
        let timelineSorted = timeline.sorted { $0.value < $1.value }
        if !timelineSorted.isEmpty {
            for i in observations.indices where observations[i].version == nil {
                if let d = observations[i].date,
                   let hit = timelineSorted.last(where: { $0.value <= d }) {
                    observations[i].version = hit.key
                }
            }
        }

        return Self.group(observations, timeline: timelineSorted)
    }

    /// 按时间排序后，把连续使用同一张图标的版本合并成一条。
    /// 版本清单用时间线补全：落在该图标存续窗口内的版本全部列出，
    /// 哪怕中间某个版本没有被快照直接抓到。
    private static func group(_ observations: [Observation],
                              timeline: [(key: String, value: Date)]) -> [HistoricalIcon] {
        let sorted = observations.sorted { $0.sortKey < $1.sortKey }
        var groups: [HistoricalIcon] = []
        for obs in sorted {
            if var last = groups.last, last.assetKey == obs.assetKey {
                if let v = obs.version, !last.versions.contains(v) {
                    last.versions.append(v)
                }
                if let d = obs.date {
                    if last.firstDate == nil { last.firstDate = d }
                    last.lastDate = d
                }
                if obs.source == .wayback { last.source = .wayback }
                groups[groups.count - 1] = last
            } else {
                groups.append(HistoricalIcon(
                    iconURLString: obs.url,
                    versions: obs.version.map { [$0] } ?? [],
                    firstDate: obs.date, lastDate: obs.date,
                    source: obs.source))
            }
        }

        if !timeline.isEmpty {
            // 图标只会在版本发布时更换：上一张图标最后一次被看到之后发布的版本，
            // 归下一张图标；上一张最后被看到时正在用的版本归上一张。
            for i in groups.indices {
                let after = i > 0 ? groups[i - 1].lastDate : nil
                let through = i + 1 < groups.count ? groups[i].lastDate : nil
                var versions = timeline.filter { pair in
                    if let after, pair.value <= after { return false }
                    if let through, pair.value > through { return false }
                    return true
                }.map(\.key)
                for v in groups[i].versions where !versions.contains(v) {
                    versions.append(v)
                }
                if !versions.isEmpty {
                    groups[i].versions = versions
                }
            }
        }
        return groups.reversed()
    }

    // MARK: Wayback planning

    private struct Snapshot {
        var timestamp: String
        var original: String
        var status: String
        var digest: String?
        var date: Date? { HistoryDateParser.parse(timestamp) }
    }

    /// 从 App Store 链接里取出 (地区, slug)：.../{cc}/app/{slug}/id123。
    private static func slugAndCountry(from trackViewUrl: String?) -> (country: String, slug: String)? {
        guard let trackViewUrl,
              let url = URL(string: trackViewUrl) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let idIndex = parts.firstIndex(where: { $0.hasPrefix("id") && Int($0.dropFirst(2)) != nil }),
              idIndex >= 3, parts[idIndex - 2] == "app" else { return nil }
        let rawSlug = parts[idIndex - 1]
        let slug = rawSlug.removingPercentEncoding ?? rawSlug
        guard slug != "app" else { return nil }
        return (parts[idIndex - 3].lowercased(), slug)
    }

    /// 把 App 名称规范化成商店 slug 的样子：小写、非字母数字段换成连字符。
    private static func normalizedSlug(from trackName: String) -> String? {
        var out = ""
        var lastWasDash = true
        for scalar in trackName.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? nil : out
    }

    /// 查另一个商店地区的同一 App，拿到那个地区的 slug（无 key，走 iTunes lookup）。
    private func lookupSlug(trackId: Int, country: String) async -> String? {
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")
        comps?.queryItems = [
            URLQueryItem(name: "id", value: String(trackId)),
            URLQueryItem(name: "country", value: country),
        ]
        guard let url = comps?.url,
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(SearchResponse.self, from: data) else {
            return nil
        }
        return decoded.results.first.flatMap { Self.slugAndCountry(from: $0.trackViewUrl)?.slug }
    }

    /// 收集要查的 CDX URL 形式。无 slug 形式只有跳转快照（淘宝近一年约 16 天），
    /// 带 slug 的形式是 200 直达页（淘宝并集约 136 天），是覆盖率的关键。
    /// 实测（2026-12-20）单次 CDX 精确查询约 0.5–3 秒，通配查询不可用，
    /// 所以按覆盖价值裁剪：近一年只查 apps 域 slug 形式（无 slug 形式
    /// 200 快照为 0）；更早年份查全部形式，但地区收窄到几个主要商店区
    /// （同一时代的图标资产各区基本一致），另补 itunes 时代带 ?mt=8 的形式。
    private func cdxCandidates(app: AppResult, country: String) async -> (recent: [String], older: [String]) {
        let trackId = app.trackId
        let cc = country.lowercased()
        let base = [
            "itunes.apple.com/app/id\(trackId)",
            "itunes.apple.com/\(cc)/app/id\(trackId)",
            "apps.apple.com/app/id\(trackId)",
            "apps.apple.com/\(cc)/app/id\(trackId)",
            "itunes.apple.com/app/id\(trackId)?mt=8",
            "itunes.apple.com/\(cc)/app/id\(trackId)?mt=8",
        ]
        var appsForms: [String] = []
        var olderForms: [String] = []

        var slugs: [(slug: String, origin: String?)] = []
        if let found = Self.slugAndCountry(from: app.trackViewUrl) {
            slugs.append((found.slug, found.country))
        }
        if let named = Self.normalizedSlug(from: app.trackName),
           !slugs.contains(where: { $0.slug == named }) {
            slugs.append((named, nil))
        }
        // 英文 slug 要靠美区 lookup 拿（国区名称是中文，规范化不出英文 slug）
        if cc != "us", let usSlug = await lookupSlug(trackId: trackId, country: "US"),
           !slugs.contains(where: { $0.slug == usSlug }) {
            slugs.append((usSlug, "us"))
        }

        for entry in slugs {
            // CDX 索引里存的是百分号编码后的 slug（如淘宝的 %E6%B7%98…），
            // 先解码再编码，保证候选形式与索引一致，中文 slug 才查得到。
            let decoded = entry.slug.removingPercentEncoding ?? entry.slug
            let isASCII = decoded.unicodeScalars.allSatisfy { $0.isASCII }
            let pathSlug = decoded.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? decoded
            let regions = isASCII
                ? ["us", "sg", "my", "gb", "au", "ca", "nz", "ph", "hk", "in"]
                : ["cn", "tw", "hk", "sg"]
            var allRegions = regions
            if let origin = entry.origin, !allRegions.contains(origin) {
                allRegions.append(origin)
            }
            if !allRegions.contains(cc) { allRegions.append(cc) }
            for region in allRegions {
                appsForms.append("apps.apple.com/\(region)/app/\(pathSlug)/id\(trackId)")
            }
            // 更早年份：地区收窄，apps 与 itunes 两域都查
            var olderRegions = isASCII ? ["us", "gb", "au", "hk"] : ["cn", "tw", "hk", "sg"]
            if let origin = entry.origin, !olderRegions.contains(origin) {
                olderRegions.append(origin)
            }
            if !olderRegions.contains(cc) { olderRegions.append(cc) }
            for region in olderRegions {
                olderForms.append("apps.apple.com/\(region)/app/\(pathSlug)/id\(trackId)")
                olderForms.append("itunes.apple.com/\(region)/app/\(pathSlug)/id\(trackId)")
            }
            // itunes 时代的商店链接常带 ?mt=8，CDX 里是独立形式
            olderForms.append("itunes.apple.com/\(cc)/app/\(pathSlug)/id\(trackId)?mt=8")
            if let origin = entry.origin, origin != cc {
                olderForms.append("itunes.apple.com/\(origin)/app/\(pathSlug)/id\(trackId)?mt=8")
            }
        }

        func deduped(_ list: [String]) -> [String] {
            var seen = Set<String>()
            return list.filter { seen.insert($0).inserted }
        }
        return (recent: deduped(appsForms),
                older: deduped(base + olderForms))
    }

    private func plannedSnapshots(app: AppResult, country: String) async -> [Snapshot] {
        let candidateSets = await cdxCandidates(app: app, country: country)
        let yearAgo = Date().addingTimeInterval(-366 * 24 * 3600)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        let fromParam = fmt.string(from: yearAgo)

        // 候选形式多，逐个串行查 CDX 会让「正在查询存档…」停留太久；
        // 近一年与更早年份的查询合成一个任务池，按 6 个一组并发。
        var jobs: [(url: String, recent: Bool)] = candidateSets.recent.map { ($0, true) }
        jobs += candidateSets.older.map { ($0, false) }
        var recent: [Snapshot] = []
        var older: [Snapshot] = []
        var start = 0
        while start < jobs.count {
            let base = start
            let chunk = Array(jobs[base..<min(base + 6, jobs.count)])
            let fetched = await withTaskGroup(of: (Bool, [Snapshot]).self) { group in
                for job in chunk {
                    group.addTask {
                        if job.recent {
                            return (true, await self.cdxSnapshots(url: job.url, collapse: "timestamp:8", from: fromParam, to: nil, limit: 500))
                        }
                        return (false, await self.cdxSnapshots(url: job.url, collapse: "timestamp:6", from: nil, to: fromParam, limit: 500))
                    }
                }
                var results: [(Bool, [Snapshot])] = []
                for await item in group { results.append(item) }
                return results
            }
            for (isRecent, snaps) in fetched {
                if isRecent { recent += snaps } else { older += snaps }
            }
            start += 6
            if start < jobs.count {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }

        // 近一年：按天去重（优先 200），全部保留（上限 160，超出均匀抽样）
        var byDay: [String: Snapshot] = [:]
        for snap in recent.sorted(by: { $0.timestamp < $1.timestamp }) {
            let day = String(snap.timestamp.prefix(8))
            if let existing = byDay[day] {
                if existing.status != "200" && snap.status == "200" { byDay[day] = snap }
            } else {
                byDay[day] = snap
            }
        }
        var recentPicked = byDay.values.sorted { $0.timestamp < $1.timestamp }
        // 内容摘要相同的快照页面完全一样（图标和版本都不会变），
        // 每种内容只抓最早和最晚两个（最晚的用来标图标用到了哪天）
        var firstByDigest: [String: Int] = [:]
        var lastByDigest: [String: Int] = [:]
        for (i, snap) in recentPicked.enumerated() {
            guard let digest = snap.digest, !digest.isEmpty else { continue }
            if firstByDigest[digest] == nil { firstByDigest[digest] = i }
            lastByDigest[digest] = i
        }
        let keepIndexes = Set(firstByDigest.values).union(lastByDigest.values)
        recentPicked = recentPicked.enumerated().filter { i, snap in
            guard let digest = snap.digest, !digest.isEmpty else { return true }
            return keepIndexes.contains(i)
        }.map(\.element)
        if recentPicked.count > 160 {
            recentPicked = Self.sample(recentPicked, maxCount: 160)
        }

        // 更早：每年取一个（优先 200）
        var byYear: [String: Snapshot] = [:]
        for snap in older.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard let date = snap.date, date < yearAgo else { continue }
            let year = String(snap.timestamp.prefix(4))
            if let existing = byYear[year] {
                if existing.status != "200" && snap.status == "200" { byYear[year] = snap }
            } else {
                byYear[year] = snap
            }
        }
        return (byYear.values.sorted { $0.timestamp < $1.timestamp } + recentPicked)
    }

    private func cdxSnapshots(url: String, collapse: String, from: String?, to: String?, limit: Int) async -> [Snapshot] {
        var comps = URLComponents(string: "https://web.archive.org/cdx/search/cdx")
        var items = [
            URLQueryItem(name: "url", value: url),
            URLQueryItem(name: "output", value: "json"),
            URLQueryItem(name: "fl", value: "timestamp,original,statuscode,digest"),
            // 只查 200：301 快照回放的不是存档页本身，抓回来要么白抓，
            // 要么串到现行页把新图标标成旧日期。
            URLQueryItem(name: "filter", value: "statuscode:200"),
            URLQueryItem(name: "collapse", value: collapse),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let from { items.append(URLQueryItem(name: "from", value: from)) }
        if let to { items.append(URLQueryItem(name: "to", value: to)) }
        comps?.queryItems = items
        guard let requestURL = comps?.url else { return [] }

        // Wayback 偶尔限流（429），等两秒重试一次
        for attempt in 0..<2 {
            guard let (data, response) = try? await session.data(from: requestURL),
                  let http = response as? HTTPURLResponse else {
                return []
            }
            if http.statusCode == 429, attempt == 0 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
            guard http.statusCode == 200,
                  let rows = try? JSONSerialization.jsonObject(with: data) as? [[String]] else {
                return []
            }
            return rows.dropFirst().compactMap { row in
                guard row.count >= 2 else { return nil }
                return Snapshot(timestamp: row[0], original: row[1],
                                status: row.count >= 3 ? row[2] : "200",
                                digest: row.count >= 4 ? row[3] : nil)
            }
        }
        return []
    }

    private func artwork(from snapshot: Snapshot) async -> (url: String, asset: String, version: String?, timeline: [(String, Date)])? {
        let replay = "https://web.archive.org/web/\(snapshot.timestamp)id_/\(snapshot.original)"
        guard let url = URL(string: replay) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        // Wayback 回放偶尔 429/5xx 或超时，隔 1.2 秒重试一次，
        // 免得一张快照失败就少一个版本。
        for attempt in 0..<2 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse else {
                continue
            }
            if http.statusCode == 429 || http.statusCode >= 500 {
                continue
            }
            guard http.statusCode == 200,
                  let rawHTML = String(data: data, encoding: .utf8) else {
                return nil
            }
            let html = rawHTML.replacingOccurrences(of: "\\/", with: "/")
            guard let asset = Self.extractArtworkAsset(from: html) else { return nil }
            let canonical = "https://is1-ssl.mzstatic.com/image/thumb/\(asset)/1024x1024bb.jpg"
            return (canonical, asset, Self.extractVersion(from: html), Self.extractTimeline(from: html))
        }
        return nil
    }

    static func extractArtworkAsset(from html: String) -> String? {
        if let og = firstMatch(in: html, pattern: #"property="og:image"[^>]*content="([^"]+)""#),
           let asset = assetBase(from: og) {
            return asset
        }
        if let artworkRange = html.range(of: "\"artwork\"") {
            let window = String(html[artworkRange.lowerBound...].prefix(600))
            if let asset = firstPurpleAsset(in: window) {
                return asset
            }
        }
        return firstPurpleAsset(in: html)
    }

    static func firstPurpleAsset(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"Purple\d+/[^"'\s]+"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let r = Range(match.range, in: text) else { continue }
            if let asset = assetBase(from: String(text[r])) {
                return asset
            }
        }
        return nil
    }

    static func assetBase(from raw: String) -> String? {
        guard let start = raw.range(of: "Purple") else { return nil }
        var path = String(raw[start.lowerBound...])
        for marker in ["\"", "'", " ", "\\", "<", ">", "?", "&"] {
            if let cut = path.range(of: marker) {
                path = String(path[..<cut.lowerBound])
            }
        }
        // PurpleSource 是分层图标的源文件、Placeholder 是占位图，都不是成品图标
        guard path.hasPrefix("Purple"), !path.hasPrefix("PurpleSource"),
              !path.contains("Placeholder") else { return nil }
        if let sourceRange = path.range(of: "/source/") {
            return String(path[..<sourceRange.upperBound].dropLast())
        }
        if let pngRange = path.range(of: ".png") {
            return String(path[..<pngRange.upperBound])
        }
        for ext in [".jpeg", ".jpg"] {
            if let extRange = path.range(of: ext) {
                let dir = String(path[..<extRange.lowerBound])
                guard let lastSlash = dir.lastIndex(of: "/") else { return nil }
                return String(dir[..<lastSlash]) + "/source"
            }
        }
        return nil
    }

    /// 快照当时的当前版本。注意页面里的 `"version":` 是站点构建版本、不能用；
    /// 以下模式按新→旧页面格式排序，均经淘宝四个年代快照实测。
    static func extractVersion(from html: String) -> String? {
        let patterns = [
            #""primarySubtitle"\s*:\s*"(?:Version|版本)\s*([0-9][0-9.]*)""#,
            #"whats-new__latest__version">(?:Version|版本)\s*([0-9][0-9.]*)"#,
            #"(?:Version|版本)\s+([0-9]+\.[0-9]+\.[0-9]+)"#,
            #"\\"versionDisplay\\":\\"([0-9][0-9.]*)\\""#,
        ]
        for pattern in patterns {
            if let hit = firstMatch(in: html, pattern: pattern) {
                return hit
            }
        }
        return nil
    }

    /// 快照内嵌的版本历史（版本号 + 发布日期），每快照 25 条。
    static func extractTimeline(from html: String) -> [(String, Date)] {
        // 新格式：渲染后的版本行自带 ISO 日期
        let rendered = allMatches(
            in: html,
            pattern: #">(?:Version |版本 )?([0-9]+\.[0-9]+\.[0-9]+)</(?:span|h4)>\s*<time datetime="([0-9]{4}-[0-9]{2}-[0-9]{2})""#)
        if !rendered.isEmpty {
            return rendered.compactMap { pair in
                guard pair.count >= 2, let date = HistoryDateParser.parse(pair[1]) else { return nil }
                return (pair[0], date)
            }
        }

        // 旧格式：转义 JSON 里的 versionHistory，只取第一个数组（本 App 的，
        // 页面还会嵌相关 App 的数组，取多了会串）
        guard let start = html.range(of: #"\"versionHistory\":["#) else { return [] }
        var scope = String(html[start.lowerBound...])
        if let second = scope.range(of: #"\"versionHistory\":["#,
                                     range: scope.index(scope.startIndex, offsetBy: 1)..<scope.endIndex) {
            scope = String(scope[..<second.lowerBound])
        }

        if scope.contains("releaseTimestamp") {
            // 2025 型：releaseTimestamp 与 versionDisplay 相邻
            let pairs = allMatches(
                in: scope,
                pattern: #"\\"releaseTimestamp\\":\\"([^"\\]+)\\",\\"versionDisplay\\":\\"([^"\\]+)\\""#)
            return pairs.compactMap { pair in
                guard pair.count >= 2, let date = HistoryDateParser.parse(pair[0]) else { return nil }
                return (pair[1], date)
            }
        }
        // 2022 型：versionDisplay 在前、releaseDate 在后（中间隔着更新说明）
        let pairs = allMatches(
            in: scope,
            pattern: #"\\"versionDisplay\\":\\"([^"\\]+)\\".{0,8000}?\\"releaseDate\\":\\"([0-9-]+)\\""#,
            dotMatchesNewlines: true)
        return pairs.compactMap { pair in
            guard pair.count >= 2, let date = HistoryDateParser.parse(pair[1]) else { return nil }
            return (pair[0], date)
        }
    }

    static func allMatches(in text: String, pattern: String,
                           dotMatchesNewlines: Bool = false) -> [[String]] {
        var options: NSRegularExpression.Options = []
        if dotMatchesNewlines { options.insert(.dotMatchesLineSeparators) }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            (1..<match.numberOfRanges).compactMap { i in
                Range(match.range(at: i), in: text).map { String(text[$0]) }
            }
        }
    }

    static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    // MARK: Legacy planning

    private struct CopyPlanItem {
        var version: LegacyVersion
        var copyId: String
        var sortKey: Date
    }

    private func legacyVersionList(trackId: Int) async -> [LegacyVersion] {
        var versions: [LegacyVersion] = []
        var nextURL: URL? = URL(string: "https://legacystore.app/api/v1/apps/\(trackId)/versions")
        var pages = 0
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        while let url = nextURL, pages < 3 {
            pages += 1
            guard let (data, response) = try? await session.data(from: url),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let page = try? decoder.decode(LegacyVersionsResponse.self, from: data) else {
                break
            }
            versions += page.data ?? []
            nextURL = page.nextUrl.flatMap { URL(string: $0) }
        }
        return versions
    }

    /// 近一年版本全部取；更早版本在总量可控时也全部取，否则均匀抽样。
    private func plannedCopyFetches(versions: [LegacyVersion]) -> [CopyPlanItem] {
        // 列表是新→旧；先算排序键：无日期的版本用相邻有日期版本推算
        var sortKeys: [Date] = []
        var ceiling: Date? = nil
        for version in versions {
            if let date = version.date {
                ceiling = date
                sortKeys.append(date)
            } else if let ceiling {
                sortKeys.append(ceiling.addingTimeInterval(24 * 3600))
            } else {
                sortKeys.append(Date())
            }
        }
        let yearAgo = Date().addingTimeInterval(-400 * 24 * 3600)
        var items: [CopyPlanItem] = []
        for (index, version) in versions.enumerated() {
            guard let copyId = version.copies?.first?.ipaId else { continue }
            items.append(CopyPlanItem(version: version, copyId: copyId, sortKey: sortKeys[index]))
        }
        let recent = items.filter { $0.sortKey >= yearAgo }
        let older = items.filter { $0.sortKey < yearAgo }
        let olderBudget = max(0, 80 - recent.count)
        let olderPicked = older.count > olderBudget ? Self.sample(older, maxCount: olderBudget) : older
        return (olderPicked + recent).sorted { $0.sortKey < $1.sortKey }
    }

    private func legacyCopyIcon(copyId: String) async -> String? {
        guard let url = URL(string: "https://legacystore.app/api/v1/copies/\(copyId)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let detail = try? decoder.decode(LegacyCopyDetail.self, from: data) else { return nil }
        return detail.copy?.binary?.iconUrl ?? detail.binary?.iconUrl
            ?? detail.copy?.iconUrl ?? detail.iconUrl
    }

    private func isRealImage(_ urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int else {
            return false
        }
        return width > 8
    }

    private static func sample<T>(_ items: [T], maxCount: Int) -> [T] {
        if maxCount <= 0 { return [] }
        if maxCount == 1 { return items.first.map { [$0] } ?? [] }
        guard items.count > maxCount else { return items }
        var picked: [T] = []
        let step = Double(items.count - 1) / Double(maxCount - 1)
        for i in 0..<maxCount {
            picked.append(items[Int((Double(i) * step).rounded())])
        }
        return picked
    }

    // MARK: Cache

    private struct HistoryCache: Codable {
        var fetchedAt: Date
        var icons: [HistoricalIcon]
    }

    private func cacheURL(trackId: Int) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("history-icons-v3-\(trackId).json")
    }

    func loadCache(trackId: Int) -> [HistoricalIcon]? {
        guard let url = cacheURL(trackId: trackId),
              let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(HistoryCache.self, from: data) else {
            return nil
        }
        return cache.icons
    }

    func cacheAge(trackId: Int) -> TimeInterval? {
        guard let url = cacheURL(trackId: trackId),
              let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(HistoryCache.self, from: data) else {
            return nil
        }
        return Date().timeIntervalSince(cache.fetchedAt)
    }

    func saveCache(trackId: Int, icons: [HistoricalIcon]) {
        guard let url = cacheURL(trackId: trackId),
              let data = try? JSONEncoder().encode(HistoryCache(fetchedAt: Date(), icons: icons)) else {
            return
        }
        try? data.write(to: url)
    }
}
