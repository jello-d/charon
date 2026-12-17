#!/bin/sh
# wake.t - the first pass after a suspend re-tests the mount's freshness.
#
# A long-lived mount carried through suspends is the suspected cause of a
# listing that went stale for days, and the daily audit can be most of a
# day late. The freshness record stores the suspend count it was measured
# at; a pass that finds the count moved tests again (with --heal: it holds
# the sync lock) before running unison. No record means no test (a pass
# must never start writing to the remote on its own), and nothing happens
# when the kernel cannot say, or for a source charon does not mount.
. "$(dirname "$0")/harness_lib"
harness_init wake

export CHARON_LIBEXEC=$T/libexec
export CHARON_LIB=$HERE/lib
export CHARON_LIB_ONLY=1
export HOME=$T
export CHARON_CONFIG=$T/cfg
export CHARON_STATE=$T/state
export CHARON_TRAITS_DIR=$T/st
export UNISON_DIR=$T/uni
export CHARON_SUSPEND_STATS=$T/stats
mkdir -p "$T/bin" "$T/libexec" "$T/cfg/profiles.d" "$T/cfg/sources.d" \
         "$T/state/freshness" "$T/st" "$T/uni" "$T/stats"
PATH="$T/bin:$PATH"

cat > "$T/libexec/charon-source" <<EOF
#!/bin/sh
echo "\$*" >> "$T/calls"
case "\$1" in provider) echo "\${STUB_PROVIDER:-rclone}" ;; esac
exit 0
EOF
printf '#!/bin/sh\nexit 0\n' > "$T/bin/systemctl"
for s in "$T/libexec/charon-source" "$T/bin/systemctl"; do
  chmod +x "$s"
  [ -x "$s" ] || fail "harness: stub $s is not executable"
done
printf 'PROVIDER=rclone\nREMOTE=gd\nMOUNT=%s\nCACHE_ROOT=%s\n' \
  "$T/mnt" "$T/cache" > "$T/cfg/sources.d/gd.conf"
printf 'SOURCE=gd:Docs\n' > "$T/cfg/profiles.d/docs.conf"

# shellcheck disable=SC1090
. "$HERE/libexec/charon-sync"

REC=$T/state/freshness/gd
_stats() { echo "$1" > "$T/stats/success"; echo "$2" > "$T/stats/fail"; }
_rec() {   # [SUSPENDS value, or "none" for a record without the key]
  printf 'CHECKED=1\nRESULT=fresh\nDELAY=9\nDETAIL=\n' > "$REC"
  [ "$1" = none ] || printf 'SUSPENDS=%s\n' "$1" >> "$REC"
}
_tested() { grep -q '^freshness gd --heal$' "$T/calls"; }
_run() { : > "$T/calls"; freshness_after_wake gd > "$T/out" 2>&1; }
_n=0

# --- 1. no record yet: no test (the daily audit makes the first) ---
rm -f "$REC"; _stats 3 2; _run
_tested && fail "a pass tested freshness with no record; passes must not" \
  "start writing to the remote on their own" || :
_n=$((_n + 1))

# --- 2. no suspend since the last test: no test ---
_rec 5; _stats 3 2; _run
_tested && fail "tested with no suspend since the last test" || :
_n=$((_n + 1))

# --- 3. a suspend since (success or fail): test, allowed to heal ---
_rec 5; _stats 4 2; _run
_tested || fail "a suspend since the last test did not trigger one:" \
  "$(cat "$T/calls")"
grep -q 'has suspended since' "$T/out" \
  || fail "the re-test was not announced: $(cat "$T/out")"
_rec 5; _stats 3 3; _run
_tested || fail "a FAILED suspend attempt did not trigger a test"
_n=$((_n + 1))

# --- 4. a record from before SUSPENDS was kept: test once ---
_rec none; _stats 3 2; _run
_tested || fail "an old record without SUSPENDS did not trigger a test"
_n=$((_n + 1))

# --- 5. the kernel cannot say: nothing ---
_rec 5; rm -f "$T/stats/success" "$T/stats/fail"; _run
_tested && fail "tested with no suspend_stats to compare" || :
_n=$((_n + 1))

# --- 6. a source charon does not mount: nothing ---
_rec 5; _stats 4 2
: > "$T/calls"
STUB_PROVIDER=none freshness_after_wake gd > "$T/out" 2>&1
_tested && fail "tested a PROVIDER=none source" || :
_n=$((_n + 1))

# --- 7. the wiring: a pass tests after the gate says GO, never after NO ---
_rec 5; _stats 4 2
gate_profile() { return "$STUB_GATE"; }
run_unison_guarded() { return 0; }
: > "$T/calls"
STUB_GATE=75 run_sync_profile docs > "$T/out" 2>&1 || :
_tested && fail "a pass the gate refused still tested freshness" || :
: > "$T/calls"
STUB_GATE=0 run_sync_profile docs > "$T/out" 2>&1 || :
_tested || fail "a pass the gate allowed did not test freshness after a" \
  "suspend: $(cat "$T/calls") / $(cat "$T/out")"
_n=$((_n + 1))

pass "$_n cases"
