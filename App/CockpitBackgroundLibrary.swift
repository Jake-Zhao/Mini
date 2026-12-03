import Foundation

enum CockpitMediaKind: String, Codable {
    case photo, video

    var label: String { self == .photo ? "相册照片" : "相册视频" }
}

struct CockpitMediaSelection: Equatable {
    let kind: CockpitMediaKind
    let url: URL
}

/// A small, atomic manifest per orientation. Store only filenames, not the
/// absolute sandbox path, and never replace a working file in place.
struct CockpitBackgroundLibrary {
    private struct Manifest: Codable {
        let kind: CockpitMediaKind
        let filename: String
    }

    let root: URL
    private let files = FileManager.default

    func selection(for orientation: CockpitOrientation) -> CockpitMediaSelection? {
        let container = directory(for: orientation)
        guard let data = try? Data(contentsOf: manifest(in: container)),
              let saved = try? JSONDecoder().decode(Manifest.self, from: data),
              UUID(uuidString: (saved.filename as NSString).deletingPathExtension) != nil,
              let ext = Self.fileExtension(saved.filename),
              saved.kind != .photo || ext == "jpg" else { return nil }
        let url = container.appendingPathComponent(saved.filename, isDirectory: false)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              files.isReadableFile(atPath: url.path) else { return nil }
        return CockpitMediaSelection(kind: saved.kind, url: url)
    }

    func install(_ staged: URL, kind: CockpitMediaKind, for orientation: CockpitOrientation) throws -> CockpitMediaSelection {
        let container = directory(for: orientation)
        let previous = selection(for: orientation)
        let ext = kind == .photo ? "jpg" : Self.fileExtension(staged.lastPathComponent) ?? "mov"
        let filename = UUID().uuidString + "." + ext
        let destination = container.appendingPathComponent(filename, isDirectory: false)
        try files.createDirectory(at: container, withIntermediateDirectories: true)
        try files.moveItem(at: staged, to: destination)
        do {
            try JSONEncoder().encode(Manifest(kind: kind, filename: filename))
                .write(to: manifest(in: container), options: .atomic)
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
        if let previous { try? files.removeItem(at: previous.url) }
        return CockpitMediaSelection(kind: kind, url: destination)
    }

    func reset(_ orientation: CockpitOrientation) throws {
        let current = selection(for: orientation)
        let file = manifest(in: directory(for: orientation))
        if files.fileExists(atPath: file.path) { try files.removeItem(at: file) }
        if let current { try? files.removeItem(at: current.url) }
    }

    static func fileExtension(_ filename: String) -> String? {
        let ext = (filename as NSString).pathExtension
        guard (1...8).contains(ext.utf8.count), ext.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else { return nil }
        return ext.lowercased()
    }

    private func directory(for orientation: CockpitOrientation) -> URL {
        root.appendingPathComponent(orientation.rawValue, isDirectory: true)
    }

    private func manifest(in directory: URL) -> URL {
        directory.appendingPathComponent("selection.json", isDirectory: false)
    }
}

/// Only the most recent chosen item for a particular orientation can commit.
struct CockpitImportRequests {
    private var pending: [CockpitOrientation: UUID] = [:]

    mutating func begin(for orientation: CockpitOrientation) -> UUID {
        let request = UUID()
        pending[orientation] = request
        return request
    }

    func isCurrent(_ request: UUID, for orientation: CockpitOrientation) -> Bool {
        pending[orientation] == request
    }

    mutating func cancel(for orientation: CockpitOrientation) {
        pending[orientation] = nil
    }
}
