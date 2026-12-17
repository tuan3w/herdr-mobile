"""Hallmark redesign (theme Dusk, app scope) of four phone artboards.
Run: python3 gen/hallmark.py   -> project/H-{Board,Agent,Work,Machines}.dc.html
Every colour and font is a var(--token); the tokens live once in the <style> of each file."""
import os

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "project")

FONT = ('<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Wix+Madefor+Display:wght@500;600'
        '&amp;family=Wix+Madefor+Text:wght@400;500;600&amp;family=Geist+Mono:wght@400&amp;display=swap">')

STAMP = """/* Hallmark · shape: app screen · genre: modern-minimal · theme: Dusk (deal 2/3, seed phone-app-supervising-coding-f2d7·0fde3963·2026-12-17·r0)
 * nav: bottom tab bar, 3 destinations · signature: the command you hold to approve · states: needs you, working, idle, offline, reconnecting, key changed, selecting · dusk: ridge-free/periwinkle-apricot/well-less slate (no photograph, no glass)
 * axes: dark/grotesk-sans/cool · posture: committed · contrast: pass · tone: utilitarian · v2.0.0 */
/* Hallmark · pre-emit critique: P4 H5 E4 S4 R5 V3 · weakest: V, the shell is a standard tab bar by design; the variety is in what leads each screen (the command, the outcome, the review queue, the problem machines) */
/* Hallmark · answered F3 · screen titles are one short word and cannot wrap */
"""

TOKENS = """:root {
  color-scheme: dark;
  --space-3xs: 2px; --space-2xs: 4px; --space-xs: 8px; --space-sm: 12px; --space-md: 16px; --space-lg: 24px; --space-xl: 40px;
  --text-xs: 0.75rem; --text-sm: 0.875rem; --text-md: 1rem; --text-lg: 1.2rem; --text-xl: 1.44rem; --text-2xl: 1.728rem;
  --ease-out: cubic-bezier(0.16, 1, 0.3, 1);
  --dur-micro: 120ms; --dur-short: 220ms;
  --color-error: oklch(72% 0.15 27); --color-success: oklch(76% 0.13 150);
  --color-paper: oklch(17.5% 0.014 268); --color-paper-2: oklch(21% 0.016 268); --color-paper-3: oklch(25% 0.017 268);
  --color-ink: oklch(96% 0.006 75); --color-ink-2: oklch(85% 0.010 262); --color-muted: oklch(70% 0.016 262);
  --color-rule: oklch(30% 0.016 266); --color-shade: oklch(10% 0.022 268);
  --color-accent: oklch(77% 0.10 274); --color-accent-ink: oklch(19% 0.035 274); --color-accent-hi: oklch(84% 0.085 274);
  --color-accent-deep: oklch(44% 0.13 274); --color-focus: oklch(80% 0.10 274);
  --color-accent-2: oklch(83% 0.095 62);
  --color-accent-2-wash: oklch(23% 0.03 62);
  --font-display: "Wix Madefor Display", ui-sans-serif, system-ui, sans-serif; --font-body: "Wix Madefor Text", ui-sans-serif, system-ui, sans-serif;
  --font-mono: "Geist Mono", ui-monospace, monospace;
  --radius-card: 18px; --radius-inner: 10px; --radius-pill: 999px; --rule-hair: 1px;
  --tracking-display: -0.022em; --display-weight: 500;
}
*, *::before, *::after { box-sizing: border-box; }
html, body { overflow-x: clip; }
html { scrollbar-color: var(--color-muted) var(--color-paper); }
body { margin: 0; background: var(--color-paper); color: var(--color-ink); font-family: var(--font-body); -webkit-font-smoothing: antialiased; caret-color: var(--color-accent); }
::selection { background: var(--color-accent-deep); color: var(--color-ink); }
:focus-visible { outline: 2px solid var(--color-focus); outline-offset: 2px; }
h1, h2, h3, p { margin: 0; }
h1, h2, h3 { font-family: var(--font-display); font-weight: var(--display-weight); letter-spacing: var(--tracking-display); overflow-wrap: break-word; min-width: 0; text-wrap: balance; }
button, input { font: inherit; color: inherit; }
button { cursor: pointer; }
svg { display: block; }
.num { font-variant-numeric: tabular-nums; }
.b { transition: background-color var(--dur-micro) var(--ease-out), color var(--dur-micro) var(--ease-out); }
.b:active { transform: translateY(1px); }
.b-primary:hover { background: var(--color-accent-hi); }
.b-ghost:hover, .b-icon:hover, .b-quiet:hover { background: var(--color-paper-3); }
.b:disabled { opacity: 0.55; cursor: not-allowed; }
.row:hover { background: var(--color-paper-2); }
@media (prefers-reduced-motion: reduce) { *, *::before, *::after { transition-duration: 0.01ms !important; animation-duration: 0.01ms !important; } }
"""

