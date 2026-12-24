import Foundation

/// Hands photos from the share sheet to the app through a folder both can open.
enum SharedPhotos {
    private static var box: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String)
            .flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }?.appendingPathComponent("photos", isDirectory: true)
    }
    private static var arrived: URL? { box?.appendingPathComponent("arrived", isDirectory: true) }

    /// A new empty folder to fill. Call `send` once every photo is in it.
    static func newBatch() throws -> URL {
        guard let box else { throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "The app group is not set up. Check signing in Xcode."]) }
        let batch = box.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        return batch
    }

    /// Moves in one step, so the app never sees half a batch.
    static func send(_ batch: URL) throws {
        guard let arrived else { return }
        try? FileManager.default.removeItem(at: arrived)
        try FileManager.default.moveItem(at: batch, to: arrived)
    }

    static var areWaiting: Bool { arrived.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    /// Takes the photos that have arrived, in order. They become the app's own and leave the shared folder.
    static func collect() -> [URL] {
        guard let box, let arrived, FileManager.default.fileExists(atPath: arrived.path) else { return [] }
        empty()
        do {
            try FileManager.default.moveItem(at: arrived, to: showing)
            try? FileManager.default.removeItem(at: box) // and anything an interrupted share left behind
            return try FileManager.default.contentsOfDirectory(at: showing, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch { return [] }
    }

    /// Photos on show. A temporary copy, deleted when the show ends or the app next starts.
    static let showing = FileManager.default.temporaryDirectory.appendingPathComponent("showing", isDirectory: true)
    static func empty() { try? FileManager.default.removeItem(at: showing) }
}
