#if DEBUG
import SwiftUI

// Xcode canvas previews for the key glass components, so animation and
// material tweaks can be eyeballed without running the whole app.
// Open this file in Xcode and resume the canvas (Option-Command-P);
// every preview is interactive — tap and drag the capsules.
//
// PreviewProvider rather than the #Preview macro: the deployment target
// is iOS 16 / macOS 15, where the macro does not exist. Everything here
// is DEBUG-only and never reaches a release build. Sample data only —
// no account, plugin or network involved.

/// Colourful cover-like backdrop so glass refraction has something to
/// bend; a plain background hides the liquid-glass effect entirely.
private struct PreviewBackdrop<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.indigo, .purple, .pink, .orange],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 14) {
                        ForEach(0..<4, id: \.self) { column in
                            RoundedRectangle(cornerRadius: 12)
                                .fill(.white.opacity(0.18 + Double((row + column) % 3) * 0.12))
                                .frame(width: 64, height: 64)
                        }
                    }
                }
            }
            content
        }
    }
}

#if os(iOS)
private struct TopCapsulePreviewHost: View {
    @State private var selection: IOSTab = .home

    var body: some View {
        PreviewBackdrop {
            FloatingTopCapsule(
                selection: selection,
                onSelect: { selection = $0 },
                onReselect: { _ in })
        }
    }
}

struct FloatingTopCapsule_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            TopCapsulePreviewHost()
                .previewDisplayName("顶栏胶囊 · 浅色")
            TopCapsulePreviewHost()
                .preferredColorScheme(.dark)
                .previewDisplayName("顶栏胶囊 · 深色")
        }
        .previewLayout(.fixed(width: 390, height: 320))
    }
}
#endif

private struct BottomCapsulePreviewHost: View {
    @State private var selection: IOSTab = .search

    var body: some View {
        PreviewBackdrop {
            VStack {
                Spacer()
                GlassTabBar(items: IOSTab.barItems, selection: $selection)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
            }
        }
    }
}

struct GlassTabBar_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            BottomCapsulePreviewHost()
                .previewDisplayName("底栏胶囊 · 浅色")
            BottomCapsulePreviewHost()
                .preferredColorScheme(.dark)
                .previewDisplayName("底栏胶囊 · 深色")
        }
        .previewLayout(.fixed(width: 390, height: 320))
    }
}

struct Toast_Previews: PreviewProvider {
    static var previews: some View {
        PreviewBackdrop {
            VStack(spacing: 16) {
                ToastView(toast: Toast(message: "已添加到下一首播放"))
                ToastView(toast: Toast(message: "歌单已保存到音乐库"))
            }
        }
        .previewLayout(.fixed(width: 390, height: 240))
        .previewDisplayName("Toast 玻璃胶囊")
    }
}

struct GlassButtons_Previews: PreviewProvider {
    static var previews: some View {
        PreviewBackdrop {
            HStack(spacing: 24) {
                FloatingGlassCircleButton(systemImage: "magnifyingglass", label: "搜索") {}
                FloatingGlassCircleButton(systemImage: "gearshape", label: "设置") {}
                FloatingGlassCircleButton(systemImage: "chevron.left", label: "返回") {}
                #if os(iOS)
                HomeCoverPlayButton(title: "示例歌单", isCurrent: { _ in false }) {}
                #else
                PlayOverlayButton(visible: true) {}
                #endif
            }
        }
        .previewLayout(.fixed(width: 390, height: 240))
        .previewDisplayName("圆形玻璃按钮 · 封面播放钮")
    }
}

private struct SegmentedPreviewHost: View {
    @State private var selection = "综合"

    var body: some View {
        PreviewBackdrop {
            LiquidGlassSegmentedControl(
                options: ["综合", "网易云", "Apple", "QQ 音乐"].map {
                    .init(value: $0, title: Text($0))
                },
                selection: $selection)
                .padding(.horizontal, 20)
        }
    }
}

struct LiquidGlassSegmentedControl_Previews: PreviewProvider {
    static var previews: some View {
        SegmentedPreviewHost()
            .previewLayout(.fixed(width: 390, height: 240))
            .previewDisplayName("搜索平台滑条")
    }
}

