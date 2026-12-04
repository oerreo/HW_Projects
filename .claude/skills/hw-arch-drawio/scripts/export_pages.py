#!/usr/bin/env python3
"""Export every page of a .drawio file.

  export_pages.py <file.drawio> <out dir> [--fmt svg|png] [--pages 1,3] [--max_px 2000]

svg: one <base>_p<N>.svg per page (commit these next to the .drawio).
png: preview for a visual check with Read; scale chosen so the long side stays within max_px.
Uses drawio-cli (~/bin/drawio-cli: /usr/bin/drawio headless). Pages are 1-based.
Prints one line per page: index, page name, output file.
"""
import argparse
import os
import subprocess
import xml.etree.ElementTree as ET

ap = argparse.ArgumentParser()
ap.add_argument('drawio')
ap.add_argument('out_dir')
ap.add_argument('--fmt', default='png', choices=['svg', 'png'])
ap.add_argument('--pages', default='')
ap.add_argument('--max_px', type=int, default=2000)
args = ap.parse_args()

pages = ET.parse(args.drawio).getroot().findall('diagram')
sel = [int(x) for x in args.pages.split(',') if x] or list(range(1, len(pages) + 1))
os.makedirs(args.out_dir, exist_ok=True)
base = os.path.splitext(os.path.basename(args.drawio))[0]
bad = 0
for i in sel:
    d = pages[i - 1]
    w = h = 0
    for c in d.iter('mxCell'):
        g = c.find('mxGeometry')
        if c.get('vertex') and g is not None and g.get('width'):
            w = max(w, float(g.get('x', 0)) + float(g.get('width')))
            h = max(h, float(g.get('y', 0)) + float(g.get('height')))
    out = os.path.join(args.out_dir, '%s_p%d.%s' % (base, i, args.fmt))
    cmd = ['drawio-cli', '-x', '-f', args.fmt, '-p', str(i), '-o', out, args.drawio]
    if args.fmt == 'svg':
        cmd[1:1] = ['--embed-svg-fonts', 'false']   # embedded fonts make each page 0.5..2 MB
    scale = ''
    if args.fmt == 'png':
        long_side = max(w, h, 1)
        scale = 2 if long_side * 2 <= args.max_px else max(0.5, round(args.max_px / long_side, 2))
        cmd[4:4] = ['-s', str(scale)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    ok = os.path.isfile(out) and r.returncode == 0
    bad += not ok
    print('%d  %-44s %s %s%s' % (i, d.get('name'), scale, out, '' if ok else '  FAILED: ' + r.stderr[-200:]))
raise SystemExit(1 if bad else 0)
