import SwiftUI

#if os(iOS)
enum IPadChrome {
    case native
    case legacy
}

private struct IPadChromeKey: EnvironmentKey {
    static let defaultValue: IPadChrome = .legacy
}

private struct LegacyIPadSystemInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

private struct LegacyIPadKeyboardOverlapKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct NowPlayingTransitionNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var legacyIPadKeyboardOverlap: CGFloat {
        get { self[LegacyIPadKeyboardOverlapKey.self] }
        set { self[LegacyIPadKeyboardOverlapKey.self] = newValue }
    }

    var legacyIPadSystemInsets: EdgeInsets {
        get { self[LegacyIPadSystemInsetsKey.self] }
        set { self[LegacyIPadSystemInsetsKey.self] = newValue }
    }

    var nowPlayingTransitionNamespace: Namespace.ID? {
        get { self[NowPlayingTransitionNamespaceKey.self] }
        set { self[NowPlayingTransitionNamespaceKey.self] = newValue }
    }

    var iPadChrome: IPadChrome {
        get { self[IPadChromeKey.self] }
        set { self[IPadChromeKey.self] = newValue }
    }
}

@available(iOS 26.0, *)
private struct NativeIPadRoot: View {
    @Binding var path: [Destination]

    var body: some View {
        MainWindow(path: $path)
            .environment(\.iPadChrome, .native)
    }
}

private struct LegacyIPadRoot: View {
    @Binding var path: [Destination]
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastActiveSystemInsets: EdgeInsets?
    @State private var keyboardOcclusion: CGFloat = 0

    var body: some View {
        // Keep one full-window canvas. Keyboard avoidance is applied once,
        // explicitly, to destinations and chrome rather than to this root.
        GeometryReader { viewport in
            let isCompact = viewport.size.width < WindowLayout.compactWidth
            let insets = scenePhase == .active ? viewport.safeAreaInsets
                : (lastActiveSystemInsets ?? viewport.safeAreaInsets)
            MainWindow(path: $path)
                .environment(\.iPadChrome, .legacy)
                .environment(\.legacyIPadSystemInsets, insets)
                .environment(\.legacyIPadKeyboardOverlap,
                             max(0, keyboardOcclusion - insets.bottom))
                .ignoresSafeArea(.container, edges: isCompact ? [] : .vertical)
                .onAppear {
                    if scenePhase == .active { lastActiveSystemInsets = viewport.safeAreaInsets }
                }
                .onChange(of: viewport.safeAreaInsets) { next in
                    if scenePhase == .active { lastActiveSystemInsets = next }
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active { lastActiveSystemInsets = viewport.safeAreaInsets }
                }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .background(LegacyIPadKeyboardObserver(occlusion: $keyboardOcclusion))
    }
}

@MainActor
private protocol LegacyKeyboardSafeAreaHosting {
    func configureLegacySafeArea(ownsContainerInsets: Bool, preservesContainerInsets: Bool)
}

extension UIHostingController: LegacyKeyboardSafeAreaHosting {
    fileprivate func configureLegacySafeArea(ownsContainerInsets: Bool, preservesContainerInsets: Bool) {
        if #available(iOS 16.4, *) {
            let excluded: SafeAreaRegions = ownsContainerInsets ? .all : .keyboard
            // The wide canvas owns its insets. Compact navigation restores
            // container regions so UIKit can reserve the real bar and indicators.
            let next = preservesContainerInsets
                ? safeAreaRegions.union(.container).subtracting(.keyboard)
                : safeAreaRegions.subtracting(excluded)
            if safeAreaRegions != next { safeAreaRegions = next }
        }
    }
}

@MainActor
private func configureLegacyHostingSafeAreas(_ controller: UIViewController,
                                            insideNavigation: Bool = false,
                                            preservesContainerInsets: Bool? = nil) {
    let preservesContainerInsets = preservesContainerInsets
        ?? ((controller.viewIfLoaded?.window?.bounds.width ?? .infinity) < WindowLayout.compactWidth)
    let ownsContainerInsets = insideNavigation || controller is UINavigationController
    (controller as? LegacyKeyboardSafeAreaHosting)?
        .configureLegacySafeArea(ownsContainerInsets: ownsContainerInsets,
                                  preservesContainerInsets: preservesContainerInsets)
    for child in controller.children {
        configureLegacyHostingSafeAreas(child, insideNavigation: ownsContainerInsets,
                                        preservesContainerInsets: preservesContainerInsets)
    }
}

/// A pushed destination can get a new hosting controller without resizing the
/// window. Configure that controller before it accepts text input as well.
struct LegacyIPadHostingSafeAreaProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.scheduleConfiguration() }

    final class Probe: UIView {
        private var pending = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleConfiguration()
        }
        func scheduleConfiguration() {
            guard window != nil, !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                if let root = self.window?.rootViewController { configureLegacyHostingSafeAreas(root) }
            }
        }
    }
}

/// Observe the keyboard in this window's coordinates, independently of
/// SwiftUI's keyboard-safe-area propagation through NavigationStack on iOS 16.
private struct LegacyIPadKeyboardObserver: UIViewRepresentable {
    @Binding var occlusion: CGFloat

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.onChange = { height, duration in
            guard occlusion != height else { return }
            withAnimation(.easeOut(duration: duration)) { occlusion = height }
        }
    }

    static func dismantleUIView(_ view: Probe, coordinator: Void) {
        view.onChange = nil
    }

    final class Probe: UIView {
        var onChange: ((CGFloat, TimeInterval) -> Void)?
        private var keyboardFrame: CGRect?
        private var updatePending = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            for name in [UIResponder.keyboardWillChangeFrameNotification,
                         UIResponder.keyboardWillHideNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                                       name: name, object: nil)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        deinit { NotificationCenter.default.removeObserver(self) }

        @objc private func keyboardChanged(_ notification: Notification) {
            if let root = window?.rootViewController { configureLegacyHostingSafeAreas(root) }
            if notification.name == UIResponder.keyboardWillHideNotification {
                keyboardFrame = nil
            } else {
                keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            }
            publish(duration: notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey]
                    as? TimeInterval ?? 0.25)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !updatePending else { return }
            updatePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updatePending = false
                if let root = self.window?.rootViewController {
                    configureLegacyHostingSafeAreas(root)
                }
                self.publish(duration: 0)
            }
        }

        private func publish(duration: TimeInterval) {
            guard let window else { return }
            guard let keyboardFrame else { onChange?(0, duration); return }
            let frame = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
            let covered = window.bounds.intersection(frame)
            // Floating/split keyboards must not collapse the whole page.
            let docked = !covered.isNull && covered.width >= window.bounds.width * 0.95
                && covered.maxY >= window.bounds.maxY - 1
            onChange?(docked ? covered.height : 0, duration)
        }
    }
}

struct IPadSplitStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationSplitViewStyle(.balanced)
    }
}

/// Before iOS 18 the player is presented by UIKit rather than `fullScreenCover`.
/// A full-screen cover takes the page underneath out of the window once it is
/// up, so dragging the player down showed a black window, and the page was put
/// back with a flash on dismissal. An over-full-screen presentation keeps the
/// page in place underneath for the whole time the player is shown.
///
/// UIKit only mounts the player here (no system animation). Opening, closing
/// and the handle drag all run through `CoverZoomMotion`, which grows the
/// player out of the mini player and shrinks it back, like the iOS 18 zoom.
private struct OverFullScreenCover<CoverContent: View>: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onDismiss: () -> Void
    @ViewBuilder var content: () -> CoverContent

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.backgroundColor = .clear
        anchor.view.isUserInteractionEnabled = false
        anchor.view.isAccessibilityElement = false
        return anchor
    }

    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.anchor = anchor
        coordinator.onDismiss = onDismiss
        coordinator.wantsPresented = { isPresented }
        let binding = $isPresented
        coordinator.requestDismiss = { binding.wrappedValue = false }
        coordinator.requestReopen = { binding.wrappedValue = true }
        coordinator.makeContent = { AnyView(content()) }
        if let hosting = coordinator.hosting { hosting.rootView = AnyView(content()) }
        coordinator.sync()
    }

    static func dismantleUIViewController(_ anchor: UIViewController, coordinator: Coordinator) {
        coordinator.wantsPresented = { false }
        coordinator.sync()
    }

    @MainActor
    final class Coordinator {
        weak var anchor: UIViewController?
        var hosting: UIHostingController<AnyView>?
        var onDismiss: () -> Void = {}
        var wantsPresented: () -> Bool = { false }
        var requestDismiss: () -> Void = {}
        var requestReopen: () -> Void = {}
        var makeContent: () -> AnyView = { AnyView(EmptyView()) }
        private var motion: CoverZoomMotion?
        /// Interruption is a first-class transition (scheme 5): the
        /// binding may flip at any point mid-animation and the motion
        /// reverses from its current progress instead of
        /// waiting for the running transition to finish.
        private enum Phase { case idle, presented, closing }
        private var phase: Phase = .idle
        private var syncScheduled = false

        /// Brings UIKit in line with the binding. Runs after the current
        /// SwiftUI update; a flip during a transition reverses it.
        func sync() {
            guard !syncScheduled else { return }
            syncScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.syncScheduled = false
                if self.wantsPresented() {
                    switch self.phase {
                    case .idle: self.present()
                    case .closing:
                        // Reopen mid-close: same surface, same motion,
                        // reversed in place — no unmount/remount.
                        self.phase = .presented
                        self.motion?.reverseToOpen()
                    case .presented: break
                    }
                } else if self.phase == .presented {
                    self.dismiss()
                }
            }
        }

        private func present() {
            guard hosting == nil, let anchor, let window = anchor.view.window,
                  var top = window.rootViewController else { return }
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            let hosting = UIHostingController(rootView: makeContent())
            hosting.modalPresentationStyle = .overFullScreen
            hosting.modalPresentationCapturesStatusBarAppearance = true
            hosting.view.backgroundColor = .clear
            // Hidden until the motion takes over, so the first mounted frame
            // never shows the player at full size.
            hosting.view.alpha = 0
            self.hosting = hosting
            let motion = CoverZoomMotion(surface: hosting.view) { [weak self] in
                self?.requestDismiss()
            }
            motion.onInterruptClose = { [weak self] in
                // The user grabbed the closing page (or tapped the
                // capsule): presentation is wanted again and the
                // motion already owns the surface.
                guard let self else { return }
                self.phase = .presented
                self.requestReopen()
            }
            self.motion = motion
            phase = .presented
            top.present(hosting, animated: false) { [weak self] in
                motion.open { self?.sync() }
            }
        }

        private func dismiss() {
            guard let hosting else { return }
            guard let presenter = hosting.presentingViewController else {
                finishDismissal()
                return
            }
            phase = .closing
            let unmount = { [weak self] in
                presenter.dismiss(animated: false) { [weak self] in
                    self?.finishDismissal()
                }
            }
            if let motion { motion.close(completion: unmount) } else { unmount() }
        }

        private func finishDismissal() {
            motion?.invalidate()
            motion = nil
            hosting = nil
            phase = .idle
            onDismiss()
            sync()
        }
    }
}

