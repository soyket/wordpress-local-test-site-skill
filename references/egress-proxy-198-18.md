# Egress proxy: plugin installs fail with "A valid URL was not provided"

Discovered 2026-12-08 on the local test sites.

## Symptom

Installing a normal plugin from wordpress.org (Plugins → Add New →
Install) fails with:

> Installation failed: Download failed. A valid URL was not provided.

## Root cause

The VM's egress proxy answers DNS with `198.18.x.x` addresses for
external hosts. WordPress's `wp_http_validate_url()` rejects the
`198.18.0.0/15` benchmarking range, so `wp_safe_remote_get()` —
which plugin installs use via `download_url()` — fails, while a
plain `wp_remote_get()` to the same URL works fine. It is not a
Cloudflare problem and not a problem with the public hostname: the
failing request is server-to-server, from the WordPress PHP process
to wordpress.org, through the egress proxy.

How to confirm it (from a script that loads WordPress):

```php
var_dump( wp_http_validate_url( 'https://downloads.wordpress.org/plugin/hello-dolly.1.7.2.zip' ) );
// bool(false) — the host resolves to 198.18.x.x
var_dump( gethostbyname( 'downloads.wordpress.org' ) );
// string "198.18.x.x" (exact address will vary)
```

## Fix

Add `mu-plugins/allow-egress-external-hosts.php` to both local
sites. It returns `true` from the `http_request_host_is_external`
filter only for hosts resolving into `198.18.0.0/15`:

```php
add_filter( 'http_request_host_is_external', function ( $external, $host, $url ) {
    $ip = gethostbyname( $host );
    $parts = array_map( 'intval', explode( '.', $ip ) );
    if ( 198 === $parts[0] && 18 <= $parts[1] && 19 >= $parts[1] ) {
        return true;
    }
    return $external;
}, 10, 3 );
```

Verified: `download_url()` then succeeds on both local sites.

## Scope warning

This weakens WordPress's SSRF check for that range. It is safe
only on the local test VM behind the egress proxy, where the
`198.18.x.x` addresses are the proxy's, not real local services.
**Do not copy this mu-plugin to a remote host or production.**
