import Foundation
import Testing

@testable import CodaCore

@Suite struct AutoPlayModeTests {
    @Test func offNeverTriggers() {
        #expect(!AutoPlayMode.off.shouldTrigger(isFirstEntry: true))
        #expect(!AutoPlayMode.off.shouldTrigger(isFirstEntry: false))
    }

    @Test func firstEntryTriggersOnlyOnTheFirstEntry() {
        #expect(AutoPlayMode.firstEntry.shouldTrigger(isFirstEntry: true))
        #expect(!AutoPlayMode.firstEntry.shouldTrigger(isFirstEntry: false))
    }

    @Test func everyOpenTriggersOnEveryEntry() {
        #expect(AutoPlayMode.everyOpen.shouldTrigger(isFirstEntry: true))
        #expect(AutoPlayMode.everyOpen.shouldTrigger(isFirstEntry: false))
    }

    @Test func storedValuesRoundTrip() {
        for mode in AutoPlayMode.allCases {
            #expect(AutoPlayMode(rawValue: mode.rawValue) == mode)
        }
        // An unknown stored value falls back to off in SettingsManager.
        #expect(AutoPlayMode(rawValue: "sometimes") == nil)
    }

    @Test func retriesAreBoundedAndBackOff() {
        #expect(AutoPlayMode.maximumAttempts == 3)
        #expect(AutoPlayMode.retryDelay(afterAttempt: 0) == .seconds(2))
        #expect(AutoPlayMode.retryDelay(afterAttempt: 1) == .seconds(5))
        #expect(AutoPlayMode.retryDelay(afterAttempt: 2) == .seconds(5))
    }
}
