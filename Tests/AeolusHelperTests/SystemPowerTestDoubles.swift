import AeolusXPC
import FanKit
import Foundation
import SMCCore
import Testing

@testable import AeolusHelper

// The doubles `SystemPowerTests` drives `docs/SAFETY.md` § 4 through.
//
// Their own file rather than a second half of the suite, for the reason `LeaseTestDoubles`
// and `HelperTestDoubles` are their own files: three of the five here are firmware doubles
// that differ from `ScriptedControlPlane` in exactly one verb, and one of them —
// `ThreadBlockingRestorePlane` — is a hazard other suites will eventually want. Splitting
// also keeps the suite itself under SwiftLint's file length, which the combined file was not.

/// The seam § 4 is driven through, with no power management root anywhere near it.
///
/// It records **when** each acknowledgement happened rather than only that it did, because the
/// property under test is an ordering: `observing` runs inside the acknowledgement, before it
/// is recorded, so a test can capture what the firmware had already been asked for at that
/// instant.
final class ScriptedPowerObserver: SystemPowerObserving, @unchecked Sendable {

    private let lock = NSLock()
    private var handler: (@Sendable (SystemPowerNotification) async -> Void)?
    private var recorded: [SystemPowerEvent] = []

    /// Fires on the first acknowledgement, so a test can await one without awaiting the
    /// handler that produced it. That distinction is the whole of the budget test.
    let didAcknowledge = AsyncSignal()

    private var observing: @Sendable () async -> Void

    /// Mirrors what `SystemPowerRegistration` does on IOKit's serial queue: stamp the
    /// delivery order before the notification leaves the seam. A double that always stamped
    /// the same number would make every seal look stale, and one that stamped nothing could
    /// not express the out-of-order episode these suites exist to drive.
    private var nextGeneration: UInt64 = 0

    init(observing: @escaping @Sendable () async -> Void = {}) {
        self.observing = observing
    }

    /// Installs the inside-the-acknowledgement observation **after** construction.
    ///
    /// The graph and the observer are mutually dependent — `HelperComposition` needs the
    /// observer to be built, and an observation about the graph needs the graph — so one of
    /// the two has to be closed afterwards. Doing it here rather than by handing the closure a
    /// mutable box keeps the ordering claim readable at the call site, which is the whole
    /// point of observing from inside the acknowledgement in the first place.
    func whenAcknowledging(_ observing: @escaping @Sendable () async -> Void) {
        lock.withLock { self.observing = observing }
    }

    /// Whether anything has installed a handler. `HelperComposition.bringUp()`'s outcome.
    var isObserving: Bool { lock.withLock { handler != nil } }

    /// The events acknowledged, in order.
    var acknowledgements: [SystemPowerEvent] { lock.withLock { recorded } }

    func observe(_ handler: @escaping @Sendable (SystemPowerNotification) async -> Void) throws {
        lock.withLock { self.handler = handler }
    }

    /// Delivers one event and returns when the responder is done with it.
    func deliver(_ event: SystemPowerEvent) async throws {
        let handler = try #require(
            lock.withLock { self.handler }, "nothing is observing this seam")
        await handler(notification(for: event))
    }

    /// Mints a notification now and delivers it later, so a test can control the *order the
    /// generations were stamped in* independently of the order the bodies run.
    ///
    /// That separation is the whole of the out-of-order episode: in production, IOKit stamps
    /// on a serial queue and the unstructured `Task` bodies then run in whatever order the
    /// cooperative pool picks. A test that could only deliver in stamp order could not
    /// express the interleaving § 4's seal is built against.
    func mint(_ event: SystemPowerEvent) -> SystemPowerNotification {
        notification(for: event)
    }

    /// Delivers a notification minted earlier by `mint(_:)`.
    func deliver(_ notification: SystemPowerNotification) async {
        guard let handler = lock.withLock({ self.handler }) else { return }
        await handler(notification)
    }

    /// Delivers one event on a task of its own, for a responder that will not come back.
    ///
    /// `acknowledged` fires when *this* delivery is acknowledged, and it is the only way to
    /// await that more than once per observer. `didAcknowledge` latches — `AsyncSignal.signal()`
    /// is a one-way door by design — so it answers "something has been acknowledged at some
    /// point", which is exactly right for a suite that delivers one event and silently wrong
    /// for one that sleeps three times: cycle 2's `wait()` returns on cycle 1's signal with
    /// nothing having answered cycle 2, and every assertion after it reads state from the
    /// wrong cycle while the test stays green. A signal bound to one notification cannot do
    /// that.
    func deliverWithoutWaiting(
        _ event: SystemPowerEvent, acknowledged: AsyncSignal? = nil
    ) throws -> Task<Void, Never> {
        let handler = try #require(
            lock.withLock { self.handler }, "nothing is observing this seam")
        let notification = notification(for: event, alsoSignalling: acknowledged)
        return Task { await handler(notification) }
    }

    private func notification(
        for event: SystemPowerEvent, alsoSignalling acknowledged: AsyncSignal? = nil
    ) -> SystemPowerNotification {
        let generation = lock.withLock { () -> UInt64 in
            nextGeneration += 1
            return nextGeneration
        }
        return SystemPowerNotification(event: event, generation: generation) { [self] in
            await lock.withLock { observing }()
            lock.withLock { recorded.append(event) }
            await didAcknowledge.signal()
            await acknowledged?.signal()
        }
    }
}

