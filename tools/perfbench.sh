#!/usr/bin/env bash
# Performance benchmark, the same scene in mina4mac and in the Wine build: tools/perfbench is a mod that pins
# WORLD_SEED, floods the start area with water, oil and lava 1 s after spawning, then logs the real time of 1800
# frames and writes a summary (fps, frame-time percentiles, fps per 300 frames) to <game dir>/perfbench.txt.
# SCENE=heavy picks the heavier scene (twice the flood, physics props, TNT), SCENE=jungle a busy scene (waves of
# enemies, fire and TNT in the Underground Jungle); the default is SCENE=flood. For
# mina4mac the run also reports the main thread's per-frame CPU side from MINA4MAC_FRAMELOG (runtime/sdl2.c):
# work_ms is the wall time from one swap's return to the next swap (vsync-independent, includes waits for job
# workers), cpu_ms its thread CPU time, swap_ms the time in the swap; median and p95 over the measured frames.
# The game is started with `-no_logo_splashes -gamemode 0`, which skips the menu; each run first deletes the run in
# progress in save00, so every run starts from a fresh world. Like tools/determinism.sh, install turns the mod
# sandbox off (the mod writes a file) and remove turns it back on. The mod is enabled only while a run goes on (the
# packaged app shares the save and, for Wine's install, the mods), so playing the game doesn't start a benchmark.
#   tools/perfbench.sh install mina4mac|wine     copy the mod in, sandbox off (game not running)
#   tools/perfbench.sh run mina4mac|wine [out]   run the benchmark once, print the summary (and copy it to out);
#                                                with UNCAPPED=1, vsync is off and the frame limit 1000 for the run
#   tools/perfbench.sh remove mina4mac|wine      disable + delete it again
# mina4mac runs build/mina4mac (or $MINA4MAC_BIN, e.g. a copy for A/B runs) with extra arguments in MINA4MAC_ARGS.
# mina4mac uses the game copy in $NOITA_DIR (default build/game, see tools/setup_game.sh). The Wine build runs a
# Wineskin-style wrapper ($NOITA_WINE_APP, default ~/Applications/Noita Sikarugir.app), unchanged apart from its
# Program Flags during the run, with the game in $NOITA_WINE_DIR (default the prefix's C:\GOG Games\Noita) and the
# save of Wine user $NOITA_WINE_USER (default Sikarugir). Keep the game window visible and the Mac otherwise idle:
# an occluded window can stall a frame for many seconds, and results vary by about ±7% between runs, so compare
# medians of interleaved runs.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${NOITA_WINE_APP:-$HOME/Applications/Noita Sikarugir.app}"
WINE_PREFIX="$APP/Contents/SharedSupport/prefix"
WINE_GAME="${NOITA_WINE_DIR:-$WINE_PREFIX/drive_c/GOG Games/Noita}"
WINE_USER="${NOITA_WINE_USER:-Sikarugir}"
ARGS=(-no_logo_splashes -gamemode 0)
dirs() {
    case "$1" in
    mina4mac) GAME="${NOITA_DIR:-build/game}" SAVE="$HOME/Library/Application Support/mina4mac/AppData/LocalLow/Nolla_Games_Noita" ;;
    wine) GAME="$WINE_GAME" SAVE="$WINE_PREFIX/drive_c/users/$WINE_USER/AppData/LocalLow/Nolla_Games_Noita" ;;
    *) echo "mina4mac or wine"; exit 2 ;;
    esac
}

set_mod() {  # set_mod <0|1>: perfbench's entry in save00/mod_config.xml
    local cfg="$SAVE/save00/mod_config.xml"
    [ -f "$cfg" ] || { echo "no $cfg (run the game once first)"; exit 1; }
    if grep -q 'name="perfbench"' "$cfg"; then
        sed -i '' -E "s/<Mod enabled=\"[01]\" name=\"perfbench\"/<Mod enabled=\"$1\" name=\"perfbench\"/" "$cfg"
    elif [ "$1" = 1 ]; then
        sed -i '' 's#</Mods>#  <Mod enabled="1" name="perfbench" settings_fold_open="0" workshop_item_id="0" >\
  </Mod>\
</Mods>#' "$cfg"
    fi
}

case "${1:-}" in
install)
    dirs "${2:-}"
    rsync -a --delete tools/perfbench/ "$GAME/mods/perfbench/"
    sed -i '' -E 's/mods_disclaimer_accepted="0"/mods_disclaimer_accepted="1"/; s/mods_sandbox_enabled="1"/mods_sandbox_enabled="0"/' \
        "$SAVE/save_shared/config.xml"
    echo "installed perfbench in $GAME (save $SAVE)" ;;
remove)
    dirs "${2:-}"
    set_mod 0
    sed -i '' -E 's/mods_sandbox_enabled="0"/mods_sandbox_enabled="1"/' "$SAVE/save_shared/config.xml"
    rm -rf "$GAME/mods/perfbench"
    echo "removed perfbench from $GAME" ;;
