# Browser policy and cookies

Squeeze applies a browser policy before handing a request to the application and again when preparing its response. Strict servers require the defaults. For custom CORS, HTML or other overrides, configure `S.DevelopmentServer()` using `app.security(options)` before listening. Each call replaces the previous configuration.

## Origin checks and CORS

GET, HEAD and OPTIONS should be read-only. Every other method requires an Origin matching the listener scheme and request authority by default. A missing or disallowed Origin returns 403, even for a command-line client. A matching Origin is not proof of a user's identity.

To serve a separate browser origin, configure the allowed origins for writes and the browser's permission to read responses.

~~~squirrel
local app = S.DevelopmentServer().allow_loopback()
app.security({
    csrf=true,
    csrfOrigins=["https://ui.example.test"],
    cors={
        origins=["https://ui.example.test"],
        methods=["GET", "HEAD", "POST"],
        headers=["Content-Type"],
        exposeHeaders=["ETag"],
        credentials=true,
        maxAge=600
    }
})
~~~

`csrfOrigins` replaces the same-origin comparison with an explicit trusted list. Include your own origin if it should also submit writes. `cors.origins` is required for CORS. Methods default to GET and HEAD. Allowed and exposed headers default to empty arrays, credentials to false and preflight lifetime to 600 seconds. Use exact origins and token names. Wildcards are unsupported.

An allowed preflight receives 204 without invoking the route handler. CORS response fields are managed by Squeeze when enabled. WebSockets have a [separate Origin policy](../guides/websockets.md).

## Defaults

| Option | Default effect |
|---|---|
| `allowPublicHttp=false` | Require TLS outside loopback |
| `csrf=true` | Check Origin for state-changing methods |
| `cors` omitted | No cross-origin grants |
| `framing="deny"` | Deny framing with X-Frame-Options and a CSP frame-ancestors directive |
| `csp` | Restrict resources and form submissions to self. Block base URLs and embedded objects |
| `nosniff=true` | Send X-Content-Type-Options |
| `referrerPolicy="no-referrer"` | Omit the referrer |
| `resourcePolicy="same-origin"` | Restrict cross-origin resource use |
| `openerPolicy="same-origin"` | Set the opener policy to same-origin |
| `hsts=false` | No Strict-Transport-Security header. In development configuration, true requests one year on HTTPS, or supply seconds |
| `allowRawCookies=false` | Require unmodified cookie helper output |

The default CSP uses `default-src 'self'; base-uri 'none'; object-src 'none'; form-action 'self'; frame-ancestors 'none'`. Load scripts and styles as separate same-origin assets. If the framing option is active, leave `frame-ancestors` out of custom CSP text.

## Cookies

On an HTTPS response use the helper methods, once per cookie. Clear the cookie with the original path.

~~~squirrel
res.cookie("__Host-preference", "compact", {maxAge=3600, sameSite="Strict"})
~~~

~~~squirrel
res.clear_cookie("__Host-preference")
~~~

| Attribute | Default and restrictions |
|---|---|
| `path` | `/`. Use an absolute path. Domain cookies are unsupported |
| `maxAge` | Omit for a session cookie. Clearing sets zero |
| `secure` | True. Requires HTTPS |
| `httpOnly` | True. Strict handlers must retain it |
| `sameSite` | Lax. Strict is also accepted. None requires Secure and the development profile |

Each cookie produces a separate Set-Cookie field of at most 4,096 bytes. Encode arbitrary values before passing them to the helpers. The application owns session storage and identity verification.

## Response caching

The default is `Cache-Control: no-store`. Opt in explicitly for a public GET or HEAD response. The policy can override the requested value for authenticated requests, credential headers, Set-Cookie and other sensitive responses. Eligible cacheable responses vary on Cookie and Authorization. CORS contributes Origin where appropriate.

[examples/02-http/menu.nut](../../examples/02-http/menu.nut)

Try `curl -i http://127.0.0.1:8080/drinks/lime` with this example running. The anonymous response contains a 60-second cache directive and excludes the supplier field.
