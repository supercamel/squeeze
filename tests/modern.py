"""Direct TLS and QUIC interoperability tests using independent protocol clients."""
import asyncio
import json
import os
from fixture_io import read_status
from pathlib import Path
import unittest
from integration import Fixture, GET, DEFAULT_CSP

import h2.config
import h2.connection
import h2.events


def headers(method, path, body):
    authority = b"other.test" if path == b"/wrong-host" else b"localhost"
    fields = [(b":method", method), (b":scheme", b"https"),
              (b":authority", authority), (b":path", path)]
    if path in (b"/browser", b"/preflight"):
        fields.append((b"origin", b"https://ui.example.test"))
    if path == b"/preflight":
        fields.append((b"access-control-request-method", b"GET"))
    if path == b"/checked":
        fields.append((b"content-type", b"application/json"))
    if method == b"POST" and path in (b"/echo", b"/checked"):
        fields.append((b"origin", b"https://localhost"))
    if body:
        fields.append((b"content-length", str(len(body)).encode()))
    return fields


# Both clients send the same requests concurrently, including GET and HEAD
# on the same streaming route. HEAD cannot predict the producer's length.
BINARY = bytes(range(256)) * 200
CASES = [
    (b"GET", b"/wait", b"", b"200", b"ready"),
    (b"GET", b"/", b"", b"200", b"ok"),
    (b"POST", b"/echo", BINARY, b"200", BINARY),
    (b"GET", b"/stream", b"", b"200", b"a\x00b"),
    (b"GET", b"/bad%zz", b"", b"400", b""),
    (b"GET", b"/blocked", b"", b"403", b""),
    (b"GET", b"/empty", b"", b"204", b""),
    (b"HEAD", b"/stream", b"", b"200", b""),
]


def batches():
    """Refill all stream slots repeatedly on the same connection."""
    first = list(CASES)
    first[4] = (b"GET", b"/wrong-host", b"", b"421", b"")
    first[5] = (b"GET", b"/producer-timeout", b"", b"503", b"")
    first[6] = (b"GET", b"/beyond-codec", b"", b"503", b"")
    yield first
    checked = list(CASES)
    checked[3:7] = [(b"POST", b"/checked", body, code, answer) for body, code, answer in [
        (b'{"x":"ok"}', b"200", b"ok"), (b'{"x":1,"y":2}', b"413", b""),
        (b'{"x":}', b"400", b""), (b" " * 25, b"413", b"")]]
    yield checked
    download = list(checked)
    download[2] = (b"GET", b"/download", b"", b"200", b"abc\x00" * 40960)
    download[3] = (b"GET", b"/api/items/42", b"", b"200", b'{"id":"42"}')
    yield download
    for path in (b"/live", b"/known"):
        generic = list(checked)
        generic[2] = (b"GET", path, b"", b"200", b"abc\x00" * 24576)
        yield generic
    for turn in range(15 if os.getenv("SQUEEZE_LONG") == "1" else 2):
        cases = list(CASES)
        if turn == 1:
            cases[3] = (b"GET", b"/browser", b"", b"200", b"browser")
            cases[4] = (b"OPTIONS", b"/preflight", b"", b"204", b"")
            cases[5] = (b"POST", b"/json", b"{}", b"403", b"")
            cases[6] = (b"GET", b"/public", b"", b"200", b"public")
        if not turn:
            cases[3] = (b"GET", b"/raw-cookie", b"", b"500", b"")
            cases[5] = (b"GET", b"/limited/two", b"", b"429", b"")
            cases[6] = (b"GET", b"/bad-status", b"", b"500", b"")
        blob = bytes([turn]) + BINARY[:(turn * 7919 + 16383) % len(BINARY)]
        cases[2] = (b"POST", b"/echo", blob, b"200", blob)
        yield cases


