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
