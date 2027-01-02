import SwiftUI

// MARK: - Lyrics panel

struct LyricsPanel: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor
    @EnvironmentObject private var settings: SettingsManager

    @State private var activeIndex: Int?
    @State private var isUserScrolling = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.3)
            content
        }
        .frame(width: 320)
        .frame(maxHeight: .infinity)
        .blocksTouchPassThrough(in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .compatGlass(interactive: true, in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                Text("歌词")
                    .font(Theme.Typography.cardTitle)
                if let contributor = player.lyrics?.contributor {
                    Text("贡献者：\(contributor)")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button {
                player.activePanel = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.pressable)
        }
        .padding(.horizontal, Theme.Spacing.component)
        .padding(.vertical, Theme.Spacing.component)
    }

    @ViewBuilder
    private var content: some View {
        if let lyrics = player.lyrics, !lyrics.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.component) {
                        Color.clear.frame(height: 120)
                        ForEach(lyrics.lines) { line in
                            lyricLine(line, isActive: lyricsCursor.activeIndices.contains(line.id))
                                .id(line.id)
                        }
                        Color.clear.frame(height: 160)
                    }
                    .padding(.horizontal, Theme.Spacing.page)
                }
                .onChange(of: lyricsCursor.activeIndex) { index in
                    guard index != activeIndex else { return }
                    activeIndex = index
                    guard !isUserScrolling, let index else { return }
                    withAnimation(.spring(response: 0.7, dampingFraction: 0.85)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
                .onAppear {
                    adoptCursor(proxy: proxy)
                }
                .onChange(of: player.currentTrack?.id) { _ in
                    activeIndex = nil
                    proxy.scrollTo(0, anchor: .top)
                }
                .lyricsScrollTracking(isUserScrolling: $isUserScrolling) {
                    guard let index = lyricsCursor.activeIndex else { return }
                    activeIndex = index
                    withAnimation(.spring(response: 0.7, dampingFraction: 0.85)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
            }
        } else if player.lyrics?.isInstrumental == true {
            EmptyStateView(icon: "music.quarternote.3", title: "纯音乐", subtitle: "请欣赏")
        } else if player.hasCurrentTrack {
            VStack(spacing: Theme.Spacing.control) {
                ProgressView().controlSize(.small)
                Text("歌词加载中…")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(icon: "quote.bubble", title: "暂无歌词")
        }
    }


    /// Jump straight to the line the song is on. Used when the view appears,
    /// where waiting for the next line change would leave the lyrics parked at
    /// the top. Scrolling is deferred a turn: the list has not laid out yet
    /// while `onAppear` runs, and `scrollTo` on an unlaid list does nothing.
    private func adoptCursor(proxy: ScrollViewProxy) {
        let index = lyricsCursor.activeIndex
        activeIndex = index
        guard let index else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(index, anchor: .center)
        }
    }

    private func lyricLine(_ line: LyricLine, isActive: Bool) -> some View {
        Button {
            player.seek(to: line.time - player.lyricsTimeOffset)
        } label: {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                if settings.lyricsAnnotation == .romaji, let romaji = line.romaji {
                    Text(romaji)
                        .font(.system(size: isActive ? 12 : 11))
                        .foregroundStyle(isActive ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                }
                LyricText(
                    line: line,
                    size: isActive ? 16 : 14,
                    weight: isActive ? .bold : .medium,
                    // Core Text needs a resolved colour, so the hierarchical
                    // styles the other rows use are spelled out here.
                    color: isActive ? .primary : .secondary
                )
                if settings.showLyricsTranslation, let translation = line.translation {
                    Text(translation)
                        .font(.system(size: isActive ? 13 : 12))
                        .foregroundStyle(isActive ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(isActive ? 1 : 0.72)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: isActive)
    }
}

// MARK: - Queue panel

struct QueuePanel: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var history = LocalPlaybackHistory.shared

    private static let currentRowID = "queuePanelCurrent"

    /// Same as iOS: history oldest first above the current song,
    /// current song's own latest entry left out.
    private var historyItems: [PlaybackHistoryEntry] {
        var entries = history.entries
        if let current = player.currentTrack,
           let index = entries.firstIndex(where: { $0.track.id == current.id }) {
            entries.remove(at: index)
        }
        return Array(entries.prefix(100).reversed())
    }

    var body: some View {
        let upcoming = player.upcomingTracks
        VStack(spacing: 0) {
            header(upcomingCount: upcoming.count)
            Divider().opacity(0.3)
            if let current = player.currentTrack {
                ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                        PlaybackHandoffList()
                            .padding(.bottom, Theme.Spacing.small)
                        if !historyItems.isEmpty {
                            sectionLabel("历史播放")
                            ForEach(historyItems) { entry in
                                QueueRow(track: entry.track, isCurrent: false,
                                         historyEntry: entry)
                            }
                        }
                        sectionLabel("正在播放")
                            .id(Self.currentRowID)
                            .padding(.top, historyItems.isEmpty ? 0 : Theme.Spacing.control)
                        QueueRow(track: current, isCurrent: true)

                        if !upcoming.isEmpty {
                            sectionLabel("即将播放")
                                .padding(.top, Theme.Spacing.control)
                            ForEach(Array(upcoming.prefix(100).enumerated()),
                                    id: \.offset) { index, track in
                                QueueRow(track: track, isCurrent: false, upcomingIndex: index,
                                         upcomingIDs: upcoming.map(\.id))
                            }
                        }
                    }
                    .padding(Theme.Spacing.control)
                }
                .onAppear {
                    Task { @MainActor in
                        await history.load()
                        DispatchQueue.main.async {
                            proxy.scrollTo(Self.currentRowID, anchor: .top)
                        }
                    }
                }
                .onChange(of: player.currentTrack?.id) { _ in
                    withAnimation(.easeInOut(duration: 0.35)) {
                        proxy.scrollTo(Self.currentRowID, anchor: .top)
                    }
                }
                }
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: Theme.Spacing.control) {
                        PlaybackHandoffList()
                        EmptyStateView(icon: "list.bullet", title: "播放队列是空的",
                                       subtitle: "播放一些音乐吧")
                    }
                    .padding(Theme.Spacing.control)
                }
            }
        }
        .frame(width: 340)
        .frame(maxHeight: .infinity)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private func header(upcomingCount: Int) -> some View {
        HStack {
            Text("播放队列")
                .font(Theme.Typography.cardTitle)
            Text(historyItems.isEmpty
                 ? "\(upcomingCount + (player.hasCurrentTrack ? 1 : 0)) 首"
                 : "历史 \(historyItems.count) 首 · 待播 \(upcomingCount) 首")
                .font(Theme.Typography.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            Button {
                player.activePanel = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.pressable)
        }
        .padding(.horizontal, Theme.Spacing.component)
        .padding(.vertical, Theme.Spacing.component)
    }

    private func sectionLabel(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(Theme.Typography.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, Theme.Spacing.small)
            .padding(.vertical, Theme.Spacing.tight)
    }
}

