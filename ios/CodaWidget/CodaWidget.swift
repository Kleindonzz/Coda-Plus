// CodaWidget.swift — 播放器小组件 (WidgetKit extension).
//
// Shows the now-playing snapshot the app publishes into the App Group
// container: cover, title/artist, a background tinted from the cover's
// average colour, and (iOS 17+) play/pause + skip buttons backed by
// AudioPlaybackIntent. On iOS 16 the widget is display-only and tapping it
// opens the app at the player. When the shared container is unavailable
// (e.g. a re-signing tool stripped the App Group entitlement) it degrades
// to an empty state instead of failing to load.

import SwiftUI
import UIKit
import WidgetKit

@main
struct CodaWidgetBundle: WidgetBundle {
    var body: some Widget {
        CodaPlayerWidget()
    }
}

struct CodaPlayerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CodaPlayerWidget", provider: CodaWidgetProvider()) { entry in
            CodaWidgetView(entry: entry)
        }
        .configurationDisplayName("Coda 播放器")
        .description("封面、歌名与播放控制，背景随封面融色。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Timeline

struct CodaWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: CodaWidgetSnapshot
    let artworkData: Data?
}

struct CodaWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> CodaWidgetEntry {
        CodaWidgetEntry(date: Date(), snapshot: .placeholder, artworkData: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (CodaWidgetEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        Task { completion(await loadEntry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CodaWidgetEntry>) -> Void) {
        Task {
            let entry = await loadEntry()
            // While playing, re-render periodically so the progress bar and
            // elapsed time advance; state changes reload immediately from
            // the app side. Paused / empty needs no scheduled refresh.
            let policy: TimelineReloadPolicy = entry.snapshot.isPlaying
                ? .after(Date().addingTimeInterval(120))
                : .never
            completion(Timeline(entries: [entry], policy: policy))
        }
    }

    private func loadEntry() async -> CodaWidgetEntry {
        let snapshot = CodaWidgetStore.loadSnapshot() ?? .empty
        return CodaWidgetEntry(date: Date(), snapshot: snapshot,
                               artworkData: await loadArtwork(for: snapshot))
    }

    /// Prefers the cover file the app cached in the shared container; falls
    /// back to downloading the cover URL (and caching it for next time).
    private func loadArtwork(for snapshot: CodaWidgetSnapshot) async -> Data? {
        if let fileName = snapshot.artworkFileName,
           let data = CodaWidgetStore.loadArtwork(fileName: fileName) {
            return data
        }
        guard let urlString = snapshot.artworkURLString,
              let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let image = UIImage(data: data) else { return nil }
        let jpeg = CodaWidgetArtwork.jpegData(from: image) ?? data
        if let trackID = snapshot.trackID {
            CodaWidgetStore.saveArtwork(jpeg, fileName: "coda-widget-artwork-\(trackID).jpg")
        }
        return jpeg
    }
}

// MARK: - View

struct CodaWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CodaWidgetEntry

    private var snapshot: CodaWidgetSnapshot { entry.snapshot }

    var body: some View {
        Group {
            if snapshot.hasTrack {
                switch family {
                case .systemMedium: mediumView
                case .systemLarge: largeView
                default: smallView
                }
            } else {
                emptyView
            }
        }
        .foregroundColor(.white)
        .widgetURL(URL(string: "coda://now-playing"))
        .modifier(CodaWidgetBackground(snapshot: snapshot))
    }

    // MARK: Families

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                artwork(size: 52, cornerRadius: 10)
                Spacer()
                playPauseButton(diameter: 36)
            }
            titleText(size: 15, lineLimit: 2)
            artistText(lineLimit: 1)
            Spacer(minLength: 0)
            HStack {
                previousButton(diameter: 32)
                Spacer()
                nextButton(diameter: 32)
            }
        }
        .padding(14)
    }

    private var mediumView: some View {
        HStack(spacing: 14) {
            artwork(size: 112, cornerRadius: 14)
            VStack(alignment: .leading, spacing: 4) {
                titleText(size: 17, lineLimit: 2)
                artistText(lineLimit: 1)
                if !snapshot.album.isEmpty {
                    Text(snapshot.album)
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                progressView
                HStack(spacing: 18) {
                    previousButton(diameter: 36)
                    playPauseButton(diameter: 44)
                    nextButton(diameter: 36)
                    Spacer()
                }
            }
        }
        .padding(16)
    }

    private var largeView: some View {
        VStack(spacing: 10) {
            artwork(size: 196, cornerRadius: 18)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            VStack(spacing: 3) {
                titleText(size: 19, lineLimit: 1)
                    .multilineTextAlignment(.center)
                artistText(lineLimit: 1)
                    .multilineTextAlignment(.center)
            }
            progressView
            HStack(spacing: 30) {
                previousButton(diameter: 48)
                playPauseButton(diameter: 60)
                nextButton(diameter: 48)
            }
        }
        .padding(18)
    }

    private var emptyView: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(.white.opacity(0.8))
            Text("未在播放")
                .font(.headline)
            Text("打开 Coda 开始播放")
                .font(.caption)
                .foregroundColor(.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(14)
    }

    // MARK: Pieces

    @ViewBuilder
    private func artwork(size: CGFloat, cornerRadius: CGFloat) -> some View {
        if let data = entry.artworkData, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.14))
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.34, weight: .light))
                        .foregroundColor(.white.opacity(0.75))
                )
        }
    }

    private func titleText(size: CGFloat, lineLimit: Int) -> some View {
        Text(snapshot.title)
            .font(.system(size: size, weight: .semibold))
            .lineLimit(lineLimit)
    }

    private func artistText(lineLimit: Int) -> some View {
        Text(snapshot.artist.isEmpty ? "未知歌手" : snapshot.artist)
            .font(.caption)
            .foregroundColor(.white.opacity(0.72))
            .lineLimit(lineLimit)
    }

    private var progressView: some View {
        let elapsed = snapshot.elapsed(at: entry.date)
        let fraction = snapshot.duration > 0 ? elapsed / snapshot.duration : 0
        return VStack(spacing: 4) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule().fill(Color.white)
                        .frame(width: geometry.size.width * CGFloat(min(max(fraction, 0), 1)))
                }
            }
            .frame(height: 4)
            HStack {
                Text(Self.timeLabel(elapsed))
                Spacer()
                Text(Self.timeLabel(snapshot.duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundColor(.white.opacity(0.65))
        }
    }

    private static func timeLabel(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: Controls (interactive on iOS 17+, decorative before that)

    @ViewBuilder
    private func playPauseButton(diameter: CGFloat) -> some View {
        let icon = snapshot.isPlaying ? "pause.fill" : "play.fill"
        if #available(iOS 17.0, *) {
            Button(intent: CodaTogglePlaybackIntent()) {
                controlLabel(icon: icon, diameter: diameter, prominent: true)
            }
            .buttonStyle(.plain)
        } else {
            controlLabel(icon: icon, diameter: diameter, prominent: true)
        }
    }

    @ViewBuilder
    private func nextButton(diameter: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            Button(intent: CodaNextTrackIntent()) {
                controlLabel(icon: "forward.fill", diameter: diameter, prominent: false)
            }
            .buttonStyle(.plain)
        } else {
            controlLabel(icon: "forward.fill", diameter: diameter, prominent: false)
        }
    }

    @ViewBuilder
    private func previousButton(diameter: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            Button(intent: CodaPreviousTrackIntent()) {
                controlLabel(icon: "backward.fill", diameter: diameter, prominent: false)
            }
            .buttonStyle(.plain)
        } else {
            controlLabel(icon: "backward.fill", diameter: diameter, prominent: false)
        }
    }

    private func controlLabel(icon: String, diameter: CGFloat, prominent: Bool) -> some View {
        Image(systemName: icon)
            .font(.system(size: diameter * 0.42, weight: .semibold))
            .foregroundColor(prominent ? .black : .white)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(prominent ? Color.white : Color.white.opacity(0.16)))
            .contentShape(Circle())
    }
}

/// Cover-tinted gradient background. `containerBackground` is the iOS 17
/// way to paint the whole widget (including its margins); iOS 16 gets the
/// same gradient as a plain background.
private struct CodaWidgetBackground: ViewModifier {
    let snapshot: CodaWidgetSnapshot

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) { gradient }
        } else {
            content.background(gradient)
        }
    }

    private var gradient: LinearGradient {
        let accent = accentColor
        return LinearGradient(
            colors: [accent, accent.opacity(0.55), Color(red: 0.05, green: 0.05, blue: 0.08)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var accentColor: Color {
        guard let red = snapshot.accentRed,
              let green = snapshot.accentGreen,
              let blue = snapshot.accentBlue else {
            return Color(red: 0.16, green: 0.16, blue: 0.22)
        }
        // Darken toward a backdrop that keeps white text readable even for
        // bright covers, while retaining the cover's hue.
        let scale = 0.62
        return Color(red: red * scale, green: green * scale, blue: blue * scale)
    }
}
