import AppKit
import CompanionCore
import SwiftUI

/// What the Listening settings show (6 December 2026), apart from the
/// controller, so the render harness can draw each state.
struct ListeningSettingsModel {
    var settings: ListeningController.Settings
    var service: ListeningController.Service
    /// Songs counted for the account and not yet sent.
    var waiting = 0
}

struct ListeningSettingsActions {
    var setHistory: (Bool) -> Void = { _ in }
    var setRetention: (ListeningHistory.Retention) -> Void = { _ in }
    var setSendsNowPlaying: (Bool) -> Void = { _ in }
    var clearHistory: () -> Void = {}
    var showHistory: () -> Void = {}
    var connect: (String) async -> ListeningController.ConnectResult = { _ in .unreachable }
    var disconnect: () -> Void = {}
}

/// The Listening window: the private history and ListenBrainz, each off
/// until turned on here, each saying what it keeps and where.
struct ListeningSettingsView: View {
    let model: ListeningSettingsModel
    let actions: ListeningSettingsActions

    @State private var token = ""
    @State private var connecting = false
    @State private var problem: String?
    @State private var confirmingHistoryOff = false
    @State private var confirmingClear = false
    @State private var confirmingDisconnect = false
    /// A shorter Keep History For, until confirmed: it deletes older songs.
    @State private var shorterRetention: ListeningHistory.Retention?

    /// `problem`, `token` and `connecting` start the window in a state, for
    /// the render harness.
    init(model: ListeningSettingsModel, actions: ListeningSettingsActions, problem: String? = nil,
         token: String = "", connecting: Bool = false) {
        self.model = model
        self.actions = actions
        _problem = State(initialValue: problem)
        _token = State(initialValue: token)
        _connecting = State(initialValue: connecting)
    }