# ---- tokens as inline-style values ----
INK, INK2, MUT = "var(--color-ink)", "var(--color-ink-2)", "var(--color-muted)"
P, P2, P3, RULE = "var(--color-paper)", "var(--color-paper-2)", "var(--color-paper-3)", "var(--color-rule)"
ACC, ACCI, ACCD, AMB, AMBW = ("var(--color-accent)", "var(--color-accent-ink)", "var(--color-accent-deep)",
                              "var(--color-accent-2)", "var(--color-accent-2-wash)")
MONO = "var(--font-mono)"
X, S, M, L = "var(--space-2xs)", "var(--space-xs)", "var(--space-sm)", "var(--space-md)"  # 4, 8, 12, 16
XL = "var(--space-lg)"  # 24
T_XS, T_SM, T_MD, T_XL, T_2XL = ("var(--text-xs)", "var(--text-sm)", "var(--text-md)", "var(--text-xl)", "var(--text-2xl)")


def svg(d, size=20, sw=2):
    return (f'<svg aria-hidden="true" width="{size}" height="{size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" '
            f'stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round" style="flex: none">{d}</svg>')


I = dict(
    plus='<path d="M12 5v14M5 12h14"/>',
    gear='<circle cx="12" cy="12" r="3"/><path d="M12 2v3M12 19v3M2 12h3M19 12h3M4.9 4.9 7 7M17 17l2.1 2.1M4.9 19.1 7 17M17 7l2.1-2.1"/>',
    back='<path d="m15 18-6-6 6-6"/>', chev='<path d="m9 18 6-6-6-6"/>', down='<path d="m6 9 6 6 6-6"/>',
    more='<circle cx="5" cy="12" r="1.5"/><circle cx="12" cy="12" r="1.5"/><circle cx="19" cy="12" r="1.5"/>',
    alert='<path d="M12 3 2 20h20L12 3z"/><path d="M12 10v4M12 17h.01"/>',
    check='<path d="M20 6 9 17l-5-5"/>', ring='<path d="M21 12a9 9 0 1 1-6.2-8.55"/>', circle='<circle cx="12" cy="12" r="8"/>',
    wifi_off='<path d="M2 2l20 20M8.5 16.5a5 5 0 0 1 7 0M5 13a10 10 0 0 1 5.2-2.8M19 13a10 10 0 0 0-2-1.6M2 8.8a15 15 0 0 1 4.2-2.7M22 8.8A15 15 0 0 0 10.7 5M12 20h.01"/>',
    list='<path d="M10 6h11M10 12h11M10 18h11M3 6l1.5 1.5L7 5M3 12l1.5 1.5L7 11M3 18l1.5 1.5L7 17"/>',
    agents='<rect x="4" y="8" width="16" height="12" rx="3"/><path d="M12 4v4M9 14h.01M15 14h.01"/>',
    server='<rect x="3" y="4" width="18" height="7" rx="2"/><rect x="3" y="13" width="18" height="7" rx="2"/><path d="M7 7.5h.01M7 16.5h.01"/>',
    clip='<path d="m21 11-9 9a5.5 5.5 0 0 1-8-8l9-9a3.7 3.7 0 0 1 5 5l-9 9a1.8 1.8 0 0 1-2.5-2.5l8.5-8.5"/>',
    mic='<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3"/>',
    pause='<path d="M8 5v14M16 5v14"/>', stop='<rect x="6" y="6" width="12" height="12" rx="2"/>',
    redirect='<path d="M4 12h12M11 6l6 6-6 6M20 5v14"/>',
    file='<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8l-5-5z"/><path d="M14 3v5h5"/>',
    edit='<path d="M4 20h4L19 9l-4-4L4 16v4z"/>', term='<path d="m4 17 6-6-6-6M12 19h8"/>',
    key='<circle cx="8" cy="15" r="4"/><path d="m11 12 9-9M16 7l3 3"/>',
)


