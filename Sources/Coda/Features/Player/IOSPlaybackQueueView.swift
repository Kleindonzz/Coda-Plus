import SwiftUI

/// The iPad queue shares the player's backdrop and replaces its lyric column.
/// There is no navigation container, sheet chrome, or separate background.
///
/// One continuous list: the full playback history (every playlist played
/// on this device, oldest at the top) sits above the current song and the
/// upcoming songs below it. The list opens scrolled to the current song,
/// so the history is revealed by scrolling back up and the upcoming songs
/// are what is seen first. Tapping a history song plays it directly,
/// switching to the playlist it was played from.
struct IOSInlinePlaybackQueueView: View {
    var onOpenDestination: (Destination) -> Void = { _ in }
    /// Tapping the fixed bottom capsule returns to the artwork page.
    var onTapCapsule: (() -> Void)? = nil
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var history = LocalPlaybackHistory.shared
    @Environment(\.nowPlayingFlushPanelEdges) private var flushPanelEdges
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rows: [InlineQueueItem] = []
    /// The bottom capsule pops up from below when the queue opens, then
    /// stays fixed while the list scrolls underneath it.
    @State private var capsulePresented = false
    /// Distance from this panel to the window's leading/trailing edges.
    /// The list is widened by these amounts so its scroll indicator sits
    /// at the window's trailing edge instead of overlapping the rows,
    /// while row insets grow by the same amounts to keep the row boxes
    /// exactly where they were.
    @State private var edgeGutterLeading: CGFloat = 0
    @State private var edgeGutterTrailing: CGFloat = 0
    /// Custom scroll thumb metrics (the system indicator cannot be
    /// thickened): progress 0...1 and visible height fraction.
    @State private var scrollThumbProgress: CGFloat = 0
    @State private var scrollThumbHeightFraction: CGFloat = 1
    @State private var scrollThumbVisible = false
    @State private var scrollThumbHideTask: Task<Void, Never>? = nil

    /// Scroll anchor for the current-song row.
    private static let currentRowID = "inlineQueueCurrent"
    /// How much history is listed above the current song.
    private static let historyLimit = 100

