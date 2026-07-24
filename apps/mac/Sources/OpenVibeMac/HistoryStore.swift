import Foundation

extension Notification.Name {
    static let openVibeHistoryChanged = Notification.Name("openvibe.history.changed")
}

struct HistoryItem: Codable {
    let id: UUID
    let text: String
    let audioPath: String?
    let audioPaths: [String]?
    let createdAt: Date
    let durationSeconds: Double?
    let activeApp: String?

    var allAudioPaths: [String] {
        if let audioPaths, !audioPaths.isEmpty {
            return audioPaths
        }
        if let audioPath {
            return [audioPath]
        }
        return []
    }

    init(id: UUID, text: String, audioPaths: [String], createdAt: Date, durationSeconds: Double?, activeApp: String?) {
        self.id = id
        self.text = text
        self.audioPath = audioPaths.first
        self.audioPaths = audioPaths
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.activeApp = activeApp
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        audioPath = try container.decodeIfPresent(String.self, forKey: .audioPath)
        audioPaths = try container.decodeIfPresent([String].self, forKey: .audioPaths)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
        activeApp = try container.decodeIfPresent(String.self, forKey: .activeApp)
    }
}

final class HistoryStore {
    static let shared = HistoryStore()

    private let defaults = UserDefaults.standard
    private let key = "openvibe.history.structuredItems"
    private let legacyTextKey = "openvibe.history.items"
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    var items: [HistoryItem] {
        if let data = defaults.data(forKey: key),
           let decoded = try? decoder.decode([HistoryItem].self, from: data) {
            return decoded
        }

        let legacyItems = defaults.stringArray(forKey: legacyTextKey) ?? []
        guard !legacyItems.isEmpty else { return [] }

        let migrated = legacyItems.map {
            HistoryItem(id: UUID(), text: $0, audioPaths: [], createdAt: Date(), durationSeconds: nil, activeApp: nil)
        }
        save(migrated)
        return migrated
    }

    func append(text: String, audioURLs: [URL], durationSeconds: Double?, activeApp: String?) {
        var updated = items
        updated.insert(
            HistoryItem(
                id: UUID(),
                text: text,
                audioPaths: audioURLs.map(\.path),
                createdAt: Date(),
                durationSeconds: durationSeconds,
                activeApp: activeApp
            ),
            at: 0
        )
        let limitedItems = limited(updated)
        deleteAudioFiles(for: Array(updated.dropFirst(limitedItems.count)))
        save(limitedItems)
        DictionaryStore.shared.learn(from: text)
        notifyChanged()
    }

    func pruneToLimit() {
        save(limited(items))
        notifyChanged()
    }

    func delete(id: UUID) {
        let currentItems = items
        deleteAudioFiles(for: currentItems.filter { $0.id == id })
        save(currentItems.filter { $0.id != id })
        notifyChanged()
    }

    func updateLatest(text: String) {
        var updated = items
        guard !updated.isEmpty else { return }
        let latest = updated[0]
        updated[0] = HistoryItem(
            id: latest.id,
            text: text,
            audioPaths: latest.allAudioPaths,
            createdAt: latest.createdAt,
            durationSeconds: latest.durationSeconds,
            activeApp: latest.activeApp
        )
        save(updated)
        notifyChanged()
    }

    private func limited(_ items: [HistoryItem]) -> [HistoryItem] {
        let limit = SettingsStore.shared.historyLimit
        if items.count > limit {
            return Array(items.prefix(limit))
        }
        return items
    }

    private func save(_ items: [HistoryItem]) {
        guard let data = try? encoder.encode(items) else { return }
        defaults.set(data, forKey: key)
    }

    private func deleteAudioFiles(for items: [HistoryItem]) {
        let fileManager = FileManager.default
        for item in items {
            for audioPath in item.allAudioPaths {
                try? fileManager.removeItem(atPath: audioPath)
            }
        }
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .openVibeHistoryChanged, object: self)
    }
}
