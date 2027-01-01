import SwiftUI

/// The served-quality badge under the scrubber. Tapping it pops up the
/// quality tiers (highest first, down to 标准) with 音源优选 below them;
/// picking a tier switches the current song to it. While AutoMix hands
/// over to the next song, the badge gives way to MeloX's 混音中 status pill.
struct NowPlayingQualityControl: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var autoMix = PlayerService.shared.autoMixStatus
    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var downloadProgress = DownloadManager.shared.progress
    @ObservedObject private var cacheProgress = QualityCacheProgress.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsOptions = false
    /// The current song's local copies by tier raw value, for the panel's
    /// checkmarks and real file sizes; `localTrackID` says whose they are.
    @State private var localCopies: [String: LocalCopy] = [:]
    @State private var localTrackID: Int?

    /// A file already on this device at one tier: a download, or the
    /// playback cache's copy when there is no download at that tier.
    private struct LocalCopy: Sendable {
        let byteCount: Int64
        let isDownload: Bool
    }

    private var currentQuality: AudioQuality? {
        player.servedQuality.flatMap(AudioQuality.init(rawValue:))
    }

    private var title: String {
        // KuGou can resolve a playable stream without reporting its encoding.
        // Keep the control available without presenting the preference as fact.
        if player.audioQualityBadgeState == nil, player.currentTrack != nil {
            return String(localized: "音质")
        }
        switch player.audioQualityBadgeState {
        case .quality(let level):
            return AudioQuality(rawValue: level).map(qualityTitle) ?? String(localized: "音质")
        case .externalSource:
            return currentQuality.map(qualityTitle) ?? String(localized: "音质")
        case nil:
            return ""
        }
    }

    /// The unified name alone: the badge is short, and every platform's
    /// tier reads the same here.
    private func qualityTitle(_ quality: AudioQuality) -> String {
        quality.displayName
    }

    private var badgeQuality: AudioQuality? {
        switch player.audioQualityBadgeState {
        case .quality(let level): return AudioQuality(rawValue: level)
        case .externalSource: return currentQuality
        case nil: return nil
        }
    }

    var body: some View {
        ZStack {
            if autoMix.isActive {
                AutoMixStatusPill(status: autoMix)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else if !title.isEmpty {
                // Keep the trigger separate from the scrubber gesture.
                qualityButton
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: autoMix.isActive)
    }

    /// The scrubber row's coordinate space, in which `visibleFrame` is reported.
    static let rowSpace = "nowPlayingScrubberRow"
    /// The overlay slot the badge is centred in at the row's bottom edge.
    static let slotSize = CGSize(width: 148, height: 24)

    /// The drawn capsule's frame in `rowSpace`, so the scrubber row's finger
    /// fallback can match the visible badge exactly.
    var visibleFrame: Binding<CGRect>? = nil
    /// Set by the scrubber row's finger fallback (iOS 16) to pop the options.
    var optionsRequest: Binding<Bool>? = nil

    /// Opens 音源优选 for the current track (the last entry in the quality
    /// options pop-up).
    @MainActor static func openSourcePicker(player: PlayerService) {
        // The 混音中 status is not a control: nothing may open 音源优选
        // through it mid-hand-over.
        guard let track = player.currentTrack, !player.isSwitchingAudioQuality,
              !player.autoMixStatus.isActive else { return }
        MeteredDownloadCenter.shared.playbackSourceRequest = DownloadSourceRequest(track: track)
    }

    /// Reference-style quality pop-up shared by iOS and macOS: platform
    /// header, one capsule row per tier (标准 up to 母带), the playing
    /// tier as a white capsule, a checkmark on every tier already on
    /// this device (downloaded or cached, with its real file size), the
    /// estimated size elsewhere, live download/cache progress while a
    /// tier is on its way, and 切换音源 at the bottom. Picking a tier
    /// switches the current song to it right away.
    #if os(iOS)
    private var optionRowHeight: CGFloat { 44 }
    private var optionFontSize: CGFloat { 16 }
    #else
    private var optionRowHeight: CGFloat { 36 }
    private var optionFontSize: CGFloat { 13 }
    #endif

    /// The serving source's name: an external source when one is playing,
    /// else the song's own platform.
    private var sourceName: String {
        player.externalSource ?? player.currentTrack?.provider.name ?? String(localized: "音质")
    }

    /// Estimated size from the song's length and the tier's typical
    /// bitrate; the panel labels it 约, never as an exact figure.
    private func sizeText(_ quality: AudioQuality) -> String? {
        let seconds = player.duration > 0 ? player.duration : (player.currentTrack?.duration ?? 0)
        guard seconds > 0 else { return nil }
        let kbps: Double
        switch quality {
        case .standard: kbps = 128
        case .higher: kbps = 192
        case .exhigh: kbps = 320
        case .lossless: kbps = 1_700
        case .hires: kbps = 3_000
        case .jyeffect: kbps = 2_280
        case .sky: kbps = 890
        case .jymaster: kbps = 5_340
        }
        let megabytes = kbps * seconds / 8_000
        return String(localized: "约 \(megabytes.formatted(.number.precision(.fractionLength(1)))) MB")
    }

    /// The local copy at a tier, once the panel has read the current
    /// song's files; nil for another song's leftovers.
    private func localCopy(_ quality: AudioQuality) -> LocalCopy? {
        guard localTrackID == player.currentTrack?.id else { return nil }
        return localCopies[quality.rawValue]
    }

    /// A local tier's real size, never the estimate.
    private func localSizeText(_ copy: LocalCopy) -> String {
        ByteCountFormatter.string(fromByteCount: copy.byteCount, countStyle: .file)
    }

    /// One row's transfer state: a short label, the fraction when the
    /// transfer knows its size, and whether a spinner stands in for a
    /// fraction it does not know yet.
    private struct RowProgress {
        let label: String
        let fraction: Double?
        let isActive: Bool
    }

    private static func percent(_ fraction: Double) -> Int {
        Int((min(max(fraction, 0), 1) * 100).rounded())
    }

    /// The current song's download at a tier first, then its cache
    /// transfer (see `QualityCacheProgress`); nil when neither is moving.
    private func rowProgress(_ quality: AudioQuality) -> RowProgress? {
        guard let trackID = player.currentTrack?.id else { return nil }
        if let job = downloads.jobs.first(where: {
            $0.track.id == trackID && $0.quality == quality.rawValue
                && $0.status != .complete && $0.status != .cancelled
        }) {
            let fraction = downloadProgress.fraction(for: job)
            switch job.status {
            case .downloading:
                return RowProgress(
                    label: fraction.map { String(localized: "下载 \(Self.percent($0))%") }
                        ?? String(localized: "下载中"),
                    fraction: fraction, isActive: true)
            case .verifying:
                return RowProgress(label: job.status.label, fraction: fraction, isActive: true)
            case .paused:
                return RowProgress(
                    label: fraction.map { String(localized: "已暂停 \(Self.percent($0))%") }
                        ?? job.status.label,
                    fraction: fraction, isActive: false)
            case .failed, .unavailable:
                return RowProgress(label: job.status.label, fraction: nil, isActive: false)
            default:
                return RowProgress(label: job.status.label, fraction: nil, isActive: true)
            }
        }
        if let cached = cacheProgress.value(trackID: trackID, quality: quality),
           (cached.fraction ?? 0) < 1 {
            return RowProgress(
                label: cached.fraction.map { String(localized: "缓存 \(Self.percent($0))%") }
                    ?? String(localized: "缓存中"),
                fraction: cached.fraction, isActive: true)
        }
        return nil
    }

    /// Reloads the local copies when the song changes or one of its
    /// downloads completes while the panel is open.
    private var localReloadKey: String {
        let trackID = player.currentTrack?.id ?? 0
        let completed = downloads.jobs
            .filter { $0.track.id == trackID && $0.status == .complete }
            .map(\.id.uuidString).sorted().joined(separator: ",")
        return "\(trackID)|\(completed)"
    }

    /// Reads the song's downloaded copies and cached file, the way
    /// 音源优选's `loadLocal` does; their tiers are checked against the
    /// files off the main thread. A download wins its tier over the
    /// cached copy, which is kept only where no download sits.
    private func loadLocal() async {
        guard let track = player.currentTrack else {
            localCopies = [:]
            localTrackID = nil
            return
        }
        let trackID = track.id
        let files = (try? await OfflineStore.shared.playableCopies(
            accountScope: DownloadManager.scope, trackID: trackID)) ?? []
        let entry = try? await AudioCache.shared.storedEntry(for: trackID)
        let found = await Task.detached(priority: .userInitiated) { () -> [String: LocalCopy] in
            var copies: [String: LocalCopy] = [:]
            for file in files {
                guard let tier = AudioQualityCheck.localLevel(
                    url: file.url, reported: file.descriptor.identity.quality),
                      copies[tier] == nil else { continue }
                copies[tier] = LocalCopy(byteCount: file.descriptor.byteCount, isDownload: true)
            }
            if let entry,
               let tier = AudioQualityCheck.localLevel(
                   url: entry.fileURL, reported: entry.metadata.servedQuality),
               copies[tier] == nil {
                copies[tier] = LocalCopy(byteCount: entry.metadata.byteCount, isDownload: false)
            }
            return copies
        }.value
        guard !Task.isCancelled, player.currentTrack?.id == trackID else { return }
        localCopies = found
        localTrackID = trackID
    }

    /// What VoiceOver adds to a row: playing, on this device (and how it
    /// got there), on its way, or the estimated size.
    private func rowAccessibilityValue(_ quality: AudioQuality, isCurrent: Bool,
                                       local: LocalCopy?, progress: RowProgress?) -> String {
        var parts: [String] = []
        if isCurrent { parts.append(String(localized: "正在播放")) }
        if let local {
            parts.append((local.isDownload ? String(localized: "已下载") : String(localized: "已缓存"))
                + " · " + localSizeText(local))
        }
        if let progress { parts.append(progress.label) }
        if local == nil, progress == nil, let size = sizeText(quality) { parts.append(size) }
        return parts.joined(separator: "，")
    }

    private var qualityOptionsPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if player.externalSource == nil, let provider = player.currentTrack?.provider {
                    PlatformMark(provider: provider, size: 16)
                } else {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(sourceName)
                    .font(.system(size: optionFontSize - 1, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Color(red: 0.96, green: 0.80, blue: 0.45))
            .frame(maxWidth: .infinity)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider().overlay(Color.white.opacity(0.18)).padding(.horizontal, 18)

            VStack(spacing: 0) {
                ForEach(AudioQuality.allCases) { quality in
                    let isCurrent = currentQuality == quality
                    let local = localCopy(quality)
                    let progress = rowProgress(quality)
                    Button {
                        // Capture the service itself before dismissing: on iOS
                        // the popover teardown must not drop the switch task.
                        let service = player
                        showsOptions = false
                        Task { await service.switchAudioQuality(to: quality, alwaysHighest: false) }
                    } label: {
                        HStack(spacing: 18) {
                            Text(quality.displayName)
                                .font(.system(size: optionFontSize, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? Color.black : Color.white.opacity(0.94))
                                .lineLimit(1)
                                .padding(.horizontal, 13)
                                .frame(minWidth: 64, minHeight: 30)
                                .background(Capsule().fill(isCurrent ? Color.white : .clear))
                                .overlay {
                                    Capsule().strokeBorder(
                                        isCurrent ? Color.clear : Color.white.opacity(0.45),
                                        lineWidth: 0.75)
                                }
                                .frame(width: 88, alignment: .leading)
                            if let progress {
                                HStack(spacing: 6) {
                                    if let fraction = progress.fraction {
                                        ProgressView(value: fraction)
                                            .progressViewStyle(.linear)
                                            .frame(width: 32)
                                    } else if progress.isActive {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(progress.label)
                                        .font(.system(size: optionFontSize - 2))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(Color.white.opacity(0.75))
                                .monospacedDigit()
                            } else if let local {
                                Text(localSizeText(local))
                                    .font(.system(size: optionFontSize))
                                    .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.72))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            } else if let size = sizeText(quality) {
                                Text(size)
                                    .font(.system(size: optionFontSize))
                                    .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.72))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if local != nil {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(height: optionRowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : [.isButton])
                    .accessibilityValue(rowAccessibilityValue(
                        quality, isCurrent: isCurrent, local: local, progress: progress))
                }
            }
            .padding(.vertical, 10)

            Divider().overlay(Color.white.opacity(0.18)).padding(.horizontal, 18)

            Button {
                let service = player
                showsOptions = false
                // Let the popover finish dismissing before presenting the
                // source picker, or iOS drops the second presentation.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    Self.openSourcePicker(player: service)
                }
            } label: {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: optionFontSize - 1, weight: .medium))
                    Text("切换音源")
                        .font(.system(size: optionFontSize, weight: .medium))
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .frame(height: optionRowHeight + 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 276)
        .background(Color.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
        }
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .task(id: localReloadKey) { await loadLocal() }
        .onChange(of: cacheProgress.value) { value in
            // A finished cache transfer becomes a local copy: reread the
            // files so its tier gains the checkmark and real size.
            guard let value, (value.fraction ?? 0) >= 1,
                  value.trackID == player.currentTrack?.id else { return }
            Task { await loadLocal() }
        }
    }

    private var badgeLabel: some View {
        HStack(spacing: 4) {
            if player.isSwitchingAudioQuality {
                ProgressView().controlSize(.mini).tint(.white)
            } else if let badgeQuality,
                      [AudioQuality.lossless, .hires, .jyeffect, .sky, .jymaster].contains(badgeQuality) {
                QualityWaveMark()
                    .stroke(style: StrokeStyle(lineWidth: 0.85, lineCap: .round, lineJoin: .round))
                    .frame(width: 15, height: 11)
            }
            Text(title)
                .lineLimit(1)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.70))
        .padding(.horizontal, 7)
        .frame(height: 21)
        .overlay {
            Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
        }
        .fixedSize(horizontal: true, vertical: false)
        // Taps count only on the drawn capsule, not the wider slot.
        .contentShape(Capsule())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.rowSpace)) } action: { frame in
            visibleFrame?.wrappedValue = frame
        }
        .frame(maxWidth: .infinity, minHeight: 24)
    }

    private var qualityButton: some View {
        Button {
            showsOptions = true
        } label: {
            badgeLabel
        }
        .buttonStyle(.plain)
        .disabled(player.currentTrack == nil || player.isSwitchingAudioQuality)
        .accessibilityLabel("当前音质")
        .accessibilityValue(title)
        .accessibilityHint("选择音质，或打开音源优选")
        .accessibilityIdentifier("nowPlayingAudioQuality")
        .modifier(QualityOptionsPresentation(isPresented: $showsOptions) {
            qualityOptionsPanel
        })
        .onChange(of: optionsRequest?.wrappedValue) { requested in
            guard requested == true else { return }
            optionsRequest?.wrappedValue = false
            guard player.currentTrack != nil, !player.isSwitchingAudioQuality,
                  !player.autoMixStatus.isActive else { return }
            showsOptions = true
        }
    }
}

