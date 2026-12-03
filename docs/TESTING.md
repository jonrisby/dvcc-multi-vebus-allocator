# Test report

Tests run offline on a Linux host in a bubblewrap sandbox (`tools/multi-allocation/run-tests.sh`, added by the tests patch), using `python3 -m unittest discover` with locally extracted Debian packages for `gi` and `dbus`. No device, bus or network is involved.

## Summary

| Suite | Base | Result |
|---|---|---|
| Stock systemcalc suite, unpatched `c7ca5a8` | 2.255 | **350 / 350 pass** |
| Stock suite + new tests, patched | 2.255 | **419 / 419 pass**: 350 stock + 41 allocator + 28 DVCC integration |
| Upstream master unpatched | 2.266 (`274cf32`) | 360 / 360 pass |
| Upstream master patched + new tests | 2.266 | 428 / 429. The one failure is `test_dvcc_with_multiple_multis_1`, which asserts the stock duplicated 45/45; on 2.255 it is pinned to Mode 0. |
| Deployment kit, fake Cerbo root | — | **20 / 20 pass** |

## Stock regression

The one stock test that changed is `hub_test.test_dvcc_with_multiple_multis_1`. It now sets `Mode 0` and goes on characterising the stock duplication. With the allocator active it would assert 45/45 against the new 20/20. That difference is the fix, so it is covered by the new split tests rather than by editing the expectation. `test_dvcc_with_multiple_multis_2` (single remaining Multi) passes unchanged, confirming that one Multi keeps stock behaviour.

## Allocator unit and property tests (`tests/multichargeallocation_test.py`, 41)

| Class | What it covers |
|---|---|
| `TestBudget` | Margin and margin fraction; invalid remainder gives 0 |
| `TestSplit` | Equal split; odd budgets floored; one unit only; CCL above combined and below individual capacity; unequal charger caps with spill to the other unit; unknown capacity uncapped; zero CCL |
| `TestEligibility` | AC disconnected gives 0; both unavailable gives 0; charging with the AC flag off counts; unknown AC counts; VE.Bus-disconnected unit is written 0 |
| `TestTransfer` | Reduction before increase; a joining unit admitted only after the other has reduced; budget growth shared at once; budget rebound after a fall waits for settle; competing-writer readback blocks increases |
| `TestLostAndRestart` | Lost unit keeps its reservation; the reservation reduces the other on a falling budget; reappearing unit assumed at its RAM limit; startup from duplicated stock BOL; startup with everything unknown; clock going backwards |
| `TestDonation` | Inhibited unit donates after 30 s and reclaims at once; AC-limited unit keeps a 15 % reserve; no oscillation under ±5 A wobble (< 10 changes in 400 cycles); **no mutual donation** when both under-use; none with a single eligible unit |
| `TestOverDelivery` | Stuck unit compensated by the other; lag on a falling command is not over-delivery; 10 % gain error trimmed |
| `TestRestrictAndZero` | `restrict` only lowers and respects reservations; restrict to zero; before the first cycle; `zero_all` |
| `TestInvariants` | Exhaustive small grid (> 500 sequences) and **3,000 random sequences** of remainder, connection, AC, DC current, BOL readback and restricts, checking the invariants in [DESIGN.md](DESIGN.md#invariants-enforced-by-tests) |

## DVCC integration tests (`tests/dvcc_multi_allocation_test.py`, 28)

These run the real patched `Dvcc` delegate in Victron's own systemcalc test harness, with two VE.Bus services (onboard ttyO1 as primary, USB secondary), a Seplos-like battery and, where needed, an MPPT and a DC system.

| Scenario | Test |
|---|---|
| Normal dual-Multi charging | `test_two_multis_share_budget`: 47/47 from CCL 100; CVL, DCL, battery low voltage, RAM line and `/Control/BmsParameters` as stock; status paths |
| Stock retained when off | `test_mode_off_restores_stock_duplication`, `test_secondary_control_off_is_stock`, `test_single_multi_is_stock` |
| Margin setting | `test_margin_setting` |
| CCL above combined capacity | `test_ccl_above_combined_capacity`: 140/140 |
| Unequal chargers | `test_unequal_charger_capacity`: 120/40 from CCL 165 |
| One Multi without AC | `test_secondary_without_ac_gives_budget_to_primary`: 47/0 at once, 95/0 after settle |
| Both without AC | `test_both_without_ac`: 0/0 |
| Simultaneous charge and discharge | `test_inverting_secondary_with_primary_charging`: the inverting unit gets 0, its load is not credited |
| MPPT contribution | `test_mppt_contribution_is_subtracted`, `test_rapidly_changing_solar`: Multis plus smoothed solar ≤ CCL at every cycle |
| Measured DC system | `test_measured_dc_system_is_added_as_in_stock` |
| CCL zero | `test_zero_ccl`: 0/0 on the event path before the timer |
| Rapid decrease | `test_falling_ccl_is_applied_between_cycles`, `test_rapidly_decreasing_ccl_sequence`: sum ≤ CCL − margin after every step, before the timer |
| Rapid increase | `test_rising_ccl_waits_for_cycle_and_settle`: no increase on the event path; increase after settle |
| Invalid / stale-valued CCL | `test_invalid_ccl_is_zero` (None gives 0). A stale but plausible value cannot be detected in systemcalc ([FAILURE-MODES.md](FAILURE-MODES.md)). |
| BMS lost | `test_bms_lost_writes_zero_once_and_keeps_discharge_limits`: 0/0 once, DCL kept, no refresh afterwards (a later foreign write persists), normal allocation when the BMS returns |
| Device removal / reappearance | `test_secondary_disappears_and_reappears`, `test_falling_ccl_while_secondary_lost` |
| Communication loss | `test_primary_vebus_disconnected`, `test_communication_loss_and_recovery_of_secondary_link` |
| Service restart | `test_restart_with_stock_duplicated_limits_in_force`: 100/100 in force becomes 47/47 at the first cycle |
| Stuck unit | `test_stuck_unit_over_delivery_reduces_the_other`: 47 A on a 17 A command gives 4/4 for the others until resolved |
| Exceptions | `test_allocator_exception_falls_back_without_stopping`, `test_event_path_exception_is_contained`, `test_failure_outside_allocator_is_contained`: systemcalc keeps running, equal split within budget, State 3 |

## Portability to upstream 2.266

`patch -p1` applies `dvcc-multi-allocation-v2.255.patch` to upstream master `274cf32` with line offsets and one fuzz-2 hunk (in `device_added`). All 69 new tests pass there. The deployment kit never uses fuzzy application: it pins exact hashes and refuses anything else.

## Deployment kit (`kit/test-kit.sh`)

Run in a bubblewrap sandbox with `/opt/victronenergy` built from `c7ca5a8`, an empty `/data`, and stub `svc`, `dbus`, `mount` and `logger`. Covered:

- refusal without a `--reason`;
- install on the pinned image, then idempotent reinstall;
- a single boot hook;
- restore refused without an inhibit or duplication acknowledgement, then restore;
- the hook and module removed;
- refusal of an unknown Venus build and of a modified `dvcc.py`, with the refusal recorded;
- boot re-apply refusing an unknown image, and re-applying (with one systemcalc restart) on the pinned image.

## Not covered by the offline tests

These were exercised only on the one live system (see the README), not in a repeatable test:

- `verify.sh` against live D-Bus;
- rootfs remount and `svc -t` on a real GX;
- `rc.local` ordering on v3.80~33;
- the real VE.Bus response to the new command pattern.

Never run: the kit on any firmware other than v3.80~33 (it refuses), and any setup with three VE.Bus systems.
