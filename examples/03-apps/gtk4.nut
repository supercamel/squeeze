// Run with sqgi. GTK drives both the widgets and Squeeze's GIO callbacks.
local Gtk = import("Gtk", "4.0"), Gio = import("Gio"), GLib = import("GLib")
local S = import(GLib.path_get_dirname(__FILE__) + "/../../squeeze.nut")

local app = Gtk.Application.new("org.sqgi.SqueezeCounter", Gio.ApplicationFlags.non_unique)
local window = null, server = null

app.connect(
    "activate",
    function() {
        if (window != null) {
            window.present();
            return
        }

        window = Gtk.ApplicationWindow.new(app)
        window.set_title("Squeeze counter")
        window.set_default_size(400, 280)

        local box = Gtk.Box.new(Gtk.Orientation.vertical, 16)
        box.set_margin_top(24)
        box.set_margin_bottom(24)
        box.set_margin_start(24)
        box.set_margin_end(24)
        window.set_child(box)

        local count = 0
        local value = Gtk.Label.new("0")
        value.add_css_class("title-1")
        local setCount = function(n) {
            count = n
            value.set_label(count.tostring())
        }

        local buttons = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        buttons.set_homogeneous(true)

        local add = Gtk.Button.new_with_label("Add one")
        add.add_css_class("suggested-action")
        add.connect("clicked", function() { setCount(count + 1) })

        local reset = Gtk.Button.new_with_label("Reset")
        reset.connect("clicked", function() { setCount(0) })

        buttons.append(add)
        buttons.append(reset)
        box.append(value)
        box.append(buttons)

        // Both handlers run on the GTK thread. Keep work here short.
        server = S.loopback({ connections = 8, handlers = 4, responseBytes = 4096 })
        local counter = { public = true, bodyBytes = 0, output = { count = "integer" } }
        server.get("/", counter, @(req) { count = count })
        server.rate_limit("POST", "/increment", { rate = 5, burst = 10 })
        server.post(
            "/increment",
            counter,
            function(req) {
                setCount(count + 1)
                return { count = count }
            }
        )

        // listen() attaches the service to the default GLib context and returns.
        local port = server.listen(0)
        local url = "http://127.0.0.1:" + port

        local address = Gtk.Label.new(url)
        address.set_selectable(true)
        local hint = Gtk.Label.new(
            "Open this address to read the count. Other local apps can also increment it."
        )
        hint.set_wrap(true)
        box.append(Gtk.Separator.new(Gtk.Orientation.horizontal))
        box.append(address)
        box.append(hint)

        window.present()
        print("Listening on " + url + "\n")
        stdout.flush()
    }
)

app.connect(
    "shutdown",
    function() {
        if (server != null) server.stop()
    }
)

app.run(0, null)