struct LibraryAvatarStack_Previews: PreviewProvider {
    private static let entries = [
        LibraryAccountEntry(provider: .netease, nickname: "网易云账号", avatarURL: nil),
        LibraryAccountEntry(provider: .qq, nickname: "QQ 账号", avatarURL: nil),
        LibraryAccountEntry(provider: .kugou, nickname: "酷狗账号", avatarURL: nil),
        LibraryAccountEntry(provider: .qishui, nickname: "汽水账号", avatarURL: nil),
    ]

    static var previews: some View {
        Group {
            LibraryAvatarStack(entries: entries, side: 100, fansOut: false)
                .padding(24)
                .previewDisplayName("头像堆叠 · 窄屏")
            LibraryAvatarStack(entries: entries, side: 100, fansOut: true)
                .padding(24)
                .previewDisplayName("头像堆叠 · 宽屏扇开")
            LibraryAvatarStack(entries: [], side: 100, fansOut: false)
                .padding(24)
                .previewDisplayName("头像堆叠 · 未登录")
        }
        .previewLayout(.sizeThatFits)
    }
}

#if os(iOS)
/// Interactive pull-down player preview mirroring the real sheet spec:
/// full-width 1:1 finger tracking, top corners rounding in, static page
/// behind, small pull springs back, past the threshold it slides down
/// into the bottom capsule, tapping the capsule raises it again.
/// Defaults match production (threshold 110pt, corner 38 over 60pt,
/// morph spring 0.45/1.0, rebound 0.38/1.0); drag the sliders under the
/// phone frame to retune live, then copy the values back into
/// IOSMainWindow / NowPlayingPresentationMetrics.
private struct PlayerPullDownPreviewHost: View {
    @State private var presented = true
    @State private var dragOffset: CGFloat = 0
    @State private var threshold: Double = 110
    @State private var cornerRadius: Double = 38
    @State private var springResponse: Double = 0.45
    @State private var damping: Double = 1.0

    private let phoneHeight: CGFloat = 700

    private var radius: CGFloat {
        CGFloat(cornerRadius) * min(1, max(0, dragOffset) / 60)
    }

    var body: some View {
        VStack(spacing: 10) {
            phone
                .frame(width: 390, height: phoneHeight)
                .clipShape(RoundedRectangle(cornerRadius: 36))
                .overlay(
                    RoundedRectangle(cornerRadius: 36)
                        .stroke(.primary.opacity(0.25), lineWidth: 1))
            panel
                .frame(width: 390)
        }
        .padding(12)
    }

