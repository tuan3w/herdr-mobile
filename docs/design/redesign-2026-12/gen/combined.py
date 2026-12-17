import sys; sys.path.insert(0, 'gen')
from kit_v import write, svg, I, C

tx, t2, t3, line, amber, ink, s1, s2, bg = C['tx'], C['t2'], C['t3'], C['line'], C['amber'], C['ink'], C['s1'], C['s2'], C['bg']
green = C['green']
ELL = "white-space: nowrap; overflow: hidden; text-overflow: ellipsis"
GF = 'https://fonts.googleapis.com/css2?family='
def link(fams): return f'<link rel="stylesheet" href="{GF}{fams}&amp;display=swap">'

def ibtn(icon, label, c=t2):
    return f'<button aria-label="{label}" style="width: 44px; height: 44px; border: 0; background: transparent; color: {c}; display: grid; place-items: center">{svg(I[icon], 22)}</button>'

def meter(done, total, h=4, cur=True, gap=2):
    segs = "".join(f'<span style="flex: 1; height: {h}px; background: {tx if i < done else (t3 if (i == done and cur) else line)}"></span>' for i in range(total))
    return f'<div style="display: flex; gap: {gap}px">{segs}</div>'

def bar(pct, h=2):
    return f'<div style="height: {h}px; background: {line}"><div style="width: {pct}%; height: {h}px; background: {tx}"></div></div>'

# ====================================================== V1 LEDGER
M1 = "'Martian Mono', ui-monospace, monospace"
F1 = "'Instrument Sans', system-ui, sans-serif"
L1 = link("Instrument+Sans:wght@400;500;600&amp;family=Martian+Mono:wght@400;500")
def m1(t, c=t3, s=12): return f'<span style="font: 400 {s}px {M1}; color: {c}; font-variant-numeric: tabular-nums">{t}</span>'

def nav1(active):
    items = [("Agents", "bot", "V1-Board", "1"), ("Work", "list", "V1-Work", ""), ("Machines", "server", "#", "")]
    cells = "".join(f'''<a href="{h}.dc.html" style="flex: 1; height: 56px; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 4px; text-decoration: none; color: {tx if n==active else t3}; position: relative; box-sizing: border-box; border-top: 2px solid {tx if n==active else 'transparent'}">{svg(I[i], 20)}<span style="font-size: 12px; font-weight: 500">{n}</span>{f'<span style="position: absolute; top: 6px; left: calc(50% + 10px); font: 500 12px {M1}; color: {amber}">{b}</span>' if b else ''}</a>'''.replace('href="#.dc.html"', 'href="#"') for n, i, h, b in items)
    return f'<nav style="position: absolute; left: 0; right: 0; bottom: 0; height: 84px; padding-bottom: 28px; box-sizing: border-box; display: flex; background: {bg}; border-top: 1px solid {line}">{cells}</nav>'

def top1(title, sub, right=""):
    return f'<header style="padding: 12px 8px 0 20px; display: flex; align-items: flex-start; justify-content: space-between"><div><h1 style="margin: 0; font-size: 28px; line-height: 36px; font-weight: 500; letter-spacing: -0.02em">{title}</h1><div style="margin-top: 0; min-height: 20px">{sub}</div></div><div style="display: flex">{right}</div></header>'

def sec1(label, count="", right=""):
    return f'<div style="display: flex; align-items: center; gap: 12px; padding: 16px 20px 0; min-height: 36px; box-sizing: border-box"><span style="font-size: 13px; color: {t2}; font-weight: 500">{label}</span>{m1(count) if count else ""}<span style="flex: 1; height: 1px; background: {line}"></span>{right}</div>'

def row1(t, title, sub, href="V1-Agent.dc.html", dim=False, rail=False, h=56, tc=t3):
    return f'''<a href="{href}" style="display: flex; align-items: center; min-height: {h}px; padding: 4px 20px; box-sizing: border-box; text-decoration: none; color: inherit"><span style="width: 52px; flex: none">{m1(t, tc)}</span><div style="flex: 1; min-width: 0; {'border-left: 1px solid '+line+'; padding-left: 16px;' if rail else ''}"><div style="font-size: 16px; font-weight: 500; color: {t3 if dim else tx}; {ELL}">{title}</div><div style="font-size: 13px; color: {t3 if dim else t2}; {ELL}">{sub}</div></div></a>'''