    /// All playback history across playlists, oldest first so the most
    /// recent play sits just above the current song. The current song's
    /// own latest entry is left out — it is the row below the history.
    private var historyItems: [PlaybackHistoryEntry] {
        var entries = history.entries
        if let current = player.currentTrack,
           let index = entries.firstIndex(where: { $0.track.id == current.id }) {
            entries.remove(at: index)
        }
        return Array(entries.prefix(Self.historyLimit).reversed())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.component) {
            HStack(alignment: .center, spacing: Theme.Spacing.small) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("待播清单")
                        .font(Theme.Typography.sectionTitle.weight(.bold))
                    Text(subtitle)
                        .font(Theme.Typography.secondary.weight(.medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, flushPanelEdges ? 0 : Theme.Spacing.small)

            ScrollViewReader { proxy in
                List {
                    if !historyItems.isEmpty {
                        sectionLabel("历史播放")
                        ForEach(historyItems) { entry in
                            queueRow(entry.track, kind: .history(entry))
                                .modifier(queueRowStyle(kind: .history(entry)))
                        }
                    }
                    if let current = player.currentTrack {
                        // The scroll anchor is the label, so the current
                        // row below it is fully clear of the top fade mask.
                        sectionLabel("正在播放")
                            .id(Self.currentRowID)
                        queueRow(current, kind: .current)
                            .modifier(queueRowStyle(kind: .current))
                    }
                    if !rows.isEmpty {
                        sectionLabel("即将播放")
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                        queueRow(item.track, kind: .upcoming(index: index))
                            .modifier(queueRowStyle(kind: .upcoming(index: index)))
                    }
                    .onMove { offsets, destination in
                        if player.moveUpcoming(from: offsets, to: destination, matching: rows.map { $0.track.id }) {
                            rows.move(fromOffsets: offsets, toOffset: destination)
                        } else {
                            reconcile(player.upcomingTracks)
                        }
                    }
                    if rows.isEmpty {
                        Text(player.currentTrack == nil ? "播放队列是空的" : "没有待播歌曲")
                            .font(Theme.Typography.body)
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(maxWidth: .infinity, minHeight: 140)
                            .listRowInsets(EdgeInsets(top: 0, leading: rowLeadingInset,
                                                      bottom: 0, trailing: rowTrailingInset))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    PlaybackHandoffList()
                        .listRowInsets(EdgeInsets(top: 0, leading: rowLeadingInset,
                                                  bottom: 0, trailing: rowTrailingInset))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                #if os(iOS)
                // The probe hides the system indicator once attached and
                // reports geometry for the thicker custom thumb below;
                // if it never attaches, the system indicator stays.
                .background {
                    // gripShift: the native reorder grip ignores
                    // listRowInsets and is pinned to the widened cell's
                    // trailing edge, outside the row box; shifting it
                    // left by the box's trailing inset lands its right
                    // edge one system margin inside the box.
                    QueueScrollProbe(gripShift: rowTrailingInset) { progress, heightFraction in
                        updateScrollThumb(progress: progress,
                                          heightFraction: heightFraction)
                    }
                }
                #endif
                #if os(iOS)
                .environment(\.editMode, .constant(.active))
                #endif
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.025),
                        .init(color: .black, location: 0.91),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .onAppear {
                    reconcile(player.upcomingTracks)
                    scrollToCurrent(proxy, animated: false)
                    Task { await history.load() }
                }
                .onChange(of: player.upcomingTracks) { reconcile($0) }
                .onChange(of: player.currentTrack?.id) { _ in
                    // Keep the current row in view as playback advances,
                    // including when the panel was left open (locked).
                    scrollToCurrent(proxy, animated: true)
                }
            }
            // Widen the list to the window edges so the scroll indicator
            // hugs the trailing edge; row insets absorb the widening.
            .padding(.leading, -edgeGutterLeading)
            .padding(.trailing, -edgeGutterTrailing)
            #if os(iOS)
            // Thicker thumb (6pt vs the system's ~3pt) on the widened
            // frame, so it sits at the window's trailing edge.
            .overlay {
                GeometryReader { geo in
                    let trackHeight = geo.size.height
                    let thumbHeight = max(36, trackHeight * scrollThumbHeightFraction)
                    Capsule()
                        .fill(Color.white.opacity(0.55))
                        .frame(width: 6, height: thumbHeight)
                        .position(x: geo.size.width - 5,
                                  y: thumbHeight / 2
                                    + scrollThumbProgress * max(trackHeight - thumbHeight, 0))
                        .opacity(scrollThumbVisible && scrollThumbHeightFraction < 1 ? 1 : 0)
                        .animation(.easeOut(duration: 0.25), value: scrollThumbVisible)
                }
                .allowsHitTesting(false)
            }
            #endif
        }
        .foregroundStyle(.white)
        .padding(.horizontal, flushPanelEdges ? 0 : Theme.Layout.trackListInset)
        .padding(.top, flushPanelEdges ? 0 : Theme.Spacing.component)
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { updateEdgeGutters(frame: geo.frame(in: .global)) }
                    .onChange(of: geo.frame(in: .global)) { updateEdgeGutters(frame: $0) }
            }
        }
        #if os(iOS)
        // Fixed playback capsule at the queue's bottom bar: it pops up
        // from below as the panel opens and stays put while the list
        // scrolls; the inset keeps the last rows clear of it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if capsulePresented {
                IOSMiniPlayerBar(presentation: .queueCapsule, ink: .white,
                                 onTapOverride: onTapCapsule)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                    .transition(reduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity))
                    .accessibilityIdentifier("queueBottomCapsule")
            }
        }
        .onAppear {
            guard !capsulePresented else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                          : .spring(response: 0.45, dampingFraction: 0.82)) {
                capsulePresented = true
            }
        }
        #endif
        .accessibilityIdentifier("inlinePlaybackQueue")
    }

    /// Row-box insets inside the widened list: the box keeps its
    /// original position, clear of the scroll indicator at the edge.
    private var rowLeadingInset: CGFloat {
        flushPanelEdges ? edgeGutterLeading : Theme.Spacing.small
    }

    private var rowTrailingInset: CGFloat {
        // Keep a minimum gutter so the indicator never overlaps the box
        // even before the edge measurement lands (or on macOS).
        flushPanelEdges ? max(edgeGutterTrailing, Theme.Spacing.control)
                        : Theme.Spacing.small
    }

    private func updateEdgeGutters(frame: CGRect) {
        #if os(iOS)
        guard flushPanelEdges else { return }
        let windowWidth = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.bounds.width ?? UIScreen.main.bounds.width
        let leading = min(max(frame.minX, 0), 96)
        let trailing = min(max(windowWidth - frame.maxX, 0), 96)
        if abs(leading - edgeGutterLeading) > 0.5 { edgeGutterLeading = leading }
        if abs(trailing - edgeGutterTrailing) > 0.5 { edgeGutterTrailing = trailing }
        #endif
    }

    #if os(iOS)
    private func updateScrollThumb(progress: CGFloat, heightFraction: CGFloat) {
        let moved = abs(progress - scrollThumbProgress) > 0.0005
        if moved { scrollThumbProgress = progress }
        if abs(heightFraction - scrollThumbHeightFraction) > 0.0005 {
            scrollThumbHeightFraction = heightFraction
        }
        guard moved, heightFraction < 1 else { return }
        scrollThumbVisible = true
        scrollThumbHideTask?.cancel()
        scrollThumbHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            scrollThumbVisible = false
        }
    }
    #endif

    private var subtitle: String {
        let history = historyItems.count
        let upcoming = player.upcomingTracks.count
        return history > 0 ? "历史 \(history) 首 · 待播 \(upcoming) 首" : "\(upcoming) 首歌曲"
    }

    /// Deferred a turn: the list has not laid out yet while `onAppear`
    /// runs, and `scrollTo` on an unlaid list does nothing. Anchoring the
    /// current song to the top leaves the history above it, off-screen
    /// until the listener scrolls back up.
    private func scrollToCurrent(_ proxy: ScrollViewProxy, animated: Bool) {
        guard player.currentTrack != nil else { return }
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(Self.currentRowID, anchor: .top)
                }
            } else {
                proxy.scrollTo(Self.currentRowID, anchor: .top)
            }
        }
    }

    private func sectionLabel(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(Theme.Typography.secondary.weight(.semibold))
            .foregroundStyle(.white.opacity(0.45))
            .listRowInsets(EdgeInsets(top: 10, leading: rowLeadingInset,
                                      bottom: 2, trailing: rowTrailingInset))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func queueRowStyle(kind: InlineQueueRowKind) -> InlineQueueRowStyle {
        InlineQueueRowStyle(kind: kind, leadingInset: rowLeadingInset,
                            trailingInset: rowTrailingInset)
    }

    /// Keep a distinct identity per occurrence, including duplicate songs,
    /// so native drag reordering moves the same row throughout the gesture.
    private func reconcile(_ tracks: [Track]) {
        var available = Dictionary(grouping: rows, by: { $0.track.id })
        rows = tracks.map { track in
            if var matches = available[track.id], !matches.isEmpty {
                var item = matches.removeFirst()
                available[track.id] = matches
                item.track = track
                return item
            }
            return InlineQueueItem(track: track)
        }
    }

    private func queueRow(_ track: Track, kind: InlineQueueRowKind) -> some View {
        Button {
            switch kind {
            case .history(let entry):
                player.switchToHistory(entry)
            case .current:
                break
            case .upcoming(let index):
                player.jumpToUpcoming(at: index, matching: track.id)
            }
        } label: {
            HStack(spacing: Theme.Spacing.control) {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(144), animated: false)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .opacity(kind.isHistory ? 0.65 : 1)
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text(track.name)
                        .font(Theme.Typography.body.weight(.medium))
                        .foregroundStyle(.white.opacity(kind.isHistory ? 0.55 : 0.95))
                    Text(track.artistNames)
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.white.opacity(kind.isHistory ? 0.4 : 0.55))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if kind.isCurrent {
                    PlayingIndicator(animating: player.isPlaying, color: .white)
                }
            }
            // Inset the cover and titles inside the translucent row box
            // so the box visibly wraps them instead of touching the cover.
            .padding(.horizontal, Theme.Spacing.control)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(kind.isCurrent ? "\(track.name)，正在播放" : track.name)
        .contextMenu {
            switch kind {
            case .history(let entry):
                QueueTrackContextMenuItems(
                    track: track, isCurrent: false, upcomingIndex: nil,
                    onOpenDestination: onOpenDestination,
                    onPlay: { player.switchToHistory(entry) },
                    showsRemove: false
                )
            case .current:
                QueueTrackContextMenuItems(
                    track: track, isCurrent: true, upcomingIndex: nil,
                    onOpenDestination: onOpenDestination
                )
            case .upcoming(let index):
                QueueTrackContextMenuItems(
                    track: track, isCurrent: false, upcomingIndex: index,
                    onOpenDestination: onOpenDestination
                )
            }
        }
        .accessibilityAction(named: Text("上移")) {
            if case .upcoming(let index) = kind, index > 0 {
                moveRow(at: index, to: index - 1)
            }
        }
        .accessibilityAction(named: Text("下移")) {
            if case .upcoming(let index) = kind, index + 1 < rows.count {
                moveRow(at: index, to: index + 2)
            }
        }
    }

    private func moveRow(at index: Int, to destination: Int) {
        let offsets = IndexSet(integer: index)
        if player.moveUpcoming(from: offsets, to: destination, matching: rows.map { $0.track.id }) {
            withAnimation(.easeInOut(duration: 0.2)) {
                rows.move(fromOffsets: offsets, toOffset: destination)
            }
        }
    }
}