    var body: some View {
        Form {
            historySection
            listenBrainzSection
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .alert("Turn off listening history?", isPresented: $confirmingHistoryOff) {
            Button("Turn Off and Delete", role: .destructive) { actions.setHistory(false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every song in your listening history will be deleted from this Mac. This can’t be undone.")
        }
        .alert("Delete older songs?", isPresented: Binding(get: { shorterRetention != nil }, set: { if !$0 { shorterRetention = nil } })) {
            Button("Delete", role: .destructive) {
                if let shorterRetention { actions.setRetention(shorterRetention) }
                shorterRetention = nil
            }
            Button("Cancel", role: .cancel) { shorterRetention = nil }
        } message: {
            Text(shorterRetention == .month
                 ? "Songs played more than a month ago will be deleted from this Mac. This can’t be undone."
                 : "Songs played more than a year ago will be deleted from this Mac. This can’t be undone.")
        }
        .alert("Clear listening history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive, action: actions.clearHistory)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every song in your listening history will be deleted from this Mac. This can’t be undone.")
        }
        .alert("Disconnect from ListenBrainz?", isPresented: $confirmingDisconnect) {
            Button("Disconnect", role: .destructive, action: actions.disconnect)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(disconnectMessage)
        }
    }

    // MARK: History

    private var historySection: some View {
        Section {
            Toggle(isOn: Binding(get: { model.settings.historyOn }, set: { on in
                if on { actions.setHistory(true) } else { confirmingHistoryOff = true }
            })) {
                Text("Listening History")
                Text("Keep a private record of the music played on this Mac.")
            }
            if model.settings.historyOn {
                Picker("Keep History For", selection: Binding(get: { model.settings.retention }, set: { chosen in
                    if Self.keepsLess(chosen, than: model.settings.retention) {
                        shorterRetention = chosen
                    } else {
                        actions.setRetention(chosen)
                    }
                })) {
                    Text("1 Month").tag(ListeningHistory.Retention.month)
                    Text("1 Year").tag(ListeningHistory.Retention.year)
                    Text("Forever").tag(ListeningHistory.Retention.forever)
                }
                HStack {
                    Button("View History", action: actions.showHistory)
                    Spacer()
                    Button("Clear History…") { confirmingClear = true }
                }
            }
        } header: {
            Text("History")
        } footer: {
            // Apart from ListenBrainz, which counts songs for itself and
            // never reads the history.
            Text("Your listening history is stored locally on this Mac and is not shared by Second Chair. It is separate from ListenBrainz.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: ListenBrainz

    @ViewBuilder
    private var listenBrainzSection: some View {
        Section {
            if let name = model.settings.listenBrainzUser {
                LabeledContent("Account", value: name)
                LabeledContent("Status") { status }
                if model.service == .needsToken {
                    Text(needsTokenText)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    tokenEntry
                }
                Toggle(isOn: Binding(get: { model.settings.sendsNowPlaying }, set: { actions.setSendsNowPlaying($0) })) {
                    Text("Show What’s Playing Now")
                    Text("Anyone can see each song on your profile as it starts.")
                }
                HStack {
                    Spacer()
                    Button("Disconnect…") { confirmingDisconnect = true }
                }
            } else {
                Text("Automatically track your listening activity on ListenBrainz. To connect your account, enter your ListenBrainz user token.")
                    .fixedSize(horizontal: false, vertical: true)
                tokenEntry
            }
        } header: {
            Text("ListenBrainz")
        } footer: {
            // As `ListenRule` counts and `ListenBrainz.body` sends: songs
            // over 30 s; title, artist, album, length, start time, Apple
            // Music link, and the app. 30 and seconds stay on one line.
            VStack(alignment: .leading, spacing: 6) {
                Text("Your listening activity on ListenBrainz is public. Songs longer than 30\u{00A0}seconds are submitted after half their duration or four minutes of listening, whichever comes first.")
                Text("Submissions include the song title, artist, album, duration, start time, Apple Music link (when available) and Second Chair as the submitting app. Music played independently on your iPhone is not included.")
            }
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var tokenEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField("User Token", text: $token, prompt: Text("User token"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onSubmit(connect)
                .disabled(connecting)
            HStack {
                Link("Find Your Token", destination: ListenBrainz.tokenPage)
                Spacer()
                if connecting { ProgressView().controlSize(.small) }
                // With an account already, this replaces its token.
                Button(model.settings.listenBrainzUser == nil ? "Connect" : "Update Token", action: connect)
                    .disabled(connecting || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var status: some View {
        Group {
            switch model.service {
            case .off, .upToDate: Text("Up to date")
            case .sending: Text("Submitting…")
            case .waiting(let count, let until): Text(Self.waiting(count: count, until: until))
            case .needsToken:
                Label("Needs a new token", systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
            }
        }
        .foregroundStyle(.secondary)
    }

    static func waiting(count: Int, until: Date?, now: Date = Date()) -> String {
        let songs = count == 1 ? "1 song waiting" : "\(count) songs waiting"
        guard let until, until > now else { return songs }
        return "\(songs), trying again at \(until.formatted(date: .omitted, time: .shortened))"
    }

    private var disconnectMessage: String {
        let removed = "Your user token will be removed from this Mac. Songs already submitted will remain on ListenBrainz."
        // A send under way is cancelled, but ListenBrainz may have it already.
        let underway = model.service == .sending ? ", though any being submitted now may still arrive" : ""
        switch model.waiting {
        case 0: return removed
        case 1: return "The song waiting won’t be submitted\(underway). " + removed
        default: return "The \(model.waiting) songs waiting won’t be submitted\(underway). " + removed
        }
    }

    private var needsTokenText: String {
        let lead = "ListenBrainz no longer accepts your user token."
        switch model.waiting {
        case 0: return "\(lead) Enter a new one to continue submitting songs."
        case 1: return "\(lead) Enter a new one for this account to submit the song waiting."
        default: return "\(lead) Enter a new one for this account to submit the \(model.waiting) songs waiting."
        }
    }

    /// What the window says when connecting fails.
    static func problem(for result: ListeningController.ConnectResult) -> String? {
        switch result {
        case .connected: nil
        case .invalid: "ListenBrainz doesn’t recognise that token. Check it and try again."
        case .unreachable: "ListenBrainz can’t be reached. Check your connection and try again."
        case .couldNotSave: "Your user token couldn’t be saved in the keychain. Try again."
        }
    }

    static func keepsLess(_ new: ListeningHistory.Retention, than old: ListeningHistory.Retention) -> Bool {
        func days(_ retention: ListeningHistory.Retention) -> Double { retention.interval ?? .infinity }
        return days(new) < days(old)
    }

    private func connect() {
        let entered = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty, !connecting else { return }
        connecting = true
        problem = nil
        Task {
            let result = await actions.connect(entered)
            connecting = false
            if result == .connected { token = "" }
            problem = Self.problem(for: result)
        }
    }
}

/// The live window, on the controller.
struct ListeningSettingsWindow: View {
    let controller: ListeningController
    let showHistory: () -> Void

    var body: some View {
        ListeningSettingsView(
            model: ListeningSettingsModel(settings: controller.settings, service: controller.service, waiting: controller.waiting),
            actions: ListeningSettingsActions(
                setHistory: { controller.setHistory($0) },
                setRetention: { controller.setRetention($0) },
                setSendsNowPlaying: { controller.setSendsNowPlaying($0) },
                clearHistory: { Task { await controller.clearHistory() } },
                showHistory: showHistory,
                connect: { await controller.connect(token: $0) },
                disconnect: { Task { await controller.disconnect() } }))
    }
}
