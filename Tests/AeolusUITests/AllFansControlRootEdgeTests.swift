import AeolusXPC
import AeolusXPCClient
import AppKit
import FanKit
import Foundation
import Testing

@testable import AeolusLeaseControl
@testable import AeolusUI

/// The Monitor build, and a release with a take queued behind it: the edges of
/// `AllFansControlRootTests`. An extension, so these run in that suite, under its time limit.
extension AllFansControlRootTests {

    // MARK: - The Monitor build

    /// No helper in this build: the control is hidden with the build's reason, and nothing any
    /// entry point is given reaches anything.
    ///
    /// **Mutation (M8b, "Monitor gets a driver"):** in `AppComposition.init`, give `.absent` the
    /// `.embedded` arm's body. Run: red at the affordance, at `!sent`, at `connected == 0` and at
    /// the lease state.
    @Test("The Monitor build hides the control, and nothing is sent")
    func theMonitorBuildSendsNothing() async throws {
        var connected = 0
        let ledger = LeaseLedger()
        let control = FakeLeaseHelper(clock: HandWoundClock(), ledger: ledger)
        let root = AppComposition(
            preferencesController: PreferencesController(store: InMemoryPreferencesStore()),
            embedding: .absent,
            connect: {
                connected += 1
                return HelperConnections(read: FakeSnapshotHelper(), control: control)
            },
            makeDriver: { LeaseDriver(control: $0, holderDescription: LeaseScene.holder) },
            workspaceNotifications: NotificationCenter(), process: FakeProcessLifetime(),
            mainRunLoop: TestMainRunLoop(.atOnce))
        let polling = PollingViewModel(
            provider: Support.directProvider(), clock: FakePollingClock(),
            snapshots: root.snapshots)
        await Support.tickEnds(polling)

        let presentation = AllFansControlPresentation(
            polling: polling, driver: root.leaseState.current)
        #expect(presentation.affordance == .hidden(.noHelperInThisBuild))
        #expect(!presentation.drawsControl)
        #expect(!presentation.percentsAreEnabled)
        #expect(!presentation.automaticIsEnabled)

        // Releases first and the take last: a release after it would mark a take still in
        // flight to be given back on arrival, and the driver would then send nothing at all, so
        // `!sent` could not see a driver that should not exist.
        let actions = AllFansControlActions(composition: root)
        actions.chooseAutomatic()
        root.selectAutomatic()
        for percent in FanSpeedPercent.allCases { actions.choose(percent, on: polling) }
        let target = try Fans.target(.hundred, fans: [0])
        root.adjust(target)
        root.take(target)

        #expect(root.latestDriverCall == nil, "no entry point started a call")
        let sent = await Support.eventually(turns: 2_000) { await !ledger.entries.isEmpty }
        #expect(!sent, "nothing reached a control connection")
        #expect(connected == 0)
        #expect(root.leaseState.current == .idle)
    }

    // MARK: - Releasing, with a take queued behind it

    /// Reachable from this control: while a release is unanswered, a snapshot that no longer lists
    /// the lease enables the control, a click queues a `take` behind the release, and Auto, enabled
    /// with the control, cancels it. That is the user's latest choice, so the pin is that nothing
    /// is acquired once the release answers.
    ///
    /// Each click is waited for on the driver (`CompositionScene.click(_:)`) before the release
    /// is answered, so the take and Auto both reach the driver while it is releasing, as the
    /// clicks they stand for would.
    ///
    /// **Mutation (M500a, "the shape before #500"):** replace each `scene.click { … }`, and the
    /// `#expect` read after it, with the bare click followed by `await scene.lease.settle()`. It
    /// removes the wait, the post-click reads and the click helper together, so it is not evidence
    /// for the wait alone. Run, release config with testability, whole `AeolusUITests`: red at
    /// `!reacquired` in 8 of 10 runs (5 of 10 in #502's review). Intermittent, so a rate; the fixed
    /// test was green in 12 of 12.
    @Test("Auto while releasing cancels a take queued behind the release")
    func autoWhileReleasingCancelsAQueuedTake() async throws {
        let scene = await CompositionScene()
        let window = try await ControlWindow.showing(
            Support.snapshot(fans: [Fans.offered(0), Fans.offered(1)]))
        let actions = AllFansControlActions(composition: scene.root)
        let held = try #require(await scene.lease.take(try Fans.target(.fifty, fans: [0, 1])))
        await scene.lease.helper.script(.release, .parked)
        actions.chooseAutomatic()
        try #require(
            await Support.eventuallyAfterStalls {
                await scene.lease.entries.releases == [held.lease.id]
            })
        try await Self.published(on: scene) { $0 == .releasing }