private enum InlineQueueRowKind {
    case history(PlaybackHistoryEntry)
    case current
    case upcoming(index: Int)

    var isHistory: Bool { if case .history = self { return true }; return false }
    var isCurrent: Bool { if case .current = self { return true }; return false }
}

/// Row chrome per section: history recedes; the current song keeps the
/// same fill as upcoming rows (no highlight). A clear row
/// background snapshots as a black block while dragging, so every row
/// keeps a translucent fill over the player's backdrop.
private struct InlineQueueRowStyle: ViewModifier {
    let kind: InlineQueueRowKind
    let leadingInset: CGFloat
    let trailingInset: CGFloat

    func body(content: Content) -> some View {
        // Note: listRowInsets do not move the native reorder grip on
        // upcoming rows — UIKit pins it to the cell's trailing edge.
        // QueueScrollProbe shifts the grip itself inside the box.
        content
            .listRowInsets(EdgeInsets(top: 2, leading: leadingInset,
                                      bottom: 2, trailing: trailingInset))
            .listRowSeparator(.hidden)
            .listRowBackground(background)
    }

    @ViewBuilder
    private var background: some View {
        // listRowBackground fills the whole cell and ignores
        // listRowInsets, so the box carries the horizontal insets
        // itself; the content insets above then place the cover and
        // titles inside it.
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        switch kind {
        case .history:
            shape.fill(Color.white.opacity(0.04))
                .padding(.leading, leadingInset)
                .padding(.trailing, trailingInset)
                .padding(.vertical, 2)
        case .current, .upcoming:
            shape.fill(Color.white.opacity(0.08))
                .padding(.leading, leadingInset)
                .padding(.trailing, trailingInset)
                .padding(.vertical, 2)
        }
    }
}

