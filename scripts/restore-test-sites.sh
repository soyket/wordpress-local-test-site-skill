#!/usr/bin/env bash
# One-command restore for the two local WordPress test sites.
# Usage: ./scripts/restore-test-sites.sh  (run from the test-site root)
# The test-site root is the directory containing site/, site-original/,
# scripts/router.php and cloudflare-shim/.
# Optional tunnel token sources, in order:
#   TUNNEL_TOKEN env var
#   ~/.config/<project>/cloudflare-tunnel-token (chmod 600)
#   ~/.cloudflared/token
# Override the public hostname and the plugin slug to check with:
#   PUBLIC_HOSTNAME=<your-domain.example> PLUGIN_SLUG=<plugin-slug>
set -u
# The test-site root is the directory containing site/ and site-original/.
# By default it is the parent of this script's directory (scripts/);
# override it with TEST_ROOT.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ "$(basename "$SCRIPT_DIR")" = "scripts" ]; then
  DEFAULT_ROOT="$(dirname "$SCRIPT_DIR")"
else
  DEFAULT_ROOT="$SCRIPT_DIR"
fi
ROOT="${TEST_ROOT:-$DEFAULT_ROOT}"
cd "$ROOT"
mkdir -p logs bin
SHIM="$ROOT/cloudflare-shim"
APT_LOG="$ROOT/logs/restore-apt.log"
APT_STATE_DIR="$ROOT/logs/apt-state"
PHP_PACKAGES=(php-cli php-sqlite3 php-gd php-mbstring php-xml php-curl php-zip php-intl php-bcmath)
STATUS_PHP="missing"
STATUS_TUNNEL="not_started"
LOCAL_MAIN="000"
LOCAL_ORIGINAL="000"
PUBLIC_MAIN="000"
PUBLIC_ORIGINAL="000"
PLUGIN_MAIN="unknown"
# PLUGIN_SLUG is optional: when set, the health check reports whether
# that plugin is active on the main site. Leave it empty to skip the check.

http_code() {
  curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 15 "$1" 2>/dev/null || echo 000
}

wait_code() {
  local url="$1" tries="$2" code="000" i
  for i in $(seq 1 "$tries"); do
    code="$(http_code "$url")"
    [ "$code" = "200" ] && { echo "$code"; return 0; }
    sleep 2
  done
  echo "$code"
}

apt_locks_held() {
  local lock
  command -v fuser >/dev/null 2>&1 || return 1
  for lock in /var/lib/apt/lists/lock /var/lib/dpkg/lock-frontend /var/cache/apt/archives/lock; do
    [ -e "$lock" ] && fuser "$lock" >/dev/null 2>&1 && return 0
  done
  return 1
}

wait_for_apt_locks() {
  local tries="${1:-12}" i
  for i in $(seq 1 "$tries"); do
    apt_locks_held || return 0
    sleep 5
  done
  apt_locks_held && return 1
  return 0
}

php_ready() {
  command -v php >/dev/null 2>&1 && php -m 2>/dev/null | grep -qi '^pdo_sqlite$'
}

php_candidate_system() {
  apt-cache policy php-cli 2>/dev/null | grep -q 'Candidate: [0-9]'
}

ensure_custom_apt_state() {
  mkdir -p "$APT_STATE_DIR/lists/partial" "$APT_STATE_DIR/cache/archives/partial" "$APT_STATE_DIR/etc"
  cat >"$APT_STATE_DIR/etc/sources.list" <<'EOF'
deb http://azure.archive.ubuntu.com/ubuntu noble main universe
deb http://azure.archive.ubuntu.com/ubuntu noble-updates main universe
deb http://azure.archive.ubuntu.com/ubuntu noble-security main universe
EOF
}

php_candidate_custom() {
  ensure_custom_apt_state
  apt-cache -o Dir::Etc::sourcelist="$APT_STATE_DIR/etc/sources.list" -o Dir::Etc::sourceparts=- -o Dir::State::lists="$APT_STATE_DIR/lists" -o Dir::Cache="$APT_STATE_DIR/cache" policy php-cli 2>/dev/null | grep -q 'Candidate: [0-9]'
}

apt_update_system() {
  timeout 240 apt-get -o DPkg::Lock::Timeout=120 -o Acquire::http::Timeout=15 -o Acquire::https::Timeout=15 -o Acquire::Retries=1 -o Acquire::ForceIPv4=true update >>"$APT_LOG" 2>&1
}

