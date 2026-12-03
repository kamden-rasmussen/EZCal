---
name: publish-site
description: Update and publish the EZCal website (ezcal.dev) - re-record demo videos, GIFs and screenshots from demo data, edit pages, and deploy to Cloudflare Pages. Use when asked to update, refresh, re-record or deploy the website or its demos.
---

# Publish ezcal.dev

Pages live in `site/` (plain HTML/CSS/JS). Cloudflare Pages project `ezcal`, direct upload.

## Steps

1. Edit pages in `site/` if needed.
2. Re-record media only if the app's UI or the demo scripts changed. Run in the background, it takes about 7 minutes:
   - everything: `scripts/site-demo/record.sh`
   - some scenes: `scripts/site-demo/record.sh views,create` (`stills` = screenshots)
3. Look at the results (open a few images/frames) before publishing.
4. Deploy: `scripts/site-demo/deploy.py` (`--package-only` to just build the zip). Needs Ardia running and signed in to Cloudflare. This publishes publicly: only when the user asked.
5. Confirm the printed live checks.

## Privacy and terms

`ezcal.dev/privacy` and `/terms` are generated from `PRIVACY.md` and `TERMS.md` by `scripts/site-demo/policies.py`
(run automatically by `deploy.py`). Edit the markdown, not the HTML. Google's OAuth branding links to these URLs,
so they must stay online.

## How recording works

`record.sh` copies the app into `build/site-demo/`, adds `DemoDirector.swift` and the hooks in `patch.py`,
builds it as `com.ezcal.app.demo` with fake secrets, and runs it with `EZCAL_DEMO=1`. The app renders its own
window to frames; timing is set by the script (`snap`/`press`/`type`), not by wall-clock. To change or add a
demo, edit `DemoDirector.run`. If `patch.py` fails, the app code it hooks has changed; update the match.
It never needs screen-recording permission and must not read real calendar data.

## Rules

- While Zoom review is pending, `/zoom` and `/beta/EZCal-Beta-1.3.0.zip` must stay online. After approval, set
  `BETA = None` in `deploy.py` and update `site/zoom.html`.
- New demo clips need a matching `<video>` block in `site/index.html`.
- Commit or push only when the user asks.
