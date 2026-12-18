import AeolusXPC
import FanKit
import Testing

@testable import AeolusHelper

/// #678 through § 7's panic verb, composed (PR #676's Codex r2, 2): a force-key clear the firmware
/// refused stays owed across a refused machine-wide restore, so a later per-fan restore of the
/// fan the clear was owed for writes it again and the fan is not confirmed handed back while the
/// key is still set.
///
/// The sequence is the one with every `Ftst = 0` refused and every mode write accepted. A lease
/// ends and its fan's clear is refused on every bounded attempt, so the fan is abandoned. A first
/// panic request retries the fan, then issues the machine-wide restore, whose clear is refused. A
/// second retries the fan again.
@Suite("A refused machine-wide restore keeps the key clear owed (#678)", .timeLimit(.minutes(1)))
struct PanicKeyClearOwedTests {

    /// **Mutation:** in `PlaneWriteLedger.issueMachineWideRestore()`, restore the unconditional
    /// `state.forceKeySet = false`. Run: red on the ledger's flag, which reads cleared, and on
    /// the durable register, which no longer holds fan 0 after the second panic request.
    @Test("Two panic requests under a key that will not clear leave the fan refused")
    func twoPanicRequestsKeepTheDurableRefusal() async throws {
        let plane = ScriptedControlPlane(
            fans: [0: .nominal],
            stages: [
                .nominal(temperatures: LeaseFixture.nominalDieTemperatures),
                .nominal(
                    temperatures: LeaseFixture.nominalDieTemperatures,
                    forceKeyWrites: .refused(reason: "Ftst refused")),
            ],
            unlock: .heldUntilForced(stepsToYield: 1))
        let helper = HelperComposition(
            plane: plane, snapshotProvider: fanProvider(fanCount: 1),
            criticalSensors: .mac16x5, roundTrips: idleRoundTrips(),
            watchdogTicks: ManualWatchdogTicks(), clock: TestClock(),
            log: HelperLog(subsystem: "dev.aeolus.AeolusHelperTests", category: "PanicKeyClear"),
            leaseLog: LeaseFixture.log, safetyLog: HelperRestorerTests.safetyLog,
            teardown: TeardownSeams(sources: RecordingSignalSources()))
        await helper.bindSafetyRegistries()
        let connection = ConnectionID()
        let lease = try await helper.leases.acquireLease(
            LeaseFixture.request(fans: [0]), from: connection)
        try await WritePlaneContractTests.engage(0, on: plane)
        await plane.advance()
        try await helper.leases.releaseLease(id: lease.id, from: connection)
        #expect(
            await helper.leases.fansWithAbandonedHandbacks == [0], "the setup abandoned nothing")

        try await helper.authority.restoreAllToAutomatic(from: ConnectionID())
        try await helper.authority.restoreAllToAutomatic(from: ConnectionID())

        #expect(await plane.isForceKeySet, "the key cleared: not the refused scenario")
        #expect(plane.ledger.isForceKeySet, "the clear still owed was dropped")
        #expect(
            await helper.leases.fansWithAbandonedHandbacks == [0],
            "the durable refusal was lifted while the force key was still set")
    }
}
