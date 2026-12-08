---
name: wordpress-local-test-site
description: Set up and maintain two local WordPress test sites (main + original/comparison) on the PHP built-in server with SQLite, publish them via Cloudflare Tunnel, and keep a plugin branch synced to them and to remote hosting test sites with a deterministic poller. Use when the user asks to create, restore, or maintain local WordPress test sites, to expose them publicly, or to sync a plugin branch to test sites.
---

# WordPress local test sites

Two sites, one PHP server, one public hostname:

- **Main site** — `site/`, served at `/`. This is the branch / work site.
- **Original site** — `site-original/`, served at `/original/`. This is
  the `master` comparison site. Its router loads WordPress at top
  level (see `scripts/router.php`); do not load WordPress inside a
  function for this site.

Both share one PHP built-in server on `127.0.0.1:8080` and one public
hostname via Cloudflare Tunnel (see `references/cloudflare-tunnel.md`).
Databases are SQLite, stored under each site's
`wp-content/database/`, so they persist with the files.

Read `references/` only for the step you are on. Do not copy
WordPress core, plugin code, or databases from anywhere else in this
repo — they are not here.

## 0. Before you start — ask the user for these

Do not guess any of these. If a value is missing, ask for it when
you reach the step that needs it, then continue — do not stop the
whole setup for one missing answer.

1. **Public hostname** — the domain the test sites will be reached
   at (for example `test.example.com`). Needed for the Cloudflare
   Tunnel (§3). If the user has none, ask whether to use a
   temporary tunnel URL instead, or to run local-only for now.
2. **Plugin under test** — repo URL, slug, main plugin file, and
   working branch name. Needed for §1 step 5 and §6.
3. **Other plugins/themes to install** — names/versions (for
   example Elementor, a forms plugin), or "none".
4. **WordPress admin credentials** — admin username, password, and
   email for the local sites. Never store them in this repo.
5. **WordPress version** — default is the latest stable (7.1+).
   Ask only if the user needs a specific version.
6. **Remote hosting** — for each remote test site: SSH alias,
   remote WordPress path, and which one is staging (branch) vs
   main (`master`). Skip this whole part if there is no remote host.
7. **Cloudflare Tunnel token** — ask the user to create the tunnel
   (§3) and give you the token through a secure channel, never in
   a file in this repo. Local-only setup works without it.
8. **Poller schedule** — default every 120 s via cron (§6). Ask
   only if the user wants a different interval or no poller.

## Layout

```
<test-site-root>/                 # TEST_ROOT; the skill repo's files go here
  site/                           # main site (working branch), served at /
  site-original/                  # original site (master), served at /original/
  scripts/
    restore-test-sites.sh         # one-command restore (§2)
    router.php                    # PHP server router
  cloudflare-shim/                # DNS + TCP forwarders, resolv.conf (§3)
  bin/                            # cloudflared + wp CLI, created/downloaded, not in repo
  logs/                           # PHP/tunnel logs, mail capture, created, not in repo
  mu-plugins/                     # source copies only — install into both sites (§1 step 6)
  poller/                         # poller scripts; state lives OUTSIDE here (§6)
```

The skill repo itself is **not** the test-site root: copy
`scripts/`, `cloudflare-shim/`, and `mu-plugins/` from it into the
test-site root above. The poller state directory defaults to
`~/.local/state/wordpress-test-sync` (public repo) or
`~/.local/state/wordpress-test-sync-private` (private repo);
override with `POLLER_STATE_DIR`.

## Prerequisites

- Linux VM/container with `bash`, `curl`, `python3`, `git`, `rsync`,
  `ssh`, `flock`. `apt` is used to install PHP if it is missing.
- A Cloudflare Tunnel token (see `references/cloudflare-tunnel.md`).
  Never commit it; store it as `TUNNEL_TOKEN`, or in
  `~/.config/<project>/cloudflare-tunnel-token` (`chmod 600`), or in
  `~/.cloudflared/token`.
