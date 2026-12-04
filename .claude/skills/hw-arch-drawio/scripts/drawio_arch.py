#!/usr/bin/env python3
"""Small draw.io writer for hardware architecture / block diagrams.

Conventions (see ../SKILL.md):
  block kinds (fill color, same on every page)
    ctrl : FSM, controller, scheduler            orange
    dp   : datapath, arithmetic                  blue
    mem  : RAM, ROM, FIFO, register file         green, cylinder
    bus  : bus interface, protocol engine, CSR   purple
    ext  : outside the design (PS, DDR, host)    gray
    grp  : container (module boundary)           no fill, dashed outline
  line kinds
    data   : bold solid (strokeWidth 3)   payload data
    ctrl   : thin solid (strokeWidth 1)   control, handshake, address, enable
    status : thin dashed                  status, flags, sideband, optional path
  ports: an arrow crossing the module boundary with the port name (and width).

Labels are HTML: use <br> for line breaks, write literal '<' '>' as &lt; &gt;.
Edges connect boxes by id, so they stay attached when a box moves.
"""
import html

KIND = {   # name: (fill, stroke, extra style)
    'ctrl': ('#ffe6cc', '#d79b00', 'rounded=1;arcSize=8;'),
    'dp':   ('#dae8fc', '#6c8ebf', 'rounded=0;'),
    'mem':  ('#d5e8d4', '#82b366', 'shape=cylinder3;boundedLbl=1;size=10;'),
    'bus':  ('#e1d5e7', '#9673a6', 'rounded=0;'),
    'ext':  ('#f5f5f5', '#666666', 'rounded=0;'),
    'grp':  ('none',    '#666666', 'rounded=0;dashed=1;verticalAlign=top;fontStyle=1;'),
    'note': ('#fff9e0', '#d6b656', 'shape=note;size=12;align=left;spacingLeft=6;'),
}
LINE = {   # name: style
    'data':   'strokeWidth=3;strokeColor=#1a1a1a;',
    'ctrl':   'strokeWidth=1;strokeColor=#1a1a1a;',
    'status': 'strokeWidth=1;strokeColor=#555555;dashed=1;dashPattern=6 4;',
}
SIDE = {'l': (0.0, 0.5), 'r': (1.0, 0.5), 't': (0.5, 0.0), 'b': (0.5, 1.0)}


def _pt(side, frac):
    """side 'l','r','t','b' and a fraction along that side (0..1) -> (x, y) in 0..1."""
    x, y = SIDE[side]
    if frac is None:
        return x, y
    return (x, frac) if side in 'lr' else (frac, y)


