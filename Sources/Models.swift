import Foundation

struct AppResult: Identifiable, Codable, Hashable {
    var trackId: Int
    var trackName: String
    var artistId: Int?
    var artistName: String?
    var sellerName: String?
    var bundleId: String?
    var primaryGenreName: String?
    var artworkUrl512: String?
    var artworkUrl100: String?
    var trackViewUrl: String?
    var version: String?
    var currentVersionReleaseDate: String?
    var formattedPrice: String?
    var averageUserRating: Double?
    var userRatingCount: Int?
    var minimumOsVersion: String?
    var fileSizeBytes: String?

    var id: Int { trackId }

    /// 把 artworkUrl512 的尺寸段改写成目标尺寸（如 1024x1024bb），拿不到就回退原图。
    func iconURL(size: Int) -> URL? {
        guard let raw = artworkUrl512 ?? artworkUrl100 else { return nil }
        let sized = raw.replacingOccurrences(of: "512x512bb", with: "\(size)x\(size)bb")
            .replacingOccurrences(of: "100x100bb", with: "\(size)x\(size)bb")
        return URL(string: sized) ?? URL(string: raw)
    }

    var developerName: String { sellerName ?? artistName ?? "未知开发者" }

    var releaseDateText: String? {
        guard let raw = currentVersionReleaseDate else { return nil }
        let parser = ISO8601DateFormatter()
        guard let date = parser.date(from: raw) else { return raw }
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .none
        fmt.locale = Locale(identifier: "zh_CN")
        return fmt.string(from: date)
    }

    var fileSizeText: String? {
        guard let raw = fileSizeBytes, let bytes = Double(raw) else { return nil }
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: Int64(bytes))
    }
}

/// 接口原始结果：开发者查询会混入一条没有 trackId 的 artist 记录，先宽松解码再过滤。
struct RawResult: Decodable {
    var trackId: Int?
    var trackName: String?
    var artistId: Int?
    var artistName: String?
    var sellerName: String?
    var bundleId: String?
    var primaryGenreName: String?
    var artworkUrl512: String?
    var artworkUrl100: String?
    var trackViewUrl: String?
    var version: String?
    var currentVersionReleaseDate: String?
    var formattedPrice: String?
    var averageUserRating: Double?
    var userRatingCount: Int?
    var minimumOsVersion: String?
    var fileSizeBytes: String?

    func appResult() -> AppResult? {
        guard let trackId, let trackName else { return nil }
        return AppResult(
            trackId: trackId,
            trackName: trackName,
            artistId: artistId,
            artistName: artistName,
            sellerName: sellerName,
            bundleId: bundleId,
            primaryGenreName: primaryGenreName,
            artworkUrl512: artworkUrl512,
            artworkUrl100: artworkUrl100,
            trackViewUrl: trackViewUrl,
            version: version,
            currentVersionReleaseDate: currentVersionReleaseDate,
            formattedPrice: formattedPrice,
            averageUserRating: averageUserRating,
            userRatingCount: userRatingCount,
            minimumOsVersion: minimumOsVersion,
            fileSizeBytes: fileSizeBytes
        )
    }
}

struct SearchResponse: Decodable {
    var resultCount: Int
    var results: [RawResult]
}

enum Platform: String, CaseIterable, Identifiable {
    case iphone
    case ipad
    case mac

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iphone: return "iPhone"
        case .ipad: return "iPad"
        case .mac: return "Mac"
        }
    }

    /// iTunes Search API 的 entity 参数（Apple 官方文档）
    var entity: String {
        switch self {
        case .iphone: return "software"
        case .ipad: return "iPadSoftware"
        case .mac: return "desktopSoftware"
        }
    }
}

struct StoreCountry: Identifiable, Hashable {
    var code: String
    var name: String
    var id: String { code }
}

enum Countries {
    static let all: [StoreCountry] = [
        .init(code: "CN", name: "中国大陆"),
        .init(code: "US", name: "美国"),
        .init(code: "HK", name: "中国香港"),
        .init(code: "TW", name: "中国台湾"),
        .init(code: "JP", name: "日本"),
        .init(code: "KR", name: "韩国"),
        .init(code: "GB", name: "英国"),
        .init(code: "DE", name: "德国"),
        .init(code: "FR", name: "法国"),
        .init(code: "CA", name: "加拿大"),
        .init(code: "AU", name: "澳大利亚"),
        .init(code: "SG", name: "新加坡"),
        .init(code: "IN", name: "印度"),
        .init(code: "BR", name: "巴西"),
        .init(code: "RU", name: "俄罗斯"),
        .init(code: "IT", name: "意大利"),
        .init(code: "ES", name: "西班牙"),
        .init(code: "NL", name: "荷兰"),
        .init(code: "SE", name: "瑞典"),
        .init(code: "CH", name: "瑞士"),
        .init(code: "MX", name: "墨西哥"),
        .init(code: "ID", name: "印度尼西亚"),
        .init(code: "TH", name: "泰国"),
        .init(code: "VN", name: "越南"),
        .init(code: "PH", name: "菲律宾"),
        .init(code: "MY", name: "马来西亚"),
        .init(code: "TR", name: "土耳其"),
        .init(code: "AE", name: "阿联酋"),
        .init(code: "SA", name: "沙特阿拉伯"),
        .init(code: "PL", name: "波兰"),
    ]

    static func name(for code: String) -> String {
        all.first { $0.code == code }?.name ?? code
    }
}
