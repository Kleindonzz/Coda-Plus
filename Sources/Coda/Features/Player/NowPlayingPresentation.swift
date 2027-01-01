import SwiftUI

#if os(iOS)
import UIKit
/// Shared geometry and interaction constants for the iPhone Now Playing
/// presentation. Keeping these values together makes the relationship between
/// the drag indicator and the track header explicit and regression-testable.
enum NowPlayingPresentationMetrics {
    static let indicatorTopSpacing: CGFloat = 8
    static let indicatorWidth: CGFloat = 60
    static let indicatorHeight: CGFloat = 5
    static let indicatorHitWidth: CGFloat = 180
    static let indicatorHitHeight: CGFloat = 82

    static let dismissDistance: CGFloat = 110
    static let dismissPrediction: CGFloat = 190
    /// Only a pull that starts in this strip at the very top of the page
    /// closes the player. A downward drag begun on the artwork, the lyrics
    /// or the queue in the middle or lower half must never dismiss it, so
    /// the system presentation drag (which starts anywhere) is disabled
    /// and replaced by the top-region drag in `IOSNowPlayingPresentation`.
    static let dismissTriggerTopHeight: CGFloat = 132

    /// The trigger strip shrinks on short (landscape phone) pages so it
    /// stays in the top region instead of covering a third of the screen.
    static func dismissTriggerHeight(pageHeight: CGFloat) -> CGFloat {
        min(dismissTriggerTopHeight, max(88, pageHeight * 0.24))
    }

    static func isInDismissTriggerRegion(startY: CGFloat, pageHeight: CGFloat) -> Bool {
        startY <= dismissTriggerHeight(pageHeight: pageHeight)
    }
    // A full-height spring overshoots above its final position and briefly
    // exposes the browsing page below the player's bottom edge. Keep the
    // entrance monotonic so the backdrop always covers that edge as it settles.
    static let presentationAnimation = Animation.timingCurve(
        0.16, 1, 0.3, 1,
        duration: 0.52
    )

    static func shouldDismiss(
        translation: CGFloat,
        predictedTranslation: CGFloat
    ) -> Bool {
        translation > dismissDistance || predictedTranslation > dismissPrediction
    }

    /// The system can briefly report no accessory placement while it reparents
    /// the view between the expanded and inline tab-bar containers. Prefer the
    /// compact layout during that undefined interval so a full-width player
    /// cannot be laid out inside the inline container for a transient frame.
    static func shouldUseInlineMiniPlayerLayout(
        placementIsInline: Bool?
    ) -> Bool {
        placementIsInline ?? true
    }
}

private struct DismissNowPlayingActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

struct NowPlayingDismissThenAction {
    let perform: (@escaping () -> Void) -> Void
}

private struct NowPlayingDismissThenActionKey: EnvironmentKey {
    static let defaultValue: NowPlayingDismissThenAction? = nil
}

extension EnvironmentValues {
    var dismissNowPlayingAction: (() -> Void)? {
        get { self[DismissNowPlayingActionKey.self] }
        set { self[DismissNowPlayingActionKey.self] = newValue }
    }

    var dismissNowPlayingThenAction: NowPlayingDismissThenAction? {
        get { self[NowPlayingDismissThenActionKey.self] }
        set { self[NowPlayingDismissThenActionKey.self] = newValue }
    }
}

/// The system presentation owns sizing and safe areas. Interactive
/// dismissal is not the system's: its zoom drag can start anywhere on the
/// page, so a downward swipe on the artwork or a panel closed the player
/// by accident. Only a pull begun in the top trigger region (or a tap on
/// the handle) closes it now. The pull shrinks the page toward the bottom
/// player capsule, which stays fixed underneath; past the threshold the
/// system zoom (iOS 18+) or `CoverZoomMotion` (before) finishes shrinking
/// it into the capsule. Below the threshold it springs back to full size.
struct IOSNowPlayingPresentation<Content: View>: View {
    @Binding var isPresented: Bool
    var showsDismissIndicator = true
    var deferDismissCompletion: (@escaping () -> Void) -> Void
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDismissing = false
    @State private var topDragOffset: CGFloat = 0

