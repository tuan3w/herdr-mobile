"""Redesign of every herdr-mobile screen, 2026-12-17 audit. python3 gen/screens.py writes project/*.dc.html.
Look: the Ledger (docs/DESIGN.md). Data is fictional; machine names are the owner's aliases."""
import sys; sys.path.insert(0, 'gen')
from kit_u import write, svg, I, C

I.update(
  search='<circle cx="11" cy="11" r="7"/><path d="m21 21-4.3-4.3"/>',
  folder='<path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.7-.9l-.8-1.2A2 2 0 0 0 7.9 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2z"/>',
  up='<path d="m18 15-6-6-6 6"/>', left='<path d="m15 18-6-6 6-6"/>', right='<path d="m9 18 6-6-6-6"/>',
  corner='<path d="M9 10 4 15l5 5"/><path d="M20 4v7a4 4 0 0 1-4 4H4"/>', file='<path d="M14 3H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9z"/><path d="M14 3v6h6"/>',
  image='<rect x="3" y="3" width="18" height="18" rx="2"/><circle cx="9" cy="9" r="2"/><path d="m21 15-3.1-3.1a2 2 0 0 0-2.8 0L6 21"/>',
  bell_off='<path d="M8.7 3A6 6 0 0 1 18 8a21 21 0 0 0 .6 5M17 17H3s3-2 3-9a4.7 4.7 0 0 1 .3-1.7M10.3 21a1.9 1.9 0 0 0 3.4 0M2 2l20 20"/>',
)
MONO = "'Martian Mono', ui-monospace, monospace"
JB = "'JetBrains Mono', ui-monospace, monospace"
bg, s1, s2, tx, t2, t3, line, amber, ink, blue, green, red = (C[k] for k in "bg s1 s2 tx t2 t3 line amber ink blue green red".split())
ELL = "white-space: nowrap; overflow: hidden; text-overflow: ellipsis"
EXTRA = ""

def mono(t, c=t3, s=12, w=400): return f'<span style="font: {w} {s}px {MONO}; color: {c}; font-variant-numeric: tabular-nums">{t}</span>'
def where(host, mach=None, c=t2):  # the place: host · machine, mono, said once per row group
    return mono(f'{host} · {mach}' if mach else host, c, 12, 500)
def ibtn(icon, label, c=t2): return f'<button aria-label="{label}" style="width: 44px; height: 44px; border: 0; background: transparent; color: {c}; display: grid; place-items: center; padding: 0">{svg(I[icon], 22)}</button>'
def top(title, sub, right=""):
    return f'<header style="padding: 12px 8px 0 20px; display: flex; align-items: flex-start; justify-content: space-between"><div style="min-width: 0"><h1 style="margin: 0; font-size: 32px; line-height: 40px; font-weight: 600; letter-spacing: -0.02em">{title}</h1><div style="margin-top: 4px; min-height: 20px; font-size: 13px; color: {t2}">{sub}</div></div><div style="display: flex">{right}</div></header>'
def bar(title, sub, right="", lead="back"):  # inner screen top bar: back, title, the place under it
    return f'<header style="padding: 8px 8px 8px 4px; display: flex; align-items: center; gap: 4px; border-bottom: 1px solid {line}">{ibtn(lead, "Back")}<div style="flex: 1; min-width: 0"><div style="font-size: 16px; line-height: 20px; font-weight: 600; {ELL}">{title}</div><div style="{ELL}">{sub}</div></div>{right}</header>'
def sec(label, count="", right="", pad="24px 20px 4px"):
    return f'<div style="display: flex; align-items: center; gap: 12px; padding: {pad}; min-height: 20px"><span style="font-size: 13px; color: {t2}; font-weight: 600">{label}</span>{mono(count) if count else ""}<span style="flex: 1; height: 1px; background: {line}"></span>{right}</div>'
def machead(mach, host, kind, n, href="Machine.dc.html"):  # a machine section on the board: the place is structure
    on = f'<span style="font-size: 13px; color: {t3}">on {host} · {kind}</span>' if host else f'<span style="font-size: 13px; color: {t3}">{kind}</span>'
    return f'<a href="{href}" style="display: flex; align-items: baseline; gap: 8px; padding: 24px 20px 6px; text-decoration: none; color: inherit; border-bottom: 1px solid {line}">{mono(mach, tx, 15, 500)}{on}<span style="flex: 1"></span>{mono(n, t3)}</a>'
def strip(done, total, cur):  # one tick per task, current one taller (desktop task strip)
    t = "".join(f'<span style="flex: 1; height: {10 if i == cur else 6}px; background: {tx if i < done else (blue if i == cur else line)}"></span>' for i in range(total))
    return f'<div style="display: flex; gap: 2px; align-items: flex-end; height: 10px">{t}</div>'