def btn(label, kind="ghost", icon=None, grow=False, height=44, extra=""):
    bg, fg, bd = {"primary": (ACC, ACCI, "0"), "ghost": (P2, INK, f"1px solid {RULE}"), "quiet": ("transparent", ACC, "0")}[kind]
    ic = svg(I[icon], 18) if icon else ""
    fl = "flex: 1 1 0; min-width: 0; " if grow else ""
    return (f'<button type="button" class="b b-{kind}" style="{fl}display: inline-flex; align-items: center; justify-content: center; gap: {S}; '
            f'min-height: {height}px; padding: 0 {L}; border: {bd}; border-radius: var(--radius-pill); background: {bg}; color: {fg}; '
            f'font-family: var(--font-body); font-size: {T_MD}; font-weight: 600; {extra}">{ic}{label}</button>')


def icon_btn(name, label):
    return (f'<button type="button" class="b b-icon" aria-label="{label}" style="display: grid; place-items: center; width: 44px; height: 44px; '
            f'padding: 0; border: 0; border-radius: var(--radius-pill); background: {P2}; color: {INK}">{svg(I[name], 20)}</button>')


def tabbar(active, counts):
    items = [("Agents", "agents", "#agents"), ("Work", "list", "#work"), ("Machines", "server", "#machines")]
    out = []
    for label, ic, href in items:
        on = label == active
        col = ACC if on else MUT
        cnt = counts.get(label, "")
        c = f'<span class="num" style="font-size: {T_SM}; color: {counts_col(label)}">{cnt}</span>' if cnt else ""
        out.append(f'<a href="{href}" aria-label="{label}" {"aria-current=\"page\" " if on else ""}style="flex: 1 1 0; min-width: 0; display: flex; '
                   f'flex-direction: column; align-items: center; justify-content: center; gap: {X}; min-height: 64px; text-decoration: none; color: {col}">'
                   f'<span style="display: flex; align-items: center; gap: {X}">{svg(I[ic], 22)}{c}</span>'
                   f'<span style="font-size: {T_SM}; font-weight: {600 if on else 500}">{label}</span></a>')
    return (f'<nav aria-label="Sections" style="flex: none; display: flex; border-top: 1px solid {RULE}; background: {P}">' + "".join(out) + "</nav>")


def counts_col(label):
    return AMB if label == "Agents" else MUT


def seg(total, done, cur=None, h=4):
    parts = []
    for i in range(total):
        col = ACCD if i < done else (ACC if i == cur else RULE)
        parts.append(f'<span style="flex: 1 1 0; height: {h}px; border-radius: var(--radius-pill); background: {col}"></span>')
    return f'<div style="display: flex; gap: {X}; width: 100%">' + "".join(parts) + "</div>"


def write(path, title, body, w=390, h=844):
    html = f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>{title}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
{FONT}
<style>
{STAMP}{TOKENS}</style>
</helmet>
<div style="width: {w}px; height: {h}px; box-sizing: border-box; overflow: hidden; position: relative; display: flex; flex-direction: column; background: {P}; color: {INK}; font-family: var(--font-body); font-size: {T_MD}; line-height: 1.4">
{body}
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{{"$preview":{{"width":{w},"height":{h}}}}}'>
class Component extends DCLogic {{
renderVals() {{ return {{}}; }}
}}
</script>
</body>
</html>
'''
    open(os.path.join(OUT, path), "w").write(html)


def label(text, right="", col=INK2):
    r = f'<span style="font-size: {T_SM}; color: {MUT}">{right}</span>' if right else ""
    return (f'<div style="display: flex; align-items: baseline; justify-content: space-between; gap: {L}; padding: 0 {L}">'
            f'<h2 style="font-family: var(--font-body); font-size: {T_SM}; font-weight: 600; letter-spacing: 0; color: {col}">{text}</h2>{r}</div>')


def status(word, ic, col):
    return (f'<span style="display: inline-flex; align-items: center; gap: {X}; flex: none; font-size: {T_SM}; font-weight: 500; color: {col}">'
            f'{svg(I[ic], 16)}{word}</span>')


def top_actions(left_icon, left_label, right=""):
    l = icon_btn(left_icon, left_label) if left_icon else "<span></span>"
    return (f'<header style="flex: none; display: flex; align-items: center; justify-content: space-between; padding: {M} {L} 0">{l}{right}</header>')


# ======================= BOARD =======================
def board():
    needs = f'''