- SSH access to each remote test site (see `templates/ssh-config.example`
  and `references/remote-hosting.md`), with WP-CLI on the remote host.
- A local Git clone of the plugin repo, with an `origin` remote.

## 1. Create the two local sites

Full commands are in `references/wordpress-install.md` — follow
them, do not improvise the install.

1. Install WordPress (latest stable, 7.1+ recommended, PHP 8.3)
   into `site/` with WP-CLI: download the WordPress tarball from
   wordpress.org, download `wp-cli.phar`, create `wp-config.php`
   with `wp core config` (get fresh salts from
   `https://api.wordpress.org/secret-key/1.1/salt/`), then run
   `wp core install` with the admin username/password/email from
   §0 item 4 and the public hostname from §0 item 1 as the site URL.
2. Install the **SQLite Database Integration** plugin
   (wordpress.org plugin `sqlite-database-integration`, by the
   WordPress Performance Team) and activate it — this is what makes
   the database live in `site/wp-content/database/` as SQLite
   instead of MySQL, with the `wp-content/db.php` drop-in it
   generates. Without it, WordPress will look for MySQL and the
   install will fail.
3. In `wp-config.php`, enable `WP_DEBUG` with logging on and
   errors not shown on screen (`WP_DEBUG=true`,
   `WP_DEBUG_LOG=true`, `WP_DEBUG_DISPLAY=false`,
   `SCRIPT_DEBUG=true`), and make the site URL dynamic so the
   same install answers on both `http://127.0.0.1:8080` and the
   public hostname: set `WP_HOME`/`WP_SITEURL` from
   `$_SERVER['HTTP_HOST']` (and honour
   `HTTP_X_FORWARDED_PROTO=https` so the tunnel serves HTTPS).
   See `references/wordpress-install.md` for the exact block.
4. Copy `site/` to `site-original/`. That copy is the comparison site;
   it follows `master`, the main site follows the working branch.
5. Install the plugins/themes you need on both sites (from §0
   item 3, for example Elementor, a forms plugin, an email-log
   plugin). Keep the two sites' plugin sets in sync except for the
   plugin under test.
6. Copy the mu-plugins from `mu-plugins/` into
   `site/wp-content/mu-plugins/` **and**
   `site-original/wp-content/mu-plugins/`:
   - `mail-capture.php` — outgoing mail is written to
     `logs/mail-capture.jsonl`, never delivered.
   - `asset-cache-bust.php` — appends `?cb=<filemtime>` to enqueued
     CSS/JS, so a deploy is never masked by a stale cached asset.
   - `allow-egress-external-hosts.php` — only if plugin installs fail
     with "A valid URL was not provided" (see
     `references/egress-proxy-198-18.md`). Local-test-only.

## 2. Start them (restore script)

Run from the test-site root:

```bash
PUBLIC_HOSTNAME=<your-domain.example> PLUGIN_SLUG=<plugin-slug> \
  ./scripts/restore-test-sites.sh
```

`PUBLIC_HOSTNAME` and `PLUGIN_SLUG` are optional. The script:

1. Installs PHP + extensions (`php-cli php-sqlite3 php-gd
   php-mbstring php-xml php-curl php-zip php-intl php-bcmath`) if
   `php -m` does not show `pdo_sqlite`.
2. Downloads `cloudflared` into `bin/` if it is not already there.
3. (Re)writes the asset cache-bust mu-plugin into both sites.
4. Starts the DNS forwarder, TCP forwarder, and PHP server
   (`php -d upload_max_filesize=128M -d post_max_size=128M
   -d memory_limit=256M -S 127.0.0.1:8080 -t site scripts/router.php`)
   — each guarded by a PID file, so re-running is safe.
5. Starts the tunnel (see §3) and runs health checks:
   local main, local original, public main, public original.
6. Prints one status line: `status=ok`, `status=partial` (local
   sites up, public tunnel not ready), or `status=failed`, with the
   HTTP code of each check. Exit code `0` / `2` / `1` respectively.

