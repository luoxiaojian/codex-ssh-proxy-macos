#!/usr/bin/env python3

"""Small loopback-only forward proxy for direct HTTP and HTTPS egress."""

import argparse
import ipaddress
import select
import socket
import socketserver
import sys
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit


CONNECT_TIMEOUT = 10
BUFFER_SIZE = 64 * 1024
ALLOWED_CONNECT_PORTS = {443}
ALLOWED_HTTP_PORTS = {80}


def load_settings(path):
    values = {
        "PROXY_MODE": "http-forward",
        "LOCAL_PROXY_HOST": "::1",
        "LOCAL_PROXY_PORT": "7890",
    }

    with Path(path).open("r", encoding="utf-8") as settings_file:
        for raw_line in settings_file:
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue
            key, separator, value = line.partition("=")
            if not separator:
                raise ValueError("invalid settings line")
            if key in values:
                values[key] = value

    return values


def parse_authority(authority):
    try:
        parsed = urlsplit("//" + authority)
        port = parsed.port
    except ValueError as error:
        raise ValueError("invalid CONNECT authority") from error

    if (
        not parsed.hostname
        or port is None
        or parsed.username is not None
        or parsed.password is not None
        or parsed.path
        or parsed.query
        or parsed.fragment
    ):
        raise ValueError("invalid CONNECT authority")

    if port not in ALLOWED_CONNECT_PORTS:
        raise PermissionError("CONNECT port is not allowed")

    return parsed.hostname, port


def parse_http_target(target):
    try:
        parsed = urlsplit(target)
        port = parsed.port or 80
    except ValueError as error:
        raise ValueError("invalid HTTP proxy target") from error

    if (
        parsed.scheme.lower() != "http"
        or not parsed.hostname
        or parsed.username is not None
        or parsed.password is not None
        or parsed.fragment
        or port not in ALLOWED_HTTP_PORTS
    ):
        raise ValueError("invalid HTTP proxy target")

    origin_target = urlunsplit(("", "", parsed.path or "/", parsed.query, ""))
    return parsed.hostname, port, origin_target


def is_public_address(sockaddr):
    raw_address = sockaddr[0].split("%", 1)[0]
    address = ipaddress.ip_address(raw_address)
    return (
        address.is_global
        and not address.is_multicast
        and not address.is_reserved
        and not address.is_unspecified
    )


def connect_public(host, port):
    addresses = socket.getaddrinfo(
        host,
        port,
        family=socket.AF_UNSPEC,
        type=socket.SOCK_STREAM,
    )
    last_error = None
    seen = set()

    for family, socktype, protocol, _canonical_name, sockaddr in addresses:
        address_key = (family, sockaddr)
        if address_key in seen:
            continue
        seen.add(address_key)

        if not is_public_address(sockaddr):
            continue

        upstream = socket.socket(family, socktype, protocol)
        upstream.settimeout(CONNECT_TIMEOUT)
        try:
            upstream.connect(sockaddr)
            upstream.settimeout(None)
            return upstream
        except OSError as error:
            last_error = error
            upstream.close()

    if last_error is not None:
        raise last_error
    raise PermissionError("target did not resolve to a public address")


def relay(client, upstream):
    sockets = [client, upstream]
    while sockets:
        readable, _writable, exceptional = select.select(sockets, [], sockets)
        if exceptional:
            return
        for source in readable:
            data = source.recv(BUFFER_SIZE)
            if not data:
                return
            destination = upstream if source is client else client
            destination.sendall(data)


class DirectProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    rbufsize = 0

    def do_CONNECT(self):
        try:
            host, port = parse_authority(self.path)
            upstream = connect_public(host, port)
        except ValueError:
            self.send_error(400, "Bad CONNECT authority")
            return
        except PermissionError:
            self.send_error(403, "CONNECT target is not allowed")
            return
        except OSError:
            self.send_error(502, "Upstream connection failed")
            return

        try:
            self.connection.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            relay(self.connection, upstream)
        except (BrokenPipeError, ConnectionError, OSError):
            pass
        finally:
            upstream.close()
            self.close_connection = True

    def forward_http(self):
        try:
            host, port, origin_target = parse_http_target(self.path)
            upstream = connect_public(host, port)
        except ValueError:
            self.send_error(400, "Bad HTTP proxy target")
            return
        except PermissionError:
            self.send_error(403, "HTTP target is not allowed")
            return
        except OSError:
            self.send_error(502, "Upstream connection failed")
            return

        try:
            request_line = "{} {} {}\r\n".format(
                self.command,
                origin_target,
                self.request_version,
            ).encode("ascii")
            upstream.sendall(request_line)
            for name, value in self.headers.raw_items():
                if name.lower() in {
                    "connection",
                    "proxy-authorization",
                    "proxy-connection",
                }:
                    continue
                upstream.sendall("{}: {}\r\n".format(name, value).encode("latin-1"))
            upstream.sendall(b"Connection: close\r\n\r\n")
            relay(self.connection, upstream)
        except (BrokenPipeError, ConnectionError, OSError, UnicodeError):
            pass
        finally:
            upstream.close()
            self.close_connection = True

    do_DELETE = forward_http
    do_GET = forward_http
    do_HEAD = forward_http
    do_OPTIONS = forward_http
    do_PATCH = forward_http
    do_POST = forward_http
    do_PUT = forward_http

    def log_message(self, _format, *_args):
        return


class ThreadingProxyServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
    request_queue_size = 128


def validate_listener(host, port_text):
    if host not in {"127.0.0.1", "::1"}:
        raise ValueError("managed proxy host must be 127.0.0.1 or ::1")

    try:
        port = int(port_text, 10)
    except ValueError as error:
        raise ValueError("managed proxy port must be an integer") from error

    if not 1 <= port <= 65535:
        raise ValueError("managed proxy port must be between 1 and 65535")

    return port


def run_self_test():
    assert parse_authority("api.openai.com:443") == ("api.openai.com", 443)
    assert parse_authority("[2606:4700::1]:443") == ("2606:4700::1", 443)
    assert parse_http_target("http://example.com/a?b=1") == (
        "example.com",
        80,
        "/a?b=1",
    )

    for invalid in ("api.openai.com", "user@example.com:443", "example.com:80"):
        try:
            parse_authority(invalid)
        except (PermissionError, ValueError):
            continue
        raise AssertionError("invalid authority was accepted")

    for invalid in ("https://example.com/", "http://127.0.0.1:8080/"):
        try:
            parse_http_target(invalid)
        except ValueError:
            continue
        raise AssertionError("invalid HTTP target was accepted")

    assert not is_public_address(("127.0.0.1", 443))
    assert not is_public_address(("10.0.0.1", 443))
    assert not is_public_address(("224.0.0.1", 443))
    assert is_public_address(("1.1.1.1", 443))

    original_getaddrinfo = socket.getaddrinfo
    socket.getaddrinfo = lambda *_args, **_kwargs: [
        (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", 443))
    ]
    try:
        try:
            connect_public("private.invalid", 443)
        except PermissionError:
            pass
        else:
            raise AssertionError("private target was accepted")
    finally:
        socket.getaddrinfo = original_getaddrinfo


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--settings", help="path to settings.conf")
    parser.add_argument("--check", action="store_true", help="validate and exit")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()

    if args.self_test:
        run_self_test()
        return 0

    if not args.settings:
        parser.error("--settings is required unless --self-test is used")

    try:
        settings = load_settings(args.settings)
        if settings["PROXY_MODE"] != "direct-http":
            return 0
        port = validate_listener(
            settings["LOCAL_PROXY_HOST"],
            settings["LOCAL_PROXY_PORT"],
        )
    except (OSError, ValueError) as error:
        print("direct-http-proxy: {}".format(error), file=sys.stderr)
        return 2

    if args.check:
        return 0

    server_class = ThreadingProxyServer
    if settings["LOCAL_PROXY_HOST"] == "::1":
        server_class = type(
            "IPv6ThreadingProxyServer",
            (ThreadingProxyServer,),
            {"address_family": socket.AF_INET6},
        )

    try:
        with server_class(
            (settings["LOCAL_PROXY_HOST"], port),
            DirectProxyHandler,
        ) as server:
            print(
                "direct HTTP proxy listening on {}:{}".format(
                    settings["LOCAL_PROXY_HOST"],
                    port,
                ),
                flush=True,
            )
            server.serve_forever(poll_interval=0.5)
    except OSError as error:
        print("direct-http-proxy: {}".format(error), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 0

    return 0


if __name__ == "__main__":
    sys.exit(main())
