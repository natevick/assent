import sys

E, R, D, Q, N = "Core/PushEvent.swift", "Core/Delivered.swift", "Core/DeviceClient.swift", "Core/DeviceRequest.swift", "App/Push.swift"
C, W, U = "Core/SessionStart.swift", "App/SessionViews.swift", "Core/Unlock.swift"
A, V, B, S, P = "Core/Activity.swift", "App/ActivityViews.swift", "App/BrokerModel.swift", "App/SettingsViews.swift", "App/ApprovalViews.swift"
MUTATIONS = {
    "filter-ignores-kind": ("testFiltersAndSearchNarrowActivity", A, "        switch self {\n        case .all: true", "        switch self == .alerts ? self : .all {\n        case .all: true"),
    "search-ignores-query": ("testFiltersAndSearchNarrowActivity", A, "if wanted.isEmpty { return true }", "if wanted.count >= 0 { return true }"),
    "dismiss-sends-nothing": ("testDismissedAlertStaysAndTheBadgeDrops", B, "            try await client.dismissAlert(alert.id, session: session)\n", "            _ = client\n"),
    "dismissed-alerts-are-dropped": ("testDismissedAlertStaysAndTheBadgeDrops", B, "alerts = list.reversed()", "alerts = list.filter { !$0.read }.reversed()"),
    "bypass-skips-dialog": ("testModeAsksBeforeWeakening", S, "        ask = .bypass(duration)\n", '        set("bypass", duration, confirm: true)\n'),
    "normal-skips-dialog": ("testModeAsksBeforeWeakening", S, "else { ask = .normal(from: current) }", 'else { set("normal", confirm: true) }'),
    "bypass-always-15m": ("testModeAsksBeforeWeakening", S, "duration: chosen, confirm", "duration: chosen == nil ? nil : .quarter, confirm"),
    "every-code-is-a-link": ("testDeviceCodeLinksOnlyToAWS", V, "if let url = code.safeURL {", "if let url = URL(string: code.url) {"),
    "tabs-stay-when-locked": ("testServerLockHidesEveryTab", B, "        state = nil\n        unlocked = false\n", "        state = nil\n"),
    "notification-does-not-switch-tabs": ("testNotificationOpenLeavesActivityForTheRequest", P, "case .approval: tab = .approvals\n", "case .approval: break\n"),
    "digits-alert-is-an-approval": ("eventsAreReadByTypeNotByTheShapeOfTheId", E, "guard let kind = PushKind(rawValue: type), let id", "guard let kind = Int(userInfo[\"id\"] as? String ?? \"\") != nil ? .approval : PushKind(rawValue: type), let id"),
    "receipt-sends-another-type": ("aReceiptSendsExactlyTypeAndId", D, "Body(t: event.kind.rawValue, id: event.id)", "Body(t: PushKind.alert.rawValue, id: event.id)"),
    "clear-ignores-the-type": ("aClearRemovesOnlyItsOwnTypeAndId", R, "$0.event.kind == kind && $0.event.id == id", "kind == kind && $0.event.id == id"),
    "gone-is-read-as-stale": ("eachConflictIsItsOwnError", D, 'case "gone": throw BrokerError.gone', 'case "gone": throw BrokerError.stale'),
    "no-code-is-read-as-stale": ("eachConflictIsItsOwnError", D, "default: throw BrokerError.changed", "default: throw BrokerError.stale"),
    "clock-is-device-refused": ("clockIsNotADeviceRefusal", D, "guard let resend else { throw BrokerError.clockOff }", "guard let resend else { throw BrokerError.deviceRefused }"),
    "clock-resends-the-full-key": ("theFullKeyNeverSignsTwice", D, "var mayResend: Bool { self != .full }", "var mayResend: Bool { true }"),
    "uncertain-resends-a-decision": ("anUncertainDecisionIsNotResent", D, "        } catch {\n            throw BrokerError.uncertain\n        }\n    }\n\n    static func code", "        } catch {\n            do { return try await transport.send(request) } catch { throw BrokerError.uncertain }\n        }\n    }\n\n    static func code"),
    "date-fallback-resends-a-decision": ("theDateFallbackIsClockOffAndNeverResends", D, 'guard Self.code(data) == "clock" else {', 'guard Self.code(data) == "clock" || Self.clockOff(response, now()) else {'),
    "unavailable-is-gone": ("anUnavailableRequestIsTriedAgainAndNeverGone", D, "case 503: throw BrokerError.brokerDown", "case 503: throw BrokerError.missing"),
    "removal-ignores-disconnected": ("nothingIsRemovedWhileDisconnected", R, "unlocked && live && connected }", "unlocked && live }"),
    "removal-ignores-disagreement": ("disagreeingTotalsRemoveNoAlerts", R, " && alerts.count == summary.total && unread.count == summary.unread", ""),
    "removal-skips-the-wait": ("nothingIsRemovedBeforeFiveSeconds", R, "now - $0.at >= Self.wait", "now - $0.at >= 0"),
    "removal-ignores-the-revision": ("aChangedRevisionRemovesNoAlerts", R, "revBefore == revAfter && revAfter == summary.rev && ", ""),
    "grouped-alert-removed-early": ("aGroupedAlertStaysWhileAnyAlertIsUnread", R, "count > 1 ? $0.isEmpty : !$0.contains(id)", "count > 1 ? !$0.contains(id) : !$0.contains(id)"),
    "digits-alert-opens-the-request": ("testDigitsOnlyAlertOpensAlertsNotARequest", N, "if let target = event?.opens { router.wanted = target }", "if let target = NotificationNames.requestID(content.userInfo).map({ PushTarget.approval($0) }) ?? event?.opens { router.wanted = target }"),
    "alert-open-keeps-the-filter": ("testDigitsOnlyAlertOpensAlertsNotARequest", P, "            filter = .alerts\n", ""),
    "device-code-opens-nothing": ("testDeviceCodeNotificationOpensAlerts", E, "case .alert, .deviceCode: .alerts\n        case .clear: nil", "case .alert: .alerts\n        case .clear, .deviceCode: nil"),
    "stale-alerts-stay": ("testDismissedAlertsNotificationGoesAndAnotherStays", B, "DeliveredCenter.remove(gone)", "_ = gone"),
    "every-alert-is-removed": ("testDismissedAlertsNotificationGoesAndAnotherStays", R, "count > 1 ? $0.isEmpty : !$0.contains(id)", "count > 1 ? $0.isEmpty : $0.contains(id) || true"),
    "clock-resends-the-start": ("aStartIsNeverSentTwice", D, '"/api/device/session/new", body: body, signer: full,\n                                                     timeout: Self.startTimeout, signed: signed, neverSent: SendFailure.neverLeft)\n', '"/api/device/session/new", body: body, signer: full,\n                                                     timeout: Self.startTimeout, signed: signed, neverSent: SendFailure.neverLeft)\n            if response.statusCode == 401, Self.code(data) == "clock" { return await startSession(request, with: full) }\n'),
    "dropped-show-is-no-client": ("aShowIsNeverSentTwice", C, 'Self(sentence: "Not sent. Check Tailscale.")\n        default: silent', 'Self(sentence: "Not sent. Check Tailscale.")\n        default: Self(sentence: "Rex is not connected there.")'),
    "grouped-alert-opens-the-form": ("aGroupedAlertOffersNoForm", E, "count == 1 ? .session(id) : .alerts", "count >= 1 ? .session(id) : .alerts"),
    "late-tap-replaces-the-form": ("aFormIsNotReplacedWithoutATap", C, "guard wish == id, !busy else { return true }", "guard !busy else { return true }"),
    "local-machine-is-sent-empty": ("theLocalMachineIsSentAsLocal", C, 'machine: machine.isEmpty ? "local" : machine, label', "machine: machine, label"),
    "lock-drops-the-outcome": ("aLockKeepsOnlyASentStart", C, "        draft = nil\n        shown = false\n        if !busy { reset() }", "        draft = nil\n        shown = false\n        reset()"),
    "message-is-the-default-text": ("testAlertStartsASessionAndShowsIt", W, "TextEditor(text: field(\\.message))", "TextEditor(text: .constant(draft.message))"),
    "new-form-replaces-a-start": ("testReopeningDuringAStartShowsThatStart", C, "        guard !busy else { return }\n        draft = SessionDraft(alert)", "        draft = SessionDraft(alert)"),
    "opening-the-form-starts": ("testOpeningTheFormSendsNothing", W, ".task { if model.flow.draft?.filled == false { await model.loadOptions() } }", ".task {\n            await model.loadOptions()\n            try? await Task.sleep(for: .seconds(1))\n            await model.startSession()\n        }"),
    "paneless-502-offers-start": ("startOutcomes", C, 'guard reply?.step?.isEmpty == false else { return unknown() }', 'guard reply?.step?.isEmpty == false else { return none("The broker failed.") }'),
    "partial-start-loses-its-session": ("aPartialStartKeepsItsSession", C, '"It started only in part." : error, session: session)', '"It started only in part." : error)'),
    "refused-start-is-not-started": ("startOutcomes", C, 'return unknown(reply?.code == "clock"', 'return none(reply?.code == "clock"'),
    "second-show-tap-asks-again": ("testDoubleTapShowsOnce", C, "case .asking, .asked: false", "case .asking, .asked: true"),
    "second-tap-starts-again": ("oneStartAtATime", C, "guard stage == .form, connected,", "guard stage == .form || stage == .starting, connected,"),
    "show-asks-before-signing": ("aShowIsAskedOnlyAfterSigning", D, "        let signature: Data\n        do { signature = try await signer.sign(message) } catch { throw BrokerError.signing }\n        await signed?()\n", "        let signature: Data\n        await signed?()\n        do { signature = try await signer.sign(message) } catch { throw BrokerError.signing }\n"),
    "show-limited-is-waiting": ("showAnswers", C, 'case "limited": return Self(sentence: "Too many tries. Wait a minute.")', 'case "limited": return Self(sentence: "Already asking Rex.")'),
    "start-action-opens-only-the-list": ("testStartSessionActionOpensTheFormAfterUnlock", N, "if let target = event?.starts { router.wanted = target }", "if let target = event?.opens, event?.starts != nil { router.wanted = target }"),
    "start-uses-the-read-key": ("testAlertStartsASessionAndShowsIt", B, 'try Vault.fullSigner(prompt: "Start \\(request.label)")', "try SharedVault.readSigner()"),
    "text-keeps-control-characters": ("theMessageMatchesTheWeb", C, 'kept(newlines(alert.text)) { $0 == "\\n" || $0 == "\\t" || !unsafe($0) }', "kept(newlines(alert.text)) { _ in true }"),
    "uncertain-start-is-not-started": ("anUnknownStartOffersNoSecondStart", C, 'none("Not sent. Check Tailscale.")\n        default: unknown()', 'none("Not sent. Check Tailscale.")\n        default: none("Not confirmed.")'),
    "unlisted-alert-opens-the-form": ("testUnlistedAlertOpensNoForm", C, "guard let alert = alerts.first(where: { $0.id == id }) else {", "guard let alert = alerts.first(where: { $0.id == id }) ?? alerts.first else {"),
    "wish-ignores-the-connection": ("aFormIsNotReplacedWithoutATap", C, "unlocked && connected ? wish : nil", "unlocked ? wish : nil"),
    "lock-forgets-the-open": ("testAlertTappedWhileLockedOpensAfterUnlock", P, "guard model.unlocked else { return }", "guard model.unlocked else { return push.wanted = nil }"),
    "unlock-signs-each-try": ("theSameSignedBytesAreResent", U, "        let request = current.signed.request\n", "        var made = current.signed.request\n        made.setValue(String(current.tries), forHTTPHeaderField: \"X-Broker-Nonce\")\n        let request = made\n"),
    "unlock-never-resends": ("testTheAppConnectsByItselfWhenTheNetworkReturns", U, "case .offline, .unreachable, .webServer: true\n", "case .offline, .unreachable, .webServer: false\n"),
    "unlock-resends-past-the-deadline": ("resendingStopsAtTheDeadline", U, "min(life, $0.addingTimeInterval(Self.resendFor))", "min(life, $0.addingTimeInterval(Self.resendFor * 2))"),
    "refused-is-resent": ("onlyTheseFailuresAreResent", U, "guard failure.resent else { return giveUp(failure) }", "guard failure.resent || failure == .refused else { return giveUp(failure) }"),
    "lost-answer-is-revoked": ("aRefusalAfterALostAnswerIsNotARevocation", U, "case nil where unseen: .lost\n", "case nil where unseen: .refused\n"),
    "face-asks-after-lock-now": ("testLockNowDoesNotAskAgain", B, "if tellServer { face.drop() } else {", "if tellServer { face.back(session: false, sendable: false) } else {"),
    "face-asks-in-a-loop": ("facePromptsOnlyWhenItShould", U, "        owed = nil\n        if cause == .ended", "        if cause == .ended"),
    "network-error-locks-the-app": ("testTheAppOpensWhileTheBrokerIsUnreachable", B, "unlocker.onSettled = { [weak self] in self?.askIfOwed() }", "unlocker.onSettled = { [weak self] in self?.lock() }"),
    "connecting-shows-nothing": ("testTheAppOpensWhileTheBrokerIsUnreachable", P, "bar([\"Connecting to the broker…\", failure?.sentence].compactMap(\\.self).joined(separator: \" \"), failed: false)", "bar(failure == nil ? \"\" : \" \", failed: false).hidden()"),
    "late-answer-opens-after-lock": ("anOlderAnswerOpensNothing", U, "            guard mine == turn else { return }\n            pending?.out = false\n", "            pending?.out = false\n"),
    "leaving-signs-again": ("testLeavingResumesTheSameRequest", B, "        left = true\n        unlocker.leave()\n", "        left = true\n        unlocker.drop()\n"),
    "unsent-try-is-a-lost-answer": ("anUnsentTryIsNotALostAnswer", U, "seen: SendFailure.neverLeft.contains(code))", "seen: false)"),
    "broker-lock-asks-without-limit": ("testAServerLockAsksOnce", U, "        if let endAsked, now - endAsked < Self.quiet { return }\n", ""),
    "sends-before-running": ("nothingIsSentBeforeTheNodeRuns", "Core/TailnetGate.swift", "guard now.state.isRunning, let proxied", "guard now.state.isRunning || now.state == .starting, let proxied"),
    "wait-spends-the-deadline": ("theUnlockWaitsForTheNodeWithoutSpendingItsTime", U, "return pending.firstSend.map { min(life, $0.addingTimeInterval(Self.resendFor)) } ?? life", "return min(life, pending.signed.signedAt.addingTimeInterval(Self.resendFor))"),
    "any-login-host-accepted": ("loginURLsAreChecked", "Core/Tailnet.swift", "hosts.contains(host), parts.user", "!host.isEmpty, parts.user"),
    "needs-approval-says-signed-out": ("theUnlockGivesUpWithTheTailnetSentence", U, "case .needsApproval: return .gaveUp(.tailnetApproval)", "case .needsApproval: return .gaveUp(.tailnetSignedOut)"),
    "proxy-session-keeps-cookies": ("theProxySessionKeepsTheTransportRules", "Core/Enroller.swift", "let config = URLSessionConfiguration.ephemeral", "let config = URLSessionConfiguration.default"),
    "no-restart-on-return": ("theAppRestartsItsNodeWhenItReturns", "Core/TailnetKeeper.swift", "guard back, node != nil,", "guard back, node == nil,"),
    "bus-timeout-restarts-the-node": ("theAppRestartsItsNodeWhenItReturns", "Core/TailnetKeeper.swift", "if seen.first { return watch(made, mine) }", "if seen.first && false { return watch(made, mine) }"),
    "sign-out-keeps-the-folder": ("signingOutClosesTheNodeAndDeletesItsFolder", "Core/TailnetKeeper.swift", "        try? place.deleteFolder()\n", ""),
    "action-sends-without-the-node": ("aNotificationActionWaitsForTheNodeThenGivesUp", "Core/TailnetKeeper.swift", "        return ready\n", "        return true\n"),
    "action-uses-the-stale-node": ("aNotificationActionWaitsForTheNodeThenGivesUp", "Core/TailnetKeeper.swift", "if !active, node != nil, sawBackground {", "if active, node != nil, sawBackground {"),
    "service-waits-past-its-budget": ("theServiceWaitsForTheNodeWithinItsBudget", "Core/TailnetService.swift", "await fetch(HTTPTransport(proxies: proxies), receivedAt)", "await fetch(HTTPTransport(proxies: proxies), .now)"),
    "service-ignores-the-app-node": ("theServiceLeavesTheNodeToTheApp", "Core/TailnetService.swift", "return appNodeAge > appQuiet", "return appNodeAge >= 0"),
    "enroll-before-tailscale": ("testEnrollNeedsTailscaleFirst", "App/EnrollModel.swift", "!busy && !needsTailnet && BrokerHost", "!busy && BrokerHost"),
    "adapter-drops-the-login-url": ("testTheRealNodeOffersALoginLink", "Shared/TailnetNode.swift", "        guard let data = try? JSONEncoder().encode(notify) else { return }\n", "        var notify = notify\n        notify.BrowseToURL = nil\n        guard let data = try? JSONEncoder().encode(notify) else { return }\n"),
    "switch-off-uses-the-node": ("theSwitchChoosesThePath", "Core/TailnetGate.swift", "guard settings.builtIn else { return (system, false) }", "guard settings.builtIn || !settings.builtIn else { return (system, false) }"),
    "unknown-node-is-refused": ("anUnknownNodeIsItsOwnAnswer", U, 'case "unknown_node": .unknownNode', 'case "unknown_node": .refused'),
    "add-asks-once": ("addingAConnectionPollsForApproval", "Core/NodeAdd.swift", "                    phase = .waiting(expires)\n", "                    phase = .waiting(expires)\n                    return\n"),
    "broker-row-ignores-curaddr": ("theConnectionRowsComeFromTheStatus", "Core/Tailnet.swift", 'if !(peer.CurAddr ?? "").isEmpty { return "Direct" }', 'if (peer.CurAddr ?? "").isEmpty && false { return "Direct" }'),
}


def main():
    if sys.argv[1] == "list":
        for name, (test, *_) in MUTATIONS.items():
            print(name, test)
        return 0
    tree, name = sys.argv[2], sys.argv[3]
    _, path, old, new = MUTATIONS[name]
    with open(f"{tree}/{path}") as f:
        source = f.read()
    if source.count(old) != 1 or old == new:
        print(f"{name}: expected one match in {path}, found {source.count(old)}")
        return 1
    with open(f"{tree}/{path}", "w") as f:
        f.write(source.replace(old, new))
    return 0


sys.exit(main())