    /// How far the pull has shrunk the page toward the capsule, 0…1.
    /// Keyed to the dismiss threshold rather than page height, so the
    /// morph reads the same on every phone: ~0.62 at the threshold,
    /// saturating a little past it, handing the zoom a page already
    /// most of the way into the capsule. The curve eases in so the
    /// first points of pull barely deform the page, then the shrink
    /// gathers pace — one continuous morph, not a linear scale.
    private func shrinkProgress(pageHeight: CGFloat) -> CGFloat {
        guard !reduceMotion, topDragOffset > 0 else { return 0 }
        let raw = topDragOffset
            / (NowPlayingPresentationMetrics.dismissDistance * 1.6)
        let clamped = min(1, raw)
        return clamped * clamped * (3 - 2 * clamped)
    }

    /// The pull has crossed the dismiss threshold; crossing it ticks
    /// once so the finger feels the snap point before release.
    @State private var crossedDismissThreshold = false

    var body: some View {
        GeometryReader { proxy in
            let isPad = UIDevice.current.userInterfaceIdiom == .pad
            ZStack(alignment: .top) {
                content()
                    .environment(\.dismissNowPlayingAction) { dismiss() }
                    .environment(\.dismissNowPlayingThenAction, NowPlayingDismissThenAction { completion in
                        dismiss(onDismissed: completion)
                    })

                if showsDismissIndicator {
                    indicator
                        .frame(width: isPad ? proxy.size.width : NowPlayingPresentationMetrics.indicatorHitWidth,
                               height: isPad || proxy.size.height > proxy.size.width ? 44 : NowPlayingPresentationMetrics.indicatorHitHeight,
                               alignment: .top)
                        .contentShape(Rectangle())
                        .padding(.top, isPad ? (proxy.size.height > proxy.size.width ? min(32, max(24, proxy.size.height * 0.04)) : NowPlayingSplitGeometry.verticalInset(height: proxy.size.height)) - 1 : 0)
                        .simultaneousGesture(TapGesture().onEnded { dismiss() })
                        .accessibilityLabel("下拉关闭播放页")
                        .accessibilityAction(named: Text("关闭播放页")) { dismiss() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(CapsuleShrinkModifier(
                progress: shrinkProgress(pageHeight: proxy.size.height),
                pageFrame: proxy.frame(in: .global),
                pageSize: proxy.size,
                dragOffset: topDragOffset
            ))
            // Simultaneous, so header buttons and the panels' own scrolling
            // keep working; the drag only acts when it starts at the top.
            .simultaneousGesture(topDismissDrag(pageHeight: proxy.size.height))
            .onAppear {
                // A dismissal keeps the shrunken state for the zoom; the
                // next presentation must start full-screen again.
                topDragOffset = 0
                isDismissing = false
                crossedDismissThreshold = false
            }
            .onChange(of: isPresented) { presented in
                if presented {
                    topDragOffset = 0
                    isDismissing = false
                    crossedDismissThreshold = false
                }
            }
        }
        // No system drag-to-dismiss from anywhere on the page (see above).
        // Sheets presented from inside the player opt back in explicitly.
        .interactiveDismissDisabled()
        // The panels with text fields avoid the keyboard themselves. A keyboard
        // inset left behind by a rotation would otherwise lift the whole page.
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private func isTopDismissDrag(_ value: DragGesture.Value, pageHeight: CGFloat) -> Bool {
        NowPlayingPresentationMetrics.isInDismissTriggerRegion(
            startY: value.startLocation.y, pageHeight: pageHeight)
            && value.translation.height > 0
            && value.translation.height > abs(value.translation.width)
    }

    private func topDismissDrag(pageHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard isTopDismissDrag(value, pageHeight: pageHeight) else {
                    if topDragOffset != 0 { topDragOffset = 0 }
                    return
                }
                // Before iOS 18 `CoverZoomMotion` drives the shrink from
                // its own recognizer; feeding it this offset too would
                // shrink the page twice.
                if #available(iOS 18.0, *) {
                    // Past the threshold the page resists (rubber band),
                    // so the morph saturates instead of running away.
                    let pull = value.translation.height
                    let threshold = NowPlayingPresentationMetrics.dismissDistance
                    topDragOffset = reduceMotion ? 0
                        : pull <= threshold ? pull
                        : threshold + (pull - threshold) * 0.45
                    let crossed = pull > threshold
                    if crossed != crossedDismissThreshold {
                        crossedDismissThreshold = crossed
                        if crossed {
                            UIImpactFeedbackGenerator(style: .light)
                                .impactOccurred()
                        }
                    }
                }
            }
            .onEnded { value in
                guard isTopDismissDrag(value, pageHeight: pageHeight),
                      NowPlayingPresentationMetrics.shouldDismiss(
                        translation: value.translation.height,
                        predictedTranslation: value.predictedEndTranslation.height)
                else {
                    crossedDismissThreshold = false
                    // Release spring: the page rebounds with a small
                    // overshoot past full size, then settles — the
                    // momentum the pull earned, per the motion spec.
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15)
                                               : AppAnimation.release) {
                        topDragOffset = 0
                    }
                    return
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                // Keep the shrunken state while the page leaves, so the
                // zoom continues into the capsule from where the finger
                // let go instead of snapping back to full size first.
                dismiss()
            }
    }

    private var indicator: some View {
        Capsule()
            .fill(.white.opacity(UIDevice.current.userInterfaceIdiom == .pad ? 0.38 : 0.52))
            .frame(width: UIDevice.current.userInterfaceIdiom == .pad ? 44 : NowPlayingPresentationMetrics.indicatorWidth,
                   height: NowPlayingPresentationMetrics.indicatorHeight)
            .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 1 : NowPlayingPresentationMetrics.indicatorTopSpacing)
            .accessibilityIdentifier("nowPlayingDismissIndicator")
    }