<section aria-labelledby="needs" style="flex: none; margin-top: {L}">
 <div style="padding: {M} {L} {L}; background: {AMBW}; border-top: 1px solid {AMB}; border-bottom: 1px solid {AMB}">
  <div style="display: flex; align-items: center; gap: {S}"><span style="color: {AMB}">{svg(I["alert"], 20)}</span><h2 id="needs" style="font-size: {T_MD}; font-weight: 600; letter-spacing: 0; font-family: var(--font-body)">api-export wants to run a command</h2></div>
  <p style="margin-top: {X}; font-size: {T_SM}; color: {INK2}">Audit log export, Claude Code on niri, 2 min ago</p>
  <div style="margin-top: {M}; padding: {M}; background: {P}; border: 1px solid {RULE}; border-radius: var(--radius-inner)">
   <code style="display: block; font-family: {MONO}; font-size: {T_SM}; line-height: 1.5; color: {INK}; overflow-wrap: anywhere">psql "$AUDIT_DB" -c "\\copy audit_events TO 'audit-2026-q4.csv' CSV HEADER"</code>
   <p style="margin-top: {S}; font-family: {MONO}; font-size: {T_XS}; color: {MUT}">in ~/code/audit-service</p>
  </div>
  <div style="margin-top: {M}; display: flex; gap: {S}">{btn("Deny", "ghost", height=48, extra="flex: none;")}{btn("Hold to approve", "primary", grow=True, height=48)}</div>
  <p style="margin-top: {S}; font-size: {T_XS}; color: {MUT}">Hold for one second. Nothing is approved on a timeout.</p>
 </div>
</section>'''

    def member(name, st, ic, col, last=False):
        bd = "" if last else f"border-bottom: 1px solid {RULE};"
        return (f'<li><a class="row" href="#agent" style="display: flex; align-items: center; justify-content: space-between; gap: {L}; min-height: 44px; padding: 0 {L}; '
                f'{bd} text-decoration: none; color: {INK}"><span style="font-size: {T_MD}; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap">{name}</span>{status(st, ic, col)}</a></li>')

    group = f'''
<section aria-labelledby="grp" style="flex: none; margin-top: {L}">
 <div style="padding: 0 {L}">
  <div style="display: flex; align-items: baseline; justify-content: space-between; gap: {L}"><h3 id="grp" style="font-size: {T_MD}; font-weight: 600; letter-spacing: 0; font-family: var(--font-body)">Audit log export</h3><span class="num" style="flex: none; font-size: {T_SM}; color: {INK2}">Build, 2 of 6</span></div>
  <div style="margin-top: {S}">{seg(6, 1, 1)}</div>
  <p style="margin-top: {S}; font-size: {T_SM}; color: {MUT}">3 sessions, PR #212, CI running</p>
 </div>
 <ul style="list-style: none; margin: {M} 0 0; padding: 0; border-top: 1px solid {RULE}">
  {member("schema-migration", "Merged", "check", MUT)}
  {member("api-export", "Needs you", "alert", AMB)}
  {member("progress-toast", "Working", "ring", ACC, True)}
 </ul>
</section>'''

    working = f'''
<section style="flex: none; margin-top: {L}">
 <a class="row" href="#agent" style="display: flex; align-items: flex-start; justify-content: space-between; gap: {L}; padding: {S} {L}; border-top: 1px solid {RULE}; border-bottom: 1px solid {RULE}; text-decoration: none; color: {INK}">
  <span style="min-width: 0"><span style="display: block; font-size: {T_MD}; font-weight: 600">Docs site search</span><span style="display: block; margin-top: {X}; font-size: {T_SM}; color: {MUT}; overflow: hidden; text-overflow: ellipsis; white-space: nowrap">Running vitest on search/index</span></span>
  <span style="display: flex; flex-direction: column; align-items: flex-end; gap: {X}; flex: none">{status("Working", "ring", ACC)}<span class="num" style="font-size: {T_SM}; color: {MUT}">4m</span></span>
 </a>