/// Drives the pre-iOS 18 player surface: grows it out of the mini player,
/// follows a downward drag from the handle, and shrinks it back into the mini
/// player with a fixed spring. The surface keeps its full-size layout
/// throughout; only its transform and a rounded mask change, so the lyrics
/// and the Metal background are never laid out at in-between sizes.
///
/// The drag is a UIKit recognizer measured in window coordinates: the surface
/// itself moves under the finger, so its own coordinates cannot be used.
@MainActor
private final class CoverZoomMotion: NSObject, UIGestureRecognizerDelegate {
    private weak var surface: UIView?
    private let requestDismiss: () -> Void
    private let mask = UIView()
    private var animator: UIViewPropertyAnimator?
    private var fadeAnimator: UIViewPropertyAnimator?
    private var pan: UIPanGestureRecognizer?
    /// Watches a close for the moment the mask reaches the capsule, so the
    /// surface can hand off instead of sitting on the capsule as a slice of
    /// the player page while the spring's settling tail runs out.
    private var closeWatch: CADisplayLink?
    private var closeTarget: Geometry?
    private var closeCompletion: (() -> Void)?
    private var closeHandedOff = false
    /// Progress-driven morph following the upstream player's feel:
    /// 0 is the mini-player strip, 1 is full screen. A single spring
    /// integrates progress and `morphGeometry` interpolates between
    /// the collapsed and expanded geometry.
    private var morphLink: CADisplayLink?
    private var morphProgress: CGFloat = 1
    private var morphVelocity: CGFloat = 0
    private var morphTarget: CGFloat = 1
    private var morphLastTime: CFTimeInterval = 0
    private var morphSettled: (() -> Void)?
    private var morphFrom: Geometry?
    private var morphStartProgress: CGFloat = 0
    /// Fixed spring for every morph (scheme 3 cancelled: no
    /// release-velocity inheritance, no speed-picked response).
    /// Critically damped, so landing never rebounds.
    private static let morphResponse: CGFloat = 0.45
    private static let morphDampingFraction: CGFloat = 1.0
    /// Progress a dismissing progress-drag released at, for `close()`.
    private var pendingCloseProgress: CGFloat?
    private var dragStart: CGFloat = 0
    /// Scheme 5 interruption state: a close can be grabbed or
    /// reversed at any point, and an open can be grabbed mid-flight.
    /// `closeGeneration` invalidates a hand-off already in flight
    /// when the close is interrupted, so its clear/unmount closure
    /// can never tear down a reopened surface.
    var onInterruptClose: (() -> Void)?
    private var isClosing = false
    private var closeGeneration = 0
    private var tap: UITapGestureRecognizer?
    private enum DragMode {
        /// At rest (or springing back): page follows the finger,
        /// `base` is the equivalent drag translation at grab time.
        case page(base: CGFloat)
        /// Grabbed mid-morph: the finger drives morph progress
        /// along the morph path from the captured geometry.
        case progress(start: CGFloat, geometry: Geometry)
    }
    private var dragMode: DragMode = .page(base: 0)
    /// Apple Music anchor: cover + title + mini controls flying between
    /// the capsule's real cover frame and the page's real cover frame.
    /// No background card (the previous anchor's glass card read as a
    /// grey block); the shrinking page itself is the card. Built only
    /// from a synchronous cache hit, so it never shows a placeholder.
    private final class Anchor {
        let container = UIView()
        let cover = UIImageView()
        let title = UILabel()
        let artist = UILabel()
        let play = UIImageView()
        let next = UIImageView()
        var capsuleCover: CGRect
        var pageCover: CGRect
        var capsuleFrame: CGRect
        init(capsuleCover: CGRect, pageCover: CGRect, capsuleFrame: CGRect) {
            self.capsuleCover = capsuleCover
            self.pageCover = pageCover
            self.capsuleFrame = capsuleFrame
        }
    }
    private var anchor: Anchor?
    private var dragProgress: CGFloat = 1
    private var morphActive = false

    private static let dragCornerRadius: CGFloat = 38
    /// Scheme 1 staged geometry: progress 1...0.4 is the sheet
    /// slide (full width, 1:1 down), 0.4...0 is the shrink into
    /// the capsule (height first, width in the final third).
    private static let slidePhaseEnd: CGFloat = 0.4

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    init(surface: UIView, requestDismiss: @escaping () -> Void) {
        self.surface = surface
        self.requestDismiss = requestDismiss
        super.init()
        mask.backgroundColor = .black
        mask.layer.cornerCurve = .continuous
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = false
        surface.addGestureRecognizer(pan)
        self.pan = pan
        // Tapping the capsule while the page is still shrinking
        // into it reverses the close in place. Only enabled while
        // closing, so it never competes with player controls.
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.isEnabled = false
        surface.addGestureRecognizer(tap)
        self.tap = tap
    }

    func invalidate() {
        removeAnchor()
        closeGeneration += 1
        isClosing = false
        animator?.stopAnimation(true)
        animator = nil
        fadeAnimator?.stopAnimation(true)
        fadeAnimator = nil
        closeWatch?.invalidate()
        closeWatch = nil
        stopMorph()
        closeTarget = nil
        closeCompletion = nil
        if let surface {
            surface.mask = nil
            surface.transform = .identity
            surface.isHidden = true
        }
        morphActive = false
        if let pan { pan.view?.removeGestureRecognizer(pan) }
        pan = nil
        if let tap { tap.view?.removeGestureRecognizer(tap) }
        tap = nil
    }

    // MARK: Open / close