apt_update_custom() {
  ensure_custom_apt_state
  timeout 180 apt-get -o Dir::Etc::sourcelist="$APT_STATE_DIR/etc/sources.list" -o Dir::Etc::sourceparts=- -o Dir::State::lists="$APT_STATE_DIR/lists" -o Dir::Cache="$APT_STATE_DIR/cache" -o Acquire::http::Timeout=15 -o Acquire::https::Timeout=15 -o Acquire::Retries=1 -o Acquire::ForceIPv4=true update >>"$APT_LOG" 2>&1
}

install_php_system() {
  DEBIAN_FRONTEND=noninteractive timeout 300 apt-get -o DPkg::Lock::Timeout=180 install -y -qq "${PHP_PACKAGES[@]}" >>"$APT_LOG" 2>&1
}

install_php_custom() {
  ensure_custom_apt_state
  DEBIAN_FRONTEND=noninteractive timeout 300 apt-get -o Dir::Etc::sourcelist="$APT_STATE_DIR/etc/sources.list" -o Dir::Etc::sourceparts=- -o Dir::State::lists="$APT_STATE_DIR/lists" -o Dir::Cache="$APT_STATE_DIR/cache" -o DPkg::Lock::Timeout=180 install -y -qq "${PHP_PACKAGES[@]}" >>"$APT_LOG" 2>&1
}

ensure_php() {
  if php_ready; then
    STATUS_PHP="$(php -r 'echo PHP_VERSION;' 2>/dev/null || echo present)"
    return 0
  fi
  : >"$APT_LOG"

  # Prefer the system apt index when usable. After a VM boot, the system
  # replay may hold apt locks for a while, so wait briefly and retry once.
  if ! php_candidate_system; then
    wait_for_apt_locks 12 || true
    php_candidate_system || apt_update_system || true
  fi
  if php_candidate_system; then
    wait_for_apt_locks 12 || true
    if install_php_system && php_ready; then
      STATUS_PHP="$(php -r 'echo PHP_VERSION;' 2>/dev/null || echo present)"
      return 0
    fi
    wait_for_apt_locks 12 || true
    apt_update_system || true
    if install_php_system && php_ready; then
      STATUS_PHP="$(php -r 'echo PHP_VERSION;' 2>/dev/null || echo present)"
      return 0
    fi
  fi

  # Fallback: an isolated apt lists/cache path avoids a wedged system lists
  # lock or empty system index while still using dpkg's lock timeout.
  php_candidate_custom || apt_update_custom || true
  if php_candidate_custom; then
    install_php_custom || return 1
  else
    return 1
  fi
  php_ready || return 1
  STATUS_PHP="$(php -r 'echo PHP_VERSION;' 2>/dev/null || echo present)"
}

ensure_cloudflared() {
  if [ -x "$ROOT/bin/cloudflared" ]; then
    CLOUDFLARED="$ROOT/bin/cloudflared"
    return 0
  fi
  if command -v cloudflared >/dev/null 2>&1; then
    CLOUDFLARED="$(command -v cloudflared)"
    return 0
  fi
  curl -fsSL --retry 2 --connect-timeout 15 --max-time 180 -o "$ROOT/bin/cloudflared.tmp" https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 >>"$APT_LOG" 2>&1 || return 1
  chmod +x "$ROOT/bin/cloudflared.tmp"
  mv "$ROOT/bin/cloudflared.tmp" "$ROOT/bin/cloudflared"
  CLOUDFLARED="$ROOT/bin/cloudflared"
}

start_pid() {
  local pidfile="$1" logfile="$2"; shift 2
  if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile" 2>/dev/null)" 2>/dev/null; then
    return 0
  fi
  nohup "$@" >"$logfile" 2>&1 &
  echo $! >"$pidfile"
}

load_token() {
  if [ -n "${TUNNEL_TOKEN:-}" ]; then
    printf '%s' "$TUNNEL_TOKEN"
    return 0
  fi
  local f
  for f in "$HOME/.config/${PROJECT_NAME:-wordpress-test}/cloudflare-tunnel-token" "$HOME/.cloudflared/token"; do
    if [ -s "$f" ]; then
      tr -d '\r\n' <"$f"
      return 0
    fi
  done
  return 1
}

start_tunnel() {
  local token
  if ! token="$(load_token)"; then
    STATUS_TUNNEL="missing_token"
    return 0
  fi
  if [ -f logs/cloudflared.pid ] && kill -0 "$(cat logs/cloudflared.pid 2>/dev/null)" 2>/dev/null; then
    STATUS_TUNNEL="running"
    return 0
  fi
  ( export TUNNEL_TOKEN="$token"; nohup unshare -rm bash -c 'mount --bind "$1" /etc/resolv.conf; exec "$2" tunnel --edge-ip-version 4 --protocol http2 run' _ "$SHIM/resolv.conf" "$CLOUDFLARED" >logs/cloudflared.log 2>&1 & echo $! >logs/cloudflared.pid )
  STATUS_TUNNEL="started"
}