def v1():
    presence = f'<div style="padding: 8px 20px 0; font: 400 12px/20px {M1}; color: {t3}"><span style="color: {t2}">iki</span> live  <span style="color: {t2}">niri</span> live  <span style="color: {t2}">studio</span> live  <span style="color: {t2}">m1</span> reconnecting  build-box silent 2 h  pi-lab silent 1 d</div>'
    ask = f'''<section style="position: absolute; left: 0; right: 0; bottom: 84px; padding: 12px 20px 16px; background: {amber}; color: {ink}; border-top: 1px solid {ink}">
<div style="display: flex; justify-content: space-between; align-items: baseline"><span style="font-size: 18px; line-height: 24px; font-weight: 600">Run this command?</span><span style="font: 500 12px {M1}">2 min</span></div>
<div style="font-size: 13px; opacity: 0.85; {ELL}">iki · build · Audit log export</div>
<pre style="margin: 8px 0 12px; padding: 0 12px; height: 36px; display: flex; align-items: center; background: {ink}; color: #f6dfae; font: 400 13px {M1}; overflow: hidden">pnpm prisma migrate deploy</pre>
<div style="display: flex; gap: 8px"><button style="flex: 1; height: 48px; border: 1.5px solid {ink}; background: transparent; color: {ink}; font-weight: 600">Deny</button><button style="flex: 1.6; height: 48px; border: 0; background: {ink}; color: {amber}; font-weight: 600; display: flex; align-items: center; justify-content: center; gap: 8px">{svg(I['check'], 18)}Hold to approve</button></div></section>'''
    board = top1("Agents", f'<span style="font-size: 13px; color: {t2}"><span style="color: {amber}">1 needs you</span>  ·  3 running  ·  5 idle</span>', ibtn("plus", "New agent session") + ibtn("gear", "Settings")) + presence + sec1("Work", "1") + f'''
<a href="V1-Work.dc.html" style="display: block; padding: 4px 20px 0; text-decoration: none; color: inherit">
<div style="display: flex; align-items: center; min-height: 28px"><span style="width: 52px; flex: none">{m1("3/13", tx)}</span><span style="flex: 1; font-size: 16px; font-weight: 600; {ELL}">Export the audit log as CSV</span></div>
<div style="margin-left: 52px; padding: 4px 0">{meter(3,13)}</div></a>
{row1("now", "build", "Asking to run a command", rail=True, tc=amber)}
{row1("8m", "schema and migrations", "Editing src/db/migrate.ts", rail=True)}
{sec1("Other running", "1")}
{row1("12m", "Docs site search", "Indexing 1,204 pages")}
<button style="display: flex; width: 100%; align-items: center; min-height: 44px; padding: 0 20px; border: 0; background: transparent; color: {t2}; text-align: left; box-sizing: border-box"><span style="width: 52px; flex: none">{m1("idle", t3)}</span><span style="flex: 1; font-size: 14px; {ELL}">5 idle: key sync watcher, 4 more</span>{svg(I['down'], 18)}</button>
''' + ask + nav1("Agents")
    write("project/V1-Board.dc.html", "V1 Ledger: board", board, L1, F1)

    def step(t, txt, now=False):
        return f'<div style="display: flex; align-items: center; min-height: 32px"><span style="width: 52px; flex: none">{m1(t, tx if now else t3)}</span><span style="flex: 1; font-size: 14px; color: {tx if now else t2}">{txt}</span></div>'
    phases = "".join(f'<div style="flex: 1; min-width: 0"><span style="display: block; height: 4px; background: {tx if i < 1 else (t2 if i == 1 else line)}; margin-bottom: 6px; margin-right: 2px"></span><span style="font-size: 12px; color: {tx if i == 1 else t3}">{n}</span></div>' for i, n in enumerate(["Plan", "Build", "Verify", "Review", "Merge", "Ship"]))
    agent = f'''<header style="padding: 8px 8px 0; display: flex; align-items: center">{ibtn('back','Back')}<div style="flex: 1; min-width: 0; padding-left: 4px"><div style="font-size: 18px; line-height: 24px; font-weight: 500">build</div><div style="font-size: 13px; color: {t2}; {ELL}">Audit log export · iki · Claude Code</div></div>{ibtn('term','Terminal')}{ibtn('more','More')}</header>
<div style="padding: 20px 20px 0"><div style="font-size: 22px; line-height: 28px; font-weight: 500; letter-spacing: -0.01em">Filter and streaming writer are in. 50k rows export in 1.8 s.</div>
<div style="margin-top: 8px; font-size: 14px; line-height: 20px; color: {t2}">Running the full suite. Two tests in export.spec.ts were flaky before, so I am watching them.</div></div>
<div style="margin: 20px 20px 0; padding: 16px 0; border-top: 1px solid {line}; border-bottom: 1px solid {line}">
<div style="display: flex; align-items: baseline; justify-content: space-between; margin-bottom: 12px"><span style="font-size: 15px; font-weight: 600">Running tests</span>{m1("42 / 120", tx, 13)}</div>
{meter(42*30//120, 30, 4, False)}
<div style="margin-top: 16px; display: flex">{phases}</div>
<div style="margin-top: 12px; font-size: 13px; color: {t2}">PR #12412 · CI running · 3 min on this step</div></div>
{sec1("Recent")}
<div style="padding: 0 20px 0">{step("14:05", "Running pnpm test export", True)}{step("14:03", "Ran pnpm lint")}{step("14:02", "Edited 4 files, +212 −38")}</div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 0 20px 28px; background: {bg}">
<div style="display: flex; border: 1px solid {line}; margin-bottom: 12px">{''.join(f'<button style="flex: 1; height: 44px; border: 0; {"border-left: 1px solid "+line+";" if i else ""} background: transparent; color: {tx}; font-size: 14px">{t}</button>' for i,t in enumerate(['Hold to stop','Continue','Show diff']))}</div>
<div style="display: flex; align-items: center; height: 48px; padding: 0 0 0 4px; background: {s2}">{ibtn('clip','Attach')}<span style="flex: 1; color: {t3}">Message build</span>{ibtn('mic','Dictate')}</div></div>'''
    write("project/V1-Agent.dc.html", "V1 Ledger: agent", agent, L1, F1)

    def wrow(state, title, sub, sc=t3):
        return f'<a href="#" style="display: flex; align-items: center; min-height: 56px; padding: 4px 20px; box-sizing: border-box; text-decoration: none; color: inherit"><span style="width: 68px; flex: none">{m1(state, sc)}</span><div style="flex: 1; min-width: 0"><div style="font-size: 16px; font-weight: 500; {ELL}">{title}</div><div style="font-size: 13px; color: {t2}; {ELL}">{sub}</div></div></a>'
    bulk = f'''<div style="position: absolute; left: 0; right: 0; bottom: 84px; padding: 12px 20px; display: flex; align-items: center; gap: 12px; background: {s2}; border-top: 1px solid {line}"><div style="flex: 1; min-width: 0"><div style="font-size: 14px; font-weight: 500">6 merged</div><div style="font-size: 13px; color: {t2}">Their sessions are idle</div></div><button style="height: 44px; padding: 0 16px; border: 1px solid {tx}; background: transparent; color: {tx}; font-weight: 500">Close 6 merged</button></div>'''
    work = top1("Work", f'<span style="font-size: 13px; color: {t2}">3 active  ·  15 in review  ·  2 merged today</span>', ibtn("plus", "New work")) + f'''
{sec1("Active", "3")}
<a href="#" style="display: block; padding: 8px 20px 12px; text-decoration: none; color: inherit"><div style="display: flex; justify-content: space-between; align-items: baseline; gap: 8px"><span style="font-size: 16px; font-weight: 600">Export the audit log as CSV</span>{m1("3/13", tx)}</div><div style="margin: 8px 0 12px">{meter(3,13)}</div><div style="display: flex">{phases}</div><div style="margin-top: 12px; font-size: 13px; color: {t2}">2 agents running · #12412 CI running</div></a>
{wrow("parked", "Sync machines from a herdr machine", "Next: wait for m1 to come online")}
{wrow("active", "Docs site search", "1 agent running · no PR yet", tx)}
{sec1("In review", "15")}
{wrow("merged", "Group board sessions per work item", "#4 · 2 sessions idle", green)}
{wrow("merged", "Show work records in herdr mobile", "#1 · no sessions", green)}
{wrow("open", "Release notes for 0.1.82", "#2 · review requested", t2)}
''' + bulk + nav1("Work")
    write("project/V1-Work.dc.html", "V1 Ledger: work", work, L1, F1)

