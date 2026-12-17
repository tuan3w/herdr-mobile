import sys; sys.path.insert(0, 'gen')
from kit_u import write, svg, I, C

MONO = "'Martian Mono', ui-monospace, monospace"
tx, t2, t3, line, amber, ink = C['tx'], C['t2'], C['t3'], C['line'], C['amber'], C['ink']
ELL = "white-space: nowrap; overflow: hidden; text-overflow: ellipsis"
def mono(t, c=t3, s=12): return f'<span style="font: 400 {s}px {MONO}; color: {c}; font-variant-numeric: tabular-nums">{t}</span>'

def nav(active):
    items = [("Agents", "bot", "1"), ("Work", "list", ""), ("Machines", "server", "")]
    cells = "".join(f'''<a href="#" style="flex: 1; height: 56px; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 4px; text-decoration: none; color: {tx if n==active else t3}; position: relative; box-sizing: border-box; border-top: 2px solid {tx if n==active else 'transparent'}">{svg(I[i], 20)}<span style="font-size: 12px; font-weight: 500">{n}</span>{f'<span style="position: absolute; top: 6px; left: calc(50% + 10px); font: 500 12px {MONO}; color: {amber}">{b}</span>' if b else ''}</a>''' for n, i, b in items)
    return f'<nav style="position: absolute; left: 0; right: 0; bottom: 0; height: 84px; padding-bottom: 28px; box-sizing: border-box; display: flex; background: {C["bg"]}; border-top: 1px solid {line}">{cells}</nav>'

def ibtn(icon, label):
    return f'<button aria-label="{label}" style="width: 44px; height: 44px; border: 0; background: transparent; color: {t2}; display: grid; place-items: center">{svg(I[icon], 22)}</button>'

def top(title, sub, right=""):
    return f'''<header style="padding: 12px 8px 0 20px; display: flex; align-items: flex-start; justify-content: space-between"><div><h1 style="margin: 0; font-size: 32px; line-height: 40px; font-weight: 500; letter-spacing: -0.02em">{title}</h1><div style="margin-top: 4px; height: 20px">{sub}</div></div><div style="display: flex">{right}</div></header>'''

def sec(label, count="", right=""):
    return f'''<div style="display: flex; align-items: center; gap: 12px; padding: 24px 20px 4px; min-height: 20px"><span style="font-size: 13px; color: {t2}; font-weight: 500">{label}</span>{mono(count) if count else ''}<span style="flex: 1; height: 1px; background: {line}"></span>{right}</div>'''

def meter(done, total):
    segs = "".join(f'<span style="flex: 1; height: 4px; background: {tx if i < done else (t3 if i == done else line)}"></span>' for i in range(total))
    return f'<div style="display: flex; gap: 2px">{segs}</div>'

# one ledger row: mono time column | content
def lrow(t, title, sub, href="U-Agent.dc.html", dim=False, rail=False, h=60):
    c = t3 if dim else tx
    return f'''<a href="{href}" style="display: flex; align-items: center; min-height: {h}px; padding: 8px 20px; box-sizing: border-box; text-decoration: none; color: inherit"><span style="width: 52px; flex: none; text-align: left">{mono(t)}</span><div style="flex: 1; min-width: 0; {'border-left: 1px solid '+line+'; padding-left: 16px;' if rail else ''}"><div style="font-size: 16px; font-weight: 500; color: {c}; {ELL}">{title}</div><div style="font-size: 13px; color: {t3 if dim else t2}; {ELL}">{sub}</div></div></a>'''

