import Foundation
import Observation
import UIKit
import UserNotifications

@MainActor @Observable final class PushRouter {
    var wanted: PushTarget?
    private(set) var problem: String?
    private var token: String?
    private var registered: String?
    private var syncing = false
    private var syncAgain = false

    func start() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        UIApplication.shared.registerForRemoteNotifications()
        await sync()
    }

    func received(_ data: Data) async {
        token = data.map { String(format: "%02x", $0) }.joined()
        await sync()
    }

    func registrationFailed() { problem = "iOS gave no push token." }

    func forget() {
        registered = nil
        problem = nil
    }

    func sync() async {
        if syncing {
            syncAgain = true
            return
        }
        syncing = true
        defer { syncing = false }
        repeat {
            syncAgain = false
            await syncOnce()
        } while syncAgain
    }

    private func syncOnce() async {
        let allowed = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
        guard let want = allowed ? token : "", want != registered else { return }
        do {
            guard let client = try Endpoint.client(transport: AppTailnet.gate) else { return }
            try await client.setPush(token: want, env: Self.environment, with: try SharedVault.readSigner())
            registered = want
            problem = nil
        } catch {
            problem = "Notifications are not set up with the broker yet."
        }
    }

    private static var environment: String {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url) else { return "production" }
        let text = String(decoding: raw, as: UTF8.self)
        return text.contains(/<key>aps-environment<\/key>\s*<string>development<\/string>/) ? "sandbox" : "production"
    }
}

@MainActor final class AppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    let router = PushRouter()

    let tailnet = AppTailnet.keeper

    func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        tailnet.setActive(app.applicationState == .active)
        let lifecycle = NotificationCenter.default
        lifecycle.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppTailnet.keeper.wentBackground() }
        }
        lifecycle.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await AppTailnet.keeper.becameActive() }
        }
        tailnet.launch()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        return true
    }

    private static var categories: Set<UNNotificationCategory> {
        let approve = UNNotificationAction(identifier: NotificationNames.approve, title: "Approve", options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: NotificationNames.deny, title: "Deny", options: [.destructive])
        let open = UNNotificationAction(identifier: NotificationNames.open, title: "Open", options: [.foreground])
        let start = UNNotificationAction(identifier: NotificationNames.start, title: "Start session", options: [.foreground])
        let make = { (id: String, hidden: String, actions: [UNNotificationAction]) in
            UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: hidden, options: [])
        }
        return [make(NotificationNames.pending, "Approval waiting", [deny, open]),
                make(NotificationNames.quick, "Approval waiting", [approve, deny, open]),
                make(NotificationNames.alert, "New alert", [open, start]),
                make(NotificationNames.deviceCode, "Sign-in code waiting", [open])]
    }

    func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Task { await router.received(token) }
    }

    func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        router.registrationFailed()
    }

    func application(_ app: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let event = PushEvent(info), case .clear = event else { return .noData }
        DeliveredCenter.remove(Delivered.cleared(by: event, among: await DeliveredCenter.list()))
        return .newData
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let content = response.notification.request.content
        let event = PushEvent(content.userInfo)
        let fingerprint = content.userInfo["fingerprint"] as? String
        let quick = content.categoryIdentifier == NotificationNames.quick
        let identifier = response.notification.request.identifier
        let action = response.actionIdentifier
        Task { @MainActor in
            switch action {
            case NotificationNames.approve: await act(.approve, event, quick ? fingerprint : nil, identifier)
            case NotificationNames.deny: await act(.deny, event, fingerprint, identifier)
            case NotificationNames.open, UNNotificationDefaultActionIdentifier:
                if let target = event?.opens { router.wanted = target }
            case NotificationNames.start:
                if let target = event?.starts { router.wanted = target }
            default: break
            }
            done()
        }
    }

    private func act(_ decision: Decision, _ event: PushEvent?, _ fingerprint: String?, _ identifier: String) async {
        guard case .approval(let id) = event else { return }
        let background = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(background) }
        switch await Self.decide(decision, id, fingerprint) {
        case .done:
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        case .replace(let text):
            let content = UNMutableNotificationContent()
            content.title = "Approval #\(id)"
            content.body = text
            content.userInfo = PushEvent.approvalInfo(id)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }

    private static func decide(_ decision: Decision, _ id: Int, _ fingerprint: String?) async -> ActionOutcome {
        guard let fingerprint, !fingerprint.isEmpty else { return .openApp }
        guard await AppTailnet.keeper.readyForAction() else { return .tailnet(AppTailnet.keeper.state) }
        do {
            guard let client = try Endpoint.client(transport: AppTailnet.gate) else { return .openApp }
            let signer = decision == .approve ? try Vault.quickSigner() : try SharedVault.readSigner()
            try await client.decide(id: id, fingerprint: fingerprint, decision, with: signer,
                                    key: decision == .approve ? .quick : .read)
            return .done
        } catch {
            return .of(error, locked: isLocked(error), device: UIDevice.current.model)
        }
    }

    private static func isLocked(_ error: any Error) -> Bool {
        if case VaultError.keychain(errSecInteractionNotAllowed) = error { return true }
        return !UIApplication.shared.isProtectedDataAvailable
    }
}

enum DeliveredCenter {
    static func list() async -> [DeliveredPush] {
        await UNUserNotificationCenter.current().deliveredNotifications().compactMap { note in
            PushEvent(note.request.content.userInfo).map {
                DeliveredPush(identifier: note.request.identifier, date: note.date, event: $0)
            }
        }
    }

    static func remove(_ identifiers: [String]) {
        if !identifiers.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers) }
    }
}
