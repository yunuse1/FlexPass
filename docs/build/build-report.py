#!/usr/bin/env python3
"""Build docs/build/FlexPass_Report.pdf from docs/report/5.*.md.

Pipeline: markdown (npx marked) -> HTML + CSS -> PDF (puppeteer / headless Chrome,
using the copy installed by mermaid-cli in the npx cache, with page-number footer).
Run: python3 docs/build/build-report.py
"""
import glob, html, os, re, shutil, subprocess, sys, json

HERE = os.path.dirname(os.path.abspath(__file__))
DOCS = os.path.dirname(HERE)
REPORT = os.path.join(DOCS, "report")
OUT_HTML = os.path.join(HERE, "FlexPass_Report.html")
OUT_PDF = os.path.join(HERE, "FlexPass_Report.pdf")
PART1 = os.path.join(HERE, "_cover.pdf")
PART2 = os.path.join(HERE, "_rest.pdf")

TEAM = [
    ("Mustafa Kılıç (team leader)", "2309011050"),
    ("Batuhan Şahin", "2309111080"),
    ("Kadir Yılmaz", "2309011048"),
    ("Yunus Emre Çelikkıran", "2309011137"),
    ("Hüseyin Özkan", "2409011026"),
    ("İsmet Efe Balık", "2509011061"),
    ("Yağız Yılmaz", "2309011040"),
]

CSS = r"""
@page { size: A4; margin: 2cm;
  @bottom-center { content: "FlexPass Report  |  Page " counter(page) " of " counter(pages); font: 9px Arial, sans-serif; color: #555; } }
@page land { size: A4 landscape; margin: 2cm; }
@page cover { size: A4; margin: 0; @bottom-center { content: none; } }
.land { page: land; break-before: page; break-after: page; }
.land img { max-height: 14.5cm; max-width: 100%; }
html { font-size: 11pt; }
body { font-family: "Times New Roman", Times, Georgia, serif; line-height: 1.38; color: #111; margin: 0; }
h1, h2, h3, h4 { font-family: "Helvetica Neue", Arial, sans-serif; color: #12263f; line-height: 1.2; }
h1 { font-size: 20pt; border-bottom: 2px solid #12263f; padding-bottom: 6px; margin: 0 0 14px; }
h2 { font-size: 14pt; margin: 20px 0 8px; }
h3 { font-size: 12pt; margin: 16px 0 6px; }
h4 { font-size: 11pt; margin: 12px 0 4px; }
section.chapter { break-before: page; }
h2, h3, h4 { break-after: avoid; }
p { margin: 0 0 8px; text-align: justify; hyphens: auto; }
img { max-width: 100%; max-height: 22cm; display: block; margin: 8px auto; object-fit: contain; }
p > img { break-inside: avoid; }
em { font-style: italic; }
code { font-family: Menlo, Consolas, monospace; font-size: 8.8pt; background: #f2f2f2; padding: 0 2px; word-break: break-word; }
pre { background: #f5f5f5; border: 1px solid #ddd; padding: 6px; font-size: 8pt; white-space: pre-wrap; word-break: break-word; break-inside: avoid; }
pre code { background: none; padding: 0; font-size: 8pt; }
blockquote { margin: 8px 0; padding: 4px 10px; border-left: 4px solid #c9a227; background: #fff8e1; font-size: 10pt; }
blockquote p { margin: 2px 0; }
table { border-collapse: collapse; width: 100%; margin: 8px 0 12px; font-size: 9pt; table-layout: auto; }
th, td { border: 1px solid #555; padding: 3px 5px; vertical-align: top; overflow-wrap: break-word; hyphens: none; text-align: left; }
th { background: #e3e9f1; font-family: "Helvetica Neue", Arial, sans-serif; }
tr { break-inside: avoid; }
thead { display: table-header-group; }
table.wide { font-size: 7.2pt; }
table.wide th, table.wide td { padding: 2px 3px; }
table.mid { font-size: 8.2pt; }
ul, ol { margin: 0 0 8px; padding-left: 22px; }
li { margin: 2px 0; }
a { color: #12263f; text-decoration: none; word-break: break-word; }
hr { border: 0; border-top: 1px solid #aaa; margin: 12px 0; }
.shot-missing { border: 2px dashed #9a9a9a; background: #ececec; color: #666; text-align: center;
  font-family: Arial, sans-serif; font-size: 10pt; padding: 38px 10px; margin: 8px auto; width: 60%; break-inside: avoid; }
.shot-missing small { display: block; font-size: 8pt; margin-top: 4px; color: #888; }
/* cover */
.cover { page: cover; box-sizing: border-box; padding: 2cm; height: 29.7cm; text-align: center; display: flex; flex-direction: column; justify-content: space-between; break-after: page; }
.cover .top { font-family: "Helvetica Neue", Arial, sans-serif; font-size: 15pt; line-height: 1.6; color: #12263f; margin-top: 1.2cm; }
.cover .top .uni { font-size: 20pt; font-weight: bold; }
.cover .mid h1 { border: 0; font-size: 26pt; margin: 6px 0; }
.cover .mid .term { font-size: 13pt; letter-spacing: 2px; text-transform: uppercase; color: #555; }
.cover .mid .sub { font-size: 14pt; margin-top: 10px; font-style: italic; }
.cover table { width: 76%; margin: 12px auto; font-size: 11pt; }
.cover .bot { font-size: 12pt; line-height: 1.7; margin-bottom: 0.5cm; }
/* toc */
.toc { break-after: page; }
.toc h1 { margin-bottom: 10px; }
.toc ul { list-style: none; padding-left: 0; }
.toc li { display: flex; align-items: baseline; }
.toc li a.t { flex: 0 1 auto; }
.toc li .dots { flex: 1 1 auto; border-bottom: 1px dotted #777; margin: 0 4px; transform: translateY(-2px); }
.toc li .pg { flex: 0 0 auto; font-family: "Helvetica Neue", Arial, sans-serif; }
.toc li.h1 { font-weight: bold; margin-top: 7px; font-family: "Helvetica Neue", Arial, sans-serif; font-size: 10.5pt; }
.toc li.h2 { padding-left: 18px; font-size: 9.5pt; margin: 0; }
"""

