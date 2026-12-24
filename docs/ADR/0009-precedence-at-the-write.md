# ADR 0009 — Precedence is read at the write, and the lease table is the authority

- **Status:** Proposed
- **Date:** 2026-09-05
- **Deciders:** Project maintainer, on architect review
- **Supersedes:** — (extends [ADR 0007](0007-safety-composition.md)'s precedence order and
  [ADR 0008](0008-write-authorisation.md)'s write authorisation)

## Context

[ADR 0007](0007-safety-composition.md) ordered the safety actors and said which one wins.
[ADR 0008](0008-write-authorisation.md) said what a write must carry. Neither said **when**
the precedence question is asked, or **what makes a fan's manual control legitimate at the
moment a level-3 actor writes to it**. Both questions were theoretical while §3 was the only
implemented actor. [#136](https://github.com/blamechris/Aeolus/pull/136) shipped the second
one — §5's reclamation watchdog — and made them concrete.

The watchdog is the first mechanism whose ordinary action moves a fan **away** from the safe
state: `SafetyActorWriter.engageManualControl(of:)` takes a fan off Apple's thermal
management to re-assert a target the firmware stopped honouring. Every other safety write in
the tree is a restore, which ADR 0007's keystone makes unconditional and total. A verb that
un-restores has to answer to something.

Adversarial review of #136 found that it answered to two things, and both were stale by the
time the write landed. Reproduced against the code rather than argued:

1. **The arbiter ruling was computed once per sweep and spent several suspensions later.**
   `cycle()` read `ThermalEmergencyLatch.isActive` once and carried the resulting
   `SafetyRuling` by value through `examine` → `diverged` → `reassert`, where it authorised
   two writes three suspension points — two of them scheduled `.supervisor` SMC turns — after
   the answer was obtained. §3 runs on an independent 1 Hz detached loop and can latch
   anywhere inside that window. The result: §5 re-engages manual control and writes a user's
   comfort target onto a machine §3 has just handed to Apple's thermal management, above
   ceiling.

   It does not self-correct. `ThermalEmergency.fire(_:from:)` empties `engagedFans` as it
   goes, and `ThermalEmergency.manualControlEngaged(_:)`
   (`Sources/AeolusHelper/Safety/ThermalEmergency.swift:164`) had **no caller in `Sources/`**,
   so the re-engaged fan is in no registry §3 consults; and §5's own next cycle reads manual
   mode and its own target read back correctly — convergence — so it does nothing either. The
   fan stays pinned for the whole emergency and after it.

2. **A stale `held` entry authorised manual control for a fan whose lease had ended.**
   `manualControlReleased(fanAt:)` had **no caller in `Sources/`** — the same wording as
   `manualControlEngaged(_:)` above, and for the same reason: both watchdog methods have test
   callers, which is precisely what makes the absence in `Sources/` hard to see.
   `LeaseAuthority` holds no reference to either safety registry, and every teardown path
   restores through `FanRestoring` without deregistering. One second later the watchdog
   re-engages `F<n>Md` and re-commands the old speed — with no lease counting a TTL, no
   registry entry so no later cycle examines it, and no §3 entry so no emergency bridges it.
   That is `docs/SAFETY.md`'s opening scenario, produced by the mechanism written to prevent
   it, and it inverts `CLAUDE.md` hard rule 2: manual control surviving as a setting.

The shape underneath both is one this repository has already named. `LeaseAuthority`'s
doctrine — **a check separated from the act it guards is not a check** — was written for the
lease-binding race and applies verbatim here. `ThermalEmergency.fire(_:from:)` obeys it by
moving the decision inside the latch actor; §5 had no equivalent.

The second failure has a further property that decides its answer: §5's registry is
maintained by *notification discipline*, and that discipline has already failed twice in
shipped code — both `manualControlReleased` methods went in with no caller anywhere. A safety
mechanism whose central invariant depends on somebody remembering to call a method is a
mechanism that has already been shown, twice, to lose.

## Decision

### D1 — the ruling is read at the write, and the residual window must not be permanent

**Ask `SafetyArbiter` immediately before the write it guards, never once per sweep.** Delete
the `ruling:` threading through `cycle()` → `examine` → `diverged`; take a fresh latch read in
`diverged(_:fanAt:)` before the `permitsWrite` guard, and again after `readEnvelope` returns,
before `engageManualControl`.

The consistency argument for the single read — *"§3 is machine-wide, so reading it once means
a sweep cannot act on two different views of who holds the fans"* — is backwards. When §3
fires mid-sweep the world genuinely **does** have two states, and acting on the older one at a
write is the harm. A sweep makes *N* independent decisions, not one joint decision. The latch
is an in-process actor hop, so per-write rulings cost nothing against
[#134](https://github.com/blamechris/Aeolus/issues/134)'s read budget — worth stating in the
code, because #134 is the reason a future editor would re-hoist it.

**Per-write rulings alone are not sufficient**, and this is the half that is easy to skip.
They narrow the window to the suspensions between the ruling and the write; they do not close
it, because the check cannot be made atomic with the act across two actors. What makes the
residual unacceptable rather than merely small is that its failure is **permanent**: a
re-pinned fan reads as converged to both of §5's own signals forever, so nothing in the
process ever revisits it.

**So the residual is discharged by a second mechanism, not by shrinking the window further.**
Two discharge it, and either satisfies this decision provided the mechanism chosen is the one
documented:

- **Register the re-assert with §3** — call `ThermalEmergency.manualControlEngaged(_:)` on a
  successful engage, and deregister in `finaliseRelease`. §3's idempotent
  `takeBackAnythingEngagedSinceFiring()` exists for exactly this case — its own comment at
  `Sources/AeolusHelper/Safety/ThermalEmergency.swift:258` names *"one engaged under a lease
  that raced the latch"*; the re-assert is exactly that race, and is invisible to it only
  because it performs `engageManualControl` without honouring the obligation the codebase
  already documents on whoever performs that verb.
- **Verify after acting, and undo in the safe direction** — re-read the ruling after the
  writes land and restore the fan if §3 latched underneath them. This depends on no registry
  and no other mechanism's cooperation, which is its advantage; its cost is that the undo is
  itself a write that can be refused, and a refused undo leaves the fan pinned with only a
  log line saying so.

Acting and then checking is the only sound pattern available when the check cannot be made
atomic with the act. Claiming the window is closed would be the more dangerous spelling.

### D2 — the lease table is the authority; the registries are hints, verified at the write

**A write away from the safe state requires a live lease, checked at the write.**

- A held fan with no live lease is a **new divergence class, `.leaseLapsed`**, checked in
  every `examine` *before* the firmware signals, whose only permitted action is
  **restore-and-forget**.
- It does **not** mark the ledger. The system did not take this fan; Aeolus stopped being
  entitled to it. Reporting `isReclaimedBySystem` here would be `CLAUDE.md` rule 6 in the
  direction people forget — claiming to have lost control that nobody took.
- `reassert` additionally re-checks `held[index] != nil` after the envelope suspension, for
  the same reason at the other end of the same window.
- `LeaseAuthority` gains a per-fan liveness query. It already exposes `activeLease()`; what
  this needs is the narrower question, asked about one fan. The watchdog already holds
  `leases`, so this adds no dependency edge and no reference cycle.

`CLAUDE.md` rule 7 states the principle — validation on the side that acts is the control,
everything else is courtesy — and it applies to a safety actor with more force than to any
XPC client, because a client's bad input is refused while a safety actor's stale belief is
executed.

The bonus that decides the tie between this and the alternatives below: `.leaseLapsed` makes
§5 the backstop for a **failed restore at lease end** — a fan that reads as converged on both
firmware signals forever, which today literally nothing covers until a helper restart
([#103](https://github.com/blamechris/Aeolus/issues/103), unbuilt).

### §3 is deliberately exempt

§3 acquires no lease-table dependency and no liveness check. This is stated because its
absence looks like an oversight and is not:

> A stale `engagedFans` entry authorises a redundant, idempotent write **toward** the safe
> state. A stale `held` entry authorises a write **away** from it.

The asymmetry is the whole argument. §3's worst case from a stale registry is restoring a fan
that was already automatic; §5's is pinning a fan nobody is entitled to hold. Adding a lease
lookup to the mechanism that runs while the machine is above its ceiling would make the one
write that must never be blocked depend on one more thing that can be unavailable — the
opposite of ADR 0007's keystone.

## As built, and what did not land

Stated in full rather than left to be inferred, because this ADR is being written after the
mechanism merged and a reader will otherwise assume the decision and the tree agree. **The
decision above is normative and is left as the #136 review settled it; this section is the
audit against the tree, and where the two disagree the disagreement is recorded here rather
than by quietly editing the decision down to what shipped.** Every `file:line` in the D1
entries below was first read against `main` at `456124f`, not taken from #136's description.
Those lines drifted: #171 split `ReclamationSignals.swift` out of the watchdog, and later work grew
it. **They were re-located on 2026-12-24 ([#218](https://github.com/blamechris/Aeolus/issues/218))
against `main` at `679d173`, and each is cited by symbol with the line as a hint that holds at that
sha only.** Naming the sha is the point — the citations in the version of this section written at
`c913448` had already drifted by one merge, and the `456124f` ones by a good deal more. Where the
symbol and the line disagree, the symbol is right. The D2
entries were rewritten when D2 was built, in
[#342](https://github.com/blamechris/Aeolus/pull/342), and cite symbols rather than lines, for
the same reason.

**Landed.** `currentRuling()`
(`Sources/AeolusHelper/Safety/ReclamationWatchdog.swift:413`) reads the latch and asks
`SafetyArbiter.ruling(for:incumbent:)` (`Sources/AeolusHelper/Safety/SafetyPrecedence.swift:207`)
per write; the `ruling:` threading is gone from `cycle()` → `examine` → `diverged`; the first
of D1's two pre-write rulings is `diverged`'s `guard await currentRuling().permitsWrite`
(`ReclamationWatchdog.swift:521`), asked before any write of that path; the
post-`readEnvelope` **`held` re-fetch** is the `guard registry.reassertTarget(ofFan:under:)` in
`reassert(fanAt:heldUnder:attempt:reengaging:)` (`:627`); and the file states the general rule
once, in `cycle()`'s doc comment at `:325` — *"Re-fetch the fan's record after every
`await`; an absent record, or one under another lease, means stop rather than a no-op"* (the
wording has been tightened since `456124f`, which quoted it as "re-fetch `held[index]` …"; the rule is the
same, and since #357 the re-fetch is by identity, not presence).

D1's residual was discharged by the **second** of the two mechanisms above: `reassert` re-reads
the ruling after its writes and calls `finaliseRelease` if §3 latched underneath them
(`guard await currentRuling().permitsWrite` after the re-assert's writes, `:752`). The re-assert
did **not** register with §3, and a refused undo emitted `reclamationFanMayStillBePinned` and
nothing more — that emission now lives in `handBack(fanAt:)` (`:985`), which the driver's hand-back
refusal reaches, rather than in the re-assert's own undo.

**#181 landed both of D1's mechanisms, and the second pre-write ruling, in ADR 0014's
`EngagementDriver`** (slice A4 of [#9](https://github.com/blamechris/Aeolus/issues/9)). Cited by
symbol, for the reason the D2 entries below are:

- **The second pre-write ruling.** The driver asks `SafetyArbiter` against §3's latch, and the
  lease table about the permit's own fan, before every step of the re-assert's mode write —
  the first of them is D1's "after `readEnvelope` returns, before `engageManualControl`". A fan
  still in manual whose target diverged needs no mode write, and is asked the same question
  through `EngagementDriver.requireEntitlement(for:)` before its command.
  `ReclamationWatchdogStalenessTests.itRefusesAReassertWhenTheEmergencyLatchesBeforeItsWrite`
  latches §3 inside the envelope read on both paths and asserts no write.
- **Registration.** The driver calls `ThermalEmergency.manualControlEngaged(_:)` when a step
  reads back engaged, **before** its own after-check, so a refused undo leaves the fan in §3's
  registry. `ReclamationEmergencyRegistrationTests.aRefusedUndoIsBridgedByTheNextLatchedCycle`
  is the refused undo, bridged by §3's next latched cycle.
- **Deregistration.** `finaliseRelease` and `restoreAndForget` hand back through
  `EngagementDriver.handBack(fanAt:)`, which marks an accepted restore owed §3's read-back
  (`handbackAccepted(fanAt:)`, #295) and tells §3 nothing of a refused one. It applies to all
  three of `restoreAndForget`'s callers: §5 yielding to §3, where a latched §3 bridges what is
  registered; `.leaseLapsed`; and a release during a re-assert write.
- **Verify after acting** stays, for the latch that arrives after the last ruling:
  `itUndoesAReassertWhenTheEmergencyLatchesMidWrite` now latches during the command write.

What remains is D1's own residual, stated as D1 requires: the checks are not atomic with the write.
It is no longer permanent on a refused undo, because §3 holds the fan until a read confirms it
automatic. One instance of it is worth naming: ADR 0014's restore epoch is recorded *at* an
engagement's first step, so a restore requested between the driver's check and that step's turn does
not supersede it. Every genuine restore ends the lease (immediately before or right after the
restore) or latches §3, and the driver asks both again after the step and undoes —
`EngagementEpochTests.aRestoreBeforeTheFirstStepIsCaughtAfterIt` is that case. *(Narrowed by ADR
0014's #410 ticket-and-seal amendment: an engagement now takes the epoch before its entitlement, so
a restore requested after that supersedes the first step at its admission, and that test, now
`aRestoreBeforeTheFirstStepIsRefusedAtItsAdmission`, expects the step refused with nothing written.
What is left is a lease that ends with its restore not yet requested when the step is admitted: the
restore that follows covers the write, and the after-check undoes it, as
`EngagementTicketTests.theAfterCheckStillUndoesALatchAfterAdmission` holds.)* At the orderly exit,
D1's residual is closed rather than discharged: ADR 0014's #410 ticket-and-seal amendment seals the
plane there, because the exit leaves no process to discharge it.

**D2 landed in [#342](https://github.com/blamechris/Aeolus/pull/342)
([#180](https://github.com/blamechris/Aeolus/issues/180)), in every part this ADR names — and it
is dormant until a caller registers fans with §5** — row A6 (the level-6 `apply`) of
[#9](https://github.com/blamechris/Aeolus/issues/9)'s slice plan, now that A4 (the engagement
driver and #181) has landed. No lease can be granted in this build, so `held` is always empty and the check has
nothing to judge.
`ReclamationDivergence.leaseLapsed` exists, and `ReclamationWatchdog.examine(fanAt:inBound:)`
decides it on every examination: the control-state read is taken, then
`LeaseAuthority.hasLiveLease(coveringFan:)` is asked, and only then is the reading believed — a
failed read included. A fan no live lease covers goes to `restoreAndForget(fanAt:)`: the
keystone restore, the `held` entry dropped, the ledger cleared, and no `markReclaimed` and no
revocation, so `isReclaimedBySystem` stays false. The query is synchronous on the lease core,
answers from `LeaseTable.covers(_:liveAt:)` — judged against the monotonic deadline, never
against table presence, so a lease past its deadline that `LeaseExpirySupervisor` has not swept
yet is not live — and sweeps nothing. The watchdog already held `leases`, so it adds no
dependency edge and no reference cycle. `restoreAndForget(fanAt:)` is what
`releaseToThermalEmergency(fanAt:)` was, renamed for its second caller, because §3's yield and a
lapsed lease end the same way: the fan is not §5's to judge. It drops the entry **before** it
awaits the restore. A re-grant is the ordinary next event for a fan handed back here, and
dropping it afterwards erased a registration made during the restore, leaving a fan off automatic
control under a live lease with nothing watching it. That was
[#307](https://github.com/blamechris/Aeolus/issues/307)'s half for this path. `finaliseRelease`
keeps the other half, and the revocation that follows it.

The write-side re-fetch rule now holds at both of `reassert`'s writes. The optional chaining
after `writer.command` is a `guard` re-fetch, and the same guard sits between
`engageManualControl` and `command`, which had none either. Both **restore before they stop**,
where the envelope re-fetch only stops: by then §5's own write may have landed after the
release's restore, and nothing else knows the fan is off automatic control.
`InterferingFanStateSensing` is a `FanControlPlane` as well as a read seam, with
`.engageWrite`, `.commandWrite` and `.restoreWrite` moments, so each window is a scenario rather
than an argument.

**The order is a decision, not a placement.** D2 says *before the firmware signals*; as built it
is also *after the read*. Every teardown path removes its table entry before it awaits the
restore, so a read that saw a teardown's restore land is followed by a liveness query that sees
the lease gone. Asked before the read, the same restore reads as `.modeReclaimed` and is marked
and re-asserted. It is asked before a failed read is counted as well, because the blindness
threshold — and the `.supervisorBlind` mark and whole-machine revocation it ends in — is a
tolerance for a fan Aeolus holds. `ReclamationLeaseLapseTests` has a test for each half, and the
mutation that moves the check to the other side of it turns that test red and no other.

**Two findings from building it, both about the composition this ADR was written against.**
First, `manualControlReleased(fanAt:)` stopped having no caller in `Sources/` at
[#163](https://github.com/blamechris/Aeolus/issues/163): `HelperFanRestorer` calls it before
every lease-core restore. D2 stays the authority and that call a hint. What D2 covers in the
shipped composition is a lease past its deadline that has not been swept, and a fan registered
after its lease ended — a level-6 write racing a release, which `AeolusXPCProtocol` documents.
Second, and for the same reason, D2's bonus — §5 as the backstop for a restore that failed at
lease end — is **not reachable there**. `HelperFanRestorer` deregisters §5 *before* the write,
so a refused restore leaves the fan out of `held` altogether. The lease core's `restoreAbandoned`
refusal stops a new lease over it, but what watches the fan itself is only §3, which keeps a fan
whose handback was refused registered. Both are `HelperFanRestorer`'s.
The 2026-10-15 #343 amendment below decides that it needs no watcher of its own. The bonus holds
only for a restorer that does not deregister first, which is the fixture's.

**The residual D2 leaves, as built.** Since #181 the lease is asked inside `reassert` too: by the
driver before and after every step of the mode write, and before the command of a fan that
needs none (ADR 0014 D4). What is left is the command write itself. A lease that lapses during
it, with nothing told, is re-asserted in that cycle and handed back by the next cycle's
`.leaseLapsed`. That is bounded at one cycle, so it is not permanent, which is the standard D1
holds a residual to.
`ReclamationWatchdogStalenessTests.aLeaseLapsingDuringTheReassertIsHandedBackNextCycle` pins the
bound.
Restore-and-forget also forgets a fan whose restore was refused: `reclamationFanMayStillBePinned`
is logged, and since #181 §3 goes on watching a fan the driver engaged — the refused hand-back
does not deregister it.

**Did not land.**

D1's second pre-write ruling was this section's first entry until #181 built it (above). The
test that recorded its absence, `itUndoesAReassertWhenTheEmergencyLatchesMidWrite`, asserted
both writes landing above the ceiling after a latch inside the envelope read; it was rewritten
in the same change, as the refusal-before-write case and a separate case for a latch after
the ruling.

**Three doc comments described the retired per-sweep ruling** — two named the removed
`examine(fanAt:ruling:)` signature, and one documented the latch as *"read once per cycle to decide
the incumbent"*. Pre-existing in `c913448` and comment-only, so out of scope for a documentation
change that carries no test, but recorded here because the third was the exact sentence a future
editor would cite to re-hoist the ruling under #134's read budget — the re-hoist this ADR's D1
argues against at length. [#191](https://github.com/blamechris/Aeolus/issues/191) owned them. **At
`679d173` two are gone, and the third remains:** the *"read once per cycle"* sentence is replaced
by `ReclamationWatchdog.swift:393`'s *"Why this is not read once per sweep any more"*, and one
reference to `examine(fanAt:ruling:)` survives, in `ReclamationSignals.swift:70`.

The entry for `FanRestoring`'s "must log it and keep trying" contract is gone: #110 closed on
2026-09-05, and `Sources/AeolusHelper/Lease/FanRestoring.swift` now says a conformer gives up
and reports, never keeps trying.

## Amendment (2026-10-15, [#353](https://github.com/blamechris/Aeolus/issues/353), [#357](https://github.com/blamechris/Aeolus/issues/357)) — D2 asks about the lease the fan was registered under

**The defect.** D2 as built asks `hasLiveLease(coveringFan:)`: does *some* live lease cover the
fan? That was sound while nothing could re-grant a fan within an episode. It is not once a lease
can end and another be granted over the same fan inside one § 5 cycle, which `acquireLease`
allows as soon as the first lease's restore returns. Both defects below are unreachable on
`.notBuilt`, and both are A6 preconditions.

- **#357.** An `apply` whose lease ends between the driver's after-check and its § 5
  registration leaves a record no release notice cleared. If another client is granted the fan
  before § 5's next cycle, D2 judges that record under the newer lease. § 5 re-asserts the old
  target for a holder that never applied, or spends the budget, gives the fan up and revokes the
  newer lease, blaming the operating system.
- **#353.** `reassert`'s catch after a failed command write re-checked nothing, and
  `finaliseRelease` revoked every lease. A release and a re-grant during the write revoked the
  new lease and blamed the system for Aeolus's own release.

The same shape reaches five more places. Every re-fetch after an `await` checks presence, so a
record registered under a newer lease during the `await` passes as § 5's own. `restoreAndForget`
and `finaliseRelease` forget whatever record is there. Registration kept whatever record was
there. `commandedTarget(_:)` wrote into it. The engagement driver asks the coverage question
too (ADR 0014, amended alongside).

**Decision: identity, not coverage.**

- `HeldFan` records the lease it was registered under. `manualControlEngaged(_:under:)` asks
  the lease core about that lease and decides in one straight-line region: a lease that is not
  live is refused and records nothing; a live one keeps its own record and replaces one an
  ended lease left. At most one live lease covers a fan, so the replaced record is always stale.
  A fan released or registered while the question was out is refused too, because the answer
  no longer describes it (a per-fan generation, captured before the hop, which the terminal
  action also moves as it begins), and so is a registration under the lease the terminal action
  gave the fan up for, while it runs or after (#366, ADR 0014's amendment of that issue). Only an
  accepted registration clears the fan's ledger entry, and one under the record's own lease while
  § 5's reclamation episode for the fan is in flight does not.
- `examine(fanAt:inBound:)` asks `hasLiveLease(id:coveringFan:)` about the record's own lease, in
  the same place. `.leaseLapsed`'s action is unchanged: restore-and-forget, whatever covers the fan
  now.
- The re-fetch rule becomes: *re-fetch after every `await`, and treat an absent record, or one
  under another lease, as an instruction to stop.* An absent record after a write is restored
  before stopping, as before. A record under another lease is left untouched: that lease's
  engagement holds the fan, and its own record watches it.
- `finaliseRelease` ends only the lease it was holding the fan for, through
  `LeaseAuthority.revokeLease(id:forFan:because:)`: revoked if it is live, ended as
  `.leaseExpired` inside the call if it has lapsed and is still unswept, so its release notice
  lands while the terminal action still keeps its ledger entry. A lease a sweep or teardown
  removes between the hand-back and the revocation answers `.gone`, and since
  [#368](https://github.com/blamechris/Aeolus/issues/368) only once that teardown's handback of
  the fan has returned, so its notice too lands while the terminal action keeps its entry
  (ADR 0014, #368 amendment). It drops only that lease's records. If the lease has already
  ended, the hand-back still runs and nothing is revoked.
- `hasLiveLease(coveringFan:)` is deleted, so nothing can ask the coverage question.

**What does not change.** D2's order. Restore-and-forget as `.leaseLapsed`'s only action. The
keystone, which gains no input: identity decides *whether* § 5 hands a fan back, as coverage did,
and every fan coverage handed back is still handed back. § 3's exemption. No `AeolusXPCVersion`
bump: the lease's identity is the wire `Lease.id`, and nothing new crosses the boundary.

**Alternatives considered.** *`apply` re-asks its lease after registering*: a re-grant can land
after the re-ask, and § 5 still asks the coverage question. *Forget a stale record without
restoring it when another lease covers the fan*: it leaves a fan off automatic under a lease that
never applied. *An episode token minted by § 5*: it fixes the re-fetches but not D2, which has
to name a lease to the lease core. *The lease core clears § 5's records at grant*: this ADR
already rejects the reference to the registry it needs, and a late stale registration defeats it.

**Revisit if** leases that can overlap on a fan are proposed (the registration's arbitration then
needs records keyed per fan and lease), or a lease-core restore path that bypasses `releasing` is
added (the index-keyed release notice could then erase a newer lease's record, and `revokeLease`'s
`.gone` would no longer outwait its notice).

## Amendment (2026-10-15, [#343](https://github.com/blamechris/Aeolus/issues/343)) — a lease-end handback the firmware refuses gets no watcher of its own, and D2 stands without its bonus

**The finding.** D2's bonus — § 5's `.leaseLapsed` as the backstop for a restore that failed at lease
end — is unreachable in the shipped composition, because `HelperFanRestorer` tells § 5 before it
writes (*"Two findings from building it"*, above). A fan whose lease-end handback the firmware refused
`RestoreLimits.attemptBudget` times is in no § 5 record.

**Decision: no new watcher.** Such a fan is

- **reported**, durably: `restoreAbandoned` refuses every grant over it `.restoreToAutomaticFailed`,
  and the snapshot says the same;
- **bridged above the ceiling**: the restorer marks only accepted fans, so it stays in § 3's
  registry, and § 3's next firing bridges it to maximum and restores it;
- **retried by every machine-wide restore**: § 7's panic verb, § 4's sleep handback and SIGTERM's
  teardown each run `releaseEveryLease()`, which sweeps the register (#189), then the machine-wide
  restore on a plane that can write — `.everyFan`, and for the teardown `.everyFan` then the exit's
  `.forExit` (ADR 0014's #410 ticket-and-seal amendment); § 7 reads the fan back and lifts the
  refusal (#291);
- **reconciled by the next process** (§ 6).

What the bonus would add is one more attempt about a cycle later, then forget: `.leaseLapsed` is
restore-and-forget, not a watch. No way of getting it back is worth its cost.

- *Tell § 5 only after an accepted write*, so a refused fan stays registered. It reverses
  `HelperFanRestorer`'s deliberate order, turns every ordinary teardown that overlaps a § 5 cycle into
  a redundant hand-back logged as a lapse, and buys one attempt.
- *Re-register the refused fan with § 5.* A record under no live lease is what the identity amendment
  above refuses.
- *More attempts, or a pause, in `BoundedFanRestorer`.* Every teardown awaits it — § 4 inside a
  five-second budget, SIGTERM ahead of its keystone, and § 5's cycle through
  `revokeLease(id:forFan:because:)`, on `.gone` too since #368 — so each attempt is added to all of
  them, against a firmware that has refused three immediate ones.
- *A slow retry of `restoreAbandoned`, owned by the lease core.* The right owner if refusals prove
  transient. Until a run shows that, it is a write loop in a root daemon against a failure nobody has
  observed: no write has been performed on `Mac16,5`, and whether a refused `F<n>Md = 0` is a busy
  firmware, a stale connection (#68) or a hard refusal is unknown (ADR 0014 U5, U5b). Each wants a
  different retry.

**D2 stands without the bonus.** The bonus broke a tie when nothing covered a failed restore at lease
end short of a restart. The four mechanisms above now do, none of them § 5, and the alternatives D2
was preferred to were each rejected on grounds of their own: the first for its decoupling and
reversal cost, the second because its deregistration misses `revokeEveryLease` over an empty table.

**What it rests on.** Every fan Aeolus engages is in § 3's registry, from the moment its engagement
returns, or at its undo if it is refused. That holds while the engagement driver is the only caller
of a writer's `engageManualControl(of:)` — ADR 0014's A6 contract, item 1 — and a source tripwire
holds it. It is not true during the engagement: a lease released while the driver waits for the
firmware to yield can have its hand-back refused, and the fan abandoned, while § 3 holds nothing.
The driver's next entitlement check, within `UnlockLimits.pollInterval` (100 ms), then throws,
registers the fan and undoes it, so the end state is the one above after a bounded window. A fan a
lease covered but never engaged can also be abandoned, as in the tests that pin the retries above;
nothing is owed there, because nothing took it off automatic control.

**No `AeolusXPCVersion` bump.** Nothing changes.

**Revisit if** any run records a refused keystone (ADR 0014 U5, U5b): one a later attempt cures
without a reconnect justifies the lease core's slow retry, read back by `confirmAcceptedHandbacks()`;
one a reconnect cures puts the retry on #168's reconnect. Revisit too if an engagement path that does
not register with § 3 is proposed. The ruling is the architect's #368/#343 consult, run on Opus.

## Alternatives considered

**The lease core gains references to the safety registries**, deregistering each fan as it
restores. Rejected. It inverts the documented decoupling `ThermalEmergencyLatch` was extracted
to create — its own doc says three things need the bit *"and they must not need each other"* —
and forms a reference cycle between the lease core and the mechanisms that revoke leases. It
is also the most expensive reversal on the table: every teardown path in `LeaseAuthority`
would acquire knowledge of §5's existence.

**`FanRestoring` acquires deregistration as the control** rather than as a courtesy, which is
where [#110](https://github.com/blamechris/Aeolus/issues/110) argues such sentences belong.
Rejected, and this is the near miss. It keeps the registries authoritative and merely
relocates the same forgettable call — and it misses precisely the orderings it would exist
for: `revokeEveryLease` over an empty table calls the restorer **zero** times, so the racy
release that started this has no restore to hang the deregistration on.

**Shrinking the window further** — hoisting the latch read closer to the write, or reading a
temperature of §5's own instead of the latch. Rejected on both counts. No arrangement of
in-process code makes a cross-actor check atomic with the act, so the residual survives every
version of this; and a temperature read of §5's own would be a second copy of §3's ceiling
arithmetic in the file least able to keep it in step, plus a supervisor-priority read per
cycle against #134's budget, for a window §3 closes within one cycle by latching.

**Leaving §5's re-assert to §3's next cycle to correct.** Rejected because it is not true, and
an earlier version of the watchdog's own documentation claimed it was. `fire(_:from:)` empties
its registry as it goes and nothing re-registers, so §3's next cycle bridges nothing. Relying
on another mechanism to clean up after this one is the wrong shape regardless of whether the
mechanism exists: the correction belongs to the actor that performed the write.

## Consequences

- **Every level-3 write is preceded and followed by a precedence question**, so the cost of
  the mechanism is two latch hops per re-assert rather than one per sweep. That is deliberate
  and is worth restating wherever #134's read budget is discussed: these are in-process actor
  hops, not SMC turns, and they do not enter that budget.
- **`SafetyArbiter` is load-bearing rather than decorative.** Replacing
  `SafetyArbiter.ruling`'s body with `return .commands` now fails
  `ReclamationWatchdogTests.itNeverReassertsWhileTheThermalLatchHolds` *and*
  `ReclamationWatchdogStalenessTests.itUndoesAReassertWhenTheEmergencyLatchesMidWrite` —
  different suites in different files, which is the point: the first kills the pre-write
  ruling and the second kills the post-write one, so the ruling is demonstrably consulted
  twice per re-assert rather than once.
- **A safety actor's registry is documentation, not authority.** Any future mechanism that
  writes away from the safe state inherits D2: it must ask the lease table at the write, and
  the registry entry that got it there proves only that somebody once thought the fan was
  held. This is the sentence to quote at E3 when the control plane is written.
- **`.leaseLapsed` landed** ([#342](https://github.com/blamechris/Aeolus/pull/342), for
  [#180](https://github.com/blamechris/Aeolus/issues/180)). The
  tree satisfies D2 as decided, with the one-cycle residual "As built" states, and D1 in full
  since #181: the second pre-write ruling is asked by the engagement driver, and both of D1's
  discharges — registration with §3 and the undo — are built. Hard rule 2 no longer depends on a
  release notification being remembered; the notification is still sent, and is now a hint. The
  check is dormant until a caller registers fans: #9's slice-plan row A6 (the level-6
  `apply`). The "As
  built" section says exactly which parts, so this bullet is not the audit.
- **No XPC version bump.** Nothing here crosses the boundary. The eventual durable
  per-fan-unavailability wire reason belongs to #102 and is expected to be an additive,
  forward-tolerant `Reason` — ADR 0007 consequence 3.

## Assumptions and what would invalidate them

| Assumption | Basis | If it fails |
|---|---|---|
| A latch read costs an actor hop, not an SMC turn | `ThermalEmergencyLatch` is an actor over one optional reading (`engagedBy: CriticalTemperature?`, with `isActive` computed from it), read with no I/O | Per-write rulings acquire a real cost and #134's budget has to price them; the ruling still may not be hoisted, so the answer would be fewer writes rather than a staler check |
| §3 latches within one cycle of a temperature crossing the ceiling | `ThermalSupervisor` polls at 1 Hz and `fire(_:from:)` engages the latch as it goes | §5's one-cycle blind window widens; the undo at `:752` (located at `679d173`) is what still bounds the damage, and it becomes the only thing that does |
| A restore refused once may still succeed later | ADR 0007's keystone — the restore depends on no trusted data | The undo path's residual becomes unbounded, and D1's registration half stops being optional |
| The lease table is cheap to interrogate per fan per cycle | `LeaseAuthority` is an actor over an in-memory table capped at one entry today | D2's liveness query needs a cache with its own staleness story, which is the problem it was written to remove — escalate rather than caching |
| Restore-and-forget is the right action for `.leaseLapsed` | ADR 0007: the terminal action is the one that depends on nothing | Unchanged — there is no weaker action available, and no stronger one is legitimate for a fan nobody holds |
| Every lease-core teardown removes its table entry before it awaits the restore, with no suspension between the removal and counting its fans into `releasing` | `LeaseAuthority`'s seven paths each remove first, and `TeardownCountTripwireTests` fails on a suspension anywhere from the removal to the count: an `await` before the `restore(_:because:)` or `restore(_:because:through:)` call, an argument that is not a value the function already holds, anything but the forward in `restore(_:because:)`, or an `await` in `restore(_:because:through:)`'s body before its counting loop: `releaseLease(id:from:)`, `expireLapsedLeases()`, `connectionDidInvalidate(_:)`, `revokeLeases(coveringFan:because:)`, `revokeLease(id:forFan:because:)`, `revokeEveryLease(handingBackThrough:)` and `releaseEveryLease()` | §5's check after the read can find a lease still live whose restore has already landed, and reads that restore as `.modeReclaimed` and re-asserts — the hazard asking after the read exists to remove. The path that restores first has to be put back, or the check moved. A suspension after the removal lets a `.gone` revocation find nothing to outwait, which reopens [#368](https://github.com/blamechris/Aeolus/issues/368) |

Every hardware observation this rests on is `Mac16,5` on macOS 26.6.2. No write has ever been
performed on this machine, so the timing of a real reclamation — and therefore the true width
of the window this decision bounds — is unobserved. Intel and M1/M2 ship `untested`.

**Revisit when:** #191 lands (this ADR's "did not land" section retires — D2's entries in it
retired with #342, and D1's with #181); concurrent leases ship — D2's liveness question has been
per fan and per lease since the 2026-10-15 amendment, so what they would re-decide is the
registration's arbitration, whose records are keyed per fan; or a fourth safety actor is added
that writes away from the safe state, which is the case this ADR's rules were generalised for.
