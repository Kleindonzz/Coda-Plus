import SwiftUI
#if os(macOS)
import AppKit
import QuartzCore
#endif

/// On macOS, playlist, album and artist detail pages cross-fade in place
/// instead of sliding in from the right; returning from them fades back out.
/// Every other macOS navigation keeps the system push/pop, and iOS keeps the
/// system slide for these pages too.
///
/// macOS has no navigation controller to ask for a custom animator, so the
/// path binding adds a fade `CATransition` to the window's content layer and
/// suppresses the stack's own slide for that one change; the sidebar and
/// player bar are identical across the change, so only the page visibly
/// fades. Every entry route funnels through that binding: `NavigationLink`
/// pushes append through the stack's path, and programmatic entries
/// (`openDestination`, sidebar playlists, player source links, context menus)
/// all assign through `MainWindow.binding(for:)`.
extension Destination {
    /// Pages that fade rather than slide on macOS: playlists (including
    /// Coda's own, radar and sidebar playlists), albums and artists.
    var isFadeDetail: Bool {
        switch self {
        case .playlist, .radarPlaylist, .codaPlaylist, .album, .artist:
            return true
        case .sidebar(.playlist), .sidebar(.codaPlaylist):
            return true
        default:
            return false
        }
    }

    /// Whether moving the stack from `old` to `new` enters or leaves a fade
    /// detail page: a push whose new top is a detail, a pop whose old top is
    /// a detail, or a same-depth swap of the top page involving a detail.
    static func isDetailFadeTransition(from old: [Destination], to new: [Destination]) -> Bool {
        guard old != new else { return false }
        if new.count > old.count {
            return new.starts(with: old) && (new.last?.isFadeDetail ?? false)
        }
        if old.count > new.count {
            return old.starts(with: new) && (old.last?.isFadeDetail ?? false)
        }
        guard old.dropLast() == new.dropLast() else { return false }
        return (old.last?.isFadeDetail ?? false) || (new.last?.isFadeDetail ?? false)
    }
}

extension Binding where Value == [Destination] {
    /// Watches stack changes so detail pages can fade on macOS. On iOS the
    /// binding is returned untouched, keeping the system slide animation.
    func detailFadeTransition() -> Binding<[Destination]> {
        #if os(macOS)
        let base = self
        return Binding(
            get: { base.wrappedValue },
            set: { newValue in
                let oldValue = base.wrappedValue
                guard Destination.isDetailFadeTransition(from: oldValue, to: newValue) else {
                    base.wrappedValue = newValue
                    return
                }
                DetailFadeTransition.performInPlaceFade {
                    base.wrappedValue = newValue
                }
            }
        )
        #else
        return self
        #endif
    }
}

enum DetailFadeTransition {
    #if os(macOS)
    /// Until when the navigation stack must not slide. The binding setter
    /// runs before SwiftUI renders the new stack, but a disabled-animation
    /// transaction around the assignment alone does not reach the stack's
    /// own push/pop animation, which is scheduled during that render. The
    /// stack therefore also carries `DetailFadeStackTransaction`, which
    /// reads this deadline while rendering and suppresses the slide there;
    /// the window fade above is the only motion. Time-boxed so animations
    /// inside the detail page (hover zoom, loading cross-fade) resume as
    /// soon as the navigation settles.
    private static var suppressStackSlideUntil: Date?

    static var isSuppressingStackSlide: Bool {
        guard let until = suppressStackSlideUntil else { return false }
        return Date() < until
    }
    #endif

    /// Runs `change` as an in-place cross-fade on macOS: the window fade
    /// starts first so it captures the outgoing page, and the change itself
    /// runs with animations disabled so no slide sneaks in underneath.
    /// Elsewhere the change simply runs, keeping the system animation.
    static func performInPlaceFade(_ change: () -> Void) {
        #if os(macOS)
        suppressStackSlideUntil = Date().addingTimeInterval(duration + 0.15)
        prepareMacFade()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
        #else
        change()
        #endif
    }

    #if os(macOS)
    private static var duration: TimeInterval {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.15 : 0.28
    }

    /// Starts the cross-fade on the key window's content layer. Called just
    /// before the page changes, so the transition captures the outgoing page
    /// and fades the incoming one in over it, in place.
    private static func prepareMacFade() {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            guard let contentView = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView
            else { return }
            contentView.wantsLayer = true
            let transition = CATransition()
            transition.type = .fade
            transition.duration = duration
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            contentView.layer?.add(transition, forKey: "coda.detailFade")
        }
    }
    #endif
}

/// Suppresses the macOS `NavigationStack` slide while a detail fade is in
/// flight. Applied to the stack itself so the disabled-animation transaction
/// is in force during the render that schedules the push/pop, not just
/// around the path assignment. A tick after each path change re-evaluates
/// the transaction once the suppression window has passed, so animations
/// inside the page are not left disabled. Inert on iOS, which keeps the
/// system slide.
private struct DetailFadeStackTransaction: ViewModifier {
    let path: [Destination]
    @State private var tick = false

    func body(content: Content) -> some View {
        let _ = tick
        return content
            .transaction { transaction in
                #if os(macOS)
                if DetailFadeTransition.isSuppressingStackSlide {
                    transaction.disablesAnimations = true
                    transaction.animation = nil
                }
                #endif
            }
            .task(id: path) {
                try? await Task.sleep(for: .milliseconds(500))
                tick.toggle()
            }
    }
}

extension View {
    /// Keeps macOS detail navigation an in-place fade: no whole-page slide
    /// entering or leaving playlist, album and artist pages.
    func detailFadeStackTransaction(path: [Destination]) -> some View {
        modifier(DetailFadeStackTransaction(path: path))
    }
}
