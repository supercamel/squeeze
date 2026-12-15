# Squeeze development

Read [llms.txt](llms.txt) for route contracts and [the test guide](docs/contributing/testing.md) for broader suites. Follow the nearest working file in `examples/`. [Patchbay](apps/patchbay/README.md) is the full browser and database example. Run `python3 tests/patchbay.py` for its HTTP contract. Keep the Squirrel library usable from an existing GLib loop.

- CLI sites return a registration function. The CLI owns the listener. Use `S.loopback` for local embedding.
- Declare access, request limits, input validation and response fields per route. Exercise accepted and rejected requests. Keep browser and origin checks enabled.
- Run `sqgi tests/unit.nut` for the library, `python3 tests/journey.py` for generated projects and `python3 tests/examples.py` for examples. Use `tools/squeeze` to exercise the checkout.
- Build docs with `python3 -m mkdocs build --strict` and run `python3 tests/docs.py`. Keep runnable examples and the agent index in sync.