/// A seam that will not deliver anything, for the one bring-up step allowed to fail.
struct RefusingPowerObserver: SystemPowerObserving {

    func observe(_ handler: @escaping @Sendable (SystemPowerNotification) async -> Void) throws {
        throw SystemPowerObservationFailure.registrationRefused
    }
}

/// What the firmware had already been asked for at the instant the power change was allowed.
///
/// Only the **first** acknowledgement is kept. A second one would overwrite the observation
/// this suite exists to make, and `SleepAcknowledgement` promises there is never a second —
/// `acknowledgements` is what lets a test say so rather than assume it.
actor AcknowledgementWitness {

    private(set) var attempts: [ScriptedControlPlane.Attempt] = []

    /// How many leases the helper still held at the instant it let the machine sleep.
    ///
    /// `nil` until something records one, so a test cannot pass by never having looked.
    /// Afterwards is useless for this: the lease is gone either way by the time the responder
    /// returns, and on a wedged connection the responder does not return at all.
    private(set) var leaseCount: Int?

    private(set) var acknowledgements = 0

    func record(_ attempts: [ScriptedControlPlane.Attempt]) {
        if acknowledgements == 0 { self.attempts = attempts }
        acknowledgements += 1
    }

    func record(leaseCount: Int) {
        if acknowledgements == 0 { self.leaseCount = leaseCount }
        acknowledgements += 1
    }
}

/// The firmware that takes the keystone restore and does not come back until a test releases it,
/// or the parking ceiling (`parkCeiling`, #451) gives up on it.
///
/// [#68](https://github.com/blamechris/Aeolus/issues/68)'s stale `io_connect_t`, which
/// `FanRestoreAttempting` names as the case no attempt budget can bound: *"a single
/// synchronous IOKit call that never comes back on a wedged connection parks
/// `revokeLease(id:forFan:because:)`"*. `BoundedFanRestorer` runs each attempt inside a `Task` that
/// does not inherit cancellation, so the caller cannot escape by being cancelled either — which
/// is exactly why § 4 needs a budget rather than a `withTimeout`.
///
/// It wraps `ScriptedControlPlane` rather than replacing it, for `RegistryObservingPlane`'s
/// reason: the firmware underneath is the shipped mock, and only the one verb behaves
/// differently.
///
/// **It models a restore that never returns *cooperatively*, which is not quite #68's shape.**
/// `held.wait(atMost:)` suspends and yields its thread; a synchronous IOKit call that never
/// comes back occupies a cooperative-pool thread for as long as it is stuck. A review was
/// right that the budget test therefore proved the budget beats an *awaiting* restore rather
/// than a blocking one. `ThreadBlockingRestorePlane` below is the other half, and
/// `theBudgetSurvivesARestoreThatBlocksItsThread` is what makes the stronger claim.
actor WedgedRestorePlane: AdmissionBlindPlane {

    private let wrapped: ScriptedControlPlane
    private let ceiling: Duration
    private let held = AsyncSignal()

    /// Every scope the restore was asked for, recorded before it parks.
    private(set) var restoreScopes: [FanRestoreScope] = []

    /// `ceiling` is how long the wedge holds a restore. Only a test of the ceiling itself passes
    /// anything but `parkCeiling`.
    init(_ wrapped: ScriptedControlPlane, ceiling: Duration = parkCeiling) {
        self.wrapped = wrapped
        self.ceiling = ceiling
    }

    nonisolated var writeCapability: FanWriteCapability { .built }

    /// Lets the parked restore finish, so a test leaves nothing suspended behind it.
    func release() async {
        await held.signal()
    }

    // MARK: - The wedged verb

    func restoreToAutomatic(_ scope: FanRestoreScope) async throws {
        restoreScopes.append(scope)
        // A wedge nobody releases gives up at the ceiling, and a mutation that adds a restore to
        // a path the test did not park fails it instead of hanging the run (#451). The latch is
        // open after that, so no later restore waits out a ceiling of its own.
        if case .abandoned(let expiry) = try await held.wait(atMost: ceiling) {
            recordAbandonedPark(by: "WedgedRestorePlane", of: scope, after: expiry)
        }
        try await wrapped.restoreToAutomatic(scope)
    }

    // MARK: - Straight delegation

    func readCriticalTemperatures(_ keys: [SMCKey]) async throws -> CriticalTemperatureReport {
        try await wrapped.readCriticalTemperatures(keys)
    }

    func readEnvelope(ofFan index: Int) async throws -> FanEnvelope {
        try await wrapped.readEnvelope(ofFan: index)
    }

    func readControlState(ofFan index: Int) async throws -> FanControlState {
        try await wrapped.readControlState(ofFan: index)
    }

    func reconnect() async throws {
        try await wrapped.reconnect()
    }

    /// The engagement's ticket, forwarded: synchronous, so it costs no hop.
    nonisolated func beginEngagement(fanAt index: Int) {
        wrapped.beginEngagement(fanAt: index)
    }

    func engageManualControl(of fan: CommandableFan) async throws -> EngagementStep {
        try await wrapped.engageManualControl(of: fan)
    }

    func prepareWritePath(enumerating fans: any FanEnumerating) async -> WritePathPreparation? {
        await wrapped.prepareWritePath(enumerating: fans)
    }

    @discardableResult
    func commandTarget(_ target: AuthorisedFanTarget) async throws -> CommandedTarget {
        try await wrapped.commandTarget(target)
    }
}

