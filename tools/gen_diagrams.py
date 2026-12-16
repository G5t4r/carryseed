# SPDX-License-Identifier: GPL-3.0-or-later
# Generates the diagrams under site/static/diagrams/ (used by README.md, the docs and the website).
# Run: python3 tools/gen_diagrams.py
import os, html
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'site', 'static', 'diagrams')
SANS = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Helvetica, Arial, sans-serif"
MONO = "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace"
C = dict(violet='#a78bfa', pink='#f472b6', orange='#fb923c', yellow='#facc15',
         green='#4ade80', teal='#2dd4bf', blue='#60a5fa', text='#f3f7f5', dim='#9db5ad')

def esc(s): return html.escape(s, quote=False)

def t(x, y, s, size=14, fill=C['text'], weight=400, anchor='start', mono=False, extra=''):
    fam = MONO if mono else SANS
    return (f'<text x="{x}" y="{y}" font-family="{fam}" font-size="{size}" font-weight="{weight}" '
            f'fill="{fill}" text-anchor="{anchor}"{extra}>{esc(s)}</text>')

def box(x, y, w, h, color, r=16, alpha='1f', sw=1.5, dash=None):
    d = f' stroke-dasharray="{dash}"' if dash else ''
    return (f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{color}{alpha}" '
            f'stroke="{color}" stroke-opacity=".85" stroke-width="{sw}"{d}/>')

def pill(x, y, label, color, size=13, h=32, mono=False, dash=None, cw=None):
    w = cw or int(len(label) * size * (0.62 if mono else 0.56) + 26)
    out = box(x, y, w, h, color, r=h / 2, alpha='26', sw=1.2, dash=dash)
    out += t(x + w / 2, y + h / 2 + size * 0.36, label, size, C['text'], 500, 'middle', mono)
    return out, w

def arrow(x1, y1, x2, y2, color, width=2.5):
    return (f'<line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" stroke="{color}" stroke-width="{width}" '
            f'stroke-linecap="round" marker-end="url(#a-{color[1:]})"/>')

def markers():
    out = ''
    for c in C.values():
        out += (f'<marker id="a-{c[1:]}" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" '
                f'markerHeight="7" orient="auto-start-reverse"><path d="M0 0L10 5L0 10z" fill="{c}"/></marker>')
    return out

