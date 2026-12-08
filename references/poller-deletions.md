# Private-repo poller: file deletions

Applies only to `poller/sync-poller-private-repo.sh`. The public
poller (`poller/sync-poller.sh`) rsyncs the whole plugin tree with
`--delete`, so deletions are handled there automatically.

## The problem

The private poller syncs only the paths listed in the local JSON
sync record (`--files-from`), not the whole tree. A commit that
deletes a file, for example `includes/old-feature.php`, still lists
that path in the record — but the file no longer exists in
`SOURCE_DIR`. The old behaviour was to fail the whole sync with
`missing_source_file`, so the deleted file stayed on both test sites
forever and the poller kept failing until the failure threshold
woke someone up.

## The fix

For each recorded path, the poller now partitions it into a copy
list or a delete list:

1. File exists in `SOURCE_DIR` → copy it (rsync `--files-from`,
   local and staging).
2. File is missing **and** git reports it deleted in the synced
   range → delete it from both destinations (`rm -f` locally and
   over SSH on staging), logged as `deleted_file path=...`.
   The check is `git diff --diff-filter=D --name-only
   last_sha..head_sha -- <path>`; when there is no last SHA it
   falls back to `git log --diff-filter=D --name-only head_sha --
   <path>`. `SOURCE_DIR` must therefore be a git checkout
   containing both SHAs.
3. File is missing and git does **not** report it deleted →
   still fail the sync as `missing_source_file path=...`. A
   genuinely missing file is a real error, not a deletion.

Renames need no special handling: git reports a rename as a
deletion of the old path plus an addition of the new one, so the
old file is deleted and the new file is copied.

A deleted sentinel file (`SENTINEL_FILES` / `PLUGIN_MAIN_FILE`)
is verified by absence instead of by hash: the sync fails if it
is still present on either destination.

## Test it

With a throwaway git repo, commit a file, sync it to both
destinations, then commit a deletion of that file plus a change to
another file, record the new head with both paths, and run the
poller. Expect: the deleted file is gone from both destinations,
the changed file is updated, `failure-count` is `0`,
`last-synced-sha` advances to the new head, and the log contains
`deleted_file path=...`. A recorded path that never existed must
still fail with `missing_source_file` and sync nothing.
