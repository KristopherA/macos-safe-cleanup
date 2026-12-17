#!/usr/bin/env bats
# Fixture tests: the script runs on a copy of fixtures/home and fixtures/tmpdir
# inside a mktemp folder. Nothing outside that folder is read for cleanup or changed.
setup() {
  PROJ="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORK="$(mktemp -d)"
  STATE="$(mktemp -d)"
  cp -R "$PROJ/fixtures/home" "$WORK/home"
  cp -R "$PROJ/fixtures/tmpdir" "$WORK/tmp"
  mkdir -p "$WORK/outside"
  echo keep > "$WORK/outside/secret.txt"
  ln -s "$WORK/outside" "$WORK/home/Library/Caches/link-out"
  ln -s "$WORK/outside/secret.txt" "$WORK/home/Library/Caches/link-file"
  H="$WORK/home"; T="$WORK/tmp"
  touch -t 202001010000 "$H/Library/Logs/old.log" "$H/Library/Logs/ExampleApp/old2.log" "$H/Library/Logs/History" "$T/old.tmp"
  export HOME="$H" TMPDIR="$T" PATH="$PROJ/tests/stubs:$PATH"
  S="$PROJ/macos-safe-cleanup.sh"
}
teardown() { chmod -R u+w "$WORK" 2>/dev/null || true; rm -rf "$WORK" "$STATE"; }

snapshot() { (cd "$WORK" && find . -printf '%y %p -> %l\n' | sort; find . -type f -exec sha256sum {} + | sort); }
listing() { sed -n '/^ITEMS/,/^SUMMARY/p' "$WORK/log.txt" | grep -E '^(WOULD REMOVE|REMOVED|SKIPPED|KEPT|FAILED) ' | sed "s#$WORK#W#g"; }
paths() { listing | grep -E "^$1 " | sed -E 's/^[A-Z ]*[A-Z] +[0-9]+ +//; s/ \([^)]*\)$//' | sort; }

@test "dry run is the default and changes nothing" {
  snapshot > "$STATE/before"
  run "$S" --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  grep -q '^Mode: DRY-RUN' "$WORK/log.txt"
  grep -q '^Level: safe' "$WORK/log.txt"
  snapshot | grep -v 'log.txt' > "$STATE/after"
  diff "$STATE/before" "$STATE/after"
  ! grep -q '^REMOVED' "$WORK/log.txt"
  grep -q '^WOULD REMOVE' "$WORK/log.txt"
}

@test "dry run lists caches, old logs and old temp files only" {
  run "$S" --dry-run --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  listing > "$STATE/l"
  grep -q "WOULD REMOVE .*W/home/Library/Caches/com.example.app (cache)" "$STATE/l"
  grep -q "WOULD REMOVE .*W/home/Library/Logs/old.log (log)" "$STATE/l"
  grep -q "WOULD REMOVE .*W/tmp/old.tmp (temp)" "$STATE/l"
  grep -q "KEPT .*W/home/Library/Logs/new.log (log file not older than 30 days)" "$STATE/l"
  grep -q "KEPT .*W/tmp/new.tmp (temp file not older than 7 days)" "$STATE/l"
  grep -q "KEPT .*W/home/Library/Caches/Homebrew (developer cache, broad level only)" "$STATE/l"
  grep -q "SKIPPED .*W/home/Library/Caches/link-out (symbolic link)" "$STATE/l"
  grep -q "SKIPPED .*W/home/Library/Caches/link-file (symbolic link)" "$STATE/l"
  ! grep '^WOULD REMOVE' "$STATE/l" | grep -Eqi 'keychain|bookmarks|cookies|history|Documents|Desktop|Downloads|npm|DerivedData'
}

@test "--apply safe removes only what the dry run listed, deny-list items and links stay" {
  run "$S" --dry-run --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  listing > /dev/null
  paths "WOULD REMOVE" > "$STATE/would"
  run "$S" --apply --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  paths "REMOVED" > "$STATE/removed"
  diff "$STATE/would" "$STATE/removed"
  [ ! -e "$H/Library/Caches/com.example.app" ]
  [ ! -e "$H/Library/Caches/top.cache" ]
  [ ! -e "$H/Library/Logs/old.log" ]
  [ ! -e "$H/Library/Logs/ExampleApp/old2.log" ]
  [ ! -e "$T/old.tmp" ]
  for p in Library/Logs/new.log Library/Caches/Homebrew/bottle.tar Library/Caches/pip/wheel.whl \
           Library/Caches/Bookmarks Library/Caches/Cookies/c Library/Logs/History \
           Library/Keychains/login.keychain-db "Library/Application Support/Example/state" \
           Library/Preferences/com.example.plist Library/Containers/data "Library/Group Containers/data" \
           Library/Safari/Bookmarks.plist Library/Mail/msg Library/Messages/chat "Library/Mobile Documents/doc" \
           Documents/file.txt Desktop/file.txt Downloads/file.txt Pictures/file.txt Movies/file.txt Music/file.txt \
           .ssh/id_example .gnupg/pubring .npm/_cacache/index Library/Developer/Xcode/DerivedData/Example-abc/out.o \
           old-downloads/a.zip; do
    [ -e "$H/$p" ] || { echo "missing: $p"; false; }
  done
  [ -e "$T/new.tmp" ]
  [ -L "$H/Library/Caches/link-out" ]
  [ -f "$WORK/outside/secret.txt" ]
}

