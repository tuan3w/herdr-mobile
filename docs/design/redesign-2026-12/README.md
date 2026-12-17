# Redesign exploration, December 2026

The source of the design canvas "herdr mobile redesign"
(https://claude.ai/artifact/Pc7bWy2toskfgZhHRKTWmk, private to the owner). The canvas has six pages:

1. **Current screens**: captured on the S23 from 0.1.82, with client rows blurred. The pictures are canvas uploads and are not kept in git.
2. **Redesign** (`R-*`, `gen/redesign.py`): the baseline. The ask comes first, members are indented under their group, idle is folded, and there is a bottom tab bar.
3. **Antialgorithm** (`A-*`, `gen/anti.py`): rejects the safe picks. The ask is docked under the thumb and the title is the nav.
4. **Unslop** (`U-*`, `gen/unslop.py`): a duty ledger with square hairlines and mono facts.
5. **Combined variants** (`V1-3-*`, `gen/combined.py`): Ledger, Slab and Quiet. Each has a lettered legend so elements can be picked across variants.
6. **Hallmark** (`H-*`, `gen/hallmark.py`): the Hallmark skill (github.com/Nutlope/hallmark) run on the captures, theme Dusk.

Each page's artboards come from its generator: `python3 gen/<name>.py` writes `project/*.dc.html`. Run `gen/shoot.sh out.png project/X-*.dc.html` to render them side by side for a local look (it uses the agent-browser CLI). The data is fictional.

These are explorations, not decisions. Nothing here has been built in the app.
