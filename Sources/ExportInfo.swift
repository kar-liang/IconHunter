import Foundation

extension AppResult {
    /// 给 AltGallery 收录、发帖子用的文本版信息。
    var catalogText: String {
        var lines: [String] = []
        lines.append("名称：\(trackName)")
        lines.append("开发者：\(developerName)")
        if let bundleId { lines.append("Bundle ID：\(bundleId)") }
        lines.append("App ID：\(trackId)")
        if let version { lines.append("版本：\(version)") }
        if let primaryGenreName { lines.append("类别：\(primaryGenreName)") }
        if let trackViewUrl { lines.append("商店链接：\(trackViewUrl)") }
        if let icon = iconURL(size: 1024) { lines.append("图标链接：\(icon.absoluteString)") }
        return lines.joined(separator: "\n")
    }

    /// JSON 版收录信息，方便贴进源配置或脚本。
    var catalogJSON: String {
        var dict: [String: Any] = [
            "name": trackName,
            "developer": developerName,
            "appId": trackId,
        ]
        if let bundleId { dict["bundleId"] = bundleId }
        if let version { dict["version"] = version }
        if let primaryGenreName { dict["genre"] = primaryGenreName }
        if let trackViewUrl { dict["storeUrl"] = trackViewUrl }
        if let icon = iconURL(size: 1024) { dict["iconUrl"] = icon.absoluteString }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return catalogText
        }
        return text
    }

    static func catalogText(for apps: [AppResult]) -> String {
        apps.map(\.catalogText).joined(separator: "\n\n")
    }
}