def row(title, sub, right, rc=t3, href="Chat.dc.html", extra="", dim=False, h=64):
    return f'<a href="{href}" style="display: block; padding: 10px 20px; min-height: {h}px; box-sizing: border-box; text-decoration: none; color: inherit; border-bottom: 1px solid {line}"><div style="display: flex; align-items: baseline; gap: 12px"><span style="flex: 1; min-width: 0; font-size: 16px; font-weight: 500; color: {t3 if dim else tx}; {ELL}">{title}</span>{mono(right, rc, 12, 600 if rc == amber else 400)}</div><div style="font-size: 13px; color: {t2}; margin-top: 2px; {ELL}">{sub}</div>{extra}</a>'
def btn(label, primary=False, flex=1, icon=None):
    st = f"background: {tx}; color: {bg}; border: 0" if primary else f"background: {s2}; color: {tx}; border: 0"
    return f'<button style="flex: {flex}; height: 48px; {st}; font-size: 15px; font-weight: 600; display: flex; align-items: center; justify-content: center; gap: 8px">{svg(I[icon], 18) if icon else ""}{label}</button>'
def keycap(k, w=None, on=False): return f'<button style="{"flex: 1;" if not w else f"width: {w}px;"} height: 44px; border: 0; background: {s2 if not on else tx}; color: {tx if not on else bg}; font: 500 13px {JB}; padding: 0">{k}</button>'
def keys(*rows): return "".join(f'<div style="display: flex; gap: 4px; margin-top: 4px">{"".join(keycap(k) for k in r)}</div>' for r in rows)
def composer(ph="Message build", chips=True):
    ch = f'<div style="display: flex; gap: 8px; margin-bottom: 8px">{"".join(f"""<button style="height: 36px; padding: 0 12px; border: 0; background: {s2}; color: {t2}; font-size: 13px">{c}</button>""" for c in ["/ commands", "continue", "run the tests"])}</div>' if chips else ""
    return f'{ch}<div style="display: flex; align-items: center; height: 48px; background: {s2}">{ibtn("clip", "Attach")}<span style="flex: 1; color: {t3}">{ph}</span>{ibtn("mic", "Dictate")}</div>'
def nav(active):
    items = [("Agents", "bot", "1"), ("Work", "list", ""), ("Machines", "server", "")]
    cells = "".join(f'<a href="{n}.dc.html" style="flex: 1; height: 56px; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 4px; text-decoration: none; color: {tx if n == active else t3}; position: relative; box-sizing: border-box; border-top: 2px solid {tx if n == active else "transparent"}">{svg(I[i], 20)}<span style="font-size: 12px; font-weight: 500">{n}</span>{f"""<span style="position: absolute; top: 6px; left: calc(50% + 10px); font: 600 12px {MONO}; color: {amber}">{b}</span>""" if b else ""}</a>' for n, i, b in items)
    return f'<nav style="position: absolute; left: 0; right: 0; bottom: 0; height: 84px; padding-bottom: 28px; box-sizing: border-box; display: flex; background: {bg}; border-top: 1px solid {line}">{cells}</nav>'
def sheet(body, h=520):  # one sheet frame over a dimmed screen
    return f'<div style="position: absolute; inset: 0; background: rgba(0,0,0,0.6)"></div><section style="position: absolute; left: 0; right: 0; bottom: 0; height: {h}px; background: {s1}; border-top: 1px solid {line}"><div style="width: 36px; height: 4px; background: {line}; margin: 8px auto 4px"></div>{body}</section>'
def ask_slab(place, age, q, cmd):
    return f'''<section style="padding: 16px 20px 20px; background: {amber}; color: {ink}">
<div style="display: flex; justify-content: space-between; align-items: baseline"><span style="font: 600 13px {MONO}">{place}</span><span style="font: 500 12px {MONO}">{age}</span></div>
<div style="margin-top: 8px; font-size: 20px; line-height: 24px; font-weight: 600">{q}</div>
<pre style="margin: 12px 0 16px; padding: 12px; background: {ink}; color: #f6dfae; font: 400 13px/20px {JB}; white-space: pre-wrap">{cmd}</pre>
<div style="display: flex; gap: 8px"><button style="flex: 1; height: 48px; border: 0; background: rgba(22,16,2,0.12); color: {ink}; font-weight: 600">Deny</button><button style="flex: 1.6; height: 48px; border: 0; background: {ink}; color: {amber}; font-weight: 600; display: flex; align-items: center; justify-content: center; gap: 8px">{svg(I["check"], 18)}Hold to approve</button></div></section>'''
def W(name, title, body, **kw): write(f"project/{name}.dc.html", title, body, extra_css=EXTRA, **kw)

