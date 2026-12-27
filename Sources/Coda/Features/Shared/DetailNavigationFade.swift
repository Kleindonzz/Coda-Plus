import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Playlist, album and artist detail pages cross-fade in place instead of
/// sliding in from the right; returning from them fades back out. Every other
/// navigation keeps the system push/pop.
///
/// The two platforms need different machinery. iOS gets a
/// `UINavigationControllerDelegate` wrapper (below) that vends a fade animator
/// for detail pushes/pops and forwards everything else to SwiftUI's own
/// delegate. macOS has no navigation controller to ask, so the path binding
/// adds a fade `CATransition` to the window's content layer and suppresses the
/// stack's own slide for that one change; the sidebar and player bar are
/// identical across the change, so only the page visibly fades.
extension Destination {
    /// Pages that fade rather than slide: playlists (including Coda's own and
    /// radar playlists), albums and artists.
    var isFadeDetail: Bool {
        switch self {
        case .playlist, .radarPlaylist, .codaPlaylist, .album, .artist:
            return true
        case .sidebar(.playlist), .sidebar(.codaPlaylist):
            return true
        default:
            return false
        }
    }

    /// Whether moving the stack from `old` to `new` enters or leaves a fade
    /// detail page: a push whose new top is a detail, a pop whose old top is
    /// a detail, or a same-depth swap of the top page involving a detail.
    static func isDetailFadeTransition(from old: [Destination], to new: [Destination]) -> Bool {
        guard old != new else { return false }
        if new.count > old.count {
            return new.starts(with: old) && (new.last?.isFadeDetail ?? false)
        }
        if old.count > new.count {
            return old.starts(with: new) && (old.last?.isFadeDetail ?? false)
        }
        guard old.dropLast() == new.dropLast() else { return false }
        return (old.last?.isFadeDetail ?? false) || (new.last?.isFadeDetail ?? false)
    }
}

extension Binding where Value == [Destination] {
    /// Watches stack changes so detail pages can fade. On iOS this only marks
    /// the coming push for the delegate wrapper (pops are recognised by the
    /// tagged detail view controller); the system animation must stay enabled
    /// or UIKit never asks the delegate for an animator. On macOS it starts
    /// the window fade and disables the stack's slide for this change.
    func detailFadeTransition() -> Binding<[Destination]> {
        let base = self
        return Binding(
            get: { base.wrappedValue },
            set: { newValue in
                let oldValue = base.wrappedValue
                guard Destination.isDetailFadeTransition(from: oldValue, to: newValue) else {
                    base.wrappedValue = newValue
                    return
                }
                #if os(macOS)
                DetailFadeTransition.prepareMacFade()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { base.wrappedValue = newValue }
                #elseif os(iOS)
                DetailFadeTransition.markPendingPush(from: oldValue, to: newValue)
                base.wrappedValue = newValue
                #else
                base.wrappedValue = newValue
                #endif
            }
        )
    }
}

enum DetailFadeTransition {
    static var duration: TimeInterval {
        #if os(iOS)
        UIAccessibility.isReduceMotionEnabled ? 0.15 : 0.28
        #elseif os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.15 : 0.28
        #else
        0.28
        #endif
    }

    #if os(macOS)
    /// Starts the cross-fade on the key window's content layer. Called just
    /// before the path changes, so the transition captures the outgoing page
    /// and fades the incoming one in over it, in place.
    static func prepareMacFade() {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            guard let contentView = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView
            else { return }
            contentView.wantsLayer = true
            let transition = CATransition()
            transition.type = .fade
            transition.duration = duration
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            contentView.layer?.add(transition, forKey: "coda.detailFade")
        }
    }
    #endif

    #if os(iOS)
    /// A detail push is about to happen. The destination's view controller is
    /// not tagged yet when UIKit asks the delegate for an animator, so the
    /// path binding leaves this mark and the delegate consumes it. Pops need
    /// no mark: the outgoing detail controller is already tagged.
    private static let pendingLock = NSLock()
    private static var pendingPushDeadline: Date?

    static func markPendingPush(from old: [Destination], to new: [Destination]) {
        // Only entering a detail page; a pop must not leave a mark that a
        // later, unrelated push could consume.
        guard new.count >= old.count, new.last?.isFadeDetail == true else { return }
        pendingLock.lock()
        pendingPushDeadline = Date().addingTimeInterval(0.6)
        pendingLock.unlock()
    }

    static func consumePendingPush() -> Bool {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        guard let deadline = pendingPushDeadline else { return false }
        pendingPushDeadline = nil
        return Date() <= deadline
    }
    #endif
}

extension View {
    /// Installs the iOS fade delegate on this stack. Apply to each tab stack's
    /// root content, inside the `NavigationStack`, so the probe can find the
    /// stack's navigation controller. No-op on macOS.
    @ViewBuilder
    func detailFadeNavigationInstaller() -> some View {
        #if os(iOS)
        background(DetailFadeNavigationProbe(tagsDetail: false))
        #else
        self
        #endif
    }