run)
    dirs "${2:-}"
    [ -d "$GAME/mods/perfbench" ] || { echo "run tools/perfbench.sh install $2 first"; exit 1; }
    rm -f "$GAME/perfbench.txt" "$GAME/perfbench_frames.txt"
    # -gamemode 0 keeps the saved world (the flood, holes from earlier runs) and the player's position, so every
    # run would start where the last one ended and get slower; drop the run in progress for a fresh world
    rm -rf "$SAVE/save00/world" "$SAVE/save00/player.xml" "$SAVE/save00/world_state.xml"
    echo "${SCENE:-flood}" >"$GAME/mods/perfbench/scene.txt"
    log=build/perfbench_$2.log
    CFG="$SAVE/save_shared/config.xml"
    cleanup() { :; }
    stop() { :; }
    if [ -n "${UNCAPPED:-}" ]; then  # no vsync, no frame limit: frame times show CPU headroom above 60 fps
        v=$(grep -oE ' vsync="[0-9]+"' "$CFG") f=$(grep -oE ' framerate="[0-9]+"' "$CFG")
        sed -i '' -E 's/ vsync="[0-9]+"/ vsync="0"/; s/ framerate="[0-9]+"/ framerate="1000"/' "$CFG"
        # the game writes its config on exit, so this runs after it has stopped (the EXIT traps call stop first,
        # or an interrupted run would restore the config and then have the still-running game overwrite it)
        cleanup() { sed -i '' -E "s/ vsync=\"[0-9]+\"/$v/; s/ framerate=\"[0-9]+\"/$f/" "$CFG"; }
    fi
    set_mod 1
    trap 'stop; cleanup; set_mod 0' EXIT
    if [ "$2" = mina4mac ]; then
        # shellcheck disable=SC2086
        MINA4MAC_FRAMELOG="$PWD/$GAME/perfbench_frames.txt" caffeinate -d -u "${MINA4MAC_BIN:-build/mina4mac}" "${ARGS[@]}" ${MINA4MAC_ARGS:-} >"$log" 2>&1 &
        pid=$!
        stop() { kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; }
    else
        # Direct `wine noita.exe` fails here (wineboot won't start), so launch through the wrapper with its
        # "Program Flags" set for this run only (restored on exit), and stop it with wineserver -k.
        W="$APP/Contents/SharedSupport/wine"
        plutil -replace "Program Flags" -string "${ARGS[*]}" "$APP/Contents/Info.plist"
        trap 'stop; plutil -replace "Program Flags" -string "" "$APP/Contents/Info.plist"; cleanup; set_mod 0' EXIT
        open "$APP"
        pid=
        # the game process itself (e.g. "C:\GOG Games\Noita\noita.exe ..."), not wine's short-lived helper processes
        for _ in $(seq 1 60); do pid=$(pgrep -f '^C:.*noita\.exe' | head -1 || true); [ -n "$pid" ] && break; sleep 1; done
        [ -n "$pid" ] || { echo "the wrapper didn't start noita.exe"; exit 1; }
        caffeinate -d -u -w "$pid" &
        stop() {
            WINEPREFIX="$WINE_PREFIX" DYLD_FALLBACK_LIBRARY_PATH="$W/lib:$APP/Contents/Frameworks:/usr/lib" "$W/bin/wineserver" -k || true
            sleep 2; pkill -f "$APP/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$APP/Contents/Info.plist")" || true
        }
    fi
    for _ in $(seq 1 $((${TIMEOUT:-300} * 2))); do  # TIMEOUT seconds (slow counting builds need more)
        grep -q "PERFBENCH done" "$GAME/perfbench.txt" 2>/dev/null && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.5
    done
    stop
    [ -f "$GAME/perfbench.txt" ] || { echo "no perfbench.txt (log: $log)"; exit 1; }
    if [ -f "$GAME/perfbench_frames.txt" ]; then  # the frames between the mod's start and end marks
        stat() {  # stat <column> <name>: median and p95 of that column
            awk '/^mark start/{on=1;next} /^mark end/{on=0} on&&/^f /{print $'"$1"'}' "$GAME/perfbench_frames.txt" |
                sort -n | awk -v n="$2" '{v[NR]=$1} END{if(NR) printf "PERFBENCH %s median %.2f p95 %.2f frames %d\n",
                    n, v[int((NR+1)/2)], v[int(NR*0.95+0.999)], NR}'
        }
        { stat 2 work_ms; stat 3 cpu_ms; stat 4 swap_ms; } >>"$GAME/perfbench.txt"
    fi
    tr -d '\r' <"$GAME/perfbench.txt" | sed 's/^PERFBENCH //'
    [ -z "${3:-}" ] || tr -d '\r' <"$GAME/perfbench.txt" >"$3"
    grep -q "PERFBENCH done" "$GAME/perfbench.txt" || { echo "(incomplete; log: $log)"; exit 1; }
    ! grep -q "PERFBENCH fail" "$GAME/perfbench.txt" || { echo "(the scene failed)"; exit 1; } ;;
*) sed -n '2,24p' "$0"; exit 2 ;;
esac