# ---------------- Board
group_extra = f'<div style="margin-top: 10px">{strip(31, 34, 31)}</div><div style="display: flex; gap: 12px; margin-top: 6px">{mono("phase 7/10", t2)}{mono("31/34", t2)}<span style="flex: 1"></span>{mono("#3728", t2)}{mono("CI pass", green)}</div>'
board = top("Agents", f'<span style="color: {amber}">1 needs you</span> · 1 asked · 2 working · 4 idle', ibtn("plus", "New agent session") + ibtn("gear", "Settings")) + f'''
<div style="margin-top: 12px">{ask_slab("iki · rei", "2m", "Run this command?", "pnpm prisma migrate deploy")}</div>
<div style="height: 436px; overflow: hidden">
{machead("ichi", "iki", "wsl", "2")}
{row("Account lifecycle", "2 sessions · ABC-1370 · feat/account-lifecycle", "idle", extra=group_extra, href="Chat-asked.dc.html")}
{row("Billing limits CI", "Shall I start with #3740?", "asked 9m", amber, href="Chat-asked.dc.html")}
{machead("iki", None, "windows", "2")}
{row("herdr-mobile audit", "Writing the redesign canvas", "working 1m", blue)}
{row("ECU adapter harness", "No new results", "idle 14m")}
<a href="Machines.dc.html" style="display: flex; align-items: center; gap: 12px; padding: 14px 20px; text-decoration: none; color: {t2}; font-size: 13px">{svg(I["wifi_off"], 16)}<span style="flex: 1">m1, m1 · rei, m1 · ichi not connected, 2h</span>{svg(I["chev"], 16)}</a>
</div>''' + nav("Agents")
W("Board", "Board: by machine", board)

# Board, selection mode: a group row selects too, the bar never covers a row, Close is held
sel = lambda on: f'<span style="width: 20px; height: 20px; flex: none; box-sizing: border-box; border: 1.5px solid {tx if on else t3}; background: {tx if on else "transparent"}; display: grid; place-items: center; color: {bg}">{svg(I["check"], 14, bg, 3) if on else ""}</span>'
def srow(on, title, sub, right):
    return f'<div style="display: flex; align-items: center; gap: 16px; padding: 10px 20px; min-height: 64px; box-sizing: border-box; border-bottom: 1px solid {line}; background: {"rgba(255,255,255,0.043)" if on else "transparent"}">{sel(on)}<div style="flex: 1; min-width: 0"><div style="display: flex; gap: 12px; align-items: baseline"><span style="flex: 1; font-size: 16px; font-weight: 500; {ELL}">{title}</span>{mono(right)}</div><div style="font-size: 13px; color: {t2}; {ELL}">{sub}</div></div></div>'
selb = f'''<header style="height: 64px; padding: 0 8px 0 4px; display: flex; align-items: center; border-bottom: 1px solid {line}">{ibtn("x", "Cancel")}<span style="flex: 1; font-size: 16px; font-weight: 600">2 selected</span><button style="height: 44px; padding: 0 12px; border: 0; background: transparent; color: {blue}; font-weight: 600">All idle</button></header>
{machead("ichi", "iki", "wsl", "2")}{srow(True, "Account lifecycle", "2 sessions · ABC-1370", "idle")}{srow(False, "Billing limits CI", "Shall I start with #3740?", "asked")}
{machead("iki", None, "windows", "2")}{srow(False, "herdr-mobile audit", "Writing the redesign canvas", "working")}{srow(True, "ECU adapter harness", "No new results", "idle")}
<div style="height: 132px"></div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 12px 20px 28px; background: {s1}; border-top: 1px solid {line}"><div style="font-size: 13px; color: {t2}; margin-bottom: 8px">Account lifecycle closes 2 tabs on ichi; its record is marked done.</div><div style="display: flex; gap: 8px">{btn("Message")}{btn("Stop")}<button style="flex: 1.3; height: 48px; border: 0; background: rgba(239,107,107,0.16); color: #f27b7b; font-weight: 600">Hold to close</button></div></div>'''
W("Board-select", "Board: selection", selb)

# ---------------- Work list: the desktop's five columns, each card says where
def wcard(title, place, sub, right, rc=t3, extra=""):
    return f'<a href="Work-item.dc.html" style="display: block; padding: 12px 20px; text-decoration: none; color: inherit; border-bottom: 1px solid {line}"><div>{where(*place)}</div><div style="display: flex; gap: 12px; align-items: baseline; margin-top: 4px"><span style="flex: 1; min-width: 0; font-size: 16px; font-weight: 500; {ELL}">{title}</span>{mono(right, rc)}</div><div style="font-size: 13px; color: {t2}; margin-top: 2px; {ELL}">{sub}</div>{extra}</a>'
