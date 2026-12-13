"""Verify the TCP key exchange against the local SQGI fixture with OpenSSL defaults."""
import os
import select
import socket
import time
import unittest

from OpenSSL import SSL
from cryptography import x509
from integration import Fixture


class TCPGroups(Fixture):
    protocols = () if os.getenv("SQUEEZE_HTTP1_ONLY") == "1" else ("h2",)
    tight = True

    def test_groups(self):
        cert = x509.load_pem_x509_certificate(self.cert.read_bytes())
        for protocol in (b"http/1.1", b"h2") if self.protocols else (b"http/1.1",):
            with self.subTest(alpn=protocol):
                ctx = SSL.Context(SSL.TLS_CLIENT_METHOD)
                ctx.set_min_proto_version(SSL.TLS1_3_VERSION)
                ctx.set_verify(SSL.VERIFY_PEER)
                ctx.load_verify_locations(str(self.cert))
                ctx.set_alpn_protos([protocol])
                with socket.create_connection(("127.0.0.1", self.secure), 4) as sock:
                    tls = SSL.Connection(ctx, sock)
                    tls.set_connect_state()
                    tls.set_tlsext_host_name(b"localhost")
                    deadline = time.monotonic() + 4
                    while True:
                        try:
                            tls.do_handshake()
                            break
                        except (SSL.WantReadError, SSL.WantWriteError) as wait:
                            reading = isinstance(wait, SSL.WantReadError)
                            left = max(0, deadline - time.monotonic())
                            rd, wr, _ = select.select([sock] if reading else [], [] if reading else [sock], [], left)
                            self.assertTrue(rd or wr, "local TLS handshake timed out")
                    self.assertEqual(tls.get_peer_certificate(as_cryptography=True), cert)
                    self.assertEqual(tls.get_alpn_proto_negotiated(), protocol)
                    group = tls.get_group_name()
                    self.assertTrue(group)
                    print(protocol.decode(), tls.get_protocol_version_name(), group, flush=True)
                    if os.getenv("SQUEEZE_REQUIRE_HYBRID") == "1":
                        self.assertEqual(group.upper(), "X25519MLKEM768")
                self.wait_for_work("handshakes", 0)


if __name__ == "__main__":
    unittest.main()
