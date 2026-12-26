import AVFoundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

#if os(iOS)

/// A motion cover on disk and the colour the page continues in below it.
struct MotionCover: Equatable {
    let url: URL
    let base: Color

    /// The video's bottom edge, darkened until white text reads on it.
    static func load(_ url: URL) async -> MotionCover? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 240, height: 320)
        guard let frame = try? await generator.image(at: .zero).image else { return nil }
        let strip = CGRect(x: 0, y: frame.height * 9 / 10, width: frame.width, height: max(1, frame.height / 10))
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let edge = frame.cropping(to: strip),
              let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(edge, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return MotionCover(url: url, base: readable(pixel.prefix(3).map { Double($0) / 255 }))
    }

    /// Scales the colour down to a relative luminance of 0.16, where white
    /// text keeps a contrast of 5:1. Darker colours stay as they are.
    static func readable(_ rgb: [Double]) -> Color {
        let linear = rgb.map { pow($0, 2.2) }
        let luminance = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        let scale = luminance > 0.16 ? pow(0.16 / luminance, 1 / 2.2) : 1
        return Color(red: rgb[0] * scale, green: rgb[1] * scale, blue: rgb[2] * scale)
    }
}

/// The motion cover of the song that is playing: nil until it is matched and
/// saved, so the page starts with the still cover.
@MainActor
final class MotionCoverModel: ObservableObject {
    @Published private(set) var cover: MotionCover?
    @Published private var isReady = false
    private var album: AlbumRef?
    private let store: MotionCoverStore

    init() { store = .shared }

    /// Runs inside the view's task; a track change cancels the wait, not the
    /// lookup itself.
    func load(_ track: Track?) async {
        guard let track else { album = nil; return show(nil) }
        let saved = store.cached(for: track)
        album = track.album
        // The next song of the album keeps the video running.
        if let saved, saved == cover?.url { return objectWillChange.send() }
        show(nil)
        if saved == nil {
            // Skipping through songs should not search for each of them.
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
        }
        guard let url = await store.video(for: track), !Task.isCancelled else { return }
        let loaded = await MotionCover.load(url)
        guard !Task.isCancelled else { return }
        show(loaded)
    }

    /// Whether the video can stand in for this song's cover right now; false
    /// for the moment between a track change and the lookup it starts.
    func isReady(for track: Track?) -> Bool {
        isReady && cover != nil && album != nil && album == track?.album
    }

    func markReady(_ cover: MotionCover) {
        if self.cover == cover { isReady = true }
    }

    private func show(_ cover: MotionCover?) {
        guard self.cover != cover else { return }
        isReady = false
        self.cover = cover
    }
}

/// Motion artwork across the top of the page, dissolving into its own colour
/// behind the song title and the controls.
struct NowPlayingMotionCover: View {
    let cover: MotionCover
    let playing: Bool
    let onReady: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            // Apple's phone cut is 3:4; a square video is cropped to it.
            let height = min(width * 4 / 3, geometry.size.height)
            ZStack(alignment: .top) {
                cover.base
                LoopingVideo(url: cover.url, playing: playing, onReady: onReady)
                    .frame(width: width, height: height)
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0.58),
                                               .init(color: .black.opacity(0.82), location: 0.70),
                                               .init(color: .black.opacity(0.28), location: 0.85),
                                               .init(color: .clear, location: 0.97)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                // Status bar and grabber stay visible on a bright video.
                LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 110)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif

/// A motion cover standing on Cover Flow's floor: the video face and its
/// reflection, sharing one player. Only the centered cover mounts this.
struct MotionCoverFace: View {
    let url: URL
    let side: CGFloat
    let floor: CGFloat
    let playing: Bool