def run(cmd, **kw):
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw).stdout

def md_to_html(md):
    # marked's CLI can cut stdout at 64 KB when piped, so read and write through temp files.
    import tempfile
    with tempfile.TemporaryDirectory() as td:
        src, dst = os.path.join(td, "in.md"), os.path.join(td, "out.html")
        with open(src, "w", encoding="utf-8") as fh:
            fh.write(md)
        p = subprocess.run(["npx", "--yes", "marked@12.0.2", "--gfm", "-i", src, "-o", dst], capture_output=True, text=True)
        if p.returncode != 0:
            sys.exit("marked failed: " + p.stderr)
        with open(dst, encoding="utf-8") as fh:
            return fh.read()

def chapter_key(path):
    m = re.match(r"5\.(\d+)-", os.path.basename(path))
    return int(m.group(1)) if m else 999

CACHE = os.path.join(HERE, ".cache")

def shrink_image(full, kind):
    """Return a path (relative to docs/build) of a JPEG copy used in the PDF; the originals stay untouched.
    screenshots: width <= 1400 px, quality 82. diagrams: width <= 1450 px and height <= 1850 px, quality 68
    (about 150 dpi on the printed page; the full-size PNGs made the PDF about 40 MB)."""
    folder = os.path.join(CACHE, kind)
    os.makedirs(folder, exist_ok=True)
    out = os.path.join(folder, os.path.splitext(os.path.basename(full))[0] + ".jpg")
    if not os.path.exists(out) or os.path.getmtime(out) < os.path.getmtime(full):
        info = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", full], capture_output=True, text=True).stdout
        w, h = [int(x) for x in re.findall(r"pixel\w+: (\d+)", info)]
        max_w, max_h, quality = (1400, 10**6, "82") if kind == "screenshots" else (1450, 1850, "68")
        scale = min(1.0, max_w / w, max_h / h)
        cmd = ["sips", "-s", "format", "jpeg", "-s", "formatOptions", quality]
        if scale < 1.0:
            cmd += ["--resampleWidth", str(int(w * scale))]
        run(cmd + [full, "--out", out])
    return os.path.relpath(out, HERE)