    func open(completion: @escaping () -> Void) {
        isClosing = false
        tap?.isEnabled = false
        guard let surface else { completion(); return }
        surface.layoutIfNeeded()
        // The player takes the handle drag and the close from its first frame:
        // both interrupt the open, so the transition ends for the presenter now
        // rather than when the spring finally settles.
        defer {
            pan?.isEnabled = true
            completion()
        }
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeInOut) { surface.alpha = 1 }) { position in
                if position == .end { self.settleOpen() }
            }
            return
        }
        // Clear any state a previous transition left behind, then start
        // from the capsule. A short fade-in covers only the capsule-sized
        // first frames, so the page slice inside the mask never sits on
        // the real capsule as a leftover block; it is opaque long before
        // the mask is large enough to cross-blend with the page beneath.
        animator?.stopAnimation(true)
        animator = nil
        fadeAnimator?.stopAnimation(true)
        surface.isHidden = false
        surface.transform = .identity
        surface.mask = nil
        // Opaque from the first frame: the short fade cross-blended
        // a translucent copy over the page beneath （双影）.
        surface.alpha = 1
        // Upstream feel: the page grows out of the mini-player strip
        // with a soft-start spring (0.5/0.94), opaque from frame one
        // instead of upstream's short fade-in (which ghosted here).
        startAnchor(progress: 0)
        startMorph(from: 0, target: 1) { [weak self] in
            self?.settleOpen()
        }
    }

    func close(completion: @escaping () -> Void) {
        guard let surface else { completion(); return }
        // The pan stays enabled while closing: grabbing the page
        // mid-shrink interrupts the close (scheme 5). The capsule
        // tap is armed for the same window.
        isClosing = true
        pan?.isEnabled = true
        tap?.isEnabled = true
        let releasedProgress = pendingCloseProgress
        pendingCloseProgress = nil
        // Capture a spring-back's presentation geometry before
        // stopping it, so reversing into a close has no jump.
        let captured = presentationGeometry(of: surface)
        animator?.stopAnimation(true)
        animator = nil
        if let captured { apply(captured, to: surface) }
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeInOut) { surface.alpha = 0 }) { _ in
                surface.isHidden = true
                surface.mask = nil
                surface.transform = .identity
                completion()
            }
            return
        }
        fadeAnimator?.stopAnimation(true)
        fadeAnimator = nil
        surface.alpha = 1
        if surface.mask == nil { installMask(on: surface, geometry: .expanded(surface.bounds)) }
        // Hand off in the last points instead of waiting out the
        // spring's settling tail: until then the mask holds a
        // capsule-sized slice of the player page, which reads as
        // the previous page left behind inside the capsule. The
        // morph step below ends the transition at landing.
        closeTarget = collapsedGeometry(of: surface)
        closeCompletion = completion
        closeHandedOff = false
        // Continue from wherever the page currently is
        // (scheme 5): interrupting an open keeps the morph's
        // progress, a progress-drag release hands over its exact
        // progress, and a page drag estimates progress from its
        // current scale. The fixed spring starts from rest.
        let start: CGFloat
        if morphLink != nil {
            start = morphProgress
        } else if let releasedProgress {
            start = releasedProgress
        } else {
            start = Self.dragProgress(distance: surface.transform.ty)
        }
        startAnchor(progress: start)
        startMorph(from: start, target: 0) { [weak self] in
            self?.finishClose(fade: false)
        }
    }

    /// Reverses a close in place (capsule tap or binding flip):
    /// same surface and current progress, spring target
    /// flipped to full screen. Any hand-off already in flight is
    /// invalidated by generation so it cannot unmount the surface.
    func reverseToOpen() {
        guard isClosing, let surface else { return }
        interruptCloseState()
        onInterruptClose?()
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeInOut) { surface.alpha = 1 }) { position in
                if position == .end { self.settleOpen() }
            }
            return
        }
        startAnchor(progress: morphProgress)
        startMorph(from: morphProgress, target: 1,
                   fromGeometry: currentGeometry(of: surface)) { [weak self] in
            self?.settleOpen()
        }
    }

    /// Cancels the close bookkeeping without touching geometry:
    /// the caller (grab or reverse) takes over the surface.
    private func interruptCloseState() {
        closeGeneration += 1
        isClosing = false
        closeTarget = nil
        closeCompletion = nil
        closeHandedOff = true
        fadeAnimator?.stopAnimation(true)
        fadeAnimator = nil
        animator?.stopAnimation(true)
        animator = nil
        tap?.isEnabled = false
        surface?.alpha = 1
        surface?.isHidden = false
    }

    private func currentGeometry(of surface: UIView) -> Geometry {
        Geometry(transform: surface.transform,
                 maskFrame: mask.frame,
                 cornerRadius: mask.layer.cornerRadius)
    }

    /// Geometry as currently displayed, including a running
    /// animator's presentation values; nil when nothing animates.
    private func presentationGeometry(of surface: UIView) -> Geometry? {
        guard animator != nil, let layer = surface.layer.presentation() else { return nil }
        let maskLayer = mask.layer.presentation()
        return Geometry(
            transform: layer.affineTransform(),
            maskFrame: maskLayer?.frame ?? mask.frame,
            cornerRadius: maskLayer?.cornerRadius ?? mask.layer.cornerRadius)
    }

    @objc private func handleTap(_ tap: UITapGestureRecognizer) {
        guard isClosing, let surface, let window = surface.window else { return }
        // Only the capsule itself reverses; taps elsewhere on the
        // shrinking page do nothing.
        let point = tap.location(in: window)
        guard let source = NowPlayingZoomSource.source(within: window.bounds),
              source.frame.insetBy(dx: -24, dy: -24).contains(point) else { return }
        reverseToOpen()
    }

    private func finishClose(fade: Bool) {
        guard !closeHandedOff, let completion = closeCompletion else { return }
        closeHandedOff = true
        closeWatch?.invalidate()
        closeWatch = nil
        closeTarget = nil
        closeCompletion = nil
        // On the fade path the spring keeps running: the mask
        // finishes shrinking into the capsule while the short
        // gradient below runs, instead of freezing a slice of
        // the page mid-air and fading it in place.
        if !fade {
            animator?.stopAnimation(true)
            animator = nil
            stopMorph()
        }
        guard let surface else { completion(); return }
        // From hand-off the fade is 0.12s; grabbing is disarmed so
        // the surface cannot be seized half-faded. A binding flip
        // can still reverse, guarded by the generation below.
        pan?.isEnabled = false
        tap?.isEnabled = false
        let generation = closeGeneration
        let clear = { [weak self] in
            guard let self, self.closeGeneration == generation else { return }
            self.animator?.stopAnimation(true)
            self.animator = nil
            self.stopMorph()
            surface.isHidden = true
            surface.mask = nil
            surface.transform = .identity
            surface.alpha = 0
            self.removeAnchor()
            self.morphActive = false
            self.fadeAnimator = nil
            completion()
        }
        if fade {
            // Opacity gradient only across the final points into
            // the capsule: the page stays fully opaque for the
            // whole slide, then this short fade reveals the real
            // capsule underneath with no leftover slice and no
            // hard cut at hand-off.
            let fadeAnimator = UIViewPropertyAnimator(duration: 0.12, curve: .easeOut) { [weak self] in
                surface.alpha = 0
                self?.anchor?.container.alpha = 0
            }
            fadeAnimator.addCompletion { _ in clear() }
            self.fadeAnimator = fadeAnimator
            fadeAnimator.startAnimation()
        } else {
            clear()
        }
    }

    // MARK: Progress morph

    private func startMorph(from start: CGFloat, target: CGFloat,
                            fromGeometry: Geometry? = nil,
                            settled: @escaping () -> Void) {
        stopMorph()
        animator?.stopAnimation(true)
        animator = nil
        morphProgress = start
        morphTarget = target
        // Fixed spring from rest in both directions (scheme 3
        // cancelled): no release-velocity inheritance and no
        // speed-picked response, critically damped so landing
        // on the capsule / full screen never rebounds.
        morphVelocity = 0
        morphActive = true
        morphSettled = settled
        morphLastTime = 0
        morphStartProgress = start
        // Close continues from the exact geometry the drag left
        // (upstream animates current transform to collapsed), so
        // capture it; open starts from the collapsed strip.
        if let surface {
            morphFrom = fromGeometry ?? (target == 0
                ? currentGeometry(of: surface)
                : collapsedGeometry(of: surface))
        }
        if let surface { apply(morphGeometry(of: surface, progress: start), to: surface) }
        let link = CADisplayLink(target: self, selector: #selector(stepMorph(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        morphLink = link
    }

    private func stopMorph() {
        morphLink?.invalidate()
        morphLink = nil
        morphSettled = nil
    }

    @objc private func stepMorph(_ link: CADisplayLink) {
        guard let surface else { stopMorph(); return }
        let dt = morphLastTime == 0 ? 1.0 / 120.0
            : min(1.0 / 30.0, max(0, link.timestamp - morphLastTime))
        morphLastTime = link.timestamp
        let response = Self.morphResponse
        let stiffness = pow(2 * .pi / response, 2)
        let damping = 4 * .pi * Self.morphDampingFraction / response
        let accel = -stiffness * (morphProgress - morphTarget) - damping * morphVelocity
        morphVelocity += accel * dt
        morphProgress += morphVelocity * dt
        // Never overshoot either end, even before the spring
        // settles.
        if morphProgress > 1 { morphProgress = 1; morphVelocity = min(morphVelocity, 0) }
        if morphProgress < 0 { morphProgress = 0; morphVelocity = max(morphVelocity, 0) }
        apply(morphGeometry(of: surface, progress: morphProgress), to: surface)
        updateAnchor(progress: morphProgress)
        // Close hand-off in the last points around the capsule,
        // with the short opacity gradient in finishClose.
        if morphTarget == 0, morphProgress < 0.035 {
            finishClose(fade: true)
            return
        }
        if abs(morphProgress - morphTarget) < 0.0015, abs(morphVelocity) < 0.02 {
            morphProgress = morphTarget
            apply(morphGeometry(of: surface, progress: morphProgress), to: surface)
            let settled = morphSettled
            stopMorph()
            settled?()
        }
    }

    /// Scheme 1 staged geometry (Apple Music): closing, the
    /// first 60% of progress is a full-width sheet sliding down
    /// 1:1 with corners rounding to 38 and no shrink; the last
    /// 40% shrinks into the capsule, height first and width
    /// only in the final third, so the cover truly shrinks
    /// instead of the page being cropped into a slice. Opening
    /// runs the same path in reverse. A captured start geometry
    /// (drag release, spring-back grab) blends into the staged
    /// path over the first stretch so reversing never jumps.
    private func morphGeometry(of surface: UIView, progress: CGFloat) -> Geometry {
        let staged = stagedGeometry(of: surface, progress: progress)
        guard let from = morphFrom else { return staged }
        let travelled = abs(progress - morphStartProgress)
        let blend = min(1, travelled / 0.15)
        if blend >= 1 { return staged }
        return Self.lerpGeometry(from, staged, blend * blend * (3 - 2 * blend))
    }

    private static func lerpGeometry(_ a: Geometry, _ b: Geometry, _ q: CGFloat) -> Geometry {
        func lerp(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * q }
        let scale = lerp(a.transform.a, b.transform.a)
        return Geometry(
            transform: CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(CGAffineTransform(
                    translationX: lerp(a.transform.tx, b.transform.tx),
                    y: lerp(a.transform.ty, b.transform.ty))),
            maskFrame: CGRect(
                x: lerp(a.maskFrame.minX, b.maskFrame.minX),
                y: lerp(a.maskFrame.minY, b.maskFrame.minY),
                width: lerp(a.maskFrame.width, b.maskFrame.width),
                height: lerp(a.maskFrame.height, b.maskFrame.height)),
            cornerRadius: lerp(a.cornerRadius, b.cornerRadius))
    }

    private static func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    /// Canonical staged geometry at a morph progress; also used
    /// while progress-dragging so grabbing mid-morph and
    /// reversing direction stay on the same path (scheme 5).
    private func stagedGeometry(of surface: UIView, progress: CGFloat) -> Geometry {
        // Apple Music slow-motion geometry: the card moves down
        // AND shrinks continuously from the first frame (about
        // 92% width early, 70% mid-way), corners round to ~38
        // at once, height closes late; no full-width slide phase
        // and no cropped slice. Opening retraces it.
        let bounds = surface.bounds
        let p = min(1, max(0, progress))
        let collapsed = collapsedGeometry(of: surface)
        let scaleT = Self.smoothstep(0, 0.88, p)
        let scale = collapsed.transform.a
            + (1 - collapsed.transform.a) * scaleT
        let travelT = Self.smoothstep(0, 0.92, p)
        let ty = collapsed.transform.ty * (1 - travelT)
        let tx = collapsed.transform.tx * (1 - scaleT)
        let heightT = Self.smoothstep(0, 0.38, p)
        let maskHeight = collapsed.maskFrame.height
            + (bounds.height - collapsed.maskFrame.height) * heightT
        let maskY = collapsed.maskFrame.minY * (1 - heightT)
        let radius = collapsed.cornerRadius
            + (Self.dragCornerRadius - collapsed.cornerRadius)
            * Self.smoothstep(0.55, 1, p)
        return Geometry(
            transform: CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(CGAffineTransform(translationX: tx, y: ty)),
            maskFrame: CGRect(x: 0, y: maskY,
                              width: bounds.width, height: maskHeight),
            cornerRadius: radius / max(scale, 0.05))
    }

    /// A spring described like SwiftUI's `.spring(response:dampingFraction:)`.
    /// UIKit derives the duration from it, so the motion never stops abruptly.
    private static func spring(response: CGFloat, dampingFraction: CGFloat,
                               velocity: CGFloat = 0) -> UISpringTimingParameters {
        let stiffness = pow(2 * .pi / response, 2)
        let damping = 4 * .pi * dampingFraction / response
        return UISpringTimingParameters(mass: 1, stiffness: stiffness, damping: damping,
                                        initialVelocity: CGVector(dx: velocity, dy: velocity))
    }

    private func settleOpen() {
        guard let surface else { return }
        // Unhiding the page cover is a SwiftUI update; keep the anchor
        // (identical frame and image) for one runloop so the swap
        // never shows a frame with no cover. A close begun in the
        // meantime reuses the same anchor and cancels the removal.
        if let settledAnchor = anchor {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.anchor === settledAnchor,
                      !self.isClosing, self.morphLink == nil,
                      self.morphProgress >= 1 else { return }
                self.removeAnchor()
            }
        }
        morphActive = false
        fadeAnimator?.stopAnimation(true)
        fadeAnimator = nil
        surface.transform = .identity
        surface.alpha = 1
        surface.mask = nil
        surface.isHidden = false
        pan?.isEnabled = true
        tap?.isEnabled = false
        isClosing = false
        morphProgress = 1
        morphVelocity = 0
    }

    private func run(_ animator: UIViewPropertyAnimator,
                     completion: @escaping (UIViewAnimatingPosition) -> Void) {
        self.animator = animator
        animator.addCompletion { [weak self] position in
            if self?.animator === animator { self?.animator = nil }
            completion(position)
        }
        animator.startAnimation()
    }

    // MARK: Geometry

    private struct Geometry {
        var transform: CGAffineTransform
        /// Visible part of the surface, in its own (untransformed) bounds.
        var maskFrame: CGRect
        var cornerRadius: CGFloat

        static func expanded(_ bounds: CGRect) -> Geometry {
            Geometry(transform: .identity, maskFrame: bounds, cornerRadius: 0)
        }
    }

    /// The surface scaled to the mini player's width, centred on
    /// it, and masked to a strip of the mini player's height
    /// (upstream geometry). Without a visible mini player it
    /// slides off the bottom edge instead.
    private func collapsedGeometry(of surface: UIView) -> Geometry {
        let bounds = surface.bounds
        guard let window = surface.window,
              let zoomSource = NowPlayingZoomSource.source(within: window.bounds),
              bounds.width > 0 else {
            return Geometry(
                transform: CGAffineTransform(translationX: 0, y: bounds.height),
                maskFrame: bounds,
                cornerRadius: 0
            )
        }
        let source = zoomSource.frame
        let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let scale = max(0.05, source.width / bounds.width)
        let height = min(bounds.height, source.height / scale)
        return Geometry(
            transform: CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(CGAffineTransform(
                    translationX: source.midX - center.x,
                    y: source.midY - center.y)),
            maskFrame: CGRect(x: 0, y: bounds.midY - height / 2,
                              width: bounds.width, height: height),
            cornerRadius: zoomSource.cornerRadius / scale
        )
    }

    /// Pull distance -> morph progress: a threshold pull
    /// already carries the page a visible stretch toward the
    /// capsule, and release continues from the same progress.
    private static func dragProgress(distance: CGFloat) -> CGFloat {
        min(1, max(0.25, 1 - max(0, distance) / 480))
    }

    private func dragGeometry(of surface: UIView, translation: CGFloat) -> Geometry {
        let bounds = surface.bounds
        // Pushed back above the start (reverse push after a pull):
        // rubber-band a third of the travel, no shrink.
        if translation < 0 {
            return Geometry(
                transform: CGAffineTransform(translationX: 0, y: translation * 0.3),
                maskFrame: bounds,
                cornerRadius: 0)
        }
        // Corners round to 38 over the first 60pt; the sheet
        // tracks the finger 1:1 with no magnetic pull
        // (scheme 3 cancelled).
        let radius = Self.dragCornerRadius
            * min(1, max(0, translation) / 60)
        // Reference: the card already shrinks while pulling.
        let scale = 1 - 0.09 * min(1, max(0, translation) / 320)
        return Geometry(
            transform: CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(CGAffineTransform(
                    translationX: 0, y: translation)),
            maskFrame: bounds,
            cornerRadius: radius / scale)
    }

    private func installMask(on surface: UIView, geometry: Geometry) {
        mask.frame = geometry.maskFrame
        mask.layer.cornerRadius = geometry.cornerRadius
        surface.mask = mask
    }

    private func apply(_ geometry: Geometry, to surface: UIView) {
        if surface.mask == nil { surface.mask = mask }
        surface.transform = geometry.transform
        mask.frame = geometry.maskFrame
        mask.layer.cornerRadius = geometry.cornerRadius
    }


    // MARK: Apple Music anchor (cover + title + mini controls)

    /// Builds the anchor only when every input is real and synchronous:
    /// both cover frames reported from layout and the artwork already
    /// resident in the memory cache. Otherwise the single-layer morph
    /// runs alone, exactly as before — never a placeholder block.
    private func startAnchor(progress: CGFloat) {
        guard anchor == nil, !reduceMotion, let surface,
              let window = surface.window,
              surface.bounds.height > surface.bounds.width,
              let capsule = NowPlayingZoomSource.source(within: window.bounds),
              let capsuleCover = NowPlayingMorphAnchor.frame(.capsuleCover, within: window.bounds),
              let pageCover = NowPlayingMorphAnchor.frame(.pageCover, within: window.bounds),
              pageCover.width > capsuleCover.width,
              let track = PlayerService.shared.currentTrack,
              let image = Self.cachedArtwork(for: track) else { return }
        let anchor = Anchor(capsuleCover: capsuleCover, pageCover: pageCover,
                            capsuleFrame: capsule.frame)
        anchor.container.frame = window.bounds
        anchor.container.isUserInteractionEnabled = false
        anchor.container.accessibilityElementsHidden = true
        anchor.cover.image = image
        anchor.cover.contentMode = .scaleAspectFill
        anchor.cover.clipsToBounds = true
        anchor.cover.layer.cornerCurve = .continuous
        anchor.cover.layer.shadowColor = UIColor.black.cgColor
        anchor.cover.layer.shadowOpacity = 0.25
        anchor.cover.layer.shadowRadius = 12
        anchor.cover.layer.shadowOffset = CGSize(width: 0, height: 4)
        anchor.title.text = track.name
        anchor.title.font = .systemFont(ofSize: 22, weight: .semibold)
        anchor.title.textColor = .white
        anchor.title.lineBreakMode = .byTruncatingTail
        anchor.artist.text = track.artistNames
        anchor.artist.font = .systemFont(ofSize: 17, weight: .regular)
        anchor.artist.textColor = UIColor.white.withAlphaComponent(0.65)
        anchor.artist.lineBreakMode = .byTruncatingTail
        for label in [anchor.title, anchor.artist] {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.35
            label.layer.shadowRadius = 4
            label.layer.shadowOffset = CGSize(width: 0, height: 1)
        }
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        anchor.play.image = UIImage(
            systemName: PlayerService.shared.isPlaying ? "pause.fill" : "play.fill",
            withConfiguration: symbolConfig)
        anchor.next.image = UIImage(systemName: "forward.fill",
                                    withConfiguration: symbolConfig)
        for control in [anchor.play, anchor.next] {
            control.tintColor = .white
            control.contentMode = .center
            control.layer.shadowColor = UIColor.black.cgColor
            control.layer.shadowOpacity = 0.35
            control.layer.shadowRadius = 4
            control.layer.shadowOffset = CGSize(width: 0, height: 1)
        }
        for view in [anchor.cover, anchor.title, anchor.artist, anchor.play, anchor.next] {
            anchor.container.addSubview(view)
        }
        window.addSubview(anchor.container)
        self.anchor = anchor
        NowPlayingMorphState.shared.isMorphing = true
        updateAnchor(progress: progress)
    }

    private static func cachedArtwork(for track: Track) -> UIImage? {
        guard let picUrl = track.album.picUrl else { return nil }
        for size in [1536, 800, 512, 256, 128] {
            if let url = picUrl.resizedImageURL(size),
               let image = ImageCache.shared.cachedImage(for: url) {
                return image
            }
        }
        return nil
    }

    private func removeAnchor() {
        anchor?.container.removeFromSuperview()
        anchor = nil
        if NowPlayingMorphState.shared.isMorphing {
            NowPlayingMorphState.shared.isMorphing = false
        }
    }

    /// One interpolation for both directions: progress 0 is the capsule
    /// (cover in its real capsule slot, title beside it, mini controls
    /// in), progress 1 is the page (cover at its real page frame, title
    /// at its page position, controls out). Opening and closing retrace
    /// the same path, and grabbing mid-morph just drives progress.
    private func updateAnchor(progress: CGFloat) {
        guard let anchor else { return }
        let p = min(1, max(0, progress))
        let q = Self.smoothstep(0, 1, p)
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * q }
        // Square at every progress: interpolate the side and the center,
        // never width and height separately, so the artwork shrinks
        // whole into the capsule instead of stretching into a crop.
        let side = lerp(min(anchor.capsuleCover.width, anchor.capsuleCover.height),
                        min(anchor.pageCover.width, anchor.pageCover.height))
        let cover = CGRect(
            x: lerp(anchor.capsuleCover.midX, anchor.pageCover.midX) - side / 2,
            y: lerp(anchor.capsuleCover.midY, anchor.pageCover.midY) - side / 2,
            width: side, height: side)
        anchor.cover.frame = cover
        anchor.cover.layer.cornerRadius = lerp(8, min(16, cover.width * 0.06))
        // Title: beside the capsule cover at progress 0; at the page end
        // beside a header cover, or under a large artwork-page cover.
        let largeCover = anchor.pageCover.width > 120
        let pageTitleX = largeCover ? anchor.pageCover.minX
            : anchor.pageCover.maxX + 12
        let pageTitleY = largeCover ? anchor.pageCover.maxY + 20
            : anchor.pageCover.minY + 6
        let titleX = lerp(anchor.capsuleCover.maxX + 8, pageTitleX)
        let titleY = lerp(anchor.capsuleFrame.midY - 18, pageTitleY)
        let titleWidth = max(60, lerp(
            anchor.capsuleFrame.maxX - anchor.capsuleCover.maxX - 96,
            anchor.pageCover.width > 120
                ? anchor.pageCover.width
                : (surface?.bounds.width ?? 390) - pageTitleX - 110))
        let scale = lerp(0.68, 1)
        anchor.title.frame = CGRect(x: titleX, y: titleY,
                                    width: titleWidth / scale, height: 28)
        anchor.title.transform = CGAffineTransform(scaleX: scale, y: scale)
        anchor.title.layer.anchorPoint = CGPoint(x: 0, y: 0)
        anchor.title.frame.origin = CGPoint(x: titleX, y: titleY)
        anchor.artist.frame = CGRect(x: titleX, y: titleY + 28 * scale,
                                     width: titleWidth / scale, height: 22)
        anchor.artist.transform = CGAffineTransform(scaleX: scale, y: scale)
        anchor.artist.layer.anchorPoint = CGPoint(x: 0, y: 0)
        anchor.artist.frame.origin = CGPoint(x: titleX, y: titleY + 28 * scale)
        // Mini controls fade in over the last stretch into the capsule
        // and back out at the very end, where the real capsule (with
        // its own controls) takes over — no doubled buttons.
        let controlsAlpha = Self.smoothstep(0.30, 0.12, p)
            * Self.smoothstep(0, 0.05, p)
        anchor.play.alpha = controlsAlpha
        anchor.next.alpha = controlsAlpha
        anchor.next.frame = CGRect(
            x: anchor.capsuleFrame.maxX - 22 - 26,
            y: anchor.capsuleFrame.midY - 20, width: 26, height: 40)
        anchor.play.frame = CGRect(
            x: anchor.capsuleFrame.maxX - 22 - 26 - 34,
            y: anchor.capsuleFrame.midY - 20, width: 34, height: 40)
        // Blend with the real capsule at the collapsed end; stay fully
        // opaque at the page end and swap with the page's own cover on
        // settle (same frame, same image, invisible hand-off).
        anchor.container.alpha = Self.smoothstep(0, 0.06, p)
    }

    // MARK: Drag

    /// Only drags that start on the handle row and head downward close the
    /// player; elsewhere drags stay with lyrics and controls.
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer is UITapGestureRecognizer { return isClosing }
        guard let pan = recognizer as? UIPanGestureRecognizer, let surface else { return false }
        let velocity = pan.velocity(in: surface.window)
        if isClosing {
            // Grabbing the shrinking page: vertical drags in the
            // capsule zone (lower half) take over the close, in
            // either direction — push up to reopen, pull to close.
            guard abs(velocity.y) > abs(velocity.x), let window = surface.window else { return false }
            return pan.location(in: window).y > window.bounds.height * 0.45
        }
        guard velocity.y > abs(velocity.x) else { return false }
        // Pulling down on the cover itself also closes (Apple Music):
        // vertical-dominant drags starting on the real cover frame
        // begin here; horizontal-dominant drags never reach this
        // check and stay with the cover's swipe-to-skip.
        if let window = surface.window,
           let cover = NowPlayingMorphAnchor.frame(.pageCover, within: window.bounds),
           cover.contains(pan.location(in: window)) {
            return true
        }
        let inset = surface.safeAreaInsets
        let height = surface.bounds.height - inset.top - inset.bottom
        let handleInset = UIDevice.current.userInterfaceIdiom == .pad
            ? NowPlayingSplitGeometry.verticalInset(height: height)
            : NowPlayingPresentationMetrics.indicatorTopSpacing
        return pan.location(in: surface).y <= inset.top + handleInset + 44
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let surface else { return }
        // Window coordinates do not move with the surface under the finger.
        let translation = pan.translation(in: surface.window).y
        switch pan.state {
        case .began:
            dragStart = translation
            fadeAnimator?.stopAnimation(true)
            fadeAnimator = nil
            surface.alpha = 1
            surface.isHidden = false
            if isClosing {
                // Grabbed mid-close: cancel the dismissal and drive
                // morph progress with the finger from exactly where
                // the shrink had reached.
                let geometry = currentGeometry(of: surface)
                let progress = morphProgress
                interruptCloseState()
                onInterruptClose?()
                stopMorph()
                dragMode = .progress(start: progress, geometry: geometry)
                dragProgress = progress
            } else if morphLink != nil {
                // Grabbed mid-open: same progress drive, no jump
                // back to full size.
                let geometry = currentGeometry(of: surface)
                let progress = morphProgress
                stopMorph()
                dragMode = .progress(start: progress, geometry: geometry)
                dragProgress = progress
            } else if let captured = presentationGeometry(of: surface) {
                // Grabbed during spring-back: continue the page
                // drag from the displayed geometry.
                animator?.stopAnimation(true)
                animator = nil
                apply(captured, to: surface)
                let scale = max(0.5, captured.transform.a)
                dragMode = .page(base: captured.transform.ty / scale)
            } else {
                animator?.stopAnimation(true)
                animator = nil
                dragMode = .page(base: 0)
                if !reduceMotion {
                    installMask(on: surface, geometry: .expanded(surface.bounds))
                    startAnchor(progress: 1)
                }
            }
        case .changed:
            let delta = translation - dragStart
            switch dragMode {
            case .page(let base):
                let distance = base + delta
                if reduceMotion {
                    surface.alpha = 1 - min(1, max(0, distance) / max(1, surface.bounds.height))
                } else {
                    apply(dragGeometry(of: surface, translation: distance), to: surface)
                    updateAnchor(progress: Self.dragProgress(distance: distance))
                }
            case .progress(let start, let geometry):
                dragProgress = min(1, max(0, start - delta / progressTravel(of: surface)))
                morphProgress = dragProgress
                updateAnchor(progress: dragProgress)
                apply(progressDragGeometry(of: surface, progress: dragProgress,
                                           start: start, from: geometry), to: surface)
            }
        case .ended, .cancelled, .failed:
            let delta = translation - dragStart
            let velocity = pan.state == .ended ? pan.velocity(in: surface.window).y : 0
            switch dragMode {
            case .page(let base):
                let distance = base + delta
                if pan.state == .ended, NowPlayingPresentationMetrics.shouldDismiss(
                    translation: distance,
                    predictedTranslation: distance + velocity * 0.25
                ) {
                    // Hand over the exact staged progress; the
                    // fixed spring continues from rest.
                    pendingCloseProgress = Self.dragProgress(distance: distance)
                    requestDismiss()
                } else {
                    springBack(surface)
                }
            case .progress(let start, let geometry):
                // Predicted progress only decides dismiss vs
                // reopen; the spring itself is fixed from rest.
                let predicted = dragProgress
                    - velocity / progressTravel(of: surface) * 0.25
                if pan.state == .ended, dragProgress < 0.55 || predicted < 0.5 {
                    pendingCloseProgress = dragProgress
                    requestDismiss()
                } else {
                    startMorph(from: dragProgress, target: 1,
                               fromGeometry: progressDragGeometry(
                                   of: surface, progress: dragProgress,
                                   start: start, from: geometry)) { [weak self] in
                        self?.settleOpen()
                    }
                }
            }
        default:
            break
        }
    }

    /// Finger travel that maps to the full morph progress range:
    /// roughly the capsule centre's travel, so the page tracks
    /// the finger while progress-dragging.
    private func progressTravel(of surface: UIView) -> CGFloat {
        max(160, collapsedGeometry(of: surface).transform.ty)
    }

    /// Geometry while progress-dragging: the canonical staged
    /// path itself, so reversing direction mid-drag retraces
    /// the same geometry with no jump (schemes 1 + 5).
    private func progressDragGeometry(of surface: UIView, progress: CGFloat,
                                      start: CGFloat, from: Geometry) -> Geometry {
        stagedGeometry(of: surface, progress: progress)
    }

    private func springBack(_ surface: UIView) {
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeOut) { surface.alpha = 1 }) { _ in
                self.settleOpen()
            }
            return
        }
        // Fixed critically damped spring from rest (scheme 3
        // cancelled): no fling-speed mapping, no rebound.
        let animator = UIViewPropertyAnimator(
            duration: 0,
            timingParameters: Self.spring(
                response: 0.38,
                dampingFraction: 1.0)
        )
        animator.addAnimations {
            self.apply(.expanded(surface.bounds), to: surface)
            surface.alpha = 1
            self.updateAnchor(progress: 1)
        }
        run(animator) { position in
            if position == .end { self.settleOpen() }
        }
    }
}

