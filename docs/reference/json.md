# JSON and schemas

A route has three separate controls. `bodyBytes` limits the transfer, `json` limits parsing, and the `input` and `output` schemas specify the data the application accepts and returns.

## Schema syntax

~~~squirrel
local title = {type="string", min=1, max=120}
local book = {
    type="object",
    fields={
        title=title,
        pages={type="integer", min=1},
        tags={type="array", items="string", max=12, optional=true}
    }
}
app.post("/books", {
    public=true, bodyBytes=4096, input=book,
    output={title=title, pages="integer"},
    validate=@(v) v.pages <= 5000
}, @(req) req.json())
~~~

An input with a title, page count and tags passes validation. The response contains only the title and page count. Returning the input directly is useful here because projection is explicit.

| Type | Declaration and bounds |
|---|---|
| `string` | UTF-8. Inclusive `min` and `max` count bytes. Defaults 0 and 65,536 |
| `integer` | Integer, optionally bounded by integer `min` and `max` |
| `number` | Integer or finite floating-point value. Optional numeric bounds |
| `bool`, `null` | Exact JSON types. Optional and nullable have different meanings |
| `array` | Requires `items`. Inclusive item counts default to 0 and 4,096 |
| `object` | Requires `fields`. Up to 256 fields, with nonempty UTF-8 names up to 256 bytes |

A scalar can be declared as `"integer"` or `{type="integer"}`. The route shorthand `output={id="string"}` expands to `output={type="object", fields={id="string"}}`. Use the full form for nested objects, a field named `type` or an empty field set.

- Fields are required by default. Set `optional=true` on a field to allow absence. A supplied value still has to match its type.
- Input objects reject unknown fields. An additional `validate` predicate runs after the schema and must return `true`.
- Output objects contain only declared fields. An output field with `permission="notes.read"` is omitted unless the original authenticated grants include it. Validate resource ownership independently.
- A schema declaration is compiled at registration with a 1,024-node budget and a maximum depth of 32. A response schema mismatch is an application error.

## Parser bounds

Setting `input` enables parsing before hooks. To tighten a bound use, for example, `json={depth=4, properties=8}`. All overrides must be positive integers no larger than the defaults.

| Field | Maximum | Unit |
|---|---:|---|
| `depth` | 32 | Nested containers |
| `properties` | 256 | Members per object |
| `elements` | 4,096 | Values per array |
| `stringBytes` | 65,536 | Encoded bytes between quotes, including escapes |
| `numberBytes` | 64 | Bytes per numeric token |
| `nodes` | 16,384 | Values, including containers |
| `budgetBytes` | 4,194,304 | Estimated parse allocation in bytes |

The budget charges input length, 128 bytes per node, and 64 bytes plus twice the encoded length for each string or key. Actual VM memory also depends on the runtime. An exceeded parse bound returns 413. Invalid UTF-8, duplicate decoded keys, invalid syntax, non-finite numbers and out-of-range integer tokens return 400. Use strings to carry exact decimals.

## Standalone helpers

| Call | Result |
|---|---|
| `S.parseJson(data, options={})` | Parse a Squirrel byte string with the same limits |
| `S.jsonLimits(options)` | Validate overrides and return the complete parser settings |
| `S.schema(spec, output=false)` | Compile an explicit schema. Call the returned function with a value and optional grant table |
| `S.pickFields(value, {fields=["id","name"]})` | Select existing scalar fields from a flat table. Use an output schema for nested values |

In development mode, `res.json(value, {fields=["id"]})` uses the flat selector. Explicit route projection takes precedence and rejects an additional selector.
