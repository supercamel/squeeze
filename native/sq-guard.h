#pragma once
#include <glib.h>

G_BEGIN_DECLS
/**
 * sq_guard_lockdown:
 * @allow_reads: permit ordinary read-only file opens
 *
 * Install a process-wide Linux seccomp filter. Call before serving traffic.
 * Returns: whether all restrictions were installed
 */
gboolean sq_guard_lockdown(gboolean allow_reads, GError **error);
G_END_DECLS