class ModernFixture(Fixture):
    def prime_route(self):
        code, _, body = self.request(GET.replace(b"/ ", b"/limited/one "))
        self.assertEqual((code, body), (200, b"127.0.0.1"))

    def check_headers(self, event, expected, path):
        fields = dict(event.headers)
        self.assertEqual(fields[b":status"], expected, (path, event.stream_id))
        if path == b"/live":
            self.assertNotIn(b"content-length", fields)
        if path == b"/known":
            self.assertEqual(fields[b"content-length"], b"98304")
        if path == b"/download":
            self.assertEqual(fields[b"content-length"], b"163840")
            self.assertEqual(fields[b"content-disposition"], b"attachment")
        self.assertNotIn(b"x-original", fields)
        self.assertEqual(fields[b"strict-transport-security"], b"max-age=31536000")
        self.assertEqual(fields[b"x-frame-options"], b"DENY")
        self.assertEqual(fields[b"content-security-policy"], DEFAULT_CSP.encode())
        self.assertEqual(fields[b"referrer-policy"], b"no-referrer")
        self.assertEqual(fields[b"cross-origin-resource-policy"], b"same-origin")
        self.assertEqual(fields[b"cross-origin-opener-policy"], b"same-origin")
        cache = b"public, max-age=60" if path == b"/public" else b"no-store"
        self.assertEqual([v for k, v in event.headers if k == b"cache-control"], [cache])
        if path == b"/public":
            self.assertEqual(fields[b"vary"], b"Origin, Cookie, Authorization")
        if path != b"/browser":
            self.assertNotIn(b"set-cookie", fields)
        if path in (b"/browser", b"/preflight"):
            self.assertEqual(fields[b"access-control-allow-origin"], b"https://ui.example.test")
        else:
            self.assertNotIn(b"access-control-allow-origin", fields)
        if path == b"/preflight":
            self.assertEqual(fields[b"access-control-allow-methods"], b"GET")
        if path == b"/browser":
            self.assertEqual([v for k, v in event.headers if k == b"set-cookie"], [
                b"__Host-demo=sample; Path=/; Secure; HttpOnly; SameSite=Lax",
                b"old=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax"])
        if expected == b"429":
            self.assertIn(int(fields[b"retry-after"]), range(1, 61))

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        bridge = os.getenv("SQUEEZE_REQUIRED_BRIDGE")
        if bridge:
            # Confirm which module GI loaded in the child process on Linux.
            maps = Path(f"/proc/{cls.proc.pid}/maps").read_text()
            if str(Path(bridge).resolve()) not in maps or "libasan.so" not in maps:
                raise AssertionError("fixture did not load the instrumented bridge and ASan")


