import sys; sys.path.insert(0, 'gen')
import kit
from kit import write, svg, I, C
# Archivo has a width axis: the condensed cut is the poster voice, Geist stays for reading, Geist Mono for facts.
kit.FONT += '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Archivo:wdth,wght@62..125,500..900&amp;display=swap">'
INK = "#17110a"
D = "font-family: Archivo, 'Arial Narrow', sans-serif; font-stretch: 78%; font-weight: 800; letter-spacing: 0; line-height: 1"
M = "font-family: 'Geist Mono', monospace"
OTHERS = {"Agents": ("Work", "Machines"), "Work": ("Agents", "Machines"), "Machines": ("Agents", "Work")}
HREF = {"Agents": "A-Board", "Work": "A-Work", "Machines": "A-Machines"}

def wr(name, title, body): write(f"project/{name}.dc.html", title, body)

def head(active, badge=False):
    """Title is the nav: the big word is where you are; the other two sit as 44px links at the right edge."""
    o = "".join(f'<a href="{HREF[n]}.dc.html" style="height: 44px; display: flex; align-items: center; justify-content: flex-end; gap: 6px; color: {C["t2"]}; text-decoration: none; font-size: 16px; font-weight: 500">{n}{f"<span style=\"{M}; font-size: 12px; color: {C[chr(97)+chr(109)+chr(98)+chr(101)+chr(114)]}\">1</span>" if (n == "Agents" and badge) else ""}</a>' for n in OTHERS[active])
    return f'<header style="display: flex; justify-content: space-between; align-items: flex-end; padding: 14px 20px 0"><h1 style="margin: 0; padding-bottom: 6px; font-size: 56px; {D}">{active}</h1><nav style="display: flex; flex-direction: column; align-items: flex-end">{o}</nav></header>'

def ruler(done, total, cur=True):
    t = "".join(f'<span style="width: 4px; border-radius: 1px; height: {18 if i == done and cur else 10}px; background: {C["green"] if i < done else (C["blue"] if i == done else "#343b40")}"></span>' for i in range(total))
    return f'<div style="display: flex; justify-content: space-between; align-items: flex-end; height: 18px">{t}</div>'

def line(name, sub, t, subc=None, href="A-Agent.dc.html", ind=0):
    return f'''<a href="{href}" style="display: flex; align-items: center; gap: 12px; min-height: 52px; padding: 4px 20px 4px {20+ind}px; text-decoration: none; color: inherit"><div style="flex: 1; min-width: 0"><div style="font-size: 16px; font-weight: 550; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{name}</div><div style="font-size: 13px; color: {subc or C['t2']}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{sub}</div></div><span style="{M}; font-size: 12px; color: {subc or C['t3']}">{t}</span></a>'''

# ---------- Board: the ask is docked where the thumb is, as a full-bleed amber slab
slab = f'''<section aria-label="Needs you" style="position: absolute; left: 0; right: 0; bottom: 0; background: {C['amber']}; color: {INK}; padding: 16px 20px 28px; display: flex; flex-direction: column; gap: 10px">
<div style="{M}; font-size: 12px; font-weight: 500">IKI · SCHEMA AND MIGRATIONS · 2 MIN</div>
<div style="font-size: 40px; {D}">Run this command?</div>
<pre style="margin: 0; padding: 10px 12px; background: {INK}; color: #f4e6c8; {M}; font-size: 14px; line-height: 1.45; white-space: pre-wrap">$ pnpm prisma migrate deploy</pre>
<div style="display: flex; gap: 8px; margin-top: 2px"><button style="width: 96px; height: 56px; border: 2px solid {INK}; background: transparent; color: {INK}; font-size: 16px; font-weight: 700">Deny</button><button style="flex: 1; height: 56px; border: 0; background: {INK}; color: {C['amber']}; font-size: 16px; font-weight: 700; display: flex; align-items: center; justify-content: space-between; padding: 0 16px"><span>Hold to approve</span><span style="{M}; font-size: 12px; font-weight: 500">1 s</span></button></div>
</section>'''
board = head("Agents") + f'''
<div style="padding: 10px 20px 0; {M}; font-size: 12px; line-height: 1.7; color: {C['t2']}"><span style="color: {C['amber']}">1 needs you</span> · 3 working · 5 idle<br><a href="A-Machines.dc.html" style="color: {C["t2"]}; text-decoration: none">iki live · m1 reconnecting · 2 offline</a></div>
<div style="padding: 22px 20px 0"><div style="{M}; font-size: 12px; color: {C['t3']}">#12412 · CI RUNNING · PHASE 2 OF 6</div>
<a href="A-Work.dc.html" style="display: block; margin-top: 6px; font-size: 32px; color: inherit; text-decoration: none; {D}">Export the audit log as CSV</a>
<div style="display: flex; align-items: center; gap: 12px; margin-top: 10px"><div style="flex: 1">{ruler(3, 13)}</div><span style="{M}; font-size: 12px; color: {C['t2']}">3/13</span></div></div>
<div style="margin-top: 6px">
{line("build", "Running tests · 42 of 120", "3m")}
{line("schema and migrations", "Asking to run a command", "2m", C['amber'])}
</div>
<div style="padding: 16px 0 0"></div>
{line("Docs site search", "Indexing 1,204 pages", "12m")}
<button style="display: flex; width: 100%; align-items: center; gap: 10px; min-height: 48px; padding: 0 20px; border: 0; background: transparent; color: {C['t3']}; text-align: left; font-size: 14px"><span style="flex: 1; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">5 idle: m1 key sync watcher, release notes, 3 more</span>{svg(I['down'], 18)}</button>
<a href="#" style="display: flex; align-items: center; min-height: 44px; padding: 0 20px; color: {C['t2']}; text-decoration: none; {M}; font-size: 13px">+ New session</a>
''' + slab
wr("A-Board", "Anti: board", board)

