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

    /// Short tier label: 最高 and 母带 stand alone, the rest keep only
    /// their spec beside the name.
    private func optionTitle(_ level: PlaybackQualityLevel) -> String {
        switch level {
        case .highest, .master: return level.title
        default: return "\(level.title) · \(level.detail)"
        }
    }

    /// Compact quality pop-up shared by iOS and macOS. Picking a tier
    /// switches the current song to it right away. The current tier is
    /// highlighted (background, semibold, checkmark); text stays the
    /// default colour, never the app's red accent tint.
    #if os(iOS)
    private var optionRowHeight: CGFloat { 44 }
    private var optionFontSize: CGFloat { 15 }
    private var panelWidth: CGFloat? { nil }
    #else
    private var optionRowHeight: CGFloat { 30 }
    private var optionFontSize: CGFloat { 13 }
    private var panelWidth: CGFloat? { 176 }
    #endif

    private var qualityOptionsPanel: some View {
        VStack(spacing: 2) {
            ForEach(PlaybackQualityLevel.allCases.reversed()) { level in
                // Highlight the tier actually playing; picking one does
                // not change the expected-quality preference.
                let isCurrent = currentQuality.map {
                    PlaybackQualityLevel(quality: $0, alwaysHighest: false) == level
                } ?? false
                Button {
                    // Capture the service itself before dismissing: on iOS
                    // the sheet teardown must not drop the switch task.
                    let service = player
                    showsOptions = false
                    Task { await service.switchAudioQuality(to: level.quality, alwaysHighest: level == .highest) }
                } label: {
                    HStack(spacing: 6) {
                        Text(optionTitle(level))
                            .font(.system(size: optionFontSize, weight: isCurrent ? .semibold : .regular))
                        Spacer(minLength: 8)
                        if isCurrent {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .frame(height: optionRowHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(isCurrent ? Color.primary.opacity(0.12) : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : [.isButton])
            }
            Divider().padding(.vertical, 2)
            Button {
                let service = player
                showsOptions = false
                // Let the sheet finish dismissing before presenting the
                // source picker, or iOS drops the second presentation.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    Self.openSourcePicker(player: service)
                }
            } label: {
                HStack(spacing: 6) {
                    Text("音源优选")
                        .font(.system(size: optionFontSize))
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .frame(height: optionRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(6)
        .frame(width: panelWidth)
        .frame(maxWidth: panelWidth == nil ? .infinity : nil)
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

/// macOS shows the options in a popover by the badge. On iOS the badge
/// sits near the bottom of the screen, so a compact popover there is
/// clipped (tiers cut off, taps landing outside dismiss instead of
/// switching); a sheet with a detent tall enough for every tier plus
/// 音源优选 shows them all with full-size rows.
private struct QualityOptionsPresentation<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder var panel: () -> Panel

    func body(content: Content) -> some View {
        #if os(iOS)
        content.sheet(isPresented: $isPresented) {
            panel()
                .padding(.horizontal, 10)
                .padding(.top, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .presentationDetents([.height(430)])
                .presentationDragIndicator(.visible)
                // The player page disables interactive dismissal so only a
                // top-region pull closes it; this sheet keeps its own.
                .interactiveDismissDisabled(false)
        }
        #else
        content.popover(isPresented: $isPresented, arrowEdge: .top) {
            panel()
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
