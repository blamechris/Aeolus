import Foundation

/// The unlock's cadence, as constants: the driver's, where `RestoreLimits` bounds the opposite
/// direction ([ADR 0014](../../../docs/ADR/0014-apple-silicon-unlock.md) D3).
enum UnlockLimits {

    /// The pause between two steps of one engagement. No turn is held across it (D7), so § 3's
    /// reads and every restore are admitted between steps.
    static let pollInterval: Duration = .milliseconds(100)

    /// How long an engagement waits for the firmware to yield before it undoes and refuses: 10 s,
    /// so at most 100 steps. Run 1's 3.5 s ran out with every mode write refused, 0.2 s before
    /// both fans' targets left 0 under `Ftst = 1` (ADR 0014's run-1 first-attempt amendment, U3),
    /// so the budget is raised for a diagnostic of 1a alone; that amendment's item 6 sets it again
    /// before the full repeat or E4's merge. `apply`'s client deadline is derived from the
    /// gate's bounds, which count this, so raising it needs no client change while it stays
    /// within `WatchdogLimits.gateWaiterAlarm`, as 10 s does exactly. Past that it lengthens
    /// `FanExaminationGate.lawfulHold`, and `HelperClientDeadlineTests` requires the client's copy
    /// to follow. A budget that proves too short fails safe.
    static let yieldBudget: Duration = .milliseconds(10_000)
}

/// § 3's half of what an engagement owes it
/// ([#181](https://github.com/blamechris/Aeolus/issues/181)): the registry its emergency
/// bridges, and the mark that hands a fan back to § 3's own read-back. `ThermalEmergency`'s two
/// verbs, as a role, so the driver can be handed § 3 without its cycle.
protocol ThermalEmergencyRegistering: Sendable {

    /// A fan just came off automatic control under `fan`'s permit.
    func manualControlEngaged(_ fan: CommandableFan) async

    /// The firmware accepted this fan's restore. § 3 keeps it registered until its own cycle
    /// reads it automatic (#295); a fan never told this stays bridgeable.
    func handbackAccepted(fanAt index: Int) async
}

extension ThermalEmergency: ThermalEmergencyRegistering {}

/// Why the driver refused an engagement around a step.
enum EngagementRefusal: Error, Sendable, Hashable {

    /// § 3's latch outranks the driver's level: ADR 0009 D1's ruling, read at the write.
    case preempted(fan: Int, by: SafetyActorLevel)

    /// The lease the act runs under is not live or does not cover the fan, or the driver was
    /// never bound to one: ADR 0009 D2, asked about that lease and no other (#357).
    case leaseNotLive(fan: Int)

    /// `UnlockLimits.yieldBudget` elapsed with the firmware still holding the fan.
    case yieldDidNotArrive(fan: Int, steps: Int)

    /// Whether the fan is no longer the caller's to hold — a higher level has it, or the lease it
    /// is held under is not live — rather than refused by the firmware. § 5 hands such a fan back
    /// instead of spending another attempt on it.
    var yieldsTheFan: Bool {
        switch self {
        case .preempted, .leaseNotLive: return true
        case .yieldDidNotArrive: return false
        }
    }
}

/// What became of the writes of an engagement that was refused, for the log.
enum EngagementAftermath: Sendable, Hashable {
    /// Nothing was written.
    case nothingWritten
    /// The fan was registered with § 3 and handed back, and the restore was accepted.
    case undone
    /// The hand-back was refused: the fan may still be off automatic control.
    case undoRefused
}

