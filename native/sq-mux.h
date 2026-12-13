#pragma once
#include <gio/gio.h>

G_BEGIN_DECLS
#define SQ_MUX_TYPE_SESSION (sq_mux_session_get_type())
G_DECLARE_FINAL_TYPE(SqMuxSession, sq_mux_session, SQ_MUX, SESSION, GObject)
#define SQ_MUX_TYPE_BUDGET (sq_mux_budget_get_type())
G_DECLARE_FINAL_TYPE(SqMuxBudget, sq_mux_budget, SQ_MUX, BUDGET, GObject)

/**
 * sq_mux_budget_new:
 * Returns: (transfer full): a shared body budget for one event loop
 */
SqMuxBudget *sq_mux_budget_new(guint capacity);
guint sq_mux_budget_used(SqMuxBudget *self);
gboolean sq_mux_session_set_budget(SqMuxSession *self, SqMuxBudget *budget);
gboolean sq_mux_session_enable_admission(SqMuxSession *self, guint handshake_ms);
void sq_mux_session_close(SqMuxSession *self);

/**
 * sq_mux_session_new_http2:
 * Returns: (transfer full) (nullable): a single HTTP/2 connection
 */
SqMuxSession *sq_mux_session_new_http2(guint headers, guint fields, guint body, guint streams);
/**
 * sq_mux_session_new_http3:
 * Returns: (transfer full) (nullable): a QUIC endpoint on a borrowed UDP socket
 */
SqMuxSession *sq_mux_session_new_http3(GSocket *socket, const gchar *cert, const gchar *key,
                                     guint headers, guint fields, guint body, guint streams,
                                     guint connections, guint idle_ms);
gboolean sq_mux_session_feed(SqMuxSession *self, GBytes *bytes);
/**
 * sq_mux_session_output:
 * Returns: (transfer full) (nullable): HTTP/2 bytes ready for transmission
 */
GBytes *sq_mux_session_output(SqMuxSession *self);
gboolean sq_mux_session_step(SqMuxSession *self, gboolean readable);
guint sq_mux_session_expire(SqMuxSession *self, guint body_ms, guint write_ms);
gint64 sq_mux_session_next(SqMuxSession *self);
gboolean sq_mux_session_is_pending(SqMuxSession *self, gint64 ticket);
/**
 * sq_mux_session_peer_ip:
 * Returns: (transfer full) (nullable): validated QUIC peer address without port
 */
gchar *sq_mux_session_peer_ip(SqMuxSession *self, gint64 ticket);
/**
 * sq_mux_session_head:
 * Returns: (transfer full) (nullable): normalized ASCII fields
 */
gchar *sq_mux_session_head(SqMuxSession *self, gint64 ticket);
/**
 * sq_mux_session_body:
 * Returns: (transfer full) (nullable): binary request body
 */
GBytes *sq_mux_session_body(SqMuxSession *self, gint64 ticket);
gint64 sq_mux_session_body_size(SqMuxSession *self, gint64 ticket);
/**
 * sq_mux_session_take_body:
 * Returns: (transfer full) (nullable): request data removed from the native queue
 */
GBytes *sq_mux_session_take_body(SqMuxSession *self, gint64 ticket);
gboolean sq_mux_session_respond(SqMuxSession *self, gint64 ticket,
                                const gchar *header, GBytes *body);
gboolean sq_mux_session_begin_download(SqMuxSession *self, gint64 ticket,
                                        const gchar *header, guint length);
gboolean sq_mux_session_begin_stream(SqMuxSession *self, gint64 ticket, const gchar *header);
gboolean sq_mux_session_finish_stream(SqMuxSession *self, gint64 ticket);
gint sq_mux_session_download_state(SqMuxSession *self, gint64 ticket);
gboolean sq_mux_session_write_download(SqMuxSession *self, gint64 ticket, GBytes *chunk);
void sq_mux_session_cancel_download(SqMuxSession *self, gint64 ticket);
G_END_DECLS