private struct QueueRow: View {
    let track: Track
    let isCurrent: Bool
    var upcomingIndex: Int? = nil
    /// Snapshot of the upcoming list, so a drop edits the rows it saw.
    var upcomingIDs: [Int] = []
    var historyEntry: PlaybackHistoryEntry? = nil

    private var player: PlayerService { .shared }
    @Environment(\.openDestination) private var openDestination
    @State private var isHovering = false
    @State private var isDropTarget = false

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            #if os(macOS)
            if let upcomingIndex {
                dragHandle(index: upcomingIndex)
            }
            #endif
            HStack(spacing: Theme.Spacing.control) {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .opacity(historyEntry == nil ? 1 : 0.65)
                VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                    Text(track.name)
                        .font(Theme.Typography.caption.weight(.medium))
                        .foregroundStyle(isCurrent ? Theme.accent : (historyEntry == nil ? .primary : .secondary))
                        .lineLimit(1)
                    Text(track.artistNames)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())

            #if os(macOS)
            TrackDownloadButton(track: track, isVisible: isHovering)
            #endif

            ZStack {
                if isCurrent {
                    PlayingIndicator(animating: player.isPlaying)
                } else if isHovering {
                    Button {
                        if let historyEntry { LocalPlaybackHistory.shared.remove(historyEntry) }
                        else if let upcomingIndex { player.removeUpcoming(at: upcomingIndex, matching: track.id) }
                        else { player.removeFromUpcoming(track) }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("移除")
                    .help(historyEntry == nil ? "移除" : "删除历史")
                } else {
                    Text(Formatters.trackDuration(track.duration))
                        .font(Theme.Typography.caption.monospacedDigit())
                        .foregroundStyle(.quaternary)
                }
            }
            .frame(width: 32)
        }
        .padding(.horizontal, Theme.Spacing.small)
        .padding(.vertical, Theme.Spacing.tight)
        .background(.primary.opacity(isHovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: Theme.Radius.standard))
        .contentShape(Rectangle())
        #if os(macOS)
        // Same as every other macOS song row: double-click to play.
        .onTapGesture(count: 2) { playQueueTrack() }
        #else
        .onTapGesture { playQueueTrack() }
        #endif
        .scrollAwareHover(pointingHand: true) { isHovering = $0 }
        .onAppear { isHovering = false }
        .onChange(of: track.id) { _ in isHovering = false }
        .overlay(alignment: .top) {
            if isDropTarget {
                Capsule().fill(Theme.accent).frame(height: 2)
                    .padding(.horizontal, Theme.Spacing.small)
            }
        }
        .dropDestination(for: String.self) { items, _ in
            isDropTarget = false
            guard let upcomingIndex, let source = items.first.flatMap(Int.init),
                  source != upcomingIndex else { return false }
            // `moveUpcoming` takes an insertion offset in the original
            // list: dropping on a row below the source lands after it.
            let destination = source < upcomingIndex ? upcomingIndex + 1 : upcomingIndex
            return player.moveUpcoming(from: IndexSet(integer: source),
                                       to: destination, matching: upcomingIDs)
        } isTargeted: { targeted in
            isDropTarget = targeted && upcomingIndex != nil
        }
        .contextMenu {
            QueueTrackContextMenuItems(
                track: track, isCurrent: isCurrent, upcomingIndex: upcomingIndex,
                onOpenDestination: { destination in
                    player.activePanel = nil
                    openDestination(destination)
                },
                onPlay: historyEntry.map { entry in { player.switchToHistory(entry) } },
                showsRemove: historyEntry == nil,
                historyEntry: historyEntry
            )
        }
    }

    private func playQueueTrack() {
        guard !isCurrent else { return }
        if let historyEntry { player.switchToHistory(historyEntry) }
        else if let upcomingIndex { player.jumpToUpcoming(at: upcomingIndex, matching: track.id) }
        else { player.jumpTo(track) }
    }

    #if os(macOS)
    /// Dragging starts from the handle only, so row double-clicks still play.
    /// The preview is drawn on an opaque surface: the default snapshot of
    /// the transparent row rendered as a black block while dragging.
    private func dragHandle(index: Int) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary)
            .frame(width: 18, height: 36)
            .contentShape(Rectangle())
            .draggable(String(index)) {
                HStack(spacing: Theme.Spacing.control) {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                    Text(track.name)
                        .font(Theme.Typography.caption.weight(.medium))
                        .lineLimit(1)
                    Text(track.artistNames)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                }
                .padding(.horizontal, Theme.Spacing.small)
                .padding(.vertical, Theme.Spacing.tight)
                .frame(width: 280, alignment: .leading)
                .background(Color(nsColor: .windowBackgroundColor),
                            in: RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
            }
            .help("拖动排序")
            .accessibilityLabel("拖动排序")
    }
    #endif
}

