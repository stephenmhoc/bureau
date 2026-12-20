#!/usr/bin/env python3
"""Builds the journey screens (project/J*.dc.html) from shared pieces so chrome stays identical."""
import os, sys

CSS = sys.argv[1] if len(sys.argv) > 1 else '/_blob/bfee33ea7ac299a7302ef3a1a0430b6d'
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'project')

# ---------- agents ----------
AG = {
    'cc': ('Claude Code', 'C', '#A0430F', '#FCEBDD'),
    'night': ('Nightly', 'N', '#4B47C9', '#ECEBFC'),
    'muse': ('Muse', 'M', '#0B6E66', '#E0F4F1'),
    'scout': ('Scout', 'S', '#B4236B', '#FBE6F0'),
}

def badge(a, prefix='', cls=''):
    n, i, c, t = AG[a]
    return f'<span class="badge {cls}" style="background: {t}; color: {c}"><i style="background: {c}">{i}</i>{prefix}{n}</span>'

# ---------- icons (16-unit stroke paths) ----------
P = {
    'inbox': 'M2 9l2.5-6h7L14 9v4H2zM2 9h4l1 2h2l1-2h4',
    'star': 'M8 1.5l1.9 4.1 4.4.5-3.3 3 .9 4.4L8 11.3 4.1 13.5l.9-4.4-3.3-3 4.4-.5z',
    'cal': 'M2 3h12v11H2zM2 6.5h12M5.5 1.5v3M10.5 1.5v3',
    'box': 'M2 2.5h12v11H2zM2 6h12',
    'arch': 'M2 3h12v4H2zM3 7v6h10V7M6.5 9.5h3',
    'log': 'M3 8.5l3 3L13 4.5',
    'note': 'M3 1.5h10v13H3zM5.5 5h5M5.5 8h5M5.5 11h3',
    'pen': 'M11 2l3 3-8 8H3v-3z',
    'moon': 'M12.5 10A5.5 5.5 0 016 3.5a5.5 5.5 0 106.5 6.5z',
    'area': 'M2 5h12v9H2zM6 5V3h4v2',
    'home': 'M2.5 7.5L8 3l5.5 4.5V14h-11z',
    'clock': 'M8 2a6 6 0 100 12A6 6 0 008 2zM8 5v3.2l2 1.3',
    'flag': 'M3.5 14.5v-13M3.5 2h9l-2 3.5 2 3.5h-9',
    'link': 'M6.5 9.5l3-3M5 7.5L3.5 9a2.5 2.5 0 003.5 3.5L8.5 11M7.5 5L9 3.5A2.5 2.5 0 0112.5 7L11 8.5',
    'plus': 'M8 3v10M3 8h10',
    'compose': 'M9.5 2.5h-6v11h9v-6M7 9l6.5-6.5',
    'pulse': 'M1.5 8h3l2-5 3 10 2-5h3',
    'search': 'M7 2.5a4.5 4.5 0 100 9 4.5 4.5 0 000-9zM10.5 10.5l3.5 3.5',
    'sidebar': 'M3 2.5h10a1.5 1.5 0 011.5 1.5v8a1.5 1.5 0 01-1.5 1.5H3A1.5 1.5 0 011.5 12V4A1.5 1.5 0 013 2.5zM6 2.5v11',
    'x': 'M4.5 4.5l7 7M11.5 4.5l-7 7',
    'back': 'M10 3L5 8l5 5',
    'chev': 'M6 3l5 5-5 5',
    'checkmark': 'M3 8.5l3.2 3.2L13 4.5',
    'proj': 'M8 2a6 6 0 100 12A6 6 0 008 2z',
    'share': 'M8 10V2M5 4.5L8 1.5l3 3M4 7H3v7.5h10V7h-1',
    'mic': 'M8 1.5a2 2 0 012 2v4a2 2 0 01-4 0v-4a2 2 0 012-2zM4 7.5a4 4 0 008 0M8 11.5v3',
}

def ic(name, size=16, color='#1D1D1F', sw=1.5, label=None, fill='none'):
    a = f'role="img" aria-label="{label}"' if label else 'aria-hidden="true"'
    if fill != 'none':
        return f'<svg width="{size}" height="{size}" viewBox="0 0 16 16" fill="{fill}" {a}><path d="{P[name]}"/></svg>'
    return f'<svg width="{size}" height="{size}" viewBox="0 0 16 16" fill="none" stroke="{color}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round" {a}><path d="{P[name]}"/></svg>'

TICK = '<svg width="11" height="11" viewBox="0 0 12 12" fill="none" stroke="#FFFFFF" stroke-width="2" aria-hidden="true"><path d="M2.5 6.5l2.2 2.2L9.5 3.5"/></svg>'
TICKB = '<svg width="13" height="13" viewBox="0 0 12 12" fill="none" stroke="#FFFFFF" stroke-width="2" aria-hidden="true"><path d="M2.5 6.5l2.2 2.2L9.5 3.5"/></svg>'
EXTRA = '<svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="{c}" stroke-width="1.5" role="img" aria-label="Ledger in the menu bar"><rect x="2.5" y="2.5" width="11" height="11" rx="3"/><path d="M5.5 8.2l1.8 1.8 3.4-3.6"/></svg>'

# ---------- document ----------
def doc(title, body, w, h):
    return f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>{title}</title>
