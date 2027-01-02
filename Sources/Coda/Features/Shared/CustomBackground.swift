import SwiftUI

#if os(macOS)
import AppKit
#endif

#if os(iOS)
import PhotosUI
import UIKit

/// The user's own page background: one photo shared by light and dark mode,
/// shown only while the window is portrait. Landscape, and every settings
/// page, keep the opaque system base color. The photo lives as a single
/// downscaled JPEG beside the other app data; the transparency and blur
/// amounts live in `UserDefaults` next to the other settings keys.
@MainActor
final class CustomBackgroundStore: ObservableObject {
    static let shared = CustomBackgroundStore()

    static let transparencyRange = 0.0...1.0
    static let blurRange = 0.0...40.0

    private enum Keys {
        static let transparency = "settings.customBackground.transparency"
        static let blurRadius = "settings.customBackground.blurRadius"
    }

    /// The chosen photo, already downscaled; nil means the system base color.
    @Published private(set) var image: UIImage?

    /// 0 keeps the photo fully opaque over the system base color,
    /// 1 fades it out entirely.
    @Published var transparency: Double {
        didSet {
            let clamped = min(max(transparency, Self.transparencyRange.lowerBound),
                              Self.transparencyRange.upperBound)
            guard clamped == transparency else { transparency = clamped; return }
            UserDefaults.standard.set(transparency, forKey: Keys.transparency)
        }
    }

    /// Gaussian blur radius in points, applied to the photo only.
    @Published var blurRadius: Double {
        didSet {
            let clamped = min(max(blurRadius, Self.blurRange.lowerBound),
                              Self.blurRange.upperBound)
            guard clamped == blurRadius else { blurRadius = clamped; return }
            UserDefaults.standard.set(blurRadius, forKey: Keys.blurRadius)
        }
    }

    var opacity: Double { 1 - transparency }
    var isActive: Bool { image != nil }

    private static var fileURL: URL {
        CodaPaths.applicationSupport.appendingPathComponent("custom-background.jpg")
    }

    private init() {
        let defaults = UserDefaults.standard
        transparency = min(max(defaults.double(forKey: Keys.transparency),
                               Self.transparencyRange.lowerBound),
                           Self.transparencyRange.upperBound)
        blurRadius = min(max(defaults.double(forKey: Keys.blurRadius),
                             Self.blurRange.lowerBound),
                         Self.blurRange.upperBound)
        image = UIImage(contentsOfFile: Self.fileURL.path)
    }

    /// Adopts photo data from the picker. The stored copy is orientation-
    /// normalized and capped at 2048pt on its long edge, so the full-screen
    /// blur never works on a camera-sized bitmap. Returns false when the
    /// data is not a readable image or cannot be written.
    @discardableResult
    func setImage(data: Data) -> Bool {
        guard let source = UIImage(data: data),
              let processed = Self.processed(source),
              let jpeg = processed.jpegData(compressionQuality: 0.85) else {
            return false
        }
        do {
            try FileManager.default.createDirectory(
                at: CodaPaths.applicationSupport, withIntermediateDirectories: true)
            try jpeg.write(to: Self.fileURL, options: .atomic)
        } catch {
            return false
        }
        image = processed
        return true
    }

    func clearImage() {
        try? FileManager.default.removeItem(at: Self.fileURL)
        image = nil
    }