/// Before iOS 18 SwiftUI inherits UIKit's rotation animation and interpolates
/// the whole player's layout from the old size to the new one, so lyrics and
/// controls are drawn at in-between sizes and clipped while the screen turns.
/// While this flag is set the cover drops that inherited animation: the player
/// takes its final layout at once and turns with the window, like UIKit views.
@MainActor
enum CoverRotation {
    static let didEnd = Notification.Name("CoverRotationDidEnd")
    /// Counted, so a turn that starts before the previous one finishes keeps
    /// the flag set until both have ended.
    private static var active = 0
    static var isActive: Bool { active > 0 }

    static func begin() { active += 1 }

    static func end() {
        guard active > 0 else { return }
        active -= 1
        if active == 0 { NotificationCenter.default.post(name: didEnd, object: nil) }
    }
}

/// Before iOS 18 the cover's window bounds turn through in-between sizes while
/// its content already has the final layout, and the transparent cover would
/// show the page underneath at the corners. This embedded controller receives
/// the system's rotation callbacks and, for the length of the rotation only,
/// puts a snapshot of the player's own background behind the cover, scaled to
/// fill a square on the screen's long side. UIKit keeps it centered, so it
/// covers both orientations without being resized or rendered a second time.
private struct CoverRotationBackdrop: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private var backdrop: UIView?
        private var coverSurface: UIView? {
            var root: UIViewController = self
            while let parent = root.parent { root = parent }
            return root.view
        }

        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }

        override func viewWillTransition(to size: CGSize,
                                         with coordinator: UIViewControllerTransitionCoordinator) {
            // Set before super: UIKit resizes the cover right after this call.
            CoverRotation.begin()
            showBackdrop()
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: { [weak self] _ in
                // The cover already has its final layout, but UIKit also gives
                // the cover and the native views inside it (such as the Metal
                // background) frame animations from the old size. Drop them:
                // the content keeps its final size and only the cover's center
                // follows the turning window, so everything stays centered.
                guard let surface = self?.coverSurface else { return }
                Self.settle(surface)
                DispatchQueue.main.async { Self.settle(surface) }
            }) { [weak self] _ in
                CoverRotation.end()
                self?.hideBackdrop()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            backdrop?.removeFromSuperview()
            backdrop = nil
        }

        private func showBackdrop() {
            guard let surface = coverSurface, let container = surface.superview,
                  let background = Self.firstView(of: FluidBackgroundNativeView.self, in: surface),
                  background.bounds.width > 0, background.bounds.height > 0,
                  let snapshot = background.snapshotView(afterScreenUpdates: false) else { return }
            backdrop?.removeFromSuperview()
            let screen = container.window?.screen.bounds.size ?? UIScreen.main.bounds.size
            let side = max(screen.width, screen.height)
            let square = UIView(frame: CGRect(x: 0, y: 0, width: side, height: side))
            square.center = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
            square.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin,
                                       .flexibleTopMargin, .flexibleBottomMargin]
            square.backgroundColor = .black
            square.isUserInteractionEnabled = false
            square.accessibilityElementsHidden = true
            // Aspect-fill the square with the current background.
            let scale = side / min(background.bounds.width, background.bounds.height)
            snapshot.center = CGPoint(x: side / 2, y: side / 2)
            snapshot.transform = CGAffineTransform(scaleX: scale, y: scale)
            square.addSubview(snapshot)
            container.insertSubview(square, belowSubview: surface)
            backdrop = square
        }

        private func hideBackdrop() {
            guard let square = backdrop else { return }
            backdrop = nil
            UIView.animate(withDuration: 0.15, animations: { square.alpha = 0 }) { _ in
                square.removeFromSuperview()
            }
        }

        private static func settle(_ surface: UIView) {
            surface.layer.removeAnimation(forKey: "bounds.size")
            surface.layer.removeAnimation(forKey: "bounds.origin")
            func settleDescendants(of layer: CALayer) {
                for child in layer.sublayers ?? [] {
                    for key in ["position", "bounds.size", "bounds.origin", "anchorPoint"] {
                        child.removeAnimation(forKey: key)
                    }
                    settleDescendants(of: child)
                }
            }
            settleDescendants(of: surface.layer)
        }

        private static func firstView<T: UIView>(of type: T.Type, in root: UIView) -> T? {
            if let match = root as? T { return match }
            for child in root.subviews {
                if let match = firstView(of: type, in: child) { return match }
            }
            return nil
        }
    }
}

