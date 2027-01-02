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
/// Interactive pull-down player preview mirroring the staged
/// close/open choreography (jianhui 2027-01-01): the whole
/// window first moves down 1/5 then 1/3 with no shrink (title/
/// artist rides it), vertical shrink starts at 1/3 down, the
/// horizontal shrink follows ~0.2s later, the top edge reaches
/// the capsule first while the bottom edge contracts slowly
/// over the last stretch, and the cover sinks to the very
/// bottom before returning into the capsule cover. Opening
/// retraces the same path. Defaults match production
/// (CoverZoomMotion phase constants, threshold 110pt, corner
/// 38, spring 0.45/1.0); drag the sliders to retune live.
private struct PlayerPullDownPreviewHost: View {
    @State private var presented = true
    /// Close progress q: 0 full screen, 1 capsule.
    @State private var q: CGFloat = 0
    @State private var dragStartQ: CGFloat = 0
    @State private var threshold: Double = 110
    @State private var cornerRadius: Double = 38
    @State private var verticalStart: Double = 1.0 / 3.0
    @State private var horizontalDelay: Double = 0.25
    @State private var topArrives: Double = 0.85
    @State private var springResponse: Double = 0.45
    @State private var damping: Double = 1.0

    private let phone = CGSize(width: 390, height: 700)
    // Fake layout frames, mirroring the real anchors.
    private var capsuleFrame: CGRect {
        CGRect(x: 16, y: phone.height - 18 - 58, width: phone.width - 32, height: 58)
    }
    private var capsuleCover: CGRect {
        CGRect(x: capsuleFrame.minX + 12, y: capsuleFrame.midY - 20, width: 40, height: 40)
    }
    private var pageCover: CGRect {
        CGRect(x: phone.width / 2 - 150, y: 43, width: 300, height: 300)
    }

