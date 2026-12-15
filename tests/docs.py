"""Check the static handbook after a strict MkDocs build, without a network."""
from html.parser import HTMLParser
import json
from pathlib import Path
import re
from urllib.parse import unquote, urljoin, urlsplit

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "build/docs"


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.ids = set()
        self.links = []
        self.blocks = []
        self.code = None
        self.feed(path.read_text(encoding="utf-8"))
        self.close()

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if "id" in fields:
            self.ids.add(fields["id"])
        for key in ("href", "src", "action"):
            if fields.get(key):
                self.links.append(fields[key])
        if tag == "pre":
            self.code = []

    def handle_data(self, data):
        if self.code is not None:
            self.code.append(data)

    def handle_endtag(self, tag):
        if tag == "pre":
            self.blocks.append("".join(self.code).rstrip())
            self.code = None


def main():
    assert (SITE / "llms.txt").read_bytes() == (ROOT / "llms.txt").read_bytes()
    handbook = (SITE / "llms-full.txt").read_text(encoding="utf-8")
    pages = {path: Page(path) for path in SITE.rglob("*.html")}
    index = json.loads((SITE / "search/search_index.json").read_text(encoding="utf-8"))
    searchable = {item["location"] for item in index["docs"] if item["text"].strip()}
    count = links = examples = 0
    for path, page in pages.items():
        name = path.relative_to(SITE).as_posix()
        if path.name == "index.html":
            assert "/en/latest/" + name.removesuffix("index.html") + ")" in handbook, name
            count += 1
            assert name.removesuffix("index.html") in searchable, f"Missing from search: {name}"
        for link in page.links:
            url = urlsplit(urljoin("/" + name, link))
            if url.scheme or url.netloc:
                continue
            target = SITE / unquote(url.path).lstrip("/")
            if target.is_dir():
                target /= "index.html"
            assert target.is_file(), f"Missing file on {name}: {link}"
            if url.fragment and target in pages:
                assert unquote(url.fragment) in pages[target].ids, f"Missing anchor on {name}: {link}"
            links += 1

    for source in (ROOT / "docs").rglob("*.md"):
        dest = SITE / source.relative_to(ROOT / "docs").with_suffix("")
        page = pages[dest.with_suffix(".html") if source.stem == "index" else dest / "index.html"]
        for example in re.findall(r"^\[(examples/[^]]+\.nut)\]\(", source.read_text(encoding="utf-8"), re.M):
            expected = (ROOT / example).read_text(encoding="utf-8").rstrip()
            assert expected in handbook, f"Example missing from llms-full.txt: {example}"
            assert expected in page.blocks, f"Example changed in rendered {source}: {example}"
            examples += 1
    print(f"PASS {count} searchable pages, {links} internal links and {examples} embedded examples")


if __name__ == "__main__":
    main()
