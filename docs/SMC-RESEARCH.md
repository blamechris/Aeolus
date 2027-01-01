# SMC Research

This document is the record of what Aeolus has *observed*, as distinct from what the
community reports. The read path has now been measured once, on one machine — see
"Observed behaviour" below, filled in by epic E1. The write path (epic E4) has not been
attempted here: every observation in this document comes from read selectors only, and
nothing below should be read as evidence about the write path.

Two rules govern this file:

1. **Separate observed from reported.** Every claim carries its provenance. A community
   write-up describing an M2 Air is not evidence about an M4 Max.
2. **Cite every source and honour its licence.** SMC key semantics come from published
   open-source projects and public research. Where code is adapted rather than
   reimplemented, it is attributed here and its licence is carried with it. Nothing in
   this project comes from decompiling a commercial tool — see
   [CONTRIBUTING.md](../CONTRIBUTING.md).

---

## Test hardware

The machine available to this project:

| Model identifier | Chip | macOS | Notes |
|---|---|---|---|
| `Mac16,5` | Apple M4 Max (12P/4E, 64 GB) | 27.0.1 (26A434) | Sole development machine |

The machine ran 26.5.2 (25F84) for the 2026-07-25 session, and 26.6.2 (25G83) for the 2026-08-20
one and for the 2026-09-05 lid-close capture. The upgrade date is not recorded: the machine has run
27.0.1 since at least its boot at 2026-10-03 16:55 UTC, and every capture from 2026-10-07 on is on
it. **Observations from 2026-09 and earlier were made on macOS 26 (26.6.2, or 26.5.2 for the
earliest sessions), not on the 27.0.1 shown in the row above**, and none of them is assumed to hold
on 27.0.1 until it has been re-checked there. Each observation below is scoped to the build it was
taken on, and says so. The issue #296 latency runs ("Per-round-trip SMC latency on Mac16,5", below)
are on 27.0.1, and so is the re-check of the mode keys and `Ftst` ("Mode keys and `Ftst` re-checked
on macOS 27.0.1", below, issue [#323](https://github.com/blamechris/Aeolus/issues/323)).

That is one Mac, from the M3-and-newer generation. It means:

- The hardest write path — the M3+ `Ftst` unlock — **can** be tested here.
- The M1/M2 path, on which the naive mode write reportedly just works, **cannot**.
- The Intel path (`FS!` bitmask, `fpe2` encoding) **cannot** be tested at all.
- Desktop thermal behaviour — iMac, Mac mini, Mac Studio, Mac Pro — is unavailable.

Everything outside that single row ships marked "untested" until somebody reports
otherwise. See [HARDWARE-MATRIX.md](HARDWARE-MATRIX.md).

---

## Reported behaviour, not yet verified here

Everything in this section is summarised from community sources listed at the bottom. It
is the starting hypothesis for E1 and E4, and it should be treated as something to test
rather than something to implement against.

### Encoding by declared type

| | Apple Silicon | Intel |
|---|---|---|
| Fan RPM | little-endian IEEE-754 float (`flt`) | big-endian 14.2 fixed point (`fpe2`, value = RPM << 2) |
| Force manual | `F0Md` per-fan mode key (plus `Ftst` on M3+) | `FS!` bitmask, bit *n* = fan *n* |

Aeolus reads each key's declared type from the SMC and encodes accordingly rather than
branching on architecture. See [ARCHITECTURE.md](ARCHITECTURE.md#key-on-the-declared-type-never-on-the-architecture).

**To verify (E1):** that the declared types on `Mac16,5` match the table; that `flt` really
is little-endian here; whether any key declares a type not in our registry.

### The M3+ manual-control rejection

Reported: `thermalmonitord` holds the fans in mode 3, and a naive `F0Md = 1` write is
rejected with SMC error `0x82`. The sequence that reportedly works:

1. Write `F0Md = 1` directly. Succeeds on M1/M2, and on M3+ when the system is not
   actively asserting control.
2. On rejection, write `Ftst = 1`.
3. Wait for the thermal manager to yield — reported at roughly 3 seconds. **Poll for the
   condition; do not sleep a fixed interval.**
4. Retry the mode write within a bounded budget. Community implementations use figures
   around 300 attempts at 100 ms.
5. Write the target RPM to `F0Tg`.
6. On release, restore automatic mode **and** write `Ftst = 0`.

**To verify (E4):** every step, on `Mac16,5`. In particular the actual yield latency, the
retry budget genuinely required, and whether the reported ~3 s figure holds under load.
*Steps 1 and 2 were first tried on 2027-01-01, at rest on 27.3.1: step 1 was rejected with `0x82`
and `Ftst = 1` was accepted, but no mode write was accepted within 3.5 s. See the run 1 section
under Observed behaviour.*

### Sleep resets the force key

Reported: sleep/wake resets `Ftst` in firmware and the system reclaims the fans, so manual
control silently stops working after the lid closes unless the unlock sequence is re-run.

**To verify (E4):** how quickly re-assertion can happen after wake without racing the system —
and whether reclamation is detectable promptly at all, which is a narrower question than it was
when this line was written. **Do not take the actual-against-target comparison this line
originally proposed as the method.** It is the signal [SAFETY.md](SAFETY.md) § 5 demoted to
report-only in [#119](https://github.com/blamechris/Aeolus/issues/119), and the post-wake window
is the worst place to use it: the fans read a true 0 RPM for tens of seconds after every wake, so
any commanded target is a 100 % shortfall there and the comparison reports a reclamation that did
not happen. § 5's primary signal — the target written against the target the SMC reads back —
does not depend on fan dynamics and is what an E4 detection method should be built on. See the
paragraphs below and [#212](https://github.com/blamechris/Aeolus/issues/212).

**Still reported, and the 2026-09-05 lid close did not retire it.** That capture (see
"Sleep/wake and the read connection — observed", below) was expected to settle two questions at
once. It settled one: the read connection survives, outcome 1. It could not touch this one.
`Ftst` read `0x00` both before the lid closed (20:13Z) and after the wake (23:58Z) — because
**nothing had ever set it**. A firmware reset of a bit that was never set is unobservable, so
this section stays *To verify (E4)*, unchanged, and no future reader should take a lid-close
experiment as having covered it.

Two things that capture *does* contribute here. First, "every wake from sleep" is a heavier
requirement than it sounds: one lid close produced **seven** wakes on this machine, six of them
dark wakes with no user present, so an E4 unlock re-establishment designed around "once per wake,
user present" is designed against the wrong shape. Second, the verification method proposed above
— comparing actual against target RPM — is precisely the signal
[SAFETY.md](SAFETY.md) § 5 demoted to report-only in
[#119](https://github.com/blamechris/Aeolus/issues/119), and the post-wake window is where it is
worst: the fans read a true 0 RPM for tens of seconds after every wake, so any commanded target is
a 100% shortfall there. See
[#212](https://github.com/blamechris/Aeolus/issues/212).

### Sensors outside the SMC

Reported: some Apple Silicon thermal sensors are exposed through `IOHIDEventSystemClient`
rather than the SMC — this is what `powermetrics` reads.

**To answer (E1):** whether Aeolus needs both providers or the SMC alone is sufficient on
Apple Silicon. `SensorProvider` exists so either answer is absorbable, but the answer
should be recorded here with the enumeration that produced it.

---

## Observed behaviour

**Machine:** `Mac16,5`, Apple M4 Max (12P/4E, 64 GB), macOS 26.5.2 (25F84), on AC power,
lid open, idle at the start of the session. One machine, one snapshot, 2026-07-25. None of
this generalises to Intel, M1, or M2 Macs, or to any other machine — see
[HARDWARE-MATRIX.md](HARDWARE-MATRIX.md), which keeps saying `untested` for all of them.

**Method:** a throwaway enumeration tool (`smcdump.swift`, not repo code), calling
`IOConnectCallStructMethod` selector 2 with read selectors only — `READ_INDEX` (8),
`READ_KEYINFO` (9), `READ_BYTES` (5). **No write selector was issued at any point in this
session.** A second, separate throwaway spike (`iohid_spike.swift`) exercised
`IOHIDEventSystemClient` for the sensor-overlap question in the last subsection below.
Both are ad hoc research tools, not something this project ships or maintains.

**The write command code 6 is documented, not observed.** A command code is the `data8` field of
the struct passed to `IOConnectCallStructMethod` through method index 2. This document and
`SMCConnection` also call a command code the "selector", as in `READ_BYTES` (selector 5), while
the Method paragraph above says "selector 2" for the method index. The read codes
`READ_BYTES` (5), `READ_INDEX` (8) and `READ_KEYINFO` (9) have been exercised on this machine
throughout the observations below; the write code `WRITE_BYTES` (6) has not. All four values come
from two public sources in [Sources](#sources), which agree: smcFanControl's `smc-command/smc.h`
(`SMC_CMD_READ_BYTES` 5, `SMC_CMD_WRITE_BYTES` 6, `SMC_CMD_READ_INDEX` 8, `SMC_CMD_READ_KEYINFO` 9)
and Stats' `SMC/smc.swift` (`readBytes = 5`, `writeBytes = 6`, `readIndex = 8`, `readKeyInfo = 9`).
That is agreement between two sources, not two independent confirmations: both are public macOS
SMC tools, the `smc.h` header credits a 2006 tool by devnull, and whether Stats' enum shares that
lineage was not traced. The value 6 is taken as documented interface fact: a constant read from
those two files, with no implementation copied from either. VirtualSMC's `AppleSmc.h` lists a
separate command set (`SmcCmdWriteValue` is `0x11`, at
[L149 of `b5c62c2`](https://github.com/acidanthera/VirtualSMC/blob/b5c62c2311540c529c00996d0d9cec33f8e571c9/VirtualSMCSDK/AppleSmc.h#L149)),
the SMC-side command protocol and not the macOS user-client ABI; it does not state the `data8`
codes, so it is not a source for them and does not disagree with them. **No write command
(`data8` = 6) has been issued by any Aeolus tool or throwaway spike on this machine**, so 6 is a
value someone else documented and nothing here says how `Mac16,5` answers it. That is a statement
about Aeolus's own tools, not about the firmware's history: a third-party tool moved `F<n>Md` on
this machine (below).

**The write request's field usage is documented, not observed either.** Both sources' write
functions fill four fields of `SMCKeyData_t` and leave the rest zero. smcFanControl's
`SMCWriteKey2`
([`smc.c` L461-L464 at `e1bd672`](https://github.com/hholtmann/smcFanControl/blob/e1bd672bcd2d72eddff9b6da7b9cae38e35c4206/smc-command/smc.c#L461-L464))
sets `key`, `data8 = SMC_CMD_WRITE_BYTES`, `keyInfo.dataSize` to the value's size, and copies
the value into `bytes`. Stats' `write(_:)`
([`smc.swift` L692-L695 at `ea74107`](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L692-L695))
sets the same four: `key`, `data8 = writeBytes`, `keyInfo.dataSize` and `bytes`. The struct
smcFanControl declares
([`smc.h` L77-L113](https://github.com/hholtmann/smcFanControl/blob/e1bd672bcd2d72eddff9b6da7b9cae38e35c4206/smc-command/smc.h#L77-L113))
puts those fields at byte offsets 0, 42, 28 and 48 under C layout, 80 bytes in all. That was
checked with `offsetof` over the declared field types for both arm64 and x86_64, not taken
from either source's prose. They are the offsets `SMCConnection` already uses for every read
(key 0, `keyInfo.dataSize` 28, `data8` 42, `data32` 44, `bytes` 48), and
`SMCConnection.write(_:to:)` builds its request with the same builder: key at 0, `dataSize`
at 28 equal to the payload's length, `data8` at 42 equal to 6, the payload from 48, and every
other byte zero.

What is observed is the reads: every read in this document went through those offsets. What
is not is the write. Aeolus's tests call `write(_:to:)` only on a connection that was never
opened or on a dead port that sends no message, so whether `AppleSMC` on `Mac16,5` accepts a
write laid out this way is first seen at the first supervised write. Two differences from the
sources are deliberate, and are design rather than observation. Aeolus does not read the key
inside the write: `SMCWriteKey2` reads it first to compare sizes, and Aeolus's write plane
takes fresh key info itself before a forward write, in the same turn (ADR 0004; ADR 0014 D7).
A restore reads nothing before it writes: it writes zero bytes of the size the preparation step
recorded, or one zero byte when it recorded none or a size outside 1–32
(`PlaneWriteLedger.restorePayload(for:)`), so no read that can fail stands in front of the
keystone (D7 and its B1 amendment).
And a non-zero `result` byte in the reply is a failure: Stats checks that byte
([L709](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L709)),
and `SMCWriteKey2` returns only the kernel's answer. Constants and field usage were read; no
code was adapted from either.

### Enumeration and index integrity — agrees

`#KEY` reports **3385** (`ui32`, raw `00000d39`, big-endian → 0x0D39 = 3385). Enumerating
index 0..3384 yields exactly that many keys — no hard-coded key list is needed on this
machine, which satisfies the E1 acceptance criterion directly.

Three keys fail `READ_KEYINFO` outright and carry no type at all: `BDFU`, `CH0J`, `CHLS`.
Enumeration has to tolerate this — a key can appear in the index and still have no
retrievable metadata.

**Past the end of the table, `READ_INDEX` answers with an error, not a code** (macOS 27.2,
where `#KEY` is 3,514; #623). Indices 3,514, 3,515 and 3,614 each returned SMC result byte
`0xB8` (184). No filler code came back, zero or otherwise, so the cross-check's probe one past
the bound sees no key here whichever way a code `SMCKey` refuses is counted. Three indices
on one machine, read once each.

**What the index table holds, and what `READ_INDEX` writes beside the key** (macOS 27.2,
2026-10-31, #628; each index read once). Read with `fanctl dump --json`, and with a throwaway
probe (not repo code) that issued `READ_INDEX` (8) and no other command code, after filling
the reply buffer with `0xEE`:

- `#KEY` is index 0 of 3,514, and `FNum` is index 816. Every entry is a key, no key appears
  twice, and the codes ascend strictly from `#KEY` as big-endian four-character values.
- Reply byte 4, the first byte of the version field, was `0x00` in all 3,514 replies, and bytes
  4 to 11 were zero in every one. The call wrote them: none was left at `0xEE`. So a key field
  read one byte forward on this little-endian host reads `TC0P` as `"\0TC0"`, which `SMCKey`
  refuses.
- The misreads #628 guards against, applied to this table offline: one byte forward onto a
  printable byte leaves 1,048 distinct codes, and one byte back 3,216. Byte-reversed, the codes
  stay 3,514 distinct, `#KEY` reads as `YEK#`, and two keys read as themselves: `CHHC` and
  `MSSM`.

**Not known:** whether any Intel, M1 or M2 index table lists `#KEY`, ascends, or holds zero at
byte 4. No such table has been read here. The Asahi Linux SMC documentation calls `#KEY` the
number of keys in the SMC, and does not describe the index table. So
`KeyTableWalk.keySetIsPlausible` uses `#KEY` only as evidence of a reordered field, and never
requires it.

### `flt` decodes little-endian on this machine — agrees, but not decisively about *why*

| Key | Raw | As LE Float32 | As BE Float32 |
|---|---|---|---|
| `F0Mn` | `00c0a844` | **1350.00** | 1.769e-38 |
| `F0Mx` | `0088b445` | **5777.00** | 1.255e-38 |
| `F0Ac` | `57e2a744` | **1343.07** | 4.984e+14 |
| `TB0T` | `9899f541` | **30.70** | -3.980e-24 |

Little-endian yields round RPM figures and plausible Celsius temperatures. Big-endian
yields denormals and nonsense. This matches the reported table above.

**What this table does not establish, and an earlier version of this section overstated:**
every `flt` key on `Mac16,5` — all 2073 of them, these four included — carries
firmware-declared attribute bit `0x04` **set**. The machine contains no readable
bit-clear `flt` key, and of 11 `ioft` keys the single bit-clear one (`pcHS`, attrs
`0xF0`) is not itself unreadable — bit `0x80` is set, so it declares itself readable —
it simply never yields bytes: firmware rejects `READ_BYTES` with result `0x82`. That
means this data can only ever show "bit-set keys decode sanely little-endian" — it
cannot show whether little-endian is a property of the *type* `flt`,
independent of the bit, or a property of the *bit*, coincidentally set on every `flt` key
this hardware happens to expose. Those two hypotheses predict the identical result for
every row above. A negative result, not a decisive one: see
[ADR 0004](ADR/0004-float-byte-order.md), which found this carve-out unsupported for
exactly this reason and folded `flt`/`ioft` into the same per-key attribute-bit resolution
as the plain integers below, rather than leaving them decoded unconditionally by type.

The Asahi Linux SMC documentation, cited in the sources table below, independently reports
that `VP3b` is byte-reversed on M1-era hardware. On `Mac16,5`, `VP3b` is `flt`, attrs 133
(bit set), raw `8020e73f`, decoding little-endian to 1.8057 — bit-set, so, like every
other `flt` key here, it cannot discriminate the two hypotheses above either. **The
standing discriminating request this document records:** an M1/M2 report of `VP3b`'s
declared type, attribute byte, and raw bytes. Byte-reversed and bit-clear would confirm
the attribute-bit hypothesis for floats directly; byte-reversed and bit-**set** would
falsify it; not reversed at all would date Asahi's observation to a particular firmware
rather than to the M1/M2 generation broadly. Running `fanctl dump --key VP3b` and pasting
its output is exactly that report — one command from a source build (`fanctl` is not
distributed as a signed build yet, so this needs `git clone` + `swift build`, not a
download) — and is the field the
[hardware report template](../.github/ISSUE_TEMPLATE/hardware-report.yml) asks for from
every machine, M1/M2 highest priority.

### Disagreement 1 — temperatures here are `flt`, not `sp78`

368 keys begin with `T`, and they are **not** all one type:

| Declared type | Count |
|---|---|
| `flt ` | 356 |
| `ioft` | 9 |
| `si32` | 3 |

**`sp78`, `fp78`, `fpe2`, and `{fds` appear exactly zero times on this machine.** Those are
the Intel encodings; our registry carries all four, and none of them can be exercised here.

The reported table earlier in this document presents `sp78` as "the classic Intel
temperature encoding" — accurate, but easy to misread as *the* temperature encoding. On
this Apple Silicon machine, `sp78` is not used at all: the dominant temperature encoding is
`flt`, the same one used for fan RPM.

**Do not read that as "every `T` key is `flt`."** Twelve are not, and the nine `ioft` keys
(`TG0B`, `TG0C`, `TG0H`, `TG0V`, `TG1B`, `TG2B`, `TR0Z`, `TR1d`, `TR2d`) are real
temperature sensors carrying a completely different encoding — see the `ioft` finding
below. Code that keys off the `T` prefix to infer a type will silently mishandle them. The
prefix is a naming convention; the declared type is the only thing that decides the decode.

### Disagreement 2 — six declared types are missing from the registry

Full type distribution across all 3385 keys:

| Type | Count | In `SMCKeyType`? |
|---|---|---|
| `flt ` | 2073 | yes |
| `hex_` | 318 | yes |
| `ui8 ` | 245 | yes |
| `ui16` | 236 | yes |
| `ui32` | 223 | yes |
| `si32` | 84 | **no** |
| `ch8*` | 53 | yes |
| `flag` | 50 | **no** |
| `si16` | 49 | yes |
| `ui64` | 23 | **no** |
| `ioft` | 11 | **no** |
| `si8 ` | 8 | yes |
| `si64` | 5 | **no** |
| `{jst` | 4 | **no** |
| (keyinfo failed) | 3 | — |

**177 keys — 5.2% of the machine — fall through to `.unknown`**, which `isNumeric` reports
as `false`. They are displayable as raw bytes but never usable as readings. Four of the six
missing types are trivially numeric: `flag` is 1 byte and only ever `00` or `01` across all
50 keys observed (a boolean); `si32` is 4 bytes little-endian signed; `ui64` and `si64` are
8 bytes little-endian. `{jst` is left as structured/opaque; see the `ioft` finding below for
the sixth.

### Disagreement 3 — `F0Ac` reads below `F0Mn`

`F0Ac` (1343.07 RPM, actual) reads **below** `F0Mn` (1350 RPM, the declared minimum) on
this idle machine. Actual fan speed is not bounded by the declared minimum. Any code that
assumes `actual >= min` — a gauge, a health check, a "fan stopped" heuristic — is wrong on
this hardware. Clamping applies to *targets* written by Aeolus, never to values *read* from
the SMC; observed reality does not have to respect the bound the firmware itself declares.

**Updated 2026-09-05: the gap is not 0.5%, it is the entire range.** The lid-close capture
below measured `F0Ac` and `F1Ac` at **exactly 0.0 on 2,904 of 10,570 ticks** — 2,429 of them one
42-minute dark wake (unbroken in the zero readings; the tick series itself has the ~2–4 %
single-tick drops disclosed below) — while `F0Mn`/`F1Mn` in those very same replies
read **1350** and `F0Mx`/`F1Mx` read **5777**, identical to every live tick. Across the entire
10,570-row capture there is exactly one distinct `(F0Mn, F0Mx, F1Mn, F1Mx)` tuple. So the
disagreement is not a rounding-scale miss on an idle machine: a healthy fan legitimately reads
**zero against a declared minimum of 1350**, for 42 minutes, with no read error anywhere. Any
`actual >= minimum` assumption is wrong by the full declared range, not by 0.5%.

Two corollaries worth stating in full, because both are easy to get backwards:

- **The 100 RPM floor in [SAFETY.md](SAFETY.md) § 2 governs targets, not observations.**
  `FanSafetyLimits.minimumManualRPM` is the compiled floor under what Aeolus may *command*. It is
  not, and must never be reused as, a threshold for classifying a *reading* — "below 100 RPM means
  stopped" would misclassify the 109.13 RPM this machine reads while genuinely spinning up from
  rest, and would call a healthy fan at rest a fault.
- **A fan reading 0 says nothing about what the firmware declares.** These are different facts and
  this hardware decouples them: it reads 0 while declaring 1350. `SAFETY.md` § 2's rationale for
  the compiled floor currently infers the second from the first via `RECOVERY.md`; the conclusion
  survives, the inference is not what this machine shows
  ([#212](https://github.com/blamechris/Aeolus/issues/212)).

### `ioft` decodes as little-endian 48.16 fixed point — derived by this project, not sourced

**This finding did not come from any community source consulted for the reported-behaviour
section above.** No source described the `ioft` type at all. The decode below was worked
out by this project from the raw bytes, and it needs to be read as such — distinguishable
from a format taken from documentation.

All 11 `ioft` keys are 8 bytes. Read as a little-endian `UInt64` and divided by 65536, they
produce coherent temperatures:

| Key | Raw | LE u64 / 65536 |
|---|---|---|
| `TG0B` | `33b31e0000000000` | 30.70 °C |
| `TG0C` | `00001e0000000000` | 30.00 °C |
| `TG1B` | `00801e0000000000` | 30.50 °C |
| `TR0Z` | `9ad9330000000000` | 51.85 °C |
| `TR1d` | `43b6290000000000` | 41.71 °C |
| `TR2d` | `707a2b0000000000` | 43.48 °C |

`TG0B` reads 30.70, exactly matching `TB0T` (`flt`, 30.70) on the same idle machine — one
piece of corroboration. A second, independent one: `TR0Z` decodes to **51.850**, and
`IOHIDEventSystemClient`, an entirely separate measurement path (see below), independently
reports the same physical sensor — `PMU tcal` — as **51.850**. Two unrelated reads agreeing
to three decimals is strong confirmation. Confidence: high on the format, upgraded from
"plausible" to "confirmed" by the IOHID cross-check; medium on the sensor *name* — worth one
confirming pass under thermal load, where the values should move together.

**The `TG0B`/`TB0T` match above is evidence for the `ioft` format, not for a battery
meaning.** Neither `TG0B` nor `TB0T` had an established meaning going into that comparison,
so two anonymous keys agreeing with each other confirms only that they read the same
physical sensor — not what that sensor *is*. See "TB0T/TB1T/TB2T versus the real gas gauge
(`AppleSmartBattery`)" below, where an earlier version of this document over-read this
match as battery corroboration that was never actually run.

### Fan topology and the `Ftst` key

Two fans, `F0` and `F1`. Every fan key present on this machine:

| Key | Type | Raw | Meaning |
|---|---|---|---|
| `F0Mn` / `F1Mn` | `flt` | `00c0a844` | **1350 RPM** minimum, both fans |
| `F0Mx` / `F1Mx` | `flt` | `0088b445` | **5777 RPM** maximum, both fans |
| `F0Ac` | `flt` | `57e2a744` | 1343.07 RPM actual |
| `F1Ac` | `flt` | `383eb644` | 1457.94 RPM actual |
| `F0Tg` / `F1Tg` | `flt` | — | 1350.00 / 1458.00 target |
| `F0Md` / `F1Md` | `ui8` | `00` | mode — raw `0` = automatic. On 27.2, Apple's management also reads `3` when it has stopped the fans: see "Apple's own management reads `F<n>Md = 3` when it stops the fans", below |
| `Ftst` | `ui8` | `00` | **present on `Mac16,5`** |

**`Ftst` exists and is `ui8`.** The M3+ unlock key the community describes is really
present on this machine. This does **not** prove the unlock sequence works — that requires
a write and belongs to E4 — it only confirms the precondition holds.

**`FNum`, the fan count, is not in the table above.** It was read separately on 2026-10-26 at
06:47 UTC: `Mac16,5`, macOS 27.0.1 (26A434), repository `main` at `5a1d02c`,
`fanctl dump --key FNum`, read selectors only, no helper. It is `ui8`, `dataSize` 1, attribute
byte `0x80`, raw `02`: two fans. `docs/ARCHITECTURE.md` and ADR 0003 already record it as
`ui8`, and this agrees. A `ui8` decodes to its single byte, so `FNum` cannot decode to a fraction
on this machine. `SMCFanEnumeration` refuses a fractional `FNum` anyway rather than rounding it
(#531). The only way to reach that refusal is a firmware that declares `FNum` as `flt` or a
fixed-point type, and none has been recorded.

`{fds` is absent, so there is **no fan descriptor struct to read names from** on this
machine. Fan naming on Apple Silicon needs another source; this is direct input into E6
(sensor catalog).

**Confirmed responding under load, not just idle.** The idle snapshot above already showed
`F0Ac` (1343.07) tracking below `F0Tg`'s eventual target. Watched over a session as the
machine warmed under sustained load, `F0Tg` rose from 1350 to 2195 RPM and `F0Ac` tracked
it, rising from 1343 to 2166 RPM — target and actual moving together rather than
independently. That is the "watched that sensor respond" bar `docs/CATALOG.md` sets for
`verified`; the RPM-valued fan keys' basis is no longer a single idle read.

**`F0Md`/`F1Md` remain the weakest of the ten.** Reading `0x00` while `thermalmonitord`
holds both fans in automatic control is consistent with the reported "mode key, 0 =
automatic" convention above (see "The M3+ manual-control rejection"), but nothing has
forced either key to a different value and watched the fans respond to it — that write
belongs to E4, not yet attempted. The catalog reflects this honestly:
`confidence: community`, not `verified`, until a write actually exercises the mode key.

### `F0Md`/`F1Md` have now been observed reading `1` — the first sighting on this machine

> **Correction, 2026-10-09 ([#208](https://github.com/blamechris/Aeolus/issues/208)).** This
> heading, and the claim under it that the key "genuinely takes the value `1`", outran the
> evidence. The key was observed **decoding to non-zero**. Every `1` in the table below is
> `FirmwareFanMode`'s fold (`0` is automatic, anything else is manual) printed as `0`/`1` by a test
> that did not read the byte, so `2`, `0x80` or a decode artefact would have produced the same row.
> **No raw `F<n>Md` value other than `0` has been recorded on this machine**, with a fan held or
> without. The heading is left as written so that the references to it (this file, the hardware
> tests, #208) still resolve; read "reading `1`" as "decoding non-zero". The table and the
> paragraph that made the stronger claim are corrected in place below, and the paragraph's
> original wording is quoted there.

> **Note, 2026-10-31 (P1, macOS 27.2).** The non-zero readings below, read at the time as a
> third-party tool holding the fans, are not attributable to that tool. They are `FirmwareFanMode`'s
> fold, not the raw byte (above). On 27.2, raw `F<n>Md` reads `3` whenever Apple's management has
> the fans stopped, and that folds to non-zero. If 26.6.2 writes the same value when it stops the
> fans, which was not read there, these readings may be Apple's stopped state. The fans do stop at
> rest on 26.6.2 (2026-08-20), but no fan speed was recorded beside these readings, and the 20:13
> reading, with the tool quit, decoded to 0. The 2026-09-13 reproduction below, and the "presumably"
> inference below that the tool holds the fans only while it drives a curve, rest on the same kind
> of reading. Nothing here separates the tool's hold from Apple's stopped state, and what a held fan
> reads remains unrecorded. See "Apple's own management reads `F<n>Md = 3` when it stops the fans",
> below.

**Date:** 2026-09-05. **Machine:** `Mac16,5`, macOS 26.6.2. **Method:**
`HelperHardwareTests.everyFanModeIsReadableAtStart` (named
`everyFanIsOnAutomaticControlAtStart` when these readings were taken), read-only, through the production
plane's `SMCReadScheduler` at `.supervisor` priority — one turn per fan, exactly as startup
reconciliation reads them. One machine, and the readings below are single snapshots. The test
printed `FirmwareFanMode`, not the byte it was decoded from.

| Time (UTC) | `F0Md` (decoded) | `F1Md` (decoded) | Competing tool |
|---|---|---|---|
| 2026-09-05 ~16:40 | `0` | `0` | Macs Fan Control running, evidently not holding |
| 2026-09-05 ~17:06 | non-zero (decoded fold, #208) | non-zero (decoded fold, #208) | Macs Fan Control running **and holding both fans** |
| 2026-09-05 ~17:50 | `0` | `0` | Macs Fan Control still running, back to not holding |
| 2026-09-05 20:13 | `0` | `0` | Macs Fan Control **quit** (process absent) |

The two non-zero cells were recorded as `1` when this table was written. What they establish is
that the decode was not zero. A `0` is a decoded value of exactly zero: the plane's
`readControlState` throws on a key it cannot read rather than folding it into automatic, so on
this path a `0` is not "the key did not answer" (the snapshot path does fold that case, #178).

Three things follow, and the third is the one worth keeping.

**`F<n>Md` leaves `0` on `Mac16,5` (macOS 26.6.2) while a third-party tool holds the fan; to what
value is not recorded.**

> **Corrected 2026-10-09 ([#208](https://github.com/blamechris/Aeolus/issues/208)).** This
> paragraph first read, in full: "**`F<n>Md` genuinely takes the value `1` on Apple Silicon.**
> Until this reading the key had only ever been seen at `0` here, which made every mechanism keyed
> on it — startup reconciliation, the snapshot's `.manualFixed`, ADR 0011's whole foreign-control
> baseline — rest on a value nothing had witnessed. It has now been witnessed. The convention
> "0 = automatic, 1 = held" survives its first contact with a machine where something is actually
> holding a fan." That outran the evidence. The table's `1` is the non-zero branch of
> `value == 0 ? .automatic : .manual`, so the reading supports "non-zero" and nothing narrower. It
> does not support "1 = held", which remains the community report and has no witness here. What
> survives is below.

Until this reading the key had only ever been seen at `0` here, which made every mechanism keyed
on it — startup reconciliation, the snapshot's `.manualFixed`, ADR 0011's whole foreign-control
baseline — rest on a departure from `0` that nothing had witnessed. A departure from `0` has now
been witnessed, and that is what the fold those mechanisms use acts on. Even that is an inference
from a decode: this section does not record the declared type at the 17:06 reading, though it was
`ui8` on 26.5.2 and again on 27.0.1, and a `ui8` decodes to its single byte.

What is not known is the value. No raw `F<n>Md` byte other than `0x00` has been recorded on this
machine. The raw bytes on record are `00`, from the 26.5.2 dump and the 27.0.1 dump (below); the
27.0.1 sampler's 30 ticks recorded a decoded value of 0, which is lossless for a 1-byte `ui8` but is
not a byte read. [ADR 0014](https://github.com/blamechris/Aeolus/pull/339) (#339, Proposed, so not yet a
decision) schedules a read-only raw-byte capture of `F0Md`, `F1Md` and `Ftst` before any write. It
declines (its D9) to take one with a third-party tool holding a fan before its first write run, so
what a held fan reads stays unrecorded through that point. Nothing should code "write `1`" against
this section as though the value had been observed.

**Nothing in Aeolus wrote `F<n>Md`.** `SMCConnection.write` is SPI-gated and throws, no write
selector appears in `Sources` (`WritePathAbsenceTests`, green), and the whole suite was
running read-only. A third-party tool moved the key, which is precisely the case ADR 0011
was written for and the case the 2026-09-04 triage on #103 predicted.

**The value moves back on its own while that tool keeps running**, which is the finding that
was not predicted. The competing tool's process was present for all three readings, so
"another program is installed" and "another program is holding the fans" are *different
states of the same machine minutes apart* — presumably the tool holds the fans only while it
is actively driving a curve and releases them otherwise. Two consequences for this
repository: a hardware assertion that pins either value is a test about whatever was running
on the reviewer's desktop rather than about Aeolus (see
`HelperHardwareTests.theComposedHelperServesRealHardware`, which now asserts the pair), and a
reconciliation pass would find a fan in manual or not depending on *when the helper started*
— which is an argument for the restart policy and reconciliation shipping together, not
against. `HelperHardwareTests.snapshotFromRealHardware` now tolerates either value
([#200](https://github.com/blamechris/Aeolus/issues/200)), and since
[#243](https://github.com/blamechris/Aeolus/issues/243) so does the checklist row
`everyFanModeIsReadableAtStart`.

That row was left pinning `0` at #200, on the argument that its whole point is to say when
this machine is *not* in the "nothing holding the fans" state and that loosening it would
make it stop recording anything. The argument conflated the two things a test does. The
**print** records — and it still records. Since #208 it prints each fan's raw `F<n>Md` (the
declared type and the bytes, from a second read through `SMCConnection.read`, before any decode)
beside the decoded mode, where it used to print the decoded mode alone as `0`/`1`, which is what
the table above was transcribed from. It carries an explicit note naming any fan found in manual
and saying, on the plane's own `writeCapability` rather than on a
literal, whether this build could have put it there. The **verdict** claims, and what a red verdict claimed was that this repository is
broken, which it never was. A foreign hold was reproduced on 2026-09-13 during the #237
review and reddened the suite on a tree whose write path is `.notBuilt`; the same suite had
been green an hour earlier on the same commit. The recording survives; the false claim does
not.

At the fourth reading, `Ftst` read `0` (`ui8`, raw `00`) — the first `Ftst` reading in this
series, taken by a separate `fanctl dump --key Ftst` in the same minute as the mode keys,
**not** through the test's path: `SMCFanControlPlane.readControlState` deliberately refuses
to read `Ftst`, so no co-read of the two happened. And the full suite (1172 tests, 174
suites) passed on this machine with the tool quit — on `main` at `c8fb218`, before this
change, so with `snapshotFromRealHardware` still pinning `.automatic` — including both
hardware assertions that had failed while it held the fans.

Still not verified: that writing `1` to `F<n>Md` engages manual control, or that writing `0`
returns a held fan to Apple's management. Both are writes and belong to E4. What is settled
is only the read.

### Mode keys and `Ftst` re-checked on macOS 27.0.1 — agrees on the fan keys, disagrees on the table around them (issue #323)

The two sections above were taken on 26.5.2 and 26.6.2. The development machine now runs
27.0.1, so this re-reads the same keys there. It changes nothing above; those sections stay as
what 26.x showed.

**Date:** 2026-10-08 06:43–06:44 UTC (2026-10-07 evening local). **Machine:** `Mac16,5`, Apple M4
Max, **macOS 27.0.1 (26A434)**, up since 2026-10-03 16:55 UTC. **Method:** read
selectors only, with repo code built at `main` `2c48e28`. `fanctl dump --json` (a full walk of
the index table, one pass) and `smc-sampler --keys=F0Md,F1Md,Ftst,F0Mn,F0Mx,F0Ac --count=30
--interval=1` (30 ticks, 06:44:02.563Z to 06:44:32.705Z). No root, no helper, no `set`, `reset` or
`auto`; neither tool has a write path in this tree. The raw captures are kept outside the
repository, as `Tools/SMCSampler/README.md` asks. A Macs Fan Control process was present before,
during and after the capture (seen in the process list only; it was not inspected), and
`F0Md`/`F1Md` read `0` throughout, so this was the "present, not holding" state of the
2026-09-05 16:40 reading.

| Key | Recorded on macOS 26 | Observed on 27.0.1 |
|---|---|---|
| `F0Md` | `ui8`, raw `00`, 0 (26.5.2, 2026-07-25). 0 or 1 (26.6.2, 2026-09-05), read at the time as whether a competing tool held the fan; see the 2026-10-31 note in that section. **Corrected 2026-10-09 (#208): the `1` is the decoded non-zero fold, not the byte.** Attribute byte and `dataSize`: **not recorded** | `ui8`, `dataSize` 1, attributes `0xD0`, raw `00`. Read succeeded on the dump and on 30 of 30 ticks, value 0 on every tick |
| `F1Md` | as `F0Md` | `ui8`, `dataSize` 1, attributes `0xD0`, raw `00`. 30 of 30 ticks, value 0 |
| `Ftst` | `ui8`, raw `00`, present (26.5.2). Read `0` before and after the lid close and at the fourth reading (26.6.2, 2026-09-05). Attribute byte and `dataSize`: **not recorded** | `ui8`, `dataSize` 1, attributes `0xD0`, raw `00`. 30 of 30 ticks, value 0 |
| `F0Mn` | `flt`, raw `00c0a844`, 1350 RPM (26.5.2). Unchanged in all 10,570 rows of the 26.6.2 lid-close capture | `flt`, attributes `0x84`, raw `00c0a844`, 1350 RPM. 30 of 30 ticks |
| `F0Mx` | `flt`, raw `0088b445`, 5777 RPM (26.5.2). Unchanged in the 26.6.2 capture | `flt`, attributes `0x85`, raw `0088b445`, 5777 RPM. 30 of 30 ticks |
| `F0Ac` | 1343.07 RPM idle, below `F0Mn` (26.5.2). 0.0 on 2,904 of 10,570 ticks, asleep (26.6.2) | `flt`, attributes `0x84`. 1529.37 to 1577.51 RPM over the 30 ticks, never below `F0Mn` |

`F1Mn` and `F1Mx` carry the same raw bytes and attributes as `F0Mn` and `F0Mx`. `F0Tg` and `F1Tg`
carry `0xD4` (`flt`).

**The mode keys and `Ftst` agree with every 26.x observation that was recorded.** Same declared
type, same size, readable, same value. The attribute byte is the one column with nothing to
compare against: no earlier section, test or ADR records it for these three keys, so `0xD0` is the
first reading of it rather than a confirmation. Decoded with the bits this file already names, it
is readable (`0x80`) and function-served (`0x10`) with `0x04` clear, and `0x40`, which this file
has not interpreted, is also set. `F0Md`, `F1Md` and `Ftst` are three of the 20 `ui8` keys at
`0xD0`, so the byte is not specific to them. That the function bit is set and a plain read still
succeeds is the same shape as the 308 bit-`0x10` keys that read fine on 26.x (354 on 27.0.1; see
the section on issue #52). `F0Mx` differs from `F0Mn` and `F0Ac` by bit `0x01`; no earlier record of either.

**Disagreement — the key table around them is not the one 26.x recorded.** The fan keys did not
move; the index they sit in did.

| | 26.5.2 / 26.6.2 | 27.0.1 |
|---|---|---|
| `#KEY`, and keys walked | 3385 (26.5.2); 3386 (26.6.2) | **3512**; the walk matched it and the past-the-end probe found nothing |
| Keys whose `READ_KEYINFO` fails | 3: `BDFU`, `CH0J`, `CHLS` (26.5.2) | **37**: those three and 34 more, in the families `YB*`, `YC*`, `YUv0`, `bdj0`, `bfD0` to `bfF0`, `bma0` to `bmn0`. Each failed with kernel result -536870207 (`0xE00002C1`); how the original three failed is not recorded |
| Keys declaring more than 32 bytes | 30 | **49** (same sizes, 33 to 120) |
| Keys that set bit `0x80` and still reject `READ_BYTES` | 52: `0x82` x21, `0x89` x20, `0xc7` x10, `0xcb` x1 | **52**: `0x82` x21, `0x89` x20, `0xc7` x10, and **`0xd8` x1** (`BFLV`, index 178, `ui8`, attributes `0x94`) — a **fifth** rejection code not seen on 26.x. `BMFL`, the one `0xcb` key, is not in the index |
| Keys with bit `0x80` clear (declaring themselves unreadable) | 52 | **51** |
| `flt` keys | 2073 | 2073 |
| Other declared types (26.5.2 figures; `si8`, `si64` and `{jst` are unchanged) | `hex_` 318, `ui8` 245, `ui16` 236, `ui32` 223, `si32` 84, `si16` 49, `ch8*` 53, `flag` 50, `ui64` 23, `ioft` 11 | `hex_` 329, `ui8` 259, `ui16` 270, `ui32` 231, `si32` 86, `si16` 68, `ch8*` 55, `flag` 49, `ui64` 26, `ioft` 12 |

The growth is in integer-typed keys (`hex_`, `ui8`, `ui16`, `ui32`, `si16` and others); the count of
`flt` keys, which is where the temperature and fan readings live, is identical. The index grew by a
net 126 keys against 26.6.2 (127 against 26.5.2); since `BMFL` is gone, that is not a count of new
keys. This section did not enumerate which keys changed and does not say that any of them matters
to fan control. It does mean three things.
**First**, a key count or a readable-sensor count quoted elsewhere (3385 in `docs/CLI.md`'s
examples, 2929 in
[ADR 0006](ADR/0006-single-smc-reader.md) and in the helper's comments) is a figure for the build
it was measured on, and is not a 27.0.1 figure. **Second**, 34 more keys fail `READ_KEYINFO` on this
build than failed on 26.5.2, and the dump records them as failures instead of
dropping them, which is the behaviour the dump was written for. **Third**, a test that pinned the
26.x count would fail on this build for a reason that has nothing to do with fan control. None
does today: 3385 and 2929 appear in comments and in synthetic fixtures, and the three tests that
read the real count each assert only a broad sanity range.

**Not re-checked here, and why.**

- **A non-zero `F<n>Md`.** Nothing was holding a fan during this capture, so the decoded non-zero
  reading (recorded as `1` before the 2026-10-09 correction under #208; no raw byte other than `0`
  has been recorded) is still an observation made on 26.6.2 only.
- **Every write.** Nothing was written. The questions that belong to E4 are exactly as open as
  they were: that writing `F<n>Md` engages manual control, that `Ftst` plus a retry loop yields
  the fans, the ~3 s yield, and the `0x82` write rejection.
- **`F0Ac` below `F0Mn`** ("Disagreement 3"). One 30-second window with the fan at 1529 to 1578
  RPM neither confirms nor refutes it on 27.0.1.
- **The sleep and wake observations** ([#68](https://github.com/blamechris/Aeolus/issues/68),
  [#209](https://github.com/blamechris/Aeolus/issues/209),
  [#210](https://github.com/blamechris/Aeolus/issues/210)): the read connection surviving sleep,
  IOKit wake delivery, the dark-wake sensor behaviour, and the `Ftst` reset, along with the 0 RPM
  period after wake. These need a lid close and are **not** re-checked. They wait for the next
  attended lid close, alongside the wake conditions of
  [#296](https://github.com/blamechris/Aeolus/issues/296). Until then each stands as a 26.6.2
  observation.

### Apple's own management reads `F<n>Md = 3` when it stops the fans, and `0` when it spins them — P1, macOS 27.2

**Date:** 2026-10-31, 01:07–02:34 UTC. **Machine:** `Mac16,5`, Apple M4 Max, **macOS 27.2
(26B123)**, AC power. **Builds:** helper `main` `bfa1fe6` Full Release (no write plane); recorder
`smc-sampler` from `main` `5b0d191`.

**Method.** Read selectors only, with the owner present; nothing wrote to the SMC.
- A third-party fan utility was quit and its background item switched off, then the machine was
  rebooted (about 01:10Z). The browser was quit before the idle phase.
- Three captures were taken of `F0Md`, `F1Md`, `Ftst`, `F0Tg`, `F1Tg`, `F0Ac` and `F1Ac`, each
  recorded as a decoded scalar (a `ui8` decodes to its byte):
  - before the exclusion: 60 samples at 2 Hz;
  - quiescence after the reboot: 240 samples at 2 Hz;
  - the main capture: 41,631 samples at 9.08 Hz over 4,586 s, with the 34 `TPD*`/`TRD*` die keys at
    1 Hz.
- No read failed.
- Phases:
  - idle, 01:43:15–01:53:15;
  - load A, 01:53:15–02:03:17 (12 × `yes`), then its soak;
  - load B, 02:19:52–02:29:54 (16 × `sh -c 'while :; do :; done'`), then its soak.
- The raw captures are kept outside the repository.

| | Observed |
|---|---|
| Raw `F<n>Md` | `0` or `3` only, in all 41,931 samples. No `1`, no other value |
| Raw `Ftst` | `0` on every sample, through both loads and soaks |
| `F0Md` against `F0Tg` (main capture; `F1` identical) | (3, target 0) 27,722, every one at actual 0; (0, target > 0) 13,872, of which 33 at actual 0, spinning up; (0, target 0) 37, of which 11 at actual > 0, spinning down; (3, target > 0) **0** |
| Both fans | `F0Md` = `F1Md` in every sample. Every transition moves both fans in the same sample |
| Order, five transitions | Mode `0` came 1.00–1.09 s before the target left 0 (2 of 2). Mode `3` came 0.99–1.07 s after the target reached 0 (3 of 3). Each time is the stamp of the first sample to show the event, so it is late by up to one sample interval: about 0.11 s in the main capture, which has four of the five, and about 0.53 s in the quiescence capture, which has the other |
| Before the exclusion | 3/3, targets 0, 60 of 60 samples. The census taken then listed no `AppleSMC` client created by the third-party tool (session record), so it was not holding the SMC open; the same state as after the reboot with it excluded |
| After the reboot | Fans at 1350/1458 reading `0`. In the quiescence capture the targets read 0 from 01:15:37.5; mode `0` was last read at 01:15:38.0 and `3` first at 01:15:38.6 |
| Load A (12 × `yes`) | Mode `0` about 42 s into the load, the targets leaving 0 about a second later; targets held at 1350/1458 for the whole load; the hottest of the 34 die keys 37 → 63 °C; fans stopped 3.65 min after the load ended |
| Load B (16-way busy loop) | Mode `0` about 13 s into the load. The target rose in steps of 25–60 RPM on fan 0 (27–65 on fan 1), one about every 1.0 s, reaching 3455/3731 about 76 s in; the hottest of the 34 die keys about 63–64 °C. After the load the target began falling within about 1 s, in the same 25–60 RPM steps on fan 0 and ending with a 5 RPM step onto 1350: 1350 after about 57 s, then 0 after a further 111 s (2.8 min after the load), with mode `3` a second later |
| Soak | No peak above the load plateau |
| `F1Tg / F0Tg` | 1.076–1.080 whenever both were non-zero; never below 1 |
| Peaks | Targets 3455/3731 and actuals 3546/3818 RPM, against `F<n>Mx` 5777 |
| `AppleSMC` user clients | 10 before the exclusion; 7 after the reboot, each with `IOUserClientCreator`: the helper, five Apple system daemons, one third-party browser. The retained census file for the 10 holds the count only, so that all 10 carried a creator rests on the session record |

Times are each sample's `wallClockUTC`, and phase boundaries are the driver's whole-second stamps.
The P1 summary file and phase log, kept with the raw captures outside the repository, put every
transition about 1.05 s earlier; the intervals and the order agree in both.

**Agrees, more narrowly than reported:** "`thermalmonitord` holds the fans in mode 3". `3` is
Apple's own value here, but only while the fans are stopped. While Apple spins them, the mode reads
`0` at every target recorded.

**Disagrees with ADR 0014's U0** ("Apple's own management reads raw `F<n>Md = 0`"). Every earlier
raw `0` on record (26.5.2, 27.0.1) was taken with the fans spinning, and this capture agrees with
those. No one had read the stopped state raw before. U14, U13 and U10 hold.

**The 2026-09-05 and 2026-09-13 non-zero readings are no longer attributable to the third-party
tool.**
- They are `FirmwareFanMode`'s fold, not the byte (#208).
- Apple's own stopped state folds to non-zero on 27.2 (see the note in the 2026-09-05 section).
- The fans stop at rest on 26.6.2 too (2026-08-20).
- No fan speed was recorded beside those readings.

What a held fan reads remains unrecorded, and ADR 0014 D9 keeps it that way until run 4.

**Differs from the 2026-08-20 record (26.6.2):** on 27.2 there was no soak peak above the load
plateau after 10-minute loads. The 2026-08-20 load ran 40 s, and P1 did not repeat the short-load
case.

**Not observed:** any value under a held fan; any write; `READ_KEYINFO`'s answer for an absent key;
`F<n>Tg`'s attribute byte.

### The first writes: `Ftst = 1` accepted, every mode write refused for 3.4 s, and both fans moved 2.6 s in — run 1, macOS 27.3.1

**Date:** 2027-01-01, 18:49:30–18:49:37 UTC, and 18:59:54 UTC. **Machine:** `Mac16,5`, Apple M4 Max,
**macOS 27.3.1 (26C91)**, AC power, at rest. **Build:** helper `e4/bring-up` `1d71757`, Full Release,
the first build with a write plane to run. ADR 0014's run-1 first-attempt amendment is the full record;
this section keeps what the SMC did.

**Method.** The owner ran run 1's step 1a, `fanctl set 0 50% --for 60s`, after start 0 passed with no
write. The helper's own log gave every write and its answer. A separate read-only recorder sampled
`F0Md`, `F1Md`, `Ftst`, `F0Tg`, `F1Tg`, `F0Ac` and `F1Ac` at about 10 Hz. A third-party fan utility had
been switched off and the machine rebooted beforehand, and a census found no other `AppleSMC` client
outside Apple's. The raw records are kept outside the repository.

| | Observed |
|---|---|
| `F0Md = 1` over raw `3` | `0x82`, as reported |
| `Ftst = 1`, 0.2 ms later | `0x00`. The recorder first read `1` 0.41 s after the write |
| `F0Md = 1`, retried every ~107 ms | 33 writes over 3.41 s, **every one `0x82`**, including the nine made after the mode read `0` |
| Both mode keys | **`3` → `0` at +2.6 s** after `Ftst = 1`, in the same sample. No sample of either key read `1` |
| Both targets | 0 → `F0Tg` 1350, `F1Tg` 1458, each fan's floor, at +3.6 s: 0.19 s after the helper stopped, 0.99 s after the modes changed |
| `F0Md = 0`, with `Ftst` still reading `1` and the mode reading `0` (the undo) | `0x82` |
| `Ftst = 0` (the undo, and twice at the teardown) | `0x00` all three times. After the undo's write, read `0` 1.06 s later |
| After the key cleared | Targets 0 about 1 s later; both modes `3` about 1 s after that |
| `F0Md = 0` and `F1Md = 0` over raw `3`, `Ftst` reading `0` (the teardown ten minutes later) | `0x82`, seven writes |
| All writes | 44 mode-key writes, all `0x82`; 4 `Ftst` writes, all `0x00`. Worst round trip 1.118 ms |

**Agrees with the report:** the naive write is refused with `0x82` at rest, and `Ftst = 1` is accepted.

**Not established:** the rest of the reported sequence. Under `Ftst = 1` the fans did what the report
calls the yield, about 2.6 s in against the reported ~3 s. But the change has the same shape as Apple's
own management spinning the fans up in P1 (above): mode `0` about a second before the targets, the
targets at each fan's floor, mode `3` about a second after they reached 0, both fans together. A mode
write was made once the modes read `0`, and was refused. No write was made once the targets had moved.
Whether a write then would have been accepted, whether `0x82` can be answered while the firmware is
about to yield, and whether `F<n>Md = 1` is writable on 27.3.1 at all are open.

**Disagrees with ADR 0014 as written:**
- **U7**, "at rest it cannot be seen": fan 1 was never written and moved under `Ftst = 1` at rest.
- **U5b**: `F<n>Md = 0` is refused over `3` with `Ftst` at `0`, and over `0` with `Ftst` at `1`. The
  restore never took on this machine; Apple's management put the modes back once `Ftst` cleared.

**`Ftst` reads lag its writes:** 0.30–0.41 s to read `1`, 0.95–1.06 s to read `0`, against write round
trips near 1 ms. Each range runs from the last sample before the change to the first after it.

**Not observed:** an accepted mode write; a raw `1` in a mode key; any target written by Aeolus; any of
this under load, or on another build of macOS. The next sitting repeats 1a alone with a 10 s budget.

### The attribute byte — bit `0x80` is "readable", necessary but not sufficient

Perfect correlation across all 3385 rows: every key that read successfully has bit 7 set,
and no key with bit 7 clear ever read successfully. 52 keys correctly declare themselves
unreadable this way.

But the bit is **necessary, not sufficient**. A further 52 keys set bit 7 and still return an SMC
error on `READ_BYTES`, spanning **four distinct rejection codes** (on 26.x; 27.0.1 shows a fifth,
`0xd8` on `BFLV` — see "Mode keys and `Ftst` re-checked on macOS 27.0.1") — `rBK0`–`rBK9` and
`rBKa`, `rLD0`–`rLD5`, `bVUP`, `bVDN`, `aP70`–`aP80` among them. (`rBKa` belongs to this 52-key
population but not to the narrower `0x82` group in the table below — it rejects with `0x89`; see
that table for which key belongs to which code.) An earlier draft of this section called these
"action/trigger keys," a characterisation made by feel rather than by inspecting anything
structural. Issue #52 found what actually identifies the population: all 52 carry attribute bit
`0x10` set. See "Bit `0x10` structurally identifies the 52-key rejection cluster" below for the
full breakdown — the bit, not a guess about a key's role, is what distinguishes this cluster.

Implication for enumeration: filter on the attribute bit as a cheap first pass, then let
the read fail gracefully anyway. A failed read of one key must never abort enumeration of
the rest.

### Bit `0x10` structurally identifies the 52-key rejection cluster (issue #52)

`0x10` is `SMC_KEY_ATTRIBUTE_FUNCTION` in VirtualSMC's `AppleSmc.h`, also documented by
Intel: the bit means "served by a firmware function handler" rather than "a plain data
value." **All 52 keys on `Mac16,5` that set bit 7 (readable) and still reject
`READ_BYTES` carry bit `0x10` — zero exceptions.** The rejection codes returned, by count,
each itemised so that a key's membership in one code and not another is never a matter of
inference:

| Code | Documented Intel name | Count | Keys |
|---|---|---|---|
| `0x82` | `SmcBadCommand` | 21 | `pcBK`, `pcBS`, `pcHS`, `pcLD`, `rBK0`–`rBK9`, `rBSW`, `rLD0`–`rLD5` |
| `0x89` | `SmcBadArgumentError` | 20 | `aDC!`, `aDC?`, `aDCR`, `bRIN`, `bVDN`, `bVUP`, `pcAD`, `rARA`, `rARa`, `rASO`, `rASo`, `rBKa`, `rCPU`, `rLOW`, `rRAM`, `rSOC`, `rVDA`, `rVDB`, `rVDF`, `rWRM` |
| `0xc7` | `SmcDeviceAccessError` | 10 | `CLKo`, `aP00`, `aP70`–`aP74`, `aP7e`, `aP7f`, `aP80` |
| `0xcb` | `SmcUnsupportedFeature` | 1 | `BMFL` |

Note in particular that `rBKa` — which reads as though it should extend the `rBK0`–`rBK9`
range above it — is not a `0x82` key at all. It rejects with `0x89`, alongside `aDCR`, the
`ioft` key referenced a few paragraphs below. Each key belongs to exactly one code; the
four lists above partition the 52, they do not overlap.

All four codes (26.x) land on documented Intel result names — 27.0.1's fifth, `0xd8`, has not been
matched to one — which supports the result-code
namespace carrying over to Apple Silicon — **that carry-over is an assumption, not an
observation**; none of the four has been independently verified against Apple Silicon
firmware source, only against the community `AppleSmc.h` reference.

**The converse does not hold.** Bit `0x10` is not itself a predictor of rejection: **308
bit-`0x10` keys read fine**, including all nine `ioft` temperature sensors this document
already relies on (`TG0B`, `TG0C`, `TG0H`, `TG0V`, `TG1B`, `TG2B`, `TR0Z`, `TR1d`, `TR2d` —
attrs `0x94`). So "function key" means "served by a firmware handler that *may* reject a
plain read," not "will reject a plain read." Within the rejecting population, bit `0x04`
(the byte-order bit ADR 0003/0004 depend on for data keys) tracks nothing checkable: `pcHS`
(`0xF0`, bit `0x04` clear) and `aDCR` (`ioft`, `0xF4`, bit `0x04` set) both never return
data, so its state predicts nothing observable about function-key behaviour either way.

The [Asahi Linux SMC documentation](https://asahilinux.org/docs/hw/soc/smc/) independently
documents this exact cluster from the write side: "`rLD0` etc. cannot be read normally, but
can be read with a `0x00000001` or `0x00ffffff` payload. Maybe that's related to the
'flags' byte being `0xf0`." Read together with the local observation, **the gate looks like
the request shape — a plain, payload-less `READ_BYTES` is not a valid command for a
function key — not machine state.**

**The `pcHS` negative result.** `pcHS` (`ioft`, attrs `0xF0`, bit `0x10` set, bit `0x04`
clear — the sole bit-`0x04`-clear `ioft` key, and ADR 0004's discussion of its population)
was probed 965 times: battery idle, battery under sustained 12-way CPU load, a 300-read
50 ms hammer, a 10-minute 1 Hz watch, and two full-table walks. **965 rejections with
`0x82`, zero bytes returned.** `READ_KEYINFO` was stable throughout — `ioft`, 8 bytes,
attrs `0xF0` — so the key's declared metadata is not itself in flux. Combined with the
2026-07-25 AC-idle enumeration that first surfaced it, `pcHS` has never returned bytes
under AC idle, battery idle, battery under load, rapid retry, or a sustained watch.
**Conditions not tried:** sleep/wake, the first minutes after boot (system uptime during
this investigation was 5 days), an AC re-test within the same session as the battery runs,
and Low Power Mode. See [ADR 0004](ADR/0004-float-byte-order.md) for what this does and
does not settle about float byte order.

**To verify (E4):**

- Whether `0x82` returned from an actual `F0Md`/`F0Tg` **write** — not a read of an
  unrelated function key — really is the "thermal manager is holding the fans" rejection
  the community reports, and what would observationally distinguish it from an unrelated
  `0x82` if one happened to coincide.
- Whether a payload-carrying read (Asahi's `0x00000001` / `0x00ffffff` pattern) opens this
  cluster on the macOS user-client path used here, rather than the kernel-level path Asahi
  reverse-engineered. This is **gated like a write despite using a read selector** — an
  undocumented command shape this project has not attempted and does not attempt as part
  of this issue. Asahi separately records reads with side effects on `gP??` keys, which is
  its own reason for caution: a "read" is not guaranteed side-effect-free in this firmware.
- Whether attribute bit `0x20` discriminates anything within the function-key population —
  unexamined by this investigation.

### `dataSize` reaches 120 bytes — the 32-byte struct payload is not enough

`SMCKeyData_t` carries a 32-byte `bytes[]` field, and every community implementation
consulted for this document reads through it. On this machine, 30 keys declare sizes above
32 bytes:

    33, 37, 40, 42, 44, 48, 53, 56, 64, 96, 100, 112, 120

Examples: `ATP0` (96 bytes), `ATC0` (53), `AP1A` (44). None of the 30 is a fan or
temperature key — all are `hex_`/`ch8*` configuration blobs — so this does not block the
monitoring path. It does need a decision in E1: either chunked reads, or these keys are
surfaced with metadata but no value. Silently truncating to 32 bytes is the one option that
is wrong, because it fabricates data.

### `READ_BYTES`'s own `dataSize` reads back as 0 — only `READ_KEYINFO` populates it reliably

Every community implementation consulted for this document reads the payload size from the
`keyInfo.dataSize` field of the *same* reply that carries the bytes — offset 28 of
`SMCKeyData_t`, on a `READ_BYTES` (selector 5) response. On `Mac16,5`, that field reads back
as **0 on every observed `READ_BYTES` reply, including successful ones.** The payload bytes
themselves are present and correct; only the reply's own account of how many are valid is
wrong. A `READ_KEYINFO` (selector 9) reply against the same key populates `dataSize`
reliably, matching the table in "Enumeration and index integrity" above.

This was not caught by the `smcdump.swift` spike described in the Method paragraph — it
surfaced building the production `SMCConnection` for E1.2 (issue #25, shipped in PR #29),
which initially sized the returned payload from the `READ_BYTES` reply's `dataSize` field.
Every call reported success and returned zero bytes: a silent, total failure
indistinguishable from working code until the values were inspected. The fix sizes the
payload from the `dataSize` the caller already obtained from a prior `READ_KEYINFO` call,
rather than trusting the `READ_BYTES` reply's own field — the same approach the enumeration
spike used from the start, which is why the spike's dumps were never affected. Both now
agree, and `SMCConnection.read(_:)` documents the reasoning inline at `call(_:)`.

The failure mode is what makes this worth recording here rather than letting it stay in a
PR body: it does not throw, does not log, and does not fail a health check. It produces
empty reads while reporting success, on a struct the eventual E4 write path shares. Anyone
implementing against `SMCKeyData_t` from a community reference that reads `dataSize` off the
`READ_BYTES` reply will hit exactly this on this machine.

### Byte order is **not** uniform — it is firmware-declared per key

This is the most consequential finding in this document, and an earlier draft of this
section got it wrong. Byte order is **not** a property of the declared type.

`si32`, `ui64`, and `si64` all produce sane magnitudes little-endian and absurd ones
big-endian (e.g. `BACC`: 110,928 LE versus 5.8e18 BE), consistent with `flt`. But `ui16`
and `ui32` — 459 keys between them — are **mixed**, and the split tracks bit `0x04` of the
firmware-declared attribute byte: set → little-endian, clear → big-endian.

Measured across every decidable multi-byte integer key on this machine: **87 bit-set keys
decode sanely little-endian, 10 bit-clear keys decode sanely big-endian, and there are no
clean counterexamples.** Two results carry the conclusion beyond a magnitude heuristic:

- `B0AV` (pack voltage, `ui16`, attrs 132, bit set) reads **12029 mV** little-endian —
  exactly `BC1V + BC2V + BC3V` = 4009 + 4011 + 4009. Big-endian it is 64814, which equals
  nothing. A pack voltage summing to its own cells can only be right by construction.
- `#KEY` (attrs 128, bit **clear**) decodes **big-endian** to 3385, matching the walked
  index count exactly — see the enumeration section above, which bootstraps on precisely
  this decode.

Other observed big-endian keys: `B0RM` = 6238 mAh (attrs 144), `F0Fc` = 7 (128),
`RBID` = 6 (128), `RCRV` = 17 (128). Little-endian reads of these give 24088, 1792,
100663296 and 285212672 respectively.

**The big-endian decode path is therefore exercised on this machine, not untested** — the
entire key enumeration depends on it. What remains untested here is the Intel *type* set
(`fpe2`, `fp78`, `sp78`, `{fds`), which no key on `Mac16,5` declares.

The decision this drove is recorded in [ADR 0003](ADR/0003-integer-byte-order.md) (now
**Accepted**); the fix to `SMCValue.scalar()` shipped in issue #30, via
`resolveByteOrder(generation:attributes:type:)` in
`Sources/SMCCore/SMCByteOrderResolver.swift`. The attribute-bit half of the rule is a
single-machine observation and stays that way until a second machine reports.
[ADR 0004](ADR/0004-float-byte-order.md) later widened the same resolver to `flt`/`ioft` —
see the `flt` section above for why that widening rests on failure-mode reasoning, not on
new local evidence.

#### Interface generation, detected from IORegistry provenance

ADR 0003 requires the SMC interface generation to come from the `AppleSMC` IOService's own
IORegistry provenance, never from `uname -m`. Observed on `Mac16,5`: the service matched by
`IOServiceMatching("AppleSMC")` declares `IOProviderClass` as `"RTBuddyEndpointService"` —
the modern SMC is reached over the always-on coprocessor's RTKit mailbox, not a direct ACPI
device, consistent with Asahi's description of the SMC as an RTKit endpoint service.
`SMCConnection.smcGeneration(for:)` resolves this to `.modern`, unconditionally scoping the
attribute-bit rule to the modern interface as ADR 0003 requires.

Two runtime checks pass live on this machine as a result: `SMCConnection.verifyKeyCountCrossCheck()`
— the `#KEY`-versus-walked-index-count tripwire — reports a match, and `B0AV`, read live,
equals `BC1V + BC2V + BC3V` read live (both exercised in `Tests/SMCCoreTests/SMCConnectionTests.swift`,
gated on `isDevelopmentMachine()`). The legacy (Intel) branch — `IOProviderClass` containing
`"ACPI"` — is not observed on any hardware available to this project; it follows documented
community sources (VirtualSMC and others) and ships `untested` like the rest of the Intel
path.

### The `IOHIDEventSystemClient` question — answered: the SMC alone is sufficient

`IOHIDEventSystemClient` (usage page `0xff00`, usage `0x0005`) enumerates **46 temperature
service instances, 21 distinct named sensors** on this machine: `PMU tdie1`–`tdie10`, `PMU
tdev1`–`tdev8`, `PMU tcal`, `NAND CH0 temp`, `gas gauge battery`. No entitlement or elevated
privilege was required to read this page.

Both providers were dumped back to back and compared **by value, not by name**:

- **19 of the 21 distinct IOHID sensors have an SMC key reading within 0.15 °C.** Several
  agree closely or exactly: `PMU tcal` = `TR0Z` = 51.850 (see the `ioft` corroboration
  above), `PMU tdev7` 62.709 vs. `TS0P` 62.71, `PMU tdev5` 31.931 vs. `TaRT` 31.93.
- The 2 that missed — `PMU tdie6` 60.895, `PMU tdie10` 60.787 — fall 0.32 °C outside the
  SMC `TPD*`/`TRD*` die cluster (57.68–60.47 °C) in this snapshot. The two dumps are not
  atomic, and the machine warmed over the course of the session; this reads as drift
  between two non-simultaneous reads, not a sensor location the SMC lacks.
- Coverage is not close: **365 numeric SMC `T*` keys spanning 0–113.83 °C**, against 21
  IOHID sensors topping out at 62.71 °C. The SMC is a strict superset of what IOHID exposed
  here.

**Decision: the SMC alone is sufficient. Do not add a second `SensorProvider` backed by
`IOHIDEventSystemClient`.** Doing so would mean `dlopen`ing undocumented, private IOKit
symbols for no thermal information the SMC does not already carry on this hardware.
`SensorProvider` remains the seam that would absorb the opposite answer if another machine
ever contradicts this.

This answer is scoped to `Mac16,5`, one snapshot, macOS 26.5.2. It is not generalised to
Intel or M1/M2 hardware, or to any other machine.

### TB0T/TB1T/TB2T versus the real gas gauge (`AppleSmartBattery`) — not confirmed as battery temperature

The seed catalog (#44) originally cited this document for `TB0T`/`TB1T`/`TB2T` as
"battery-adjacent, corroborated against IOHID's `gas gauge battery`." **That corroboration
was never actually run, and does not appear anywhere above.** `gas gauge battery` is named
only once, in the list of 21 distinct IOHID sensors two paragraphs up; the three
value-level correspondences this document actually itemises are `PMU tcal` = `TR0Z`, `PMU
tdev7` vs. `TS0P`, and `PMU tdev5` vs. `TaRT` — none of them a `TB*T` key. Neither `TB1T`
nor `TB2T` is named anywhere else in this document. The only recorded `TB0T` fact (in the
`flt` table near the top) is that it matched `TG0B` — evidence for the `ioft` format, not
for a battery meaning (see the note there).

This section runs the comparison that citation implied but never happened: `TB0T`/`TB1T`/
`TB2T` against `AppleSmartBattery`, the IOKit service backed by the battery's own gas
gauge IC — a measurement path independent of both the SMC and `IOHIDEventSystemClient`.

| Key | Source | Value |
|---|---|---|
| `TB0T` | SMC, `flt` | 33.9000 °C |
| `TB2T` | SMC, `flt` | 33.9000 °C |
| `TG0B` | SMC, `ioft` (unlabelled) | 34.0000 °C |
| `TB1T` | SMC, `flt` | 31.3000 °C |
| `TG1B` | SMC, `ioft` (unlabelled) | 31.3000 °C |
| `AppleSmartBattery` `Temperature` | IOKit, the gas gauge IC's own reading | 30.70 °C |
| `AppleSmartBattery` `VirtualTemperature` | IOKit, a distinct, apparently derived quantity | 33.79 °C |

All read on the same machine, the same session:

- **`TB0T` and `TB2T` read identically** (33.9000 °C). Whether this is one physical sensor
  exposed under two keys or two sensors that happen to agree is not established.
- `TB0T`/`TB2T` sit 0.1 °C from the unlabelled `ioft` key `TG0B`; `TB1T` reads **identical
  to four decimal places** with the unlabelled `ioft` key `TG1B`. That is real internal
  consistency between two SMC encodings of what looks like the same underlying reading —
  but `TG0B`/`TG1B`'s own meaning is itself unestablished (see the `ioft` finding above),
  so agreeing with an anonymous key does not, by itself, confirm a battery meaning for
  either side.
- **`AppleSmartBattery`'s `Temperature`** — the property backed by the gas gauge IC itself
  — is 30.70 °C: **3.2 °C from `TB0T`/`TB2T`**, and 0.6 °C from `TB1T`. Both gaps are well
  outside the 0.15 °C bar this document uses elsewhere (the IOHID cross-check above) before
  calling two readings the same physical sensor. There is only one `AppleSmartBattery`
  temperature reading on a machine with one battery, so it cannot be "the" gas gauge value
  behind three keys that disagree with each other and with it.
- `VirtualTemperature` (33.79 °C) happens to land within 0.11 °C of `TB0T`/`TB2T`, but sits
  2.49 °C from `TB1T`, and `VirtualTemperature` is itself a distinct, apparently computed
  quantity — nothing here establishes what it is derived from. A near-miss against an
  uncharacterised value is not evidence for a battery meaning either, and it does not
  explain `TB1T`.

**Conclusion: `TB0T`/`TB1T`/`TB2T` remain battery-adjacent by key name only.** They track
each other and the unlabelled `TG0B`/`TG1B` `ioft` keys closely — a real, reproducible
observation about this machine's SMC — but the one comparison against an actual, named gas
gauge misses by an order of magnitude more than this document's own corroboration bar, and
no single `AppleSmartBattery` quantity accounts for all three keys at once. The catalog
reflects this: `confidence: guess`, not `verified`, for all three.

### Which `T*` keys are a thermal ceiling actually about — three classes, and only one of them is safe to compare against 95 °C

> Second measurement session, **2026-08-20**. `Mac16,5`, Apple M4 Max, macOS **26.6.2**
> (25G83) — a later build than the 2026-07-25 session above, which ran 26.5.2. `#KEY` now
> reports **3386**, up from 3385; `T*` numeric keys are **368**, up from the 365 this
> document records under the `IOHIDEventSystemClient` question. The OS update, not
> anything this project did, is the only change between the two sessions.
>
> **Method, and it is repo code this time:** `fanctl sensors --json --raw-keys`, three
> samples — idle; then under a synthetic twelve-way shell busy-loop held for 40 s; then
> 45 s after that load stopped. Read selectors only, as ever. This is the first
> observation in this document taken with the shipping CLI rather than a throwaway spike,
> which means anybody with a source build can reproduce it.

This section exists because [#124](https://github.com/blamechris/Aeolus/issues/124) had to
choose the set of keys [SAFETY.md](SAFETY.md) § 3 compares against its 95 °C ceiling, and
the measurement contradicts the obvious answer twice over.

**The naive answer — max over every `T*` key — is wrong, and this document already said so**
(365 keys spanning 0–113.83 °C). The 2026-08-20 samples say something sharper: the keys are
not one population with some noise in it. They fall into three classes that behave
differently, and picking the wrong class breaks the override in opposite directions.

| Class | Keys | Idle | 12-way load | 45 s after load |
|---|---|---|---|---|
| **Die / package cluster** | `TPD0`–`TPD9`, `TPDa`–`TPDf`, `TPDX`, `TRD0`–`TRD9`, `TRDa`–`TRDf`, `TRDX` (34) | 41.48 – 44.80 | 53.17 – 56.07 | 55.85 – 62.40 |
| **Per-core, apparently** | `Tp0*` (45 numeric) | **exactly 40.00**, every one | 74.43 – 111.14 | 70.80 – 107.27 |
| **Frozen constants** | `Tf06` 98.484375, `Tf46` 98.203125, `Tf16`/`Tf26` 76.00, `Tf36` 79.703125 | — | **identical** | **identical** |

Across all 368 `T*` keys, **34 were bit-for-bit unchanged** between idle and full load, and
the maximum over the whole population went 98.48 → 112.03 °C. A further four — `TD00`,
`TD02`, `TD04`, `TVA0` — moved by less than 0.005 °C, which is why an earlier draft of this
paragraph said 38: it counted rows whose delta *rounded* to `+0.00` in a two-decimal working
file rather than keys whose value was identical. The distinction matters here precisely
because the argument below turns on values that do not change **at all**.

"Identical" in the table above means identical to the last digit the SMC decoded. These
captures are `fanctl sensors --json` output, which carries decoded scalars and no raw bytes,
so they cannot support a claim about the bytes themselves — only about every value the decode
produced. An earlier draft said "byte-identical", which is a claim this method cannot make.

**Finding 1 — the frozen keys are not sensors.** `Tf06` reads 98.484375 on an idle machine
with both fans stopped, and reads *exactly* the same value under a twelve-way load that
takes the die cluster up 12 °C and spins the fans from a standstill to 2372/2551 RPM — and
the same value again in the third sample, with the fans at 3433/3683 RPM and the die 18 °C
above where it started. A quantity that does not respond to any of that is not a measurement
of the die it supposedly sits on. Whatever `Tf*6` is — a trip point, a calibration constant, a limit register — a
max-over-all-`T*` critical set would sit at 98.48 °C permanently, above § 3's 95 °C CPU
ceiling, **on a machine doing nothing**. That is the permanent-latch failure this project
predicted from the 113.83 °C figure, now pinned to specific keys and demonstrated to be
load-invariant rather than merely high.

**Finding 2 — and this is the one that was not predicted — filtering to keys that *do*
track load is still not enough.** The `Tp0*` cluster tracks load beautifully: pinned at
exactly 40.00 at idle, then 74.43–111.14 °C under the twelve-way busy loop. Those are real,
responsive silicon temperatures. **Twenty-seven of the forty-five go above § 3's 95 °C CPU
ceiling** — while the system's own thermal management stays perfectly content, fans at
2372/2551 RPM against a declared maximum of 5777, i.e. nowhere near distress.

Two numbers in that sentence were wrong in an earlier draft and are worth naming, because
both errors flattered the argument. The band was given as 95.69–111.14: 95.69 is `Tp0H`, the
*lowest key that happens to exceed the ceiling*, so the figure offered as evidence for the
exclusion had been derived by first assuming the conclusion. And the load was described as
"a routine `swift build`", which no capture in this session was taken during — the load was
the synthetic busy loop named in the method above. The conclusion survives both corrections,
since 27 keys over the ceiling is more than enough to break the override, but evidence that
cannot be re-run is not evidence.

Apple Silicon cores are designed to run there. A critical set built from `Tp0*` would fire
the thermal emergency, revoke the user's lease, and slam the fans to maximum every time
somebody compiled something. § 3's ceiling is only meaningful against a **package-level**
temperature, and the die cluster is that: it peaked at 62.40 °C in the worst sample here,
33 °C of headroom under the ceiling.

**Finding 3 — a non-reading presents as an exact constant, not as an error.** `Tpx0`–`Tpx5`
read **exactly 0.00** at idle and 81.24–111.14 °C under load: a sensor that reports a clean
zero while its cluster is powered down, rather than failing the read. `Tp0*`'s exact 40.00
at idle is the same phenomenon at a different floor. Neither is distinguishable from a
legitimate reading by the read machinery — both are well-formed `flt` values that decode
without complaint. **A plausibility gate that only rejects non-finite values will believe
both.** This is the observational basis for `CriticalSensorSet`'s lower bound rejecting
readings at or below 0 °C, and for its refusal to impose an *upper* bound: a spuriously
low reading silently suppresses the override, which is the dangerous direction, while a
spuriously high one merely over-fires.

**What this does not establish.** That `Tp0*` is per-core and `TPD*`/`TRD*` is
package/die is inferred from cardinality and behaviour — 45 versus 34 keys on a 12P/4E
part, and the package cluster's slower, smaller, lagging response — not taken from any
documented source. No community source consulted by this document names any of these keys.
The load was a synthetic integer busy-loop, not a thermally representative workload, and
one session on one machine is one session on one machine. What *is* established, and is
enough for the decision it was taken for, is the three-way behavioural split and the fact
that two of the three classes break § 3 if used.

**Consequence for the ceiling's wording.** [SAFETY.md](SAFETY.md) § 3 says "95 °C CPU". On
this hardware that number is only correct if "CPU" means the package, and is wrong by
roughly 15 °C of routine operating range if it means a core. The document does not say
which, because when it was written nobody had measured the difference. It says it now.

### Untestable on this hardware

`fpe2`, `fp78`, `sp78`, and `{fds` were not exercised by any observation in this document,
because no key on `Mac16,5` declares them. Codec tests for those types have to be written
against synthetic byte patterns derived from documented behaviour, not from a measurement,
and [HARDWARE-MATRIX.md](HARDWARE-MATRIX.md) keeps marking Intel and M1/M2 support
`untested` until someone reports from that hardware.

Note that the **big-endian decode path itself is not** in that category — it is exercised
here by `#KEY` and roughly a hundred other keys, as recorded above. What is untested is
the Intel type set, not big-endian decoding as such. Conflating the two is what an earlier
draft of this document did, and it would have led an implementer to make `ui16`/`ui32`
unconditionally little-endian — which decodes `#KEY` as 957,153,280 instead of 3385 and
breaks key enumeration outright.

### Sleep/wake and the read connection — observed, one lid close, read path only (issue #68)

> **[#68](https://github.com/blamechris/Aeolus/issues/68) asked which of three outcomes happens.
> The first one did.** The `io_connect_t` survived; reads resumed on the same handle at every
> wake, with no error and no hang. What this section does *not* retire is set out under "The claim
> boundary" below — in particular the `Ftst` half of the same question ("Sleep resets the force
> key", above) is untouched, because nothing had set `Ftst` for a wake to reset.

**Date:** 2026-09-05 20:18Z → 2026-09-06 00:00Z. **Machine:** `Mac16,5`, Apple M4 Max, macOS
26.6.2 (25G83), on AC power for the whole capture. **Method:** one process —
`fanctl watch --json --interval 1`, built from `main` at `c8fb218`, PID 70883 — started
20:18:47Z, lid closed at 22:27Z, lid reopened at 23:56Z, stopped by `SIGTERM` at
2026-09-06T00:00:55Z. 10,570 ticks. Every NDJSON line carries a wall-clock UTC second stamped by
the shell `while read` loop draining the pipe; `capturedAt` inside the JSON is the process's own
clock. Sleep/wake ground truth is `pmset -g log` (local time, UTC−7). **No write selector was
issued at any point**, and the tree has no write path at all (`WritePathAbsenceTests`, green).

The two captures (a lid-close watch NDJSON and the `pmset` sleep/wake log) are kept by the
maintainer outside the repository — 5.4 MB of NDJSON is a capture, not source.

**Provenance here is a source check, not a binary check.** `.build/debug/fanctl` no longer exists
and cannot be re-inspected. What can be checked is that
`git diff c8fb218 48136ec -- Sources/fanctl Sources/SMCCore` is **empty**: the read path at the
commit this section was written against is byte-identical to the one the binary was built from.

#### One lid close produced seven sleeps and seven wakes

This is the first surprise, and it is not about the connection at all. Closing the lid once at
22:27Z produced **one clamshell sleep and six maintenance sleeps**, and **six dark wakes plus one
full wake**, inside a 1 h 29 min lid-closed window. Local times are the `pmset -g log` entries
verbatim; UTC is those plus seven hours.

| `pmset` local | UTC | Event | `pmset` duration | Log gap |
|---|---|---|---|---|
| 15:27:32 | 22:27:32 | Sleep — `'Clamshell Sleep'`, AC, charge 27% | 31 secs | — |
| 15:28:03 | 22:28:03 | DarkWake from Deep Idle — `wifibt` | 44 secs | 30 s |
| 15:28:47 | 22:28:47 | Sleep — `'Maintenance Sleep'` | 900 secs | — |
| 15:43:47 | 22:43:47 | DarkWake from Deep Idle — `rtc/Maintenance` | 45 secs | 899 s |
| 15:44:32 | 22:44:32 | Sleep — `'Maintenance Sleep'`, charge 59% | 900 secs | — |
| 15:59:32 | 22:59:32 | DarkWake from Deep Idle — `rtc/Maintenance` | *(no duration field)* | 899 s |
| 16:41:26 | 23:41:26 | Sleep — `'Maintenance Sleep'`, charge 100% | 64 secs | — |
| 16:42:30 | 23:42:30 | DarkWake from Deep Idle | 291 secs | 63 s |
| 16:47:21 | 23:47:21 | Sleep — `'Maintenance Sleep'` | 9 secs | — |
| 16:47:30 | 23:47:30 | DarkWake from Deep Idle | 45 secs | 8 s |
| 16:48:15 | 23:48:15 | Sleep — `'Maintenance Sleep'` | 255 secs | — |
| 16:52:30 | 23:52:30 | DarkWake from Deep Idle | 45 secs | 254 s |
| 16:53:15 | 23:53:15 | Sleep — `'Maintenance Sleep'` | 211 secs | — |
| 16:56:46 | 23:56:46 | **Wake** from Deep Idle — `lid … /UserActivity` | — | 210 s |

The 22:59:32 → 23:41:26 dark wake carries no duration field on its own line (it is terminated by
the next `Sleep` entry rather than by its own timer), so its **~42 min** is derived from the two
timestamps — 41 min 54 s — not read off `pmset`. The machine charged 59% → 100% during it.

Every sleep here is **Deep Idle on AC power**, the longest 899 s. No hibernate or standby cycle was
exercised, and nothing below generalises to one.

#### The gaps line up with the wakes to the second

A 1 Hz loop that emits nothing for 899 s has made no progress: the application processor was
genuinely suspended, not merely idle or dark. Exactly **seven** gaps larger than 3 s appear in the
10,570-line log — 30, 899, 899, 63, 8, 254, 210 s — and at all seven:

- the last tick before the gap is exactly **one second after** the `pmset` `Sleep` entry, and
- the first tick after the gap is stamped at exactly the **`pmset` wake second**, with `capturedAt`
  equal to that wall-clock stamp.

The remaining 404 gaps in the file are single-tick ~2 s drops scattered evenly across the whole
capture, awake stretches included — a scheduling artifact of the capture pipeline, not a sleep
signature. (A related artifact: 65 of the 10,570 rows have `capturedAt` exactly 1 s behind the
shell stamp, all of them outside the seven sleep clusters. Unexplained, and it changes nothing
here.)

#### Outcome 1: reads resumed on the same handle, every time

Of the three outcomes this section previously asked to be recorded verbatim — reads continue
normally, a read fails with a specific `kern_return_t`, or reads hang — **the first occurred, and
neither of the others occurred once.**

- **Zero errors.** Across 10,570 ticks × 6 per-key outcomes = **63,420** `error` fields, every one
  is `null`. `FNum` read `2` on all 10,570 ticks. `"error": null` is reachable only from a
  `.success`, which requires `kIOReturnSuccess`, an 80-byte reply, a zero status byte, a payload
  matching the declared `dataSize`, and a finite decode — see `SMCConnection.call(...)` and
  `SMCFanEnumeration.checked(_:in:)`. A `kern_return_t` failure cannot render as
  `value: 0.0, error: null`; it renders as `value: null, error: "…"`, because `KeyedValue`'s two
  fields are built from the outcome and encoded with `encode`, not `encodeIfPresent`
  (`Sources/fanctl/ListCommand.swift:38-49`, `:94-101`, `:125-130`).
- **No hang.** `IOConnectCallStructMethod` is synchronous and untimed, so a wedge would simply have
  stopped the log. Output was continuous to `SIGTERM`.
- **No exit.** `WatchCommand.run` rethrows anything `fetch` throws
  (`Sources/fanctl/WatchCommand.swift:66`), and a dead handle would have surfaced first at the
  `FNum` read and ended the process with `FanctlError.connectionFailed`. It did not.

**There is no reconnect path in this binary, so the original handle is the only thing that could
have served those reads.** `Sources/fanctl/WatchCommand.swift:180` constructs exactly one
`SMCSensorProvider()`; the loop at `:65-66` calls `ListCommand.fetch(provider:)` on that same value
forever. `SMCSensorProvider` holds `let connection: SMCConnection`, and `SMCConnection` is an
`actor` — a reference — so even a struct copy shares one handle. `SMCSensorProvider.read(keys:)`
does call `try await connection.open()` on every tick (`Sources/SMCCore/SensorProvider.swift:258`),
but `open()` is `guard connection == 0 else { return }` (`SMCConnection.swift:155`): after the
first success it never re-runs `IOServiceGetMatchingService` or `IOServiceOpen`. The only writer of
`connection = 0` is `close()`, and no `close()` or `invalidate()` call exists anywhere in
`Sources/fanctl` or `Sources/SMCCore`. Nothing in either target registers for power notifications.
PR #198's reconnect-and-health work landed only under `Sources/AeolusHelper/` and was **not**
exercised by this capture.

One thing that must not be mistaken for a reconnect: `SMCFanEnumeration.enumerate` calls
`provider.isAvailable` on every tick, which is a fresh `IOServiceGetMatchingService` +
`IOObjectRelease` (`SMCConnection.isHardwareAvailable()`). It never calls `IOServiceOpen` and never
touches `connection`. What it does add is that the `AppleSMC` service was matchable on all 10,570
ticks.

**Nor were the readings cached.** Only metadata is cached here (see the note above `keyInfoCache`);
`read(_:)` unconditionally issues `READ_BYTES` for any key with `dataSize > 0`. `knownKeys` is
`nil` in this process, because `markDiscoveryComplete` is called only from `readAll()`, which
`watch` never calls — so no key was short-circuited. The warm cost is **7
`IOConnectCallStructMethod` round trips per tick** — `FNum` plus six fan keys — i.e. roughly
**74,000 round trips** over the capture, not "10,570 reads". `F0Ac` took **6,659 distinct values**
across those ticks.

A second, quieter result: every fan key's `dataType`/`dataSize` was already warm before the first
sleep, and every read after the seven transitions still decoded correctly, so the metadata cache
survived them here too. That is weaker than it sounds — nothing re-fetched the metadata to compare,
so a stale-but-still-correct cache and a genuinely stable one are indistinguishable in this data.

#### The claim boundary

What is established is narrow, and the narrowness is the point.

- **Established:** on `Mac16,5` / macOS 26.6.2, a read-only `io_connect_t` against `AppleSMC`
  remained usable across seven Deep Idle sleep/wake transitions inside a 1 h 29 min lid-closed
  window and 3 h 42 min of process uptime, and the first read *issued after* each wake completed
  successfully, within the same wall-clock second as the `pmset` wake line. The claim survives even
  counting only the one full `Wake … lid … UserActivity`, which followed a genuine 211 s
  suspension: n = 1 for a user-visible wake, n = 7 counting dark wakes.
- **Not established — a read in flight across a suspension.** Nothing here shows a read was ever
  *pending* when the machine slept, and an earlier draft of this finding claimed otherwise. Both
  timestamps are stamped after the read: `ListCommand.fetch` takes `now` as an `@autoclosure` and
  evaluates it at `ListCommand.swift:86`, after enumeration returns, and the shell's prefix is
  stamped after the line is printed. The loop spends ~1.00 s of each ~1.04 s cycle in `Task.sleep`
  (`WatchCommand.swift:74`), so the overwhelmingly likely state at each suspension is *between*
  reads, and 1 s timestamp resolution could not distinguish the two cases either way. A re-run that
  wants this answer needs a per-tick monotonic delta printed alongside `capturedAt`.
- **Not established — anything about the write path.** This handle carried no write authority. The
  helper's handle does, the helper's reconnect-and-health path (PR #198) was not exercised here,
  and nothing in this observation licenses removing or weakening it.
- **Not established — hibernate or standby**, a sleep longer than 899 s, battery power, a second
  process holding its own `AppleSMC` connection concurrently, or the "`ContinuousClock` advances
  across sleep" assumption in [ADR 0007](ADR/0007-safety-composition.md), which this capture did
  not sample at all.
- **Not established — that a full-length, status-0 reply is necessarily a fresh measurement.**
  `call()` guards the reply length and the status byte; a driver-level stale success would be
  indistinguishable from a live read. This does not threaten the connection result — the ioctl
  still succeeded on the handle — but it is the residual threat to the fan-stop finding below.
- **Not established — anything about Intel, M1, or M2 Macs, other macOS builds, or any other
  machine.** One machine, one session, not repeated.
  [HARDWARE-MATRIX.md](HARDWARE-MATRIX.md) is unchanged by this and still says `untested`
  everywhere it said `untested` before.

#### The fans stop in sleep and dark wake, and read a true 0 RPM for ~38 s after the lid opens

Nobody asked for this and it is the more consequential half. **2,904 of the 10,570 ticks read
`F0Ac = F1Ac = 0.0`** — and the set of ticks where fan 0 reads zero is *identical* to the set where
fan 1 does. There is not one tick in the file where only one fan reads zero.

Segmented by the `pmset` wakes, the zero readings form seven runs, each beginning at the exact
second of a wake:

| Zero run (UTC) | Ticks | Begins at | Note |
|---|---|---|---|
| 22:28:03 – 22:28:19 | 17 | DarkWake `wifibt` | 17 s, then spin-up |
| 22:43:47 – 22:44:33 | 46 | DarkWake `rtc` | the whole 45 s dark wake |
| 22:59:32 – 23:41:27 | 2,429 | DarkWake `rtc` | the whole ~42 min dark wake, charging 59% → 100% |
| 23:42:30 – 23:47:22 | 284 | DarkWake | the whole 291 s dark wake |
| 23:47:30 – 23:48:16 | 45 | DarkWake | the whole 45 s dark wake |
| 23:52:30 – 23:53:16 | 46 | DarkWake | the whole 45 s dark wake |
| 23:56:46 – 23:57:23 | 37 | **full Wake, lid** | 38 s at 0 RPM after the user opened the lid |

That segmentation is the `pmset` view, not a raw property of the log: in the NDJSON itself the zero
ticks form only **two** contiguous runs of rows — 17 ticks, then 2,887 ticks from 22:43:47 to
23:57:23 — because the sleep gaps contain no ticks at all to separate the runs. Both readings of
the same 2,904 ticks are true; the seven-run table is the one that carries meaning, and it is
derived rather than observed. The tick counts fall 0/1/87/9/2/1/1 short of each run's inclusive
span, in proportion to the same ~2–4% single-tick drop rate seen throughout the awake portion.

**The zero is specific to `F<n>Ac`, and the read did not fail wholesale.** On every one of the
2,904 zero ticks, `F0Mn`/`F1Mn` read **1350** and `F0Mx`/`F1Mx` read **5777** — identical to every
live tick. Across the entire 10,570-row file there is exactly one distinct
`(F0Mn, F0Mx, F1Mn, F1Mx)` tuple ever observed. So this is not a zeroed struct, not a defaulted
buffer, and not a failed call: the minimum and maximum keys kept returning their true constants
through the same replies on the same handle while the actual-RPM key alone read 0.

**The spin-up is a real ramp, and it replicated.** There is no reading anywhere in the file
strictly between 0 and 50 RPM on either fan — every value is exactly 0.0 or in the hundreds and
above, which is what a tachometer counting no pulses in its sampling window looks like. At the two
wakes where the fans came back, the first non-zero tick is ~109–110 RPM and the climb takes about
four seconds, overshooting the idle band before settling:

| | full lid wake (UTC) | `F0Ac` | `F1Ac` | | first dark wake (UTC) | `F0Ac` | `F1Ac` |
|---|---|---|---|---|---|---|---|
| last zero | 23:57:23 | 0 | 0 | | 22:28:19 | 0 | 0 |
| +1 s | 23:57:24 | **109.13** | **109.75** | | 22:28:20 | **109.64** | **110.13** |
| +2 s | 23:57:25 | 401.20 | 428.44 | | 22:28:21 | 499.07 | 501.43 |
| +3 s | 23:57:26 | 933.53 | 954.09 | | 22:28:22 | 953.71 | 974.08 |
| +4 s | 23:57:27 | **1635.56** | **1657.36** | | 22:28:23 | **1660.31** | **1682.13** |
| +5 s | 23:57:28 | 1519.71 | 1611.08 | | 22:28:24 | 1504.40 | 1609.79 |
| +6 s | 23:57:29 | 1332.81 | 1490.47 | | 22:28:25 | 1356.55 | 1487.87 |

That is roughly **410 RPM/s from rest** — about twice the 200 RPM/s cap `FanKit`'s `RampGovernor`
compiles in — with an overshoot of **up to ~21%** above idle before it damps back (fan 0: 1635.56 against
~1350; fan 1: ~13.5%, 1657.36 against ~1460; the first dark wake's replicate: ~23% and ~15%). **This is
Apple's own controller, not a step response to a write.** No write was issued, so it must never be
quoted as one; `ReclamationLimits`' statement that no step response has ever been observed on this
hardware remains true. It does mean that a control loop seeding a ramp from the *measured* speed
rather than from the last commanded target would start from 0 after a wake and spend 6.75 s at the
cap climbing to a speed the fan reaches on its own in about a second. `RampGovernor.step(from:)`
governs from the last commanded target, which this makes demonstrably the right choice.

**What is not known: whether anything targeted 0.** `F<n>Tg` was **not logged by this watch run** —
`SMCFanEnumeration` deliberately reads only `FNum`, `F<n>Ac`, `F<n>Mn`, and `F<n>Mx`. The only
target reading in evidence is a separate `fanctl dump --key` at 2026-09-06T00:00:03Z, minutes after
the fans had already spun back up, where `F0Tg`/`F1Tg` read 1350/1458 (raw `00c0a844` /
`0040b644`), alongside a `fanctl list` reading 1343/1460 RPM actual. Those two figures come from the
observer's own note and are **not** in the NDJSON; the watch's nearest tick reads
`F0Ac = 1342.47`, `F1Ac = 1453.38`, which corroborates without being the same sample. **Whether the
thermal manager drove `F<n>Tg` to 0 during the dark wakes, or left it at the idle value while the
motor was gated off downstream of it, is unknown**, and is the obvious thing to log on a re-run
([#58](https://github.com/blamechris/Aeolus/issues/58)).

**And a boundary on "physically stopped".** SMC reads alone cannot, in strict logic, separate a
rotor genuinely at rest from firmware substituting a canonical 0 for `F<n>Ac` in this power state.
No audio, external tachometer, or camera corroboration exists. What makes the substitution
explanation unparsimonious rather than disproven: the four-second ramp with overshoot, replicated
independently at two wakes with a first non-zero reading of ~109 RPM both times; the complete
absence of any value between 0 and 50; and `F<n>Mn`/`F<n>Mx` continuing to read their true
constants in the same replies. The honest form of the claim is that the fans **read a true 0 RPM
and behave in every respect like fans starting from rest** — not that a rotor was measured to be
still.

**Three consequences worth carrying out of this section**, all recorded here rather than acted on:

- A fan at rest reads exactly 0, so *any* commanded target is a 100% shortfall for tens of seconds
  after a wake. [SAFETY.md](SAFETY.md) §5's actual-versus-target check is report-only since
  [#119](https://github.com/blamechris/Aeolus/issues/119) and cannot reach a terminal action —
  which this observation retroactively supports with hardware evidence rather than the thin warm-up
  coupling §5 currently cites. The log line it does emit would nonetheless call a healthy fan "not
  reaching" its target. Tracked in
  [#212](https://github.com/blamechris/Aeolus/issues/212).
- The `pmset` shape — seven wakes per lid close, several under a minute, fans at rest at every one
  — is what any client policy about re-acquiring a lease on wake has to be designed against
  ([#211](https://github.com/blamechris/Aeolus/issues/211)), and what §4's per-cycle handback cost
  has to be measured against ([#209](https://github.com/blamechris/Aeolus/issues/209)).
- The capture sampled seven fan keys and **no temperature keys**, while the lease gate and §3 both
  depend on the critical sensors reading truthfully — including through a 42-minute dark wake with
  real dissipation and no airflow. Proving a read *succeeded* is not proving it is *plausible*
  ([#210](https://github.com/blamechris/Aeolus/issues/210)).

#### Still worth carrying from the version of this section that asked the question

The reason this mattered was never `fanctl watch`, which a user restarts if it exits. It is
`AeolusHelper`, which holds its own `SMCConnection` indefinitely across every sleep/wake cycle a
laptop goes through, and serves the app, `fanctl`, the control loop, and the safety supervisor from
that one connection. This result is encouraging for that case and does not settle it: the helper's
handle carries write authority, the helper is a root daemon receiving the
`IORegisterForSystemPower` notifications this capture did not involve, and PR #198's
reconnect-and-health path exists for failures this run never produced. Read it as "the fault this
was afraid of has zero observed instances on one machine", not as "the reconnect can go".

### IOKit sleep/wake delivery to a registered process — observed, one lid close (issues #209, #210)

> **[#209](https://github.com/blamechris/Aeolus/issues/209) inferred a delivery count from the
> `pmset` cadence above. The measurement contradicts the inference.** Seven machine sleeps
> delivered **one** `.willSleep`/`.didWake` pair — to an unprivileged process and to a root daemon
> alike. [SAFETY.md](SAFETY.md) § 4's handback runs once per lid close, not once per sleep cycle.

**Date:** 2026-09-16 04:16:44Z → 06:05:03Z (1 h 48 min). **Machine:** `Mac16,5`, Apple M4 Max,
macOS 26.6.2 (25G83), on AC for the whole capture, charge 92% → 100%. **Method:** two processes
registered for system power across one lid close, plus `pmset -g log` for ground truth:

- `power-observer` (`Tools/PowerObserver`), unprivileged, uid 501, PID 10996. Its `start` line
  records `helperLoaded` false — the helper below was run directly rather than installed as a
  launchd daemon, which is exactly what that field reports and why it is recorded.
- `.build/debug/AeolusHelper` under `sudo`, root, PID 11047, logging to the unified log under
  subsystem `dev.aeolus.AeolusHelper`. **This is the half `power-observer` cannot be**: an
  unprivileged process and a root daemon are not assumed to see the same count, they are captured
  separately and compared.

Lid closed 21:19:33 local (04:19:33Z), reopened 23:04:45 local (06:04:45Z) — local times
throughout this section are PDT, UTC−7, and the `pmset` log's own timezone. No write selector was
issued at any point — the
helper's own log records `controlPathNotBuilt` for the pre-sleep restore, which is this build
having no write path rather than a failure of one.

Running the built helper under `sudo` with no install and no Developer ID **works**, which row 14
asserted and nothing had executed: it logged `listening on com.blamechris.Aeolus.Helper` and ran
its startup reconciliation before serving.

The three captures (the `power-observer` NDJSON, the helper's unified-log NDJSON, and the `pmset`
sleep/wake log) are kept by the maintainer outside the repository.

#### Seven sleeps, one delivery

The machine did what the #68 capture said it would. `pmset -g log` for the lid-closed window,
local times (PDT, UTC−7) verbatim; add seven hours for UTC:

| Local | Event | Type |
|---|---|---|
| 21:19:33 | Sleep | `'Clamshell Sleep'` |
| 21:19:35 | DarkWake | Deep Idle, `wifibt` |
| 21:20:20 | Sleep | `'Maintenance Sleep'` (900 s) |
| 21:35:20 | DarkWake | `rtc/Maintenance` |
| 21:36:06 | Sleep | `'Maintenance Sleep'` (900 s) |
| 21:51:06 | DarkWake | `rtc/Maintenance` |
| 21:52:07 | Sleep | `'Maintenance Sleep'` (946 s) |
| 22:07:53 | DarkWake | `rtc/Maintenance` |
| 22:08:39 | Sleep | `'Maintenance Sleep'` (922 s) |
| 22:24:01 | DarkWake | `rtc/SleepService` |
| 22:35:04 | Sleep | `'Sleep Service Back to Sleep'` |
| 22:51:41 | DarkWake | `rtc/Maintenance` |
| 22:52:42 | Sleep | `'Maintenance Sleep'` (719 s) |
| 23:04:41 | DarkWake | `USB-C_plug` |
| 23:04:45 | **Wake** | DarkWake to FullWake, `Notification` |

Seven sleeps and eight wakes. What reached each registered process across all of it:

| Process | `kIOMessageSystemWillSleep` | `…WillPowerOn` | `…HasPoweredOn` |
|---|---|---|---|
| `power-observer` (uid 501) | 1, at 04:19:28.124Z | 1, at 06:04:45.833Z | 1, at 06:04:45.835Z |
| `AeolusHelper` (root) | 1, at 04:19:28Z | — | 1, at 06:04:45Z |

`power-observer`'s `stop` counts agree with its own `event` lines exactly — 1/1/1 — so the
one-line under-report window its README warns about did not occur here. The helper's equivalent is
§ 4's own `sleepIsComing` line, logged once, followed once by the wake line.

**The six maintenance sleeps delivered nothing to either process.** The one `willSleep` that did
arrive preceded the clamshell sleep by 5 s and was acknowledged in **62 µs**, against a
`SystemPowerLimits.acknowledgementBudget` of 5 s — roughly 80,000x inside it.

#### Why this is not a suspension artifact

A suspended process cannot receive a message, so "we saw nothing" and "nothing was sent" are the
same observation from inside the process — and that is the obvious way to be wrong about this
number.

The helper's log separates them. Its thermal-emergency supervisor logged at **every dark wake** —
21:19:37, 21:35:21, 21:51:08, 22:07:54, 22:24:03, 22:51:43, 23:04:43 — so the helper was
demonstrably awake and running 44 s before the 21:36:06 maintenance sleep, and logged nothing for
it. Two independent processes, one unprivileged and one root, both provably alive across the
cycles, both recording one pair.

#### § 4's exposure is one per lid close

#209's arithmetic — a durable `.restoreToAutomaticFailed` earned on "the order of 30 independent
chances across an overnight lid-close" — rests on the inference this capture replaces. The handback
path runs **once per lid close**, and `SystemPowerLimits.acknowledgementBudget` is spent once
rather than four times an hour.

The correction runs in the safe direction, and it does not retire the multi-cycle test #209 asks
for: one helper process outlives many lid closes, so state accumulating across cycles is still
worth asserting. The cycles are simply rarer than the `pmset` cadence implied.

#### The critical sensors are unreadable during a dark wake, not wrong

[#210](https://github.com/blamechris/Aeolus/issues/210) asks whether the curated critical keys read
*truthfully* during a dark wake, the feared composition being reads that succeed and are false.
This capture sampled no sensor values — `power-observer` never touches the SMC — but the helper's
own supervisor did, and logged the same pair seven times, once per dark wake:

> `Thermal emergency cycle could not read a critical temperature:`
> `criticalTelemetryUnavailable(requestedKeys: 34)`

followed roughly a second later by `34 curated key(s) answering again after a run of unreadable
cycles`. So on this machine, during a dark wake, the 34-key critical read **fails** rather than
returning a plausible-but-stale value. That is the failure mode § 5 already treats as divergence,
and it is the safer of the two outcomes #210 contemplates.

**This narrows #210; it does not close it.** One lid close, on one machine; no temperature *values*
were recorded for comparison against a pre-sleep baseline; and "unreadable here, this time" is not
"never false anywhere". Row 13 stays open for a capture that samples the values themselves.

#### The monotonic clock loses the whole sleep

`power-observer` writes a heartbeat carrying both clocks once a second, which makes each suspension
window measurable. Six gaps, one per maintenance sleep:

| Gap (UTC) | Wall clock | `DispatchTime` monotonic |
|---|---|---|
| 04:20:21 → 04:35:21 | 899.8 s | 1.0 s |
| 04:36:08 → 04:51:07 | 899.4 s | 1.0 s |
| 04:52:08 → 05:07:54 | 945.6 s | 1.0 s |
| 05:08:40 → 05:24:01 | 921.6 s | 1.1 s |
| 05:35:05 → 05:51:42 | 996.7 s | 1.0 s |
| 05:52:44 → 06:04:42 | 718.0 s | 1.0 s |
| **Total** | **5,381.1 s** | **6.1 s** |

The monotonic clock lost 5,375 s — 90 minutes of a 108-minute capture.

**This is not row 12, and must not be read as it.** `power-observer` samples
`DispatchTime.now().uptimeNanoseconds`, which is `mach_absolute_time` — the clock family
`SuspendingClock` is built on. [ADR 0007](ADR/0007-safety-composition.md)'s assumption row names
**`ContinuousClock`**, a different clock with different documented behaviour across sleep, and
nothing in this capture samples it. What this measures is the *stake* rather than the answer: a
suspending clock loses essentially the entire sleep, so anything resting on one would age by one
second across an 899 s maintenance sleep. Row 12 stays open, and now has a number attached to why
it matters.

### Per-round-trip SMC latency on Mac16,5 — idle and contended (issue #296)

> **[#296](https://github.com/blamechris/Aeolus/issues/296) asks how long one
> `IOConnectCallStructMethod` round trip takes, so that
> [ADR 0012](ADR/0012-a-round-trip-that-does-not-return-ends-the-helper.md)'s wedge bound D can
> come from a measurement. Four runs are in: idle (paced), idle back to back, contended by one
> `fanctl` walker, and contended by three. The slowest of 912,000 timed reads took 11.45 ms, and
> no read failed or hung.** The dark-wake and first-read-after-wake conditions are not measured,
> H2 is not run, and D is not set. #296 stays open for those. **"Idle" means no Aeolus build
> or walker was running, not that nothing else used the SMC:** two processes of the Macs Fan
> Control tool were running for every run (process list only, never inspected): the app, since
> 2026-10-04 04:17 UTC, and its privileged helper, since 2026-10-03 16:57 UTC, two minutes after
> boot. A fan-control tool reads fan speeds, so another SMC client was very likely present
> throughout; that is an inference, not an observation.

**Date:** 2026-10-07 (the two contended runs between 22:29 and 22:37 UTC). **Machine:**
`Mac16,5`, Apple M4 Max, **macOS 27.0.1 (Build 26A434)**, as every capture's `start` record and
`sw_vers` report. That is not the 26.6.2 (25G83) of the other observations in this file: these are
the first observations here on this major version. One machine, one session; none of this
generalises to any other Mac, and [HARDWARE-MATRIX.md](HARDWARE-MATRIX.md) is unchanged and still
says `untested` everywhere it said `untested` before. **Method:** `smc-sampler --latency`
(`Tools/SMCSampler`), built from `main` at `579d1c2` in the release configuration and run from the
repository root; the contended runs used a release `fanctl` built from the same commit. Each timed
read is one `provider.read(keys:)` call on a key whose metadata an untimed warm-up read had already
cached, so it is one `READ_BYTES` call and one `IOConnectCallStructMethod` (one key per read, the
tool's default `F0Ac`). Durations are on `SuspendingClock`, the clock ADR 0012 I3 ages a call on.
Every maximum below is `maxAllReadsSuspendingNanoseconds`: the maximum over reads of **every**
status, failures included. Percentiles are nearest-rank over completed round trips. **No read
failed in any run.** **No write selector was issued at any point**; the tool has no route to the
write path.

The raw NDJSON captures are kept by the maintainer outside the repository — a capture is not
source — so this section records their summaries, not the captures.

| Run | Reads | p50 | p99 | p99.9 | p99.99 | max | Machine state |
|---|---|---|---|---|---|---|---|
| **1** — idle, paced at `--interval=0.05` (the idle row) | 12,000 | 0.451 ms | 1.168 ms | 2.226 ms | 10.025 ms | 11.453 ms | Quiet: no build (one Swift process seen in 1 of 337 two-second samples, at the first second); load average ≤ 3.7 |
| **1b** — idle, back to back | 100,000 | 0.190 ms | 0.841 ms | 0.940 ms | 1.755 ms | 4.332 ms | Quiet: no build; load average ~3.1 |
| **2** — contended, one walker: back to back while one `fanctl sensors` loop walked the key table (112 walks in 139 s) | 400,000 | 0.327 ms | 1.014 ms | 1.497 ms | 2.359 ms | 11.330 ms | No Swift build process in any 2 s sample; load average ≤ 4.44, decaying from the build of the binaries that preceded it. 8 reads over 5 ms, 60 over 2 ms |
| **2b** — contended, three walkers at once (four contenders with the sampler): 339 walks in 262 s, each about 2–3 s | 400,000 | 0.619 ms | 1.466 ms | 2.277 ms | 3.662 ms | 10.071 ms | No Swift build process in any 2 s sample; load average ≤ 3.42 |

"Quiet" means no build was running, not an unloaded machine: the load average was about 3 and at
most 3.7. Two earlier runs are not in the table. A paced run taken while a build ran for about 75%
of it (12,000 reads, max 5.485 ms) is superseded by run 1 and is mentioned only as context. A
first contended run with one walker (400,000 reads) is **discarded as a measurement**: a light
build overlapped its last 37 s, and its maximum and most of the reads above its p99.99 fell inside
that window, so its tail cannot be attributed to the walker. Run 2 is a clean rerun of it; run 2b
adds two more walkers.

#### The quiet paced run has the worst p99.99; contention leaves the worst read near 11 ms

Run 1's p99.99 (10.0 ms) is far above any other run's (1.76, 2.36 and 3.66 ms). With 12,000 reads
it is the second-largest read (nearest rank 11,999), so it is a single event, not a tail estimate.
Its maximum (11.45 ms) is close to the one-walker run's (11.33 ms), which has 400,000 reads. The
body of the paced run is slower too: p50 0.451 ms against 0.190 ms back to back. The reads that
follow an idle gap are slower, which is consistent with a cold start (a cold CPU and a cold task
wake-up) and with the one earlier, smaller run the tool's README records (p50 400 µs paced against
201 µs back to back). **This does not isolate the cause**: the timed span contains the Swift around
the call and the task's wake-up, and nothing here separates them from the kernel round trip.

Within run 1, 386 of 12,000 reads exceeded 1 ms and 16 exceeded 2 ms. Only three exceeded 5 ms, at
+178 s, +338 s and +518 s into the run, taking 11.5, 10.0 and 8.6 ms. They are 160 s and 180 s
apart, so roughly every three minutes, which looks like periodic system activity. **Three events
cannot establish a period, and the cause is not established.**

#### What contention did and did not do

Runs 2 and 2b are run 1b's loop with walkers beside it. Run 1b has a quarter of their reads, so its
maximum and p99.99 are not directly comparable with theirs. The median moves most: 0.190 ms
uncontended, 0.327 ms (1.7×) with one walker and 0.619 ms (3.3×) with three. The p99.9 moves from
0.940 ms to 1.497 ms and 2.277 ms. The worst read stays near 11 ms: 11.330 ms with one walker and
10.071 ms with three, against 11.453 ms for the idle paced run. The walkers slowed too, from about
1.2 s per walk (one walker: 112 walks in 139 s) to about 2–3 s (three walkers: 339 walks in
262 s, about 113 each). Contention slowed the walks and the median read, and nothing hung.

The reads that stand out are few, and some come in short bursts. Run 2 had 8 reads over 5 ms and
60 over 2 ms; its slowest were 11.33 ms at +111.03 s (with a 5.63 ms read 25 ms later) and
8.87 ms at +51.03 s (with a 5.82 ms read 29 ms later). Run 2b had 12 reads over 5 ms; its slowest
two, 10.06 and 10.07 ms, sit in a burst of four between +226.571 s and +226.602 s, and the next is
7.64 ms at +258 s. In run 2b, 8 of the 9 reads over 5 ms that are *not* in that burst fell
0.20 ± 0.02 s past a whole second of the run's own clock (+53.205, +89.216, +105.198 s, …), which
points at a once-a-second source in phase with the run. It is not the tool's heartbeat, which
fires about 0.01 s past the second; the source is not established. One candidate, untested: the
other fan-control tool running throughout (see the summary above) very likely reads the SMC, and
a periodic reader would contend in exactly this shape. No Swift build was running in
either run.

The idle rows are therefore "idle of Aeolus, with another fan-control tool very likely reading
the SMC". Whether the worst round trip is larger or smaller without it **is not measured**, and it
cannot be assumed: the worst read here did not follow contention (11.453 ms idle paced against
11.330 and 10.071 ms contended). A run with both of that tool's processes stopped is the clean
idle row, and it has not been taken; quitting the app alone may leave its helper running.

#### The worst round trip, and what it bounds

The worst round trip in any condition was **11.453 ms** (run 1, idle paced); the worst under
contention was 11.330 ms (run 2, one walker). ADR 0012 requires D to be at least 100× the observed
maximum, which on this evidence alone is **1.15 s**. The ADR's expected D of about 5 s is about
**437×** that maximum. **No slow or hanging call was observed in runs 1, 1b, 2 or 2b.**

That is a provisional lower bound on D from two of the four conditions #296 asks for (idle, and
contended by `fanctl` walks), not a value for D. The two conditions not yet measured include the
dark wake, in which the helper's 34-key critical read was already seen to fail (see the #209/#210
section above), so the absence of a slow call here says nothing about it.

Every figure is an **upper bound on the round trip**, never an underestimate: the span includes
the Swift around the call and the task's wake-up (the tool's README says so). That is the
direction that cannot make D too tight; it can only make a D derived from it looser than the
round trip itself requires.

#### Disagreement — #296 says contended walks take 22–24.9 s; `fanctl sensors` walks took about 1–3 s

[#296](https://github.com/blamechris/Aeolus/issues/296) says contended `fanctl` walks "have
measured 22–24.9 s here". On 2026-10-07, with release builds of `fanctl`, a `fanctl sensors` walk
took about 1–2 s: the one-walker rerun made 112 back-to-back walks in 139 s (about 1.2 s each on
average), and the discarded first run made 117 in 145 s, two of which took 3–4 s (walk times there
are whole-second timestamps). With three walkers at once each walk took about 2–3 s. The figure the
issue attaches to a `fanctl` walk is about an order of magnitude above anything observed here,
**including under three-way contention**, so contention among `fanctl` processes does not by
itself explain it.

Where the figure comes from, read from the repository's history (no run in this session reproduced
it; run 2b approximates its workload, below):

- **24.9 s** first appears in commit `14e2bf4` (E2.3, #94, 2026-08-02), in the header comment of
  `Tests/AeolusHelperTests/HelperHardwareTests.swift`: run in parallel, "three concurrent
  `readAll()` enumerations against the same SMC turned a 5.9 s cold discovery into 24.9 s and a
  0.35 s warm snapshot into 0.89 s". That is the helper's discovery walk, inside a test process,
  with two other walks running at once.
- **22.0 s** first appears in commit `6ddbb46` (#193, 2026-09-05), in the same file: the first
  snapshot of the composed helper, run in a sibling suite, took 22.0 s against 3.3 s when run
  inside the serialised suite. The comment does not say how many walks were running.
- It then spread as a property of "a contended walk".
  `SMCReadScheduler.longestContendedDiscoveryWalk` (24.9 s, in `f22086f`, #290, 2026-09-20)
  keeps the three-concurrent-walks wording in its own comment. #292 restates it as "contended
  walks at 22–24.9 s", #296 as walks that "have measured 22–24.9 s here" against a contended
  `fanctl` walk, and `Tools/SMCSampler/README.md` (`83f58e6`, 2026-10-07) as "a walk takes
  22–24.9 s" for `fanctl sensors`.

**The most likely reading is that the figure was never a measurement of a `fanctl sensors` walk.**
The history shows where the two numbers were written down, which is test-suite comments about the
helper's discovery walk with other walks running concurrently. That nobody ever measured a
`fanctl` walk at that length is an **inference** from those comments, not something the history
states. Several factors could account for the gap, and none was isolated:

- **Build:** the figures come from `swift test`, which builds debug unless told otherwise, and
  today's walks ran from a release `fanctl` (confirmed for runs 2 and 2b). Whether the earlier runs
  were debug is not recorded.
- **macOS version — a live candidate, not ruled out:** the 22.0 s figure was recorded on 26.6.2,
  and today's walks ran on 27.0.1 (26A434). The build the 24.9 s figure was taken on is not
  recorded (the machine ran 26.5.2 on 2026-07-25 and 26.6.2 by 2026-08-20).
- **The helper's own discovery path:** the old figures come from the helper's read path (its
  scheduler and read-only authority, which `HelperHardwareTests` exercises), not from `fanctl`.
  That `fanctl sensors` and the helper's discovery walk cost the same is an inference too, and it
  was not tested here.
- **Host load and cache state:** [#227](https://github.com/blamechris/Aeolus/issues/227) recorded
  the same suite's cold snapshot at 13.6 s and its warm one at 14.9 s under host load from other
  builds, which runs 2 and 2b did not apply. The 5.9 s figure is a cold SMC key cache and 2.2 s a
  warm one ([ADR 0006](ADR/0006-single-smc-reader.md), macOS 26.5.2); today's 1–2 s is below even
  the warm figure, which the cache state alone does not explain.

Runs 2 and 2b **approximate** the original workload and do not reproduce it. Three walkers beside
the sampler are four contenders, in separate release processes, where the originals were
concurrent suites of one debug test process. The contended rows above must not be read as having
covered the original workload.

#### The claim boundary

- **Established:** on `Mac16,5` / macOS 27.0.1 (26A434), in one session on 2026-10-07, 912,000
  timed one-key `READ_BYTES` round trips across four runs had a worst case of 11.45 ms, none
  failed, and none was slow or hanging.
- **Not established — comparability with the 26.6.2 observations.** These are the first
  observations in this file on macOS 27.0.1. A difference from an earlier observation, in latency
  or in anything else, is not separated from the OS change.
- **Not established — dark-wake failing reads, and the first read after a wake** (conditions 3 and
  4). They need one attended lid close and have not been taken.
- **Not established — H2.** `kill -9` of the helper mid-walk, and the order in which launchd starts
  the successor, need an installed helper and have not been run.
- **Not established — anything about a write.** This measures a read selector. ADR 0012's D bounds
  every stamped round trip, so a write selector's latency still needs measuring when E4 can issue
  one (H3).
- **Not established — the cause of the slow reads** in run 1 (three over 5 ms), run 2 (eight) or
  run 2b, or whether the cold-start explanation for the paced run's tail is the right one.
- **Not established — any other key, any other load, any other machine.** One key, one session,
  not repeated. A wedge has still never been observed, so this says what normal looks like and
  nothing about what a wedge looks like.

---

## Sources

To be expanded as they are consulted. Each entry records what was taken from it and under
what licence.

| Source | Used for | Licence |
|---|---|---|
| `agoodkind/macos-smc-fan` | Research write-up on the M3+ unlock sequence | To be confirmed before any adaptation |
| `exelban/stats` issue #2928 | Community discussion of the `0x82` rejection | Discussion only, no code |
| `raminsharifi/MacFanControl` | Prior art on the Apple Silicon path | To be confirmed before any adaptation |
| `tw93/Mole` issue #1119 | Community discussion of fan control on recent silicon | Discussion only, no code |
| `smcFanControl` (hholtmann) | Prior art on the Intel path | GPL — compatible with this project |
| [Asahi Linux SMC documentation](https://asahilinux.org/docs/hw/soc/smc/) | Independent, clean-room hardware reverse-engineering corroborating the little-endian-with-quirks model behind ADR 0003, naming `#KEY`/`B0RM`/`VP3b` specifically, documenting `VP3b` as byte-reversed on M1-era hardware (the reason `flt`/`ioft` are no longer assumed unconditionally little-endian), and (for issue #52) noting that `rLD0`-class keys accept a `0x00000001`/`0x00ffffff` read payload where a plain read is rejected | Documentation consulted, no code adapted |
| [VirtualSMC](https://github.com/acidanthera/VirtualSMC/blob/master/VirtualSMCSDK/kern_vsmcapi.hpp) | Documents attribute bit `0x04` as `ATTR_ATOMIC` on Intel, which is why ADR 0003's byte-order rule is scoped to the modern interface only | Documentation consulted, no code adapted |
| [VirtualSMC — `VirtualSMCSDK/AppleSmc.h`](https://github.com/acidanthera/VirtualSMC/blob/master/VirtualSMCSDK/AppleSmc.h) | Names attribute bit `0x10` as `SMC_KEY_ATTRIBUTE_FUNCTION`, and result codes `0x82`/`0x89`/`0xc7`/`0xcb` as `SmcBadCommand`/`SmcBadArgumentError`/`SmcDeviceAccessError`/`SmcUnsupportedFeature` — the reference for issue #52's function-key finding. Also, at `b5c62c2` ([L149](https://github.com/acidanthera/VirtualSMC/blob/b5c62c2311540c529c00996d0d9cec33f8e571c9/VirtualSMCSDK/AppleSmc.h#L149)), `SmcCmdWriteValue = 0x11` in the `SMC_COMMAND` enum (L147-L165) that sits beside the header's `SMC_PORT_OFFSET_COMMAND` and `SMC_MMIO_OFFSET_COMMAND` register definitions: the SMC-side command protocol, not the macOS user-client ABI, so it states no `data8` code and neither supports nor conflicts with 6 | Documentation consulted, no code adapted |
| [`exelban/stats` — `SMC/smc.swift`](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L36-L44) (read at `ea74107`) | The user-client command codes: `enum SMCKeys: UInt8` gives `kernelIndex = 2` (the method index), `readBytes = 5`, `writeBytes = 6`, `readIndex = 8`, `readKeyInfo = 9`. Each is assigned to `SMCKeyData_t.data8` before the `IOConnectCallStructMethod` call ([`readIndex` L338](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L338), [`readKeyInfo` L653](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L653), [`readBytes` L668](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L668), [`writeBytes` L693](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L693)). A source for the write command code 6 and the read command codes 5, 8 and 9; it agrees with the smcFanControl row below, and the two were not shown to be independent. Also a source for the write request's field usage: `write(_:)` ([L692-L695](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L692-L695)) sets `key`, `data8`, `keyInfo.dataSize` and `bytes`, and treats a non-zero reply `result` as failure ([L709](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/SMC/smc.swift#L709)) — see "The write request's field usage is documented, not observed either" | MIT: the repository's [`LICENSE`](https://github.com/exelban/stats/blob/ea74107ca4012312818d31120461776fb9451780/LICENSE) is the standard MIT text with the line "Copyright (c) 2019 Serhiy Mytrovtsiy". The file's own header carries only a copyright line. Constants and field usage read; no code adapted |
| [`hholtmann/smcFanControl` — `smc-command/smc.h`](https://github.com/hholtmann/smcFanControl/blob/e1bd672bcd2d72eddff9b6da7b9cae38e35c4206/smc-command/smc.h#L35-L42) (read at `e1bd672`) | The same codes as `#define`s: `KERNEL_INDEX_SMC` 2 (the method index), `SMC_CMD_READ_BYTES` 5, `SMC_CMD_WRITE_BYTES` 6, `SMC_CMD_READ_INDEX` 8, `SMC_CMD_READ_KEYINFO` 9 (also `SMC_CMD_READ_PLIMIT` 11, `SMC_CMD_READ_VERS` 12). `smc.c` uses `SMC_CMD_WRITE_BYTES` as `data8` in [`SMCWriteKey2`](https://github.com/hholtmann/smcFanControl/blob/e1bd672bcd2d72eddff9b6da7b9cae38e35c4206/smc-command/smc.c#L462). A second source for the write command code 6 and the read command codes 5, 8 and 9, not shown to be independent of the Stats row. Also the source for the write request's layout: `SMCWriteKey2` ([`smc.c` L461-L464](https://github.com/hholtmann/smcFanControl/blob/e1bd672bcd2d72eddff9b6da7b9cae38e35c4206/smc-command/smc.c#L461-L464)) sets `key`, `data8`, `keyInfo.dataSize` and `bytes`, and the `SMCKeyData_t` declaration ([`smc.h` L77-L113](https://github.com/hholtmann/smcFanControl/blob/e1bd672bcd2d72eddff9b6da7b9cae38e35c4206/smc-command/smc.h#L77-L113)) puts them at offsets 0, 42, 28 and 48, checked here with `offsetof` — see "The write request's field usage is documented, not observed either". The header credits "Copyright (C) 2006 devnull" and "Portions Copyright (C) 2013 Michael Wilber" | GPL v2: the repository's [`LICENSE`](https://github.com/hholtmann/smcFanControl/blob/e1bd672bcd2d72eddff9b6da7b9cae38e35c4206/LICENSE) and `smc-command/LICENSE` are the GPL v2 text, and the `smc.h` header grants it "or (at your option) any later version". Constants, field usage and the struct's layout read; no code adapted |

**Before adapting code from any of these**, confirm the licence, record it above, and
attribute it in the source file. Reading a project's documentation and reimplementing from
the described behaviour is not adaptation; copying its implementation is, and carries its
licence with it.
