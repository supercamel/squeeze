// Single-process demo. Restarting the server clears the list.
return function(app) {
    local tasks = {}, nextId = 1
    local title = { type = "string", min = 1, max = 120 }
    local task = { id = "string", title = title, done = "bool" }

    local api = app.group("/tasks", { public = true, bodyBytes = 1024 })
    app.rate_limit("POST", "/tasks", { rate = 5, burst = 10 })

    api.get(
        "",
        {
            output = {
                type = "array",
                items = { type = "object", fields = task },
                max = 100
            }
        },
        function(req) {
            local list = []
            foreach (item in tasks)
                list.append(item)

            list.sort(@(a, b) a.id.tointeger() <=> b.id.tointeger())
            return list
        }
    )

    api.post(
        "",
        { input = { title = title }, output = task },
        function(req, res) {
            if (tasks.len() >= 100)
                return res.status(409)

            local id =(nextId++).tostring()
            tasks[id] <- { id = id, title = req.json().title, done = false }
            res.status(201).header("Location", "/tasks/" + id).json(tasks[id])
        }
    )

    api.get(
        "/:id",
        { output = task },
        function(req, res) {
            local id = req.params.id
            if (!(id in tasks))
                return res.status(404)

            res.json(tasks[id])
        }
    )

    api.route(
        "PATCH", "/:id",
        { input = { done = "bool" }, output = task },
        function(req, res) {
            local id = req.params.id
            if (!(id in tasks))
                return res.status(404)

            tasks[id].done = req.json().done
            res.json(tasks[id])
        }
    )

    api.route(
        "DELETE", "/:id",
        { bodyBytes = 0 },
        function(req, res) {
            local id = req.params.id
            if (!(id in tasks))
                return res.status(404)

            delete tasks[id]
            res.status(204)
        }
    )
}
