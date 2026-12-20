"""Turn PaddleOCR-VL Markdown into a clean, self-contained HTML document.

Pure standard library. Images referenced as ``imgs/...`` are embedded as base64
data URIs, so the exported HTML can be moved or shared as a single file.
The CSS follows the local document-font convention: Chinese Songti SC and
Western/numeric Times New Roman, with a clean A4 print layout.
"""
from __future__ import annotations

import base64
import html
import mimetypes
import re
from pathlib import Path

BULLET_RE = re.compile(r"^(▼|▶|☑|●|■|◆|•)\s*(.*)$")
MARKDOWN_BULLET_RE = re.compile(r"^[-*+]\s+(.*)$")
NUMBER_RE = re.compile(r"^(\d+)\s*[、.．)]\s*(.*)$")
HEADING_RE = re.compile(r"^(#{1,6})\s+(.*)$")
IMAGE_RE = re.compile(r"<img\b([^>]*)>", re.I)
ATTR_RE = re.compile(r'(\w+)\s*=\s*(?:"([^"]*)"|\'([^\']*)\'|([^\s>]+))')
CENTER_DIV_RE = re.compile(r"^<div\b[^>]*text-align\s*:\s*center[^>]*>(.*?)</div>\s*$", re.I | re.S)
TABLE_SEP_RE = re.compile(r"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$")
HR_RE = re.compile(r"^\s*([-*_])\s*(?:\1\s*){2,}$")


def _cjk_char(ch: str) -> bool:
    if not ch:
        return False
    o = ord(ch)
    return (
        0x2E80 <= o <= 0x9FFF
        or 0x3400 <= o <= 0x4DBF
        or 0xF900 <= o <= 0xFAFF
        or 0x20000 <= o <= 0x2FA1F
        or 0x3000 <= o <= 0x303F
        or 0xFF00 <= o <= 0xFFEF
    )


def _smart_join(lines: list[str]) -> str:
    out = ""
    for raw in lines:
        part = raw.strip()
        if not part:
            continue
        if not out:
            out = part
            continue
        if _cjk_char(out[-1]) and _cjk_char(part[0]):
            out += part
        elif out.endswith(("（", "【", "《", "“")) or part.startswith(("）", "】", "》", "”", "，", "。", "：")):
            out += part
        else:
            out += " " + part
    return out


def _strip_tags(s: str) -> str:
    return html.unescape(re.sub(r"<[^>]+>", "", s)).strip()


def _inline(text: str) -> str:
    t = html.escape(text, quote=False)
    # Preserve explicit line breaks inside a paragraph.
    t = t.replace("\n", "<br>")
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", t)
    t = re.sub(r"!\[([^\]]*)\]\(([^)]+)\)", r'<span class="muted">[\1]</span>', t)
    t = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r"\1", t)
    return t