work = top("Work", "1 needs you · 2 in progress · 6 in review", ibtn("plus", "New work")) + f'''
{sec("Needs you", "1")}{wcard("Schema migrations", ("iki", "rei"), "Approve pnpm prisma migrate deploy", "2m", amber)}
{sec("In progress", "2")}{wcard("Account lifecycle", ("iki", "ichi"), "Next: 5.4 store the report", "7/10", tx, f'<div style="margin-top: 8px">{strip(31, 34, 31)}</div>')}
{wcard("herdr-mobile audit", ("iki", None), "Next: publish the canvas", "2/5", tx)}
{sec("Idle", "1")}{wcard("ECU adapter harness", ("iki", None), "Next: optional rm of untracked files", "14m")}
{sec("Review", "6", f'<span style="font-size: 13px; color: {t3}">2 ready to close</span>')}{wcard("Billing limits CI", ("iki", "ichi"), "#3740 open · CI pass · review requested", "review")}
''' + nav("Work")
W("Work", "Work: five columns", work)

# ---------------- Work item: sessions first (the fix), then next, tasks, PR, actions
def sess(title, sub, right, rc=t3):
    return f'<a href="Chat-asked.dc.html" style="display: flex; align-items: center; gap: 12px; min-height: 56px; padding: 6px 20px; text-decoration: none; color: inherit; border-bottom: 1px solid {line}"><div style="flex: 1; min-width: 0"><div style="font-size: 15px; font-weight: 500; {ELL}">{title}</div><div style="font-size: 13px; color: {t2}; {ELL}">{sub}</div></div>{mono(right, rc)}{svg(I["chev"], 16, t3)}</a>'
def task(mark, n, t, cur=False):
    mk = {"v": svg(I["check"], 14, tx, 2.5), "c": svg(I["check"], 14, t3, 2), "o": f'<span style="width: 10px; height: 10px; border: 1.5px solid {blue if cur else t3}; display: block"></span>'}[mark]
    return f'<div style="display: flex; gap: 12px; align-items: baseline; padding: 6px 0"><span style="width: 16px; flex: none; display: grid; place-items: center">{mk}</span>{mono(n, t3)}<span style="flex: 1; font-size: 14px; color: {tx if cur else t2}; {ELL}">{t}</span></div>'
witem = bar("Account lifecycle", where("iki", "ichi") + f'<span style="font-size: 13px; color: {t3}"> · feat/account-lifecycle</span>', ibtn("more", "More")) + f'''
<div style="padding: 16px 20px 0"><div style="font-size: 15px; line-height: 22px">Draft PRs open and green: #3728, #3743 to #3748 stacked. 8.1 verified.</div>
<div style="margin-top: 12px; font-size: 13px; color: {t2}">Next</div><div style="font-size: 15px">5.4 Store the report as an audit entry</div></div>
{sec("Sessions", "1 live")}
{sess("lifecycle", "Asked you 3 questions · 9m", "asked", amber)}
<div style="padding: 8px 20px 0; font-size: 13px; color: {t3}">1 handed-off session hidden, as on desktop. <span style="color: {t2}; text-decoration: underline">Show</span></div>
{sec("Phase 7 of 10 · Purge job", "31/34")}
<div style="padding: 8px 20px 0">{strip(31, 34, 31)}<div style="margin-top: 8px">{task("v", "5.2", "Purge job skips held accounts")}{task("c", "5.3", "Report counts per tenant")}{task("o", "5.4", "Store the report as an audit entry", True)}{task("o", "5.5", "Alert on a failed purge")}</div>
<div style="font-size: 13px; color: {t3}; padding-top: 4px">All 10 phases</div></div>
{sec("Pull request")}
<div style="padding: 8px 20px; display: flex; gap: 12px; align-items: baseline">{mono("#3728", tx, 13)}<span style="font-size: 14px; color: {t2}">draft</span>{mono("CI pass", green, 13)}<span style="flex: 1"></span>{mono("checked 17h", amber, 12)}</div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 12px 20px 28px; background: {bg}; border-top: 1px solid {line}; display: flex; gap: 8px">{btn("Verify tasks")}{btn("Hand off")}{btn("Open chat", True)}</div>'''
W("Work-item", "Work item", witem)

# ---------------- Chat (working): one header for chat and terminal; work strip is one line
def chathead(title, state, sc, place=("iki", "ichi"), work=True):
    h = bar(title, where(*place) + f'<span style="font-size: 13px; color: {t3}"> · </span>' + mono(state, sc), ibtn("term", "Terminal") + ibtn("more", "More"))
    return h if not work else h + \
        f'<a href="Work-item.dc.html" style="display: flex; align-items: center; gap: 12px; height: 40px; padding: 0 20px; text-decoration: none; color: {t2}; border-bottom: 1px solid {line}; font-size: 13px">{mono("7/10", tx)}<span style="flex: 1; {ELL}">5.4 Store the report as an audit entry</span>{mono("31/34", t2)}{svg(I["chev"], 14, t3)}</a>'