</section>'''

    idle = f'''
<button type="button" class="b b-quiet" aria-expanded="false" style="flex: none; display: flex; align-items: center; justify-content: space-between; width: 100%; min-height: 48px; margin-top: 0; padding: 0 {L}; border: 0; background: transparent; color: {INK2}; text-align: left">
 <span style="font-size: {T_SM}; font-weight: 600">Idle <span class="num" style="margin-left: {S}; color: {MUT}; font-weight: 500">4</span></span>{svg(I["down"], 18)}
</button>'''

    offline = f'''
<a class="row" href="#machines" style="flex: none; display: flex; align-items: center; justify-content: space-between; gap: {L}; margin: 0; padding: {S} {L}; border-top: 1px solid {RULE}; text-decoration: none; color: {INK}">
 <span style="display: flex; align-items: flex-start; gap: {M}; min-width: 0"><span style="color: {MUT}; padding-top: {X}">{svg(I["wifi_off"], 20)}</span><span style="min-width: 0"><span style="display: block; font-size: {T_MD}; font-weight: 600">3 machines not connected</span><span style="display: block; margin-top: {X}; font-size: {T_SM}; color: {MUT}">m1, build-box, pi-lab: agents hidden</span></span></span>
 <span style="color: {MUT}">{svg(I["chev"], 18)}</span>
</a>'''

    body = f'''
<div style="flex: 1 1 0; min-height: 0; overflow: hidden">
 <div style="padding: {M} {L} 0"><div style="display: flex; align-items: center; justify-content: space-between"><h1 style="font-size: {T_2XL}; line-height: 1.1">Agents</h1><span style="display: flex; gap: {S}">{icon_btn("plus", "New session")}{icon_btn("gear", "Settings")}</span></div>
 <p style="margin-top: {X}; display: flex; flex-wrap: wrap; gap: 0 {M}; font-size: {T_SM}; color: {MUT}"><span style="color: {AMB}; font-weight: 600">1 needs you</span><span>3 working</span><span>heard just now</span></p></div>
 {needs}{group}{working}{idle}{offline}
</div>
{tabbar("Agents", {"Agents": "1", "Work": "15"})}'''
    return body


# ======================= AGENT =======================
def agent():
    def step(ic, col, text, meta, last=False, now=False):
        bd = "" if last else f"border-bottom: 1px solid {RULE};"
        w = 600 if now else 400
        return (f'<li style="display: flex; align-items: flex-start; gap: {M}; padding: {M} 0; {bd}"><span style="color: {col}; padding-top: {X}">{svg(I[ic], 18)}</span>'
                f'<span style="min-width: 0; flex: 1 1 0"><span style="display: block; font-size: {T_MD}; font-weight: {w}; color: {INK}">{text}</span>'
                f'<span class="num" style="display: block; margin-top: {X}; font-size: {T_SM}; color: {MUT}; font-family: {MONO if "/" in meta or "vitest" in meta else "var(--font-body)"}">{meta}</span></span></li>')

    steps = (step("ring", ACC, "Running the search tests", "vitest search/", now=True)
             + step("check", MUT, "Edited the tokenizer", "tokenizer.ts +18 −4")
             + step("check", MUT, "Ran the tests: 3 failing", "vitest, 38 of 41 pass")
             + step("check", MUT, "Read the search index code", "search/index.ts", last=True))

    head = f'''<header style="flex: none; display: flex; align-items: center; gap: {M}; padding: {M} {L} 0">
 {icon_btn("back", "Back")}
 <div style="flex: 1 1 0; min-width: 0"><p style="font-size: {T_MD}; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap">Docs site search</p><p style="margin-top: 2px; font-size: {T_SM}; color: {MUT}; overflow: hidden; text-overflow: ellipsis; white-space: nowrap">Claude Code on studio</p></div>
 {icon_btn("more", "More")}