        // The window still shows a snapshot with no lease listed: the control is enabled.
        let control = window.control(scene.root.leaseState.current)
        #expect(control.affordance == .enabled)
        #expect(control.automaticIsEnabled)
        try await scene.click { actions.choose(.seventyFive, on: window.polling) }
        #expect(await scene.lease.driver.state == .releasing, "the release is still unanswered")
        try await scene.click { actions.chooseAutomatic() }
        #expect(await scene.lease.driver.state == .releasing)

        await scene.lease.helper.answerParked(.release)
        try #require(
            await Support.eventuallyAfterStalls { await scene.lease.driver.state.isReleased },
            "the release was answered")
        let reacquired = await Support.eventually(turns: 2_000) {
            await scene.lease.entries.acquires.count > 1
        }
        #expect(!reacquired, "the queued take was cancelled by Auto")
        #expect(await scene.lease.driver.state == .released)
        await window.close()
        await scene.finish()
    }

    /// The control: without the second Auto, the queued take is acquired once the release answers,
    /// so the test above can see a cancellation.
    @Test("Without Auto, a take queued behind a release is acquired once it answers")
    func aQueuedTakeIsAcquired() async throws {
        let scene = await CompositionScene()
        let window = try await ControlWindow.showing(
            Support.snapshot(fans: [Fans.offered(0), Fans.offered(1)]))
        let actions = AllFansControlActions(composition: scene.root)
        let held = try #require(await scene.lease.take(try Fans.target(.fifty, fans: [0, 1])))
        await scene.lease.helper.script(.release, .parked)
        actions.chooseAutomatic()
        try #require(
            await Support.eventuallyAfterStalls {
                await scene.lease.entries.releases == [held.lease.id]
            })
        try await Self.published(on: scene) { $0 == .releasing }

        try await scene.click { actions.choose(.seventyFive, on: window.polling) }
        #expect(await scene.lease.driver.state == .releasing, "the release is still unanswered")
        await scene.lease.helper.answerParked(.release)

        try #require(
            await Support.eventuallyAfterStalls { await scene.lease.entries.acquires.count == 2 })
        await window.close()
        await scene.finish()
    }

    // MARK: - The suite's seam

    /// `DriverCall` stores no `Task` of its own and exposes no way to cancel one, so nothing that
    /// holds the handle can cancel the call (#419).
    ///
    /// **Mutation (M500d, "the handle keeps the task"):** add `private let task: Task<Void, Never>`
    /// to `AppComposition.DriverCall`, set in its init. Run, debug: red at the labels and at
    /// `!holdsATask`, in 3 of 3 runs.
    @Test("The root's driver-call handle stores no Task")
    func theDriverCallHandleStoresNoTask() async throws {
        let scene = await CompositionScene()
        try await scene.click { scene.root.selectAutomatic() }
        let call = try #require(scene.root.latestDriverCall)

        let children = Mirror(reflecting: call).children
        #expect(
            children.map(\.label) == ["ordinal", "wait"],
            "DriverCall's stored properties changed: confirm none is a Task")
        let holdsATask = children.contains { $0.value is Task<Void, Never> }
        #expect(!holdsATask, "the handle stores no Task")
        await scene.finish()
    }
}