# ====================================================== V2 SLAB
M2 = "'JetBrains Mono', ui-monospace, monospace"
F2 = "'Barlow', system-ui, sans-serif"
D2 = "'Barlow Condensed', 'Barlow', sans-serif"
L2 = link("Barlow+Condensed:wght@500;600&amp;family=Barlow:wght@400;500&amp;family=JetBrains+Mono:wght@400;500")
def m2(t, c=t3, s=12): return f'<span style="font: 400 {s}px {M2}; color: {c}; font-variant-numeric: tabular-nums">{t}</span>'
def d2(t, s=32, c=tx, w=600): return f'<span style="font: {w} {s}px/1.05 {D2}; color: {c}; letter-spacing: -0.01em">{t}</span>'

def nav2(active):
    items = [("Agents", "V1"), ("Work", "V2-Work"), ("Machines", "#")]
    cells = "".join(f'''<a href="{'V2-Board' if n=='Agents' else h}.dc.html" style="flex: 1; height: 56px; display: flex; align-items: center; justify-content: center; gap: 6px; text-decoration: none; font: 600 24px {D2}; color: {tx if n==active else t3}; border-top: 2px solid {tx if n==active else 'transparent'}; box-sizing: border-box">{n}{f'<span style="font: 500 12px {M2}; color: {amber}">1</span>' if n=='Agents' else ''}</a>'''.replace('href="#.dc.html"', 'href="#"') for n, h in items)
    return f'<nav style="position: absolute; left: 0; right: 0; bottom: 0; height: 84px; padding-bottom: 28px; box-sizing: border-box; display: flex; background: {bg}; border-top: 1px solid {line}">{cells}</nav>'