/// How many seconds `ThreadBlockingRestorePlane` stays blocked if nothing releases it: 90, which
/// is longer than the 60 s `.timeLimit` of the only suite that uses it, on purpose.
///
/// The budget test takes 27.4 to 46.2 s of wall time in a CI debug run, almost all of it waiting
/// for a pool thread behind the start-of-run backlog (six runs read: 29.6 s in 40946892305, 38.7 s
/// in 40942348614, 40.7 s in 40952697856, 27.4 s in 40957180035, 38.6 s in 40969687518, 46.2 s in
/// 40975725614; 15.0 s in the release step of 40942348614). The range is what was observed, so
/// a slower run is possible; the ceiling is above every figure observed. A ceiling inside that
/// range would fail correct code on a slow run.
/// So the ceiling is not what ends a red test; it is what ends the process when nothing else can:
///
/// - **A pool with a free thread** (a mutant that drops the budget, say): the time limit ends the
///   test at 60 s. Its task is cancelled, the `defer` in the test releases the plane, and the
///   ceiling is never reached.
/// - **A pool with no free thread** (a pool of one): nothing can run to deliver the time limit
///   or the release. The ceiling opens the block at 90 s on the blocked thread itself, records an
///   issue, and the run goes on and ends, with the time limit recorded after it.
///
/// Only a test of the ceiling itself passes anything shorter.
let threadBlockingCeiling = 90

