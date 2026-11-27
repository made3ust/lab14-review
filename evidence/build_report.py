"""Build REPORT.md (repo) and report.html (-> PDF) from report.src.md + evidence/raw outputs."""
import re, html, sys, pathlib, markdown
root = pathlib.Path(__file__).resolve().parent.parent
src = (root / "report.src.md").read_text(encoding="utf-8")
repo = sys.argv[1] if len(sys.argv) > 1 else "(link added after the push)"
src = src.replace("@@REPO@@", repo)
FIG = re.compile(r"^@@FIG (\S+) \| (.+?)@@$", re.M)
mask = lambda t: re.sub(r"\b([0-9a-f]{6})[0-9a-f]{26}\b", r"\1…", t)
def raw(name):
    t = (root / "evidence/raw" / name).read_text(encoding="utf-8", errors="replace")
    return mask(t.replace("\r", "")).rstrip("\n")
n = [0]
def md_fig(m):
    n[0] += 1
    return f"```text\n{raw(m.group(1))}\n```\n*Figure {n[0]}. {m.group(2)}*\n"
(root / "REPORT.md").write_text(FIG.sub(md_fig, src), encoding="utf-8")
n[0] = 0
def term(text):
    out = []
    for line in text.split("\n"):
        e = html.escape(line)
        if line.startswith("$ "): e = f'<span class="p">{e}</span>'
        elif line.startswith("PASS"): e = f'<span class="ok">{e}</span>'
        elif line.startswith("FAIL") or "db=DOWN" in line or "ERROR" in line: e = f'<span class="bad">{e}</span>'
        elif line.startswith("[exit"): e = f'<span class="dim">{e}</span>'
        out.append(e)
    return "\n".join(out)
figs = {}
def html_fig(m):
    n[0] += 1; key = f"FIGPLACEHOLDER{n[0]}X"
    figs[key] = (f'<figure><div class="win"><div class="bar"><i></i><i></i><i></i>'
                 f'<span>MINGW64: ~/lab14-review — Git Bash</span></div><pre>{term(raw(m.group(1)))}</pre></div>'
                 f'<figcaption><b>Figure {n[0]}.</b> {html.escape(m.group(2))}</figcaption></figure>')
    return f"\n{key}\n"
body = markdown.markdown(FIG.sub(html_fig, src), extensions=["tables", "fenced_code"])
for k, v in figs.items():
    body = body.replace(f"<p>{k}</p>", v)
css = """
@page { size: A4; margin: 16mm 14mm; }
body { font-family: 'Segoe UI', Arial, sans-serif; font-size: 10pt; color: #1d1d1f; line-height: 1.42; }
h1 { font-size: 20pt; margin: 0 0 6px; color: #12355b; }
h2 { font-size: 14pt; color: #12355b; border-bottom: 2px solid #12355b; padding-bottom: 3px; margin-top: 22px; page-break-after: avoid; }
h3 { font-size: 11.5pt; color: #12355b; margin-top: 14px; page-break-after: avoid; }
table { border-collapse: collapse; width: 100%; margin: 8px 0 12px; font-size: 8.6pt; page-break-inside: auto; }
th, td { border: 1px solid #c8ced6; padding: 4px 6px; vertical-align: top; text-align: left; }
th { background: #eaf0f7; }
tr { page-break-inside: avoid; }
code { font-family: Consolas, monospace; font-size: 8.8pt; background: #f1f3f5; padding: 0 3px; border-radius: 3px; }
pre code { background: none; padding: 0; }
body > pre { background: #f6f8fa; border: 1px solid #d0d7de; padding: 8px; font-size: 8.2pt; white-space: pre-wrap; }
figure { margin: 10px 0 14px; page-break-inside: avoid; }
.win { border-radius: 7px; overflow: hidden; border: 1px solid #333; box-shadow: 0 1px 4px rgba(0,0,0,.25); }
.bar { background: #2d2d30; color: #c8c8c8; font: 8pt 'Segoe UI', sans-serif; padding: 4px 8px; }
.bar i { display: inline-block; width: 9px; height: 9px; border-radius: 50%; background: #ff5f57; margin-right: 5px; }
.bar i:nth-child(2) { background: #febc2e; } .bar i:nth-child(3) { background: #28c840; margin-right: 12px; }
.win pre { margin: 0; background: #0c0c0c; color: #d4d4d4; font: 7.6pt/1.35 Consolas, 'Courier New', monospace;
           padding: 8px 10px; white-space: pre-wrap; word-break: break-all; }
.p { color: #6bdc74; font-weight: bold; } .ok { color: #6bdc74; } .bad { color: #ff6b6b; } .dim { color: #888; }
figcaption { font-size: 8.8pt; color: #444; margin-top: 4px; font-style: italic; }
.cover { text-align: center; padding-top: 70mm; page-break-after: always; }
.cover h1 { font-size: 24pt; } .cover p { font-size: 12pt; margin: 6px; }
"""
cover = f"""<div class="cover"><p>Cloud Computing · Bonus Task 5</p>
<h1>Lab Work 14<br>High Availability, Security and Cost Optimization</h1>
<p style="margin-top:30px"><b>Student:</b> Esbolat Madiyar</p>
<p><b>Variant:</b> Local Alternative (Docker Compose)</p><p><b>Repository:</b> lab14-review — {html.escape(repo)}</p>
<p>27 November 2026</p></div>"""
(root / "evidence/report.html").write_text(
    f"<!doctype html><html><head><meta charset='utf-8'><title>Lab 14 — Esbolat Madiyar</title><style>{css}</style></head>"
    f"<body>{cover}{body}</body></html>", encoding="utf-8")
print("figures:", n[0])
