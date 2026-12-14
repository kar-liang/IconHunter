import Foundation
import ImageIO

enum IconSource: String, Codable {
    case legacy
    case wayback

    var title: String {
        switch self {
        case .legacy: return "Legacy 存档"
        case .wayback: return "Wayback 存档"
        }
    }
}

struct HistoricalIcon: Identifiable, Codable, Hashable {
    var iconURLString: String
    var version: String?
    var date: Date?
    var source: IconSource

    var id: String { iconURLString }
    var iconURL: URL? { URL(string: iconURLString) }

    /// mzstatic 链接可改尺寸段取大图；Legacy 的直链图保持原样。
    func sizedURL(_ size: Int) -> URL? {
        guard iconURLString.contains("mzstatic.com") else { return iconURL }
        let replaced = iconURLString.replacingOccurrences(
            of: #"\d+x\d+bb"#, with: "\(size)x\(size)bb", options: .regularExpression)
        return URL(string: replaced) ?? iconURL
    }

    var isResizable: Bool { iconURLString.contains("mzstatic.com") }

    /// 去掉尺寸段后的资产标识，用于跨源去重。
    var assetKey: String {
        iconURLString.replacingOccurrences(
            of: #"/\d+x\d+bb[^/]*$"#, with: "", options: .regularExpression)
    }

    var dateText: String? {
        guard let date else { return nil }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    var year: Int? {
        guard let date else { return nil }
        return Calendar(identifier: .gregorian).component(.year, from: date)
    }

    var label: String {
        if let version { return "v\(version)" }
        if let dateText { return dateText }
        return "存档图标"
    }
}

// MARK: - Legacy Store

private struct LegacyAppResponse: Decodable {
    var appStoreId: String?
    var name: String?
    var iconUrl: String?
    var versions: [LegacyVersion]?
}

private struct LegacyVersion: Decodable {
    var version: String?
    var iconUrl: String?
    var releaseDate: String?
    var releasedAt: String?
    var date: String?
    var firstSeenAt: String?
    var capturedAt: String?
    var copies: [LegacyCopy]?

    var anyDate: Date? {
        for raw in [releaseDate, releasedAt, date, firstSeenAt, capturedAt] {
            if let raw, let parsed = HistoryDateParser.parse(raw) { return parsed }
        }
        return nil
    }
}

private struct LegacyCopy: Decodable {
    var ipaId: String?
    var iconUrl: String?
}

private struct LegacyCopyDetail: Decodable {
    var iconUrl: String?
    var copy: LegacyCopy?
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

// MARK: - Service

struct HistoryIconService {
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.httpAdditionalHeaders = ["User-Agent": "IconHunter/1.1 (iOS; personal icon archive client)"]
        return URLSession(configuration: config)
    }()

    func fetch(app: AppResult, country: String) async -> [HistoricalIcon] {
        async let legacy = legacyIcons(trackId: app.trackId)
        async let wayback = waybackIcons(trackId: app.trackId, country: country)
        let (legacyResult, waybackResult) = await (legacy, wayback)

        // Wayback 是主源（1024 大图、覆盖新 App）；Legacy 只补 Wayback 没覆盖到的年份/版本
        let waybackYears = Set(waybackResult.compactMap(\.year))
        let waybackVersions = Set(waybackResult.compactMap(\.version))
        var merged = waybackResult
        var seen = Set(waybackResult.map(\.assetKey))
        for icon in legacyResult {
            let yearCovered = icon.year.map { waybackYears.contains($0) } ?? false
            let versionCovered = icon.version.map { waybackVersions.contains($0) } ?? false
            if yearCovered || versionCovered { continue }
            if seen.insert(icon.assetKey).inserted {
                merged.append(icon)
            }
        }
        merged.sort { a, b in
            switch (a.date, b.date) {
            case let (da?, db?): return da > db
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return (a.version ?? "") > (b.version ?? "")
            }
        }
        return merged
    }

    // MARK: Legacy

    private func legacyIcons(trackId: Int) async -> [HistoricalIcon] {
        guard let url = URL(string: "https://legacystore.app/api/v1/apps/\(trackId)"),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let app = try? decoder.decode(LegacyAppResponse.self, from: data) else { return [] }

        // 实测：App 层 icon_url 可能是 1×1 占位图，不采用；图标在 copy 详情里
        let versions = app.versions ?? []
        var icons: [HistoricalIcon] = []
        var needDetail: [(version: LegacyVersion, copyId: String)] = []
        for version in versions.reversed() {
            if let iconUrl = version.iconUrl ?? version.copies?.first(where: { $0.iconUrl != nil })?.iconUrl {
                icons.append(HistoricalIcon(iconURLString: iconUrl, version: version.version,
                                            date: version.anyDate, source: .legacy))
            } else if let copyId = version.copies?.first?.ipaId {
                needDetail.append((version, copyId))
            }
        }

        let sampled = Self.sample(needDetail, maxCount: 24)
        for item in sampled {
            if let iconUrl = await legacyCopyIcon(copyId: item.copyId) {
                icons.append(HistoricalIcon(iconURLString: iconUrl, version: item.version.version,
                                            date: item.version.anyDate, source: .legacy))
            }
        }

        var seen = Set<String>()
        let deduped = icons.filter { seen.insert($0.assetKey).inserted }
        // 过滤 1×1 占位图：下载验像素尺寸
        var validated: [HistoricalIcon] = []
        for icon in deduped {
            if await isRealImage(icon.iconURLString) {
                validated.append(icon)
            }
        }
        return validated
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
        return detail.iconUrl ?? detail.copy?.iconUrl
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

    // MARK: Wayback

    private struct Snapshot {
        var timestamp: String
        var original: String
        var status: String
        var date: Date? { HistoryDateParser.parse(timestamp) }
    }

    private func waybackIcons(trackId: Int, country: String) async -> [HistoricalIcon] {
        // 实测：四种 URL 形式缺一不可（itunes 形式 2016–2021 断档，要靠 cn 形式补）
        let cc = country.lowercased()
        let candidates = [
            "itunes.apple.com/app/id\(trackId)",
            "itunes.apple.com/\(cc)/app/id\(trackId)",
            "apps.apple.com/app/id\(trackId)",
            "apps.apple.com/\(cc)/app/id\(trackId)",
        ]
        var snapshots: [Snapshot] = []
        for candidate in candidates {
            snapshots += await cdxSnapshots(url: candidate)
        }
        guard !snapshots.isEmpty else { return [] }

        // 每年取一个：优先 200 快照，其次 301（回放时自动跟随到目标捕获）
        var byYear: [String: Snapshot] = [:]
        for snap in snapshots.sorted(by: { $0.timestamp < $1.timestamp }) {
            let year = String(snap.timestamp.prefix(4))
            if let existing = byYear[year] {
                if existing.status != "200" && snap.status == "200" {
                    byYear[year] = snap
                }
            } else {
                byYear[year] = snap
            }
        }
        let yearly = byYear.values.sorted { $0.timestamp < $1.timestamp }

        var icons: [HistoricalIcon] = []
        for snap in yearly {
            if let found = await artwork(from: snap) {
                icons.append(HistoricalIcon(iconURLString: found.url, version: found.version,
                                            date: snap.date, source: .wayback))
            }
        }
        var seen = Set<String>()
        return icons.filter { seen.insert($0.assetKey).inserted }
    }

    private func cdxSnapshots(url: String) async -> [Snapshot] {
        var comps = URLComponents(string: "https://web.archive.org/cdx/search/cdx")
        comps?.queryItems = [
            URLQueryItem(name: "url", value: url),
            URLQueryItem(name: "output", value: "json"),
            URLQueryItem(name: "fl", value: "timestamp,original,statuscode"),
            URLQueryItem(name: "filter", value: "statuscode:(200|301)"),
            URLQueryItem(name: "collapse", value: "timestamp:6"),
            URLQueryItem(name: "limit", value: "500"),
        ]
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

    private func artwork(from snapshot: Snapshot) async -> (url: String, version: String?)? {
        let replay = "https://web.archive.org/web/\(snapshot.timestamp)id_/\(snapshot.original)"
        guard let url = URL(string: replay),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let rawHTML = String(data: data, encoding: .utf8) else {
            return nil
        }
        // shoebox JSON 里斜杠可能被转义，先还原
        let html = rawHTML.replacingOccurrences(of: "\\/", with: "/")
        guard let asset = Self.extractArtworkAsset(from: html) else { return nil }
        let canonical = "https://is1-ssl.mzstatic.com/image/thumb/\(asset)/1024x1024bb.jpg"
        return (canonical, Self.extractVersion(from: html))
    }

    /// 从存档 HTML 里提取图标资产路径（PurpleNNN/...，不含尺寸段）。
    /// 优先级：og:image → artwork 字段附近 → 第一个 PurpleNNN 资产（截图是 PurpleSource，要排除）。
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

    /// 把各种历史链接形式归一成资产基路径：
    /// - .../Purple41/v4/3b/80/3e/<uuid>/icon175x175.jpeg（r30 旧式）→ Purple41/v4/3b/80/3e/<uuid>/source
    /// - .../Purple127/v4/.../<uuid>/source/175x175bb.jpg → Purple127/v4/.../<uuid>/source
    /// - .../Purple221/v4/.../<uuid>/AppIcon....png/512x512bb.jpg → Purple221/v4/.../<uuid>/AppIcon....png
    static func assetBase(from raw: String) -> String? {
        guard let start = raw.range(of: "Purple") else { return nil }
        var path = String(raw[start.lowerBound...])
        // 截断到资产相关部分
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
        if let jpegRange = path.range(of: ".jpeg") {
            let dir = String(path[..<jpegRange.lowerBound])
            guard let lastSlash = dir.lastIndex(of: "/") else { return nil }
            return String(dir[..<lastSlash]) + "/source"
        }
        if let jpgRange = path.range(of: ".jpg") {
            let dir = String(path[..<jpgRange.lowerBound])
            guard let lastSlash = dir.lastIndex(of: "/") else { return nil }
            return String(dir[..<lastSlash]) + "/source"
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

    // MARK: Cache

    private struct HistoryCache: Codable {
        var fetchedAt: Date
        var icons: [HistoricalIcon]
    }

    private func cacheURL(trackId: Int) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("history-icons-\(trackId).json")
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
