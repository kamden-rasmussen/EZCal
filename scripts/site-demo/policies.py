#!/usr/bin/env python3
"""Builds site/privacy.html and site/terms.html from PRIVACY.md and TERMS.md, reusing the guide page's layout.
Handles headings, paragraphs and bullet lists only; deploy.py runs it before packaging."""
import html, os, pathlib, re

os.chdir(pathlib.Path(__file__).resolve().parents[2])

def inline(t):
    t = html.escape(t, quote=False)
    t = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", lambda m: f'<a href="{ {"PRIVACY.md":"privacy","TERMS.md":"terms","LICENSE":"https://github.com/kamden-rasmussen/EZCal/blob/main/LICENSE"}.get(m[2], m[2])}">{m[1]}</a>', t)
    t = re.sub(r"&lt;(https?://.+?)&gt;", r'<a href="\1">\1</a>', t)
    t = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", t)
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    return re.sub(r"(?<![\w*])_([^_<>]+)_(?![\w])", r"<i>\1</i>", t)
def convert(md):
    out, stack = [], []
    def close(n=0):
        while len(stack) > n: out.append("</li></ul>"); stack.pop()
    for line in md.splitlines():
        m = re.match(r"^( *)- (.*)", line)
        if m:
            ind = len(m[1])
            while stack and ind < stack[-1]: out.append("</li></ul>"); stack.pop()
            if stack and ind == stack[-1]: out.append("</li><li>" + inline(m[2]))
            else: stack.append(ind); out.append("<ul><li>" + inline(m[2]))
            continue
        close()
        h = re.match(r"^(#+) (.*)", line)
        if h: out.append(f"<h{len(h[1])}>{inline(h[2])}</h{len(h[1])}>")
        elif line.strip(): 
            assert not line.startswith(("|", "```", ">", "1.")), line
            out.append(f"<p>{inline(line)}</p>")
    close()
    return "\n".join(out)
guide = pathlib.Path("site/zoom.html").read_text()
head, rest = guide.split('<main class="wrap narrow guide">')
foot = rest.split("</main>")[1]
for name, src, title in (("privacy", "PRIVACY.md", "EZCal Privacy Policy"), ("terms", "TERMS.md", "EZCal Terms of Use")):
    h = re.sub(r"<title>.*?</title>", f"<title>{title}</title>", head)
    h = re.sub(r'(<meta name="description" content=")[^"]*', rf"\g<1>{title}", h)
    f = re.sub(r'<span><a href="index.html">Home</a>.*?</span>', '<span><a href="index.html">Home</a> · <a href="privacy">Privacy</a> · <a href="terms">Terms</a></span>', foot, flags=re.S)
    f = f.replace("Not affiliated with Zoom.", "Not affiliated with Google, Apple or Zoom.")
    pathlib.Path(f"site/{name}.html").write_text(h + '<main class="wrap narrow guide">\n' + convert(pathlib.Path(src).read_text()) + "\n</main>" + f)
