#!/usr/bin/env bash
#
# Fails when a tracked file names mempool.space outside an explicit allowlist.
#
# HQ CLAUDE.md, rules "Never call mempool.space from shipping code" and "No
# mainnet dependency on mempool.space, in any of our products". Every repo of
# the family carries this script verbatim (canonical copy:
# ordpool HQ scripts/check-mempool-space.sh) plus its own allowlist and runs
# both in CI. A repo never edits its copy; a change goes to the canonical copy
# first and is then copied to every repo.
#
# Allowlist: scripts/mempool-space-allowlist.txt, one entry per line,
#   <path>|<the exact line, leading and trailing whitespace trimmed>|<reason>
# Lines starting with # and empty lines are ignored. An entry names one line
# of one file, never a directory, a glob or a pattern, so a new hit always
# fails, even in a file that already has entries. Line numbers are not part of
# an entry: an edit elsewhere in the file does not move it.
#
# The script also fails when an entry no longer matches any hit (stale entry)
# and when a line carries the host Leather's enterprise instance runs on,
# which no allowlist entry can permit.
#
# Usage: scripts/check-mempool-space.sh [repo-root]   (default: this repo)
#        scripts/check-mempool-space.sh --self-test
# Exit: 0 clean, 1 violation, 2 usage or tool error.

set -euo pipefail

SELF_NAME="check-mempool-space.sh"
ALLOW_REL="scripts/mempool-space-allowlist.txt"
# Assembled from parts so this script does not match itself.
HOST_RE='mempool[.]space'
ENTERPRISE="leather.""mempool.space"

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

check() {
  local root="$1"
  local allow="$root/$ALLOW_REL"
  local status=0 rc hits

  set +e
  hits="$(git -C "$root" grep -n -I -i -E -e "$HOST_RE" -- . \
    ":(exclude)scripts/$SELF_NAME" ":(exclude)$ALLOW_REL" 2>&1)"
  rc=$?
  set -e
  if [ "$rc" -gt 1 ]; then
    echo "git grep failed ($rc): $hits" >&2
    return 2
  fi

  # Allowlist into two parallel arrays: key "path|line" and a used flag.
  local -a keys=() used=()
  if [ -f "$allow" ]; then
    local entry path line reason n=0
    while IFS= read -r entry || [ -n "$entry" ]; do
      n=$((n + 1))
      case "$entry" in ''|'#'*) continue ;; esac
      path="${entry%%|*}"
      reason="${entry##*|}"
      line="${entry#*|}"
      line="${line%|*}"
      if [ -z "$path" ] || [ -z "$line" ] || [ -z "$reason" ] || [ "$path" = "$entry" ] || [ "$line" = "$reason" ]; then
        echo "$ALLOW_REL:$n: needs <path>|<line>|<reason>: $entry" >&2
        status=1
        continue
      fi
      keys+=("$path|$(trim "$line")")
      used+=(0)
    done < "$allow"
  fi

  if [ "$rc" -eq 0 ]; then
    local hit file rest text key i found
    while IFS= read -r hit; do
      file="${hit%%:*}"
      rest="${hit#*:}"
      text="$(trim "${rest#*:}")"
      if printf '%s' "$text" | grep -qiF -e "$ENTERPRISE"; then
        echo "enterprise host, never allowed: $hit" >&2
        status=1
        continue
      fi
      key="$file|$text"
      found=0
      for i in "${!keys[@]}"; do
        if [ "${keys[$i]}" = "$key" ]; then
          used[$i]=1
          found=1
        fi
      done
      if [ "$found" -eq 0 ]; then
        echo "not in $ALLOW_REL: $hit" >&2
        status=1
      fi
    done <<< "$hits"
  fi

  local i
  for i in "${!keys[@]}"; do
    if [ "${used[$i]}" -eq 0 ]; then
      echo "stale entry in $ALLOW_REL (matches no line): ${keys[$i]}" >&2
      status=1
    fi
  done

  if [ "$status" -eq 0 ]; then
    echo "mempool.space: every hit is allowlisted (${#keys[@]} entries)."
  fi
  return "$status"
}

self_test() {
  local tmp script fails=0
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  script="$(cd "$(dirname "$0")" && pwd)/$SELF_NAME"

  run_case() {
    local name="$1" want="$2" got
    set +e
    "$script" "$tmp/repo" >/dev/null 2>&1
    got=$?
    set -e
    if [ "$got" -ne "$want" ]; then
      echo "self-test FAIL: $name: exit $got, want $want" >&2
      fails=$((fails + 1))
    else
      echo "self-test ok: $name"
    fi
  }

  mkdir -p "$tmp/repo/scripts" "$tmp/repo/src"
  git -C "$tmp/repo" init -q
  printf 'const a = 1;\n' > "$tmp/repo/src/a.ts"
  git -C "$tmp/repo" add -A
  run_case "no hit" 0

  printf 'const url = "https://mempool.space/api";\n' > "$tmp/repo/src/a.ts"
  git -C "$tmp/repo" add -A
  run_case "new hit without entry" 1

  printf 'src/a.ts|const url = "https://mempool.space/api";|fixture provenance\n' > "$tmp/repo/$ALLOW_REL"
  git -C "$tmp/repo" add -A
  run_case "hit with exact entry" 0

  printf 'const url = "https://mempool.space/api";\nconst b = "https://MEMPOOL.SPACE/x";\n' > "$tmp/repo/src/a.ts"
  git -C "$tmp/repo" add -A
  run_case "second hit in an allowlisted file, case-insensitive" 1

  printf 'const a = 1;\n' > "$tmp/repo/src/a.ts"
  git -C "$tmp/repo" add -A
  run_case "stale entry" 1

  printf 'src/a.ts|const url = "https://mempool.space/api";\n' > "$tmp/repo/$ALLOW_REL"
  printf 'const url = "https://mempool.space/api";\n' > "$tmp/repo/src/a.ts"
  git -C "$tmp/repo" add -A
  run_case "entry without reason" 1

  printf 'src/a.ts|const u = "https://%s/api";|no reason is enough\n' "$ENTERPRISE" > "$tmp/repo/$ALLOW_REL"
  printf 'const u = "https://%s/api";\n' "$ENTERPRISE" > "$tmp/repo/src/a.ts"
  git -C "$tmp/repo" add -A
  run_case "enterprise host even with entry" 1

  rm -f "$tmp/repo/$ALLOW_REL"
  printf 'x\n' > "$tmp/repo/src/a.ts"
  printf 'see mempool.space\n' > "$tmp/repo/untracked.md"
  run_case "untracked file is ignored" 0

  [ "$fails" -eq 0 ]
}

case "${1:-}" in
  --self-test) self_test ;;
  -*) echo "usage: $0 [repo-root] | --self-test" >&2; exit 2 ;;
  *) check "${1:-$(cd "$(dirname "$0")/.." && pwd)}" ;;
esac
