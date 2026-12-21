# Версии иконки с пружиной: SVG 1024×1024, значки строки меню 18×18 и лист сравнения.
# python3 -I spring.py <папка design/icon> <папка с png соседей> <куда html>
import sys, pathlib
D, SF, sheet = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
def lin(i, a, b, x2=0, y2=1): return f'<linearGradient id="{i}" x1="0" y1="0" x2="{x2}" y2="{y2}"><stop offset="0" stop-color="{a}"/><stop offset="1" stop-color="{b}"/></linearGradient>'
def icon(n, bg, defs, body):
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><defs>{lin(n+"bg", *bg)}{defs}{lin(n+"hl", "rgba(255,255,255,.16)", "rgba(255,255,255,0)")}
<clipPath id="{n}c"><rect x="100" y="100" width="824" height="824" rx="200"/></clipPath></defs><g clip-path="url(#{n}c)"><rect x="100" y="100" width="824" height="824" fill="url(#{n}bg)"/><rect x="100" y="100" width="824" height="400" fill="url(#{n}hl)"/>
{body}</g><rect x="102" y="102" width="820" height="820" rx="198" fill="none" stroke="#fff" stroke-opacity=".16" stroke-width="4"/></svg>'''
def seg(a, b, c, w): return f'<path d="M{a[0]} {a[1]} L{b[0]} {b[1]}" stroke="{c}" stroke-width="{w}" stroke-linecap="round"/>'
def curve(d, c, w, cap="round"): return f'<path d="{d}" fill="none" stroke="{c}" stroke-width="{w}" stroke-linecap="{cap}"/>'
TEAL, SKY, IND, PUR = "#6fece6", "#5cc8ff", "#8a87ff", "#d58aff"
DARK = ("#4c509c", "#1b1c40")
I, G, T = {}, {}, {}

# А. Под плитой: зигзаг, витки книзу плотнее.
L, R = 296, 728
v = [(R, 276), (L, 374), (R, 462), (L, 540), (R, 606), (L, 664), (R, 712), (L, 750), (R, 782)]
b = "".join(seg(v[k], v[k+1], c, 48) for k, c in [(0, "#3a9aa8"), (2, "#3b84b8"), (4, "#5a58b8"), (6, "#8659b4")]) + "".join(seg(v[k], v[k+1], c, 54) for k, c in [(1, TEAL), (3, SKY), (5, IND), (7, PUR)])
b += f'<rect x="222" y="214" width="580" height="92" rx="38" fill="url(#aw)"/>'
I["a"] = icon("a", DARK, lin("aw", "#ffffff", "#d9def0"), b)
G["a"] = '<rect x="2" y="1" width="14" height="2.6" rx="1"/>' + curve("M3.7 5.7 14.3 8.4 3.7 11 14.3 13 3.7 14.9 14.3 16.4", "currentColor", 1.5)
T["a"] = ("А. Под плитой", "плита давит, витки книзу плотнее")

# Б. Объёмная: витки — дуги, задняя часть темнее.
turns = [(372, 52), (516, 38), (624, 26), (702, 16)]
fr, bk = ["#14b5ae", "#1f9df0", "#5b56e8", "#a850e6"], ["#0b7f7e", "#0b7f7e", "#1469b0", "#3a36a8"]
b, prev = "", (742, 300)
for (y, h), c in zip(turns, bk): b += curve(f"M742 {prev[1]} C742 {prev[1]-58} 282 {y-58} 282 {y}", c, 44, "butt"); prev = (742, y+h)
for k, ((y, h), c) in enumerate(zip(turns, fr)):
    b += curve(f"M282 {y-1} C282 {y+80} 742 {y+h+80} 742 {y+h-1}", c, 50, "butt")
b += f'<circle cx="742" cy="{turns[-1][0]+turns[-1][1]-1}" r="25" fill="{fr[-1]}"/>'
b += '<rect x="222" y="226" width="580" height="92" rx="38" fill="url(#bw)"/>'
I["b"] = icon("b", ("#f0f4fd", "#b9c6e4"), lin("bw", "#4a5064", "#232734"), b)
G["b"] = '<rect x="2" y="1" width="14" height="2.6" rx="1"/>' + "".join(curve(f"M2.8 {y}C5 {y+2.9} 13 {y+h+2.6} 15.2 {y+h}", "currentColor", 1.6) for y, h in [(5.3, 1.7), (9.3, 1.3), (12.6, .9)])
T["b"] = ("Б. Объёмная", "витки дугами, светлый фон")

# В. Между плитами: сжата до упора.
v = [(292 if k % 2 == 0 else 732, 366 + 42*k) for k in range(8)]
b = "".join(seg(v[k], v[k+1], "#a79cff", 40) for k in (1, 3, 5)) + "".join(seg(v[k], v[k+1], "#fff", 46) for k in (0, 2, 4, 6))
b += "".join(f'<rect x="212" y="{y}" width="600" height="96" rx="38" fill="url(#cy)"/>' for y in (226, 702))
I["c"] = icon("c", ("#7a6bff", "#3a22c4"), lin("cy", "#ffe666", "#ffb21f"), b)
G["c"] = "".join(f'<rect x="2" y="{y}" width="14" height="2.5" rx="1"/>' for y in (1, 14.5)) + curve("M3.9 5.4 14.1 7.2 3.9 9 14.1 10.8 3.9 12.6", "currentColor", 1.5)
T["c"] = ("В. Между плитами", "сжата до упора, как в тисках")

# Г. Папка-пружина: верх — папка, тело — витки.
L, R = 240, 784
v = [(L, 546), (R, 606), (L, 664), (R, 712), (L, 752), (R, 782)]
b = seg((R, 470), v[0], "#3a9aa8", 46) + seg(v[1], v[2], "#3b84b8", 46) + seg(v[3], v[4], "#5a58b8", 46) + seg(v[0], v[1], SKY, 52) + seg(v[2], v[3], IND, 52) + seg(v[4], v[5], PUR, 52)
b += '<path d="M212 290 a52 52 0 0 1 52 -52 h148 a52 52 0 0 1 38 17 l34 37 h276 a52 52 0 0 1 52 52 v60 h-600 z" fill="url(#d0)"/><path d="M212 380 a40 40 0 0 1 40 -40 h520 a40 40 0 0 1 40 40 v82 a34 34 0 0 1 -34 34 h-532 a34 34 0 0 1 -34 -34 z" fill="url(#d1)"/>'
I["d"] = icon("d", DARK, lin("d0", "#3fb9b6", "#2a9a9c") + lin("d1", "#8af3ee", "#4fd3d6"), b)
G["d"] = '<path d="M1.5 3A1.5 1.5 0 0 1 3 1.5h3.3c.45 0 .87.2 1.15.55L8.3 3.1H15a1.5 1.5 0 0 1 1.5 1.5v2.3a.8.8 0 0 1-.8.8H2.3a.8.8 0 0 1-.8-.8z"/>' + curve("M2.4 9.7 15.6 11.8 2.4 14.2 15.6 16.2", "currentColor", 1.6)
T["d"] = ("Г. Папка-пружина", "сверху папка, вместо тела — витки")

svg = lambda g, s: f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 18 18" width="{s}" height="{s}" fill="currentColor" stroke-linejoin="round">{g}</svg>'
near = [("battery.75percent", 30, 15), ("wifi", 20, 16), ("magnifyingglass", 17, 16), ("switch.2", 17, 16)]
def strip(g, z, dark):
    c = "w" if dark else "b"
    return (f'<div class="m {"dk" if dark else "lt"}" style="height:{30*z}px;gap:{14*z}px;padding:0 {13*z}px;font-size:{13*z}px">{svg(g, 18*z)}'
            + "".join(f'<img src="{(SF / f"{n}-{c}.png").as_uri()}" width="{w*z}" height="{h*z}">' for n, w, h in near) + f'<span>{"Пн 21 дек.&nbsp; " if z > 1 else ""}12:48</span></div>')
cells = ""
for k in I:
    p = D / "spring" / f"{k}.svg"; p.write_text(I[k]); (D / "spring" / f"{k}-menubar.svg").write_text(svg(G[k], 18).replace("currentColor", "#000"))
    im = lambda s: f'<img src="{p.as_uri()}" width="{s}" height="{s}">'
    cells += f'<div class="c"><div class="x">{im(300)}<div class="z"><div class="l">{im(88)}{im(40)}{im(20)}</div><div class="k">{im(88)}{im(40)}{im(20)}</div></div></div><div class="b">{T[k][0]}</div><div class="s">{T[k][1]}</div>{strip(G[k], 1.7, True)}<div class="r">{strip(G[k], 1, True)}{strip(G[k], 1, False)}</div></div>'
sheet.write_text('''<meta charset="utf-8"><style>body{margin:0;background:#f2f2f5;font:500 16px system-ui,sans-serif;color:#1c1c1f;width:1300px}.g{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:22px;padding:30px}
.c{background:#fff;border-radius:26px;padding:14px 26px 24px}.x{display:flex;align-items:center;gap:10px}.z{flex:1;display:flex;flex-direction:column;gap:12px}.z div{border-radius:16px;height:112px;display:flex;align-items:center;justify-content:center;gap:12px}
.l{background:#e4e7ee}.k{background:#1b1b20}.b{font-size:25px;font-weight:650;margin-top:2px}.s{color:#66666e;font-size:17px;margin:2px 0 14px}.r{display:flex;gap:12px;margin-top:12px}.r .m{flex:1}
.m{display:flex;align-items:center;justify-content:flex-end;border-radius:10px;white-space:nowrap;box-sizing:border-box}.m svg,.m img{flex:none}.dk{color:#fff;background:linear-gradient(100deg,#1d2b53,#40306f 55%,#7a3b70)}.lt{color:#000;background:linear-gradient(100deg,#cfe4f7,#f4dfe6)}</style><div class="g">''' + cells + "</div>")
