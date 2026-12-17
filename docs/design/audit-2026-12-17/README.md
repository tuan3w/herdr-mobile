# Audit and redesign, 2026-12-17

The source of the design canvas "herdr mobile: full audit and redesign, 2026-12-17"
(https://claude.ai/artifact/JTA1PLZ1YEy825DkX2VvKL, private to the owner). It has two pages:

1. **Audit** (`project/Main.dc.html`): what is wrong with every screen of 0.1.82, how the desktop (herdr, `work`, OpenSpec, den) is built, the two reported bugs, and the decisions the owner still has to make.
2. **Every screen, redesigned** (`gen/screens.py` writes the other `project/*.dc.html`): 17 phone screens in the Ledger look. The machine is the section header, and a work item opens its chat.

Inputs beside it:
- `phone/INDEX.md`: 45 captures from the S23, one line each. The PNGs stay out of git because they show client data (`.gitignore`).
- `desktop.md`: the desktop model the phone should match.
- `bugs.md`: the root causes of the work-group tap and the extra lifecycle rows.

Run `python3 gen/screens.py` from this folder to regenerate the screens. `../redesign-2026-12/gen/shoot.sh out.png project/X.dc.html` renders them locally. The mockup data is made up.
