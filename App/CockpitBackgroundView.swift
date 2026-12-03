import AVFoundation
import Combine
import ImageIO
import SwiftUI
import UIKit

/// The bundled stills come from the European clips and are also the fallback
/// while a replacement is loading, including when video playback is disabled.
private struct CockpitVideoPlaylist {
    let primary: URL?
    let rush: URL?
    let still: CGImage?

    static let landscape = Self(
        primary: bundled("bg_eu_idle", "mp4", in: "Video"),
        rush: bundled("bg_eu_rush", "mp4", in: "Video"),
        still: bundled("bg_eu_still", "jpg", in: "Video").flatMap(loadCockpitPhoto)
    )
    static let portrait = Self(
        primary: bundled("portrait_bg_eu", "mp4", in: "VideoPortrait"),
        rush: nil,
        still: bundled("portrait_bg_eu_still", "jpg", in: "VideoPortrait").flatMap(loadCockpitPhoto)
    )

    private static func bundled(_ name: String, _ ext: String, in directory: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext, subdirectory: directory)
    }
}

@MainActor
struct CockpitBackgroundView: View, Equatable {
    struct Request: Equatable {
        let orientation: CockpitOrientation
        let selection: CockpitMediaSelection?
        let rush: Bool
        let plays: Bool
        let reduceMotion: Bool
    }

    let request: Request
    let media: CockpitMediaStore

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.request == rhs.request && lhs.media === rhs.media
    }

    var body: some View {
        GeometryReader { geometry in
            CockpitBackgroundSurface(request: request) { selection in
                media.markUnavailable(selection, for: request.orientation)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private func loadCockpitPhoto(at url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
    return image
}

/// Generate one reusable poster for an imported video (also checking that it
/// decodes). Don't pick a black lead-in. A playable all-dark clip can still loop
/// normally; Reduce Motion uses the bundled still if none of these frames work.
private func cockpitMoviePoster(_ asset: AVURLAsset) async throws -> CGImage? {
    let duration = try await asset.load(.duration).seconds
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 1600, height: 1600)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
    let times = [0, min(0.5, duration / 8), duration * 0.25, duration * 0.5, duration * 0.75, duration * 0.9]
    return try await withTaskCancellationHandler {
        var decodedFrame = false
        for time in times {
            try Task.checkCancellation()
            if let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)) {
                decodedFrame = true
                if isVisibleCockpitPoster(frame.image) { return frame.image }
            }
        }
        try Task.checkCancellation()
        guard decodedFrame else { throw MediaImportError.unreadable }
        return nil
    } onCancel: {
        generator.cancelAllCGImageGeneration()
    }
}