private struct InlineQueueItem: Identifiable {
    let id = UUID()
    var track: Track
}

#if os(iOS)
/// Finds the List's backing scroll view, hides its (thin) system
/// indicator, reports scroll geometry for the custom thumb, and
/// shifts the native reorder grips left into the row boxes (UIKit
/// pins them to the widened cell's trailing edge, outside the box,
/// and listRowInsets cannot move them; a transform moves both the
/// grip's drawing and its hit area, so long-press drag still works).
/// Sits in the List's background, so it searches ancestors'
/// descendants, matching the scroll view with the List's own height
/// to avoid attaching to some other page's scroller.
private struct QueueScrollProbe: UIViewRepresentable {
    var gripShift: CGFloat
    var onUpdate: (CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.gripShift = gripShift
        view.onUpdate = onUpdate
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.gripShift = gripShift
        view.onUpdate = onUpdate
        view.connect()
        view.applyGripShift()
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: ()) {
        view.detach()
    }

    final class ProbeView: UIView {
        var gripShift: CGFloat = 0
        var onUpdate: ((CGFloat, CGFloat) -> Void)?
        private weak var scrollView: UIScrollView?
        private var observations: [NSKeyValueObservation] = []

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() }
            connect()
            DispatchQueue.main.async { [weak self] in self?.connect() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            connect()
        }