/// The song cache's transfer progress, for the quality panel's rows.
///
/// Nothing observable reports it yet: `AudioCache` is an actor with no
/// published state, `QueuePrefetcher` is a plain class, and the streaming
/// cache writer counts bytes privately. Whoever wires one of those up
/// feeds this instead: `update` as bytes land (fraction nil while the
/// size is unknown), `finish` once the entry is committed — the panel
/// then rereads the local files and the tier's checkmark takes over —
/// and `clear` when the next transfer starts or the song moves on.
@MainActor
final class QualityCacheProgress: ObservableObject {
    static let shared = QualityCacheProgress()

    struct Value: Equatable {
        let trackID: Int
        let quality: AudioQuality
        /// 0...1, or nil while the transfer's size is unknown.
        let fraction: Double?
    }

    @Published private(set) var value: Value?

    private init() {}

    func update(trackID: Int, quality: AudioQuality, fraction: Double?) {
        value = Value(trackID: trackID, quality: quality,
                      fraction: fraction.map { min(max($0, 0), 1) })
    }

    func finish(trackID: Int, quality: AudioQuality) {
        update(trackID: trackID, quality: quality, fraction: 1)
    }

    func clear() {
        value = nil
    }

    /// The live transfer for one song at one tier, if that is what is
    /// caching now.
    func value(trackID: Int, quality: AudioQuality) -> Value? {
        guard let value, value.trackID == trackID, value.quality == quality else { return nil }
        return value
    }
}

