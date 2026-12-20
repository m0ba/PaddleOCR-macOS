#!/usr/bin/env python3
"""Export a PaddleOCR result to Word (.docx) or PDF.

The document content is parsed by ``doc_render.markdown_to_html_fragment`` and
then re-flowed with the local document-font convention:
  * Chinese -> Songti (宋体)
  * Latin letters / digits -> Times New Roman
Both font attributes are written on every Word run so character-set fallback
never jumps to an unrelated theme font.
"""
from __future__ import annotations

import argparse
import base64
import html
import io
import re
import sys
from html.parser import HTMLParser
from pathlib import Path
from xml.sax.saxutils import escape as xml_escape

import doc_render

WEST_FONT = "Times New Roman"
EAST_FONT = "宋体"
ACCENT = "#0A6CFF"
INK = "#1D1D1F"
MUTED = "#66666F"
GRID = "#D9DEE8"
HEADER_BG = "#EEF3FB"
VOID_TAGS = {"br", "img", "hr", "meta", "link", "input", "source"}


class Node:
    __slots__ = ("tag", "attrs", "children")

    def __init__(self, tag: str, attrs: dict[str, str] | None = None):
        self.tag = tag
        self.attrs = attrs or {}
        self.children: list[Node | str] = []


class TreeBuilder(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.root = Node("root")
        self.stack: list[Node] = [self.root]

    def handle_starttag(self, tag: str, attrs) -> None:
        node = Node(tag.lower(), {k.lower(): (v or "") for k, v in attrs})
        self.stack[-1].children.append(node)
        if node.tag not in VOID_TAGS:
            self.stack.append(node)

    def handle_startendtag(self, tag: str, attrs) -> None:
        node = Node(tag.lower(), {k.lower(): (v or "") for k, v in attrs})
        self.stack[-1].children.append(node)

    def handle_endtag(self, tag: str) -> None:
        tag = tag.lower()
        for i in range(len(self.stack) - 1, 0, -1):
            if self.stack[i].tag == tag:
                del self.stack[i:]
                return

    def handle_data(self, data: str) -> None:
        if data:
            self.stack[-1].children.append(data)


def build_tree(fragment: str) -> Node:
    parser = TreeBuilder()
    parser.feed(fragment)
    parser.close()
    return parser.root


def text_content(node: Node | str) -> str:
    if isinstance(node, str):
        return node
    if node.tag == "br":
        return "\n"
    return "".join(text_content(c) for c in node.children)


def has_class(node: Node, name: str) -> bool:
    return name in node.attrs.get("class", "").split()


def inline_runs(node: Node | str, bold: bool = False, italic: bool = False, out=None):
    if out is None:
        out = []
    if isinstance(node, str):
        out.append((node, bold, italic))
        return out
    tag = node.tag
    if tag == "br":
        out.append(("\n", bold, italic))
        return out
    if tag == "img":
        alt = node.attrs.get("alt", "")
        if alt:
            out.append((f"[{alt}]", bold, italic))
        return out
    child_bold = bold or tag in ("strong", "b", "th")
    child_italic = italic or tag in ("em", "i")
    for child in node.children:
        inline_runs(child, child_bold, child_italic, out)
    return out


def normalize_runs(runs: list[tuple[str, bool, bool]]) -> list[tuple[str, bool, bool]]:
    cleaned: list[tuple[str, bool, bool]] = []
    for text, bold, italic in runs:
        text = re.sub(r"[ \t\r\f\v]+", " ", text)
        if not text:
            continue
        if cleaned and cleaned[-1][1] == bold and cleaned[-1][2] == italic:
            cleaned[-1] = (cleaned[-1][0] + text, bold, italic)
        else:
            cleaned.append((text, bold, italic))
    # Trim outer whitespace/newlines.
    while cleaned and not cleaned[0][0].strip():
        cleaned.pop(0)
    while cleaned and not cleaned[-1][0].strip():
        cleaned.pop()
    if cleaned:
        t, b, i = cleaned[0]
        cleaned[0] = (t.lstrip(), b, i)
        t, b, i = cleaned[-1]
        cleaned[-1] = (t.rstrip(), b, i)
    return [(t, b, i) for t, b, i in cleaned if t]


def block_runs(node: Node, bold: bool = False) -> list[tuple[str, bool, bool]]:
    return normalize_runs(inline_runs(node, bold=bold))


def _is_cjk_char(ch: str) -> bool:
    o = ord(ch)
    return (
        0x2E80 <= o <= 0x9FFF
        or 0x3400 <= o <= 0x4DBF
        or 0xF900 <= o <= 0xFAFF
        or 0x20000 <= o <= 0x2FA1F
        or 0x2000 <= o <= 0x2BFF   # punctuation, arrows, bullets, currency
        or 0x3000 <= o <= 0x303F
        or 0xFE30 <= o <= 0xFE4F
        or 0xFF00 <= o <= 0xFFEF
        or 0x1F000 <= o <= 0x1FAFF
    )


def _is_cjk(ch: str) -> bool:
    # Treat any non-ASCII character as Chinese/symbol and render it with Songti.
    return ord(ch) > 0x7F or _is_cjk_char(ch)


def _parse_percent(style: str) -> float | None:
    m = re.search(r"width\s*:\s*(\d+(?:\.\d+)?)\s*%", style or "")
    return float(m.group(1)) if m else None


def _decode_image(node: Node, base_dir: Path) -> tuple[bytes | None, float | None, str]:
    """Return (raw bytes, width percent, missing label)."""
    pct = _parse_percent(node.attrs.get("style", ""))
    src = node.attrs.get("src", "").strip()
    if src.startswith("data:") and ";base64," in src:
        try:
            b64 = src.split(";base64,", 1)[1]
            return base64.b64decode(b64), pct, ""
        except Exception:
            return None, pct, src[:100]
    if src:
        try:
            candidate = (base_dir / src).resolve()
            candidate.relative_to(base_dir.resolve())
            if candidate.is_file():
                return candidate.read_bytes(), pct, ""
        except Exception:
            pass
    return None, pct, src or "图片"


def _figure_parts(node: Node, base_dir: Path) -> tuple[bytes | None, float | None, str]:
    for child in node.children:
        if isinstance(child, Node):
            if child.tag == "img":
                return _decode_image(child, base_dir)
            if has_class(child, "missing-image"):
                raw = text_content(child).strip()
                return None, None, raw
            found = _figure_parts(child, base_dir)
            if found[0] is not None or found[2]:
                return found
    return None, None, "图片"


def _table_rows(node: Node) -> list[list[Node]]:
    rows: list[list[Node]] = []

    def walk(n: Node) -> None:
        if n.tag == "tr":
            cells = [c for c in n.children if isinstance(c, Node) and c.tag in ("th", "td")]
            if cells:
                rows.append(cells)
            return
        for c in n.children:
            if isinstance(c, Node):
                walk(c)

    walk(node)
    return rows


def _walk_blocks(root: Node):
    """Yield top-level block nodes from the fragment."""
    for child in root.children:
        if isinstance(child, Node):
            yield child
        else:
            if child.strip():
                yield Node("p")


# ---------------------------------------------------------------------------
# Word (.docx)
# ---------------------------------------------------------------------------

def build_docx(tree: Node, base_dir: Path, output: Path, *, engine: str, pages: int, elapsed: float, title: str) -> None:
    from docx import Document
    from docx.enum.table import WD_ALIGN_VERTICAL, WD_TABLE_ALIGNMENT
    from docx.enum.text import WD_ALIGN_PARAGRAPH
    from docx.oxml import OxmlElement
    from docx.oxml.ns import qn
    from docx.shared import Cm, Mm, Pt, RGBColor

    def rf_fonts(rpr) -> None:
        rfonts = rpr.get_or_add_rFonts()
        rfonts.set(qn("w:ascii"), WEST_FONT)
        rfonts.set(qn("w:hAnsi"), WEST_FONT)
        rfonts.set(qn("w:cs"), WEST_FONT)
        rfonts.set(qn("w:eastAsia"), EAST_FONT)

    def set_run(run, size: float = 10.5, bold: bool = False, italic: bool = False, color: str | None = None) -> None:
        run.font.name = WEST_FONT
        run.font.size = Pt(size)
        run.bold = bool(bold)
        run.italic = bool(italic)
        if color:
            run.font.color.rgb = RGBColor.from_string(color.lstrip("#"))
        rf_fonts(run._element.get_or_add_rPr())

    def add_runs(paragraph, runs, *, size: float = 10.5, force_bold: bool = False, color: str | None = None) -> None:
        for text, bold, italic in runs:
            pieces = text.split("\n")
            for index, piece in enumerate(pieces):
                if index > 0:
                    paragraph.add_run().add_break()
                if piece:
                    run = paragraph.add_run(piece)
                    set_run(run, size=size, bold=bold or force_bold, italic=italic, color=color)

    def set_cell_shading(cell, fill: str) -> None:
        tc_pr = cell._tc.get_or_add_tcPr()
        shd = OxmlElement("w:shd")
        shd.set(qn("w:val"), "clear")
        shd.set(qn("w:color"), "auto")
        shd.set(qn("w:fill"), fill.lstrip("#"))
        tc_pr.append(shd)

    def add_bottom_border(paragraph, color: str = "#D9DEE8", sz: int = 6) -> None:
        p_pr = paragraph._p.get_or_add_pPr()
        p_bdr = OxmlElement("w:pBdr")
        bottom = OxmlElement("w:bottom")
        bottom.set(qn("w:val"), "single")
        bottom.set(qn("w:sz"), str(sz))
        bottom.set(qn("w:space"), "1")
        bottom.set(qn("w:color"), color.lstrip("#"))
        p_bdr.append(bottom)
        p_pr.append(p_bdr)

    doc = Document()
    section = doc.sections[0]
    section.page_width = Mm(210)
    section.page_height = Mm(297)
    section.top_margin = Mm(19)
    section.bottom_margin = Mm(18)
    section.left_margin = Mm(20)
    section.right_margin = Mm(20)
    usable_cm = 17.0

    # Default document font with both Western and East Asian attributes.
    normal = doc.styles["Normal"]
    normal.font.name = WEST_FONT
    normal.font.size = Pt(10.5)
    rf_fonts(normal.element.get_or_add_rPr())
    normal.paragraph_format.line_spacing = 1.55
    normal.paragraph_format.space_after = Pt(5)

    # Slight footer: engine + metadata.
    footer_p = section.footer.paragraphs[0]
    footer_p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    footer_text = f"PaddleOCR-VL · 本地解析"
    if pages:
        footer_text += f" · {pages} 页"
    if elapsed:
        footer_text += f" · {elapsed:.1f} 秒"
    footer_run = footer_p.add_run(footer_text)
    set_run(footer_run, size=8, color=MUTED)

    heading_sizes = {1: 18, 2: 14.5, 3: 12.5, 4: 11.5, 5: 11, 6: 10.5}
    empty = True

    for node in _walk_blocks(tree):
        tag = node.tag
        if tag in ("h1", "h2", "h3", "h4", "h5", "h6"):
            level = int(tag[1])
            runs = block_runs(node, bold=True)
            if not runs:
                continue
            p = doc.add_paragraph()
            pf = p.paragraph_format
            pf.keep_with_next = True
            pf.space_before = Pt(10 if level == 1 else 8)
            pf.space_after = Pt(5)
            pf.line_spacing = 1.2
            add_runs(p, runs, size=heading_sizes[level], force_bold=True, color=INK)
            empty = False
        elif tag in ("p", "div") and not tag == "div" or (tag == "div" and not any(
                has_class(node, c) for c in ("bullet-row", "num-row", "table-wrap"))):
            if has_class(node, "bullet-row") or has_class(node, "num-row") or has_class(node, "table-wrap"):
                pass
            runs = block_runs(node)
            if runs:
                p = doc.add_paragraph()
                p.paragraph_format.space_after = Pt(5)
                if has_class(node, "center-text") or has_class(node, "center-title"):
                    p.alignment = WD_ALIGN_PARAGRAPH.CENTER
                add_runs(p, runs, size=10.5)
                empty = False
        elif tag == "div" and has_class(node, "bullet-row"):
            spans = [c for c in node.children if isinstance(c, Node) and c.tag == "span"]
            mark = next((text_content(s) for s in spans if has_class(s, "mark")), "•")
            body = next((s for s in spans if has_class(s, "bullet-text")), node)
            runs = block_runs(body)
            p = doc.add_paragraph()
            p.paragraph_format.left_indent = Pt(15)
            p.paragraph_format.first_line_indent = Pt(-15)
            p.paragraph_format.space_after = Pt(2)
            p.paragraph_format.line_spacing = 1.45
            marker = p.add_run(f"{mark} ")
            set_run(marker, size=10.5, bold=True, color=ACCENT)
            add_runs(p, runs, size=10.5)
            empty = False
        elif tag == "div" and has_class(node, "num-row"):
            spans = [c for c in node.children if isinstance(c, Node) and c.tag == "span"]
            num = next((text_content(s).strip() for s in spans if has_class(s, "num-badge")), "")
            body = next((s for s in spans if has_class(s, "num-text")), node)
            p = doc.add_paragraph()
            p.paragraph_format.left_indent = Pt(19)
            p.paragraph_format.first_line_indent = Pt(-19)
            p.paragraph_format.space_after = Pt(2)
            p.paragraph_format.line_spacing = 1.45
            if num:
                marker = p.add_run(f"{num}. ")
                set_run(marker, size=10.5, bold=True, color=ACCENT)
            add_runs(p, block_runs(body), size=10.5)
            empty = False
        elif tag == "blockquote":
            p = doc.add_paragraph()
            p.paragraph_format.left_indent = Pt(12)
            p.paragraph_format.space_after = Pt(5)
            add_runs(p, block_runs(node), size=10.2, color=MUTED)
            empty = False
        elif tag == "hr":
            p = doc.add_paragraph()
            p.paragraph_format.space_before = Pt(2)
            p.paragraph_format.space_after = Pt(6)
            add_bottom_border(p)
            empty = False
        elif tag == "div" and has_class(node, "table-wrap"):
            rows = _table_rows(node)
            if not rows:
                continue
            ncols = max(len(r) for r in rows)
            table = doc.add_table(rows=len(rows), cols=ncols)
            table.style = "Table Grid"
            table.alignment = WD_TABLE_ALIGNMENT.CENTER
            table.autofit = True
            col_width = Cm(usable_cm / ncols)
            for r_idx, row in enumerate(rows):
                for c_idx in range(ncols):
                    cell = table.cell(r_idx, c_idx)
                    cell.width = col_width
                    cell.vertical_alignment = WD_ALIGN_VERTICAL.TOP
                    if c_idx < len(row):
                        cell_node = row[c_idx]
                        runs = block_runs(cell_node, bold=(c_idx == 0 and r_idx == 0))
                    else:
                        runs = []
                    p = cell.paragraphs[0]
                    p.paragraph_format.space_before = Pt(1)
                    p.paragraph_format.space_after = Pt(1)
                    p.paragraph_format.line_spacing = 1.25
                    if runs:
                        add_runs(p, runs, size=8.8, force_bold=(r_idx == 0))
                    else:
                        set_run(p.add_run(""), size=8.8)
                    if r_idx == 0:
                        set_cell_shading(cell, HEADER_BG)
            # Thin trailing separator paragraph so consecutive tables stay readable.
            spacer = doc.add_paragraph()
            spacer.paragraph_format.space_before = Pt(0)
            spacer.paragraph_format.space_after = Pt(4)
            set_run(spacer.add_run(""), size=4)
            empty = False
        elif tag == "figure" and has_class(node, "doc-figure"):
            raw, pct, missing = _figure_parts(node, base_dir)
            p = doc.add_paragraph()
            p.alignment = WD_ALIGN_PARAGRAPH.CENTER
            p.paragraph_format.space_before = Pt(3)
            p.paragraph_format.space_after = Pt(5)
            if raw:
                width_pct = max(12.0, min(100.0, pct)) if pct else 100.0
                width_cm = usable_cm * width_pct / 100.0
                run = p.add_run()
                try:
                    run.add_picture(io.BytesIO(raw), width=Cm(width_cm))
                except Exception:
                    fallback = p.add_run(f"[图片] {missing or '无法嵌入'}")
                    set_run(fallback, size=9, color=MUTED)
            else:
                fallback = p.add_run(f"[图片] {missing}")
                set_run(fallback, size=9, color=MUTED)
            empty = False
        else:
            # Fallback: any unknown block with visible text becomes a paragraph.
            runs = block_runs(node)
            if runs:
                p = doc.add_paragraph()
                add_runs(p, runs, size=10.5)
                empty = False

    if empty:
        p = doc.add_paragraph()
        add_runs(p, [("（没有可识别文字）", False, False)], size=10.5, color=MUTED)

    doc.core_properties.title = title or "PaddleOCR 识别结果"
    doc.core_properties.author = "PaddleOCR"
    doc.save(str(output))


# ---------------------------------------------------------------------------
# PDF (ReportLab)
# ---------------------------------------------------------------------------

def build_pdf(tree: Node, base_dir: Path, output: Path, *, engine: str, pages: int, elapsed: float, title: str) -> None:
    from reportlab.lib import colors
    from reportlab.lib.enums import TA_CENTER, TA_LEFT
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle
    from reportlab.lib.units import cm
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.ttfonts import TTFont
    from reportlab.platypus import (
        HRFlowable,
        Image as RLImage,
        Paragraph,
        SimpleDocTemplate,
        Spacer,
        Table,
        TableStyle,
    )
    from reportlab.lib.utils import ImageReader

    font_dir = Path("/System/Library/Fonts/Supplemental")
    fonts = {
        "TimesNewRoman": font_dir / "Times New Roman.ttf",
        "TimesNewRoman-Bold": font_dir / "Times New Roman Bold.ttf",
        "TimesNewRoman-Italic": font_dir / "Times New Roman Italic.ttf",
        "TimesNewRoman-BoldItalic": font_dir / "Times New Roman Bold Italic.ttf",
    }
    songti = font_dir / "Songti.ttc"
    for name, path in fonts.items():
        pdfmetrics.registerFont(TTFont(name, str(path)))
    songti_regular = TTFont("SongtiSC", str(songti), subfontIndex=6)
    songti_bold = TTFont("SongtiSC-Bold", str(songti), subfontIndex=1)
    pdfmetrics.registerFont(songti_regular)
    pdfmetrics.registerFont(songti_bold)
    # Songti has no glyph for a few OCR symbols such as ▶ and ☑; use the
    # system Apple Symbols face as a per-glyph fallback in the PDF.
    apple_symbols_path = Path("/System/Library/Fonts/Apple Symbols.ttf")
    apple_symbols = None
    if apple_symbols_path.is_file():
        apple_symbols = TTFont("AppleSymbols", str(apple_symbols_path))
        pdfmetrics.registerFont(apple_symbols)

    def _has_glyph(font_obj, ch: str) -> bool:
        return font_obj is not None and ord(ch) in font_obj.face.charToGlyph

    def font_for(ch: str, bold: bool = False, italic: bool = False) -> str:
        o = ord(ch)
        if o <= 0x7F:
            if bold and italic:
                return "TimesNewRoman-BoldItalic"
            if bold:
                return "TimesNewRoman-Bold"
            if italic:
                return "TimesNewRoman-Italic"
            return "TimesNewRoman"
        # CJK ideographs and full-width forms always use Songti.
        if _is_cjk_char(ch) and (0x2E80 <= o <= 0x9FFF or 0xF900 <= o <= 0xFAFF or o >= 0x20000):
            return "SongtiSC-Bold" if bold else "SongtiSC"
        songti_font = songti_bold if bold else songti_regular
        if _has_glyph(songti_font, ch):
            return "SongtiSC-Bold" if bold else "SongtiSC"
        if _has_glyph(apple_symbols, ch):
            return "AppleSymbols"
        if _has_glyph(songti_regular, ch):
            return "SongtiSC"
        return "AppleSymbols" if apple_symbols is not None else ("SongtiSC-Bold" if bold else "SongtiSC")

    def rl_markup(runs: list[tuple[str, bool, bool]], force_bold: bool = False, color: str | None = None) -> str:
        pieces: list[str] = []
        for text, bold, italic in runs:
            bold = bold or force_bold
            buf: list[str] = []
            current: str | None = None
            for ch in text:
                if ch == "\n":
                    if buf and current:
                        pieces.append(f'<font name="{current}">{xml_escape("".join(buf))}</font>')
                        buf = []
                    pieces.append("<br/>")
                    current = None
                    continue
                f = font_for(ch, bold, italic)
                if f != current:
                    if buf and current:
                        pieces.append(f'<font name="{current}">{xml_escape("".join(buf))}</font>')
                        buf = []
                    current = f
                buf.append(ch)
            if buf and current:
                pieces.append(f'<font name="{current}">{xml_escape("".join(buf))}</font>')
        body = "".join(pieces)
        if color:
            body = f'<font color="{color}">{body}</font>'
        return body

    # Styles (CJK word-wrapping handles mixed paragraphs cleanly).
    body_style = ParagraphStyle(
        "PaddleBody", fontName="TimesNewRoman", fontSize=10.5, leading=18,
        textColor=colors.HexColor(INK), spaceAfter=5, wordWrap="CJK", alignment=TA_LEFT,
    )
    muted_style = ParagraphStyle(
        "PaddleMuted", parent=body_style, textColor=colors.HexColor(MUTED),
        fontSize=9.2, leading=15, alignment=TA_CENTER,
    )
    quote_style = ParagraphStyle(
        "PaddleQuote", parent=body_style, leftIndent=12, rightIndent=8,
        textColor=colors.HexColor(MUTED), fontSize=10.0, leading=17, spaceBefore=2, spaceAfter=6,
    )
    table_cell = ParagraphStyle(
        "PaddleCell", fontName="TimesNewRoman", fontSize=8.8, leading=13.5,
        textColor=colors.HexColor(INK), wordWrap="CJK", alignment=TA_LEFT,
        spaceBefore=0, spaceAfter=0,
    )
    heading_styles = {
        1: ParagraphStyle("H1", parent=body_style, fontSize=18, leading=27, spaceBefore=2, spaceAfter=8, keepWithNext=1),
        2: ParagraphStyle("H2", parent=body_style, fontSize=14.5, leading=22, spaceBefore=9, spaceAfter=5, keepWithNext=1),
        3: ParagraphStyle("H3", parent=body_style, fontSize=12.5, leading=19, spaceBefore=7, spaceAfter=4, keepWithNext=1),
        4: ParagraphStyle("H4", parent=body_style, fontSize=11.5, leading=18, spaceBefore=6, spaceAfter=3, keepWithNext=1),
        5: ParagraphStyle("H5", parent=body_style, fontSize=11, leading=17, spaceBefore=5, spaceAfter=3, keepWithNext=1),
        6: ParagraphStyle("H6", parent=body_style, fontSize=10.5, leading=17, spaceBefore=5, spaceAfter=2, keepWithNext=1),
    }

    left_margin = 2.0 * cm
    right_margin = 2.0 * cm
    top_margin = 1.9 * cm
    bottom_margin = 1.9 * cm
    usable_width = A4[0] - left_margin - right_margin

    def make_bullet_style(mark: str):
        bold = True
        return ParagraphStyle(
            "PaddleBullet", parent=body_style, leftIndent=15, bulletIndent=0,
            spaceAfter=2, leading=17,
        ), font_for(mark[:1] or "•", bold=bold), bold

    story: list = []
    empty = True

    for node in _walk_blocks(tree):
        tag = node.tag
        if tag in heading_styles:
            runs = block_runs(node, bold=True)
            if not runs:
                continue
            level = int(tag[1])
            story.append(Paragraph(rl_markup(runs, force_bold=True), heading_styles[level]))
            empty = False
        elif tag == "div" and has_class(node, "bullet-row"):
            spans = [c for c in node.children if isinstance(c, Node) and c.tag == "span"]
            mark = next((text_content(s).strip() for s in spans if has_class(s, "mark")), "•") or "•"
            body = next((s for s in spans if has_class(s, "bullet-text")), node)
            runs = block_runs(body)
            if not runs:
                continue
            st, bfont, bold = make_bullet_style(mark)
            st = ParagraphStyle(st.name, parent=st, bulletFontName=bfont, bulletFontSize=10.5,
                                bulletColor=colors.HexColor(ACCENT))
            story.append(Paragraph(rl_markup(runs), st, bulletText=mark))
            empty = False
        elif tag == "div" and has_class(node, "num-row"):
            spans = [c for c in node.children if isinstance(c, Node) and c.tag == "span"]
            num = next((text_content(s).strip() for s in spans if has_class(s, "num-badge")), "")
            body = next((s for s in spans if has_class(s, "num-text")), node)
            runs = block_runs(body)
            if not runs:
                continue
            mark = f"{num}." if num else "•"
            st, bfont, bold = make_bullet_style(mark)
            st = ParagraphStyle(st.name, parent=st, bulletFontName=bfont, bulletFontSize=10.5,
                                bulletColor=colors.HexColor(ACCENT))
            story.append(Paragraph(rl_markup(runs), st, bulletText=mark))
            empty = False
        elif tag == "blockquote":
            runs = block_runs(node)
            if runs:
                story.append(Paragraph(rl_markup(runs), quote_style))
                empty = False
        elif tag == "hr":
            story.append(HRFlowable(width="100%", thickness=0.6, color=colors.HexColor(GRID), spaceBefore=3, spaceAfter=7))
            empty = False
        elif tag == "div" and has_class(node, "table-wrap"):
            rows = _table_rows(node)
            if not rows:
                continue
            ncols = max(len(r) for r in rows)
            data = []
            for r_idx, row in enumerate(rows):
                cells = []
                for c_idx in range(ncols):
                    if c_idx < len(row):
                        runs = block_runs(row[c_idx], bold=(r_idx == 0))
                        markup = rl_markup(runs, force_bold=(r_idx == 0))
                    else:
                        markup = ""
                    cells.append(Paragraph(markup or " ", table_cell))
                data.append(cells)
            col_w = usable_width / ncols
            t = Table(data, colWidths=[col_w] * ncols, repeatRows=1, hAlign="LEFT")
            ts = [
                ("GRID", (0, 0), (-1, -1), 0.45, colors.HexColor(GRID)),
                ("VALIGN", (0, 0), (-1, -1), "TOP"),
                ("LEFTPADDING", (0, 0), (-1, -1), 4),
                ("RIGHTPADDING", (0, 0), (-1, -1), 4),
                ("TOPPADDING", (0, 0), (-1, -1), 3),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 3),
                ("BACKGROUND", (0, 0), (-1, 0), colors.HexColor(HEADER_BG)),
            ]
            for r_idx in range(1, len(rows)):
                if r_idx % 2 == 0:
                    ts.append(("BACKGROUND", (0, r_idx), (-1, r_idx), colors.HexColor("#FAFBFD")))
            t.setStyle(TableStyle(ts))
            story.append(t)
            story.append(Spacer(1, 6))
            empty = False
        elif tag == "figure" and has_class(node, "doc-figure"):
            raw, pct, missing = _figure_parts(node, base_dir)
            if raw:
                try:
                    reader = ImageReader(io.BytesIO(raw))
                    iw, ih = reader.getSize()
                    width_pct = max(12.0, min(100.0, pct)) if pct else min(100.0, max(25.0, iw / 1000.0 * 100))
                    width = usable_width * width_pct / 100.0
                    height = width * ih / max(1, iw)
                    max_h = 660
                    if height > max_h:
                        width *= max_h / height
                        height = max_h
                    img = RLImage(io.BytesIO(raw), width=width, height=height)
                    img.hAlign = "CENTER"
                    story.append(img)
                    story.append(Spacer(1, 6))
                except Exception:
                    story.append(Paragraph(f"[图片] {html.escape(missing or '无法嵌入')}", muted_style))
            else:
                story.append(Paragraph(f"[图片] {html.escape(missing or '图片')}", muted_style))
            empty = False
        elif tag == "p" or tag == "div" or tag is not None:
            if tag == "div" and (has_class(node, "bullet-row") or has_class(node, "num-row") or has_class(node, "table-wrap")):
                continue
            runs = block_runs(node)
            if not runs:
                continue
            style = body_style
            if has_class(node, "center-text") or has_class(node, "center-title"):
                style = ParagraphStyle("Center", parent=body_style, alignment=TA_CENTER)
            story.append(Paragraph(rl_markup(runs), style))
            empty = False

    if empty:
        story.append(Paragraph(rl_markup([("（没有可识别文字）", False, False)]), muted_style))

    footer_font_cache = {"SongtiSC": "SongtiSC", "TimesNewRoman": "TimesNewRoman"}

    def draw_mixed(canvas, x: float, y: float, text: str, size: float, color, align_right: float | None = None) -> None:
        segs: list[tuple[str, str]] = []
        for ch in text:
            f = "SongtiSC" if _is_cjk(ch) else "TimesNewRoman"
            if segs and segs[-1][1] == f:
                segs[-1] = (segs[-1][0] + ch, f)
            else:
                segs.append((ch, f))
        total = sum(pdfmetrics.stringWidth(s, f, size) for s, f in segs)
        cur = (align_right - total) if align_right is not None else x
        canvas.setFillColor(color)
        for s, f in segs:
            canvas.setFont(f, size)
            canvas.drawString(cur, y, s)
            cur += pdfmetrics.stringWidth(s, f, size)

    def on_page(canvas, doc):
        canvas.saveState()
        y = 1.15 * cm
        canvas.setStrokeColor(colors.HexColor("#E3E7F0"))
        canvas.setLineWidth(0.5)
        canvas.line(left_margin, y + 8, A4[0] - right_margin, y + 8)
        footer_left = f"{engine} · 本地解析".strip(" ·")
        draw_mixed(canvas, left_margin, y, footer_left, 8, colors.HexColor("#77777F"))
        draw_mixed(canvas, 0, y, f"第 {doc.page} 页", 8, colors.HexColor("#77777F"), align_right=A4[0] - right_margin)
        canvas.restoreState()

    doc = SimpleDocTemplate(
        str(output), pagesize=A4,
        leftMargin=left_margin, rightMargin=right_margin,
        topMargin=top_margin, bottomMargin=bottom_margin,
        title=title or "PaddleOCR 识别结果", author="PaddleOCR",
    )
    doc.build(story, onFirstPage=on_page, onLaterPages=on_page)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Export PaddleOCR result to html/docx/pdf")
    parser.add_argument("--format", choices=["html", "docx", "pdf"], required=True)
    parser.add_argument("--input", required=True, help="markdown file produced by the OCR pipeline")
    parser.add_argument("--base-dir", required=True, help="directory containing imgs/ and result assets")
    parser.add_argument("--output", required=True)
    parser.add_argument("--engine", default="PaddleOCR-VL-1.8")
    parser.add_argument("--pages", type=int, default=0)
    parser.add_argument("--elapsed", type=float, default=0.0)
    parser.add_argument("--title", default="PaddleOCR 文档")
    args = parser.parse_args(argv)

    markdown_path = Path(args.input).expanduser()
    base_dir = Path(args.base_dir).expanduser()
    output = Path(args.output).expanduser()
    if not markdown_path.is_file():
        print(f"Markdown 文件不存在：{markdown_path}", file=sys.stderr)
        return 2
    markdown = markdown_path.read_text("utf-8", errors="replace")
    fragment = doc_render.markdown_to_html_fragment(markdown, base_dir)
    tree = build_tree(fragment)
    output.parent.mkdir(parents=True, exist_ok=True)
    if args.format == "html":
        html_text = doc_render.render_document_html(
            markdown,
            base_dir,
            page_count=args.pages,
            elapsed=args.elapsed,
            engine=args.engine,
            title=args.title,
        )
        output.write_text(html_text, encoding="utf-8")
    elif args.format == "docx":
        build_docx(tree, base_dir, output, engine=args.engine, pages=args.pages, elapsed=args.elapsed, title=args.title)
    else:
        build_pdf(tree, base_dir, output, engine=args.engine, pages=args.pages, elapsed=args.elapsed, title=args.title)
    print(str(output))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
