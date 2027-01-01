#!/bin/sh
# Tests for scripts/install-local. The script runs for real, but every system
# command it calls (codesign, launchctl, sudo, ...) is replaced by a stub on
# PATH, and the binary, install directory and sudoers file live in a temp
# directory, so nothing on the machine changes.
# Usage: sh tests/install_local.sh (from anywhere).

set -u

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT=$ROOT/scripts/install-local
REAL_PATH=$PATH
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

failures=0
checks=0
current=

fail() { failures=$((failures + 1)); echo "  FAILED $current: $*"; }
check() { checks=$((checks + 1)); "$@" || fail "$*"; }
contains() { grep -qF -- "$2" "$1"; }
lacks() { ! grep -qF -- "$2" "$1"; }
same_file() { cmp -s "$1" "$2"; }
status_is() { [ "$status" -eq "$1" ]; }
sum_of() { shasum -a 256 "$1" | cut -d' ' -f1; }

# A stand-in for the daemon: answers --version, and when started without
# arguments records that it was started from the terminal. It is slow on
# purpose, so a test that does not wait for it fails every time.
fake_binary() { # path commit marker
    cat > "$1" <<EOF
#!/bin/sh
# $3
case "\${1:-}" in
    --version) echo "yabai-zig-v7.1.25+$2";;
    *)
        /bin/sleep 0.2
        : > "\$STATE/direct-started"
        [ ! -e "\$STATE/direct-ok" ] || : > "\$STATE/running"
        : > "\$STATE/direct-done";;
esac
EOF
    chmod 755 "$1"
}

write_stubs() {
    mkdir -p "$STUBS"

    # Signing appends a comment line, so a signed file has new bytes and a
    # signature that survives being copied, as with the real tool.
    cat > "$STUBS/codesign" <<'EOF'
#!/bin/sh
echo "codesign $*" >> "$STATE/calls"
for last in "$@"; do :; done
case "$1" in
    --force) printf '# signed: %s\n' "$4" >> "$last";;
    -dvv) sed -n 's/^# signed: /Authority=/p' "$last" | tail -n 1 >&2;;
    -d)
        id=$(sed -n 's/^# signed: //p' "$last" | tail -n 1)
        if [ -n "$id" ]; then echo "designated => identifier yabai-zig and leaf = $id"
        else echo "# designated => cdhash $(shasum -a 256 "$last" | cut -d' ' -f1)"; fi;;
esac
EOF

    cat > "$STUBS/security" <<'EOF'
#!/bin/sh
cat "$STATE/identities" 2>/dev/null
EOF

    cat > "$STUBS/launchctl" <<'EOF'
#!/bin/sh
echo "launchctl $*" >> "$STATE/calls"
case "$1" in
    print) [ -e "$STATE/service-loaded" ];;
    kickstart) [ ! -e "$STATE/service-ok" ] || : > "$STATE/running";;
esac
EOF

    cat > "$STUBS/pgrep" <<'EOF'
#!/bin/sh
[ -e "$STATE/running" ]
EOF

    cat > "$STUBS/pkill" <<'EOF'
#!/bin/sh
echo "pkill $*" >> "$STATE/calls"
rm -f "$STATE/running"
EOF

    cat > "$STUBS/visudo" <<'EOF'
#!/bin/sh
echo "visudo $*" >> "$STATE/calls"
[ ! -e "$STATE/visudo-fail" ]
EOF

    cat > "$STUBS/git" <<'EOF'
#!/bin/sh
case "$*" in
    *rev-parse*) cat "$STATE/head";;
    *status*) cat "$STATE/dirty" 2>/dev/null;;
esac
EOF

    # The script sleeps once after asking the service to start, and once more
    # after starting the daemon from the terminal. The daemon starts in the
    # background, so the second sleep waits for it to finish instead of racing it.
    cat > "$STUBS/sleep" <<'EOF'
#!/bin/sh
n=$(($(cat "$STATE/sleeps" 2>/dev/null || echo 0) + 1))
echo "$n" > "$STATE/sleeps"
[ "$n" -ge 2 ] || exit 0
i=0
while [ ! -e "$STATE/direct-done" ] && [ "$i" -lt 200 ]; do
    /bin/sleep 0.05
    i=$((i + 1))
