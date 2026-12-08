# Installing WordPress for the local test sites

Follow these commands exactly, replacing only the `<...>`
placeholders with the values from SKILL.md §0. Run them from the
test-site root (see the layout in SKILL.md). WordPress core, plugin
code, and databases are **not** in this repo — this is how you bring
your own.

## 1. Download WordPress and WP-CLI

```bash
# WordPress, latest stable (pin a version with wordpress-7.1.5.tar.gz etc.)
curl -fsSL -o /tmp/wordpress.tar.gz https://wordpress.org/latest.tar.gz
mkdir -p site
tar -xzf /tmp/wordpress.tar.gz -C site --strip-components=1

# WP-CLI (used for config, install, and plugin management below)
curl -fsSL -o bin/wp https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
chmod +x bin/wp
php bin/wp --info --allow-root
```

PHP 8.3 with `pdo_sqlite` is required; the restore script installs
it if it is missing (`php-cli php-sqlite3 php-gd php-mbstring
php-xml php-curl php-zip php-intl php-bcmath`).

## 2. Create wp-config.php

```bash
php bin/wp config create --path=site --allow-root \
  --dbname=wordpress --dbuser=wp --dbpass=wp --dbhost=localhost \
  --dbprefix=wp_ --skip-check
```

The database values above are placeholders — with SQLite they are
never used to connect to MySQL. Get fresh salts from
`https://api.wordpress.org/secret-key/1.1/salt/` and replace the
placeholder salt lines in `site/wp-config.php` with them. Never
reuse salts from another site, and never commit `wp-config.php`.

## 3. Install the SQLite plugin first

The SQLite Database Integration plugin is what makes the database
live in `site/wp-content/database/` instead of MySQL. Install and
activate it **before** running `wp core install`, otherwise
WordPress will try to connect to MySQL and fail.

```bash
php bin/wp plugin install sqlite-database-integration --path=site --allow-root --activate
```

Verify it worked: `site/wp-content/db.php` (the drop-in) and
`site/wp-content/plugins/sqlite-database-integration/` must exist,
and `site/wp-content/database/` must be created on install.

## 4. Install WordPress

```bash
php bin/wp core install --path=site --allow-root \
  --url="https://<your-domain.example>" \
  --title="<Site title>" \
  --admin_user="<admin-username>" \
  --admin_password="<admin-password>" \
  --admin_email="<admin-email@example.com>"
```

Use the public hostname (§0 item 1) as `--url` so the installed
site URL matches the tunnel hostname. The admin credentials come
from §0 item 4 — ask the user for them, do not invent them.

## 5. wp-config.php additions

Add this block to `site/wp-config.php` before the
"stop editing" line. It turns on debug logging (to
`site/wp-content/debug.log`, never shown on screen) and makes the
site URL dynamic, so the same install answers on both
`http://127.0.0.1:8080` and the public hostname:

```php
if ( ! defined( 'WP_DEBUG' ) ) { define( 'WP_DEBUG', true ); }
if ( ! defined( 'WP_DEBUG_LOG' ) ) { define( 'WP_DEBUG_LOG', true ); }
if ( ! defined( 'WP_DEBUG_DISPLAY' ) ) { define( 'WP_DEBUG_DISPLAY', false ); }
@ini_set( 'display_errors', 0 );
if ( ! defined( 'SCRIPT_DEBUG' ) ) { define( 'SCRIPT_DEBUG', true ); }
if ( isset( $_SERVER['HTTP_X_FORWARDED_PROTO'] ) && $_SERVER['HTTP_X_FORWARDED_PROTO'] === 'https' ) { $_SERVER['HTTPS'] = 'on'; }
if ( ! empty( $_SERVER['HTTP_HOST'] ) ) {
    $wp_scheme = ( ! empty( $_SERVER['HTTPS'] ) && $_SERVER['HTTPS'] !== 'off' ) ? 'https' : 'http';
    define( 'WP_HOME', $wp_scheme . '://' . $_SERVER['HTTP_HOST'] );
    define( 'WP_SITEURL', $wp_scheme . '://' . $_SERVER['HTTP_HOST'] );
}
```

## 6. Copy to the original site, then install plugins/themes

```bash
cp -a site site-original
php bin/wp plugin install <plugin-slug> --path=site --allow-root --activate
php bin/wp plugin install <plugin-slug> --path=site-original --allow-root --activate
```

Repeat for every plugin/theme from §0 item 3, on **both** sites,
except the plugin under test (that one is kept in sync by the
poller, §6). Verify with `php bin/wp plugin list --path=site
--allow-root` on both sites, then continue at SKILL.md §1 step 6
(mu-plugins) and §2 (restore script).
