"""Rebuild the bundled type icons with python3 fonts/generate.py and fontTools."""
from pathlib import Path

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path

# Original outlines on a 16-unit grid. Keys match the characters in icons.lua.
icons = {
    "tag": "M1 2H8L15 9L9 15L1 7Z M3 4V6H5V4Z",
    "function": "M2 6H6L6.3 4Q6.8 1 10 1H13L12.6 3H10Q8.6 3 8.3 4.5L8 6H12L11.6 8H7.6L7 12Q6.5 15 3.5 15H1L1.4 13H3.5Q4.7 13 5 11.5L5.6 8H1.6Z",
    "method": "M1 5L8 1L15 5L8 9Z M1 7L7 10.5V15L1 11.5Z M15 7V11.5L9 15V10.5Z",
    "class": "M5 1H11V7H5Z M1 9H7V15H1Z M9 9H15V15H9Z",
    "variable": "M1 3H5V5H3V11H5V13H1Z M11 3H15V13H11V11H13V5H11Z M5 6H11V10H5Z",
    "local": "M2 2H4V10H10L8 8L9.5 6.5L14 11L9.5 15.5L8 14L10 12H2Z",
    "parameter": "M5 1L6.5 2.5Q.5 8 6.5 13.5L5 15Q-3 8 5 1Z M11 1Q19 8 11 15L9.5 13.5Q15.5 8 9.5 2.5Z M6 6H10V10H6Z",
    "field": "M1 5L8 1L15 5L8 9Z M1 8L8 12L15 8V11L8 15L1 11Z",
    "property": "M1 4H4V2H6V8H4V6H1Z M8 4H15V6H8Z M1 10H8V12H1Z M10 8H12V10H15V12H12V14H10Z",
    "constant": "M2 6H4V5Q4 1 8 1Q12 1 12 5V6H14V14H2Z M6 6H10V5Q10 3 8 3Q6 3 6 5Z M7 8V12H9V8Z",
    "module": "M1 2H7L9 4H15V6H1Z M1 8H15V14H1Z",
    "type": "M1 2H15V7H13V4H9V12H11V14H5V12H7V4H3V7H1Z",
    "interface": "M5 1H11V5H9V7H14V10H16V15H10V10H12V9H4V10H6V15H0V10H2V7H7V5H5Z",
    "enum": "M1 2H4V5H1Z M6 2H15V5H6Z M1 7H4V10H1Z M6 7H13V10H6Z M1 12H4V15H1Z M6 12H11V15H6Z",
    "keyword": "M1 8Q1 4 5 4Q8 4 9 7H15V12H13V9H12V11H10V9H9Q8 12 5 12Q1 12 1 8Z M4 7V9H6V7Z",
    "file": "M3 1H9L14 6V15H3Z M9 3V7H13Z M5 9V10.5H12V9Z M5 12V13.5H10V12Z",
    "macro": "M5 1H7L6.5 5H10L10.5 1H12.5L12 5H15V7H11.75L11.5 9H14V11H11.25L10.75 15H8.75L9.25 11H5.75L5.25 15H3.25L3.75 11H1V9H4L4.25 7H2V5H4.5Z M6.25 7L6 9H9.5L9.75 7Z",
    "event": "M8 1H14L9 7H14L4 16L7 9H2Z",
    "struct": "M6 1V3H5Q4 3 4 4V6Q4 8 2.5 8Q4 8 4 10V12Q4 13 5 13H6V15H5Q2 15 2 12V10Q2 9 0 9V7Q2 7 2 6V4Q2 1 5 1Z M10 1H11Q14 1 14 4V6Q14 7 16 7V9Q14 9 14 10V12Q14 15 11 15H10V13H11Q12 13 12 12V10Q12 8 13.5 8Q12 8 12 6V4Q12 3 11 3H10Z",
}


def build():
    font = FontBuilder(1024, isTTF=True)
    font.font.recalcTimestamp = False
    font.font["head"].created = font.font["head"].modified = 3848601600
    glyphs, metrics, codes = {}, {}, {}
    for i, (name, path) in enumerate({".notdef": "", **icons}.items()):
        pen = TTGlyphPen(None)
        parse_path(path, TransformPen(pen, (64, 0, 0, -64, 0, 832)))
        glyphs[name] = pen.glyph()
        metrics[name] = (1024, min((p[0] for p in glyphs[name].coordinates), default=0))
        if i:
            codes[0xE000 + i - 1] = name
    font.setupGlyphOrder(list(glyphs))
    font.setupCharacterMap(codes)
    font.setupGlyf(glyphs)
    font.setupHorizontalMetrics(metrics)
    font.setupHorizontalHeader(ascent=832, descent=-192)
    font.setupNameTable(dict(familyName="Ctags Symbols", styleName="Regular"))
    font.setupOS2(sTypoAscender=832, sTypoDescender=-192, usWinAscent=832, usWinDescent=192)
    font.setupPost()
    font.save(Path(__file__).with_name("symbols.ttf"))


if __name__ == "__main__":
    build()
