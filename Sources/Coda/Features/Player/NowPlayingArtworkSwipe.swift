#if os(iOS)
import SwiftUI
import UIKit

/// The now-playing artwork card: a horizontal swipe skips tracks (left for
/// the next song, right for the previous one) and a downward swipe closes
/// the player, back to the page it was opened from. There is no tap action.
/// The card follows the finger, flies out on a committed skip and the new
/// song's card slides in from the other side; a downward drag follows too
/// and springs back unless it passes the same dismiss threshold as the
/// player's handle-row drag.
///
/// The gesture is a UIKit pan recognizer rather than a SwiftUI
/// `DragGesture`: it only begins when the drag is mostly horizontal, or
/// mostly downward, so an upward or sideways-vertical drag started on the
/// cover still reaches the page's other gestures. `swipesTracks` off (the
/// small lyrics-header cover) leaves only the downward close, so lyric
/// scrolling and taps around it are untouched.
struct NowPlayingArtworkSwipe<Content: View>: View {
    let cardWidth: CGFloat
    let canGoPrevious: Bool
    var swipesTracks: Bool = true
    let onSwipeDown: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offsetX: CGFloat = 0
    @State private var offsetY: CGFloat = 0
    @State private var isSettling = false

    var body: some View {
        content()
            .overlay {
                ArtworkSwipeGestureSurface(
                    isEnabled: !isSettling,
                    swipesTracks: swipesTracks,
                    onChanged: dragChanged,
                    onEnded: dragEnded
                )
                .accessibilityHidden(true)
            }
            .scaleEffect(1 - min(0.06, abs(offsetX) / max(cardWidth, 1) * 0.08))
            .opacity(Double(max(0, 1 - abs(offsetX) / max(cardWidth * 1.15, 1))))
            .offset(x: offsetX, y: offsetY)
            .accessibilityElement(children: .ignore)
            .accessibilityAction(named: Text("关闭播放页")) { onSwipeDown() }
            .accessibilityAction(named: Text("下一首")) { if swipesTracks { onNext() } }
            .accessibilityAction(named: Text("上一首")) {
                if swipesTracks, canGoPrevious { onPrevious() }
            }
    }

    private var travel: CGFloat { cardWidth + 80 }

    private func dragChanged(dx: CGFloat, dy: CGFloat, vertical: Bool) {
        guard !isSettling else { return }
        if vertical {
            offsetY = max(0, dy)
        } else {
            // No previous song: resist like a scroll view at its edge.
            offsetX = dx > 0 && !canGoPrevious ? dx * 0.3 : dx
        }
    }

    private func dragEnded(dx: CGFloat, dy: CGFloat, vx: CGFloat, vy: CGFloat, vertical: Bool) {
        guard !isSettling else { return }
        if vertical {
            dismissDragEnded(dy: dy, vy: vy)
        } else {
            skipDragEnded(dx: dx, vx: vx)
        }
    }

    private func dismissDragEnded(dy: CGFloat, vy: CGFloat) {
        guard dy > 0, NowPlayingPresentationMetrics.shouldDismiss(
            translation: dy, predictedTranslation: dy + vy * 0.25
        ) else {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { offsetY = 0 }
            return
        }
        // Latch until the page is gone so the same drag cannot close twice;
        // the delayed reset only matters if the page somehow stays up.
        isSettling = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onSwipeDown()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            offsetY = 0
            isSettling = false
        }
    }

    private func skipDragEnded(dx: CGFloat, vx: CGFloat) {
        let projected = dx + vx * 0.2
        let threshold = min(110, cardWidth * 0.3)
        let commits = dx != 0
            && (abs(dx) > threshold || (abs(projected) > cardWidth * 0.55 && (vx < 0) == (dx < 0)))
        let direction: CGFloat = dx < 0 ? -1 : 1
        guard commits, direction < 0 || canGoPrevious else {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { offsetX = 0 }
            return
        }
        let action = direction < 0 ? onNext : onPrevious
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        isSettling = true
        if reduceMotion {
            action()
            withAnimation(.easeOut(duration: 0.2)) { offsetX = 0 }
            isSettling = false
            return
        }
        let outDuration = 0.18
        withAnimation(.easeIn(duration: outDuration)) { offsetX = direction * travel }
        DispatchQueue.main.asyncAfter(deadline: .now() + outDuration) {
            action()
            var jump = Transaction()
            jump.disablesAnimations = true
            withTransaction(jump) { offsetX = -direction * travel }
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) { offsetX = 0 }
                isSettling = false
            }
        }
    }
}

