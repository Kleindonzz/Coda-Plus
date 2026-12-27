import SwiftUI

/// The player bar's second line: the artist (or artist — album) normally,
/// the current lyric line while 底栏歌词 is on. The line follows the shared
/// lyrics cursor, so it stays in step with the player page and the desktop
/// lyrics, and falls back to `fallback` before the first line, between
/// songs, and whenever the song has no timed lyrics. The height is fixed
/// by the caller, so a line change never resizes the bar.
struct PlayerBarLyricSubtitle: View {
    /// Shown whenever no lyric line is current.
    let fallback: String
    var font: Font
    var fallbackColor: Color
    /// Lyrics read a step stronger than the artist line they replace.
    var lyricColor: Color = .primary.opacity(0.85)
    var height: CGFloat

    @ObservedObject private var player = PlayerService.shared
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The line the cursor is on, read from the same synchronized lines the
    /// cursor indexes so the two can never disagree about which line it is.
    private var currentLine: TimedLyricLine? {
        guard settings.showBottomBarLyrics, player.hasCurrentTrack,
              let lyrics = player.lyrics,
              let index = lyricsCursor.activeIndex else { return nil }
        let lines = lyrics.synchronizedLines
        guard lines.indices.contains(index) else { return nil }
        let line = lines[index]
        return line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : line
    }

    var body: some View {
        let line = currentLine
        // Line ids repeat across songs, so the track is part of the identity.
        let identity = line.map { "lyric:\(player.currentTrack?.id ?? 0):\($0.id)" } ?? "fallback"
        ZStack(alignment: .leading) {
            Text(line?.text ?? fallback)
                .font(line == nil ? font : font.weight(.medium))
                .foregroundStyle(line == nil ? fallbackColor : lyricColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                // A new line rises into place as the old one leaves upward;
                // the fallback keeps one identity, so artist changes on a
                // track switch swap in place instead of sliding.
                .id(identity)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
        }
        .frame(height: height)
        .clipped()
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.35),
                   value: identity)
        // VoiceOver keeps hearing the artist; the lyric is a visual line.
        .accessibilityLabel(fallback)
    }
}

/// Window-owned chrome delegates all content and sizing to the shared dock.
#if os(macOS)
struct PlayerBar: View {
    var body: some View {
        DockedPlayerBar()
            .modifier(DesktopFloatingSurface())
            .modifier(NowPlayingZoomSourceReporter(cornerRadius: 26))
            .padding(.horizontal, Theme.Layout.playerBarHorizontalMargin)
            .padding(.bottom, Theme.Layout.playerBarBottomMargin)
    }
}

#endif

/// Apple Music-inspired adaptive center player capsule inside `LandscapeChromeBar`
/// for Mac and iPad wide windows:
/// - Left: Shuffle / Previous / Play-Pause / Next / Repeat transport cluster
/// - Center: Artwork + Title ★ / Artist — Album + inline controls + slim bottom scrubber line
/// - Right: Lyrics / Queue / AirPlay-Device / Volume utility cluster
/// Gracefully collapses secondary clusters at narrower window widths.
struct AdaptiveCapsulePlayerBar: View {
    var transitionNamespace: Namespace.ID? = nil

    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager
    #if os(iOS)
    @State private var favoriteSheetTrack: Track?
    /// Set by the swipe-to-skip drag so its release does not also tap
    /// through to the player page (see TrackSwipeBarModifier).
    @State private var suppressBarTap = false
    /// Global frame of the whole capsule, for the long-press popup's
    /// in-place scaled replica, and its one-presentation-per-touch latch.
    @State private var capsuleFrame = CGRect.zero
    @State private var capsuleMenuPresentedForTouch = false
    @State private var suppressGeneration = 0
    #endif

    private var orderActive: Bool {
        #if os(macOS)
        player.queueOrder != .listed
        #else
        player.shuffleEnabled
        #endif
    }

