#!/usr/bin/env python3
"""Small draw.io writer for pipeline diagrams (block / function / cycle level).

Conventions (see ../SKILL.md):
  - block  = colored rectangle, one module / function step
  - parallel work = N same-color slices stacked inside one block size
  - function rows : label block + steps joined by arrows
  - cycle sections: one block = one clock (c-step) or one iteration, blocks
    joined edge to edge without arrows, 3 iterations offset by II

Labels are HTML (html=1): use <br> for line breaks and write a literal
'<' / '>' / '<<' / '>>' as &lt; / &gt; in the text.
"""
import html

BW, BH = 150, 96          # function block size
GX = 34                   # gap (arrow) between function blocks
LW = 130                  # row label width
ROWGAP = 40               # gap between function rows
CW, CH = 128, 62          # cycle block size
CLW = 110                 # cycle row label width

COL = {   # name: (fill, stroke). Block kinds follow hw-arch-drawio; c1..c6 are free colors for stages.
    'ctrl':   ('#ffe6cc', '#d79b00'),
    'dp':     ('#dae8fc', '#6c8ebf'),
    'mem':    ('#d5e8d4', '#82b366'),
    'bus':    ('#e1d5e7', '#9673a6'),
    'ext':    ('#f5f5f5', '#666666'),
    'c1':     ('#dae8fc', '#6c8ebf'),
    'c2':     ('#d5e8d4', '#82b366'),
    'c3':     ('#ffe6cc', '#d79b00'),
    'c4':     ('#e1d5e7', '#9673a6'),
    'c5':     ('#fff2cc', '#d6b656'),
    'c6':     ('#f8cecc', '#b85450'),
    'out':    ('#eeeeee', '#999999'),
    'io':     ('#ffffff', '#333333'),   # cycle: handshake / memory access step
    'hs':     ('#eeeeee', '#bbbbbb'),   # cycle: handshake only
    'idle':   ('#ffffff', '#dddddd'),
}