    private func smooth(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let t = min(1, max(0, (q - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    /// Same staged geometry as CoverZoomMotion.capsuleGeometry.
    private var staged: (scale: CGFloat, offset: CGSize, visible: CGRect, radius: CGFloat) {
        let vStart = CGFloat(verticalStart)
        let hStart = vStart + CGFloat(horizontalDelay)
        let topQ = CGFloat(topArrives)
        let downY = phone.height * min(q, vStart)
        let topEdge = q <= vStart
            ? downY
            : lerp(phone.height * vStart, capsuleFrame.minY, smooth(vStart, topQ))
        let bottomEdge = q <= vStart
            ? phone.height + downY
            : lerp(phone.height * (1 + vStart), capsuleFrame.maxY,
                   pow(smooth(vStart, 1), 1.6))
        let hT = smooth(hStart, 1)
        let visible = CGRect(
            x: lerp(0, capsuleFrame.minX, hT), y: topEdge,
            width: max(1, lerp(phone.width, capsuleFrame.maxX, hT)
                       - lerp(0, capsuleFrame.minX, hT)),
            height: max(1, bottomEdge - topEdge))
        let startScale = capsuleCover.width / pageCover.width
        let scale = exp(lerp(0, log(startScale), smooth(vStart, 1)))
        let bottomMostY = phone.height - capsuleCover.height / 2 - 6
        let coverY: CGFloat
        if q <= vStart {
            coverY = pageCover.midY + downY
        } else if q <= topQ {
            coverY = lerp(pageCover.midY + phone.height * vStart,
                          bottomMostY, smooth(vStart, topQ))
        } else {
            coverY = lerp(bottomMostY, capsuleCover.midY, smooth(topQ, 1))
        }
        let coverCenter = CGPoint(
            x: lerp(pageCover.midX, capsuleCover.midX, hT), y: coverY)
        let center = CGPoint(x: phone.width / 2, y: phone.height / 2)
        let offset = CGSize(
            width: coverCenter.x - center.x - scale * (pageCover.midX - center.x),
            height: coverCenter.y - center.y - scale * (pageCover.midY - center.y))
        let sheetRadius = CGFloat(cornerRadius) * min(1, phone.height * q / 60)
        let radius = lerp(sheetRadius, 29, hT)
        return (scale, offset, visible, radius)
    }

    private var phaseText: String {
        switch q {
        case ..<0.2: return "整窗口下移（未到 1/5）"
        case ..<(1.0 / 3.0): return "整窗口下移 1/5 → 1/3，歌名跟随"
        case ..<(CGFloat(verticalStart) + CGFloat(horizontalDelay)):
            return "纵向缩小中，横向未开始"
        case ..<CGFloat(topArrives): return "横向缩小加入，封面沉向底部"
        case ..<1: return "顶端已到胶囊，底端缓慢收缩，封面回胶囊"
        default: return "已收进胶囊"
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            phoneView
                .frame(width: phone.width, height: phone.height)
                .clipShape(RoundedRectangle(cornerRadius: 36))
                .overlay(
                    RoundedRectangle(cornerRadius: 36)
                        .stroke(.primary.opacity(0.25), lineWidth: 1))
            panel
                .frame(width: phone.width)
        }
        .padding(12)
    }

    private var phoneView: some View {
        ZStack(alignment: .bottom) {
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
                let g = staged
                fakePlayer
                    .clipShape(PreviewVisibleRect(
                        visible: g.visible, scale: g.scale,
                        offset: g.offset, phone: phone,
                        radius: g.radius / g.scale))
                    .scaleEffect(g.scale)
                    .offset(g.offset)
                    .gesture(pullGesture)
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
            Text(phaseText)
                .font(.footnote).foregroundStyle(.white.opacity(0.7))
                .padding(.bottom, 26)
        }
        .foregroundStyle(.white)
        .frame(width: phone.width, height: phone.height)
        .background(
            LinearGradient(colors: [.orange, .red.opacity(0.85), .purple.opacity(0.9)],
                           startPoint: .top, endPoint: .bottom))
    }

    private var pullGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                // Finger travel maps 1:1 onto the down-move:
                // q = dy / height, exactly like production.
                if dragStartQ == 0, q == 0 { dragStartQ = 0 }
                let dy = value.translation.height
                q = min(1, max(0, dragStartQ + (dy >= 0 ? dy : dy * 0.3) / phone.height))
            }
            .onEnded { value in
                let travel = q * phone.height
                let predicted = value.predictedEndTranslation.height
                if travel > CGFloat(threshold) || predicted > 190 {
                    close()
                } else {
                    withAnimation(.spring(response: springResponse * 0.85,
                                          dampingFraction: damping)) {
                        q = 0
                    }
                }
                dragStartQ = 0
            }
    }

    private func close() {
        withAnimation(.spring(response: springResponse, dampingFraction: damping)) {
            q = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + springResponse + 0.3) {
            presented = false
            q = 0
        }
    }

    private func open() {
        guard !presented else { return }
        q = 1
        presented = true
        withAnimation(.spring(response: springResponse, dampingFraction: damping)) {
            q = 0
        }
    }

    private var panel: some View {
        VStack(spacing: 6) {
            sliderRow("阈值", value: $threshold, range: 40...260, unit: "pt")
            sliderRow("圆角", value: $cornerRadius, range: 0...60, unit: "pt")
            sliderRow("纵向开始", value: $verticalStart, range: 0.15...0.5, unit: "")
            sliderRow("横向延迟", value: $horizontalDelay, range: 0...0.4, unit: "")
            sliderRow("顶端先到", value: $topArrives, range: 0.65...0.95, unit: "")
            sliderRow("弹簧响应", value: $springResponse, range: 0.2...0.9, unit: "s")
            sliderRow("阻尼", value: $damping, range: 0.6...1.0, unit: "")
            HStack {
                Text("q \(String(format: "%.2f", q)) · \(phaseText)")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("恢复真机参数") {
                    threshold = 110; cornerRadius = 38
                    verticalStart = 1.0 / 3.0; horizontalDelay = 0.25
                    topArrives = 0.85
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
            Text(unit == "pt"
                 ? "\(Int(value.wrappedValue))pt"
                 : String(format: "%.2f%@", value.wrappedValue, unit))
                .font(.caption.monospacedDigit())
                .frame(width: 52, alignment: .trailing)
        }
    }
}

/// Visible-window clip in the player's untransformed coords:
/// inverts scale/offset on the staged visible rect, like the
/// production mask.
private struct PreviewVisibleRect: Shape {
    var visible: CGRect
    var scale: CGFloat
    var offset: CGSize
    var phone: CGSize
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: phone.width / 2, y: phone.height / 2)
        let mask = CGRect(
            x: center.x + (visible.minX - center.x - offset.width) / scale,
            y: center.y + (visible.minY - center.y - offset.height) / scale,
            width: visible.width / scale,
            height: visible.height / scale)
        return Path(roundedRect: mask, cornerRadius: radius)
    }
}

struct PlayerPullDown_Previews: PreviewProvider {
    static var previews: some View {
        PlayerPullDownPreviewHost()
            .previewLayout(.fixed(width: 414, height: 1010))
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
