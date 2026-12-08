# Cloudflare Tunnel + DNS/TCP shim

## What it does

The public hostname (for example `https://<your-domain.example>`)
is a Cloudflare Tunnel pointing at the local PHP server on
`http://127.0.0.1:8080`. The tunnel is run by `cloudflared`
(`bin/cloudflared`, downloaded by the restore script if missing).
The hostname is stable as long as the tunnel configuration is;
the processes behind it are not.

## Create the tunnel (ask the user for the token)

Do this in the Cloudflare dashboard — there is no supported way to
create a tunnel from the command line without an API token, so do
not improvise one. Ask the user to do the dashboard steps, or to
hand you the token through a secure channel:

1. In the Cloudflare dashboard, go to **Zero Trust → Networks →
   Tunnels → Create a tunnel**, choose **Cloudflared**, and give
   the tunnel a name (for example `<project>-test`).
2. On the install step, copy the **tunnel token** shown there.
   That token is the secret this skill needs — it is what the
   restore script reads from `TUNNEL_TOKEN` or a token file (below).
   Cloudflare shows it only at creation time, so the user must save
   it then.
3. Still in the tunnel's settings, add a **public hostname**: the
   hostname from SKILL.md §0 item 1, service type **HTTP**, URL
   `http://127.0.0.1:8080` (the local PHP server). Cloudflare
   creates the DNS record for the hostname automatically.
4. Save the tunnel. The restore script starts `cloudflared tunnel
   run` with the token; it does not create or edit the tunnel.

If the user has no domain on Cloudflare, or no tunnel yet, stop
here and ask: run local-only for now (the restore script reports
`status=partial` with `tunnel=missing_token`), or create the
domain/tunnel first. Do not invent a hostname.

## Token storage

The tunnel token is a secret. Never commit it, never paste it into
a repo, a log, or a chat transcript. Sources, in order:

1. `TUNNEL_TOKEN` environment variable.
2. `~/.config/<project>/cloudflare-tunnel-token` — `chmod 600`.
3. `~/.cloudflared/token` — `chmod 600`.

If no token is found, the restore script starts everything except
the tunnel and reports `status=partial` with `tunnel=missing_token`.

## Why there is a DNS/TCP shim

On this VM, `cloudflared` cannot reach Cloudflare's tunnel
endpoints directly: DNS for the tunnel's SRV/A records and the
outbound TCP connections both have to go through the VM's egress
proxy. The shim fixes that:

- `cloudflare-shim/dns_forwarder.py` listens on UDP `127.0.0.1:5353`
  and TCP `127.0.0.1:53`. It answers the tunnel's
  `_v2-origintunneld._tcp.argotunnel.com` SRV lookups and the
  `region1` / `region2.v2.argotunnel.com` A lookups locally
  (pointing them at `127.0.0.1` / `127.0.0.2`, port 7844), and
  forwards every other query to Cloudflare DNS-over-HTTPS
  (`https://cloudflare-dns.com/dns-query`), via the egress proxy
  when `https_proxy` / `HTTPS_PROXY` is set.
- `cloudflare-shim/tcp_forwarder.py` listens on `127.0.0.1:7844`
  and `127.0.0.2:7844` and CONNECTs each incoming TCP stream through
  the egress proxy to the matching `region*.v2.argotunnel.com:7844`.
- `cloudflare-shim/resolv.conf` is just `nameserver 127.0.0.1`
  (plus `options edns0 use-vc`). The restore script starts
  `cloudflared` with this file bind-mounted over `/etc/resolv.conf`
  inside `unshare -rm`, so only the tunnel process sees the shim DNS.

If you are not behind an egress proxy, you do not need the shim at
all: run `cloudflared tunnel run` normally and skip the
`unshare`/bind-mount.

## VM-restart caveat

A VM restart stops the PHP server, `cloudflared`, and both
forwarders, while the files and databases persist. The public
hostname will temporarily error until the processes are restarted.
Re-run `scripts/restore-test-sites.sh` — it is idempotent (PID files
guard against starting duplicates) and reports `status=ok` when
local main, local original, public main, and public `/original/`
all return 200.

## Health-check expectations

- Local main: `http://127.0.0.1:8080/` → 200.
- Local original: `http://127.0.0.1:8080/original/` → 200.
- Public main / public original: the same paths on the public
  hostname → 200. Cloudflare may briefly serve a challenge page;
  the restore script retries the public checks.