/// Both platforms show the options in a glass popover by the badge,
/// arrow pointing at it, the way the reference does. On iPhone a popover
/// normally adapts to a sheet, so compact adaptation is pinned to
/// popover where available (iOS 16.4+); older iOS keeps a sheet.
private struct QualityOptionsPresentation<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder var panel: () -> Panel

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            content.popover(isPresented: $isPresented, arrowEdge: .bottom) {
                panel()
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(.ultraThinMaterial)
            }
        } else {
            content.sheet(isPresented: $isPresented) {
                panel()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                    .padding(.top, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .presentationDetents([.height(520)])
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled(false)
            }
        }
        #else
        content.popover(isPresented: $isPresented, arrowEdge: .bottom) {
            panel()
                .presentationBackground(.ultraThinMaterial)
        }
        #endif
    }
}

/// Three flowing strokes identify lossless/high-resolution audio without a
/// disclosure arrow. The mark remains crisp at the compact badge size.
private struct QualityWaveMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let width = rect.width * 0.72
        for wave in 0..<3 {
            let offset = CGFloat(wave) * rect.width * 0.14
            for step in 0...32 {
                let t = CGFloat(step) / 32
                let point = CGPoint(
                    x: rect.minX + offset + width * t,
                    y: rect.midY - sin(t * .pi * 2) * rect.height * 0.38
                )
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        return path
    }
}

