extension SnapshotTestSupport {

    /// The wait `eventually(turns:_:)` makes when it is given no `turns` (#636).
    ///
    /// Each step yields once and then sleeps one `LeaseScene.floorStep`, for at most
    /// `LeaseScene.floorPatience` steps or `LeaseScene.floorCeiling` of wall-clock time,
    /// whichever is first: the bounds `LeaseScene.firstFloor(since:)` waits under, whose notes
    /// say why. A budget of yields is spent in microseconds when a runner stalls the process
    /// while the work awaited sits unscheduled on another actor, so it cannot bound a wait that
    /// must come out true; here a stall costs one step of sleep, not the patience. A condition
    /// that never holds is still a `false` in seconds (about ten on the development machine),
    /// not at the suite's time limit.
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