def step(t, txt): return f'<div style="display: flex; align-items: baseline; min-height: 28px"><span style="width: 52px; flex: none">{mono(t)}</span><span style="font-size: 13px; color: {t2}">{txt}</span></div>'
chat = chathead("lifecycle", "working", blue) + f'''
<div style="padding: 20px; height: 520px; overflow: hidden">
<p style="margin: 0 0 12px; font-size: 16px; line-height: 24px">Moved the Playwright spec into the hub at <span style="font: 400 13px {JB}; background: rgba(255,255,255,0.05); padding: 1px 4px">openspec/work/…/tests/</span>, as the new rules require.</p>
<p style="margin: 0 0 16px; font-size: 15px; line-height: 22px; color: {t2}">Squashing the PR to one commit needs a force-push, so I will ask before that.</p>
{step("14:02", "Edited 4 files, +212 −38")}{step("14:03", "Ran pnpm lint")}{step("14:05", "Running pnpm test purge")}
</div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 8px 20px 28px; background: {bg}">{composer("Message lifecycle")}</div>'''
W("Chat", "Chat: working", chat)

# ---------------- Chat (asked, keyboard open): strip folds away, keys live above the keyboard, approve-phrases are not chips
kb = f'<div style="position: absolute; left: 0; right: 0; bottom: 0; height: 300px; background: #1f2122; display: grid; place-items: center; color: {t3}; font-size: 13px">keyboard</div>'
asked = bar("Billing limits CI", where("iki", "ichi") + f'<span style="font-size: 13px; color: {t3}"> · </span>' + mono("asked 9m", amber)) + f'''
<div style="padding: 16px 20px 0; height: 190px; overflow: hidden">
<p style="margin: 0; font-size: 15px; line-height: 22px; color: {t2}">Three PRs touch the same constraint. Order matters for the migration.</p>
<div style="margin-top: 12px; padding: 12px 14px; background: rgba(242,177,60,0.16); font-size: 15px; line-height: 22px">Shall I start with #3740?</div></div>
<div style="position: absolute; left: 0; right: 0; bottom: 300px; padding: 8px 20px 8px; background: {bg}; border-top: 1px solid {line}">
<div style="display: flex; gap: 4px">{keycap("esc")}{keycap("tab")}{keycap("⇧tab")}{keycap("↑")}{keycap("↓")}{keycap("←")}{keycap("→")}{keycap("⏎")}</div>
<div style="display: flex; align-items: center; height: 48px; background: {s2}; margin-top: 8px">{ibtn("clip", "Attach")}<span style="flex: 1; color: {tx}">yes, start with 3740 then|</span><button aria-label="Send" style="width: 44px; height: 44px; border: 0; background: {tx}; color: {bg}; display: grid; place-items: center; margin-right: 2px">{svg(I["send"], 20)}</button></div></div>{kb}'''
W("Chat-asked", "Chat: asked, typing", asked)

# ---------------- Chat (permission ask docked): the command is the biggest thing; menu as rows, never arrow-key guessing
ask = chathead("Schema migrations", "needs you", amber, ("iki", "rei"), False) + f'''
<div style="padding: 20px; height: 300px; overflow: hidden"><p style="margin: 0; font-size: 15px; line-height: 22px; color: {t2}">Migrations are written and tested against a copy. Applying them to the dev database next.</p>{step("14:20", "Ran pnpm test db · 48 passed")}</div>
<section style="position: absolute; left: 0; right: 0; bottom: 0; padding: 16px 20px 28px; background: {amber}; color: {ink}">
<div style="font-size: 13px; font-weight: 600">Bash · run in ~/src/app</div>
<pre style="margin: 10px 0 12px; padding: 12px; background: {ink}; color: #f6dfae; font: 400 14px/20px {JB}; white-space: pre-wrap">pnpm prisma migrate deploy</pre>
{"".join(f'<button style="display: flex; width: 100%; align-items: center; gap: 12px; height: 48px; border: 0; border-top: 1px solid rgba(22,16,2,0.2); background: transparent; color: {ink}; font-size: 15px; font-weight: {600 if i == 0 else 500}; text-align: left; padding: 0">{mono(str(i+1), ink, 12, 600)}<span style="flex: 1">{t}</span>{h}</button>' for i, (t, h) in enumerate([("Yes", '<span style="font-size: 12px">hold</span>'), ("Yes, and don’t ask again here", '<span style="font-size: 12px">hold</span>'), ("No, tell it what to do instead", "")]))}
</section>'''
W("Chat-ask", "Chat: permission ask", ask)

