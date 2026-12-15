local store = import("store.nut")
local fields = {
    title = {type = "string", min = 1, max = 160},
    details = {type = "string", max = 2000},
    kind = "string", priority = "string", status = "string"
}
local issue = clone fields
issue.id <- "integer"
issue.revision <- "integer"

local function valid(data) {
    return strip(data.title).len() > 0 && !data.title.contains("\0") && !data.details.contains("\0") &&
        ["Bug", "Feature", "Task"].find(data.kind) != null &&
        ["High", "Medium", "Low"].find(data.priority) != null &&
        ["backlog", "active", "done"].find(data.status) != null
}

return function(app, db, demo) {
    local api = app.group("/api/issues", demo ? {public = true} : {authenticated = true})
    // Squeeze bounds the number of admitted handlers. Give each database
    // operation a turn and always release the next waiter, including on error.
    local pending = null
    local function serial(handler) {
        return async function(req, res) {
            local prior = pending, turn = sqgi.Task()
            pending = turn
            if (prior) await prior
            try {
                if (!req.cancelled) {
                    res.header("Cache-Control", "no-store")
                    await handler(req, res)
                }
            } catch (e) {
                turn.resolve(null)
                throw e
            }
            turn.resolve(null)
        }
    }
    local function send(req, res, row, missing = 404) {
        if (req.cancelled) return
        if (row == null) return res.status(missing)
        res.header("ETag", "\"" + row.revision + "\"").json(row)
    }
    local function byId(handler) {
        return serial(async function(req, res) {
            local id = req.params.id
            if (!regexp("[1-9][0-9]{0,14}").match(id)) return res.status(404)
            if (req.method == "GET" || req.method == "HEAD")
                return await handler(req, res, id.tointeger(), null)
            local tag = req.headers.get("if-match", "")
            if (!regexp("\"[1-9][0-9]{0,14}\"").match(tag)) return res.status(400)
            return await handler(req, res, id.tointeger(), tag.slice(1, -1).tointeger())
        })
    }
    local write = {input = fields, validate = valid, output = issue, bodyBytes = 16384}
    local list = {type = "array", items = {type = "object", fields = issue}, max = store.capacity}
    api.get("", {bodyBytes = 0, output = list}, serial(async function(req, res) {
        local rows = await store.list(db)
        if (!req.cancelled) res.json(rows)
    }))
    api.get("/:id", {bodyBytes = 0, output = issue}, byId(async function(req, res, id, _) {
        send(req, res, await store.find(db, id))
    }))
    api.post("", write, serial(async function(req, res) {
        local row = await store.create(db, req.json())
        if (row && !req.cancelled) res.status(201).header("Location", "/api/issues/" + row.id)
        send(req, res, row, 409)
    }))
    api.route("PUT", "/:id", write, byId(async function(req, res, id, rev) {
        send(req, res, await store.replace(db, id, rev, req.json()), 412)
    }))
    api.route("DELETE", "/:id", {bodyBytes = 0}, byId(async function(req, res, id, rev) {
        local row = await store.remove(db, id, rev)
        if (!req.cancelled) res.status(row ? 204 : 412)
    }))
}
