#pragma once
#include <gio/gio.h>

G_BEGIN_DECLS
/**
 * sq_front_server_name:
 * @socket: accepted TCP socket, before a GIO handshake
 *
 * Returns: (transfer full) (nullable): SNI hostname, an empty string for an
 * incomplete ClientHello, or NULL on error or absent SNI.
 */
gchar *sq_front_server_name(GSocket *socket);
G_END_DECLS