done
EOF

    cat > "$STUBS/sudo" <<'EOF'
#!/bin/sh
echo "sudo $*" >> "$STATE/calls"
exec "$@"
EOF

    chmod 755 "$STUBS"/*
}

# Fresh sandbox: a build at commit aaaaaaa matching the checkout, an older
# ad-hoc binary installed, a sudoers rule pinned to it, and a loaded service
# that is able to start the daemon.
setup() {
    current=$1
    CASE=$WORK/$1
    STATE=$CASE/state
    STUBS=$CASE/stubs
    DEST=$CASE/dest
    BUILD=$CASE/build/yabai-zig
    SUDOERS=$CASE/sudoers.d/yabai-zig
    mkdir -p "$STATE" "$DEST" "$CASE/build" "$CASE/sudoers.d"
    export STATE
    write_stubs

    fake_binary "$BUILD" aaaaaaa "new build"
    fake_binary "$DEST/yabai-zig" 0000000 "old build"
    OLD_SUM=$(sum_of "$DEST/yabai-zig")
    printf '# keep this comment\nme ALL=(root) NOPASSWD: sha256:%s %s --load-sa\n' "$OLD_SUM" "$DEST/yabai-zig" > "$SUDOERS"

    echo aaaaaaa > "$STATE/head"
    : > "$STATE/calls"
    : > "$STATE/service-loaded"
    : > "$STATE/service-ok"
    : > "$STATE/running"
}

run() {
    rm -f "$STATE/sleeps"
    PATH="$STUBS:$REAL_PATH" \
    YABAI_ZIG_BUILD="$BUILD" YABAI_ZIG_SUDOERS="$SUDOERS" YABAI_ZIG_START_WAIT=0 \
    YABAI_ZIG_SIGN_IDENTITY="${IDENTITY_ENV:-}" \
        sh "$SCRIPT" "$@" > "$CASE/out" 2>&1
    status=$?
}

setup installs_signs_and_restarts
run --dest "$DEST" --identity "Test ID"
check status_is 0
check same_file "$BUILD" "$DEST/yabai-zig"
check contains "$DEST/yabai-zig" "# signed: Test ID"
check contains "$SUDOERS" "sha256:$(sum_of "$BUILD") $DEST/yabai-zig --load-sa"
check lacks "$SUDOERS" "$OLD_SUM"
check contains "$SUDOERS" "# keep this comment"
check contains "$STATE/calls" "pkill -x yabai-zig"
check contains "$STATE/calls" "launchctl kickstart -k gui/$(id -u)/com.fakebizprez.yabai-zig"
check contains "$CASE/out" "the service is running the new build"
check test ! -e "$STATE/direct-started"

setup reuses_the_installed_identity
printf '# signed: Corp ID\n' >> "$DEST/yabai-zig"
run --dest "$DEST"
check status_is 0
check contains "$STATE/calls" "--sign Corp ID"
check lacks "$CASE/out" "will need to approve it again"

setup identity_from_environment
# Set and cleared around the call: an assignment prefixed to a function call
# can outlive the call in POSIX sh.
IDENTITY_ENV="Env ID"
run --dest "$DEST"
IDENTITY_ENV=
check status_is 0
check contains "$DEST/yabai-zig" "# signed: Env ID"

setup falls_back_to_the_keychain_certificate
echo '  1) ABCDEF "yabai-zig-cert"' > "$STATE/identities"
run --dest "$DEST"
check status_is 0
check contains "$DEST/yabai-zig" "# signed: yabai-zig-cert"

setup keeps_adhoc_without_an_identity
run --dest "$DEST"
check status_is 0
check lacks "$STATE/calls" "--sign"
check same_file "$BUILD" "$DEST/yabai-zig"
check contains "$CASE/out" "will need to approve it again"

setup same_adhoc_build_keeps_its_approval
cp "$BUILD" "$DEST/yabai-zig"
run --dest "$DEST"
check status_is 0
check lacks "$CASE/out" "will need to approve it again"

setup refuses_a_stale_build
echo bbbbbbb > "$STATE/head"
run --dest "$DEST" --identity "Test ID"
check status_is 1
check contains "$CASE/out" "built from aaaaaaa but the checkout is at bbbbbbb"
check test "$(sum_of "$DEST/yabai-zig")" = "$OLD_SUM"
check contains "$SUDOERS" "$OLD_SUM"
check lacks "$STATE/calls" "--sign"
check lacks "$STATE/calls" "kickstart"

setup force_installs_a_stale_build
echo bbbbbbb > "$STATE/head"
run --dest "$DEST" --identity "Test ID" --force
check status_is 0
check same_file "$BUILD" "$DEST/yabai-zig"

setup dirty_build_of_the_same_commit_is_allowed
fake_binary "$BUILD" aaaaaaa-dirty "new build"
run --dest "$DEST" --identity "Test ID"
check status_is 0
check contains "$CASE/out" "uncommitted changes"

setup second_run_changes_nothing
run --dest "$DEST" --identity "Test ID"
: > "$STATE/calls"
run --dest "$DEST" --identity "Test ID"
check status_is 0
check contains "$CASE/out" "is already this build"
check lacks "$STATE/calls" "--sign"
check lacks "$STATE/calls" "visudo"
check contains "$STATE/calls" "launchctl kickstart"

setup without_a_sudoers_rule
rm "$SUDOERS"
run --dest "$DEST" --identity "Test ID"
check status_is 0
check test ! -e "$SUDOERS"
check same_file "$BUILD" "$DEST/yabai-zig"

setup invalid_rule_stops_before_anything_changes
: > "$STATE/visudo-fail"
run --dest "$DEST" --identity "Test ID"
check status_is 1
check test "$(sum_of "$DEST/yabai-zig")" = "$OLD_SUM"
check contains "$SUDOERS" "$OLD_SUM"
check lacks "$STATE/calls" "kickstart"

setup no_restart_leaves_the_daemon_alone
run --dest "$DEST" --identity "Test ID" --no-restart
check status_is 0
check same_file "$BUILD" "$DEST/yabai-zig"
check lacks "$STATE/calls" "pkill"
check lacks "$STATE/calls" "kickstart"
check test -e "$STATE/running"

setup unapproved_build_is_started_from_the_terminal
rm "$STATE/service-ok"
: > "$STATE/direct-ok"
run --dest "$DEST" --identity "Test ID"
check status_is 2
check test -e "$STATE/direct-started"
check test -e "$STATE/running"
check contains "$CASE/out" "System & App Protection Override"
check contains "$CASE/out" "will not start on its own after a reboot"

setup unapproved_build_that_cannot_start_at_all
rm "$STATE/service-ok"
run --dest "$DEST" --identity "Test ID"
check status_is 2
check test ! -e "$STATE/running"
check contains "$CASE/out" "could not be started from this terminal either"

setup service_not_loaded
rm "$STATE/service-loaded"
run --dest "$DEST" --identity "Test ID"
check status_is 0
check same_file "$BUILD" "$DEST/yabai-zig"
check lacks "$STATE/calls" "pkill"
check contains "$CASE/out" "yabai-zig --start-service"

setup installs_next_to_the_copy_on_path
REAL_PATH_SAVED=$REAL_PATH
REAL_PATH="$DEST:$REAL_PATH"
run --identity "Test ID"
REAL_PATH=$REAL_PATH_SAVED
check status_is 0
check same_file "$BUILD" "$DEST/yabai-zig"

setup missing_build
rm "$BUILD"
run --dest "$DEST"
check status_is 1
check contains "$CASE/out" "run 'make install' first"

setup unknown_option
run --dest "$DEST" --bogus
check status_is 1
check contains "$CASE/out" "unknown option '--bogus'"

if [ "$failures" -ne 0 ]; then
    echo "install-local: $failures of $checks checks failed"
    exit 1
fi
echo "install-local: $checks checks passed"
