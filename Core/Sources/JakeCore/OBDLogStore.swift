import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Session logs in an app-owned directory. Use one store on a serial queue
/// so appends, rotation, listing, and explicit deletion cannot interleave.
public final class OBDLogStore {
    public struct Entry: Identifiable, Sendable {
        public let url: URL
        public let byteCount: Int64
        public let isWriting: Bool
        public var id: URL { url }
        fileprivate let deviceNumber: UInt64
        fileprivate let fileNumber: UInt64
    }

    public struct Snapshot: Sendable {
        public let files: [Entry]
        public let totalBytes: Int64

        fileprivate init(files: [Entry]) {
            self.files = files
            totalBytes = files.reduce(0) { $0 + $1.byteCount }
        }
    }

    private enum StoreError: LocalizedError {
        case fileCreation(String), oversizedRecord, invalidDirectory, unlistedFile, activeFile

        var errorDescription: String? {
            switch self {
            case let .fileCreation(name): return "无法创建日志 \(name)"
            case .oversizedRecord: return "单条 OBD 日志超过文件大小限额"
            case .invalidDirectory: return "OBD 日志位置不是常规目录"
            case .unlistedFile: return "所选日志已变更或不在本应用的日志目录中"
            case .activeFile: return "此分卷正在写入，无法删除"
            }
        }
    }

    private let directory: URL
    private let maxFileBytes: Int
    private let sessionID = UUID().uuidString
    private let timestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()
    private var part = 0
    private var file: FileHandle?
    private var activeURL: URL?
    private var written = 0

    public init(directory: URL, maxFileBytes: Int = 4 * 1024 * 1024) {
        self.directory = directory
        self.maxFileBytes = maxFileBytes
    }

    deinit { try? close() }

    public func append(_ category: String, _ message: String, at date: Date = Date()) throws {
        let stamp = timestamp.string(from: date)
        let line = Data("[\(stamp)] [\(Self.escape(category))] \(Self.escape(message))\n".utf8)
        if let file, written + line.count <= maxFileBytes {
            do { try file.write(contentsOf: line); written += line.count }
            catch { discardHandle(); throw error }
            return
        }
        let nextPart = part + 1
        let header = Data("[\(stamp)] [SYS] OBD journal session=\(sessionID) part=\(nextPart) UTC\n".utf8)
        guard header.count + line.count <= maxFileBytes else { throw StoreError.oversizedRecord }
        try close()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // stays local until explicitly shared
        try folder.setResourceValues(values)
        #endif
        part = nextPart
        let name = "obd-\(stamp.replacingOccurrences(of: ":", with: "-"))-\(sessionID)-\(String(format: "%06d", part)).log"
        let url = directory.appendingPathComponent(name, isDirectory: false)
        guard !FileManager.default.fileExists(atPath: url.path), FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw StoreError.fileCreation(name)
        }
        let handle = try FileHandle(forWritingTo: url)
        file = handle
        activeURL = url
        do {
            var record = header
            record.append(line)
            try handle.write(contentsOf: record)
            written = record.count
        } catch {
            discardHandle()
            throw error
        }
    }

    public func synchronize() throws {
        do { try file?.synchronize() }
        catch { discardHandle(); throw error }
    }

    public func close() throws {
        guard let file else { return }
        defer { discardHandle() }
        try file.synchronize()
        try file.close()
        self.file = nil
    }

    public func filesNewestFirst() throws -> [URL] {
        try snapshot().files.map(\.url)
    }

    public func snapshot() throws -> Snapshot {
        let names: [String]
        do {
            try requireDirectory()
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Snapshot(files: [])
        }
        // Build every URL from the configured root, including on /var aliases.
        let files = try names.compactMap { name in
            try logFile(at: directory.appendingPathComponent(name, isDirectory: false))
        }.sorted {
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.entry.url.lastPathComponent > $1.entry.url.lastPathComponent
        }
        return Snapshot(files: files.map(\.entry))
    }

    public func delete(_ selected: Entry) throws {
        let url = selected.url
        guard url == directory.appendingPathComponent(url.lastPathComponent, isDirectory: false) else { throw StoreError.unlistedFile }
        guard url != activeURL else { throw StoreError.activeFile }
        try requireDirectory()
        // Re-read the selected inode so a replacement at the same path isn't deleted.
        guard let current = try logFile(at: url)?.entry,
              current.deviceNumber == selected.deviceNumber,
              current.fileNumber == selected.fileNumber else { throw StoreError.unlistedFile }
        // Unlink one file. A directory can never be removed recursively here.
        guard unlink(url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    private func requireDirectory() throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw StoreError.invalidDirectory }
    }

    private func logFile(at url: URL) throws -> (entry: Entry, modified: Date)? {
        guard url.lastPathComponent.hasPrefix("obd-"), url.pathExtension == "log" else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        guard let bytes = (attributes[.size] as? NSNumber)?.int64Value,
              let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
              let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url])
        }
        let entry = Entry(url: url, byteCount: bytes, isWriting: url == activeURL,
                          deviceNumber: device, fileNumber: number)
        return (entry, attributes[.modificationDate] as? Date ?? .distantPast)
    }

    private func discardHandle() {
        try? file?.close()
        file = nil
        activeURL = nil
        written = 0
    }

    private static func escape(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0: escaped += "\\0"
            case 9: escaped += "\\t"
            case 10: escaped += "\\n"
            case 13: escaped += "\\r"
            case 92: escaped += "\\\\"
            case 1...31, 127: escaped += String(format: "\\x%02X", scalar.value)
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
}