    private static func processed(_ source: UIImage) -> UIImage? {
        let maxDimension: CGFloat = 2048
        let size = source.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(),
                            height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            source.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

/// Whether a window of this size counts as portrait. A square window keeps
/// the photo; only a wider-than-tall window restores the system base color.
private func isPortrait(_ size: CGSize) -> Bool {
    size.height >= size.width
}

/// The photo itself, filling `size`, with the stored transparency and blur.
/// The image is laid out larger than the canvas by the blur radius so the
/// Gaussian falloff happens off-screen instead of fading the edges.
private struct CustomBackgroundImage: View {
    let image: UIImage
    let opacity: Double
    let blurRadius: Double
    let size: CGSize

    var body: some View {
        let bleed = CGFloat(blurRadius) * 2
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size.width + bleed * 2, height: size.height + bleed * 2)
            .blur(radius: CGFloat(blurRadius))
            .opacity(opacity)
            .frame(width: size.width, height: size.height)
            .clipped()
            .accessibilityHidden(true)
    }
}

/// The main window's canvas, replacing the system base color. A page that
/// supplies its own background color through `AppPageBackgroundKey` (the
/// phone detail pages' artwork tint) keeps it; every other page gets the
/// photo in portrait and the system base color in landscape. The system
/// color also stays underneath the photo, so transparency fades toward the
/// current light or dark base while the photo itself is shared.
struct CustomPageBackground: View {
    let pageColor: Color?
    @ObservedObject private var store = CustomBackgroundStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                pageColor ?? Theme.LikedMusic.background(colorScheme)
                if pageColor == nil, let image = store.image, isPortrait(geometry.size) {
                    CustomBackgroundImage(image: image, opacity: store.opacity,
                                          blurRadius: store.blurRadius, size: geometry.size)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .ignoresSafeArea(.container)
        .allowsHitTesting(false)
    }
}

/// A page's own system-base canvas. While the photo is showing at the window
/// root this stays clear so the photo shows through exactly once (stacking
/// it again here would apply the transparency twice); otherwise it is the
/// same system base color the page drew before.
struct PageBaseBackground: View {
    @ObservedObject private var store = CustomBackgroundStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pushedDestination) private var pushedDestination

    var body: some View {
        GeometryReader { geometry in
            // A pushed page already carries the frosted canvas behind it;
            // painting the opaque base here would cover that glass.
            if pushedDestination != nil {
                Color.clear
            } else if store.isActive, isPortrait(geometry.size) {
                Color.clear
            } else {
                Theme.LikedMusic.background(colorScheme)
            }
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Settings pages are frosted glass, same as Mac: the blurred snapshot
    /// of the page underneath sits behind the grouped form — the page below
    /// shows through as color and shape, its titles unreadable and never
    /// competing with the settings text. On iPhone settings is a sheet, so
    /// the root uses the snapshot captured when the sheet was opened and
    /// subpages the one captured by their link tap (`nested`).
    func settingsPageBackground(nested: Bool = false) -> some View {
        modifier(SettingsPageBackgroundModifier(kind: nested ? .nested : .sheet))
    }
}

private struct SettingsPageBackgroundModifier: ViewModifier {
    let kind: FrostedBackdropKind

    func body(content: Content) -> some View {
        content.background {
            FrostedPageBackground(kind: kind)
                .ignoresSafeArea(.container)
        }
    }
}

/// The 自定义背景 section of the general settings page: pick or remove the
/// photo, then tune its transparency and Gaussian blur against a preview,
/// since the settings page itself stays opaque.
struct CustomBackgroundSettingsSection: View {
    @ObservedObject private var store = CustomBackgroundStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var pickerItem: PhotosPickerItem?
    @State private var showsImportError = false

    var body: some View {
        preview
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))

        PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
            Label(store.isActive ? "更换背景图片" : "选择背景图片", systemImage: "photo")
                .foregroundStyle(.primary)
        }
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task { @MainActor in
                let data = try? await item.loadTransferable(type: Data.self)
                if let data, store.setImage(data: data) {
                    // Adopted; the picker selection can be dropped.
                } else {
                    showsImportError = true
                }
                pickerItem = nil
            }
        }
        .alert("无法使用这张图片", isPresented: $showsImportError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请选择另一张图片作为背景。")
        }

        if store.isActive {
            sliderRow(title: "透明度", value: $store.transparency,
                      range: CustomBackgroundStore.transparencyRange, step: 0.01,
                      valueText: "\(Int((store.transparency * 100).rounded()))%")
            sliderRow(title: "高斯模糊", value: $store.blurRadius,
                      range: CustomBackgroundStore.blurRange, step: 1,
                      valueText: "\(Int(store.blurRadius.rounded()))")
            Button(role: .destructive) {
                store.clearImage()
            } label: {
                Label("移除背景图片", systemImage: "trash")
            }
        }
    }

    private var preview: some View {
        GeometryReader { geometry in
            ZStack {
                Theme.LikedMusic.background(colorScheme)
                if let image = store.image {
                    CustomBackgroundImage(image: image, opacity: store.opacity,
                                          blurRadius: store.blurRadius, size: geometry.size)
                } else {
                    VStack(spacing: Theme.Spacing.small) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.title2)
                        Text("未设置背景图片")
                            .font(Theme.Typography.caption)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(height: 160)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
        .accessibilityLabel(store.isActive ? "自定义背景预览" : "未设置背景图片")
    }

    private func sliderRow(title: LocalizedStringKey, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double,
                           valueText: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step) {
                Text(title)
            }
            .accessibilityValue(valueText)
        }
    }
}
#else
/// macOS pages draw no base of their own: the window root paints the theme
/// base color, and every pushed page carries the frosted canvas (the blurred
/// snapshot of the page it was pushed from) behind it. Painting the opaque
/// base here would cover that glass, so this stays clear and lets whichever
/// canvas is underneath show through exactly once.
struct PageBaseBackground: View {
    var body: some View {
        Color.clear
            .allowsHitTesting(false)
    }
}

