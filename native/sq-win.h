#pragma once
#include <gio/gio.h>

G_BEGIN_DECLS
/**
 * sq_win_is_app_container:
 * Returns: whether Windows reports AppContainer isolation for this process
 */
gboolean sq_win_is_app_container(GError **error);
/**
 * sq_win_duplicate:
 * Returns: (transfer full): one child-specific Winsock transfer record
 */
GBytes *sq_win_duplicate(GSocket *listener, guint pid, guint memory_mib, guint cpu_seconds, GError **error);
/**
 * sq_win_control:
 * Returns: (transfer full): the worker's inherited supervisor pipe
 */
GInputStream *sq_win_control(GError **error);
/**
 * sq_win_receive:
 * Returns: (transfer full): the shared listener after applying process limits
 */
GSocket *sq_win_receive(GInputStream *control, GError **error);
G_END_DECLS
