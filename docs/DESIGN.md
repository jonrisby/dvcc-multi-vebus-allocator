# Design

Based on Victron's `dbus-systemcalc-py` 2.255 (upstream commit `c7ca5a8`).

Patch: [`patch/dvcc-multi-allocation-v2.255.patch`](../patch/dvcc-multi-allocation-v2.255.patch) (`delegates/dvcc.py` +203/−6 lines, new `delegates/multichargeallocation.py` of 483 lines). Patched file hashes are pinned in `kit/pins.sh`.

## Structure

```text
delegates/multichargeallocation.py   pure Python, no D-Bus, time supplied by caller
    MultiChargeAllocator.allocate(now, remainder, views) -> {service: amps}
    MultiChargeAllocator.restrict(now, reduction)        -> {service: amps}   only lowers
    MultiChargeAllocator.zero_all(now)                   -> {service: 0}
    MultiChargeAllocator.status()                        -> dict for /Dvcc/MultiAllocation/Detail
    UnitView(service, connected, ac_connected, dc_current, bol, ram_limit)

delegates/dvcc.py                    adapter: views from D-Bus, writes BOL, settings, status
```

Keeping the policy in a pure module means it can be property-tested without D-Bus, and the DVCC change stays a thin adapter at the single BOL write point.

## Changes to `dvcc.py`

| Location | Change |
|---|---|
| Imports | `json`, `logging`, `floor`, `delegates.multichargeallocation as mca` |
| `Dvcc.__init__` | Allocator instance, 1 s clock, active flag, CCL reference, BMS-lost latch |
| `get_settings` | `/Settings/DvccMultiAllocation/Mode` (default 1, range 0–1) and `/MarginCurrent` (default 5 A, 0–50) |
| `set_sources` | Status paths `/Dvcc/MultiAllocation/{Version, State, Budget, Allocated, Eligible, Detail}` |
| `device_added` (battery) | `track_value(service, '/Info/MaxChargeCurrent', _mca_ccl_changed)`: the event path |
| `_on_timer` | `_mca_clock += 1` each second. Inside the stock BMS-lost branch: `_mca_on_bms_lost()` (one shot), then the stock early return. The latch clears when the BMS is back. |
| `_update_multi_currentlimits` | `allocation = _mca_allocate(mcc)`. The primary BOL gets `allocation[primary]`; each secondary gets `allocation[service]`. With `None` (stock path), behaviour is byte-for-byte as before. The RAM line `max(RAM, mcc)`, DCL, CVL and battery low voltage are unchanged. |
| New `_mca_*` methods | `_mca_views`, `_mca_enabled`, `_mca_publish`, `_mca_allocate` (guarded), `_mca_allocate_unguarded`, `_mca_effective_ccl`, `_mca_ccl_changed`, `_mca_on_bms_lost` |

### When the allocator is active

`Mode == 1` **and** `DvccControlAllMultis == 1` **and** more than one VE.Bus system is present or still tracked (a lost unit keeps it engaged during its reservation). Otherwise the stock path runs, `State = 0`, and the stock tests pass unchanged. A single Multi is never affected.

### Status paths (`com.victronenergy.system`)

| Path | Meaning |
|---|---|
| `/Dvcc/MultiAllocation/Version` | `1`. Published whenever the patch is loaded. Its absence means the patch is not running; an external watchdog can key on this. |
| `/Dvcc/MultiAllocation/State` | 0 stock path, 1 active, 2 BMS lost (zeroed once), 3 exception fallback |
| `/Dvcc/MultiAllocation/Budget` | `floor(R − margin)` in A |
| `/Dvcc/MultiAllocation/Allocated` | Sum of the commands in A (≤ Budget) |
| `/Dvcc/MultiAllocation/Eligible` | Units able to charge |
| `/Dvcc/MultiAllocation/Detail` | JSON per unit: command, target, eligible, donating, lost, exposure, foreign; plus held |

## Allocator rules

The rules are listed in the header of `delegates/multichargeallocation.py`. Constants, each justified in the module:

| Constant | Value | Basis |
|---|---:|---|
| `MARGIN_A` | 5 A | Margin frontier and the single-Multi reference ([EVIDENCE.md](EVIDENCE.md)). It is also a setting. |
| `SETTLE_S` | 15 s | Measured 2 s delay + 4 s τ, about 3τ after delivery, plus up to 3 s of cycle phase |
| `LOST_RESERVE_S` | 330 s | VE.Bus BOL timeout of 5 minutes, plus 30 s |
| `ACTIVE_CURRENT_A` | 2 A | A unit charging more than this counts as able to charge even if its AC flag says otherwise |
| `DONATE_GAP_A / AFTER_S / RESERVE_A / RESERVE_FRACTION / STEP_A`, `RECLAIM_GAP_A` | 8 A / 30 s / 5 A / 15 % / 5 A, 3 A | Hysteresis tuned against a ±5 A load wobble: fewer than 10 command changes in 400 cycles (test) |
| `OVERDELIVERY_TOL_A / AFTER_S` | 3 A / 6 s | Measured BOL tracking scatter of ±2.5 A (p05–p95); two cycles to reject single samples |

## Invariants (enforced by tests)

1. **Commanded sum ≤ budget** at every cycle and after every `restrict`.
2. **Commands are non-negative whole amperes.**
3. **No increase while any command in force in the settle window, plus held current, would exceed the budget.** Exempt: a reappearing unit, which is cut from its assumed limit.
4. **`restrict()` and `zero_all()` never raise a command.**
5. **Stock path when not engaged:** single Multi, Mode 0, or secondary control off.
6. **DVCC never raises out of the allocation path.** Exceptions give an equal split of the budget, else zero, with `State 3`.

## Behaviour details

- **CCL = 0 or invalid (`None`, NaN, a non-number):** the budget is 0 and both units get 0. The event path applies this before the next cycle. Stock would leave the last BOL in place for an invalid value.
- **Restart of systemcalc:** each unit is assumed to be at `max(BOL readback, RAM limit)` and cut at once. A stock-duplicated 100/100 in force becomes 47/47 at the first cycle (test).
- **Primary VE.Bus disconnected:** it is commanded 0 and its last command stays reserved, so the secondary does not take its share until the reservation expires (test).
- **Battery behaviour quirks** (BYD, LG, Pylontech, Lynx Smart BMS) that rewrite the CCL disable the event path. The 3 s cycle still applies the allocation. The Seplos uses the default behaviour, so the event path is active.
- **No EEPROM writes.** BOL paths are RAM-only VE.Bus frames. The settings are two localsettings values written only by a person.
- **No competing writer.** Only DVCC writes BOL, and the allocator runs inside it. A BOL readback above the command for longer than the settle time is treated as another writer and held out of the budget.
- **VRM.** Only new paths are added under `/Dvcc/MultiAllocation`, and no existing path changes meaning. VRM ignores unknown paths.
