# WordPress local test-site setup (skill)

Two local WordPress sites — a main (branch) site and an original
(`master` comparison) site — served on the PHP built-in server with a
SQLite database, published publicly through a Cloudflare Tunnel, plus a
deterministic poller that syncs a plugin branch to the local sites and
to remote hosting test sites. No GitHub Actions, no deploy-on-push: the
poller runs on a schedule on this machine and syncs only when a branch
head changes.

This repo is a *skill*: an agent reads `SKILL.md` first and follows it
step by step. All scripts are generic and contain no secrets, no real
hostnames, and no plugin code. Fill in the placeholders in
`templates/` with your own values.

## Quick start

1. Read `SKILL.md`.
2. Install WordPress 7.1+ (PHP 8.3, SQLite) into `site/` and copy it
   to `site-original/` — see SKILL.md §1. WordPress core, plugin code,
   and databases are **not** in this repo; bring your own.
3. Copy `scripts/router.php` and `cloudflare-shim/` into the test-site
   root, and the `mu-plugins/` files into both sites'
   `wp-content/mu-plugins/`.
4. Run `scripts/restore-test-sites.sh` (see SKILL.md §2–3).
5. Copy `templates/config.env.example` to your poller state directory
   as `config.env`, fill it in, and run `poller/sync-poller.sh` on a
   schedule (for example every 120 seconds).

## What is in this repo

| Path | What it is |
|---|---|
| `SKILL.md` | The skill: step-by-step instructions for an agent. |
| `scripts/restore-test-sites.sh` | One-command restore: PHP, Cloudflare Tunnel, DNS/TCP shim, PHP server, health checks. |
| `scripts/router.php` | PHP built-in server router: `/` → `site/`, `/original/` → `site-original/`. |
| `cloudflare-shim/` | DNS + TCP forwarders so `cloudflared` works behind an egress proxy, plus the shim `resolv.conf`. |
| `mu-plugins/` | Mail capture (no real mail sent), asset cache-busting by filemtime, egress-proxy external-host fix. |
| `poller/sync-poller.sh` | Branch poller: polls `git ls-remote`, syncs on SHA change only. |
| `poller/sync-poller-private-repo.sh` | Same, for a private repo the poller cannot poll: watches a local JSON sync record and syncs only recorded pushed paths. |
| `templates/` | `config.env.example`, `config-private-repo.env.example`, `ssh-config.example` — placeholders only. |
| `references/` | Cloudflare Tunnel, remote hosting, the 198.18 egress-proxy discovery, troubleshooting. |

## What is NOT included

- WordPress core, any plugin code, themes, databases, or uploads.
- The `cloudflared` binary (downloaded by the restore script), `wp`
  CLI, logs, PID files, or tunnel tokens.
- Any secret: tunnel tokens, passwords, SSH keys, license keys, or
  proxy credentials. Token sources are documented in
  `references/cloudflare-tunnel.md`; never commit a token.

## Security notes

- `mu-plugins/allow-egress-external-hosts.php` weakens WordPress's
  SSRF check for the 198.18.0.0/15 range. It is local-test-only: do
  not copy it to a remote host or production. See
  `references/egress-proxy-198-18.md`.
- The poller normalizes remote plugin permissions to directories
  `755` / files `644` after every remote sync (see
  `references/remote-hosting.md`).
- The remote sites are test sites only. Keep them behind whatever
  access control your host provides, and do not put production data
  on them.
