# Варианты значка Retamp: SVG 1024×1024 и лист сравнения. python3 -I draw.py <куда svg> <куда html> [2 — второй лист]
import sys, pathlib
out, sheet = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
X, Y, W = 100, 100, 824
def lin(i, a, b, x2=0, y2=1): return f'<linearGradient id="{i}" x1="0" y1="0" x2="{x2}" y2="{y2}"><stop offset="0" stop-color="{a}"/><stop offset="1" stop-color="{b}"/></linearGradient>'
def icon(name, bg, defs, body):
    n = name
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
<defs>{lin(n+"bg", *bg)}{defs}
<linearGradient id="{n}hl" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".16"/><stop offset=".45" stop-color="#fff" stop-opacity="0"/></linearGradient>
<clipPath id="{n}c"><rect x="{X}" y="{Y}" width="{W}" height="{W}" rx="200"/></clipPath></defs>
<g clip-path="url(#{n}c)"><rect x="{X}" y="{Y}" width="{W}" height="{W}" fill="url(#{n}bg)"/><rect x="{X}" y="{Y}" width="{W}" height="{W}" fill="url(#{n}hl)"/>
{body}</g><rect x="{X+2}" y="{Y+2}" width="{W-4}" height="{W-4}" rx="198" fill="none" stroke="#fff" stroke-opacity=".14" stroke-width="4"/></svg>'''
icons = {}

# 1. Пласты: слои становятся всё тоньше и плотнее книзу.
cols = [("#8af3ee", "#4fd3d6"), ("#7fdcff", "#3fb2f5"), ("#9a97ff", "#6a66f2"), ("#e3a6ff", "#bf6cf0")]
hs, gs, y, b, d = [204, 122, 68, 34], [40, 28, 18], 260, "", ""
for i, h in enumerate(hs):
    d += lin(f"s{i}", *cols[i]); b += f'<rect x="232" y="{y}" width="560" height="{h}" rx="{min(56, h/2)}" fill="url(#s{i})"/>'
    y += h + (gs[i] if i < 3 else 0)
icons["1-plasty"] = icon("a", ("#2b2d55", "#0d0e1c"), d, b)

# 2. Папка-пласты: силуэт папки, тело которой спрессовано.
d = lin("f0", "#bfeaff", "#7fd0fb") + lin("f1", "#ffffff", "#e3f4ff")
b = '<path d="M212 330 a52 52 0 0 1 52 -52 h148 a52 52 0 0 1 38 17 l34 37 h276 a52 52 0 0 1 52 52 v60 h-600 z" fill="url(#f0)"/>'
b += '<path d="M212 420 a40 40 0 0 1 40 -40 h520 a40 40 0 0 1 40 40 v118 a24 24 0 0 1 -24 24 h-552 a24 24 0 0 1 -24 -24 z" fill="url(#f1)"/>'
for y, h, o in [(588, 80, .92), (690, 48, .8), (756, 26, .66)]: b += f'<rect x="212" y="{y}" width="600" height="{h}" rx="{min(24, h/2)}" fill="#fff" fill-opacity="{o}"/>'
icons["2-papka"] = icon("b", ("#3fa9ff", "#0a4fd8"), d, f'<g transform="translate(0 -18)">{b}</g>')

# 3. Та же папка в цветах самой программы: каждый пласт — цвет папки из окна.
d = lin("g0", "#3fb9b6", "#2a9a9c") + "".join(lin(f"g{i+1}", *cols[i]) for i in range(4))
b = '<path d="M212 330 a52 52 0 0 1 52 -52 h148 a52 52 0 0 1 38 17 l34 37 h276 a52 52 0 0 1 52 52 v60 h-600 z" fill="url(#g0)"/>'
b += '<path d="M212 420 a40 40 0 0 1 40 -40 h520 a40 40 0 0 1 40 40 v118 a24 24 0 0 1 -24 24 h-552 a24 24 0 0 1 -24 -24 z" fill="url(#g1)"/>'
for n, (y, h) in enumerate([(588, 80), (690, 48), (756, 28)]): b += f'<rect x="212" y="{y}" width="600" height="{h}" rx="{min(24, h/2)}" fill="url(#g{n+2})"/>'
icons["3-papka-cveta"] = icon("c", ("#2b2d55", "#0d0e1c"), d, f'<g transform="translate(0 -18)">{b}</g>')

# 4. Вафля: квадраты из окна «Обзор», которые расплющиваются книзу.
pal = ["#63e6e2", "#64d2ff", "#7d7aff", "#da8fff"]
mix = [[0,0,1,3],[0,1,1,2],[0,1,2,2],[1,2,2,3],[1,2,3,3]]
b, y = "", 262
for r, (h, g) in enumerate([(124, 24), (124, 22), (84, 18), (50, 14), (26, 0)]):
    for c in range(4): b += f'<rect x="{228+c*148}" y="{y}" width="124" height="{h}" rx="{min(30, h/2)}" fill="{pal[mix[r][c]]}"/>'
    y += h + g
icons["4-vaflya"] = icon("d", ("#2c2c34", "#101014"), "", b)

# 5. Буква R, нарезанная на пласты.
m, y = "", 236
for h, g in [(196, 26), (144, 22), (74, 18), (46, 14), (28, 0)]: m += f'<rect x="200" y="{y}" width="640" height="{h}" fill="#fff"/>'; y += h + g
d = f'<mask id="rm" maskUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024">{m}</mask>' + '<linearGradient id="rg" gradientUnits="userSpaceOnUse" x1="0" y1="236" x2="0" y2="790"><stop offset="0" stop-color="#fff"/><stop offset="1" stop-color="#ffe0f0"/></linearGradient>'
b = '<g mask="url(#rm)"><path d="M388 860 V302 H548 a128 128 0 0 1 0 256 H388 M530 558 L690 860" fill="none" stroke="url(#rg)" stroke-width="132" stroke-linejoin="round"/></g>'
icons["5-bukva-r"] = icon("e", ("#ff7a9c", "#7a3df0"), d, b)

# 6. Пресс: поршень давит на мягкий блок, тот раздаётся в стороны.
d = lin("p0", "#7f889c", "#535b6d", 1, 0) + lin("p1", "#454b5c", "#262a35") + lin("p2", "#ffb24d", "#ff3f6b")
b = '<path d="M318 486 H706 C900 486 900 724 706 724 H318 C124 724 124 486 318 486z" fill="url(#p2)"/><path d="M322 530 H560" stroke="#fff" stroke-opacity=".5" stroke-width="22" stroke-linecap="round"/>'
b += '<rect x="422" y="90" width="180" height="300" fill="url(#p0)"/><rect x="396" y="90" width="232" height="120" fill="url(#p1)"/><rect x="212" y="372" width="600" height="114" rx="30" fill="url(#p1)"/><rect x="90" y="724" width="844" height="210" fill="url(#p1)"/>'
icons["6-press"] = icon("g", ("#dbe7f8", "#93aace"), d, b)

# 7. Пружина: витки книзу всё плотнее.
pts = [(744, 262), (280, 408), (744, 532), (280, 628), (744, 698), (280, 772)]
seg = lambda a, c, col: f'<path d="M{a[0]} {a[1]} L{c[0]} {c[1]}" stroke="{col}" stroke-width="60" stroke-linecap="round"/>'
b = "".join(seg(pts[k], pts[k+1], "#a9e9cf") for k in (0, 2, 4)) + seg((280, 262), pts[0], "#fff") + "".join(seg(pts[k], pts[k+1], "#fff") for k in (1, 3)) + seg(pts[5], (744, 772), "#fff")
icons["7-pruzhina"] = icon("h", ("#2fd08d", "#067a5b"), "", b)

# 8. Был куб — остался лист: контур прежнего объёма и то, что занимает место теперь.
cx, w, h, t, H, T = 512, 250, 132, 206, 338, 88
def P(*q): return "M" + " L".join(f"{x} {y}" for x, y in q) + "z"
u = t + H - T
b = f'<path d="{P((cx,t),(cx+w,t+h),(cx+w,t+h+H),(cx,t+2*h+H),(cx-w,t+h+H),(cx-w,t+h))}" fill="#fff" fill-opacity=".1"/>'
b += f'<path d="{P((cx,u),(cx+w,u+h),(cx,u+2*h),(cx-w,u+h))}" fill="#ffe45c" stroke="#ffe45c" stroke-width="14" stroke-linejoin="round"/>'
b += f'<path d="{P((cx-w,u+h),(cx,u+2*h),(cx,u+2*h+T),(cx-w,u+h+T))}" fill="#ffb91f" stroke="#ffb91f" stroke-width="14" stroke-linejoin="round"/><path d="{P((cx+w,u+h),(cx,u+2*h),(cx,u+2*h+T),(cx+w,u+h+T))}" fill="#f08a12" stroke="#f08a12" stroke-width="14" stroke-linejoin="round"/>'
b += f'<g fill="none" stroke="#fff" stroke-opacity=".62" stroke-width="16" stroke-linejoin="round" stroke-linecap="round"><path d="{P((cx,t),(cx+w,t+h),(cx,t+2*h),(cx-w,t+h))}"/><path d="M{cx-w} {t+h} V{u+h-16} M{cx+w} {t+h} V{u+h-16} "/><path d="M{cx} {t+2*h} V{u+2*h-20}" stroke-opacity=".3"/></g>'
icons["8-kub"] = icon("i", ("#6d63ff", "#2c1d9e"), "", b)

# 9. Снова и снова: стрелка по кругу, внутри спрессованные слои.
import math
R, a0, a1 = 262, math.radians(-22), math.radians(270)
pt = lambda a, r=R: (512 + r*math.cos(a), 512 + r*math.sin(a))
(x0, y0), (x1, y1) = pt(a0), pt(a1)
tip, q1, q2 = (512 + 142, 512 - R + 8), (512 - 4, 512 - R - 88), (512 - 4, 512 - R + 88)   # остриё по касательной
b = f'<path d="M{x0:.0f} {y0:.0f} A{R} {R} 0 1 1 {x1:.0f} {y1:.0f}" fill="none" stroke="#fff" stroke-width="66" stroke-linecap="round"/><path d="M{tip[0]:.0f} {tip[1]:.0f} L{q1[0]:.0f} {q1[1]:.0f} L{q2[0]:.0f} {q2[1]:.0f}z" fill="#fff" stroke="#fff" stroke-width="24" stroke-linejoin="round"/>'
for y, hh, o in [(404, 104, 1), (530, 58, .9), (606, 30, .78)]: b += f'<rect x="386" y="{y}" width="252" height="{hh}" rx="{min(24, hh/2)}" fill="#fff" fill-opacity="{o}"/>'
icons["9-po-krugu"] = icon("j", ("#ffae3d", "#f0402f"), "", b)

# 10. Сплющенный: персонаж под плитой, но довольный.
d = lin("m0", "#8f7bff", "#5a3fe0")
b = '<path d="M352 452 H672 C880 452 900 786 700 786 H324 C124 786 144 452 352 452z" fill="url(#m0)"/><rect x="250" y="368" width="524" height="88" rx="36" fill="#fff"/>'
b += '<g fill="none" stroke="#fff" stroke-width="40" stroke-linecap="round" stroke-linejoin="round"><path d="M350 556 L412 598 L350 640"/><path d="M674 556 L612 598 L674 640"/><path d="M462 656 Q512 712 562 656"/></g><g fill="#ff8fc0"><ellipse cx="296" cy="682" rx="42" ry="26"/><ellipse cx="728" cy="682" rx="42" ry="26"/></g>'
b = '<rect x="452" y="90" width="120" height="300" fill="#fff" fill-opacity=".72"/>' + b
icons["10-splyushchennyy"] = icon("k", ("#ffd84a", "#ff9f1c"), d, b)

# 11. Гиря: груз прижимает слои.
d = lin("w0", "#4b5164", "#1f222c") + "".join(lin(f"w{k+1}", *cols[k]) for k in range(3))
b = '<circle cx="512" cy="292" r="74" fill="none" stroke="url(#w0)" stroke-width="50"/><path d="M414 358 H610 a44 44 0 0 1 42 31 L714 566 a36 36 0 0 1 -34 48 H344 a36 36 0 0 1 -34 -48 L372 389 a44 44 0 0 1 42 -31z" fill="url(#w0)"/>'
b += '<path d="M468 556 V430 H518 a34 34 0 0 1 0 68 H468 M514 498 L556 556" fill="none" stroke="#fff" stroke-width="32" stroke-linejoin="round" stroke-linecap="round"/>'
for k, (y, hh) in enumerate([(630, 74), (720, 44), (778, 24)]): b += f'<rect x="222" y="{y}" width="580" height="{hh}" rx="{min(24, hh/2)}" fill="url(#w{k+1})"/>'
icons["11-girya"] = icon("l", ("#e6effd", "#9fbfea"), d, b)

for k, s in icons.items(): (out / f"{k}.svg").write_text(s)
names = {"1-plasty": ("1. Пласты", "слои сжимаются книзу"), "2-papka": ("2. Папка-пласты", "папка, которую спрессовали"), "3-papka-cveta": ("3. Папка в цветах программы", "пласты цвета папок из окна"),
         "4-vaflya": ("4. Вафля", "квадраты из окна «Обзор»"), "5-bukva-r": ("5. Буква R", "первая буква из пластов"),
         "6-press": ("6. Пресс", "поршень плющит мягкий блок"), "7-pruzhina": ("7. Пружина", "витки книзу всё плотнее"), "8-kub": ("8. Был куб, стала плитка", "контур — сколько занимало раньше"),
         "9-po-krugu": ("9. По кругу", "сжимает снова и снова"), "10-splyushchennyy": ("10. Сплющенный", "персонаж под плитой"), "11-girya": ("11. Гиря", "груз прижимает слои")}
cur = (sheet.parent / "current.png").as_uri()
cells = [((out / f"{k}.svg").as_uri(), *names[k]) for k in icons]
cells = cells[:5] + [(cur, "Сейчас", "системные стрелки")] if len(sys.argv) < 4 else cells[5:]
def row(src): return "".join(f'<img src="{src}" width="{s}" height="{s}">' for s in (72, 32, 16))
sheet.write_text('''<meta charset="utf-8"><style>body{margin:0;background:#f2f2f5;font:500 17px system-ui,"Helvetica Neue",sans-serif;box-sizing:border-box;color:#1c1c1f;width:1260px}
.g{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:26px;padding:34px}.c{background:#fff;border-radius:22px;padding:22px 22px 20px;text-align:center}
.b{font-size:22px;font-weight:650;margin-top:4px}.s{color:#66666e;margin:2px 0 14px}.r{display:flex;gap:10px}.r div{flex:1;border-radius:14px;padding:10px;display:flex;gap:10px;align-items:center;justify-content:center;height:80px}
.l{background:#e4e7ee}.k{background:#1b1b20}</style><div class="g">''' + "".join(
 f'<div class="c"><img src="{s}" width="250" height="250"><div class="b">{t}</div><div class="s">{u}</div><div class="r"><div class="l">{row(s)}</div><div class="k">{row(s)}</div></div></div>' for s, t, u in cells) + "</div>")
