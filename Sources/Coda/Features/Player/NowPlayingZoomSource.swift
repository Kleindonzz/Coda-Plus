import Combine
import SwiftUI

/// Player bars currently on screen, in SwiftUI global coordinates (top-left
/// origin of the window's root hosting view). Where the system has no zoom
/// transition (macOS, and iOS before 18) the player grows out of the most
/// recently placed bar and shrinks back into it, so it reads the frame here.
@MainActor
enum NowPlayingZoomSource {
    struct Source {
        var frame: CGRect
        var cornerRadius: CGFloat
    }

    private static var sources: [UUID: (source: Source, order: Int)] = [:]
    private static var counter = 0

    static func update(_ id: UUID, frame: CGRect, cornerRadius: CGFloat) {
        guard frame.width > 1, frame.height > 1, frame.minX.isFinite, frame.minY.isFinite else {
            sources[id] = nil
            return
        }
        counter += 1
        sources[id] = (Source(frame: frame, cornerRadius: min(cornerRadius, frame.height / 2)), counter)
    }

    static func remove(_ id: UUID) { sources[id] = nil }

    /// The most recently placed bar that is still inside `bounds`.
    static func source(within bounds: CGRect) -> Source? {
        sources.values
            .filter { bounds.intersects($0.source.frame) }
            .max { $0.order < $1.order }?
            .source
    }
}

struct NowPlayingZoomSourceReporter: ViewModifier {
    var cornerRadius: CGFloat = 26
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Color.clear
                    .onAppear { NowPlayingZoomSource.update(id, frame: frame, cornerRadius: cornerRadius) }
                    .onChange(of: frame) {
                        NowPlayingZoomSource.update(id, frame: $0, cornerRadius: cornerRadius)
                    }
                    .onDisappear { NowPlayingZoomSource.remove(id) }
            }
        )
    }
}

/// Real layout frames for the Apple Music-style player morph: the mini
/// capsule's cover and the player page's cover, reported from layout
/// (never guessed from ratios). The morph's anchor cover flies between
/// exactly these two frames in both directions.
@MainActor
enum NowPlayingMorphAnchor {
    enum Kind { case capsuleCover, pageCover }

    private static var entries: [Kind: [UUID: (frame: CGRect, order: Int)]] = [:]
    /// Last reported frame per kind, kept after the reporter disappears:
    /// opening the player needs the page cover frame before the page has
    /// mounted again. Layout is identical across presentations; the
    /// bounds check in `frame` rejects a stale frame after rotation.
    private static var lastFrames: [Kind: CGRect] = [:]
    private static var counter = 0

    static func update(_ kind: Kind, id: UUID, frame: CGRect) {
        guard frame.width > 1, frame.height > 1,
              frame.minX.isFinite, frame.minY.isFinite else {
            entries[kind]?[id] = nil
            return
        }
        // Covers are square. A non-square report means the reporter
        // measured a container, not the cover; keep only the centered
        // square so the anchor never interpolates a stretched frame
        // (aspect-fill would blow the artwork up into a crop).
        let side = min(frame.width, frame.height)
        let square = CGRect(x: frame.midX - side / 2,
                            y: frame.midY - side / 2,
                            width: side, height: side)
        counter += 1
        entries[kind, default: [:]][id] = (square, counter)
        lastFrames[kind] = square
    }

    static func remove(_ kind: Kind, id: UUID) { entries[kind]?[id] = nil }

    static func frame(_ kind: Kind, within bounds: CGRect) -> CGRect? {
        if let live = entries[kind]?.values
            .filter({ bounds.intersects($0.frame) })
            .max(by: { $0.order < $1.order })?.frame {
            return live
        }
        guard let last = lastFrames[kind], bounds.intersects(last),
              last.width < bounds.width else { return nil }
        return last
    }
}

struct NowPlayingAnchorReporter: ViewModifier {
    let kind: NowPlayingMorphAnchor.Kind
    var enabled: Bool = true
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Color.clear
                    .onAppear {
                        if enabled { NowPlayingMorphAnchor.update(kind, id: id, frame: frame) }
                    }
                    .onChange(of: frame) { newFrame in
                        if enabled {
                            NowPlayingMorphAnchor.update(kind, id: id, frame: newFrame)
                        }
                    }
                    .onChange(of: enabled) { isEnabled in
                        if isEnabled {
                            NowPlayingMorphAnchor.update(kind, id: id, frame: frame)
                        } else {
                            NowPlayingMorphAnchor.remove(kind, id: id)
                        }
                    }
                    .onDisappear { NowPlayingMorphAnchor.remove(kind, id: id) }
            }
        )
    }
}

/// True while the morph anchor cover is on screen: the player page hides
/// its own cover (and title row) so the anchor is the only copy — no
/// double cover, no double title.
@MainActor
final class NowPlayingMorphState: ObservableObject {
    static let shared = NowPlayingMorphState()
    @Published var isMorphing = false
    /// Playback-controls opacity while the capsule morphs open:
    /// the cover and title/artist enlarge with the capsule first,
    /// the controls fade in over the second half of the morph
    /// (and fade back out first when it reverses into the capsule).
    @Published var controlsOpacity: Double = 1
    /// True while the artwork (cover) page is showing; the
    /// pull-down-to-dismiss drag only begins there.
    var artworkPageVisible = true
    private init() {}
}