public struct IOSMainWindow: View {
    @Environment(\.scenePhase) private var scenePhase
    // The root observes neither the player nor its chrome flags, so playback
    // updates (buffering, quality, lyrics, queue, volume) do not re-diff the
    // entire iOS/iPadOS tree, and opening or closing the player leaves the tab
    // view alone: a pass that reconfigured it would hand UIKit a fresh, empty
    // mini player accessory mid-zoom, and the player would grow out of, or
    // land back with a flash in place of, the mini player. What follows the
    // flags reads them in the `PlayerChrome…` modifiers below.
    private var player: PlayerService { PlayerService.shared }
    @StateObject private var account = AccountStore.shared
    @StateObject private var settings = SettingsManager.shared
    @StateObject private var toasts = ToastCenter.shared
    @StateObject private var updater = IOSUpdater.shared
    @StateObject private var artworkStore = NowPlayingArtworkStore()
    @State private var pendingPlayerDestination: (() -> Void)?
    @State private var destinationRouter = DestinationRouter()
    @State private var loginRouter = ActionRouter()
    @Namespace private var nowPlayingTransition
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// A turned iPhone swaps the tab bar for `LandscapeChromeBar`.
    private var isPhoneLandscape: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && verticalSizeClass == .compact
    }

    /// The Safari bottom bar stands in for the tab bar, its mini-player
    /// accessory and the scroll collapse, on iPhone portrait only.
    /// Floating top capsule instead of the tab roots' large titles,
    /// on iPhone portrait only, like the Safari bottom bar.
    private var usesFloatingTopCapsule: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
            && !isPhoneLandscape
            && settings.topBarStyle == .floatingCapsule
    }

    private var usesSafariBottomBar: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
            && !isPhoneLandscape
            && settings.bottomBarStyle == .safari
    }

    /// The app's intended scheme, read on this ancestor so the search-active
    /// tab environment can't invert it (#31).
    private var resolvedColorScheme: ColorScheme {
        settings.appearance.colorScheme ?? systemColorScheme
    }

    @State private var selectedTab: IOSTab = .home
    /// The tab the iOS 16–25 tab stack is moved to. Only the push animates; the pages
    /// themselves change at once, so nothing inside them drifts.
    @State private var pagerTab: IOSTab = .home
    /// The tab being pushed out while the next is pushed in (iOS 16–25 tab stack).
    @State private var leavingTab: IOSTab?
    @State private var slideCount = 0
    /// The iOS 26 TabView's own selection. A plain `@State` binding, like the one 0.1.4
    /// gave it: with the computed `tabSelection` the Now Playing zoom lost the mini
    /// player as its source (see `iOS26TabInterface`).
    @State private var nativeTab: IOSTab = .home
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showLogin = false
    /// Bottom-chrome collapse state; stored, not observed, so toggling it
    /// re-renders only the chrome gate views, never this root.
    @State private var chromeCollapse = IOSChromeCollapseState()
    @State private var homePath: [Destination] = []
    @State private var searchPath: [Destination] = []
    @State private var libraryPath: [Destination] = []
    @State private var iPadPath: [Destination] = []

    public init() {}

    private static func applyWindowStyle(_ appearance: AppAppearance) {
        let style: UIUserInterfaceStyle = switch appearance {
        case .auto: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }

    public var body: some View {
        presentationRoot
            // Window-level passive drag observer: the one collapse trigger
            // for every page/scroll container (see IOSChromeCollapse.swift).
            // Explicit state, not environment, so it cannot read the inert
            // default instance.
            .background(ChromeCollapseGestureInstaller(state: chromeCollapse,
                                                       isEnabled: !usesSafariBottomBar))
            .environment(\.iosChromeCollapse, chromeCollapse)
            .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)
            .modifier(PlayerChromeGate { showsNowPlaying in
                OfflinePlaybackAlert(player: player, onDownloads: { openDestination(.downloaded) }, enabled: !showsNowPlaying)
            })
            .modifier(PlayerChromeGate { MeteredDownloadAlert(enabled: !$0) })
            .modifier(AddToPlaylistPresentation())
            .environmentObject(player)
            .environmentObject(account)
        .onChange(of: account.sessionRevision) { _ in
            homePath = []; searchPath = []; libraryPath = []; iPadPath = []
        }
            .environmentObject(settings)
            .environmentObject(toasts)
            .environmentObject(artworkStore)
            .tint(Theme.accent)
            .preferredColorScheme(settings.appearance.colorScheme)
            // `.preferredColorScheme(nil)` does not reliably hand a fixed theme
            // back to the system; set the windows' own style too.
            .onAppear { Self.applyWindowStyle(settings.appearance) }
            .onChange(of: settings.appearance) { Self.applyWindowStyle($0) }
            .environment(\.openLogin, loginRouter.action { showLogin = true })
            .environment(\.openDestination, destinationRouter.action(openDestination))
            .modifier(PlaybackLifecycle())
            .modifier(PluginInterfaceHost())
            .modifier(PlayerChromeGate { ScreenAwake(enabled: settings.keepNowPlayingAwake && $0) })
            .task {
                // Prepare independently of authentication/download setup and page transitions.
                _ = await ArtworkFlowRenderer.prepared()
            }
            .task {
                await DownloadManager.shared.start()
                await account.bootstrap()
                if settings.autoCheckUpdates {
                    IOSUpdater.shared.check(interactive: false)
                }
            }
            .task(id: needsSharedArtwork) {
                artworkStore.setArtworkNeeded(needsSharedArtwork)
            }
            .sheet(isPresented: $updater.showSheet) {
                IOSUpdaterSheet()
            }
            .loginSheet(isPresented: $showLogin)
            .modifier(FirstLaunchOnboarding())
            .modifier(PlayerChromeTopOverlay(toasts: toasts))
            .animation(AppAnimation.release, value: toasts.current)
    }

    /// The player loads its own artwork; the shared copy serves the ambient background.
    private var needsSharedArtwork: Bool {
        settings.showMainWindowAmbientBackground
    }

    // Single driver on every iOS version: the system zoom transition
    // cross-faded a translucent copy of the page over the browsing page
    // (double-exposure ghosting on device) and fought the in-page drag
    // offset, landing the capsule mid-screen. CoverZoomMotion alone
    // drives open, drag and close, opaque throughout.
    private var presentationRoot: some View {
        coverNowPlayingRoot
    }

    @ViewBuilder
    private func systemNowPlayingPresentation(isPresented: Binding<Bool>) -> some View {
        if #available(iOS 16.4, *) {
            nowPlayingPresentation(isPresented: isPresented)
                .presentationBackground(.clear)
        } else {
            nowPlayingPresentation(isPresented: isPresented)
        }
    }

    /// iOS 16–17 present the player over the full screen through UIKit, so the
    /// system owns sizing, safe areas and rotation while the page stays in
    /// place underneath. The system zoom transition is iOS 18+, so the cover
    /// zooms out of the mini player and closes by handle drag on its own.
    private var coverNowPlayingRoot: some View {
        appContent
            .modifier(PlayerChromeCover(style: .overFullScreen, onDismiss: finishPlayerDismissal) { isPresented in
                systemNowPlayingPresentation(isPresented: isPresented)
                    .transaction { transaction in
                        guard CoverRotation.isActive else { return }
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                    .background(CoverRotationBackdrop())
                    // A UIKit presentation does not inherit this tree's environment.
                    .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)
                    .environmentObject(player)
                    .environmentObject(account)
                    .environmentObject(settings)
                    .environmentObject(toasts)
                    .environmentObject(artworkStore)
                    .tint(Theme.accent)
                    .preferredColorScheme(settings.appearance.colorScheme)
                    .environment(\.openLogin, loginRouter.action { showLogin = true })
                    .environment(\.openDestination, destinationRouter.action(openDestination))
                    // iPadOS 16 does not keep scenePhase current inside a
                    // UIKit-presented host; pass the window's own phase.
                    .environment(\.scenePhase, scenePhase)
            })
    }

    private func openPlayerDestination(_ destination: Destination) {
        guard player.showNowPlaying else {
            openDestination(destination)
            return
        }
        pendingPlayerDestination = { openDestination(destination) }
        player.showNowPlaying = false
    }

    private func finishPlayerDismissal() {
        // Only when a destination waits: writing even `nil` to this closure
        // state re-renders the window as the zoom lands (see `player` above).
        guard let destination = pendingPlayerDestination else { return }
        pendingPlayerDestination = nil
        destination()
    }

    @ViewBuilder
    private var appContent: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            if #available(iOS 26.0, *) {
                NativeIPadRoot(path: $iPadPath)
            } else {
                LegacyIPadRoot(path: $iPadPath)
            }
        } else {
            tabInterface
                .overlay {
                    let path = binding(for: selectedTab)
                    Group {
                        if let page = PhoneCoverFlow.Page(tab: selectedTab, path: path.wrappedValue) {
                            PhoneCoverFlow(page: page,
                                           previous: path.wrappedValue.isEmpty ? nil
                                               : PhoneCoverFlow.Page(tab: selectedTab, path: path.wrappedValue.dropLast()),
                                           onBack: path.wrappedValue.isEmpty ? nil : { slide(forward: false) { _ = path.wrappedValue.popLast() } },
                                           current: coverFlowShortcut(path: path.wrappedValue),
                                           onShortcut: applyShortcut,
                                           onLeaveShortcut: openShortcut,
                                           pageAfter: coverFlowPage(after:))
                                .transition(coverFlowTransition)
                        }
                    }
                    // Cover Flow is pushed over ordinary pages as it comes and goes, as the pages below are.
                    .animation(reduceMotion ? AppAnimation.standard : AppAnimation.PageSlide.animation,
                               value: PhoneCoverFlow.Page(tab: selectedTab, path: path.wrappedValue) != nil)
                }
                .overlay {
                    if isPhoneLandscape {
                        // Above Cover Flow, so the bar and the back button stay put while it is
                        // pushed in and out; while a row is up they act through it.
                        ZStack {
                            Color.clear
                            // Like the portrait tab bar, the tab stays marked on pages pushed below it.
                            LandscapeChromeBar(current: coverFlowShortcut(path: binding(for: selectedTab).wrappedValue) ?? .tab(selectedTab),
                                               transitionNamespace: nowPlayingTransition,
                                               onSelect: selectLandscapeShortcut,
                                               onCollapsedHomeTap: { if selectedTab == .home { handleReselect(.home) } })
                                .frame(maxHeight: .infinity, alignment: .bottom)
                            landscapeBackButton
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                        .ignoresSafeArea()
                    }
                }
                .overlay {
                    if settings.showMainWindowAmbientBackground {
                        MainWindowAmbientBackground(
                            colors: artworkStore.colors,
                            intensity: settings.mainWindowAmbientBackgroundIntensity
                        )
                        .ignoresSafeArea()
                    }
                }
        }
    }

    private func nowPlayingPresentation(
        isPresented: Binding<Bool>,
        showsDismissIndicator: Bool = true
    ) -> some View {
        IOSNowPlayingPresentation(
            isPresented: isPresented,
            showsDismissIndicator: showsDismissIndicator,
            deferDismissCompletion: { pendingPlayerDestination = $0 }
        ) {
            NowPlayingView(onOpenDestination: openPlayerDestination, backgroundColorScheme: resolvedColorScheme)
                .environmentObject(player)
                .environmentObject(account)
                .environmentObject(settings)
        }
        .modifier(NowPlayingLoginPresenter())
        // The cover sits above the root overlay, so it shows toasts itself.
        .modifier(ToastOverlay())
    }

    @ViewBuilder
    private var tabInterface: some View {
        Group {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                iOS26TabInterface
            } else {
                customTabInterface
            }
            #else
            customTabInterface
            #endif
        }
        .overlay(alignment: .bottom) {
            if usesSafariBottomBar {
                SafariBottomBar(
                    selection: selectedTab,
                    transitionNamespace: nowPlayingTransition,
                    onSelect: { tabSelection.wrappedValue = $0 },
                    onReselect: handleReselect
                )
                .zIndex(5)
            } else if !isPhoneLandscape {
                ChromeCollapseGate { state in
                    if state.isCollapsed {
                        CollapsedChromeBar(transitionNamespace: nowPlayingTransition,
                                               onHomeTap: { if selectedTab == .home { handleReselect(.home) } })
                            .zIndex(5)
                    }
                }
            }
        }
        .environment(\.topCapsuleActive, usesFloatingTopCapsule)
        // No top safe-area band for the capsule: a reserved empty strip
        // left only flat background under the glass, so it read as a solid
        // pill with no refraction. Root pages reserve their own header
        // room instead （探索 search row shifts down, tab titles keep their
        // space), and scrolled content passes under the capsule.
        .overlay(alignment: .top) {
            if usesFloatingTopCapsule && binding(for: selectedTab).wrappedValue.isEmpty {
                FloatingTopCapsule(
                    selection: selectedTab,
                    onSelect: { tabSelection.wrappedValue = $0 },
                    onReselect: handleReselect
                )
                // No top padding: the capsule sits in the navigation
                // bar row itself, vertically centred with the
                // toolbar settings button beside it (user direction:
                // move up, same size and position as the gear). The
                // root pages' header reserves below are unchanged,
                // so 探索 search row neither moves nor is covered.
                .zIndex(6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15)
                                : .spring(response: 0.34, dampingFraction: 0.82),
                   value: usesFloatingTopCapsule)
        .modifier(MiniPlayerAccessoryModifier(
            transitionNamespace: nowPlayingTransition,
            // The Safari capsule carries the player itself.
            isEnabled: !isPhoneLandscape && !usesSafariBottomBar,
            chromeCollapse: chromeCollapse
        ))
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var iOS26TabInterface: some View {
        iOS26TabView
            .tabBarMinimizeBehavior(.never)
            // Turned, the tab bar gives way to `LandscapeChromeBar`. Neither is done with
            // modifiers on the tabs themselves (`.toolbar(_:for: .tabBar)`,
            // `.safeAreaInset`): with those in place the bar's bottom accessory stopped
            // being found as the Now Playing zoom source, so the player grew out of, and
            // shrank back into, the middle of the screen.
            .contentMargins(.bottom, isPhoneLandscape ? LandscapeChromeBar.height : 0)
            .background(ChromeCollapseGate { state in
                NativeTabBarVisibility(hidesBar: isPhoneLandscape || usesSafariBottomBar
                                       || state.isCollapsed,
                                       onReselect: handleNativeReselect)
            })
    }

    @available(iOS 26.0, *)
    private var iOS26TabView: some View {
        TabView(selection: $nativeTab) {
            Tab("推荐", systemImage: "house", value: .home) {
                tabStack(.home) { HomeView() }
            }
            // A regular tab: the search field lives in the page, not the bar,
            // and the 精选 playlist shelves sit under it.
            Tab("探索", systemImage: "safari", value: .search) {
                tabStack(.search) { SearchView(query: "").id(account.sessionRevision) }
            }
            Tab(value: .library) {
                tabStack(.library) { LibraryView(showLogin: $showLogin) }
            } label: {
                Label {
                    Text("音乐库")
                } icon: {
                    Image(uiImage: LibraryStackIcon.tabBarImage)
                }
            }
        }
        // A tap on the bar goes through `tabSelection`, so it still pushes the pages;
        // changes made from code (the landscape bar, Cover Flow) are mirrored back.
        .onChange(of: nativeTab) { tab in
            if tab != selectedTab { tabSelection.wrappedValue = tab }
        }
        .onChange(of: selectedTab) { tab in
            // No implicit TabView cross-fade: NativeTabPush's
            // CATransition is the single driver. Both together
            // double-rendered the two pages （切换双影/叠字）.
            if nativeTab != tab {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { nativeTab = tab }
            }
        }
    }
    #endif

    private var customTabInterface: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { proxy in
                // Far enough that a page pushed aside shows nothing, safe areas included.
                let width = proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
                ZStack {
                    page(.home, width: width) { tabStack(.home) { HomeView() } }
                    page(.search, width: width) { tabStack(.search) { SearchView(query: "").id(account.sessionRevision) } }
                    page(.library, width: width) { tabStack(.library) { LibraryView(showLogin: $showLogin) } }
                }
            }
            // Changes made under Cover Flow's own row push follow at once.
            .onChange(of: selectedTab) { pagerTab = $0 }

            if !isPhoneLandscape && !usesSafariBottomBar {
                ChromeCollapseGate { state in
                    if !state.isCollapsed {
                        GlassTabBar(items: IOSTab.barItems, selection: tabSelection, onReselect: handleReselect)
                            .frame(height: Theme.Layout.FloatingChrome.tabBarHeight)
                            .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
                            .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin)
                            .transition(.chromeTabBarMorph)
                    }
                }
            }
        }
    }

    /// With the title bar hidden in landscape, pages below the root still need a way back.
    @ViewBuilder
    private var landscapeBackButton: some View {
        let path = binding(for: selectedTab)
        if !path.wrappedValue.isEmpty {
            Button {
                if isCoverFlowUp, let back = CoverFlowControls.shared.back { return back() }
                slide(forward: false) { _ = path.wrappedValue.popLast() }
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")
            .padding(.leading, LandscapeChromeBar.sideInset)
            .padding(.top, 6)
        }
    }

    private func coverFlowShortcut(path: [Destination]) -> LandscapeShortcut? {
        guard let last = path.last else { return .tab(selectedTab) }
        guard selectedTab == .library, path.count == 1 else { return nil }
        let shortcut = LandscapeShortcut.library(last)
        return LandscapeShortcut.trailing.contains(shortcut) ? shortcut : nil
    }

    /// A Cover Flow row is up: it handles the bar's buttons itself.
    private var isCoverFlowUp: Bool {
        isPhoneLandscape && PhoneCoverFlow.Page(tab: selectedTab, path: binding(for: selectedTab).wrappedValue) != nil
    }

    private func selectLandscapeShortcut(_ shortcut: LandscapeShortcut) {
        if isCoverFlowUp, let select = CoverFlowControls.shared.select { return select(shortcut) }
        openShortcut(shortcut)
    }

    /// The landscape bar's buttons, pushing the next page in from the side the
    /// buttons' order points to. Between two Cover Flow rows the row pushes itself
    /// (`PhoneCoverFlow.select`).
    private func openShortcut(_ shortcut: LandscapeShortcut) {
        let order = LandscapeShortcut.leading + LandscapeShortcut.trailing
        let from = coverFlowShortcut(path: binding(for: selectedTab).wrappedValue).flatMap { order.firstIndex(of: $0) } ?? 0
        slide(forward: (order.firstIndex(of: shortcut) ?? 0) >= from) { applyShortcut(shortcut) }
    }

    /// The Cover Flow row a shortcut would lead to, as `applyShortcut` leaves the paths.
    private func coverFlowPage(after shortcut: LandscapeShortcut) -> PhoneCoverFlow.Page? {
        switch shortcut {
        case .tab(let tab):
            let poppedToRoot = tab == .library || tab == selectedTab
            return PhoneCoverFlow.Page(tab: tab, path: poppedToRoot ? [] : binding(for: tab).wrappedValue)
        case .library(let destination):
            return PhoneCoverFlow.Page(tab: .library, path: [destination])
        }
    }

    // MARK: - Pushing pages

    /// The tab bars select through here, so every switch pushes left or right.
    private var tabSelection: Binding<IOSTab> {
        Binding(get: { selectedTab }, set: { tab in
            guard tab != selectedTab else { return }
            // Native tab taps have already swapped the pages by now; the push still runs.
            slide(forward: Self.order(of: tab) > Self.order(of: selectedTab), tapped: true) { selectedTab = tab }
        })
    }

    private static func order(of tab: IOSTab) -> Int {
        IOSTab.barItems.firstIndex { $0.tab == tab } ?? 0
    }

    /// Landscape Cover Flow comes in from the side the next page does, and leaves towards
    /// the other. The bar above it stays put.
    private var coverFlowTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        // Coming in, and going back to an ordinary page, Cover Flow pushes its own picture
        // with Core Animation (`PhoneCoverFlow.enter`, `PhoneCoverFlow.exit`).
        return .asymmetric(
            insertion: .identity,
            removal: .modifier(active: CoverFlowPush(phase: 1, leaving: true), identity: CoverFlowPush(phase: 0, leaving: true)))
    }

    /// Makes a change of page as a push from one side: tabs, landscape shortcuts and
    /// Cover Flow coming or going all move the same way, with the same timing.
    /// `tapped`: the native tab bar chose the tab itself, before this runs.
    private func slide(forward: Bool, tapped: Bool = false, _ change: @escaping () -> Void) {
        PageSlideDirection.forward = forward
        PageSlideDirection.leavingForward = forward
        let from = selectedTab
        leavingTab = from
        // A tab chosen from code (the landscape bar): the native tab view would fade the
        // pages over each other, so the shown page is covered with its own picture first.
        var prepared: NativeTabPush.Prepared?
        if #available(iOS 26.0, *), !reduceMotion, !tapped { prepared = NativeTabPush.prepare() }
        let coverFlowBefore = isCoverFlowUp
        change()
        guard selectedTab != from else {
            prepared?.cancel()
            leavingTab = nil
            return settle()
        }
        if #available(iOS 26.0, *), !reduceMotion {
            let tabForward = Self.order(of: selectedTab) > Self.order(of: from)
            // A page under Cover Flow is never shown in landscape: not the one it covered,
            // nor the one it is coming in over, which the tab view swaps in some frames
            // before Cover Flow's own push catches up.
            if let prepared {
                prepared.run(forward: tabForward, tab: Self.order(of: selectedTab),
                             hidesOld: coverFlowBefore, hidesNew: isCoverFlowUp)
            } else { NativeTabPush.push(forward: tabForward) }
        }
        withAnimation(reduceMotion ? nil : AppAnimation.PageSlide.animation) { pagerTab = selectedTab }
        settle()

        func settle() {
            slideCount += 1
            let count = slideCount
            // Well after the push has ended, so nothing still moving reads the reset.
            DispatchQueue.main.asyncAfter(deadline: .now() + AppAnimation.PageSlide.duration + 0.3) {
                guard count == slideCount else { return }
                leavingTab = nil
                PageSlideDirection.forward = true
            }
        }
    }

    private func applyShortcut(_ shortcut: LandscapeShortcut) {
        switch shortcut {
        case .tab(let tab):
            if selectedTab == tab {
                // Re-tap: pop, scroll to top, or refresh at the top.
                handleReselect(tab)
            } else if tab == .library {
                popToRoot(tab)
            }
            selectedTab = tab
        case .library(let destination):
            if destination == .cloud && !account.hasAuthCookie {
                showLogin = true
                return
            }
            selectedTab = .library
            libraryPath = [destination]
        }
    }

    private func popToRoot(_ tab: IOSTab) {
        binding(for: tab).wrappedValue = []
    }

    /// Bottom-bar re-tap on the current tab: pop a pushed page to the
    /// root, else scroll the root to the top, or refresh it when already
    /// there （推荐 / 音乐库； 探索 only scrolls).
    private func handleReselect(_ tab: IOSTab) {
        TabRootScrollRegistry.shared.handleReselect(
            tab: tab, pathIsEmpty: binding(for: tab).wrappedValue.isEmpty
        ) { popToRoot(tab) }
    }

    /// The iOS 26 native bar reports no re-tap to SwiftUI, so a passive
    /// tap recognizer on the `UITabBar` forwards it (see
    /// `NativeTabBarVisibility`). A pushed page is left to the system's
    /// own pop; only at the root do we scroll to the top / refresh,
    /// judged from the state at the moment of the tap.
    private func handleNativeReselect(_ tab: IOSTab) {
        guard binding(for: tab).wrappedValue.isEmpty else { return }
        handleReselect(tab)
    }

    private func openDestination(_ destination: Destination) {
        player.showNowPlaying = false
        if UIDevice.current.userInterfaceIdiom == .pad {
            iPadPath.appendIfNotCurrent(destination)
            return
        }

        let path = binding(for: selectedTab)
        var destinations = path.wrappedValue
        destinations.appendIfNotCurrent(destination)
        path.wrappedValue = destinations
    }

    @ViewBuilder
    private func tabStack<Content: View>(
        _ tab: IOSTab,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        NavigationStack(path: binding(for: tab)) {
            content()
                .appDestinations()
        }
        .environment(\.frostedBackdropTab, tab)
        // The title bar goes too; `landscapeBackButton` stands in for its back button.
        .environment(\.phoneLandscapeChrome, isPhoneLandscape)
    }

    /// Every tab stays mounted. The shown one sits in place and the others wait off to
    /// the side their bar item lies on, so a switch pushes one out as the next comes in.
    @ViewBuilder
    private func page<Content: View>(
        _ tab: IOSTab,
        width: CGFloat,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        let isShown = pagerTab == tab
        let side: CGFloat = Self.order(of: tab) < Self.order(of: pagerTab) ? -1 : 1
        content()
            // Pages keep their last rows clear of the landscape bar.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isPhoneLandscape { Color.clear.frame(height: LandscapeChromeBar.height) }
            }
            .offset(x: isShown ? 0 : side * width)
            // A tab passing behind the two in motion stays out of sight.
            .opacity(isShown || leavingTab == tab ? 1 : 0)
            .allowsHitTesting(selectedTab == tab)
            .zIndex(isShown ? 1 : 0)
    }

    private func binding(for tab: IOSTab) -> Binding<[Destination]> {
        let base: Binding<[Destination]> = switch tab {
        case .home: $homePath
        case .search: $searchPath
        case .library: $libraryPath
        }
        // iOS keeps the system slide for every page, detail pages included;
        // the in-place fade is macOS-only (see DetailNavigationFade). The
        // binding still captures the page being left before the push, so
        // the pushed page's frosted backdrop can blur it (after the push
        // that page is no longer rendered underneath).
        return Binding(
            get: { base.wrappedValue },
            set: { newValue in
                FrostedBackdropStore.shared.pathWillChange(tab: tab,
                                                          from: base.wrappedValue,
                                                          to: newValue)
                base.wrappedValue = newValue
            }
        )
    }
}