# ---------------- Terminal: same header, wraps, keys in two fixed rows (no sideways scroll)
lines = ["⏺ Bash(pnpm test purge)", "  ⎿  PASS  purge.spec.ts (12)", "     PASS  report.spec.ts (8)", "     FAIL  alert.spec.ts", "       expected 1 call, got 0", "", "✻ Fixing the alert hook…", "", "  ⏵⏵ auto mode on (shift+tab to cycle)"]
term = bar("lifecycle", where("iki", "ichi") + f'<span style="font-size: 13px; color: {t3}"> · terminal · </span>' + mono("working", blue), ibtn("bot", "Chat") + ibtn("more", "More")) + f'''
<pre style="margin: 0; padding: 12px 16px; height: 500px; background: {s1}; font: 400 12.5px/19px {JB}; color: {tx}; white-space: pre-wrap; overflow: hidden">{chr(10).join(lines)}</pre>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 4px 8px 28px; background: {bg}; border-top: 1px solid {line}">{keys(["esc", "tab", "⇧tab", "↑", "↓", "←", "→", "⏎"], ["ctrl", "alt", "^C", "1", "2", "3", "/", "@"])}
<div style="display: flex; align-items: center; height: 44px; background: {s2}; margin-top: 8px; padding-left: 12px"><span style="flex: 1; color: {t3}; font: 400 13px {JB}">Type to the terminal</span>{ibtn("send", "Send")}</div></div>'''
W("Terminal", "Terminal", term)

# ---------------- Session switcher: grouped by machine, like the board
sw = chat + sheet(f'''<div style="padding: 8px 20px 4px; display: flex; align-items: baseline"><span style="flex: 1; font-size: 20px; font-weight: 600">Switch agent</span>{mono("6", t3)}</div>
{machead("ichi", "iki", "wsl", "2")}{row("lifecycle", "Account lifecycle · here", "working", blue, h=56)}{row("Billing limits CI", "Shall I start with #3740?", "asked", amber, h=56)}
{machead("rei", "iki", "wsl", "1")}{row("Schema migrations", "Waiting for you", "needs you", amber, h=56)}
{machead("iki", None, "windows", "2")}{row("herdr-mobile audit", "Writing the canvas", "working", blue, h=56)}''', 600)
W("Switcher", "Session switcher", sw)

# ---------------- Session menu: where first, then what to open
def mrow(icon, label, sub=""): return f'<button style="display: flex; width: 100%; align-items: center; gap: 16px; min-height: 52px; padding: 0 20px; border: 0; background: transparent; color: {tx}; text-align: left">{svg(I[icon], 20, t2)}<span style="flex: 1; font-size: 16px">{label}</span>{mono(sub, t3) if sub else ""}</button>'
menu = chat + sheet(f'''<div style="padding: 8px 20px 12px; border-bottom: 1px solid {line}"><div style="font-size: 20px; font-weight: 600">lifecycle</div><div style="margin-top: 4px">{where("iki", "ichi", tx)}<span style="font-size: 13px; color: {t2}"> · ~/src/wrk/if/projects/app/feat-account-lifecycle</span></div></div>
{mrow("list", "Work item", "7/10")}{mrow("folder", "Files", "3 changed")}{mrow("term", "Show terminal")}{mrow("bot", "Mode and model", "Opus 5.5")}{mrow("branch", "Copy session link")}''', 460)
W("Session-menu", "Session menu", menu)

# ---------------- Machines: host is the section, its machines sit under it, one Retry per host
def mach(name, kind, sub, state, sc=t2, off=False):
    return f'<a href="Machine.dc.html" style="display: flex; align-items: center; gap: 12px; min-height: 60px; padding: 8px 20px 8px 36px; box-sizing: border-box; text-decoration: none; color: inherit; border-bottom: 1px solid {line}"><div style="flex: 1; min-width: 0"><div style="display: flex; gap: 8px; align-items: baseline">{mono(name, t3 if off else tx, 16, 500)}<span style="font-size: 13px; color: {t3}">{kind}</span></div><div style="font-size: 13px; color: {t3 if off else t2}">{sub}</div></div>{mono(state, sc)}</a>'
def host(name, sub, right=""):
    return f'<div style="display: flex; align-items: center; gap: 12px; padding: 24px 20px 8px; border-bottom: 1px solid {line}">{svg(I["server"], 18, t2)}<div style="flex: 1">{mono(name, tx, 15, 600)}<span style="font-size: 13px; color: {t3}">  {sub}</span></div>{right}</div>'
retry = f'<button style="height: 36px; padding: 0 12px; border: 0; background: {s2}; color: {tx}; font-size: 13px; font-weight: 600">Retry</button>'
machines = top("Machines", "4 of 7 connected · 3 hosts", ibtn("plus", "Add machine")) + f'''
{host("iki", "pawan@iki · 3 machines")}{mach("iki", "windows", "2 agents · :2224", "live")}{mach("rei", "wsl", "1 agent · 1 needs you · :2222", "live", amber)}{mach("ichi", "wsl", "2 agents · :2223", "live")}
{host("niri", "pawan@niri")}{mach("niri", "linux", "No agents", "live")}
{host("m1", "not connected · last heard 2h", retry)}{mach("m1", "macos", "No connection to m1. Is it awake?", "offline", t3, True)}{mach("rei", "orbstack", "Waits for m1", "offline", t3, True)}{mach("ichi", "orbstack", "Waits for m1", "offline", t3, True)}
''' + nav("Machines")
W("Machines", "Machines by host", machines)

