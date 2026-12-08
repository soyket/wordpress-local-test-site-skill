#!/usr/bin/env bash
set -euo pipefail
STATE_DIR="${POLLER_STATE_DIR:-$HOME/.local/state/wordpress-test-sync}"
CONFIG_FILE="$STATE_DIR/config.env"
LAST_SHA_FILE="$STATE_DIR/last-synced-sha"
MASTER_LAST_SHA_FILE="$STATE_DIR/last-master-synced-sha"
FAILURE_FILE="$STATE_DIR/failure-count"
LOG_FILE="$STATE_DIR/poller.log"
LOCK_FILE="$STATE_DIR/poller.lock"

log_line() {
  printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG_FILE"
}

# Generic logging: everything goes to $LOG_FILE; failures are counted and,
# once FAILURE_THRESHOLD (default 3) is reached, an alert is printed and
# the optional NOTIFY_CMD (a command run as: NOTIFY_CMD "<event>" "<json>")
# is invoked. There is no agent / hook runtime dependency.
FAILURE_THRESHOLD="${FAILURE_THRESHOLD:-3}"
log() { log_line "log $1 $2"; }
silent() { log_line "silent $1 $2"; }
wake() {
  log_line "ALERT $1 $2"
  printf '%s\n' "ALERT: $1 $2" >&2
  if [[ -n "${NOTIFY_CMD:-}" ]]; then
    $NOTIFY_CMD "$1" "$2" || true
  fi
}

mkdir -p "$STATE_DIR"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  silent "already_running" '{}'
  exit 0
fi
read_failure_count() {
  if [[ -f "$FAILURE_FILE" ]]; then
    cat "$FAILURE_FILE" 2>/dev/null || printf '0'
  else
    printf '0'
  fi
}

record_failure() {
  local reason="$1"
  local count
  count="$(read_failure_count)"
  count=$((count + 1))
  printf '%s' "$count" >"$FAILURE_FILE"
  log_line "failure count=$count reason=$reason"
  if [[ "$count" -ge "$FAILURE_THRESHOLD" ]]; then
    wake "sync_failed" "{\"reason\":\"$reason\",\"failures\":$count}"
  else
    silent "sync_failed_retry" "{\"reason\":\"$reason\",\"failures\":$count}"
  fi
  exit 0
}

if [[ ! -f "$CONFIG_FILE" ]]; then
  record_failure "missing_config"
fi

# shellcheck disable=SC1090
source "$CONFIG_FILE"

if [[ -z "${ACTIVE_BRANCH:-}" ]]; then
  record_failure "invalid_active_branch"
fi

remote_sha="$(git -C "$REPO_DIR" ls-remote origin "refs/heads/$ACTIVE_BRANCH" 2>>"$LOG_FILE" | awk '{print $1}' || true)"
if [[ -z "$remote_sha" ]]; then
  record_failure "branch_not_found"
fi

master_sha="$(git -C "$REPO_DIR" ls-remote origin "refs/heads/master" 2>>"$LOG_FILE" | awk '{print $1}' || true)"
if [[ -z "$master_sha" ]]; then
  record_failure "master_not_found"
fi

last_sha=""
if [[ -f "$LAST_SHA_FILE" ]]; then
  last_sha="$(cat "$LAST_SHA_FILE" 2>/dev/null || true)"
fi

master_last_sha=""
if [[ -f "$MASTER_LAST_SHA_FILE" ]]; then
  master_last_sha="$(cat "$MASTER_LAST_SHA_FILE" 2>/dev/null || true)"
fi

if [[ "${DRY_RUN:-0}" == "1" ]]; then
  log "dry_run" "{\"branch\":\"$ACTIVE_BRANCH\",\"remote_sha\":\"$remote_sha\",\"last_sha\":\"$last_sha\",\"master_sha\":\"$master_sha\",\"master_last_sha\":\"$master_last_sha\"}"
  silent "dry_run" "{\"branch\":\"$ACTIVE_BRANCH\",\"remote_sha\":\"$remote_sha\",\"master_sha\":\"$master_sha\"}"
  exit 0
fi

if [[ "$remote_sha" == "$last_sha" && "$master_sha" == "$master_last_sha" ]]; then
  printf '0' >"$FAILURE_FILE"
  silent "no_change" "{\"branch\":\"$ACTIVE_BRANCH\",\"sha\":\"$remote_sha\",\"master_sha\":\"$master_sha\"}"
  exit 0
fi

