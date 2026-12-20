import Foundation
import NetcattyCore

extension FileDirectory {
    func createZip(_ items: [RemoteItem], name: String, progress: FileProgress?) async throws {
        let files = try items.map { try localURL($0.name) }
        try await ZipWriter.create(files, at: localURL(name), progress: progress)
    }
}