extension View {
    /// Settings pages are frosted glass on Mac: the grouped form is a custom
    /// scroll view with no backdrop of its own, so the frosted canvas (the
    /// blurred snapshot of the page settings was pushed from) sits behind
    /// it — the page below shows through as color and shape, its titles
    /// unreadable and never competing with the settings text.
    func settingsPageBackground(nested: Bool = false) -> some View {
        modifier(SettingsPageBackgroundModifier(kind: nested ? .nested : .sheet))
    }
}

private struct SettingsPageBackgroundModifier: ViewModifier {
    let kind: FrostedBackdropKind

    func body(content: Content) -> some View {
        content.background {
            FrostedPageBackground(kind: kind)
                .ignoresSafeArea(.container)
        }
    }
}

#endif

/// User tuning for the frosted pushed-page canvas, shared by iOS and
/// macOS: how strongly the snapshot of the page underneath is blurred,
/// and how opaque the veil and grouped-form cards over it are. One
/// opacity slider drives both fills proportionally — the card fill is
/// the slider value itself and the veil scales with it — so the
/// default (68%) reproduces the shipped look exactly (card 0.68,
/// veil 0.16). Values persist in `UserDefaults` next to the other
/// settings keys; changing them only re-renders with new parameters,
/// the snapshot itself is never recaptured.
@MainActor
final class FrostedPageSettingsStore: ObservableObject {
    static let shared = FrostedPageSettingsStore()

    static let blurRange = 0.0...60.0
    static let opacityRange = 0.0...1.0
    static let defaultBlurRadius = 30.0
    static let defaultOpacity = 0.68
    /// Veil opacity at the default slider position.
    private static let defaultVeilOpacity = 0.16
    /// Veil opacity over the no-snapshot fallback blur, at default.
    private static let defaultFallbackVeilOpacity = 0.14

    private enum Keys {
        static let blurRadius = "settings.frostedPage.blurRadius"
        static let opacity = "settings.frostedPage.opacity"
    }

    /// Gaussian blur radius in points for the page-underneath snapshot.
    @Published var blurRadius: Double {
        didSet {
            let clamped = min(max(blurRadius, Self.blurRange.lowerBound),
                              Self.blurRange.upperBound)
            guard clamped == blurRadius else { blurRadius = clamped; return }
            UserDefaults.standard.set(blurRadius, forKey: Keys.blurRadius)
        }
    }

    /// Card-fill opacity, 0...1; the veil scales proportionally.
    @Published var opacity: Double {
        didSet {
            let clamped = min(max(opacity, Self.opacityRange.lowerBound),
                              Self.opacityRange.upperBound)
            guard clamped == opacity else { opacity = clamped; return }
            UserDefaults.standard.set(opacity, forKey: Keys.opacity)
        }
    }

    var cardOpacity: Double { opacity }
    var veilOpacity: Double {
        min(1, Self.defaultVeilOpacity * opacity / Self.defaultOpacity)
    }
    var fallbackVeilOpacity: Double {
        min(1, Self.defaultFallbackVeilOpacity * opacity / Self.defaultOpacity)
    }

    private init() {
        let defaults = UserDefaults.standard
        blurRadius = min(max(defaults.object(forKey: Keys.blurRadius) as? Double
                                 ?? Self.defaultBlurRadius,
                             Self.blurRange.lowerBound),
                         Self.blurRange.upperBound)
        opacity = min(max(defaults.object(forKey: Keys.opacity) as? Double
                              ?? Self.defaultOpacity,
                          Self.opacityRange.lowerBound),
                      Self.opacityRange.upperBound)
    }
}

/// The 页面毛玻璃 sliders of the appearance settings, identical on iOS
/// and macOS. The settings page itself is frosted, so dragging shows
/// the effect live on the page behind and on these very cards.
struct FrostedPageSettingsSection: View {
    @ObservedObject private var store = FrostedPageSettingsStore.shared

