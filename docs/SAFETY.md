# Safety

The failure this project is engineered against, stated concretely:

> A user drops their fans to 800 RPM because the machine is noisy and they are in a call.
> The app crashes an hour later. They start a two-hour video render. Nothing puts the fans
> back up.

Every mechanism below exists to make some version of that impossible. None of them can be
disabled by configuration, and none of them are addressable over XPC — there is no message
that turns off the lease or raises a ceiling, because those messages do not exist.

**Implementation status: partial, and deliberately ahead of the write path.** Three layers
are built. The pure constraint layer — § 2's clamp, its bounds gate, and § 3's and § 8's
downward-only limits — is in `Sources/FanKit`. § 2's write authorisation, the permit binding
a fan index to the bounds a read established, is in
`Sources/AeolusHelper/FanWriteAuthorisation.swift` (ADR 0008). § 1's lease — the table,
monotonic expiry, tombstones and the teardown paths — is in `Sources/AeolusHelper/Lease`,
driven against in-memory doubles. § 3's override, § 5's reclamation watchdog and § 8's ramp
governor are in `Sources/AeolusHelper/Safety` and `Sources/FanKit/RampGovernor.swift`, with
the precedence engine that composes them, driven against the scripted SMC. § 4's sleep and
wake supervision is in `Sources/AeolusHelper/Lifecycle`, behind a `SystemPowerObserving` seam
so everything above the IOKit registration is driven with no hardware. **§ 5 was in the
not-built list until it merged, and this line was stale for one wave; § 4 was listed there in
the very PR that built it, which is the same failure caught one wave earlier** — both
sentences are corrected in place rather than quietly rewritten, because a status paragraph
nobody re-reads is how a coverage claim outlives its subject. **§ 6's startup reconciliation
left that list in #164**, along with the launchd restart policy ADR 0007 made conditional on
it, and the same correction-in-place rule applies here as above. § 6's orderly signal
teardown joined the built list in E5.4d (#166) and is corrected here for the same reason.
The connection health and reconnect of
[#168](https://github.com/blamechris/Aeolus/issues/168) left that list in E5.4f, and the
same correction-in-place rule applies here as above.
Not built: § 7's body and § 8's hysteresis — and **"§ 7's body" is narrower than it sounds**,
which this line did not say until #104. The XPC message `restoreAllToAutomatic` has existed since
E2.1, is implemented through the helper, is tested, and is the one message exempt from the version
handshake gate. What is not built is the SMC write behind it (E3/E4). This line also named
`fanctl`'s call into it (#15) until that landed in #159, and the handler's own machine-wide restore,
issued on a plane that can write, landed in #104 (§ 7). All of it is tracked as epic E5,
and E5 blocks the write-path epics E3 and E4. No code that writes to the SMC merges before
the safety subsystem exists and is tested.

**Built does not mean writing, and since #163 it does mean running.** This paragraph said
*"the helper still serves `ReadOnlyFanAuthority`, which grants no lease at all"*, and it was
stale for one wave — the same failure the § 5 sentence above records, in the same block,
recorded again rather than quietly rewritten, because a status paragraph nobody re-reads is
how a coverage claim outlives its subject. What is true now: `AeolusHelperMain` builds
`HelperComposition` and serves `SupervisedFanAuthority`, so the lease table, both teardown
paths, § 3, § 5 and § 1's TTL loop are **running in the daemon**. What has not changed is
that nothing can write: every mechanism below writes through `FanControlPlane`, whose
production conformer answers `controlPathNotBuilt` until E3 and E4 exist, and it reports that
as `FanWriteCapability.notBuilt` — which `LeaseAuthority.acquireLease` reads first, so every
lease request on real hardware is refused before anything else is attempted. The refusal is
now a gate on the seam rather than a literal in the type serving clients. So § 3 is a
complete, tested mechanism that runs every second with nothing yet to protect —
deliberately, because E5 is what gates the epics that give it something.

**How to read the *Tested by:* lines.** A bare *Tested by:* is a claim that those tests
exist and pass today. Where a mechanism is not built, the line reads
*Tested by (pending #N):* and names the issue — or, where the blocker is a whole epic rather
than one issue, the epic — that will satisfy it. That wording was "the issue" until #104, and the
looser form is what lets a pending line name its **real** blocker: #104 delivers documentation and
makes no hardware test runnable, so a row pending on the write path now says E3/E4 and points at
the [hardware checklist](#hardware-checklist). The distinction is
load-bearing: a coverage claim naming a test that does not exist is worse than no line at
all, because it retires the question. #119 split every one of the eight sections against the
suite as it stands, so a bare line here is now a statement about tests that are in it.

**How the eight mechanisms compose is stated once, below.** There are two classes:
*constraints*, which bind every write at every level with no ordering, and *actors*, which are
ordered so that a higher one pre-empts a lower. The order lives in
`Sources/AeolusHelper/Safety/SafetyPrecedence.swift` and is written out in
[Precedence](#precedence), along with the keystone principle every ruling here rests on. The
sections below cross-reference it rather than restating it.

**Where this document and [ADR 0007](ADR/0007-safety-composition.md) disagreed, ADR 0007
won.** Design review before E5 found that the eight mechanisms below do not compose as
written. ADR 0007 re-decided § 4's wake semantics, § 6's crash path, and § 8's standing
relative to § 3. **§ 5's primary signal is #102's ruling, not the ADR's** — worth being
exact about, in a document whose whole subject this round is not stating things more
strongly than the source does. This document was amended to match in #119; the paragraphs
that changed say so, in place, rather than quietly reading as though they had always said
it. ADR 0007 is still `Proposed`, as are ADR 0006, ADR 0008 and
[ADR 0009](ADR/0009-precedence-at-the-write.md) — the middle one implemented and merged, the
last one implemented in full since #181 — so that field lags practice here rather than
signalling doubt.

---

## 1. Manual control is a lease

The central mechanism. Manual fan control is not a setting the user turns on; it is a
lease that has to be actively held.

- A client requests control with a time-to-live — 30 seconds by default.
- It renews on a heartbeat, every 10 seconds by default.
- If the lease expires for **any** reason — the client crashed, was `kill -9`'d or
  force-quit, the user logged out, a deadlock stalled the renewal — the helper restores every
  affected fan to automatic.
- **A lease proves the holder's process is renewing, not that its UI responds.** The app renews
  off the main actor (`LeaseDriver`), so a frozen window keeps the user's speed until the app is
  force-quit. That is deliberate: tying renewal to the main thread would let a busy, healthy UI
  lose control, the failure #229 closed. The bullet above listed "the GUI hung" until #479.

**The expiry bullet above ended "and clears the Apple Silicon force key" until #104, and it was
wrong.** An ordinary per-lease teardown restores only the fans that lease covered and, on a plane
that cannot write, leaves `Ftst` untouched — on one that can, a `.fan(n)` restore also clears the
key when it hands back the last fan the plane engaged (ADR 0014 D5), never while another depends on
it — another engaged fan, or an engagement still waiting for its yield under the current epoch:
`KeystoneRestoreAttempt.restoreOnce(fanAt:)` issues `restoreToAutomatic(.fan(index))` and never
`.everyFan`, and the type's own documentation gives the reason. `Ftst` is machine-wide rather than
per-fan (§ 4), so clearing it belongs to the machine-wide restore verb — and is withheld from a
per-lease teardown, which may be running alongside another client's still-live lease over a
different fan. The four machine-wide call sites in `Sources/` are all non-lease paths, and they are
§ 4's sleep handback (`Lifecycle/SystemPowerResponder.swift`), § 6's orderly exit
(`Lifecycle/SignalTeardown.swift`), § 6's startup-reconciliation fallback
(`Safety/StartupReconciliation.swift`) and § 7's panic verb (`SupervisedFanAuthority.swift`), which
issues it only on a plane that can write. § 6's exit issues `.everyFan` at its first keystone and
its own scope, `.forExit`, at its last, once the supervisors have stopped: `.forExit` writes what
`.everyFan` writes and seals the plane against every later forward write (ADR 0014's #410
ticket-and-seal amendment). The other three issue `.everyFan`. **That count and that list are
asserted, not merely stated** — `PanicPathScopeTripwireTests` scans the tree for both scopes, so a
fifth site cannot arrive while this sentence goes on saying there are four (#228). **Each is issued
behind a grant interlock, and one of the four has a gap.** § 7's panic verb and § 4's sleep handback
run inside `LeaseAuthority.sealingGrants(during:)`
([#350](https://github.com/blamechris/Aeolus/issues/350),
[#364](https://github.com/blamechris/Aeolus/issues/364)), open from before the sweep empties the
table until the machine-wide restore returns — for § 4 whether its sleep seal was set, declined
because its wake was already answered, or lifted by a wake the teardown outlived — and bring-up
reconciles before the listener is resumed, so none of the three can undo a lease. § 6's teardown
closes the control gate first, but the gate refuses a grant on arrival, not one already in flight;
such a grant can land, and an `apply` arriving after it is refused by the same gate. An `apply`
already in flight was § 6's residual (ADR 0014's A6 PR-3 amendment), closed by the #410
ticket-and-seal amendment: its first step is refused at its admission, and a command after the final
keystone by the exit's seal. `PanicPathScopeTripwireTests` holds the three runtime orderings, and
§ 7's and § 4's restores inside the seal, and `HelperCompositionTests` bring-up's.

**§ 7's panic path is among them, and on this build it still issues nothing.** This paragraph
listed it until the review of #104, while the shipped verb issued no machine-wide restore; the
review corrected that, and [ADR 0014](ADR/0014-apple-silicon-unlock.md) D5 then gave the verb
one (#104). `SupervisedFanAuthority.restoreAllToAutomatic` releases every lease and then, if and
only if the plane's `writeCapability` is `.built`, issues `restoreToAutomatic(.everyFan)` ahead of
its read-back (§ 7). Every build on `main` answers `.notBuilt`, so the consequence for a reader is
unchanged and still worth stating plainly: **on this build no path clears `Ftst` at all** — not a
lease teardown, which never asks; not the panic verb, which asks only a plane that can write; and
not the other three call sites, whose write throws. Every sentence in this document that has the
panic path clearing the force key describes the design and a build that can write, not this
binary. The correction is recorded here rather than made silently, for the reason the status block
above gives.

The heartbeat interval is a third of the TTL so that two consecutive missed beats are
tolerated. A single scheduling hiccup must not surrender control; a dead client must.

**That tolerance is a property of the client's *sending*, and the helper used to be able to
defeat it** ([#229](https://github.com/blamechris/Aeolus/issues/229)). After #90 six of the
seven XPC verbs shared one per-connection queue, `renewLease` among them, and the app was to render
the snapshot at 1 Hz (§ 3) on the same connection it would hold its lease on — so on a machine
whose reads cost more than a second the backlog grew monotonically, and once it was longer than
the TTL a beat sent exactly on schedule reached the lease table after the lease had gone. The
direction was fail-safe, and it was still a live, healthy client losing manual control for a
reason it could neither see nor avoid. `renewLease` and `releaseLease` are now dispatched on
arrival rather than queued, on the same argument that exempts § 7's panic path: a beat and a
handback are the messages whose whole value is promptness, and a queue in front of either is a
precondition neither may acquire. The queue itself is still unbounded, deliberately — bounding
it would answer some other message with a refusal a compliant client could not avoid either,
which is the defect moved rather than closed. `AeolusXPCProtocol`'s ordering section states
exactly which verbs are sequenced and what the remaining cost is.

**The app no longer reads and holds on one connection.** It holds its lease on a control
connection of its own, a second `HelperClient` separate from the read connection it renders
snapshots from (`AppComposition`, #153), so no `snapshot` is queued behind the app's own `apply`.
The app takes a lease when the user clicks a percentage in the main window's control for all fans
(#153's PR 6b), or puts a fan in Custom in its row (#154), and the helper refuses it until the
write plane exists. One lease covers every fan in Custom, so changing which fans are in Custom
releases the lease, which returns its fans to automatic control, and, while any fan is still in
Custom, asks again for those fans (`LeaseDriver`, "One fan at a time"). The helper-side fix above
is unchanged by this, and still covers a client that reads and holds on one connection.

**Every fan, or none, until run 1d** ([#670](https://github.com/blamechris/Aeolus/issues/670);
ADR 0014's minimal-run amendment, item 7 (a)). A fan left on automatic control beside one Aeolus
holds sits under the force key the engagement wrote, and whether Apple still manages it there is
ADR 0014's U7, which no read the helper takes can see. Until run 1d records U7 as observed holding,
the helper takes the maintainer's lease shape, and holds it on its own side (`CLAUDE.md` rule 7):

- `acquireLease` refuses a request that leaves out an enumerated fan, `leaseMustCoverEveryFan`, a
  reason of its own and a fact about the request, so no snapshot carries it. It is asked after the
  lapsed-lease sweep and before § 3's latch, the blindness proof and the bounds reads.
- An `apply` must set every fan its lease covers, or it is refused before anything is read.
- A refused `apply` undoes what it engaged, and level 6 ends the lease whole
  (`FanRestoreCause.applyRefused`), the lease core handing every fan back, **unless every fan it
  covers is still engaged, or none is on account.** A fan whose hand-back was refused is kept on
  account, but it is not held: a hand-back can throw after its mode write landed, as when
  `F<n>Md = 0` is accepted and `Ftst = 0` refused, so of two kept fans one may be manual and the
  other automatic under a key still set. A lease left with a kept fan therefore ends too, and no
  re-apply follows under it; re-adopting a kept fan is dormant until 1d (`docs/TESTING.md`). Only
  an undo that hands every fan back, or a refusal before any fan was engaged, leaves the lease
  standing with nothing held.

Every other path ends a lease whole already: its release, expiry and connection death, § 3's
revocation, § 5's terminal action, § 4, § 6 and § 7. Four of § 5's acts hand back one fan while
the lease is still listed, and each is bounded by an end of the whole lease:

- a held fan § 5 yields to a latched § 3, whose cycle revokes every lease;
- a fan whose own lease has lapsed, which the TTL sweep ends;
- the undo of § 5's own re-engagement, when that engagement fails after a write: Aeolus's own act,
  putting back the mode the system had chosen moments before under the same key. § 5 keeps the fan
  and retries; the re-assert budget, which a re-apply under the same lease cannot reset, bounds it,
  and the terminal action then ends the lease whole;
- the terminal action's own hand-back of the fan, followed at once by its revocation of the lease.

A fan the system takes back while another is held is the system's act, not a hand-back, and § 5's
terminal action ends that lease whole once its re-assert budget is spent. A restore the firmware
refuses still leaves its fan in the durable register beside fans that went back, as above: the
lease has ended, and that is the terminal state, not a lease kept. That includes a refused
`Ftst = 0`: the clear stays owed until the firmware accepts one, so every later per-fan restore
writes it again, and a fan whose clear is refused on every attempt is abandoned into the register
rather than reported handed back (#678). A machine-wide restore whose clear is refused leaves the
clear owed too, so a later per-fan restore does not confirm a fan handed back while the key is still
set (`PanicKeyClearOwedTests`). The app draws no per-fan control meanwhile; its control
for all fans is unchanged. *Tested by:* `EveryFanLeaseTests`, `LeaseApplierTests`' item 0,
`LeaseApplierWholeLeaseTests`, `ForceKeyClearRetryTests` and `WritePlaneContractTests`.

**"Persist across app quit" is not an exception.** It is a lease the helper renews on the
user's behalf, kept alive by the helper's own launchd job. The failure mode above is
prevented in that mode too — what keeps the fans under control is a live supervised
process, not a value written to disk.

**It is also not in the first release.** [ADR 0007](ADR/0007-safety-composition.md) refuses
self-renewing leases in E5 v1: persist-across-quit ships as a follow-on, once restart and
reconciliation (§ 6) are hardware-verified, because that pair *is* its entire safety story
and shipping it first would assert the guarantee rather than hold it. One consequence is
worth stating because the rest of this document leans on it — with no helper-renewed lease,
**the TTL backstops every mechanism here for as long as the helper is alive**, which is what
makes bounded tombstone eviction safe in #95's fix; enabling self-renewal has to revisit that
eviction in the same change. Two conditions sit outside the backstop, and both are covered
elsewhere rather than by the lease: helper death, where nothing is counting the TTL at all
and § 6's reconciliation is the only cover
([#103](https://github.com/blamechris/Aeolus/issues/103), E5.4 — § 6 states the split in full and
this section does not restate it), and possibly sleep, per § 4's clock caveat.

The launchd job named in the paragraph above now exists — `KeepAlive = { SuccessfulExit =
false }` and an explicit `RunAtLoad = true`, added in #165 alongside § 6's reconciliation and
never before it, which closes #86. What is still unverified is whether `SMAppService` accepts
either key in a daemon plist, and that needs the signing identity — row 16 of the
[hardware checklist](#hardware-checklist).

**A lease is also refused outright while the helper cannot currently prove it can see a critical
temperature.** That is the grant-time half of the no-telemetry-no-lease rule, and this section
never mentioned it until #104: `acquireLease` runs a sightedness check that is answered from § 3's
own most recent reading — **the usual case and not the guarantee**, exactly as § 3's own
paragraph below now says — and a failure to obtain one is refused
`.noThermalTelemetry` rather than granted and watched
([ADR 0010](ADR/0010-coalesced-supervisor-reads.md)). On a seam that can write, the snapshot states
it too, from the same proof ([#269](https://github.com/blamechris/Aeolus/issues/269)), over a fan
nothing else refuses or only § 2's bounds do — never over a reason that says the fan's own mode is
not yet established or will not come back, which `fanctl auto` reads as a fact about the fan.
The reading answering the check can also be a grant-path flight's, and after #280 it can be a
flight's *blindness* that displaced a § 3 sighting taken later: the cache prefers refusal on every
tie it can see, so the check is conservative rather than exact, and a grant can be refused on a
machine that is currently readable. § 3 having working telemetry is a
precondition of § 1 granting a lease at all — § 5 states the same rule from the divergence side,
where being unable to read is itself divergence.

**The handback is bounded, and a handback that fails is terminal** (#110). "Restores every
affected fan" above is what the helper *attempts*; what it guarantees is that it stops
attempting. A restorer makes `RestoreLimits.attemptBudget` attempts per fan — three, § 5's
number — and then returns, naming the fans whose mode write was refused every time. It may
not retry forever: `LeaseAuthority` awaits the restore from every teardown path, and since
#136 one of those is `ReclamationWatchdog.cycle()`, so a restorer parked in a retry loop
parks a safety supervisor's loop for the life of the process, for every fan.

The fan it gave up on then enters a **permanent terminal state**, and it is the only one in
this document:

- Manual control over it is refused with `.restoreToAutomaticFailed` — durable, and
  deliberately distinct from the transient `.releaseInProgress`, so a client can tell
  *retrying* from *gave up*. `CLAUDE.md` rule 6 is the whole of it: the helper asked for
  automatic, was refused, and stopped asking, so it does not know what mode the fan is in.
- **What watches it, decided in [#343](https://github.com/blamechris/Aeolus/issues/343).** Every
  path that reaches this state has already cleared § 5's registry — `HelperFanRestorer` tells § 5
  before it writes — so ADR 0009 D2's `.leaseLapsed`, which judges only fans still registered, never
  sees it. § 3 keeps it registered, because the restorer marks only fans the firmware accepted, so
  an emergency bridges it to maximum and restores it. Below the ceiling nothing retries it on its
  own: § 7's panic verb, § 4's sleep handback and SIGTERM's teardown each sweep this register
  through `releaseEveryLease()` and then issue the machine-wide restore — `.everyFan`, and for the
  teardown `.everyFan` and then the exit's `.forExit` — and the next process reconciles it (§ 6). A
  retry of its own was declined until a run on hardware shows what a refused keystone is — ADR 0009,
  amendment 2026-10-15. That every fan Aeolus engages is in § 3's registry — once its engagement
  returns, or at its undo — is ADR 0014's A6 contract, held by a source tripwire. The grant refusal
  and the snapshot are what tell the user.
- **A later restore the firmware accepts clears it, and nothing else does**
  ([#189](https://github.com/blamechris/Aeolus/issues/189)). The ledger was append-only for
  the life of the helper process until then, which made this the one state in this document
  with no route out short of a restart. The clearing signal is the restorer reporting it did
  *not* give the fan up, **and**, since [#291](https://github.com/blamechris/Aeolus/issues/291),
  a later read reporting the fan automatic — accepted is not automatic. § 3 holds its own
  registry to the same two signals since [#295](https://github.com/blamechris/Aeolus/issues/295),
  because that is the place where forgetting a still-manual fan is the unsafe direction: the
  restorer only marks an accepted fan owed a read-back, and § 3's own cycle forgets it. A
  restore that is refused again, and one that never returns, both leave the refusal standing.

  **The path that reaches it is § 7's, and it had to be built** — the line above said the panic
  restore would be the first caller to need the clear, and the panic restore could not reach
  such a fan at all. Every restore the lease core issued derived its fans from table entries,
  and `acquireLease` refuses every fan in this ledger, so no entry covering one could exist:
  the register sealed off the only route to its own exit. `LeaseAuthority.releaseEveryLease`
  therefore sweeps the register beside the table. It touches nothing foreign and nothing
  reconciliation recorded, and it cannot make the v1 message fail — see § 7.
- **§ 4's acknowledgement budget no longer produces it, and did until #209.** That is a
  correction to the paragraph above rather than a new bullet's worth of mechanism: a handback
  the budget stopped waiting for was recorded here, on the argument that a fan nobody answered
  for is a fan the handback failed on. A budget expiring is evidence about *time*, not about
  the firmware — nothing on that path observes a refused write — so a healthy machine that
  merely slept slowly removed a fan from manual control for the life of the process, with no
  user route out. It now records the **`.handbackUnconfirmed`** state described in § 4, which
  refuses a lease exactly as hard while it stands and is resolved by the outstanding restore's
  own completion. A restore that comes back *refused* after `RestoreLimits.attemptBudget` still
  lands here, through `LeaseAuthority.restore`'s existing union — so the terminal state keeps
  exactly one meaning: the firmware was asked and said no. Decision D33, recorded as ADR 0007,
  amendment 2026-09-06 (#209).
- **Lease teardown is not its only producer.** § 6's startup reconciliation reaches the same
  terminal state independently
  ([ADR 0011](ADR/0011-reconciliation-and-foreign-manual-control.md)): a fan found in manual at
  bring-up whose handback the firmware refuses is recorded in reconciliation's own
  `handbackRefused` set rather than in the lease core's `restoreAbandoned` (a private store of
  `LeaseAuthority.HandbackRegisters`), and reached before any client connected rather than after
  one disconnected. It is watched by nothing for the same
  reason — § 3 included, because reconciliation engaged nothing and there is no registry entry for
  the emergency bridge to find ([#201](https://github.com/blamechris/Aeolus/issues/201)).
  `Fan.ManualControlAvailability.Reason.restoreToAutomaticFailed` documents both producers on the
  case itself.

A helper restart is **still** the route out for the two cases the clear above does not reach —
a firmware that keeps refusing, and a restore that never returns — and § 6's reconciliation is
what makes it safe: the next
process reads `F<n>Md` before it serves anything and hands back whatever it finds in manual,
so the fan this refusal named is no longer one whose mode nothing has read. Built in #164,
and **still not a route out on today's build** — the restore it issues is refused with
`.controlPathNotBuilt` until E3/E4 ship a write path, so the fan is carried into the new
process as a second, independent `.restoreToAutomaticFailed`: reconciliation's own producer of
the terminal state above. That is a more accurate refusal, not a recovery. `docs/RECOVERY.md` is
the user-facing version.

**This paragraph named `.foreignManualControl` as that carried-over state until #104, and it named
the softer of two refusals.** `StartupReconciliation.refusalForGrant` answers
`.restoreToAutomaticFailed` from `handbackRefused` before the fresh-read branch that can produce
`.foreignManualControl` is reachable at all, and a test asserts that ordering.
`.foreignManualControl` is the *different* answer, and its case is narrow: a fan reconciliation
found **automatic** at bring-up that a fresh grant-time read then finds in manual — something else
took it after the pass ran. The distinction matters here rather than being a naming detail,
because the refusal actually carried over is the terminal state this section has just said
nothing watches. Nor does #189's clear reach it: that clears the lease core's `restoreAbandoned`,
in `LeaseAuthority.HandbackRegisters`, and reconciliation's `handbackRefused` is a separate set
in a separate type, which no lease teardown and no panic sweep writes to.

*Tested by:* unit tests on expiry arithmetic, including a wall clock moved in either
direction and a monotonic jump (`LeaseExpiryTests`); tests on the supervisor's *schedule* as
distinct from that arithmetic — no sleep outruns the shortest TTL the helper will grant, so a
lease taken while a pass is parked is still swept at its own deadline rather than at the
stale one the pass went to sleep on (`LeaseExpirySupervisorScheduleTests`, #151); tests
against a recording restorer double covering connection death, an invalidation that never
arrives at all, and a repeated one (`LeaseTeardownTests`); the bound above
(`HandbackBoundTests`); and, since #163, the whole lease core **through the composed daemon
graph** over the scripted SMC — `HelperRestorerTests` acquires and tears down a real lease
against the real `LeaseAuthority` and asserts on both safety registries, and
`SupervisedFanAuthorityTests` does the same reaching the core only through the type the
listener is handed, covering acquisition, renewal, release, connection death and § 7's panic
verb. **The line above these two used to read "Not against the scripted mock control plane
for the first three", and that is no longer true**; it is corrected here rather than deleted,
because it was accurate when written and the change is what #163 was for. What those suites
still cannot do is write to a fan: the composed plane can, the real one cannot, and § 4's and
§ 6's pending hardware lines below are where the remaining fidelity is owed. § 6's
**handler body** is covered end to end over the scripted plane by
`SignalTeardownTests`, which drives it through the composed graph with a real lease held —
including the delivery seam, so the handler the source was given really is the one that runs
the teardown. **Signal delivery itself is reviewed, not tested**, and the sentence here used
to elide that: installing the real `DispatchSourceSignal` applies `SIG_IGN` to the `swift
test` runner permanently and would then end it with a zero exit on the next `SIGTERM`, so the
three lines that ignore, resume and retain are asserted at the source instead. Their hardware
row is deferred to E3/E4 with the other one this section owes — proving a real firmware takes
the mode write.

`HandbackBoundTests` is split across two fidelities, and which property gets which is worth
naming rather than averaging. **Through the shipped `ScriptedControlPlane`** (bridged to the
attempt seam, and wrapped in `CeilingedRefusal` so a lost bound fails red instead of hanging):
that the call comes back at all after a firmware that refuses every mode write, that a
firmware which takes the write abandons nothing, and that a fan the restorer gave up on is
then refused durably through the lease core. **Against bespoke in-memory doubles**, because
the scripted plane's `WriteBehaviour` is a property of the stage and cannot express these:
that the budget is spent per fan (`PartiallyRefusingRestore` — one fan refused, its sibling
not), that a fan the firmware takes back on a later attempt is not abandoned
(`RefusesThenSucceeds`), and that a cancelled teardown still lands the write
(`CancellationSensitiveRestore` — a seam that fails only because the task was cancelled). The
durable refusal's ordering against a concurrent lease uses the in-memory double too.

*Tested by (pending E3/E4):* a manual hardware check that `kill -9` on the app returns the
fans to automatic — row 1 of the [hardware checklist](#hardware-checklist). It cannot run until a
write path exists to put them anywhere else, which is the ordering rule at the top of this
document, not an omission.

## 2. Hardware clamps

Every target speed is clamped to **`[max(F0Mn, 100), F0Mx]`**, using bounds read from the
firmware at runtime.

**No client target below the client floor, until run 2**
([#670](https://github.com/blamechris/Aeolus/issues/670); ADR 0014's minimal-run amendment, item 7
(b), as re-ruled on 2026-11-01). Level 6's writer clamps a client's target as every write is clamped,
and then raises one below the client floor, 65 % of the way from `F<n>Mn` to `F<n>Mx`, to the floor,
through the same clamp (`CommandableFan.clientTarget(for:)`): rule 4's mechanism, narrowing the range.
On `Mac16,5` the floor is 4,227.55 RPM. P1's load B recorded Apple's targets at 3,455 RPM on fan 0
and 3,731 on fan 1; the floor began at the midpoint, 3,563.5, which fan 1's demand exceeds, and was
raised to the smallest 5 % point that keeps the higher of the two under 90 % of the floor, abort 9's
margin for Apple's demand overtaking a hold. While § 3, § 4, § 6 and reconciliation have no hardware
row, that is what makes a hold that nothing ends fail loud rather than hot, **for the loads
recorded**: P1 was CPU-only, so a recorded load, GPU included, that drives either fan's target above
90 % of the floor revisits it ([#677](https://github.com/blamechris/Aeolus/issues/677)). The app's
50 % preset, 3,564 on `Mac16,5`, is below the floor and is held at it, and the snapshot reports the
target the helper holds, so the app and `fanctl` show the raised value; 75 %, 100 % and Auto are
unchanged. Safety actors' writes and the engaged turn's floor write are unchanged, and § 5 re-asserts
a stored target only under the bounds it was admitted under (§ 5). Run 2 lowers the floor on its own
record. *Tested by:* `GovernedFanWriterHoldTests`, `GovernedFanWriterTests`,
`ClientFloorTargetTests`, `ClientFloorCompositionTests`, `FanctlSetEveryFanTests` and
`AllFansClientFloorTests`.

- **The firmware's bounds win.** A configuration file may narrow the usable range; it may
  never widen it, and it is never trusted over what the hardware reports.
- **0 RPM is not reachable.** Not through a curve, not through a fixed setting, not
  through a malformed config, not through the CLI. Stopping a fan entirely is not
  something this software will do. That includes the instant of taking a fan: Apple's stopped
  state leaves `F<n>Tg` at 0, so the engagement step that reads back manual control also holds
  the target at or above this floor before it answers, raising it when it is below
  (`EngagementRules.engagedTarget(reading:of:)`; ADR 0014's P1′ amendment). On `main` the rule
  and the scripted plane apply it; on `e4/bring-up` the production plane's step applies it too,
  in the same turn (#465).

  **The residual, on `e4/bring-up`.** One state is still a stopped fan this software holds: raw
  `F<n>Md = 1` at a target of 0, at rest. It arises when the step that wrote the mode throws
  before its floor holds — the floor refused, unanswered or not held, the target unreadable, the
  mode's read-back lost, or the mode write unanswered and landed — and the undo that follows is
  refused too, or is answered `0x00` and not applied (firmware that accepts a mode write and
  leaves the fan manual, #291; unobserved); or when the helper ends between the mode write and the
  raise (ADR 0012's D, a crash or a SIGKILL), which no undo follows. It is bounded, not excluded:
  by level 6's re-apply, which re-adopts and commands the fan in one step, and by § 5 after it; by
  the lease's teardown and its three attempts; by § 3's bridge, since the driver registers the fan
  with § 3 before its undo; by § 4, § 6 and § 7; and by reconciliation at the next start. A helper
  that ends between the mode write and the raise has only the last of these: launchd restarts it
  after any exit but a clean one (`KeepAlive`, `SuccessfulExit = false`: configured, and unverified
  until rows 2 and 16, before run 2), and its reconciliation hands the fan back. In run 1, abort 7
  and the maintainer's `fanctl reset --all` back it up.
  The undo that is answered and not applied has the same bounds, except the
  re-apply and § 5, which never meet that fan because it is not kept: § 3 keeps the fan
  registered, owed a read-back, until it reads automatic. Under that route's own premise, every
  restore repeats the mode write the firmware ignored, so the lease's teardown, § 4, § 6, § 7,
  reconciliation, `fanctl reset --all` and `bootout` are further attempts, not independent bounds.
  Only § 3's owed read-back and its target-write bridge to the maximum, whose effect with `Ftst`
  cleared is unobserved, and a power cycle do not rest on it. Run 1 watches for it with aborts 7
  and 10. ADR 0014's b2 amendment, "Settled by P1′", lists the routes. (A fan kept the same way
  under load is not stopped: it holds Apple's last target.)

### Why the floor is not simply `F0Mn`

Clamping to `[F0Mn, F0Mx]` alone does **not** deliver the second rule, and this document
said it did until #101. Some firmware legitimately declares a minimum of zero, and a clamp whose
floor is that declaration then permits commanding a stop. The floor is
therefore `max(F0Mn, FanSafetyLimits.minimumManualRPM)`, with a compiled-in constant of
**100 RPM** that no configuration can lower.

**The inference offered for that until #212 was one this hardware does not support**, and it is
corrected here rather than quietly dropped, because the conclusion is unaffected and the reasoning
is what a future reader would reuse. This paragraph derived "firmware may declare a minimum of
zero" from [RECOVERY.md](RECOVERY.md)'s "a fan reading 0 RPM at idle is normal on many Macs".
Those are different facts, and `Mac16,5` decouples them: in a read-only capture of 10,570 ticks,
**2,904 read `F0Ac = F1Ac = 0.0` while `F0Mn`/`F1Mn` in the very same replies read 1350** — one
`(Mn, Mx)` tuple in the whole file (see [SMC-RESEARCH.md](SMC-RESEARCH.md)). A fan reading 0 says
nothing about what its firmware declares. The compiled floor stands on the independent evidence
that some firmware declares zero, which is what it was always for.

100 separates "a fan turning slowly" from "a fan stopped", and is far below every minimum
real hardware declares — `Mac16,5` declares 1350 — so on machines that declare a sane
minimum the constant is inert and `F0Mn` governs. Being non-zero is the load-bearing
property; the figure itself is a judgement.

**`FanSafetyLimits.minimumManualRPM` is a *target* floor and must never be reused as an
*observation* threshold** (#212). The distinction is stated structurally in the next subsection;
it is worth stating against this specific constant because a § 5-style divergence check or a UI
"is this fan stopped" heuristic would naturally reach for it. On the same read-only capture the
slowest speed this machine was ever observed *turning* at is **109.13 RPM** — 9.13 above the
constant, against exactly 0 for stopped — the first non-zero sample of a four-second spin-up from
rest. "Below 100 means stopped" would therefore misclassify a fan genuinely spinning up, and would
call a healthy fan at rest a fault. The constant is not re-tuned by that measurement and must not
be: it bounds what Aeolus may command, and the capture contains no write.

### Clamping governs targets, never observations

`F0Ac` was measured at **1343.07 against a declared `F0Mn` of 1350** on this project's
development machine. A reading below the declared minimum is a legitimate observation, not
a fault: it is reported exactly as read. Nothing in the read path compares a measured speed
against the declared bounds or nudges one toward the other, and no test may assume it does.

### Bounds are checked before they are trusted (#37)

Rule 4 assumes the decoded bounds are *real*. `F<n>Mn`/`F<n>Mx` are `flt` keys and a
byte-swapped `flt` is typically a denormal (≈ 0) or ~1e14, so **no single codec error may
silently become a clamp ceiling**. Before manual control is offered for a fan, its bounds
must pass a plausibility gate:

| Check | Why |
|---|---|
| Both bounds finite | `SMCValue.scalar()` applies no finiteness guard, so a NaN or infinity can reach the model on an otherwise-successful read |
| `F<n>Mn >= 0` | A negative speed is not a measurement of anything a fan can do |
| `F<n>Mn < F<n>Mx` | An inverted or single-point range has nothing to clamp into |
| `F<n>Mx >= 100` | A fan whose whole range sits below the floor has no speed honouring both the 0-RPM rule and the firmware maximum |
| `F<n>Mx <= 20,000` | Rejects the denormal and ~1e14 shapes of a byte-order fault, with wide margin over real hardware |

A fan that fails any of them is reported
`manualControlAvailability: .unavailable(.boundsImplausible)` — by the snapshot, and since
[#270](https://github.com/blamechris/Aeolus/issues/270) by the grant, which reads both bounds
afresh for every requested fan Aeolus is not already accountable for, after the foreign-control
read and before its straight-line region. That reason is distinct from "no helper" and from "no
such fan", and **no target write of any kind may be produced for it, ever**.
Inventing a maximum to write against would push a fabricated number through the exact path
rule 4 exists to guard; see [ADR 0007](ADR/0007-safety-composition.md). The only action such
a fan is subject to is the bounds-free mode verb, restore-to-automatic, which needs no
envelope. Automatic control is untouched throughout: the system keeps managing the fan as it
already was.

A declared minimum of zero is **not** a plausibility failure. Some firmware legitimately declares
one, and Aeolus must work on that machine rather than refuse it; the floor above handles it. **The
gloss here read "it is a machine whose fans stop when idle" until #104**, which is the inference
the correction 50 lines above retracts: a fan *reading* 0 says nothing about what its firmware
*declares*, and on the machine where 2,904 ticks read 0 the declared `F0Mn` was 1350 throughout.
The gate's behaviour is unchanged either way — only the reason given for it was wrong, and it was
the reason an implementer would reuse.

This is defence in depth, not a substitute for correct decoding — it catches a *class* of
error rather than a specific bug, which is what makes it worth keeping even once the codec
is trusted.

Clamping and the gate are applied in the helper, after values cross the privilege boundary, and
it is the **authorisation** half that is helper-exclusive. Client-side validation is a courtesy to
the user; the permit is the actual control. This sentence claimed both halves for the helper until
#104: the arithmetic is `FanControlEnvelope`, which lives in `FanKit` and is reachable from a
client, and nothing is lost by that — an envelope produces a *speed*, and only a permit produces a
*write*. The types enforce it in two halves, and the split matters — see
[ADR 0008](ADR/0008-write-authorisation.md):

- **The arithmetic**, in `FanKit`: only a fan whose bounds passed the gate yields a
  `FanControlEnvelope`, and an envelope is the only thing that can produce a *speed*.
- **The identity**, in the helper: only a `FanEnvelope` yields a permit, and a permit is the
  only thing that can produce a *write*. `FanControlEnvelope` carries no fan index and
  `FanKit` never touches firmware, so "these bounds belong to fan *n*" is a fact only a read
  establishes — and a permit binds the index and the bounds that came out of the *same*
  `FanEnvelope`, so the fan written to and the envelope clamped into cannot disagree. Both
  write verbs — engage and command — take a permit; restore-to-automatic takes none, and must
  never acquire one. That is the fan-bounds-local instance of the keystone principle stated in
  [Precedence](#precedence).

  What that does **not** deliver, stated here because the normative document is the wrong
  place to imply more than the code holds: a permit is not proof the bounds came from
  firmware. `FanEnvelope`'s initialiser is internal, so a fabricated one is possible inside
  the helper — a review red flag rather than a compiler error. See
  [ADR 0008](ADR/0008-write-authorisation.md), which names that hole and one other.

*Tested by:* `FanKit` unit tests including zero, negative, above-maximum, non-finite, and
the declared-minimum-of-zero case; a rejection test per gate check, using synthetic bounds
and no hardware; a test asserting an observation below the declared minimum passes through
unclamped; and, on the helper side, a permit refused for every implausible declaration,
granted for a legitimate zero minimum, and source tripwires asserting that both write verbs
take a permit and that the restore verb takes none. Since #270: a grant refused
`.boundsImplausible` for the one scripted firmware value the snapshot reads, ranked as the
snapshot ranks it beside foreign control, a mode that will not read, a handback register and
§ 7's seal (`GrantBoundsAgreementTests`); the gate's reads counted, and cancellation kept apart
(`GrantBoundsGateTests`); and a source tripwire asserting that the lease core names no permit.

## 3. Thermal emergency override

The helper samples critical sensors every cycle. Above a compiled-in ceiling — 95 °C CPU,
90 °C storage by default — it forces **every fan currently under manual control** to maximum,
hands each back to automatic, revokes **every live lease** — not only the ones covering a fan it
bridged — and reports, on the snapshot and in the log.
**Not a user notification**: a root daemon cannot post one, and this sentence said it did
until the mechanism was built. See "what the user is actually told" below.

**This paragraph described a per-fan, per-lease emergency until #104** — "the affected fan", "any
lease that covered it" — and the built mechanism is deliberately broader in the safe direction.
The "95 °C means the package" paragraph below is why there is no per-fan attribution to be had.
Every *lease* rather than one per bridged fan is a separate ruling with its own history: a client
can hold a live lease having engaged manual control under it on no fan at all, and selecting on
the bridged set left exactly that lease alive through an emergency. A reader building a client
must not expect to keep a lease through one.

**"95 °C CPU" means the package, not a core**, and the distinction is not pedantry: on the
one machine this project has measured, an all-core load put **27 of 45 per-core sensors above
this ceiling**, the hottest at 111 °C, while the package sat at 56 °C and the system's own
thermal management stayed relaxed at 2372 of 5777 RPM. Apple Silicon cores are designed to
run there. Compared against a core, this ceiling fires under any sustained multi-core work;
compared against the package, the same load leaves 39 °C of headroom, and the worst reading
in the whole session — 62 °C, during the heat soak after the load stopped — still leaves 33 °C.

The load was a synthetic twelve-way busy loop, held for 40 s. That is stated because it is
what was actually run: `docs/SMC-RESEARCH.md` carries the method, and an earlier draft of this
paragraph described it as a `swift build`, which no measurement in that session was taken
during. A number in a safety document has to be re-runnable by whoever doubts it.

**The rule this check enforces is that no lease is granted while the helper is blind.** A
grant asks whether § 3 can currently see the curated critical set, and a request that cannot be
answered is refused `.noThermalTelemetry` — never granted and watched. The paragraph below
described the coalescing that bounds the cost of asking without ever stating the rule being
enforced, until #104.

**A client retrying `acquireLease` cannot delay this cycle without bound.** While the
override is latched a retry is refused from the latch alone, before any sensor is read;
while it is not, every grant-time sightedness check within one cycle period is served from a
reading no more than that old, and concurrent checks share a single read — so at most one
grant-time read is ever outstanding. And this cycle has its own admission class, so it reaches
the SMC connection within one turn of asking — the turn already in flight — however many reads
are outstanding; so does each of its read-backs, bridges and restores. *"§ 3's own reading"* is
the usual case and not the guarantee: a cold cache reads for itself, and a grant-path read that
fails is remembered ahead of a later cycle sighting, which is ADR 0010's amendment of
2026-09-20. The bounds that matter to this paragraph — one outstanding grant-time read, and one
turn — hold in every case. The coalescing is
[ADR 0010](ADR/0010-coalesced-supervisor-reads.md); the admission class, which reopens that
ADR's D2 for this cycle alone, and the arithmetic that made it necessary, are
[ADR 0012](ADR/0012-a-round-trip-that-does-not-return-ends-the-helper.md)'s 2026-10-18
amendment. The one-turn bound rests on this cycle being the admission class's only user, one call
at a time, and the class is reached only by holding a view of it — never by a value a request
carries (the same ADR's #440 amendment). The class's value sets are pinned by the compiler, so no
other admission or priority can reach it under another name; its uses are counted file by file at
the source, which also holds that views are minted only in the composition and in this cycle's
handback, and that the lease core names no admission; every stored plane's admission is checked in
the composed graph, at rest and after a firing. The restores this cycle's revocation causes take the
class because this cycle holds the one restorer admitted there, its handback, and lends it to the
lease core for that call alone: in safe Swift the compiler stops the lease core keeping it, CI
compiles every refused shape but a key path on its own toolchain, and a restore's cause selects
nothing. What any other mechanism writes is checked at `.supervisor` by behaviour, on the paths
the suites drive: the lease core's teardowns after a firing, every call each makes, and level 6,
§ 5's re-assert, give-up and lapse hand-back, § 7's panic verb and § 6's machine-wide restore, each
at rest and after a firing; and the two closures that `bringUp()` installs, the signal teardown at
rest only and the power observer's sleep and wake both at rest and after a firing, where every
write and every envelope read is checked and this cycle's own reads in its lane are not told from
another's. A path none of them drives is held by the source scans alone,
which catch accidents and not deliberate evasions. And the premise is observed at run time, where
the scheduler reports a second request in the class while one is outstanding.

*Tested by:* `SMCReadSchedulerLaneTests` (a lane turn is granted next, behind only the turn in
flight, and leaves the overtake quota alone); `ThermalCycleLaneValueSetTests` (the admission and
priority value sets, pinned by exhaustive switches); `ThermalCycleLaneRoutingTests` (in the
composed graph only this cycle's reads, bridges and revocation's restores take the class; the
restorer puts every cause outside it, and after a firing every other teardown restores outside
it); `ThermalCycleLaneWriterTests` (every plane the composed graph stores is admitted at
`.supervisor` but this cycle's, at rest and after a firing); `ThermalCycleLaneTripwireTests`,
`ThermalCycleHandbackTripwireTests` and `ThermalCycleHandbackShapeTripwireTests` (who may name the
class, counted per file; where a view may be minted, and the names of this cycle's handback's type,
per file; that only this cycle lends to the lease core; that the lending signatures keep
`borrowing` and `~Copyable`; and that the borrower reaches nothing but the one requirement, through
no unsafe spelling — scans that catch accidents, not deliberate evasions);
`SupervisorWriterAdmissionTests` (§ 5's re-assert, give-up and lapse hand-back, level 6, § 7 and
§ 6's machine-wide restore, each with every call at `.supervisor`; and the signal teardown and the
power observer bring-up installs, each with every write and every envelope read at `.supervisor`);
`HelperRestorerTests` and `HandbackLendingBracketTests` (the lent route keeps § 5's and this
cycle's notices and the handback ledger's bracket);
`ThermalCycleLaneOverlapTests` and `ThermalCycleLaneCounterTests` (this cycle's firing episode and
its take-back — with a lease that raced the latch to revoke — never have two requests in the class,
two outstanding together are reported, and the count returns to zero however a request ends);
and
`WatchdogLimitsTests` (the bound D_cycle is derived from).

The sensors the comparison actually uses are curated in code, per machine, and
`docs/SMC-RESEARCH.md` carries the measurement that separates the two populations — along
with a third, load-invariant population that is not a temperature at all and would latch the
override permanently on an idle machine.

**The 90 °C storage ceiling has no verified sensor on that machine.** The constant exists;
the key it would be compared against has not been identified, so no storage key is in the
curated set today and the storage half of this section is not yet mechanised. Said here
rather than left to be discovered, because a ceiling with nothing behind it reads exactly
like a ceiling that is being enforced.

**These ceilings are tunable downward only.** A configuration asking to raise one is
rejected rather than honoured. A safety limit the user can defeat is not a safety limit,
and the reporting below exists so that the override is never silent — a user whose machine
suddenly gets loud deserves to know why.

A value that is not a temperature at all — NaN, an infinity — falls back to the compiled
ceiling rather than being honoured. `min(requested, ceiling)` alone returns NaN when handed
one, because every comparison with NaN is false, and a NaN ceiling *disables* the override
instead of tightening it: `temperature > ceiling` is then false at every temperature. That
is a configuration turning a safety mechanism off, which this document says cannot exist.

The same downward-only rule governs the ramp cap in § 8, which is client data carried
inside a settings payload, and it is applied helper-side after the payload crosses.

**User curves cannot override this**, and the mechanism is not a check sequenced around a curve.
This line read *"It is checked after curve evaluation, not before"* until #104, and it was wrong
twice over: it stated an ordering fact about a pipeline that does not exist — there is no curve
evaluator, as `FanKit.RampGovernor` says outright and as § 8's hysteresis entry on the not-built
list above implies — and it described a design an E3/E4 implementer could have gone on to build.
What was actually built is level-based pre-emption. § 3 is `SafetyActorLevel.thermalEmergency`,
which outranks the control loop, and it writes through `SafetyActorWriter`, a writer that reads no
curve and holds no ramp governor at all; the control loop's own writer is a different type that
does not declare the verbs § 3 calls. See [Precedence](#precedence).

*Tested by:* unit tests asserting that a request to raise a ceiling is rejected, and that a
NaN or an infinity falls back to the compiled ceiling rather than disabling the mechanism
(`ThermalCeilingTests`).

*Tested by:* `ThermalEmergencyTests` drives the scripted SMC to **exactly** the ceiling, to
the next representable value above it, into the hysteresis band, and to exactly the release
threshold — boundaries rather than "well above" and "well below" — and asserts that the
override engages, writes maximum in one step, restores, revokes the whole lease, and
refuses the next `acquireLease` while latched. `ThermalSupervisorTests` drives the same
mechanism through its own loop.

*Tested by:* `ThermalEmergencyStalenessTests` covers the same mechanism across a suspension
point, where the facts a cycle gathered stop being true before it acts on them: the latch is
never released against a temperature report older than the episode holding, the qualifying
key set that arms the degraded-view guard belongs to the episode that is holding rather than
one that has ended, a release clears the episode it was judged against and no other, and a
cycle that could not read at all still revokes whatever lease it finds. Its sibling,
`ThermalEmergencyRecordStalenessTests`, covers the mirror case since
[#280](https://github.com/blamechris/Aeolus/issues/280) — a cycle's own reading never displaces
anything recorded while that read was in flight, in either the blindness direction (a safety
defect) or the fresher-sighting direction (a staleness-bound defect).

The compare-and-clear is additionally asserted against the **source tree**, because under a
single supervisor no runtime scenario separates it from a bare release: the same suite checks
that nothing in `Sources/` clears the latch except the supervised cycle, and that the cycle
names the episode it judged when it does.

**Which fans it holds, and when it lets one go.** § 3's registry is every fan Aeolus took off
automatic control, each with the permit its maximum write needs. A fan leaves it when § 3 bridges
and restores it (firing, or taking back a late engagement) — unless it was engaged again while
that bridge awaited its writes, in which case the newer registration stands: the next latched cycle
takes it back if the episode still holds, and the next emergency bridges it otherwise
([#305](https://github.com/blamechris/Aeolus/issues/305)) — and, since
[#295](https://github.com/blamechris/Aeolus/issues/295), **not** when a lease teardown hands it
back.

**Until [#300](https://github.com/blamechris/Aeolus/issues/300), a fan § 3 restored itself was
forgotten whatever the restore did** — and nothing else remembered it: § 5 had deregistered it,
the restorer's mark found nothing to mark, and the lease core records only fans it had
abandoned. A restore the firmware accepts and discards therefore left a fan manual that no later
emergency would bridge. It now moves to a second register of its own, `restoredUnconfirmed`,
holding the same permit, and leaves it only when § 3's read-back (below) finds it automatic or
the fan is engaged again. **Only firing bridges that register** — never the take-back that runs
on every latched cycle — and firing happens once per episode, because the latch admits one
clear-to-engaged transition. So a fan that keeps reading manual is bridged at most once per
episode: ADR 0011 D2's standing fight is excluded by the latch, not by a counter. A read that
fails, or a machine blind between episodes, keeps the fan, so the next emergency still bridges
it. A handback the firmware *refused* keeps the fan registered, as it always did. A handback
the firmware *accepted* keeps it registered too, marked owed a read-back, because a write the
firmware accepted is not a fan in automatic (#291): the fan leaves only when § 3's own cycle reads
`F<n>Md` and finds it automatic. That read runs last in a cycle, and only on one that could see,
found the latch clear and did not fire; it is never taken on the restorer's path, because § 4's
sleep handback and SIGTERM's teardown await that path before the machine-wide keystone. A read
that finds the fan manual or cannot read it keeps the fan; a read that began before the fan was
engaged or handed back again cannot clear the newer state. A fan that keeps reading manual stays
registered indefinitely: `F<n>Md` names no owner, and keeping it costs one bridge per emergency,
while dropping it would leave a fan off automatic control that no emergency bridges. The same
read, in the same call, covers the fans in `restoredUnconfirmed`.

**What a client is told about a fan in either register**
([#303](https://github.com/blamechris/Aeolus/issues/303)). Such a fan reads manual under no
live lease, which is what foreign control looks like, and until #303 both the grant path and
the snapshot called it that — sending the user to quit a program that is not running. Observed
in manual, it is now refused `.restoreToAutomaticUnconfirmed`: Aeolus asked for automatic and no
read has confirmed it — for a lease handback the firmware accepted the write, and § 3 keeps its
own restore whether or not the firmware took it
([#308](https://github.com/blamechris/Aeolus/issues/308) is to tell the refused one apart). The refusal is unchanged; only its reason
is. One that reads automatic is granted. See ADR 0011's #303 amendment for why § 3's set
reclassifies the answer rather than joining the set of fans Aeolus is accountable for, which
would have granted the lease.

*Tested by:* `AcceptedHandbackCompositionTests` (an accepted-but-manual fan is still bridged by
the next emergency; an unreadable fan is kept; the restorer returns while § 3's read-back is
parked; a fan § 3's own restore left manual is bridged once per episode, not per latched cycle),
`ThermalEmergencyHandbackTests` (a stale read cannot clear a newer handback or a
re-engagement; no read on a blind, firing or latched cycle; marking never registers) and
`ThermalEmergencyRestoreTests` (a fan § 3's restore left manual, or that cannot be read, is
bridged by the next emergency; one read automatic is let go; a re-engaged fan is held once)
and `RestoreUnconfirmedAttributionTests` (a fan in either register that reads manual is
`.restoreToAutomaticUnconfirmed` on the snapshot and the grant path alike; where it is also an
abandoned handback, both say `.restoreToAutomaticFailed`; one that reads automatic is granted;
the set is never folded into the accountable one).

**What the user is actually told.** `isThermalEmergencyActive` on the snapshot, which the
app renders at the user's refresh interval, and a `.fault` line in the log. That is the whole of it: a root daemon
cannot post a user notification, so a `fanctl`-held lease with no app running gets no visual
signal at all — the machine getting loud is the physical one, and the next `fanctl`
invocation reports.

This section promised a notification in three places until #125 built the mechanism and an
adversarial review found the promise still standing two paragraphs above its own retraction.
Both have been corrected in place rather than deleted, because a safety document that
quietly stops claiming something is indistinguishable from one that never claimed it. The
as-built rewrite of this document is
[#104](https://github.com/blamechris/Aeolus/issues/104)'s.

*Tested by (pending E3/E4):* the hardware rows — a real fan actually reaching maximum, and
the override releasing on a real cool-down — which cannot run until E3 or E4 builds a write path.
Row 8 of the [hardware checklist](#hardware-checklist).

## 4. Sleep and wake supervision

The helper registers for system power notifications through `IORegisterForSystemPower` —
in the helper's own context, not the app's, because the app may not be running. Callbacks
are delivered with `IONotificationPortSetDispatchQueue` and **never** through a CFRunLoop
source: `AeolusHelper`'s `main()` ends in `dispatchMain()`, which parks the main thread
rather than running a run loop, so a run-loop source there is added to a loop nothing will
ever run. That failure is silent — registration succeeds, the daemon looks healthy, and no
notification ever arrives.

- Before sleep, in this order: **seal acquisition** so no new lease can be granted until the
  machine wakes, **release every lease**, **restore `.everyFan`** through the keystone verb
  (which also clears the Apple Silicon force key), and only **then** acknowledge the power
  change. The release and the restore run inside the machine-wide restore seal
  (`LeaseAuthority.sealingGrants(during:)`), so no grant succeeds while either is in flight,
  before the wake or after it ([#364](https://github.com/blamechris/Aeolus/issues/364)).
- After wake: **nothing** written. The helper does not re-assert, and does not reconcile
  either. It clears the sleep seal, which touches no fan, and leaves the machine-wide restore
  seal to any teardown still running.

**The seal is what closes the door the other three leave open.** Without it, a request
already parked on the helper's 34-key telemetry read when `.willSleep` arrived resumes after
the table has been emptied and every fan restored, finds no lease and no fan mid-handback,
and engages manual control on a machine that is about to stop running the helper — a fan
pinned across a sleep by the one path the ordering above does not cover. A client that asks
in the window is refused `ManualControlAvailability.Reason.systemSleeping` and told to ask
again after the wake, and the snapshot says so before it asks
([#269](https://github.com/blamechris/Aeolus/issues/269)): every fan nothing ranked above the seal
refuses — the build, § 6's answer for the fan, § 2's bounds for a fan Aeolus is not accountable
for, an abandoned or unconfirmed handback — reads `systemSleeping` while the seal stands, so
`fanctl auto` there exits 8 rather than 0. A leased fan's bounds are not among them: the grant's
bounds read exempts it, so it reads `systemSleeping` too. A helper that hears a sleep and never
hears the wake refuses manual control for the rest of its life, which is the fail-safe direction
and is deliberately not guarded against.

**An engagement already past its entitlement is the other door, and the plane closes it** (ADR
0014's #410 ticket-and-seal amendment). The grant seal stops a lease being taken in the window; it
cannot stop a step of an engagement whose lease was checked just before the release. So every
engagement takes its epoch from the plane before it asks the entitlement, and its first step is
admitted only if no restore has been requested since. The handback requests its restores after it
ends every lease, so a step admitted after them is refused inside its own turn, before it writes,
and one admitted before them is covered by the restore that follows it. A command that lands after
`.everyFan` writes a target to an automatic fan and moves no mode — reported harmless on Apple
Silicon, and untested on Intel (`CLAUDE.md` rule 11). So when the handback's restores take effect,
it leaves raw `F<n>Md = 0` and `Ftst = 0` behind it, as ADR 0014's restatement says, whatever was in
flight: a step is refused if it is admitted after the handback's restore request, and otherwise
covered by the restore that follows. Apple's controller may then stop the fan, which reads `3`:
that is still Apple's management, which the fold reads as automatic, and a restore never writes
`3` itself (ADR 0014's P1′ amendment). That was observed on `Mac16,5` under macOS 27.2 only, and is
untested elsewhere (`CLAUDE.md` rule 11). The ticket guarantees that no engagement in flight undoes a
restore that took effect; it does not make the firmware take one, and a refused restore still lets
the machine sleep. `MachineWideRestoreInFlightApplyTests` drives the first half, a step admitted
after the request, with an `apply` in flight on both unlock paths.

**Two seals, because they are two facts** (#364, [#347](https://github.com/blamechris/Aeolus/issues/347)).
`sleepSeal` is the episode's: the machine is going to sleep. It is set before the teardown and
cleared by a wake newer than every sleep that met it, so a stale wake cannot reopen a seal a newer
sleep set or found standing (#347). The machine-wide restore seal is the teardown's: a restore that
would undo a grant is in flight. The two coincide only when the teardown starts after the sleep
seal and ends before the wake, and neither is guaranteed — the seal is declined when its wake was
already answered, and a teardown whose restore outlasts the budget is still running after the
wake. So the teardown holds the second seal for its whole extent. A grant during a sealed
teardown is refused `systemSleeping`; one during a declined teardown, or one still running after
the wake, is refused `releaseInProgress`. The declined teardown still runs, because the later wake
proves the sleep is over and not what it left behind: it is the only act that ends a lease which
crossed the sleep, and the episode's only `.everyFan`. A teardown that never returns refuses every
grant until it returns or the helper is ended
([ADR 0012](ADR/0012-a-round-trip-that-does-not-return-ends-the-helper.md)), which is the safe
side. [handback-ledger.md](records/handback-ledger.md) § *"§ 4's handback runs inside it (#364)"*
has the argument.

**Release-before-sleep is the load-bearing half**; the continuous-clock TTL is the backstop,
for a sleep that arrives without a completed notification round trip. Whether
`ContinuousClock` advances across sleep is unverified on this machine and unverifiable
without sleeping it — if it does not, the backstop degrades to "the lease survives with its
remaining TTL", which bounds post-wake exposure rather than eliminating it, and makes
release-before-sleep matter more, not less. What that bound *is*, exactly: the lease's own
remaining TTL, so at most `AeolusXPCValidation.leaseTTLRange.upperBound` — 120 s — and 30 s
for a client taking `Lease.defaultTimeToLive`. Composition either way, as ADR 0007 requires:
nothing in the helper changes on the answer. The delta has not been measured: the one lid
close in #68 sampled no clock, and #210 asks for it alongside the critical sensors.

**The handback is bounded, and overrunning the bound is not a safety failure.** The
acknowledgement waits at most `SystemPowerLimits.acknowledgementBudget` — 5 s — after which
the helper allows the sleep anyway and logs at `.fault`.

**The budget is spent once per sleep cycle, and a lid close is not one cycle** (#209). This
document was shaped as though it were until then. Measured on `Mac16,5` from a `pmset` capture of
one 1 h 29 min lid-closed window: **one clamshell sleep plus six maintenance sleeps, seven wakes**,
a maintenance cycle roughly every 900 s while charging and a burst of much shorter ones once the
battery reached 100 % — cycles of 9 s, 45 s, 211 s and 255 s. So the whole handback above — seal,
release every lease, restore `.everyFan`, acknowledge — runs on the order of **four times an
hour**, not once per lid close. **That is exposure arithmetic, not the input the 5 s budget was
chosen against** — the constant's own rationale is a bound on the wait for a wedged `io_connect_t`
(#68), sized inside the kernel's ~30 s acknowledgement window, and it shipped before this capture
existed. What the cadence changes is how often the budget is *spent*: roughly four times an hour
rather than once per lid close, and the same multiplier applies to the refusal
`recordUnconfirmedHandbacks()` records — not one chance per lid close but on the order of
**thirty across an overnight**, in a window with nobody watching.

**That sentence said "the durable `.restoreToAutomaticFailed` refusal
`abandonOutstandingHandbacks()` records", and the arithmetic it supports is what retired the
claim** (#209, decision D33 — ADR 0007, amendment 2026-09-06). Thirty chances an unattended
night to lose a fan permanently, on a machine whose only fault is sleeping slowly, is not a
number a durable refusal survives being multiplied by. What the budget path multiplies now is
the **self-resolving** `.handbackUnconfirmed` state below: as hard a refusal while it stands,
cleared by the outstanding restore's own completion. Corrected in place — the exposure
arithmetic is unchanged and is the reason the state changed.

**That delivery count is now measured, and it is one.** The `pmset` log proves the *machine*
slept seven times; it never followed that IOKit delivered seven `.willSleep`/`.didWake` pairs, and
row 14's capture (2026-09-16, [SMC-RESEARCH.md](SMC-RESEARCH.md)) establishes that it delivers
**one pair per lid close** — to an unprivileged registered process and to the helper running as
root alike, with the six maintenance sleeps delivering nothing to either. The multiplier on
everything in this paragraph is therefore **1 per lid close, not roughly 4 per hour**, and the
budget is spent **once** in that cycle rather than twice: only `.willSleep` is acknowledged —
`deliver(.didWake) {}` acknowledges nothing, because IOKit does not ask a woken process for
permission to have woken. The capture shows the same thing from outside: `power-observer` recorded
an acknowledgement latency for the sleep message and `null` for both power-on messages.

**The arithmetic above was wrong by about 7×, in the direction that overstates the danger, and the
decision it drove is deliberately left standing.** Thirty chances an unattended night was an
inference from the machine's sleep cadence, not a measurement of delivery; the real figure is one
per lid close. `.handbackUnconfirmed` remains the better state on its own merits — a self-resolving
refusal is preferable to a durable one at *any* frequency — so the correction changes the premise
without changing the conclusion. Whether D33 still wants re-deciding on an accurate exposure figure
is a maintainer call, recorded here rather than quietly settled by the session that measured it.

**The case the acknowledgement budget exists for** — separated from the paragraphs above, which
#209 inserted between it and the sentence introducing the constant — is a wedged
`io_connect_t` (#68) where a synchronous IOKit write never returns at all: `FanRestoreAttempting`
records that no attempt budget can bound that, and `BoundedFanRestorer` deliberately makes
each attempt uncancellable. Holding the sleep open instead would buy nothing — the kernel
sleeps the machine on its own timeout regardless.

**This paragraph named the TTL as what covers the fan that did not come back, and that was
wrong.** It is corrected in place rather than quietly rewritten, for the same reason the
status block above records its own staleness. The bullet list is the order of events: the
handback drops every lease *before* it restores, so by the instant the budget can fire there
is no lease left to expire and § 1 has nothing to be the backstop of. What actually covers
the fan, in the order it can act:

- **The parked restore may still land.** Nothing cancels it; § 4 stops waiting, and
  `BoundedFanRestorer` keeps attempting inside a task that does not inherit cancellation.
- **Every fan a dropped lease covered is recorded as an *unconfirmed* handback before the
  sleep is acknowledged** (`LeaseAuthority.recordUnconfirmedHandbacks()`, decision D33 —
  ADR 0007, amendment 2026-09-06, #209). No client can take a lease over a fan the helper
  never saw return to automatic control: it is refused `.handbackUnconfirmed`, exactly as
  hard as the durable refusal, for as long as it stands.

  **This bullet said "every fan still outstanding", and that over-claimed** (#202 item 2,
  corrected in place). `recordUnconfirmedHandbacks()` reads `releasing`, which only
  `releaseEveryLease()`'s sweep populates — so what it records is *what the sweep covered*,
  not every fan on the machine.

  The sweep is **not** lease-scoped, and calling it that is the other way to be wrong here:
  its union is seeded from `restoreAbandoned` (#189's second source), so a sleep with no lease
  held still restores, and still records, any fan whose handback the firmware refused earlier.
  What it does not cover is a fan no sweep ever touched.

  What that leaves is the **keystone**, which is machine-wide, consumes no lease, and is the
  call that clears the Apple Silicon force key. A wedge in it is invisible to every register
  the lease core keeps, so it is **observed and reported rather than inferred**: the
  acknowledgement carries whether `restoreToAutomatic(.everyFan)` had returned, and the
  fault line says so either way. Before #202 that line described an empty set as *"the
  keystone restore is what is outstanding"* — true on a keystone-only wedge and false when
  every restore had simply come back, which are opposite facts about whether the force key
  was cleared.

  The completeness of the recorded set rests on one property, stated here because it is a
  property of a *call site* rather than of the register: `releaseEveryLease()` issues **one**
  `restore` over the whole union — every dropped lease's fans, plus `restoreAbandoned` — and
  `restore` marks that set before it suspends. Restoring per fan in a loop would leave every
  fan after the first wedged write neither restored nor recorded (#202 item 4). **This bullet said "an abandoned handback" and
  named decision D17, and the ordering claim it makes is unchanged — only the state recorded
  is** (corrected in place, for the reason the bullet below this one gives about its own
  staleness). How it ends, and the three endings are the whole of D33:
  - **The outstanding restore lands** — it is still running, nothing cancelled it — and that
    clears the refusal. This is the ending D17 could not express, and the one a healthy
    machine that merely slept slowly actually reaches.
  - **The outstanding restore comes back refused** after `RestoreLimits.attemptBudget`, and
    `LeaseAuthority.restore`'s existing union converts it to the durable
    `restoreToAutomaticFailed` of § 1. No new path records that; the firmware refusing is
    still the one thing that produces the terminal state.
  - **The restore never returns**, and the refusal stands for the life of the process. That is
    the fail-safe direction, and it is the honest report of a fan nothing can answer for.
- **The keystone restore is issued after the lease teardown, and needs no data from it** —
  see [Precedence](#precedence).

  **This bullet said "unconditionally", and in the one case this list exists for it is not**
  (#202, corrected in place — the same failure this section already records against the TTL
  bullet above, one bullet down). `handBackEveryFan(reportingTo:)` *awaits*
  `releaseEveryLease()` first, and on a wedged `io_connect_t` that never returns, so the
  keystone is never reached. `SleepCycleSurvivalTests` measured exactly this: on cycle 1 the
  teardown's per-fan restore parks and the machine-wide keystone is never issued.

  That is why the budget's fault line distinguishes **never issued** from **issued and still
  outstanding**. They are not shades of the same thing: an outstanding keystone leaves a
  parked call that may yet land and clear the Apple Silicon force key, while one that was
  never issued means nothing in that sleep episode ever will.
- **§ 3 still acts on it above the ceiling.** The thermal override's registry entry is
  deliberately retained across the handback, so such a fan coming back hot is taken to full
  scale. Above the ceiling only — that is an override, not a restore. Since #295 the same is
  true of a handback the firmware *accepted*: the entry stays until § 3 itself reads the fan
  automatic (see § 3, "Which fans it holds").
- **Startup reconciliation at the next helper start** (#164, landed in #199) is what returns it
  to automatic. **This bullet said it "is not built yet" until #104, and that was stale** — the
  same failure the status block above records against § 4 and § 5, corrected in place here for
  the same reason and not quietly rewritten. It is built and wired:
  `HelperComposition.bringUp()` runs the pass before any supervisor starts, and it reads
  `F<n>Md` for every enumerated fan. What it still cannot do is land a *write* —
  `SMCFanControlPlane` answers `FanWriteCapability.notBuilt` and the restore is refused with
  `.controlPathNotBuilt` — so on today's build the fan is refused durably rather than recovered.
  Once E3/E4 ship a write path, a helper restart is the automatic route out;
  [RECOVERY.md](RECOVERY.md) remains the user-facing procedure and is what covers today's
  build.

**The helper never silently re-asserts manual control on wake.** This section instructed the
opposite until #119 — "re-acquire, and re-run the Apple Silicon unlock sequence", called not
optional — and that is a *write* the helper would perform unbidden, racing firmware that
resets `Ftst` across the sleep cycle for control it had just given up. A client that still
wants the fans asks for them again, through the ordinary acquisition path: the same
authorisation check, the same bounds gate, the same clamps, and a fresh lease. Exactly where
the unlock re-runs is E4's to settle — `Ftst` is machine-wide rather than per-fan — and all
that matters here is that the helper does not re-run it unprompted. Whether a client
re-acquires automatically on wake
or waits for the user is a client-side product decision; either way it is not a helper-side
write. **The measured shape that decision has to meet** is now on record and is placed here rather
than decided ([#211](https://github.com/blamechris/Aeolus/issues/211)): seven wakes per lid close,
several under a minute, and the fans at a true 0 RPM at every one of them — Apple's own controller
stops them entirely, which is the coolest and quietest correct state for a sleeping machine and
one Aeolus could never command, since 0 RPM is unreachable by hard rule 3. A default that
re-acquires on every `.didWake` therefore spins both fans up from rest inside wake windows that
are sometimes eight seconds long, all night, in a bag. What the app does about that is the
maintainer's call and this document does not make it. That is what keeps "never claim control you do not have" a structural property rather
than a matter of re-assertion winning a race against the firmware. See
[ADR 0007](ADR/0007-safety-composition.md).

**The app ships three defaults that are the maintainer's to change, and none of them is the
maintainer's decision.** Each is #153's default, recorded here so it is not read as one. The app
takes a lease only on a click, and today's helper refuses every lease, so none of them acts on
today's build.

**Wake never re-acquires.** On `NSWorkspace.didWakeNotification` the app's lease driver sends its
next renewal at once, so a lease that did not survive the sleep is reported as lost then, and it
asks for nothing (`LeaseDriver.systemDidWake()`, wired by `AppComposition`). Changing this is a
change to the driver and a safety review, not a flag: `LeaseLoss` carries no target to ask for
again.

**Fast user switching releases.** When this user's session resigns active
(`NSWorkspace.sessionDidResignActiveNotification`) the app releases its lease, and switching back
asks for nothing. Giving the fans back is always safe. The alternative, holding the lease across the
switch, would leave the user at the console refused with `leaseHeldByAnotherClient`.

**Closing the last main window releases.** That is #155's text. The menu bar item keeps running, so
"set 75 %, close the window" puts the fans back on automatic; the Settings window and the menu bar
panel never release. Whether the lease should instead live as long as the menu bar item is the
maintainer's open question on #153.

**One effect of those defaults is the maintainer's to weigh as well: an idle sleep ends a held
lease.** While it holds a lease the app keeps an App Nap activity with
`.userInitiatedAllowingIdleSystemSleep` (`LeaseProcessAssertions`), which still allows idle sleep.
A Mac left idle with its lid open sleeps, the helper hands the fans back across the sleep as this
section describes, and wake does not ask for them again. Keeping the Mac awake while a lease is held
would take a different option, and that is the maintainer's decision.

The stale-connection question — whether `io_connect_t` survives sleep/wake at all — is
**answered for a read-only handle on `Mac16,5`**: #68 asked which of three outcomes happens, and
the first one did. The handle survived and reads resumed on it at all seven wakes of one lid
close, with no error and no hang (see [SMC-RESEARCH.md](SMC-RESEARCH.md)). It stays open for the
helper's own handle, which is a genuinely different question rather than the same one at lower
confidence: that handle carries write authority, the capture involved no
`IORegisterForSystemPower` notification round trip, and #198's reconnect-and-health path was never
exercised by it. Nothing in the observation licenses weakening that path.
Reconnect-or-release is the answer either way: a helper that cannot read after
wake is the blindness case in § 5.

*Tested by:* `MachineWideRestoreInFlightApplyTests`, which runs the handback inside an `apply`'s
engagement and holds that nothing is written after its restore, and that a sleep and a wake leave
the plane able to engage; and `SystemPowerTests`, which drives `.willSleep` and `.didWake` through
the composed helper against a scripted `SystemPowerObserving` — asserting the restore is on the
wire **before** the acknowledgement (observed from inside the acknowledgement, because
afterwards the two orders are indistinguishable), **no firmware call at all** on wake, that
the budget releases the system when the handback does not return, and that neither event
stops a supervisor. Six further properties, each with a mutation named against it: on a
wedged connection the lease table is empty at the acknowledgement (so the keystone cannot
precede the teardown); the outstanding fan is refused `handbackUnconfirmed` afterwards, both
inside the sleep window and after the wake, and a fan whose restore was never issued is not;
that refusal is cleared by the parked restore landing, and is converted to the durable
`restoreToAutomaticFailed` by the parked restore coming back refused; a refused restore still
lets the machine sleep and says at `.fault` that it did not land; a lease request arriving
inside the sleep window is refused `systemSleeping` until the wake clears it; and **three
`.willSleep`/`.didWake` cycles through one helper** each seal, reopen and acknowledge exactly
once — the cycle count is asserted outside the loop, so a loop that runs once is red.

**`SleepOrderingTests`** (#202) covers the three edges this section's own claims rested on and
nothing pinned. That the seal is paired with *its own* episode: a `.willSleep` whose body is
starved until after its wake does not close the table, a wake older than the seal standing
does not reopen it, and — the sequence that matters most — `.didWake`, `.willSleep`,
`.didWake`, `.willSleep` still seals on the second ordinary sleep, so one unpaired wake cannot
disable the seal for the life of the process. Since #347 it holds two more sequences: a wake
older than a sleep that *met* the standing seal, rather than set it, does not reopen it; and a
starved older sleep that runs after a newer one sealed does not lower the seal below a stale
wake, which pins the larger generation rather than plain assignment. That the keystone is
**observed** in each of its
four states rather than inferred from an empty register: never issued, issued and outstanding,
landed, refused. And that a wedge on the first fan still records every fan the sweep covered,
on a two-fan machine, which is the smallest that can tell "every fan" from "the first fan".

That last line also claimed those three cycles left "nothing accumulated in either register",
and **the claim was vacuous**: on a healthy sleep the budget never expires, so
`recordUnconfirmedHandbacks()` is never called and both registers are empty for a reason that
has nothing to do with correctness. Measured, not inferred — with that method reduced to
`return []`, and again with it unioning the durable register as decision D17 did, the test
stayed green. It is a claim about the seal, the acknowledgement count and the cycle count, and
those it holds; it is not a claim about either register, and it is recorded here as a
correction rather than deleted, because a *Tested by:* line that retires a question is the
failure mode this section's own reading note warns about.

**`SleepGrantSealTests`** (#364) holds the machine-wide restore seal across the whole teardown on
the three routes the sleep seal does not cover: a grant during a declined seal's teardown, with the
keystone or the sweep parked, is refused `releaseInProgress` and the snapshot says the same; a
keystone parked across its wake refuses a grant `systemSleeping` before the wake and
`releaseInProgress` after it; and a sweep parked across its wake refuses a grant over a fan it
does not cover, with the keystone issued only once the sweep returns. Every one grants once the
teardown returns. **`SleepSealAvailabilityTests`** (#269) holds the snapshot to the grant while the
seal stands: a fan nothing else refuses, a fan mid-handback, a free fan beside another client's
lease and a leased fan with implausible bounds read `systemSleeping` on both sides; a handback
register, a fan held elsewhere and one whose mode will not read keep their own reason above the
seal; and a seam that cannot write reads the build. **`BlindAvailabilityTests`** holds § 3's
blindness the same way: stated over a fan nothing else refuses and over implausible bounds, and
never over a fan's own pending or durable reason — one scenario for each reason the ladder can
state there (`aFansOwnReasonOutranksBlindness`, `aHandbackOutranksBlindness`). It holds the check
asked once per snapshot, cold or warm, in `aSnapshotAsksTheCacheOnce`; of the grant's own cache,
in `theSnapshotAndTheGrantShareOneSighting`; never on a seam that cannot write; and never logged
per snapshot.

The register half is **`SleepCycleAccumulationTests`** (#209) and its sibling
**`SleepCycleSurvivalTests`**, which split decision D33's endings between them. The first
sleeps three times with **the budget expiring on every one**, asserting per cycle what the
expiry recorded, that the recorded fan is refused `handbackUnconfirmed` while a fan that was
never leased is refused `systemSleeping`, that the outstanding restore landing clears it, and
that **both** acts of the handback ran every cycle — the lease teardown's per-fan restore *and*
the machine-wide keystone, read off the firmware, because the keystone writes no register and a
keystone issued once per helper is otherwise invisible. The second never releases its wedge, so
the register written on the first cycle is the one read after the second wake: the instant the
issue is actually about, with the seal lifted and the refusal belonging to the fan. **Each
suite's register, refusal, keystone and cycle-count claims carry a mutation** — recorded in the
suites themselves — and **three** of those mutations are caught by nothing else in the
repository: the unconfirmed register written once per helper and the keystone issued once per
responder, both red only in the first suite, and a *second* budget expiry promoted to the durable
register, red only in the second. The narrower wording is a correction: the sentence here read
*"every claim in both"*, and the end-state assertions on `fansMidHandback` and on the three
supervisors still running carry no mutation of their own, so that was the kind of coverage claim
this section's own reading note says is worse than no line. What is **not** covered multi-cycle is
D33's third ending: a durable
`restoreToAutomaticFailed` earned on cycle 1 is never carried into a cycle 2, deliberately,
because what it should do across a wake is #209's still-open criterion 3.

`HelperCompositionTests` asserts that the shipped `production(log:)` graph is the one that
carries an `IOKitSystemPowerObserver`.

*Not tested by anything automated, and cannot be:* `IOKitSystemPowerObserver` itself. No test
can register with a real power management root and then sleep the machine. The hardware rows
are what prove it — closing the lid returns the fans to automatic, reopening leaves them there
until a client asks again, the `ContinuousClock` delta across a real sleep (#210), and whether
the helper's own `io_connect_t` survives — #68 answered that for a read-only handle in a CLI
process, not for the helper's. Rows 11 to 14 of the
[hardware checklist](#hardware-checklist) carry all four, with the two that are runnable read-only
today marked as such.

## 5. Reclamation watchdog

**The primary signal is the target we wrote against the target the SMC reads back** —
`F<n>Tg` no longer holding what was put there, or the mode key no longer reading manual. A
persistent divergence means the system has taken the fans back despite our request.

**Actual RPM against target is a secondary signal, it is only read behind a dwell time, and
it reports without acting.** This section named it the primary one until #119. As a primary
signal it specifies the exact defect the watchdog exists to avoid: `F<n>Ac` legitimately lags
`F<n>Tg`, so an actual-versus-target watchdog reads every ramp as a reclamation, including
the full-scale ramp § 3 performs during a thermal emergency, which is the one
moment it must not fire. A watchdog that reads another safety mechanism's work as an attack
on it is worse than no watchdog.

**"Reports without acting" was added after an adversarial review**, and it is a correction to
this document as much as to the code. The secondary signal is only ever *reached* when the
primary has converged — the mode reads manual and `F<n>Tg` reads back exactly what was
written — so by construction it fires only on fans the firmware is faithfully holding for us.
A fan that cannot reach a target the firmware **is** holding has not been reclaimed: it is
obstructed, or failing, or declaring a maximum it cannot achieve. Re-asserting rewrites a
number that is already correct, restoring hands the fan to Apple's thermal management against
the same obstruction, and reporting it as reclaimed is a false statement about who holds it.
So the secondary signal tells the user and changes nothing else. The cycle it fires on still
clears a reclamation mark an earlier cycle left, because that cycle's primary converged and the
mark follows the primary signal; it does not refill the re-assert budget, which only a cycle
converged on both signals does ([#366](https://github.com/blamechris/Aeolus/issues/366)). The
budget bounds a contest with the system, and the mark says who holds the fan. Only the primary
signal reaches the re-assert and the fallback below.

**A fan at rest reads exactly 0, and that is the shortfall case hardware has actually
demonstrated** (#212). On the read-only lid close recorded in [SMC-RESEARCH.md](SMC-RESEARCH.md),
`F0Ac` and `F1Ac` read a true 0 for the whole of every dark wake but the first — where they read 0
for 17 s of a 44 s wake and then spun up — and for **38 s after the user reopened the lid**,
followed by a ~4 s spin-up. Any commanded target is a 100 % shortfall against
0, so the secondary signal's dwell — five cycles, five seconds — is crossed long before the fan is
turning, and once it is turning the false window is bounded at about four more seconds. The line
this produces must therefore say the fan **has not reached** its target, never that it *cannot*:
"cannot" is a hardware diagnosis — obstruction, a failing bearing, an unreachable declared
maximum — and a fan that simply had not started yet is none of those. **No constant is re-tuned by
this**, `ReclamationLimits.actualDwellCycles` included; the observation is of Apple's own
controller with no write issued anywhere in it, so it is not a step response and may not be quoted
as one.

**#119's demotion now has hardware behind it, from a different direction.** Under the
pre-#119 design, where actual-versus-target was the primary signal and reached the terminal
action, the first commanded cycle after each of the seven wakes in one lid close would have read 0
against a commanded 1350-plus, confirmed reclamation, revoked every lease and restored to
automatic — **seven times per lid close, nightly**, each with a fault line blaming the operating
system for a reclamation that never happened. That is not a lag at all; it is a fan that is not
turning, which is exactly the class of false positive the demotion exists to prevent, and it is
near-impossible to reproduce at a desk with the lid open.

The other evidence for the lag is thinner than the ruling needs, and that is an argument *for* the
ruling rather than against it. [SMC-RESEARCH.md](SMC-RESEARCH.md) records `F0Tg` and `F0Ac`
climbing together under a slow warm-up — 1350 → 2195 against 1343 → 2166, about 1% apart —
which shows the two are coupled, not that a commanded step is followed gradually. No write
has ever been performed on this machine, so no step response has been observed at all. A
primary signal that depends on fan dynamics would be resting on that; written-target versus
read-back target does not depend on them, which is the point.

**Being unable to read is divergence too.** Nothing here covers "the helper cannot see" — a
stale `io_connect_t` after wake (#68), a persistent read failure, an empty critical-sensor
set — and each of them blinds this section and § 3 while a lease keeps the fans pinned. **The
`io_connect_t` example is now half answered and is kept rather than deleted**: #68 asked which of
three outcomes a sleep produces, and on `Mac16,5` the first one did — the read handle survived and
reads resumed on it at all seven wakes of the lid close recorded in
[SMC-RESEARCH.md](SMC-RESEARCH.md). The helper's own handle is a different question, and the
[hardware checklist](#hardware-checklist) carries it. The blindness class is not retired by that:
the same capture demonstrated a live false-positive of this section's *secondary* signal, a fan at
rest reading exactly 0 against any commanded target after a wake.
Persistent read failure is therefore treated as divergence: attempt a reconnect, then
restore automatic and report. § 3 having working telemetry is a precondition of § 1 granting
a lease at all.

**A read that never gets its turn is the quietest form of it**
([#135](https://github.com/blamechris/Aeolus/issues/135)). The scheduler's gate is not
cancellable — a queued turn is resumed by the scheduler and by nothing else — so a turn taken and not given back parks every later read in the process for
good. Nothing throws, nothing is logged, and nothing completes to be counted, so the reconnect
above never fires. The liveness watchdog ([§ 6](#6-restore-on-everything), ADR 0012) watches for
it: a read parked at the gate for longer than **G = 2·D = 10 s**, with no stamped round trip
older than one tick to explain the wait, logs one `.fault` naming the priority, the age and the
queue depth, once per waiter. **After that fault the helper does nothing more**: it resumes and
drops nothing and ends nothing, because the gate stays non-cancellable and there is no wait to
abandon. What ends a helper whose gate never turns is § 6's cycle trigger — § 3 reads through the
same gate and starves behind a leaked turn, and 15 s without a completed cycle ends the process.
The fault is how the log says why, **when there is a waiter to say it**: if § 3's own read holds
the leaked turn and nothing else is waiting (an idle helper, no client polling or asking for a
lease), nothing parks, there is no fault, and D_cycle alone acts. Once the supervisors are
stopped (the orderly teardown) the cycle trigger is not armed, and the fault says that nothing
will end the helper for it. G is derived for the supervisor priority; a snapshot waiter behind
enough concurrent snapshot clients can outlast it with nothing leaked. *Tested by:* `GateFaultTests.swift`,
`GateWaitMonitorTests.swift` and `SchedulerObserversTests.swift`.

When divergence is confirmed the helper either re-asserts control or falls back to automatic
— and either way **tells the user**. It never continues reporting a target speed the
hardware is ignoring.

**What the fallback leaves behind is a fact, not a refusal**
([#355](https://github.com/blamechris/Aeolus/issues/355)). The terminal action hands the fan
back, revokes the lease it was holding the fan for (#353), and keeps a ledger entry saying why
(#346): the system took the fan, or the helper could not read it. The snapshot reports the first
as `FanState.isReclaimedBySystem`; the second is in the fault log and in the lease's ending.
Neither is a manual-control availability. The grant path never reads the ledger, and only an
engagement or a release clears it, so a refusal keyed on it would stand for the life of the
process — the only events that end it need the lease it refuses. On a build that can write, a
client may ask for the fan again: the grant reads it fresh, the unlock runs with a fresh yield
budget, and a landed engagement clears the mark and gives this section a fresh re-assert budget.
The contest with the system is bounded per request, because no Aeolus client re-acquires on its
own (ADR 0013 D1). The flag is history, and can go stale if another program takes the fan later;
the availability beside it is current. A hardware run showing the system repeatedly reclaiming
re-engaged fans reopens this ([ADR 0014](ADR/0014-apple-silicon-unlock.md)'s 2026-10-15
amendment).

**One window is graced, and only one.** A fan is registered as under manual control at the
moment the `F<n>Md` write lands, which is before anything has been commanded on it. In that
window the primary signal's target comparison cannot be made at all, and the two answers that
*are* reachable — the mode still reading automatic, or `F<n>Tg` not reading — are exactly
what the lag between a mode write and a read reflecting it looks like. Confirming divergence
there costs the client its lease milliseconds after it was granted one, with
a fault line blaming the operating system for it. So divergence on a fan with **nothing
commanded** is tolerated for `blindCyclesBeforeDivergence` cycles — three, so three seconds —
before it reaches the fallback above; for those cycles the user is told nothing beyond a
single notice-level line, and the paragraph above is true only from the cycle the grace ends
on. The first commanded target ends the grace outright, and a commanded fan is judged as
strictly as ever. The budget belongs to **one registration and is spent rather than reset**:
a converged cycle in the middle of it does not refill it, and neither does registering the
same fan again, so a fan whose firmware never agrees it is Aeolus's still ends up on
automatic control with the user told.

**The re-assert branch exists only below § 3's ceiling**, with a bounded attempt budget,
after which it falls back and reports. Reclamation during a thermal emergency means a more
competent authority — one that can also throttle the SoC, which Aeolus never can — reached
the same destination first. Aeolus does not fight the system for the fans while any
temperature is above ceiling.

**A re-assert under bounds that moved writes nothing.** The re-assert reads a fresh envelope, and
since PR #676 compares its `F<n>Mn` and `F<n>Mx`, by exact value, with the bounds of the permit the
fan's target was admitted under. When they differ it writes neither the mode nor the target, logs at
`.fault`, and gives the fan up as it does when no envelope can be read: the fan handed back and its
lease ended. Re-clamping the stored target into the new bounds, or raising it to their client floor
(§ 2), would write a target the lease was never given. Bounds have never been seen to move on this
machine; a move is a read to fix (ADR 0014's minimal-run amendment, item 7's re-ruling). *Tested by:*
`ReclamationBoundsChangeTests`.

**That rule is asked before the write path, and again after the writes land — with one
supervisor SMC turn still inside that window** —
[ADR 0009](ADR/0009-precedence-at-the-write.md). The level ordering being asked for is
[Precedence](#precedence)'s, stated there canonically. The re-assert is the first ordinary safety
write in this project that moves a fan **away** from the safe state, so the question of when
precedence is read stopped being academic with it. An answer obtained once per sweep and
spent several SMC turns later authorised a write § 3 had already forbidden, and the failure
was permanent: a re-pinned fan reads as converged on both of this section's own signals
forever, so nothing revisits it.

The window is narrowed rather than shut, and the bolded sentence above is worded to say so
rather than to reassure. ADR 0009 prescribes a second precedence read after the envelope read
and before manual control is re-engaged; since
[#181](https://github.com/blamechris/Aeolus/issues/181) it is ADR 0014's `EngagementDriver`
that asks it — before every step of the mode write, and before the command of a fan still in
manual — so § 3 latching during the envelope read refuses the re-assert before it writes. What
covers a latch after that is the check *after* the writes, which restores the fan in the safe
direction — acting and then checking, because the check cannot be made atomic with the act
across two actors. The undo is itself a restore and can be refused; what covers that is the
driver registering the fan with § 3 before its after-check, so a fan whose undo was refused
stays in the registry § 3's next latched cycle bridges, until a read confirms it automatic. The
driver then throws `EngagementUndoRefused`, carrying the step's own refusal, and § 5 routes that
cause exactly as it routed the unwrapped error (ADR 0014's #410 refused-hand-back amendment).
ADR 0009's "As built, and what did not land" section is the audit of which parts of that ruling
are in the tree.

**A write away from the safe state requires the lease the fan was registered under to be live,
checked at every examination.** ADR 0009's second ruling, built in
[#342](https://github.com/blamechris/Aeolus/pull/342) and scoped to identity by
[#357](https://github.com/blamechris/Aeolus/issues/357) and
[#353](https://github.com/blamechris/Aeolus/issues/353). This section's registry of held fans is
a hint, and the lease table is the authority. Every registration names the lease it was made
under, the one `apply` authorised. Every examination reads the fan, then asks the lease core
whether *that* lease is still live and still covers the fan, and only then believes the reading.
Coverage alone is not the question: once a lease ends, another client can be granted the same fan
within one cycle, and a coverage question answered by the newer lease let § 5 re-assert the old
lease's target under it, or give the fan up and revoke the newer lease blaming the operating
system. A held fan whose own lease is no longer live is `.leaseLapsed`: restored and forgotten
whatever covers the fan now, and never reported as a system reclamation. That restore can
supersede an engagement the newer lease has in progress (ADR 0014 D4); that `apply` is refused,
which is the safe direction. Level 6's `apply` registers fans with § 5, and on a `.notBuilt` build,
which grants no lease, nothing does, so the check is dormant there.

**Every act § 5 takes is taken for that lease and no other.** After every suspension § 5 re-fetches
the fan's record and stops if it is gone *or belongs to another lease*. A record under a newer lease
means that lease's engagement holds the fan and its own record is watching it, so § 5 neither
restores, forgets nor commands it. The re-assert's two re-fetches before its command write ask one
thing more ([#381](https://github.com/blamechris/Aeolus/issues/381)): whether the fan has been
registered again under its own lease since the examination began, which stamps the record before its
read. If it has, that engagement commands the fan itself, after the reading the re-assert was
decided on, so § 5 writes nothing more for that examination and says so; the attempt stays spent,
and the mark is left to the episode. While one engagement of a fan runs at a time, a first step
refused because that engagement had already taken the fan off automatic control writes nothing, and
is the same stand-down, not a failed write. If it has not, § 5 commands the record's target as it
stands after its last suspension before the write,
never the one it judged, and records its write only over that target, so a report that arrived
during the write is kept. The terminal action ends only the lease it was holding the fan for:
revoked if it is live, ended as expired if it has lapsed and is still unswept — inside the call, so
its release notice cannot erase the mark the terminal action keeps — and not touched if it has
already ended; the fan is handed back in every case. A sweep or a
teardown that removes the lease after the hand-back and before the revocation is outwaited: the
revocation answers only once that teardown's handback of the fan has returned, so its notice finds
the mark kept ([#368](https://github.com/blamechris/Aeolus/issues/368)). A registration under a
lease that is no longer live is refused, as is one whose fan was released or registered while it
asked. A registration under the lease the fan is held under has three answers, by when it lands
([#366](https://github.com/blamechris/Aeolus/issues/366)):

| When it lands | What happens to it |
|---|---|
| Before the cycle that judges the fan diverged | Accepted, and it clears the mark |
| From that judgement to the terminal action's entry | Accepted, and it clears nothing: the episode decides the mark |
| From the entry on, while the terminal action runs and after | Refused |

The second row holds only while the episode is open: once a cycle that reads the target held has
closed it, a registration behaves as in the first. Mid-episode it is the holder re-applying while
§ 5 contests the fan. The next cycle that reads the target held clears the mark, and the terminal
action keeps it; § 5's own flow does not change, so a re-apply can neither postpone the terminal
action nor rearm the budget. It is accepted rather than refused because a refusal makes the caller
hand the fan back, and that restore would supersede § 5's own re-assert. From the entry on it is
refused because the same call ends that lease, and an ended lease is never live again, so any answer
about it is stale whenever the registration began. That refusal is per fan: a re-apply of a sibling
fan under the same lease is refused by the revocation's release notice in the shipping composition,
and with that notice lost it is accepted and handed back as `.leaseLapsed` on the next cycle. None
of this relies on a release notice for the fan given up. The terminal action also moves the
registration's generation as it begins, for another lease's registration in flight across the entry.
A refused registration clears nothing; one under a live lease replaces whatever an ended lease left.
The engagement driver asks the same question, about the lease the engagement runs under, before and
after every step.

**What identity does not close.** A hand-back owed to an ended lease's record, or the undo of an
engagement that outlived its lease, can land after a newer lease's engagement and before that
lease registers the fan. Nothing sees it until the newer record's first examination, which reads
the fan as reclaimed and re-asserts that lease's own target, in the safe direction, with a
reclamation reported that the system did not cause. The false mark lasts one cycle: the next
readable cycle reads the re-asserted target held and clears it, whether or not the fan has reached
its speed yet, because the mark follows the primary signal
([#366](https://github.com/blamechris/Aeolus/issues/366)). Until #366 only a cycle converged on
both signals cleared it, so it stood for as long as the fan ramped. Cycles that cannot read clear
nothing, and after `blindCyclesBeforeDivergence` of them blindness takes over. A same-lease
re-apply that engages the fan mid-episode is held to the same bound: the mark stands until the
next readable cycle.

A client write issued during § 5's own command write can still land first (#381). The fan then
holds § 5's re-fetched target, which is older than the client's, until the next readable cycle
reads it as diverged and re-asserts the client's: one cycle, one more attempt, and the mark kept
for that cycle. Only mutual exclusion over the write closes it, and the fans' examination gate is
that exclusion (ADR 0014's #383 and A6 amendments): a client write then waits out § 5's re-assert,
and past § 5's bound § 5 writes nothing away from automatic control, so the case remains only for a
write that bypasses the gate. A same-lease re-apply just before a genuine re-reclamation stands
that cycle's re-assert down, and so does one that registers without engaging a fan the system has
taken back to automatic, which A6's contract allows for a fan it believes already engaged; the fan
stays on automatic until the next cycle re-engages it. Each costs one cycle and one attempt, in the
direction of giving the fan up sooner. Two engagements of one fan under one lease will not
overlap ([#389](https://github.com/blamechris/Aeolus/issues/389), closed by A6's second step):
level 6 engages only under the fan's examination gate, which § 5
holds through its re-assert, so a same-lease engagement attempted during § 5's yield wait waits
for it, and neither undoes the other. Before the gate, one that completed during that wait re-admitted § 5's next step as a first
step, refused `.notAutomatic` after § 5's driver had written, and § 5's stand-down line then said
nothing was written. A level-6 step that lands between § 5's read and its judgement is judged against a
record that predates or postdates the reading, so an ordinary step can read as diverged. § 5
excuses no reading for it, because any excuse built on what the lease holder reports can be met by
a lease holder that reports a target the system holds; instead A6 keeps each step out of § 5's
examination of the fan (ADR 0014's #383 amendment,
[#383](https://github.com/blamechris/Aeolus/issues/383)).

**The examination gate, as built** (ADR 0014's A6 amendment). `FanExaminationGate` lets one § 5
examination or one level-6 step hold a fan at a time, first in, first out, per fan. § 5 takes it
before it stamps the examination and holds it to the examination's last act, so a step lands before
an examination or after it, never inside. § 5 waits at most `examinationWait`, 32 s. That is:

- the longest a step queued ahead of § 5 waits for its grant, `stepWait`;
- then the longest hold a step that keeps A6's contract makes at ADR 0012's design point, 30 s,
  which is three scheduler turns, or the yield budget and two, each turn, its wait included, taken
  at ADR 0012's G;
- and `examinationMargin`, 1 s, for a late timer wake and the actor hops inside a hold. Neither is
  measured: run 1 measures both (ADR 0014 D8).

ADR 0012 itself ends the helper for neither a long turn nor a long wait: D bounds one round trip,
and G only logs (ADR 0014's A6 PR-2 amendment). A wait past the bound means the contract was
broken, or the helper is outside that design point, or the wait spanned a system sleep, which the
bound counts. The gate says so at `.fault`, and § 5 examines without it. It judges, marks and
restores as before, and its re-assert stands down, so nothing it writes takes the fan away from
automatic control. A false divergence there marks the fan for a cycle and spends an attempt, which
the next converged cycle resets; at the budget it takes the terminal action. Later examinations
against the same holder do not wait at all, so a stuck holder costs § 5 one bound: 32 s in which no
fan is examined.

A cancelled wait is not past the bound, though it holds nothing; the re-assert's cancellation guard
stops its writes and refunds its attempt (#144), a mark its judgement leaves is cleared by the next
converged cycle, and a restore or a revocation it reaches, through `finaliseRelease`, still
happens. `diverged` decides on the record as it stands after its ledger hop, so past the bound a
first command reported there is seen, not overtaken by a stale copy. Level 6 waits at most
`stepWait`, 1 s, and never engages a fan or commands a target without the gate. Its undo's
hand-back is a restore, and takes none. § 3's writes and every restore never take the
gate, so no hand-back waits on a holder; the engagement driver and the writers never take it either,
because § 5's re-engage runs through them while § 5 holds it.

**Level 6's `apply`, as built** (ADR 0014's A6 PR-2 amendment). `LeaseApplier` takes each fan's gate
for the whole of that fan's step: it engages the fan unless this lease holds it engaged, registers
it with § 5, asks the entitlement, writes the fixed target whole and reports what the write
returned, one fan at a time and one gate at a time, after reading the fan's envelope outside the
gate. Any refusal on the way undoes what this `apply` engaged, dropping § 5's record first and then
handing the fan back, outside the gate and without waiting for one. Before it replies it asks the
lease and § 3's latch again. It admits one `apply` at a time, whatever the lease or connection, and
refuses a second before it reads anything: a refused `apply`'s undo takes no gate, so it must never
meet another `apply` that has commanded the fan since. It answers applied only for reports § 5
recorded. A fan whose hand-back throws — level 6's own, or the driver's undo of an engagement that
issued a write, even a refused one — is kept under its lease as one whose hand-back was refused,
registered with § 3 until a restore of it is confirmed, and restored by the lease's teardown. A
first step that fails before it issues any write is not undone and opens no account. The next
`apply` under the lease that names a kept fan does not assume what it is doing: it runs the driver,
whose first step reads the fan's raw mode in its own turn. A fan back on automatic is engaged
afresh. One reading the value Aeolus's engagement writes is held again, registered with § 3 and § 5
and commanded with nothing written to its mode; the value cannot say whose write it was, which is a
contest § 5's budget bounds. One reading any other value is someone else's, and its account ends.
The account also ends at every other refusal of the re-apply, a driver hand-back that returns
included, except two: a refused undo keeps it, and a first step that failed before writing leaves
it standing (ADR 0014's #410 refused-hand-back amendment). A fan whose report § 5 answered
`.notHeld` has already left the set, and is kept again only if this
`apply` engaged it and its hand-back then throws. Since A6's third step the composition builds
exactly one, from the one gate and the § 5 its supervisor cycles, and `SupervisedFanAuthority.apply`
reaches it through `LeaseApplying`, a role with one verb and no permit, after the authority's
shutdown refusal (ADR 0014's A6 PR-3 amendment). The connection's sequencer carries `apply`, so a
client's two applies on one connection never meet the claim; an `apply` under a lease that has
ended, as across a reconnect, can still meet one under the lease granted since, and is refused. On a
`.notBuilt` build it writes nothing, because no lease is granted, and every answer is the one it was
before, in the same order.

The snapshot states a fan's target only as § 5 holds it for the live lease, and only while the same
snapshot reads the fan in manual, § 5 has not marked it reclaimed by the system, and no thermal
emergency is active. A reclaimed fan is reported with no target, its mode as read, and the mark once
§ 5 has judged it. A system that rewrites `F<n>Tg` and leaves `F<n>Md` manual is not seen until § 5's
next examination, so the record is stated for up to one § 5 period (ADR 0014's #410 snapshot-target
amendment).

**The record refuses a target no plane can write.** A target that is not a number, or is below the
floor every permit is clamped to, is not recorded, whether a report or a re-assert's write returned
it, and the refusal is logged at `.fault`; the record then keeps the
step before. The check is a floor and no ceiling. A target that is not a number diverges, and every
RPM a § 5 or § 3 line states is written out by a conversion that cannot trap
([#395](https://github.com/blamechris/Aeolus/pull/395)). The record's `commanded` has no setter: it
is a get-only view of storage private to `HeldFan`, and `record(_:)`, which holds the check, is the
one assignment to it. The compiler refuses an assignment to `commanded`, and to the storage from
another file; no key path to `commanded` is writable at run time; and the one assignment in
`HeldFan`'s own file is held by a lexical count, which catches accidents
([#612](https://github.com/blamechris/Aeolus/issues/612), `ReclamationHeldFanAccessTests`).

The order is deliberate. The fan's own lease is asked *after* the read because every teardown
drops its lease before it restores, so a read that saw that restore land is followed by a
question that sees the lease gone; asked first, the same restore looks like the system taking the
fan back.
It is asked *before* either signal, and before an unreadable cycle is counted, because the
tolerances this section grants are for fans Aeolus holds. Since #181 it is asked inside the
re-assert too: ADR 0014's engagement driver asks it, with the precedence ruling, before and after
every step of the mode write, and before the command of a fan that needs no mode write. **What
it does not close:** nothing asks it after the command write, so a lease that lapses during that
write is re-asserted once and handed back on the next cycle — one second, not permanently.

This is a correctness rule as much as a safety one. A UI that lies about fan state is
worse than a UI that reports an error, because the user acts on it.

*Tested by:* `Tests/AeolusHelperTests/ReclamationWatchdogTests.swift`,
`ReclamationWatchdogRecoveryTests.swift`, `ReclamationWatchdogStalenessTests.swift`,
`ReclamationRegistrationWindowTests.swift`, `ReclamationLeaseLapseTests.swift`,
`ReclamationLeaseIdentityTests.swift`, `ReclamationRegistrationHopTests.swift`,
`ReclamationTerminalEntryTests.swift`, `ReclamationRefusedCommandWriteTests.swift`,
`FinaliseReleaseLedgerTests.swift`, `FinaliseReleaseRevocationTests.swift`,
`TerminalActionTeardownRaceTests.swift`, `LeaseRevocationTests.swift`,
`LeaseRevocationOutwaitTests.swift`, `ReclamationLimitsTests.swift`, `ReclamationLedgerTests.swift`,
`ReclamationRecordIntegrityTests.swift` (a report or a re-assert's return below the floor or not a
number, refused and logged at `.fault`; a report matching a system target below the floor; a target
that is not a number; every RPM a log line states, #395; and a cycle that cannot read, in a run
short of `ReclamationLimits.blindCyclesBeforeDivergence`, leaving the record's target, so the next
readable cycle still marks and re-asserts a divergence the blind one hid, #612, #615, #617),
`ReclamationSupervisorTests.swift`, `ReclamationEmergencyRegistrationTests.swift`,
the `ReclamationRegistryTests` suite (the registry and the per-reading judgement as values, #128,
and #366's episode and given-up lease as values, in its extension in
`ReclamationRegistryEpisodeTests.swift`),
`ReclamationEpisodeMarkTests.swift` (the mark following the primary signal, and a re-apply
mid-episode leaving it to the episode, #366, with the three boundaries #384's review added: a
blind cycle keeps the episode open, a run of `.short` cycles does not refill the re-assert
budget, and a cycle that cannot read clears nothing),
the `ReclamationReassertViewTests` suite, with its extension in
`ReclamationReassertSuspensionTests.swift`, and `ReclamationReassertTargetValueTests` (the
re-assert writing the fan as it stands: a same-lease re-apply landed in each of its suspensions,
before its first step and once the control-state read has sampled included, a first step refused
after its mode write or after a release, and the stamp, the re-fetch and the record as values,
#381),
`ReclamationRefetchIdentityTests.swift`, `ReclamationSafetyHopIdentityTests.swift` and
`ReclamationLateRegistrationTests.swift` (the identity half of every re-fetch, and the
registrations the generation lets through: accepted after a lapse or a lost release notice, and
refused under the lease the terminal action gave the fan up for, whatever notice was sent, #365,
#366, #380), `ReclamationLedgerHopTests` (what `diverged` decides on after its ledger hop: the live
record, a first command that waits for the gate, and one seen past the gate's bound, #365's C1
note and #383), the examination gate in `FanExaminationGateTests.swift` with its `+Bound.swift`
extension and, as a value,
`FanExaminationGateLanesTests.swift` (exclusion, the per-fan lanes, first in first out, both bounds
to the nanosecond, § 5's bound outlasting a lawful hold by a step queued ahead of it, a grant and an
expiry at one instant, cancellation, a clock that fails, the outwaited holder),
`ReclamationExaminationGateTests.swift` (a step in either order around the read, each fan's own
gate, the gate before the stamp, a divergence past the bound marked with nothing written, and a
cancelled wait's refund), `ExaminationGateRestoreTests.swift` (every hand-back finishing with a
gate held for good, `restoreAndForget` and the driver's undo included) and
`ExaminationGateRouteTests.swift` (where the gate may be named and entered, its one instance, and
a shipped build never entering it). *Not claimed:* the two cancellation guards in the gate's timer,
in its `catch` and after its sleep, are equivalent mutants that leave every gate test green, since
the timer is cancelled only once its wait is decided. Level 6's `apply` is tested in the
`LeaseApplier` suites (`LeaseApplierTests.swift` and its siblings: item 0's checks, the item 5
table row by row, the undo's order and that it never waits for a gate, one hold per fan, one
`apply` at a time and the claim given up on every exit, the report's receipt, a refused hand-back
keeping the fan's account and its next re-apply reading the fan through the driver
(`LeaseApplierHandBackTests.swift`, `LeaseApplierKeptFanTests.swift`), which engagements open an
account (`LeaseApplierIssuedWriteTests.swift`), when one ends (`LeaseApplierAccountEndTests.swift`),
every kept fan held by § 3 and each re-adopted by its own index
(`LeaseApplierReAdoptionTests.swift`), the registration and the report under the gate, index order,
the ramp reset, § 5's bound outlasting a lawful hold at the design point, and #383's and #389's
acceptance with the real level 6), with
`manualControlHandedBack` in `ReclamationHandedBackTests.swift`, level 6's two accounts as a value
in `LeaseEngagementsTests.swift`, the driver's refused undo said and routed by its cause in
`EngagementUndoRefusedTests.swift`, with a first step that failed before its first write, the
plane's own split in `ScriptedControlPlaneModeReadTests.swift`, the governed writer's whole write in
`GovernedFanWriterHoldTests.swift`, the driver's own level in `EngagementDriverLevelTests.swift`,
and what the level-6 file names in `LeaseApplierTripwireTests.swift`. § 5's access is held by
`ReclamationWatchdogAccessTests.swift` with `ReclamationRegistryAccessTests.swift`, and
`ReclamationRoleTripwireTests.swift` holds what the three roles over the lease core, the latch and
the ledger carry (#380). Level 6 at the boundary is tested in `ApplyEndToEndTests.swift` (acquire,
apply, snapshot and release through the real client), `SupervisedApplyBoundaryTests.swift` (the
shutdown refusal first, the `.notBuilt` answers and two pipelined applies through the listener),
`LevelSixCompositionTests.swift` with the composed pins beside § 5's,
`LeaseApplyingTripwireTests.swift` (the role and its verb, by census) and
`SignalTeardownInFlightApplyTests.swift` (§ 6's exit with an `apply`, a command or a re-assert in
flight, below), `MachineWideRestoreInFlightApplyTests.swift` (§ 4's and § 7's), with the
engagement driver the re-assert engages through in `EngagementDriverTests.swift`,
`EngagementEpochTests.swift`, `EngagementTicketTests.swift` and `EngagementTicketTripwireTests.swift`,
and the plane's ledger in `PlaneWriteLedgerTests.swift` with `PlaneWriteLedgerTicketTests.swift` —
mostly through `ScriptedControlPlane`, with seven bespoke seams in
`ReclamationWatchdogFixture.swift` for what its stages cannot express: a refused envelope, a read
held open so overlapping reads would be visible, a read or write that runs a side effect while it
is suspended, a ticket with a synchronous effect run just before it (`runBeforeBeginEngagement`), a
command with an effect run before its turn (`interfere(beforeCommandTarget:)`), a control-state
read answered from a scripted sequence so a `F<n>Tg` can be readable on one cycle and not the next,
and a lease answer held open on a
continuation (`ParkableHeldLeases`) so a release, a re-grant or the terminal action can land
between the lease core answering and § 5 resuming — the same seam lands #368's teardown between
§ 5's hand-back and its revocation, held inside its handback by `ParkingFanRestorer`, a
`FanRestoring` decorator in `HandbackOutwaitDoubles.swift`. Two more in
`ParkableSafetyHops.swift` hold the latch's answer and any of the ledger's three calls open the
same way (`ParkableThermalLatch`, `ParkableReclamationLedger`, #380), on the one parking
primitive all three share. § 1's line makes the same distinction
for the same reason, and it is drawn rather than rounded off because "entirely through the
scripted plane" is a claim about how much of the mechanism one shared double can reach. The
registration grace above is the fourth suite, one test per answer the primary signal can give
inside that window plus the two ways the budget must not be refilled.
Several of these tests are mutation checks rather than examples, and each names the mutation
it kills; every one was run against its mutant in an isolated worktree.
`ReclamationLimitsTests` is the exception to "driven, not asserted against the constant": it
bounds three constants from **above** with literals, because a test that derives its own loop
bound from the constant it exercises moves with that constant and catches nothing. The floors
are open, and #185 owns them.

Four of them exist because an adversarial review found that nothing in the original suite
could see a value read before an `await` and acted on after it — the watchdog is a reentrant
actor, and a lease can end, or § 3 can latch, in the middle of any SMC read it suspends in.
Those interleavings are scripted rather than raced, via a read seam that runs a side effect
*inside* one read, because a concurrency test that starts all its work at once cannot see a
bug that needs work to **arrive**. Three more, from #180, script a lease ending inside one of
the re-assert's *writes* — the same seam, now a write seam too, because the re-fetch missing
after the command write was invisible to a seam that could only interfere with reads.

The identity half of every re-fetch is pinned the same way: a registration under a newer lease is
landed in that one suspension, and the test goes red when the re-fetch asks about presence
instead (#365). `ReclamationRefetchIdentityTests.swift` lists each re-fetch against its test.
The last two, the precedence check and the reclamation report in `diverged`, follow hops on
`ThermalEmergencyLatch` and `ReclamationLedger`, which § 5 now holds through roles,
`ThermalLatchRole` and `ReclamationLedgerRole`, as it holds the lease core through
`HeldLeaseRole` (#380); the parkable doubles above hold each hop open, so nothing is raced and no
thread is blocked. [The watchdog's records](records/reclamation-watchdog.md) say what a presence
check at either would cost, which is what each test asserts.

The re-assert budget and the blind-cycle threshold are **driven to exhaustion** by their
tests rather than compared against their constants, so changing a constant changes what the
test observes without changing whether it passes.

*Not tested on hardware, and cannot be:* **no write has ever been performed on this project's
development machine** — `SMCFanControlPlane` answers `FanWriteCapability.notBuilt` and every write
verb throws — so real reclamation behaviour, `Ftst` semantics, and a fan's actual step response
are unobserved. `ReclamationLimits.actualToleranceFraction` is set against a warm-up measurement
rather than a commanded step for that reason, it is untouched by anything below, and the whole
mechanism rests on the primary signal, which does not depend on fan dynamics at all.

**What this paragraph also said, and no longer can, is that nothing this section reasons about is
observable.** The read-only lid-close capture in [SMC-RESEARCH.md](SMC-RESEARCH.md) bears directly
on the secondary signal's honesty, and it strengthens the ruling this section is defending rather
than weakening it. The distinction worth keeping is between the two claims: no write, still true;
nothing observable, no longer. The rows this section owes hardware are in the
[hardware checklist](#hardware-checklist).

## 6. Restore on everything

Automatic control is restored on every exit path: app quit, helper `SIGTERM`, logout,
shutdown, uninstall, and crash. **Four mechanisms cover them, and which one covers which is
the whole content of this section.** It named a single mechanism until #119 — "a signal
handler plus `atexit`" — and that one is undefined behaviour on the path it was written for.

- **Orderly signals** — `SIGTERM`, `SIGINT`, `SIGHUP`, which is how launchd shuts the helper
  down. `DispatchSourceSignal` with the signal itself ignored, so the handler body runs in
  normal execution context and not in signal context. The body, in order: refuse new control
  messages, release every lease, restore every fan, stop the supervisors, restore every fan
  once more, then exit `0` — **or a non-zero exit if that last restore failed**, which is what
  makes the exit code the contract `KeepAlive = { SuccessfulExit = false }` reads. The restore
  is issued twice, because stopping a supervisor does not await a cycle already in flight, and
  the exit code is taken from the second. The second is the exit's own scope, `.forExit`:
  everything `.everyFan` writes, and from the moment it is requested the plane admits no forward
  write for the rest of the process. The first is `.everyFan`, so that § 3, which runs until the
  supervisors stop, can still bridge a fan whose restore the firmware refused to maximum. A forward
  write admitted before that request has its turn before the restore's, which then covers it; one
  admitted after is refused inside its own turn, before it writes. The engagement's own ticket
  refuses such a step as well; the seal is the exit's second line, and its only guard against a
  target command. So whatever was in flight — level 6's `apply` past its entitlement, a § 5
  re-assert, a § 3 bridge — every forward write is issued before the exit's restore or not at all
  (ADR 0014's #410 ticket-and-seal amendment). Until that amendment this sentence said the window
  was narrowed rather than closed, and it was: a first step admitted after the last restore wrote
  `F<n>Md = 1`, and on the force-key path `Ftst = 1`, and left its undo to a process that was
  ending. `SignalTeardownInFlightApplyTests` now holds
  that an engagement, a command and a re-assert in flight at the exit write nothing after the
  keystone, and that § 3 still bridges a fan to maximum between the two keystones; ruling D19 on
  [#197](https://github.com/blamechris/Aeolus/pull/197), which accepted the window, is closed by
  the amendment. One residual is left: a § 3 fire in flight across `stop()` whose maximum takes its
  turn after the final keystone's request is refused. `stop()` cancels § 3's cycle without joining
  it, so the teardown does not wait for that fire; the seal permits its restore, which runs only if
  execution reaches it before the exit. The exit code comes from the final keystone alone: a
  refused final keystone exits non-zero, and a refused § 3 restore does not.
  **A restore refused with `controlPathNotBuilt` — this build, which has
  no SMC write path — exits `0`, because a helper that cannot write cannot have left a fan in
  manual, and restarting it after every quit would tell the user nothing.**
  Built in E5.4d (#166): `Sources/AeolusHelper/Lifecycle/SignalTeardown.swift`.
- **Orderly exits** — explicit teardown, and **no `atexit` belt**. This bullet used to offer
  one as "a cheap belt, since it too runs in normal context". Running in normal context was
  never the objection; being *synchronous* is. Every step of the restore above is `async`, so
  an `atexit` body could reach it only by blocking an exiting process on a semaphore — a belt
  that can hang the shutdown it was added to insure. E5.4d's PR records the correction as an
  amendment in [ADR 0007](ADR/0007-safety-composition.md), and #104 carries it into the
  rewrite of this section.
- **Crash signals** — **no in-process restore at all.** `IOConnectCallStructMethod` is not
  async-signal-safe, and a crash is exactly when heap and lock state are unknown. A signal
  handler that calls into IOKit is undefined behaviour on the one path it exists to serve.
- **A wedge — an SMC round trip, or a safety cycle, that does not return.** The liveness
  watchdog ([ADR 0012](ADR/0012-a-round-trip-that-does-not-return-ends-the-helper.md), built
  in #329: `Sources/AeolusHelper/Lifecycle/LivenessWatchdog.swift`). `SMCConnection` is an
  actor that calls IOKit synchronously inside itself, so a call that never returns holds it
  for good: § 3 cannot read a temperature, § 5 cannot read a mode, and the teardown above
  queues behind the same connection and never reaches its exit. Nothing in Swift can time out
  a synchronous call, so the helper does not try. A timer on a dispatch queue of its own reads
  a lock-guarded stamp — the round trip in flight, its raw key and selector, and an age on
  the suspending clock, so a call in flight across a sleep does not age — and, on **two
  consecutive 1 s ticks** over the same round trip, **logs one `.fault` and ends the process
  with exit code `2`** (`TeardownOutcome.blind`) through the one exit seam — **synchronously,
  on the watchdog's own queue**, with no hand-off to the cooperative pool, because the pool is
  the thing that may not be making progress. The bounds are constants no message and no
  configuration reaches (`WatchdogLimits`): **D = 5 s** for one round trip; **D_cycle = 15 s**
  with no completed § 3 cycle while the supervisor runs, sized for up to sixteen
  supervisor-priority reads outstanding at once and *firing* above that, which is the correct
  outcome; **D_bringUp = 15 s** from arming until § 3 starts; and a **third trigger that ends
  nothing**: a read parked at the scheduler's gate for longer than **G = 10 s** logs one
  `.fault` and the helper does nothing more (§ 5). It is armed as the first
  statement of `bringUp()`, before reconciliation's first read. It runs **no teardown and
  makes no IOKit call**, because the teardown awaits the connection the wedge holds; whichever
  of the two reaches the exit first wins, through one shared claim (`ProcessTermination`),
  and the other is refused, and says so.

  **This bullet promises less than the others, and the difference is the point.** Ending the
  helper does not by itself restore anything:
  - **A restart restores automatic control only if its pass reaches its keystone** — every
    read the pass makes before the restore returns, and then the restore does. launchd
    restarts a job it is keeping alive (`KeepAlive = { SuccessfulExit = false }`), and the
    next process's reconciliation, above, reads before it restores. A wedge that outlives the
    restart hangs one of those reads (the first, or a later one such as a fan's `F<n>Md`),
    and the **round-trip trigger** ends the new process the same way, about D + 1–2 s after
    the read began. The bring-up trigger (D_bringUp, 15 s) is not what ends it: it covers only
    a stall that is not a stamped round trip, such as a hang in `open()`'s unstamped matching
    or registry calls. launchd throttles the loop; and **nothing puts a fan back until the
    driver answers.** A persistent wedge is a throttled restart loop whose every pass ends
    *before* reconciliation completes, not one in which every pass ends in it.
  - **Where launchd is itself removing or stopping the job** — `launchctl bootout`,
    `SMAppService.unregister()`, a shutdown — exit code `2` is not followed by a restart, and
    nothing restores the fans.
  - **The orderly path above is bounded by D.** Only the round-trip trigger stays armed
    through it: stopping § 3 ends the cycle trigger, because a stopped supervisor is not a
    stall. A teardown restore in which any single SMC round trip takes longer than D is cut
    off by the watchdog mid-restore. D is confirmed for reads only, so this is unmeasured for
    the writes a restore makes; ADR 0012 lists that measurement among the things to do before
    relying on it, and the E4 write-latency measurement must include a teardown restore.
  - **A false positive** on a healthy machine ends the helper, and the successor's
    reconciliation puts the fans back to automatic once its pass reaches its keystone, which
    is the safe direction.

  **What it is not:** it abandons nothing, times nothing out and reopens nothing. D is
  provisional: it is confirmed for reads only, on `Mac16,5`, and not for write selectors, dark
  wake or the first read after a wake (#296). It is a precondition of any lease grant on a
  build with a write path.

**Crash coverage is restart plus reconciliation**, uniformly, for every way the helper can
die — including the ones no handler could ever reach: `SIGKILL`, a kernel panic, a power
loss. On every start, before serving anything, the helper reads fan mode state and restores
to automatic any fan found in manual with no live lease. Lease state is in-memory only and
deliberately so: a lease that survives its enforcer's death is a setting wearing a lease's
name, and § 1's guarantee is a live supervised process, not a value written to disk.
Reconciliation is that sentence made mechanical, and at boot it also covers manual mode
persisting across a *reboot*, which nobody has verified cannot happen. See
[ADR 0007](ADR/0007-safety-composition.md).

**Restart is configured.** `KeepAlive = { SuccessfulExit = false }` and an explicit
`RunAtLoad = true` are in the launch daemon plist. #81 had removed them because they would
have restarted a scaffold that always exits non-zero; ADR 0007 required them back **in the
same change that ships reconciliation, never before** — a restart policy without
reconciliation restarts a helper that then serves without checking what the SMC still holds —
and #164/#165 is that change. `RunAtLoad` is written out rather than left to `KeepAlive`'s
documented implication, because boot-start is what covers manual mode persisting across a
*reboot*.

`SuccessfulExit = false` makes the exit code a contract: a zero exit means "the fans are back
and nobody needs to check", so it belongs on the orderly-teardown path and nowhere else, and
anything that dies another way is restarted and reconciles.
`SignalTeardownTripwireTests.theOrderlyPathIsTheOnlyExit` counts the `exit` call sites across
`Sources/AeolusHelper`, comments stripped — **exactly one**, the teardown's, and no exit code
written as a literal anywhere, because the one mapping from outcome to code is
`TeardownOutcome.exitCode`. Until E5.4d (#166) landed, `LaunchDaemonPlistTests` asserted the
same count at zero; the two were reconciled into this one on #197 (ruling D20).

The plist's key set is an allowlist of exactly six with an exact-member count, so a seventh —
`StartInterval` (#84's named gap), `WatchPaths`, `StartCalendarInterval` — fails the suite
before it starts a root process nobody argued for.

**Whether `SMAppService` accepts either key in a daemon plist is unverified**, and cannot be
until a signing identity exists. ADR 0007 carries it as an assumption and the hardware
checklist carries the row. If it is rejected, reconciliation still runs — but only when a
client connects, not at boot and not after a crash.

**"On every exit path" is a guarantee about *attempting*, not about the firmware agreeing.**
Every mechanism in this section ends in the same mode write, and the firmware can refuse it.
When it does, § 1's bounded handback (#110) is what happens next: attempts are spent, the fan
is named in a `.fault` line, and manual control over it is refused for the life of the helper
process. The honest statement of this section's guarantee is therefore *every exit path
attempts a restore, stops attempting, and says which fans it could not put back* — a fan may
still be pinned at a speed Aeolus is no longer tracking, and no in-process mechanism will
take it back. That is not a weakening of the intent below; it is the same reason § 5 logs
`reclamationFanMayStillBePinned` rather than asserting a destination it did not reach.

Restart plus reconciliation is the cover for that case as much as for a crash: on the next
start the helper reads fan mode state and restores anything found in manual, which is the one
path that can clear a fan the previous process gave up on. Built in #164 —
`Sources/AeolusHelper/Safety/StartupReconciliation.swift`, run by
`HelperComposition.bringUp()` after the safety registries are bound and before any supervisor
starts. **It cannot land a write on today's build**: `SMCFanControlPlane` answers
`FanWriteCapability.notBuilt` and every write verb throws `.controlPathNotBuilt`, so the pass
reads the machine, says what it found, and is refused. E3/E4 make the restore real; the
reading, the ordering and the refusals are here now.

**A fan found in manual *after* that one pass is foreign control, and is refused rather than
restored** — [ADR 0011](ADR/0011-reconciliation-and-foreign-manual-control.md) — unless it is one
Aeolus itself asked to hand back and no read has confirmed, which § 3 keeps and a client is told
apart as `.restoreToAutomaticUnconfirmed`
([#303](https://github.com/blamechris/Aeolus/issues/303)). The pass is
unconditional because `F<n>Md` names no owner and the failure directions are not symmetric:
restoring another program's fan hands it to Apple's thermal management, which is safe,
visible, and one click to undo, while declining leaves a fan possibly pinned low by Aeolus's
own dead helper with nothing counting a TTL. Restoring it a *second* time is different — it
is the beginning of a contest in which two programs undo each other's mode write over a
machine's cooling — so instead the fan is reported as
`ManualControlAvailability.Reason.foreignManualControl`, refused a lease after a fresh
`readControlState`, and never named to § 5, whose registry is fans **Aeolus** engaged.

The pass runs on a bounded budget (`ReconciliationLimits.budget`). If it runs out, the helper
serves clients anyway and refuses manual control of the fans it never reached, as
`.supervisorBlind` — nobody has looked at them, and nothing will, because reconciliation is
one-shot. **Wherever the pass cannot see, the machine-wide restore is issued anyway**: on a
failed mode read, on a failed fan enumeration, and on that budget expiry. The keystone needs
no data — see [Precedence](#precedence) for the principle in full — which is the whole reason ADR
0007 makes it the keystone, and a fan nobody looked at is not less pinned than one whose read
threw (ADR 0011 D3). Being one-shot is enforced rather
than assumed — a second `reconcile()` is declined, because it would discard those refusals
and hand a fan back a second time.

**The keystone clears nothing until it is read back** ([#204](https://github.com/blamechris/Aeolus/issues/204)).
A machine-wide write that did not throw earns a read of `F<n>Md` for every fan a refusal stands
over and every fan the pass handed back by name, inside the same budget. Only a fan read back
automatic loses its refusal; one still in manual, unreadable, or past the budget stays
`.supervisorBlind` for the life of the process — not `.restoreToAutomaticFailed`, because the
firmware accepted the write and one read cannot say why the fan is still in manual.

**A fan the firmware refuses to hand back is refused a lease durably**, as
`.restoreToAutomaticFailed` — this process asked for automatic, spent #110's attempts, and
stopped asking. It is watched by nothing, § 3 included, because it was never in either
registry: reconciliation engaged nothing, so there is no entry for the emergency bridge to
find. That gap is deliberate rather than overlooked — registering a possibly-foreign fan with
§ 3 means writing to another program's fan during an emergency — and
[#201](https://github.com/blamechris/Aeolus/issues/201) holds it open against E3/E4 bring-up.

The guarantee to match is Macs Fan Control's: quitting always returns the fans to Apple's
control. Anything less and users are right not to trust the software.

**The lease covers *client* death; reconciliation covers *helper* death.** Conflating the
two processes is what let this section claim a signal handler was the answer. § 1's lease
handles a crashed or killed app, a hung one once it is force-quit — `SIGKILL`, a kernel
panic, a power loss on the *client* side — because the enforcer outlives it. When the
helper is the one that dies, the enforcer is the casualty: the TTL is not counted by
anything, the watchdog is not watching, and the SMC keeps the last value written. Only a
restart can notice.

*Tested by:* `StartupReconciliationTests` drives the composed helper over scripted firmware —
a fan starting in manual is restored exactly once, a failed mode read and a failed
enumeration both fall back to the machine-wide verb, a second pass is declined, a fan taken
afterwards is refused and not restored, a fan the firmware would not hand back is refused
`.restoreToAutomaticFailed`, an exhausted budget takes the keystone and still refuses
durably, and the snapshot reports the firmware's own mode.
`StartupReconciliationReadBackTests` holds [#204](https://github.com/blamechris/Aeolus/issues/204):
a keystone the firmware accepts but does not apply leaves that fan refused, only a read-back of
`F<n>Md` clears a refusal, a fan handed back by name is read back too, the budget bounds the
enumeration and the read-back, and on a seam that can write the snapshot names each durable
refusal with the reason a grant over the same fan throws — while on one that cannot, it names
none.
`ForeignManualControlReportingTests` covers two fans the snapshot must **not** call
somebody else's — one under a live lease, one whose handback was abandoned — and, since
[#355](https://github.com/blamechris/Aeolus/issues/355), two § 5 recorded as reclaimed or as
blind that read manual, which the snapshot reports with the reason the grant throws for them.
`RestoreUnconfirmedAttributionTests` covers two more fans that must not be called somebody
else's, one from each of § 3's registers of restores no read has confirmed (#303).
`HelperCompositionTests.reconciliationSitsBetweenTheBindAndTheSupervisors` holds the pass in
its position. `LaunchDaemonPlistTests` holds the restart keys and the exit-code contract.
*Pending hardware:* rows 2 to 7, 16 and 17 of the
[hardware checklist](#hardware-checklist). **This line bundled six facts behind one blocker until
#104**, and they do not share one: boot-start and `SMAppService` need the signing identity, the
restore rows need E3/E4's write path, and the restart-and-the-pass-runs half of the `kill -9` row
is observable read-only today. The checklist carries each row with its own timing tag.

*Tested by:* `SignalTeardownTests` and `SignalTeardownTripwireTests` drive the orderly-signal
bullet through the composed helper — the ordering of all five steps, the exit code for each
outcome, the three gated control verbs, the second signal being dropped, and a fan put into
manual while the supervisors are stopping still being handed back — with
`SignalTeardownInFlightApplyTests` for an engagement, a command and a re-assert in flight at the
exit, and § 3 still bridging a fan to maximum between the two keystones — plus source tripwires for
the absence of crash handling and for the three lines of `DispatchSignalSources.serve` that
nothing else can reach. `HelperHardwareTests` runs the same teardown against the real SMC on
`Mac16,5`. **What none of them does is deliver a real signal**, and no test proves a real
firmware takes the mode write; both belong to E3/E4 bring-up.

## 7. Panic path

`fanctl reset --all` is specified to restore every fan to automatic, clear the force key, and
drop all leases. It must work when the helper's state is inconsistent and when the app will not
launch at all. **Read that as the design.** The handler does all three on a plane that can write;
what ships today, on a plane that cannot, drops the leases and nothing else — the gap is itemised
below and in row 18 of the [hardware checklist](#hardware-checklist).

Handing the fans back to Apple's thermal management is always a valid state, so this
command is safe to run at any time, from anywhere, including over SSH.

**Why it can be issued from a state nothing else can be trusted in** is the keystone principle,
stated in full in [Precedence](#precedence): restore-to-automatic is a mode write that consumes no
bounds, no clamp, no sensor reading, no lease lookup and no ramp budget, so there is nothing in
it for a corrupted helper state to invalidate. This section asserted the consequence without the
principle until #104.

**The authorisation contract, which this section also did not state.** `restoreAllToAutomatic` is
exempt from the version handshake gate — every other message is refused until the handshake
succeeds, and this one is the single deliberate exemption — and it is **never** exempt from the
code-signing authorisation check, which is applied at the connection rather than per message
([ADR 0005](ADR/0005-xpc-authorisation.md)). Its contract is global: restore *everything*, never
"restore what this connection holds". E2's teardown-gate exemption depends on that staying
true.

**The handler is three acts, and the second is gated on the plane** ([ADR
0014](ADR/0014-apple-silicon-unlock.md) D5,
[#104](https://github.com/blamechris/Aeolus/issues/104)).
`SupervisedFanAuthority.restoreAllToAutomatic` releases every lease (`releaseEveryLease()`); then,
if and only if the plane's `writeCapability` is `.built`, issues `restoreToAutomatic(.everyFan)`;
then reads back the handbacks the firmware accepted (`confirmAcceptedHandbacks()`). An engagement
past its entitlement when the verb arrives is refused at its first step's admission when that
admission comes after the verb's restore request — on a `.built` plane, where the verb issues
`.everyFan` — and one admitted earlier is covered by the restore that follows it (ADR 0014's #410
ticket-and-seal amendment; `MachineWideRestoreInFlightApplyTests` drives an admission after the
request). So the read-back never sees a step written after the keystone. The machine-wide restore is
what reaches a fan held in manual under no live lease that Aeolus is *not* accountable for — one
another tool pinned, one reconciliation recorded as `handbackRefused` — and a stray force key that
no remaining tracked engagement's restore would clear (a `.fan(n)` restore clears the key only when
no engagement still depends on it). It sits between the other two so that the read-back follows the
keystone and never precedes it ([ADR 0007](ADR/0007-safety-composition.md)'s 2026-09-20 amendment).
The handler is handed two narrow roles of the plane — the keystone (`KeystoneRestoring`) and
`FanWriteCapabilityReporting` — and never the plane itself, so it still cannot command a fan. On
every build on `main` the capability is `.notBuilt`: the restore is not issued, and what ships is
the lease release and the read-back.

**The reply is v1's "accepted" in every case, and that is not a contract change.** A refused
`.everyFan` is caught explicitly — never with `try?` — and logged at `.fault`, and the message
still succeeds. Until #104 this section called the handler-side restore "a v1 contract change"
that "belongs with the write path rather than before it", because the plane verb throws
`.controlPathNotBuilt` on this build and calling it would have turned a v1 message that succeeds
into one that always fails ([#159](https://github.com/blamechris/Aeolus/issues/159)). Catching the
throw keeps the success, and the `.built` gate keeps the call off a plane with nothing to write
with. The reply's shape and meaning are unchanged — *accepted*, never *done*
([ADR 0013](ADR/0013-fanctl-control-contract.md)) — so `AeolusXPCVersion` does not move. A fan
still manual after a refusal reads as such in the snapshot, under the reason the availability
ladder already gives it; a force key left set has no snapshot field, and the fault line is the
only report of it. The reply now follows one more restore call, which the client's 10 s
`panicVerb` deadline covers; its round trip on hardware is unmeasured.

**No lease is granted while the panic verb runs** (#350). Its three acts run inside
`LeaseAuthority.sealingGrants(during:)`, open from before the sweep empties the table until after
the read-back. `acquireLease` refuses `.releaseInProgress` while it is open. The seal gates grants
only: no restore reads it, the restore waits on nothing new, and the reply is unchanged. § 4's
sleep handback runs inside the same seal (#364).

**One fan under no live lease *is* touched, and it is the fan this path exists for**
([#189](https://github.com/blamechris/Aeolus/issues/189)). `releaseEveryLease()` sweeps the lease
core's `restoreAbandoned` (`LeaseAuthority.HandbackRegisters`), § 1's terminal state, beside the
lease table, per fan through the same `restoreToAutomatic(.fan(index))` every teardown uses.
Those fans are Aeolus's own: it leased them, put them off automatic, asked for them back and was
refused, so `fansAeolusIsAccountableFor` counts them and ADR 0011's decline-the-contest rule does
not apply.
Before this they were unreachable by any restore the helper issued, because § 1's own refusal kept
a lease over them from existing — so § 7 could not recover the one state § 1 called terminal, and
a fan that entered it stayed there for the life of the process. A write the firmware accepts,
and then a read-back confirming the fan automatic (#291), clears the refusal; one it
refuses again leaves it standing, and the message succeeds either way, as it does for the
machine-wide call.

[RECOVERY.md](RECOVERY.md) documents the procedure for when even that is unavailable,
including SMC reset key combinations by Mac family.

*Tested by:* an integration test invoked against a deliberately corrupted helper state,
`Tests/AeolusHelperTests/FanctlResetCorruptedStateTests.swift` (#104). It drives the shipping
`fanctl reset --all` through the real client, a real `NSXPCListener` and the real helper session,
in front of the composed helper over `ScriptedControlPlane` answering `.built`, with every one of
these at once: a lease whose connection is gone; a fan in manual under no lease, registered with
§ 3 and § 5 while the lease table holds no lease over it; a stale `restoreAbandoned` entry; a
latched § 3 with nothing bridged under it; and a force key set with nothing engaged. The command
exits 0 saying *accepted*, and afterwards every fan is automatic, the key is clear, no lease is held
and no handback refusal stands; § 3's latch is still set, because ending an emergency is § 3's own
cool-down and no message's. A firmware that refuses the machine-wide restore still gets *accepted*, and
a fault line. `PanicVerbMachineWideRestoreTests` holds both capabilities, the order and the
refusal at the authority, `PanicGrantSealTests` the grant seal (#350), and `FanctlResetTests` the
command's own decisions against a healthy helper. That is the panic path as it behaves once a write path exists; every build on `main`
answers `.notBuilt`. *Pending (E3/E4):* a manual hardware check, row 18's hardware half. **No
hardware run has executed it.** What blocked one, a signed `fanctl` the installed helper admits
([#82](https://github.com/blamechris/Aeolus/issues/82)), no longer does: on 2026-10-09, on
`Mac16,5` / macOS 27.0.1, the `fanctl` embedded in a Developer ID `Full Release` build was
admitted by the installed helper ([the hardware
check](https://github.com/blamechris/Aeolus/issues/82#issuecomment-6076882014)). That ran
`fanctl status`, not `reset --all`; the reset has still never been sent to an installed helper, and
the write behind it is not built. A `swift build` binary carries no Team ID, so it refuses to pin
the helper and the helper would refuse it, both by design — the ad-hoc binary was seen to refuse
itself before connecting.

**The CLI's call and the handler's scope now exist; the firmware write does not.** This line read
*"the XPC call behind it is #15"* until #104's rewrite of this document, which reads as though the
message did not exist; then *"what is missing is the CLI's call and the firmware write"* until
[#159](https://github.com/blamechris/Aeolus/issues/159) landed the call; then *"the firmware
write and the handler's scope do not"* until #104 gave the handler its machine-wide restore.
`restoreAllToAutomatic` has existed since E2.1: it is declared on `AeolusXPCProtocol`, implemented
through `HelperXPCService` → `HelperConnectionSession` → the authority, tested, and is the one
message exempt from the version handshake gate. #159 is `fanctl`'s call into it. E3/E4 are the
write, because the control-plane restore throws `.controlPathNotBuilt`.

**What the CLI therefore reports today, exactly.** `fanctl reset --all` exits 0 saying *the helper
accepted the reset request* — and says in the same breath that the helper has not reported any fan
back under automatic control. It is a truthful acknowledgement of a request the helper answers as a
no-op, and it is the shape the command keeps once the write path lands, because
`restoreAllToAutomatic` answers *accepted*, never *done*. Any failure exits non-zero, names what
the client decided, and prints step 5's `bootout` line; an unreachable helper is reported as **both**
of the two possibilities ADR 0005 measured to be indistinguishable from the client's side.

**Wiring the call was not sufficient, which the previous sentence read as though it were.** The
handler behind the message was lease-scoped in effect until #104, so a build with the call wired
and a live write path would have restored the fans live leases covered and still left a
foreign-held fan pinned and `Ftst` set. #104 put the machine-wide restore inside the handler,
gated on the plane (above). One piece remains: the firmware write (E3/E4). Until it lands, § 7
describes the panic path rather than providing one, which matters more than the other pending
lines here because this is the section the others fall back to.

## 8. Rate limiting and hysteresis

Ramp rate is capped — 200 RPM/s — and curves apply hysteresis on falling temperatures.

Without these, a curve with a steep segment near a threshold oscillates: the fan speeds
up, the temperature drops below the point, the fan slows, the temperature rises. The
result is audible, irritating, and hard on bearings. Multi-point curves make it more
likely rather than less, which is why both are part of the curve model rather than
optional refinements.

**The cap is tunable downward only**, by § 3's rule rather than by analogy with it.
`FanCurve.maximumRampRPMPerSecond` is client data that crosses the privilege boundary
inside a settings payload: a configuration may ask the fans to move more gently than the
compiled cap, and may never ask them to move more abruptly. The clamp is applied where the
curve is *decoded*, so it binds a payload arriving over XPC and not only a curve
constructed in Swift — a rule that holds everywhere except across the privilege boundary is
not a rule. A request that is not a rate at all — zero, negative, or NaN — falls back to the
compiled cap.

Ramp limiting shapes the control loop's output **only, and never delays a safety-actor
write**: the thermal override in § 3 is not rate-limited by a comfort mechanism. See
[ADR 0007](ADR/0007-safety-composition.md).

**It shapes the steps a control loop takes, not a client's setpoint** (ADR 0014's A6 amendments).
Until E8a's loop exists, level 6 writes a `.fixed(rpm:)` setting whole, in one write of the clamped
goal (`GovernedFanWriter.hold(_:of:)`): a single governed step towards it would write a speed the
client did not ask for and report it applied, which is `CLAUDE.md` rule 6. The writer's memory of
the last target, which a governed step ramps from, is reset at every engagement level 6 makes and
every hand-back of its that returns, so no later step ramps from a speed a fan stopped holding when
level 6 handed it back. A fan the system takes back under a lease that still counts it engaged
keeps its memory until its next engagement: #381's one-cycle residual. § 2's clamp and the 0 RPM floor bind the whole write as they bind every other.

**The ramp governor is built; hysteresis is not.** #121 recorded that three places named
three different owners for the governor, that #101 had shipped only the constraint on the
*number* — a curve could not hold a rate above the cap, and nothing consumed the result —
and that the precedence ruling above was therefore *a rule about a mechanism that did not
exist to break it*. #125 resolved that as #121's first option: **the governor is an E5
mechanism**, `FanKit.RampGovernor`, built in the change that states the ruling so the
exclusion is checkable by mutation rather than asserted. Hysteresis stays with #17 — it is
a property of evaluating a curve, and there is no curve evaluator yet.

The exclusion is **structural, not a runtime check**, and the canonical statement of how it
composes with the other seven mechanisms is in [Precedence](#precedence). Safety actors write
through `SafetyActorWriter`, which holds no governor and has no property one could be assigned to;
the control loop writes through `GovernedFanWriter`, the only holder of one. The two share no
*writing* protocol, so no code can be generic over "a writer" and hand a safety actor the governed
one — they do both satisfy `Sendable`, and the exclusion is about the verbs rather than about
every protocol in the language. `SafetyActorLevel.Ungoverned` carries the five levels that bypass
§ 8 as a type, and a
test asserts it is exactly `allCases` minus the control loop — so adding a seventh safety
actor and forgetting it turns the suite red instead of silently governing a new safety
mechanism.

*Tested by:* `DownwardOnlyLimitTests` — neither a Swift-constructed nor a JSON-decoded curve
can hold a rate above the cap. `RampGovernorTests` — the governor caps a step in both
directions, lands exactly on the goal rather than overshooting, refuses to be made faster
than the compiled cap, and computes the 22.135-second full-scale ramp ADR 0007 rests its
refusal on. `ThermalEmergencyTests.theEmergencyReachesMaximumInOneWrite` is the other end of
that argument — the emergency's bridge is asserted to reach the fan's declared maximum, so
injecting a governor into the safety writer fails it on the commanded RPM. The stronger half
is compile-time: `GovernedFanWriter` declares neither of the verbs a safety actor calls, so
handing one to the emergency does not build. `GovernedFanWriterHoldTests` and
`LeaseApplierRampTests` — a fixed setting written whole, and the ramp memory reset at each
engagement and hand-back. `EngagementDriverLevelTests` — level 6's driver is asked about its own
level, never its writer's. `LeaseApplierTripwireTests` — the level-6 file never names
`SafetyActorWriter`.

*Tested by (pending #17):* `FanKit` unit tests driving a temperature series across a curve
boundary and asserting no oscillation. The ramp half of that line is now covered above; the
hysteresis half still has nothing to drive a series through.

---

## Precedence

Which mechanism wins, stated once. The sections above cross-reference this one rather than
restating it, because six paraphrases of an ordering drift into six orderings. The source of
truth in code is `Sources/AeolusHelper/Safety/SafetyPrecedence.swift`; the design is
[ADR 0007](ADR/0007-safety-composition.md), and
[ADR 0009](ADR/0009-precedence-at-the-write.md) settles *when* precedence is read relative to a
write, which stopped being academic once § 5 gained a write that moves a fan away from the safe
state.

**There are two classes, and conflating them is what produced the § 3-versus-§ 8 conflict ADR
0007 was written to end.** One binds; the other is scheduled.

### Constraints bind every write

Two of them, and they bind at every level, in every mechanism, with no ordering and no
exceptions:

- **The firmware's bounds, as read at runtime** — § 2, `CLAUDE.md` rule 4. A configuration may
  narrow the range and may never widen it.
- **The zero-speed floor** — § 2, `CLAUDE.md` rule 3. `FanSafetyLimits.minimumManualRPM` is what
  makes it hold on firmware that legitimately declares a minimum of zero.

A constraint cannot be outranked, and there is no precedence *between* the two. Something that
could be outranked is an actor, and an actor that binds writes is exactly the conflation above.
`SafetyConstraint` names the class in code and deliberately does not conform to `Comparable`,
with a test asserting that absence through the runtime conformance rather than in prose.

**There is exactly one clamp in this project, and a permit is the evidence both constraints were
discharged.** An `AuthorisedFanTarget` can only be minted by `FanEnvelope.commandable` →
`CommandableFan.target(for:)`, which runs § 2's plausibility gate and clamps into
`[max(F<n>Mn, FanSafetyLimits.minimumManualRPM), F<n>Mx]`. Holding one *is* both constraints,
discharged; the precedence engine consumes that fact and restates neither constraint, because a
second clamp is a second place for this project's most consequential arithmetic to drift.

### Actors are ordered, and higher pre-empts lower

| Level | Actor | Section |
|---|---|---|
| 1 | Panic and teardown restore | § 6, § 7 |
| 2 | Thermal emergency override | § 3 |
| 3 | Reclamation watchdog | § 5 |
| 4 | Sleep and wake | § 4 |
| 5 | Lease expiry | § 1 |
| 6 | The control loop, running a user's curve or fixed target under a live lease | § 8 shapes it |

`SafetyActorLevel` carries exactly those six cases in that order, and `outranks(_:)` is the
spelling to use in code rather than the comparison operators, which read backwards against the
numbering.

**§ 8 is not a peer of these.** Ramp limiting shapes level 6's output only and never delays a
safety write — and that holds structurally rather than by a runtime check. Levels 1–5 write
through `SafetyActorWriter`, which holds no `RampGovernor` and has no property one could be
assigned to; level 6 writes its targets through `GovernedFanWriter`, the only holder of one, which
does not declare the verbs a safety actor calls. Level 6 engages through an `EngagementDriver` of
its own, at `.controlLoop` (ADR 0014's A6 amendments; `LeaseApplier`, composed once and reached
through the authority), which steps through a `SafetyActorWriter` for the mode write and the undo
and nothing else: the driver has no target verb, and the file that holds it never names the writer
type in code, so the control loop holds no writer it can command a target through but the
governed one. The two share no *writing* protocol, so no code can be
generic over "a writer" and hand a safety actor the governed one; the compile-time guarantee is
exactly that `GovernedFanWriter` declares neither § 3's bridge,
`bridgeToMaximumThenRestore(of:)` (`commandMaximum(of:)` until #332), nor
`restoreToAutomatic(_:)`. (They do both satisfy `Sendable`, so a `<W: Sendable>` parameter accepts
either — the exclusion is about the verbs, not about every protocol in the language.
`SafetyWriters.swift` records the same correction, having said "no protocol in common" once.)
`SafetyActorLevel.Ungoverned` carries the
five bypassing levels as a type, and a test asserts it is exactly `allCases` minus the control
loop — so adding a seventh actor and forgetting it turns the suite red instead of silently
governing a new safety mechanism.

### The keystone

Every ruling in this document rests on one principle, stated here canonically and cross-referenced
everywhere else it is used:

> **Restore-to-automatic is a mode write, and must never depend on trusted data.** It needs no
> bounds, no clamp, no sensor reading, no lease lookup and no ramp budget — `F<n>Md = 0` (plus
> `Ftst = 0` for the machine-wide scope) on Apple Silicon, clearing the `FS!` bit on Intel.

That list is [ADR 0007](ADR/0007-safety-composition.md)'s own, word for word, because the ADR wins
on disagreement (see the preamble) and a paraphrase in the one place everything else defers to is
exactly how a principle drifts. It read "and no prior call of any kind" until the review of #104 —
a stronger property than the ADR states, and one the machine-wide scope is required *not* to have.

**What `.everyFan` does depend on, stated separately so it is not read as part of the keystone:**
it resolves its fan set from the enumeration the helper established at bring-up — knowledge the
conformer already holds — and never from a read issued at restore time, because a restore that
must first read is missing in the one case it exists for. `SMCFanControlPlaneTests` asserts the
provider records no request.

That is why it is every actor's terminal action: it is the only action that stays available when
the data every other action depends on is untrustworthy. It is why § 6's reconciliation issues the
machine-wide restore on a failed mode read, a failed enumeration and a budget expiry alike — a fan
nobody looked at is not less pinned than one whose read threw. It is why § 4 issues it
unconditionally, after and regardless of the lease teardown. And it is why § 7 is safe to run from
a corrupted or blind helper state at all: there is nothing in the verb for the corruption to
invalidate. § 2 carries the fan-bounds-local half of the same principle — the restore verb takes
no permit, and must never acquire one — with source tripwires holding it.

**One stated exception, and it is not the keystone: § 3's bridge.** `bridgeThenRestore(_:)` takes
a permit, because its command half writes the fan's maximum, and runs a `.fan(n)` restore in the
same job, attempted whatever the command answered and reading nothing of the permit but the fan's
index ([ADR 0012](ADR/0012-a-round-trip-that-does-not-return-ends-the-helper.md)'s 2026-10-18
amendment). The keystone verbs are untouched by it, and § 3's revocation restores every fan through
them afterwards. `ThermalEmergencyBridgeTests.theBridgeIsTheOneRestoreInsideAPermit` holds that it
is the only such verb.

*Tested by:* `SafetyPrecedenceTests` — the six levels in this order, that a constraint cannot be
made `Comparable`, and that `Ungoverned` is exactly `allCases` minus the control loop.

## Hardware checklist

Every hardware row this document owes, in one place, each marked with **when it executes**.
[#104](https://github.com/blamechris/Aeolus/issues/104) asks for exactly this, and the sections
above now point here rather than each carrying an aggregate sentence with three different blockers
bundled into it.

Four tags are used. **Now, read-only on `Mac16,5`** — runnable this week, needing no write path
and in some cases no helper. **During E3/E4 bring-up** — blocked on the SMC write path, because
verifying "restore works" requires first being in manual, and E5 is deliberately not blocked on
that circular dependency. **Maintainer-only** — needs the Developer ID signing identity. **Done**
— with the source to open. No row is marked done for Intel or M1/M2: those platforms ship
`untested` and are never claimed (`CLAUDE.md` rule 11).

**1. `kill -9` on the app returns the fans to automatic** (client death, TTL backstop).
*Executes: during E3/E4 bring-up.* Blocked on the write path — `SMCFanControlPlane` answers
`.notBuilt` and every write verb throws, so there is nowhere to put the fans to return them from.
Driven end to end against the scripted plane by `LeaseTeardownTests` and
`SupervisedFanAuthorityTests`.

**2. `kill -9` on the helper: launchd restarts it, and the reconciliation pass runs and logs what
it found.** *Executes: maintainer-only (needs the signing identity); the restore itself
additionally during E3/E4 bring-up.* This row's tag read "now, read-only on `Mac16,5` for the
restart-and-pass-runs half" until the review of #104, against its own closing sentence — and the
tag is what a maintainer schedules a week's hardware pass from, so the two disagreeing is a
scheduling error waiting to happen. **launchd is what restarts the helper, and launchd only
restarts a daemon it installed**: an unsigned Monitor build cannot be installed as a system
daemon, so there is no `kill -9`-and-it-comes-back to watch without the Developer ID. What needs
no write path, once there *is* a signed install, is the observation itself: `KeepAlive = {
SuccessfulExit = false }` and `RunAtLoad = true` are in the plist, and
`HelperComposition.bringUp()` runs the pass before any supervisor starts, so launchd restarting
the process and the pass emitting its reconciliation log lines are both visible with every write
still throwing.

**3. Helper crash restarts and reconciles a fan left in manual** — the full path, restore
included. *Executes: during E3/E4 bring-up.* `StartupReconciliationTests` drives every branch over
scripted firmware: restored exactly once, failed mode read and failed enumeration both falling
back to the machine-wide verb, a second pass declined, budget exhaustion. None of it proves a real
firmware takes the mode write.

**4. App quit restores automatic control.** *Executes: during E3/E4 bring-up, and maintainer-only:
the app's explicit release needs a signed Full build.* Write-blocked for the same reason as row 1,
and it no longer shares row 1's mechanism. A quit now sends an explicit `releaseLease` on the app's
control connection, waits up to `LeaseDriver.releaseBound` for the answer, and only then tears the
connection down, so lease teardown on connection invalidation is the backstop rather than the
mechanism (`LeaseLifecycle`, `AppComposition`, #155). The shutdown runs off the main actor and the
reply comes back through the main run loop, because AppKit's `.terminateLater` loop can hold the
main actor until the reply (`MainRunLoop`, #493).

It passes when the helper's `Lease` log shows the restore as
`returned to automatic control (the client released the lease).`,
not `(the holding connection died)`, and the quit completes within about two seconds, expected well
under it with a healthy helper. A quit that takes the full two seconds means the release was not
answered within the bound, and the bound let it go. Watch it with:

```bash
log stream --level debug --style compact --predicate 'subsystem == "dev.aeolus.AeolusHelper" AND category == "Lease"'
```

Renewals are logged at debug level only. `LeaseLifecycleTests`, `AppCompositionLeaseTests` and
`QuitOffTheMainActorTests` hold the order against a fake helper. The app takes a lease only on a
click, and today's helper refuses every lease, so there is nothing to release on today's build.

**A signal is not a quit.** `kill`, `launchctl` and a root `shutdown` send the app `SIGTERM`, which
ends it without `applicationShouldTerminate(_:)`: no explicit release is sent, and the helper's
connection-invalidation backstop ends the lease, logged `(the holding connection died)`. The app
does not handle `SIGTERM`; handling it would be a design change for the architect.

**5. Logout restores automatic control.** *Executes: during E3/E4 bring-up.* The orderly signal
path. `SignalTeardownTests` covers the handler body end to end over the scripted plane; signal
*delivery* is asserted at the source by `SignalTeardownTripwireTests` rather than tested,
deliberately, because installing the real source would apply `SIG_IGN` to the test runner. The app's
half, on a signed Full build: on `NSWorkspace.willPowerOffNotification` it sends an explicit
`releaseLease`, and the quit that follows finds nothing held. It passes on the same log evidence as
row 4, with no "preventing logout" prompt (#153's checklist).

The app also disables sudden and automatic termination while it is taking, holding or giving back a
lease, and that is defence in depth, not what this row rests on: the sudden-termination counter
starts at 1, the app's `Info.plist` sets neither `NSSupportsSuddenTermination` nor
`NSSupportsAutomaticTermination`, and the App Nap activity it holds while it holds a lease already
disables both. The counters also trail the driver by a main-actor turn, and are enabled again at a
loss while the release after it may still be in flight (`LeaseProcessAssertions`).

**6. Restart restores automatic control.** *Executes: during E3/E4 bring-up.* As row 5, plus row
17's boot-start half.

**7. Shutdown restores automatic control.** *Executes: during E3/E4 bring-up.* As row 5. This is
also the row that would exercise ADR 0011's unverified assumption that manual mode does not
persist across a power cycle.

**8. Thermal emergency reaches a real maximum and hands back on a real cool-down.** *Executes:
during E3/E4 bring-up.* `ThermalEmergencyTests` drives the scripted SMC to exactly the ceiling, to
the next representable value above it, into the hysteresis band and to the release threshold,
asserting engage, maximum-in-one-write, restore, whole-lease revocation, and the next acquire
refused. No fan has ever been commanded.

**9. Reclamation behaviour: what the system actually does to a fan Aeolus is holding, and a fan's
real step response.** *Executes: during E3/E4 bring-up.* Unobserved.
`ReclamationLimits.actualToleranceFraction` is set against a warm-up measurement rather than a
commanded step, which is why § 5's primary signal is written-target-versus-read-back and the
actual-versus-target check is report-only (#119).

**10. `Ftst` semantics: whether sleep resets the Apple Silicon force key, and where the unlock
must re-run.** *Executes: during E3/E4 bring-up.* Explicitly **not** retired by the read-only lid
close: [SMC-RESEARCH.md](SMC-RESEARCH.md) records that the `Ftst` half is untouched, because
nothing had set `Ftst` for a wake to reset. A firmware reset of a bit that was never set is
unobservable, and setting it requires the write path.

**11. Lid-close sleep/wake: does the `io_connect_t` survive, and do reads resume on the same
handle.** *Executes: **done** for the read path — see [SMC-RESEARCH.md](SMC-RESEARCH.md),
"Sleep/wake and the read connection — observed, one lid close, read path only (issue #68)";
**open** for the helper's own handle.* #68 asked which of three outcomes happens and the first one
did: the handle survived and reads resumed at every wake, with no error and no hang. Seven sleeps
and seven wakes — one clamshell plus six maintenance sleeps — with the fans at a true 0 RPM
through the dark wakes and for 38 s after the full wake, the first non-zero reading of the ~4 s
spin-up being 109.13 RPM. The helper's own handle stays open: it carries write authority, the
capture involved no `IORegisterForSystemPower` round trip, and #198's reconnect path was never
exercised by it.

**12. `ContinuousClock` delta across a real sleep** — does it advance while the machine is asleep.
*Executes: now, read-only on `Mac16,5` ([#210](https://github.com/blamechris/Aeolus/issues/210)).*
Needs no write path and no helper: a small logging process sampling the clock across one lid close
settles it. The lid-close capture did **not** sample it. This is the assumption ADR 0007 records
as unverified and the one § 4's TTL backstop rests on; if it degrades, the bound is the lease's
own remaining TTL — at most `AeolusXPCValidation.leaseTTLRange.upperBound`, 120 s, and 30 s for a
client taking `Lease.defaultTimeToLive`. **Still open, now with the stake measured.** The
2026-09-16 capture recorded a *suspending* clock —
`DispatchTime.now().uptimeNanoseconds`, i.e. `mach_absolute_time` — advancing **1.0 s across each
of six maintenance sleeps totalling 5,381 s of wall clock**, losing 90 minutes of a 108-minute
capture. That is a different clock from the `ContinuousClock` this row names, so it does not
answer the row; it establishes what the answer is worth.

**13. Critical-sensor plausibility across a dark wake** — do the curated keys read truthfully, not
merely successfully. *Executes: now, read-only on `Mac16,5`
([#210](https://github.com/blamechris/Aeolus/issues/210)).* The lid-close capture sampled `FNum`
plus six fan keys and no temperature keys, through a 42-minute dark wake with real dissipation
and no airflow, while § 1's lease gate and § 3 both depend on those sensors. Proving a read
succeeded is not proving it is plausible. **Narrowed, not closed, by the 2026-09-16
capture**: with the helper running, its thermal-emergency supervisor logged
`criticalTelemetryUnavailable(requestedKeys: 34)` at **every one of seven dark wakes**, recovering
about a second later each time. So the observed dark-wake behaviour is a read that *fails* — the
divergence § 5 already handles — rather than the plausible-but-false read this row fears. No
temperature *values* were recorded for comparison against a pre-sleep baseline, which is what this
row still needs.

**14. IOKit `willSleep`/`didWake` delivery count with the helper actually running across a lid
close.** *Executes: **done** — see [SMC-RESEARCH.md](SMC-RESEARCH.md), "IOKit sleep/wake delivery
to a registered process — observed, one lid close".* **One pair per lid close.** Across a 1 h
45 min lid close in which the machine slept seven times (row 15's cadence, reproduced), both
registered processes received exactly one `kIOMessageSystemWillSleep` and one
`kIOMessageSystemHasPoweredOn`: `Tools/PowerObserver` unprivileged, and the built helper under
`sudo` as root. **Both captures exist, which is what this row required** — an unprivileged process
and a root daemon were not assumed to see the same count, and the measurement is that they do. The
six maintenance sleeps delivered nothing to either process.
`SystemPowerLimits.acknowledgementBudget` is therefore spent **once per lid close, not once per
sleep cycle**, and the single observed acknowledgement took 62 µs.

Two things this row's previous text left as assumptions are now settled. Running the built helper
under `sudo` with no install and no signing identity **does** work — it bound
`com.blamechris.Aeolus.Helper` and ran its startup reconciliation before serving — which is what
kept this row's "now" tag honest against row 2's, asserted but never executed until this capture.
And the count is not a suspension artifact: the helper's thermal-emergency supervisor logged at
every dark wake, so it was provably alive 44 s before a maintenance sleep for which it received no
notification at all. `IOKitSystemPowerObserver` itself remains the one thing no automated test can
reach.

**15. Sleep/wake cadence per lid close** — how often § 4's handback path is exercised. *Executes:
**done** — see [SMC-RESEARCH.md](SMC-RESEARCH.md) and
[#209](https://github.com/blamechris/Aeolus/issues/209).* One clamshell sleep plus six maintenance
sleeps per lid close, seven wakes, several under a minute, cycles of 9–255 s, roughly four cycles
an hour while charging.

**16. `SMAppService` accepts `KeepAlive` and `RunAtLoad` in a daemon plist.** *Executes:
maintainer-only (needs the Developer ID signing identity).* Both keys are present and pinned by
`LaunchDaemonPlistTests`, along with a six-key exact allowlist. Whether the registration API
accepts them is recorded as an assumption in ADR 0011 and cannot be settled without a signed
install.

**17. Boot-start: the helper starts at boot with `RunAtLoad`, and reconciles before serving.**
*Executes: maintainer-only (needs the signing identity); the restore half additionally during
E3/E4 bring-up.* `HelperCompositionTests.reconciliationSitsBetweenTheBindAndTheSupervisors` pins
the ordering at the source, and `theServiceIsAdvertisedOnlyAfterBringUp` pins that clients cannot
arrive first.

**18. `fanctl reset --all` from SSH with the app not running.** *Executes: during E3/E4 bring-up.
The signed `fanctl` an installed helper will admit, which this row was also blocked on
([#82](https://github.com/blamechris/Aeolus/issues/82)), now exists: the installed Developer ID
`Full Release` helper admitted it for `fanctl status` on 2026-10-09 ([the hardware
check](https://github.com/blamechris/Aeolus/issues/82#issuecomment-6076882014)). `reset --all`
itself has not been run against it.* **One** blocker remains of the three this row used to
name: #159 wired the CLI to the XPC message, so the command now issues a real request and reports
the helper's answer, and #104 gave the handler behind it a machine-wide restore of its own, issued
on a plane that can write (§ 7); the plane write still throws `.controlPathNotBuilt`, so on this
build a fan no live lease covers stays pinned with `Ftst` set. This row is what checks that the
restore reaches the firmware, and it is the reason the row is worth running rather than assuming.

The message itself exists, is exempt from the handshake gate, and is authorisation-checked. The
exemption is covered by `AnonymousListenerTests`, `HandshakeGateTests` and
`ConnectionTeardownGateTests`. **The authorisation half is covered elsewhere and deliberately not
by the first of those**, which runs a real listener with no signing identity and admits every
connection through `UnenforcedAdmission`; its own header says a green run of it must never be read
as evidence the boundary holds. What covers the authorisation claim is
`Tests/IntegrationTests/ClientAuthorisationTests.swift` — both requirement variants, every
fail-closed row, and a mutation-tested negative control — plus `AdmissionOrderSpy`, pinning that
the admission decision is taken before the connection is configured or resumed, so no message can
arrive on a connection that does not yet carry the requirement. Whether the production requirement
admits the real signed clients and refuses everything else is row 16's neighbour: it needs the
Developer ID and is E2.5's manual check. That check was run once, on 2026-10-09: the installed
helper admitted the signed embedded `fanctl` and libxpc refused two Developer ID-signed probes, one
failing the `get-task-allow` clause and one the identifier clause (ADR 0005, "Update — 2026-10-09").
One machine, one OS version, and it re-runs on every change to the boundary. This row also carries
#104's corrupted-helper-state case; its scripted form, through the real client and listener, is
`FanctlResetCorruptedStateTests` (§ 7).

---

## Rules for contributors

If you are writing code in `AeolusHelper` or the write path of `SMCCore`:

1. **Safety before capability.** Nothing that writes to the SMC merges before E5 is done.
2. **Never trust configuration over firmware.**
3. **Never allow 0 RPM**, by any path, for any reason.
4. **Never claim control you do not have.** Report reclamation honestly.
5. **Every safety mechanism gets a test.** The lease and the emergency override get
   integration tests against a mock SMC, plus a row in the
   [hardware checklist](#hardware-checklist).
6. **Strict concurrency is not negotiable here.** In a root daemon that drives cooling
   hardware, a data race is a hardware-safety issue, not a crash report.

## What none of this protects against

Stated so the guarantees are not read as broader than they are:

- A user who deliberately sets a low fixed speed within the permitted range, on a machine
  under sustained load, with the app running and healthy. The ceiling in §3 is the
  backstop; below it, the user's choice is the user's choice.
- An app that has frozen while it holds a lease. It is alive, so its lease is too; force quit
  ends it, and § 3 bounds the meantime.
- Hardware faults — a failed fan, a blocked vent, a failing thermal sensor.
- Bugs in the safety subsystem itself. Which is why it is tested first and reviewed
  hardest, and why the panic path in §7 is designed as it is — **designed, reachable, and
  still not able to move a fan**. `fanctl reset --all` now issues the real message and
  reports the helper's real answer (#159), so the *route* exists and a user can reach it; the
  helper answers it as a no-op because there is no write path behind it (see § 7), so it is
  not yet a backstop against anything. The shape is the most heavily reviewed thing in this
  document, which is not the same claim. This bullet ended "and why the panic path in §7
  exists" until #104, which read as a present mitigation, and said the body exits
  `Not implemented yet` until #159 made that false.