class Page:
    def __init__(self, name, title=None, note=None):
        self.name = name
        self.cells = []
        self.n = 2
        self.y = 0            # running y for stacked sections
        if title:
            self.text(0, 0, 2400, 26, title, fs=16, bold=True)
            self.y = 34
        if note:
            self.text(0, 30, 2400, 20, note, fs=11)
            self.y = 64

    def nid(self):
        self.n += 1
        return 'c%d' % self.n

    # ------------------------------------------------------------------
    # primitives
    # ------------------------------------------------------------------
    def rect(self, x, y, w, h, text, col, bold=False, fs=10, align='center', dashed=False):
        f, s = COL[col]
        style = ('rounded=0;whiteSpace=wrap;html=1;fillColor=%s;strokeColor=%s;fontSize=%d;'
                 'align=%s;verticalAlign=middle;spacing=2;%s%s') % (
                     f, s, fs, align, 'fontStyle=1;' if bold else '', 'dashed=1;' if dashed else '')
        self.cells.append('<mxCell id="%s" value="%s" style="%s" vertex="1" parent="1">'
                          '<mxGeometry x="%d" y="%d" width="%d" height="%d" as="geometry"/></mxCell>'
                          % (self.nid(), html.escape(text), style, x, y, w, h))

    def text(self, x, y, w, h, text, fs=12, bold=False, align='left'):
        style = 'text;html=1;whiteSpace=wrap;align=%s;verticalAlign=top;fontSize=%d;%s' % (
            align, fs, 'fontStyle=1;' if bold else '')
        self.cells.append('<mxCell id="%s" value="%s" style="%s" vertex="1" parent="1">'
                          '<mxGeometry x="%d" y="%d" width="%d" height="%d" as="geometry"/></mxCell>'
                          % (self.nid(), html.escape(text), style, x, y, w, h))

    def arrow(self, x0, y0, x1, y1):
        self.cells.append('<mxCell id="%s" style="endArrow=block;endFill=1;html=1;strokeColor=#333333;" '
                          'edge="1" parent="1"><mxGeometry relative="1" as="geometry">'
                          '<mxPoint x="%d" y="%d" as="sourcePoint"/><mxPoint x="%d" y="%d" as="targetPoint"/>'
                          '</mxGeometry></mxCell>' % (self.nid(), x0, y0, x1, y1))

    def block(self, x, y, item, col, w=BW, h=BH):
        """item: str (one block) or list of str (parallel slices, same color, same total size)."""
        if isinstance(item, str):
            self.rect(x, y, w, h, item, col)
            return
        n = len(item)
        hs = h // n
        for i, t in enumerate(item):
            hh = h - hs * (n - 1) if i == n - 1 else hs
            self.rect(x, y + hs * i, w, hh, t, col, fs=10 if n <= 2 else 9)

    # ------------------------------------------------------------------
    # function level: label + steps with arrows
    # ------------------------------------------------------------------
    def row(self, x, y, label, items, col, label_col=None):
        """items: text | [slices] | (text|[slices], col)."""
        if label:
            self.rect(x, y, LW, BH, label, label_col or col, bold=True, fs=11)
            x0 = x + LW + GX
            self.arrow(x + LW, y + BH // 2, x0, y + BH // 2)
        else:
            x0 = x
        for i, it in enumerate(items):
            body, c = it if isinstance(it, tuple) else (it, col)
            xi = x0 + i * (BW + GX)
            self.block(xi, y, body, c)
            if i + 1 < len(items):
                self.arrow(xi + BW, y + BH // 2, xi + BW + GX, y + BH // 2)
        return x0 + len(items) * (BW + GX)

    # ------------------------------------------------------------------
    # cycle level: one block = one clock, 3 iterations offset by II
    # ------------------------------------------------------------------
    def cycle_section(self, x, y, title, note, steps, col, ii=1, iters=3, iter_names=None, c0=0):
        """steps: list of (label, kind), kind in {'calc', 'io', 'hs'} (calc uses col).
        c0: number of the first step label (1 for Catapult c-steps). Page(name, title, note) leaves
        the first free y in self.y. Returns the y below the section."""
        self.text(x, y, 2400, 22, title, fs=12, bold=True)
        self.text(x, y + 20, 2400, 20, note, fs=10)
        y += 44
        n = len(steps)
        total = n + ii * (iters - 1)
        # clock ruler
        self.rect(x, y, CLW, 22, 'clock', 'ext', bold=True, fs=9)
        for t in range(total):
            self.rect(x + CLW + t * CW, y, CW, 22, 't%d' % t, 'ext', fs=9)
        y += 22
        names = iter_names or ['iteration i', 'iteration i+1', 'iteration i+2']
        for k in range(iters):
            yy = y + k * CH
            self.rect(x, yy, CLW, CH, names[k], col, bold=True, fs=10)
            x0 = x + CLW + k * ii * CW
            for s, (label, kind) in enumerate(steps):
                c = col if kind == 'calc' else kind
                self.rect(x0 + s * CW, yy, CW, CH, 'c%d: %s' % (s + c0, label), c, fs=9)
        return y + iters * CH + 30

    def xml(self, idx):
        return ('<diagram id="p%d" name="%s"><mxGraphModel adaptiveColors="auto" grid="1" gridSize="10" '
                'page="0"><root><mxCell id="0"/><mxCell id="1" parent="0"/>%s</root></mxGraphModel></diagram>'
                % (idx, html.escape(self.name), ''.join(self.cells)))


def write(path, pages):
    with open(path, 'w') as f:
        f.write('<mxfile host="drawio" version="24.0.0">')
        for i, pg in enumerate(pages):
            f.write(pg.xml(i))
        f.write('</mxfile>\n')
    # well-formedness check
    import xml.etree.ElementTree as ET
    ET.parse(path)
    print('[drawio_pipe] wrote %s (%d pages)' % (path, len(pages)))
