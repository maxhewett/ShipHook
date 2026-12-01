#!/usr/bin/env python3
"""Build the static website and its searchable wiki with Python's standard library."""
from functools import lru_cache
from hashlib import sha256
import html
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import shutil

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "dist"
ORIGIN = "https://shiphook.maxhewett.com"
STATIC_URL = re.compile(r'(?<=")/(?:assets/(?:brand|media|projects)/[\w.-]+|(?:site|wiki|wiki-theme)\.(?:css|js))(?=")')
GUIDES = (
    ("build-mac", "Set up the build Mac", "Install Xcode, connect a repository and run the first build."),
    ("signing", "Signing and notarisation", "Install Developer ID, configure a notary profile and verify the exported app."),
    ("publishing", "Publishing and Sparkle", "Set up the stable and beta feeds, release notes, versioning and GitHub Releases."),
    ("developer", "ShipHook Developer", "Connect a checkout, use Git, run local changes and hand off Xcode archives."),
    ("agents", "Instructions for AI agents", "Use the Developer CLI to inspect Git, review pushes, run builds and query the build Mac."),
    ("dashboard", "Web dashboard and access", "Enable the dashboard, invite administrators and approve Developer connections."),
    ("troubleshooting", "Troubleshooting", "Diagnose missing builds, signing errors, feed issues and failed developer jobs."),
    ("api", "API and automation", "Read status and trigger work from CI using scoped bearer tokens."),
)


@lru_cache(maxsize=None)
def versioned_url(url):
    content = (ROOT / "public" / url.lstrip("/")).read_bytes()
    return f"{url}?v={sha256(content).hexdigest()[:12]}"


def write_page(destination, document):
    destination.write_text(STATIC_URL.sub(lambda match: versioned_url(match[0]), document))


def add_film_details(homepage):
    captions = (ROOT / "public/assets/media/overview.vtt").read_text()
    cues = re.split(r"\n\s*\n", captions.strip())
    transcript = "\n".join(
        f'<p>{html.escape(" ".join(lines[1:]))}</p>'
        for cue in cues
        if (lines := cue.splitlines()) and " --> " in lines[0]
    )
    chapters = []
    for title, minutes, seconds in re.findall(r"^NOTE CHAPTER ([^\n]+)\n\n(\d+):(\d{2})\.", captions, re.MULTILINE):
        start = int(minutes) * 60 + int(seconds)
        chapters.append(
            f'<li><a href="#film-player" data-film-time="{start}" aria-controls="film-player">'
            f'<time datetime="PT{start}S">{int(minutes)}:{seconds}</time><span>{html.escape(title)}</span>'
            '<svg class="symbol" aria-hidden="true"><use href="#symbol-play"/></svg></a></li>'
        )
    return homepage.replace("<!-- film transcript -->", transcript).replace("<!-- film chapters -->", "\n".join(chapters))


