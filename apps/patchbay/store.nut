local capacity = 100
local insert = @"INSERT INTO issues(title,details,kind,priority,status)
    SELECT ?,?,?,?,? WHERE (SELECT count(*) FROM issues) < ? RETURNING *"

local initialize = async function(db, demo) {
    await db.execute(@"CREATE TABLE IF NOT EXISTS issues(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL, details TEXT NOT NULL,
        kind TEXT NOT NULL, priority TEXT NOT NULL, status TEXT NOT NULL,
        revision INTEGER NOT NULL DEFAULT 1)")
    if (!demo) return
    // Demo boards live on a dedicated in-memory connection.
    foreach (row in [
        ["Add a compact view for tablets", "Keep the issue title visible in portrait orientation.", "Feature", "Low", "done"],
        ["Fix dates after midnight", "Show dates in the device's local time zone.", "Bug", "High", "done"],
        ["Polish the empty state", "Give new workspaces a short first step.", "Task", "Low", "active"],
        ["Add keyboard shortcuts", "Open the editor and focus search from the keyboard.", "Feature", "Medium", "backlog"],
        ["Update the onboarding copy", "Explain where workspace data is stored.", "Task", "Low", "backlog"],
        ["Build a reusable colour palette", "Check light and dark surfaces before publishing.", "Task", "Medium", "active"],
        ["Export the board as CSV", "Include issue number, priority and current status.", "Feature", "Medium", "backlog"],
        ["Keep filters when switching views", "Changing views should preserve search and priority.", "Bug", "High", "active"],
        ["Fix clipped labels on mobile", "Long category names wrap outside the issue card on narrow screens.", "Bug", "High", "backlog"]
    ]) await db.execute(insert, row.append(capacity))
}

local function values(data) {
    return [strip(data.title), data.details, data.kind, data.priority, data.status]
}

return {
    capacity = capacity,
    initialize = initialize,
    list = @(db) db.query("SELECT * FROM issues ORDER BY id DESC"),
    find = @(db, id) db.one("SELECT * FROM issues WHERE id = ?", [id]),
    create = @(db, data) db.one(insert, values(data).append(capacity)),
    replace = @(db, id, rev, data) db.one(@"UPDATE issues SET title=?, details=?, kind=?,
        priority=?, status=?, revision=revision+1 WHERE id=? AND revision=? RETURNING *",
        values(data).append(id).append(rev)),
    remove = @(db, id, rev) db.one("DELETE FROM issues WHERE id=? AND revision=? RETURNING id", [id, rev])
}
