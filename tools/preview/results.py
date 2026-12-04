import json, subprocess, sys

REQUIRED = {
    "LiveTests": ["theStateCarriesActivityAlertsAndMode", "dismissingAnAlertMarksItReadAndReachesTheBrokerWithItsId",
                  "dismissingAnUnlistedAlertIsChanged", "aWeakerModeIsRefusedWithoutConfirmation", "aboutIsReadWithTheSession",
                  "aReceiptReachesTheServerForAnAlertAndADeviceCode", "anUnknownReceiptIsMissing", "aWrongFingerprintIsStale",
                  "anUnlistedRequestIsGone", "aFetchSurvivesABrokerOutage", "aClockSixtySecondsAheadIsClockOff",
                  "aStartReachesTheServerWithTheEditedText", "anUnlistedAlertStartsNothing", "aStartWhoseMessageFailsIsInPartAndShowable",
                  "aStartWithoutAPaneIsNotRetried", "aStartWithoutASessionIsStarted", "tooManyStartsAreRefused",
                  "aRevokedDeviceStartsNothing", "aShowIsDoneThroughTheFakeRex", "aShowOfAnUnknownSessionIsMissing", "aSilentRexIsUnknown",
                  "showAnswersFromTheServer",
                  "anUnlockSurvivesDroppedConnections", "aLostUnlockAnswerNeedsAnotherFaceID", "aResentUnlockMakesOneSession"],
    "": ["aMissingAlertIsConfirmedBeforeTheWishEnds", "theMessageMatchesTheWeb", "theLabelMatchesTheWeb", "theLocalMachineIsSentAsLocal", "directoriesAreMostUsedFirst",
                  "changingTheMachineChoosesAgain", "fieldsAreCheckedLikeTheServer", "theBodyIsExact", "aStartIsNeverSentTwice",
                  "onlyTheFullKeyStarts", "startOutcomes", "aPartialStartKeepsItsSession", "anUnknownStartOffersNoSecondStart",
                  "aStartNeedsTheFormToSettle", "oneStartAtATime", "aFormIsNotReplacedWithoutATap", "aLockKeepsOnlyASentStart",
                  "showAnswers", "aShowIsNeverSentTwice", "oneShowAtATime", "aShowIsAskedOnlyAfterSigning", "aGroupedAlertOffersNoForm",
                  "theStartActionOpensTheForm", "leavingParksTheTries", "theSignedTimeIsTheOneOnTheWire",
                  "theSameSignedBytesAreResent", "aResendNeverSignsAgain", "resendingStopsAtTheDeadline", "aLateFaceIDShortensTheDeadline", "onlyTheseFailuresAreResent", "aRefusalAfterALostAnswerIsNotARevocation", "unlockSentences", "facePromptsOnlyWhenItShould", "anOlderAnswerOpensNothing", "aSlowFaceIDSendsNothing", "anUnsentTryIsNotALostAnswer"],
    "TabsUITests": ["testFiltersAndSearchNarrowActivity", "testDismissedAlertStaysAndTheBadgeDrops", "testDeviceCodeLinksOnlyToAWS",
                    "testModeAsksBeforeWeakening", "testSettingsShowsNotificationsDeviceAndAbout", "testForgetInSettingsReturnsToEnroll",
                    "testNotificationOpenLeavesActivityForTheRequest", "testServerLockHidesEveryTab",
                    "testDigitsOnlyAlertOpensAlertsNotARequest", "testDeviceCodeNotificationOpensAlerts",
                    "testDismissedAlertsNotificationGoesAndAnotherStays", "testAlertTappedWhileLockedOpensAfterUnlock",
                    "testLateAlertsFrameAfterReconnectKeepsNotifications",
                    "testAlertStartsASessionAndShowsIt", "testDoubleTapStartsOnce", "testDoubleTapShowsOnce",
                    "testOpeningTheFormSendsNothing", "testReopeningDuringAStartShowsThatStart", "testLeavingDuringAStartKeepsItsOutcome",
                    "testStartSessionActionOpensTheFormAfterUnlock", "testGroupedAlertStartOpensOnlyTheList",
                    "testUnlistedAlertOpensNoForm", "testALockKeepsTheOutcome", "testInvalidFieldsDisableStart",
                    "testStartIsOffWhileTheBrokerIsDown", "testReadAlertOffersStart", "testFormWithoutMachinesOffersTryAgain",
                    "testStartSessionActionWaitsForTheBroker", "testTapOverAnOpenFormClosesIt",
                    "testOpeningTheAppUnlocksWithoutAButton", "testTheAppOpensWhileTheBrokerIsUnreachable", "testTheAppConnectsByItselfWhenTheNetworkReturns", "testGivingUpSaysWhyAndOffersTryAgain", "testALostAnswerAsksForFaceIDAgain", "testLockNowDoesNotAskAgain", "testACancelledFaceIDDoesNotAskInALoop", "testComingBackAsksOnce", "testAServerLockAsksOnce", "testNothingIsShownOrSentBeforeTheSession", "testLockNowDropsALateAnswer", "testLeavingResumesTheSameRequest", "testAWebServerRestartIsResent"],
    "EnrollUITests": ["testEnrollsUnlocksAndDecides"],
}
REQUIRED[""] += ["tailnetStatesComeFromRecordedBusLines", "runningShowsTheRecordedStatus", "loginURLsAreChecked", "theNodeSettingsAreFixed",
                 "nothingIsSentBeforeTheNodeRuns", "theProxySessionKeepsTheTransportRules", "theUnlockWaitsForTheNodeWithoutSpendingItsTime",
                 "theUnlockGivesUpWithTheTailnetSentence", "aProxyErrorRestartsTheNodeOnce", "theAppRestartsItsNodeWhenItReturns",
                 "signingOutClosesTheNodeAndDeletesItsFolder", "aNotificationActionWaitsForTheNodeThenGivesUp",
                 "theServiceWaitsForTheNodeWithinItsBudget", "theServiceLeavesTheNodeToTheApp", "theSwitchChoosesThePath",
                 "anUnknownNodeIsItsOwnAnswer", "addingAConnectionPollsForApproval", "theConnectionRowsComeFromTheStatus", "hostnamesAreChecked"]
