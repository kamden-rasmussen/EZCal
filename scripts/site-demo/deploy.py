#!/usr/bin/env python3
"""Packages site/ and publishes it to the Cloudflare Pages project "ezcal" (ezcal.dev) through the
signed-in Ardia browser, then checks the live pages.   scripts/site-demo/deploy.py [--package-only]"""
import base64, pathlib, shutil, subprocess, sys, urllib.request, zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
WORK = ROOT / "build/site-demo"
# The Zoom reviewer downloads this. Set to None once the Zoom app is approved and the guide no longer mentions it.
BETA = "EZCal-Beta-1.3.0.zip"
LIVE = "https://ezcal.dev"
FORM = "https://dash.cloudflare.com/?to=/:account/pages/view/ezcal/deployments/new"


def fetch(path):
    req = urllib.request.Request(f"{LIVE}/{path}", headers={"User-Agent": "site-deploy"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def package():
    subprocess.run([sys.executable, "-I", str(ROOT / "scripts/site-demo/policies.py")], check=True)
    WORK.mkdir(parents=True, exist_ok=True)
    out = WORK / "deploy"
    shutil.rmtree(out, ignore_errors=True)
    shutil.copytree(ROOT / "site", out, ignore=shutil.ignore_patterns(".DS_Store"))
    if BETA:
        (out / "beta").mkdir()
        local = ROOT / "build" / BETA
        (out / "beta" / BETA).write_bytes(local.read_bytes() if local.exists() else fetch(f"beta/{BETA}"))
    target = WORK / "site.zip"
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as z:
        for f in sorted(out.rglob("*")):
            if f.is_file():
                z.write(f, f.relative_to(out))
    print(f"packaged {target} ({target.stat().st_size // 1024} KB)")
    return target


def ardia(*args, script=None):
    cmd = ["ardia", "browse", "script"] if script else ["ardia", "browse", "batch", "--bail", *args]
    r = subprocess.run(cmd, input=script, capture_output=True, text=True, timeout=150)
    if r.returncode:
        sys.exit("ardia failed:\n" + (r.stdout + r.stderr)[-800:])
    return r.stdout


def publish(target):
    ardia(f"open {FORM}", "wait 9000")
    data = base64.b64encode(target.read_bytes()).decode()
    ardia(script="await page.evaluate(()=>{window.__z=[]}); return 1;")
    for i in range(0, len(data), 200000):   # Ardia has no file upload, so send the zip in pieces
        ardia(script=f'await page.evaluate((p)=>{{window.__z.push(p)}},"{data[i:i + 200000]}"); return 1;')
    print(ardia(script="""return await page.evaluate(()=>{const el=document.querySelector('input[type=file][accept*=".zip"]');
if(!el)return 'NO UPLOAD FIELD (signed in to Cloudflare?)';const s=atob(window.__z.join(''));delete window.__z;
const u=new Uint8Array(s.length);for(let i=0;i<s.length;i++)u[i]=s.charCodeAt(i);
const dt=new DataTransfer();dt.items.add(new File([u],'site.zip',{type:'application/zip'}));el.files=dt.files;
el.dispatchEvent(new Event('change',{bubbles:true}));return 'attached '+u.length});"""))
    result = ardia(script="""await page.getByText('All files were successfully uploaded').waitFor({timeout:90000});
await page.getByRole('button',{name:'Save and deploy'}).click(); await page.waitForTimeout(25000); return 'clicked deploy';""")
    print(result)
    for path in ["", "zoom"] + ([f"beta/{BETA}"] if BETA else []):
        got = fetch(path)
        print(f"live /{path}: {len(got)} bytes")
    if fetch("") != (ROOT / "site/index.html").read_bytes():
        print("note: live home page differs from site/index.html (may still be propagating; check in a minute)")
    else:
        print("live home page matches site/index.html")


if __name__ == "__main__":
    z = package()
    if "--package-only" not in sys.argv:
        publish(z)
