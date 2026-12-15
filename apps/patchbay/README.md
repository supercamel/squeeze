# Patchbay issue tracker

Track a small project on a three-column board or in a list. Patchbay serves its own browser interface and a JSON API from Squeeze. One async sqsql connection keeps a SQLite worker open for the lifetime of the server. The frontend is plain HTML, CSS and JavaScript with no build step or external services.

![Patchbay showing nine issues in Backlog, In progress and Done](board.png)

## Try the demo

Use SQGI 0.3.23 or newer with the [Squeeze module](https://squeeze.readthedocs.io/en/latest/start/install/), [sqsql module](https://sqsql.readthedocs.io/en/latest/start/install/) and SQLite. Run from this directory.

~~~sh
sqgi main.nut --demo
~~~

Open the printed address. Search for `PB-009`, open the issue and move it to **In progress**. Switch to **List** to check that your filter is still active. Clear the filter and drag a card between columns. Press **N** for a new issue and **/** to search.

The demo creates nine issues in memory. Other processes on this computer can read and edit this demo. Use sample data only. Restarting resets it. Stop the server with Ctrl+C.

## Keep a private board

Omit `--demo`. Set `PATCHBAY_KEY` to a unique random access key of 16–128 visible ASCII characters without spaces. Enter the same value in the browser. For example, to read it without echoing it in Bash, run

~~~bash
read -rs -p 'Board key ' PATCHBAY_KEY
echo
PATCHBAY_KEY="$PATCHBAY_KEY" sqgi main.nut
unset PATCHBAY_KEY
~~~

The default database is `patchbay/issues.db` under GLib's user data directory. Set `PATCHBAY_DATA_DIR` to choose the directory containing `issues.db`. A new private board starts empty. Restart with a different key to change access. The key controls HTTP access only. The database is an ordinary SQLite file.

This is a single-owner local tool. It binds to a random loopback port and uses HTTP. Keep the listener and the key on the same machine. The browser sends the key in an Authorization header, keeps it in tab memory and forgets it on lock or reload. Static files are public. The private API requires the key on every request.

## Follow an edit through the app

1. [main.nut](main.nut) loads three fixed browser assets, sets up authentication and starts the worker. The development server profile permits HTML and CSS with the default browser policy.
2. [board.js](public/board.js) submits five fields. The browser renders user text with `textContent`. It waits for a successful write before updating the board.
3. [routes.nut](routes.nut) declares access, byte limits, JSON schemas and allowed values. Each handler waits for its turn on the one SQLite connection.
4. [store.nut](store.nut) binds values and matches the ID and revision in the same SQL statement. A stale tab cannot overwrite a newer change. Copy your unsaved text and refresh to see the winning edit.

| Request | Result |
| --- | --- |
| `GET /api/issues` | Up to 100 issues in descending ID order |
| `GET /api/issues/9` | One issue with an ETag such as `"1"`, or 404 |
| `POST /api/issues` | 201 with the new issue and Location, or 409 at capacity |
| `PUT /api/issues/9` | All five fields and an `If-Match` header with the quoted revision. Returns the updated issue |
| `DELETE /api/issues/9` | Empty body and the same `If-Match` requirement. Returns 204 |

Send the matching Origin on writes. POST and PUT use `application/json` with `title` (1–160 UTF-8 bytes), `details` (0–2,000 bytes), `kind` (Bug, Feature, Task), `priority` (High, Medium, Low) and `status` (backlog, active, done). Missing or malformed revisions return 400. A stale revision or a deleted issue returns 412 on conditional writes.

## Work from sibling checkouts

On Linux with this repository next to sqsql, install SQGI, SQLite and `g-ir-compiler`. Run the following in a subshell from the Squeeze root to stage only the runtime files. The directory is temporary.

~~~sh
(
  set -eu
  modules=$(mktemp -d)
  trap 'rm -rf "$modules"' EXIT
  mkdir -p "$modules/squeeze/src" "$modules/sqsql/sqsql"
  cp squeeze.nut "$modules/squeeze/"
  cp src/*.nut "$modules/squeeze/src/"
  cp ../sqsql/sqsql.nut "$modules/sqsql/"
  cp ../sqsql/sqsql/*.nut ../sqsql/sqsql/*.gir "$modules/sqsql/sqsql/"
  export SQGI_APP_SHARE="$modules"
  python3 tests/patchbay.py
  sqgi apps/patchbay/main.nut --demo
)
~~~

## Verify and distribute

With modules installed, run `sqgicheck apps/patchbay/main.nut` and `python3 tests/patchbay.py` from the repository root. The [integration test](../../tests/patchbay.py) starts real listeners and covers both modes, simultaneous edits, persistence across restarts and capacity. Python is only needed for the test.

From `apps/patchbay` use [sqgipkg3](https://sqgi.readthedocs.io/en/latest/packaging/desktop/) with [sqgipkg.json](sqgipkg.json). Change both platform arguments to `windows` for a Windows directory build.

~~~sh
sqgipkg3 check -p linux -a x86_64 --json
sqgipkg3 build -p linux -a x86_64
~~~

Look up the artifact in the output directory's `sqgipkg-build.json`. Run `Patchbay.AppImage --demo` or `Patchbay-console.exe --demo` from a terminal and try creating an issue.
