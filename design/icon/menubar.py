# Одноцветные значки для строки меню (18×18 pt, шаблонные: macOS сама красит их в белый или чёрный) и общий лист.
# python3 -I menubar.py <папка design/icon> <папка с png соседей> <куда html>
import sys, pathlib
D, SF, sheet = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
def bars(*q): return "".join(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}"/>' for x, y, w, h, r in q)
def line(d, w, extra=""): return f'<path d="{d}" fill="none" stroke="currentColor" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round" {extra}/>'
def cut(i, d, w): return f'<mask id="{i}" maskUnits="userSpaceOnUse" x="0" y="0" width="18" height="18"><rect width="18" height="18" fill="#fff"/><path d="{d}" fill="none" stroke="#000" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"/></mask>'
folder = '<path d="M1.5 4A1.5 1.5 0 0 1 3 2.5h3.3c.45 0 .87.2 1.15.55L8.3 4.1H15a1.5 1.5 0 0 1 1.5 1.5V9a.5.5 0 0 1-.5.5H2a.5.5 0 0 1-.5-.5z"/>' + bars((1.5, 10.5, 15, 2, .6), (1.5, 13.5, 15, 1.5, .6), (1.5, 16, 15, 1, .5))
G = {
 "1-plasty": bars((2, 1.5, 14, 5, 1.4), (2, 8, 14, 3.5, 1.2), (2, 13, 14, 2, .9), (2, 16, 14, 1, .5)),
 "2-papka": folder, "3-papka-cveta": folder,
 "4-vaflya": bars(*[(x, y, 4, h, min(1, h/2)) for y, h in [(1.5, 4), (6.5, 3.5), (11, 2.5), (14.5, 1.5)] for x in (2, 7, 12)]),
 "5-bukva-r": '<clipPath id="r5"><rect y="0" width="18" height="6"/><rect y="7" width="18" height="4.5"/><rect y="12.5" width="18" height="2"/><rect y="15.5" width="18" height="1.5"/></clipPath><g clip-path="url(#r5)">' + line("M4.8 19V2.6h5a3.65 3.65 0 0 1 0 7.3H4.8M9.4 9.9l5.2 9.1", 3) + "</g>",
 "6-press": bars((7.5, .5, 3, 4.5, .3), (2.5, 4.5, 13, 2.2, .7), (1, 14.6, 16, 2.2, .7)) + '<rect x="1.7" y="8.2" width="14.6" height="4.9" rx="2.45" fill="none" stroke="currentColor" stroke-width="1.4"/>',
 "7-pruzhina": line("M3.3 1.9H14.7L3.3 5.9 14.7 9.4 3.3 12 14.7 13.8M3.3 16.2H14.7", 1.5),
 "8-kub": cut("c8", "M1.4 9.55 9 13.5 16.6 9.55", .9) + '<path mask="url(#c8)" d="M9 6.3 15.9 9.9V12.9L9 16.5 2.1 12.9V9.9z" stroke="currentColor" stroke-width=".8" stroke-linejoin="round"/>' + line("M2.1 7.9V4.7L9 1.1 15.9 4.7V7.9", 1.3),
 "9-po-krugu": line("M15.1 6.8A6.6 6.6 0 1 1 9 2.7", 1.7) + '<path d="M12.6 2.7 8.9.4V5z" stroke="currentColor" stroke-width=".6" stroke-linejoin="round"/>' + bars((6, 6.6, 6, 3, .7), (6, 10.8, 6, 1.5, .6)),
 "10-splyushchennyy": cut("m10", "M4.6 8.7l1.9 1.35-1.9 1.35M13.4 8.7l-1.9 1.35 1.9 1.35M7.5 12.6q1.5 1.5 3 0", 1.2) + bars((7.6, .5, 2.8, 3.2, .3), (2.5, 3, 13, 2.2, .8)) + '<path mask="url(#m10)" d="M4.9 6.2H13.1C18.7 6.2 18.7 16.5 13.1 16.5H4.9C-.7 16.5-.7 6.2 4.9 6.2z"/>',
 "11-girya": '<circle cx="9" cy="3.5" r="1.9" fill="none" stroke="currentColor" stroke-width="1.4"/><path d="M6.2 5.4H11.8a1 1 0 0 1 .95.7L14.3 10.9a.8.8 0 0 1-.76 1.1H4.46a.8.8 0 0 1-.76-1.1L5.25 6.1a1 1 0 0 1 .95-.7z"/>' + bars((1.5, 13, 15, 2, .8), (1.5, 16, 15, 1, .5)),
}
svg = lambda g, size: f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 18 18" width="{size}" height="{size}" fill="currentColor">{g}</svg>'
for k, g in G.items(): (D / "menubar" / f"{k}.svg").write_text(svg(g, 18).replace("currentColor", "#000"))
names = {"1-plasty": "1. Пласты", "2-papka": "2. Папка-пласты", "3-papka-cveta": "3. Папка в цветах программы", "4-vaflya": "4. Вафля", "5-bukva-r": "5. Буква R", "6-press": "6. Пресс",
         "7-pruzhina": "7. Пружина", "8-kub": "8. Был куб, стала плитка", "9-po-krugu": "9. По кругу", "10-splyushchennyy": "10. Сплющенный", "11-girya": "11. Гиря"}
