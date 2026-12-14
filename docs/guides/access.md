# Protect a route

Squeeze decides whether to admit a request using an application-supplied identity provider, a route access declaration and an optional resource check. The application decides how to verify credentials.

Try the [Switchback blog](../../examples/README.md#switchback-members-only-blog) to see a complete sign-in flow with a public login page, a members-only journal and a sign-out button.

## Decide who can see a profile

Suppose signed-in customers can read their own profile and staff can also see a support note. The function below takes two application dependencies. `verify` must return a verified identity or `null`. `readProfile` returns a record for an ID. The example assumes a TLS listener.

~~~squirrel
function profiles(app, verify, readProfile) {
    app.authenticate(function(view) {
        return verify(view.headers)
    })
    local api = app.group("/api", {
        authenticated=true,
        requireTLS=true,
        permissions=["profile.read"]
    })
    api.get("/profiles/:id", {
        authorize=@(view, user) view.params.id == user.id,
        output={
            id="string",
            name="string",
            note={type="string", permission="support.notes", optional=true}
        }
    }, function(req) {
        return readProfile(req.principal.id)
    })
}
~~~

A verified caller with ID `"42"` and `profile.read` can read `/api/profiles/42`. If the record contains `note`, Squeeze includes it only for callers who also hold `support.notes`. The ownership check still applies to staff.

## Provider and authorizer contracts

| Call | Inputs and result |
|---|---|
| `app.authenticate(provider)` | Register a synchronous function before binding. Return an identity table with a nonempty string `id` of at most 256 bytes and an optional `permissions` array |
| `provider(view)` | Reads a snapshot of `headers`, `method`, `path`, `params`, `peerIp` and `secure`. No body is available |
| `authorize(view, identity)` | Must return exactly `true` to grant access. A denial, exception or invalid identity results in 403 |
| `req.principal` | Available on authenticated requests. Contains `id` and a table of granted permission names |

Use unique permission tokens, at most 256 per list and 128 bytes per token. Matching is exact. Every permission in the route's list is required. An authenticated route with no provider fails the listener check. A public route does not invoke the provider.

## Understand when checks run

1. Squeeze matches the route against the original path and method. HTTP/1 admission runs before reading the body or sending `100 Continue`. Multiplexed transports may already hold bounded native data.
2. For a protected request with a nonempty body, Squeeze checks the grant again before decoding it. It also rechecks after hooks before invoking a protected handler.
3. Identity changes and loss of an original grant invalidate the decision. A newly acquired permission does not expand the response projection for the current request.
4. WebSockets recheck access before the upgrade and around application messages. A connection can remain idle until the next message boundary.

Keep providers fast and free of side effects. Treat client-supplied identity headers as unverified input. If a handler awaits work, check ownership and permissions when committing a change. Each worker needs a consistent view of revocations.

See [route groups](../reference/routes.md#groups), [schemas](../reference/json.md) and [production configuration](../../PRODUCTION.md).