    private func cycleOrder() {
        #if os(macOS)
        player.cycleQueueOrder()
        #else
        player.toggleShuffle()
        #endif
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let usesAppleMusicSplit = width >= 420
            let showsFullTransport = width >= 520
            let showsPanelButtons = width >= 480
            let showsDesktopLyricsInline = width >= 600
            HStack(spacing: usesAppleMusicSplit ? 4 : 8) {
                if usesAppleMusicSplit {
                    leftTransportCluster(showsOrderAndRepeat: showsFullTransport)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.trailing, 8)
                    centerTrackDisplay(
                        showsInlineMore: true,
                        showsDesktopLyrics: showsDesktopLyricsInline,
                        showsPlaybackControlsInMenu: !showsFullTransport,
                        showsPlaybackPanelsInMenu: !showsPanelButtons
                    )
                    .frame(maxWidth: .infinity)
                    rightUtilityCluster(showsPanelButtons: showsPanelButtons)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    centerTrackDisplay(
                        showsInlineMore: false,
                        showsDesktopLyrics: false,
                        showsPlaybackControlsInMenu: true,
                        showsPlaybackPanelsInMenu: true
                    )
                    .frame(maxWidth: .infinity)
                    compactTrailingControls(showsMore: width >= 310)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, usesAppleMusicSplit ? 14 : 12)
            .frame(width: width, height: LandscapeChromeBar.height)
            #if os(iOS)
            // Swipe left/right on the capsule to skip tracks. The bottom
            // strip is the scrubber's, so drags starting there never skip;
            // tap and long-press menu are unaffected.
            .modifier(TrackSwipeBarModifier(
                isEnabled: player.hasCurrentTrack,
                canGoPrevious: PlaybackAdvancePlan.previousIndex(
                    queueCount: player.activeQueue.count, currentIndex: player.currentIndex,
                    isFM: player.isFMMode, repeatMode: player.repeatMode) != nil,
                excludedBottomStrip: 12,
                barHeight: LandscapeChromeBar.height,
                suppressTap: $suppressBarTap,
                onPrevious: player.previous,
                onNext: player.next
            ))
            #endif
        }
        .frame(height: LandscapeChromeBar.height)
        .blocksTouchPassThrough(in: Capsule())
        .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true, isZoomSource: transitionNamespace != nil))
        .modifier(CapsuleZoomSource(namespace: transitionNamespace))
        #if os(macOS)
        // iOS is tap-only: no swipe-up-to-expand, so a diagonal
        // swipe-to-skip can never open the player page.
        .simultaneousGesture(expandGesture)
        #endif
        #if os(iOS)
        .sheet(item: $favoriteSheetTrack) { AddToPlaylistSheet(track: $0) }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("widePlayerCapsule")
        #if os(iOS)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: PlayerCapsuleFrameKey.self,
                                       value: proxy.frame(in: .global))
            }
        }
        .onPreferenceChange(PlayerCapsuleFrameKey.self) { capsuleFrame = $0 }
        #endif
    }

    #if os(iOS)
    /// Long-press on the center display presents the custom capsule
    /// popup: whole capsule scaled in place over frost, menu above it
    /// (see PlayerCapsuleMenuPresenter). Sequenced with a zero-distance
    /// drag so the tap under the same touch stays suppressed until
    /// shortly after release.
    private var capsuleLongPressGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.45, maximumDistance: 12)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                if case .first(true) = value {
                    presentCapsuleMenu()
                }
            }
            .onEnded { _ in
                capsuleMenuPresentedForTouch = false
                suppressGeneration += 1
                let generation = suppressGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if suppressGeneration == generation { suppressBarTap = false }
                }
            }
    }

    private func presentCapsuleMenu() {
        guard !capsuleMenuPresentedForTouch,
              let track = player.currentTrack,
              capsuleFrame != .zero else { return }
        capsuleMenuPresentedForTouch = true
        suppressBarTap = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        var replica = self
        replica.transitionNamespace = nil
        PlayerCapsuleMenuPresenter.shared.present(
            track: track, sourceFrame: capsuleFrame,
            replicaDrawsBackground: true
        ) {
            AnyView(replica)
        }
    }
    #endif

    // MARK: - Left transport cluster (Apple Music style)

    private func leftTransportCluster(showsOrderAndRepeat: Bool) -> some View {
        HStack(spacing: 2) {
            if showsOrderAndRepeat {
                AppleMusicPillIconButton(
                    icon: player.isFMMode ? "trash" : "shuffle",
                    label: player.isFMMode ? "不喜欢" : "随机播放",
                    size: 13.5,
                    active: !player.isFMMode && orderActive,
                    disabled: !player.hasCurrentTrack
                ) {
                    if player.isFMMode { player.fmTrash() } else { cycleOrder() }
                }
            }
            PlayerTransportButton(icon: "backward.fill", label: "上一首", size: 17,
                                  width: 32, tint: .primary, height: 36,
                                  disabled: !player.hasCurrentTrack || player.isFMMode,
                                  action: player.previous)
            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: 21, width: 34, tint: .primary, height: 36,
                                  action: player.togglePlayPause)
                .disabled(!player.hasCurrentTrack)
                .opacity(player.hasCurrentTrack ? 1 : 0.4)
                .accessibilityIdentifier("iPadPlayPauseButton")
            PlayerTransportButton(icon: "forward.fill", label: "下一首", size: 17,
                                  width: 32, tint: .primary, height: 36,
                                  disabled: !player.hasCurrentTrack,
                                  action: player.next)
            if showsOrderAndRepeat {
                AppleMusicPillIconButton(
                    icon: player.repeatMode == .one ? "repeat.1" : "repeat",
                    label: "循环模式",
                    size: 13.5,
                    active: player.repeatMode != .off,
                    disabled: !player.hasCurrentTrack || player.isFMMode
                ) {
                    player.cycleRepeatMode()
                }
            }
        }
        .frame(height: LandscapeChromeBar.height)
    }

    // MARK: - Center track display + slim bottom progress bar

    private func centerTrackDisplay(
        showsInlineMore: Bool,
        showsDesktopLyrics: Bool,
        showsPlaybackControlsInMenu: Bool,
        showsPlaybackPanelsInMenu: Bool
    ) -> some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 4) {
                HStack(spacing: 9) {
                    Button(action: openNowPlayingFromTap) {
                        CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128))
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                            )
                            .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(nowPlayingAccessibilityLabel)
                    .accessibilityHint("打开正在播放")
                    .accessibilityIdentifier("iPadOpenNowPlaying")

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Button(action: openNowPlayingFromTap) {
                                Text(player.currentTrack?.name ?? String(localized: "未在播放"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)

                            if let track = player.currentTrack {
                                inlineFavoriteStar(for: track)
                            }
                        }

                        Button(action: openNowPlayingFromTap) {
                            PlayerBarLyricSubtitle(
                                fallback: subtitleText,
                                font: .system(size: 11.5),
                                fallbackColor: .secondary,
                                height: 15
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.bottom, 5)

                #if os(macOS)
                if showsInlineMore, showsDesktopLyrics {
                    AppleMusicPillIconButton(
                        icon: "inset.filled.bottomthird.square",
                        label: "桌面歌词",
                        size: 16.5,
                        active: settings.showDesktopLyrics,
                        inactiveOpacity: 0.65,
                        disabled: !player.hasCurrentTrack
                    ) {
                        settings.showDesktopLyrics.toggle()
                    }
                }
                #endif

                if showsInlineMore {
                    moreMenuButton(
                        showsPlaybackControls: showsPlaybackControlsInMenu,
                        showsPlaybackPanels: showsPlaybackPanelsInMenu
                    )
                }
            }
            .frame(height: LandscapeChromeBar.height)

            AppleMusicCapsuleScrubber()
                .padding(.bottom, 2)
                .disabled(!player.hasCurrentTrack)
                .opacity(player.hasCurrentTrack ? 1 : 0.3)
        }
        .frame(height: LandscapeChromeBar.height)
        #if os(iOS)
        .simultaneousGesture(capsuleLongPressGesture)
        #else
        // macOS: right-click. Same menu as the ellipsis button.
        .contextMenu {
            if let track = player.currentTrack {
                NowPlayingTrackMoreMenuContents(track: track, usesPortraitStyle: false)
            }
        }
        #endif
    }

    private var subtitleText: String {
        guard let track = player.currentTrack else { return "Coda" }
        let artist = track.artistNames
        let album = track.album.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty, !album.isEmpty {
            return "\(artist) — \(album)"
        }
        return artist.isEmpty ? (album.isEmpty ? "Coda" : album) : artist
    }

    @ViewBuilder
    private func inlineFavoriteStar(for track: Track) -> some View {
        let liked = account.isLiked(track.id)
        let provider = account.provider(for: track)
        let canCollect = provider.supportsFavoriteChanges || provider.supports(.playlistTrackAddition)
        if canCollect {
            Button {
                #if os(macOS)
                AddToPlaylistPresenter.shared.track = track
                #else
                favoriteSheetTrack = track
                #endif
            } label: {
                Image(systemName: liked ? "star.fill" : "star")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(liked ? Color(red: 0.96, green: 0.75, blue: 0.14) : Color.secondary.opacity(0.6))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收藏")
            .accessibilityValue(liked ? "已收藏到「我喜欢」" : "")
            #if os(macOS)
            .help(String(localized: "收藏"))
            #endif
        }
    }

    @ViewBuilder
    private func moreMenuButton(showsPlaybackControls: Bool, showsPlaybackPanels: Bool) -> some View {
        if let track = player.currentTrack {
            NowPlayingTrackMoreMenu(
                track: track,
                tint: .primary,
                accessibilityID: "iPadDockMoreMenu",
                showsLyricsAdjustment: false,
                showsPlaybackControls: showsPlaybackControls,
                showsPlaybackPanels: showsPlaybackPanels,
                compactButtonSize: 32
            )
            .frame(width: 32, height: 36)
        } else {
            Image(systemName: "ellipsis")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 36)
                .opacity(0.4)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Right utility cluster (Lyrics / Queue / AirPlay / Volume)

    private func rightUtilityCluster(showsPanelButtons: Bool) -> some View {
        HStack(spacing: 4) {
            if showsPanelButtons {
                AppleMusicPillIconButton(
                    icon: "quote.bubble",
                    label: "歌词",
                    size: 16.5,
                    active: player.activePanel == .lyrics,
                    disabled: !player.hasCurrentTrack
                ) {
                    player.activePanel = player.activePanel == .lyrics ? nil : .lyrics
                }
                AppleMusicPillIconButton(
                    icon: "list.bullet",
                    label: "播放列表",
                    size: 16.5,
                    active: player.activePanel == .queue,
                    disabled: !player.hasCurrentTrack || player.isFMMode
                ) {
                    player.activePanel = player.activePanel == .queue ? nil : .queue
                }
            }
            CurrentPlaybackDeviceButton(
                showsName: false,
                tint: .primary,
                iconSize: 16.5,
                controlWidth: 32,
                controlHeight: 36,
                iconHorizontalOffset: 0
            )
            #if os(macOS)
            VolumeControl(controlWidth: 32, filled: true)
            #endif
        }
        .frame(height: LandscapeChromeBar.height)
    }

    // MARK: - Compact fallback controls (narrow wide windows 760–880pt)

    private func compactTrailingControls(showsMore: Bool) -> some View {
        HStack(spacing: 0) {
            PlayerTransportButton(icon: "backward.fill", label: "上一首", size: 17,
                                  width: 32, tint: .primary, height: 36,
                                  disabled: !player.hasCurrentTrack || player.isFMMode,
                                  action: player.previous)
            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: 19, width: 32, tint: .primary, height: 36,
                                  action: player.togglePlayPause)
                .disabled(!player.hasCurrentTrack)
                .opacity(player.hasCurrentTrack ? 1 : 0.4)
                .accessibilityIdentifier("iPadPlayPauseButton")
            PlayerTransportButton(icon: "forward.fill", label: "下一首", size: 17,
                                  width: 32, tint: .primary, height: 36,
                                  disabled: !player.hasCurrentTrack,
                                  action: player.next)
            if showsMore {
                moreMenuButton(showsPlaybackControls: true, showsPlaybackPanels: true)
            }
        }
    }

    private var nowPlayingAccessibilityLabel: String {
        let title = player.currentTrack?.name ?? String(localized: "正在播放")
        guard let artist = player.currentTrack?.artistNames, !artist.isEmpty else { return title }
        return "\(title)，\(artist)"
    }

    #if os(macOS)
    private var expandGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onEnded { value in
                guard value.translation.height < -24 || value.predictedEndTranslation.height < -60 else { return }
                showNowPlaying()
            }
    }
    #endif

    /// Tap entry point: a horizontal swipe-to-skip ends with the touch
    /// still inside these buttons, so swallow that release instead of
    /// opening the player page.
    private func openNowPlayingFromTap() {
        #if os(iOS)
        if suppressBarTap {
            suppressBarTap = false
            return
        }
        #endif
        showNowPlaying()
    }

    private func showNowPlaying() {
        guard player.hasCurrentTrack else { return }
        #if os(iOS)
        if #available(iOS 18.0, *) {
            player.showNowPlaying = true
        } else {
            withAnimation(NowPlayingPresentationMetrics.presentationAnimation) {
                player.showNowPlaying = true
            }
        }
        #else
        withAnimation(AppAnimation.smooth) { player.showNowPlaying = true }
        #endif
    }

    private struct CapsuleZoomSource: ViewModifier {
        let namespace: Namespace.ID?
        func body(content: Content) -> some View {
            #if os(iOS)
            content.nowPlayingTransitionSource(in: namespace)
            #else
            content.modifier(NowPlayingZoomSourceReporter(cornerRadius: LandscapeChromeBar.height / 2))
            #endif
        }
    }
}

