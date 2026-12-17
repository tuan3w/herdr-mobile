import sys; sys.path.insert(0, 'gen')
from kit import write, svg, I, C

def nav(active):
    items = [("Agents", "bot", "1"), ("Work", "list", ""), ("Machines", "server", "")]
    cells = "".join(f'''<a href="#" style="flex: 1; display: flex; flex-direction: column; align-items: center; gap: 3px; padding: 8px 0 4px; text-decoration: none; color: {C['tx'] if n==active else C['t3']}; position: relative">{svg(I[i], 22)}<span style="font-size: 12px; font-weight: {600 if n==active else 500}">{n}</span>{f'<span style="position: absolute; top: 4px; left: 54%; min-width: 16px; height: 16px; border-radius: 8px; background: {C["amber"]}; color: #1a1406; font-size: 11px; font-weight: 700; display: grid; place-items: center">{b}</span>' if b else ''}</a>''' for n, i, b in items)
    return f'<nav style="position: absolute; left: 0; right: 0; bottom: 0; height: 76px; padding-bottom: 14px; box-sizing: border-box; display: flex; background: {C["s1"]}; border-top: 1px solid {C["line"]}">{cells}</nav>'

def topbar(title, right=""):
    return f'''<header style="height: 56px; padding: 0 12px 0 20px; display: flex; align-items: center; justify-content: space-between">
<h1 style="margin: 0; font-size: 24px; font-weight: 650; letter-spacing: -0.01em">{title}</h1><div style="display: flex; gap: 4px">{right}</div></header>'''

def ibtn(icon, label):
    return f'<button aria-label="{label}" style="width: 44px; height: 44px; border-radius: 22px; border: 0; background: transparent; color: {C["t2"]}; display: grid; place-items: center">{svg(I[icon], 22)}</button>'

def glyph(kind):
    if kind == "working": return f'<svg aria-hidden="true" width="18" height="18" viewBox="0 0 18 18" style="flex: none"><circle cx="9" cy="9" r="7" fill="none" stroke="{C["line"]}" stroke-width="2.5"/><path d="M9 2a7 7 0 0 1 0 14" fill="none" stroke="{C["blue"]}" stroke-width="2.5" stroke-linecap="round"/></svg>'
    if kind == "done": return f'<svg aria-hidden="true" width="18" height="18" viewBox="0 0 18 18" style="flex: none"><circle cx="9" cy="9" r="8" fill="{C["green"]}"/><path d="m5.5 9.2 2.3 2.3 4.7-4.7" fill="none" stroke="#0e1011" stroke-width="2" stroke-linecap="round"/></svg>'
    return '<span style="width: 18px; flex: none"></span>'

def row(kind, title, sub, time, indent=0):
    return f'''<a href="R-Agent.dc.html" style="display: flex; gap: 14px; align-items: center; min-height: 56px; padding: 8px 20px 8px {20+indent}px; text-decoration: none; color: inherit">
{glyph(kind)}<div style="flex: 1; min-width: 0"><div style="font-size: 15px; font-weight: 550; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{title}</div><div style="font-size: 13px; color: {C['t2']}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{sub}</div></div>
<span style="font-size: 13px; color: {C['t3']}; font-variant-numeric: tabular-nums">{time}</span></a>'''

def section(label, count=""):
    return f'<h2 style="margin: 0; padding: 18px 20px 6px; font-size: 13px; font-weight: 600; color: {C["t2"]}">{label}{f" <span style=\'color: {C["t3"]}; font-weight: 500\'>{count}</span>" if count else ""}</h2>'

def meter(done, total, w=None):
    segs = "".join(f'<span style="flex: 1; height: 4px; border-radius: 2px; background: {C["green"] if i < done else (C["blue"] if i == done else C["line"])}"></span>' for i in range(total))
    return f'<div style="display: flex; gap: 3px">{segs}</div>'

