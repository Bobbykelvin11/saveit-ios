import AppIntents

/// "Save link with SaveIt": a Shortcuts action that runs inside the main app WITHOUT opening it, so a link shared
/// through a Shortcut (Share Sheet › your shortcut) goes straight into the durable background queue.
/// One-time setup: Shortcuts › + › Save link with SaveIt › (i) › Show in Share Sheet.
struct SaveLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Save link with SaveIt"
    static let description = IntentDescription("Saves the video or photo behind a link to Photos, in the background.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Link", description: "A link, or any text that contains one")
    var link: String

    static var parameterSummary: some ParameterSummary {
        Summary("Save \(\.$link) with SaveIt")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let url = LinkDetector.firstURL(in: link) else {
            return .result(dialog: "I couldn't find a link in that.")
        }
        guard let job = await JobEngine.shared.enqueueAndAwaitHandoff(url, timeout: 20) else {
            return .result(dialog: "Couldn't queue that link.")
        }
        switch job.stage {
        case .failed:
            return .result(dialog: IntentDialog(stringLiteral: job.lastError ?? "Couldn't save that link."))
        case .done:
            return .result(dialog: "Saved to Photos.")
        default:
            return .result(dialog: "Saving in the background. You'll get a notification when it's in Photos.")
        }
    }
}

struct SaveItShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SaveLinkIntent(),
                    phrases: ["Save a link with \(.applicationName)", "Download with \(.applicationName)"],
                    shortTitle: "Save link",
                    systemImageName: "arrow.down.circle.fill")
    }
}
