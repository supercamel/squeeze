local Gtk = import("Gtk", "4.0"), Gio = import("Gio")
local start = import("server.nut")

local app = Gtk.Application.new("org.sqgi.squeeze", Gio.ApplicationFlags.non_unique)
local window = null, live = null

local stop = function() {
    if (live != null)
        live.server.stop()
    live = null
}

app.connect(
    "activate",
    function() {
        if (window != null) {
            window.present();
            return
        }

        window = Gtk.ApplicationWindow.new(app)
        window.set_title("Squeeze")
        window.set_default_size(380, 480)

        local box = Gtk.Box.new(Gtk.Orientation.vertical, 20)
        box.set_valign(Gtk.Align.center)
        box.set_margin_start(24)
        box.set_margin_end(24)

        local title = Gtk.Label.new("Squeeze")
        title.add_css_class("title-1")
        local state = Gtk.Label.new("Server stopped")
        local url = Gtk.Label.new("")
        url.set_selectable(true)
        local info = Gtk.Label.new(
            "Open the address in a browser on this device. Other local apps can also read this public health check."
        )
        info.set_wrap(true)

        local toggle = Gtk.Button.new_with_label("Start server")
        toggle.add_css_class("suggested-action")

        toggle.connect(
            "clicked",
            function() {
                if (live != null) {
                    stop()
                    state.set_label("Server stopped")
                    url.set_label("")
                    toggle.set_label("Start server")
                    return
                }

                try {
                    live = start()
                } catch (_) {
                    state.set_label("Could not start the local server");
                    return
                }

                state.set_label("Listening on this device")
                url.set_label(live.url + "/health")
                toggle.set_label("Stop server")
            }
        )

        foreach (widget in [title, state, url, info, toggle])
            box.append(widget)

        window.set_child(box)
        window.present()
    }
)

app.connect("shutdown", function() { stop() })
app.run(0, null)
