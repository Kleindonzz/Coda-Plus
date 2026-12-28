import SwiftUI

/// The iPad queue shares the player's backdrop and replaces its lyric column.
/// There is no navigation container, sheet chrome, or separate background.
///
/// One continuous list: the full playback history (every playlist played
/// on this device, oldest at the top) sits above the current song and the
/// upcoming songs below it. The list opens already positioned on the
/// current song as the first visible row — no sliding animation from
/// the history above it — so scrolling back up reveals the history and
/// scrolling down reaches the upcoming songs. After opening, the list
/// never auto-scrolls again (track changes included); the listener
/// scrolls manually. Tapping a history song plays it directly,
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
    #if os(iOS)
    /// Lets the custom thumb drive the List's scroll view directly
    /// while it is being dragged (the probe registers the scroll
    /// view it finds). Drag state lives here so the thumb can stay
    /// visible/enlarged and the hide timer can stand down mid-drag.
    @State private var scrollController = QueueScrollController()
    @State private var scrollThumbDragging = false
    /// Finger offset from the thumb's center at grab time, so
    /// grabbing the thumb off-center does not make it jump. Nil
    /// between drags; a grab outside the thumb jumps it to the
    /// finger (scrollbar-track behavior) with a zero offset.
    @State private var scrollThumbGrabOffset: CGFloat? = nil
    #endif
    /// Custom iOS drag-reorder state (the native reorder grip is pinned
    /// to the cell's trailing edge by UIKit, outside the row box, and
    /// neither listRowInsets nor a transform applied from a probe view
    /// survives its layout pass — see the handle in `queueRow`).
    @State private var dragItemID: UUID? = nil
    @State private var dragStartIndex: Int? = nil
    @State private var dragCurrentIndex: Int? = nil
    @State private var dragTranslationY: CGFloat = 0
    @State private var dragOriginalTrackIDs: [Int] = []
    /// Measured upcoming-row pitch (content height + row insets).
    @State private var queueRowPitch: CGFloat = 64
    /// iOS opening position: the list stays invisible until it has been
    /// placed on the current song (first visible row) without animation,
    /// so opening never shows the history top sliding past. Revealed
    /// immediately when there is no current song to position on.
    @State private var initialPositionReady = false

    /// Custom scroll thumb geometry (iOS): 6pt wide, its right edge
    /// 2pt from the window's trailing edge, and the row box keeps at
    /// least 6pt clear of the thumb's left edge so they never overlap.
    private static let scrollThumbWidth: CGFloat = 6
    private static let scrollThumbEdgeMargin: CGFloat = 2
    private static let scrollThumbBoxGap: CGFloat = 6
    /// Minimum distance from the row box's right edge to the window's
    /// trailing edge on iOS: edge margin + thumb width + clear gap.
    private static var minBoxTrailingInset: CGFloat {
        scrollThumbEdgeMargin + scrollThumbWidth + scrollThumbBoxGap
    }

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
                        queueRow(item.track, kind: .upcoming(index: index), itemID: item.id)
                            .modifier(queueRowStyle(kind: .upcoming(index: index)))
                            .zIndex(dragItemID == item.id ? 1 : 0)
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
                    QueueScrollProbe(controller: scrollController) { progress, heightFraction in
                        updateScrollThumb(progress: progress,
                                          heightFraction: heightFraction)
                    }
                }
                #endif
                // No editMode on iOS: the native reorder grip it adds is
                // pinned outside the row box. Upcoming rows carry a
                // custom in-box drag handle instead (macOS keeps the
                // native onMove drag). Scrolling locks while a custom
                // drag is active so the list cannot steal the gesture;
                // dragItemID is only ever set on iOS.
                .scrollDisabled(dragItemID != nil)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.025),
                        .init(color: .black, location: 0.91),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                #if os(iOS)
                // Hidden only until the opening position lands on the
                // current song; see positionOnCurrentForOpening.
                .opacity(initialPositionReady ? 1 : 0)
                #endif
                .onAppear {
                    reconcile(player.upcomingTracks)
                    #if os(iOS)
                    positionOnCurrentForOpening(proxy)
                    #else
                    scrollToCurrent(proxy, animated: false)
                    Task { await history.load() }
                    #endif
                }
                .onChange(of: player.upcomingTracks) { reconcile($0) }
                #if !os(iOS)
                .onChange(of: player.currentTrack?.id) { _ in
                    // Keep the current row in view as playback advances,
                    // including when the panel was left open (locked).
                    // iOS never auto-scrolls, even on track change.
                    scrollToCurrent(proxy, animated: true)
                }
                #endif
            }
            // Widen the list to the window edges so the scroll indicator
            // hugs the trailing edge; row insets absorb the widening.
            .padding(.leading, -edgeGutterLeading)
            .padding(.trailing, -edgeGutterTrailing)
            #if os(iOS)
            // Thicker thumb (6pt vs the system's ~3pt) hugging the
            // window's trailing edge. The overlay's geometry is the
            // panel width, not the widened list width — the negative
            // padding above does not grow the overlay frame — so the
            // trailing edge gutter must be added back, otherwise the
            // thumb lands on the row box's right edge instead of the
            // window edge. Right edge ends 2pt from the window edge.
            //
            // The thumb is draggable: a transparent strip along the
            // trailing edge (visual thumb stays 6pt) takes the drag
            // and drives the scroll view through the controller.
            // The strip spans the full track height so it can be
            // grabbed even while the thumb is faded out; pressing
            // away from the thumb jumps it to the finger, then the
            // drag scrubs proportionally (top = history top, bottom
            // = end of the upcoming list). The strip's width stops
            // short of the row box / drag handle (see
            // scrollThumbHitWidth), so row taps, the context menu
            // and the ≡ reorder handle keep their touches.
            .overlay {
                GeometryReader { geo in
                    let trackHeight = geo.size.height
                    let thumbHeight = max(36, trackHeight * scrollThumbHeightFraction)
                    let thumbWidth = scrollThumbDragging ? 10 : Self.scrollThumbWidth
                    ZStack {
                        Capsule()
                            .fill(Color.white.opacity(scrollThumbDragging ? 0.9 : 0.55))
                            .frame(width: thumbWidth, height: thumbHeight)
                            .position(x: geo.size.width + edgeGutterTrailing
                                        - Self.scrollThumbEdgeMargin
                                        - thumbWidth / 2,
                                      y: thumbHeight / 2
                                        + scrollThumbProgress * max(trackHeight - thumbHeight, 0))
                            .opacity((scrollThumbVisible || scrollThumbDragging)
                                     && scrollThumbHeightFraction < 1 ? 1 : 0)
                            .animation(.easeOut(duration: 0.25), value: scrollThumbVisible)
                            .animation(.easeOut(duration: 0.15), value: scrollThumbDragging)
                            .allowsHitTesting(false)
                        Color.clear
                            .frame(width: scrollThumbHitWidth, height: trackHeight)
                            .contentShape(Rectangle())
                            .position(x: geo.size.width + edgeGutterTrailing
                                        - scrollThumbHitWidth / 2,
                                      y: trackHeight / 2)
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        dragScrollThumb(toY: value.location.y,
                                                        trackHeight: trackHeight,
                                                        thumbHeight: thumbHeight)
                                    }
                                    .onEnded { _ in endScrollThumbDrag() }
                            )
                            .accessibilityLabel("滚动滑条")
                            .accessibilityAdjustableAction { direction in
                                let step: CGFloat = direction == .increment ? 0.1 : -0.1
                                scrubScrollThumb(toProgress: scrollThumbProgress + step)
                            }
                    }
                }
                .allowsHitTesting(scrollThumbHeightFraction < 1)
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
        #if os(iOS)
        // The box's right edge stays at least minBoxTrailingInset
        // (2pt edge margin + 6pt thumb + 6pt gap = 14pt) from the
        // window's trailing edge, so the thumb hugging that edge
        // never overlaps the box — even before the edge measurement
        // lands or when the panel itself sits close to the edge.
        // In the usual flush layout the measured gutter (~32pt on
        // iPhone) wins, keeping the box symmetric with the leading
        // side and well clear of the thumb.
        return flushPanelEdges ? max(edgeGutterTrailing, Self.minBoxTrailingInset)
                               : Self.minBoxTrailingInset
        #else
        // Keep a minimum gutter so the indicator never overlaps the box
        // even before the edge measurement lands (or on macOS).
        return flushPanelEdges ? max(edgeGutterTrailing, Theme.Spacing.control)
                               : Theme.Spacing.small
        #endif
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
    /// Drag strip width at the trailing edge. In the usual flush
    /// layout the row box's right edge sits ~32pt from the window
    /// edge (rowTrailingInset) and the ≡ handle's frame starts 4pt
    /// inside the box, so a 32pt strip covers only the empty gutter
    /// and never the handle or row content. When the panel sits
    /// close to the edge (box inset at its 14pt minimum), the strip
    /// shrinks to 18pt, still ending where the handle frame begins.
    private var scrollThumbHitWidth: CGFloat {
        min(32, max(18, rowTrailingInset + 4))
    }

    private func updateScrollThumb(progress: CGFloat, heightFraction: CGFloat) {
        let moved = abs(progress - scrollThumbProgress) > 0.0005
        if moved { scrollThumbProgress = progress }
        if abs(heightFraction - scrollThumbHeightFraction) > 0.0005 {
            scrollThumbHeightFraction = heightFraction
        }
        // While the thumb itself is being dragged it stays visible;
        // the probe's reports are just our own scrubbing echoing
        // back, so they must not arm the hide timer.
        if scrollThumbDragging {
            scrollThumbVisible = true
            return
        }
        guard moved, heightFraction < 1 else { return }
        scrollThumbVisible = true
        scheduleScrollThumbHide()
    }

    private func scheduleScrollThumbHide() {
        scrollThumbHideTask?.cancel()
        scrollThumbHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            scrollThumbVisible = false
        }
    }

    /// Finger Y (in track coordinates) -> scroll progress, driving
    /// the list proportionally: thumb center at the track top is
    /// progress 0 (history top), at the bottom progress 1 (end of
    /// the upcoming list). Grabbing the thumb itself keeps the
    /// finger's offset from its center so it does not jump;
    /// pressing elsewhere on the track jumps the thumb to the
    /// finger first, like a scrollbar track press.
    private func dragScrollThumb(toY y: CGFloat, trackHeight: CGFloat,
                                 thumbHeight: CGFloat) {
        guard scrollThumbHeightFraction < 1, trackHeight > thumbHeight else { return }
        if !scrollThumbDragging {
            scrollThumbDragging = true
            scrollThumbVisible = true
            scrollThumbHideTask?.cancel()
            scrollController.haltMomentum()
            let thumbCenterY = thumbHeight / 2
                + scrollThumbProgress * (trackHeight - thumbHeight)
            scrollThumbGrabOffset = abs(y - thumbCenterY) <= thumbHeight / 2 + 12
                ? y - thumbCenterY
                : 0
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        let centerY = y - (scrollThumbGrabOffset ?? 0)
        let progress = (centerY - thumbHeight / 2) / (trackHeight - thumbHeight)
        scrubScrollThumb(toProgress: progress)
    }

    private func scrubScrollThumb(toProgress progress: CGFloat) {
        let clamped = min(max(progress, 0), 1)
        // Set the thumb immediately; the probe reports the same
        // progress back once the offset lands, which is a no-op.
        scrollThumbProgress = clamped
        scrollController.scroll(toProgress: clamped)
    }

    private func endScrollThumbDrag() {
        scrollThumbDragging = false
        scrollThumbGrabOffset = nil
        scheduleScrollThumbHide()
    }
    #endif

    private var subtitle: String {
        let history = historyItems.count
        let upcoming = player.upcomingTracks.count
        let base = history > 0 ? "历史 \(history) 首 · 待播 \(upcoming) 首" : "\(upcoming) 首歌曲"
        #if os(iOS)
        // Visible build marker: which package is on the device, plus
        // the custom-drag revision, readable from a screenshot.
        let info = AppAboutInfo()
        let build = info.commit.map { String($0.prefix(7)) } ?? "\(info.version)-\(info.build)"
        return base + " · \(build) 拖动v3"
        #else
        return base
        #endif
    }

    #if os(iOS)
    /// Opening position, iOS: the current song is the first visible
    /// row, history above it, upcoming below — placed directly, with
    /// no sliding animation from the top of the history.
    ///
    /// The list is invisible (opacity 0) until this lands, so the
    /// history top is never shown sliding past. History must finish
    /// loading first: rows inserted above the viewport afterwards
    /// would push the current song down. One runloop turn after the
    /// load lets the list lay out with the history in place (scrollTo
    /// on an unlaid list does nothing, and with 100 history rows the
    /// target is far off-screen), then the scroll happens inside a
    /// transaction with animations disabled and the list is revealed
    /// on the next turn. Runs on every open (the view is recreated
    /// when the panel switches), so reopening — locked queue
    /// included — always lands on the then-current song. Nothing
    /// repositions the list afterwards: track changes do not scroll.
    private func positionOnCurrentForOpening(_ proxy: ScrollViewProxy) {
        guard player.currentTrack != nil else {
            initialPositionReady = true
            Task { await history.load() }
            return
        }
        // Reopening a kept-alive view (locked queue) repositions too;
        // hide again so the old scroll position is not shown jumping.
        initialPositionReady = false
        Task { @MainActor in
            await history.load()
            // Let the list lay out with the loaded history rows.
            DispatchQueue.main.async {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(Self.currentRowID, anchor: .top)
                }
                // Reveal after the positioned layout is on screen.
                DispatchQueue.main.async {
                    initialPositionReady = true
                }
            }
        }
    }
    #else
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
    #endif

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

    private func queueRow(_ track: Track, kind: InlineQueueRowKind,
                          itemID: UUID? = nil) -> some View {
        let isDragging = itemID != nil && dragItemID == itemID
        return HStack(spacing: 0) {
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
            #if os(iOS)
            if case .upcoming = kind, let itemID {
                dragHandle(itemID: itemID)
            }
            #endif
        }
        // Inset the cover and titles inside the translucent row box so
        // the box visibly wraps them instead of touching the cover.
        // The iOS drag handle carries its own trailing space: 4pt row
        // padding + half its 36pt frame puts the icon's right edge
        // about 12pt inside the box, matching the cover's 12pt.
        .padding(.leading, Theme.Spacing.control)
        .padding(.trailing, trailingContentPadding(kind: kind))
        .padding(.vertical, 6)
        .background {
            #if os(iOS)
            if case .upcoming = kind {
                // The box lives in the content (not listRowBackground)
                // so it travels with the row while custom-dragging.
                // Its bounds equal the old listRowBackground box: the
                // content is already inset by the row insets.
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(isDragging ? 0.16 : 0.08))
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { updateRowPitch(height: geo.size.height) }
                                .onChange(of: geo.size.height) { updateRowPitch(height: $0) }
                        }
                    }
            }
            #endif
        }
        .scaleEffect(isDragging ? 1.02 : 1)
        .shadow(color: .black.opacity(isDragging ? 0.35 : 0),
                radius: isDragging ? 12 : 0, y: isDragging ? 4 : 0)
        .offset(y: isDragging ? dragRowOffset : 0)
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

    private func trailingContentPadding(kind: InlineQueueRowKind) -> CGFloat {
        #if os(iOS)
        if case .upcoming = kind { return 4 }
        #endif
        return Theme.Spacing.control
    }

    private func updateRowPitch(height: CGFloat) {
        // Content height plus the 2pt top/bottom row insets.
        let pitch = height + 4
        if pitch > 40, abs(pitch - queueRowPitch) > 0.5 {
            queueRowPitch = pitch
        }
    }

    /// Finger offset minus the swaps already applied, so the dragged
    /// row stays under the finger while the others animate around it.
    private var dragRowOffset: CGFloat {
        guard let start = dragStartIndex, let current = dragCurrentIndex else { return 0 }
        return dragTranslationY - CGFloat(current - start) * queueRowPitch
    }

    #if os(iOS)
    /// In-box ≡ handle: long-press, then drag to reorder. It sits
    /// outside the row Button and its context menu, so the long press
    /// cannot trigger either; scrolling locks once the drag begins.
    private func dragHandle(itemID: UUID) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white.opacity(dragItemID == itemID ? 0.95 : 0.55))
            .frame(width: 36, height: 48)
            .contentShape(Rectangle())
            .highPriorityGesture(
                LongPressGesture(minimumDuration: 0.25)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        guard case .second(true, let drag) = value, let drag else { return }
                        updateDrag(itemID: itemID, translationY: drag.translation.height)
                    }
                    .onEnded { _ in finishDrag() }
            )
            .accessibilityLabel("拖动排序")
    }

    private func updateDrag(itemID: UUID, translationY: CGFloat) {
        if dragItemID == nil {
            guard let index = rows.firstIndex(where: { $0.id == itemID }) else { return }
            dragItemID = itemID
            dragStartIndex = index
            dragCurrentIndex = index
            dragOriginalTrackIDs = rows.map { $0.track.id }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        guard dragItemID == itemID, let start = dragStartIndex,
              let current = dragCurrentIndex, !rows.isEmpty else { return }
        dragTranslationY = translationY
        let target = min(max(start + Int((translationY / queueRowPitch).rounded()), 0),
                         rows.count - 1)
        guard target != current else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            rows.move(fromOffsets: IndexSet(integer: current),
                      toOffset: target > current ? target + 1 : target)
        }
        dragCurrentIndex = target
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func finishDrag() {
        defer {
            dragItemID = nil
            dragStartIndex = nil
            dragCurrentIndex = nil
            dragTranslationY = 0
            dragOriginalTrackIDs = []
        }
        guard let start = dragStartIndex, let current = dragCurrentIndex,
              start != current else { return }
        // moveUpcoming takes an insertion offset in the original order.
        let destination = current > start ? current + 1 : current
        if !player.moveUpcoming(from: IndexSet(integer: start), to: destination,
                                matching: dragOriginalTrackIDs) {
            reconcile(player.upcomingTracks)
        }
    }
    #endif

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
        content
            .listRowInsets(EdgeInsets(top: 2, leading: leadingInset,
                                      bottom: 2, trailing: trailingInset))
            .listRowSeparator(.hidden)
            .listRowBackground(background)
            // iOS upcoming rows reorder via the custom in-box handle;
            // disabling native move keeps UIKit's grip (pinned outside
            // the box) and its long-press lift out of the way.
            .moveDisabled(moveDisabled)
    }

    private var moveDisabled: Bool {
        #if os(iOS)
        if case .upcoming = kind { return true }
        #endif
        return false
    }

    @ViewBuilder
    private var background: some View {
        // listRowBackground fills the whole cell and ignores
        // listRowInsets, so the box carries the horizontal insets
        // itself; the content insets above then place the cover and
        // titles inside it.
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if usesContentBox {
            // Box is drawn in the row content so it follows the
            // custom drag; the cell background stays clear.
            Color.clear
        } else {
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

    private var usesContentBox: Bool {
        #if os(iOS)
        if case .upcoming = kind { return true }
        #endif
        return false
    }
}

private struct InlineQueueItem: Identifiable {
    let id = UUID()
    var track: Track
}

#if os(iOS)
/// Drives the queue List's scroll view while the custom thumb is
/// dragged. The probe registers the scroll view it finds; scrubbing
/// sets the content offset directly (no animation), mapping thumb
/// progress 0...1 onto the full scrollable range. Setting the
/// offset makes the probe report the same progress back, which the
/// view treats as a no-op, so there is no feedback loop.
private final class QueueScrollController {
    weak var scrollView: UIScrollView?

    /// Stop any momentum scroll so a grab does not fight it.
    func haltMomentum() {
        guard let scrollView else { return }
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
    }

    func scroll(toProgress progress: CGFloat) {
        guard let scrollView else { return }
        let inset = scrollView.adjustedContentInset
        let viewport = scrollView.bounds.height - inset.top - inset.bottom
        let content = scrollView.contentSize.height
        guard viewport > 0, content > viewport else { return }
        let targetY = min(max(progress, 0), 1) * (content - viewport) - inset.top
        guard abs(scrollView.contentOffset.y - targetY) > 0.5 else { return }
        scrollView.setContentOffset(
            CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: false)
    }
}

/// Finds the List's backing scroll view, hides its (thin) system
/// indicator, and reports scroll geometry for the custom thumb.
/// Sits in the List's background, so it searches ancestors'
/// descendants, matching the scroll view with the List's own height
/// to avoid attaching to some other page's scroller.
private struct QueueScrollProbe: UIViewRepresentable {
    var controller: QueueScrollController
    var onUpdate: (CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.controller = controller
        view.onUpdate = onUpdate
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.controller = controller
        view.onUpdate = onUpdate
        view.connect()
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: ()) {
        view.detach()
    }

    final class ProbeView: UIView {
        var controller: QueueScrollController?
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
            if controller?.scrollView === scrollView {
                controller?.scrollView = nil
            }
            scrollView = nil
        }

        func connect() {
            guard window != nil else { return }
            if let scrollView {
                controller?.scrollView = scrollView
                scrollView.showsVerticalScrollIndicator = false
                report(scrollView)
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
            controller?.scrollView = scroll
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
                return
            }
            let offset = scroll.contentOffset.y + inset.top
            let progress = min(max(offset / (content - viewport), 0), 1)
            onUpdate?(progress, viewport / content)
        }
    }
}
#endif
