import Testing
@testable import IosRoutePolicy

private func reassert(
    _ reason: IosRouteChangeReason,
    running: Bool = true,
    desiredRenderId: String? = "speaker-out",
    observedRenderId: String? = "handset-out"
) -> Bool {
    IosRouteEventPolicy.shouldReassertSpeaker(
        reason: reason,
        running: running,
        desiredRenderId: desiredRenderId,
        observedRenderId: observedRenderId
    )
}

// MARK: AVAudioSessionRouteChangeReason mapping

@Test func routeChangeReasonRawValuesMapToTheAppleReasons() {
    #expect(IosRouteChangeReason(avRawValue: 0) == .unknown)
    #expect(IosRouteChangeReason(avRawValue: 1) == .newDeviceAvailable)
    #expect(IosRouteChangeReason(avRawValue: 2) == .oldDeviceUnavailable)
    #expect(IosRouteChangeReason(avRawValue: 3) == .categoryChange)
    #expect(IosRouteChangeReason(avRawValue: 4) == .override)
    #expect(IosRouteChangeReason(avRawValue: 6) == .wakeFromSleep)
    #expect(IosRouteChangeReason(avRawValue: 7) == .noSuitableRouteForCategory)
    #expect(IosRouteChangeReason(avRawValue: 8) == .routeConfigurationChange)
}

@Test func missingOrUnmappedReasonIsUnknown() {
    #expect(IosRouteChangeReason(avRawValue: nil) == .unknown)
    #expect(IosRouteChangeReason(avRawValue: 5) == .unknown)
    #expect(IosRouteChangeReason(avRawValue: 99) == .unknown)
}

// MARK: which reasons re-assert the speaker

@Test func theOsMovingTheRouteAwayFromSpeakerReassertsOnce() {
    let osInitiated: [IosRouteChangeReason] = [
        .unknown,
        .newDeviceAvailable,
        .oldDeviceUnavailable,
        .categoryChange,
        .wakeFromSleep,
        .routeConfigurationChange,
    ]
    for reason in osInitiated {
        #expect(reassert(reason), "\(reason) must re-assert a mismatched speaker")
    }
}

@Test func ourOwnOverrideNotificationNeverReasserts() {
    // The override call posts reason .override. Re-asserting on it would
    // call the override again and loop on every mismatch the override cannot fix.
    #expect(reassert(.override) == false)
}

@Test func noSuitableRouteIsNotFixedByAnOverride() {
    #expect(reassert(.noSuitableRouteForCategory) == false)
}

@Test func aRouteThatAlreadyMatchesDoesNotReassertForAnyReason() {
    let every: [IosRouteChangeReason] = [
        .unknown, .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange,
        .override, .wakeFromSleep, .noSuitableRouteForCategory, .routeConfigurationChange,
    ]
    for reason in every {
        #expect(
            reassert(reason, observedRenderId: "speaker-out") == false,
            "\(reason) must not re-assert a route that already matches"
        )
    }
}

@Test func noReassertWhenTheUserDoesNotWantSpeaker() {
    #expect(reassert(.categoryChange, desiredRenderId: "handset-out") == false)
    #expect(reassert(.oldDeviceUnavailable, desiredRenderId: "airpods-out") == false)
}

@Test func noReassertWhenNoSessionIsRunning() {
    #expect(reassert(.categoryChange, running: false) == false)
    #expect(reassert(.newDeviceAvailable, running: false) == false)
}

@Test func reassertLoopEndsOnceTheOverrideLands() {
    // Event 1: the OS flips to the receiver (category change): one re-assert.
    #expect(reassert(.categoryChange))
    // Event 2: the override's own notification arrives while the route is still
    // wrong or already right: neither re-asserts.
    #expect(reassert(.override, observedRenderId: "handset-out") == false)
    #expect(reassert(.override, observedRenderId: "speaker-out") == false)
}

@Test func onlyTheRenderSideDecidesTheReassert() {
    // Speaker output wanted with a Bluetooth microphone selected: the override
    // moves the input to the built-in microphone, so capture never matches the
    // selection. The policy is not given the capture id, so that mismatch cannot
    // keep a route that already renders on the speaker re-asserting.
    #expect(reassert(.categoryChange, observedRenderId: "speaker-out") == false)
    #expect(reassert(.routeConfigurationChange, observedRenderId: "speaker-out") == false)
    // The same Session whose render left the speaker does re-assert.
    #expect(reassert(.categoryChange, observedRenderId: "handset-out"))
}

@Test func theOlderSpeakerSpellingIsStillWantedAndConvergesOnTheSpeaker() {
    #expect(IosRouteEventPolicy.wantsSpeaker(renderId: "speakerphone-out"))
    #expect(IosRouteEventPolicy.wantsSpeaker(renderId: "speaker-out"))
    #expect(IosRouteEventPolicy.wantsSpeaker(renderId: "handset-out") == false)
    #expect(IosRouteEventPolicy.wantsSpeaker(renderId: nil) == false)
    #expect(
        reassert(.categoryChange, desiredRenderId: "speakerphone-out", observedRenderId: "speaker-out")
            == false
    )
}

@Test func noObservedRenderMeansTheRouteIsOffTheSpeaker() {
    #expect(reassert(.oldDeviceUnavailable, observedRenderId: nil))
}

// MARK: media services reset

@Test func resetWhileASessionRunsRebuildsTheGraph() {
    #expect(
        IosRouteEventPolicy.mediaServicesRecovery(running: true, observationOwnsSession: false)
            == .rebuildGraph
    )
    #expect(
        IosRouteEventPolicy.mediaServicesRecovery(running: true, observationOwnsSession: true)
            == .rebuildGraph
    )
}

@Test func resetWhileOnlyObservingReactivatesTheObservationSession() {
    #expect(
        IosRouteEventPolicy.mediaServicesRecovery(running: false, observationOwnsSession: true)
            == .reactivateObservationSession
    )
}

@Test func resetWithNothingToRestoreDoesNothing() {
    #expect(
        IosRouteEventPolicy.mediaServicesRecovery(running: false, observationOwnsSession: false)
            == .none
    )
}
