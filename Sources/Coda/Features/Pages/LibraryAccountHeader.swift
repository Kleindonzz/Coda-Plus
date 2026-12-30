import SwiftUI

/// One signed-in platform's account as the library header shows it.
struct LibraryAccountEntry: Identifiable, Equatable {
    let provider: MusicProvider
    let nickname: String
    let avatarURL: String?
    var id: MusicProvider { provider }
}

extension LibraryAccountEntry {
    /// Every signed-in, enabled account, in the user's platform order.
    @MainActor static var enabled: [LibraryAccountEntry] {
        let mode = AggregateMode.shared, account = AccountStore.shared
        return mode.providers.compactMap { provider in
            if provider == account.provider, let profile = account.profile {
                return LibraryAccountEntry(provider: provider, nickname: profile.nickname, avatarURL: profile.avatarUrl)
            }
            guard let item = mode.account(of: provider) else { return nil }
            return LibraryAccountEntry(provider: provider, nickname: item.nickname, avatarURL: item.avatarURL)
        }
    }
}

/// A shortcut beyond cloud, recents and downloads: a labeled capsule where the
/// header has room, else an item of its "more" menu.
struct LibraryShortcut: Identifiable {
    let title: String
    let icon: String
    let action: () -> Void
    var id: String { icon }
}

/// Every signed-in platform at the top of the library at once: the avatars on
/// the left, the platforms' marks and the first account's name on the right,
/// then the shortcuts. On iOS tapping the identity cycles to the next
/// account and long-pressing it opens the account switcher; on macOS the
/// accounts are shown, not tapped (upstream layout).
struct LibraryAccountHeader: View {
    typealias Entry = LibraryAccountEntry

    let entries: [Entry]
    let hasCloud: Bool
    let onLogin: () -> Void
    let onCloud: () -> Void
    let onRecents: () -> Void
    let onDownloads: () -> Void
    /// Shortcuts that sit behind "more" where the row is narrow.
    let extras: [LibraryShortcut]

    #if os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAccountSwitcher = false
    /// Set when a long press opens the switcher, so the tap that ends the
    /// same touch does not also cycle the account.
    @State private var suppressNextTap = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var width: CGFloat = 0
    @State private var shortcutsWidth: CGFloat = 0
    /// The labeled rows' natural widths, read off `shortcutRulers`.
    @State private var fullRowWidth: CGFloat = .infinity
    @State private var mainRowWidth: CGFloat = .infinity

    /// The avatar's side, which is also the right column's height: the platform
    /// line sits on the avatar's top edge and the shortcuts on its bottom edge.
    static var height: CGFloat { 100 }
    /// From this width on, every account's avatar is laid out side by side.
    private static let wideWidth: CGFloat = 600

    private var isWide: Bool { width >= Self.wideWidth }

    #if os(iOS)

    /// Signed in somewhere, even if every platform is currently disabled:
    /// tapping still cycles (and enables), it does not go to login.
    private var hasAccount: Bool { !MusicAccountManager.shared.accounts.isEmpty }

