import XCTest
@testable import JakeCore

final class OBDLogStoreTests: XCTestCase {
    func testMissingAndEmptyDirectoriesHaveZeroUsage() throws {
        let folder = try testFolder()
        let missing = folder.appendingPathComponent("missing", isDirectory: true)
        for directory in [folder, missing] {
            let snapshot = try OBDLogStore(directory: directory).snapshot()
            XCTAssertTrue(snapshot.files.isEmpty)
            XCTAssertEqual(snapshot.totalBytes, 0)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testAppendsAreVisibleBeforeCloseAndEarlierSessionIsStillShareable() throws {
        let folder = try testFolder()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let previous = OBDLogStore(directory: folder)
        try previous.append("SYS", "foreground LIVE", at: now)
        try previous.append("ELM", "RX 7E806410C14420D38\r>", at: now.addingTimeInterval(1))
        let initial = try previous.snapshot()
        let first = try XCTUnwrap(initial.files.first)
        let currentContents = try String(contentsOf: first.url, encoding: .utf8)
        XCTAssertTrue(first.isWriting)
        XCTAssertEqual(initial.totalBytes, Int64(currentContents.utf8.count))
        XCTAssertTrue(currentContents.contains("2027-01-15T08:00:00.000Z"))
        let lines = currentContents.split(separator: "\n")
        XCTAssertEqual(lines.count, 3, "header + two incrementally written records")
        XCTAssertTrue(lines[1].hasSuffix("[SYS] foreground LIVE"))
        XCTAssertTrue(lines[2].hasSuffix("[ELM] RX 7E806410C14420D38\\r>"))
        try previous.close()

        let next = OBDLogStore(directory: folder)
        try next.append("SYS", "cold launch LIVE", at: now.addingTimeInterval(2))
        let all = try next.snapshot()
        let latest = try XCTUnwrap(all.files.first)
        XCTAssertEqual(all.files.count, 2)
        XCTAssertEqual(all.files.last?.url, first.url)
        XCTAssertEqual(all.files.last?.isWriting, false)
        XCTAssertTrue(latest.isWriting)
        let newContents = try String(contentsOf: latest.url, encoding: .utf8)
        XCTAssertTrue(newContents.contains("cold launch LIVE"))
        XCTAssertEqual(all.totalBytes, Int64(currentContents.utf8.count + newContents.utf8.count))
        XCTAssertEqual(try String(contentsOf: first.url, encoding: .utf8), currentContents)
    }

    func testRotatesBeforeCapAndPreservesEarlierParts() throws {
        let folder = try testFolder()
        let limit = 320
        let store = OBDLogStore(directory: folder, maxFileBytes: limit)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let records = (1...9).map { "record-\($0) " + String(repeating: "x", count: 95) }
        for record in records { try store.append("ELM", record, at: date) }
        try store.synchronize()
        let files = try store.filesNewestFirst()
        XCTAssertGreaterThan(files.count, 1)
        let ordered = try files.reversed().map { url -> [String] in
            let data = try Data(contentsOf: url)
            XCTAssertLessThanOrEqual(data.count, limit)
            return String(decoding: data, as: UTF8.self).split(separator: "\n").dropFirst().map(String.init)
        }.flatMap { $0 }
        XCTAssertEqual(ordered.count, records.count)
        for (entry, record) in zip(ordered, records) { XCTAssertTrue(entry.hasSuffix(record)) }
    }

    func testDeletingOneClosedPartKeepsTheOtherLogsAndCurrentWriter() throws {
        let folder = try testFolder()
        let store = OBDLogStore(directory: folder, maxFileBytes: 320)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for part in 1...3 {
            try store.append("ELM", "part \(part) " + String(repeating: "x", count: 95),
                             at: date.addingTimeInterval(Double(part)))
        }
        let before = try store.snapshot()
        XCTAssertEqual(before.files.count, 3)
        let active = try XCTUnwrap(before.files.first(where: \.isWriting))
        let selected = try XCTUnwrap(before.files.first(where: { !$0.isWriting }))
        let retained = try XCTUnwrap(before.files.first(where: { $0.url != active.url && $0.url != selected.url }))
        let retainedContents = try Data(contentsOf: retained.url)
        XCTAssertThrowsError(try store.delete(active))
        XCTAssertEqual(try store.snapshot().totalBytes, before.totalBytes)

        try store.delete(selected)
        let after = try store.snapshot()
        XCTAssertEqual(after.files.map(\.url), before.files.filter { $0.url != selected.url }.map(\.url))
        XCTAssertEqual(after.totalBytes, before.totalBytes - selected.byteCount)
        XCTAssertFalse(FileManager.default.fileExists(atPath: selected.url.path))
        XCTAssertEqual(try Data(contentsOf: retained.url), retainedContents)

        try store.append("SYS", "after deletion", at: date.addingTimeInterval(4))
        let appended = try store.snapshot()
        XCTAssertEqual(appended.files.first(where: \.isWriting)?.url, active.url)
        XCTAssertEqual(appended.files.count, 2)
        XCTAssertGreaterThan(appended.totalBytes, after.totalBytes)
        XCTAssertTrue(try String(contentsOf: active.url, encoding: .utf8).contains("after deletion"))
    }

    func testListsOnlyRegularLocalLogsAndRejectsAnOutsideSelection() throws {
        let manager = FileManager.default
        let folder = try testFolder()
        let outside = try testFolder()
        let external = outside.appendingPathComponent("obd-other.log")
        let local = folder.appendingPathComponent("obd-other.log")
        let media = folder.appendingPathComponent("obd-video.mp4")
        let unrelated = folder.appendingPathComponent("other.log")
        let subdirectory = folder.appendingPathComponent("obd-folder.log", isDirectory: true)
        let link = folder.appendingPathComponent("obd-link.log")
        let data = Data("some bytes".utf8)
        for url in [external, local, media, unrelated] { try data.write(to: url) }
        try manager.createDirectory(at: subdirectory, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: link, withDestinationURL: external)

        let store = OBDLogStore(directory: folder)
        let snapshot = try store.snapshot()
        XCTAssertEqual(snapshot.files.map(\.url), [local])
        XCTAssertEqual(snapshot.totalBytes, Int64(data.count))
        let outsideSelection = try XCTUnwrap(OBDLogStore(directory: outside).snapshot().files.first)
        XCTAssertThrowsError(try store.delete(outsideSelection))
        XCTAssertEqual(try Data(contentsOf: external), data)
        XCTAssertEqual(try Data(contentsOf: local), data)
    }

    func testMissingOrReplacedSelectionFailsWithoutRemovingReplacement() throws {
        let folder = try testFolder()
        let file = folder.appendingPathComponent("obd-selected.log")
        let moved = folder.appendingPathComponent("old-journal")
        let original = Data("original".utf8)
        let replacement = Data("replacement".utf8)
        try original.write(to: file)
        let store = OBDLogStore(directory: folder)
        let selected = try XCTUnwrap(store.snapshot().files.first)
        try FileManager.default.moveItem(at: file, to: moved)
        XCTAssertThrowsError(try store.delete(selected))
        try replacement.write(to: file)
        XCTAssertThrowsError(try store.delete(selected))
        XCTAssertEqual(try Data(contentsOf: file), replacement)
        XCTAssertEqual(try Data(contentsOf: moved), original)
    }

    func testRejectsDirectoryReplacementWithSymbolicLink() throws {
        let manager = FileManager.default
        let root = try testFolder()
        let directory = root.appendingPathComponent("logs", isDirectory: true)
        let relocated = root.appendingPathComponent("relocated", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent("obd-selected.log")
        let data = Data("do not delete".utf8)
        try data.write(to: file)
        let store = OBDLogStore(directory: directory)
        let selected = try XCTUnwrap(store.snapshot().files.first)
        try manager.moveItem(at: directory, to: relocated)
        try manager.createSymbolicLink(at: directory, withDestinationURL: relocated)

        XCTAssertThrowsError(try store.snapshot())
        XCTAssertThrowsError(try store.delete(selected))
        XCTAssertEqual(try Data(contentsOf: relocated.appendingPathComponent(file.lastPathComponent)), data)
    }

    func testDeletionPermissionFailureLeavesTheLogListed() throws {
        let manager = FileManager.default
        let folder = try testFolder()
        let file = folder.appendingPathComponent("obd-selected.log")
        let data = Data("do not delete".utf8)
        try data.write(to: file)
        let store = OBDLogStore(directory: folder)
        let selected = try XCTUnwrap(store.snapshot().files.first)
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        try XCTSkipIf(manager.isWritableFile(atPath: folder.path), "Test requires a non-writable fixture directory")

        XCTAssertThrowsError(try store.delete(selected)) { error in
            XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
        }
        let remaining = try store.snapshot()
        XCTAssertEqual(remaining.files.map(\.url), [file])
        XCTAssertEqual(remaining.totalBytes, Int64(data.count))
    }

    func testWriteFailureIsReportedWithoutOverwritingExistingFile() throws {
        let folder = try testFolder()
        let occupied = folder.appendingPathComponent("occupied")
        try Data("keep me".utf8).write(to: occupied)
        let store = OBDLogStore(directory: occupied)
        XCTAssertThrowsError(try store.append("SYS", "cold launch"))
        XCTAssertEqual(try String(contentsOf: occupied, encoding: .utf8), "keep me")
    }

    private func testFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }
}