# ---------- Board
sub = f'<span style="font-size: 13px; color: {t2}"><span style="color: {amber}">1 needs you</span>  ·  3 running  ·  5 idle</span>'
board = top("Agents", sub, ibtn("plus", "New agent session") + ibtn("gear", "Settings")) + f'''
<section style="margin: 16px 0 0; padding: 16px 20px 20px; background: {amber}; color: {ink}">
<div style="display: flex; justify-content: space-between; align-items: baseline"><span style="font-size: 13px; font-weight: 600">Needs you</span><span style="font: 500 12px {MONO}">2 min</span></div>
<div style="margin-top: 8px; font-size: 20px; line-height: 24px; font-weight: 600; letter-spacing: -0.01em">Run this command?</div>
<div style="font-size: 13px; opacity: 0.8">build · Audit log export · iki</div>
<pre style="margin: 12px 0 16px; padding: 12px; background: {ink}; color: #f6dfae; font: 400 13px/20px {MONO}; white-space: pre-wrap">pnpm prisma migrate deploy</pre>
<div style="display: flex; gap: 8px"><button style="flex: 1; height: 48px; border: 1.5px solid {ink}; background: transparent; color: {ink}; font-weight: 600">Deny</button><button style="flex: 1.6; height: 48px; border: 0; background: {ink}; color: {amber}; font-weight: 600; display: flex; align-items: center; justify-content: center; gap: 8px">{svg(I['check'], 18)}Hold to approve</button></div>
</section>
{sec("Running", "3")}
<a href="U-Work.dc.html" style="display: block; padding: 8px 20px 4px; text-decoration: none; color: inherit">
<div style="display: flex; align-items: center; min-height: 28px"><span style="width: 52px; flex: none">{mono("3/13", tx)}</span><span style="flex: 1; font-size: 16px; font-weight: 600; {ELL}">Export the audit log as CSV</span></div>
<div style="margin-left: 52px; padding: 8px 0 4px">{meter(3,13)}</div>
<div style="margin-left: 52px; font-size: 13px; color: {t2}">#12412 · CI running · phase 2 of 6</div></a>
{lrow("3m", "build", "Running tests, 42 of 120", rail=True)}
{lrow("8m", "schema and migrations", "Editing src/db/migrate.ts", rail=True)}
{lrow("12m", "Docs site search", "Indexing 1,204 pages")}
{sec("Idle", "5")}
<button style="display: flex; width: 100%; align-items: center; min-height: 52px; padding: 4px 20px; border: 0; background: transparent; color: {t2}; text-align: left; box-sizing: border-box"><span style="width: 52px; flex: none"></span><span style="flex: 1; font-size: 14px; {ELL}">m1 key sync watcher, release notes, 3 more</span>{svg(I['down'], 18)}</button>
<a href="U-Machines.dc.html" style="position: absolute; left: 0; right: 0; bottom: 84px; height: 44px; display: flex; align-items: center; gap: 12px; padding: 0 20px; background: {C['s1']}; border-top: 1px solid {line}; text-decoration: none; color: {t2}; font-size: 13px">{svg(I['wifi_off'], 16)}<span style="flex: 1">3 machines offline, last heard 2 h ago</span>{svg(I['chev'], 16)}</a>
''' + nav("Agents")
write("project/U-Board.dc.html", "Unslop: board", board)

# ---------- Agent
def step(t, txt, mono_txt=False):
    return f'<div style="display: flex; align-items: baseline; min-height: 28px"><span style="width: 52px; flex: none">{mono(t)}</span><span style="font-size: 13px; color: {t2}; {"font-family: "+MONO+"; font-size: 12px;" if mono_txt else ""}">{txt}</span></div>'
code = f'font: 400 13px {MONO}; color: {amber}'
agent = f'''<header style="padding: 8px 8px 0; display: flex; align-items: center">{ibtn('back','Back')}<div style="flex: 1; min-width: 0; padding-left: 4px"><div style="font-size: 18px; line-height: 24px; font-weight: 500">build</div><div style="font-size: 13px; color: {t2}; {ELL}">Audit log export · iki · Claude Code</div></div>{ibtn('term','Terminal')}{ibtn('more','More')}</header>
<div style="margin: 16px 20px 0; padding: 16px 0; border-top: 1px solid {line}; border-bottom: 1px solid {line}">
<div style="display: flex; align-items: baseline; justify-content: space-between"><span style="font-size: 16px; font-weight: 600">Running tests</span>{mono("3 min", t2, 13)}</div>
<div style="display: flex; align-items: baseline; gap: 8px; margin: 4px 0 12px"><span style="font: 500 28px/32px {MONO}; letter-spacing: -0.04em">42</span>{mono("of 120 passed", t2, 13)}</div>
<div style="display: flex; gap: 2px">{''.join(f'<span style="flex: 1; height: 4px; background: {tx if i < 42*30//120 else line}"></span>' for i in range(30))}</div>
<div style="margin-top: 12px; font-size: 13px; color: {t2}">Phase 2 of 6, Build · PR #12412 CI running</div></div>
<div style="padding: 20px 20px 0; height: 400px; overflow: hidden">
<p style="margin: 0 0 12px; font-size: 18px; line-height: 26px">Added the <span style="{code}; color: {tx}">--since</span> filter and the streaming writer. The 50k-row fixture exports in 1.8 s.</p>
<p style="margin: 0 0 20px; font-size: 15px; line-height: 22px; color: {t2}">Running the full suite. Two tests in <span style="font: 400 13px {MONO}">export.spec.ts</span> were flaky before, so I am watching them.</p>
{step("14:02", "Edited 4 files, +212 −38")}
{step("14:03", "Ran pnpm lint")}
{step("14:05", "Running pnpm test export")}
</div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 0 20px 28px; background: {C['bg']}">
<div style="display: flex; border: 1px solid {line}; margin-bottom: 12px">{''.join(f'<button style="flex: 1; height: 44px; border: 0; {"border-left: 1px solid "+line+";" if i else ""} background: transparent; color: {tx}; font-size: 14px">{t}</button>' for i,t in enumerate(['Stop','Continue','Show diff']))}</div>
<div style="display: flex; align-items: center; height: 48px; padding: 0 0 0 4px; background: {C['s2']}">{ibtn('clip','Attach')}<span style="flex: 1; color: {t3}">Message build</span>{ibtn('mic','Dictate')}</div></div>'''
write("project/U-Agent.dc.html", "Unslop: agent", agent)

