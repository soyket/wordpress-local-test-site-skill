#!/usr/bin/env python3
import os
import socket
import struct
import sys
import threading
import urllib.request

UDP_LISTEN = ("127.0.0.1", int(os.environ.get("DNS_FORWARDER_PORT", "5353")))
TCP_LISTEN = ("127.0.0.1", 53)
DOH_URL = "https://cloudflare-dns.com/dns-query"

TYPE_A = 1
TYPE_AAAA = 28
TYPE_SRV = 33
CLASS_IN = 1


def parse_qname(data, offset):
    labels = []
    jumped = False
    next_offset = offset
    while True:
        length = data[offset]
        if length == 0:
            offset += 1
            if not jumped:
                next_offset = offset
            break
        if length & 0xC0 == 0xC0:
            pointer = struct.unpack(">H", data[offset:offset + 2])[0] & 0x3FFF
            if not jumped:
                next_offset = offset + 2
            offset = pointer
            jumped = True
            continue
        offset += 1
        labels.append(data[offset:offset + length].decode("ascii", "ignore"))
        offset += length
    return ".".join(labels).lower(), next_offset


def encode_name(name):
    out = b""
    for label in name.rstrip(".").split("."):
        encoded = label.encode("ascii")
        out += bytes([len(encoded)]) + encoded
    return out + b"\x00"


def build_response(query, answers, rcode=0):
    txid = query[0:2]
    flags = struct.unpack(">H", query[2:4])[0]
    rd = flags & 0x0100
    response_flags = 0x8000 | rd | 0x0080 | rcode
    _, qend = parse_qname(query, 12)
    question = query[12:qend + 4]
    header = txid + struct.pack(">HHHHH", response_flags, 1, len(answers), 0, 0)
    body = b""
    for rtype, rdata in answers:
        body += b"\xc0\x0c" + struct.pack(">HHIH", rtype, CLASS_IN, 60, len(rdata)) + rdata
    return header + question + body


def srv_rdata(priority, weight, port, target):
    return struct.pack(">HHH", priority, weight, port) + encode_name(target)


def override_answers(qname, qtype):
    if qname == "_v2-origintunneld._tcp.argotunnel.com" and qtype == TYPE_SRV:
        return [
            (TYPE_SRV, srv_rdata(1, 1, 7844, "region1.v2.argotunnel.com")),
            (TYPE_SRV, srv_rdata(2, 1, 7844, "region2.v2.argotunnel.com")),
        ]
    if qname == "region1.v2.argotunnel.com" and qtype == TYPE_A:
        return [(TYPE_A, socket.inet_aton("127.0.0.1"))]
    if qname == "region2.v2.argotunnel.com" and qtype == TYPE_A:
        return [(TYPE_A, socket.inet_aton("127.0.0.2"))]
    if qname in ("region1.v2.argotunnel.com", "region2.v2.argotunnel.com") and qtype == TYPE_AAAA:
        return []
    return None


def forward_doh(query):
    proxy = (
        os.environ.get("https_proxy")
        or os.environ.get("HTTPS_PROXY")
        or os.environ.get("http_proxy")
        or os.environ.get("HTTP_PROXY")
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({"https": proxy})) if proxy else urllib.request.build_opener()
    req = urllib.request.Request(
        DOH_URL,
        data=query,
        headers={"Content-Type": "application/dns-message", "Accept": "application/dns-message"},
        method="POST",
    )
    with opener.open(req, timeout=10) as response:
        return response.read()


def get_response(data):
    qname, qend = parse_qname(data, 12)
    qtype, _qclass = struct.unpack(">HH", data[qend:qend + 4])
    answers = override_answers(qname, qtype)
    if answers is not None:
        print(f"override {qname} type={qtype} answers={len(answers)}", flush=True)
        return build_response(data, answers)
    print(f"forward {qname} type={qtype}", flush=True)
    return forward_doh(data)


def handle_udp(data, addr, sock):
    try:
        sock.sendto(get_response(data), addr)
    except Exception as exc:
        print(f"udp dns error: {type(exc).__name__}: {exc}", file=sys.stderr, flush=True)


def recv_exact(conn, length):
    data = b""
    while len(data) < length:
        chunk = conn.recv(length - len(data))
        if not chunk:
            raise ConnectionError("closed")
        data += chunk
    return data


def handle_tcp(conn):
    try:
        while True:
            header = recv_exact(conn, 2)
            length = struct.unpack(">H", header)[0]
            query = recv_exact(conn, length)
            response = get_response(query)
            conn.sendall(struct.pack(">H", len(response)) + response)
    except Exception as exc:
        print(f"tcp dns closed/error: {type(exc).__name__}: {exc}", file=sys.stderr, flush=True)
    finally:
        try:
            conn.close()
        except Exception:
            pass


def serve_udp():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(UDP_LISTEN)
    print(f"dns udp forwarder listening on {UDP_LISTEN[0]}:{UDP_LISTEN[1]}", flush=True)
    while True:
        data, addr = sock.recvfrom(65535)
        threading.Thread(target=handle_udp, args=(data, addr, sock), daemon=True).start()


def serve_tcp():
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(TCP_LISTEN)
    server.listen(64)
    print(f"dns tcp forwarder listening on {TCP_LISTEN[0]}:{TCP_LISTEN[1]}", flush=True)
    while True:
        conn, _ = server.accept()
        threading.Thread(target=handle_tcp, args=(conn,), daemon=True).start()


def main():
    threading.Thread(target=serve_udp, daemon=True).start()
    serve_tcp()


if __name__ == "__main__":
    main()
