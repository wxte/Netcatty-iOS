import Foundation

public struct VaultNote: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID().uuidString
    public var title = ""
    public var content = ""
    public var group = ""
    public var tags: [String] = []
    public var linkedHostIds: [String] = []
    public var isPinned = false
    public var createdAt: Int64
    public var updatedAt: Int64

    public init() {
        createdAt = Int64(Date().timeIntervalSince1970 * 1000)
        updatedAt = createdAt
    }

    init?(row: SyncRow) {
        self.init()
        guard let id = row["id"] as? String, !id.isEmpty, let title = row["title"] as? String,
              let content = row["content"] as? String else { return nil }
        self.id = id
        self.title = title
        self.content = content
        group = row["group"] as? String ?? ""
        tags = row["tags"] as? [String] ?? []
        linkedHostIds = row["linkedHostIds"] as? [String] ?? []
        isPinned = row["isPinned"] as? Bool ?? false
        createdAt = (row["createdAt"] as? NSNumber)?.int64Value ?? 0
        updatedAt = (row["updatedAt"] as? NSNumber)?.int64Value ?? createdAt
    }

    var row: SyncRow {
        ["id": id, "title": title, "content": content, "group": group, "tags": tags,
         "linkedHostIds": linkedHostIds, "isPinned": isPinned, "createdAt": createdAt, "updatedAt": updatedAt]
    }
}

extension Shelf {
    public var notes: [VaultNote] {
        get { savedNotes ?? [] }
        set { savedNotes = newValue }
    }
    public var noteGroups: [String] {
        get { savedNoteGroups ?? [] }
        set { savedNoteGroups = newValue }
    }
}
