# Build a task API

This example keeps up to 100 tasks in memory and exposes five operations. It combines one-argument handlers for ordinary responses with explicit responses for creation, updates and errors.

~~~sh
./tools/squeeze run examples/03-apps/tasks.nut
~~~

## Create and change a task

Use a second terminal. Each write includes the same Origin as the server.

~~~sh
base=http://127.0.0.1:8080
curl -i -H "Origin: $base" -H 'Content-Type: application/json' \
  -d '{"title":"Write the release notes"}' "$base/tasks"
~~~

Look for `201 Created` and `Location: /tasks/1`. The ID is a string. If the server has already created a task, use the path it returned.

~~~sh
curl "$base/tasks/1"
curl -X PATCH -H "Origin: $base" -H 'Content-Type: application/json' \
  -d '{"done":true}' "$base/tasks/1"
curl "$base/tasks"
curl -i -X DELETE -H "Origin: $base" "$base/tasks/1"
~~~

PATCH replaces the boolean flag. DELETE returns 204 with no response body. A subsequent GET on the deleted task returns 404.

## How the routes fit together

| Operation | Route relative to `/tasks` | Contract |
|---|---|---|
| List | `GET ""` | Array ordered by numeric ID, at most 100 entries |
| Create | `POST ""` | A title of 1–120 bytes. A full list returns 409 |
| Read | `GET /:id` | One projected task or 404 |
| Update | `PATCH /:id` | Exactly one boolean field named `done` |
| Delete | `DELETE /:id` | No body, 204 on success |

The group prefix itself uses the empty child path. A child path of `/` would register `/tasks/`. The POST rate limit is registered on the server with its complete path. The GET routes inherit the group's access setting and accept no body.

[examples/03-apps/tasks.nut](../../examples/03-apps/tasks.nut)

## Moving beyond one process

Restarting the server clears the table. With a worker pool, each worker would own a different table and ID counter. To keep tasks across restarts, you could use [sqsql](https://sqsql.readthedocs.io/) to store them in a SQLite file. The [sqsql repository](https://github.com/supercamel/sqsql) includes runnable Squirrel examples.

For shared state, place creation, ownership checks and updates in a store that supports atomic operations. Give each worker access only to the resources it needs. See [access policies](access.md) and [managed applications](../deploy/workers.md).