# ---------- Board
board = topbar("Agents", ibtn("plus", "New agent session") + ibtn("gear", "Settings")) + f'''
<p style="margin: -4px 20px 4px; font-size: 14px; color: {C['t2']}"><span style="color: {C['amber']}; font-weight: 600">1 needs you</span> · 3 working · 5 idle · <a href="R-Machines.dc.html" style="color: {C['t2']}; text-decoration: underline; text-decoration-color: {C['line']}; text-underline-offset: 3px">3 machines offline</a></p>
<div style="margin: 12px 16px 0; padding: 16px; border-radius: 18px; background: {C['amberbg']}; border: 1px solid #4a3b1c; display: flex; flex-direction: column; gap: 12px">
<div style="display: flex; gap: 10px; align-items: center">{svg(I['hand'], 20, C['amber'])}<div style="flex: 1; min-width: 0"><div style="font-weight: 600">Audit log export · build</div><div style="font-size: 13px; color: {C['t2']}">Claude Code on iki · asked 2 min ago</div></div></div>
<div style="font-size: 14px">Run this command?</div>
<pre style="margin: 0; padding: 10px 12px; border-radius: 10px; background: #14110b; font: 13px/1.45 'Geist Mono', monospace; color: #f4e6c8; white-space: pre-wrap">pnpm prisma migrate deploy</pre>
<div style="display: flex; gap: 8px"><button style="flex: 1; height: 44px; border-radius: 12px; border: 1px solid #4a3b1c; background: transparent; color: {C['tx']}">Deny</button><button style="flex: 1.4; height: 44px; border-radius: 12px; border: 0; background: {C['amber']}; color: #1a1406; font-weight: 650">Hold to approve</button></div>
</div>
{section("Working", "3")}
<a href="R-Work.dc.html" style="display: block; padding: 6px 20px 8px; text-decoration: none; color: inherit">
<div style="display: flex; gap: 14px; align-items: center">{svg(I['branch'], 18, C['t2'])}<div style="flex: 1; min-width: 0; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">Export the audit log as CSV</div><span style="font-size: 13px; color: {C['t3']}">3/13</span></div>
<div style="margin: 8px 0 0 32px">{meter(3, 13)}</div>
<div style="margin: 6px 0 0 32px; font-size: 13px; color: {C['t2']}">#12412 · <span style="color: {C['blue']}">CI running</span> · phase 2 of 6, Build</div></a>
<div style="border-left: 1px solid {C['line']}; margin-left: 29px">
{row("working", "build", "Running tests · 42 of 120", "3m", -12)}
{row("working", "schema and migrations", "Editing src/db/migrate.ts", "8m", -12)}
</div>
{row("working", "Docs site search", "Indexing 1,204 pages", "12m")}
{section("Idle", "5")}
<button style="display: flex; width: 100%; align-items: center; gap: 14px; padding: 8px 20px; border: 0; background: transparent; color: {C['t2']}; text-align: left; min-height: 48px">{glyph('')}<span style="flex: 1; font-size: 14px">m1 key sync watcher, release notes and 3 more</span>{svg(I['down'], 18)}</button>
''' + nav("Agents")
write("project/R-Board.dc.html", "Redesign: board", board)

# ---------- Agent
def bubble(t):
    return f'<p style="margin: 0 0 10px; font-size: 15px; line-height: 1.5">{t}</p>'
agent = f'''<header style="height: 56px; padding: 0 8px; display: flex; align-items: center; gap: 4px">{ibtn('back','Back')}<div style="flex: 1; min-width: 0"><div style="font-weight: 600; font-size: 16px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">build</div><div style="font-size: 12px; color: {C['t2']}">Audit log export · iki · Claude Code</div></div>{ibtn('term','Terminal')}{ibtn('more','More')}</header>
<div style="margin: 4px 16px 0; padding: 12px 14px; border-radius: 14px; background: {C['s1']}; display: flex; flex-direction: column; gap: 8px">
<div style="display: flex; gap: 10px; align-items: center">{glyph('working')}<span style="font-weight: 600">Working · 3 min</span><span style="flex: 1"></span><span style="font-size: 13px; color: {C['t2']}">tests 42/120</span></div>
<div style="font-size: 13px; color: {C['t2']}">Phase 2 of 6, Build · task 2.3 writer · PR #12412 CI running</div>
{meter(3, 13)}</div>
<div style="padding: 18px 20px 0; height: 470px; overflow: hidden">
<div style="font-size: 12px; font-weight: 600; color: {C['t3']}; margin-bottom: 8px">Latest</div>
{bubble("Added the <code style=\"font-family: Geist Mono; font-size: 13px\">--since</code> filter and the streaming writer. The 50k-row fixture exports in 1.8 s.")}
{bubble("Now running the full suite; two tests in <code style=\"font-family: Geist Mono; font-size: 13px\">export.spec.ts</code> were flaky before, I'm watching them.")}
<div style="display: flex; flex-direction: column; gap: 6px; margin-top: 6px">
{''.join(f'<div style="display: flex; gap: 10px; font-size: 13px; color: {C["t2"]}">{svg(I[i],16,C["t3"])}<span>{t}</span></div>' for i,t in [('check','Edited 4 files, +212 −38'),('check','Ran pnpm lint'),('term','Running pnpm test export')])}
</div></div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 10px 12px 26px; background: {C['bg']}; border-top: 1px solid {C['line']}; display: flex; flex-direction: column; gap: 10px">
<div style="display: flex; gap: 8px">{''.join(f'<button style="height: 36px; padding: 0 14px; border-radius: 18px; border: 1px solid {C["line"]}; background: transparent; color: {C["tx"]}; font-size: 14px">{t}</button>' for t in ['Stop','Continue','Show diff'])}</div>
<div style="display: flex; align-items: center; gap: 6px; height: 48px; padding: 0 6px 0 4px; border-radius: 24px; background: {C['s2']}">{ibtn('clip','Attach')}<span style="flex: 1; color: {C['t3']}">Message build…</span>{ibtn('mic','Dictate')}</div></div>'''
write("project/R-Agent.dc.html", "Redesign: agent", agent)