/// Monochrome pill icon control matching the detail now-playing page's
/// selected style (primary glyph + soft rounded-rectangle backing).
private struct AppleMusicPillIconButton: View {
    let icon: String
    let label: LocalizedStringKey
    var size: CGFloat = 15
    var active = false
    var inactiveOpacity: Double = 0.85
    var disabled = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .modifier(PlayerSymbolTransition(symbol: icon))
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(active ? 1 : inactiveOpacity))
                .frame(width: 30, height: 30)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(
                            active ? 0.14 : (hovering && !disabled ? 0.07 : 0)
                        ))
                }
                .frame(width: 32, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        #if os(macOS)
        .onHover { hovering = $0 }
        .help(label)
        #endif
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: active)
        .accessibilityLabel(label)
        .accessibilityValue(active ? "已开启" : "")
    }
}

/// Ultra-slim interactive progress bar running directly along the bottom of the
/// center track block, matching Apple Music's floating pill scrubber.
private struct AppleMusicCapsuleScrubber: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var clock = PlayerService.shared.clock
    @ObservedObject private var windowVisibility = MainWindowVisibility.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var isDragging = false
    @State private var isHovering = false
    @State private var dragProgress: Double = 0
    @State private var dragDuration: TimeInterval = 0
    @State private var dragTrackID: Int?
    @State private var tick: UInt = 0

    private var updatesContinuously: Bool {
        player.isPlaying && !player.isBuffering && !isDragging && !player.showNowPlaying
            && windowVisibility.isVisible && scenePhase != .background
    }

    var body: some View {
        let _ = tick
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let duration = isDragging ? dragDuration : player.duration
            let position = isDragging ? dragProgress : player.livePlaybackTime
            let elapsed = position.isFinite ? max(position, 0) : clock.progress
            let fraction = duration.isFinite && duration > 0 ? min(max(elapsed / duration, 0), 1) : 0
            let railHeight: CGFloat = (isDragging || isHovering) ? 4 : 2.5

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: railHeight)
                Capsule()
                    .fill(isDragging ? Color.primary : Color.primary.opacity(0.75))
                    .frame(width: width * fraction, height: railHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            #if os(macOS)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
            }
            .gesture(scrubGesture(width: width, minimumDistance: 0))
            #else
            // On iPadOS 16, requiring a brief horizontal drag prevents the
            // bottom strip from stealing finger taps aimed at the track title.
            .gesture(scrubGesture(width: width, minimumDistance: 6))
            #endif
            .task(id: TickKey(running: updatesContinuously, width: Int(width))) {
                guard updatesContinuously else { return }
                let interval = max(0.15, min(0.5, (player.duration > 0 ? player.duration / width : 0.25)))
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled else { return }
                    self.tick &+= 1
                }
            }
        }
        .frame(height: 8)
        .onChange(of: player.currentTrack?.id) { _ in
            if isDragging { cancelScrub() }
        }
        .onDisappear { if isDragging { cancelScrub() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
    }

    private struct TickKey: Hashable {
        let running: Bool
        let width: Int
    }

    private func scrubGesture(width: CGFloat, minimumDistance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance)
            .onChanged { value in
                if !isDragging {
                    guard player.duration.isFinite, player.duration > 0 else { return }
                    dragDuration = player.duration
                    dragTrackID = player.currentTrack?.id
                    isDragging = true
                    player.isScrubbing = true
                }
                guard dragTrackID == player.currentTrack?.id else {
                    cancelScrub()
                    return
                }
                let fraction = min(max(value.location.x / width, 0), 1)
                dragProgress = Double(fraction) * dragDuration
            }
            .onEnded { value in
                if isDragging, dragTrackID == player.currentTrack?.id {
                    let fraction = min(max(value.location.x / width, 0), 1)
                    player.seek(to: Double(fraction) * dragDuration)
                }
                cancelScrub()
            }
    }

    private func cancelScrub() {
        isDragging = false
        player.isScrubbing = false
        dragTrackID = nil
    }
}

