#!/usr/bin/env bash
# fake gc — a test double for the one Dart transport test (test/transport_test.dart),
# placed first on PATH as `gc`. NOT for production. It implements exactly these verbs of
# the `gc` command lines that SubprocessGcClient (packages/gc_client) runs:
#
#   bd show <id>... --json -> records `bd show <ids> --json`. With one id, prints
#                             $GC_FIXTURES/<id>.json as is (exit 1 if absent). With
#                             several, prints one JSON array of the rows their files
#                             hold, in the order asked, leaving out an id with no
#                             file. A show file is gc bd show's answer for one id: a
#                             one-element array, `[` alone on its first line and `]`
#                             alone on its last, so the rows between splice.
#   bd create ...          -> records the invocation, prints {"id":"$FAKE_GC_CREATE_ID"}
#                             (fx-new-1 unset); exit 1 when $FAKE_GC_FAIL_CREATE is set
#   bd update <id> ...     -> records the invocation to $FAKE_GC_LOG, exit 0
#                             (exit 1 when <id> is $FAKE_GC_FAIL_UPDATE: a store refusing the write)
#   mail send <...>        -> records the invocation to $FAKE_GC_LOG, exit 0
#   bd search <q> ...      -> records it; prints $GC_FIXTURES/search-<q>.json, or `[]`
#                             when absent; with search-<q>.fail present, prints that
#                             file to stderr and exits 1 (a store that cannot answer)
#   bd dep list <id> ...   -> records it; prints $GC_FIXTURES/deps-<id>.json, or `[]`
#                             when absent; with deps-<id>.fail present, prints that
#                             file to stderr and exits 1
#   ready ... --status <s> ... --metadata-field gc.root_bead_id=<id> ...
#                          -> records it; prints $GC_FIXTURES/ready-<id>-<s>.json, or
#                             `[]` when absent; with ready-<id>-<s>.fail present,
#                             prints that file to stderr and exits 1
#   convoy status <id> --json
#                          -> records `convoy status <id>`; prints $GC_FIXTURES/convoy-<id>.json
#                             (exit 1 with a message if absent)
#   sling <args...>        -> records `sling <args>`, exits ${FAKE_GC_SLING_RC:-0}
#
# Every other subcommand is a silent success, so an unrelated `gc` call never
# derails a test. Written for bash 3.2.
set -u

_log() { [ -n "${FAKE_GC_LOG:-}" ] && printf '%s\n' "$*" >> "$FAKE_GC_LOG"; return 0; }

# _serve <name> <missing>: fails with $GC_FIXTURES/<name>.fail on stderr when it exists,
# else prints $GC_FIXTURES/<name>.json, or <missing> when that is absent.
_serve() {
  if [ -f "${GC_FIXTURES:-.}/$1.fail" ]; then cat "${GC_FIXTURES:-.}/$1.fail" >&2; exit 1; fi
  if [ -f "${GC_FIXTURES:-.}/$1.json" ]; then cat "${GC_FIXTURES:-.}/$1.json"; exit 0; fi
  printf '%s\n' "$2"
  exit 0
}

sub="${1:-}"; verb="${2:-}"
if [ "$sub" = sling ]; then
  shift
  _log "sling $*"
  exit "${FAKE_GC_SLING_RC:-0}"
fi
if [ "$sub" = ready ]; then
  _log "$*"
  shift
  root=""; status=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --status) shift; status="${1:-}" ;;
      --metadata-field) shift; case "${1:-}" in gc.root_bead_id=*) root="${1#gc.root_bead_id=}";; esac ;;
    esac
    shift
  done
  _serve "ready-$root-$status" '[]'
fi
case "$sub $verb" in
  "bd show")
    shift 2
    _log "bd show $*"
    ids=""; n=0
    for arg in "$@"; do
      case "$arg" in -*) ;; *) ids="$ids $arg"; n=$((n + 1)) ;; esac
    done
    if [ "$n" -le 1 ]; then
      id="${ids# }"
      f="${GC_FIXTURES:-.}/$id.json"
      if [ -f "$f" ]; then cat "$f"; exit 0; fi
      printf 'fake-gc: no fixture for bead %s (looked in %s)\n' "$id" "$f" >&2
      exit 1
    fi
    printf '[\n'
    sep=""
    for id in $ids; do
      f="${GC_FIXTURES:-.}/$id.json"
      [ -f "$f" ] || continue
      [ -n "$sep" ] && printf ',\n'
      sed '1d;$d' "$f"
      sep=1
    done
    printf ']\n'
    exit 0
    ;;
  "bd update")
    shift 2
    _log "bd update $*"
    [ -n "${FAKE_GC_FAIL_UPDATE:-}" ] && [ "${1:-}" = "$FAKE_GC_FAIL_UPDATE" ] && exit 1
    exit 0
    ;;
  "bd create")
    shift 2
    _log "bd create $*"
    [ -n "${FAKE_GC_FAIL_CREATE:-}" ] && exit 1
    printf '{"id":"%s","title":"created"}\n' "${FAKE_GC_CREATE_ID:-fx-new-1}"
    exit 0
    ;;
  "mail send")
    shift 2
    _log "mail send $*"
    exit 0
    ;;
  "bd search")
    q="${3:-}"
    _log "bd search $q"
    if [ -f "${GC_FIXTURES:-.}/search-$q.fail" ]; then cat "${GC_FIXTURES:-.}/search-$q.fail" >&2; exit 1; fi
    if [ -f "${GC_FIXTURES:-.}/search-$q.json" ]; then cat "${GC_FIXTURES:-.}/search-$q.json"; exit 0; fi
    printf '[]\n'
    exit 0
    ;;
  "bd dep")
    [ "${3:-}" = list ] || exit 0
    _log "$*"
    _serve "deps-${4:-}" '[]'
    ;;
  "convoy status")
    id="${3:-}"
    _log "convoy status $id"
    f="${GC_FIXTURES:-.}/convoy-$id.json"
    if [ -f "$f" ]; then cat "$f"; exit 0; fi
    printf 'fake-gc: no fixture for convoy %s (looked in %s)\n' "$id" "$f" >&2
    exit 1
    ;;
  *)
    exit 0
    ;;
esac