private func isVisibleCockpitPoster(_ image: CGImage) -> Bool {
    let side = 16
    var luminance = [UInt8](repeating: 0, count: side * side)
    return luminance.withUnsafeMutableBytes { pixels in
        guard let context = CGContext(data: pixels.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return pixels.lazy.filter { $0 >= 12 }.prefix(3).count == 3
    }
}

@MainActor
private struct CockpitBackgroundSurface: UIViewRepresentable {
    let request: CockpitBackgroundView.Request
    let onUnavailable: (CockpitMediaSelection) -> Void

    func makeUIView(context: Context) -> PlayerView { PlayerView(frame: .zero) }
    func updateUIView(_ view: PlayerView, context: Context) { view.configure(request, onUnavailable: onUnavailable) }
    static func dismantleUIView(_ view: PlayerView, coordinator: ()) { view.clear() }
}

@MainActor
private final class PlayerView: UIView {
    private enum Media: Equatable {
        case bundledVideo(URL), userVideo(URL), photo(URL)

        var url: URL {
            switch self {
            case .bundledVideo(let url), .userVideo(let url), .photo(let url): return url
            }
        }
    }

    private final class PreparedMedia {
        let image: CGImage?
        let asset: AVURLAsset?

        init(image: CGImage? = nil, asset: AVURLAsset? = nil) {
            self.image = image
            self.asset = asset
        }
    }

    private static let cache: NSCache<NSURL, PreparedMedia> = {
        let cache = NSCache<NSURL, PreparedMedia>()
        cache.countLimit = 8
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private let stillLayer = CALayer()
    private let videoLayer = AVPlayerLayer()
    private lazy var player: AVQueuePlayer = {
        let player = AVQueuePlayer()
        player.isMuted = true
        return player
    }()
    private var looper: AVPlayerLooper?
    private var videoRequest: (id: UUID, media: Media)?
    private var videoObservers: [AnyCancellable] = []
    private var playing = false

    private var request: CockpitBackgroundView.Request?
    private var pending: (id: UUID, media: Media, task: Task<Void, Never>)?
    private var pinned: (media: Media, prepared: PreparedMedia)?
    private var failedURLs: Set<URL> = []
    private var onUnavailable: ((CockpitMediaSelection) -> Void)?
    private var still: CGImage?
    private var leadingPortraitStill = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.masksToBounds = true
        stillLayer.contentsGravity = .resizeAspectFill
        videoLayer.videoGravity = .resizeAspectFill
        videoLayer.opacity = 0
        layer.addSublayer(stillLayer)
        layer.addSublayer(videoLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let portrait = request?.orientation == .portrait
        // The portrait clip puts the near car on the left. Keep that edge
        // fixed and crop only the far side when the phone is taller than 9:16.
        let leading = CGRect(x: bounds.minX, y: bounds.minY, width: max(bounds.width, bounds.height * 9 / 16), height: bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stillLayer.frame = leadingPortraitStill ? leading : bounds
        if portrait, case .bundledVideo? = videoRequest?.media {
            videoLayer.frame = leading
        } else {
            videoLayer.frame = bounds
        }
        CATransaction.commit()
    }

    func configure(_ next: CockpitBackgroundView.Request, onUnavailable: @escaping (CockpitMediaSelection) -> Void) {
        self.onUnavailable = onUnavailable
        guard next != request else { return }
        if next.orientation != request?.orientation || next.selection != request?.selection || next.reduceMotion != request?.reduceMotion {
            clearVideo()
        }
        request = next
        reconcile()
    }

    func clear() {
        onUnavailable = nil
        request = nil
        cancelPreparation()
        clearVideo()
        pinned = nil
    }

    private func reconcile() {
        guard let request else { return }
        let playlist = request.orientation == .landscape ? CockpitVideoPlaylist.landscape : .portrait
        let media = desiredMedia(request, playlist: playlist)
        let prepared = media.flatMap(cached)
        showStill(prepared?.image ?? playlist.still, leadingPortrait: prepared?.image == nil && request.orientation == .portrait)

        // Settings and inactive scenes may change the selection but don't start
        // a load or a hidden decoder. A paused, unchanged loop is reused.
        guard request.plays, let media else {
            cancelPreparation()
            setPlaying(false)
            return
        }
        switch media {
        case .photo:
            if prepared == nil { prepare(media) } else { cancelPreparation() }
        case .userVideo, .bundledVideo:
            if request.reduceMotion {
                if prepared == nil { prepare(media) } else { cancelPreparation() }
            } else if videoRequest?.media == media {
                setPlaying(true)
            } else {
                clearVideo()
                if let asset = prepared?.asset {
                    cancelPreparation()
                    installVideo(asset, media: media)
                } else {
                    prepare(media)
                }
            }
        }
    }

    private func desiredMedia(_ request: CockpitBackgroundView.Request, playlist: CockpitVideoPlaylist) -> Media? {
        if let selection = request.selection {
            // Show the default still immediately; wait for SwiftUI to send the
            // new selection (and correct speed band) before starting a fallback loop.
            guard !failedURLs.contains(selection.url) else { return nil }
            return selection.kind == .photo ? .photo(selection.url) : .userVideo(selection.url)
        }
        if request.reduceMotion { return nil }
        let urls = request.rush ? [playlist.rush, playlist.primary] : [playlist.primary, playlist.rush]
        return urls.compactMap { $0 }.first { !failedURLs.contains($0) }.map(Media.bundledVideo)
    }

    private func cached(_ media: Media) -> PreparedMedia? {
        if let pinned, pinned.media == media { return pinned.prepared }
        guard let prepared = Self.cache.object(forKey: media.url as NSURL) else { return nil }
        pinned = (media, prepared)
        return prepared
    }

    private func prepare(_ media: Media) {
        guard pending?.media != media else { return }
        cancelPreparation()
        let id = UUID()
        let task = Task { [weak self] in
            let prepared = try? await Self.load(media)
            guard !Task.isCancelled, let self, self.pending?.id == id else { return }
            self.pending = nil
            if let prepared {
                let cost = prepared.image.map { $0.bytesPerRow * $0.height } ?? 0
                Self.cache.setObject(prepared, forKey: media.url as NSURL, cost: cost)
                self.pinned = (media, prepared)
                self.reconcile()
            } else {
                self.mediaFailed(media)
            }
        }
        pending = (id, media, task)
    }

    private nonisolated static func load(_ media: Media) async throws -> PreparedMedia {
        try Task.checkCancellation()
        switch media {
        case .photo(let url):
            guard let image = loadCockpitPhoto(at: url) else { throw MediaImportError.unreadable }
            return PreparedMedia(image: image)
        case .bundledVideo(let url):
            return PreparedMedia(asset: try await playableCockpitAsset(at: url))
        case .userVideo(let url):
            let asset = try await playableCockpitAsset(at: url)
            return PreparedMedia(image: try await cockpitMoviePoster(asset), asset: asset)
        }
    }

    private func cancelPreparation() {
        pending?.task.cancel()
        pending = nil
    }

    private func mediaFailed(_ media: Media) {
        failedURLs.insert(media.url)
        Self.cache.removeObject(forKey: media.url as NSURL)
        if pinned?.media == media { pinned = nil }
        if videoRequest?.media == media { clearVideo() }
        if let selection = request?.selection, selection.url == media.url {
            onUnavailable?(selection)
        }
        reconcile()
    }

    private func showStill(_ image: CGImage?, leadingPortrait: Bool) {
        guard still !== image || leadingPortraitStill != leadingPortrait else { return }
        still = image
        leadingPortraitStill = leadingPortrait
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stillLayer.contents = image
        CATransaction.commit()
        setNeedsLayout()
    }

    private func installVideo(_ asset: AVURLAsset, media: Media) {
        // One player and one visible queue. Changing bands replaces its items;
        // it doesn't create a second decoder running behind an opaque layer.
        let id = UUID()
        videoRequest = (id, media)
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset))
        self.looper = looper
        videoLayer.player = player
        setNeedsLayout()
        observeVideo(looper, id: id)
        setPlaying(true)
    }

    private func observeVideo(_ looper: AVPlayerLooper, id: UUID) {
        // The looper plays copies of the template item, so observe its current copy.
        let itemFailures = player.publisher(for: \.currentItem)
            .map { item -> AnyPublisher<Void, Never> in
                guard let item else { return Empty().eraseToAnyPublisher() }
                return item.publisher(for: \.status).filter { $0 == .failed }.map { _ in () }
                    .merge(with: NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                      object: item).map { _ in () })
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
        let loopFailures = looper.publisher(for: \.status).filter { $0 == .failed || $0 == .cancelled }.map { _ in () }
        videoObservers = [
            videoLayer.publisher(for: \.isReadyForDisplay).removeDuplicates().sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.videoRequest?.id == id else { return }
                    self.setVideoVisible(self.videoLayer.isReadyForDisplay)
                }
            },
            itemFailures.merge(with: loopFailures).sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let current = self.videoRequest, current.id == id else { return }
                    self.mediaFailed(current.media)
                }
            },
        ]
    }

    private func setPlaying(_ value: Bool) {
        guard value != playing else { return }
        playing = value
        if value { player.play() } else { player.pause() }
    }

    private func setVideoVisible(_ visible: Bool) {
        let opacity: Float = visible ? 1 : 0
        guard videoLayer.opacity != opacity else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.opacity = opacity
        CATransaction.commit()
    }

    private func clearVideo() {
        guard let looper else { return }
        videoRequest = nil
        videoObservers.removeAll()
        setVideoVisible(false)
        setPlaying(false)
        videoLayer.player = nil
        looper.disableLooping()
        player.removeAllItems()
        self.looper = nil
    }
}