The PHP server document root is `site/` and the router is
`scripts/router.php`: requests under `/original/` are served from
`site-original/`, everything else from `site/`.

## 3. Cloudflare Tunnel

See `references/cloudflare-tunnel.md` for the full picture. In short:

- `cloudflared tunnel run` is started with the tunnel token and a
  bind-mounted shim `resolv.conf` (pointing at the local DNS
  forwarder on `127.0.0.1`), inside `unshare -rm`, so the tunnel
  process sees the shim DNS.
- The DNS forwarder (`cloudflare-shim/dns_forwarder.py`) answers the
  tunnel's SRV/A lookups locally and forwards everything else to
  Cloudflare DNS-over-HTTPS. The TCP forwarder
  (`cloudflare-shim/tcp_forwarder.py`) CONNECTs the tunnel's TCP
  streams through the egress proxy.
- A VM restart stops the PHP server, `cloudflared`, and both
  forwarders, while files and databases persist. Re-run the restore
  script to bring everything back. Do not treat a temporary
  tunnel error after a restart as data loss.

## 4. Mu-plugins

Already covered in §1, step 6. The mail-capture log path is relative
to `ABSPATH` (`<test-root>/logs/mail-capture.jsonl`). Nothing in
`mu-plugins/` is plugin code and none of it belongs in a plugin repo.

## 5. Remote hosting test sites

See `references/remote-hosting.md`. In short: one remote site per
local site (staging = branch, main = `master`), SSH alias in
`~/.ssh/config`, WP-CLI available, PHP 8.3, WordPress 7.1, plugins
directory writable. After every remote rsync, normalize permissions
to directories `755` / files `644` — restrictive permissions cause
HTTP 403 for plugin CSS/JS on some hosts. The host cannot be created
via SSH; create sites in the hosting portal first.

## 6. Poller

The poller is deterministic and token-free: it runs on a schedule
(for example every 120 s), checks branch heads, and syncs only on a
SHA change. It stays silent on no-change/success and only alerts
after `FAILURE_THRESHOLD` (default 3) consecutive failures. Never
add a GitHub Actions deploy workflow for this — sync stays on this
machine.

### 6a. Public repo — `poller/sync-poller.sh`

1. Copy `templates/config.env.example` to your poller state
   directory as `config.env` and fill it in:
   `ACTIVE_BRANCH`, `REPO_DIR`, `LOCAL_PLUGIN_DIR`,
   `STAGING_SSH_ALIAS`, `STAGING_PLUGIN_DIR`,
   `ORIGINAL_LOCAL_PLUGIN_DIR`, `ORIGINAL_SSH_ALIAS`,
   `ORIGINAL_PLUGIN_DIR`, `SENTINEL_FILES` (space-separated files
   whose SHA256 must match after sync; defaults to
   `PLUGIN_MAIN_FILE`).
2. Run it on a schedule. The scripts are standalone (no hook
   runtime): the usual schedule is every 2 minutes via cron.
   State lives in `POLLER_STATE_DIR` (default
   `~/.local/state/wordpress-test-sync`); set that variable in
   the cron line if you use a custom state directory. Example
   (`crontab -e`, paths absolute):
   ```cron
   */2 * * * * /home/<user>/wordpress-test/poller/sync-poller.sh >> /home/<user>/.local/state/wordpress-test-sync/poller.log 2>&1
   ```
   The script takes a `flock`, so overlapping runs are safe, and
   it stays silent on no-change/success — only the log and
   `failure-count` change.
3. Behaviour: `git ls-remote origin` for `ACTIVE_BRANCH` and for
   `master`. If neither changed, exit 0. If the branch changed, it
   fetches it into a detached `git worktree`, rsyncs
   (`--delete`, excluding `.git` and `node_modules`) to the local
   plugin dir and to the staging host, normalizes remote permissions
   to `755`/`644`, and verifies sentinel SHA256 hashes on both.
   If `master` changed, it does the same to the original sites.
   State lives in `last-synced-sha`, `last-master-synced-sha`,
   `failure-count`, and `poller.log` in the state directory.