<script src="./support.js"></script>
<link rel="stylesheet" href="{CSS}">
</head>
<body>
<x-dc>
<helmet>
<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=Newsreader:ital,opsz,wght@0,6..72,400;0,6..72,600;1,6..72,400&display=swap" rel="stylesheet">
<style>body{{margin:0}}a{{color:#0060D0;text-decoration:none}}button{{font:inherit;cursor:default}}mark{{background:#FFE58A;color:inherit;border-radius:3px;padding:0 1px}}del{{color:#B3261E;text-decoration-thickness:1.5px}}ins{{text-decoration:none;background:#DDF3E4;color:#14532D;border-radius:3px;padding:0 2px}}</style>
</helmet>
{body}
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{{"$preview":{{"width":{w},"height":{h}}}}}'>
class Component extends DCLogic {{ renderVals() {{ return {{}}; }} }}
</script>
</body>
</html>
'''

LEDGER_MENUS = ['File', 'Edit', 'Format', 'View', 'Go', 'Agents', 'Window', 'Help']

def menubar(app, menus, time, dark=False, extra_on=False):
    c = '#FFFFFF' if dark else '#1D1D1F'
    style = ' style="color: #FFFFFF; background: rgba(0,0,0,.25)"' if dark else ''
    on = 'background: rgba(255,255,255,.28)' if (extra_on and dark) else ('background: rgba(0,0,0,.12)' if extra_on else '')
    ms = ''.join(f'<span>{m}</span>' for m in menus)
    return (f'<div class="menubar"{style}><b>{app}</b>{ms}'
            f'<span style="margin-left: auto; display: inline-flex; align-items: center; gap: 16px">'
            f'<span style="display: inline-flex; padding: 3px 6px; border-radius: 6px; {on}">{EXTRA.format(c=c)}</span>'
            f'<span>{time}</span></span></div>')

def mac(title, time, inner, app='Ledger', menus=LEDGER_MENUS, wall='wallpaper', dark=False, extra_on=False):
    body = (f'<div class="sys {wall}" style="width: 1280px; height: 800px; position: relative; overflow: hidden">'
            + menubar(app, menus, time, dark, extra_on) + inner + '</div>')
    return doc(title, body, 1280, 800)

def sidebar(active, notes='217'):
    def item(label, icon, color, n='', cls=''):
        on = ' on' if label == active else ''
        nn = f'<span class="n">{n}</span>' if n else ''
        return f'<a href="#" class="{cls}{on}">{ic(icon, 16, color, 1.6)}{label}{nn}</a>'
    def proj(label):
        on = ' on' if label == active else ''
        return f'<a href="#" class="proj{on}">{ic("proj", 13, "#007AFF", 2)}{label}</a>'
    return f'''<nav class="glass-thick side" aria-label="Lists" style="position: absolute; left: 8px; top: 8px; bottom: 8px; width: 232px; border-radius: 18px; padding: 12px 10px; box-sizing: border-box; display: flex; flex-direction: column; gap: 1px; z-index: 2">
<div style="display: flex; align-items: center; padding: 2px 2px 14px 6px"><div class="lights" aria-hidden="true"><span></span><span></span><span></span></div><button class="tbtn" aria-label="Hide sidebar" style="margin-left: auto; width: 32px; height: 28px">{ic("sidebar", 16, "#3F3B36")}</button></div>
{item("Inbox", "inbox", "#007AFF")}
{item("Today", "star", "#E8A317", "5")}
{item("Upcoming", "cal", "#E5352B")}
{item("Anytime", "box", "#1E9E8E")}
{item("Someday", "arch", "#A07A2C")}
{item("Logbook", "log", "#2E9E4B")}
<div class="sidehead">Notes</div>
{item("All Notes", "note", "#C98F12", notes)}
{item("Handwritten", "pen", "#6E6A64")}
{item("Agent Journal", "moon", "#4B47C9")}
<div class="sidehead">Areas</div>
{item("Work", "area", "#6E6A64")}
{proj("Q1 Roadmap")}
{proj("Quill 2.0")}
{item("Personal", "home", "#6E6A64")}
{proj("Blog")}
<div class="muted" style="margin-top: auto; padding: 8px; display: flex; align-items: center; gap: 6px; font-size: 11px"><span style="width: 7px; height: 7px; border-radius: 4px; background: #34C759" aria-hidden="true"></span>Synced just now</div>
</nav>'''

def toolbar(left=256, title='', activity_on=False, search='field', extra_left=''):
    act_bg = ' style="background: rgba(0,122,255,.16)"' if activity_on else ''
    act_c = '#0060D0' if activity_on else '#1D1D1F'
    t = f'<span style="font-size: 15px; font-weight: 700; padding-left: 6px">{title}</span>' if title else ''
    if search == 'field':
        s = f'<div class="glass" style="width: 180px; height: 36px; border-radius: 18px; display: flex; align-items: center; gap: 6px; padding: 0 12px; box-sizing: border-box; font-size: 13px; color: #5F5B55">{ic("search", 14, "#5F5B55", 1.6)}Search</div>'
    elif search == 'icon':
        s = f'<div class="glass capsule" style="padding: 0 2px"><button class="tbtn" aria-label="Search">{ic("search", 15)}</button></div>'
    else:
        s = search
    return f'''<div style="position: absolute; top: 12px; left: {left}px; right: 14px; height: 40px; display: flex; align-items: center; gap: 10px; z-index: 3">
{extra_left}{t}
<div style="margin-left: auto" class="glass capsule"><button class="tbtn" aria-label="New to-do, Command N">{ic("plus", 16, "#1D1D1F", 1.6)}</button><button class="tbtn" aria-label="New note, Option Command N">{ic("compose")}</button></div>
<div class="glass capsule"><button class="tbtn" aria-label="Agent activity"{act_bg}>{ic("pulse", 16, act_c)}</button></div>
{s}
</div>'''

def window(inner, left=40, top=50, w=1200, h=724, style=''):
    return f'<div class="window" style="position: absolute; left: {left}px; top: {top}px; width: {w}px; height: {h}px;{style}">{inner}</div>'

def meta_parts(parts):
    out = []
    for p in parts:
        if isinstance(p, tuple):
            out.append(f'<span class="i">{ic(p[0], 11, "#6E6A64", 1.6)}{p[1]}</span>')
        else:
            out.append(f'<span>{p}</span>')
    return ''.join(out)

def row(title, parts=(), agent=None, needs=False, due=None, done=False, verb='', big=False, extra=''):
    chk = f'<span class="check{" big" if big else ""}{" done" if done else ""}" aria-hidden="true">{(TICKB if big else TICK) if done else ""}</span>'
    m = ''
    if needs: m += '<span class="needs">Needs you</span>'
    if agent: m += badge(agent, verb, 'm' if big else '')
    m += meta_parts(parts)
    if due: m += f'<span class="i" style="color: #B3261E; font-weight: 600">{ic("flag", 11, "#B3261E", 1.6)}{due}</span>'
    metahtml = f'<div class="meta">{m}</div>' if m else ''
    tcls = 't done-t' if done else 't'
    cls = 'mrow' if big else 'row'
    return f'<div class="{cls}">{chk}<div style="flex: 1; min-width: 0"><div class="{tcls}">{title}</div>{metahtml}{extra}</div></div>'

def tray_row(title, agent, parts=(), big=False):
    c = AG[agent][2]
    fs = '17px' if big else '14px'
    sz = ' big' if big else ''
    return (f'<div class="trow"><span class="check sugg{sz}" style="border-color: {c}" aria-hidden="true"></span>'
            f'<div style="flex: 1; min-width: 0"><div style="font-size: {fs}; line-height: 1.35">{title}</div><div class="meta">{badge(agent, "", "m" if big else "")}{meta_parts(parts)}</div></div>'
            f'<button class="ibtn" aria-label="Not now: {title}">{ic("x", 14, "#5F5B55", 1.6)}</button><button class="btn">Add</button></div>')

def avatars(keys):
    out = ''
    for k, a in enumerate(keys):
        n, i, c, t = AG[a]
        ml = '-6px' if k else '0'
        out += f'<span style="width: 20px; height: 20px; border-radius: 10px; background: {c}; color: #FFFFFF; font-size: 10px; font-weight: 700; display: inline-flex; align-items: center; justify-content: center; box-shadow: 0 0 0 2px #F1EFEB; margin-left: {ml}" aria-hidden="true">{i}</span>'
    return f'<span style="display: inline-flex">{out}</span>'

def tray(keys, title, rows, big=False, single=False):
    fs = '15px' if big else '12px'
    return (f'<div class="tray"><div style="display: flex; align-items: center; gap: 8px; padding: 4px 6px 4px; font-size: {fs}">{avatars(keys)}<b>{title}</b>'
            + (f'<span class="muted">won’t reorder your list</span>' if not big else '') + ('' if single else f'<button class="btn btn-text" style="margin-left: auto; white-space: nowrap">Add All</button>') + f'</div>{rows}</div>')

def h1(text, icon='star', color='#E8A317'):
    fill = color if icon == 'star' else 'none'
    i = ic(icon, 22, color, 1.6, fill=fill) if icon == 'star' else ic(icon, 22, color, 1.6)
    return f'<div style="display: flex; align-items: center; gap: 10px">{i}<h1 style="margin: 0; font-size: 26px; font-weight: 700">{text}</h1></div>'

# ---------- iPhone pieces ----------
def phone(title, inner, bg='#FFFFFF', cls='sys', color='#1D1D1F'):
    body = f'<div class="{cls}" style="width: 390px; height: 844px; box-sizing: border-box; {('background: ' + bg + ';') if bg else ''} color: {color}; position: relative; overflow: hidden">{inner}</div>'
    return doc(title, body, 390, 844)

def pback(label='', dark=False):
    cls = 'glass-dark' if dark else 'glass'
    c = '#FFFFFF' if dark else '#1D1D1F'
    if label:
        return f'<button class="{cls}" aria-label="Back to {label}" style="height: 44px; padding: 0 16px 0 10px; border-radius: 22px; border: 0; display: inline-flex; align-items: center; gap: 4px; font-size: 17px; color: {c}">{ic("back", 18, c, 1.8)}{label}</button>'
    return f'<button class="{cls} round" aria-label="Back">{ic("back", 18, c, 1.8)}</button>'

def pbottom():
    return (f'<button class="glass round" aria-label="Search" style="position: absolute; left: 20px; bottom: 30px; width: 56px; height: 56px; border-radius: 28px">{ic("search", 22)}</button>'
            f'<button aria-label="New to-do" style="position: absolute; right: 20px; bottom: 30px; width: 56px; height: 56px; border-radius: 28px; border: 0; background: #007AFF; box-shadow: 0 6px 18px rgba(0,122,255,.4), inset 0 1px 1px rgba(255,255,255,.5); display: flex; align-items: center; justify-content: center">{ic("plus", 22, "#FFFFFF", 2)}</button>')

def ptitle(text, icon='star', color='#E8A317'):
    i = ic('star', 26, color, fill=color) if icon == 'star' else ic(icon, 26, color, 1.6)
    return f'<div style="display: flex; align-items: center; gap: 8px">{i}<h1 style="margin: 0; font-size: 34px; font-weight: 700; letter-spacing: -.02em">{text}</h1></div>'

def group_head(t):
    return f'<div class="muted" style="margin: 20px 4px 6px; font-size: 15px; font-weight: 600">{t}</div>'

SHEET_GRAB = '<div style="width: 40px; height: 5px; border-radius: 3px; background: rgba(0,0,0,.2); margin: 0 auto 8px" aria-hidden="true"></div>'

def write(name, html):
    with open(os.path.join(OUT, name), 'w') as f:
        f.write(html)

# =====================================================================
# Step 0 — Setup
# =====================================================================
def toggle(on):
    return (f'<span role="switch" aria-checked="{"true" if on else "false"}" style="flex: none; width: 32px; height: 19px; border-radius: 10px; background: {"#007AFF" if on else "#D9D6D0"}; position: relative">'
            f'<span style="position: absolute; top: 2px; left: {"15px" if on else "2px"}; width: 15px; height: 15px; border-radius: 8px; background: #FFFFFF; box-shadow: 0 1px 2px rgba(0,0,0,.25)"></span></span>')

def setrow(label, right, help='', last=False):
    hb = f'<div class="muted" style="font-size: 11px; margin-top: 1px">{help}</div>' if help else ''
    bb = '' if last else 'border-bottom: .5px solid rgba(0,0,0,.08);'
    return f'<div style="display: flex; align-items: center; gap: 10px; padding: 8px 14px; {bb}"><div style="flex: 1; min-width: 0"><div>{label}</div>{hb}</div>{right}</div>'

def j0_desktop():
    tabs = [('General', 'clock'), ('Sync', 'pulse'), ('Agents', 'star'), ('Folders', 'arch'), ('Publishing', 'pen'), ('Shortcuts', 'box')]
    tabhtml = ''
    for l, i in tabs:
        on = l == 'Agents'
        tabhtml += (f'<button role="tab" aria-selected="{"true" if on else "false"}" style="width: 76px; height: 52px; border: 0; border-radius: 10px; background: {"rgba(0,0,0,.07)" if on else "transparent"}; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 3px; font-size: 11px; color: {"#0060D0" if on else "#3F3B36"}">'
                    f'{ic(i, 20, "#0060D0" if on else "#3F3B36", 1.4)}{l}</button>')
    agents = ''
    for k, (key, sub) in enumerate([('cc', 'New key, 2 Macs'), ('night', 'Cloud, nightly'), ('muse', 'Meta, REST'), ('scout', 'Your agent, REST')]):
        n, i, c, t = AG[key]
        sel = k == 0
        agents += (f'<div style="display: flex; align-items: center; gap: 8px; padding: 7px 8px; border-radius: 8px; background: {"#007AFF" if sel else "transparent"}; color: {"#FFFFFF" if sel else "#1D1D1F"}">'
                   f'<span style="width: 22px; height: 22px; border-radius: 11px; background: {c}; color: #FFFFFF; font-size: 10px; font-weight: 700; display: flex; align-items: center; justify-content: center; box-shadow: 0 0 0 1.5px {"#FFFFFF" if sel else "transparent"}" aria-hidden="true">{i}</span>'
                   f'<div><div style="font-weight: 600">{n}</div><div style="font-size: 11px; opacity: .85">{sub}</div></div></div>')
    stepper = ('<span style="display: inline-flex; align-items: center; gap: 8px"><span style="min-width: 28px; text-align: right">20</span>'
               '<span style="display: inline-flex; flex-direction: column; border-radius: 5px; box-shadow: 0 0 0 .5px rgba(0,0,0,.2); background: #FFFFFF; overflow: hidden">'
               '<button aria-label="More" style="width: 16px; height: 10px; border: 0; background: none; font-size: 7px; line-height: 10px; padding: 0">▲</button>'
               '<button aria-label="Fewer" style="width: 16px; height: 10px; border: 0; background: none; font-size: 7px; line-height: 10px; padding: 0; border-top: .5px solid rgba(0,0,0,.15)">▼</button></span></span>')
    perms = (setrow('Can see', '<span class="muted">Quill 2.0 and Blog</span><button class="btn">Edit…</button>')
             + setrow('Read to-dos', toggle(True))
             + setrow('Suggest to-dos', toggle(True), 'They wait in “From agents” on Today until you add them')
             + setrow('Flag “Needs you”', toggle(True), 'Goes straight onto Today and sends a notification')
             + setrow('Complete to-dos it made', toggle(True))
             + setrow('Write notes', toggle(True))
             + setrow('Edit your notes', toggle(True), 'Marked unreviewed until you keep or undo them')
             + setrow('Publish', toggle(False))
             + setrow('Daily limit for suggestions', stepper, last=True))
    inner = f'''<div class="window" style="position: absolute; left: 200px; top: 46px; width: 880px; height: 736px; background: #F2F1EE; -webkit-backdrop-filter: none; backdrop-filter: none">
<div style="display: flex; align-items: center; padding: 14px 16px 0"><div class="lights" aria-hidden="true"><span></span><span></span><span></span></div><div style="margin: 0 auto; font-size: 13px; font-weight: 600; padding-right: 52px">Agents</div></div>
<div role="tablist" aria-label="Settings" style="display: flex; justify-content: center; gap: 4px; padding: 8px 0 12px">{tabhtml}</div>
<div style="display: flex; gap: 16px; padding: 0 20px 20px; height: 620px; box-sizing: border-box; font-size: 13px">
<div style="width: 210px; flex: none; background: #FFFFFF; border-radius: 12px; box-shadow: 0 0 0 .5px rgba(0,0,0,.08); padding: 6px; display: flex; flex-direction: column; gap: 2px">{agents}
<div style="margin-top: auto; display: flex; gap: 2px; padding: 4px; border-top: .5px solid rgba(0,0,0,.1)"><button class="tbtn" aria-label="Add agent" style="width: 28px; height: 24px">+</button><button class="tbtn" aria-label="Remove agent" style="width: 28px; height: 24px">−</button></div></div>
<div style="flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 12px">
<div style="background: #FFFFFF; border-radius: 12px; box-shadow: 0 0 0 .5px rgba(0,0,0,.08)">{perms}</div>
<div style="background: #FFFFFF; border-radius: 12px; box-shadow: 0 0 0 .5px rgba(0,0,0,.08); padding: 12px 14px">
<div style="display: flex; align-items: center"><b>Connect Claude Code</b><span class="muted" style="margin-left: auto; font-size: 11px">Key saved in your Keychain</span></div>
<div class="mono" style="margin-top: 8px; padding: 8px 10px; border-radius: 8px; background: #F2F1EE; font-size: 12px; overflow: hidden; white-space: nowrap">claude mcp add ledger https://sync.[your-domain]/mcp --key ldg_••••••a91f</div>
<div style="display: flex; gap: 8px; margin-top: 10px; align-items: center"><button class="btn btn-blue">Copy Command</button><button class="btn">Copy Key</button><span class="muted" style="margin-left: auto; font-size: 11px">Your server can read your data, encrypted in transit and at rest</span></div>
</div>
</div></div></div>'''
    write('J0-desktop.dc.html', mac('Step 0, Mac: agent key in Settings', 'Sun Dec 20  9:12 PM', inner))

def j0_mobile():
    sw = '<span role="switch" aria-checked="true" style="margin-left: 12px; flex: none; width: 52px; height: 31px; border-radius: 16px; background: #34C759; position: relative"><span style="position: absolute; top: 2px; right: 2px; width: 27px; height: 27px; border-radius: 14px; background: #FFFFFF; box-shadow: 0 2px 4px rgba(0,0,0,.2)"></span></span>'
    inner = f'''<div aria-hidden="true" style="padding: 112px 20px 0"><div style="font-size: 34px; font-weight: 700">Devices</div>
<div style="margin-top: 16px; background: #FFFFFF; border-radius: 22px; padding: 4px 16px; font-size: 17px"><div style="padding: 12px 0; border-bottom: .5px solid #E5E2DC">This iPhone</div><div style="padding: 12px 0">personal-mbp</div></div></div>
<div aria-hidden="true" style="position: absolute; inset: 0; background: rgba(0,0,0,.2)"></div>
<div role="dialog" aria-label="Approve new Mac" class="glass" style="position: absolute; left: 8px; right: 8px; bottom: 8px; border-radius: 38px; padding: 8px 20px 20px; box-sizing: border-box; background: rgba(250,249,246,.9); text-align: center">
{SHEET_GRAB}
<div style="display: flex"><button class="glass round" aria-label="Close" style="margin-left: auto">{ic("x", 16, "#1D1D1F", 1.8)}</button></div>
<svg width="64" height="64" viewBox="0 0 64 64" fill="none" stroke="#1D1D1F" stroke-width="2.5" stroke-linejoin="round" aria-hidden="true" style="display: block; margin: -8px auto 0"><rect x="10" y="14" width="44" height="28" rx="3"/><path d="M4 48h56l-3 4H7z"/></svg>
<h2 style="margin: 12px 0 4px; font-size: 22px; font-weight: 700">Approve “work-mbp”?</h2>
<p class="muted" style="margin: 0; font-size: 15px; line-height: 21px">A MacBook Pro just signed in to your Ledger account, Monday at 8:40am.</p>
<div style="margin-top: 18px; background: #FFFFFF; border-radius: 18px; text-align: left; font-size: 17px">
<div style="display: flex; align-items: center; padding: 12px 16px; border-bottom: .5px solid #E5E2DC"><span>Show Work</span><span style="margin-left: auto"></span>{sw}</div>
<div style="display: flex; align-items: center; padding: 12px 16px"><div><div>Show Personal</div><div class="muted" style="font-size: 13px; margin-top: 2px">You can hide it from the View menu while sharing your screen</div></div>{sw}</div>
</div>
<button style="margin-top: 18px; width: 100%; height: 52px; border-radius: 26px; border: 0; background: #007AFF; color: #FFFFFF; font-size: 17px; font-weight: 600">Approve</button>
<button style="margin-top: 8px; width: 100%; height: 48px; border: 0; background: transparent; color: #D70015; font-size: 17px">This Wasn’t Me</button>
</div>'''
    write('J0-mobile.dc.html', phone('Step 0, iPhone: approve the work Mac', inner, bg='#F2F1EE'))

# =====================================================================
# Step 1 — Morning
# =====================================================================
def j1_desktop():
    rows = (row('Rotate the Ghost staff token', [('proj', 'Blog')], 'night', needs=True, due='Fri')
            + row('Roadmap review with Priya, bring the Q1 draft', [('clock', '10:30am'), ('proj', 'Q1 Roadmap')])
            + row('Finish “Why I left Notion”', [('proj', 'Blog')]))
    tr = tray(['muse', 'cc'], '2 from agents', tray_row('Prep the offsite agenda before 1pm', 'muse', [('clock', '6:55am')]) + tray_row('Merge PR #412 once CI passes', 'cc', [('proj', 'Quill 2.0')]))
    pane = f'''<div class="pane" style="left: 244px; padding: 66px 40px 20px 44px; box-sizing: border-box; display: flex; gap: 32px">
<section style="flex: 3; min-width: 0">
{h1("Today")}
<a href="#" style="margin-top: 14px; padding: 10px 14px; border-radius: 12px; background: #EEEDF8; color: #1D1D1F; display: flex; align-items: center; gap: 10px; font-size: 13px">{ic("moon", 15, "#4B47C9", fill="#4B47C9")}<span style="flex: 1; min-width: 0"><b>Nightly’s journal:</b> two threads, one item for you</span><span class="muted" style="font-size: 11px">Read on iPhone at 7:12</span></a>
<div style="margin-top: 8px">{rows}</div>
<h2 style="margin: 10px 8px 2px; font-size: 13px; font-weight: 600; display: flex; align-items: center; gap: 6px">{ic("moon", 12, fill="#4B47C9")}This Evening</h2>
{row("Clean up offsite notes", [("area", "Work")])}
{row("Call Mom about the holidays", [("home", "Personal")])}
<div style="margin-top: 12px">{tr}</div>
</section>
<aside style="flex: 2; min-width: 0; display: flex; flex-direction: column; gap: 10px; padding-top: 4px">
<div class="sidehead" style="margin: 0">Pinned</div>
<div style="padding: 14px 16px; background: #FFFFFF; border-radius: 12px; box-shadow: 0 0 0 .5px rgba(0,0,0,.1)"><div class="serif" style="font-size: 17px; font-weight: 600">Why I left Notion</div><div class="serif" style="font-size: 14px; line-height: 20px; color: #3F3B36; margin-top: 4px">Every tool I loved was an island…</div><div class="muted" style="margin-top: 8px; font-size: 11px">Draft, 1,240 words</div></div>
<div style="padding: 14px 16px; background: #FFFFFF; border-radius: 12px; box-shadow: 0 0 0 .5px rgba(0,0,0,.1)"><div class="serif" style="font-size: 17px; font-weight: 600">This week at work</div><div class="serif" style="font-size: 14px; line-height: 20px; color: #3F3B36; margin-top: 4px">Roadmap review Monday, offsite Monday at 1, Quill 2.0 beta Thursday.</div><div class="meta" style="margin-top: 8px">{badge("muse")}<span>From your calendar</span></div></div>
</aside>
</div>'''
    write('J1-desktop.dc.html', mac('Step 1, Mac: morning Today', 'Mon Dec 21  8:45 AM', window(pane + sidebar('Today') + toolbar())))

def j1_mobile():
    inner = f'''<div style="position: absolute; top: 58px; left: 16px; right: 16px; display: flex; align-items: center; z-index: 2">{pback("", True)}<span style="margin: 0 auto; font-size: 15px; font-weight: 600">Agent Journal</span><button class="glass-dark round" aria-label="Earlier entries">{ic("note", 18, "#FFFFFF")}</button></div>
<div style="padding: 124px 24px 0">
<div style="display: flex; align-items: center; gap: 8px; font-size: 13px; color: #BEB7DE"><span class="badge m" style="background: rgba(255,255,255,.1); color: #DAD5FF"><i style="background: #6D63E8">N</i>Nightly</span>2:00 to 2:11am, added 1 to-do</div>
<h1 class="serif" style="margin: 14px 0 8px; font-size: 34px; line-height: 40px; font-weight: 400; font-style: italic; color: #FFFFFF">Sunday night</h1>
<p class="serif" style="margin: 0 0 20px; font-size: 18px; line-height: 27px; color: #CFC9E3">A quiet weekend, a busy Monday ahead. Two threads.</p>
<section style="padding: 16px; border-radius: 22px; background: #2A2148; border: 1px solid #4A3F80">
<div style="font-size: 15px; font-weight: 700; color: #DAD5FF">Needs you</div>
<p style="margin: 6px 0 12px; font-size: 16px; line-height: 22px; color: #F3F1FA">The Ghost staff token Quill uses expires Friday. Rotating it takes about five minutes.</p>
<div style="display: flex; align-items: center; gap: 6px; font-size: 14px; color: #DAD5FF">{ic("checkmark", 14, "#DAD5FF", 2)}On your Today list</div>
</section>
<div class="serif" style="margin-top: 22px; font-size: 18px; line-height: 28px; color: #DDD8EE">
<h2 class="sys" style="margin: 0 0 4px; font-size: 16px; font-weight: 600; color: #FFFFFF">Your Monday is front-loaded</h2>
<p style="margin: 0 0 18px">Roadmap at 10:30, offsite at 1. Muse suggested an agenda; it’s waiting in “From agents”.</p>
<h2 class="sys" style="margin: 0 0 4px; font-size: 16px; font-weight: 600; color: #FFFFFF">Still following</h2>
<p style="margin: 0">The outbox retry cap, and whether IT allows your sync server.</p>
</div></div>'''
    write('J1-mobile.dc.html', phone('Step 1, iPhone: reading the journal', inner, bg='#17151F', color='#ECE9F6'))

def j1_lists():
    def li(label, icon, color, n='', fill='none'):
        nn = f'<span class="muted" style="margin-left: auto; font-size: 17px">{n}</span>' if n else ''
        i = ic(icon, 22, color, 1.6, fill=fill)
        return f'<a href="#" style="display: flex; align-items: center; gap: 14px; height: 44px; color: #1D1D1F; font-size: 17px; border-bottom: .5px solid #E5E2DC">{i}{label}{nn}</a>'
    def lp(label):
        return f'<a href="#" style="display: flex; align-items: center; gap: 14px; height: 44px; padding-left: 36px; color: #3F3B36; font-size: 17px">{ic("proj", 16, "#007AFF", 2)}{label}</a>'
    inner = f'''<div style="padding: 60px 20px 0">
<div>
{li("Inbox", "inbox", "#007AFF")}
{li("Today", "star", "#E8A317", "5", fill="#E8A317")}
{li("Upcoming", "cal", "#E5352B")}
{li("Anytime", "box", "#1E9E8E")}
{li("Someday", "arch", "#A07A2C")}
{li("Logbook", "log", "#2E9E4B")}
</div>
{group_head("Notes")}
{li("All Notes", "note", "#C98F12", "217")}
{li("Handwritten", "pen", "#6E6A64")}
{li("Agent Journal", "moon", "#4B47C9", "New")}
{group_head("Areas")}
<a href="#" style="display: flex; align-items: center; gap: 14px; height: 44px; color: #1D1D1F; font-size: 17px; font-weight: 600">{ic("area", 22, "#6E6A64", 1.6)}Work</a>
{lp("Q1 Roadmap")}{lp("Quill 2.0")}
<a href="#" style="display: flex; align-items: center; gap: 14px; height: 44px; color: #1D1D1F; font-size: 17px; font-weight: 600">{ic("home", 22, "#6E6A64", 1.6)}Personal</a>
{lp("Blog")}
</div>
{pbottom()}'''
    write('J1-lists.dc.html', phone('Step 1, iPhone: Lists', inner))

def j1_today():
    rows = (row('Rotate the Ghost staff token', [], 'night', needs=True, due='Fri', big=True)
            + row('Roadmap review with Priya', [('clock', '10:30am')], big=True)
            + row('Finish “Why I left Notion”', [('proj', 'Blog')], big=True)
            + f'<h2 style="margin: 12px 0 0; font-size: 15px; font-weight: 600; display: flex; align-items: center; gap: 6px">{ic("moon", 13, fill="#4B47C9")}This Evening</h2>'
            + row('Clean up offsite notes', [], big=True) + row('Call Mom about the holidays', [], big=True))
    tr = tray(['muse', 'cc'], '2 from agents', tray_row('Prep the offsite agenda', 'muse', [], big=True) + tray_row('Merge PR #412 once CI passes', 'cc', [], big=True), big=True)
    inner = f'''<div style="position: absolute; top: 58px; left: 16px; right: 16px; display: flex; z-index: 2">{pback("Lists")}</div>
<div style="padding: 116px 20px 0">
{ptitle("Today")}
<div style="margin-top: 6px">{rows}</div>
<div style="margin-top: 14px">{tr}</div>
</div>
{pbottom()}'''
    write('J1-today.dc.html', phone('Step 1, iPhone: Today with agent suggestions', inner))

# =====================================================================
# Step 2 — Capture
# =====================================================================
def j2_desktop():
    code = ['<span style="color: #FC6A5D">struct</span> OutboxRetry {', '    <span style="color: #FC6A5D">let</span> attempt: <span style="color: #D0A8FF">Int</span>',
            '    <span style="color: #FC6A5D">static let</span> cap = <span style="color: #D9C97C">6</span>', '',
            '    <span style="color: #FC6A5D">var</span> delay: <span style="color: #D0A8FF">Duration</span> {', '        .seconds(pow(<span style="color: #D9C97C">2</span>, <span style="color: #D0A8FF">Double</span>(attempt)))',
            '    }', '}', '', '<span style="color: #FC6A5D">extension</span> <span style="color: #D0A8FF">Outbox</span> {', '    <span style="color: #FC6A5D">func</span> send(_ post: <span style="color: #D0A8FF">Post</span>) <span style="color: #FC6A5D">async throws</span> {',
            '        <span style="color: #FC6A5D">for</span> attempt <span style="color: #FC6A5D">in</span> <span style="color: #D9C97C">0</span>..&lt;OutboxRetry.cap {', '            <span style="color: #FC6A5D">do</span> { <span style="color: #FC6A5D">return try await</span> client.publish(post) }',
            '            <span style="color: #FC6A5D">catch</span> { <span style="color: #FC6A5D">try await</span> Task.sleep(for: OutboxRetry(attempt: attempt).delay) }', '        }', '        <span style="color: #FC6A5D">throw</span> OutboxError.gaveUp', '    }', '}']
    lines = ''.join(f'<div><span style="display: inline-block; width: 34px; color: #5C616B; text-align: right; margin-right: 18px">{k+40}</span>{l or "&nbsp;"}</div>' for k, l in enumerate(code))
    inner = f'''<div aria-hidden="true" class="window" style="position: absolute; left: 70px; top: 52px; width: 1140px; height: 716px; background: #1F2024; -webkit-backdrop-filter: none; backdrop-filter: none">
<div class="lights" style="position: absolute; left: 20px; top: 20px; z-index: 2"><span></span><span></span><span></span></div>
<div style="position: absolute; left: 0; top: 0; bottom: 0; width: 240px; background: #26272C; padding: 56px 16px; box-sizing: border-box; font-size: 12px; line-height: 24px; color: #A4A9B3"><div style="color: #E6E7EA; font-weight: 600">Quill</div><div>  Outbox</div><div style="background: #3A3D46; border-radius: 5px; padding-left: 6px; color: #FFFFFF">    OutboxRetry.swift</div><div>    Outbox.swift</div><div>  GhostKit</div><div>  Views</div></div>
<div class="mono" style="position: absolute; left: 240px; top: 52px; right: 0; padding: 0 24px; font-size: 13px; line-height: 23px; color: #DADDE3; white-space: pre">{lines}</div>
</div>
<div role="dialog" aria-label="Quick Entry" class="glass" style="position: absolute; left: 330px; top: 230px; width: 620px; border-radius: 26px; padding: 18px 20px 14px; box-sizing: border-box; background: linear-gradient(180deg, rgba(250,249,246,.88), rgba(250,249,246,.80))">
<div style="display: flex; align-items: center; gap: 12px"><span class="check" style="width: 20px; height: 20px; border-radius: 6px" aria-hidden="true"></span>
<div style="font-size: 20px; line-height: 28px">Add jitter to outbox retries <span style="background: rgba(0,0,0,.07); border-radius: 5px; padding: 0 4px">#quill</span><span style="display: inline-block; width: 2px; height: 22px; background: #007AFF; vertical-align: -4px; margin-left: 2px"></span></div></div>
<div style="margin: 8px 0 0 32px; font-size: 14px; line-height: 20px; color: #3F3B36">Every client retries on the same schedule, so they all hit the server at once.</div>
<div style="display: flex; flex-wrap: wrap; gap: 6px; margin: 14px 0 0 32px; font-size: 12px">
<span style="display: inline-flex; align-items: center; gap: 5px; height: 26px; padding: 0 10px; border-radius: 13px; background: rgba(0,0,0,.07)">{ic("proj", 12, "#007AFF", 2)}Quill 2.0</span>
<span style="display: inline-flex; align-items: center; gap: 5px; height: 26px; padding: 0 10px; border-radius: 13px; background: rgba(0,0,0,.07)">{ic("box", 12, "#1E9E8E", 1.6)}Anytime</span>
<span style="display: inline-flex; align-items: center; height: 26px; padding: 0 10px; border-radius: 13px; border: 1px dashed rgba(0,0,0,.25); color: #3F3B36">Deadline</span>
</div>
<div style="display: flex; align-items: center; gap: 14px; margin-top: 16px; padding-top: 10px; border-top: .5px solid rgba(0,0,0,.12); font-size: 11px; color: #3F3B36">
<span style="display: inline-flex; gap: 2px; padding: 2px; border-radius: 8px; background: rgba(0,0,0,.07)"><span style="padding: 2px 8px; border-radius: 6px; background: #FFFFFF; color: #1D1D1F; font-weight: 600">To-Do</span><span style="padding: 2px 8px">Note</span></span>
<span style="margin-left: auto">↩ Save</span><span>⌘↩ Save and Open</span><span>esc Cancel</span>
</div></div>'''
    menus = ['File', 'Edit', 'View', 'Find', 'Navigate', 'Editor', 'Product', 'Window', 'Help']
    write('J2-desktop.dc.html', mac('Step 2, Mac: Quick Entry over Xcode', 'Mon Dec 21  9:05 AM', inner, app='Xcode', menus=menus))

def j2_mobile():
    rows = row('Rotate the Ghost staff token', [], 'night', needs=True, due='Fri', big=True) + row('Roadmap review with Priya', [('clock', '10:30am')], big=True)
    keys = ''
    for r, pad in [('QWERTYUIOP', 0), ('ASDFGHJKL', 18)]:
        keys += f'<div style="display: flex; justify-content: center; gap: 6px; padding: 0 {pad}px">' + ''.join(f'<span style="flex: 1; height: 44px; border-radius: 8px; background: #FFFFFF; box-shadow: 0 1px 0 rgba(0,0,0,.28); display: flex; align-items: center; justify-content: center; font-size: 22px">{k}</span>' for k in r) + '</div>'
    k3 = ''.join(f'<span style="flex: 1; height: 44px; border-radius: 8px; background: #FFFFFF; box-shadow: 0 1px 0 rgba(0,0,0,.28); display: flex; align-items: center; justify-content: center; font-size: 22px">{k}</span>' for k in 'ZXCVBNM')
    keys += f'<div style="display: flex; gap: 6px"><span style="width: 44px; height: 44px; border-radius: 8px; background: #ADB1BA; display: flex; align-items: center; justify-content: center; font-size: 18px">⇧</span><span style="width: 8px"></span>{k3}<span style="width: 8px"></span><span style="width: 44px; height: 44px; border-radius: 8px; background: #ADB1BA; display: flex; align-items: center; justify-content: center; font-size: 18px">⌫</span></div>'
    keys += '<div style="display: flex; gap: 6px"><span style="width: 92px; height: 44px; border-radius: 8px; background: #ADB1BA; display: flex; align-items: center; justify-content: center; font-size: 16px">123</span><span style="flex: 1; height: 44px; border-radius: 8px; background: #FFFFFF; box-shadow: 0 1px 0 rgba(0,0,0,.28); display: flex; align-items: center; justify-content: center; font-size: 16px">space</span><span style="width: 92px; height: 44px; border-radius: 8px; background: #007AFF; color: #FFFFFF; display: flex; align-items: center; justify-content: center; font-size: 16px">return</span></div>'
    acc = ''.join(f'<button class="round" aria-label="{l}" style="background: transparent">{ic(i, 20, "#1D1D1F", 1.5)}</button>' for i, l in [('cal', 'When'), ('area', 'Area or project'), ('flag', 'Deadline'), ('note', 'Add notes')])
    inner = f'''<div style="position: absolute; top: 58px; left: 16px; right: 16px; display: flex; align-items: center; z-index: 2">{pback("Lists")}
<span style="margin-left: auto; display: inline-flex; align-items: center; gap: 6px; height: 32px; padding: 0 12px; border-radius: 16px; background: #F2F1EE; font-size: 13px; color: #3F3B36">Offline, will sync later</span></div>
<div style="padding: 116px 20px 0">{ptitle("Today")}<div style="margin-top: 6px">{rows}</div>
<div style="margin-top: 12px; padding: 14px; border-radius: 18px; background: #FFFFFF; box-shadow: 0 0 0 .5px rgba(0,0,0,.1), 0 8px 24px rgba(0,0,0,.1)">
<div style="display: flex; gap: 12px"><span class="check big" style="margin-top: 2px" aria-hidden="true"></span><div style="font-size: 17px; line-height: 24px">Ask Priya if IT allows a personal sync server <span style="background: rgba(0,122,255,.14); color: #0060D0; border-radius: 5px; padding: 0 4px">wed</span><span style="display: inline-block; width: 2px; height: 19px; background: #007AFF; vertical-align: -3px; margin-left: 2px"></span></div></div>
<div class="muted" style="margin: 8px 0 0 34px; font-size: 14px">Goes to Upcoming, Wednesday</div>
</div></div>
<div style="position: absolute; left: 0; right: 0; bottom: 0">
<div class="glass" style="margin: 0 8px 8px; height: 52px; border-radius: 26px; display: flex; align-items: center; justify-content: space-around">{acc}</div>
<div aria-hidden="true" style="height: 262px; background: #D2D5DB; padding: 8px 4px 0; box-sizing: border-box; display: flex; flex-direction: column; gap: 11px; color: #1D1D1F">{keys}</div></div>'''
    write('J2-mobile.dc.html', phone('Step 2, iPhone: capture offline', inner))

# =====================================================================
# Step 3 — Agents at work
# =====================================================================
def j3_desktop():
    term = '''<section aria-label="Terminal" class="window" style="position: absolute; left: 30px; top: 52px; width: 520px; height: 720px; background: #16171B; -webkit-backdrop-filter: none; backdrop-filter: none">
<div style="display: flex; align-items: center; padding: 16px 18px"><div class="lights" aria-hidden="true"><span></span><span></span><span></span></div><span style="margin: 0 auto; font-size: 13px; font-weight: 600; color: #A1A1AA; padding-right: 52px">quill — claude</span></div>
<div class="mono" style="padding: 6px 20px; font-size: 12.5px; line-height: 21px; color: #D4D4D8">
<div style="color: #A1A1AA">› fix the flaky outbox test, merge #412, tell me what’s left</div>
<div style="margin-top: 12px">Fixed <span style="color: #FDE68A">OutboxUITests.testRetry</span>: it waited on a</div><div>fixed sleep. Now it waits for the row’s state.</div>
<div style="margin-top: 8px; color: #86EFAC">✓ 41 tests passed · ✓ merged #412</div>
<div style="margin-top: 12px">One decision is yours: the retry cap is 6, so a</div><div>post can wait about 2 hours silently.</div>
<div style="margin-top: 14px; color: #FDBA74">● ledger · todo_complete</div><div style="color: #A1A1AA; padding-left: 14px">“Merge PR #412 once CI passes” (made by me)</div>
<div style="margin-top: 10px; color: #FDBA74">● ledger · note_create</div><div style="color: #A1A1AA; padding-left: 14px">“Outbox retry: options”</div>
<div style="margin-top: 10px; color: #FDBA74">● ledger · todo_create</div><div style="color: #A1A1AA; padding-left: 14px">title: “Decide the outbox retry cap”</div><div style="color: #A1A1AA; padding-left: 14px">needs_you: true · note: “Outbox retry: options”</div><div style="color: #A1A1AA; padding-left: 14px">source: session 4ab1 · quill@e19c2</div>
<div style="margin-top: 14px">Done. The decision is on your Today list,</div><div>with the options attached.</div>
<div style="margin-top: 12px; color: #A1A1AA">›<span style="display: inline-block; width: 8px; height: 15px; background: #D4D4D8; vertical-align: -2px; margin-left: 6px"></span></div>
</div></section>'''
    note_chip = (f'<a href="#" style="margin-top: 6px; display: inline-flex; align-items: center; gap: 8px; padding: 6px 10px; border-radius: 9px; background: #F4F2EE; color: #1D1D1F">{ic("note", 13, "#C98F12")}'
                 f'<span class="serif" style="font-size: 13px; font-weight: 600">Outbox retry: options</span><span class="muted" style="font-size: 11px">Keep 6 and warn on the 3rd, or drop to 4</span></a>')
    rows = (row('Rotate the Ghost staff token', [('proj', 'Blog'), 'Shown because it needs you'], 'night', needs=True, due='Fri')
            + row('Decide the outbox retry cap', [('proj', 'Quill 2.0'), '<a href="#">Session 4ab1</a>'], 'cc', needs=True, extra=note_chip)
            + row('Roadmap review with Priya', [('clock', '10:30am'), ('proj', 'Q1 Roadmap')])
            + row('Merge PR #412 once CI passes', [('proj', 'Quill 2.0')], 'cc', done=True, verb='Completed by '))
    tr = tray(['muse'], '1 from agents', tray_row('Prep the offsite agenda before 1pm', 'muse', [('clock', '6:55am')]), single=True)
    lights = f'<div class="lights" style="padding: 0 6px" aria-hidden="true"><span></span><span></span><span></span></div><div class="glass capsule"><button class="tbtn" aria-label="Show sidebar">{ic("sidebar")}</button></div><div class="glass capsule" style="padding: 0 10px; font-size: 13px; gap: 6px">{ic("area", 14, "#3F3B36")}Work only ▾</div>'
    app = f'''<section aria-label="Ledger" class="window" style="position: absolute; left: 570px; top: 52px; width: 680px; height: 720px">
<div class="pane" style="left: 0; padding: 72px 36px 0; box-sizing: border-box">
{h1("Today")}
<div style="margin-top: 10px">{rows}</div>
<h2 style="margin: 8px 8px 0; font-size: 13px; font-weight: 600; display: flex; align-items: center; gap: 6px">{ic("moon", 12, fill="#4B47C9")}This Evening</h2>
{row("Clean up offsite notes", [("area", "Work")])}
<div class="muted" style="padding: 4px 8px 0 36px; font-size: 12px">2 Personal to-dos hidden</div>
<div style="margin-top: 12px">{tr}</div>
</div>
{toolbar(14, search="icon", extra_left=lights)}
</section>'''
    write('J3-desktop.dc.html', mac('Step 3, Mac: agents at work', 'Mon Dec 21  10:04 AM', term + app, app='Terminal', menus=['Shell', 'Edit', 'View', 'Window', 'Help']))

def j3_mobile():
    w = 'width: 158px; height: 68px; border-radius: 22px; padding: 10px 14px; box-sizing: border-box; color: #FFFFFF; background: rgba(255,255,255,.18); -webkit-backdrop-filter: blur(20px) saturate(180%); backdrop-filter: blur(20px) saturate(180%); border: .5px solid rgba(255,255,255,.45); box-shadow: inset 0 1px 1px rgba(255,255,255,.5)'
    inner = f'''<div aria-hidden="true" style="position: absolute; inset: 0; background: rgba(40,30,20,.22)"></div>
<div style="position: relative; text-align: center; padding-top: 78px; text-shadow: 0 1px 8px rgba(0,0,0,.25)"><div style="font-size: 20px; font-weight: 600">Monday, December 21</div><div style="font-size: 96px; line-height: 100px; font-weight: 700; letter-spacing: -.02em">10:04</div></div>
<div style="position: relative; display: flex; justify-content: center; gap: 10px; margin-top: 10px">
<div style="{w}"><div style="display: flex; align-items: center; gap: 6px; font-size: 12px; font-weight: 600">{ic("star", 12, fill="#FFFFFF")}Today</div><div style="font-size: 22px; font-weight: 700; margin-top: 2px">6 <span style="font-size: 13px; font-weight: 600">to do</span></div></div>
<div style="{w}"><div style="font-size: 12px; font-weight: 600">Needs you</div><div style="font-size: 22px; font-weight: 700; margin-top: 2px">2 <span style="font-size: 13px; font-weight: 600">items</span></div></div>
</div>
<div class="glass" style="position: absolute; left: 10px; right: 10px; bottom: 150px; border-radius: 24px; padding: 12px 14px; color: #1D1D1F; background: linear-gradient(180deg, rgba(255,255,255,.78), rgba(255,255,255,.66)); display: flex; gap: 12px">
<span style="flex: none; width: 38px; height: 38px; border-radius: 10px; background: #FBFAF8; box-shadow: 0 0 0 .5px rgba(0,0,0,.15); display: flex; align-items: center; justify-content: center" aria-hidden="true">{EXTRA.format(c="#1D1D1F").replace('width="16" height="16"', 'width="22" height="22"')}</span>
<div style="flex: 1; min-width: 0"><div style="display: flex; font-size: 15px"><b>Claude Code needs you</b><span style="margin-left: auto; font-size: 13px; color: #3F3B36">now</span></div>
<div style="font-size: 15px; line-height: 20px; margin-top: 1px">Decide the outbox retry cap. The options are attached.</div></div></div>
<div style="position: absolute; left: 0; right: 0; bottom: 40px; display: flex; justify-content: space-between; padding: 0 46px">
<span class="glass" style="width: 50px; height: 50px; border-radius: 25px; display: flex; align-items: center; justify-content: center; background: rgba(255,255,255,.22)" role="img" aria-label="Flashlight"><svg width="20" height="20" viewBox="0 0 16 16" fill="none" stroke="#FFFFFF" stroke-width="1.5" aria-hidden="true"><path d="M5 1.5h6v3l-1.5 3v7h-3v-7L5 4.5z"/></svg></span>
<span class="glass" style="width: 50px; height: 50px; border-radius: 25px; display: flex; align-items: center; justify-content: center; background: rgba(255,255,255,.22)" role="img" aria-label="Camera"><svg width="20" height="20" viewBox="0 0 16 16" fill="none" stroke="#FFFFFF" stroke-width="1.5" aria-hidden="true"><path d="M1.5 5h3l1.5-2h4l1.5 2h3v8h-13z"/><circle cx="8" cy="9" r="2.5"/></svg></span></div>'''
    write('J3-mobile.dc.html', phone('Step 3, iPhone: Lock Screen', inner, bg='', cls='sys wallpaper', color='#FFFFFF'))

# =====================================================================
# Step 4 — An agent gets it wrong
# =====================================================================
def j4_desktop():
    scout_group = (f'<div class="trow" style="flex-wrap: wrap"><span class="check sugg" style="border-color: #B4236B" aria-hidden="true"></span>'
                   f'<div style="flex: 1; min-width: 0"><div style="font-size: 14px">5 reading to-dos</div><div class="meta">{badge("scout")}<span>From your reading list note</span><a href="#">Session 7c21</a></div></div>'
                   f'<button class="ibtn" aria-label="Not now: 5 reading to-dos">{ic("x", 14, "#5F5B55", 1.6)}</button><button class="btn">Show 5</button></div>')
    tr = tray(['scout', 'muse'], '6 from agents', tray_row('Prep the offsite agenda before 1pm', 'muse', [('clock', '6:55am')]) + scout_group)
    rows = (row('Decide the outbox retry cap', [('proj', 'Quill 2.0')], 'cc', needs=True)
            + row('Roadmap review with Priya', [('clock', '10:30am'), ('proj', 'Q1 Roadmap')], done=True)
            + row('Finish “Why I left Notion”', [('proj', 'Blog')]))
    pane = f'''<div class="pane" style="left: 244px; padding: 14px 40px 20px 44px; box-sizing: border-box; overflow: hidden">
<div class="edge" style="height: 96px; background: linear-gradient(180deg, rgba(252,251,249,1) 55%, rgba(252,251,249,0))"></div>
<div style="max-width: 520px">
{row("Rotate the Ghost staff token", [("proj", "Blog")], "night", needs=True, due="Fri")}
{rows}
<h2 style="margin: 10px 8px 2px; font-size: 13px; font-weight: 600; display: flex; align-items: center; gap: 6px">{ic("moon", 12, fill="#4B47C9")}This Evening</h2>
{row("Clean up offsite notes", [("area", "Work")])}
{row("Call Mom about the holidays", [("home", "Personal")])}
<div style="margin-top: 12px">{tr}</div>
</div></div>'''
    pop = f'''<div role="dialog" aria-label="Agent activity" class="glass" style="position: absolute; right: 187px; top: 62px; width: 400px; border-radius: 22px; padding: 14px; box-sizing: border-box; background: linear-gradient(180deg, rgba(255,255,255,.92), rgba(255,255,255,.86)); z-index: 4">
<span aria-hidden="true" style="position: absolute; top: -7px; right: 33px; width: 14px; height: 14px; transform: rotate(45deg); background: rgba(255,255,255,.95); border-left: .5px solid rgba(0,0,0,.1); border-top: .5px solid rgba(0,0,0,.1)"></span>
<div style="display: flex; align-items: center; font-size: 13px"><b>Activity</b><span class="muted" style="margin-left: auto; font-size: 11px">Today</span></div>
<div style="margin-top: 10px; padding: 12px; border-radius: 14px; background: #FFF5E1; box-shadow: 0 0 0 .5px rgba(160,110,0,.3)">
<div style="display: flex; align-items: center; gap: 8px">{badge("scout")}<span style="font-size: 12px; font-weight: 600; color: #8A5300">Hit its daily limit</span><span class="muted" style="margin-left: auto; font-size: 11px">11:38</span></div>
<div style="font-size: 13px; line-height: 19px; margin-top: 6px">Tried to suggest 14 to-dos from your reading list note. 5 are waiting in “From agents”. The other 9 were blocked by its limit of 5 a day.</div>
<div style="display: flex; flex-wrap: wrap; gap: 6px; margin-top: 10px"><button class="btn btn-blue">Undo Session</button><button class="btn">Pause Scout</button><button class="btn btn-text">See Every Change</button></div>
</div>
<div style="display: flex; align-items: center; gap: 8px; padding: 10px 4px 6px; font-size: 12px; border-bottom: .5px solid rgba(0,0,0,.08)">{badge("cc")}<span>3 changes</span><span class="muted" style="margin-left: auto">10:04</span></div>
<div style="display: flex; align-items: center; gap: 8px; padding: 10px 4px 2px; font-size: 12px">{badge("night")}<span>Journal and 1 to-do</span><span class="muted" style="margin-left: auto">2:11</span></div>
</div>'''
    write('J4-desktop.dc.html', mac('Step 4, Mac: undo an agent session', 'Mon Dec 21  11:41 AM', window(pane + sidebar('Today', '219') + toolbar(title='Today', activity_on=True) + pop), extra_on=False))

def j4_mobile():
    inner = f'''<div style="position: absolute; top: 58px; left: 16px; right: 16px; display: flex; z-index: 2">{pback("Agents")}</div>
<div style="padding: 116px 16px 0">
<div style="display: flex; align-items: center; gap: 12px; padding: 0 4px"><span style="width: 52px; height: 52px; border-radius: 26px; background: #B4236B; color: #FFFFFF; font-size: 22px; font-weight: 700; display: flex; align-items: center; justify-content: center" aria-hidden="true">S</span>
<div><h1 style="margin: 0; font-size: 28px; font-weight: 700">Scout</h1><div class="muted" style="font-size: 15px">Your agent, connected over REST</div></div></div>
<div style="margin-top: 16px; padding: 14px 16px; border-radius: 22px; background: #FFF5E1">
<div style="font-size: 15px; font-weight: 600; color: #8A5300">Paused by you at 11:42</div>
<div style="font-size: 15px; line-height: 21px; margin-top: 4px">Scout can still read, but it can’t suggest or change anything until you resume it.</div>
<button style="margin-top: 12px; height: 44px; padding: 0 20px; border-radius: 22px; border: 0; background: #007AFF; color: #FFFFFF; font-size: 16px; font-weight: 600">Resume</button></div>
{group_head("Today")}
<div style="background: #FFFFFF; border-radius: 22px; padding: 2px 16px; font-size: 16px">
<div style="padding: 12px 0; border-bottom: .5px solid #E5E2DC"><div style="display: flex"><span>Reading list to-dos</span><span class="muted" style="margin-left: auto; font-size: 15px">11:38</span></div><div class="muted" style="font-size: 14px; line-height: 19px; margin-top: 2px">Tried 14. You undid 5; its limit blocked 9.</div></div>
<div style="padding: 12px 0"><div style="display: flex"><span>Wrote a note</span><span class="muted" style="margin-left: auto; font-size: 15px">7:02</span></div><div class="muted" style="font-size: 14px; line-height: 19px; margin-top: 2px">“Local-first sync reading list”</div></div>
</div>
{group_head("Limits")}
<div style="background: #FFFFFF; border-radius: 22px; padding: 2px 16px; font-size: 16px">
<div style="display: flex; align-items: center; padding: 10px 0; border-bottom: .5px solid #E5E2DC"><span>Suggestions a day</span><span style="margin-left: auto; display: inline-flex; align-items: center; gap: 10px"><b>5</b><span style="display: inline-flex; border-radius: 9px; background: #F2F1EE"><button aria-label="Fewer" style="width: 44px; height: 32px; border: 0; background: none; font-size: 18px">−</button><button aria-label="More" style="width: 44px; height: 32px; border: 0; background: none; font-size: 18px">+</button></span></span></div>
<div style="display: flex; align-items: center; padding: 12px 0"><span>Can flag “Needs you”</span><span class="muted" style="margin-left: auto">Off</span></div>
</div></div>'''
    write('J4-mobile.dc.html', phone('Step 4, iPhone: Scout paused', inner, bg='#F2F1EE'))

# =====================================================================
# Step 5 — reMarkable + search
# =====================================================================
PAGE_SVG = '''<g fill="none" stroke="#2B2A27" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round">
<path d="M34 52c8-6 14 4 20-2s10 2 16-2 10 4 18 0 12 2 20-1M120 50c6-4 12 3 18 0s8 2 14-1"/>
<path d="M34 100c4-2 8 2 12 0M60 98c6-3 12 3 18 0s10 2 16-1 8 3 14 0 10 2 18-1M160 98c6-2 10 2 16 0"/>
<path d="M34 134c4-2 8 2 12 0M60 132c8-3 14 3 22 0s10 2 18-1 12 3 20 0"/>
<rect x="40" y="190" width="96" height="56" rx="8"/><rect x="164" y="190" width="96" height="56" rx="8"/><rect x="288" y="190" width="96" height="56" rx="8"/>
<path d="M136 218h26M260 218h26"/>
<rect x="36" y="320" width="14" height="14" rx="2"/><path d="M62 328c6-3 12 3 18 0s10 2 16-1 8 3 14 0 10 2 18-1 12 3 16 0"/>
<rect x="36" y="356" width="14" height="14" rx="2"/><path d="M62 364c6-3 12 3 18 0s10 2 16-1 8 3 14 0"/></g>'''

def j5_desktop():
    scopes = ''.join(f'<span style="padding: 4px 10px; border-radius: 12px; background: {"#1D1D1F" if k == 0 else "rgba(0,0,0,.06)"}; color: {"#FFFFFF" if k == 0 else "#1D1D1F"}">{l}</span>'
                     for k, l in enumerate(['All 4', 'To-Dos 1', 'Notes 1', 'Handwritten 1', 'Journal 1']))
    def res(title, kind, pre, hit, post, sel=False):
        bg = '#007AFF' if sel else 'transparent'
        fg = '#FFFFFF' if sel else '#1D1D1F'
        mk = 'background: rgba(255,255,255,.3); color: #FFFFFF' if sel else ''
        sub = 'rgba(255,255,255,.85)' if sel else '#5F5B55'
        return (f'<div style="padding: 10px 12px; border-radius: 10px; background: {bg}; color: {fg}"><div style="display: flex; gap: 6px; font-size: 13px; font-weight: 600">{title}<span style="margin-left: auto; font-size: 11px; font-weight: 400; color: {sub}; white-space: nowrap">{kind}</span></div>'
                f'<div style="font-size: 12px; line-height: 17px; margin-top: 3px; color: {sub}">{pre}<mark style="{mk}">{hit}</mark>{post}</div></div>')
    results = (res('Offsite — sync and agents', 'Handwritten', 'Personal ', 'sync server', ' OK if IT signs off', True)
               + res('Ask Priya if IT allows a personal sync server', 'To-do', 'Ask Priya if IT allows a personal ', 'sync server', '')
               + res('Why I left Notion', 'Note', '…so I’m running my own ', 'sync server', ' for it…')
               + res('Sunday night', 'Journal', '…whether IT allows your ', 'sync server', '.'))
    sugg1 = (f'<div style="display: flex; align-items: flex-start; gap: 8px"><span class="check" style="margin-top: 1px" aria-hidden="true"></span><div>Ask IT about personal sync servers'
             f'<div class="muted" style="font-size: 11px; display: inline-flex; align-items: center; gap: 4px">{ic("link", 11, "#5F5B55", 1.6)}Same as your to-do from 8:20</div></div></div>')
    sugg2 = (f'<div style="display: flex; align-items: center; gap: 8px"><span class="check sugg" style="border-color: #6E6A64" aria-hidden="true"></span><div style="flex: 1">Write the API spec for agents</div><button class="btn" style="height: 24px">Add</button></div>')
    search = (f'<div class="glass" style="width: 300px; height: 36px; border-radius: 18px; display: flex; align-items: center; gap: 8px; padding: 0 12px; box-sizing: border-box; font-size: 13px; box-shadow: 0 0 0 3.5px rgba(0,122,255,.45), inset 0 1px 1px rgba(255,255,255,.9)">'
              f'{ic("search", 14, "#1D1D1F", 1.6)}sync server<span style="display: inline-block; width: 1.5px; height: 16px; background: #007AFF"></span><span style="margin-left: auto">{ic("x", 12, "#5F5B55", 1.8)}</span></div>')
    pane = f'''<div class="pane" style="left: 244px">
<div style="position: absolute; left: 24px; top: 66px; display: flex; gap: 6px; font-size: 12px">{scopes}</div>
<section aria-label="Results" style="position: absolute; left: 12px; top: 104px; bottom: 0; width: 320px; padding: 0 12px 12px; box-sizing: border-box; border-right: .5px solid rgba(0,0,0,.1); display: flex; flex-direction: column; gap: 4px">{results}</section>
<section aria-label="Preview" style="position: absolute; left: 332px; right: 0; top: 104px; bottom: 0; padding: 0 32px 20px; box-sizing: border-box">
<div class="muted" style="font-size: 11px; display: flex; align-items: center; gap: 6px">{ic("pen", 11, "#5F5B55", 1.6)}reMarkable, page 2 of Offsite.pdf<span style="margin-left: 8px">Transcribed by Ledger</span></div>
<h1 class="serif" style="margin: 8px 0 14px; font-size: 26px; font-weight: 600">Offsite — sync and agents</h1>
<div style="display: flex; gap: 22px">
<svg viewBox="0 0 420 520" width="240" height="297" role="img" aria-label="Handwritten page with the match highlighted" style="flex: none; background: #F7F6F2; border-radius: 8px; box-shadow: 0 0 0 .5px rgba(0,0,0,.15)"><rect x="26" y="84" width="200" height="30" rx="6" fill="#FFE58A" opacity=".75"/>{PAGE_SVG}</svg>
<div style="flex: 1; min-width: 0">
<div class="serif" style="font-size: 16px; line-height: 25px; color: #2A2824"><div style="font-weight: 600; font-size: 18px">Sync has to work on the work laptop</div>
<ul style="margin: 4px 0 14px; padding-left: 20px"><li>Personal <mark>sync server</mark> OK if IT signs off</li><li>Agents get the same API everywhere</li></ul></div>
<div style="font-size: 12px; font-weight: 600; margin-bottom: 8px">To-dos on this page</div>
<div style="display: flex; flex-direction: column; gap: 10px; font-size: 13px">{sugg1}{sugg2}</div>
</div></div></section></div>'''
    write('J5-desktop.dc.html', mac('Step 5, Mac: search finds handwriting', 'Mon Dec 21  2:15 PM', window(pane + sidebar('', '220') + toolbar(search=search))))

def j5_mobile():
    inner = f'''<div style="position: absolute; top: 58px; left: 16px; right: 16px; display: flex; align-items: center; z-index: 2">{pback("Notes")}<button class="glass round" aria-label="More" style="margin-left: auto"><svg width="18" height="18" viewBox="0 0 16 16" fill="#1D1D1F" aria-hidden="true"><circle cx="3.5" cy="8" r="1.3"/><circle cx="8" cy="8" r="1.3"/><circle cx="12.5" cy="8" r="1.3"/></svg></button></div>
<div style="padding: 116px 20px 0">
<h1 class="serif" style="margin: 0; font-size: 28px; line-height: 33px; font-weight: 600">Offsite — sync and agents</h1>
<div class="muted" style="font-size: 13px; margin-top: 6px; display: flex; align-items: center; gap: 6px">{ic("pen", 12, "#5F5B55", 1.6)}reMarkable, 1:52pm<span style="margin-left: 6px">Transcribed by Ledger</span></div>
<svg viewBox="0 0 420 300" width="350" height="250" role="img" aria-label="Top of the handwritten page" style="display: block; margin-top: 14px; background: #F7F6F2; border-radius: 16px">{PAGE_SVG}</svg>
<div class="serif" style="margin-top: 16px; font-size: 18px; line-height: 27px; color: #2A2824"><div style="font-weight: 600; font-size: 20px; color: #1D1D1F">Sync has to work on the work laptop</div>
<ul style="margin: 4px 0 0; padding-left: 20px"><li>Personal sync server OK if IT signs off</li><li>Agents get the same API everywhere</li></ul></div>
<div style="margin-top: 14px; padding: 12px 14px; border-radius: 16px; background: #F2F1EE; font-size: 15px; line-height: 21px">2 to-dos on this page. 1 is the same as one you already have; <a href="#">add the other</a>.</div>
</div>
<div class="glass" style="position: absolute; left: 16px; right: 16px; bottom: 26px; height: 56px; border-radius: 28px; display: flex; align-items: center; padding: 0 6px; box-sizing: border-box">
<div style="display: flex; gap: 2px; padding: 3px; border-radius: 22px; background: rgba(0,0,0,.06); font-size: 15px"><span style="padding: 8px 16px; border-radius: 19px; background: #FFFFFF; font-weight: 600; box-shadow: 0 1px 3px rgba(0,0,0,.12)">Both</span><span style="padding: 8px 14px">Page</span><span style="padding: 8px 14px">Text</span></div>
<button class="round" aria-label="Share" style="margin-left: auto; background: transparent">{ic("share", 20)}</button></div>'''
    write('J5-mobile.dc.html', phone('Step 5, iPhone: handwritten note', inner))

# =====================================================================
# Step 6 — Review, then publish
# =====================================================================
def j6_desktop():
    left = f'<div class="lights" style="padding: 0 6px" aria-hidden="true"><span></span><span></span><span></span></div><div class="glass capsule"><button class="tbtn" aria-label="Show sidebar">{ic("sidebar")}</button></div>'
    fmt = (f'<div class="glass capsule"><button class="tbtn" aria-label="Text style" style="font-size: 14px; font-weight: 600">Aa</button><button class="tbtn" aria-label="Checklist">{ic("log")}</button>'
           f'<button class="tbtn" aria-label="Table"><svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="#1D1D1F" stroke-width="1.5" aria-hidden="true"><rect x="2" y="3" width="12" height="10" rx="1.5"/><path d="M2 6.5h12M2 10h12M6.5 3v10"/></svg></button></div>')
    tb = f'''<div style="position: absolute; top: 12px; left: 14px; right: 14px; height: 40px; display: flex; align-items: center; gap: 10px; z-index: 3">{left}{fmt}
<div style="margin-left: auto" class="glass capsule"><button class="tbtn" aria-label="History" style="background: rgba(0,122,255,.16)">{ic("clock", 16, "#0060D0")}</button></div>
<button class="glass" style="height: 36px; padding: 0 16px; border-radius: 18px; font-size: 13px; font-weight: 600; color: #0060D0">Publish…</button></div>'''
    pane = f'''<div class="pane" style="left: 0; right: 0">
<article style="position: absolute; left: 0; right: 330px; top: 0; bottom: 0; padding: 76px 0 0">
<div style="width: 600px; margin: 0 auto">
<div class="meta" style="font-size: 12px; margin: 0">{ic("proj", 11, "#007AFF", 2)}<span>Personal › Blog</span>{badge("cc", "Edited by ")}<span style="font-weight: 600; color: #8A3A0D">1 edit to review</span></div>
<h1 class="serif" style="margin: 10px 0 14px; font-size: 32px; line-height: 38px; font-weight: 600">Why I left Notion</h1>
<p class="serif" style="margin: 0 0 16px; font-size: 17px; line-height: 27px; color: #2A2824">Every tool I loved was an island. My todos lived in Things, my notes in Apple Notes, my posts in Quill. <span style="background: #FCEBDD; border-radius: 3px; box-shadow: 0 0 0 2px #F3C9A8">None of them came with me to my work laptop, and my agents couldn’t reach any of them.</span></p>
<table style="width: 600px; border-collapse: collapse; font-size: 13px; line-height: 19px; margin-bottom: 16px">
<thead><tr style="text-align: left" class="muted"><th style="padding: 6px 10px 6px 0; border-bottom: 1px solid #D6D1C6">App</th><th style="padding: 6px 10px; border-bottom: 1px solid #D6D1C6">Work Mac</th><th style="padding: 6px 0 6px 10px; border-bottom: 1px solid #D6D1C6">Agents</th></tr></thead>
<tbody><tr><td style="padding: 6px 10px 6px 0; border-bottom: .5px solid #E5E2DC">Things 3</td><td style="padding: 6px 10px; border-bottom: .5px solid #E5E2DC">No</td><td style="padding: 6px 0 6px 10px; border-bottom: .5px solid #E5E2DC">URL scheme only</td></tr>
<tr><td style="padding: 6px 10px 6px 0">Apple Notes</td><td style="padding: 6px 10px">No</td><td style="padding: 6px 0 6px 10px">AppleScript, this Mac only</td></tr></tbody></table>
<p class="serif" style="margin: 0; font-size: 17px; line-height: 27px; color: #2A2824">So I’m building one place for all three, with a front door my agents can use.</p>
</div></article></div>'''
    insp = f'''<aside class="glass-thick" aria-label="History" style="position: absolute; right: 8px; top: 60px; bottom: 8px; width: 318px; border-radius: 18px; padding: 16px; box-sizing: border-box; display: flex; flex-direction: column; gap: 12px; z-index: 2">
<div style="display: flex; align-items: center; font-size: 13px"><b>History</b><span class="muted" style="margin-left: auto; font-size: 12px">Today, 3:12pm</span></div>
<div style="padding: 14px; border-radius: 14px; background: #FFFFFF; box-shadow: 0 0 0 2px #F3C9A8">
<div style="display: flex; align-items: center; gap: 6px; font-size: 13px">{badge("cc")}rewrote a sentence</div>
<div class="serif" style="font-size: 15px; line-height: 23px; margin-top: 10px"><div><del>None of them came with me to my work laptop. Worse, my agents couldn’t touch any of it.</del></div><div style="margin-top: 6px"><ins>None of them came with me to my work laptop, and my agents couldn’t reach any of them.</ins></div></div>
<div style="display: flex; gap: 8px; margin-top: 14px"><button class="btn btn-blue">Keep</button><button class="btn">Undo</button></div></div>
<div style="padding: 14px; border-radius: 14px; background: rgba(255,255,255,.7)">
<div style="display: flex; align-items: center; gap: 6px; font-size: 13px">{badge("cc")}changed a table cell</div>
<div style="font-size: 14px; line-height: 21px; margin-top: 8px"><del>None</del> <ins>AppleScript, this Mac only</ins></div>
<div style="margin-top: 10px; display: flex; align-items: center; gap: 4px; color: #166534; font-weight: 600; font-size: 12px">{ic("checkmark", 12, "#166534", 2)}You kept this at 3:30pm</div></div>
<div class="muted" style="font-size: 12px; line-height: 17px; padding: 0 2px">Earlier: your 12 edits on personal-mbp, yesterday</div>
<div style="margin-top: auto; padding-top: 10px; border-top: .5px solid rgba(0,0,0,.1)"><button class="btn" style="width: 100%">Undo Claude Code’s Remaining Edits</button><div class="muted" style="font-size: 11px; text-align: center; margin-top: 6px">Edits you kept stay as they are</div></div>
</aside>'''
    write('J6-desktop.dc.html', mac('Step 6, Mac: review agent edits', 'Mon Dec 21  3:31 PM', window(pane + tb + insp)))

def j6_mobile():
    inner = f'''<div aria-hidden="true" style="padding: 116px 20px 0"><div class="serif" style="font-size: 30px; font-weight: 600">Why I left Notion</div>
<p class="serif" style="font-size: 18px; line-height: 27px; color: #2A2824">Every tool I loved was an island. My todos lived in Things, my notes in Apple Notes, my posts in Quill. None of them came with me to my work laptop, and my agents couldn’t reach any of them.</p></div>
<div aria-hidden="true" style="position: absolute; inset: 0; background: rgba(0,0,0,.2)"></div>
<div role="dialog" aria-label="Publish" class="glass" style="position: absolute; left: 8px; right: 8px; bottom: 8px; border-radius: 38px; padding: 8px 16px 22px; box-sizing: border-box; background: rgba(248,247,244,.93)">
{SHEET_GRAB}
<div style="display: flex; align-items: center"><button class="glass round" aria-label="Cancel">{ic("x", 16, "#1D1D1F", 1.8)}</button><span style="margin: 0 auto; font-size: 17px; font-weight: 600; padding-right: 44px">Publish</span></div>
{group_head("To")}
<div style="background: #FFFFFF; border-radius: 22px; padding: 2px 16px; font-size: 17px">
<div style="display: flex; align-items: center; gap: 12px; padding: 11px 0; border-bottom: .5px solid #E5E2DC"><span style="width: 30px; height: 30px; border-radius: 8px; background: #15171A; color: #FFFFFF; font-size: 14px; font-weight: 700; display: flex; align-items: center; justify-content: center" aria-hidden="true">G</span><div style="flex: 1"><div>[your Ghost site]</div><div class="muted" style="font-size: 14px">Public post</div></div>{ic("checkmark", 18, "#007AFF", 2, label="Selected")}</div>
<div style="display: flex; align-items: center; gap: 12px; padding: 11px 0"><span style="width: 30px; height: 30px; border-radius: 8px; background: #F59E0B; color: #1D1D1F; font-size: 14px; font-weight: 700; display: flex; align-items: center; justify-content: center" aria-hidden="true">M</span><div style="flex: 1"><div>Micro.blog</div><div class="muted" style="font-size: 14px">Link and first paragraph</div></div></div></div>
{group_head("Before you publish")}
<div style="background: #FFFFFF; border-radius: 22px; padding: 2px 16px; font-size: 16px">
<div style="display: flex; align-items: center; gap: 10px; padding: 12px 0; border-bottom: .5px solid #E5E2DC">{ic("checkmark", 18, "#166534", 2)}<span>Agent edits reviewed</span><span class="muted" style="margin-left: auto; font-size: 15px">2 of 2</span></div>
<div style="display: flex; align-items: center; gap: 10px; padding: 12px 0">{ic("checkmark", 18, "#166534", 2)}<span>The table converts cleanly</span></div></div>
<button style="margin-top: 18px; width: 100%; height: 52px; border-radius: 26px; border: 0; background: #007AFF; color: #FFFFFF; font-size: 17px; font-weight: 600">Publish Now</button>
<div class="muted" style="text-align: center; font-size: 13px; margin-top: 10px">If you’re offline, it waits in the Outbox and sends itself.</div>
</div>'''
    write('J6-mobile.dc.html', phone('Step 6, iPhone: publish', inner))

# =====================================================================
# Step 7 — Wrap up
# =====================================================================
def j7_desktop():
    def ev(t, done):
        chk = f'<span class="check{" done" if done else ""}" style="{"" if done else "background: transparent; border-color: rgba(255,255,255,.6)"}" aria-hidden="true">{TICK if done else ""}</span>'
        st = 'color: rgba(255,255,255,.6); text-decoration: line-through' if done else ''
        return f'<div style="display: flex; align-items: center; gap: 10px; padding: 6px 4px">{chk}<span style="{st}">{t}</span></div>'
    pop = f'''<div role="dialog" aria-label="Ledger" class="glass-dark" style="position: absolute; right: 150px; top: 36px; width: 360px; border-radius: 22px; padding: 14px; box-sizing: border-box; font-size: 13px">
<div style="display: flex; align-items: center; gap: 6px; font-weight: 600">{ic("moon", 13, fill="#B9B3F5")}This Evening</div>
<div style="margin-top: 6px">{ev("Clean up offsite notes", True)}{ev("Call Mom about the holidays", False)}</div>
<div style="margin-top: 10px; padding: 10px 12px; border-radius: 12px; background: rgba(255,255,255,.08); display: flex; gap: 18px">
<div><div style="font-size: 11px; color: #C9C4E6">Done by you</div><div style="font-size: 17px; font-weight: 700">5</div></div>
<div><div style="font-size: 11px; color: #C9C4E6">Done by agents</div><div style="font-size: 17px; font-weight: 700">1</div></div>
<div><div style="font-size: 11px; color: #C9C4E6">Published</div><div style="font-size: 17px; font-weight: 700">1 post</div></div></div>
<label for="nightnote" style="display: flex; align-items: center; gap: 6px; margin-top: 12px; font-weight: 600"><span class="badge" style="background: rgba(255,255,255,.12); color: #DAD5FF"><i style="background: #6D63E8">N</i>Nightly</span>A note for tonight</label>
<div id="nightnote" role="textbox" aria-multiline="true" style="margin-top: 6px; padding: 10px 12px; border-radius: 12px; background: rgba(0,0,0,.25); box-shadow: 0 0 0 3px rgba(10,132,255,.55); line-height: 19px">Think about capping agent suggestions per Area, not per agent. Then read Scout’s reading list note and tell me which 2 articles matter.<span style="display: inline-block; width: 1.5px; height: 15px; background: #0A84FF; vertical-align: -3px; margin-left: 1px"></span></div>
<div style="display: flex; align-items: center; margin-top: 8px; font-size: 11px; color: #C9C4E6"><span>Nightly runs at 2:00am and reads this first</span><button class="btn btn-blue" style="margin-left: auto; height: 26px; background: #0A84FF">Leave Note</button></div>
<div style="margin-top: 12px; padding-top: 8px; border-top: .5px solid rgba(255,255,255,.15); display: flex; flex-direction: column; gap: 2px">
<div style="display: flex; padding: 5px 4px">New To-Do<span style="margin-left: auto; color: #C9C4E6">⌃⌥Space</span></div>
<div style="display: flex; padding: 5px 4px">Open Ledger<span style="margin-left: auto; color: #C9C4E6">⌘O</span></div>
<div style="display: flex; padding: 5px 4px">Settings…<span style="margin-left: auto; color: #C9C4E6">⌘,</span></div></div></div>'''
    write('J7-desktop.dc.html', mac('Step 7, Mac: menu bar extra at night', 'Mon Dec 21  10:30 PM', pop, app='Finder', menus=['File', 'Edit', 'View', 'Go', 'Window', 'Help'], wall='wallpaper-night', dark=True, extra_on=True))

def j7_mobile():
    rows = (row('Rotate the Ghost staff token', [], 'night', done=True, big=True)
            + row('Decide the outbox retry cap', [], 'cc', done=True, big=True)
            + row('Roadmap review with Priya', [], done=True, big=True))
    pin = 'flex: 1; min-width: 0; padding: 12px; border-radius: 18px; background: #F2F1EE'
    inner = f'''<div style="position: absolute; top: 58px; left: 16px; right: 16px; display: flex; z-index: 2">{pback("Lists")}</div>
<div style="padding: 116px 20px 0">
{ptitle("Today")}
<div aria-label="Pinned notes" style="display: flex; gap: 10px; margin-top: 12px">
<div style="{pin}"><div class="serif" style="font-size: 16px; font-weight: 600; line-height: 20px">Why I left Notion</div><div style="font-size: 13px; margin-top: 6px; color: #166534; font-weight: 600">Published 8:41pm</div></div>
<div style="{pin}"><div class="serif" style="font-size: 16px; font-weight: 600; line-height: 20px">Outbox retry: options</div><div style="margin-top: 6px">{badge("cc", "", "m")}</div></div></div>
<div style="margin-top: 8px">{rows}</div>
<h2 style="margin: 16px 0 2px; font-size: 15px; font-weight: 600; display: flex; align-items: center; gap: 6px">{ic("moon", 13, fill="#4B47C9")}This Evening</h2>
{row("Clean up offsite notes", [], done=True, big=True)}
{row("Call Mom about the holidays", [], big=True)}
<a href="#" style="margin-top: 16px; display: flex; align-items: center; gap: 12px; padding: 14px 16px; border-radius: 22px; background: #EEEDF8; color: #1D1D1F">{ic("moon", 20, fill="#4B47C9")}
<div style="flex: 1"><div style="font-size: 16px; font-weight: 600">Leave Nightly a note</div><div class="muted" style="font-size: 14px">It runs at 2:00am and reads this first</div></div>{ic("chev", 14, "#5F5B55", 1.8)}</a>
</div>
{pbottom()}'''
    write('J7-mobile.dc.html', phone('Step 7, iPhone: evening Today', inner))

for f in [j0_desktop, j0_mobile, j1_desktop, j1_mobile, j1_lists, j1_today, j2_desktop, j2_mobile, j3_desktop, j3_mobile,
          j4_desktop, j4_mobile, j5_desktop, j5_mobile, j6_desktop, j6_mobile, j7_desktop, j7_mobile]:
    f()
print('built')