/// The queue rows' right-click menu, mirroring the song rows' actions
/// (`TrackRow`) plus removing the row from the queue. Shared by the desktop
/// queue panel and the iPad inline queue.
struct QueueTrackContextMenuItems: View {
    let track: Track
    let isCurrent: Bool
    var upcomingIndex: Int?
    let onOpenDestination: (Destination) -> Void
    /// Exact play action for rows outside the upcoming list (history);
    /// nil keeps the upcoming/first-occurrence behaviour.
    var onPlay: (() -> Void)? = nil
    /// History rows are already played, so they offer no queue removal.
    var showsRemove: Bool = true
    var historyEntry: PlaybackHistoryEntry? = nil

    private var player: PlayerService { .shared }

    var body: some View {
        if isCurrent {
            Button("正在播放") {}
                .disabled(true)
        } else {
            Button("播放") {
                if let onPlay { onPlay() }
                else if let upcomingIndex { player.jumpToUpcoming(at: upcomingIndex, matching: track.id) }
                else { player.jumpTo(track) }
            }
            Button("下一首播放") { player.addToPlayNext(track) }
        }
        TrackDownloadActions(track: track)
        let provider = AccountStore.shared.provider(for: track)
        if provider.supportsFavoriteChanges || provider.supports(.playlistTrackAddition) {
            Button("收藏…") { AddToPlaylistPresenter.shared.track = track }
        }
        Divider()
        if isCurrent, let playlistID = player.source.playlistID {
            Button("前往来源歌单") { onOpenDestination(.playlist(playlistID)) }
        }
        if track.album.id != 0 {
            Button("查看专辑") { onOpenDestination(.album(track.album.id)) }
        }
        ForEach(track.artists.filter { $0.id != 0 && !$0.name.isEmpty }.prefix(3)) { artist in
            Button("查看歌手：\(artist.name)") { onOpenDestination(.artist(artist.id)) }
        }
        Divider()
        if let url = track.musicShareURL {
            Button("复制链接") {
                Platform.copyToPasteboard(string: url.absoluteString)
                ToastCenter.shared.show(String(localized: "链接已复制"))
            }
            ShareLink(item: url) { Text("分享") }
        }
        if let historyEntry {
            Divider()
            Button("删除历史记录", role: .destructive) {
                LocalPlaybackHistory.shared.remove(historyEntry)
            }
        }
        if !isCurrent, showsRemove {
            Divider()
            Button("从播放队列移除", role: .destructive) {
                if let upcomingIndex { player.removeUpcoming(at: upcomingIndex, matching: track.id) }
                else { player.removeFromUpcoming(track) }
            }
        }
    }
}