def hd2(title, right="", sub=""):
    return f'<header style="padding: 8px 8px 0 20px; display: flex; align-items: center; justify-content: space-between; height: 52px; box-sizing: border-box"><div style="display: flex; align-items: baseline; gap: 12px">{d2(title, 40)}{sub}</div><div style="display: flex">{right}</div></header>'

def sec2(label, count="", right=""):
    return f'<div style="display: flex; align-items: baseline; gap: 8px; padding: 16px 20px 4px"><span style="font: 600 20px/24px {D2}">{label}</span>{m2(count) if count else ""}<span style="flex: 1"></span>{right}</div>'

def row2(t, title, sub, href="V2-Agent.dc.html", dim=False):
    return f'<a href="{href}" style="display: flex; align-items: center; min-height: 48px; padding: 4px 20px; box-sizing: border-box; border-top: 1px solid {line}; text-decoration: none; color: inherit"><div style="flex: 1; min-width: 0"><div style="font: 600 20px/24px {D2}; color: {t3 if dim else tx}; {ELL}">{title}</div><div style="font-size: 14px; color: {t3 if dim else t2}; {ELL}">{sub}</div></div>{m2(t)}</a>'

def v2():
    slab = f'''<section style="margin-top: 4px; padding: 16px 20px 20px; background: {amber}; color: {ink}">
<div style="display: flex; justify-content: space-between; align-items: baseline"><span style="font: 500 14px {F2}">iki · build · asks 2 min ago</span></div>
<div style="font: 600 40px/40px {D2}; margin: 4px 0 12px; letter-spacing: -0.01em">Run this command?</div>
<pre style="margin: 0 0 16px; padding: 0 12px; height: 40px; display: flex; align-items: center; background: {ink}; color: #f6dfae; font: 400 13px {M2}; overflow: hidden">pnpm prisma migrate deploy</pre>
<div style="display: flex; gap: 8px"><button style="flex: 1; height: 52px; border: 2px solid {ink}; background: transparent; color: {ink}; font: 600 22px {D2}">Deny</button><button style="flex: 2; height: 52px; border: 0; background: {ink}; color: {amber}; font: 600 22px {D2}; display: flex; align-items: center; justify-content: center; gap: 8px">{svg(I['check'], 20)}Hold to approve</button></div></section>'''
    machines = f'<a href="#" style="position: absolute; left: 0; right: 0; bottom: 84px; padding: 8px 20px; display: flex; align-items: center; gap: 12px; border-top: 1px solid {line}; background: {s1}; text-decoration: none; color: {t2}"><div style="flex: 1; font: 400 12px/20px {M2}"><span style="color: {tx}">iki niri studio</span> live<br><span style="color: {tx}">m1</span> reconnecting  ·  <span style="color: {t3}">build-box pi-lab silent</span></div>{svg(I['chev'], 16)}</a>'
    board = hd2("Agents", ibtn("plus", "New agent session") + ibtn("gear", "Settings")) + slab + f'''
{sec2("Export the audit log as CSV")}
<a href="V2-Work.dc.html" style="display: block; padding: 0 20px 8px; text-decoration: none; color: inherit"><div style="display: flex; align-items: center; gap: 12px">{d2("3/13", 24)}<div style="flex: 1">{meter(3,13,6)}</div></div></a>
{row2("now", "build", "Waiting on your approval")}
{row2("8m", "schema and migrations", "Editing src/db/migrate.ts")}
{sec2("Also running", "1")}
{row2("12m", "Docs site search", "Indexing 1,204 pages")}
<button style="display: flex; width: 100%; align-items: center; min-height: 44px; padding: 0 20px; border: 0; border-top: 1px solid {line}; background: transparent; color: {t2}; text-align: left; box-sizing: border-box"><span style="flex: 1; font-size: 14px; {ELL}">5 idle: key sync watcher, release notes, 3 more</span>{svg(I['down'], 18)}</button>
''' + machines + nav2("Agents")
    write("project/V2-Board.dc.html", "V2 Slab: board", board, L2, F2)

    def step(t, txt, now=False):
        return f'<div style="display: flex; align-items: center; min-height: 32px; border-top: 1px solid {line}"><span style="flex: 1; font-size: 15px; color: {tx if now else t2}">{txt}</span>{m2(t, tx if now else t3)}</div>'
    agent = f'''<header style="padding: 8px 8px 0; display: flex; align-items: center">{ibtn('back','Back')}<div style="flex: 1; min-width: 0; font: 400 12px {M2}; color: {t2}; {ELL}">build · iki · Claude Code</div>{ibtn('term','Terminal')}{ibtn('more','More')}</header>
<div style="padding: 12px 20px 0"><div style="font: 600 44px/44px {D2}; letter-spacing: -0.01em">Writer is in. 50k rows export in 1.8 s.</div>
<div style="margin-top: 12px; font-size: 15px; line-height: 22px; color: {t2}">Running the full suite. Two flaky tests in export.spec.ts, watching them.</div></div>
<div style="margin: 20px 20px 0; padding-top: 12px; border-top: 2px solid {tx}">
<div style="display: flex; align-items: baseline; justify-content: space-between"><span style="font: 600 20px {D2}">Running tests</span>{m2("3 min", t2, 12)}</div>
<div style="display: flex; align-items: baseline; gap: 8px">{d2("42", 80)}<span style="font: 500 24px {D2}; color: {t2}">of 120</span></div>
<div style="margin-top: 8px">{meter(42*30//120, 30, 8, False)}</div>
<div style="margin-top: 8px; font-size: 14px; color: {t2}">Phase 2 of 6, Build · PR #12412 CI running</div></div>
<div style="margin: 20px 20px 0">{step("14:05", "Running pnpm test export", True)}{step("14:03", "Ran pnpm lint")}{step("14:02", "Edited 4 files, +212 −38")}</div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 0 20px 28px; background: {bg}">
<div style="display: flex; margin-bottom: 12px; border-top: 1px solid {line}; border-bottom: 1px solid {line}">{''.join(f'<button style="flex: 1; height: 56px; border: 0; {"border-left: 1px solid "+line+";" if i else ""} background: transparent; color: {tx}; font: 600 22px {D2}">{t}</button>' for i,t in enumerate(['Hold to stop','Continue','Diff']))}</div>
<div style="display: flex; align-items: center; height: 48px; padding: 0 0 0 4px; background: {s2}">{ibtn('clip','Attach')}<span style="flex: 1; color: {t3}">Message build</span>{ibtn('mic','Dictate')}</div></div>'''
    write("project/V2-Agent.dc.html", "V2 Slab: agent", agent, L2, F2)

    phs = [("1", "Plan", "done", t3), ("2", "Build", "task 2.3 writer · 2 agents", tx), ("3", "Verify", "", t3), ("4", "Review", "", t3), ("5", "Merge", "", t3), ("6", "Ship", "", t3)]
    ph = "".join(f'<div style="display: flex; align-items: baseline; gap: 16px; min-height: 36px; border-top: 1px solid {line}"><span style="width: 24px; font: 600 28px/36px {D2}; color: {c}">{n}</span><span style="flex: 1; font: 600 24px/36px {D2}; color: {c}">{t}</span>{m2(s, t2 if c==tx else t3)}</div>' for n, t, s, c in phs)
    def wrow(state, title, sub, sc=t3):
        return f'<a href="#" style="display: flex; align-items: center; min-height: 48px; padding: 4px 20px; box-sizing: border-box; border-top: 1px solid {line}; text-decoration: none; color: inherit"><div style="flex: 1; min-width: 0"><div style="font: 600 20px/24px {D2}; {ELL}">{title}</div><div style="font-size: 14px; color: {t2}; {ELL}">{sub}</div></div>{m2(state, sc)}</a>'
    work = hd2("Work", ibtn("plus", "New work")) + f'''
<div style="padding: 8px 20px 0"><div style="display: flex; align-items: baseline; justify-content: space-between"><span style="font: 600 32px/32px {D2}">Export the audit log as CSV</span></div>
<div style="margin: 8px 0 12px; display: flex; align-items: center; gap: 12px">{d2("3/13", 20, t2, 500)}<div style="flex: 1">{meter(3,13,6)}</div></div>{ph}</div>
{sec2("Other active", "2")}
{wrow("parked", "Sync machines from a herdr machine", "Next: wait for m1 to come online")}
{wrow("active", "Docs site search", "1 agent running · no PR yet", tx)}
<div style="display: flex; align-items: center; gap: 12px; padding: 16px 20px 4px"><span style="font: 600 20px/24px {D2}; flex: 1">In review {m2("15")}</span><button style="height: 44px; padding: 0 16px; border: 2px solid {tx}; background: transparent; color: {tx}; font: 600 20px {D2}">Close 6 merged</button></div>
{wrow("merged", "Group board sessions per work item", "#4 · 2 sessions idle", green)}
{wrow("merged", "Show work records in herdr mobile", "#1 · no sessions", green)}
''' + nav2("Work")
    write("project/V2-Work.dc.html", "V2 Slab: work", work, L2, F2)

