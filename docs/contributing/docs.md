# Build the docs

The handbook uses MkDocs and its Read the Docs theme. Building requires Python and the repository checkout, including the examples. SQGI is only needed to run the examples.

## Preview changes

From the root of the checkout create a dedicated environment. The site configuration and all paths below are relative to that root.

~~~sh
python3 -m venv build/docs-env
. build/docs-env/bin/activate
python -m pip install -r tools/docs-requirements.txt
python -m mkdocs serve
~~~

On Windows use `python -m venv build/docs-env` followed by `.\build\docs-env\Scripts\Activate.ps1` in PowerShell. Open [the preview](http://127.0.0.1:8000/). Edits to the pages, shared guides and example files trigger a rebuild.

## Edit a page

- Edit Markdown in `docs/` and register new pages in the `nav` section of `mkdocs.yml`. Use relative links to Markdown files, including for the generated pages below.
- Use fenced code blocks with a language name. The `squirrel` and `nut` fences use a build-time highlighter. Include a whole working example by putting `[examples/01-basics/hello.nut](../../examples/01-basics/hello.nut)` on a line by itself.
- Edit the original file for each shared guide. `tools/docs.py` includes it at build time and resolves links relative to the original location.
- Theme overrides live under `docs-theme/`. The stylesheet, copy button and logo are in `docs/assets/`.

| Edit this source | Generated page |
|---|---|
| `examples/README.md` | [Examples by difficulty](../../examples/README.md) |
| `LIMITS.md` | [Operating limits](../../LIMITS.md) |
| `PRODUCTION.md` | [Production profile](../../PRODUCTION.md) |
| `SECURITY-REGRESSIONS.md` | [Security regressions](../../SECURITY-REGRESSIONS.md) |

## Check a release

~~~sh
python -m mkdocs build --strict
python tests/docs.py
~~~

The build treats warnings as errors. The second command checks links and fragments in the rendered pages, the search index and included example text. Serve `build/docs` over HTTP to preview the static output with search enabled.

~~~sh
python -m http.server 8000 --bind 127.0.0.1 --directory build/docs
~~~

The repository includes `.readthedocs.yaml` for hosted builds. Connect the repository to a Read the Docs project to publish. Generated HTML stays outside version control.
