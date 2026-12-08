# Remote hosting test sites

## Requirements

Each remote test site is a real WordPress install on a host you can
SSH into. Per site you need:

- SSH access (an alias in `~/.ssh/config`, see
  `templates/ssh-config.example`).
- WP-CLI available on the host.
- PHP 8.3, WordPress 7.1 (or the versions your plugin supports).
- The `wp-content/plugins/` directory writable by the SSH user.
- One site per branch target: a staging site for the working branch,
  a main site for `master`.

## Setup

Create the sites in the hosting portal first. The SSH key cannot
create a site, domain, DNS record, SSL certificate, or database —
those are portal actions. The SSH user can only work inside sites
that already exist.

## Permission normalization

After every remote rsync, normalize the plugin tree:

```bash
find <plugin-dir> -type d -exec chmod 755 {} +
find <plugin-dir> -type f -exec chmod 644 {} +
```

(Use `2755` for directories if the host retains setgid.) Never
leave directories `2770` or files `660`: on some hosts Apache then
returns 403 for plugin CSS/JS. Verify after a sync that no plugin
directory lacks other read/execute, no file lacks other read, and
that representative CSS/JS assets return HTTP 200.

## Example quirk (one host, not a rule)

On Nexcess, restrictive `2770`/`660` permissions caused Apache to
return 403 for plugin CSS/JS on staging. The fix was the
normalization above. Treat this as an example of the class of
problem, not as Nexcess-specific documentation — any host with a
similar Apache/umask setup can behave the same way.
