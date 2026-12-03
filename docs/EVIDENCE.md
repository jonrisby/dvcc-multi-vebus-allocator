# Evidence

## Data

Twelve overnight charging windows from one site: 17–26 November and 1–2 December 2026, about 28 minutes each, 1 s samples taken from the system's own history. In every window the BMS charge current limit (CCL) falls from 500–600 A to 0, and there is no PV. Only fresh samples are used, with values carried for at most 10 s.

The metric compares the sum of the two Multis' DC currents with the logged CCL. The raw data is not published, because it comes from a private installation.

## Plant model and its validation

The replay uses a per-unit model: a transport delay `d`, then a first-order lag `τ` towards `min(capability, gain × BOL + offset)`. The parameters were fitted by replaying **stock** DVCC against the measured unit currents (4,537 samples with CCL 15–95 A and both units charging). The best fit is `d = 2 s`, `τ = 4 s`, offset −0.05 A, RMSE 2.5 A.

Two checks against measurements that were not used in the fit:

| Check | Simulated | Measured |
|---|---:|---:|
| Stock DVCC, two Multis, excess above CCL over 12 nights | 63.3 Ah, peak 145.8 A | 59.3 Ah, peak 145.8 A |
| One Multi under stock DVCC, excess at CCL ≤ 110 A | 3.4 Ah | 3.9 Ah |

The model simulates plausible plant behaviour, not a device law. It has no BMS feedback: the CCL is the one logged under stock charging and is not changed by the simulated charging.

## Method

Each strategy runs through the same 1 s loop:

- the DVCC work runs every 3 s, and phases 1 and 2 were also checked;
- the event path runs on any second in which the CCL fell;
- commands pass through the plant delay;
- a unit stops charging if its BOL has not been refreshed for 300 s;
- the allocator under test is `multichargeallocation.py`, imported unchanged.

*Permitted* is the integral of `min(CCL, Σ capability)`, and *unused* is the integral of `max(0, permitted − delivered)`.

## Results: 12 nights, calibrated plant

| Strategy | Excess above CCL | Peak above CCL | Seconds > 2 A above | Delivered / permitted |
|---|---:|---:|---:|---:|
| Measured on site (stock, two Multis) | 59.3 Ah | 146 A | 5217 | 106.5 % |
| Simulated stock | 63.3 Ah | 146 A | 5482 | 110.9 % |
| One Multi under stock DVCC | 3.5 Ah | 45 A | 1774 | 101.3 % |
| **Allocator, 5 A margin** | **1.4 Ah** | 40 A | 656 | 98.8 % |

Compared with simulated stock, the allocator removes about 98 % of the excess. It costs about 1.2 % of permitted charge. The residual 40 A peak comes from one-second CCL drops of up to 80 A, which a 2 s delay and 4 s lag cannot follow.

A margin sweep is the basis of the 5 A default. In the replay, measured unit current follows its BOL with gain close to 1 and offset close to 0 A (±2.5 A, 5th to 95th percentile) once the 6–7 s end-to-end lag is modelled, and the margin covers sensor disagreement and the lag on a falling CCL.

## First live night (3 December 2026)

| | |
|---|---|
| Charging | Both units at about 125 A each from 23:31, until the taper |
| Taper | CCL wobbled between about 600 and 543 A for 16 minutes; the allocator stepped each unit 140 → 112 → 54 → 9 A |
| End | Pack at 100 % at 02:51 |
| Excess above CCL | About 0.3 Ah, from 5 s samples; one 17.5 A peak sample |
| Replay prediction for that night | About 0.1 Ah, peaks under 40 A |

## Limitations

- **One site, two units.** Three units have been designed for and tested in software only.
- **One live night.** The 12-night figures are a replay of *stock* nights through a model, not 12 nights of the patched system.
- **5 s sampling** for the live night. A short spike between samples would be missed.
- **No BMS feedback in the model.** A BMS that changes its CCL in response to the charging the patch causes could behave differently.
- **A Seplos BMS on CAN.** Other BMS types, including those whose behaviour rewrites the CCL, have been exercised in tests only.
