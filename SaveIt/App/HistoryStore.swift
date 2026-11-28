import Foundation
import AVFoundation
import UIKit
import ImageIO

struct HistoryItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var sourceURL: URL
    var platform: Platform
    var title: String?
    var kind: MediaKind
    var count: Int
    var date: Date
    var thumbName: String?
    var resolver: String
    var audioFile: String?
}

/// Download history (JSON + JPEG thumbnails in Documents/History).
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var items: [HistoryItem] = []
    private let dir: URL
    private var file: URL { dir.appendingPathComponent("history.json") }

    init() {
        dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("History", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([HistoryItem].self, from: d) { items = list }
    }

    func thumbURL(_ item: HistoryItem) -> URL? { item.thumbName.map { dir.appendingPathComponent($0) } }

    func add(_ item: HistoryItem) {
        items.insert(item, at: 0)
        if items.count > 300 { items.removeLast(items.count - 300) }
        persist()
    }

    func remove(_ item: HistoryItem) {
        if let t = thumbURL(item) { try? FileManager.default.removeItem(at: t) }
        items.removeAll { $0.id == item.id }
        persist()
    }

    func clear() {
        items.forEach { if let t = thumbURL($0) { try? FileManager.default.removeItem(at: t) } }
        items = []
        persist()
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: file, options: .atomic) }
    }

    /// Small JPEG thumbnail from a downloaded video or image.
    nonisolated static func makeThumbnail(from media: URL, kind: MediaKind) async -> Data? {
        await Thumbnailer.make(from: media, kind: kind)
    }

    func saveThumb(_ data: Data) -> String {
        let name = UUID().uuidString + ".jpg"
        try? data.write(to: dir.appendingPathComponent(name))
        return name
    }
}