/// The firmware whose restore blocks a thread instead of suspending it.
///
/// [#68](https://github.com/blamechris/Aeolus/issues/68)'s real shape, as far as a test can
/// reach it: `IOConnectCallStructMethod` on a stale `io_connect_t` is a synchronous kernel
/// call, so a task stuck in one occupies the cooperative-pool thread it is running on and
/// never yields it. `WedgedRestorePlane` above suspends instead, which is a weaker model —
/// the budget's `clock.sleep` and the acknowledgement it leads to are the *other* task, and a
/// suspending wedge leaves them a thread by construction.
///
/// **It is deliberately not a `Task.detached`-and-block.** `BoundedFanRestorer` already runs
/// each attempt inside a `Task` of its own, so the block lands where it would in production:
/// on a pool thread the restorer's own task occupies, with the lease actor merely *suspended*
/// awaiting it. That is why § 4 can still record the abandonment from inside the budget's
/// acknowledgement — a reentrant call into `LeaseAuthority` needs the actor free, not the
/// thread that its restorer went into.
///
/// The semaphore is released by `release()` exactly as the wedge above is, so a test leaves
/// no thread parked behind it. A `DispatchSemaphore` rather than an `AsyncSignal` precisely
/// because blocking is the property under test.
///
/// ## It holds a pool thread, on purpose, and that is bounded twice
///
/// ([#554](https://github.com/blamechris/Aeolus/issues/554).) This is the one double in the
/// suite whose release needs the cooperative pool: the thread it parks is freed by the test's own
/// task, which runs only after the budget's task has run, and both need a pool thread other than
/// this one. It cannot be moved onto a `Thread` of its own and keep its claim. A restore that
/// parks a dedicated thread while its caller suspends is `WedgedRestorePlane`'s model, which the
/// doc above calls the weaker one, and the budget beating *that* is a different test. So the
/// hold is bounded instead:
///
/// - **There is one such test.** `theBudgetSurvivesARestoreThatBlocksItsThread` is the only user,
///   so at most one pool thread is ever held on a release that the pool has to deliver. Every
///   other test that holds a pool thread is released by a `Thread` or by a timeout (see
///   `docs/TESTING.md`), so it frees its thread without a pool thread to do it. A pool of two or
///   more therefore gets a thread for this test's budget and its release as soon as the shortest
///   of those other holds ends, however the rest of the suite is scheduled. A pool of one never
///   does: this test cannot run there.
/// - **The block has a ceiling, above the suite's time limit.** `ceiling` seconds of waiting,
///   counted in slices that a stalled runner cannot spend (`SliceCountedWait`, #421); 90 by
///   default, against a 60 s `.timeLimit` (see `threadBlockingCeiling`). A semaphore wait cannot
///   be cancelled, so the time limit alone cannot free this thread: with a free pool thread it
///   ends the test at 60 s and the test's `defer` releases the plane; with none, the block opens
///   at the ceiling, records an issue naming itself and goes on, and the process ends instead of
///   wedging. The gate stays open afterwards, so a later restore does not wait out a ceiling of
///   its own.
final class ThreadBlockingRestorePlane: AdmissionBlindPlane, @unchecked Sendable {

    private let wrapped: ScriptedControlPlane
    private let ceiling: Int
    private let held = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var scopes: [FanRestoreScope] = []

    /// - Parameters:
    ///   - wrapped: the firmware underneath, which takes the restore once it is let through.
    ///   - ceiling: how many seconds a restore stays blocked if nothing releases it.
    init(_ wrapped: ScriptedControlPlane, ceiling: Int = threadBlockingCeiling) {
        self.wrapped = wrapped
        self.ceiling = ceiling
    }

    nonisolated var writeCapability: FanWriteCapability { .built }

    /// Every scope the restore was asked for, recorded before it blocks.
    var restoreScopes: [FanRestoreScope] { lock.withLock { scopes } }

    /// Lets every blocked restore through. Synchronous and needing no pool thread, so a test can
    /// put it in a `defer`: a test that fails before its own call leaves nothing parked.
    func release() {
        // One signal per possible waiter. `signal()` on a semaphore nobody is waiting on
        // simply raises its count, so over-signalling is harmless and under-signalling would
        // leave a thread parked past the end of the test — which is the failure mode a
        // blocking double has and a suspending one does not.
        for _ in 0..<8 { held.signal() }
    }

    // MARK: - The blocking verb

    func restoreToAutomatic(_ scope: FanRestoreScope) async throws {
        lock.withLock { scopes.append(scope) }
        blockThisThreadUntilReleased()
        try await wrapped.restoreToAutomatic(scope)
    }

    /// The block itself, in a synchronous function.
    ///
    /// Not a stylistic split: `DispatchSemaphore.wait()` is `noasync`, so calling it directly
    /// from the `async` verb above does not compile. That annotation exists to stop exactly
    /// what this double is *for* — occupying a cooperative-pool thread — and a synchronous
    /// frame is how the shipped code reaches the same state, because `IOConnectCallStructMethod`
    /// is synchronous too. This is the honest spelling of the hazard rather than a way around
    /// the diagnostic.
    private func blockThisThreadUntilReleased() {
        guard !signalled(held, within: ceiling) else { return }
        // Opened for whoever comes next, and said once, from inside the restore it held, so the
        // issue lands on the test whose task this runs under.
        release()
        Issue.record(
            """
            ThreadBlockingRestorePlane held a restore for \(ceiling) s and nobody let it through. \
            That is a release the test never made, or a pool with no thread left to make it. \
            It has gone on, so that the process ends instead of wedging: a semaphore wait \
            cannot be cancelled, so the suite's time limit cannot free this thread by itself.
            """)
    }

