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

    var body: some View {
        GeometryReader { geometry in
            if store.isActive, isPortrait(geometry.size) {
                Color.clear
            } else {
                Theme.LikedMusic.background(colorScheme)
            }
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Settings pages stay opaque over the custom background: the grouped
    /// form already is on iPhone, but on iPad its scroll backdrop is hidden
    /// and the window photo would otherwise show through.
    func settingsPageBackground() -> some View {
        modifier(SettingsPageBackgroundModifier())
    }
}

private struct SettingsPageBackgroundModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.background {
            Theme.LikedMusic.background(colorScheme)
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
/// macOS keeps the system base color; the custom background is an iOS
/// portrait feature. This is the same canvas those pages drew before.
struct PageBaseBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Theme.LikedMusic.background(colorScheme)
            .allowsHitTesting(false)
    }
}

extension View {
    /// Settings pages are frosted glass on Mac: the grouped form is a custom
    /// scroll view with no backdrop of its own, and the navigation stack
    /// keeps the previous page underneath. The page below shows through
    /// blurred — present, but its titles are unreadable and never compete
    /// with the settings text.
    func settingsPageBackground() -> some View {
        modifier(SettingsPageBackgroundModifier())
    }
}

private struct SettingsPageBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            FrostedPageBackground()
                .ignoresSafeArea(.container)
        }
    }
}

/// Semi-transparent frosted canvas for pushed macOS pages: a within-window
/// visual-effect blur over the page underneath, veiled with the theme base
/// color so foreground text stays crisp while the page below dissolves into
/// color and shape. Detail pages that draw their own artwork backdrop paint
/// over this and keep their ambience. Reduce Transparency gets the opaque
/// base color instead.
struct FrostedPageBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                Theme.LikedMusic.background(colorScheme)
            } else {
                WithinWindowBlur()
                // A light veil only: the previous 0.45 over the near-opaque
                // popover material (stacked twice on settings pages, which
                // carry this background both as a destination and in their
                // own modifier) left nothing of the page below visible.
                Theme.LikedMusic.background(colorScheme).opacity(0.22)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct WithinWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        // Sidebar material is the translucent within-window blur: it
        // samples the page below in the same window (the stack keeps that
        // page rendered underneath — it used to bleed through the gaps
        // sharply) and blurs it past legibility, while still letting its
        // colors and shapes show. Popover material is near-opaque in
        // light appearance and hid the page below entirely.
        view.material = .sidebar
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
#endif
