import SwiftUI

struct SleepTimerMenu: View {
    @ObservedObject private var player: PlayerService
    @ObservedObject private var sleepTimer: SleepTimer
    /// Custom capsule popup: close it when an option is chosen.
    var onAction: (() -> Void)? = nil
    var showsChevron = false

    init(player: PlayerService, onAction: (() -> Void)? = nil, showsChevron: Bool = false) {
        _player = ObservedObject(wrappedValue: player)
        _sleepTimer = ObservedObject(wrappedValue: player.sleepTimer)
        self.onAction = onAction
        self.showsChevron = showsChevron
    }

    var body: some View {
        Menu {
            if let activeStatus {
                Label(activeStatus, systemImage: "timer")
                    .disabled(true)
                Divider()
            }

            ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                Button(String(localized: "\(minutes) 分钟")) {
                    onAction?()
                    sleepTimer.schedule(afterMinutes: minutes)
                }
                .disabled(!player.hasCurrentTrack)
            }

            Button {
                onAction?()
                sleepTimer.scheduleAtEndOfCurrentTrack()
            } label: {
                Label("当前歌曲结束时停止", systemImage: "music.note")
            }
            .disabled(!player.hasCurrentTrack)

            if sleepTimer.state.isActive {
                Divider()
                Button("取消睡眠定时", role: .destructive) {
                    onAction?()
                    sleepTimer.cancel()
                }
            }
        } label: {
            if showsChevron {
                HStack(spacing: 0) {
                    Label(menuTitle, systemImage: sleepTimer.state.isActive ? "timer.circle.fill" : "timer")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            } else {
                Label(menuTitle, systemImage: sleepTimer.state.isActive ? "timer.circle.fill" : "timer")
            }
        }
        .disabled(!player.hasCurrentTrack && !sleepTimer.state.isActive)
    }

    private var menuTitle: String {
        switch sleepTimer.state {
        case .inactive:
            return String(localized: "睡眠定时")
        case .countdown:
            return String.localizedStringWithFormat(
                String(localized: "睡眠定时（剩余 %@）"),
                remainingDuration
            )
        case .endOfCurrentTrack:
            return String(localized: "睡眠定时（本曲结束）")
        }
    }

    private var activeStatus: String? {
        switch sleepTimer.state {
        case .inactive:
            return nil
        case .countdown:
            return String.localizedStringWithFormat(
                String(localized: "剩余 %@"),
                remainingDuration
            )
        case .endOfCurrentTrack:
            return String(localized: "将在当前歌曲结束时停止")
        }
    }

    private var remainingDuration: String {
        guard case .countdown(let deadline) = sleepTimer.state else { return "" }
        return Formatters.duration(max(0, deadline.timeIntervalSinceNow))
    }
}