# ====================================================== V3 QUIET
M3 = "'IBM Plex Mono', ui-monospace, monospace"
F3 = "'Hanken Grotesk', system-ui, sans-serif"
L3 = link("Hanken+Grotesk:wght@400;500;600&amp;family=IBM+Plex+Mono:wght@400")
def m3(t, c=t3, s=12): return f'<span style="font: 400 {s}px {M3}; color: {c}; font-variant-numeric: tabular-nums">{t}</span>'

def nav3(active):
    items = [("Agents", "bot", "V3-Board"), ("Work", "list", "V3-Work"), ("Machines", "server", "#")]
    cells = "".join(f'<a href="{h}.dc.html" style="flex: 1; height: 56px; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 2px; text-decoration: none; color: {tx if n==active else t3}">{svg(I[i], 20)}<span style="font-size: 12px; font-weight: 500">{n}</span></a>'.replace('href="#.dc.html"', 'href="#"') for n, i, h in items)
    return f'<nav style="position: absolute; left: 0; right: 0; bottom: 0; height: 84px; padding-bottom: 28px; box-sizing: border-box; display: flex; background: {bg}">{cells}</nav>'

def line3(title, right="", href="V3-Agent.dc.html", indent=0, dim=False, sub=""):
    return f'<a href="{href}" style="display: flex; align-items: center; gap: 12px; height: 48px; padding: 0 20px 0 {20+indent}px; box-sizing: border-box; text-decoration: none; color: inherit"><span style="flex: 1; min-width: 0; font-size: 16px; color: {t3 if dim else tx}; {ELL}">{title}{f"  <span style=\"font-size: 14px; color: {t3}\">{sub}</span>" if sub else ""}</span>{right}</a>'