ensure_asset_cache_bust() {
  local site_dir
  for site_dir in "$ROOT/site" "$ROOT/site-original"; do
    mkdir -p "$site_dir/wp-content/mu-plugins"
    cat >"$site_dir/wp-content/mu-plugins/asset-cache-bust.php" <<'PHP'
<?php
$asset_cache_bust = function ($src) {
    $path = wp_parse_url($src, PHP_URL_PATH);
    $home_path = trim((string) wp_parse_url(home_url('/'), PHP_URL_PATH), '/');
    $relative = ltrim((string) $path, '/');
    if ($home_path !== '' && strpos($relative, $home_path . '/') === 0) {
        $relative = substr($relative, strlen($home_path) + 1);
    }
    $file = $relative !== '' ? ABSPATH . $relative : '';
    $cb = ($file && file_exists($file)) ? (string) filemtime($file) : '1';
    return add_query_arg('cb', $cb, $src);
};
add_filter('script_loader_src', $asset_cache_bust);
add_filter('style_loader_src', $asset_cache_bust);
PHP
  done
}

main() {
  ensure_php || { echo "status=failed stage=php php=$STATUS_PHP apt_log=$APT_LOG"; exit 1; }
  ensure_cloudflared || { echo "status=failed stage=cloudflared php=$STATUS_PHP apt_log=$APT_LOG"; exit 1; }
  ensure_asset_cache_bust

  start_pid logs/dns-forwarder.pid logs/dns-forwarder.log python3 "$SHIM/dns_forwarder.py"
  start_pid logs/tcp-forwarder.pid logs/tcp-forwarder.log python3 "$SHIM/tcp_forwarder.py"
  start_pid logs/php.pid logs/php.log php -d upload_max_filesize=128M -d post_max_size=128M -d memory_limit=256M -S 127.0.0.1:8080 -t site router.php
  start_tunnel

  LOCAL_MAIN="$(wait_code http://127.0.0.1:8080/wp-login.php 15)"
  LOCAL_ORIGINAL="$(wait_code http://127.0.0.1:8080/original/wp-login.php 10)"
  if [ -n "${PLUGIN_SLUG:-}" ] && [ -x "$ROOT/bin/wp" ]; then
    if "$ROOT/bin/wp" --path="$ROOT/site" --allow-root plugin is-active "$PLUGIN_SLUG" >/dev/null 2>&1; then
      PLUGIN_MAIN="active"
    else
      PLUGIN_MAIN="inactive_or_error"
    fi
  fi
  if [ "$STATUS_TUNNEL" != "missing_token" ]; then
    PUBLIC_MAIN="$(wait_code https://${PUBLIC_HOSTNAME:-your-domain.example}/wp-login.php 30)"
    PUBLIC_ORIGINAL="$(wait_code https://${PUBLIC_HOSTNAME:-your-domain.example}/original/wp-login.php 15)"
    [ "$PUBLIC_MAIN" = "200" ] && STATUS_TUNNEL="ready"
  fi

  if [ "$LOCAL_MAIN" = "200" ] && [ "$LOCAL_ORIGINAL" = "200" ] && [ "$PUBLIC_MAIN" = "200" ] && [ "$PUBLIC_ORIGINAL" = "200" ]; then
    echo "status=ok php=$STATUS_PHP plugin_main=$PLUGIN_MAIN local_main=$LOCAL_MAIN local_original=$LOCAL_ORIGINAL public_main=$PUBLIC_MAIN public_original=$PUBLIC_ORIGINAL tunnel=$STATUS_TUNNEL"
    exit 0
  fi
  if [ "$LOCAL_MAIN" = "200" ] && [ "$LOCAL_ORIGINAL" = "200" ]; then
    echo "status=partial php=$STATUS_PHP plugin_main=$PLUGIN_MAIN local_main=$LOCAL_MAIN local_original=$LOCAL_ORIGINAL public_main=$PUBLIC_MAIN public_original=$PUBLIC_ORIGINAL tunnel=$STATUS_TUNNEL"
    exit 2
  fi
  echo "status=failed stage=health php=$STATUS_PHP plugin_main=$PLUGIN_MAIN local_main=$LOCAL_MAIN local_original=$LOCAL_ORIGINAL public_main=$PUBLIC_MAIN public_original=$PUBLIC_ORIGINAL tunnel=$STATUS_TUNNEL"
  exit 1
}

main "$@"
