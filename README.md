# dvcc-multi-vebus-allocator

A patch for Victron's `dbus-systemcalc-py` (the DVCC logic on a GX device) that **shares the BMS charge current limit between several independent VE.Bus systems** instead of sending the full limit to each one.

> **Status: experimental.** Running on one site (two MultiPlus-II units, one Cerbo GX, a Seplos BMS on CAN) since 2 December 2026. It is not made, endorsed or supported by Victron Energy. It replaces two files on the GX's root filesystem. Read the [safety notes](#safety-notes) before you install anything.

## The problem

With `DvccControlAllMultis = 1`, systemcalc 2.255 writes the **same** charge-current remainder to `/BatteryOperationalLimits/MaxChargeCurrent` (BOL) of every VE.Bus system. Upstream commit `557061d` added this for a genset-plus-grid setup. Its message says "No balancing is done" and "This is NOT meant for use with both Multis connected to the grid."

If you have two Multis that are each their own VE.Bus system, on separate AC inputs and charging one battery, each charges as if it were alone. During the taper the battery gets up to about **twice** the BMS charge current limit (CCL). On the author's system, over 12 measured taper nights, stock behaviour put **59 Ah above the CCL**, with peaks up to 146 A.

Turning `DvccControlAllMultis` off is not a fix. A Multi whose BOL is not refreshed times out after five minutes, and then stops charging **and inverting**.

## What the patch does

It takes the remainder `R` (the CCL after solar and other DC sources) and splits it between the eligible units:

- each unit gets an equal "water-filled" share of `R − margin`, capped at its own charger limit (`/Dc/0/MaxChargeCurrent`); whatever one unit cannot use goes to the others;
- a unit with no AC input connected gets nothing, and its share moves to the other;
- falling limits are applied at once, and rising limits are only granted into headroom that no recent higher command can still be using;
- a unit that drops off D-Bus keeps its last command reserved for longer than the five-minute BOL timeout, so its possible continued charging is never handed to another unit;
- a unit measured charging more than it was commanded has the excess taken out of the others' share;
- if anything in the allocation code raises, it falls back to an equal split within the budget, never to duplication;
- a single Multi, or `Mode = 0`, keeps the stock behaviour exactly.

**Every per-unit command is at most `floor(R − margin)`, on every code path including the exception fallbacks.** Stock sends `R` to each unit, so the patch cannot command more than stock does. The margin defaults to 5 A and is a setting.

It publishes `/Dvcc/MultiAllocation/{Version, State, Budget, Allocated, Eligible, Detail}` on `com.victronenergy.system`. Details are in [docs/DESIGN.md](docs/DESIGN.md).

## Who it is for

**Helps:** two or three separate VE.Bus systems on **one** GX device, sharing a BMS-managed battery with DVCC on, with or without the ESS assistant.

**Does not help:**

- Multis with no GX device, because nothing feeds them a CCL.
- Several Multis in **one** VE.Bus system (parallel or three-phase). The master already shares the current there.

## Results so far

Replaying 12 recorded overnight tapers from one site through a model of the plant, calibrated against stock behaviour ([docs/EVIDENCE.md](docs/EVIDENCE.md)):

