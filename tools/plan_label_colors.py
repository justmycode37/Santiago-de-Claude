#!/usr/bin/env python3
"""The colour each line label of a network plan stands on.

Most Swiss network plans ("Liniennetzplan") are vector PDFs whose line numbers are real text on a box in the
line's colour. This reads every short label of a page and the colour around it, to fill in
tools/line-colors-official.json (docs/line-colours.md). It needs MuPDF's mutool for the two inputs:

  mutool draw -F stext -o text.xml plan.pdf 1     # the page's text, with where each piece is
  mutool draw -r 288 -o page.ppm plan.pdf 1       # the page as a picture; 288 dpi is 4 pixels to a PDF point
  python3 tools/plan_label_colors.py text.xml page.ppm 4

  20 {'#85003F text #ffffff size 8.5': 3}         # three labels "20", white on #85003F

Zone numbers and other numbers of the plan come out too (larger, on a pale background): tell them apart. What it
cannot read: labels drawn as outlines instead of text (sample the legend's boxes in the picture), a line whose
colour is only its stroke, a plan that is a scan. A PDF with an sRGB profile can render saturated colours a few
dozen steps off; `mutool draw -F trace` has the numbers as the PDF writes them.

Usage: plan_label_colors.py TEXT.xml PAGE.ppm SCALE [REGEX of the labels to read]
"""
import collections
import re
import sys
import xml.etree.ElementTree as ET

DEFAULT = r'^(\d{1,3}[A-Z]?|[A-Z]{1,2}\d{1,3}|[a-z]\d)$'  # 9, 160, 3A, S7, M71, m2


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    xml, ppm, scale = sys.argv[1], sys.argv[2], float(sys.argv[3])
    wanted = re.compile(sys.argv[4] if len(sys.argv) > 4 else DEFAULT)
    with open(ppm, 'rb') as f:
        if f.readline().strip() != b'P6':
            sys.exit('the picture must be a binary PPM (mutool draw -o page.ppm)')
        line = f.readline()
        while line.startswith(b'#'):
            line = f.readline()
        width, height = map(int, line.split())
        f.readline()  # the largest value, 255
        pixels = f.read()

    def at(x, y):
        i = (y * width + x) * 3
        return pixels[i], pixels[i + 1], pixels[i + 2]

    found = collections.defaultdict(collections.Counter)
    for label in ET.parse(xml).getroot().iter('line'):
        text = label.get('text', '').strip()
        if not wanted.match(text):
            continue
        x0, y0, x1, y1 = [float(v) * scale for v in label.get('bbox').split()]
        char = label.find('.//char')
        ink = char.get('color') if char is not None else ''
        size = label.find('font').get('size')
        # the box the label stands on: the text's own and a little around it, without the colour of the glyphs
        margin = (y1 - y0) * 0.18
        around = collections.Counter()
        for y in range(int(y0 - margin), int(y1 + margin)):
            for x in range(int(x0 - margin), int(x1 + margin)):
                if 0 <= x < width and 0 <= y < height:
                    around[at(x, y)] += 1
        ink_rgb = tuple(int(ink[i:i + 2], 16) for i in (1, 3, 5)) if ink else None
        ground = [c for c, _ in around.most_common(6) if not ink_rgb or max(abs(a - b) for a, b in zip(c, ink_rgb)) > 40]
        if ground:
            found[text]['#%02X%02X%02X' % ground[0] + f' text {ink} size {size}'] += 1

    def order(label):
        m = re.match(r'([A-Za-z]*)(\d+)', label)
        return (m.group(1), int(m.group(2))) if m else (label, 0)

    for text in sorted(found, key=order):
        print(text, dict(found[text]))


if __name__ == '__main__':
    main()