    var body: some View {
        LoopingVideo(url: url, playing: playing, reflected: true, onReady: {})
            .frame(width: side, height: side * (1 + CoverFlowGeometry.reflectionRatio) + 1)
            .overlay(alignment: .bottom) {
                // The floor fades the reflection out, as it does a still cover.
                LinearGradient(stops: CoverFlowReflection.stops.map {
                                   .init(color: Color(white: floor).opacity($0.opacity), location: $0.location)
                               },
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: side * CoverFlowGeometry.reflectionRatio)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct LoopingVideo: PlatformViewRepresentable {
    let url: URL
    let playing: Bool
    var reflected = false
    let onReady: () -> Void

    #if os(macOS)
    func makeNSView(context: Context) -> LoopingVideoView { LoopingVideoView(url: url, reflected: reflected) }

    func updateNSView(_ view: LoopingVideoView, context: Context) {
        view.onReady = onReady
        view.playing = playing
    }

    static func dismantleNSView(_ view: LoopingVideoView, coordinator: ()) { view.stop() }
    #else
    func makeUIView(context: Context) -> LoopingVideoView { LoopingVideoView(url: url, reflected: reflected) }

    func updateUIView(_ view: LoopingVideoView, context: Context) {
        view.onReady = onReady
        view.playing = playing
    }

    static func dismantleUIView(_ view: LoopingVideoView, coordinator: ()) { view.stop() }
    #endif
}

/// A silent looping video that keeps out of the app's own playback: no sound,
/// no AirPlay video, and no hold on the screen's auto-lock. With `reflected`
/// a second layer mirrors the face into Cover Flow's floor, sharing the one
/// player so the reflection never drifts from the face.
#if os(iOS)
typealias LoopingVideoBaseView = UIView
#else
typealias LoopingVideoBaseView = NSView
#endif

final class LoopingVideoView: LoopingVideoBaseView {
    var onReady: () -> Void = {}
    var playing = false { didSet { if playing != oldValue { apply() } } }

    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private let faceLayer = AVPlayerLayer()
    private var reflectionClip: CALayer?
    private var reflectionLayer: AVPlayerLayer?
    private var readiness: NSKeyValueObservation?
    private var activation: NSObjectProtocol?

    init(url: URL, reflected: Bool = false) {
        super.init(frame: .zero)
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        #if os(macOS)
        wantsLayer = true
        #endif
        faceLayer.videoGravity = .resizeAspectFill
        faceLayer.player = player
        #if os(macOS)
        layer?.addSublayer(faceLayer)
        #else
        layer.addSublayer(faceLayer)
        #endif
        if reflected {
            let clip = CALayer()
            clip.masksToBounds = true
            let reflection = AVPlayerLayer()
            reflection.videoGravity = .resizeAspectFill
            reflection.player = player
            // Flipped in place: its top edge shows the face's bottom.
            reflection.transform = CATransform3DMakeScale(1, -1, 1)
            clip.addSublayer(reflection)
            #if os(macOS)
            layer?.addSublayer(clip)
            #else
            layer.addSublayer(clip)
            #endif
            reflectionClip = clip
            reflectionLayer = reflection
        }
        readiness = faceLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { self?.onReady() }
        }
        // The system pauses video players in the background and leaves them so.
        #if os(iOS)
        let name = UIApplication.didBecomeActiveNotification
        #else
        let name = NSApplication.didBecomeActiveNotification
        #endif
        activation = NotificationCenter.default.addObserver(
            forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.apply()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit { if let activation { NotificationCenter.default.removeObserver(activation) } }

    #if os(iOS)
    override func layoutSubviews() {
        super.layoutSubviews()
        layoutLayers()
    }
    #else
    override func layout() {
        super.layout()
        layoutLayers()
    }
    #endif

    private func layoutLayers() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let reflectionClip, let reflectionLayer {
            let side = bounds.width
            let reflectionHeight = max(0, bounds.height - side - 1)
            #if os(iOS)
            faceLayer.frame = CGRect(x: 0, y: 0, width: side, height: side)
            reflectionClip.frame = CGRect(x: 0, y: side + 1, width: side, height: reflectionHeight)
            reflectionLayer.frame = CGRect(x: 0, y: 0, width: side, height: side)
            #else
            // AppKit layers grow from the bottom; the face sits on top.
            faceLayer.frame = CGRect(x: 0, y: reflectionHeight + 1, width: side, height: side)
            reflectionClip.frame = CGRect(x: 0, y: 0, width: side, height: reflectionHeight)
            reflectionLayer.frame = CGRect(x: 0, y: reflectionHeight - side, width: side, height: side)
            #endif
        } else {
            faceLayer.frame = bounds
        }
        CATransaction.commit()
    }

    private func apply() { playing ? player.play() : player.pause() }

    func stop() {
        looper?.disableLooping()
        player.pause()
        player.removeAllItems()
        faceLayer.player = nil
        reflectionLayer?.player = nil
    }
}
