# Your first API

Build a tiny calculator. It greets a user by name, accepts two integers and returns their sum. Start in the checkout after [installing SQGI](install.md). On Windows complete the [Ooblerg walkthrough](windows.md) first. Use a fresh folder for this checkout example so you can keep the standalone script.

## 1. Register a public route

Save this as `site.nut` in the repository root.

~~~squirrel
return function(app) {
    app.get("/", {public=true}, @(req) "Calculator ready\n")
}
~~~

The file returns a function. Squeeze calls it once when the server starts. The shorter `@(req)` function runs once per matching request. Its string becomes the plain text response.

~~~sh
./tools/squeeze run site.nut
~~~

Open [the root page](http://127.0.0.1:8080/), check for `Calculator ready` and stop the process. On Windows substitute `.\tools\squeeze.cmd` for `./tools/squeeze` throughout.

## 2. Group related routes

Replace the contents of `site.nut` with the complete example below. The group shares an access declaration and a handler time limit.

[examples/01-basics/quick.nut](../../examples/01-basics/quick.nut)

The GET path captures one segment in `req.params.name`. POST requests must fit in 256 bytes. `input` checks the JSON before the handler runs, and `output` selects the fields sent back. The handler sees the parsed object through `req.json()`.

## 3. Make a request

Restart `./tools/squeeze run site.nut`. In a second terminal run the following commands. Shell examples use POSIX quoting.

~~~sh
base=http://127.0.0.1:8080
curl "$base/api/hello/Sam"
curl -H "Origin: $base" -H 'Content-Type: application/json' \
  -d '{"a":19,"b":23}' "$base/api/sum"
~~~

The first request returns `{"hello":"Sam"}`. The second returns `{"sum":42}`. In PowerShell the same POST looks like this.

~~~powershell
$base = 'http://127.0.0.1:8080'
Invoke-RestMethod -Uri "$base/api/sum" -Method Post -Headers @{Origin=$base} -ContentType 'application/json' -Body '{"a":19,"b":23}'
~~~

## 4. Check the contract

Change one thing at a time in the POST request and use `curl -i` to see the response status.

| Change | Result | Why |
|---|---|---|
| Add a third field | 400 | The object schema accepts only `a` and `b` |
| Send `"19"` as a string | 400 | Strings are not converted to integers |
| Omit the Origin header | 403 | The default browser policy checks state-changing requests |
| Use `text/plain` | 415 | A JSON input schema selects the JSON media type |

Use the exact host and port in both the URL and Origin. `localhost` and `127.0.0.1` count as different origins.

## 5. Choose what to learn next

- Add IDs, status codes and updates with the [task API](../guides/tasks.md).
- Learn how [one- and two-argument handlers](../reference/routes.md#handler-signatures) differ.
- Run this same module with [managed workers](../reference/cli.md#build-and-serve) after installing the worker prerequisites.