4. Branch switch: when the working branch is deleted/replaced,
   set `ACTIVE_BRANCH` in `config.env` to the new branch (never
   `master`), clear `last-synced-sha`, and set `failure-count` to
   `0`. The script and targets stay unchanged.

### 6b. Private repo the poller cannot poll — `poller/sync-poller-private-repo.sh`

Same as 6a, except it cannot call `git ls-remote` for a private repo
it has no credentials for. Instead it watches a local JSON sync
record — an array of entries
`{owner, repo, branch, source_dir, commit_sha, paths}` — that the
pushing agent appends after every confirmed push. When the recorded
head for `ACTIVE_BRANCH` changes, it rsyncs **only the recorded
pushed paths** (`--files-from`) from `SOURCE_DIR` to the local plugin
dir and to staging, so unpushed edits never reach the test sites.
`master` is synced from `MASTER_SOURCE_DIR` at `MASTER_SHA` to the
original sites. Copy `templates/config-private-repo.env.example` to
`config.env`; it adds `SYNC_RECORD`, `SOURCE_DIR`,
`MASTER_SOURCE_DIR`, `MASTER_SHA`, `SYNC_OWNER`, `SYNC_REPO`.
Schedule it the same way as 6a, with
`poller/sync-poller-private-repo.sh` and state directory
`~/.local/state/wordpress-test-sync-private`.

The sync record is the pushing agent's job, not the poller's:
after **every confirmed push** to `ACTIVE_BRANCH`, the agent that
pushed appends one entry to the JSON array at `SYNC_RECORD`
(default `<source-dir>.muse-github-snapshot-sync.json`, next to
the repo — never inside it, never committed):
`{"owner": "<owner>", "repo": "<repo>", "branch":
"<branch>", "source_dir": "<absolute path of SOURCE_DIR>",
"commit_sha": "<full confirmed commit SHA>",
"paths": ["<relative path>", ...]}` — `paths` are exactly the
files in that push, in repo-relative form. The poller reads the
newest entry matching owner/repo/branch/`source_dir` as the head,
and the entries since `last-synced-sha` as the paths to sync.
Never write a record entry for a push that has not been confirmed,
and never use the observed branch head as the recorded head — a
record entry is only proof of a push the agent itself confirmed.

File deletions: a recorded path that is missing from `SOURCE_DIR`
is **not** automatically a deletion. The poller checks git —
`git diff --diff-filter=D last_sha..head_sha` (or `git log
--diff-filter=D` when there is no last SHA) — and only then deletes
that path from both destinations (logged as `deleted_file`). A
missing path git does **not** report as deleted still fails the
sync as `missing_source_file`. Renames work as delete-old +
copy-new. See `references/poller-deletions.md`. The public poller
(6a) does not need this: it rsyncs the whole tree with `--delete`.

## 7. Verification checklist

After setup, and after any restore or poller change, check:

- [ ] `scripts/restore-test-sites.sh` prints `status=ok`.
- [ ] Local main and original return 200; public hostname and
      public `/original/` return 200.
- [ ] The plugin under test is active on the main site
      (`PLUGIN_SLUG` in the restore output).
- [ ] A plugin install from wordpress.org works on both local sites
      (if it fails, see `references/egress-proxy-198-18.md`).
- [ ] The poller log shows a sync on a branch push, and the sentinel
      hashes match on local and remote targets.
- [ ] Outgoing mail from a test lands in `logs/mail-capture.jsonl`,
      not in a real inbox.
- [ ] No `wp-login.php` links are handed out: use the site root or
      `wp-admin/` (a `wp-login.php` link logs the user out).

## 8. Troubleshooting

See `references/troubleshooting.md`. Common cases: VM restart
(re-run the restore script), a 500 after installing a plugin from a
`git archive` ZIP (Composer `vendor/` folders are gitignored and
missing — copy them from a working install), stale CSS (the asset
cache-bust mu-plugin), an update with an empty download link (no
license key for that site), and the 198.18 egress-proxy failure
above.