</header>'''

    body = f'''
{head}
<div style="flex: 1 1 0; min-height: 0; overflow: hidden; padding: {XL} {L} 0">
 <div style="display: flex; align-items: center; gap: {S}; color: {ACC}">{svg(I["ring"], 16)}<span style="font-size: {T_SM}; font-weight: 600">Working</span><span class="num" style="font-size: {T_SM}; color: {MUT}; font-weight: 500">4 min in</span></div>
 <h1 style="margin-top: {S}; font-size: {T_XL}; line-height: 1.15; max-width: 22ch">38 of 41 search tests pass. Fixing the other 3.</h1>
 <div style="margin-top: {XL}">
  <div style="display: flex; justify-content: space-between; font-size: {T_SM}; color: {INK2}; margin-bottom: {S}"><span class="num">Step 3 of 5</span><span style="color: {MUT}">Verify</span></div>
  {seg(5, 2, 2)}
 </div>
 <section aria-labelledby="rec" style="margin-top: {XL}">
  <h2 id="rec" style="font-family: var(--font-body); font-size: {T_SM}; font-weight: 600; letter-spacing: 0; color: {INK2}">Recent steps</h2>
  <ol style="list-style: none; margin: {S} 0 0; padding: 0; border-top: 1px solid {RULE}">{steps}</ol>
  <a href="#output" style="display: flex; align-items: center; justify-content: space-between; min-height: 44px; margin-top: {X}; font-size: {T_SM}; font-weight: 600; color: {ACC}; text-decoration: none">Show full output{svg(I["chev"], 16)}</a>
 </section>
</div>
<div style="flex: none; padding: {M} {L} {S}; border-top: 1px solid {RULE}">
 <div style="display: flex; gap: {S}">{btn("Pause", "ghost", "pause", grow=True)}{btn("Redirect", "ghost", "redirect", grow=True)}{btn("Stop", "ghost", "stop", grow=True)}</div>
 <p style="margin-top: {S}; font-size: {T_XS}; color: {MUT}">Hold Stop for one second to end the session.</p>
 <div style="margin-top: {S}; display: flex; align-items: center; gap: {X}; padding: {X}; background: {P2}; border: 1px solid {RULE}; border-radius: var(--radius-pill)">
  <button type="button" class="b b-icon" aria-label="Attach" style="display: grid; place-items: center; width: 44px; height: 44px; padding: 0; border: 0; border-radius: var(--radius-pill); background: transparent; color: {INK2}">{svg(I["clip"], 20)}</button>
  <input type="text" name="message" aria-label="Message Claude Code" placeholder="Message Claude Code…" autocomplete="off" style="flex: 1 1 0; min-width: 0; height: 44px; padding: 0 {X}; border: 0; background: transparent; font-size: {T_MD}; color: {INK}">
  <button type="button" class="b b-icon" aria-label="Dictate" style="display: grid; place-items: center; width: 44px; height: 44px; padding: 0; border: 0; border-radius: var(--radius-pill); background: {P3}; color: {INK}">{svg(I["mic"], 20)}</button>
 </div>