/// The cadence of an engagement: the entitlement before and after every step, the poll interval
/// and yield budget between steps, the § 3 registration, and the undo (ADR 0014 D2, D4).
///
/// The sequence — which keys, which values, what an answer means — is the plane's, one step per
/// turn. This owns everything around the steps, and nothing holds a turn across them.
///
/// ## Its sources are stored, never arguments
///
/// The lease core, § 3's latch, its arbiter level, and § 3's registration role are set at
/// composition. The lease is the one exception: the caller binds it per engagement with
/// `under(lease:)`, and the composed driver is bound to none, so it refuses every step (#357).
/// Its verbs still take one permit and nothing else, and the lease is always judged against
/// **the permit's own index**: the fan whose lease is checked cannot differ from the fan being
/// written.
///
/// ## Two drivers, one per caller, each at its own level
///
/// § 5's is composed at `.reclamationWatchdog` and level 6's at `.controlLoop` (ADR 0014's A6
/// amendments). The level is the driver's own, passed in and stored, and never read from its
/// writer: level 6's driver holds a `SafetyActorWriter`, whose level is one of the five that
/// bypass § 8, for the step and the undo alone, and the arbiter must be asked about the control
/// loop, not about whatever provenance that writer carries. The driver exposes no target verb, so
/// the control loop holds no writer it can command a target through but `GovernedFanWriter`.
///
/// ## What it checks, and what is left
///
/// Before each step, the bound lease must be live and cover the fan, and `SafetyArbiter` must
/// permit the driver's level against § 3's latch. For § 5 the check before the first step is the
/// pre-engage ruling #181 asks for. The ticket comes first, with no suspension before the
/// entitlement — the order is what holds; a suspension there would only make the ticket older,
/// which refuses more. The engagement takes the plane's restore epoch (`beginEngagement(fanAt:)`),
/// so the first step is admitted only if no restore was requested since, and inside each later step
/// the plane checks the epoch again, so no step writes after a restore requested first (ADR 0014's
/// #410 ticket-and-seal amendment). After `.engaged`, the fan is registered with § 3 and the
/// entitlement asked again.
///
/// **The checks are not atomic with the write, and saying the window is closed would be the more
/// dangerous spelling** (ADR 0009 D1): a lease can end, or § 3 latch, between a check and the
/// step's turn with no restore yet requested, which the epoch cannot see. For § 4, § 6 and § 7 it
/// is closed, because each ends every lease, or latches, before it requests a restore; elsewhere
/// it narrows to writes a later restore covers. That residual is discharged by acting and then
/// checking: every genuine restore ends the lease (immediately before or right after the restore)
/// or latches § 3, the entitlement is asked again after the step, and the fan is undone. It asks
/// about the engagement's own lease, so one granted over the fan once that restore returned does
/// not answer for it (ADR 0014's 2026-10-15 amendment). The undo is a write the firmware can
/// refuse, so the fan is registered with § 3 **before** it — after `.engaged`, before the
/// after-check; otherwise just before the undo — and stays in the registry § 3's next latched cycle
/// bridges, until a read confirms it automatic.
///
/// ## The undo
///
/// On any throw once a step may have written, the fan is registered with § 3 and handed back
/// (`handBack(fanAt:)`) — `.supersededAfterWrite` and a refused mode write included, because a
/// write that was issued may have taken effect whatever it answered. A throw before any step
/// answered gets neither when nothing was written: the entitlement refused before the first step or
/// its retry, a first step superseded at its admission twice, a first step refused as
/// `.notAutomatic` — the fan was someone else's, and writing it back to automatic would be ADR
/// 0011's contest — or one that failed before its first write (`.failedBeforeFirstWrite`), whose
/// fan was never read, which the same contest forbids writing to.
///
/// A refused undo is thrown as `EngagementUndoRefused`, carrying the step's own refusal, so the
/// caller keeps an account of a fan that may still be off automatic control. Every router reads the
/// cause (ADR 0014's #410 refused-hand-back amendment). An undo that landed throws the step's
/// refusal bare, as does a refusal that wrote nothing; level 6 tells them apart by the refusal
/// (`LeaseEngagements.read`).
struct EngagementDriver<Plane: FanControlPlane>: Sendable {

    private let writer: SafetyActorWriter<Plane>
    /// The level `SafetyArbiter` is asked about: the caller's, stored at composition.
    let level: SafetyActorLevel
    private let leases: LeaseAuthority
    private let latch: ThermalEmergencyLatch
    private let emergency: any ThermalEmergencyRegistering
    private let clock: any MonotonicClock
    private let log: SafetyLog
    /// The lease this engagement runs under. `nil` at composition, which refuses every step.
    private var lease: UUID?

