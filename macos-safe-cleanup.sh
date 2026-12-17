#!/usr/bin/env bash
# macos-safe-cleanup.sh - removes user caches, old logs and old temp files of the
# user who runs it, to free disk space. The default mode is a dry run, which only
# lists what it would remove. It never removes bookmarks, passwords, keychains,
# browser profiles or user files. It cleans only the home folder of the user and
# the temp folder of the user. It does not empty the Trash.
# Usage: ./macos-safe-cleanup.sh [--dry-run | --apply] [--level safe|broad]
#                               [--config FILE] [--log FILE]
# Exit codes: 0 completed, 2 input or config error, refused path, or root,
#             3 at least one removal failed in --apply mode.
set -u
export LC_ALL=C

VERSION=0.1.0
MODE=dry-run
LEVEL=safe
CONFIG=""
LOG=./cleanup-log.txt
OLD_DAYS=30
TEMP_DAYS=7
EXTRA_SAFE_PATHS=""
EXTRA_BROAD_PATHS=""

usage() {
  cat <<'EOF'
Usage: macos-safe-cleanup.sh [--dry-run | --apply] [--level safe|broad] [--config FILE] [--log FILE]
  --dry-run      list what would be removed (default)
  --apply        remove the listed items
  --level safe   limited cleanup (default)
  --level broad  broader cleanup, also needs --apply to remove anything
  --config FILE  settings file (OLD_DAYS, TEMP_DAYS, EXTRA_SAFE_PATHS, EXTRA_BROAD_PATHS)
  --log FILE     log file (default ./cleanup-log.txt)
  --help         show this help
EOF
}

die() { printf 'macos-safe-cleanup: %s\n' "$1" >&2; exit 2; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
show() { printf '%s' "$1" | tr '\t\r\n' '???'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) MODE=dry-run ;;
    --apply) MODE=apply ;;
    --level) [ $# -ge 2 ] || die "--level needs a value"; LEVEL=$2; shift ;;
    --level=*) LEVEL=${1#--level=} ;;
    --config) [ $# -ge 2 ] || die "--config needs a file"; CONFIG=$2; shift ;;
    --log) [ $# -ge 2 ] || die "--log needs a file"; LOG=$2; shift ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done
case "$LEVEL" in safe|broad) ;; *) die "--level must be safe or broad" ;; esac