# ---------------- Machine detail: tabs are sessions, named as on the board
def tab(title, sub, state, sc=t3):
    return f'<a href="Chat.dc.html" style="display: flex; align-items: center; gap: 12px; min-height: 56px; padding: 6px 20px 6px 36px; text-decoration: none; color: inherit; border-bottom: 1px solid {line}"><div style="flex: 1; min-width: 0"><div style="font-size: 15px; font-weight: 500; {ELL}">{title}</div><div style="font-size: 13px; color: {t2}; {ELL}">{sub}</div></div>{mono(state, sc)}</a>'
mdet = bar("ichi", f'<span style="font-size: 13px; color: {t2}">wsl on </span>{where("iki")}<span style="font-size: 13px; color: {t2}"> · herdr-core 0.1.23 · live</span>', ibtn("folder", "Files") + ibtn("more", "More")) + f'''
{sec("Spaces", "2")}
<div style="display: flex; align-items: baseline; gap: 8px; padding: 16px 20px 6px">{svg(I["folder"], 16, t2)}<span style="font-size: 15px; font-weight: 600">app</span>{mono("2 tabs", t3)}<span style="flex: 1"></span>{ibtn("plus", "New tab in app")}</div>
{tab("lifecycle", "Account lifecycle · feat/account-lifecycle", "working", blue)}{tab("Billing limits CI", "feat/billing-limits", "asked", amber)}
<div style="display: flex; align-items: baseline; gap: 8px; padding: 16px 20px 6px">{svg(I["folder"], 16, t2)}<span style="font-size: 15px; font-weight: 600">den</span>{mono("0 tabs", t3)}</div>
<div style="padding: 4px 20px 4px 36px; font-size: 13px; color: {t3}">No tabs. 3 finished hidden. <span style="color: {t2}; text-decoration: underline">Show</span></div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 12px 20px 28px; border-top: 1px solid {line}; display: flex">{btn("New agent here", True, icon="plus")}</div>'''
W("Machine", "Machine detail", mdet)

# ---------------- New agent: where first, offline shown dimmed with reason, one Start
def chip(t, on=False, off=False): return f'<button style="height: 40px; padding: 0 14px; border: 0; background: {"rgba(143,176,214,0.16)" if on else s2}; color: {t3 if off else tx}; font-size: 14px; font-weight: {600 if on else 500}">{t}</button>'
new = bar("New agent", f'<span style="font-size: 13px; color: {t2}">Starts a tab and opens it</span>', lead="x") + f'''
<div style="padding: 20px">
<div style="font-size: 13px; color: {t2}; font-weight: 600; margin-bottom: 8px">Where</div>
<div style="display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 4px">{"".join(f'<button style="height: 52px; border: 0; background: {"rgba(143,176,214,0.16)" if on else s2}; color: {t3 if off else tx}; text-align: left; padding: 0 12px"><div style="font: 500 12px {MONO}; white-space: nowrap">{m}</div><div style="font-size: 11px; color: {t3}">{s}</div></button>' for m, s, on, off in [("iki · ichi", "wsl", True, False), ("iki · rei", "wsl", False, False), ("iki", "windows", False, False), ("niri", "linux", False, False), ("m1", "offline 2h", False, True), ("m1 · rei", "offline 2h", False, True)])}</div>
<div style="font-size: 13px; color: {t2}; font-weight: 600; margin: 24px 0 8px">Folder</div>
<div style="display: flex; align-items: center; height: 48px; background: {s2}; padding-left: 12px">{svg(I["folder"], 18, t2)}<span style="flex: 1; margin-left: 12px; font: 400 13px {JB}; {ELL}">~/src/wrk/if/projects/app/main</span>{ibtn("chev", "Browse")}</div>
<div style="margin-top: 8px; display: flex; flex-direction: column">{"".join(f'<button style="display: flex; height: 40px; align-items: center; border: 0; background: transparent; color: {t2}; padding: 0; font: 400 12.5px {JB}; text-align: left">{p}</button>' for p in ["…/projects/app/feat-account-lifecycle", "…/projects/app/feat-billing-limits", "~/src/wrk/if"])}</div>
<div style="font-size: 13px; color: {t2}; font-weight: 600; margin: 20px 0 8px">Agent</div>
<div style="display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 4px">{chip("Claude Code", True)}{chip("Codex")}{chip("pi")}{chip("Cursor")}{chip("Copilot")}{chip("omp", off=True)}</div>
<div style="font-size: 12px; color: {t3}; margin-top: 8px">omp is not installed on iki · ichi.</div>
</div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 12px 20px 28px; border-top: 1px solid {line}; background: {bg}; display: flex">{btn("Start on iki · ichi", True)}</div>'''
W("New-agent", "New agent", new)