REQUIRED["TabsUITests"] += ["testEnrollNeedsTailscaleFirst", "testSettingsShowsTheTailscaleDevice", "testTheUnlockWaitsForTailscale",
                            "testTheUnlockSaysTailscaleIsSignedOut", "testSignOutAsksFirst", "testTheRealNodeOffersALoginLink",
                            "testTheSwitchUsesThisDevicesNetwork"]


def cases(bundle):
    raw = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle], capture_output=True, check=True).stdout
    found = []

    def walk(node, suite):
        if node.get("nodeType") == "Test Suite":
            suite = node["name"]
        if node.get("nodeType") == "Test Case":
            found.append((suite, node["name"].split("(")[0], node.get("result", "none")))
        for child in node.get("children", []):
            walk(child, suite)

    for node in json.loads(raw)["testNodes"]:
        walk(node, "")
    return found


def main():
    bundle, mode = sys.argv[1], sys.argv[2]
    found = cases(bundle)
    if mode == "failed":
        hits = [r for s, n, r in found if n == sys.argv[3]]
        print(sys.argv[3], hits)
        return 0 if hits == ["Failed"] else 1
    bad = [c for c in found if c[2] != "Passed"]
    missing = [(s, n) for s, names in REQUIRED.items() for n in names if (s, n, "Passed") not in found]
    print(f"{len(found)} test cases, {len(bad)} not passed, {len(missing)} required tests missing")
    for c in bad:
        print("not passed:", *c)
    for m in missing:
        print("missing:", *m)
    return 1 if bad or missing or not found else 0


sys.exit(main())