</div>'''
    return body


# ======================= WORK =======================
def work():
    def act(title, phase, total, done, name, meta):
        return (f'<li><a class="row" href="#work-item" style="display: block; padding: {M} {L}; border-bottom: 1px solid {RULE}; text-decoration: none; color: {INK}">'
                f'<span style="display: flex; align-items: baseline; justify-content: space-between; gap: {L}"><span style="font-size: {T_MD}; font-weight: 600">{title}</span><span class="num" style="flex: none; font-size: {T_SM}; color: {INK2}">{name}, {phase} of {total}</span></span>'
                f'<span style="display: block; margin-top: {S}">{seg(total, done, done)}</span>'
                f'<span style="display: block; margin-top: {S}; font-size: {T_SM}; color: {MUT}">{meta}</span></a></li>')

    def rev(title, meta, state, sel=False, last=False):
        bd = "" if last else f"border-bottom: 1px solid {RULE};"
        if state == "ok":
            box = (f'<span style="display: grid; place-items: center; width: 24px; height: 24px; border-radius: var(--radius-pill); '
                   + (f'background: {ACC}; color: {ACCI}">{svg(I["check"], 16, 3)}</span>' if sel else f'border: 2px solid {MUT}"></span>'))
            tail = ""
        else:
            box = f'<span style="width: 24px; height: 24px; border-radius: var(--radius-pill); border: 2px solid {RULE}"></span>'
            tail = f'<span style="display: block; margin-top: {X}; font-size: {T_SM}; color: {MUT}">PR still open, so it cannot close yet</span>'
        dim = f"opacity: 0.55;" if state != "ok" else ""
        return (f'<li><div class="row" style="display: flex; align-items: center; justify-content: space-between; gap: {L}; min-height: 64px; padding: {S} {L}; {bd} {dim}">'
                f'<div style="min-width: 0"><span style="display: block; font-size: {T_MD}; font-weight: 500; color: {INK}">{title}</span>'
                f'<span class="num" style="display: block; margin-top: {X}; font-size: {T_SM}; color: {MUT}">{meta}</span>{tail}</div>'
                f'<button type="button" role="checkbox" aria-checked="{"true" if sel else "false"}" aria-label="Select {title}" {"disabled " if state != "ok" else ""}class="b" style="display: grid; place-items: center; flex: none; width: 44px; height: 44px; margin-right: -10px; padding: 0; border: 0; background: transparent">{box}</button></div></li>')

    reviews = (rev("Search tokenizer unicode fix", "#208 merged", "ok", True)
               + rev("Rate limit headers on the export API", "#211 merged", "ok", True)
               + rev("Retry backoff for the webhook worker", "#209 merged", "ok", True)
               + rev("Dark theme for the status page", "#214 open, CI passing", "open", last=True))

    body = f'''
<header style="flex: none; display: flex; align-items: center; justify-content: space-between; min-height: 44px; padding: {M} {L} 0"><span style="font-size: {T_MD}; font-weight: 600">3 selected</span><span style="display: flex; gap: {L}"><button type="button" class="b b-quiet" style="min-height: 44px; padding: 0 {X}; border: 0; border-radius: var(--radius-pill); background: transparent; color: {ACC}; font-weight: 600">All</button><button type="button" class="b b-quiet" style="min-height: 44px; padding: 0 {X}; border: 0; border-radius: var(--radius-pill); background: transparent; color: {ACC}; font-weight: 600">Cancel</button></span></header>
<div style="flex: 1 1 0; min-height: 0; overflow: hidden">
 <div style="padding: {X} {L} 0"><h1 style="font-size: {T_2XL}; line-height: 1.1">Work</h1>
 <p style="margin-top: {S}; display: flex; gap: {M}; font-size: {T_SM}; color: {MUT}"><span>3 active</span><span style="color: {INK2}; font-weight: 600">15 in review</span></p></div>
 <section aria-labelledby="act" style="margin-top: {XL}">
  <div style="padding: 0 {L}"><h2 id="act" style="font-family: var(--font-body); font-size: {T_SM}; font-weight: 600; letter-spacing: 0; color: {INK2}">Active</h2></div>
  <ul style="list-style: none; margin: {S} 0 0; padding: 0; border-top: 1px solid {RULE}">
   {act("Audit log export", 2, 6, 1, "Build", "3 sessions, 1 needs you")}
   {act("Docs site search", 4, 5, 3, "Verify", "1 session working")}
  </ul>
 </section>
 <section aria-labelledby="rv" style="margin-top: {XL}">
  <div style="padding: 0 {L}; display: flex; align-items: baseline; justify-content: space-between"><h2 id="rv" style="font-family: var(--font-body); font-size: {T_SM}; font-weight: 600; letter-spacing: 0; color: {INK2}">In review</h2><span style="font-size: {T_SM}; color: {MUT}">4 of 15 shown</span></div>
  <ul style="list-style: none; margin: {S} 0 0; padding: 0; border-top: 1px solid {RULE}">{reviews}</ul>
 </section>
</div>
<div style="flex: none; padding: {M} {L} {L}; border-top: 1px solid {RULE}; background: {P}">
 <div style="display: flex; gap: {S}">{btn("Close 3 as done", "primary", "check", grow=True, height=48)}</div>
 <p style="margin-top: {S}; font-size: {T_XS}; color: {MUT}">You will see the 3 items before anything closes.</p>