# ---------- Agent: the outcome is the page; process is a ledger below
def log(t, s, c=None):
    return f'<div style="display: flex; gap: 14px; min-height: 32px; align-items: baseline; {M}; font-size: 13px; color: {c or C["t2"]}"><span style="color: {C["t3"]}; width: 40px; flex: none">{t}</span><span>{s}</span></div>'
agent = f'''<header style="display: flex; align-items: center; padding: 6px 8px 0 4px"><a href="A-Board.dc.html" aria-label="Back" style="width: 44px; height: 44px; display: grid; place-items: center; color: {C['t2']}">{svg(I['back'], 24)}</a><div style="flex: 1; {M}; font-size: 12px; color: {C['t2']}">AUDIT LOG EXPORT · IKI · CLAUDE CODE</div><button aria-label="Terminal" style="width: 44px; height: 44px; border: 0; background: transparent; color: {C['t2']}; display: grid; place-items: center">{svg(I['term'], 22)}</button></header>
<div style="padding: 14px 20px 0"><div style="font-size: 20px; color: {C['t2']}; {D}">build</div>
<p style="margin: 8px 0 0; font-size: 34px; {D}; line-height: 1.05; font-weight: 700">Filter and streaming writer are in. 50k rows export in 1.8 s.</p>
<p style="margin: 14px 0 0; font-size: 15px; line-height: 1.5; color: {C['t2']}">Two tests in <span style="{M}; font-size: 13px; color: {C['tx']}">export.spec.ts</span> were flaky before; watching them.</p></div>
<div style="margin: 24px 20px 0"><div style="display: flex; justify-content: space-between; {M}; font-size: 12px; color: {C['t2']}"><span style="color: {C['blue']}">WORKING 3 MIN</span><span>TESTS 42/120</span></div><div style="margin-top: 8px; height: 3px; background: #2a3034"><div style="width: 35%; height: 3px; background: {C['blue']}"></div></div></div>
<div style="margin: 22px 20px 0; padding-top: 6px; border-top: 1px solid {C['line']}">
{log("14:02", "pnpm test export", C['tx'])}{log("13:58", "pnpm lint")}{log("13:51", "edited 4 files +212 -38")}{log("13:40", "task 2.3 writer started")}{log("13:12", "task 2.2 schema done")}{log("12:55", "phase 2 build started")}
</div>
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 0 0 26px; background: {C['bg']}; border-top: 1px solid {C['line']}">
<div style="display: flex; padding: 0 8px"><button style="flex: 1; height: 44px; border: 0; background: transparent; color: {C['red']}; font-size: 15px; font-weight: 600; text-align: left; padding: 0 12px">Hold to stop</button><button style="height: 44px; border: 0; background: transparent; color: {C['tx']}; font-size: 15px; padding: 0 14px">Continue</button><button style="height: 44px; border: 0; background: transparent; color: {C['tx']}; font-size: 15px; padding: 0 14px">Diff</button></div>
<div style="display: flex; align-items: center; height: 52px; margin: 0 12px; background: {C['s2']}"><button aria-label="Attach" style="width: 44px; height: 44px; border: 0; background: transparent; color: {C['t2']}; display: grid; place-items: center">{svg(I['clip'], 20)}</button><span style="flex: 1; color: {C['t3']}">Message build</span><button aria-label="Dictate" style="width: 44px; height: 44px; border: 0; background: transparent; color: {C['tx']}; display: grid; place-items: center">{svg(I['mic'], 22)}</button></div></div>'''
wr("A-Agent", "Anti: agent", agent)

# ---------- Work: the active record opens into its six phases
phases = [("1", "Plan", "done", C['t3']), ("2", "Build", "task 2.3 writer · 2 agents", C['tx']), ("3", "Verify", "", C['t3']), ("4", "Review", "", C['t3']), ("5", "Merge", "", C['t3']), ("6", "Release", "", C['t3'])]
def ph(n, name, s, c):
    now = n == "2"
    return f'<div style="display: flex; align-items: baseline; gap: 14px; min-height: 36px; color: {c}"><span style="width: 24px; font-size: 28px; {D}">{n}</span><span style="font-size: {22 if now else 17}px; font-weight: {700 if now else 500}; white-space: nowrap">{name}</span><span style="flex: 1; {M}; font-size: 12px; text-align: right; color: {C["blue"] if now else C["t3"]}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{s}</span></div>'
