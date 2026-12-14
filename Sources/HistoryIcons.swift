import Foundation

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

        var seen = Set<String>()
        var merged: [HistoricalIcon] = []
        for icon in legacyResult + waybackResult where seen.insert(icon.assetKey).inserted {
            merged.append(icon)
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

        var icons: [HistoricalIcon] = []
        if let iconUrl = app.iconUrl {
            icons.append(HistoricalIcon(iconURLString: iconUrl, version: nil, date: nil, source: .legacy))
        }

        let versions = app.versions ?? []
        var needDetail: [(version: LegacyVersion, copyId: String)] = []
        // API 版本列表为新到旧；倒序遍历让同一图标保留最早出现的版本标注
        for version in versions.reversed() {
            if let iconUrl = version.iconUrl ?? version.copies?.first(where: { $0.iconUrl != nil })?.iconUrl {
                icons.append(HistoricalIcon(iconURLString: iconUrl, version: version.version,
                                            date: version.anyDate, source: .legacy))
            } else if let copyId = version.copies?.first?.ipaId {
                needDetail.append((version, copyId))
            }
        }

        // 版本层没图标时查 copy 详情，均匀抽样控制请求量（存档站要求合理频率）
        let sampled = Self.sample(needDetail, maxCount: 24)
        for item in sampled {
            if let iconUrl = await legacyCopyIcon(copyId: item.copyId) {
                icons.append(HistoricalIcon(iconURLString: iconUrl, version: item.version.version,
                                            date: item.version.anyDate, source: .legacy))
            }
        }

        var seen = Set<String>()
        return icons.filter { seen.insert($0.assetKey).inserted }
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
        var date: Date? { HistoryDateParser.parse(timestamp) }
    }

    private func waybackIcons(trackId: Int, country: String) async -> [HistoricalIcon] {
        let candidates = [
            "itunes.apple.com/app/id\(trackId)",
            "apps.apple.com/app/id\(trackId)",
            "apps.apple.com/\(country.lowercased())/app/id\(trackId)",
        ]
        var snapshots: [Snapshot] = []
        for candidate in candidates {
            snapshots += await cdxSnapshots(url: candidate)
        }
        guard !snapshots.isEmpty else { return [] }

        // 每年取最早一个快照，控制抓取量
        var byYear: [String: Snapshot] = [:]
        for snap in snapshots.sorted(by: { $0.timestamp < $1.timestamp }) {
            let year = String(snap.timestamp.prefix(4))
            if byYear[year] == nil { byYear[year] = snap }
        }
        let yearly = byYear.values.sorted { $0.timestamp < $1.timestamp }

        var icons: [HistoricalIcon] = []
        for snap in yearly {
            if let iconURL = await artworkURL(from: snap) {
                icons.append(HistoricalIcon(iconURLString: iconURL, version: nil,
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
            URLQueryItem(name: "fl", value: "timestamp,original"),
            URLQueryItem(name: "filter", value: "statuscode:200"),
            URLQueryItem(name: "collapse", value: "timestamp:6"),
            URLQueryItem(name: "limit", value: "300"),
        ]
        guard let requestURL = comps?.url,
              let (data, response) = try? await session.data(from: requestURL),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String]] else {
            return []
        }
        return rows.dropFirst().compactMap { row in
            guard row.count >= 2 else { return nil }
            return Snapshot(timestamp: row[0], original: row[1])
        }
    }

    private func artworkURL(from snapshot: Snapshot) async -> String? {
        let replay = "https://web.archive.org/web/\(snapshot.timestamp)id_/\(snapshot.original)"
        guard let url = URL(string: replay),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }
        let patterns = [
            #"https://is\d-ssl\.mzstatic\.com/image/thumb/Purple[^"'\s]+?\.png/\d+x\d+bb[^"'\s]*"#,
            #"https://is\d-ssl\.mzstatic\.com/image/thumb/Purple[^"'\s]+?\.png/[^"'\s]*"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let range = Range(match.range, in: html) {
                return String(html[range])
            }
        }
        return nil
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
