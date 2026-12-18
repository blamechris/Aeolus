import Testing

@testable import AeolusHelper

/// The panic verb hands fans back; it does not end a thermal emergency, which only § 3's own
/// cool-down releases (`CLAUDE.md` rule 5: no message disables a safety mechanism). Extracted from
/// `FanctlResetCorruptedStateTests.corruptedStateEndsRestored`, disabled since #670, whose
/// partial-lease setup is unreachable while its latch assertion is not (PR #676's Codex r2, 3).
@Suite("The panic verb leaves an engaged thermal latch standing", .timeLimit(.minutes(1)))
struct PanicKeepsThermalLatchTests {

    /// A lease over the one fan, a fan held in manual, the latch engaged directly as no cycle
    /// would, and a panic request.
    ///
    /// **Mutation:** as the first statement of `LeaseAuthority.releaseEveryLease()`, add
    /// `_ = await thermalEmergency.release()`. Run: red on the closing assertion, the latch
    /// inactive after the panic request.
    @Test("An already-active latch is still active after the panic request")
    func theLatchSurvivesThePanicVerb() async throws {
        let helper = HelperComposition(
            plane: ScriptedControlPlane(
                fans: [0: .automatic(at: 2_400)],
                stages: [.nominal(temperatures: LeaseFixture.nominalDieTemperatures)]),
            snapshotProvider: fanProvider(fanCount: 1),
            criticalSensors: .mac16x5,
            roundTrips: idleRoundTrips(), watchdogTicks: ManualWatchdogTicks(),
            clock: TestClock(),
            log: HelperLog(subsystem: "dev.aeolus.AeolusHelperTests", category: "PanicLatch"),
            leaseLog: LeaseFixture.log, safetyLog: HelperRestorerTests.safetyLog,
            teardown: TeardownSeams(sources: RecordingSignalSources()))
        await helper.bindSafetyRegistries()
        let lease = try await helper.leases.acquireLease(
            LeaseFixture.request(fans: [0]), from: ConnectionID())
        try await HelperRestorerTests.engage(fan: 0, in: helper, under: lease.id)
        await helper.latch.engage(
            by: CriticalTemperature(key: smcKey("Tp01"), celsius: 99),
            answering: [smcKey("Tp01")])
        #expect(await helper.latch.isActive, "the setup did not engage the latch")

        try await helper.authority.restoreAllToAutomatic(from: ConnectionID())

        #expect(await helper.leases.leaseCount == 0, "the panic request did not drop the lease")
        #expect(
            await helper.latch.isActive,
            "the panic path released § 3's latch, which only § 3's own cool-down may do")
    }
}
