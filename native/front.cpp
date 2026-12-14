#include "sq-front.h"
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <memory>

namespace {
// Let OpenSSL assemble the records and validate SNI on a copy. Stop in the
// name callback, before key selection. Only GIO can read or write wire data.
int capture(SSL *ssl, int *alert, void *data) {
    auto result = static_cast<char **>(data);
    *result = g_strdup(SSL_get_servername(ssl, TLSEXT_NAMETYPE_host_name));
    *alert = SSL_AD_UNRECOGNIZED_NAME;
    return SSL_TLSEXT_ERR_ALERT_FATAL;
}
}

gchar *sq_front_server_name(GSocket *socket) {
    constexpr size_t cap = 65536;
    auto bytes = std::make_unique<unsigned char[]>(cap);
    GInputVector vector{bytes.get(), cap};
    int flags = G_SOCKET_MSG_PEEK;
    GError *error = nullptr;
    auto blocking = g_socket_get_blocking(socket);
    g_socket_set_blocking(socket, false);
    auto size = g_socket_receive_message(socket, nullptr, &vector, 1, nullptr, nullptr,
                                         &flags, nullptr, &error);
    g_socket_set_blocking(socket, blocking);
    if (size <= 0) {
        bool wait = g_error_matches(error, G_IO_ERROR, G_IO_ERROR_WOULD_BLOCK);
        g_clear_error(&error);
        return wait ? g_strdup("") : nullptr;
    }
    char *name = nullptr;
    std::unique_ptr<SSL_CTX, decltype(&SSL_CTX_free)> ctx(SSL_CTX_new(TLS_server_method()), SSL_CTX_free);
    if (!ctx) return nullptr;
    SSL_CTX_set_tlsext_servername_callback(ctx.get(), capture);
    SSL_CTX_set_tlsext_servername_arg(ctx.get(), &name);
    std::unique_ptr<SSL, decltype(&SSL_free)> ssl(SSL_new(ctx.get()), SSL_free);
    if (!ssl) return nullptr;
    auto bio = BIO_new_mem_buf(bytes.get(), static_cast<int>(size));
    if (!bio) return nullptr;
    BIO_set_mem_eof_return(bio, -1);
    SSL_set0_rbio(ssl.get(), bio);
    SSL_set0_wbio(ssl.get(), BIO_new(BIO_s_null()));
    if (!SSL_get_wbio(ssl.get())) return nullptr;
    ERR_clear_error();
    auto result = SSL_accept(ssl.get());
    auto pending = SSL_get_error(ssl.get(), result) == SSL_ERROR_WANT_READ;
    ERR_clear_error();
    if (pending && !name && size < static_cast<gssize>(cap)) return g_strdup("");
    if (name && (!*name || !g_str_is_ascii(name))) g_clear_pointer(&name, g_free);
    return name;
}