        func detach() {
            observations.forEach { $0.invalidate() }
            observations = []
            scrollView?.showsVerticalScrollIndicator = true
            scrollView = nil
        }

        /// Shift every visible native reorder grip left by gripShift.
        /// Setting an absolute transform is idempotent; re-applying on
        /// scroll covers cells (and grips) created by reuse. Only
        /// upcoming rows have a grip, so history/current rows are
        /// untouched.
        func applyGripShift() {
            guard let scrollView, gripShift > 0 else { return }
            let transform = CGAffineTransform(translationX: -gripShift, y: 0)
            for cell in scrollView.subviews
            where cell is UITableViewCell || cell is UICollectionViewCell {
                shiftGrips(in: cell, transform: transform)
            }
        }

        private func shiftGrips(in view: UIView, transform: CGAffineTransform) {
            for child in view.subviews {
                if String(describing: type(of: child)).contains("Reorder") {
                    if child.transform != transform {
                        child.transform = transform
                    }
                } else {
                    shiftGrips(in: child, transform: transform)
                }
            }
        }

        func connect() {
            guard window != nil else { return }
            if let scrollView {
                scrollView.showsVerticalScrollIndicator = false
                report(scrollView)
                applyGripShift()
                return
            }
            var ancestor = superview
            while let view = ancestor {
                if let scroll = matchingScrollView(in: view) {
                    attach(scroll)
                    return
                }
                // Stay inside this page's hosting controller.
                if view.next is UIViewController { return }
                ancestor = view.superview
            }
        }

        private func matchingScrollView(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView,
               !(scroll is UITextView), scroll.isScrollEnabled,
               abs(scroll.bounds.height - bounds.height) < 2,
               bounds.height > 0 {
                return scroll
            }
            for child in view.subviews where child !== self {
                if let scroll = matchingScrollView(in: child) { return scroll }
            }
            return nil
        }

        private func attach(_ scroll: UIScrollView) {
            scrollView = scroll
            scroll.showsVerticalScrollIndicator = false
            observations = [
                scroll.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
                    self?.report(scroll)
                },
                scroll.observe(\.contentSize, options: [.new]) { [weak self] scroll, _ in
                    self?.report(scroll)
                },
                scroll.observe(\.bounds, options: [.new]) { [weak self] scroll, _ in
                    self?.report(scroll)
                }
            ]
            report(scroll)
        }

        private func report(_ scroll: UIScrollView) {
            let inset = scroll.adjustedContentInset
            let viewport = scroll.bounds.height - inset.top - inset.bottom
            let content = scroll.contentSize.height
            guard viewport > 0, content > viewport else {
                onUpdate?(0, 1)
                applyGripShift()
                return
            }
            let offset = scroll.contentOffset.y + inset.top
            let progress = min(max(offset / (content - viewport), 0), 1)
            onUpdate?(progress, viewport / content)
            applyGripShift()
        }
    }
}
#endif
