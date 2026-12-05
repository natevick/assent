import AppIntents
import AVFoundation
import Foundation
import UIKit

@MainActor enum VoiceWiring {
    static var desk: VoiceDesk {
        VoiceDesk(
            blocked: { @MainActor in
                await AppTailnet.keeper.readyForAction() ? nil : .tailnet(AppTailnet.keeper.state)
            },
            delivered: { await DeliveredCenter.list() },
            fetch: { @MainActor id in
                guard let client = try? Endpoint.client(transport: AppTailnet.gate),
                      let signer = try? SharedVault.readSigner() else { return .failed }
                return await NotificationFetcher(client: client, signer: signer, started: .now).request(id)
            },
            decide: { @MainActor decision, id, fingerprint in
                await AppDelegate.decide(decision, id, fingerprint)
            },
            remove: { @MainActor identifiers in DeliveredCenter.remove(identifiers) },
            approveBlocked: { @MainActor in
                !UIApplication.shared.isProtectedDataAvailable && !onCarPlay
            })
    }

    static var onCarPlay: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
    }
}

struct WaitingIntent: AppIntent {
    static let title: LocalizedStringResource = "What's waiting"
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await VoiceWiring.desk.waiting()))
    }
}

struct ApproveIntent: AppIntent {
    static let title: LocalizedStringResource = "Approve the oldest request"
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let spoken = await VoiceWiring.desk.act(.approve) { prompt in
            try await requestConfirmation(actionName: .send, dialog: IntentDialog(stringLiteral: prompt))
        }
        return .result(dialog: IntentDialog(stringLiteral: spoken))
    }
}

struct DenyIntent: AppIntent {
    static let title: LocalizedStringResource = "Deny the oldest request"
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let spoken = await VoiceWiring.desk.act(.deny) { prompt in
            try await requestConfirmation(actionName: .send, dialog: IntentDialog(stringLiteral: prompt))
        }
        return .result(dialog: IntentDialog(stringLiteral: spoken))
    }
}

struct AssentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WaitingIntent(), phrases: ["What's waiting in \(.applicationName)",
                                                       "What's waiting on \(.applicationName)",
                                                       "Check \(.applicationName)"],
                    shortTitle: "What's waiting", systemImageName: "tray")
        AppShortcut(intent: ApproveIntent(), phrases: ["Approve in \(.applicationName)",
                                                       "Approve with \(.applicationName)",
                                                       "\(.applicationName) approve"],
                    shortTitle: "Approve", systemImageName: "checkmark.circle")
        AppShortcut(intent: DenyIntent(), phrases: ["Deny in \(.applicationName)",
                                                    "Deny with \(.applicationName)",
                                                    "\(.applicationName) deny"],
                    shortTitle: "Deny", systemImageName: "xmark.circle")
    }
}
