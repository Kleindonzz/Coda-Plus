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
/// the handle) closes it now; the page follows that pull and springs back
/// below the dismiss threshold.
struct IOSNowPlayingPresentation<Content: View>: View {
    @Binding var isPresented: Bool
    var showsDismissIndicator = true
    var deferDismissCompletion: (@escaping () -> Void) -> Void
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDismissing = false
    @State private var topDragOffset: CGFloat = 0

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
            .offset(y: topDragOffset)
            // Simultaneous, so header buttons and the panels' own scrolling
            // keep working; the drag only acts when it starts at the top.
            .simultaneousGesture(topDismissDrag(pageHeight: proxy.size.height))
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
                topDragOffset = reduceMotion ? 0 : value.translation.height
            }
            .onEnded { value in
                guard isTopDismissDrag(value, pageHeight: pageHeight),
                      NowPlayingPresentationMetrics.shouldDismiss(
                        translation: value.translation.height,
                        predictedTranslation: value.predictedEndTranslation.height)
                else {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        topDragOffset = 0
                    }
                    return
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                // Keep the pulled-down offset while the page leaves, so it
                // zooms away from where the finger let go instead of
                // snapping back to the top first.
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
        isPresented = false
    }
}
#endif