    /// - Parameters:
    ///   - writer: the writer whose step verb this drives, and whose restore is the undo. Its
    ///     level is provenance only, and the arbiter is never asked about it.
    ///   - leases: the lease core, asked `hasLiveLease(id:coveringFan:)` about the bound lease
    ///     and the permit's fan.
    ///   - latch: § 3's latch, read for the arbiter's incumbent.
    ///   - emergency: § 3's registration role, told of every fan this engages and hands back.
    ///   - clock: what the poll interval and the yield budget are measured on. The composition's
    ///     own, so a test that moves the lease clock moves this one with it.
    ///   - level: the level the arbiter is asked about before and after every step:
    ///     `.reclamationWatchdog` for § 5, `.controlLoop` for level 6. Required, with no default,
    ///     so no driver is composed at a level nobody chose (#362).
    ///   - log: where refusals, undo failures and engagements are reported.
    init(
        writer: SafetyActorWriter<Plane>,
        leases: LeaseAuthority,
        latch: ThermalEmergencyLatch,
        emergency: any ThermalEmergencyRegistering,
        clock: any MonotonicClock,
        level: SafetyActorLevel,
        log: SafetyLog = SafetyLog()
    ) {
        self.writer = writer
        self.level = level
        self.leases = leases
        self.latch = latch
        self.emergency = emergency
        self.clock = clock
        self.log = log
    }

    /// This driver, bound to the lease an engagement runs under: § 5's record's, or the one
    /// level 6's `apply` authorised (ADR 0014, 2026-10-15 amendment). Synchronous and
    /// permit-free; it writes nothing.
    func under(lease id: UUID) -> EngagementDriver {
        var bound = self
        bound.lease = id
        return bound
    }

    /// Takes one fan off automatic control, a step at a time, or refuses having handed it back.
    ///
    /// Returns once the plane answered `.engaged`, the fan is registered with § 3, and the
    /// entitlement still holds. Throws `EngagementRefusal` for the driver's own refusals and
    /// whatever the plane threw for its; in both cases the undo, if one was owed, has run. When
    /// that undo was refused, the refusal is thrown inside `EngagementUndoRefused`, and only then.
    func engageManualControl(of fan: CommandableFan) async throws {
        let index = fan.index
        // The ticket, then the entitlement: the order is what holds. A restore requested after the
        // ticket is one the first step's admission sees, so an entitlement that passed was asked
        // after it; a suspension here would only make the ticket older, which refuses more.
        writer.beginEngagement(fanAt: index)
        try await requireEntitlement(for: fan)

        let began = clock.now
        let deadline = began + UnlockLimits.yieldBudget
        // The first step's outcome is returned, never thrown past, so its attempts are counted
        // however it ended; its error is thrown inside the `do`. Every later step is one attempt,
        // and the closing lines count attempts, as the step lines do.
        let first = await firstStep(of: fan)
        var attempts = first.attempts
        var steps: Int { attempts - first.attempts + 1 }
        var answered = false
        var registered = false
        do {
            var answer = try first.outcome.get()
            answered = true
            while answer == .awaitingYield {
                let next = clock.now + UnlockLimits.pollInterval
                guard next < deadline else {
                    throw EngagementRefusal.yieldDidNotArrive(fan: index, steps: steps)
                }
                try await clock.sleep(until: next)
                try Task.checkCancellation()
                try await requireEntitlement(for: fan)
                attempts += 1
                log.engagementStepAttempted(fan: index, attempt: attempts)
                answer = try await writer.engageManualControl(of: fan)
            }
            await emergency.manualControlEngaged(fan)
            registered = true
            try await requireEntitlement(for: fan)
        } catch {
            let detail = String(describing: error)
            guard answered || !Self.wroteNothing(error) else {
                log.engagementRefused(
                    fan: index, attempts: attempts, detail: detail, aftermath: .nothingWritten)
                throw error
            }
            if !registered { await emergency.manualControlEngaged(fan) }
            var aftermath = EngagementAftermath.undone
            do {
                try await handBack(fanAt: index)
            } catch let undo {
                aftermath = .undoRefused
                log.engagementUndoRefused(fan: index, detail: String(describing: undo))
            }
            log.engagementRefused(
                fan: index, attempts: attempts, detail: detail, aftermath: aftermath)
            guard aftermath == .undoRefused else { throw error }
            throw EngagementUndoRefused(fan: index, cause: error)
        }
        log.engagementEngaged(fan: index, attempts: attempts, waited: clock.now - began)
    }