/// One row on Mac and iPad, fitted to the space remaining beside the sidebar.
private struct DockedPlayerBar: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        GeometryReader { proxy in
            let showsProgress = proxy.size.width >= Theme.Layout.playerBarProgressMinimumWidth
            HStack(spacing: Theme.Spacing.component) {
                trackSummary
                    .frame(maxWidth: showsProgress ? 180 : .infinity, alignment: .leading)
                if showsProgress {
                    ScrubberLane()
                        .frame(minWidth: 140, maxWidth: .infinity)
                        .disabled(!player.hasCurrentTrack)
                        .opacity(player.hasCurrentTrack ? 1 : 0.4)
                }
                controls(showsPanelControls: proxy.size.width >= 640)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 16)
            .frame(width: proxy.size.width, height: Theme.Layout.playerBarHeight)
        }
        .frame(height: Theme.Layout.playerBarHeight)
        .accessibilityElement(children: .contain)
    }

    private var trackSummary: some View {
        Button {
            guard player.hasCurrentTrack else { return }
            #if os(iOS)
            if #available(iOS 18.0, *) {
                player.showNowPlaying = true
            } else {
                withAnimation(AppAnimation.smooth) { player.showNowPlaying = true }
            }
            #else
            withAnimation(AppAnimation.smooth) { player.showNowPlaying = true }
            #endif
        } label: {
            HStack(spacing: Theme.Spacing.control) {
                CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128))
                    .modifier(PlayerArtworkFrame(size: 40, style: .dock))
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.currentTrack?.name ?? String(localized: "未在播放"))
                        .font(Theme.Typography.trackTitle)
                        .frame(height: 18)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    PlayerBarLyricSubtitle(
                        fallback: player.currentTrack?.artistNames ?? "Coda",
                        font: Theme.Typography.secondary,
                        fallbackColor: .secondary,
                        height: 16
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // macOS: right-click; iOS: long-press. Left click still opens now playing.
        .contextMenu {
            if let track = player.currentTrack {
                NowPlayingTrackMoreMenuContents(track: track, usesPortraitStyle: false)
            }
        }
        .accessibilityHint("打开完整播放器")
        .accessibilityIdentifier("iPadOpenNowPlaying")
    }

    private func controls(showsPanelControls: Bool) -> some View {
        HStack(spacing: 0) {
            favoriteButton
            PlayerTransportButton(icon: "backward.fill", label: "上一首", size: 24,
                                  width: 44, tint: .primary, height: 44,
                                  disabled: player.isFMMode, action: player.previous)
            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: 26, width: 44, tint: .primary, height: 44,
                                  action: player.togglePlayPause)
                .accessibilityIdentifier("iPadPlayPauseButton")
            PlayerTransportButton(icon: "forward.fill", label: "下一首", size: 24,
                                  width: 44, tint: .primary, height: 44, action: player.next)
            CurrentPlaybackDeviceButton(showsName: false, tint: .primary)
            #if os(macOS)
            VolumeControl(controlWidth: 44)
            if showsPanelControls {
                PlayerTransportButton(icon: "quote.bubble", label: "歌词", size: 19,
                                      width: 44, tint: .primary, height: 44,
                                      active: player.activePanel == .lyrics) {
                    player.activePanel = player.activePanel == .lyrics ? nil : .lyrics
                }
                PlayerTransportButton(icon: "inset.filled.bottomthird.square", label: "桌面歌词", size: 19,
                                      width: 44, tint: .primary, height: 44,
                                      active: settings.showDesktopLyrics) {
                    settings.showDesktopLyrics.toggle()
                }
                PlayerTransportButton(icon: "list.bullet", label: "播放列表", size: 19,
                                      width: 44, tint: .primary, height: 44,
                                      active: player.activePanel == .queue, disabled: player.isFMMode) {
                    player.activePanel = player.activePanel == .queue ? nil : .queue
                }
            }
            #endif
            if let track = player.currentTrack {
                NowPlayingTrackMoreMenu(track: track, tint: .primary,
                                        accessibilityID: "iPadDockMoreMenu", showsLyricsAdjustment: false,
                                        showsPlaybackControls: true, showsPlaybackPanels: !showsPanelControls)
            } else {
                Image(systemName: "ellipsis")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
        }
        .disabled(!player.hasCurrentTrack)
        .opacity(player.hasCurrentTrack ? 1 : 0.4)
    }

    private var favoriteButton: some View {
        PlayerFavoriteButton(track: player.currentTrack, size: 22, side: 44)
    }
}

