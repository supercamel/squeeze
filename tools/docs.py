"""Build the handbook from the same examples and guides shipped in the repository."""
from pathlib import Path
import posixpath
import re

from mkdocs.structure.files import File
from pygments import highlight
from pygments.formatters import HtmlFormatter
from pygments.lexers.javascript import JavascriptLexer
from pygments.lexer import inherit, words
from pygments.token import Keyword

ROOT = Path(__file__).resolve().parents[1]
GUIDES = {
    "apps/patchbay/README.md": "guides/patchbay.md",
    "apps/patchbay/board.png": "guides/patchbay.png",
    "examples/README.md": "start/examples.md",
    "PRODUCTION.md": "deploy/production.md",
    "LIMITS.md": "reference/limits.md",
    "SECURITY-REGRESSIONS.md": "contributing/regressions.md",
}
TOPICS = {
    "worker-supervision": "deploy/workers.md",
    "separate-applications": "deploy/workers.md#application-options",
    "file-access-and-process-containment": "deploy/production.md#worker-resources-and-recovery",
    "body-budgets": "reference/rates.md#body-budgets",
    "rate-limits": "reference/rates.md",
    "direct-http2-and-http3": "deploy/tls.md#http2-and-http3",
    "test": "contributing/testing.md",
}


def on_files(files, *, config):
    for source, dest in GUIDES.items():
        files.append(File.generated(config, dest, abs_src_path=str(ROOT / source)))
    return files


def on_serve(server, *, config, builder):
    for name in ["examples", *GUIDES]:
        server.watch(str(ROOT / name), builder)
    return server


class SquirrelLexer(JavascriptLexer):
    """Highlight Squirrel's C-style syntax and its additional keywords."""
    tokens = {"root": [(words(("local", "foreach", "in", "clone", "base", "resume"),
                              prefix=r"\b", suffix=r"\b"), Keyword), inherit]}


def on_page_markdown(markdown, *, page, config, **kwargs):
    dest = page.file.src_uri
    source = next((k for k, v in GUIDES.items() if v == dest), "docs/" + dest)
    repo = config.repo_url.rstrip("/") + "/blob/main/"

    def link(match):
        target, marker, anchor = match[1].partition("#")
        path = posixpath.normpath(posixpath.join(posixpath.dirname(source), target))
        if path == "REFERENCE.md" and anchor in TOPICS:
            topic = TOPICS[anchor]
        elif path in GUIDES:
            topic = GUIDES[path] + marker + anchor
        elif path.startswith("docs/"):
            topic = path.removeprefix("docs/") + marker + anchor
        else:
            if not (ROOT / path).is_file():
                raise ValueError(f"Broken link in {source}: {path}")
            return repo + path + marker + anchor
        return posixpath.relpath(topic, posixpath.dirname(dest))

    # Keep ordinary Markdown links usable both on GitHub and in the built site.
    markdown = re.sub(r"(?<=\]\()([\w./-]+(?:#[\w-]+)?)(?=\)(?!`))", link, markdown)

    def example(match):
        path = match[1]
        code = (ROOT / path).read_text(encoding="utf-8").rstrip()
        return f"[{path}]({repo}{path})\n\n~~~squirrel\n{code}\n~~~"

    # Highlight at build time so a page makes no requests to a code CDN.
    markdown = re.sub(r"^\[(examples/[\w/-]+\.nut)\]\(" + re.escape(repo) + r"\1\)$",
                      example, markdown, flags=re.M)
    page.source_markdown = markdown
    return re.sub(r"^(~~~|```)(?:squirrel|nut)\n(.*?)^\1$",
                  lambda m: highlight(m[2], SquirrelLexer(), HtmlFormatter(cssclass="codehilite")),
                  markdown, flags=re.M | re.S)
