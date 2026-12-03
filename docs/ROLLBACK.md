# Rollback

## Stock DVCC is not a safe fallback

Stock 2.255 with `DvccControlAllMultis = 1` sends the full remainder to both VE.Bus systems. On the author's system that put 59.3 Ah above the BMS CCL over 12 taper nights, with peaks of 146 A. Rolling back therefore **re-creates the defect**. Every rollback path requires you to confirm an independent mitigation, or to accept the risk explicitly and on the record.

| Rollback path | Command | Result | Safe on its own? |
|---|---|---|---|
| Soft: Mode 0 | `restore.sh --reason T --soft --second-charger-inhibited` | Stock duplication from the next cycle; files stay | **No** |
| Hard: original files | `restore.sh --reason T --second-charger-inhibited [--restart]` | Original `dvcc.py` restored from the hash-verified backup, module removed, boot hook removed | **No** |
| Disable secondary control | Set `DvccControlAllMultis = 0` | The second unit gets no BOL charge limit and stops being managed. After the BOL timeout the unit stops charging **and inverting**. | **No.** Worse than duplication. |
| **Single-charger mode** | An independent inhibit of the second unit's charger (for example a relay on its charger-inhibit input, or a switch position that disables its charger) | One Multi under DVCC, which is Victron's designed case. 3.5 Ah over 12 nights. | **Yes.** Use it together with any of the above. |

`restore.sh` refuses unless one of these is passed:

- `--second-charger-inhibited`: you have engaged an independent charge inhibit of the second unit;
- `--accept-duplicated-ccl`: an explicit and recorded acceptance of the defect.

## When to roll back

- `verify.sh` fails after activation: the sum of the BOL values is above the budget or the CCL, or `State 3` persists.
- The systemcalc log shows repeated `Multi charge allocation` exceptions.
- Any protection behaviour you cannot explain. Stop and investigate before continuing.

## Procedure

1. Engage single-charger mode and confirm that the second unit's DC current drops to 2 A or less.
2. Run `./restore.sh --reason "<note>" --second-charger-inhibited`. It:
   - verifies that the backup equals the pinned original;
   - removes the boot hook first, so a reboot cannot re-apply the patch;
   - restores the file atomically and removes the module;
   - verifies the result and records it in `/data/dvcc-mca/status`.
3. Run `svc -t /service/dbus-systemcalc-py`, then confirm that `/Dvcc/MultiAllocation/Version` is gone and the primary BOL equals the remainder.
4. Keep single-charger mode until a corrected patch is installed or you have decided otherwise.

Offline coverage: `test-kit.sh` exercises restore refusal, restore, hook removal and module removal (20 of 20 pass). It does not cover live D-Bus behaviour or any relay hardware.