def wl(t, s, r, rc=None):
    return f'<a href="#" style="display: flex; align-items: center; gap: 12px; min-height: 52px; padding: 4px 20px; text-decoration: none; color: inherit"><div style="flex: 1; min-width: 0"><div style="font-size: 16px; font-weight: 550; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{t}</div><div style="font-size: 13px; color: {C["t2"]}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">{s}</div></div><span style="{M}; font-size: 12px; color: {rc or C["t3"]}">{r}</span></a>'
work = head("Work", True) + f'''
<div style="padding: 10px 20px 0; {M}; font-size: 12px; color: {C['t2']}">3 active · 15 in review · 2 merged today</div>
<div style="padding: 20px 20px 0"><div style="{M}; font-size: 12px; color: {C['t3']}">ACTIVE · #12412 · <span style="color: {C['blue']}">CI RUNNING</span></div>
<div style="margin-top: 6px; font-size: 32px; {D}">Export the audit log as CSV</div>
<div style="display: flex; align-items: center; gap: 12px; margin: 10px 0 8px"><div style="flex: 1">{ruler(3, 13)}</div><span style="{M}; font-size: 12px; color: {C['t2']}">3/13</span></div>
{''.join(ph(*p) for p in phases)}</div>
<div style="margin-top: 14px; border-top: 1px solid {C['line']}">
{wl("Docs site search", "1 agent working · no PR yet", "active")}
{wl("Sync machines from a herdr machine", "Next: wait for m1 to come online", "parked")}
</div>
<div style="display: flex; align-items: center; justify-content: space-between; padding: 8px 20px 0 20px; border-top: 1px solid {C['line']}"><span style="{M}; font-size: 12px; color: {C['t3']}">IN REVIEW 15</span><button style="height: 44px; border: 0; background: transparent; color: {C['tx']}; font-size: 14px; font-weight: 600; padding: 0 0 0 12px">Close 6 merged</button></div>
{wl("Group board sessions per work item", "#4 merged · 2 sessions idle", "merged", C['green'])}
{wl("Release notes for 0.1.82", "#2 open · review requested", "open")}
<a href="#" style="position: absolute; left: 0; right: 0; bottom: 0; height: 64px; box-sizing: border-box; padding: 0 20px 14px; display: flex; align-items: center; color: {C['t2']}; text-decoration: none; {M}; font-size: 13px; border-top: 1px solid {C['line']}">+ New work</a>'''
wr("A-Work", "Anti: work", work)

# ---------- Machines: how long each has been heard, drawn as a line that stops
def mrow(name, sub, solid, state, sc):
    return f'''<a href="#" style="display: block; min-height: 64px; padding: 8px 20px 6px; text-decoration: none; color: inherit"><div style="display: flex; align-items: baseline; gap: 12px"><span style="font-size: 30px; {D}; color: {C['tx'] if solid > 0 else C['t2']}">{name}</span><span style="flex: 1; font-size: 13px; color: {C['t3'] if solid < 100 else C['t2']}">{sub}</span><span style="{M}; font-size: 12px; color: {sc}">{state}</span></div>
<div style="display: flex; margin-top: 8px; height: 3px"><div style="width: {solid}%; background: {C['tx'] if solid == 100 else C['t2']}"></div><div style="flex: 1; border-top: 3px dotted #4a5258; height: 0"></div></div></a>'''
mach = head("Machines", True) + f'''
<div style="padding: 10px 20px 0; {M}; font-size: 12px; color: {C['t2']}">3 live · 1 reconnecting · 2 offline</div>
<div style="display: flex; justify-content: space-between; padding: 22px 20px 4px; {M}; font-size: 11px; color: {C['t3']}"><span>HEARD IN THE LAST 3 H</span><span>NOW</span></div>
{mrow("iki", "3 agents · 1 needs you", 100, "live", C['t2'])}
{mrow("niri", "2 agents", 100, "live", C['t2'])}
{mrow("studio", "No agents", 100, "live", C['t2'])}
{mrow("m1", "1 agent, last known", 96, "reconnecting", C['blue'])}
{mrow("build-box", "2 agents, last known", 33, "silent 2 h", C['t2'])}
{mrow("pi-lab", "Last heard yesterday", 0, "offline", C['t3'])}
<div style="position: absolute; left: 0; right: 0; bottom: 0; padding: 12px 20px 26px; border-top: 1px solid {C['line']}; display: flex; align-items: center; gap: 12px"><span style="flex: 1; font-size: 13px; color: {C['t2']}">Dotted means unknown, not stopped.</span><button style="height: 44px; padding: 0 16px; border: 1px solid #4a5258; background: transparent; color: {C['tx']}; font-size: 14px; font-weight: 600">Retry 3</button><button aria-label="Add machine" style="width: 44px; height: 44px; border: 1px solid #4a5258; background: transparent; color: {C['tx']}; display: grid; place-items: center">{svg(I['plus'], 20)}</button></div>'''
wr("A-Machines", "Anti: machines", mach)
print("ok")
