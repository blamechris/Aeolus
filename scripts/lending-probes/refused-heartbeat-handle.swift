// expect-line: 12
// expect: 'HeartbeatHandle' is inaccessible due to 'internal' protection level
// see: the AeolusLeaseControl target in Package.swift, and the doc on LeaseDriver.runningHeartbeat (#489, #491)
// Not a lending shape. The handle `runningHeartbeat` returns is `internal` too, and this names its
// type from another module, which is what any route that returns the handle *by its own type* has
// to be able to do. So it goes red if the handle is made nameable (the accessor probe next to it
// would stay green if a second member returned it). It does not hold a route that returns the
// handle as a public-protocol existential or `Any`, nor a public method that waits on it: only
// review holds those. A plain `import`, never `@testable`.
import AeolusLeaseControl

func holdTheHandle(_ handle: LeaseDriver.HeartbeatHandle) {}
