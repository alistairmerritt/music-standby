import StandByKit
import SwiftUI

/// Settings › Lock Screen & StandBy › Show Music As (24 November 2026, as
/// Player Display; renamed 21 December 2026, as "Player Display" didn't say
/// what it chose): Automatic, Now Playing or Live Activity, one at a time,
/// with a checkmark, as in iOS's own Settings.
struct PlayerDisplayPage: View {
    @AppStorage(PlayerDisplay.key, store: LiveActivityController.defaults) private var displayRaw = ""
    @State private var problem: String?
    @State private var switching = false

    private var display: PlayerDisplay { PlayerDisplay(rawValue: displayRaw) ?? LiveActivityController.display }

    var body: some View {
        Form {
            Section {
                ForEach(PlayerDisplay.allCases) { option in
                    ChoiceRow(title: option.title + (option == .automatic ? " (Recommended)" : ""), detail: option.summary,
                              isSelected: option == display, disabled: switching) { choose(option) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if display.usesLiveActivity && !LiveActivityController.systemAllows {
                        Text("Live Activities are turned off for Second Chair in the Settings app.").foregroundStyle(.red)
                    }
                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle("Show Music As")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choose(_ option: PlayerDisplay) {
        guard option != display else { return }
        problem = nil
        switching = true
        Task {
            problem = await LiveActivityController.shared.setDisplay(option)
            switching = false
        }
    }
}