    /// A tap cycles straight to the next account; no account at all goes to
    /// login, and a single account only earns a hint.
    private func tapIdentity() {
        if suppressNextTap {
            suppressNextTap = false
            return
        }
        Task {
            do {
                switch try await AggregateMode.shared.cycleToNextAccount() {
                case .noAccount:
                    onLogin()
                case .singleAccount:
                    ToastCenter.shared.show(String(localized: "只有一个账号，长按头像管理账号"))
                case .busy:
                    break
                case .switched(let item):
                    ToastCenter.shared.show(String(localized: "已切换到 \(item.provider.name) · \(item.nickname)"))
                }
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    /// A long press keeps the switcher panel, where each platform and guest
    /// can still be enabled or disabled.
    private func longPressIdentity() {
        suppressNextTap = true
        // If the ending tap never fires, do not eat the next genuine one.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            suppressNextTap = false
        }
        if entries.isEmpty && MusicAccountManager.shared.accounts.isEmpty {
            onLogin()
        } else {
            showAccountSwitcher = true
        }
    }

    /// Compact iOS widths present the switcher as a sheet: forcing a popover
    /// there (the popover content's compact adaptation) anchored under the
    /// page-top avatar with the arrow on its bottom edge left no room above
    /// the anchor, and the tap appeared to do nothing on iPhone.
    private var presentsSwitcherAsSheet: Bool {
        horizontalSizeClass == .compact
    }
    #endif

    var body: some View {
        #if os(iOS)
        interactiveHeader
        #else
        // macOS: upstream header, avatars and name are display only; account
        // switching stays on the platform capsules and sidebar entries.
        HStack(alignment: .center, spacing: Theme.Spacing.component) {
            LibraryAvatarStack(entries: entries, side: Self.height, fansOut: isWide)
            VStack(alignment: .leading, spacing: 0) {
                platformLine
                Spacer(minLength: 2)
                nameLine
                Spacer(minLength: 2)
                shortcuts
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        #endif
    }

    #if os(iOS)
    private var interactiveHeader: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.component) {
            Button(action: tapIdentity) {
                LibraryAvatarStack(entries: entries, side: Self.height, fansOut: isWide)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .onLongPressGesture(minimumDuration: 0.45) { longPressIdentity() }
            .accessibilityLabel(hasAccount ? String(localized: "切换到下一个账号") : String(localized: "登录 Coda"))
            .accessibilityHint(String(localized: "长按管理启用的账号"))
            .accessibilityIdentifier("libraryAvatarSwitcher")
            VStack(alignment: .leading, spacing: 0) {
                // The platform line and name are part of the same tap target
                // as the avatars, so the whole identity block switches.
                Button(action: tapIdentity) {
                    VStack(alignment: .leading, spacing: 6) {
                        platformLine
                        nameLine
                    }
                    #if os(iOS)
                    // The name and platform marks shuffle with the avatar
                    // stack, on the same spring.
                    .animation(
                        reduceMotion ? .easeInOut(duration: 0.2)
                            : .spring(response: 0.45, dampingFraction: 0.82),
                        value: entries
                    )
                    #endif
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onLongPressGesture(minimumDuration: 0.45) { longPressIdentity() }
                .accessibilityLabel(hasAccount ? String(localized: "切换到下一个账号") : String(localized: "登录 Coda"))
                .accessibilityHint(String(localized: "长按管理启用的账号"))
                Spacer(minLength: 2)
                shortcuts
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .sheet(isPresented: Binding(
            get: { showAccountSwitcher && presentsSwitcherAsSheet },
            set: { showAccountSwitcher = $0 }
        )) {
            AccountSwitcherPopover(fillsWidth: true)
                .presentationDetents([.fraction(0.65), .large])
                .presentationDragIndicator(.visible)
        }
        .popover(isPresented: Binding(
            get: { showAccountSwitcher && !presentsSwitcherAsSheet },
            set: { showAccountSwitcher = $0 }
        ), arrowEdge: .top) {
            AccountSwitcherPopover()
        }
    }
    #endif

    @ViewBuilder
    private var platformLine: some View {
        Group {
            if entries.count > 1 {
                HStack(spacing: 6) {
                    ForEach(entries) { PlatformMark(provider: $0.provider, size: 16) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(entries.map(\.provider.name).joined(separator: "、"))
            } else if let provider = entries.first?.provider {
                HStack(spacing: 6) {
                    PlatformMark(provider: provider, size: 16)
                    Text(provider.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            } else {
                HStack(spacing: 6) {
                    AppIconImage(cornerRadius: 4)
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text(verbatim: "Coda")
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(height: 16)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var nameLine: some View {
        if let first = entries.first {
            Text(first.nickname)
                .font(.system(size: 22, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .truncationMode(.tail)
                #if os(iOS)
                // A new front account rolls its name in from below while the
                // old one rolls out above; reduced motion only crossfades.
                .id(first.id)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
                #endif
        } else {
            #if os(iOS)
            // Plain text: the identity block's own button handles the tap
            // (a nested button here would swallow it).
            Text("登录 Coda")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            #else
            Button(action: onLogin) {
                Text("登录 Coda")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .buttonStyle(.plain)
            #endif
        }
    }

    /// The widest row that fits: every shortcut labeled, then the three main ones
    /// labeled with the rest behind "more", then four equally spaced circles.
    ///
    /// Not a `ViewThatFits`: it rebuilds its candidates on every measurement, and
    /// on iOS 18 a `Menu` among them invalidates the layout each time it is
    /// rebuilt. The library tab stays mounted, so that loop held the main thread
    /// at 100% CPU on every page from launch on. Static labels are measured
    /// instead, and only the row on screen is ever built.
    private var shortcuts: some View {
        Group {
            if fullRowWidth <= shortcutsWidth {
                labeledRow(includingExtras: true)
            } else if mainRowWidth <= shortcutsWidth {
                labeledRow(includingExtras: false)
            } else {
                circleRow
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        // `minWidth: 0` keeps a wide row from stretching the width it is chosen by.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shortcutsWidth = $0 }
        .background { shortcutRulers }
    }

    private var shortcutRulers: some View {
        ZStack {
            labeledRowRuler(includingExtras: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullRowWidth = $0 }
            labeledRowRuler(includingExtras: false)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { mainRowWidth = $0 }
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// `labeledRow`'s size without its buttons, menu and glass.
    private func labeledRowRuler(includingExtras: Bool) -> some View {
        HStack(spacing: Self.labeledRowSpacing) {
            LibraryShortcutCapsuleLabel(title: String(localized: "云盘"), icon: "icloud")
            LibraryShortcutCapsuleLabel(title: String(localized: "最近"), icon: "clock")
            LibraryShortcutCapsuleLabel(title: String(localized: "下载"), icon: "arrow.down")
            if includingExtras {
                ForEach(extras) { LibraryShortcutCapsuleLabel(title: $0.title, icon: $0.icon) }
            } else if !extras.isEmpty {
                Color.clear.frame(width: LibraryShortcutCapsule.height, height: LibraryShortcutCapsule.height)
            }
        }
        .fixedSize()
    }

    private static let labeledRowSpacing: CGFloat = 8

    // These push a page: static glass with a press scale, since interactive glass
    // keeps animating its touch response under the push on iOS 26.
    private func labeledRow(includingExtras: Bool) -> some View {
        HStack(spacing: Self.labeledRowSpacing) {
            cloudButton { LibraryShortcutCapsule(title: String(localized: "云盘"), icon: "icloud") }
            Button(action: onRecents) { LibraryShortcutCapsule(title: String(localized: "最近"), icon: "clock") }
                .buttonStyle(.pressable)
            Button(action: onDownloads) { LibraryShortcutCapsule(title: String(localized: "下载"), icon: "arrow.down") }
                .buttonStyle(.pressable)
            if includingExtras {
                ForEach(extras) { extra in
                    Button(action: extra.action) { LibraryShortcutCapsule(title: extra.title, icon: extra.icon) }
                        .buttonStyle(.pressable)
                }
            } else if !extras.isEmpty {
                moreMenu(side: LibraryShortcutCapsule.height)
            }
        }
        .fixedSize()
    }

    private var circleRow: some View {
        // Equal gaps between the circles, so the row fills the column's width.
        HStack(spacing: 0) {
            cloudButton { LibraryShortcutCircle(icon: "icloud") }
            Spacer(minLength: 8)
            Button(action: onRecents) { LibraryShortcutCircle(icon: "clock") }
                .buttonStyle(.pressable)
                .accessibilityLabel("最近")
            Spacer(minLength: 8)
            Button(action: onDownloads) { LibraryShortcutCircle(icon: "arrow.down") }
                .buttonStyle(.pressable)
                .accessibilityLabel("下载")
            if !extras.isEmpty {
                Spacer(minLength: 8)
                moreMenu(side: 48)
            }
        }
    }

    private func cloudButton(@ViewBuilder label: () -> some View) -> some View {
        Button(action: onCloud, label: label)
            .buttonStyle(.pressable)
            .disabled(!hasCloud)
            .opacity(hasCloud ? 1 : 0.4)
            .accessibilityLabel("云盘")
            .accessibilityIdentifier("profileCloud")
    }

    private func moreMenu(side: CGFloat) -> some View {
        Menu {
            ForEach(extras) { extra in
                Button(action: extra.action) { Label(extra.title, systemImage: extra.icon) }
            }
        } label: {
            LibraryShortcutCircle(icon: "ellipsis", interactive: true, side: side)
        }
        #if os(macOS)
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .accessibilityLabel("更多操作")
    }
}

/// One round icon-only shortcut.
private struct LibraryShortcutCircle: View {
    let icon: String
    /// Only the menu keeps the glass's own touch response; it opens in place.
    var interactive = false
    var side: CGFloat = 48

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: side * 20 / 48, weight: .semibold))
            .frame(width: side, height: side)
            .libraryGlass(in: Circle(), interactive: interactive)
    }
}

/// One shortcut as an icon and its name in a capsule, for wide headers.
private struct LibraryShortcutCapsule: View {
    static let height: CGFloat = 44
    let title: String
    let icon: String

    var body: some View {
        LibraryShortcutCapsuleLabel(title: title, icon: icon)
            .libraryGlass(in: Capsule())
    }
}

/// The capsule's content at its full size, without the glass.
private struct LibraryShortcutCapsuleLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(height: LibraryShortcutCapsule.height)
    }
}

extension View {
    /// The one surface every button of the library page sits on. On iOS before 26
    /// the glass does not take taps, so the shape does (see AGENTS.md).
    func libraryGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        #if os(macOS)
        compatGlass(in: shape)
            .contentShape(Rectangle())
        #else
        compatGlass(interactive: interactive, in: shape)
            .contentShape(shape)
        #endif
    }
}

/// Every signed-in account's avatar, the first one in front. Wide, they all sit
/// side by side; narrow, at most two peek out from behind the first.
private struct LibraryAvatarStack: View {
    typealias Entry = LibraryAccountEntry

    let entries: [Entry]
    let side: CGFloat
    let fansOut: Bool

    #if os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    private var step: CGFloat { fansOut ? side * 0.4 : 14 }

    /// iOS stack-switch motion: cards behind the front sit turned away, so
    /// cycling reads as the front card receding into the stack while the
    /// next one swings flat and grows to the top. macOS keeps the flat
    /// stack, and reduced motion drops the turn entirely.
    private func turn(for depth: Int) -> Double {
        #if os(iOS)
        reduceMotion || depth == 0 || fansOut ? 0 : -16
        #else
        0
        #endif
    }

    /// Cards entering or leaving the shown stack (more accounts than peek
    /// out): the outgoing front slides off the leading edge and fades, the
    /// incoming tail slips in from behind. Reduced motion crossfades.
    private var cardTransition: AnyTransition {
        #if os(iOS)
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .offset(x: step * 2).combined(with: .scale(scale: 0.7)).combined(with: .opacity),
            removal: .offset(x: -side * 0.35).combined(with: .scale(scale: 0.85)).combined(with: .opacity)
        )
        #else
        return .identity
        #endif
    }
    private var shownBehind: Int { min(max(entries.count - 1, 0), fansOut ? entries.count : 2) }

    var body: some View {
        let behind = shownBehind
        ZStack(alignment: .leading) {
            if entries.isEmpty {
                placeholder
                    .frame(width: side, height: side)
                    .clipShape(Circle())
            }
            ForEach(Array(entries.prefix(behind + 1).enumerated()), id: \.element.id) { depth, entry in
                avatar(entry)
                    .frame(width: side, height: side)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.background, lineWidth: depth == 0 ? 0 : 2))
                    .scaleEffect(fansOut ? 1 : 1 - CGFloat(depth) * 0.12, anchor: .trailing)
                    .rotation3DEffect(
                        .degrees(turn(for: depth)),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: .leading,
                        perspective: 0.6
                    )
                    .offset(x: CGFloat(depth) * step)
                    .opacity(fansOut || depth == 0 ? 1 : 0.75 - Double(depth) * 0.15)
                    .zIndex(Double(entries.count - depth))
                    .transition(cardTransition)
            }
        }
        .frame(width: side + CGFloat(behind) * step, height: side, alignment: .leading)
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: fansOut)
        #if os(iOS)
        // Cycling reorders `entries`; each card springs to its new depth
        // (offset, scale, turn, opacity), so the old front recedes into
        // the stack as the next rises to the top. A tap mid-flight simply
        // retargets the spring from the current presentation values, and
        // taps during the account switch itself are still dropped by
        // `cycleToNextAccount` (.busy), so rapid taps cannot reorder.
        .animation(
            reduceMotion ? .easeInOut(duration: 0.2)
                : .spring(response: 0.45, dampingFraction: 0.82),
            value: entries
        )
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entries.isEmpty ? String(localized: "未登录") : entries.map(\.nickname).joined(separator: "、"))
    }

    @ViewBuilder
    private func avatar(_ entry: Entry) -> some View {
        CachedAsyncImage(url: entry.avatarURL.flatMap(URL.init(string:))) { placeholder }
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            Image(systemName: "person.fill")
                .font(.system(size: side * 0.4))
                .foregroundStyle(.secondary)
        }
    }
}
