import SwiftUI

/// The served-quality badge under the scrubber. Tapping it pops up the
/// quality tiers (highest first, down to 标准) with 音源优选 below them;
/// picking a tier switches the current song to it. While AutoMix hands
/// over to the next song, the badge gives way to MeloX's 混音中 status pill.
struct NowPlayingQualityControl: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var autoMix = PlayerService.shared.autoMixStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsOptions = false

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
    /// header, one capsule row per tier (标准 up to 母带) with the
    /// estimated file size, the playing tier as a white capsule with a
    /// checkmark, and 切换音源 at the bottom. Picking a tier switches
    /// the current song to it right away.
    #if os(iOS)
    private var optionRowHeight: CGFloat { 42 }
    private var optionFontSize: CGFloat { 15 }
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
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.5)

            VStack(spacing: 2) {
                ForEach(AudioQuality.allCases) { quality in
                    let isCurrent = currentQuality == quality
                    Button {
                        // Capture the service itself before dismissing: on iOS
                        // the popover teardown must not drop the switch task.
                        let service = player
                        showsOptions = false
                        Task { await service.switchAudioQuality(to: quality, alwaysHighest: false) }
                    } label: {
                        HStack(spacing: 14) {
                            Text(quality.displayName)
                                .font(.system(size: optionFontSize, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? Color.black : Color.primary.opacity(0.88))
                                .lineLimit(1)
                                .frame(width: 92, height: 30)
                                .background(Capsule().fill(isCurrent ? Color.white : .clear))
                                .overlay {
                                    Capsule().strokeBorder(
                                        isCurrent ? Color.clear : Color.primary.opacity(0.35),
                                        lineWidth: 0.75)
                                }
                            if let size = sizeText(quality) {
                                Text(size)
                                    .font(.system(size: optionFontSize))
                                    .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if isCurrent {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.primary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: optionRowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : [.isButton])
                }
            }
            .padding(.vertical, 8)

            Divider().opacity(0.5)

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
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: optionFontSize - 1, weight: .medium))
                    Text("切换音源")
                        .font(.system(size: optionFontSize, weight: .medium))
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .frame(height: optionRowHeight + 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 288)
        .compatGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .tint(.primary)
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
            content.popover(isPresented: $isPresented, arrowEdge: .top) {
                panel()
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(.clear)
            }
        } else {
            content.sheet(isPresented: $isPresented) {
                panel()
                    .padding(.top, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .presentationDetents([.height(520)])
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled(false)
            }
        }
        #else
        content.popover(isPresented: $isPresented, arrowEdge: .top) {
            panel()
                .presentationBackground(.clear)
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