</div>'''
    return body


# ======================= MACHINES =======================
def machines():
    def mrow(name, st, ic, col, addr, act="", note="", last=False, dim=False):
        bd = "" if last else f"border-bottom: 1px solid {RULE};"
        op = ""
        a = f'<span style="flex: none">{act}</span>' if act else ""
        n = f'<p style="margin-top: {X}; font-size: {T_SM}; color: {INK2}">{note}</p>' if note else ""
        return (f'<li style="display: flex; align-items: center; justify-content: space-between; gap: {S}; min-height: 72px; padding: {S} {L}; {bd}">'
                f'<div style="min-width: 0; flex: 1 1 0"><div style="display: flex; align-items: center; gap: {M}"><span style="font-size: {T_MD}; font-weight: 600">{name}</span>{status(st, ic, col)}</div>'
                f'<p style="margin-top: {X}; font-family: {MONO}; font-size: {T_SM}; color: {MUT}">{addr}</p>{n}</div>{a}</li>')

    def more(n):
        return (f'<button type="button" class="b b-icon" aria-label="More for {n}" style="display: grid; place-items: center; width: 44px; height: 44px; margin-right: -10px; padding: 0; border: 0; border-radius: var(--radius-pill); background: transparent; color: {MUT}">{svg(I["more"], 20)}</button>')

    def sm(label_, kind="ghost"):
        return btn(label_, kind, height=44, extra=f"font-size: {T_SM};")

    needs = (mrow("m1", "Reconnecting", "ring", AMB, "pawan@m1:22", sm("Retry"), "No connection. Check it is online, then retry.")
             + mrow("build-box", "Not connected", "wifi_off", MUT, "pawan@build-box:22", sm("Retry"), "Last heard 2 hours ago.")
             + mrow("pi-lab", "Key changed", "alert", AMB, "pawan@pi-lab:22", sm("Review key"), "The host key is not the one you trusted. Nothing was sent.", last=True))

    ok = (mrow("iki", "Connected", "check", MUT, "pawan@iki:2224", more("iki"))
          + mrow("niri", "Connected", "check", MUT, "pawan@niri:22", more("niri"))
          + mrow("studio", "Connected", "check", MUT, "pawan@studio:22", more("studio"), last=True))

    body = f'''
{top_actions("back", "Back", icon_btn("plus", "Add machine"))}
<div style="flex: 1 1 0; min-height: 0; overflow: hidden">
 <div style="padding: {X} {L} 0"><h1 style="font-size: {T_2XL}; line-height: 1.1">Machines</h1>
 <p style="margin-top: {S}; display: flex; flex-wrap: wrap; gap: 0 {M}; font-size: {T_SM}; color: {MUT}"><span>3 connected</span><span style="color: {AMB}; font-weight: 600">3 need a look</span></p></div>
 <section aria-labelledby="nl" style="margin-top: {XL}">
  <div style="padding: 0 {L}"><h2 id="nl" style="font-family: var(--font-body); font-size: {T_SM}; font-weight: 600; letter-spacing: 0; color: {AMB}">Need a look</h2></div>
  <ul style="list-style: none; margin: {S} 0 0; padding: 0; border-top: 1px solid {RULE}; border-bottom: 1px solid {RULE}">{needs}</ul>
 </section>
 <section aria-labelledby="cn" style="margin-top: {XL}">
  <div style="padding: 0 {L}"><h2 id="cn" style="font-family: var(--font-body); font-size: {T_SM}; font-weight: 600; letter-spacing: 0; color: {INK2}">Connected</h2></div>
  <ul style="list-style: none; margin: {S} 0 0; padding: 0; border-top: 1px solid {RULE}">{ok}</ul>
 </section>
</div>
{tabbar("Machines", {"Agents": "1", "Work": "15"})}'''
    return body


if __name__ == "__main__":
    write("H-Board.dc.html", "Board, Hallmark Dusk", board())
    write("H-Agent.dc.html", "Agent, Hallmark Dusk", agent())
    write("H-Work.dc.html", "Work, Hallmark Dusk", work())
    write("H-Machines.dc.html", "Machines, Hallmark Dusk", machines())
    print("wrote 4 files")
