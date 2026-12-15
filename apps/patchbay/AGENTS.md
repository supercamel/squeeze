# Patchbay development

Start with the [walkthrough](README.md). Run `sqgi main.nut --demo` for a temporary board. The server prints its loopback address. For persistence tests use a disposable `PATCHBAY_DATA_DIR` and a test-only `PATCHBAY_KEY`.

- Keep browser code in `public/`. Use text nodes for issue content and preserve keyboard editing alongside drag and drop.
- Keep route policies and schemas in `routes.nut` and SQL in `store.nut`. Apply revision checks to edits and deletes in SQL. Serialize calls on the shared worker.
- Exercise both the demo and the private API. Run `sqgicheck main.nut` here and `python3 tests/patchbay.py` from the Squeeze root. Check search and filters in both views, then edit the same issue in two tabs to confirm a conflict leaves the newer version intact.