# ---------------- Attach sheet: one frame, tabs as a segment, the machine named
seg = lambda items, a: f'<div style="display: flex; gap: 2px; background: {s2}; padding: 2px">{"".join(f"""<button style="flex: 1; height: 36px; border: 0; background: {s1 if i == a else "transparent"}; color: {tx if i == a else t2}; font-size: 13.5px; font-weight: 600">{t}</button>""" for i, t in enumerate(items))}</div>'
frow = lambda icon, name, meta: f'<div style="display: flex; align-items: center; gap: 12px; height: 52px; padding: 0 20px; border-bottom: 1px solid {line}">{svg(I[icon], 18, t2)}<span style="flex: 1; font-size: 15px; {ELL}">{name}</span>{mono(meta)}</div>'
att = chat + sheet(f'''<div style="padding: 8px 20px 12px">{seg(["Photos", "Phone files", "On iki · ichi"], 2)}</div>
<div style="padding: 0 20px 8px; font-size: 13px; color: {t2}">Changed in the last hour · <span style="text-decoration: underline">All files</span></div>
{frow("file", "purge.ts", "4m")}{frow("file", "purge.spec.ts", "6m")}{frow("image", "report-preview.png", "12m")}{frow("file", "tasks.md", "31m")}
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 12px 20px 28px; border-top: 1px solid {line}; background: {s1}; display: flex">{btn("Attach 1 file", True)}</div>''', 520)
W("Attach", "Attach sheet", att)

# ---------------- Files: the place in the header, one search
files = bar("feat-account-lifecycle", where("iki", "ichi") + f'<span style="font-size: 13px; color: {t3}"> · 24 items · 3 changed</span>', ibtn("search", "Search")) + f'''
<div style="padding: 12px 20px 4px; display: flex; gap: 4px">{chip("Changed", True)}{chip("Photos")}{chip("Hidden")}</div>
<div style="padding: 8px 20px; font: 400 12px {JB}; color: {t3}; {ELL}">~/src/wrk/if/projects/app/feat-account-lifecycle</div>
{frow("folder", "src/jobs", "3")}{frow("file", "purge.ts", "+48 −6")}{frow("file", "purge.spec.ts", "+120")}{frow("file", "openspec/…/tasks.md", "+2 −2")}'''
W("Files", "Files", files)

# ---------------- Settings: pages, not an accordion; alerts off is said loudly here and quietly on the board
srow2 = lambda label, val, vc=t2: f'<a href="Settings-alerts.dc.html" style="display: flex; align-items: center; gap: 12px; min-height: 52px; padding: 0 20px; text-decoration: none; color: {tx}; border-bottom: 1px solid {line}"><span style="flex: 1; font-size: 16px">{label}</span><span style="font-size: 14px; color: {vc}">{val}</span>{svg(I["chev"], 16, t3)}</a>'
sett = bar("Settings", f'<span style="font-size: 13px; color: {t2}">herdr mobile 0.1.82</span>') + f'''
<div style="margin: 16px 20px 0; padding: 14px 16px; background: rgba(242,177,60,0.16); display: flex; gap: 12px; align-items: center">{svg(I["bell_off"], 20, amber)}<div style="flex: 1; font-size: 14px; line-height: 20px">Alerts are off. Nothing tells you when an agent needs you.</div><button style="height: 36px; padding: 0 12px; border: 0; background: {tx}; color: {bg}; font-weight: 600; font-size: 13px">Turn on</button></div>
{sec("")}{srow2("Machines", "4 of 7")}{srow2("Alerts", "Off", amber)}{srow2("Agents", "Chat")}{srow2("Quick phrases", "4")}{srow2("Look", "11.5")}{srow2("Storage", "45 B")}{srow2("About", "")}'''
W("Settings", "Settings", sett)
alerts = bar("Alerts", f'<span style="font-size: 13px; color: {t2}">On this phone</span>') + f'''
{"".join(f'<div style="display: flex; align-items: center; gap: 12px; min-height: 64px; padding: 8px 20px; border-bottom: 1px solid {line}"><div style="flex: 1"><div style="font-size: 16px">{a}</div><div style="font-size: 13px; color: {t2}">{b}</div></div><span style="width: 44px; height: 26px; background: {tx if on else s2}; position: relative; display: block"><span style="position: absolute; top: 3px; {"right" if on else "left"}: 3px; width: 20px; height: 20px; background: {bg if on else t3}"></span></span></div>' for a, b, on in [("When an agent needs you", "A permission or a menu waits", True), ("When an agent asks a question", "Its turn ends on a question", True), ("When an agent finishes", "Quiet, no sound", False)])}
<div style="padding: 16px 20px; font-size: 13px; color: {t3}; line-height: 19px">The host keeps watching while the app is closed, so alerts arrive within seconds. Nothing is ever approved from an alert without opening it.</div>'''
W("Settings-alerts", "Settings: alerts", alerts)
print("ok")