/// The native tab view (iOS 26) swaps its pages with no motion. A system push
/// transition on the view holding the pages slides the next one in over the same
/// time and curve as everything else, while the floating tab bar stays put.
/// Used on iOS 26, where the native tab view holds the pages.
@MainActor
enum NativeTabPush {
    /// A tab tapped in the native bar: the swap is still to be drawn, and a system push
    /// transition on the page container animates it.
    static func push(forward: Bool) {
        guard let container = pageContainer() else { return }
        let transition = CATransition()
        transition.type = .push
        transition.subtype = forward ? .fromRight : .fromLeft
        transition.duration = AppAnimation.PageSlide.duration
        transition.timingFunction = AppAnimation.PageSlide.timing
        container.layer.add(transition, forKey: "coda.tabPush")
    }

    /// A tab chosen from code. The native tab view fades the two pages over each other,
    /// which no push on top can hide, so this one is done by hand: the shown page's
    /// picture covers the swap and moves out, the container brings the next page in,
    /// and the tab view's own fade is dropped.
    @MainActor
    final class Prepared {
        private let controller: UITabBarController
        private let container: UIView
        private let picture: UIView?

        init(controller: UITabBarController, container: UIView, picture: UIView?) {
            self.controller = controller
            self.container = container
            self.picture = picture
        }