# ---------- Work
def wrow(state, title, sub, sc=t3):
    return f'''<a href="#" style="display: flex; align-items: center; min-height: 60px; padding: 8px 20px; box-sizing: border-box; text-decoration: none; color: inherit"><div style="flex: 1; min-width: 0"><div style="font-size: 16px; font-weight: 500; {ELL}">{title}</div><div style="font-size: 13px; color: {t2}; {ELL}">{sub}</div></div><span style="width: 64px; text-align: right; flex: none">{mono(state, sc)}</span></a>'''
work = top("Work", f'<span style="font-size: 13px; color: {t2}">3 active  ·  15 in review  ·  2 merged today</span>', ibtn("plus", "New work")) + f'''
{sec("Active", "3")}
<a href="#" style="display: block; padding: 12px 20px 12px; text-decoration: none; color: inherit"><div style="display: flex; justify-content: space-between; align-items: baseline; gap: 8px"><span style="font-size: 16px; font-weight: 600">Export the audit log as CSV</span>{mono("3/13", tx)}</div><div style="margin: 8px 0">{meter(3,13)}</div><div style="font-size: 13px; color: {t2}">2 agents running · #12412 CI running</div></a>
{wrow("parked", "Sync machines from a herdr machine", "Next: wait for m1 to come online")}
{wrow("active", "Docs site search", "1 agent running · no PR yet", tx)}
{sec("In review", "15", f'<button style="height: 44px; margin: -12px 0; padding: 0 0 0 8px; border: 0; background: transparent; color: {tx}; font-size: 13px; font-weight: 500; text-decoration: underline; text-underline-offset: 4px; text-decoration-color: {t3}">Close 6 merged</button>')}
{wrow("merged", "Group board sessions per work item", "#4 · 2 sessions idle", C['green'])}
{wrow("merged", "Show work records in herdr mobile", "#1 · no sessions", C['green'])}
{wrow("merged", "Graphite palette and type", "#3 · 1 session idle", C['green'])}
{wrow("open", "Release notes for 0.1.82", "#2 · review requested", t2)}
''' + nav("Work")
write("project/U-Work.dc.html", "Unslop: work", work)

# ---------- Machines
def mrow(name, sub, state, off=False, sc=t2):
    return f'''<a href="#" style="display: flex; align-items: center; min-height: 64px; padding: 8px 20px; box-sizing: border-box; text-decoration: none; color: inherit"><div style="flex: 1; min-width: 0"><div style="font: {'400' if off else '500'} 18px/24px {MONO}; letter-spacing: -0.03em; color: {t3 if off else tx}">{name}</div><div style="font-size: 13px; color: {t3 if off else t2}">{sub}</div></div><span style="text-align: right">{mono(state, sc)}</span></a>'''
mach = top("Machines", f'<span style="font-size: 13px; color: {t2}">4 of 7 online</span>', ibtn("plus", "Add machine")) + f'''
<div style="margin: 16px 0 0; padding: 12px 20px; border-top: 1px solid {line}; border-bottom: 1px solid {line}; display: flex; align-items: center; gap: 12px">{svg(I['wifi_off'], 20, t2)}<div style="flex: 1; min-width: 0"><div style="font-size: 15px; font-weight: 500">3 machines offline</div><div style="font-size: 13px; color: {t2}">Agents there keep running</div></div><button style="height: 44px; padding: 0 16px; border: 1px solid {t3}; background: transparent; color: {tx}; font-weight: 500">Retry all</button></div>
{sec("Online", "4")}
{mrow("iki", "3 agents · 1 needs you", "live", False, amber)}
{mrow("m1", "1 agent", "reconnecting", False, C['blue'])}
{mrow("studio", "No agents", "live")}
{mrow("niri", "2 agents", "live")}
{sec("Offline", "3")}
{mrow("build-box", "Last heard 2 h ago", "stale", True)}
{mrow("pi-lab", "Last heard yesterday", "stale", True)}
{mrow("lab-nas", "Last heard 3 days ago", "stale", True)}
''' + nav("Machines")
write("project/U-Machines.dc.html", "Unslop: machines", mach)
print("ok")