# S5: refuse to run as root.
[ "$(id -u)" != 0 ] || die "refusing to run as root"
[ -n "${HOME:-}" ] || die "HOME is not set"
case "$HOME" in /*) ;; *) die "HOME must be an absolute path" ;; esac
[ -d "$HOME" ] && [ ! -L "$HOME" ] || die "HOME is not a folder or is a symbolic link"
HOME_REAL=$(cd -P "$HOME" 2>/dev/null && pwd -P) || die "cannot read HOME"
[ "$HOME_REAL" != / ] || die "refusing HOME /"

# Config: only the four known keys. The deny list is hard-coded below; config cannot change it.
trim() { local s=$1; s=${s#"${s%%[![:space:]]*}"}; s=${s%"${s##*[![:space:]]}"}; printf '%s' "$s"; }
if [ -n "$CONFIG" ]; then
  [ -f "$CONFIG" ] && [ ! -L "$CONFIG" ] || die "config file not found or is a symbolic link: $CONFIG"
  lineno=0
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line=$(trim "$line")
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *=*) ;; *) die "config line $lineno: expected KEY=VALUE" ;; esac
    key=$(trim "${line%%=*}")
    val=$(trim "${line#*=}")
    val=${val#\"}
    val=${val%\"}
    case "$key" in
      OLD_DAYS|TEMP_DAYS)
        [[ "$val" =~ ^[0-9]{1,5}$ ]] || die "config line $lineno: $key must be a whole number"
        printf -v "$key" '%s' "$((10#$val))" ;;
      EXTRA_SAFE_PATHS|EXTRA_BROAD_PATHS) printf -v "$key" '%s' "$val" ;;
      *) die "config line $lineno: unknown key: $key" ;;
    esac
  done < "$CONFIG"
fi

# Temp folder of the user ($TMPDIR).
TMP_REAL=""
if [ -n "${TMPDIR:-}" ] && [ -d "$TMPDIR" ] && [ ! -L "$TMPDIR" ]; then
  TMP_REAL=$(cd -P "$TMPDIR" 2>/dev/null && pwd -P) || TMP_REAL=""
  if [ "$TMP_REAL" = / ] || [ "$TMP_REAL" = "$HOME_REAL" ]; then TMP_REAL=""; fi
fi

# Resolve the parent folder physically (symbolic links in the parent are followed)
# and keep the last part as it is, so that a symbolic link itself is never followed.
RP=""
resolve_parent() {
  local p=$1 parent base
  while [ "$p" != / ] && [ "${p%/}" != "$p" ]; do p=${p%/}; done
  parent=${p%/*}
  base=${p##*/}
  [ -n "$parent" ] || parent=/
  RP=""
  parent=$(cd -P "$parent" 2>/dev/null && pwd -P) || return 1
  if [ "$parent" = / ]; then RP="/$base"; else RP="$parent/$base"; fi
}
inside() { # inside PATH ROOT: PATH is ROOT or below ROOT
  [ "$1" = "$2" ] && return 0
  case "$1" in "$2"/*) return 0 ;; esac
  return 1
}
in_scope() { # in the home folder or the temp folder
  inside "$1" "$HOME_REAL" && return 0
  [ -n "$TMP_REAL" ] && inside "$1" "$TMP_REAL"
}

# S1 and S4: hard-coded deny list. The check ignores upper and lower case.
DENY_DIRS='library/keychains|library/application support|library/preferences|library/containers|library/group containers|library/safari|library/mail|library/messages|library/mobile documents|documents|desktop|downloads|pictures|movies|music|.ssh|.gnupg'
DENY_NAMES='bookmarks|bookmarks.bak|login data|cookies|history|keychain'
denied() { # denied ABS_PATH
  local rel comp d
  if inside "$1" "$HOME_REAL"; then rel=${1#"$HOME_REAL"}
  elif [ -n "$TMP_REAL" ] && inside "$1" "$TMP_REAL"; then rel=${1#"$TMP_REAL"}
  else return 0
  fi
  rel=$(lower "${rel#/}")
  local IFS=/
  for comp in $rel; do
    case "|$DENY_NAMES|" in *"|$comp|"*) return 0 ;; esac
    case "$comp" in *keychain*) return 0 ;; esac
  done
  IFS=$'\n\t '
  case "|$DENY_DIRS|" in *"|$rel|"*) return 0 ;; esac
  local oldifs=$IFS
  IFS='|'
  for d in $DENY_DIRS; do
    case "$rel" in "$d"/*) IFS=$oldifs; return 0 ;; esac
  done
  IFS=$oldifs
  return 1
}

# Allowed cleanup roots (physical paths). An item is removed only if it is below a root.
ROOTS=()
add_root() {
  resolve_parent "$1" || return 0
  in_scope "$RP" && ROOTS+=("$RP")
}
add_root "$HOME_REAL/Library/Caches"
add_root "$HOME_REAL/Library/Logs"
[ -z "$TMP_REAL" ] || ROOTS+=("$TMP_REAL")
if [ "$LEVEL" = broad ]; then
  add_root "$HOME_REAL/.npm/_cacache"
  add_root "$HOME_REAL/Library/Developer/Xcode/DerivedData"
fi
in_roots() {
  local r
  for r in "${ROOTS[@]}"; do
    [ "$1" != "$r" ] && inside "$1" "$r" && return 0
  done
  return 1
}

SCRATCH=$(dirname -- "$LOG")
LINES=$(mktemp "$SCRATCH/.msc-lines.XXXXXX") || die "cannot create a temporary file"
OUT=""
trap 'rm -f "$LINES" ${OUT:+"$OUT"}' EXIT
FAILED=0

size_kb() { local s; s=$(du -sk "$1" 2>/dev/null | awk '{print $1}'); printf '%s' "${s:-0}"; }
record() { printf '%s\t%s\t%s\t%s\n' "$1" "$(size_kb "$3")" "$3" "$4" >> "$LINES"; }
file_uid() { stat -c %u "$1" 2>/dev/null || stat -f %u "$1" 2>/dev/null; }
older_than() { [ -n "$(find "$1" -prune -mtime +"$2" -print 2>/dev/null)" ]; }
ME=$(file_uid "$HOME_REAL")  # the owner of the home folder is the user

# visit PATH RULE. Returns 0 if the item is (or, in a dry run, would be) removed.
visit() {
  local p=$1 rule=$2
  if [ -L "$p" ]; then record SKIPPED "$rule" "$p" "symbolic link"; return 1; fi
  if ! resolve_parent "$p"; then record SKIPPED "$rule" "$p" "cannot resolve the parent folder"; return 1; fi
  # S2: only inside an allowed cleanup folder, and inside the home folder or the temp folder.
  if ! in_roots "$RP" || ! in_scope "$RP"; then
    record SKIPPED "$rule" "$p" "outside the allowed cleanup folders"; return 1
  fi
  # S1 and S4: the deny list wins.
  if denied "$RP"; then record KEPT "$rule" "$p" "deny list"; return 1; fi

  case "$rule" in
    cache)
      if [ "$LEVEL" = safe ]; then
        case "$(lower "${RP#"$HOME_REAL"/}")" in
          library/caches/homebrew|library/caches/homebrew/*|library/caches/pip|library/caches/pip/*)
            record KEPT "$rule" "$p" "developer cache, broad level only"; return 1 ;;
        esac
      fi ;;
    log)
      if [ -d "$p" ]; then children "$p" log || true; return 1; fi
      [ -f "$p" ] || { record SKIPPED "$rule" "$p" "not a regular file"; return 1; }
      if [ "$LEVEL" = safe ] && ! older_than "$p" "$OLD_DAYS"; then
        record KEPT "$rule" "$p" "log file not older than $OLD_DAYS days"; return 1
      fi ;;
    temp)
      if [ -d "$p" ]; then children "$p" temp || true; return 1; fi
      [ -f "$p" ] || { record SKIPPED "$rule" "$p" "not a regular file"; return 1; }
      [ "$(file_uid "$p")" = "$ME" ] || { record KEPT "$rule" "$p" "owned by another user"; return 1; }
      older_than "$p" "$TEMP_DAYS" || { record KEPT "$rule" "$p" "temp file not older than $TEMP_DAYS days"; return 1; } ;;
    extra)
      : ;;
  esac

  if [ -d "$p" ]; then
    # A folder is one item if every item in it can be removed. Otherwise its items are listed one by one.
    if all_removable "$p" "$rule"; then
      if [ "$MODE" = dry-run ]; then record "WOULD REMOVE" "$rule" "$p" "$rule"; return 0; fi
      remove_all "$p" "$rule"
      if rmdir "$p" 2>/dev/null; then record REMOVED "$rule" "$p" "$rule"; return 0; fi
      record FAILED "$rule" "$p" "removal failed"; FAILED=1; return 1
    fi
    children "$p" "$rule" || true
    return 1
  fi
  if [ "$MODE" = dry-run ]; then record "WOULD REMOVE" "$rule" "$p" "$rule"; return 0; fi
  if rm -f -- "$p" 2>/dev/null && [ ! -e "$p" ]; then record REMOVED "$rule" "$p" "$rule"; return 0; fi
  record FAILED "$rule" "$p" "removal failed"; FAILED=1; return 1
}

# all_removable DIR RULE: true if every item in DIR can be removed (read-only check).
all_removable() {
  local d=$1 rule=$2 c
  for c in "$d"/* "$d"/.[!.]* "$d"/..?*; do
    [ -e "$c" ] || [ -L "$c" ] || continue
    can_remove "$c" "$rule" || return 1
  done
  return 0
}
can_remove() {
  local p=$1 rule=$2
  [ -L "$p" ] && return 1
  resolve_parent "$p" || return 1
  in_roots "$RP" && in_scope "$RP" || return 1
  denied "$RP" && return 1
  case "$rule" in
    cache)
      if [ "$LEVEL" = safe ]; then
        case "$(lower "${RP#"$HOME_REAL"/}")" in
          library/caches/homebrew|library/caches/homebrew/*|library/caches/pip|library/caches/pip/*) return 1 ;;
        esac
      fi ;;
    log|temp) return 1 ;;  # logs and temp files: folders are never removed
  esac
  if [ -d "$p" ]; then all_removable "$p" "$rule"; return $?; fi
  return 0
}
# remove_all DIR RULE: remove the contents of a folder that is fully removable, without log lines.
remove_all() {
  local d=$1 rule=$2 c
  for c in "$d"/* "$d"/.[!.]* "$d"/..?*; do
    [ -e "$c" ] || [ -L "$c" ] || continue
    [ -L "$c" ] && continue
    if [ -d "$c" ]; then remove_all "$c" "$rule"; rmdir "$c" 2>/dev/null || true
    else rm -f -- "$c" 2>/dev/null || true; fi
  done
}

children() { # children DIR RULE
  local d=$1 c
  for c in "$d"/* "$d"/.[!.]* "$d"/..?*; do
    [ -e "$c" ] || [ -L "$c" ] || continue
    visit "$c" "$2"
  done
}

top() { # top DIR RULE LABEL
  if [ -L "$1" ]; then record SKIPPED "$2" "$1" "symbolic link"
  elif [ -d "$1" ]; then children "$1" "$2"; fi
}
# Extra paths from the config: relative to the home folder. Absolute paths and ".." are refused.
EXTRA_OK=()
check_extra() {
  local rel=$1 part p
  [ -n "$rel" ] || return 0
  case "$rel" in /*|~*) die "refused extra path (absolute): $rel" ;; esac
  local IFS=/
  for part in $rel; do [ "$part" != .. ] || die "refused extra path (..): $rel"; done
  IFS=$'\n\t '
  p="$HOME_REAL/$rel"
  [ -L "$p" ] && { EXTRA_OK+=("$p"); return 0; }
  [ -e "$p" ] || return 0
  resolve_parent "$p" || die "cannot resolve extra path: $rel"
  inside "$RP" "$HOME_REAL" || die "refused extra path (outside the home folder): $rel"
  ! denied "$RP" || die "refused extra path (deny list): $rel"
  ROOTS+=("$RP")
  EXTRA_OK+=("$p")
}
EXTRA="$EXTRA_SAFE_PATHS"
[ "$LEVEL" = safe ] || EXTRA="$EXTRA_SAFE_PATHS:$EXTRA_BROAD_PATHS"
IFS=: read -r -a extra_list <<< "$EXTRA"
for e in "${extra_list[@]}"; do check_extra "$(trim "$e")"; done
for p in "${EXTRA_OK[@]}"; do
  if [ -L "$p" ]; then record SKIPPED extra "$p" "symbolic link"
  elif [ -d "$p" ]; then children "$p" extra
  else visit "$p" extra; fi
done

# Built-in folders. Extra paths are checked before any removal.
top "$HOME_REAL/Library/Caches" cache
top "$HOME_REAL/Library/Logs" log
[ -z "$TMP_REAL" ] || top "$TMP_REAL" temp
if [ "$LEVEL" = broad ]; then
  top "$HOME_REAL/.npm/_cacache" cache
  top "$HOME_REAL/Library/Developer/Xcode/DerivedData" cache
fi

OUT=$(mktemp "$SCRATCH/.msc-log.XXXXXX") || die "cannot create a temporary file"
{
  echo "macos-safe-cleanup log"
  echo "Script version: $VERSION"
  if [ "$MODE" = apply ]; then echo "Mode: APPLY"; else echo "Mode: DRY-RUN"; fi
  echo "Level: $LEVEL"
  echo "Home folder: $(show "$HOME_REAL")"
  echo "Temp folder: $(show "${TMP_REAL:-none}")"
  echo "Settings: OLD_DAYS=$OLD_DAYS TEMP_DAYS=$TEMP_DAYS EXTRA_SAFE_PATHS=$(show "$EXTRA_SAFE_PATHS") EXTRA_BROAD_PATHS=$(show "$EXTRA_BROAD_PATHS")"
  echo "Run time (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo
  echo "ITEMS"
  printf '%-13s %10s  %s\n' ACTION SIZE_KB "PATH (reason)"
  sort -t "$(printf '\t')" -k3,3 "$LINES" | while IFS=$'\t' read -r a s p r; do
    [ -n "$a" ] || continue
    printf '%-13s %10s  %s (%s)\n' "$a" "${s:-0}" "$(show "$p")" "$r"
  done
  echo
  echo "SUMMARY"
  for a in "WOULD REMOVE" REMOVED SKIPPED KEPT FAILED; do
    awk -F '\t' -v a="$a" '$1 == a { n++; s += $2 } END { printf "%-13s count=%d size_kb=%d\n", a, n + 0, s + 0 }' "$LINES"
  done
} | tr -c '\12\40-\176' '?' > "$OUT"

[ ! -L "$LOG" ] || die "log file is a symbolic link: $LOG"
cp "$OUT" "$LOG" || die "cannot write the log file: $LOG"
cat "$OUT"

if [ "$MODE" = apply ] && [ "$FAILED" = 1 ]; then exit 3; fi
exit 0
