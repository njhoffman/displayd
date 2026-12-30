#!/usr/bin/env bats
# displayd: Python cases against a fake X, and the SDDM greeter script against
# a stub xrandr.

GREETER="$BATS_TEST_DIRNAME/../sddm/displayd-greeter"

setup() {
  T=$(mktemp -d)
  mkdir -p "$T/bin"
  # stub xrandr: --query prints $T/query, --listactivemonitors $T/active, else logs args
  cat >"$T/bin/xrandr" <<EOF
#!/bin/bash
case \$1 in
  --query)
    cat "$T/query"
    # a monitor that answers only after the first query
    if [ -f "$T/query.late" ]; then mv "$T/query.late" "$T/query"; fi
    ;;
  --listactivemonitors) cat "$T/active" 2>/dev/null ;;
  *) echo "\$*" >>"$T/calls" ;;
esac
EOF
  chmod +x "$T/bin/xrandr"
  printf 'state:      closed\n' >"$T/lid"
  printf 'Screen 0: minimum 8 x 8\neDP-1 connected primary 1920x1080+0+0 (normal)\nDP-3 connected 2560x1440+1920+0 (normal)\nDP-1 disconnected (normal)\n' >"$T/query"
  printf 'Monitors: 1\n 0: +*DP-3 2560/698x1440/393+0+0  DP-3\n' >"$T/active"
  printf '#!/bin/sh\necho stock >>"%s/calls"\n' "$T" >"$T/stock"
  chmod +x "$T/stock"
  export DISPLAYD_LID_STATE="$T/lid" DISPLAYD_GREETER_STOCK="$T/stock" DISPLAYD_GREETER_LOG="$T/log"
  export DISPLAYD_GREETER_CONF="$T/greeter.conf" DISPLAYD_GREETER_WAIT=1
}

teardown() { rm -rf "$T"; }

greeter() { PATH="$T/bin:$PATH" bash "$GREETER"; }

@test "displayd: python cases" {
  run python3 "$BATS_TEST_DIRNAME/displayd_cases.py"
  [ "$status" -eq 0 ] || { printf '%s\n' "$output"; false; }
}

@test "displayd: CLI help" {
  run "$BATS_TEST_DIRNAME/../bin/displayd" --help
  [ "$status" -eq 0 ]
  [[ $output == *"apply"* && $output == *"menu"* ]]
}

@test "greeter: lid closed + external -> panel off, external primary, stock Xsetup first" {
  run greeter
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$T/calls")" = stock ]
  [ "$(sed -n 2p "$T/calls")" = "--output DP-3 --auto --pos 0x0 --primary --output eDP-1 --off" ]
  [ "$(wc -l <"$T/calls")" -eq 2 ]
}

@test "greeter: panel comes back when no external output ends up active" {
  printf 'Monitors: 0\n' >"$T/active"
  run greeter
  [ "$status" -eq 0 ]
  [ "$(tail -1 "$T/calls")" = "--output eDP-1 --auto --primary" ]
}

@test "greeter: lid open or no external leaves the layout alone" {
  printf 'state:      open\n' >"$T/lid"
  run greeter
  [ "$(cat "$T/calls")" = stock ]
  printf 'state:      closed\n' >"$T/lid"
  printf 'eDP-1 connected primary 1920x1080+0+0 (normal)\nDP-3 disconnected (normal)\n' >"$T/query"
  run greeter
  [ "$(cat "$T/calls")" = $'stock\nstock' ]
}

@test "greeter: always exits 0, even when xrandr and Xsetup fail" {
  printf '#!/bin/sh\nexit 3\n' >"$T/bin/xrandr"
  printf '#!/bin/sh\nexit 4\n' >"$T/stock"
  run greeter
  [ "$status" -eq 0 ]
  grep -q 'exited 4' "$T/log"
}

# A desktop with two monitors, X having enabled only HDMI-0; greeter.conf wants DP-0.
desktop() {
  rm "$T/lid"
  printf 'primary = DP-0\n' >"$T/greeter.conf"
  printf 'HDMI-0 connected primary 3840x2160+0+0 (normal)\nDP-0 connected (normal)\nDP-1 disconnected (normal)\n' >"$T/query"
  printf 'Monitors: 2\n 0: +*DP-0 2560/698x1440/393+0+0  DP-0\n 1: +HDMI-0 3840/1420x2160/800+2560+0  HDMI-0\n' >"$T/active"
}
DP0_FIRST='--output DP-0 --auto --pos 0x0 --primary --output HDMI-0 --auto --right-of DP-0'

@test "greeter: greeter.conf's primary is turned on, primary, the other to its right" {
  desktop
  run greeter
  [ "$status" -eq 0 ]
  [ "$(cat "$T/calls")" = "stock"$'\n'"$DP0_FIRST" ]
}

@test "greeter: waits for a preferred monitor X has not detected yet" {
  desktop
  mv "$T/query" "$T/query.late"
  printf 'HDMI-0 connected primary 3840x2160+0+0 (normal)\nDP-0 disconnected (normal)\n' >"$T/query"
  run greeter
  [ "$status" -eq 0 ]
  [ "$(tail -1 "$T/calls")" = "$DP0_FIRST" ]
}

@test "greeter: a preferred monitor that is missing leaves the layout alone" {
  desktop
  # eDP-0 must not pass for DP-0
  printf 'HDMI-0 connected primary 3840x2160+0+0 (normal)\neDP-0 connected (normal)\nDP-0 disconnected (normal)\n' >"$T/query"
  run greeter
  [ "$status" -eq 0 ]
  [ "$(cat "$T/calls")" = stock ]
  grep -q 'DP-0 (greeter.conf) not connected' "$T/log"
}

@test "greeter: a preferred monitor that does not come on hands primary back" {
  desktop
  printf 'Monitors: 1\n 0: +*HDMI-0 3840/1420x2160/800+0+0  HDMI-0\n' >"$T/active"
  run greeter
  [ "$status" -eq 0 ]
  [ "$(tail -1 "$T/calls")" = "--output HDMI-0 --auto --primary" ]
}

@test "greeter: without a usable greeter.conf a desktop is left alone" {
  desktop
  printf '# primary = DP-0\nprimary = $(reboot)\n' >"$T/greeter.conf"
  run greeter
  [ "$(cat "$T/calls")" = stock ]
  rm "$T/greeter.conf"
  run greeter
  [ "$status" -eq 0 ]
  [ "$(cat "$T/calls")" = $'stock\nstock' ]
}

@test "greeter: a closed lid still turns the panel off, whatever greeter.conf says" {
  printf 'primary = eDP-1\n' >"$T/greeter.conf"
  run greeter
  [ "$(tail -1 "$T/calls")" = "--output DP-3 --auto --pos 0x0 --primary --output eDP-1 --off" ]
}
