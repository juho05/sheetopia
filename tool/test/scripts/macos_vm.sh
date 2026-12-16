#!/usr/bin/env bash
# Usage: tool/test/scripts/macos_vm.sh <command> [args]
#
# Throwaway macOS VMs (tart) for testing, so nothing touches the host's own
# Sheetopia installation.
#
#   golden                       build the golden test VM from MACOS_SOURCE_IMAGE
#   up <run>                     clone the golden image and boot it
#   provision <run> [<release>]  up, fixtures to ~/e2e/fixtures, install the
#                                build under test (or the release dir, e.g.
#                                v0.7.0)
#   install <run> [<release>]    quit the app and install that release over
#                                it (data kept)
#   clock <run> +15m|+2h|-1d|reset    set the VM's clock relative to the
#                                host's time
#   snapshot <run> save|restore <name>
#                                app data and preferences to/from
#                                <run>/snapshots/ (quits the app)
#   exec <run> -- cmd...         run a command in the VM (as admin, in the
#                                GUI session)
#   sh <run> 'script'            run a bash script in the VM
#   midi <run> start <name> | send on|off|cc <a> <b> | stop
#                                a virtual MIDI device in the VM that stays
#                                until stopped
#   push <run> <local path> <vm dir>   copy a file/dir into the VM
#   pull <run> <vm path> <local dir>   copy a file/dir out of the VM
#   vnc <run> <vnc action...>    the screen: screenshot/click/type/key/...
#                                (see harness/bin/vnc.dart)
#   ip <run>
#   install-dmg <run> <local .dmg>     install like a user: mount, copy the
#                                      app to /Applications, unmount
#   launch <run> [--fake-github URL] [--app PATH] [--env K=V]...
#                                (re)start the app, stdout/stderr go to
#                                ~/e2e/app.log in the VM
#   quit <run>                   terminate the app (SIGTERM; use Cmd+Q via vnc
#                                to quit like a user)
#   down <run>                   stop and delete the VM
#
# Every command after `golden` takes `--vm <name>` right after the run to pick
# one of several VMs of a run (default "test").
#
# State of a running VM is kept in <run>/env/macos-<name>.env.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

CMD="${1:?usage: macos_vm.sh <command> [args]}"
shift

vm_exec() { tart exec "$VM" "$@"; }
vm_exec_stdin() { tart exec -i "$VM" "$@"; } # streams stdin into the command

wait_for_agent() {
  local vm="$1"
  for _ in $(seq 1 120); do
    if tart exec "$vm" true >/dev/null 2>&1; then return 0; fi
    sleep 5
  done
  die "VM $vm did not come up (no guest agent after 10 min)"
}

launchd_label() { echo "dev.sheetopia.e2e.$1"; }

start_vm() { # start_vm <vm> <log file>
  local vm="$1" logfile="$2"
  # Run under launchd so the VM doesn't die with the shell (or agent tool
  # call) that started it.
  launchctl remove "$(launchd_label "$vm")" 2>/dev/null || true
  : >"$logfile"
  launchctl submit -l "$(launchd_label "$vm")" -o "$logfile" -e "$logfile" -- \
    "$(command -v tart)" run --no-graphics --vnc-experimental "$vm"
  for _ in $(seq 1 60); do
    if grep -qo 'vnc://[^ ]*' "$logfile" 2>/dev/null; then break; fi
    sleep 2
  done
  wait_for_agent "$vm"
}

# tart's VNC server (Virtualization.framework) crashes when a client connects
# about a minute or more after the previous client left (assertion in
# -[_VZVNCServer _setupVirtualMachineAccessor], see
# ~/Library/Logs/DiagnosticReports/tart-*.ips). Every screen action is a new
# connection, so any pause (an agent waiting, a usage-limit wait) crashed the
# VM. A client that stays connected for the VM's lifetime prevents that; it
# follows the VNC address in the tart log when launchd restarts tart. Needs
# the vnc tool compiled (e2e_tool vnc ran before).
hold_vnc() { # hold_vnc <vm> <tart log> <hold log>
  local label
  label="$(launchd_label "$1").vnc"
  launchctl remove "$label" 2>/dev/null || true
  # shellcheck disable=SC2016
  launchctl submit -l "$label" -o "$3" -e "$3" -- /bin/bash -c '
    while :; do
      url="$(grep -o "vnc://[^ ]*" "$1" 2>/dev/null | tail -1)"
      [ -n "$url" ] && "$2" --url "$url" hold
      sleep 5
    done' vnc-hold "$2" "$(e2e_tool_path vnc)"
}

