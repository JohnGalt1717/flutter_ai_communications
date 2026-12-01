import Testing
@testable import MacRoutePolicy

@Test func everyListedDeviceGetsAListenerWhenNoneIsObserved() {
    let plan = MacDeviceListenerPolicy.plan(observed: [], present: [41, 42, 43])
    #expect(plan.add == [41, 42, 43])
    #expect(plan.remove.isEmpty)
}

@Test func aDeviceThatAppearedIsAddedAndTheOthersAreLeftAlone() {
    let plan = MacDeviceListenerPolicy.plan(observed: [41, 42], present: [41, 42, 77])
    #expect(plan.add == [77])
    #expect(plan.remove.isEmpty)
}

@Test func aDeviceThatLeftIsReleased() {
    let plan = MacDeviceListenerPolicy.plan(observed: [41, 42, 77], present: [41, 42])
    #expect(plan.add.isEmpty)
    #expect(plan.remove == [77])
}

@Test func aSwapAddsTheNewDeviceAndReleasesTheOldOne() {
    let plan = MacDeviceListenerPolicy.plan(observed: [41, 42], present: [42, 99])
    #expect(plan.add == [99])
    #expect(plan.remove == [41])
}

@Test func anUnchangedListChangesNoListener() {
    let plan = MacDeviceListenerPolicy.plan(observed: [41, 42], present: [41, 42])
    #expect(plan == MacDeviceListenerPlan(add: [], remove: []))
}

@Test func anEmptyDeviceListReleasesEveryListener() {
    let plan = MacDeviceListenerPolicy.plan(observed: [41, 42, 43], present: [])
    #expect(plan.remove == [41, 42, 43])
    #expect(plan.add.isEmpty)
}