def _attrs(raw: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for m in ATTR_RE.finditer(raw):
        key = m.group(1).lower()
        val = m.group(2) or m.group(3) or m.group(4) or ""
        out[key] = html.unescape(val)
    return out


def _mime_for(path: Path) -> str:
    return mimetypes.guess_type(path.name)[0] or "image/jpeg"


def _figure_html(src: str, alt: str, width_pct: float | None, base_dir: Path, missing_label: str = "图片") -> str:
    src_clean = html.unescape(src).strip()
    style = ""
    if width_pct:
        pct = max(8.0, min(100.0, width_pct))
        style = f"width:{pct:g}%;max-width:100%;"
    data_uri = ""
    try:
        base = base_dir.resolve()
        candidate = (base / src_clean).resolve()
        candidate.relative_to(base)
        if candidate.is_file():
            raw = candidate.read_bytes()
            data_uri = f"data:{_mime_for(candidate)};base64," + base64.b64encode(raw).decode("ascii")
    except Exception:
        data_uri = ""
    if data_uri:
        img = f'<img src="{data_uri}" alt="{html.escape(alt or missing_label)}" style="{style}">'
    else:
        img = f'<div class="missing-image">[{html.escape(alt or missing_label)}] {html.escape(src_clean)}</div>'
    return f'<figure class="doc-figure">{img}</figure>'


def _parse_table_row(line: str) -> list[str]:
    s = line.strip()
    if s.startswith("|"):
        s = s[1:]
    if s.endswith("|"):
        s = s[:-1]
    return [c.strip() for c in s.split("|")]


def _is_block_start(line: str) -> bool:
    s = line.strip()
    if not s:
        return True
    if HEADING_RE.match(s) or BULLET_RE.match(s) or MARKDOWN_BULLET_RE.match(s):
        return True
    if NUMBER_RE.match(s) or HR_RE.match(s) or s.startswith(">"):
        return True
    if "<img" in s.lower() or s.lower().startswith("<div"):
        return True
    if s.startswith("|") and s.endswith("|"):
        return True
    return False


def markdown_to_html_fragment(markdown: str, base_dir: Path) -> str:
    md = html.unescape(markdown or "")
    md = re.sub(r"<br\s*/?>", "\n", md, flags=re.I)
    lines = md.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    parts: list[str] = []
    i = 0
    while i < len(lines):
        line = lines[i].strip()
        if not line:
            i += 1
            continue

        hm = HEADING_RE.match(line)
        if hm:
            level = min(6, max(1, len(hm.group(1))))
            text = _strip_tags(hm.group(2))
            parts.append(f"<h{level}>{_inline(text)}</h{level}>")
            i += 1
            continue

        if HR_RE.match(line):
            parts.append('<hr class="doc-rule">')
            i += 1
            continue

        # Existing HTML <img> or <div><img ...></div> blocks
        if "<img" in line.lower():
            imgs = list(IMAGE_RE.finditer(line))
            for m in imgs:
                a = _attrs(m.group(1))
                w = a.get("width", "")
                pct = None
                wm = re.match(r"^\s*(\d+(?:\.\d+)?)\s*%\s*$", w)
                if wm:
                    pct = float(wm.group(1))
                parts.append(_figure_html(a.get("src", ""), a.get("alt", "图片"), pct, base_dir))
            rest = _strip_tags(IMAGE_RE.sub("", line))
            if rest:
                parts.append(f"<p>{_inline(rest)}</p>")
            i += 1
            continue

        cm = CENTER_DIV_RE.match(line)
        if cm:
            inner = _strip_tags(cm.group(1))
            if inner:
                short_title = len(inner) <= 30 and not inner.endswith(("。", "！", "？", "；", ",", "."))
                tag = "h2" if short_title else "p"
                cls = "center-title" if short_title else "center-text"
                parts.append(f'<{tag} class="{cls}">{_inline(inner)}</{tag}>')
            i += 1
            continue

        # Markdown table
        if "|" in line and i + 1 < len(lines) and TABLE_SEP_RE.match(lines[i + 1]):
            header = _parse_table_row(line)
            rows: list[list[str]] = []
            i += 2
            while i < len(lines) and "|" in lines[i] and lines[i].strip():
                rows.append(_parse_table_row(lines[i]))
                i += 1
            th = "".join(f"<th>{_inline(_strip_tags(c))}</th>" for c in header)
            trs = []
            for row in rows:
                cells = row + [""] * (len(header) - len(row))
                tds = "".join(f"<td>{_inline(_strip_tags(c))}</td>" for c in cells[: len(header)])
                trs.append(f"<tr>{tds}</tr>")
            parts.append(f'<div class="table-wrap"><table><thead><tr>{th}</tr></thead><tbody>{"".join(trs)}</tbody></table></div>')
            continue

        bm = BULLET_RE.match(line)
        if bm:
            parts.append(
                f'<div class="bullet-row"><span class="mark">{html.escape(bm.group(1))}</span>'
                f'<span class="bullet-text">{_inline(_strip_tags(bm.group(2)))}</span></div>'
            )
            i += 1
            continue

        bm = MARKDOWN_BULLET_RE.match(line)
        if bm:
            parts.append(
                f'<div class="bullet-row"><span class="mark">•</span>'
                f'<span class="bullet-text">{_inline(_strip_tags(bm.group(1)))}</span></div>'
            )
            i += 1
            continue

        nm = NUMBER_RE.match(line)
        if nm:
            parts.append(
                f'<div class="num-row"><span class="num-badge">{html.escape(nm.group(1))}</span>'
                f'<span class="num-text">{_inline(_strip_tags(nm.group(2)))}</span></div>'
            )
            i += 1
            continue

        if line.startswith(">"):
            parts.append(f"<blockquote>{_inline(_strip_tags(line[1:].strip()))}</blockquote>")
            i += 1
            continue

        # Paragraph: accumulate soft-wrapped lines until a blank line or another block.
        para = [line]
        i += 1
        while i < len(lines) and lines[i].strip() and not _is_block_start(lines[i]):
            para.append(lines[i].strip())
            i += 1
        text = _strip_tags(_smart_join(para))
        if text:
            parts.append(f"<p>{_inline(text)}</p>")
    return "\n".join(parts)


DOC_CSS = r"""
:root {
  --ink: #1d1d1f;
  --muted: #66666f;
  --line: #e3e4ea;
  --paper: #ffffff;
  --canvas: #f4f5f8;
  --accent: #0a6cff;
  --accent-soft: #eef4ff;
}
* { box-sizing: border-box; }
html, body { margin: 0; padding: 0; }
body {
  background: var(--canvas);
  color: var(--ink);
  font-family: "Times New Roman", "Songti SC", "STSong", Georgia, serif;
  font-size: 15px;
  line-height: 1.85;
  -webkit-font-smoothing: antialiased;
}
.doc-page {
  width: min(840px, calc(100vw - 32px));
  margin: 28px auto 48px;
  padding: 52px 60px 44px;
  background: var(--paper);
  border-radius: 20px;
  box-shadow: 0 12px 42px rgba(30, 44, 86, 0.10);
  border: 1px solid rgba(210, 214, 225, 0.72);
}
h1, h2, h3, h4, h5, h6 {
  font-family: "Times New Roman", "Songti SC", "STSong", Georgia, serif;
  color: var(--ink);
  margin: 0 0 12px;
  line-height: 1.42;
  text-wrap: balance;
}
h1 {
  font-size: 27px;
  font-weight: 700;
  letter-spacing: 0.01em;
  padding-bottom: 14px;
  margin-bottom: 20px;
  border-bottom: 2px solid var(--accent);
}
h2 {
  font-size: 20px;
  font-weight: 700;
  margin-top: 28px;
  padding-left: 12px;
  border-left: 4px solid var(--accent);
  color: #1a1a1d;
}
h3 { font-size: 17px; font-weight: 700; margin-top: 22px; }
h4 { font-size: 15.5px; font-weight: 700; margin-top: 18px; }
p { margin: 10px 0; text-align: justify; }
.center-title {
  text-align: center;
  font-size: 19px;
  font-weight: 700;
  margin: 26px 0 14px;
  padding: 0;
  border: 0;
}
.center-text { text-align: center; }
strong { font-weight: 700; }
code {
  font-family: ui-monospace, "SF Mono", Menlo, monospace;
  background: #f2f3f6;
  border-radius: 5px;
  padding: 1px 5px;
  font-size: 0.9em;
}
.doc-rule {
  border: 0;
  border-top: 1px solid var(--line);
  margin: 24px 0;
}
.bullet-row, .num-row {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  margin: 8px 0;
  text-align: justify;
}
.mark {
  flex: 0 0 1.35em;
  width: 1.35em;
  text-align: center;
  color: var(--accent);
  font-weight: 700;
  line-height: 1.85;
}
.bullet-text, .num-text { flex: 1 1 auto; min-width: 0; }
.num-badge {
  flex: 0 0 1.65em;
  width: 1.65em;
  height: 1.65em;
  margin-top: 0.12em;
  border-radius: 999px;
  background: var(--accent-soft);
  color: var(--accent);
  font-family: "Times New Roman", serif;
  font-size: 0.82em;
  font-weight: 700;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  line-height: 1;
}
blockquote {
  margin: 14px 0;
  padding: 10px 16px;
  border-left: 3px solid var(--accent);
  background: var(--accent-soft);
  border-radius: 0 10px 10px 0;
  color: #33333a;
}
.doc-figure {
  margin: 18px auto;
  text-align: center;
  page-break-inside: avoid;
}
.doc-figure img {
  display: inline-block;
  max-width: 100%;
  height: auto;
  border-radius: 10px;
  box-shadow: 0 4px 16px rgba(20, 30, 50, 0.12);
}
.missing-image {
  padding: 16px;
  color: var(--muted);
  background: #f3f4f7;
  border: 1px dashed #c5c8d2;
  border-radius: 10px;
}
.table-wrap {
  overflow-x: auto;
  margin: 16px 0;
}
table {
  width: 100%;
  border-collapse: collapse;
  font-size: 13.5px;
}
th, td {
  border: 1px solid var(--line);
  padding: 8px 10px;
  vertical-align: top;
  text-align: left;
}
th { background: var(--accent-soft); font-weight: 700; }
.doc-footer {
  margin-top: 32px;
  padding-top: 14px;
  border-top: 1px solid var(--line);
  color: var(--muted);
  font-family: "Times New Roman", "Songti SC", serif;
  font-size: 11.5px;
  display: flex;
  justify-content: space-between;
  gap: 12px;
}
@media (max-width: 640px) {
  .doc-page { padding: 30px 22px; border-radius: 14px; }
  body { font-size: 14px; }
  h1 { font-size: 23px; }
  h2 { font-size: 18px; }
}
@media print {
  @page { size: A4; margin: 16mm 15mm 16mm 15mm; }
  body { background: #fff; font-size: 11.5pt; line-height: 1.72; }
  .doc-page {
    width: auto;
    max-width: none;
    margin: 0;
    padding: 0;
    border: 0;
    border-radius: 0;
    box-shadow: none;
  }
  h1 { font-size: 20pt; }
  h2 { font-size: 15pt; }
  h3 { font-size: 12.5pt; }
  h1, h2, h3, h4 { page-break-after: avoid; }
  .doc-figure, table, tr, .bullet-row, .num-row { page-break-inside: avoid; }
  .doc-footer { margin-top: 18pt; }
}
"""


def render_document_html(
    markdown: str,
    base_dir: Path,
    page_count: int = 0,
    elapsed: float = 0.0,
    engine: str = "PaddleOCR-VL-1.8",
    title: str = "PaddleOCR 文档",
) -> str:
    body = markdown_to_html_fragment(markdown, base_dir)
    pages = f"{page_count} 页" if page_count else ""
    elapsed_text = f" · {elapsed:.1f} 秒" if elapsed else ""
    footer_left = f"{html.escape(engine)} · 本地解析"
    footer_right = f"{pages}{elapsed_text}".strip(" ·")
    return f"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)}</title>
<style>{DOC_CSS}</style>
</head>
<body>
<article class="doc-page">
{body}
<footer class="doc-footer"><span>{footer_left}</span><span>{footer_right}</span></footer>
</article>
</body>
</html>
"""
