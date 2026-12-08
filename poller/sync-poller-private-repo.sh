#!/usr/bin/env bash
set -euo pipefail
# Private-repo test-site sync poller.
#
# The repo is private and this poller has no credentials to poll its
# hosting, so it cannot poll for new commits. Instead it watches the
# local snapshot sync record that the pushing agent appends after every
# confirmed push to the active branch. When the recorded head changes,
# it syncs exactly the paths from the new push entries (not the whole
# working copy, so unpushed edits never reach the test sites) to the
# local main site and the remote staging site only.

STATE_DIR="${POLLER_STATE_DIR:-$HOME/.local/state/wordpress-test-sync-private}"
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

if [[ -z "${ACTIVE_BRANCH:-}" || "$ACTIVE_BRANCH" == "master" ]]; then
  record_failure "invalid_active_branch"
fi

if [[ ! -f "$SYNC_RECORD" ]]; then
  record_failure "missing_sync_record"
fi

last_sha=""
if [[ -f "$LAST_SHA_FILE" ]]; then
  last_sha="$(cat "$LAST_SHA_FILE" 2>/dev/null || true)"
fi

# Print the recorded branch head on line 1, then the paths pushed since
# last_sha (all recorded paths when last_sha is unknown).
export SYNC_OWNER SYNC_REPO
head_and_paths="$(python3 - "$SYNC_RECORD" "$ACTIVE_BRANCH" "$SOURCE_DIR" "$last_sha" <<'PY'
import json, os, sys
record, branch, source_dir, last_sha = sys.argv[1:5]
entries = [e for e in json.load(open(record))
           if e.get("owner") == os.environ.get("SYNC_OWNER", "") and e.get("repo") == os.environ.get("SYNC_REPO", "")
           and e.get("branch") == branch and e.get("source_dir") == source_dir]
if not entries:
    sys.exit(1)
head = entries[-1]["commit_sha"]
start = 0
for i, e in enumerate(entries):
    if e.get("commit_sha") == last_sha:
        start = i + 1
paths = []
for e in entries[start:]:
    for p in e.get("paths", []):
        if p not in paths:
            paths.append(p)
print(head)
for p in paths:
    print(p)
PY
)" || record_failure "no_recorded_push"

head_sha="$(printf '%s\n' "$head_and_paths" | head -n 1)"
paths_file="$(mktemp /tmp/plugin-sync-paths.XXXXXX)"
printf '%s\n' "$head_and_paths" | tail -n +2 >"$paths_file"
trap 'rm -f "$paths_file"' EXIT

if [[ "${DRY_RUN:-0}" == "1" ]]; then
  log "dry_run" "{\"branch\":\"$ACTIVE_BRANCH\",\"head_sha\":\"$head_sha\",\"last_sha\":\"$last_sha\"}"
  silent "dry_run" "{\"branch\":\"$ACTIVE_BRANCH\",\"head_sha\":\"$head_sha\"}"
  exit 0
fi

master_last_sha=""
if [[ -f "$MASTER_LAST_SHA_FILE" ]]; then
  master_last_sha="$(cat "$MASTER_LAST_SHA_FILE" 2>/dev/null || true)"
fi

if [[ "$head_sha" == "$last_sha" && "${MASTER_SHA:-}" == "$master_last_sha" ]]; then
  printf '0' >"$FAILURE_FILE"
  silent "no_change" "{\"branch\":\"$ACTIVE_BRANCH\",\"sha\":\"$head_sha\",\"master_sha\":\"${MASTER_SHA:-}\"}"
  exit 0
fi

# True when $1 was deleted between last_sha and head_sha in the source
# repo. A recorded path that is missing from the working copy is a
# deletion only when git says so; otherwise it is a real missing file
# and the sync must still fail. Renames are handled as delete-old +
# copy-new, because git reports them that way.
path_deleted_in_range() {
  local path="$1"
  if [[ -n "${last_sha:-}" ]]; then
    git -C "$SOURCE_DIR" diff --diff-filter=D --name-only "$last_sha" "$head_sha" -- "$path" 2>/dev/null | grep -qx -- "$path"
  else
    git -C "$SOURCE_DIR" log --diff-filter=D --format= --name-only "$head_sha" -- "$path" 2>/dev/null | grep -qx -- "$path"
  fi
}