if [ "$CMD" = "golden" ]; then
  if tart list --quiet --source local | grep -qx "$MACOS_GOLDEN_VM"; then
    log "golden VM $MACOS_GOLDEN_VM exists, delete it first to rebuild"
    exit 0
  fi
  log "cloning $MACOS_SOURCE_IMAGE (downloads ~26 GB)"
  tart clone "$MACOS_SOURCE_IMAGE" "$MACOS_GOLDEN_VM"
  tart set "$MACOS_GOLDEN_VM" --cpu 4 --memory 8192 --display 1440x900
  tmp="$(mktemp -d)"
  start_vm "$MACOS_GOLDEN_VM" "$tmp/tart.log"
  VM="$MACOS_GOLDEN_VM"
  log "provisioning the golden VM"
  vm_exec bash -lc '
    set -euo pipefail
    # Never sleep, lock or show the screen saver while an agent drives it.
    sudo pmset -a sleep 0 displaysleep 0 disksleep 0
    defaults -currentHost write com.apple.screensaver idleTime 0
    sudo defaults write /Library/Preferences/com.apple.screensaver loginWindowIdleTime 0
    # No "reopen windows" and crash dialogs getting in the way.
    defaults write com.apple.loginwindow TALLogoutSavesState -bool false
    defaults write com.apple.CrashReporter DialogType none
    # No Software Update notifications over the app, no Terminal window
    # restored at login.
    sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled -bool false
    sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
    defaults write com.apple.Terminal NSQuitAlwaysKeepsWindows -bool false
    mkdir -p ~/bin ~/e2e
  '
  tar -C "$E2E_BIN" -cf - sendmidi | vm_exec_stdin tar -xf - -C /Users/$MACOS_VM_USER/bin
  # Shut down cleanly so everything written above reaches the disk image.
  launchctl remove "$(launchd_label "$MACOS_GOLDEN_VM")" 2>/dev/null || true
  vm_exec sync || true
  vm_exec sudo shutdown -h now >/dev/null 2>&1 || true
  for _ in $(seq 1 60); do
    tart list --source local | grep -E "^local +$MACOS_GOLDEN_VM " | grep -q stopped && break
    sleep 2
  done
  tart stop "$MACOS_GOLDEN_VM" 2>/dev/null || true
  rm -rf "$tmp"
  # The downloaded image is only needed to rebuild the golden VM.
  tart prune --entries=caches --older-than=0 >/dev/null 2>&1 || true
  log "golden VM ready: $MACOS_GOLDEN_VM"
  exit 0
fi

RUN="$(run_dir "${1:?run required}")"
shift
NAME="test"
if [ "${1:-}" = "--vm" ]; then NAME="${2:?--vm needs a name}"; shift 2; fi
RUN_ID="$(basename "$RUN")"
VM="sheetopia-e2e-$RUN_ID-$NAME"
STATE="$RUN/env/macos-$NAME.env"
export E2E_PLAN="$RUN/test-plan.yaml"
[ "${1:-}" = "--" ] && shift

