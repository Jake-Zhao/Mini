import SwiftUI
import AVFoundation
import JakeCore

// The classic face of the 2026-11-10 build, integrated 2026-12-01:
// looping Pure video backgrounds (idle / rush per speed band) with the
// Pure sprite digits and gear badges composited on top. Sprites are
// cropped at runtime to the glyph bbox recorded in Pure/metrics.json —
// the bundled assets stay pristine and metrics.json stays the single
// source of layout truth.

enum PureSprites {
    private struct Metric: Decodable { let canvas: [Int]; let bbox: [Int]; let trim: [Int] }
    private static let metrics: [String: Metric] = {
        guard let url = Bundle.main.url(forResource: "metrics", withExtension: "json", subdirectory: "Pure"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: Metric].self, from: data) else { return [:] }
        return decoded
    }()
    private static let cache = NSCache<NSString, UIImage>()
    static func image(_ name: String) -> UIImage? {
        if let hit = cache.object(forKey: name as NSString) { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Pure"),
              let full = UIImage(contentsOfFile: url.path), let cg = full.cgImage else { return nil }
        // Sprites without a metrics entry (car, weather overlays) are
        // full-canvas art and are used uncropped.
        guard let bbox = metrics[name]?.bbox, bbox.count == 4 else { return full }
        let padX = (bbox[2] - bbox[0]) / 20, padY = (bbox[3] - bbox[1]) / 20
        let rect = CGRect(x: max(0, bbox[0] - padX), y: max(0, bbox[1] - padY),
                          width: bbox[2] - bbox[0] + padX * 2, height: bbox[3] - bbox[1] + padY * 2)
        guard let cropped = cg.cropping(to: rect) else { return nil }
        let img = UIImage(cgImage: cropped, scale: full.scale, orientation: .up)
        cache.setObject(img, forKey: name as NSString)
        return img
    }
    static func fullImage(_ name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Pure") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
    static func metric(_ name: String) -> (canvas: [Int], bbox: [Int])? {
        guard let m = metrics[name] else { return nil }
        return (m.canvas, m.bbox)
    }
    // Composite the speed digits into ONE image with CoreGraphics:
    // full canvases drawn side by side, overlapped so the ink boxes
    // advance by (prev ink right - next ink left) + a small gap.
    // Deterministic — no view-layout ambiguity. The composite carries
    // 6% side padding beyond the ink box: brush strokes reach past the
    // recorded bbox and the bare ink width clipped the last glyph's
    // right edge on the 2026-12-01 phone build.
    static func speedImage(_ speed: Int) -> UIImage? {
        let chars = Array(String(speed))
        guard !chars.isEmpty else { return nil }
        var glyphs: [(img: UIImage, bbox: [Int], canvas: CGFloat)] = []
        for ch in chars {
            let name = "speed_\(ch)"
            guard let img = fullImage(name), let m = metric(name) else { return nil }
            glyphs.append((img, m.bbox, CGFloat(m.canvas.first ?? 1024)))
        }
        let unit: CGFloat = 1024 // work in canvas pixels, renderer scales
        let gap = unit * 0.03
        var xs: [CGFloat] = [0]
        for i in 1..<glyphs.count {
            xs.append(xs[i - 1] + CGFloat(glyphs[i - 1].bbox[2] - glyphs[i].bbox[0]) + gap)
        }
        let leftInk = CGFloat(glyphs[0].bbox[0])
        let rightInk = xs[xs.count - 1] + CGFloat(glyphs[glyphs.count - 1].bbox[2])
        let totalW = rightInk - leftInk
        let pad = unit * 0.06
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: totalW + pad * 2, height: unit), format: format)
        return renderer.image { _ in
            for (i, g) in glyphs.enumerated() {
                g.img.draw(in: CGRect(x: xs[i] - leftInk + pad, y: 0, width: g.canvas, height: g.canvas))
            }
        }
    }
    static func backdrop() -> UIImage? {
        guard let url = Bundle.main.url(forResource: "bg", withExtension: "jpg", subdirectory: "Pure") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
    static func gearName(_ gear: Gear) -> String? {
        switch gear {
        case .park: return "gear_P"
        case .reverse: return "gear_R"
        case .neutral: return "gear_N"
        case .drive: return "gear_D"
        case .forward(let n): return (1...8).contains(n) ? "gear_D\(n)" : "gear_D"
        case .unknown: return nil
        }
    }
}

