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
    /// Runs `change` as an in-place cross-fade on macOS: the window fade
    /// starts first so it captures the outgoing page, and the change itself
    /// runs with animations disabled so no slide sneaks in underneath.
    /// Elsewhere the change simply runs, keeping the system animation.
    static func performInPlaceFade(_ change: () -> Void) {
        #if os(macOS)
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