// MARK: - Icon button
#if os(macOS)

/// How the one queue-order control presents each state. Here rather than on
/// the enum itself so `QueueOrder` stays a pure Core type: three transports
/// (this bar, the now-playing page, the Dock menu) read the same two answers.
extension QueueOrder {
    /// The accent tint the button applies to the shuffled state carries the
    /// on/off reading; the symbol stays the same.
    var symbolName: String { "shuffle" }

    /// Tooltip / menu wording for the state the control is *in*.
    var controlHelp: LocalizedStringKey { "随机播放" }

    /// The Dock menu names both states — it is a list of them rather than
    /// a button standing in one, so `listed` gets a word of its own.
    var menuTitle: String {
        switch self {
        case .listed: return String(localized: "列表顺序")
        case .shuffled: return String(localized: "随机播放")
        }
    }
}
#endif

struct PlayerIconButton: View {
    let icon: String
    var size: CGFloat = 14
    var isActive = false
    var disabled = false
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Group {
                Image(systemName: icon)
                    .modifier(PlayerSymbolTransition(symbol: icon))
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(isActive ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
            }
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(backgroundColor)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .onHover { isHovering = $0 }
        .animation(AppAnimation.quick, value: isHovering)
    }

    private var backgroundColor: Color {
        let base: Color = colorScheme == .dark ? .white : .black
        if isHovering, !disabled { return base.opacity(0.08) }
        if isActive { return base.opacity(0.05) }
        return .clear
    }
}

