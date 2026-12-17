#!/bin/sh
# seedfresh.t - no seed from a source whose mount is behind the remote.
#
# The seed copies from the remote's API; the passes compare the cache with
# the MOUNT. A seed against a mount that has not seen a file yet hands the
# next pass a file it then tries to upload over the remote's own copy, and
# the pass wedges (manifold, 2026-11-16). So a seed tests freshness first:
# stale skips the seed (with a warning, rc 0: seeding is an optimisation),
# fresh and untestable seed, the test runs once per source per process, and
# the heal (a mount restart) never happens while the seed holds the lock.
. "$(dirname "$0")/harness_lib"
harness_init seedfresh

export CHARON_LIBEXEC=$T/libexec
export CHARON_LIB=$HERE/lib
export CHARON_LIB_ONLY=1
export HOME=$T
export CHARON_CONFIG=$T/cfg
export CHARON_TRAITS_DIR=$T/st
export CHARON_STATE=$T/state
export UNISON_DIR=$T/uni
CFG=$T/cfg
mkdir -p "$T/bin" "$T/libexec" "$CFG/profiles.d" "$CFG/sources.d" \
         "$T/cache" "$T/st" "$T/uni" "$T/state"
PATH="$T/bin:$PATH"

# charon-source, stubbed: it RECORDS what it was asked, and answers the
# freshness question with $FRESH_RC (0 fresh, 1 stale, 2 untestable).
cat > "$T/libexec/charon-source" <<EOF
#!/bin/sh
echo "\$*" >> "$T/calls"
case "\$1" in
  freshness) exit \${FRESH_RC:-0} ;;
  provider)  echo rclone ;;
esac
exit 0
EOF
cat > "$T/bin/systemctl" <<EOF
#!/bin/sh
exit 0
EOF
for s in "$T/libexec/charon-source" "$T/bin/systemctl"; do
  chmod +x "$s"
  [ -x "$s" ] || fail "harness: stub $s is not executable"
done

printf 'PROVIDER=rclone\nREMOTE=gd\nMOUNT=%s\nCACHE_ROOT=%s\n' \
  "$T/mnt" "$T/cache" > "$CFG/sources.d/gd.conf"
printf 'SOURCE=gd:Media\nSEED_FULL_ORDER=20\n' > "$CFG/profiles.d/media.conf"
printf 'SOURCE=gd:Docs\nSEED_FULL_ORDER=10\n' > "$CFG/profiles.d/documents.conf"

# shellcheck disable=SC1090
. "$HERE/libexec/charon-sync"

_seeds() { grep -c '^seed ' "$T/calls" 2>/dev/null || :; }
_tests() { grep -c '^freshness ' "$T/calls" 2>/dev/null || :; }
_n=0

# --- 1. fresh: tested once for the source, then BOTH profiles seed ---
: > "$T/calls"
( FRESH_RC=0; export FRESH_RC
  seed_profile media Media && seed_profile documents Docs ) > "$T/out" 2>&1 \
  || fail "a fresh mount's seed reported failure: $(cat "$T/out")"
[ "$(_tests)" = 1 ] || fail "fresh: expected ONE freshness test for one" \
  "source, got $(_tests): $(cat "$T/calls")"
[ "$(_seeds)" = 2 ] || fail "fresh: expected both profiles seeded, got" \
  "$(_seeds): $(cat "$T/calls")"
grep -q '^freshness gd --heal$' "$T/calls" \
  || fail "fresh, lock free: the test should be allowed to heal:" \
          "$(cat "$T/calls")"
_n=$((_n + 1))

# --- 2. stale: NO seed for either profile, rc 0, and it says why ---
: > "$T/calls"
( FRESH_RC=1; export FRESH_RC
  seed_profile media Media && seed_profile documents Docs ) > "$T/out" 2>&1 \
  || fail "a stale mount turned the seed into a FAILURE; seeding is an" \
          "optimisation and the timers populate the cache: $(cat "$T/out")"
[ "$(_seeds)" = 0 ] || fail "stale: the seed ran anyway: $(cat "$T/calls")"
[ "$(_tests)" = 1 ] || fail "stale: the source was tested $(_tests) times," \
  "not once: $(cat "$T/calls")"
grep -q "NOT seeding from source 'gd'" "$T/out" \
  || fail "stale: the skip was silent: $(cat "$T/out")"
_n=$((_n + 1))

# --- 3. untestable: an absent measurement does not block the seed ---
: > "$T/calls"
( FRESH_RC=2; export FRESH_RC; seed_profile media Media ) > "$T/out" 2>&1 \
  || fail "untestable: the seed reported failure: $(cat "$T/out")"
[ "$(_seeds)" = 1 ] || fail "untestable: the seed did not run:" \
  "$(cat "$T/calls")"
_n=$((_n + 1))

# --- 4. seed-full holds the sync lock, so the test must NOT heal ---
: > "$T/calls"
( FRESH_RC=0; export FRESH_RC; seed_full ) > "$T/out" 2>&1 || :
grep -q '^freshness gd$' "$T/calls" \
  || fail "seed-full: the freshness test ran with --heal (or not at all)" \
          "while the seed holds the lock: $(cat "$T/calls")"
[ "$(_seeds)" = 2 ] || fail "seed-full: expected both profiles seeded:" \
  "$(cat "$T/calls")"
_n=$((_n + 1))

pass "$_n cases"
