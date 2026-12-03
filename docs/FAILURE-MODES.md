# Failure modes

Fault replays use all 12 nights on the calibrated plant, with the fault injected 15 s before the CCL first reaches 200 A, the most demanding part of the taper. Excess is above the logged CCL, in Ah summed over 12 nights. Tests are named in [TESTING.md](TESTING.md).

| # | Failure | Allocator behaviour | Replay (Ah): allocator / equal split / stock / single-charger at 240 A | Residual risk | Covered by |
|---|---|---|---|---|---|
| F1 | unit 2 AC input lost (300 s) | Unit ineligible; its command drops to 0 at once; the other unit takes the share after the 15 s settle | 0.75 / 1.33 / 8.10 / 3.63 | None beyond normal lag | Allocator |
| F2 | Both AC inputs lost | Both get 0 | — | None | Allocator |
| F3 | unit 2 disappears from D-Bus (MK3 USB unplugged, mk2-dbus crash) but keeps its last BOL until the 5-minute timeout | Its full exposure is reserved for 330 s; the primary may use only `budget − reserve` | 45.6 / 96.1 / 114.3 / 3.6 | While the CCL falls below the reserved value, the lost unit keeps charging at its old BOL until the VE.Bus timeout. Nothing in Venus can reach it. | Allocator (halves it); **independent inhibit** for the rest |
| F4 | Primary BOL stuck (unit ignores updates) | After 6 s, measured over-delivery is held out of the budget, so the other unit drops towards 0 | 323 / 350 / 419 / 359 | The stuck unit charges at its capability while the CCL tapers to 0 | **Independent inhibit** (that charger, then both) |
| F5 | VE.Bus link loss, 180 s (writes not delivered) | Commands are computed but not applied; units hold their last BOL | 64.5 / 68.2 / 99.1 / 21.2 | Up to 180 s at the old limits during a falling CCL | **Independent inhibit** |
| F6 | Unmanaged 30 A DC source (invisible to Venus) | Cannot see it | 103 / 107 / 173 / 105 | All of it | **Independent guard** (shunt current vs CCL); a DC source outside Venus must be made visible to Venus |
| F7 | BMS lost, 120 s (CAN silent; battery service gone) | Zero both units once, then stock (no refresh; BOL timeout) | 0.36 / 35.9 / 74.3 / 9.0 | None for charging. Discharge limits are untouched, so inverting continues to the stock timeout. | Allocator |
| F8 | CCL stale but present (frozen value, 180 s) | Indistinguishable from a constant CCL | 66.0 / 66.7 / 99.1 / 21.2 | All of it | **Independent guard** (BMS heartbeat or frame counter) |
| F9 | CCL = 0 | 0/0 on the event path before the next cycle | — | Plant lag only | Allocator |
| F10 | CCL invalid (None, NaN, wrong type) | Budget 0, both units 0 | — | None. This is more conservative than stock, which keeps the last BOL. | Allocator |
| F11 | Rapid CCL fall | Event path scales down between cycles; never raises | (normal nights) 1.38 vs 2.10 without | One-second drops above the margin pass drop × about 6 s | Margin; inherent |
| F12 | Slow plant (8 s delay, 15 s lag) | Same rules; the settle window is shorter than the plant | 8.79 / 13.26 / 77.1 / — | 1.5 % of permitted charge above CCL | Commissioning must measure the plant. Lengthen `SETTLE_S` if needed. |
| F13 | Offset or gain error of a unit | Errors above 3 A are held; below that, the margin absorbs them | +3 A: 4.12; +8 %: 5.08 | Proportional to the error | Commissioning; margin setting |
| F14 | systemcalc restart | New units are assumed at `max(BOL readback, RAM)` and cut at once | Test only | A few seconds without BOL refresh (the Multis keep their last limits) | Allocator |
| F15 | Exception anywhere in the allocation path | Equal split of the budget (else zero), State 3, logged; systemcalc keeps running | Tests only | Equal split loses availability awareness | Allocator; an external guard can alert on State 3 |
| F16 | Firmware update restores stock DVCC | Boot hook refuses unknown images; `/Dvcc/MultiAllocation/Version` disappears | (stock row) 63.3 | **Duplication returns** until something acts | **Independent guard** (watch the status path) |
| F17 | Someone sets Mode 0 or disables `DvccControlAllMultis` | Stock path, State 0 | — | Mode 0 gives duplication; `DvccControlAllMultis = 0` leaves unit 2 uncontrolled, at EEPROM limits | **Independent guard** (State ≠ 1 with two AC inputs) |
| F18 | Competing BOL writer (another process) | BOL readback above the command for more than 15 s is held out of the budget | Test only | The other writer still wins on its unit | Independent guard; do not run other writers |
| F19 | Primary disconnected from its MK3 but `Multi.active` still true | `/Connected` per unit is honoured: 0 is written, the reservation is kept | Test only | As F3 | Allocator, independent guard |
| F20 | Clock jumps backwards | Treated as no time passing (reservations never release early) | Test only | None | Allocator |

## Software versus independent protection

Software can regulate what it can observe and command. That is the BMS CCL, each unit's connection, AC state, DC current and BOL readback.

What it cannot do:

- make a unit obey (F4);
- deliver a write (F5);
- detect that a plausible value is old (F8);
- see a source outside Venus (F6);
- survive its own removal (F16).

Every one of these needs an actuator outside VE.Bus, and a measurement outside the BMS-to-Venus path. Examples: a relay on a charger-inhibit input or AC contactor, and a battery shunt or another current measurement that does not pass through the BMS.

The replays show that the actuator should inhibit **unit 2's charger** first, rather than zero both units:

- The relay@240 column shows single-charger mode staying near the single-Multi reference (3.6 Ah) in most faults.
- Inhibiting both chargers is reserved for a second stage, when current remains above CCL with one charger off.
- Single-charger mode keeps the battery charging when the regulation layer is gone, which is a failure that zeroing would turn into a missed overnight charge.

## What this means in practice

- **F4, F5, F6, F8 and F16 need something independent of the GX.** Without it they are unprotected.
- **F8 also needs a freshness signal for the BMS CCL** (a heartbeat or frame counter).
- **F12 and F13 need measurements on your own system:** measure the delay and lag of your plant, and lengthen `SETTLE_S` if it is slower than assumed.
