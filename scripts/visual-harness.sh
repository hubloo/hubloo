#!/usr/bin/env bash
# Shows the real app to an agent, on a virtual display nobody sees, against a scratch service on a
# copy of the data of this Mac (docs/conventions/testing.md, Visual checks on a virtual display).
#
#   eval "$(scripts/visual-harness.sh start [--app <Hubloo.app>] [--size 1728x1117|2560x1440] [--lang en|fr])"
#   scripts/visual-harness.sh open-session <id>       # in the run HVH_RUN names
#   scripts/visual-harness.sh screenshot <file.png>
#   scripts/visual-harness.sh stop
#
# start creates the virtual display, copies the database, starts the scratch service and launches a
# copy of the app, in the background, its window on the display; a supervisor keeps them and removes
# them all on stop, on a signal, or after HVH_TTL seconds (an hour). Nothing touches the
# app of the user, its service, its data, the pointer or the keyboard focus. The copy runs as a
# scratch instance (apps/mac/Sources/Scratch.swift): the commands act from inside it and it captures
# its own windows, so the harness needs no permission; with Accessibility, dump and press also reach
# the views of SwiftUI.
#
# macOS adds and removes displays only while the session is unlocked and its displays awake: start
# refuses to run otherwise, and a display released past a lock is removed once the session comes
# back. cleanup removes what a run left behind.
#
# Every run lives in a folder of its own in $TMPDIR/hvh, the user's alone. start prints the id of its
# run for eval to put in HVH_RUN, and every command acts on the run HVH_RUN names, never on another:
# runs started side by side, by agents in other worktrees, never meet. cleanup only ever touches runs
# whose supervisor died.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
helper_dir="$repo/.build/visual-harness"
helper="$helper_dir/helper"
base="${TMPDIR:-/tmp}"
base="${base%/}/hvh"
user_data="$HOME/Library/Application Support/Hubloo"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

die() {
  echo "visual-harness: $*" >&2
  exit 1
}

log() {
  echo "visual-harness: $*" >&2
}