/// MeloX's AutoMix status: a waveform that keeps pulsing, 混音中, a short
/// progress bar and the percentage, in the quality badge's place.
private struct AutoMixStatusPill: View {
    @ObservedObject var status: AutoMixTransitionStatus

    private var percent: Int { status.percent ?? 0 }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "waveform")
                .font(.system(size: 9, weight: .semibold))
                .modifier(AutoMixWaveformPulse())
            Text("混音中")
                .lineLimit(1)
            AutoMixProgressBar(fraction: Double(percent) / 100)
                .frame(width: 30, height: 3)
            Text(verbatim: "\(percent)%")
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: 24, alignment: .trailing)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.86))
        .padding(.horizontal, 8)
        .frame(height: 21)
        .background(Capsule().fill(.white.opacity(0.16)))
        .overlay { Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75) }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, minHeight: 24)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("自动混音中")
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("nowPlayingAutoMixStatus")
    }

    private var accessibilityValue: String {
        if let title = status.incomingTitle, !title.isEmpty {
            return String(localized: "正在过渡到\(title)，\(percent)%")
        }
        return "\(percent)%"
    }
}

/// A thin track the same on every OS; the system linear `ProgressView`
/// draws differently on macOS and iPadOS 16.
private struct AutoMixProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white.opacity(0.9))
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .animation(.linear(duration: 0.12), value: fraction)
    }
}

/// The waveform's iterative variable-colour pulse (MeloX); on iPadOS 16,
/// which has no symbol effects, a gentle opacity breath stands in.
private struct AutoMixWaveformPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsOptions = false
    @State private var dimmed = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            content
                .symbolEffect(.variableColor.iterative, options: .repeating.speed(1.2), isActive: !reduceMotion)
        } else {
            content
                .opacity(reduceMotion ? 1 : (dimmed ? 0.35 : 1))
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { dimmed = true }
                }
        }
    }
}