| 12 taper nights | Excess above CCL | Peak above CCL | Delivered / permitted |
|---|---:|---:|---:|
| Measured on site, stock, two Multis | 59.3 Ah | 146 A | 106.5 % |
| Simulated stock (validates the model) | 63.3 Ah | 146 A | 110.9 % |
| Reference: one Multi under stock DVCC (Victron's designed case) | 3.5 Ah | 45 A | 101.3 % |
| **This patch, replayed** | **1.4 Ah** | 40 A | 98.8 % |

![Excess charge above the BMS limit over 12 nights](evidence/excess-above-ccl.svg)

**First live night (3 December 2026):** both units charged at about 125 A each, then stepped down evenly (140 → 112 → 54 → 9 A per unit) as the CCL tapered, and the pack reached 100 %. The excess above the CCL was about **0.3 Ah** (5 s samples) with one 17.5 A peak sample. The replay had predicted about 0.1 Ah and peaks under 40 A.

That is **one night on one system**. Treat these numbers as promising, not proven. Section "Limitations" in [docs/EVIDENCE.md](docs/EVIDENCE.md) says what they do not show.

## Supported firmware

The kit is pinned to **Venus OS v3.80~33 with dbus-systemcalc-py 2.255** and refuses to act on anything else. This is deliberate: it never patches an image it has not been checked against. The patch also applies to upstream master at 2.266 in the test suite, but there is no installable kit for it yet. Porting to a new release means producing a new payload and pin set (`kit/pins.sh`).

## Safety notes

1. **Unsupported modification.** You are replacing `delegates/dvcc.py` and adding `delegates/multichargeallocation.py` under `/opt/victronenergy/dbus-systemcalc-py`. Victron's support will reasonably ask you to remove it first.
2. **A firmware update silently restores stock behaviour,** which means duplication returns. A boot hook re-applies the patch only on the same pinned image, and otherwise refuses and records why in `/data/dvcc-mca/status`. Watch for `/Dvcc/MultiAllocation/Version` disappearing.
3. **The bound is on what the GX commands, not on what a unit does.** If a unit ignores its BOL, a command is lost, the CCL goes stale, or a DC source is invisible to Venus, no software on the GX can see it. [docs/FAILURE-MODES.md](docs/FAILURE-MODES.md) lists twenty faults and which ones need something independent. The author runs a separate guard that can inhibit a charger; you should think about the equivalent for your own system.
4. **Never turn `DvccControlAllMultis` off** to roll back. See [docs/ROLLBACK.md](docs/ROLLBACK.md).
5. **Read the scripts first.** They are short. Try the offline test (`kit/test-kit.sh`) before the real thing.

## Install

Copy the `kit/` directory to the GX (for example under `/data`) and, as root in that directory:

```bash
./install.sh --reason "short note for the log" --restart
./verify.sh
```

`install.sh` checks the Venus version, systemcalc version and the hashes of the original files, backs the originals up under `/data`, installs the two files, and adds a boot hook to `/data/rc.local`. `verify.sh` only reads.

## Uninstall

Stock behaviour is not a safe resting state (see above), so `restore.sh` makes you acknowledge that:

```bash
./restore.sh --reason "short note for the log" --second-charger-inhibited --restart
# or, accepting duplicated charge-current limits on the record:
./restore.sh --reason "short note for the log" --accept-duplicated-ccl --restart
```

## Settings

| Setting | Default | Meaning |
|---|---:|---|
| `/Settings/DvccMultiAllocation/Mode` | 1 | 1 = allocate, 0 = stock behaviour |
| `/Settings/DvccMultiAllocation/MarginCurrent` | 5 A | Budget is `floor(R − margin)` (0–50) |

## Tests

- Patched systemcalc suite on 2.255: **419 pass** (350 stock tests unchanged, 41 allocator unit and property tests, 28 DVCC integration tests).
- On upstream 2.266: 428 of 429 pass. The one failure asserts the stock duplicated limit, which is the behaviour this patch changes.
- `kit/test-kit.sh`: 20 of 20 pass in a sandbox with a fake GX root.

See [docs/TESTING.md](docs/TESTING.md) for what is and is not covered.

## Feedback wanted

Reports from other setups are the most useful thing right now: two or three separate VE.Bus systems on one GX, other BMS types, other firmware. Please open an issue with your topology and what you saw. The patch has been run with two units only.

## Licence and credit

MIT, the same licence as the upstream project. `delegates/dvcc.py` is Victron Energy's work with a small hook added; see [LICENSE](LICENSE) for both copyright notices. This project is not affiliated with Victron Energy.