class MixedAdmission(ModernFixture):
    tight = True
    protocols = ("h2", "h3") if os.getenv("SQUEEZE_H3") else ("h2",)

    def test_upload_cancellation_http2(self):
        for reset in (True, False):
            with self.subTest(reset=reset):
                before = self.wait_for_buffers()
                with self.connect(True) as sock:
                    conn = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
                    conn.initiate_connection()
                    conn.send_headers(1, headers(b"POST", b"/echo", b"abcd"))
                    conn.send_data(1, b"ab")
                    sock.sendall(conn.data_to_send())
                    self.assertEqual(self.wait_for_buffers(readers=1, native=2), before)
                    if reset:
                        conn.reset_stream(1)
                        sock.sendall(conn.data_to_send())
                        self.assertEqual(self.wait_for_buffers(), before)
                self.assertEqual(self.wait_for_buffers(), before)
                with self.uploading():
                    self.assertEqual(self.wait_for_buffers(readers=1, incoming=1), before)
                self.assertEqual(self.wait_for_buffers(), before + 1)

    def test_shared_http2(self):
        with self.connect(True) as sock:
            conn = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
            conn.initiate_connection()
            with self.uploading():
                conn.send_headers(1, headers(b"POST", b"/echo", b"a"))
                sock.sendall(conn.data_to_send())
                while True:
                    data = sock.recv(65536)
                    self.assertTrue(data)
                    events = conn.receive_data(data)
                    if any(isinstance(e, h2.events.StreamReset) and e.stream_id == 1 for e in events):
                        break
                self.assertEqual(self.work_stats()["bodyReaders"]["active"], 1)
            conn.send_headers(3, headers(b"POST", b"/echo", b"a"))
            sock.sendall(conn.data_to_send())
            self.wait_for_work("bodyReaders", 1)
            conn.send_data(3, b"a", end_stream=True)
            sock.sendall(conn.data_to_send())
            received = bytearray()
            while True:
                data = sock.recv(65536)
                self.assertTrue(data)
                for event in conn.receive_data(data):
                    if isinstance(event, h2.events.DataReceived):
                        received.extend(event.data)
                    if isinstance(event, h2.events.StreamEnded):
                        self.assertEqual((event.stream_id, received), (3, b"a"))
                        self.wait_for_work("bodyReaders", 0)
                        return

    @unittest.skipUnless(os.getenv("SQUEEZE_H3"), "HTTP/3 build not selected")
    def test_shared_http3(self):
        asyncio.run(asyncio.wait_for(self.check_quic(), 5))

    async def check_quic(self):
        from aioquic.asyncio import connect, QuicConnectionProtocol
        from aioquic.h3.connection import H3Connection
        from aioquic.h3.events import DataReceived
        from aioquic.quic.configuration import QuicConfiguration
        from aioquic.quic.events import StreamReset

        class Client(QuicConnectionProtocol):
            def __init__(self, *args, **kwargs):
                super().__init__(*args, **kwargs)
                self.http = H3Connection(self._quic)
                self.events = asyncio.Queue()

            def quic_event_received(self, event):
                if isinstance(event, StreamReset):
                    self.events.put_nowait(event)
                for item in self.http.handle_event(event):
                    if isinstance(item, DataReceived) and item.data:
                        self.events.put_nowait(item)

        config = QuicConfiguration(is_client=True, alpn_protocols=["h3"], server_name="localhost")
        config.load_verify_locations(cafile=str(self.cert))
        async with connect("127.0.0.1", self.secure, configuration=config, create_protocol=Client) as client:
            with self.uploading():
                client.http.send_headers(0, headers(b"POST", b"/echo", b"a"), end_stream=False)
                client.transmit()
                reset = await client.events.get()
                self.assertEqual((reset.stream_id, reset.error_code), (0, 0x10B))
                self.assertEqual(self.work_stats()["bodyReaders"]["active"], 1)
                self.assertEqual(self.work_stats()["handshakes"]["active"], 0)
            client.http.send_headers(4, headers(b"POST", b"/echo", b"a"), end_stream=False)
            client.transmit()
            await asyncio.to_thread(self.wait_for_work, "bodyReaders", 1)
            client.http.send_data(4, b"a", end_stream=True)
            client.transmit()
            reply = await client.events.get()
            self.assertEqual((reply.stream_id, reply.data), (4, b"a"))
            self.wait_for_work("bodyReaders", 0)


class HTTP2Deadline(ModernFixture):
    protocols = ("h2",)
    short_io = True

    def test_connection_timeout_releases_upload(self):
        before = self.wait_for_buffers()
        with self.connect(True) as sock:
            conn = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
            conn.initiate_connection()
            conn.send_headers(1, headers(b"POST", b"/echo", b"ab"))
            conn.send_data(1, b"a")
            sock.sendall(conn.data_to_send())
            self.assertEqual(self.wait_for_buffers(readers=1, native=1), before)
            # Drain the initial settings while waiting for the server deadline.
            while sock.recv(65536):
                pass
        self.assertEqual(self.wait_for_buffers(), before)
        with self.connect(True) as fresh:
            self.assertEqual(fresh.selected_alpn_protocol(), "h2")


