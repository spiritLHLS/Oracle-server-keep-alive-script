#!/bin/sh
# Exercise the systemd bandwidth timer watchdog with a stubbed systemctl.

set -eu

repo_root=$(CDPATH='' cd "$(dirname "$0")/.." && pwd -P)
test_root=$(mktemp -d "${TMPDIR:-/tmp}/oalive-watchdog-test.XXXXXX")

test_cleanup() {
  rm -rf "$test_root"
}

fail() {
  printf '%s\n' "bandwidth watchdog regression test failed: $*" >&2
  exit 1
}

trap test_cleanup EXIT HUP INT TERM

mkdir -p "$test_root/state" "$test_root/run" "$test_root/log"
printf '%s\n' "BANDWIDTH_ENABLED=1" >"$test_root/enabled.conf"
printf '%s\n' "BANDWIDTH_INTERVAL_MINUTES=45" >"$test_root/oalive.conf"
printf '%s\n' "5000.00 100.00" >"$test_root/uptime"

cat >"$test_root/systemctl" <<EOF
#!/bin/sh
case \$1 in
  is-active) cat "$test_root/active" 2>/dev/null || echo inactive ;;
  start) echo "\$*" >>"$test_root/started" ;;
esac
EOF
chmod +x "$test_root/systemctl"

run_watchdog() {
  rm -f "$test_root/started"
  OALIVE_CONFIG=$test_root/oalive.conf \
    OALIVE_ENABLED_CONFIG=$test_root/enabled.conf \
    OALIVE_STATE_DIR=$test_root/state \
    OALIVE_RUN_DIR=$test_root/run \
    OALIVE_LOG_DIR=$test_root/log \
    OALIVE_SYSTEMCTL=$test_root/systemctl \
    OALIVE_UPTIME_FILE=$test_root/uptime \
    sh "$repo_root/oalive-cron-runner.sh" bandwidth-watchdog >/dev/null
}

expect_started() {
  [ -f "$test_root/started" ] || fail "$1: watchdog did not start the service"
}

expect_idle() {
  [ ! -f "$test_root/started" ] || fail "$1: watchdog started the service unexpectedly"
}

now=$(date '+%s')

# Stranded timer: no stamp at all, or a stamp older than interval + grace.
run_watchdog
expect_started "missing stamp"
printf '%s\n' $((now - 3600)) >"$test_root/state/bandwidth.last"
run_watchdog
expect_started "stale stamp"

# A stamp from the future (clock jump) must not block the watchdog forever.
printf '%s\n' $((now + 86400)) >"$test_root/state/bandwidth.last"
run_watchdog
expect_started "future stamp"

# Healthy timer: a recent run, or a run still in progress, must be left alone.
printf '%s\n' $((now - 60)) >"$test_root/state/bandwidth.last"
run_watchdog
expect_idle "recent stamp"
printf '%s\n' $((now - 3600)) >"$test_root/state/bandwidth.last"
printf '%s\n' activating >"$test_root/active"
run_watchdog
expect_idle "service already activating"
rm -f "$test_root/active"

# Right after boot the regular OnBootSec trigger gets the first chance.
printf '%s\n' "100.00 90.00" >"$test_root/uptime"
run_watchdog
expect_idle "recent boot"
printf '%s\n' "5000.00 100.00" >"$test_root/uptime"

# Disabled bandwidth task: never start it.
printf '%s\n' "BANDWIDTH_ENABLED=0" >"$test_root/enabled.conf"
run_watchdog
expect_idle "bandwidth disabled"

printf '%s\n' "Bandwidth watchdog regression passed"
