import Foundation

public struct HostFolders: Sendable {
    public let paths: [String]
    public let counts: [String: Int]
    public let rows: [String: [Profile]]

    public static func ancestors(_ path: String) -> [String] {
        var parent = ""
        return path.split(separator: "/").map { piece in
            parent = parent.isEmpty ? String(piece) : parent + "/" + piece
            return parent
        }
    }

    public static func valid(_ path: String) -> Bool {
        !path.isEmpty && path.utf8.count <= 1024 && path.split(separator: "/").count <= 32 &&
        !path.split(separator: "/", omittingEmptySubsequences: false).contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public init(groups: [String], profiles: [Profile]) {
        var counts = [String: Int]()
        var rows = [String: [Profile]]()
        for group in groups where Self.valid(group) {
            for path in Self.ancestors(group) { counts[path] = 0 }
        }
        for item in profiles {
            let path = Self.valid(item.group) ? item.group : ""
            rows[path, default: []].append(item)
            for parent in Self.ancestors(path) { counts[parent, default: 0] += 1 }
        }
        self.paths = counts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.counts = counts
        self.rows = rows
    }

    public func children(of path: String) -> [String] {
        let prefix = path.isEmpty ? "" : path + "/"
        return paths.filter { $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }
    }

    public func expanded(except collapsed: Set<String>) -> [String] {
        paths.filter { Self.ancestors($0).dropLast().allSatisfy { !collapsed.contains($0) } }
    }
}

extension Shelf {
    public func canMoveGroup(_ source: String, to target: String) -> Bool {
        let paths = HostFolders(groups: groups, profiles: profiles).paths
        guard paths.contains(source), !paths.contains(target),
              !target.hasPrefix(source + "/"), HostFolders.valid(target) else { return false }
        return paths.filter { $0.hasPrefix(source + "/") }.allSatisfy {
            HostFolders.valid(target + $0.dropFirst(source.count))
        }
    }

    public mutating func moveGroup(_ source: String, to target: String) {
        guard canMoveGroup(source, to: target) else { return }
        func rename(_ path: String) -> String {
            if path == source || path.hasPrefix(source + "/") { return target + path.dropFirst(source.count) }
            return path
        }
        groups = groups.map(rename)
        for i in profiles.indices { profiles[i].group = rename(profiles[i].group) }
    }

    public func hasDesktopDefaults(_ path: String) -> Bool {
        desktop?.rows("groupConfigs").contains { entry in
            guard let group = entry["path"] as? String else { return false }
            return group == path || group.hasPrefix(path + "/") || path.hasPrefix(group + "/")
        } ?? false
    }
}