final class LoopingVideoView: UIView {
    private let idleLayer = AVPlayerLayer()
    private let rushLayer = AVPlayerLayer()
    private var idlePlayer: AVQueuePlayer?
    private var rushPlayer: AVQueuePlayer?
    private var idleLooper: AVPlayerLooper?
    private var rushLooper: AVPlayerLooper?
    private var prefix = ""
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        for l in [idleLayer, rushLayer] { l.videoGravity = .resizeAspectFill; layer.addSublayer(l) }
        rushLayer.opacity = 0
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); idleLayer.frame = bounds; rushLayer.frame = bounds }
    private func makeLoop(_ file: String, layer: AVPlayerLayer) -> (AVQueuePlayer, AVPlayerLooper?) {
        let player = AVQueuePlayer()
        player.isMuted = true
        layer.player = player
        guard let url = Bundle.main.url(forResource: file, withExtension: "mp4", subdirectory: "Video") else { return (player, nil) }
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        return (player, looper)
    }
    func configure(prefix newPrefix: String, rush: Bool) {
        if newPrefix != prefix {
            prefix = newPrefix
            idlePlayer?.pause(); rushPlayer?.pause()
            let i = makeLoop("\(newPrefix)_idle", layer: idleLayer); idlePlayer = i.0; idleLooper = i.1
            let r = makeLoop("\(newPrefix)_rush", layer: rushLayer); rushPlayer = r.0; rushLooper = r.1
            idlePlayer?.play(); rushPlayer?.play()
        }
        let target: Float = rush ? 1 : 0
        if rushLayer.opacity != target {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = rushLayer.opacity; anim.toValue = target; anim.duration = 0.6
            rushLayer.add(anim, forKey: "bandfade")
            rushLayer.opacity = target
        }
    }
}

struct VideoBackground: UIViewRepresentable {
    let prefix: String
    let rush: Bool
    func makeUIView(context: Context) -> LoopingVideoView { LoopingVideoView() }
    func updateUIView(_ view: LoopingVideoView, context: Context) { view.configure(prefix: prefix, rush: rush) }
}

// Single-file looping video (portrait face): one clip per scene in
// BundledAssets/VideoPortrait, no idle/rush banding.
final class SingleLoopVideoView: UIView {
    private let playerLayer = AVPlayerLayer()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var file = ""
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); playerLayer.frame = bounds }
    func configure(file newFile: String) {
        if newFile == file { return }
        file = newFile
        player?.pause()
        let p = AVQueuePlayer()
        p.isMuted = true
        playerLayer.player = p
        player = p
        looper = nil
        if let url = Bundle.main.url(forResource: newFile, withExtension: "mp4", subdirectory: "VideoPortrait") {
            looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: url))
            p.play()
        }
    }
}

struct SingleLoopBackground: UIViewRepresentable {
    let file: String
    func makeUIView(context: Context) -> SingleLoopVideoView { SingleLoopVideoView() }
    func updateUIView(_ view: SingleLoopVideoView, context: Context) { view.configure(file: file) }
}

struct VideoCockpitView: View {
    @ObservedObject var model: LabModel
    var openControls: () -> Void
    private var prefix: String {
        switch model.videoScene { case "欧洲": return "bg_eu"; default: return "bg" }
    }
    var body: some View {
        GeometryReader { geo in
            let digitH = min(geo.size.height * 0.34, geo.size.width * 0.25)
            let gearH = min(geo.size.height * 0.15, geo.size.width * 0.10)
            ZStack {
                if let bg = PureSprites.backdrop() { Image(uiImage: bg).resizable().scaledToFill().frame(width: geo.size.width, height: geo.size.height).clipped() }
                VideoBackground(prefix: prefix, rush: (model.hudSpeedKph ?? 0) >= 30)
                    .frame(width: geo.size.width, height: geo.size.height)
                VStack(spacing: geo.size.height * 0.02) {
                    HStack {
                        Text(model.liveEnabled ? "LIVE" : "DEMO").font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(1.6).foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        Text(model.liveEnabled ? model.connectionStatus : "模拟数据").font(.caption).foregroundStyle(.white.opacity(0.75))
                    }.padding(.horizontal, 16)
                    Spacer().frame(height: geo.size.height * 0.06)
                    if let speed = model.hudSpeedKph {
                        speedDigits(speed: speed, side: digitH, containerWidth: geo.size.width)
                    }
                    Spacer()
                }.padding(.top, 10)
                // Gear badge lives bottom-right (Jake 2026-12-01), out of
                // the centred digit column.
                if let name = PureSprites.gearName(model.hudGear), let img = PureSprites.image(name) {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(uiImage: img).resizable().scaledToFit().frame(height: gearH)
                        }
                    }.padding(.trailing, 22).padding(.bottom, 18)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { openControls() }
        // Single tap cycles the background scene on the driving face
        // itself (the original app switched backgrounds on the main
        // screen; the rebuild had buried it in the controls sheet).
        .onTapGesture(count: 1) { model.videoScene = model.videoScene == "欧洲" ? "默认" : "欧洲" }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("车速 \(model.spokenSpeed)，挡位 \(model.spokenGear)")
    }

    // Digits arrive pre-composited from PureSprites.speedImage
    // (full canvases, ink-box advance, nothing cropped).
    private func speedDigits(speed: Double, side: Double, containerWidth: Double) -> some View {
        Group {
            if let img = PureSprites.speedImage(Int(speed.rounded())) {
                Image(uiImage: img).resizable().scaledToFit().frame(height: side)
            }
        }
    }

}
