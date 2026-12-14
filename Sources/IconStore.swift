import Foundation
import Observation

@Observable
final class IconStore {
    var history: [AppResult] = []
    var favorites: [AppResult] = []

    private let historyKey = "icon_history_v1"
    private let favoritesKey = "icon_favorites_v1"
    private let historyLimit = 50

    init() {
        history = Self.load(key: historyKey)
        favorites = Self.load(key: favoritesKey)
    }

    func record(_ app: AppResult) {
        history.removeAll { $0.trackId == app.trackId }
        history.insert(app, at: 0)
        if history.count > historyLimit {
            history = Array(history.prefix(historyLimit))
        }
        Self.save(history, key: historyKey)
    }

    func clearHistory() {
        history = []
        Self.save(history, key: historyKey)
    }

    func isFavorite(_ app: AppResult) -> Bool {
        favorites.contains { $0.trackId == app.trackId }
    }

    func toggleFavorite(_ app: AppResult) {
        if isFavorite(app) {
            favorites.removeAll { $0.trackId == app.trackId }
        } else {
            favorites.insert(app, at: 0)
        }
        Self.save(favorites, key: favoritesKey)
    }

    private static func load(key: String) -> [AppResult] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([AppResult].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func save(_ apps: [AppResult], key: String) {
        if let data = try? JSONEncoder().encode(apps) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