/// Horizontal-skip / downward-close pan recognizer over the artwork card.
/// No tap recognizer: tapping the cover does nothing.
private struct ArtworkSwipeGestureSurface: UIViewRepresentable {
    var isEnabled: Bool
    var swipesTracks: Bool
    var onChanged: (CGFloat, CGFloat, Bool) -> Void
    var onEnded: (CGFloat, CGFloat, CGFloat, CGFloat, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        let pan = UIPanGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ArtworkSwipeGestureSurface
        /// Fixed when the pan begins, from its initial direction.
        private var isVertical = false

        init(parent: ArtworkSwipeGestureSurface) { self.parent = parent }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            // Window coordinates: the card itself moves with the finger.
            let translation = gesture.translation(in: nil)
            switch gesture.state {
            case .changed:
                parent.onChanged(translation.x, translation.y, isVertical)
            case .ended:
                let velocity = gesture.velocity(in: nil)
                parent.onEnded(translation.x, translation.y, velocity.x, velocity.y, isVertical)
            case .cancelled, .failed:
                parent.onEnded(0, 0, 0, 0, isVertical)
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            guard parent.isEnabled else { return false }
            let velocity = pan.velocity(in: nil)
            let horizontal = parent.swipesTracks
                && abs(velocity.x) > abs(velocity.y) * 1.2
            let downward = velocity.y > 0 && velocity.y > abs(velocity.x) * 1.2
            guard horizontal || downward else { return false }
            isVertical = downward
            return true
        }
    }
}

/// Horizontal swipe-to-skip for a player bar: left for the next song, right
/// for the previous one. The bar's content follows the finger with damping
/// and springs back; the glass surface itself stays put. With
/// `followsFinger` off (Safari capsule) the content stays put too and
/// the swipe only commits the skip.
///
/// The drag is simultaneous and needs a clear horizontal run before it
/// commits, so the long-press menu keeps working untouched: a mostly
/// vertical drag never moves the content, never skips and never opens
/// the player page (the bar is tap-only). A recognised horizontal drag
/// raises `suppressTap` until
/// shortly after it ends: the content follows the finger, so the touch
/// stays inside the bar's open-now-playing button and its tap would
/// otherwise fire on release, opening the player page mid-skip. The bar's
/// tap action checks (and consumes) the flag.
struct TrackSwipeBarModifier: ViewModifier {
    let isEnabled: Bool
    let canGoPrevious: Bool
    /// Height of a bottom strip (the capsule scrubber) where a drag must not
    /// skip; zero when the bar has no scrubber.
    var excludedBottomStrip: CGFloat = 0
    /// Bar height, used with `excludedBottomStrip` to locate that strip.
    var barHeight: CGFloat = 0
    /// Raised while a horizontal swipe is in flight and briefly after it
    /// ends, so the tap under the same touch is swallowed.
    @Binding var suppressTap: Bool
    /// Whether the content follows the finger (damped) while swiping.
    /// The Safari capsule turns this off: cover and text stay put and
    /// the swipe only commits the skip.
    var followsFinger: Bool = true
    let onPrevious: () -> Void
    let onNext: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var suppressGeneration = 0

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .simultaneousGesture(swipeGesture)
    }

    private func isExcluded(_ value: DragGesture.Value) -> Bool {
        excludedBottomStrip > 0 && barHeight > 0
            && value.startLocation.y > barHeight - excludedBottomStrip
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                guard isEnabled, !isExcluded(value) else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                // Mostly vertical: ignore it; the bar opens on tap only.
                guard abs(dx) > abs(dy) * 1.5 else {
                    if offset != 0 { offset = 0 }
                    return
                }
                if !suppressTap { suppressTap = true }
                guard followsFinger else { return }
                // Damped follow; resist at the start of the queue.
                let resisted = dx > 0 && !canGoPrevious ? dx * 0.3 : dx
                offset = min(max(resisted * 0.35, -28), 28)
            }
            .onEnded { value in
                defer {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15)
                                               : .spring(response: 0.38, dampingFraction: 0.78)) {
                        offset = 0
                    }
                }
                guard isEnabled, !isExcluded(value) else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.5 else { return }
                // Keep suppressing past touch-up: the button's tap action
                // fires on release, in no guaranteed order against this
                // handler. Clear shortly after (unless a newer swipe has
                // raised it again) so a swipe that ended off the button
                // does not eat the next genuine tap.
                suppressTap = true
                suppressGeneration += 1
                let generation = suppressGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if suppressGeneration == generation { suppressTap = false }
                }
                let predicted = value.predictedEndTranslation.width
                let commits = abs(dx) >= 56
                    || (abs(dx) >= 28 && abs(predicted) >= 110 && (predicted < 0) == (dx < 0))
                guard commits else { return }
                if dx < 0 {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onNext()
                } else if canGoPrevious {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onPrevious()
                }
            }
    }
}
#endif
