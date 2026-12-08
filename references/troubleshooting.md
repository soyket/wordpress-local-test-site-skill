# Troubleshooting

## VM restart: sites error, files are fine

A restart stops the PHP server, `cloudflared`, and the DNS/TCP
forwarders. Files and databases persist. Re-run
`scripts/restore-test-sites.sh`; it reports `status=ok` when all
four health checks pass.

## 500 after installing a plugin from a `git archive` ZIP

A `git archive` ZIP does not contain Composer `vendor/` folders —
they are gitignored, so the archive omits them — but the plugin may
`require` them at runtime (for example
`helpers/vendor/autoload.php`). The site then fatals with "Failed
opening required .../vendor/autoload.php". Fix: copy the `vendor/`
folders from a working install of the same plugin (same version)
into the installed plugin directory. Prefer installing from a
working-copy sync or a release ZIP that includes the vendor folders.

## Stale CSS/JS after a deploy

Check the public asset URL/hash as well as the local file hash —
Cloudflare and browser cache can mask a change. The asset
cache-bust mu-plugin appends `?cb=<filemtime>` to enqueued assets;
if it is missing from a site, reinstall it from `mu-plugins/` and
re-check the public URL.

## Update fails: "Update package not available" / "A valid URL was not provided"

Two different causes, same family of message:

- **Plugin install from wordpress.org:** see
  `references/egress-proxy-198-18.md` (198.18 range rejected).
- **Plugin update from a store (EDD / Software Licensing):** the
  store returns an empty `download_link`, usually because no license
  key is stored/activated for that site's domain. Check the license
  status on the site; an update cannot be downloaded without a
  valid license for that domain. Installing from a ZIP upload does
  not need a download URL.

## `wp-login.php` links log the user out

Do not hand out `wp-login.php` links. Use the site root or
`wp-admin/` instead.

## Poller: syncs never happen

1. Check `poller.log` in the poller state directory and
   `failure-count`. Three consecutive failures trigger the alert.
2. Check `config.env`: `ACTIVE_BRANCH` must exist on `origin` and
   must not be `master` (master is synced separately to the original
   sites). If the branch was deleted/replaced, update
   `ACTIVE_BRANCH`, clear `last-synced-sha`, and set
   `failure-count` to `0`.
3. Check sentinel hashes in the log: a mismatch means the rsync
   did not land identically on local and remote targets.
4. For the private-repo poller: the sync record must contain an
   entry for `SYNC_OWNER` / `SYNC_REPO` / `ACTIVE_BRANCH` /
   `SOURCE_DIR` with a newer `commit_sha` than `last-synced-sha`.
   Pushes made outside the recorded push route are not detected
   until the record is updated.

## Tunnel: public site returns an error but local works

Check the restore script output: `status=partial` means the local
sites are up and the tunnel is not. Check `logs/cloudflared.log`,
confirm a tunnel token was found (`tunnel=missing_token` means
none was), and re-run the restore script. Cloudflare may briefly
serve a challenge page on first load; retry before treating it as
a failure.