class Page:
    def __init__(self, name, title=None, note=None):
        self.name = name
        self.cells = []
        self.n = 2
        self.geo = {}
        if title:
            self.text(20, 10, 1600, 26, title, fs=16, bold=True)
        if note:
            self.text(20, 38, 1600, 20, note, fs=11)

    def nid(self):
        self.n += 1
        return 'a%d' % self.n

    # ------------------------------------------------------------------ vertices
    def box(self, x, y, w, h, text, kind='dp', fs=11, bold=False):
        """One block. Returns its id (use it in edge())."""
        f, s, extra = KIND[kind]
        i = self.nid()
        style = ('%swhiteSpace=wrap;html=1;fillColor=%s;strokeColor=%s;fontSize=%d;spacing=4;%s'
                 % (extra, f, s, fs, 'fontStyle=1;' if bold else ''))
        self.cells.append('<mxCell id="%s" value="%s" style="%s" vertex="1" parent="1">'
                          '<mxGeometry x="%d" y="%d" width="%d" height="%d" as="geometry"/></mxCell>'
                          % (i, html.escape(text), style, x, y, w, h))
        self.geo[i] = (x, y, w, h)
        return i

    def group(self, x, y, w, h, text, align='center'):
        """Module boundary: dashed outline with the module name at the top (align 'left' keeps it clear of
        ports on the top side). Draw it before its contents."""
        i = self.box(x, y, w, h, text, 'grp', fs=12)
        if align != 'center':
            self.cells[-1] = self.cells[-1].replace('verticalAlign=top;', 'verticalAlign=top;align=%s;spacingLeft=8;' % align)
        return i

    def text(self, x, y, w, h, text, fs=11, bold=False, align='left'):
        style = 'text;html=1;whiteSpace=wrap;align=%s;verticalAlign=top;fontSize=%d;%s' % (
            align, fs, 'fontStyle=1;' if bold else '')
        self.cells.append('<mxCell id="%s" value="%s" style="%s" vertex="1" parent="1">'
                          '<mxGeometry x="%d" y="%d" width="%d" height="%d" as="geometry"/></mxCell>'
                          % (self.nid(), html.escape(text), style, x, y, w, h))

    def note(self, x, y, w, h, text):
        return self.box(x, y, w, h, text, 'note', fs=10)

    # ------------------------------------------------------------------ edges
    def edge(self, src, dst, label='', kind='data', s='r', t='l', sf=None, tf=None, pts=None, both=False,
             lpos=0.0, ldy=-9):
        """Arrow from box src to box dst.
        s, t   : side of src / dst ('l','r','t','b'); sf, tf: fraction along that side (0..1).
        pts    : list of (x, y) waypoints for the orthogonal route.
        both   : arrowheads on both ends (bidirectional bus).
        lpos   : label position along the edge (-1 source .. 1 target), ldy: label y offset."""
        ex, ey = _pt(s, sf)
        nx, ny = _pt(t, tf)
        style = ('edgeStyle=orthogonalEdgeStyle;rounded=0;html=1;endArrow=block;endFill=1;jumpStyle=arc;jumpSize=8;%s'
                 'exitX=%.3f;exitY=%.3f;exitDx=0;exitDy=0;entryX=%.3f;entryY=%.3f;entryDx=0;entryDy=0;'
                 'fontSize=10;labelBackgroundColor=default;%s'
                 % (LINE[kind], ex, ey, nx, ny, 'startArrow=block;startFill=1;' if both else ''))
        wp = ''
        if pts:
            wp = '<Array as="points">%s</Array>' % ''.join('<mxPoint x="%d" y="%d"/>' % p for p in pts)
        self.cells.append('<mxCell id="%s" value="%s" style="%s" edge="1" parent="1" source="%s" target="%s">'
                          '<mxGeometry x="%.2f" y="%d" relative="1" as="geometry">%s</mxGeometry></mxCell>'
                          % (self.nid(), html.escape(label), style, src, dst, lpos, ldy, wp))

    def port(self, box, name, side='l', frac=None, kind='data', out=False, length=70, to=None, pts=None):
        """Port on the boundary of a box: an arrow from / to free space with the port name.
        out=False: input (arrow into the box). out=True: output (arrow leaving the box).
        to  : (x, y) of the free end instead of side + length (a port of an inner block that leaves the
              enclosing boundary).
        pts : waypoints, listed from the box outward to the free end (also for inputs)."""
        x, y, w, h = self.geo[box]
        fx, fy = _pt(side, frac)
        px, py = x + fx * w, y + fy * h
        dx, dy = {'l': (-length, 0), 'r': (length, 0), 't': (0, -length), 'b': (0, length)}[side]
        ox, oy = to if to else (px + dx, py + dy)
        wp = ''
        if pts:
            seq = pts if out else list(reversed(pts))
            wp = '<Array as="points">%s</Array>' % ''.join('<mxPoint x="%d" y="%d"/>' % q for q in seq)
            style_route = 'edgeStyle=orthogonalEdgeStyle;jumpStyle=arc;jumpSize=8;'
        else:
            style_route = ''
        style = style_route + 'html=1;endArrow=block;endFill=1;rounded=0;%sfontSize=10;labelBackgroundColor=default;' % LINE[kind]
        if out:
            geo = ('<mxPoint x="%d" y="%d" as="targetPoint"/>' % (ox, oy))
            ends = 'source="%s"' % box
            style += 'exitX=%.3f;exitY=%.3f;exitDx=0;exitDy=0;' % (fx, fy)
        else:
            geo = ('<mxPoint x="%d" y="%d" as="sourcePoint"/>' % (ox, oy))
            ends = 'target="%s"' % box
            style += 'entryX=%.3f;entryY=%.3f;entryDx=0;entryDy=0;' % (fx, fy)
        self.cells.append('<mxCell id="%s" value="%s" style="%s" edge="1" parent="1" %s>'
                          '<mxGeometry y="-9" relative="1" as="geometry">%s%s</mxGeometry></mxCell>'
                          % (self.nid(), html.escape(name), style, ends, geo, wp))

    # ------------------------------------------------------------------ legend
    def legend(self, x, y):
        """Standard legend: block kinds and line kinds. Put one on every page."""
        self.text(x, y, 200, 18, 'Legend', fs=11, bold=True)
        yy = y + 22
        for kind, name in (('ctrl', 'control / FSM'), ('dp', 'datapath'), ('mem', 'memory'),
                           ('bus', 'bus / interface'), ('ext', 'external')):
            self.box(x, yy, 90, 30 if kind != 'mem' else 36, name, kind, fs=9)
            yy += 36 if kind != 'mem' else 42
        for kind, name in (('data', 'data (bold)'), ('ctrl', 'control (thin)'), ('status', 'status / sideband (dashed)')):
            a = self.nid()
            self.cells.append('<mxCell id="%s" value="%s" style="html=1;endArrow=block;endFill=1;%sfontSize=9;align=left;'
                              'labelPosition=right;" edge="1" parent="1"><mxGeometry relative="1" as="geometry">'
                              '<mxPoint x="%d" y="%d" as="sourcePoint"/><mxPoint x="%d" y="%d" as="targetPoint"/>'
                              '</mxGeometry></mxCell>' % (a, '', LINE[kind], x, yy + 8, x + 50, yy + 8))
            self.text(x + 56, yy, 170, 18, name, fs=9)
            yy += 20
        return yy

    def xml(self, idx):
        return ('<diagram id="p%d" name="%s"><mxGraphModel adaptiveColors="auto" grid="1" gridSize="10" '
                'page="0"><root><mxCell id="0"/><mxCell id="1" parent="0"/>%s</root></mxGraphModel></diagram>'
                % (idx, html.escape(self.name), ''.join(self.cells)))


def _check_labels(pages):
    import re
    for pg in pages:
        for c in pg.cells:
            for m in re.finditer(r'&lt;(/?)([A-Za-z_][\w ]*)&gt;', c):
                if m.group(2).split()[0].lower() not in ('br', 'b', 'i', 'u', 'sub', 'sup', 'font', 'span', 'div'):
                    print('[drawio] WARNING page %r: "<%s>" in a label is read as an HTML tag and disappears; '
                          'write &lt;%s&gt;' % (pg.name, m.group(2), m.group(2)))


def write(path, pages):
    _check_labels(pages)
    with open(path, 'w') as f:
        f.write('<mxfile host="drawio" version="24.0.0">')
        for i, pg in enumerate(pages):
            f.write(pg.xml(i))
        f.write('</mxfile>\n')
    import xml.etree.ElementTree as ET
    ET.parse(path)   # well-formedness check
    print('[drawio_arch] wrote %s (%d pages)' % (path, len(pages)))