def fix_images(md):
    """Image paths stay '../diagrams/x.png' / '../screenshots/x.png' (valid from docs/build).
    Missing files become a gray 'Screenshot pending' placeholder."""
    def sub(m):
        alt, path = m.group(1), m.group(2)
        full = os.path.normpath(os.path.join(HERE, path))
        if os.path.exists(full):
            norm = path.replace("\\", "/")
            kind = "screenshots" if "screenshots/" in norm else ("diagrams" if "diagrams/" in norm else None)
            if kind:
                return "![%s](%s)" % (alt, shrink_image(full, kind))
            return m.group(0)
        name = os.path.basename(path)
        return ('\n\n<div class="shot-missing">Screenshot pending'
                '<small>%s &mdash; %s</small></div>\n\n' % (html.escape(name), html.escape(alt)))
    return re.sub(r"!\[([^\]]*)\]\(([^)\s]+)\)", sub, md)

def mark_tables(h):
    """Add size classes by column count so wide tables use smaller type."""
    def sub(m):
        t = m.group(0)
        head = re.search(r"<thead>.*?</thead>", t, re.S)
        n = len(re.findall(r"<th", head.group(0))) if head else 0
        cls = "wide" if n >= 8 else ("mid" if n >= 6 else "")
        return t.replace("<table>", '<table class="%s">' % cls, 1) if cls else t
    return re.sub(r"<table>.*?</table>", sub, h, flags=re.S)

def landscape(h):
    """Put very wide diagrams (aspect 1.9-3.2) with their caption on a landscape page."""
    def sub(m):
        src = m.group(1)
        full = os.path.normpath(os.path.join(HERE, src))
        try:
            out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", full], capture_output=True, text=True).stdout
            w, hh = [int(x) for x in re.findall(r"pixel\w+: (\d+)", out)]
        except Exception:
            return m.group(0)
        if 1.9 <= w / hh <= 3.2 and "diagrams/" in src:
            return '<div class="land">' + m.group(0) + '</div>'
        return m.group(0)
    return re.sub(r'<p><img src="([^"]+)"[^>]*></p>\s*(?:<p><em>.*?</em></p>)?', sub, h, flags=re.S)

def slug(s):
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")

def build_html(pages):
    files = [f for f in glob.glob(os.path.join(REPORT, "5.*.md"))]
    files.sort(key=chapter_key)
    chapters, toc = [], []
    for f in files:
        md = fix_images(open(f, encoding="utf-8").read())
        h = landscape(mark_tables(md_to_html(md)))
        # ids on h1/h2 for toc
        def idsub(m):
            lvl, txt = m.group(1), m.group(2)
            plain = re.sub(r"<[^>]+>", "", txt)
            if lvl in ("1", "2"):
                toc.append((lvl, plain, slug(plain)))
                return '<h%s id="%s">%s</h%s>' % (lvl, slug(plain), txt, lvl)
            return m.group(0)
        h = re.sub(r"<h([1-4])[^>]*>(.*?)</h\1>", idsub, h, flags=re.S)
        chapters.append('<section class="chapter">%s</section>' % h)

    team_rows = "".join("<tr><td>%s</td><td>%s</td></tr>" % (html.escape(n), i) for n, i in TEAM)
    cover = f"""
<div class="cover">
  <div class="top"><div class="uni">Istinye University</div>Faculty of Engineering and Natural Sciences<br>SWE307 Software Systems Analysis and Design</div>
  <div class="mid">
    <div class="term">Term Project Report</div>
    <h1>FlexPass: Membership &amp; Session-Pass Management for Studios and Campus Clubs</h1>
    <div class="sub">Group 21, Section 1</div>
    <table><thead><tr><th>Team member</th><th>Student ID</th></tr></thead><tbody>{team_rows}</tbody></table>
  </div>
  <div class="bot">Instructor: Dr. Alper Öner<br>December 2026</div>
</div>"""
    toc_items = "".join('<li class="h%s"><a class="t" href="#%s">%s</a><span class="dots"></span><span class="pg">%s</span></li>'
                        % (l, s, html.escape(t), pages.get(s, "00")) for l, t, s in toc)
    toc_html = '<div class="toc"><h1>Contents</h1><ul>%s</ul></div>' % toc_items

    doc = ('<!doctype html><html lang="en"><head><meta charset="utf-8"><title>FlexPass Report</title>'
           '<style>%s</style></head><body>%s%s%s</body></html>' % (CSS, cover, toc_html, "".join(chapters)))
    open(OUT_HTML, "w", encoding="utf-8").write(doc)
    return toc