    private func dismiss(onDismissed completion: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        if let completion { deferDismissCompletion(completion) }
        if #available(iOS 18.0, *) {
            // Reverse of the open morph: same spring, page shrinks
            // back into the capsule it grew out of. Before iOS 18
            // CoverZoomMotion drives the close itself.
            withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                                       : AppAnimation.playerMorph) {
                isPresented = false
            }
        } else {
            isPresented = false
        }
    }
}
#endif

/// Shrinks the player page toward the fixed bottom capsule as it is
/// pulled down: the scale anchor is the capsule's center, so the page's
/// bottom edge settles onto the capsule while its top drops away, and
/// the corners round off like the capsule's. Without a reported capsule
/// frame it anchors to the bottom center, where the capsule sits.
private struct CapsuleShrinkModifier: ViewModifier {
    let progress: CGFloat
    let pageFrame: CGRect
    let pageSize: CGSize
    let dragOffset: CGFloat

    func body(content: Content) -> some View {
        let scale = 1 - 0.36 * progress
        content
            // At rest the clip must not bite: this view sits inside the
            // safe area, so an exact clip would cut the page's
            // ignoresSafeArea backdrop at the status bar and home
            // indicator, leaking the page below at top and bottom.
            // Expand the clip well past the safe area at rest and pull
            // it in as the shrink begins.
            .clipShape(RoundedRectangle(
                cornerRadius: 54 * progress, style: .continuous)
                .inset(by: -120 * (1 - min(1, progress * 4))))
            .scaleEffect(scale, anchor: anchor)
            // Card shadow grows as the page lifts off the browsing
            // page and rounds into a floating card on its way to
            // the capsule (reference morph), then the zoom lands it.
            .shadow(color: .black.opacity(0.22 * progress),
                    radius: 28 * progress, y: 10 * progress)
            .opacity(1 - 0.06 * progress)
            // Follow-through toward the capsule, on top of the
            // anchor shrink, so the page travels with the finger.
            .offset(y: dragOffset * 0.38)
    }

    private var anchor: UnitPoint {
        guard pageSize.width > 0, pageSize.height > 0,
              let capsule = NowPlayingZoomSource.source(within: pageFrame) else {
            return UnitPoint(x: 0.5, y: 0.96)
        }
        let x = (capsule.frame.midX - pageFrame.minX) / pageSize.width
        let y = (capsule.frame.midY - pageFrame.minY) / pageSize.height
        return UnitPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }
}
