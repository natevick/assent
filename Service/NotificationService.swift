import Foundation
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    private static let nodes = ServiceNodes(make: {
        TailnetFactory.make(TailnetHome.config(idiom: TailnetHome.idiom, settings: TailnetSettings()))
    })
    private var delivery: Delivery?
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let received = Date()
        let started = ContinuousClock.now
        let delivery = Delivery(request.content, contentHandler)
        self.delivery = delivery
        guard let event = PushEvent(request.content.userInfo), ServiceNodeRule.needsBroker(event),
              let signer = try? SharedVault.readSigner() else { return delivery.finish() }
        let settings = TailnetSettings()
        guard settings.builtIn else {
            let system = TailnetGate(settings: settings, route: { TailnetRoute(state: .signedOut, proxied: nil) })
            guard let client = try? Endpoint.client(transport: system) else { return delivery.finish() }
            work = Task {
                await Self.handle(event, client, signer, delivery, started)
                delivery.finish()
            }
            return
        }
        guard ServiceNodeRule.starts(builtIn: true, hasState: TailnetFactory.hasState(TailnetHome.folder),
                                     appNodeAge: TailnetHome.appNodeAge) else { return delivery.finish() }
        work = Task {
            await ServiceRun.deliver(received: received, receivedAt: started, now: { Date() }, nodes: Self.nodes, fetch: { transport, budget in
                guard let client = try? Endpoint.client(transport: transport) else { return }
                await Self.handle(event, client, signer, delivery, budget)
            }, finish: { delivery.finish() })
        }
    }

    private static func handle(_ event: PushEvent, _ client: DeviceClient, _ signer: any DeviceSigner, _ delivery: Delivery,
                               _ started: ContinuousClock.Instant) async {
        guard case .approval(let id) = event else {
            try? await client.receipt(event, with: signer)
            return
        }
        let fetcher = NotificationFetcher(client: client, signer: signer, started: started)
        switch await fetcher.request(id) {
        case .found(let found):
            delivery.fill(found, found.card)
            var card = found.card
            card.tail = await fetcher.sessionTail(id)
            if card.tail != nil { delivery.fill(found, card) }
        case .gone:
            delivery.gone(id)
        case .failed:
            break
        }
    }

    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        delivery?.finish()
        Task { await Self.nodes.closeNow() }
    }
}

final class Delivery: @unchecked Sendable {
    private let lock = NSLock()
    private var content: UNNotificationContent
    private var handler: ((UNNotificationContent) -> Void)?

    init(_ content: UNNotificationContent, _ handler: @escaping (UNNotificationContent) -> Void) {
        self.content = content
        self.handler = handler
    }

    func fill(_ found: DeviceRequest, _ card: NotificationCard) {
        guard let encoded = card.encoded else { return }
        change { next in
            next.title = card.title
            next.subtitle = card.subtitle
            next.body = card.body
            next.threadIdentifier = found.thread
            next.categoryIdentifier = found.offersQuickApprove ? NotificationNames.quick : NotificationNames.pending
            next.userInfo = ["t": "approval", "id": card.id, "fingerprint": card.fingerprint, NotificationCard.userInfoName: encoded]
        }
    }

    func gone(_ id: Int) {
        change { next in
            next.title = "Approval #\(id)"
            next.body = "Already decided or expired."
            next.categoryIdentifier = ""
        }
    }

    func finish() {
        lock.lock()
        let (done, content) = (handler, content)
        handler = nil
        lock.unlock()
        done?(content)
    }

    private func change(_ edit: (UNMutableNotificationContent) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let next = content.mutableCopy() as! UNMutableNotificationContent
        edit(next)
        content = next
    }
}
