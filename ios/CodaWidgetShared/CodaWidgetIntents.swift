// CodaWidgetIntents.swift — playback intents behind the widget buttons.
// Compiled into BOTH the app target and the CodaWidget extension target:
// the widget needs the types to build `Button(intent:)`, and the app needs
// them because AudioPlaybackIntent is performed by the containing app
// (launched in the background if needed), which is the only process that
// can actually drive the player.

import AppIntents
import Foundation

enum CodaWidgetCommandAction: String {
    case togglePlayPause
    case next
    case previous
}

/// Set by the app at launch (see CodaWidgetAppGlue). In the extension
/// process it stays nil and dispatch falls back to the shared command queue.
@MainActor
enum CodaWidgetIntentHandler {
    static var handler: ((CodaWidgetCommandAction) -> Void)?

    static func dispatch(_ action: CodaWidgetCommandAction) {
        if let handler {
            handler(action)
        } else {
            CodaWidgetStore.enqueueCommand(action: action.rawValue)
        }
    }
}

// Interactive widget buttons require iOS 17, which is also where
// AudioPlaybackIntent appears; on iOS 16 the widget is display-only and a
// tap opens the app. Keeping the deployment target at 16 therefore costs
// nothing but the buttons there.

@available(iOS 17.0, *)
struct CodaTogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放/暂停"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { CodaWidgetIntentHandler.dispatch(.togglePlayPause) }
        return .result()
    }
}

@available(iOS 17.0, *)
struct CodaNextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "下一首"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { CodaWidgetIntentHandler.dispatch(.next) }
        return .result()
    }
}

@available(iOS 17.0, *)
struct CodaPreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "上一首"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { CodaWidgetIntentHandler.dispatch(.previous) }
        return .result()
    }
}