# ---------- Work
def wrow(title, sub, right, rc=C['t3']):
    return f'''<a href="#" style="display: flex; gap: 12px; align-items: center; min-height: 58px; padding: 8px 20px; text-decoration: none; color: inherit"><div style="flex: 1; min-width: 0"><div style="font-weight: 550; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{title}</div><div style="font-size: 13px; color: {C['t2']}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{sub}</div></div><span style="font-size: 13px; color: {rc}">{right}</span></a>'''
work = topbar("Work", ibtn("plus", "New work")) + f'''
<p style="margin: -4px 20px 10px; font-size: 14px; color: {C['t2']}">3 active · 15 in review · 2 merged today</p>
{section("Active", "3")}
<a href="#" style="display: block; padding: 8px 20px 12px; text-decoration: none; color: inherit"><div style="display: flex; justify-content: space-between; gap: 8px"><span style="font-weight: 600">Export the audit log as CSV</span><span style="font-size: 13px; color: {C['t3']}">3/13</span></div><div style="margin: 8px 0 6px">{meter(3,13)}</div><div style="font-size: 13px; color: {C['t2']}">2 agents working · #12412 <span style="color: {C['blue']}">CI running</span></div></a>
{wrow("Sync machines from a herdr machine", "Next: wait for m1 to come online", "parked")}
{wrow("Docs site search", "1 agent working · no PR yet", "active", C['blue'])}
<div style="display: flex; align-items: center; justify-content: space-between; padding: 18px 20px 6px"><h2 style="margin: 0; font-size: 13px; font-weight: 600; color: {C['t2']}">In review <span style="color: {C['t3']}; font-weight: 500">15</span></h2><button style="height: 32px; padding: 0 12px; border-radius: 16px; border: 1px solid {C['line']}; background: transparent; color: {C['tx']}; font-size: 13px">Close 6 merged</button></div>
{wrow("Group board sessions per work item", "#4 merged · 2 sessions idle", "merged", C['green'])}
{wrow("Show work records in herdr mobile", "#1 merged · no sessions", "merged", C['green'])}
{wrow("Graphite palette and Geist", "#3 merged · 1 session idle", "merged", C['green'])}
{wrow("Release notes for 0.1.82", "#2 open · review requested", "open")}
''' + nav("Work")
write("project/R-Work.dc.html", "Redesign: work", work)

# ---------- Machines
def mrow(name, sub, state, sc):
    return f'''<a href="#" style="display: flex; gap: 14px; align-items: center; min-height: 58px; padding: 8px 20px; text-decoration: none; color: inherit">{svg(I['server'], 20, C['t2'])}<div style="flex: 1; min-width: 0"><div style="font-weight: 550">{name}</div><div style="font-size: 13px; color: {C['t2']}">{sub}</div></div><span style="font-size: 13px; color: {sc}">{state}</span></a>'''
mach = topbar("Machines", ibtn("plus", "Add machine")) + f'''
<p style="margin: -4px 20px 10px; font-size: 14px; color: {C['t2']}">4 of 7 online</p>
<div style="margin: 4px 16px 8px; padding: 14px; border-radius: 16px; background: {C['s1']}; display: flex; gap: 12px; align-items: center">{svg(I['wifi_off'], 20, C['t2'])}<div style="flex: 1"><div style="font-weight: 600">3 machines offline</div><div style="font-size: 13px; color: {C['t2']}">Last heard 2 h ago. Agents there keep running.</div></div><button style="height: 40px; padding: 0 14px; border-radius: 12px; border: 0; background: {C['s2']}; color: {C['tx']}">Retry all</button></div>
{section("Online", "4")}
{mrow("iki", "3 agents · 1 needs you", "live", C['t2'])}
{mrow("m1", "1 agent", "reconnecting…", C['blue'])}
{mrow("studio", "No agents", "live", C['t2'])}
{mrow("niri", "2 agents", "live", C['t2'])}
{section("Offline", "3")}
{mrow("build-box", "Last heard 2 h ago", "offline", C['t3'])}
{mrow("pi-lab", "Last heard yesterday", "offline", C['t3'])}
''' + nav("Machines")
write("project/R-Machines.dc.html", "Redesign: machines", mach)
print("ok")