def render_pdf():
    # PDF via puppeteer (found in the npx cache installed by mermaid-cli)
    cands = glob.glob(os.path.expanduser("~/.npm/_npx/*/node_modules/puppeteer"))
    if not cands:
        run(["npx", "--yes", "@mermaid-js/mermaid-cli", "--version"])
        cands = glob.glob(os.path.expanduser("~/.npm/_npx/*/node_modules/puppeteer"))
    if not cands:
        sys.exit("puppeteer not found in npx cache")
    js = """
const puppeteer = require(%s);
(async () => {
  const b = await puppeteer.launch({headless: true, args: ['--no-sandbox']});
  const p = await b.newPage();
  await p.goto('file://' + %s, {waitUntil: 'load'});
  // one pass: page numbers come from the @page margin boxes (CSS), the cover has none. No PDF merge step any more:
  // merging with Ghostscript re-rasterised the diagram pages into 600 dpi strips and made the file about 50 MB.
  await p.pdf({path: %s, preferCSSPageSize: true, printBackground: true});
  await b.close();
})();
""" % (json.dumps(cands[0]), json.dumps(OUT_HTML), json.dumps(OUT_PDF))
    jsf = os.path.join(HERE, "_pdf.cjs")
    open(jsf, "w").write(js)
    try:
        run(["node", jsf])
    finally:
        os.remove(jsf)

def pdf_pages_text(tmp):
    """Per-page text of OUT_PDF via Ghostscript txtwrite (two-pass TOC page numbers)."""
    for f in glob.glob(os.path.join(tmp, "p*.txt")):
        os.remove(f)
    subprocess.run(["gs", "-q", "-dNOPAUSE", "-dBATCH", "-sDEVICE=txtwrite",
                    "-sOutputFile=" + os.path.join(tmp, "p%04d.txt"), OUT_PDF], check=True, capture_output=True)
    return [open(f, encoding="utf-8", errors="ignore").read() for f in sorted(glob.glob(os.path.join(tmp, "p*.txt")))]

def norm(s):
    s = s.replace("\ufb01", "fi").replace("\ufb02", "fl").replace("\ufb00", "ff")
    return re.sub(r"\W+", "", s.lower())

def find_pages(toc, texts):
    """Page (1-based, cover = 1) of each toc heading: whole-page normalised substring search,
    scanning forward from the end of the toc (the first page after the cover that lists the LAST heading)."""
    nt = [norm(x) for x in texts]
    last = norm(toc[-1][1])[:45]
    start = next(i for i in range(1, len(nt)) if last in nt[i])
    pages, cur = {}, start + 1
    for lvl, title, sl in toc:
        key = norm(title)[:45]
        for i in range(cur, len(nt)):
            if key in nt[i]:
                pages[sl] = str(i + 1)
                cur = i
                break
    return pages

def main():
    import tempfile
    pages = {}
    toc = build_html(pages)
    render_pdf()
    if not shutil.which("gs"):
        print("gs not found: TOC page numbers skipped")
        print("wrote", OUT_PDF)
        return
    with tempfile.TemporaryDirectory() as tmp:
        for attempt in range(3):               # pass 2 (and 3 if the toc shifted pages)
            new = find_pages(toc, pdf_pages_text(tmp))
            if new == pages:
                break
            pages = new
            build_html(pages)
            render_pdf()
    missing = [t for l, t, s in toc if s not in pages]
    if missing:
        print("WARNING: no page found for:", missing)
    print("wrote", OUT_PDF, "(toc pages resolved: %d/%d)" % (len(pages), len(toc)))

if __name__ == "__main__":
    main()