case "$CMD" in
  up)
    mkdir -p "$RUN/env" "$RUN/logs"
    if ! tart list --quiet --source local | grep -qx "$VM"; then
      tart clone "$MACOS_GOLDEN_VM" "$VM"
    fi
    cpus="$(plan get platforms.macos.vm.cpus)"
    mem="$(plan get platforms.macos.vm.memory_gb)"
    tart set "$VM" --cpu "${cpus:-4}" --memory "$(((${mem:-8}) * 1024))"
    log "booting $VM"
    start_vm "$VM" "$RUN/logs/tart-$NAME.log"
    # The guest agent answers before the GUI session is up; wait for the Dock.
    for _ in $(seq 1 60); do
      vm_exec pgrep -x Dock >/dev/null 2>&1 && break
      sleep 2
    done
    sleep 5
    # The VNC server's first frame is blank, take it once here.
    SHEETOPIA_VNC="$(grep -o 'vnc://[^ ]*' "$RUN/logs/tart-$NAME.log" | head -1)" \
      e2e_tool vnc screenshot "$RUN/logs/vnc-warmup-$NAME.png" >/dev/null 2>&1 || true
    hold_vnc "$VM" "$RUN/logs/tart-$NAME.log" "$RUN/logs/vnc-hold-$NAME.log"
    # Nothing in front of the app: the golden image restores a Terminal
    # window, and Software Update notifications cover the window's top right
    # (clicking one opens System Settings). pkill, not AppleScript: scripting
    # other apps raises an Automation prompt in the guest.
    vm_exec pkill -x Terminal >/dev/null 2>&1 || true
    vm_exec bash -lc 'sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled -bool false
      sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
      sudo softwareupdate --schedule off >/dev/null 2>&1; killall NotificationCenter 2>/dev/null' >/dev/null 2>&1 || true
    # Same time zone as the host so the demo library's "today" matches.
    tz="$(host_timezone)"
    vm_exec sudo systemsetup -settimezone "$tz" >/dev/null 2>&1 || true
    # Cloned VMs resume with the golden image's clock, set it to the host's.
    vm_exec sudo date -u "$(date -u +%m%d%H%M%Y.%S)" >/dev/null 2>&1 || true
    {
      echo "VM=$VM"
      echo "VNC=$(grep -o 'vnc://[^ ]*' "$RUN/logs/tart-$NAME.log" | head -1)"
      echo "IP=$(tart ip "$VM")"
    } >"$STATE"
    cat "$STATE"
    ;;
  provision)
    "$0" up "$RUN" --vm "$NAME" >/dev/null
    release="${1:-v$(jq -r .versions.current "$RUN/run.json")}"
    "$0" push "$RUN" --vm "$NAME" "$RUN/fixtures" /Users/$MACOS_VM_USER/e2e
    "$0" install-dmg "$RUN" --vm "$NAME" "$(ls "$RUN/releases/$release/"*.dmg | head -1)"
    ;;
  install)
    release="${1:-v$(jq -r .versions.current "$RUN/run.json")}"
    vm_exec pkill -TERM -x Sheetopia >/dev/null 2>&1 || true
    sleep 2
    "$0" install-dmg "$RUN" --vm "$NAME" "$(ls "$RUN/releases/$release/"*.dmg | head -1)"
    ;;
  snapshot)
    action="${1:?save or restore}"
    file="$RUN/snapshots/macos-${2:?snapshot name required}.tar"
    vm_exec pkill -TERM -x Sheetopia >/dev/null 2>&1 || true
    sleep 2
    # cfprefsd caches preferences, so they go through defaults.
    case "$action" in
      save)
        mkdir -p "$RUN/snapshots"
        vm_exec bash -lc "cd ~ && rm -f e2e-prefs.plist && (defaults export $APP_ID e2e-prefs.plist 2>/dev/null || true)
          set --
          [ -e 'Library/Application Support/$APP_ID' ] && set -- \"\$@\" 'Library/Application Support/$APP_ID'
          [ -f e2e-prefs.plist ] && set -- \"\$@\" e2e-prefs.plist
          tar -cf - \"\$@\"" >"$file.tmp"
        mv "$file.tmp" "$file"
        ;;
      restore)
        [ -f "$file" ] || die "no snapshot $file"
        vm_exec bash -lc "cd ~ && rm -rf 'Library/Application Support/$APP_ID' e2e-prefs.plist"
        vm_exec_stdin bash -lc 'cd ~ && tar -xf -' <"$file"
        vm_exec bash -lc "cd ~ && if [ -f e2e-prefs.plist ]; then defaults import $APP_ID e2e-prefs.plist; else defaults delete $APP_ID 2>/dev/null || true; fi"
        "$0" clock "$RUN" --vm "$NAME" reset 2>/dev/null
        ;;
      *) die "snapshot save|restore <name>" ;;
    esac
    log "snapshot $action $2"
    ;;
  clock)
    target="$(clock_target "${1:-}")"
    if [ "$1" = reset ]; then network=on; else network=off; fi
    vm_exec sudo systemsetup -setusingnetworktime "$network" >/dev/null 2>&1 || true
    vm_exec sudo date -u "$(date -u -r "$target" +%m%d%H%M%Y.%S)" >/dev/null
    log "VM clock: $(vm_exec date)"
    ;;
  exec)
    vm_exec "$@"
    ;;
  sh)
    vm_exec bash -lc "${1:?script required}"
    ;;
  midi)
    # A virtual MIDI device in the VM that stays until stopped, see
    # tool/test/midi/vmidi.swift (`sendmidi virt` removes its source as soon
    # as it has sent).
    case "${1:?usage: midi start <name> | send <on|off|cc> <a> <b> | stop}" in
      start)
        name="${2:?name required}"
        bin="$E2E_BIN/vmidi-macos" src="$E2E_DIR/midi/vmidi.swift"
        if [ ! -x "$bin" ] || [ "$src" -nt "$bin" ]; then
          mkdir -p "$E2E_BIN"
          xcrun -sdk macosx swiftc -O -target arm64-apple-macos13 "$src" -o "$bin" >&2 || die "building vmidi failed"
        fi
        "$0" push "$RUN" --vm "$NAME" "$bin" /Users/$MACOS_VM_USER/e2e/bin
        # shellcheck disable=SC2016
        vm_exec bash -lc 'pkill -f vmidi-macos; : >~/e2e/midi.txt; : >~/e2e/midi.log
          nohup ~/e2e/bin/vmidi-macos "$1" ~/e2e/midi.txt >~/e2e/midi.log 2>&1 </dev/null &
          for _ in $(seq 1 50); do grep -q "^ready" ~/e2e/midi.log && exit 0; grep -q "^error" ~/e2e/midi.log && break; sleep 0.2; done
          cat ~/e2e/midi.log >&2; exit 1' vmidi "$name" || die "the MIDI device did not come up"
        log "MIDI device \"$name\" is up"
        ;;
      send)
        shift
        [ $# -eq 3 ] || die "usage: midi send on|off|cc <a> <b>"
        # shellcheck disable=SC2016
        vm_exec bash -lc 'pgrep -f vmidi-macos >/dev/null || { echo "no MIDI device running, start one first" >&2; exit 1; }
          echo "$1 $2 $3" >>~/e2e/midi.txt' vmidi "$@"
        ;;
      stop)
        vm_exec pkill -f vmidi-macos >/dev/null 2>&1 || true
        log "MIDI device stopped"
        ;;
      *) die "unknown midi command $1" ;;
    esac
    ;;
  push)
    src="${1:?local path required}" dest="${2:?vm dir required}"
    vm_exec mkdir -p "$dest"
    tar -C "$(dirname "$src")" -cf - "$(basename "$src")" | vm_exec_stdin tar -xf - -C "$dest"
    ;;
  pull)
    src="${1:?vm path required}" dest="${2:?local dir required}"
    mkdir -p "$dest"
    vm_exec tar -C "$(dirname "$src")" -cf - "$(basename "$src")" | tar -xf - -C "$dest"
    ;;
  vnc)
    [ -f "$STATE" ] || die "VM $NAME is not up"
    # If tart crashes anyway (see hold_vnc), launchd restarts it, the guest
    # boots again and the VNC server gets a new port, appended to the log.
    url="$(grep -o 'vnc://[^ ]*' "$RUN/logs/tart-$NAME.log" 2>/dev/null | tail -1)"
    if [ -n "$url" ] && [ "$url" != "$(sed -n 's/^VNC=//p' "$STATE")" ]; then
      sed -i '' "s|^VNC=.*|VNC=$url|" "$STATE"
      for _ in $(seq 1 60); do vm_exec pgrep -x Dock >/dev/null 2>&1 && break; sleep 2; done
      SHEETOPIA_VNC="$url" e2e_tool vnc screenshot "$RUN/logs/vnc-warmup-$NAME.png" >/dev/null 2>&1 || true
      die "the VM restarted (tart crashed and was restarted). It booted again from its disk: the app isn't running, windows, the clock offset and background processes (sendmidi, vmidi) are gone. The screen tools work again from the next call. Relaunch the app and redo what was lost, or return environmentOk=false if the step can't continue."
    fi
    SHEETOPIA_VNC="$(sed -n 's/^VNC=//p' "$STATE")" SHEETOPIA_VNC_KEYMAP=apple e2e_tool vnc "$@"
    ;;
  ip)
    tart ip "$VM"
    ;;
  install-dmg)
    dmg="${1:?local .dmg required}"
    vm_exec mkdir -p /Users/$MACOS_VM_USER/Downloads
    tar -C "$(dirname "$dmg")" -cf - "$(basename "$dmg")" | vm_exec_stdin tar -xf - -C /Users/$MACOS_VM_USER/Downloads
    vm_exec bash -lc "
      set -euo pipefail
      mnt=\$(mktemp -d)
      hdiutil attach -nobrowse -quiet -mountpoint \"\$mnt\" ~/Downloads/'$(basename "$dmg")'
      rm -rf /Applications/Sheetopia.app
      ditto \"\$mnt/Sheetopia.app\" /Applications/Sheetopia.app
      hdiutil detach -quiet \"\$mnt\"
      /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' /Applications/Sheetopia.app/Contents/Info.plist
    "
    ;;
  launch)
    app=/Applications/Sheetopia.app
    envs=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --fake-github) envs+=(--env "SHEETOPIA_GITHUB_API_URL=$2" --env "SHEETOPIA_GITHUB_WEB_URL=$2"); shift 2 ;;
        --app) app="$2"; shift 2 ;;
        --env) envs+=(--env "$2"); shift 2 ;;
        *) die "unknown launch option $1" ;;
      esac
    done
    vm_exec pkill -TERM -x Sheetopia >/dev/null 2>&1 || true
    sleep 2
    vm_exec open -n --stdout /Users/$MACOS_VM_USER/e2e/app.log --stderr /Users/$MACOS_VM_USER/e2e/app.log \
      ${envs[@]+"${envs[@]}"} "$app"
    log "launched $app"
    ;;
  quit)
    vm_exec pkill -TERM -x Sheetopia >/dev/null 2>&1 || true
    ;;
  down)
    launchctl remove "$(launchd_label "$VM").vnc" 2>/dev/null || true
    launchctl remove "$(launchd_label "$VM")" 2>/dev/null || true
    tart stop "$VM" >/dev/null 2>&1 || true
    tart delete "$VM" >/dev/null 2>&1 || true
    rm -f "$STATE"
    log "deleted $VM"
    ;;
  *)
    die "unknown command $CMD"
    ;;
esac
