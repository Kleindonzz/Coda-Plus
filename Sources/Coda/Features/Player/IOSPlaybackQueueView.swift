import SwiftUI

/// The iPad queue shares the player's backdrop and replaces its lyric column.
/// There is no navigation container, sheet chrome, or separate background.
///
/// One continuous list, in playback order: the songs already played sit
/// above the current song and the upcoming songs below it. The list opens
/// scrolled to the current song, so the history is revealed by scrolling
/// back up and the upcoming songs are what is seen first.
struct IOSInlinePlaybackQueueView: View {
    var onOpenDestination: (Destination) -> Void = { _ in }
    @EnvironmentObject private var player: PlayerService
    @Environment(\.nowPlayingFlushPanelEdges) private var flushPanelEdges
    @State private var rows: [InlineQueueItem] = []

    /// Scroll anchor for the highlighted current-song row.
    private static let currentRowID = "inlineQueueCurrent"
    /// How much of the played queue is listed above the current song.
    private static let historyLimit = 100

    /// Songs before the current one in the active queue, oldest first.
    /// The queue index is kept so a repeated song jumps to the exact
    /// occurrence that was tapped.
    private var historyItems: [InlineHistoryItem] {
        let queue = player.activeQueue
        let current = player.currentIndex
        guard !queue.isEmpty, current > 0 else { return [] }
        let end = min(current, queue.count)
        let start = max(0, end - Self.historyLimit)
        return (start..<end).map { InlineHistoryItem(index: $0, track: queue[$0]) }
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
                        ForEach(historyItems) { item in
                            queueRow(item.track, kind: .history(index: item.index))
                                .modifier(queueRowStyle(kind: .history(index: item.index)))
                        }
                    }
                    if let current = player.currentTrack {
                        // The scroll anchor is the label, so the highlighted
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
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    PlaybackHandoffList()
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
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
                }
                .onChange(of: player.upcomingTracks) { reconcile($0) }
                .onChange(of: player.currentTrack?.id) { _ in
                    // Keep the highlighted row in view as playback advances,
                    // including when the panel was left open (locked).
                    scrollToCurrent(proxy, animated: true)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, flushPanelEdges ? 0 : Theme.Layout.trackListInset)
        .padding(.top, flushPanelEdges ? 0 : Theme.Spacing.component)
        .accessibilityIdentifier("inlinePlaybackQueue")
    }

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
            .listRowInsets(EdgeInsets(top: 10, leading: flushPanelEdges ? 0 : 8,
                                      bottom: 2, trailing: flushPanelEdges ? 0 : 8))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func queueRowStyle(kind: InlineQueueRowKind) -> InlineQueueRowStyle {
        InlineQueueRowStyle(kind: kind, flushPanelEdges: flushPanelEdges)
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
            case .history(let index):
                player.jumpToHistory(at: index, matching: track.id)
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
                        .font(Theme.Typography.body.weight(kind.isCurrent ? .bold : .medium))
                        .foregroundStyle(.white.opacity(kind.isHistory ? 0.55 : 0.95))
                    Text(track.artistNames)
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.white.opacity(kind.isHistory ? 0.4 : (kind.isCurrent ? 0.8 : 0.55)))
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
            case .history(let index):
                QueueTrackContextMenuItems(
                    track: track, isCurrent: false, upcomingIndex: nil,
                    onOpenDestination: onOpenDestination,
                    onPlay: { player.jumpToHistory(at: index, matching: track.id) },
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
    case history(index: Int)
    case current
    case upcoming(index: Int)

    var isHistory: Bool { if case .history = self { return true }; return false }
    var isCurrent: Bool { if case .current = self { return true }; return false }
}

/// Row chrome per section: history recedes, the current song is
/// highlighted, upcoming rows keep their existing fill. A clear row
/// background snapshots as a black block while dragging, so every row
/// keeps a translucent fill over the player's backdrop.
private struct InlineQueueRowStyle: ViewModifier {
    let kind: InlineQueueRowKind
    let flushPanelEdges: Bool

    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: 7, leading: flushPanelEdges ? 0 : 8,
                                      bottom: 7, trailing: flushPanelEdges ? 0 : 8))
            .listRowSeparator(.hidden)
            .listRowBackground(background)
    }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        switch kind {
        case .history:
            shape.fill(Color.white.opacity(0.04)).padding(.vertical, 2)
        case .current:
            shape.fill(Theme.accent.opacity(0.32))
                .overlay(shape.strokeBorder(Theme.accent.opacity(0.65), lineWidth: 1))
                .padding(.vertical, 2)
        case .upcoming:
            shape.fill(Color.white.opacity(0.08)).padding(.vertical, 2)
        }
    }
}

private struct InlineQueueItem: Identifiable {
    let id = UUID()
    var track: Track
}

private struct InlineHistoryItem: Identifiable {
    var id: Int { index }
    let index: Int
    let track: Track
}
