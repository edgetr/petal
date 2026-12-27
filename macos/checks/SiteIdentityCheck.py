"""Check the public identity on every page, including the home page shared in Messages."""
from html.parser import HTMLParser
from pathlib import Path


class Head(HTMLParser):
    def __init__(self, page):
        super().__init__()
        self.tags = {}
        self.icons = []
        self.title = ""
        self.in_title = False
        self.feed(page.read_text(encoding="utf-8"))

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "title":
            self.in_title = True
        elif tag == "meta":
            self.tags[a.get("property") or a.get("name")] = a.get("content")
        elif tag == "link":
            if a.get("rel") == "icon":
                self.icons.append(a.get("href"))
            else:
                self.tags[a.get("rel")] = a.get("href")

    def handle_endtag(self, tag):
        if tag == "title":
            self.in_title = False

    def handle_data(self, data):
        if self.in_title:
            self.title += data


site = Path(__file__).resolve().parents[2] / "site"
origin = "https://petal.codes"
pages = [site / "index.html", site / "docs.html", *sorted((site / "docs").glob("*.html"))]
for page in pages:
    head = Head(page)
    url = origin + "/" + ("" if page.name == "index.html" else page.relative_to(site).with_suffix("").as_posix())
    if set(head.icons) != {"/favicon.ico", "/icon.svg"}:
        raise SystemExit(f"{page.name}: expected both generated favicons, found {head.icons}")
    expected = {
        "canonical": url, "og:url": url, "og:site_name": "Petal",
        "og:title": head.title, "og:description": head.tags["description"],
        "og:image": origin + "/og.png", "twitter:card": "summary_large_image",
        "apple-touch-icon": "/apple-touch-icon.png",
    }
    for key, value in expected.items():
        if head.tags.get(key) != value:
            raise SystemExit(f"{page.name}: expected {key} to be {value!r}")
for asset in ("og.png", "icon.svg", "apple-touch-icon.png", "favicon.ico"):
    if not (site / asset).is_file():
        raise SystemExit(f"missing site/{asset}")
print(f"site: canonical links, share cards and icons match on {len(pages)} pages")
