import AVFoundation
import CoreTransferable
import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CockpitMediaStore: ObservableObject {
    enum Notice: Equatable {
        case importing, failed(String)
    }

    @Published private(set) var selections: [CockpitOrientation: CockpitMediaSelection] = [:]
    @Published private(set) var notices: [CockpitOrientation: Notice] = [:]
    @Published private var unavailable: [CockpitOrientation: CockpitMediaSelection] = [:]
    private let library: CockpitBackgroundLibrary
    private var requests = CockpitImportRequests()
    private var jobs: [CockpitOrientation: Task<Void, Never>] = [:]

    init() {
        library = CockpitBackgroundLibrary(root: URL.applicationSupportDirectory
            .appendingPathComponent("CockpitBackgrounds", isDirectory: true))
        for orientation in CockpitOrientation.allCases {
            selections[orientation] = library.selection(for: orientation)
        }
    }

    func displaySelection(for orientation: CockpitOrientation) -> CockpitMediaSelection? {
        let saved = selections[orientation]
        return saved == unavailable[orientation] ? nil : saved
    }

    // Failed playback is a session-only override, not a change to the saved file.
    func markUnavailable(_ selection: CockpitMediaSelection, for orientation: CockpitOrientation) {
        guard displaySelection(for: orientation) == selection else { return }
        unavailable[orientation] = selection
    }

    func importItem(_ item: PhotosPickerItem, kind: CockpitMediaKind, for orientation: CockpitOrientation) {
        jobs[orientation]?.cancel()
        let request = requests.begin(for: orientation)
        notices[orientation] = .importing
        jobs[orientation] = Task { [weak self] in
            do {
                let staged = try await Self.prepare(item, kind: kind)
                try Task.checkCancellation()
                guard let self, self.requests.isCurrent(request, for: orientation) else { return }
                self.selections[orientation] = try withExtendedLifetime(staged) {
                    try self.library.install(staged.url, kind: kind, for: orientation)
                }
                self.unavailable[orientation] = nil
                self.finishImport(for: orientation)
            } catch {
                guard let self, self.requests.isCurrent(request, for: orientation) else { return }
                let canceled = Task.isCancelled || error is CancellationError
                self.finishImport(for: orientation, notice: canceled ? nil :
                    .failed("无法导入\(kind.label)。仍使用原背景，请重试或换一个文件。"))
            }
        }
    }

    func cancelImport(for orientation: CockpitOrientation) {
        jobs[orientation]?.cancel()
        finishImport(for: orientation)
    }

    private func finishImport(for orientation: CockpitOrientation, notice: Notice? = nil) {
        requests.cancel(for: orientation)
        jobs[orientation] = nil
        notices[orientation] = notice
    }

    func restoreDefault(for orientation: CockpitOrientation) {
        cancelImport(for: orientation)
        do {
            try library.reset(orientation)
            selections[orientation] = nil
            unavailable[orientation] = nil
        } catch {
            notices[orientation] = .failed("无法恢复欧洲背景。仍使用原背景，请重试。")
        }
    }

    private nonisolated static func prepare(_ item: PhotosPickerItem, kind: CockpitMediaKind) async throws -> StagedMediaFile {
        switch kind {
        case .photo:
            guard let photo = try await item.loadTransferable(type: PickedPhoto.self) else {
                throw MediaImportError.unreadable
            }
            return photo.file
        case .video:
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                throw MediaImportError.unreadable
            }
            try Task.checkCancellation()
            _ = try await playableCockpitAsset(at: movie.file.url, verifyFirstFrame: true)
            return movie.file
        }
    }
}

enum MediaImportError: Error { case unreadable }

func playableCockpitAsset(at url: URL, verifyFirstFrame: Bool = false) async throws -> AVURLAsset {
    let asset = AVURLAsset(url: url)
    let (playable, duration) = try await asset.load(.isPlayable, .duration)
    let videoTracks = try await asset.loadTracks(withMediaType: .video)
    guard playable, duration.isNumeric, duration.seconds > 0, !videoTracks.isEmpty else {
        throw MediaImportError.unreadable
    }
    if verifyFirstFrame {
        try Task.checkCancellation()
        let decoder = AVAssetImageGenerator(asset: asset)
        decoder.maximumSize = CGSize(width: 160, height: 160)
        _ = try await decoder.image(at: .zero)
    }
    return asset
}

/// Owns a transfer until it is installed. A stale/cancelled transfer releases
/// only its own staging file, never an installed background.
private final class StagedMediaFile: Sendable {
    let url: URL

    init(ext: String) {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-\(UUID().uuidString).\(ext)")
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

private struct PickedMovie: Transferable {
    let file: StagedMediaFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try Task.checkCancellation()
            let ext = CockpitBackgroundLibrary.fileExtension(received.file.lastPathComponent) ?? "mov"
            let staged = StagedMediaFile(ext: ext)
            // The provider's URL is valid here only. Copy on disk, not into Data.
            try FileManager.default.copyItem(at: received.file, to: staged.url)
            try Task.checkCancellation()
            return Self(file: staged)
        }
    }
}

private struct PickedPhoto: Transferable {
    let file: StagedMediaFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            try prepare(CGImageSourceCreateWithURL(received.file as CFURL, sourceOptions))
        }
        DataRepresentation(importedContentType: .image) { data in
            try prepare(CGImageSourceCreateWithData(data as CFData, sourceOptions))
        }
    }

    private static var sourceOptions: CFDictionary {
        [kCGImageSourceShouldCache: false] as CFDictionary
    }

    private static func prepare(_ source: CGImageSource?) throws -> Self {
        try Task.checkCancellation()
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options) else {
            throw MediaImportError.unreadable
        }
        let staged = StagedMediaFile(ext: "jpg")
        guard let destination = CGImageDestinationCreateWithURL(staged.url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MediaImportError.unreadable
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaImportError.unreadable }
        try Task.checkCancellation()
        return Self(file: staged)
    }
}
