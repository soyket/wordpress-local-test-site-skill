#!/usr/bin/env python3
import base64
import os
import select
import socket
import sys
import threading
from urllib.parse import unquote, urlparse

LISTENERS = [
    ("127.0.0.1", 7844, "region1.v2.argotunnel.com", 7844),
    ("127.0.0.2", 7844, "region2.v2.argotunnel.com", 7844),
]


def proxy_connect(target_host, target_port):
    proxy_url = (
        os.environ.get("https_proxy")
        or os.environ.get("HTTPS_PROXY")
        or os.environ.get("http_proxy")
        or os.environ.get("HTTP_PROXY")
    )
    if not proxy_url:
        raise RuntimeError("no proxy env set")
    parsed = urlparse(proxy_url)
    sock = socket.create_connection((parsed.hostname, parsed.port or 3128), timeout=30)
    request = (
        f"CONNECT {target_host}:{target_port} HTTP/1.1\r\n"
        f"Host: {target_host}:{target_port}\r\n"
        "Proxy-Connection: keep-alive\r\n"
    )
    if parsed.username:
        creds = f"{unquote(parsed.username)}:{unquote(parsed.password or '')}".encode()
        request += "Proxy-Authorization: Basic " + base64.b64encode(creds).decode() + "\r\n"
    request += "\r\n"
    sock.sendall(request.encode())
    buf = b""
    while b"\r\n\r\n" not in buf:
        chunk = sock.recv(4096)
        if not chunk:
            raise RuntimeError("proxy closed during CONNECT")
        buf += chunk
    header, _, rest = buf.partition(b"\r\n\r\n")
    status = header.split(b"\r\n", 1)[0].decode(errors="replace")
    if " 200 " not in status and not status.endswith(" 200"):
        raise RuntimeError(f"CONNECT failed: {status}")
    return sock, rest


def pipe(left, right):
    sockets = [left, right]
    while True:
        readable, _, _ = select.select(sockets, [], [], 120)
        if not readable:
            return
        for sock in readable:
            data = sock.recv(65536)
            if not data:
                return
            other = right if sock is left else left
            other.sendall(data)


def handle_client(client, target_host, target_port):
    try:
        upstream, rest = proxy_connect(target_host, target_port)
        print(f"connected {target_host}:{target_port}", flush=True)
        if rest:
            client.sendall(rest)
        pipe(client, upstream)
    except Exception as exc:
        print(f"tcp forward error {target_host}:{target_port}: {type(exc).__name__}: {exc}", file=sys.stderr, flush=True)
    finally:
        try:
            client.close()
        except Exception:
            pass


def serve(listen_host, listen_port, target_host, target_port):
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((listen_host, listen_port))
    server.listen(64)
    print(f"tcp forwarder {listen_host}:{listen_port} -> {target_host}:{target_port}", flush=True)
    while True:
        client, _ = server.accept()
        threading.Thread(target=handle_client, args=(client, target_host, target_port), daemon=True).start()


def main():
    threads = []
    for listener in LISTENERS:
        thread = threading.Thread(target=serve, args=listener, daemon=True)
        thread.start()
        threads.append(thread)
    for thread in threads:
        thread.join()


if __name__ == "__main__":
    main()