    var body: some View {
        sliderRow(title: "页面模糊度", value: $store.blurRadius,
                  range: FrostedPageSettingsStore.blurRange, step: 1,
                  valueText: "\(Int(store.blurRadius.rounded()))")
        sliderRow(title: "不透明度", value: $store.opacity,
                  range: FrostedPageSettingsStore.opacityRange, step: 0.01,
                  valueText: "\(Int((store.opacity * 100).rounded()))%")
    }

    private func sliderRow(title: LocalizedStringKey, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double,
                           valueText: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step) {
                Text(title)
            }
            .accessibilityValue(valueText)
        }
    }
}

/// Which snapshot a frosted page reads when it is not a stack destination:
/// the settings sheet's root snapshot, or the one a nested link captured
/// on tap (settings subpages in the iPhone sheet, plugin detail/index).
enum FrostedBackdropKind {
    case stack
    case sheet
    case nested
}

/// Snapshots of the page each pushed page was pushed from.
///
/// Why a snapshot: pushed pages are ordinary `NavigationStack` destinations.
/// Once the push finishes, the previous page is no longer rendered
/// underneath — the only thing below the destination in the window is the
/// root's opaque theme background. A within-window `NSVisualEffectView`
/// therefore had nothing but flat gray to blur, which is why material/veil
/// tuning still read as a solid page. So the stack's path binding captures
/// the window *before* the push swaps pages, and the pushed page blurs that
/// bitmap under itself.
///
/// Every destination gets one, detail pages included, and the snapshot is
/// always the page directly underneath: pushing settings root -> plugins
/// captures the settings root, playlist -> artist captures the playlist.
/// Snapshots are kept parallel to each tab's path (index = stack depth), so
/// popping restores the level below with its own backdrop intact, and a
/// destination that appears twice in one stack resolves to its topmost
/// (visible) entry. Popping to the root releases the whole stack.
#if os(macOS)
typealias FrostedSnapshotImage = NSImage
#else
typealias FrostedSnapshotImage = UIImage
#endif

@MainActor
final class FrostedBackdropStore: ObservableObject {
    static let shared = FrostedBackdropStore()

    @Published private var snapshots: [IOSTab: [FrostedSnapshotImage?]] = [:]
    /// iPhone settings sheet root: captured when the sheet is opened,
    /// while the page behind it is still on screen.
    @Published private(set) var sheetSnapshot: FrostedSnapshotImage?
    /// Nested pushes the path binding never sees (settings subpages in
    /// the iPhone sheet, plugin detail/index): captured by the link tap.
    @Published private(set) var nestedSnapshot: FrostedSnapshotImage?
    private var paths: [IOSTab: [Destination]] = [:]

    private init() {}

    func captureSheet() { sheetSnapshot = Self.captureWindow() }
    func captureNested() { nestedSnapshot = Self.captureWindow() }

    func snapshot(tab: IOSTab?, destination: Destination?,
                  kind: FrostedBackdropKind) -> FrostedSnapshotImage? {
        if let stacked = stackedSnapshot(tab: tab, destination: destination) {
            return stacked
        }
        switch kind {
        case .stack: return nil
        case .sheet: return sheetSnapshot ?? nestedSnapshot
        case .nested: return nestedSnapshot ?? sheetSnapshot
        }
    }

    private func stackedSnapshot(tab: IOSTab?,
                                 destination: Destination?) -> FrostedSnapshotImage? {
        guard let tab, let destination,
              let path = paths[tab],
              let depth = path.lastIndex(of: destination),
              let stack = snapshots[tab], depth < stack.count
        else { return nil }
        return stack[depth]
    }

    /// Called from the path binding setter, before the new path is applied,
    /// while the window still shows the page being left.
    func pathWillChange(tab: IOSTab, from old: [Destination], to new: [Destination]) {
        guard old != new else { return }
        var stack = snapshots[tab] ?? []
        if new.count > old.count, new.starts(with: old) {
            // Push: the window still shows the parent page; capture it as
            // the new top's backdrop. A multi-level jump shares the one
            // capture across the levels it adds.
            let capture = Self.captureWindow()
            stack = Array(stack.prefix(old.count))
            stack.append(contentsOf: Array(repeating: capture,
                                           count: new.count - old.count))
        } else if old.starts(with: new) {
            // Pop: keep each remaining level's own backdrop.
            stack = Array(stack.prefix(new.count))
        } else if new.count == old.count, new.dropLast() == old.dropLast() {
            // Same-depth swap (platform switch, sidebar replace): the page
            // underneath is unchanged, so its backdrop stays.
            stack = Array(stack.prefix(new.count))
            while stack.count < new.count { stack.append(Self.captureWindow()) }
        } else {
            // Stack reset (sidebar jump to a fresh route): the page on
            // screen is what the new route is pushed over.
            let capture = Self.captureWindow()
            stack = Array(repeating: capture, count: new.count)
        }
        snapshots[tab] = stack
        paths[tab] = new
    }