    /// Tags a pushed detail page's view controller so its pop fades, and
    /// re-installs the fade delegate in case SwiftUI took it back during the
    /// push. No-op for other destinations and on macOS.
    @ViewBuilder
    func detailFadeDestination(_ isDetail: Bool) -> some View {
        #if os(iOS)
        if isDetail {
            background(DetailFadeNavigationProbe(tagsDetail: true))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Invisible probe that finds its enclosing navigation controller and installs
/// the fade delegate; in a detail page it also tags that page's controller.
private struct DetailFadeNavigationProbe: UIViewRepresentable {
    let tagsDetail: Bool

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.tagsDetail = tagsDetail
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.tagsDetail = tagsDetail
        probe.install()
    }

    final class Probe: UIView {
        var tagsDetail = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            install()
        }

        func install() {
            guard window != nil else { return }
            // The hosting controller is attached once the page is on screen.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil,
                      let controller = self.enclosingViewController else { return }
                if self.tagsDetail { controller.isFadeDetailPage = true }
                if let navigation = controller.navigationController {
                    DetailFadeNavigationDelegate.install(on: navigation)
                }
            }
        }
    }
}

private extension UIView {
    var enclosingViewController: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}

private extension UIViewController {
    private static var fadeDetailKey: UInt8 = 0

    var isFadeDetailPage: Bool {
        get { objc_getAssociatedObject(self, &Self.fadeDetailKey) as? Bool ?? false }
        set {
            objc_setAssociatedObject(self, &Self.fadeDetailKey, newValue,
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }
}

/// Vends the fade animator for detail pushes/pops and forwards every other
/// delegate question to SwiftUI's own delegate, so the stack's bookkeeping
/// (path sync, interactive pop, orientations) is untouched.
@MainActor
private final class DetailFadeNavigationDelegate: NSObject, UINavigationControllerDelegate {
    private weak var original: UINavigationControllerDelegate?
    private var interaction: UIPercentDrivenInteractiveTransition?

    /// Wrappers are retained here, keyed by navigation controller: the
    /// delegate slot itself is weak, and the tab stacks live for the app's
    /// lifetime anyway.
    private static var wrappers: [ObjectIdentifier: DetailFadeNavigationDelegate] = [:]

    static func install(on navigation: UINavigationController) {
        let key = ObjectIdentifier(navigation)
        let wrapper = wrappers[key] ?? DetailFadeNavigationDelegate()
        wrappers[key] = wrapper
        guard navigation.delegate !== wrapper else { return }
        // SwiftUI may reclaim the delegate during a push; keep forwarding to
        // whoever it most recently installed.
        wrapper.original = navigation.delegate
        navigation.delegate = wrapper
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if original?.responds(to: aSelector) == true { return original }
        return super.forwardingTarget(for: aSelector)
    }

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        switch operation {
        case .push where DetailFadeTransition.consumePendingPush():
            return DetailFadeAnimator(operation: operation)
        case .pop where fromVC.isFadeDetailPage:
            return DetailFadeAnimator(operation: operation)
        default:
            return original?.navigationController?(
                navigationController, animationControllerFor: operation, from: fromVC, to: toVC)
        }
    }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: UIViewControllerAnimatedTransitioning
    ) -> UIViewControllerInteractiveTransitioning? {
        guard animationController is DetailFadeAnimator else {
            return original?.navigationController?(
                navigationController, interactionControllerFor: animationController)
        }
        // Edge-swipe back from a detail page scrubs the fade instead of
        // sliding; UIKit drives the percent from the pop gesture.
        guard let gesture = navigationController.interactivePopGestureRecognizer,
              gesture.state == .began || gesture.state == .changed else { return nil }
        let interaction = UIPercentDrivenInteractiveTransition()
        self.interaction = interaction
        return interaction
    }
}

/// Cross-fades the two pages in place: the incoming page fades in over the
/// outgoing one on push, the detail page fades out over the page beneath on
/// pop. Neither page moves.
@MainActor
private final class DetailFadeAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let operation: UINavigationController.Operation

    init(operation: UINavigationController.Operation) {
        self.operation = operation
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        DetailFadeTransition.duration
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        guard let fromView = transitionContext.view(forKey: .from),
              let toView = transitionContext.view(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        let container = transitionContext.containerView
        toView.frame = container.bounds
        toView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let duration = transitionDuration(using: transitionContext)
        let options: UIView.AnimationOptions = [.curveEaseInOut, .allowUserInteraction]

        if operation == .push {
            toView.alpha = 0
            container.addSubview(toView)
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                toView.alpha = 1
            } completion: { _ in
                let cancelled = transitionContext.transitionWasCancelled
                toView.alpha = 1
                if cancelled { toView.removeFromSuperview() }
                transitionContext.completeTransition(!cancelled)
            }
        } else {
            toView.alpha = 1
            container.insertSubview(toView, belowSubview: fromView)
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                fromView.alpha = 0
            } completion: { _ in
                let cancelled = transitionContext.transitionWasCancelled
                fromView.alpha = 1
                if cancelled { toView.removeFromSuperview() }
                transitionContext.completeTransition(!cancelled)
            }
        }
    }
}
#endif
