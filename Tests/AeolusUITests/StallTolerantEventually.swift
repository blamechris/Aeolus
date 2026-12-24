extension SnapshotTestSupport {

    /// The stall-tolerant `eventually` (#636), for a wait that must come out true: a
    /// `try #require(await ...)` or an `#expect` of the result. Never for a wait that may come out
    /// false, which would spend its whole ceiling; those stay on `eventually(turns:_:)`.
    ///
    /// Each step yields once and then sleeps one `LeaseScene.floorStep`, for at most
    /// `LeaseScene.floorPatience` steps or `LeaseScene.floorCeiling` of wall-clock time,
    /// whichever is first: the bounds `LeaseScene.firstFloor(since:)` waits under, whose notes
    /// say why. A budget of yields is spent in microseconds when a runner stalls the process
    /// while the work awaited sits unscheduled on another actor, so it cannot bound a wait that
    /// must come out true; here a stall costs one step of sleep, not the patience. A condition
    /// that never holds comes out `false` after the patience's steps, about ten seconds on the
    /// development machine, and never later than `floorCeiling` (50 s) of wall-clock time. That
    /// ceiling is close to the suites' one-minute limit, so a test that makes two such waits on
    /// a stalled runner can still reach the limit first. The condition is evaluated twice per
    /// step, so it must have no side effects.
    @MainActor
    static func eventuallyAfterStalls(_ condition: () async -> Bool) async -> Bool {
        let began = ContinuousClock.now
        for _ in 0..<LeaseScene.floorPatience {
            if await condition() { return true }
            await Task.yield()
            if await condition() { return true }
            // A cancelled wait (a suite's time limit) must not spin: `sleep` throws at once.
            do { try await Task.sleep(for: LeaseScene.floorStep) } catch { break }
            if ContinuousClock.now - began >= LeaseScene.floorCeiling { break }
        }
        return await condition()
    }
}