class Article(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.sections = [("", "", [])]
        self.heading = False

    def handle_starttag(self, tag, attrs):
        if tag == "h2":
            self.sections.append((dict(attrs)["id"], "", []))
            self.heading = True

    def handle_endtag(self, tag):
        if tag == "h2":
            self.heading = False

    def handle_data(self, data):
        anchor, title, body = self.sections[-1]
        if self.heading:
            self.sections[-1] = (anchor, title + data, body)
        else:
            body.append(data)

    def toc(self):
        links = "".join(
            f'<li><a href="#{html.escape(anchor)}">{html.escape(title)}</a></li>'
            for anchor, title, _ in self.sections[1:]
        )
        return f'<nav class="toc" aria-label="On this page"><h2>On this page</h2><ul>{links}</ul></nav>'


def page(slug, title, description, content, toc=""):
    current = f"/wiki/{slug}/" if slug else "/wiki/"
    nav_items = [("/wiki/", "Wiki home")] + [(f"/wiki/{item}/", label) for item, label, _ in GUIDES]
    nav = "".join(
        '<li><a href="' + url + '"' + (' aria-current="page"' if url == current else '') +
        '>' + html.escape(label) + '</a></li>'
        for url, label in nav_items
    )
    back_link = '<p class="wiki-back"><a href="/wiki/">All guides</a></p>' if slug else ""
    return f'''<!doctype html>
<html lang="en-NZ" class="wiki">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="description" content="{html.escape(description)}">
<meta name="color-scheme" content="light dark">
<link rel="canonical" href="{ORIGIN}{current}">
<link rel="icon" href="/assets/media/shiphook-icon.png">
<link rel="stylesheet" href="/site.css">
<link rel="stylesheet" href="/wiki.css">
<script src="/wiki-theme.js"></script>
<script src="/wiki.js" defer></script>
<title>{html.escape(title)}{' · ShipHook Wiki' if slug else ''}</title>
</head>
<body>
<a class="skip" href="#main">Skip to content</a>
<header class="site-header"><div class="wrap header-row">
<a class="brand" href="/"><img src="/assets/media/shiphook-icon.png" width="35" height="35" alt="">ShipHook</a>
<nav aria-label="Main navigation">
  <a href="/#product">Apps</a><a class="workflow-link" href="/#workflow">How it works</a><a href="/#projects">Projects</a><a href="/wiki/" aria-current="page">Wiki</a>
  <a class="github-link" href="https://github.com/maxhewett/ShipHook" aria-label="ShipHook on GitHub"><img class="github-mark" src="/assets/brand/github.svg" width="18" height="18" alt=""><span>GitHub</span></a>
</nav>
</div></header>
<div class="wrap wiki-layout">
<aside class="wiki-sidebar">
  <div class="wiki-appearance" hidden>
    <label for="wiki-theme">Appearance</label>
    <select id="wiki-theme">
      <option value="system">System</option>
      <option value="light">Light</option>
      <option value="dark">Dark</option>
    </select>
  </div>
  <div class="wiki-search" role="search" aria-label="Wiki search" hidden>
    <label for="wiki-query">Search wiki</label>
    <input id="wiki-query" type="search" placeholder="Search guides…" autocomplete="off" aria-controls="wiki-results">
    <div class="wiki-search-results" id="wiki-results" hidden>
      <p id="wiki-result-count" aria-live="polite"></p>
      <ul></ul>
    </div>
  </div>
  <nav aria-label="Wiki guides"><ul>{nav}</ul></nav>
</aside>
<main class="wiki-content" id="main">
  {back_link}
  <h1>{html.escape(title)}</h1>
  {content}
</main>
{toc}
</div>
<footer class="site-footer"><div class="wrap footer-row">
<a class="brand" href="/"><img src="/assets/media/shiphook-icon.png" width="32" height="32" alt="">ShipHook</a>
<nav aria-label="Footer navigation">
  <a href="/wiki/">Wiki</a>
  <a class="github-link" href="https://github.com/maxhewett/ShipHook/issues"><img class="github-mark" src="/assets/brand/github.svg" width="16" height="16" alt="">Issues</a>
  <a class="github-link" href="https://github.com/maxhewett/ShipHook/releases"><img class="github-mark" src="/assets/brand/github.svg" width="16" height="16" alt="">Releases</a>
</nav>
</div></footer>
</body>
</html>
'''


def build():
    if OUT.exists():
        shutil.rmtree(OUT)
    shutil.copytree(ROOT / "public", OUT)
    homepage = (ROOT / "public" / "index.html").read_text()
    write_page(OUT / "index.html", add_film_details(homepage))
    guide_root = OUT / "wiki"
    guide_root.mkdir(exist_ok=True)
    cards = "".join(
        f'<li><a href="/wiki/{slug}/"><strong>{html.escape(title)}</strong><span>{html.escape(description)}</span></a></li>'
        for slug, title, description in GUIDES
    )
    contents = '<ul class="guide-list">' + cards + '</ul>'
    write_page(guide_root / "index.html", page("", "ShipHook Wiki", "ShipHook setup, configuration and troubleshooting.", contents))

    index = []
    for slug, title, description in GUIDES:
        article = (ROOT / "guide" / f"{slug}.html").read_text()
        parsed = Article()
        parsed.feed(article)
        destination = guide_root / slug
        destination.mkdir(exist_ok=True)
        write_page(destination / "index.html", page(slug, title, description, article, parsed.toc()))
        for anchor, heading, body in parsed.sections:
            index.append({
                "url": f"/wiki/{slug}/" + (f"#{anchor}" if anchor else ""),
                "title": heading or title,
                "guide": title,
                "text": " ".join(" ".join(body).split()),
            })
    (guide_root / "search.json").write_text(json.dumps(index, ensure_ascii=False))
    urls = ["/", "/wiki/"] + [f"/wiki/{slug}/" for slug, _, _ in GUIDES]
    locations = "".join(f"<url><loc>{ORIGIN}{url}</loc></url>\n" for url in urls)
    (OUT / "sitemap.xml").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n' + locations + "</urlset>\n"
    )
    print(f"Built {len(urls)} pages in {OUT}")


if __name__ == "__main__":
    build()