sync_branch() {
  local tmp_dir
  tmp_dir="$(mktemp -d /tmp/plugin-sync-wt.XXXXXX)"
  cleanup() {
    git -C "$REPO_DIR" worktree remove --force "$tmp_dir" >/dev/null 2>&1 || rm -rf "$tmp_dir"
  }
  trap cleanup RETURN

  git -C "$REPO_DIR" fetch origin "$ACTIVE_BRANCH" >>"$LOG_FILE" 2>&1
  git -C "$REPO_DIR" worktree add --detach "$tmp_dir" "$remote_sha" >>"$LOG_FILE" 2>&1

  rsync -az --delete --exclude '.git' --exclude 'node_modules' "$tmp_dir/" "$LOCAL_PLUGIN_DIR/" >>"$LOG_FILE" 2>&1
  rsync -az --delete --exclude '.git' --exclude 'node_modules' -e "ssh -F "${SSH_CONFIG_FILE:-$HOME/.ssh/config}"" "$tmp_dir/" "$STAGING_SSH_ALIAS:$STAGING_PLUGIN_DIR/" >>"$LOG_FILE" 2>&1
  ssh -F "$HOME/.ssh/config" "$STAGING_SSH_ALIAS" "find ~/$STAGING_PLUGIN_DIR -type d -exec chmod 755 {} + && find ~/$STAGING_PLUGIN_DIR -type f -exec chmod 644 {} +" >>"$LOG_FILE" 2>&1

  local expected local_hash staging_hash
  for file in ${SENTINEL_FILES:-${PLUGIN_MAIN_FILE:-}}; do
    expected="$(sha256sum "$tmp_dir/$file" | awk '{print $1}')"
    local_hash="$(sha256sum "$LOCAL_PLUGIN_DIR/$file" | awk '{print $1}')"
    staging_hash="$(ssh -F "$HOME/.ssh/config" "$STAGING_SSH_ALIAS" "sha256sum ~/$STAGING_PLUGIN_DIR/$file" | awk '{print $1}')"
    if [[ "$expected" != "$local_hash" || "$expected" != "$staging_hash" ]]; then
      log_line "hash_mismatch file=$file expected=$expected local=$local_hash staging=$staging_hash"
      return 1
    fi
  done
}

sync_master() {
  local tmp_dir
  tmp_dir="$(mktemp -d /tmp/plugin-master-sync-wt.XXXXXX)"
  cleanup() {
    git -C "$REPO_DIR" worktree remove --force "$tmp_dir" >/dev/null 2>&1 || rm -rf "$tmp_dir"
  }
  trap cleanup RETURN

  git -C "$REPO_DIR" fetch origin master >>"$LOG_FILE" 2>&1
  git -C "$REPO_DIR" worktree add --detach "$tmp_dir" "$master_sha" >>"$LOG_FILE" 2>&1

  rsync -az --delete --exclude '.git' --exclude 'node_modules' "$tmp_dir/" "$ORIGINAL_LOCAL_PLUGIN_DIR/" >>"$LOG_FILE" 2>&1
  rsync -az --delete --exclude '.git' --exclude 'node_modules' -e "ssh -F "${SSH_CONFIG_FILE:-$HOME/.ssh/config}"" "$tmp_dir/" "$ORIGINAL_SSH_ALIAS:$ORIGINAL_PLUGIN_DIR/" >>"$LOG_FILE" 2>&1
  ssh -F "$HOME/.ssh/config" "$ORIGINAL_SSH_ALIAS" "find ~/$ORIGINAL_PLUGIN_DIR -type d -exec chmod 755 {} + && find ~/$ORIGINAL_PLUGIN_DIR -type f -exec chmod 644 {} +" >>"$LOG_FILE" 2>&1

  local expected local_hash original_hash
  for file in ${SENTINEL_FILES:-${PLUGIN_MAIN_FILE:-}}; do
    expected="$(sha256sum "$tmp_dir/$file" | awk '{print $1}')"
    local_hash="$(sha256sum "$ORIGINAL_LOCAL_PLUGIN_DIR/$file" | awk '{print $1}')"
    original_hash="$(ssh -F "$HOME/.ssh/config" "$ORIGINAL_SSH_ALIAS" "sha256sum ~/$ORIGINAL_PLUGIN_DIR/$file" | awk '{print $1}')"
    if [[ "$expected" != "$local_hash" || "$expected" != "$original_hash" ]]; then
      log_line "master_hash_mismatch file=$file expected=$expected local_original=$local_hash remote_main=$original_hash"
      return 1
    fi
  done
}

synced_any=0
if [[ "$remote_sha" != "$last_sha" ]]; then
  if sync_branch; then
    printf '%s' "$remote_sha" >"$LAST_SHA_FILE"
    log_line "synced branch=$ACTIVE_BRANCH sha=$remote_sha"
    synced_any=1
  else
    record_failure "sync_failed"
  fi
fi

if [[ "$master_sha" != "$master_last_sha" ]]; then
  if sync_master; then
    printf '%s' "$master_sha" >"$MASTER_LAST_SHA_FILE"
    log_line "synced master sha=$master_sha"
    synced_any=1
  else
    record_failure "master_sync_failed"
  fi
fi

if [[ "$synced_any" == "1" ]]; then
  printf '0' >"$FAILURE_FILE"
  log "synced" "{\"branch\":\"$ACTIVE_BRANCH\",\"sha\":\"$remote_sha\",\"master_sha\":\"$master_sha\"}"
  silent "synced" "{\"branch\":\"$ACTIVE_BRANCH\",\"sha\":\"$remote_sha\",\"master_sha\":\"$master_sha\"}"
  exit 0
fi

record_failure "sync_failed"