    /// Half-resolution bitmap of the key window's content. The backdrop is
    /// blurred far past legibility, so full resolution would only cost
    /// memory and blur time.
    private static func captureWindow() -> FrostedSnapshotImage? {
        #if os(macOS)
        guard let view = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView,
              view.bounds.width > 1, view.bounds.height > 1,
              let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: max(1, Int(view.bounds.width / 2)),
                pixelsHigh: max(1, Int(view.bounds.height / 2)),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
        #else
        // Same reasoning as Mac: after a system push the previous page's
        // view is out of the window hierarchy, so a live material blur has
        // only the root background to blur. Capture before the push.
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first,
              window.bounds.width > 1, window.bounds.height > 1
        else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(0.5, window.screen.scale / 2)
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        #endif
    }
}

/// Semi-transparent frosted canvas for pushed pages: the blurred
/// snapshot of the page underneath (see `FrostedBackdropStore`), veiled
/// with the theme base color so foreground text stays crisp while the page
/// below dissolves into color and shape. Without a snapshot (compact sheet)
/// it falls back to the within-window blur. Detail pages that draw their
/// own artwork backdrop paint over this and keep their ambience. Reduce
/// Transparency gets the opaque base color instead.
struct FrostedPageBackground: View {
    var kind: FrostedBackdropKind = .stack
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.frostedBackdropTab) private var tab
    @Environment(\.pushedDestination) private var destination
    @ObservedObject private var backdrop = FrostedBackdropStore.shared
    @ObservedObject private var frostedSettings = FrostedPageSettingsStore.shared

    var body: some View {
        ZStack {
            if reduceTransparency {
                Theme.LikedMusic.background(colorScheme)
            } else if let snapshot = backdrop.snapshot(tab: tab, destination: destination, kind: kind) {
                GeometryReader { geometry in
                    snapshotImage(snapshot)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        // Overscan so the Gaussian falloff happens off-canvas
                        // instead of fading the edges toward the veil.
                        .scaleEffect(1.08)
                        .blur(radius: CGFloat(frostedSettings.blurRadius))
                        .saturation(1.3)
                        .clipped()
                        // Static snapshot: rasterize the blur once
                        // instead of re-blurring the full window on
                        // every scroll frame of the pushed page.
                        .drawingGroup(opaque: true)
                }
                Theme.LikedMusic.background(colorScheme).opacity(frostedSettings.veilOpacity)
            } else {
                #if os(macOS)
                WithinWindowBlur()
                #else
                Rectangle().fill(.ultraThinMaterial)
                #endif
                Theme.LikedMusic.background(colorScheme).opacity(frostedSettings.fallbackVeilOpacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#if os(macOS)
private struct WithinWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        // Fallback only, for frosted pages presented outside the stack
        // (compact sheet) where no snapshot was captured. On its own this
        // cannot show the previous page: after a system push that page is
        // no longer rendered in the window, so within-window blending has
        // only the root's flat background to blur.
        view.material = .sidebar
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
#endif

extension FrostedPageBackground {
    // Returns Image (not some View) so callers can chain Image-only
    // modifiers like resizable()/scaledToFill().
    fileprivate func snapshotImage(_ snapshot: FrostedSnapshotImage) -> Image {
        #if os(macOS)
        Image(nsImage: snapshot)
        #else
        Image(uiImage: snapshot)
        #endif
    }
}

extension View {
    /// Captures the current page as the frosted backdrop for a nested push
    /// the path binding never sees. Simultaneous, so the link's own tap
    /// (and its navigation) is untouched; the capture runs while the page
    /// being left is still on screen.
    func captureFrostedBackdropOnTap() -> some View {
        #if os(iOS)
        simultaneousGesture(TapGesture().onEnded {
            FrostedBackdropStore.shared.captureNested()
        })
        #else
        self
        #endif
    }
}