    /// The first step, retried **once** when the plane's admission answers `.superseded`.
    ///
    /// `.superseded` is thrown only by the step's admission, before it reads or writes anything, so
    /// the first step wrote nothing. A first step is superseded there when a restore of any fan was
    /// requested after its ticket, or when the plane is sealed for exit; the stale record an
    /// earlier engagement's undo left no longer does it, because the ticket clears it (ADR 0014's
    /// #410 ticket-and-seal amendment). The retry takes a fresh ticket, then asks the entitlement
    /// again, in that order: a restore that was real ended the lease (immediately before or right
    /// after the restore: a lease teardown, § 4, § 7, § 6's exit, § 5's `finaliseRelease`) or came
    /// with § 3's latch, and either refuses here. A second `.superseded` is a restore requested
    /// during the retry itself, or the exit's seal, and stops the engagement with nothing written.
    ///
    /// **`.supersededAfterWrite` is never retried.** It is found after the step's mode write,
    /// which may have landed, so it goes to the undo like any other refusal of a step that wrote.
    ///
    /// Each step is logged with its attempt index before the plane is asked for it (D3), and the
    /// attempts made are returned beside the outcome rather than thrown past, so the closing line
    /// counts what the step lines showed however the first step ended: answered, refused, or
    /// retried and then refused. The caller rethrows the outcome's error unchanged.
    private func firstStep(
        of fan: CommandableFan
    ) async -> (attempts: Int, outcome: Result<EngagementStep, any Error>) {
        log.engagementStepAttempted(fan: fan.index, attempt: 1)
        do {
            return (1, .success(try await writer.engageManualControl(of: fan)))
        } catch FanControlPlaneError.superseded {
            log.engagementFirstStepRetried(fan: fan.index)
        } catch {
            return (1, .failure(error))
        }
        do {
            writer.beginEngagement(fanAt: fan.index)
            try await requireEntitlement(for: fan)
        } catch {
            return (1, .failure(error))
        }
        log.engagementStepAttempted(fan: fan.index, attempt: 2)
        do {
            return (2, .success(try await writer.engageManualControl(of: fan)))
        } catch {
            return (2, .failure(error))
        }
    }

    /// Whether a throw before any step answered left nothing of this engagement's written: the
    /// retry's entitlement refusal, or a first step refused before its first write — at its
    /// admission (`.superseded`), at its pre-state (`.notAutomatic`), or failing before it issued
    /// one (`.failedBeforeFirstWrite`). `.supersededAfterWrite` and `.firmwareRefusedControl` are
    /// not: their write was issued, and may have taken effect.
    private static func wroteNothing(_ error: any Error) -> Bool {
        if error is EngagementRefusal { return true }
        switch error as? FanControlPlaneError {
        case .superseded?, .notAutomatic?, .failedBeforeFirstWrite?: return true
        default: return false
        }
    }

    /// A fan level 6 holds again without an engagement: its first step read the value an engagement
    /// writes on a fan whose hand-back was refused. Registers it with § 3, as a returning
    /// engagement is registered, so the emergency bridges every fan level 6 commands whatever its
    /// account's history. Writes nothing; the caller asks the entitlement after it.
    func reAdopted(_ fan: CommandableFan) async {
        await emergency.manualControlEngaged(fan)
    }

    /// The undo, and the hand-back § 5 issues for a fan it gives up: restore, then tell § 3 the
    /// handback was accepted so it reads the fan back before forgetting it (#181, #295).
    ///
    /// A refused restore tells § 3 nothing, so a fan this driver registered stays where the next
    /// emergency bridges it. Takes the fan's index and never its permit: it reaches a write only
    /// through `restoreToAutomatic`.
    func handBack(fanAt index: Int) async throws {
        try await writer.restoreToAutomatic(.fan(index))
        await emergency.handbackAccepted(fanAt: index)
    }

    /// The entitlement: § 3's latch through `SafetyArbiter`, then the lease table about the
    /// bound lease, both asked now and both about the permit's own index. An unbound driver is
    /// refused here, so it never steps.
    ///
    /// Asked before and after every step, and by § 5 before a re-assert's command on a fan that
    /// needs no mode write — the same question, so the two cannot come to differ.
    func requireEntitlement(for fan: CommandableFan) async throws {
        let index = fan.index
        let incumbent: SafetyActorLevel? = await latch.isActive ? .thermalEmergency : nil
        if case .preempted(let by) = SafetyArbiter.ruling(for: level, incumbent: incumbent) {
            throw EngagementRefusal.preempted(fan: index, by: by)
        }
        guard let lease, await leases.hasLiveLease(id: lease, coveringFan: index) else {
            throw EngagementRefusal.leaseNotLive(fan: index)
        }
    }
}