    private var phone: some View {
        ZStack(alignment: .bottom) {
            // Static browsing page revealed behind the sheet.
            PreviewBackdrop {
                VStack {
                    Text("推荐").font(.largeTitle.bold())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 20)
                    Spacer()
                }
                .padding(.top, 54)
                .foregroundStyle(.white)
            }
            capsule
                .padding(.horizontal, 16)
                .padding(.bottom, 18)
            if presented {
                fakePlayer
                    .offset(y: dragOffset)
                    .gesture(pullGesture)
            }
            if presented, dragOffset > 0 {
                // Threshold marker: release below this line dismisses.
                Rectangle()
                    .fill(dragOffset > CGFloat(threshold) ? Color.red : Color.white.opacity(0.7))
                    .frame(height: 2)
                    .offset(y: -phoneHeight + CGFloat(threshold))
                    .allowsHitTesting(false)
            }
        }
    }

    private var capsule: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [.orange, .pink],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text("示例歌曲").font(.subheadline.bold()).lineLimit(1)
                Text("示例歌手").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "play.fill").font(.title3)
            Image(systemName: "forward.fill").font(.title3)
        }
        .padding(.horizontal, 12)
        .frame(height: 58)
        .background(.ultraThinMaterial, in: Capsule())
        .onTapGesture { open() }
    }

    private var fakePlayer: some View {
        VStack(spacing: 18) {
            Capsule().fill(.white.opacity(0.5))
                .frame(width: 40, height: 5)
                .padding(.top, 12)
            RoundedRectangle(cornerRadius: 16)
                .fill(LinearGradient(colors: [.orange, .pink, .purple],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Image(systemName: "music.note")
                    .font(.system(size: 72)).foregroundStyle(.white.opacity(0.85)))
                .frame(width: 300, height: 300)
                .shadow(radius: 18, y: 8)
                .padding(.top, 26)
            VStack(spacing: 4) {
                Text("示例歌曲").font(.title2.bold())
                Text("示例歌手").foregroundStyle(.white.opacity(0.75))
            }
            VStack(spacing: 6) {
                Capsule().fill(.white.opacity(0.35))
                    .frame(height: 5)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white).frame(width: 130, height: 5)
                    }
                HStack {
                    Text("1:12"); Spacer(); Text("-2:48")
                }
                .font(.caption).foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 28)
            HStack(spacing: 44) {
                Image(systemName: "backward.fill").font(.title)
                Image(systemName: "pause.fill").font(.system(size: 44))
                Image(systemName: "forward.fill").font(.title)
            }
            Spacer()
            Text(dragOffset > CGFloat(threshold) ? "松手收进胶囊" : "下拉播放页试试")
                .font(.footnote).foregroundStyle(.white.opacity(0.7))
                .padding(.bottom, 26)
        }
        .foregroundStyle(.white)
        .frame(width: 390, height: phoneHeight)
        .background(
            LinearGradient(colors: [.orange, .red.opacity(0.85), .purple.opacity(0.9)],
                           startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }

    private var pullGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                // 1:1 tracking downward, rubber-band a third upward.
                let dy = value.translation.height
                dragOffset = dy >= 0 ? dy : dy * 0.3
            }
            .onEnded { value in
                let predicted = value.predictedEndTranslation.height
                if dragOffset > CGFloat(threshold) || predicted > CGFloat(threshold) * 1.73 {
                    close()
                } else {
                    withAnimation(.spring(response: springResponse * 0.85,
                                          dampingFraction: damping)) {
                        dragOffset = 0
                    }
                }
            }
    }

    private func close() {
        withAnimation(.spring(response: springResponse, dampingFraction: damping)) {
            dragOffset = phoneHeight
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + springResponse + 0.15) {
            presented = false
            dragOffset = 0
        }
    }

    private func open() {
        guard !presented else { return }
        dragOffset = phoneHeight
        presented = true
        withAnimation(.spring(response: springResponse, dampingFraction: damping)) {
            dragOffset = 0
        }
    }

    private var panel: some View {
        VStack(spacing: 6) {
            sliderRow("阈值", value: $threshold, range: 40...260, unit: "pt")
            sliderRow("圆角", value: $cornerRadius, range: 0...60, unit: "pt")
            sliderRow("弹簧响应", value: $springResponse, range: 0.2...0.9, unit: "s")
            sliderRow("阻尼", value: $damping, range: 0.6...1.0, unit: "")
            HStack {
                Text("下拉 \(Int(max(0, dragOffset)))pt")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("恢复真机参数") {
                    threshold = 110; cornerRadius = 38
                    springResponse = 0.45; damping = 1.0
                }
                .font(.caption)
            }
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, unit: String) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.caption).frame(width: 56, alignment: .leading)
            Slider(value: value, in: range)
            Text(unit == "s" || unit.isEmpty
                 ? String(format: "%.2f%@", value.wrappedValue, unit)
                 : "\(Int(value.wrappedValue))\(unit)")
                .font(.caption.monospacedDigit())
                .frame(width: 52, alignment: .trailing)
        }
    }
}

struct PlayerPullDown_Previews: PreviewProvider {
    static var previews: some View {
        PlayerPullDownPreviewHost()
            .previewLayout(.fixed(width: 414, height: 920))
            .previewDisplayName("播放页下滑 · 参数实时调")
    }
}
#endif

struct LyricsSettings_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            SettingsPageView(page: .lyrics)
                .navigationTitle("歌词")
        }
        .environmentObject(SettingsManager.shared)
        .previewDisplayName("歌词设置页")
    }
}
#endif