near = [("battery.75percent", 30, 15), ("wifi", 20, 16), ("magnifyingglass", 17, 16), ("switch.2", 17, 16)]
def img(n, w, h, z, c): return f'<img src="{(SF / f"{n}-{c}.png").as_uri()}" width="{w*z}" height="{h*z}">'
def strip(own, z, dark):
    c = "w" if dark else "b"
    return (f'<div class="m {"dk" if dark else "lt"}" style="height:{30*z}px;gap:{15*z}px;padding:0 {12*z}px;font-size:{13.5*z}px">' + own(z, c)
            + "".join(img(n, w, h, z, c) for n, w, h in near) + f'<span>{"Пн 21 дек.&nbsp; " if z > 1 else ""}12:48</span></div>')
def card(src, name, own): return (f'<div class="c"><img src="{src}" width="170" height="170"><div class="t"><div class="b">{name}</div>{strip(own, 1.6, True)}'
                                  f'<div class="r">{strip(own, 1, True)}{strip(own, 1, False)}</div></div></div>')
cells = [card((D / f"{k}.svg").as_uri(), names[k], lambda z, c, g=g: svg(g, 18*z)) for k, g in G.items()]
cells.append(card((sheet.parent / "current.png").as_uri(), "Сейчас", lambda z, c: img("rectangle.compress.vertical", *CUR, z, c)) if (CUR := (18, 19)) else "")
sheet.write_text('''<meta charset="utf-8"><style>body{margin:0;background:#f2f2f5;font:500 16px system-ui,sans-serif;color:#1c1c1f;width:1500px}
h1{font-size:25px;margin:30px 34px 2px}p{margin:0 34px;color:#5c5c66;font-size:17px}.g{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:18px;padding:20px 34px 34px}
.c{background:#fff;border-radius:22px;padding:12px 20px 12px 10px;display:flex;gap:10px;align-items:center}.t{flex:1;min-width:0}.b{font-size:20px;font-weight:650;margin:0 0 9px 2px}
.m{display:flex;align-items:center;justify-content:flex-end;border-radius:9px;white-space:nowrap;box-sizing:border-box;font-weight:500}.m svg,.m img{flex:none}
.dk{color:#fff;background:linear-gradient(100deg,#1d2b53,#40306f 55%,#7a3b70)}.lt{color:#000;background:linear-gradient(100deg,#cfe4f7,#f4dfe6)}.r{display:flex;gap:10px;margin-top:10px}.r .m{flex:1;gap:12px!important;padding:0 12px!important;font-size:13px!important}
</style><h1>Иконка программы и её белый значок в строке меню</h1><p>Значок Retamp — первый слева. Большая полоса увеличена в 1,6 раза, под ней обычный размер: на тёмных обоях и на светлых, где macOS сама красит значки в чёрный.</p><div class="g">''' + "".join(cells) + "</div>")