/// Shared collect glyph for song rows, the full player and playback controls.
/// Filled while the song is in the platform's 「我喜欢」 list.
struct PlayerFavoriteIcon: View {
    let liked: Bool
    var size: CGFloat = 22
    var tint: Color = .primary
    var feedbackTrigger = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(systemName: "star")
                .opacity(liked ? 0 : 1)
            Image(systemName: "star.fill")
                .opacity(liked ? 1 : 0)
        }
        .font(.system(size: size, weight: .regular))
        .foregroundStyle(tint)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: liked)
        .modifier(PlayerSymbolBounce(trigger: feedbackTrigger))
        .accessibilityHidden(true)
    }
}

/// The single 「收藏」 entry: opens the song's playlists, 「我喜欢」 included.
/// `onOpen` lets the player show its side panel instead of a sheet.
struct PlayerFavoriteButton: View {
    let track: Track?
    var size: CGFloat = 22
    var side: CGFloat = 44
    var tint: Color = .primary
    var isSelected = false
    var onOpen: (() -> Void)? = nil

    var body: some View {
        PlayerFavoriteButtonBody(track: track, size: size, side: side, tint: tint,
                                 isSelected: isSelected, onOpen: onOpen)
            .id(track?.id)
    }
}

private struct PlayerFavoriteButtonBody: View {
    let track: Track?
    let size: CGFloat
    let side: CGFloat
    let tint: Color
    let isSelected: Bool
    let onOpen: (() -> Void)?
    @EnvironmentObject private var account: AccountStore
    @State private var feedbackTrigger = 0
    #if os(iOS)
    @State private var sheetTrack: Track?
    #endif