sync_paths() {
  if [[ ! -s "$paths_file" ]]; then
    log_line "no_paths_to_sync head=$head_sha"
    return 1
  fi
  local copy_file delete_file
  copy_file="$(mktemp /tmp/plugin-sync-copy.XXXXXX)"
  delete_file="$(mktemp /tmp/plugin-sync-delete.XXXXXX)"
  trap 'rm -f "$copy_file" "$delete_file"' RETURN
  : >"$copy_file"
  : >"$delete_file"
  while IFS= read -r path; do
    if [[ -f "$SOURCE_DIR/$path" ]]; then
      printf '%s\n' "$path" >>"$copy_file"
    elif path_deleted_in_range "$path"; then
      printf '%s\n' "$path" >>"$delete_file"
      log_line "deleted_file path=$path"
    else
      log_line "missing_source_file path=$path"
      return 1
    fi
  done <"$paths_file"

  if [[ -s "$copy_file" ]]; then
    rsync -az --files-from="$copy_file" "$SOURCE_DIR/" "$LOCAL_PLUGIN_DIR/" >>"$LOG_FILE" 2>&1
    rsync -az --files-from="$copy_file" -e "ssh -F "${SSH_CONFIG_FILE:-$HOME/.ssh/config}"" "$SOURCE_DIR/" "$STAGING_SSH_ALIAS:$STAGING_PLUGIN_DIR/" >>"$LOG_FILE" 2>&1
  fi
  if [[ -s "$delete_file" ]]; then
    while IFS= read -r path; do
      rm -f -- "$LOCAL_PLUGIN_DIR/$path" >>"$LOG_FILE" 2>&1
      local escaped
      escaped="$(printf '%q' "$STAGING_PLUGIN_DIR/$path")"
      ssh -F "$HOME/.ssh/config" "$STAGING_SSH_ALIAS" "rm -f -- ~/$escaped" >>"$LOG_FILE" 2>&1
    done <"$delete_file"
  fi
  ssh -F "$HOME/.ssh/config" "$STAGING_SSH_ALIAS" "find ~/$STAGING_PLUGIN_DIR -type d -exec chmod 755 {} + && find ~/$STAGING_PLUGIN_DIR -type f -exec chmod 644 {} +" >>"$LOG_FILE" 2>&1

  local expected local_hash staging_hash
  for file in ${SENTINEL_FILES:-${PLUGIN_MAIN_FILE:-}}; do
    if grep -qx -- "$file" "$delete_file"; then
      # A deleted sentinel must be absent on both destinations.
      if [[ -e "$LOCAL_PLUGIN_DIR/$file" ]] || ssh -F "$HOME/.ssh/config" "$STAGING_SSH_ALIAS" "test -e ~/$STAGING_PLUGIN_DIR/$file" >>"$LOG_FILE" 2>&1; then
        log_line "deleted_sentinel_still_present file=$file"
        return 1
      fi
      continue
    fi
    expected="$(sha256sum "$SOURCE_DIR/$file" | awk '{print $1}')"
    local_hash="$(sha256sum "$LOCAL_PLUGIN_DIR/$file" | awk '{print $1}')"
    staging_hash="$(ssh -F "$HOME/.ssh/config" "$STAGING_SSH_ALIAS" "sha256sum ~/$STAGING_PLUGIN_DIR/$file" | awk '{print $1}')"
    if [[ "$expected" != "$local_hash" || "$expected" != "$staging_hash" ]]; then
      log_line "hash_mismatch file=$file expected=$expected local=$local_hash staging=$staging_hash"
      return 1
    fi
  done
}

sync_master() {
  if [[ -z "${MASTER_SOURCE_DIR:-}" || -z "${MASTER_SHA:-}" || -z "${PLUGIN_MAIN_FILE:-}" || ! -f "$MASTER_SOURCE_DIR/${PLUGIN_MAIN_FILE}" ]]; then
    log_line "missing_master_source"
    return 1
  fi

  rsync -az --delete --exclude '.git' --exclude 'node_modules' "$MASTER_SOURCE_DIR/" "$ORIGINAL_LOCAL_PLUGIN_DIR/" >>"$LOG_FILE" 2>&1
  rsync -az --delete --exclude '.git' --exclude 'node_modules' -e "ssh -F "${SSH_CONFIG_FILE:-$HOME/.ssh/config}"" "$MASTER_SOURCE_DIR/" "$ORIGINAL_SSH_ALIAS:$ORIGINAL_PLUGIN_DIR/" >>"$LOG_FILE" 2>&1
  ssh -F "$HOME/.ssh/config" "$ORIGINAL_SSH_ALIAS" "find ~/$ORIGINAL_PLUGIN_DIR -type d -exec chmod 755 {} + && find ~/$ORIGINAL_PLUGIN_DIR -type f -exec chmod 644 {} +" >>"$LOG_FILE" 2>&1

  local expected local_hash original_hash
  for file in ${SENTINEL_FILES:-${PLUGIN_MAIN_FILE:-}}; do
    expected="$(sha256sum "$MASTER_SOURCE_DIR/$file" | awk '{print $1}')"
    local_hash="$(sha256sum "$ORIGINAL_LOCAL_PLUGIN_DIR/$file" | awk '{print $1}')"
    original_hash="$(ssh -F "$HOME/.ssh/config" "$ORIGINAL_SSH_ALIAS" "sha256sum ~/$ORIGINAL_PLUGIN_DIR/$file" | awk '{print $1}')"
    if [[ "$expected" != "$local_hash" || "$expected" != "$original_hash" ]]; then
      log_line "master_hash_mismatch file=$file expected=$expected local_original=$local_hash remote_main=$original_hash"
      return 1
    fi
  done
}

synced_any=0
if [[ "$head_sha" != "$last_sha" ]]; then
  if sync_paths; then
    printf '%s' "$head_sha" >"$LAST_SHA_FILE"
    log_line "synced branch=$ACTIVE_BRANCH sha=$head_sha"
    synced_any=1
  else
    record_failure "sync_failed"
  fi
fi

if [[ "${MASTER_SHA:-}" != "$master_last_sha" ]]; then
  if sync_master; then
    printf '%s' "$MASTER_SHA" >"$MASTER_LAST_SHA_FILE"
    log_line "synced master sha=$MASTER_SHA"
    synced_any=1
  else
    record_failure "master_sync_failed"
  fi
fi

if [[ "$synced_any" == "1" ]]; then
  printf '0' >"$FAILURE_FILE"
  log "synced" "{\"branch\":\"$ACTIVE_BRANCH\",\"sha\":\"$head_sha\",\"master_sha\":\"${MASTER_SHA:-}\"}"
  silent "synced" "{\"branch\":\"$ACTIVE_BRANCH\",\"sha\":\"$head_sha\",\"master_sha\":\"${MASTER_SHA:-}\"}"
  exit 0
fi

record_failure "sync_failed"