class HTTP2(ModernFixture):
    protocols = ("h2",)

    def test_upload_deadline(self):
        with self.connect(True) as sock:
            conn = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
            conn.initiate_connection()
            conn.send_headers(1, headers(b"POST", b"/echo", b"ab"))
            conn.send_data(1, b"a")
            sock.sendall(conn.data_to_send())
            reset = False
            while True:
                data = sock.recv(65536)
                self.assertTrue(data)
                for event in conn.receive_data(data):
                    if isinstance(event, h2.events.StreamReset):
                        self.assertEqual((event.stream_id, event.error_code), (1, 8))
                        reset = True
                        conn.send_headers(3, headers(b"GET", b"/", b""), end_stream=True)
                    if isinstance(event, h2.events.StreamEnded):
                        self.assertTrue(reset)
                        self.assertEqual(event.stream_id, 3)
                        return
                sock.sendall(conn.data_to_send())

    def test_incomplete_download(self):
        with self.connect(True) as sock:
            conn = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
            conn.initiate_connection()
            for stream_id, path in [(1, b"/short-download"), (3, b"/")]:
                conn.send_headers(stream_id, headers(b"GET", path, b""), end_stream=True)
            sock.sendall(conn.data_to_send())
            done, reset = [], []
            while not (done and reset):
                data = sock.recv(65536)
                self.assertTrue(data)
                for event in conn.receive_data(data):
                    if isinstance(event, h2.events.StreamReset):
                        reset.append((event.stream_id, event.error_code))
                    if isinstance(event, h2.events.StreamEnded):
                        done.append(event.stream_id)
            self.assertEqual(done, [3])
            self.assertEqual(reset, [(1, 8)])
            self.wait_for_buffers()

    def test_download_backpressure(self):
        # The client grants no DATA credit. Only one 8 KiB chunk may be queued.
        with self.connect(True) as sock:
            conn = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
            conn.initiate_connection()
            conn.update_settings({h2.settings.SettingCodes.INITIAL_WINDOW_SIZE: 0})
            sock.sendall(conn.data_to_send())
            for stream_id in range(1, 10, 2):
                path, size = (b"/download", 8192) if stream_id % 4 == 1 else (b"/live", 24576)
                conn.send_headers(stream_id, headers(b"GET", path, b""), end_stream=True)
                sock.sendall(conn.data_to_send())
                while True:
                    data = sock.recv(65536)
                    self.assertTrue(data)
                    events = conn.receive_data(data)
                    if any(isinstance(e, h2.events.ResponseReceived) for e in events):
                        break
                self.wait_for_buffers(native=size, outgoing=size)
                self.assertEqual(self.work_stats()["producers"]["active"], 1)
                conn.reset_stream(stream_id)
                sock.sendall(conn.data_to_send())
                self.wait_for_buffers()
                self.assertEqual(self.work_stats()["producers"]["active"], 0)

    def test_stream_cancellation(self):
        with self.connect(True) as sock:
            conn = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
            conn.initiate_connection()
            conn.send_headers(1, headers(b"GET", b"/hold", b""), end_stream=True)
            sock.sendall(conn.data_to_send())
            self.assertEqual(read_status(self.proc, 2), b"entered")
            conn.reset_stream(1)
            conn.send_headers(3, headers(b"GET", b"/", b""), end_stream=True)
            sock.sendall(conn.data_to_send())
            # The handler deadline is five seconds. Cancellation should be
            # observed while the connection is still open, well before then.
            self.assertEqual(read_status(self.proc, 2), b"released")
            body = bytearray()
            while True:
                data = sock.recv(65536)
                self.assertTrue(data)
                for event in conn.receive_data(data):
                    if isinstance(event, h2.events.DataReceived):
                        self.assertEqual(event.stream_id, 3)
                        body.extend(event.data)
                    if isinstance(event, h2.events.StreamEnded):
                        self.assertEqual((event.stream_id, body), (3, b"ok"))
                        return

    def test_multiplex(self):
        self.prime_route()
        with self.connect(True) as sock:
            self.assertEqual(sock.selected_alpn_protocol(), "h2")
            conn = h2.connection.H2Connection(h2.config.H2Configuration(client_side=True))
            conn.initiate_connection()
            for cases in batches():
                paths = {}
                expected = {}
                received = {}
                status = {}
                order = []
                for method, path, body, code, answer in cases:
                    stream = conn.get_next_available_stream_id()
                    if path == b"/wait":
                        delayed = stream
                    elif path == b"/":
                        fast = stream
                    paths[stream] = path
                    expected[stream] = answer
                    status[stream] = code
                    received[stream] = bytearray()
                    if method == b"HEAD":
                        stream_head = stream
                    conn.send_headers(stream, headers(method, path, body), end_stream=not body)
                    for offset in range(0, len(body), 16000):
                        conn.send_data(stream, body[offset:offset+16000], end_stream=offset+16000 >= len(body))
                sock.sendall(conn.data_to_send())
                while len(order) < len(expected):
                    data = sock.recv(65536)
                    self.assertTrue(data, "unexpected end of HTTP/2 connection")
                    for ev in conn.receive_data(data):
                        if isinstance(ev, h2.events.ResponseReceived):
                            self.check_headers(ev, status[ev.stream_id], paths[ev.stream_id])
                            if ev.stream_id == stream_head:
                                self.assertNotIn(b"content-length", dict(ev.headers))
                                self.assertNotIn(b"transfer-encoding", dict(ev.headers))
                        elif isinstance(ev, h2.events.DataReceived):
                            received[ev.stream_id].extend(ev.data)
                            conn.acknowledge_received_data(ev.flow_controlled_length, ev.stream_id)
                        elif isinstance(ev, h2.events.StreamEnded):
                            order.append(ev.stream_id)
                            if ev.stream_id == fast:
                                self.release_waiter()
                        elif isinstance(ev, (h2.events.ConnectionTerminated, h2.events.StreamReset)):
                            self.fail(str(ev))
                    sock.sendall(conn.data_to_send())
                self.assertEqual(set(order), set(expected))
                self.assertEqual(received, expected)
                self.assertLess(order.index(fast), order.index(delayed))

    def test_fallback(self):
        self.tls.set_alpn_protocols(["http/1.1"])
        try:
            self.assertEqual(self.request(GET, True)[2], b"ok")
            self.assertEqual(self.request(GET.replace(b"localhost", b"other.test"), True)[0], 421)
        finally:
            self.tls.set_alpn_protocols(["h2", "http/1.1"])