def svg(w, h, title, desc, body):
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" role="img" aria-labelledby="title desc">
<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<title id="title">{esc(title)}</title>
<desc id="desc">{esc(desc)}</desc>
<defs>
<linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#0d1f1c"/><stop offset=".55" stop-color="#111a2b"/><stop offset="1" stop-color="#1c1430"/></linearGradient>
<radialGradient id="glow1" cx=".15" cy=".1" r=".6"><stop offset="0" stop-color="#2dd4bf" stop-opacity=".16"/><stop offset="1" stop-color="#2dd4bf" stop-opacity="0"/></radialGradient>
<radialGradient id="glow2" cx=".9" cy=".95" r=".6"><stop offset="0" stop-color="#f472b6" stop-opacity=".14"/><stop offset="1" stop-color="#f472b6" stop-opacity="0"/></radialGradient>
<linearGradient id="kern" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#fb923c" stop-opacity=".30"/><stop offset="1" stop-color="#f472b6" stop-opacity=".26"/></linearGradient>
<linearGradient id="kernS" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#fb923c"/><stop offset="1" stop-color="#f472b6"/></linearGradient>
<linearGradient id="ios" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#a78bfa" stop-opacity=".26"/><stop offset="1" stop-color="#60a5fa" stop-opacity=".20"/></linearGradient>
<linearGradient id="iosS" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#a78bfa"/><stop offset="1" stop-color="#60a5fa"/></linearGradient>
<linearGradient id="cpu" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#4ade80" stop-opacity=".24"/><stop offset="1" stop-color="#2dd4bf" stop-opacity=".18"/></linearGradient>
<linearGradient id="cpuS" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#4ade80"/><stop offset="1" stop-color="#2dd4bf"/></linearGradient>
{markers()}
</defs>
<rect width="{w}" height="{h}" rx="28" fill="url(#bg)"/>
<rect width="{w}" height="{h}" rx="28" fill="url(#glow1)"/>
<rect width="{w}" height="{h}" rx="28" fill="url(#glow2)"/>
{body}
</svg>
'''

def seed(x, y, s=1):
    # The Carryseed mark: an orange seed with a green sprout.
    return (f'<g transform="translate({x} {y}) scale({s})">'
            f'<ellipse cx="14" cy="20" rx="11" ry="9" fill="#ed682e"/>'
            f'<path d="M14 12 C14 6 18 3 24 3 C24 9 20 12 14 12Z" fill="#4ade80"/>'
            f'<path d="M14 12 C14 7 10 4 5 4 C5 9 9 12 14 12Z" fill="#2dd4bf"/></g>')

# 1. Overview (as of 0.4) ----------------------------------------------------------
def card(x, y, w, h, col, title, sub, lines=(), alpha='14'):
    out = [box(x, y, w, h, C[col], r=14, alpha=alpha), t(x + 18, y + 28, title, 16, weight=700)]
    if sub:
        out.append(t(x + w - 16, y + 28, sub, 12, C['dim'], anchor='end', mono=True))
    for k, line in enumerate(lines):
        out.append(t(x + 18, y + 50 + k * 19, line, 13, '#dbe7e3'))
    return ''.join(out)

b = []
b.append(t(48, 66, 'How Carryseed works', 30, weight=700))
b.append(t(48, 96, 'Unmodified iOS user space on an Apple Silicon Mac. Only the kernel is replaced; '
           'Metal runs on the Mac’s own Metal.', 16, C['dim']))
b.append('<rect x="32" y="124" width="1136" height="612" rx="22" fill="#ffffff05" stroke="#ffffff30" '
         'stroke-width="1.2" stroke-dasharray="6 6"/>')
b.append(f'<circle cx="60" cy="150" r="5" fill="{C["green"]}"/>')
b.append(t(74, 155, 'YOUR MAC', 13, C['dim'], 700, extra=' letter-spacing="1.5"'))
# The Mac side.
b.append(box(56, 172, 300, 138, C['orange'], r=16, alpha='14'))
b.append(seed(72, 186, 1.1))
b.append(t(110, 206, 'Carryseed.app', 19, weight=700))
b.append(t(110, 225, 'macOS app · Swift', 12, C['dim']))
for k, (label, col) in enumerate([('Window: screen, touch, keys', 'blue'),
                                  ('Sound · .ipa install · Settings', 'pink')]):
    y = 242 + k * 32
    b.append(box(72, y, 268, 26, C[col], r=8, alpha='1c', sw=1))
    b.append(t(84, y + 18, label, 13, weight=500))
b.append(card(56, 322, 300, 84, 'teal', 'krun-vm', 'libkrun',
              ['a VM on Hypervisor.framework,', 'its RAM shared with gpu-host']))
b.append(card(56, 418, 300, 46, 'violet', 'gvproxy', 'network'))
b.append(card(56, 476, 300, 104, 'blue', 'gpu-host', 'Metal → Metal',
              ['runs iOS’s Metal calls on the', 'Mac’s own Metal, no translation;', 'video through VideoToolbox']))
b.append('<rect x="56" y="600" width="300" height="112" rx="16" fill="url(#ios)" stroke="url(#iosS)" stroke-width="1.5"/>')
b.append(t(76, 632, 'The Mac’s GPU', 18, weight=700))
b.append(t(76, 656, 'Metal, and OpenGL ES on', 13, '#dbe7e3'))
b.append(t(76, 675, 'top of it, drawn natively;', 13, '#dbe7e3'))
b.append(t(76, 694, 'the screen goes to the window', 13, '#dbe7e3'))
b.append(arrow(206, 584, 206, 596, C['blue'], 2.5))
# Links between the Mac and the VM.
b.append(arrow(360, 252, 434, 252, C['pink']))
b.append(arrow(434, 270, 360, 270, C['yellow']))
b.append(t(397, 240, 'vsock', 11, C['dim'], 700, 'middle', mono=True))
b.append(t(397, 290, 'input · sound', 11, C['dim'], anchor='middle'))
b.append(arrow(360, 364, 434, 364, C['teal']))
b.append(t(397, 354, 'boots', 11, C['dim'], anchor='middle'))
b.append(arrow(434, 441, 360, 441, C['violet']))
b.append(t(397, 431, 'virtio-net', 11, C['dim'], anchor='middle', mono=True))
b.append(arrow(434, 528, 360, 528, C['blue']))
b.append(t(397, 518, 'Metal calls', 11, C['dim'], anchor='middle'))
b.append(t(397, 546, 'vsock', 11, C['dim'], 700, 'middle', mono=True))
# The Linux VM.
b.append(box(440, 172, 704, 452, C['teal'], r=18, alpha='10'))
b.append(t(464, 204, 'Linux VM', 19, weight=700))
b.append(t(556, 204, 'Debian 12 · Linux 6.12 LTS · ships inside the app', 13, C['dim']))
b.append('<rect x="464" y="218" width="656" height="196" rx="14" fill="url(#ios)" stroke="url(#iosS)" stroke-width="1.5"/>')
b.append(t(484, 246, 'Unmodified iOS 27 user space', 17, weight=700))
b.append(t(1100, 246, 'arm64e · one Linux process per iOS process', 12, '#c4b5fd', anchor='end'))
x = 484
for label, col, dash in [('launchd', 'violet', None), ('SpringBoard', 'violet', None), ('backboardd', 'blue', None),
                         ('Safari', 'blue', None), ('Settings', 'violet', None), ('your .ipa', 'orange', '5 4')]:
    p, w = pill(x, 260, label, C[col], dash=dash)
    b.append(p); x += w + 10
b.append(t(484, 320, 'Packages & tweaks', 13, '#fde68a', 700))
b.append(t(612, 320, '0.4 · off until you turn them on', 12, C['dim']))
x = 484
for label in ['Sileo', 'apt · dpkg', 'Procursus in /var/jb', 'ElleKit tweaks', 'safe mode']:
    p, w = pill(x, 330, label, C['yellow'], 12, 28, dash='5 4')
    b.append(p); x += w + 8
b.append(t(484, 396, 'dyld shared cache · frameworks · built-in apps · Carryseed’s helpers (install, DNS, sound)',
           12, '#c4b5fd'))
b.append(arrow(516, 418, 516, 448, C['pink'], 3))
b.append(arrow(1068, 448, 1068, 418, C['teal'], 3))
b.append(t(532, 438, 'svc #0x80', 12, C['pink'], 600, mono=True))
b.append(t(1052, 438, 'answer', 12, C['teal'], 600, 'end', mono=True))
b.append(t(792, 438, 'every system call is trapped by seccomp', 12, anchor='middle'))
b.append('<rect x="464" y="454" width="656" height="104" rx="14" fill="url(#kern)" stroke="url(#kernS)" stroke-width="1.8"/>')
b.append(t(484, 482, 'ikernel', 20, weight=800))
b.append(t(560, 482, 'plays XNU, Apple’s kernel', 14, '#fed7aa'))
b.append(t(1100, 482, 'C++20', 12, '#fdba74', anchor='end', mono=True))
x = 484
for label, col in [('BSD syscalls', 'orange'), ('Mach IPC & MIG', 'pink'), ('kqueue', 'yellow'),
                   ('workqueues', 'orange'), ('IOKit · GPU', 'pink'), ('IOSurface', 'yellow')]:
    p, w = pill(x, 494, label, C[col], 12, 28)
    b.append(p); x += w + 8
b.append(t(484, 544, 'shared memory arena: ports, messages, processes and surfaces', 12, '#fdba74'))
b.append(box(464, 570, 656, 42, C['teal'], r=12, alpha='1c'))
b.append(t(484, 596, 'Carryseed service', 14, weight=700))
b.append(t(616, 596, 'fwprep: the firmware, and on request the Procursus bootstrap and Sileo', 12, '#99f6e4'))
# The CPU.
b.append('<rect x="440" y="644" width="704" height="68" rx="16" fill="url(#cpu)" stroke="url(#cpuS)" stroke-width="1.5"/>')
b.append(f'<g transform="translate(462 660)"><rect x="0" y="0" width="36" height="36" rx="8" fill="none" stroke="{C["green"]}" stroke-width="2"/>'
         f'<rect x="10" y="10" width="16" height="16" rx="3" fill="{C["green"]}"/>'
         + ''.join(f'<line x1="{9+i*9}" y1="-5" x2="{9+i*9}" y2="0" stroke="{C["green"]}" stroke-width="2"/>'
                   f'<line x1="{9+i*9}" y1="36" x2="{9+i*9}" y2="41" stroke="{C["green"]}" stroke-width="2"/>' for i in range(3))
         + '</g>')
b.append(t(514, 675, 'Apple Silicon CPU', 17, weight=700))
b.append(t(514, 698, 'iPhones and Macs share arm64: every iOS instruction runs natively, no emulation.', 13, '#bbf7d0'))
open(f'{OUT}/architecture.svg', 'w').write(svg(1200, 760, 'How Carryseed works',
    'Carryseed.app on the Mac starts krun-vm, which boots a Linux VM with libkrun on Hypervisor.framework. '
    'Inside it, unmodified iOS processes run natively; their system calls are trapped by seccomp and answered '
    'by ikernel, which plays XNU. iOS’s Metal calls go from ikernel over vsock to gpu-host on the Mac, which '
    'runs them on the Mac’s own Metal; the screen goes straight into the app’s window. Input and sound cross '
    'over vsock, and the network goes through gvproxy. Since 0.4, the Sileo package manager, Procursus packages '
    'in /var/jb and ElleKit tweaks can run in iOS, off until you turn them on.', ''.join(b)))

# 2. One system call -------------------------------------------------------------
b = [t(48, 66, 'One system call, step by step', 30, weight=700),
     t(48, 96, 'iOS code runs directly on the CPU. Only its calls into the kernel take a detour.', 16, C['dim'])]
steps = [('1', 'iOS code', 'violet', ['calls open() or', 'mach_msg()'], 'svc #0x80'),
         ('2', 'seccomp', 'pink', ['Linux traps the', 'unknown call'], 'SIGSYS'),
         ('3', 'ikernel', 'orange', ['answers it the', 'way XNU would'], 'BSD · Mach · IOKit'),
         ('4', 'Shared state', 'yellow', ['ports, files and', 'processes, shared'], 'memory arena'),
         ('5', 'Result', 'green', ['written back to', 'the registers'], 'x0, flags')]
for i, (n, title, col, lines, tag) in enumerate(steps):
    x = 40 + i * 232
    b.append(box(x, 136, 200, 172, C[col], r=18, alpha='1a'))
    b.append(f'<circle cx="{x+30}" cy="{168}" r="16" fill="{C[col]}"/>')
    b.append(t(x + 30, 174, n, 16, '#10171a', 800, 'middle'))
    b.append(t(x + 56, 174, title, 18, weight=700))
    for j, line in enumerate(lines):
        b.append(t(x + 20, 212 + j * 22, line, 16, '#dbe7e3'))
    p, w = pill(x + 20, 262, tag, C[col], 13, 30, mono=True)
    b.append(p)
    if i < 4:
        b.append(arrow(x + 204, 222, x + 228, 222, C[col], 3))
b.append(f'<path d="M1068 312 C1068 372 1000 376 600 376 C200 376 140 372 140 316" fill="none" stroke="{C["green"]}" '
         f'stroke-width="2.5" stroke-dasharray="7 6" marker-end="url(#a-{C["green"][1:]})"/>')
b.append(f'<rect x="402" y="360" width="396" height="32" rx="16" fill="#0f1d1f" stroke="{C["green"]}" stroke-opacity=".6"/>')
b.append(t(600, 381, 'the app continues, as if XNU had answered', 14, '#bbf7d0', 500, 'middle'))
open(f'{OUT}/system-call.svg', 'w').write(svg(1200, 420, 'One system call, step by step',
    'An iOS process executes svc #0x80; Linux seccomp traps it; ikernel answers it like XNU using shared state; '
    'the result goes back into the registers and the app continues.', ''.join(b)))

# 3. First run ---------------------------------------------------------------------
b = [t(48, 66, 'First run: from nothing to the Home Screen', 30, weight=700),
     t(48, 96, 'Carryseed ships no Apple code. It fetches the firmware from Apple and prepares it on your Mac.', 16, C['dim'])]
cards = [('Download', 'blue', '≈ 2–3 min', ['about 11 GB, straight from', 'Apple’s servers', 'resumes if interrupted']),
         ('Prepare', 'violet', '≈ 1 min', ['fwprep unpacks the images,', 'the dyld shared cache, the IOKit', 'registry and the Data volume']),
         ('Boot', 'green', 'later: seconds', ['launchd starts SpringBoard;', 'the first boot sets up', 'the built-in apps'])]
b.append(f'<line x1="120" y1="150" x2="1080" y2="150" stroke="#ffffff30" stroke-width="2" stroke-dasharray="4 6"/>')
for i, (title, col, time, lines) in enumerate(cards):
    x = 48 + i * 380
    b.append(f'<circle cx="{x+72}" cy="150" r="12" fill="{C[col]}"/><circle cx="{x+72}" cy="150" r="20" fill="none" stroke="{C[col]}" stroke-opacity=".4" stroke-width="2"/>')
    b.append(box(x, 186, 344, 186, C[col], r=18, alpha='1a'))
    b.append(t(x + 24, 226, f'{i+1}. {title}', 22, weight=800))
    p, w = pill(x + 344 - 24 - int(len(time) * 12 * 0.56 + 26), 206, time, C[col], 12, 28)
    b.append(p)
    for j, line in enumerate(lines):
        b.append(t(x + 24, 270 + j * 27, line, 17, '#dbe7e3'))
    if i < 2:
        b.append(arrow(x + 348, 279, x + 376, 279, C[col], 3))
open(f'{OUT}/first-run.svg', 'w').write(svg(1200, 400, 'First run',
    'Download about 11 GB of firmware from Apple, prepare it with fwprep, then boot iOS to the Home Screen.', ''.join(b)))
# 4. Packages and tweaks (0.4) ------------------------------------------------------
b = [t(48, 66, 'Packages and tweaks (0.4)', 30, weight=700),
     t(48, 96, 'Rootless, as on a phone. Both switches are off until you turn them on, and nothing '
               'comes with the app.', 16, C['dim'])]
cards = [('Turn on', 'violet', 'Settings', ['Settings > Packages > Sileo,', 'then Restart iOS.', 'Tweaks is a second switch.']),
         ('Download', 'blue', '≈ 24 MB', ['Procursus bootstrap and Sileo,', 'from their projects, each', 'checked against a SHA-256']),
         ('Install', 'green', 'once', ['unpacked into /var/jb on the', 'data disk; Sileo installs and', 'upgrades packages with apt']),
         ('Tweaks', 'orange', 'ElleKit', ['loaded into SpringBoard and', 'the apps; after two crashes', 'safe mode names the tweak'])]
b.append('<line x1="110" y1="150" x2="1090" y2="150" stroke="#ffffff30" stroke-width="2" stroke-dasharray="4 6"/>')
for i, (title, col, tag, lines) in enumerate(cards):
    x = 40 + i * 286
    b.append(f'<circle cx="{x+66}" cy="150" r="12" fill="{C[col]}"/><circle cx="{x+66}" cy="150" r="20" fill="none" stroke="{C[col]}" stroke-opacity=".4" stroke-width="2"/>')
    b.append(box(x, 186, 262, 178, C[col], r=18, alpha='1a'))
    b.append(t(x + 20, 224, f'{i+1}. {title}', 20, weight=800))
    tw = int(len(tag) * 12 * 0.56 + 26)
    p, w = pill(x + 262 - 16 - tw, 205, tag, C[col], 12, 28)
    b.append(p)
    for j, line in enumerate(lines):
        b.append(t(x + 20, 268 + j * 26, line, 15, '#dbe7e3'))
    if i < 3:
        b.append(arrow(x + 266, 275, x + 282, 275, C[col], 3))
b.append(t(600, 398, 'Turning a switch off keeps what is installed. No jailbreak: the kernel is Carryseed’s own.',
           14, C['dim'], anchor='middle'))
open(f'{OUT}/packages.svg', 'w').write(svg(1200, 420, 'Packages and tweaks (0.4)',
    'Turn on Sileo in Settings > Packages and restart iOS; Carryseed downloads the Procursus bootstrap and Sileo '
    'from their projects and checks each against a SHA-256; they are unpacked once into /var/jb on the data disk, '
    'where Sileo installs and upgrades packages with apt; with Tweaks on, ElleKit loads tweaks into SpringBoard '
    'and the apps, and after two crashes safe mode names the tweak.', ''.join(b)))
print('ok')