        func cancel() { picture?.removeFromSuperview() }

        /// The tab view puts the next page in place only once SwiftUI has built it, some
        /// frames later. The picture keeps the old page up until then; the push starts
        /// with the swap, together with Cover Flow, which comes in the same update.
        func run(forward: Bool, tab index: Int, hidesOld: Bool, hidesNew: Bool) {
            if hidesOld { picture?.isHidden = true }
            var waited = 0
            func check() {
                let shown = controller.selectedIndex == index
                    && controller.selectedViewController?.viewIfLoaded?.isDescendant(of: container) == true
                if shown || waited > 60 { return start(forward: forward, hidesNew: hidesNew) }
                waited += 1
                DispatchQueue.main.async(execute: check)
            }
            check()
        }

        private func start(forward: Bool, hidesNew: Bool) {
            let width = container.bounds.width
            let side: CGFloat = forward ? 1 : -1
            let duration = AppAnimation.PageSlide.duration
            CATransaction.begin()
            if hidesNew {
                let hide = CABasicAnimation(keyPath: "opacity")
                hide.fromValue = 0
                hide.toValue = 0
                // Until Cover Flow, a little behind, has covered it.
                hide.duration = duration + 0.3
                container.layer.add(hide, forKey: "coda.tabHide")
            }
            CATransaction.setCompletionBlock { [picture] in picture?.removeFromSuperview() }
            let incoming = CABasicAnimation(keyPath: "transform.translation.x")
            incoming.fromValue = side * width
            incoming.toValue = 0
            incoming.isAdditive = true
            incoming.duration = duration
            incoming.timingFunction = AppAnimation.PageSlide.timing
            container.layer.add(incoming, forKey: "coda.tabPush")
            NativeTabPush.dropFades(in: container, depth: 4)
            if let picture {
                let outgoing = CABasicAnimation(keyPath: "transform.translation.x")
                outgoing.fromValue = 0
                outgoing.toValue = -side * width
                outgoing.duration = duration
                outgoing.timingFunction = AppAnimation.PageSlide.timing
                outgoing.fillMode = .forwards
                outgoing.isRemovedOnCompletion = false
                picture.layer.add(outgoing, forKey: "coda.tabPush")
            }
            CATransaction.commit()
            // The tab view starts its fade as SwiftUI hands it the selection, in this pass
            // or the next; drop it in both.
            let container = container
            DispatchQueue.main.async {
                NativeTabPush.dropFades(in: container, depth: 4)
                DispatchQueue.main.async { NativeTabPush.dropFades(in: container, depth: 4) }
            }
        }
    }

    static func prepare() -> Prepared? {
        guard let (controller, container) = pages(), let host = container.superview else { return nil }
        let picture = container.snapshotView(afterScreenUpdates: false)
        if let picture {
            picture.frame = container.frame
            picture.isUserInteractionEnabled = false
            host.insertSubview(picture, aboveSubview: container)
        }
        return Prepared(controller: controller, container: container, picture: picture)
    }

    /// Removes cross-fades only: opacity animations and transitions, not the page's own motion.
    fileprivate static func dropFades(in view: UIView, depth: Int) {
        let layer = view.layer
        for key in layer.animationKeys() ?? [] where !key.hasPrefix("coda.") {
            guard let animation = layer.animation(forKey: key) else { continue }
            if animation is CATransition || (animation as? CAPropertyAnimation)?.keyPath == "opacity" {
                layer.removeAnimation(forKey: key)
            }
        }
        guard depth > 0 else { return }
        for subview in view.subviews { dropFades(in: subview, depth: depth - 1) }
    }

    /// The tab bar controller's child holding the pages (`UITransitionView`), beside the
    /// tab bar's own. Found by layout, not by the shown page: by the time the selection
    /// reaches SwiftUI the next page is chosen but not yet added, and the swap is still
    /// to be drawn, which is what the push animates.
    private static func pageContainer() -> UIView? { pages()?.container }

    private static func pages() -> (controller: UITabBarController, container: UIView)? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter(\.isKeyWindow)
        for window in windows {
            guard let controller = tabBarController(in: window.rootViewController) else { continue }
            let container = controller.view.subviews.first { view in
                !view.isHidden && view.bounds.size == controller.view.bounds.size
                    && !controller.tabBar.isDescendant(of: view)
            }
            return container.map { (controller, $0) }
        }
        return nil
    }

    private static func tabBarController(in controller: UIViewController?) -> UITabBarController? {
        guard let controller else { return nil }
        if let tabs = controller as? UITabBarController { return tabs }
        for child in controller.children {
            if let tabs = tabBarController(in: child) { return tabs }
        }
        return nil
    }
}

/// Holds off auto-lock while `enabled`. Reapplied on activation so nothing
/// that touched the app-wide flag in between can leave it out of step.
/// Applies a modifier that depends on whether the player is shown, observing
/// the flag here rather than in `IOSMainWindow.body` (see its `player`).
private struct PlayerChromeGate<Gated: ViewModifier>: ViewModifier {
    @ObservedObject private var chrome = PlayerChromeState.shared
    let gated: (_ showsNowPlaying: Bool) -> Gated

    func body(content: Content) -> some View {
        content.modifier(gated(chrome.showNowPlaying))
    }
}

/// The player's cover, bound to `PlayerChromeState` here so presenting and
/// dismissing it re-renders only this modifier, not the window.
private struct PlayerChromeCover<Cover: View>: ViewModifier {
    enum Style { case fullScreen, overFullScreen }

    @ObservedObject private var chrome = PlayerChromeState.shared
    let style: Style
    let onDismiss: () -> Void
    @ViewBuilder let cover: (_ isPresented: Binding<Bool>) -> Cover

    @ViewBuilder
    func body(content: Content) -> some View {
        switch style {
        case .fullScreen:
            content.fullScreenCover(isPresented: $chrome.showNowPlaying, onDismiss: onDismiss) {
                cover($chrome.showNowPlaying)
            }
        case .overFullScreen:
            content.background(
                OverFullScreenCover(isPresented: $chrome.showNowPlaying, onDismiss: onDismiss) {
                    cover($chrome.showNowPlaying)
                }
            )
        }
    }
}

/// Toasts and the hand-off banner over the window, hidden while the player is up.
private struct PlayerChromeTopOverlay: ViewModifier {
    @ObservedObject private var chrome = PlayerChromeState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var toasts: ToastCenter

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if !chrome.showNowPlaying, let toast = toasts.current {
                        ToastView(toast: toast)
                            .frame(maxWidth: 460)
                            .padding(.horizontal, 16)
                            .transition(ToastView.transition(reduceMotion: reduceMotion))
                    }
                    if !chrome.hasCurrentTrack {
                        PlaybackHandoffBanner()
                    }
                }
                .padding(.top, 8)
            }
            .animation(.spring(duration: 0.35), value: chrome.hasCurrentTrack)
    }
}

private struct ScreenAwake: ViewModifier {
    let enabled: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear { apply(enabled) }
            .onDisappear { apply(false) }
            .onChange(of: enabled) { apply($0) }
            .onChange(of: scenePhase) { phase in
                if phase == .active { apply(enabled) }
            }
    }

    private func apply(_ awake: Bool) {
        UIApplication.shared.isIdleTimerDisabled = awake
    }
}

private enum NowPlayingTransitionID {
    static let surface = "now-playing-surface"
}