    private var canCollect: Bool {
        guard let track else { return false }
        let provider = account.provider(for: track)
        return provider.supportsFavoriteChanges || provider.supports(.playlistTrackAddition)
    }

    var body: some View {
        let liked = track.map { account.isLiked($0.id) } ?? false
        Button {
            guard let track else { return }
            if let onOpen { onOpen(); return }
            #if os(macOS)
            AddToPlaylistPresenter.shared.track = track
            #else
            sheetTrack = track
            #endif
        } label: {
            PlayerFavoriteIcon(liked: liked, size: size, tint: tint, feedbackTrigger: feedbackTrigger)
                .frame(width: side, height: side)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tint.opacity(0.16))
                            .padding(3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!canCollect)
        .onChange(of: liked) { if $0 { feedbackTrigger += 1 } }
        #if os(iOS)
        .sheet(item: $sheetTrack) { AddToPlaylistSheet(track: $0) }
        #endif
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("收藏")
        .accessibilityValue(liked ? "已收藏到「我喜欢」" : "")
        .help(String(localized: "收藏"))
    }
}

// MARK: - Like button

struct LikeButton: View {
    let track: Track
    var size: CGFloat = 13

    var body: some View {
        PlayerFavoriteButton(track: track, size: size, side: 26)
    }
}

// MARK: - Scrubber

/// Reuse the detail player's rail, time layout and seek handling on the dock.
struct ScrubberLane: View {
    var body: some View {
        NowPlayingScrubber(showsRemainingTime: true, tint: .primary, showsQualityControl: false, alignsWithTrackSummary: true)
            .frame(maxWidth: 460)
    }
}

/// The system-volume adapter supplies its observed level on iOS.
struct PlayerVolumeIcon: View {
    let volume: Double
    var size: CGFloat = 15

    private var symbol: String {
        switch volume {
        case ...0.001: return "speaker.slash.fill"
        case ..<0.35: return "speaker.wave.1.fill"
        case ..<0.7: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size))
            .modifier(PlayerSymbolTransition(symbol: symbol))
            .frame(width: 22)
            .accessibilityHidden(true)
    }
}

// MARK: - Volume

struct VolumeControl: View {
    var controlWidth: CGFloat = 26
    var filled = false
    @EnvironmentObject private var player: PlayerService
    @State private var showPopover = false

    var body: some View {
        Group {
            if controlWidth == 44 {
                PlayerTransportButton(icon: volumeIcon, label: "音量", size: 19,
                                      width: 44, tint: .primary, height: 44) {
                    showPopover.toggle()
                }
            } else if controlWidth >= 32 {
                AppleMusicPillIconButton(icon: volumeIcon, label: "音量", size: 16.5) {
                    showPopover.toggle()
                }
            } else {
                PlayerIconButton(icon: volumeIcon, size: 13) { showPopover.toggle() }
            }
        }
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            VolumeSlider()
                .padding(.vertical, 12)
                .padding(.horizontal, 10)
        }
        .help("音量")
    }

    private var volumeIcon: String {
        let base: String = switch player.volume {
        case 0: "speaker.slash"
        case ..<0.4: "speaker.wave.1"
        case ..<0.75: "speaker.wave.2"
        default: "speaker.wave.3"
        }
        return filled ? "\(base).fill" : base
    }
}

struct VolumeSlider: View {
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        PlayerSlider(
            fraction: Double(player.volume), axis: .vertical, fillColor: .primary,
            trackColor: .primary.opacity(NowPlayingSliderStyle.trackOpacity),
            onChanged: { player.volume = Float($0) },
            onEnded: { player.volume = Float($0) }
        )
        .frame(width: 22, height: 110)
    }

}

#if os(iOS)
/// Align the window-owned dock with the detail column without making the
/// navigation hierarchy observe every split-view geometry update.
struct IPadMainColumnPlayerBar: View {
    @ObservedObject var geometry: MainColumnGeometry