@unittest.skipUnless(os.getenv("SQUEEZE_H3"), "HTTP/3 build not selected")
class HTTP3(ModernFixture):
    protocols = ("h2", "h3")

    def test_alt_svc(self):
        self.tls.set_alpn_protocols(["http/1.1"])
        try:
            _, headers, _ = self.request(GET, True)
            self.assertEqual(headers["alt-svc"], f'h3=":{self.secure}"; ma=300')
        finally:
            self.tls.set_alpn_protocols(["h2", "http/1.1"])

    def test_key_agreement(self):
        # The pinned aioquic client has no public group selector. Constrain
        # only its offered groups and observe the ServerHello group identifier.
        from aioquic import tls
        from aioquic.asyncio import connect
        from aioquic.quic.configuration import QuicConfiguration
        from unittest.mock import patch

        hybrid, classic = tls.Group.X25519MLKEM768, tls.Group.X25519
        send_hello = tls.Context._client_send_hello
        parse_hello = tls.pull_server_hello
        config = QuicConfiguration(is_client=True, alpn_protocols=["h3"], server_name="localhost")
        config.load_verify_locations(cafile=str(self.cert))

        async def negotiate():
            async with connect("127.0.0.1", self.secure, configuration=config) as client:
                self.assertEqual(client._quic.tls.alpn_negotiated, "h3")

        for offered in ([hybrid], [classic], [hybrid, classic]):
            seen = []

            def offer(context, output):
                context._supported_groups = list(offered)
                return send_hello(context, output)

            def observe(buf):
                hello = parse_hello(buf)
                seen.append(hello.key_share[0])
                return hello

            with self.subTest(groups=offered), patch.object(tls.Context, "_client_send_hello", offer), \
                 patch.object(tls, "pull_server_hello", observe):
                asyncio.run(asyncio.wait_for(negotiate(), 5))
                self.assertEqual(seen, [offered[0]])

    def test_quic(self):
        self.prime_route()
        counters = GET.replace(b"/ ", b"/counters ")
        before = json.loads(self.request(counters)[2])
        asyncio.run(asyncio.wait_for(self.transfer(), 15))
        after = json.loads(self.request(counters)[2])
        self.assertEqual(after["handshakesAccepted"], before["handshakesAccepted"] + 1)
        self.assertEqual(after["requestsRejected"], before["requestsRejected"] + 1)

    async def transfer(self):
        from aioquic.asyncio import connect, QuicConnectionProtocol
        from aioquic.h3.connection import H3Connection
        from aioquic.h3.events import HeadersReceived, DataReceived
        from aioquic.quic.configuration import QuicConfiguration
        from aioquic.quic.events import StreamReset

        class Client(QuicConnectionProtocol):
            def __init__(self, *args, **kwargs):
                super().__init__(*args, **kwargs)
                self.http = H3Connection(self._quic)
                self.events = asyncio.Queue()
                self.resets = asyncio.Queue()

            def quic_event_received(self, event):
                if isinstance(event, StreamReset):
                    self.resets.put_nowait(event)
                for item in self.http.handle_event(event):
                    if isinstance(item, (HeadersReceived, DataReceived)):
                        self.events.put_nowait(item)

        config = QuicConfiguration(is_client=True, alpn_protocols=["h3"], server_name="localhost")
        config.load_verify_locations(cafile=str(self.cert))
        async with connect("127.0.0.1", self.secure, configuration=config, create_protocol=Client) as client:
            stream = client._quic.get_next_available_stream_id()
            client.http.send_headers(stream, headers(b"POST", b"/echo", b"ab"), end_stream=False)
            client.http.send_data(stream, b"a", end_stream=False)
            client.transmit()
            before = await asyncio.to_thread(self.wait_for_buffers, readers=1, native=1)
            reset = await asyncio.wait_for(client.resets.get(), 4)
            self.assertEqual(await asyncio.to_thread(self.wait_for_buffers), before)
            self.assertEqual((reset.stream_id, reset.error_code), (stream, 0x10C))
            for cases in batches():
                paths = {}
                expected, received, order, status = {}, {}, [], {}
                for method, path, body, code, answer in cases:
                    stream = client._quic.get_next_available_stream_id()
                    if path == b"/wait":
                        delayed = stream
                    elif path == b"/":
                        fast = stream
                    paths[stream] = path
                    expected[stream] = answer
                    status[stream] = code
                    received[stream] = bytearray()
                    if method == b"HEAD":
                        stream_head = stream
                    client.http.send_headers(stream, headers(method, path, body), end_stream=not body)
                    if body:
                        client.http.send_data(stream, body, end_stream=True)
                client.transmit()
                while len(order) < len(expected):
                    ev = await client.events.get()
                    if isinstance(ev, HeadersReceived):
                        self.check_headers(ev, status[ev.stream_id], paths[ev.stream_id])
                        if ev.stream_id == stream_head:
                            self.assertNotIn(b"content-length", dict(ev.headers))
                            self.assertNotIn(b"transfer-encoding", dict(ev.headers))
                    elif isinstance(ev, DataReceived):
                        received[ev.stream_id].extend(ev.data)
                    if ev.stream_ended:
                        order.append(ev.stream_id)
                        if ev.stream_id == fast:
                            await asyncio.to_thread(self.release_waiter)
                self.assertEqual(set(order), set(expected))
                self.assertEqual(expected, received)
                self.assertLess(order.index(fast), order.index(delayed))
            stream = client._quic.get_next_available_stream_id()
            client.http.send_headers(stream, headers(b"GET", b"/short-download", b""), end_stream=True)
            client.transmit()
            reset = await asyncio.wait_for(client.resets.get(), 3)
            self.assertEqual((reset.stream_id, reset.error_code), (stream, 0x10C))
            await asyncio.to_thread(self.wait_for_buffers)


if __name__ == "__main__":
    unittest.main(verbosity=2)