/// Login requested from the player must be presented by the player itself:
/// the main window is already presenting its full-screen cover on iOS 18+.
/// Keeping this state here also makes cancellation return to the same player.
private struct NowPlayingLoginPresenter: ViewModifier {
    @State private var showLogin = false
    @State private var loginRouter = ActionRouter()

    func body(content: Content) -> some View {
        content
            .environment(\.openLogin, loginRouter.action { showLogin = true })
            .loginSheet(isPresented: $showLogin)
    }
}

// MARK: - Mini player bar for iOS

#if compiler(>=6.2)
/// Shows or hides the system tab bar through its `UITabBarController`, from outside the
/// `TabView`, so the tabs carry no `.toolbar(_:for: .tabBar)` (see `iOS26TabInterface`).
/// Also keeps the mini player's glass in step with the bar's (`TabAccessoryGlassSync`).
@available(iOS 26.0, *)
private struct NativeTabBarVisibility: UIViewRepresentable {
    let hidesBar: Bool
    var onReselect: ((IOSTab) -> Void)? = nil

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.hidesBar = hidesBar
        probe.onReselect = onReselect
        probe.apply()
    }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var hidesBar = false
        var onReselect: ((IOSTab) -> Void)?
        private let glassSync = TabAccessoryGlassSync()
        private weak var observedTabBar: UITabBar?
        private weak var tabs: UITabBarController?
        private lazy var reselectTap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tabBarTapped(_:)))
            // Passive: the system's own tab handling (switch, pop to
            // root, scroll to top) must proceed exactly as before.
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            return tap
        }()

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// A tap on the already-selected item is a re-tap; SwiftUI's
        /// `TabView` selection binding never fires for it, so forward it
        /// for the scroll-to-top / refresh behavior.
        @objc private func tabBarTapped(_ tap: UITapGestureRecognizer) {
            guard let tabs, let tabBar = observedTabBar, !tabs.isTabBarHidden else { return }
            let controls = tabBar.subviews
                .filter { $0 is UIControl && !$0.isHidden }
                .sorted { $0.frame.minX < $1.frame.minX }
            guard controls.count == 3 else { return }
            let x = tap.location(in: tabBar).x
            let index = controls.firstIndex { $0.frame.contains(CGPoint(x: x, y: $0.frame.midY)) }
                ?? controls.indices.min {
                    abs(controls[$0].frame.midX - x) < abs(controls[$1].frame.midX - x)
                }
            guard let index, index == tabs.selectedIndex else { return }
            let tab: IOSTab = switch index {
            case 0: .home
            case 1: .search
            default: .library
            }
            onReselect?(tab)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        func apply() {
            guard window != nil else { return glassSync.stop() }
            // At launch this view arrives before the tab bar controller does, so the
            // sync keeps looking for it by itself; launched turned, the bar hides once found.
            glassSync.start { [weak self] in self?.updatedTabBarController() }
            updatedTabBarController()
        }

        @discardableResult
        private func updatedTabBarController() -> UITabBarController? {
            guard let tabs = window?.rootViewController.flatMap(Self.tabBarController) else { return nil }
            // Animated: on collapse the native bar sinks/fades under the
            // morphing collapsed row (and rises back on expand) instead
            // of hard-cutting. Re-assertions only fire when the state
            // actually differs, so the 0.4s sync never replays it.
            if tabs.isTabBarHidden != hidesBar { tabs.setTabBarHidden(hidesBar, animated: true) }
            self.tabs = tabs
            if observedTabBar !== tabs.tabBar {
                observedTabBar?.removeGestureRecognizer(reselectTap)
                observedTabBar = tabs.tabBar
                tabs.tabBar.addGestureRecognizer(reselectTap)
            }
            return tabs
        }

        private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let tabs = tabBarController(in: child) { return tabs }
            }
            return nil
        }
    }
}

/// The color of the tab bar's own (unselected) titles right now: black, or white
/// while the bar sits over something dark. The mini player above it uses the same.
@MainActor
private final class TabBarInk: ObservableObject {
    static let shared = TabBarInk()
    /// Nil until the bar's titles have been found.
    @Published fileprivate(set) var isLight: Bool?

    var color: Color? { isLight.map { $0 ? .white : .black } }
}

/// Over dark content iOS gives the container holding both the tab bar and the
/// accessory a dark style. The bar keeps its own titles out of that until its glass
/// really is dark; the accessory has no such exception, so its content turned white
/// beside black titles. This copies the bar's title color to `TabBarInk` for the mini
/// player's content, and gives the accessory's glass the matching style.
@available(iOS 26.0, *)
@MainActor
private final class TabAccessoryGlassSync {
    private weak var tabs: UITabBarController?
    private var locate: (() -> UITabBarController?)?
    private weak var label: UILabel?
    private var registration: (any UITraitChangeRegistration)?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func start(locating locate: @escaping () -> UITabBarController?) {
        self.locate = locate
        if observers.isEmpty {
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stop() }
                },
                center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.resume() }
                },
            ]
        }
        resume()
    }

    deinit {
        timer?.invalidate()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// Trait changes report a switch at once. The bar also rebuilds its titles,
    /// which ends that registration silently, so a slow check finds the new ones.
    private func resume() {
        guard locate != nil else { return }
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.refresh() }
        }
        timer.tolerance = 0.1
        // Common modes: the bar switches while the page is being scrolled.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        // Re-locate every pass: the locate closure also re-asserts the
        // tab bar's hidden state, which UIKit can undo on its own while
        // scrolling (collapse would otherwise leave the native bar up
        // over the collapsed chrome row).
        tabs = locate?() ?? tabs
        // Off screen (turned, or under a full-screen player) the last color stands.
        guard let tabs, !tabs.isTabBarHidden, tabs.tabBar.window != nil else { return }
        if label.map({ !Self.isPlainTitle($0) }) ?? true {
            guard let found = Self.plainTitle(in: tabs.tabBar) else { return }
            if let label, let registration { label.unregisterForTraitChanges(registration) }
            label = found
            registration = found.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_: UILabel, _) in
                self?.refresh()
            }
        }
        guard let label, let white = Self.gray(of: label) else { return }
        let isLight = white > 0.5
        let ink = TabBarInk.shared
        if ink.isLight != isLight {
            #if DEBUG
            RunLog.info(.app, "[玻璃] 标签栏文字灰度 \(white)，样式 \(label.traitCollection.userInterfaceStyle.rawValue)，播放条文字改为\(isLight ? "白" : "黑")，播放条玻璃\(accessoryGlass.map { String(describing: type(of: $0)) } ?? "未找到")")
            #endif
            withAnimation(.easeInOut(duration: 0.25)) { ink.isLight = isLight }
        }
        let style: UIUserInterfaceStyle = isLight ? .dark : .light
        if let glass = accessoryGlass, glass.overrideUserInterfaceStyle != style {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                glass.overrideUserInterfaceStyle = style
            }
        }
    }

    /// The accessory's outermost own view, which its glass sits in: the last one
    /// on the way up that does not hold the tab bar as well.
    private var accessoryGlass: UIView? {
        guard let tabs, let content = tabs.bottomAccessory?.contentView, content.window != nil else { return nil }
        var view = content
        while let parent = view.superview, parent !== tabs.view, !tabs.tabBar.isDescendant(of: parent) {
            view = parent
        }
        // Reached the window without meeting the tab bar: not a hierarchy we know.
        return view is UIWindow ? nil : view
    }

    private static func plainTitle(in view: UIView) -> UILabel? {
        for child in view.subviews where !child.isHidden {
            if let label = child as? UILabel, isPlainTitle(label) { return label }
            if let label = plainTitle(in: child) { return label }
        }
        return nil
    }

    private static func isPlainTitle(_ label: UILabel) -> Bool {
        label.window != nil && !label.isHidden && label.text?.isEmpty == false && gray(of: label) != nil
    }

    /// How light the title is drawn, or nil for the selected one in the accent color.
    private static func gray(of label: UILabel) -> CGFloat? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard let color = label.textColor?.resolvedColor(with: label.traitCollection),
              color.getRed(&red, green: &green, blue: &blue, alpha: &alpha),
              max(red, green, blue) - min(red, green, blue) < 0.12 else { return nil }
        return (red + green + blue) / 3
    }
}

#endif

/// Docks the mini player above the tab bar on every release: the same bar and, from
/// iOS 18 on, the same system zoom into the player. iOS 26 holds it as the tab bar's own
/// accessory and gives it Liquid Glass; before that the app places it over `GlassTabBar`,
/// on the system material.
private struct MiniPlayerAccessoryModifier: ViewModifier {
    let transitionNamespace: Namespace.ID
    /// Off while the phone is turned: `LandscapeChromeBar` carries the mini player.
    let isEnabled: Bool
    /// While collapsed, `CollapsedChromeBar` carries the mini player instead.
    @ObservedObject var chromeCollapse: IOSChromeCollapseState
    private var effectiveEnabled: Bool { isEnabled && !chromeCollapse.isCollapsed }

    /// Always attached so the TabView keeps its identity: adding the
    /// accessory later would rebuild every tab on first playback.
    ///
    /// Nothing here may change when the player opens or closes: a different
    /// accessory value makes SwiftUI hand UIKit a fresh, still empty accessory
    /// view in that update, and the zoom, finding no source in it, grows out
    /// of the middle of the screen. The same happens when any tab's root view
    /// differs on each body pass (see `SettingsDestinationRouting` in LibraryView.swift).
    ///
    /// As in MeloX, a turned phone has no accessory content at all on iOS 26.0,
    /// which has no `isEnabled:`; otherwise its zoom source would share its ID
    /// with `LandscapeChromeBar`'s while out of sight.
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: effectiveEnabled) { accessory }
        } else if #available(iOS 26.0, *) {
            content.tabViewBottomAccessory {
                if effectiveEnabled { accessory }
            }
        } else {
            docked(content)
        }
        #else
        docked(content)
        #endif
    }

    private func docked(_ content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if effectiveEnabled {
                IOSMiniPlayerBar(presentation: .legacyOverlay, transitionNamespace: transitionNamespace)
                    .frame(height: Theme.Layout.FloatingChrome.miniPlayerHeight)
                    .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
                    .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin
                        + Theme.Layout.FloatingChrome.tabBarHeight + Theme.Layout.FloatingChrome.barSpacing)
                    .transition(.chromePlayerSink)
            }
        }
    }

    /// No `colorScheme` override: the content takes the tab bar's title color, which
    /// Liquid Glass switches to stay legible over what scrolls beneath (white over
    /// a dark artist hero, black otherwise); see `TabAccessoryGlassSync`.
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var accessory: some View {
        IOSMiniPlayerAccessory(transitionNamespace: transitionNamespace)
    }
    #endif
}

#if compiler(>=6.2)
@available(iOS 26.0, *)
private struct IOSMiniPlayerAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let transitionNamespace: Namespace.ID
    @ObservedObject private var ink = TabBarInk.shared

    var body: some View {
        IOSMiniPlayerBar(presentation: presentation, ink: ink.color)
            .nowPlayingTransitionSource(in: transitionNamespace)
    }

    private var presentation: IOSMiniPlayerBar.Presentation {
        let placementIsInline = placement.map { $0 == .inline }
        return NowPlayingPresentationMetrics.shouldUseInlineMiniPlayerLayout(
            placementIsInline: placementIsInline
        ) ? .inlineAccessory : .bottomAccessory
    }
}
#endif

extension View {
    @ViewBuilder
    func nowPlayingTransitionSource(in namespace: Namespace.ID?) -> some View {
        if #available(iOS 26.0, *), let namespace {
            // Unclipped: a clip applies at rest too and would cut off the bar's shadow,
            // leaving Liquid Glass without an edge over a white page. The
            // reporter keeps the capsule's frame for the pull-down shrink,
            // which anchors on it while the capsule itself stays fixed.
            // No matchedTransitionSource: CoverZoomMotion is the
            // single driver, and the system snapshot it registered
            // double-rendered over the custom transition （播放页双影）.
            modifier(NowPlayingZoomSourceReporter(cornerRadius: Theme.Layout.iPadChromeCornerRadius))
        } else if #available(iOS 18.0, *), let namespace {
            // Without its shape the player lands square behind the material.
            // Every player bar is 52pt tall or has this corner radius.
            modifier(NowPlayingZoomSourceReporter(cornerRadius: Theme.Layout.iPadChromeCornerRadius))
        } else {
            // Pre-18 the cover zooms out of the mini player by hand (see
            // CoverZoomMotion), so it needs the mini player's frame.
            modifier(NowPlayingZoomSourceReporter(cornerRadius: Theme.Layout.iPadChromeCornerRadius))
        }
    }
}

#endif
