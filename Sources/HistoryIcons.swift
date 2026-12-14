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
        let snapshots = await plannedSnapshots(trackId: app.trackId, country: country)
        let legacyVersions = await legacyVersionList(trackId: app.trackId)
        let copyPlan = plannedCopyFetches(versions: legacyVersions)
        let total = snapshots.count + copyPlan.count + 1
        var done = 0
        func tick() async {
            done += 1
            await progress?(done, total)
        }

        var observations: [Observation] = []

        // Wayback：逐快照提取（近一年每个存档到的版本都取）
        for snap in snapshots {
            if let found = await artwork(from: snap), let date = snap.date {
                observations.append(Observation(
                    sortKey: date, date: date, version: found.version,
                    assetKey: found.asset, url: found.url, source: .wayback))
            }
            await tick()
        }

        // Legacy：逐版本取图标（覆盖到的 App 是真正的每版本图标）
        let waybackVersions = Set(observations.compactMap(\.version))
        for item in copyPlan {
            if let version = item.version.version, waybackVersions.contains(version) {
                await tick()
                continue
            }
            if let iconUrl = await legacyCopyIcon(copyId: item.copyId),
               await isRealImage(iconUrl) {
                observations.append(Observation(
                    sortKey: item.sortKey, date: item.version.date,
                    version: item.version.version,
                    assetKey: iconUrl, url: iconUrl, source: .legacy))
            }
            await tick()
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

        return Self.group(observations)
    }

    /// 按时间排序后，把连续使用同一张图标的版本合并成一条（版本清单保留全部）。
    private static func group(_ observations: [Observation]) -> [HistoricalIcon] {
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
        return groups.reversed()
    }

    // MARK: Wayback planning

    private struct Snapshot {
        var timestamp: String
        var original: String
        var status: String
        var date: Date? { HistoryDateParser.parse(timestamp) }
    }

    private func plannedSnapshots(trackId: Int, country: String) async -> [Snapshot] {
        let cc = country.lowercased()
        let candidates = [
            "itunes.apple.com/app/id\(trackId)",
            "itunes.apple.com/\(cc)/app/id\(trackId)",
            "apps.apple.com/app/id\(trackId)",
            "apps.apple.com/\(cc)/app/id\(trackId)",
        ]
        let yearAgo = Date().addingTimeInterval(-366 * 24 * 3600)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        let fromParam = fmt.string(from: yearAgo)

        var recent: [Snapshot] = []
        var older: [Snapshot] = []
        for candidate in candidates {
            recent += await cdxSnapshots(url: candidate, collapse: "timestamp:8", from: fromParam, limit: 500)
            older += await cdxSnapshots(url: candidate, collapse: "timestamp:6", from: nil, limit: 500)
        }

        // 近一年：按天去重（优先 200），全部保留（上限 60，超出均匀抽样）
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
        if recentPicked.count > 60 {
            recentPicked = Self.sample(recentPicked, maxCount: 60)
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

    private func cdxSnapshots(url: String, collapse: String, from: String?, limit: Int) async -> [Snapshot] {
        var comps = URLComponents(string: "https://web.archive.org/cdx/search/cdx")
        var items = [
            URLQueryItem(name: "url", value: url),
            URLQueryItem(name: "output", value: "json"),
            URLQueryItem(name: "fl", value: "timestamp,original,statuscode"),
            URLQueryItem(name: "filter", value: "statuscode:(200|301)"),
            URLQueryItem(name: "collapse", value: collapse),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let from { items.append(URLQueryItem(name: "from", value: from)) }
        comps?.queryItems = items
        guard let requestURL = comps?.url,
              let (data, response) = try? await session.data(from: requestURL),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String]] else {
            return []
        }
        return rows.dropFirst().compactMap { row in
            guard row.count >= 2 else { return nil }
            return Snapshot(timestamp: row[0], original: row[1],
                            status: row.count >= 3 ? row[2] : "200")
        }
    }

    private func artwork(from snapshot: Snapshot) async -> (url: String, asset: String, version: String?)? {
        let replay = "https://web.archive.org/web/\(snapshot.timestamp)id_/\(snapshot.original)"
        guard let url = URL(string: replay),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let rawHTML = String(data: data, encoding: .utf8) else {
            return nil
        }
        let html = rawHTML.replacingOccurrences(of: "\\/", with: "/")
        guard let asset = Self.extractArtworkAsset(from: html) else { return nil }
        let canonical = "https://is1-ssl.mzstatic.com/image/thumb/\(asset)/1024x1024bb.jpg"
        return (canonical, asset, Self.extractVersion(from: html))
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
        guard path.hasPrefix("Purple"), !path.hasPrefix("PurpleSource") else { return nil }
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

    static func extractVersion(from html: String) -> String? {
        firstMatch(in: html, pattern: #""version"\s*:\s*"([0-9][0-9.]*)""#)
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
        guard let url = URL(string: "https://legacystore.app/api/v1/copies/\(copyId)"),
              let (data, response) = try? await session.data(from: url),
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
        guard let url = URL(string: urlString),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int else {
            return false
        }
        return width > 8
    }

    private static func sample<T>(_ items: [T], maxCount: Int) -> [T] {
        guard items.count > maxCount, maxCount > 1 else { return items }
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
            .appendingPathComponent("history-icons-v2-\(trackId).json")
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