def v3():
    ask = f'''<section style="margin: 12px 12px 0; padding: 16px; background: {s1}; border: 1px solid {line}; border-radius: 16px">
<div style="display: flex; justify-content: space-between; align-items: baseline"><span style="font-size: 16px; font-weight: 600; color: {amber}">build asks to run a command</span>{m3("2 min")}</div>
<div style="font-size: 13px; color: {t2}; margin-top: 2px">iki · Audit log export</div>
<pre style="margin: 12px 0 16px; padding: 12px; background: {bg}; border-radius: 8px; color: {tx}; font: 400 13px {M3}; white-space: pre-wrap">pnpm prisma migrate deploy</pre>
<div style="display: flex; gap: 8px"><button style="width: 96px; height: 48px; border: 1px solid {line}; border-radius: 8px; background: transparent; color: {t2}; font-weight: 500">Deny</button><button style="flex: 1; height: 48px; border: 0; border-radius: 8px; background: {amber}; color: {ink}; font-weight: 600; display: flex; align-items: center; justify-content: center; gap: 8px">{svg(I['check'], 18)}Hold to approve</button></div></section>'''
    board = f'<header style="padding: 12px 8px 0 20px; display: flex; align-items: center; justify-content: space-between"><h1 style="margin: 0; font-size: 22px; line-height: 44px; font-weight: 600">Agents</h1><div style="display: flex">{ibtn("plus","New agent session")}{ibtn("gear","Settings")}</div></header>' + ask + f'''
<div style="margin-top: 12px">
{line3("Export the audit log as CSV", m3("3/13", tx), "V3-Work.dc.html")}
{line3("build", m3("asking", amber), indent=16, sub="iki")}
{line3("schema and migrations", m3("8m"), indent=16, sub="iki")}
{line3("Docs site search", m3("12m"), sub="studio")}
<button style="display: flex; width: 100%; align-items: center; gap: 12px; height: 48px; padding: 0 20px; border: 0; background: transparent; color: {t3}; text-align: left; font-size: 16px; box-sizing: border-box"><span style="flex: 1">5 idle</span>{svg(I['down'], 18)}</button>
</div>
<a href="#" style="position: absolute; left: 12px; right: 12px; bottom: 96px; height: 48px; padding: 0 12px; display: flex; align-items: center; gap: 8px; border-radius: 12px; background: {s1}; text-decoration: none; color: {t2}; font-size: 14px">{svg(I['wifi_off'], 16)}<span style="flex: 1; {ELL}">build-box and pi-lab offline, last seen 2 h ago</span>{svg(I['chev'], 16)}</a>
''' + nav3("Agents")
    write("project/V3-Board.dc.html", "V3 Quiet: board", board, L3, F3)

    agent = f'''<header style="padding: 8px 8px 0; display: flex; align-items: center">{ibtn('back','Back')}<div style="flex: 1; min-width: 0; padding-left: 4px"><div style="font-size: 18px; line-height: 24px; font-weight: 600">build</div><div style="font-size: 13px; color: {t2}; {ELL}">Audit log export · iki</div></div>{ibtn('more','More')}</header>
<div style="padding: 24px 20px 0"><div style="font-size: 22px; line-height: 30px; font-weight: 500">The filter and streaming writer are in. 50k rows export in 1.8 s.</div>
<div style="margin-top: 12px; font-size: 15px; line-height: 22px; color: {t2}">Running the full suite. Two tests in export.spec.ts were flaky before, so I am watching them.</div></div>
<div style="margin: 24px 20px 0"><div style="display: flex; justify-content: space-between; align-items: baseline; margin-bottom: 8px"><span style="font-size: 15px">Running tests</span>{m3("42 of 120", t2, 13)}</div>{bar(35, 4)}</div>
<div style="margin-top: 16px">
{line3("Running pnpm test export", m3("14:05", tx), "#")}{line3("Ran pnpm lint", m3("14:03"), "#")}{line3("Edited 4 files", m3("14:02"), "#")}</div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 0 12px 28px; background: {bg}">
<div style="display: flex; gap: 8px; margin-bottom: 8px; padding: 0 8px">{''.join(f'<button style="height: 44px; padding: 0 16px; border: 1px solid {line}; border-radius: 22px; background: transparent; color: {tx}; font-size: 14px">{t}</button>' for t in ['Hold to stop','Continue','Diff'])}</div>
<div style="display: flex; align-items: center; height: 52px; padding: 0 4px; background: {s2}; border-radius: 26px">{ibtn('clip','Attach')}<span style="flex: 1; color: {t3}">Message build</span>{ibtn('mic','Dictate')}</div></div>'''
    write("project/V3-Agent.dc.html", "V3 Quiet: agent", agent, L3, F3)

    phases = f'<div style="display: flex; justify-content: space-between">' + "".join(f'<span style="color: {tx if n=="Build" else t3}; {"font-weight: 600" if n=="Build" else ""}">{n}</span>' for n in ["Plan", "Build", "Verify", "Review", "Merge", "Ship"]) + "</div>"
    work = f'<header style="padding: 12px 8px 0 20px; display: flex; align-items: center; justify-content: space-between"><h1 style="margin: 0; font-size: 22px; line-height: 44px; font-weight: 600">Work</h1>{ibtn("plus","New work")}</header>' + f'''
<a href="#" style="display: block; margin: 12px 12px 0; padding: 16px; background: {s1}; border: 1px solid {line}; border-radius: 16px; text-decoration: none; color: inherit"><div style="display: flex; justify-content: space-between; align-items: baseline; gap: 8px"><span style="font-size: 16px; font-weight: 600">Export the audit log as CSV</span>{m3("3/13", tx)}</div>
<div style="margin: 12px 0 8px; font-size: 13px; white-space: nowrap">{phases}</div>{bar(23, 4)}<div style="margin-top: 8px; font-size: 13px; color: {t2}">2 agents running · #12412 CI running</div></a>
<div style="margin-top: 12px">
{line3("Sync machines from a herdr machine", m3("parked"), "#")}
{line3("Docs site search", m3("active", tx), "#")}
</div>
<div style="display: flex; align-items: center; height: 48px; padding: 0 8px 0 20px; margin-top: 12px"><span style="flex: 1; font-size: 13px; color: {t2}; font-weight: 500">In review  {m3("15")}</span><button style="height: 44px; padding: 0 12px; border: 0; background: transparent; color: {tx}; font-size: 14px; font-weight: 600">Close 6 merged</button></div>
{line3("Group board sessions per work item", m3("merged", green), "#")}
{line3("Show work records in herdr mobile", m3("merged", green), "#")}
{line3("Release notes for 0.1.82", m3("open", t2), "#")}
''' + nav3("Work")
    write("project/V3-Work.dc.html", "V3 Quiet: work", work, L3, F3)

v1(); v2(); v3(); print("ok")