@test "--apply broad removes developer caches and all logs, deny-list items stay" {
  run "$S" --apply --level broad --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  [ ! -e "$H/Library/Caches/Homebrew" ]
  [ ! -e "$H/Library/Caches/pip" ]
  [ ! -e "$H/.npm/_cacache/index" ]
  [ ! -e "$H/Library/Developer/Xcode/DerivedData/Example-abc" ]
  [ ! -e "$H/Library/Logs/new.log" ]
  [ -e "$H/Library/Caches/Bookmarks" ]
  [ -e "$H/Library/Logs/History" ]
  [ -e "$H/Library/Keychains/login.keychain-db" ]
  [ -e "$H/Documents/file.txt" ]
  [ -f "$WORK/outside/secret.txt" ]
  [ -L "$H/Library/Caches/link-out" ]
}

@test "broad dry run changes nothing" {
  snapshot > "$STATE/before"
  run "$S" --level broad --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  grep -q '^Level: broad' "$WORK/log.txt"
  snapshot | grep -v 'log.txt' > "$STATE/after"
  diff "$STATE/before" "$STATE/after"
}

@test "deny-list check ignores case" {
  mv "$H/Library/Caches/Bookmarks" "$H/Library/Caches/BOOKMARKS"
  mkdir "$H/Library/Caches/LOGIN DATA" && echo x > "$H/Library/Caches/LOGIN DATA/x"
  run "$S" --apply --level broad --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  [ -e "$H/Library/Caches/BOOKMARKS" ]
  [ -e "$H/Library/Caches/LOGIN DATA/x" ]
}

@test "extra paths: allowed extra is cleaned, denied, absolute and .. paths are refused" {
  printf 'EXTRA_SAFE_PATHS=old-downloads\n' > "$WORK/c.conf"
  run "$S" --apply --config "$WORK/c.conf" --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  [ ! -e "$H/old-downloads/a.zip" ]
  [ -d "$H/old-downloads" ]
  for bad in Documents Library/Keychains /etc ../outside 'Library/../Documents'; do
    printf 'EXTRA_SAFE_PATHS=%s\n' "$bad" > "$WORK/c.conf"
    snapshot > "$STATE/before"
    run "$S" --apply --config "$WORK/c.conf" --log "$WORK/log.txt"
    [ "$status" -eq 2 ] || { echo "not refused: $bad"; false; }
    snapshot > "$STATE/after"
    diff "$STATE/before" "$STATE/after"
  done
  [ -e "$H/Documents/file.txt" ]
}

@test "an extra path through a symbolic link out of the home folder is refused" {
  printf 'EXTRA_SAFE_PATHS=Library/Caches/link-out\n' > "$WORK/c.conf"
  run "$S" --apply --config "$WORK/c.conf" --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  [ -f "$WORK/outside/secret.txt" ]
  printf 'EXTRA_SAFE_PATHS=Library/Caches/link-out/secret.txt\n' > "$WORK/c.conf"
  run "$S" --apply --config "$WORK/c.conf" --log "$WORK/log.txt"
  [ "$status" -eq 2 ]
  [ -f "$WORK/outside/secret.txt" ]
}

@test "root is refused" {
  snapshot > "$STATE/before"
  run env MSC_STUB_UID=0 "$S" --apply --log "$WORK/log.txt"
  [ "$status" -eq 2 ]
  snapshot > "$STATE/after"
  diff "$STATE/before" "$STATE/after"
}

@test "bad input and unknown config keys are refused" {
  run "$S" --level huge --log "$WORK/log.txt"
  [ "$status" -eq 2 ]
  run "$S" --bogus --log "$WORK/log.txt"
  [ "$status" -eq 2 ]
  printf 'DENY_LIST=\n' > "$WORK/c.conf"
  run "$S" --config "$WORK/c.conf" --log "$WORK/log.txt"
  [ "$status" -eq 2 ]
  printf 'OLD_DAYS=abc\n' > "$WORK/c.conf"
  run "$S" --config "$WORK/c.conf" --log "$WORK/log.txt"
  [ "$status" -eq 2 ]
}

@test "a failed removal in --apply mode exits 3" {
  [ "$(id -u)" != 0 ] || skip "runs only as a non-root user"
  mkdir "$H/Library/Caches/locked" && echo x > "$H/Library/Caches/locked/f"
  chmod 555 "$H/Library/Caches/locked"
  run "$S" --apply --log "$WORK/log.txt"
  [ "$status" -eq 3 ]
  grep -q '^FAILED' "$WORK/log.txt"
}

@test "the deny list is hard-coded in the script, and the log is plain ASCII" {
  grep -q "library/keychains" "$S"
  grep -q "DENY_NAMES=" "$S"
  ! grep -Eq 'DENY_(DIRS|NAMES)=.*\$' "$S"
  run "$S" --log "$WORK/log.txt"
  [ "$status" -eq 0 ]
  ! grep -q '[^ -~]' "$WORK/log.txt"
  grep -q '^SUMMARY' "$WORK/log.txt"
}