usage() {
  cat >&2 <<'EOF'
usage: scripts/visual-harness.sh <command> …
  start [--app <Hubloo.app>] [--size WxH] [--lang en|fr] [--on <data folder>]
                         start a run; the app defaults to the last make mac, then dist/Hubloo.app;
                         --on shows the scratch service that runs on this data already, with agents
  stop                   stop the run and delete the display, the service and every copy
  cleanup                remove what runs whose supervisor died left behind, never a live run
  status                 what the run holds
Every command but start, smoke, cleanup and permissions acts on the run HVH_RUN names, which
eval "$(scripts/visual-harness.sh start)" sets.
  sessions [n]           the n sessions the scratch service lists first: id and title
  pick                   a long session, a compacted one and a short one, for the smoke scenario
  open-session <id>      show a session, as the link of a notification does
  open-tasks [<id> [artefacts|intention|chat|card|board|graph]|new|new-space]
                         show the tasks: a space or a task by its id, all the artefacts of a task,
                         the document of its intention, a new chat for it, what its card on the page
                         of its parent opens, its sub-tasks as a board or a graph, or a task or a
                         space just made, its name open
  drag-task <id> <x> <y> drag the card of a task over a point of the window, as drag does files
  drop-task <id> <x> <y> drag the card of a task over a point of the window and drop it
  type <text>            type text in the field with the focus
  theme light|dark|auto  choose the look of the app, as Settings > Appearance does
  scroll top|middle|bottom|<0…1>
                         scroll the conversation, as dragging its scroller does
  wheel <lines> [steps]  scroll the conversation with wheel events, positive towards the top
  send <text>            type text in the composer and send it, as Return does
  toggle-detail [n]      open or close the details of the n-th tool line in view (1)
  zoom in|out|reset      zoom the interface, as View > Zoom In does
  resize <w> <h>         resize the window, in points
  key <combo>            press a key in the window, such as cmd+f or escape; cmd+, opens the
                         settings, which the commands act on from then on
  click <x> <y>          click at a point of the window, in points from its top left corner
  drag <x> <y> <file>…   drag files from another app over a point of the window, where the drag
                         stays until another drag or a drop
  drop <x> <y> <file>…   drag files from another app over a point of the window and drop them
  press <query>          press the element an accessibility identifier or text names
                         (role:AXButton Later, Send#2)
  set-value <query> <text>
                         set the value of the element query names
  dump [depth]           print the accessibility elements of the window
  dump --hits            print where a click acts in the rows of the conversation in view, and the
                         views the rows hold, with the centre to click
  screenshot <file.png>  capture the window of the app
  smoke [<out dir>] [<id>…]
                         the end-to-end scenario in a run of its own, PNGs in out dir
  permissions            what macOS lets the harness do, asking nothing
EOF
  exit 2
}

# private_base makes the folder of the runs, the user's alone: nothing in it can be planted by
# another user, so the logs of a failed run can sit there.
private_base() {
  if [[ ! -e "$base" ]]; then
    mkdir -m 700 "$base"
  fi
  [[ -d "$base" && ! -L "$base" && -O "$base" ]] || die "$base is not a folder of this user"
  chmod 700 "$base"
}

# build_helper compiles the native half of the harness, again only when its sources changed.
build_helper() {
  local sources stamp
  sources=("$repo"/scripts/visual-harness/*.swift "$repo"/scripts/visual-harness/*.h)
  stamp="$(cat "${sources[@]}" | shasum | cut -c1-16)"
  if [[ -x "$helper" && "$(cat "$helper_dir/stamp" 2>/dev/null)" == "$stamp" ]]; then
    return
  fi
  log "building the helper"
  mkdir -p "$helper_dir"
  swiftc -O -swift-version 6 -import-objc-header "$repo/scripts/visual-harness/CGVirtualDisplay.h" \
    "$repo"/scripts/visual-harness/*.swift -o "$helper.new"
  mv "$helper.new" "$helper"
  echo "$stamp" >"$helper_dir/stamp"
}

# run_folder is the folder of the run HVH_RUN names, whether it is ready or not.
run_folder() {
  local id="${HVH_RUN:-}"
  [[ -n "$id" ]] || die "HVH_RUN names no run: eval \"\$(scripts/visual-harness.sh start)\""
  [[ "$id" =~ ^r\.[[:alnum:]]{6}$ ]] || die "HVH_RUN is not the id of a run: $id"
  echo "$base/$id"
}

# run_dir is the folder of the run HVH_RUN names, ready for commands.
run_dir() {
  local run
  run="$(run_folder)" || exit 1
  [[ -f "$run/ready" ]] || die "the run $HVH_RUN is not running"
  echo "$run"
}

# is_live tells whether the supervisor of a run still holds it.
is_live() {
  local run="$1" supervisor
  supervisor="$(cat "$run/supervisor.pid" 2>/dev/null || true)"
  [[ -n "$supervisor" ]] && ps -o command= -p "$supervisor" 2>/dev/null | grep -qF "_supervise $run "
}

# outbox is where the app of the run writes what it is asked for: beside the folder of its service.
outbox() {
  local socket
  socket="$(socket)" || exit 1
  echo "$(dirname "$(dirname "$socket")")/out"
}

# socket is the socket of the scratch service of the run. A lookup that fails exits: a command
# substitution does not stop the script by itself.
socket() {
  local run
  run="$(run_dir)" || exit 1
  cat "$run/socket"
}

# default_app is the app under test when start names none: the last make mac, then make release-app.
default_app() {
  local app
  for app in "$repo/.build/mac/Build/Products/Debug/Hubloo.app" "$repo/dist/Hubloo.app"; do
    if [[ -d "$app" ]]; then
      echo "$app"
      return
    fi
  done
  die "no app to test: run make mac, or pass --app"
}

# copy_data copies the database of the user, its key and its identity, never their socket or lock.
# The files are cloned, which costs nothing on APFS; a database written while it is cloned is cloned
# again, so that the copy and its journal match.
copy_data() {
  local data="$1" attempt before after
  [[ -f "$user_data/hubloo.db" ]] || die "no database in $user_data"
  for attempt in 1 2 3 4 5; do
    before="$(stat -f '%m %z' "$user_data/hubloo.db" "$user_data/hubloo.db-wal" 2>/dev/null || true)"
    rm -f "$data/hubloo.db" "$data/hubloo.db-wal"
    cp -c "$user_data/hubloo.db" "$data/hubloo.db"
    if [[ -f "$user_data/hubloo.db-wal" ]]; then
      cp -c "$user_data/hubloo.db-wal" "$data/hubloo.db-wal"
    fi
    after="$(stat -f '%m %z' "$user_data/hubloo.db" "$user_data/hubloo.db-wal" 2>/dev/null || true)"
    [[ "$before" == "$after" ]] && break
    log "the database changed while it was copied, copying again ($attempt)"
  done
  local file
  for file in key machine-id folders-resolved; do
    if [[ -f "$user_data/$file" ]]; then
      cp "$user_data/$file" "$data/$file"
    fi
  done
  chmod 600 "$data"/*
}

# prepare_app copies the app under test as another app: its own bundle identifier, so its defaults,
# caches and windows stay apart from the app of the user; no Dock icon (LSUIElement); no URL scheme,
# document type, LaunchAgent or feed of updates to claim; signed ad hoc, without entitlements, so it
# reaches neither the keychain group nor iCloud.
prepare_app() {
  local source="$1" copy="$2" bundle_id="$3" plist
  cp -cR "$source" "$copy"
  plist="$copy/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$plist"
  /usr/libexec/PlistBuddy -c "Add :LSUIElement bool true" "$plist" 2>/dev/null ||
    /usr/libexec/PlistBuddy -c "Set :LSUIElement true" "$plist"
  local key
  for key in CFBundleURLTypes UTExportedTypeDeclarations SUFeedURL SUPublicEDKey HublooTeamIdentifier; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" 2>/dev/null || true
  done
  rm -rf "$copy/Contents/Library/LaunchAgents" "$copy/Contents/Library/LoginItems"
  codesign --force --deep --sign - --timestamp=none "$copy" 2>/dev/null
}

# clean_traces removes what macOS keeps of the copy of the app of a run: its registration with
# Launch Services, then its defaults, caches and saved state.
clean_traces() {
  local run="$1"
  if [[ -d "$run/app/Hubloo.app" ]]; then
    "$lsregister" -u "$run/app/Hubloo.app" >/dev/null 2>&1 || true
  fi
  forget_bundle "$(cat "$run/bundle-id" 2>/dev/null || true)"
}

# forget_bundle removes the defaults, caches and saved state of a copy of the app.
forget_bundle() {
  local bundle_id="$1"
  [[ "$bundle_id" =~ ^com\.hubloo\.app\.scratch\.[[:alnum:]]+$ ]] || return 0
  defaults delete "$bundle_id" >/dev/null 2>&1 || true
  rm -rf "$HOME/Library/Preferences/$bundle_id.plist" "$HOME/Library/Caches/$bundle_id" \
    "$HOME/Library/Saved Application State/$bundle_id.savedState" "$HOME/Library/HTTPStorages/$bundle_id" \
    "$HOME/Library/HTTPStorages/$bundle_id.binarycookies" "$HOME/Library/WebKit/$bundle_id"
}

stop_pid() {
  local pid="$1" waited=0
  [[ -n "$pid" ]] || return 0
  kill -TERM "$pid" 2>/dev/null || return 0
  while kill -0 "$pid" 2>/dev/null && ((waited < 100)); do
    sleep 0.1
    waited=$((waited + 1))
  done
  kill -KILL "$pid" 2>/dev/null || true
}

# release_display tells the holder of a display to let it go. A holder told past a lock keeps the
# display until the session comes back, then releases it: it is never killed, which would leave the
# display to macOS until then.
release_display() {
  local pid="$1" waited=0
  [[ -n "$pid" ]] || return 0
  kill -TERM "$pid" 2>/dev/null || return 0
  while kill -0 "$pid" 2>/dev/null && ((waited < 100)); do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    log "the display is released once the Mac is unlocked and awake (holder $pid)"
  fi
}

# The run the supervisor holds, for its cleanup, which runs after supervise returned.
sv_run=""
sv_service=""
sv_display=""
sv_watch=""

# finish removes everything of the run, whatever stopped it.
finish() {
  local status=$?
  trap - EXIT INT TERM HUP
  local run="$sv_run"
  [[ -n "$run" ]] || exit "$status"
  rm -f "$run/ready"
  # A run that failed leaves its logs for start to print, in the folder of the user alone, in a
  # file that did not exist.
  if ((status != 0)); then
    (
      umask 077
      set -C
      { cat "$run/supervisor.log" && tail -5 "$run/service.log"; } >"$run.log"
    ) 2>/dev/null || true
  fi
  [[ -z "$sv_watch" ]] || kill "$sv_watch" 2>/dev/null || true
  stop_pid "$(cat "$run/app.pid" 2>/dev/null || true)"
  stop_pid "$sv_service"
  release_display "$sv_display"
  clean_traces "$run"
  rm -rf "$run"
  exit "$status"
}

# watch_ended stops the run on a watch of the launch that ended before it was stopped: on a window off
# the display, which the watch fails on, or past its time, which it ends on with success.
watch_ended() {
  if wait "$1"; then
    die "the watch of the launch ran out of time before the app showed its window"
  fi
  die "a window of the app showed off the virtual display while it launched"
}

# supervise holds a run: it starts everything, then waits, and removes everything when it ends.
supervise() {
  local run="$1" app="$2" size="$3" lang="$4" on="${5:-}"
  local pid="" display ttl="${HVH_TTL:-3600}"
  sv_run="$run"
  trap finish EXIT
  trap 'exit 0' INT TERM HUP

  # The display first: the window of the app opens on it, and nowhere else. The helper takes up to
  # 10 s for the display to come online and 10 s for it to settle; its own error goes to the log.
  "$helper" display "${size%x*}" "${size#*x}" 2 "$run/display" 2>>"$run/supervisor.log" &
  sv_display=$!
  local waited=0
  until [[ -s "$run/display" ]]; do
    kill -0 "$sv_display" 2>/dev/null || die "the virtual display could not be created (above)"
    ((waited++ < 250)) || die "the virtual display did not come up within 25 s"
    sleep 0.1
  done
  display="$(cut -d' ' -f1 "$run/display")"

  # The scratch service, on the copy, without a runner, so no agent ever runs, without connectors, so
  # nothing is asked of GitHub, and on an empty history of Claude Code, so nothing of the user's is
  # read or imported.
  local socket="$run/data/hubloo.sock"
  mkdir -m 700 "$run/claude-projects"
  if [[ -z "$on" ]]; then
    mkdir -m 700 "$run/data" "$run/out"
    copy_data "$run/data"
  else
    socket="$on/hubloo.sock"
    mkdir -p -m 700 "$(dirname "$on")/out"
  fi
  # The app names its service as Foundation writes a path: /tmp, never /private/tmp.
  socket="${socket/#\/private\/tmp\///tmp/}"
  echo "$socket" >"$run/socket"
  local bundle_id
  bundle_id="com.hubloo.app.scratch.$(basename "$run" | tr -cd '[:alnum:]')"
  echo "$bundle_id" >"$run/bundle-id"
  mkdir "$run/app"
  prepare_app "$app" "$run/app/Hubloo.app" "$bundle_id"
  # On the data of a scratch service that runs already, with agents of its own, nothing else starts.
  if [[ -n "$on" ]]; then
    echo '"listening"' >"$run/service.log"
    sleep "$ttl" &
  else env -u HUBLOO_DEBUG_RUNNER -u HUBLOO_PPROF -u CLAUDE_CONFIG_DIR \
    HUBLOO_DATA_DIR="$run/data" HUBLOO_RUNNER_PATH="$run/no-runner/hubloo-runner" \
    HUBLOO_CLAUDE_PROJECTS_DIR="$run/claude-projects" HUBLOO_NO_CONNECTORS=true LOG_LEVEL=info \
    "$run/app/Hubloo.app/Contents/Helpers/hubloo" serve >>"$run/service.log" 2>&1 &
  fi
  sv_service=$!
  waited=0
  until grep -q '"listening"' "$run/service.log" 2>/dev/null && [[ -S "$socket" ]]; do
    kill -0 "$sv_service" 2>/dev/null || die "the scratch service stopped"
    ((waited++ < 600)) || die "the scratch service did not listen within a minute"
    sleep 0.1
  done

  # The app, in the background: it opens its window on the display, and never comes to the front.
  local front_before
  front_before="$("$helper" frontmost)"
  pid="$("$helper" launch "$run/app/Hubloo.app" --scratch-service "$socket" \
    --scratch-display "$display" -ApplePersistenceIgnoreState YES -AppleLanguages "($lang)")"
  echo "$pid" >"$run/app.pid"
  # Every window the app shows while it launches stands on the display, checked every 10 ms: from the
  # launch to 3 s after its first window, which may take 30 s to come. The watch outlasts both, and
  # ends on its own only on a window off the display, or past its time.
  "$helper" watch "$pid" "$display" 45 2>>"$run/supervisor.log" &
  sv_watch=$!
  local watch=$sv_watch
  local deadline=$((SECONDS + 30))
  until "$helper" windows "$pid" | grep -q 'layer=0 onscreen=true'; do
    kill -0 "$pid" 2>/dev/null || die "the app quit at launch"
    kill -0 "$watch" 2>/dev/null || watch_ended "$watch"
    ((SECONDS < deadline)) || die "the app showed no window within 30 s"
    sleep 0.1
  done
  sleep 3
  kill -0 "$watch" 2>/dev/null || watch_ended "$watch"
  kill "$watch" 2>/dev/null || true
  wait "$watch" 2>/dev/null || true
  "$helper" check "$pid" "$display" || die "a window of the app left the virtual display"
  if [[ "$("$helper" frontmost)" != "$front_before" ]]; then
    log "warning: the frontmost app changed during the launch: $("$helper" frontmost)"
  fi
  "$helper" wake "$pid" 2>/dev/null || true
  # The window of a user who answered Later to the import of the machine: the sessions show.
  sleep 1
  "$helper" run "$socket" 10 later >/dev/null 2>&1 ||
    "$helper" run "$socket" 10 press "role:AXButton Later" >/dev/null 2>&1 || true
  touch "$run/ready"

  local started=$SECONDS
  while kill -0 "$pid" 2>/dev/null && kill -0 "$sv_service" 2>/dev/null && kill -0 "$sv_display" 2>/dev/null; do
    ((SECONDS - started < ttl)) || break
    sleep 1
  done
}

cmd_start() {
  local app="" size=1728x1117 lang=en on=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --app) app="$2"; shift 2 ;;
      --size) size="$2"; shift 2 ;;
      --lang) lang="$2"; shift 2 ;;
      --on) on="$(cd "$2" && pwd -P)"; shift 2 ;;
      *) usage ;;
    esac
  done
  [[ "$size" =~ ^[0-9]+x[0-9]+$ ]] || die "the size is WxH in points, such as 1728x1117 or 2560x1440"
  [[ "$lang" =~ ^[a-z]{2}$ ]] || die "the language is two letters, such as en or fr"
  [[ -z "$on" || -S "$on/hubloo.sock" ]] || die "no service listens in $on"
  [[ "$on" != "$(cd "$user_data" && pwd -P)" ]] || die "the app never runs on the service of the user"
  app="${app:-$(default_app)}"
  [[ -x "$app/Contents/Helpers/hubloo" ]] || die "$app embeds no service"
  # An app without the scratch instance would register its service with launchd in place of the one
  # of the user: it is never launched.
  grep -qa -- --scratch-service "$app/Contents/MacOS/Hubloo" ||
    die "$app cannot run as a scratch instance: build it from a branch that has it"
  build_helper
  # A display added past a lock stays until the session comes back, whatever releases it.
  local state
  state="$("$helper" state)"
  [[ "$state" == awake ]] || die "the Mac is $state: macOS adds and removes no display until it is unlocked and awake"
  private_base
  local run
  run="$(mktemp -d "$base/r.XXXXXX")"
  # The socket of the scratch service: a Unix socket path holds 104 bytes.
  ((${#run} + 17 < 104)) || die "the folder of the run is too deep for a socket: $run"
  nohup "$0" _supervise "$run" "$app" "$size" "$lang" "$on" >>"$run/supervisor.log" 2>&1 &
  local supervisor=$!
  echo "$supervisor" >"$run/supervisor.pid"
  local waited=0
  until [[ -f "$run/ready" ]]; do
    if ! kill -0 "$supervisor" 2>/dev/null; then
      if [[ -f "$run.log" && ! -L "$run.log" ]]; then
        cat "$run.log" >&2
      fi
      rm -f "$run.log"
      die "the run could not start"
    fi
    ((waited++ < 1200)) || die "the run did not start within two minutes"
    sleep 0.1
  done
  log "ready: run ${run##*/}, display $(cut -d' ' -f1 "$run/display"), app pid $(cat "$run/app.pid")"
  echo "export HVH_RUN=${run##*/}"
}

stop_run() {
  local run="$1" supervisor waited=0
  supervisor="$(cat "$run/supervisor.pid" 2>/dev/null || true)"
  [[ -n "$supervisor" ]] && kill -TERM "$supervisor" 2>/dev/null || true
  while [[ -d "$run" ]] && ((waited < 300)); do
    sleep 0.1
    waited=$((waited + 1))
  done
  [[ ! -d "$run" ]]
}

cmd_stop() {
  local run
  run="$(run_folder)" || exit 1
  if [[ ! -d "$run" ]]; then
    log "the run $HVH_RUN is not running"
    return 0
  fi
  stop_run "$run" || die "the run $HVH_RUN did not stop"
  log "stopped $HVH_RUN"
}

# cmd_cleanup removes what runs whose supervisor died left behind: their processes and copies, what
# macOS kept of their copies of the app, and the displays no live run holds. It never touches a live
# run, of this worktree or another. macOS removes a display only while the session is unlocked and
# awake: before, cleanup only counts them.
cmd_cleanup() {
  build_helper
  local state
  state="$("$helper" state)"
  log "$("$helper" displays | wc -l | tr -d ' ') display(s) of the harness online"
  [[ "$state" == awake ]] || die "the Mac is $state: run cleanup again once it is unlocked and awake"
  local run
  if [[ -d "$base" ]]; then
    for run in "$base"/r.*; do
      [[ -d "$run" ]] || continue
      is_live "$run" && continue
      log "removing the run ${run##*/}, whose supervisor died"
      stop_pid "$(cat "$run/app.pid" 2>/dev/null || true)"
      pkill -TERM -f "$run/app/Hubloo.app/Contents/Helpers/hubloo serve" 2>/dev/null || true
      clean_traces "$run"
      rm -rf "$run"
    done
    local failure
    for failure in "$base"/r.*.log; do
      [[ -f "$failure" && ! -d "${failure%.log}" ]] && rm -f "$failure"
    done
  fi
  # The holder of the display of a live run keeps it; any other releases its display.
  local pid ready held=()
  for pid in $(pgrep -f "visual-harness/helper display" || true); do
    ready="$(ps -o command= -p "$pid" | awk '{print $NF}')"
    run="${ready%/display}"
    if [[ -n "$ready" && -s "$ready" ]] && is_live "$run"; then
      held+=("$(cut -d' ' -f1 "$ready")")
    else
      release_display "$pid"
    fi
  done
  "$helper" remove-leftovers ${held[@]+"${held[@]}"}
  # The defaults of the copies no longer running, and the records of Launch Services whose copy is
  # gone.
  local running=() app plist
  for pid in $(pgrep -f "Contents/MacOS/Hubloo --scratch-service" || true); do
    app="$(ps -o command= -p "$pid" | awk '{print $1}')"
    app="${app%/Contents/MacOS/Hubloo}"
    running+=("$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist" 2>/dev/null)")
  done
  for plist in "$HOME"/Library/Preferences/com.hubloo.app.scratch.*.plist; do
    [[ -f "$plist" ]] || continue
    plist="${plist##*/}"
    plist="${plist%.plist}"
    [[ " ${running[*]-} " == *" $plist "* ]] || forget_bundle "$plist"
  done
  while IFS= read -r app; do
    [[ -e "$app" ]] || "$lsregister" -u "$app" >/dev/null 2>&1 || true
  done < <("$lsregister" -dump 2>/dev/null | awk '
    /^-+$/ { path = "" }
    /^path:/ { path = $0; sub(/^path: +/, "", path); sub(/ \(0x[0-9a-f]+\)$/, "", path) }
    /^identifier: +com\.hubloo\.app\.scratch\./ && path != "" { print path }')
  log "$("$helper" displays | wc -l | tr -d ' ') display(s) of the harness left, ${#held[@]} held by a live run"
}

# api reads the scratch service as the app does: JSON over its socket.
api() {
  local sock
  sock="$(socket)" || exit 1
  curl -sf --unix-socket "$sock" "http://hubloo$1"
}

cmd_sessions() {
  local count="${1:-20}"
  [[ "$count" =~ ^[0-9]+$ ]] || usage
  api "/v1/sessions?page_size=$count&include_archived=true" | python3 -I -c '
import json, sys
for s in json.load(sys.stdin).get("sessions", []):
    print(s["id"], s.get("title") or "-")
'
}

# cmd_pick prints three sessions of the scratch service: the longest, one compacted and a short
# one, among the hundred it lists first, then two more, one per line, each with its kind.
cmd_pick() {
  local sock
  sock="$(socket)" || exit 1
  python3 -I - "$sock" <<'EOF'
import json, socket, sys

path = sys.argv[1]


def get(target):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.connect(path)
        s.sendall(f"GET {target} HTTP/1.1\r\nHost: hubloo\r\nConnection: close\r\n\r\n".encode())
        data = b""
        while chunk := s.recv(65536):
            data += chunk
    head, _, body = data.partition(b"\r\n\r\n")
    if b"chunked" in head.lower():
        out, rest = b"", body
        while rest:
            size, _, rest = rest.partition(b"\r\n")
            n = int(size, 16)
            if n == 0:
                break
            out, rest = out + rest[:n], rest[n + 2 :]
        body = out
    return json.loads(body)


sessions = get("/v1/sessions?page_size=100&include_archived=true").get("sessions", [])
lengths = {}
for session in sessions:
    items = get(f"/v1/sessions/{session['id']}/items?limit=1").get("items", [])
    lengths[session["id"]] = int(items[-1]["position"]) if items else 0
ranked = sorted((s for s in sessions if lengths[s["id"]] > 0), key=lambda s: -lengths[s["id"]])
picked = []


def take(kind, session):
    if session and session["id"] not in [p[1] for p in picked]:
        picked.append((kind, session["id"]))


take("long", ranked[0] if ranked else None)


def compacted(session_id):
    before = 0
    for _ in range(4):
        query = f"/v1/sessions/{session_id}/items?limit=500" + (f"&before={before}" if before else "")
        page = get(query)
        items = page.get("items", [])
        if any((i.get("notice") or {}).get("kind") == "NOTICE_KIND_COMPACTED" for i in items):
            return True
        if not items or not page.get("has_more"):
            return False
        before = int(items[0]["position"])
    return False


for session in ranked[:20]:
    if compacted(session["id"]):
        take("compacted", session)
        break
short = [s for s in ranked if 4 <= lengths[s["id"]] <= 60]
take("short", short[-1] if short else (ranked[-1] if ranked else None))
for session in sessions:
    if len(picked) >= 5:
        break
    if lengths[session["id"]] > 0:
        take("recent", session)
for kind, session_id in picked:
    print(kind, session_id, lengths[session_id])
EOF
}

# cmd_smoke runs the end-to-end scenario in a run of its own: five real sessions, among them a
# compacted one and a long one, each captured at its top, middle and bottom, then a message sent
# into a short one. The PNGs go to out dir, a folder of the user alone unless one is given.
cmd_smoke() {
  local out="${1:-}"
  [[ $# -gt 0 ]] && shift
  if [[ -z "$out" ]]; then
    out="$(mktemp -d "${TMPDIR:-/tmp}/hvh-smoke.XXXXXX")"
  fi
  mkdir -p "$out"
  local started
  started="$(cmd_start)"
  export HVH_RUN="${started#export HVH_RUN=}"
  trap 'cmd_stop' EXIT
  local picks=() kind id length short=""
  if [[ $# -gt 0 ]]; then
    for id in "$@"; do picks+=("given $id"); done
  else
    while read -r kind id length; do
      picks+=("$kind $id")
      log "$kind: $id ($length items)"
    done < <(cmd_pick)
  fi
  local pick position n=0
  for pick in "${picks[@]}"; do
    read -r kind id <<<"$pick"
    n=$((n + 1))
    [[ "$kind" == short ]] && short="$id"
    app 30 open-session "$id"
    for position in top middle bottom; do
      case "$position" in
        top) app 10 scroll 0 ;;
        middle) app 10 scroll 0.5 ;;
        bottom) app 10 scroll 1 ;;
      esac
      sleep 1
      capture "$out/$n-$kind-$position.png"
    done
  done
  if [[ -n "$short" ]]; then
    app 30 open-session "$short"
    app 10 send "A message of the visual harness: no agent runs it."
    sleep 2
    capture "$out/send-short.png"
  fi
  log "smoke: $(find "$out" -name '*.png' | wc -l | tr -d ' ') captures in $out"
  echo "$out"
}

# capture writes a capture of the window to file. The app writes in the outbox of its run alone; the
# capture moves from there.
capture() {
  local file="$1" run name
  [[ ! -L "$file" && ! -d "$file" ]] || die "$file is a link or a folder"
  run="$(run_dir)" || exit 1
  name="capture-$$-$RANDOM.png"
  local out
  out="$(outbox)" || exit 1
  app 30 capture "$out/$name"
  mkdir -p "$(dirname "$file")"
  mv -f "$out/$name" "$file"
}

# app runs a command in the app under test, waiting at most timeout seconds for its answer. A
# command left unanswered says what became of the app.
app() {
  local timeout="$1"
  shift
  local sock run pid
  sock="$(socket)" || exit 1
  "$helper" run "$sock" "$timeout" "$@" && return 0
  run="$(run_dir)" || exit 1
  pid="$(cat "$run/app.pid")"
  if kill -0 "$pid" 2>/dev/null; then
    log "the app (pid $pid) runs; its windows:"
    "$helper" windows "$pid" >&2 || true
  else
    log "the app (pid $pid) quit: the supervisor stops the run"
  fi
  exit 1
}

main() {
  [[ $# -gt 0 ]] || usage
  local command="$1"
  shift
  case "$command" in
    _supervise) supervise "$@" ;;
    start) cmd_start "$@" ;;
    stop) cmd_stop ;;
    cleanup) cmd_cleanup ;;
    permissions)
      build_helper
      "$helper" permissions
      echo "session: $("$helper" state)"
      ;;
    status)
      local run
      run="$(run_dir)" || exit 1
      echo "run: $run"
      echo "display: $(cat "$run/display")"
      echo "app pid: $(cat "$run/app.pid")"
      "$helper" windows "$(cat "$run/app.pid")"
      ;;
    sessions) cmd_sessions "$@" ;;
    pick) cmd_pick ;;
    open-session)
      [[ $# -eq 1 ]] || usage
      app 30 open-session "$1"
      ;;
    open-tasks) app 30 open-tasks "$@" ;;
    drag-task | drop-task)
      [[ $# -eq 3 ]] || usage
      app 10 "$command" "$@"
      ;;
    type | theme)
      [[ $# -eq 1 ]] || usage
      app 10 "$command" "$1"
      ;;
    scroll)
      [[ $# -eq 1 ]] || usage
      case "$1" in
        top) app 10 scroll 0 ;;
        middle) app 10 scroll 0.5 ;;
        bottom) app 10 scroll 1 ;;
        *) app 10 scroll "$1" ;;
      esac
      ;;
    wheel) app 30 wheel "$@" ;;
    send)
      [[ $# -eq 1 ]] || usage
      app 10 send "$1"
      ;;
    toggle-detail) app 10 toggle-detail "${1:-1}" ;;
    zoom)
      [[ $# -eq 1 ]] || usage
      app 10 zoom "$1"
      ;;
    resize)
      [[ $# -eq 2 ]] || usage
      app 10 resize "$1" "$2"
      ;;
    key) app 10 key "$@" ;;
    press) app 10 press "$@" ;;
    set-value) app 10 set-value "$@" ;;
    click)
      [[ $# -eq 2 ]] || usage
      app 10 click "$1" "$2"
      ;;
    drag | drop)
      [[ $# -ge 3 ]] || usage
      app 10 "$command" "$@"
      ;;
    dump)
      if [[ "${1:-}" == --hits ]]; then
        app 30 hits
      else
        app 30 dump "$@"
      fi
      ;;
    screenshot)
      [[ $# -eq 1 ]] || usage
      local out="$1"
      [[ "$out" == /* ]] || out="$PWD/$out"
      capture "$out"
      echo "$out"
      ;;
    smoke) cmd_smoke "$@" ;;
    *) usage ;;
  esac
}

main "$@"