    // MARK: - Straight delegation

    func readCriticalTemperatures(_ keys: [SMCKey]) async throws -> CriticalTemperatureReport {
        try await wrapped.readCriticalTemperatures(keys)
    }

    func readEnvelope(ofFan index: Int) async throws -> FanEnvelope {
        try await wrapped.readEnvelope(ofFan: index)
    }

    func readControlState(ofFan index: Int) async throws -> FanControlState {
        try await wrapped.readControlState(ofFan: index)
    }

    func reconnect() async throws {
        try await wrapped.reconnect()
    }

    /// The engagement's ticket, forwarded: synchronous, so it costs no hop.
    func beginEngagement(fanAt index: Int) {
        wrapped.beginEngagement(fanAt: index)
    }

    func engageManualControl(of fan: CommandableFan) async throws -> EngagementStep {
        try await wrapped.engageManualControl(of: fan)
    }

    func prepareWritePath(enumerating fans: any FanEnumerating) async -> WritePathPreparation? {
        await wrapped.prepareWritePath(enumerating: fans)
    }

    @discardableResult
    func commandTarget(_ target: AuthorisedFanTarget) async throws -> CommandedTarget {
        try await wrapped.commandTarget(target)
    }
}

/// The firmware whose critical-temperature read is held open until a test says otherwise.
///
/// It exists to make one interleaving deterministic: `LeaseAuthority.acquireLease` awaits this
/// read inside `refuseIfBlind`, which is the **last** suspension point before its straight-line
/// region, so a request parked here and resumed after § 4 has emptied the lease table is
/// exactly the race `sleepSeal` closes. Racing the scheduler to produce it would be a test that
/// is green for reasons nobody chose — `AsyncSignal`'s own doc makes the argument.
///
/// `readHasStarted` fires on entry and `letTheReadFinish()` releases it, so a test can say
/// "the request is parked" and "now let it through" as two statements rather than as a sleep.
/// Only the **first** read is held: § 5's watchdog and § 3's supervisor are not started in the
/// test that uses this, but a second read arriving from anywhere must not deadlock a suite.
actor ParkedTelemetryPlane: AdmissionBlindPlane {

    private let wrapped: ScriptedControlPlane
    private var hasParked = false

    /// Fires when the first read enters. Awaiting it is how a test knows the request is in
    /// the window rather than merely on its way to it.
    let readHasStarted = AsyncSignal()

    private let mayFinish = AsyncSignal()

    init(_ wrapped: ScriptedControlPlane) {
        self.wrapped = wrapped
    }

    nonisolated var writeCapability: FanWriteCapability { .built }

    /// Lets the parked read answer.
    func letTheReadFinish() async {
        await mayFinish.signal()
    }

    // MARK: - The parked verb

    func readCriticalTemperatures(_ keys: [SMCKey]) async throws -> CriticalTemperatureReport {
        if !hasParked {
            hasParked = true
            await readHasStarted.signal()
            try await mayFinish.wait()
        }
        return try await wrapped.readCriticalTemperatures(keys)
    }

    // MARK: - Straight delegation

    func restoreToAutomatic(_ scope: FanRestoreScope) async throws {
        try await wrapped.restoreToAutomatic(scope)
    }

    func readEnvelope(ofFan index: Int) async throws -> FanEnvelope {
        try await wrapped.readEnvelope(ofFan: index)
    }

    func readControlState(ofFan index: Int) async throws -> FanControlState {
        try await wrapped.readControlState(ofFan: index)
    }

    func reconnect() async throws {
        try await wrapped.reconnect()
    }

    /// The engagement's ticket, forwarded: synchronous, so it costs no hop.
    nonisolated func beginEngagement(fanAt index: Int) {
        wrapped.beginEngagement(fanAt: index)
    }

    func engageManualControl(of fan: CommandableFan) async throws -> EngagementStep {
        try await wrapped.engageManualControl(of: fan)
    }

    func prepareWritePath(enumerating fans: any FanEnumerating) async -> WritePathPreparation? {
        await wrapped.prepareWritePath(enumerating: fans)
    }

    @discardableResult
    func commandTarget(_ target: AuthorisedFanTarget) async throws -> CommandedTarget {
        try await wrapped.commandTarget(target)
    }
}