    var body: some View {
        Group {
            // A zero-width proposal still lets the fixed-size transport
            // buttons draw outside the window during the first scene layout.
            if geometry.layout.width > 0 {
                IPadDockedPlayerBar()
                    // Preserve artwork and native controls across rotation;
                    // changing identity on every width update flashes the dock.
                    .transaction { $0.animation = nil }
                    .padding(.horizontal, Theme.Layout.iPadPlayerBarHorizontalMargin)
                    .padding(.bottom, Theme.Layout.iPadPlayerBarBottomMargin)
                    .frame(width: geometry.layout.width)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

/// Same shape and contrast rules on supported iPadOS versions; the OS only
/// changes the material implementation.
struct IPadFloatingSurface: ViewModifier {
    var isZoomSource = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Layout.iPadChromeCornerRadius, style: .continuous)
        // Sidebar, back button and dock all float over the page.
        content
            .blocksTouchPassThrough(in: shape)
            .modifier(FloatingGlassSurface(shape: shape, isZoomSource: isZoomSource))
    }
}

/// A floating playback surface shared by all iPad destinations.
struct IPadDockedPlayerBar: View {
    @Environment(\.nowPlayingTransitionNamespace) private var transitionNamespace

    var body: some View {
        DockedPlayerBar()
            .modifier(IPadFloatingSurface(isZoomSource: transitionNamespace != nil))
            .nowPlayingTransitionSource(in: transitionNamespace)
            .accessibilityIdentifier("iPadPlayerDock")
    }
}

#endif

/// One transport row for iPhone and iPad, in either orientation.
struct PlayerTransportControls: View {
    @EnvironmentObject private var player: PlayerService
    let width: CGFloat
    var height: CGFloat = 64
    /// The split player lets glyphs grow with its cover.
    var maxGlyphScale: CGFloat = 1

    private var glyphScale: CGFloat { min(maxGlyphScale, width / 280) }

    private var orderIcon: String {
        #if os(macOS)
        player.queueOrder.symbolName
        #else
        "shuffle"
        #endif
    }

    private var orderActive: Bool {
        #if os(macOS)
        player.queueOrder != .listed
        #else
        player.shuffleEnabled
        #endif
    }

    private func cycleOrder() {
        #if os(macOS)
        player.cycleQueueOrder()
        #else
        player.toggleShuffle()
        #endif
    }

    var body: some View {
        HStack(spacing: 0) {
            PlayerTransportButton(
                icon: player.isFMMode ? "trash" : orderIcon,
                label: player.isFMMode ? "不喜欢" : "随机播放",
                size: 17 * glyphScale, width: width / 5, height: height,
                active: !player.isFMMode && orderActive
            ) {
                if player.isFMMode { player.fmTrash() } else { cycleOrder() }
            }
            PlayerTransportButton(icon: "backward.fill", label: "上一首", size: 28 * glyphScale,
                                  width: width / 5, height: height, disabled: player.isFMMode, action: player.previous)
            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: 40 * glyphScale, width: width / 5, height: height,
                                  action: player.togglePlayPause)
                .accessibilityIdentifier("iPadPlayPauseButton")
            PlayerTransportButton(icon: "forward.fill", label: "下一首", size: 28 * glyphScale,
                                  width: width / 5, height: height, action: player.next)
            PlayerTransportButton(icon: player.repeatMode == .one ? "repeat.1" : "repeat",
                                  label: "循环模式", size: 17 * glyphScale, width: width / 5, height: height,
                                  active: player.repeatMode != .off, disabled: player.isFMMode,
                                  action: player.cycleRepeatMode)
        }
    }
}

enum PlayerControlAppearance {
    static let tint: Color = .white
    static let barTint: Color = .primary
}

/// Shared transport appearance for full and docked playback controls.
struct PlayerTransportButton: View {
    let icon: String
    let label: String
    var size: CGFloat = 28
    let width: CGFloat
    var tint: Color = PlayerControlAppearance.tint
    var height: CGFloat = 64
    var active = false
    var disabled = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .modifier(PlayerSymbolTransition(symbol: icon))
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: width, height: height)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(tint.opacity(active ? 0.14 : 0))
                        .frame(width: min(width, size + 16), height: min(height, size + 12))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerTransportButtonStyle(diameter: min(width, height, size + 16), tint: tint))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: active)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(Text(label))
        .accessibilityValue(active ? "已开启" : "")
    }
}

struct PlayerPlayPauseButton: View {
    let isPlaying: Bool
    let isLoading: Bool
    var size: CGFloat = 40
    let width: CGFloat
    var tint: Color = PlayerControlAppearance.tint
    var height: CGFloat = 64
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isLoading {
                    ProgressView().tint(tint)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: size, weight: .semibold))
                        .modifier(PlayerSymbolTransition(symbol: isPlaying ? "pause.fill" : "play.fill"))
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .foregroundStyle(tint)
        }
        .buttonStyle(PlayerTransportButtonStyle(diameter: min(width, height, size + 16), tint: tint))
        .accessibilityLabel(isLoading ? "正在加载" : (isPlaying ? "暂停" : "播放"))
    }
}
