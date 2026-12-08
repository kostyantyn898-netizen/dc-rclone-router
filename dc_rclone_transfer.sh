#!/usr/bin/env bash
# Double Commander -> live terminal rclone transfer runner.
#
# Launcher mode (called synchronously from dc_rclone_router.lua):
#   dc_rclone_transfer.sh <copy|move> <dst_dir> <dc_list_file>
#
# Worker mode (inside the spawned terminal):
#   dc_rclone_transfer.sh --run <copy|move> <dst_dir> <temp_list_copy>
#
# Environment overrides:
#   DC_RCLONE_TRANSFERS=4        Parallel file transfers (default: 4)
#   DC_RCLONE_CHECKERS=8         Parallel checkers (default: 8)
#   DC_RCLONE_STATS=1s           Progress refresh interval (default: 1s)
#   DC_RCLONE_CONFIRM=0          Set to 1 to ask for Enter confirmation before starting
#   DC_RCLONE_WAIT_ON_OK=0       Set to 1 to keep terminal open after a successful transfer
#   DC_RCLONE_REFRESH_UI=1       Set to 0 to disable auto-refreshing Double Commander panels via xdotool
#   DC_RCLONE_EXTRA_FLAGS=""     Extra space-separated flags passed to rclone
#   DC_RCLONE_TERMINAL=""        Force a specific terminal emulator binary
#   DC_RCLONE_RC_SOCK_DIR=""     Optional directory containing rclone-<Name>/rc.sock

set -u

TRANSFERS="${DC_RCLONE_TRANSFERS:-4}"
CHECKERS="${DC_RCLONE_CHECKERS:-8}"
STATS="${DC_RCLONE_STATS:-1s}"
CONFIRM="${DC_RCLONE_CONFIRM:-0}"
WAIT_ON_OK="${DC_RCLONE_WAIT_ON_OK:-0}"
REFRESH_UI="${DC_RCLONE_REFRESH_UI:-1}"
EXTRA_FLAGS_STR="${DC_RCLONE_EXTRA_FLAGS:-}"

norm_path() {
  local p="$1"
  if [ "$p" = "/" ]; then
    printf '/'
  else
    while [[ "$p" == */ && "$p" != "/" ]]; do
      p="${p%/}"
    done
    printf '%s' "$p"
  fi
}

unescape_mount() {
  local s="$1" out="" oct ch
  while [[ "$s" =~ ^([^\\]*)\\([0-7]{3})(.*)$ ]]; do
    out+="${BASH_REMATCH[1]}"
    oct="\\0${BASH_REMATCH[2]}"
    printf -v ch '%b' "$oct"
    out+="$ch"
    s="${BASH_REMATCH[3]}"
  done
  printf '%s' "${out}${s}"
}

# Loaded mount tables (parallel indexed arrays)
MNT_PATHS=()
MNT_REMOTES=()
MNT_BASES=()

load_rclone_mounts() {
  MNT_PATHS=()
  MNT_REMOTES=()
  MNT_BASES=()
  local mounts_file="/proc/self/mounts"
  [ -r "$mounts_file" ] || mounts_file="/proc/mounts"
  local raw_fs raw_mnt fstype _rest fs mnt remote base
  while read -r raw_fs raw_mnt fstype _rest; do
    [ "$fstype" = "fuse.rclone" ] || continue
    fs="$(unescape_mount "$raw_fs")"
    mnt="$(norm_path "$(unescape_mount "$raw_mnt")")"
    if [[ "$fs" != *:* ]]; then
      continue
    fi
    remote="${fs%%:*}"
    base="${fs#*:}"
    # Strip backend option hash suffix added by rclone mount (e.g. remote{a1B2c}: -> remote:)
    remote="${remote%%\{*}"
    if [ "$base" != "/" ]; then
      base="${base%/}"
    fi
    MNT_PATHS+=("$mnt")
    MNT_REMOTES+=("$remote")
    MNT_BASES+=("$base")
  done < "$mounts_file"
}

# Outputs: "<spec>\t<mount_path>\t<rel_path>"
# For local paths: "<local_path>\t\t"
resolve_path_info() {
  local p
  p="$(norm_path "$1")"
  local best_idx=-1 best_len=-1 i mnt mlen
  for i in "${!MNT_PATHS[@]}"; do
    mnt="${MNT_PATHS[$i]}"
    if [ "$p" = "$mnt" ] || [ "$mnt" = "/" ] || [[ "$p" == "$mnt/"* ]]; then
      mlen="${#mnt}"
      if (( mlen > best_len )); then
        best_len="$mlen"
        best_idx="$i"
      fi
    fi
  done

  if (( best_idx < 0 )); then
    printf '%s\t\t' "$p"
    return 0
  fi

  mnt="${MNT_PATHS[$best_idx]}"
  local remote="${MNT_REMOTES[$best_idx]}"
  local base="${MNT_BASES[$best_idx]}"
  local rel="${p#"$mnt"}"
  rel="${rel#/}"

  local spec
  if [ -z "$rel" ]; then
    spec="${remote}:${base}"
  elif [ -z "$base" ]; then
    spec="${remote}:${rel}"
  elif [ "$base" = "/" ]; then
    spec="${remote}:/${rel}"
  else
    spec="${remote}:${base}/${rel}"
  fi
  printf '%s\t%s\t%s' "$spec" "$mnt" "$rel"
}

join_spec() {
  local base="$1" child="$2"
  case "$base" in
    *:) printf '%s%s' "$base" "$child" ;;
    */) printf '%s%s' "$base" "$child" ;;
    *)  printf '%s/%s' "$base" "$child" ;;
  esac
}

is_subpath() {
  local child="$1" parent="$2"
  [ "$child" = "$parent" ] || [[ "$child" == "$parent/"* ]]
}

launch_in_terminal() {
  local title="$1"
  shift
  local term="${DC_RCLONE_TERMINAL:-}"
  if [ -z "$term" ]; then
    for cand in gnome-terminal xfce4-terminal konsole kitty alacritty foot tilix mate-terminal xterm; do
      if command -v "$cand" >/dev/null 2>&1; then
        term="$cand"
        break
      fi
    done
  fi
  if [ -z "$term" ]; then
    echo "dc-rclone-router: no supported terminal emulator found" >&2
    return 1
  fi

  case "$(basename -- "$term")" in
    gnome-terminal|mate-terminal)
      setsid "$term" --title="$title" -- "$@" </dev/null >/dev/null 2>&1 &
      ;;
    xfce4-terminal)
      setsid "$term" --title="$title" -x "$@" </dev/null >/dev/null 2>&1 &
      ;;
    konsole)
      setsid "$term" -p "tabtitle=$title" -e "$@" </dev/null >/dev/null 2>&1 &
      ;;
    kitty)
      setsid "$term" --title "$title" -- "$@" </dev/null >/dev/null 2>&1 &
      ;;
    alacritty|foot)
      setsid "$term" --title "$title" -e "$@" </dev/null >/dev/null 2>&1 &
      ;;
    tilix)
      setsid "$term" -t "$title" -e "$@" </dev/null >/dev/null 2>&1 &
      ;;
    *)
      setsid "$term" -T "$title" -e "$@" </dev/null >/dev/null 2>&1 &
      ;;
  esac
  return 0
}

refresh_vfs_dir() {
  local mnt="$1" rel="$2"
  [ -n "$mnt" ] || return 0
  command -v curl >/dev/null 2>&1 || return 0
  local mname sock
  mname="$(basename -- "$mnt")"
  local candidates=()
  if [ -n "${DC_RCLONE_RC_SOCK_DIR:-}" ]; then
    candidates+=("${DC_RCLONE_RC_SOCK_DIR}/rclone-${mname}/rc.sock")
  fi
  candidates+=(
    "/run/rclone-${mname}/rc.sock"
    "/run/user/$(id -u)/rclone-${mname}/rc.sock"
  )
  for sock in "${candidates[@]}"; do
    if [ -S "$sock" ]; then
      if [ -n "$rel" ]; then
        curl -fsS --max-time 5 --unix-socket "$sock" -X POST \
          --data-urlencode "dir=${rel}" "http://localhost/vfs/forget" >/dev/null 2>&1 || true
        curl -fsS --max-time 5 --unix-socket "$sock" -X POST \
          --data-urlencode "dir=${rel}" "http://localhost/vfs/refresh" >/dev/null 2>&1 || true
      else
        curl -fsS --max-time 5 --unix-socket "$sock" -X POST \
          "http://localhost/vfs/forget" >/dev/null 2>&1 || true
        curl -fsS --max-time 5 --unix-socket "$sock" -X POST \
          "http://localhost/vfs/refresh" >/dev/null 2>&1 || true
      fi
      return 0
    fi
  done
  return 0
}

refresh_dc_ui() {
  [ "$REFRESH_UI" = "1" ] || return 0
  [ -n "${DISPLAY:-}" ] || return 0
  command -v xdotool >/dev/null 2>&1 || return 0
  # Trigger Ctrl+R on both panels right after this terminal closes,
  # strictly ONLY if Double Commander regains window focus.
  # Uses getwindowpid + /proc/<pid>/comm (works on older xdotool without getwindowclassname).
  setsid bash -c '
    for _ in 1 2 3 4 5 6; do
      sleep 0.2
      wid="$(xdotool getactivewindow 2>/dev/null || true)"
      [ -n "$wid" ] || continue
      pid="$(xdotool getwindowpid "$wid" 2>/dev/null || true)"
      comm=""
      [ -n "$pid" ] && comm="$(cat "/proc/${pid}/comm" 2>/dev/null || true)"
      case "${comm,,}" in
        *doublecmd*)
          xdotool key --clearmodifiers --delay 60 ctrl+r Tab ctrl+r Tab 2>/dev/null || true
          exit 0
          ;;
        *terminal*|konsole|kitty|alacritty|foot|tilix|xterm)
          continue
          ;;
        *)
          exit 0
          ;;
      esac
    done
  ' </dev/null >/dev/null 2>&1 &
}

print_cmd() {
  printf '%s' "$1"
  shift
  local a
  for a in "$@"; do
    printf ' %q' "$a"
  done
  printf '\n'
}

# ---------------------------------------------------------------------------
# Phase 1: Launcher (runs synchronously from Double Commander, returns fast)
# ---------------------------------------------------------------------------
if [ "${1:-}" != "--run" ]; then
  MODE="${1:?mode}"
  DST_DIR="$(norm_path "${2:?dst_dir}")"
  LIST_FILE="${3:?list_file}"

  if [ "$MODE" != "copy" ] && [ "$MODE" != "move" ]; then
    echo "dc-rclone-router: unsupported mode: $MODE" >&2
    exit 2
  fi
  if [ ! -r "$LIST_FILE" ]; then
    echo "dc-rclone-router: list file unreadable: $LIST_FILE" >&2
    exit 2
  fi

  # Copy %L immediately because Double Commander removes it as soon as the Lua hook exits.
  TMPL="$(mktemp /tmp/dc-rclone-list.XXXXXX)" || exit 1
  if ! cp -- "$LIST_FILE" "$TMPL"; then
    rm -f -- "$TMPL"
    exit 1
  fi

  load_rclone_mounts
  IFS=$'\t' read -r DST_SPEC _dst_mnt _dst_rel <<< "$(resolve_path_info "$DST_DIR")"
  TITLE="rclone ${MODE} -> ${DST_SPEC}"

  SELF="$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")"
  if ! launch_in_terminal "$TITLE" "$SELF" --run "$MODE" "$DST_DIR" "$TMPL"; then
    rm -f -- "$TMPL"
    exit 1
  fi
  exit 0
fi

# ---------------------------------------------------------------------------
# Phase 2: Worker (runs interactively inside the visible terminal window)
# ---------------------------------------------------------------------------
MODE="${2:?mode}"
DST_DIR="$(norm_path "${3:?dst_dir}")"
LIST_TMP="${4:?list_tmp}"

TMP_FILES=("$LIST_TMP")
cleanup() {
  local f
  for f in "${TMP_FILES[@]}"; do
    [ -n "$f" ] && rm -f -- "$f"
  done
}
trap cleanup EXIT

if [ -t 1 ]; then
  C_BOLD=$'\033[1m'
  C_CYAN=$'\033[1;36m'
  C_GREEN=$'\033[1;32m'
  C_YELLOW=$'\033[1;33m'
  C_RED=$'\033[1;31m'
  C_DIM=$'\033[2m'
  C_RST=$'\033[0m'
else
  C_BOLD="" C_CYAN="" C_GREEN="" C_YELLOW="" C_RED="" C_DIM="" C_RST=""
fi

if ! command -v rclone >/dev/null 2>&1; then
  echo "${C_RED}ERROR: rclone is not installed or not in PATH.${C_RST}"
  read -r -p "Enter to close... " _
  exit 1
fi

load_rclone_mounts
IFS=$'\t' read -r DST_SPEC DST_MNT DST_REL <<< "$(resolve_path_info "$DST_DIR")"

mapfile -t RAW_LINES < "$LIST_TMP"

DIR_ITEMS=()
FILE_PARENTS_ORDER=()
declare -A FILE_LIST_FILES=()
declare -A FILE_COUNTS=()
declare -A REFRESH_TARGETS=()
SKIPPED=()
TOTAL_ITEMS=0

if [ -n "$DST_MNT" ]; then
  REFRESH_TARGETS["${DST_MNT}|${DST_REL}"]=1
fi

for raw in "${RAW_LINES[@]}"; do
  raw="${raw%$'\r'}"
  [ -n "$raw" ] || continue
  p="$(norm_path "$raw")"
  if [ -z "$p" ] || [ "$p" = ".." ] || [[ "$p" == */.. ]]; then
    continue
  fi
  if [ ! -e "$p" ] && [ ! -L "$p" ]; then
    SKIPPED+=("$p (does not exist)")
    continue
  fi

  parent="$(norm_path "$(dirname -- "$p")")"
  if [ "$parent" = "$DST_DIR" ]; then
    SKIPPED+=("$p (source and destination directory are identical)")
    continue
  fi

  if [ -d "$p" ]; then
    if is_subpath "$DST_DIR" "$p"; then
      SKIPPED+=("$p (cannot transfer directory into itself)")
      continue
    fi
    DIR_ITEMS+=("$p")
    TOTAL_ITEMS=$((TOTAL_ITEMS + 1))
  else
    if [ -z "${FILE_LIST_FILES[$parent]+x}" ]; then
      ff="$(mktemp /tmp/dc-rclone-files.XXXXXX)" || exit 1
      TMP_FILES+=("$ff")
      FILE_LIST_FILES["$parent"]="$ff"
      FILE_COUNTS["$parent"]=0
      FILE_PARENTS_ORDER+=("$parent")
    fi
    printf '%s\n' "$(basename -- "$p")" >> "${FILE_LIST_FILES[$parent]}"
    FILE_COUNTS["$parent"]=$(( ${FILE_COUNTS[$parent]} + 1 ))
    TOTAL_ITEMS=$((TOTAL_ITEMS + 1))
  fi

  if [ "$MODE" = "move" ]; then
    IFS=$'\t' read -r _sp src_mnt src_rel <<< "$(resolve_path_info "$parent")"
    if [ -n "$src_mnt" ]; then
      REFRESH_TARGETS["${src_mnt}|${src_rel}"]=1
    fi
  fi
done

COMMON_FLAGS=(
  --transfers "$TRANSFERS"
  --checkers "$CHECKERS"
  --update
  --progress
  --stats "$STATS"
)
if [ -n "$EXTRA_FLAGS_STR" ]; then
  # shellcheck disable=SC2206
  EXTRA_ARR=($EXTRA_FLAGS_STR)
  COMMON_FLAGS+=("${EXTRA_ARR[@]}")
fi

ACTION_LABEL="COPY (rclone copy)"
ACTION_COLOR="$C_CYAN"
if [ "$MODE" = "move" ]; then
  ACTION_LABEL="MOVE (rclone move)"
  ACTION_COLOR="$C_YELLOW"
fi

echo "${ACTION_COLOR}==================================================================${C_RST}"
echo "${C_BOLD}  Double Commander -> ${ACTION_COLOR}${ACTION_LABEL}${C_RST}"
echo "${ACTION_COLOR}==================================================================${C_RST}"
echo "  Target : ${C_BOLD}${DST_SPEC}${C_RST}"
if [ "$DST_SPEC" != "$DST_DIR" ]; then
  echo "  Mount  : ${C_DIM}${DST_DIR}${C_RST}"
fi
echo "  Flags  : ${C_DIM}--transfers ${TRANSFERS} --checkers ${CHECKERS} --update --progress --stats ${STATS}${EXTRA_FLAGS_STR:+ $EXTRA_FLAGS_STR}${C_RST}"
echo "  Items  : ${TOTAL_ITEMS}"
echo

for parent in "${FILE_PARENTS_ORDER[@]}"; do
  IFS=$'\t' read -r parent_spec _pm _pr <<< "$(resolve_path_info "$parent")"
  count="${FILE_COUNTS[$parent]}"
  echo "  ${C_CYAN}[FILES x${count}]${C_RST} from ${parent_spec}"
  shown=0
  while IFS= read -r fname; do
    if (( shown < 10 )); then
      echo "    - ${fname}"
    fi
    shown=$((shown + 1))
  done < "${FILE_LIST_FILES[$parent]}"
  if (( shown > 10 )); then
    echo "    ${C_DIM}... and $((shown - 10)) more${C_RST}"
  fi
done

for d in "${DIR_ITEMS[@]}"; do
  IFS=$'\t' read -r d_spec _dm _dr <<< "$(resolve_path_info "$d")"
  echo "  ${C_CYAN}[DIR]${C_RST}  ${d_spec}  ->  $(join_spec "$DST_SPEC" "$(basename -- "$d")")"
done

if (( ${#SKIPPED[@]} > 0 )); then
  echo
  echo "  ${C_YELLOW}Skipped:${C_RST}"
  for s in "${SKIPPED[@]}"; do
    echo "    - ${s}"
  done
fi

echo
if (( TOTAL_ITEMS == 0 )); then
  echo "${C_RED}Nothing to transfer.${C_RST}"
  read -r -p "Press Enter to close... " _
  exit 1
fi

if [ "$CONFIRM" = "1" ]; then
  read -r -p "${C_BOLD}[Enter] Start   |   [Ctrl+C] Cancel ${C_RST}" _
fi

START_TS="$(date +%s)"
OK_OPS=0
FAIL_OPS=()

# 1) Batched file transfers per source directory (uses full --transfers parallelism)
for parent in "${FILE_PARENTS_ORDER[@]}"; do
  IFS=$'\t' read -r parent_spec _pm _pr <<< "$(resolve_path_info "$parent")"
  ff="${FILE_LIST_FILES[$parent]}"
  cmd=(rclone "$MODE" "$parent_spec" "$DST_SPEC" --files-from-raw "$ff" "${COMMON_FLAGS[@]}")
  echo
  echo "${C_DIM}\$ $(print_cmd "${cmd[@]}")${C_RST}"
  if "${cmd[@]}"; then
    OK_OPS=$((OK_OPS + 1))
  else
    rc=$?
    FAIL_OPS+=("files from ${parent_spec} (exit ${rc})")
  fi
done

# 2) Directory transfers
for d in "${DIR_ITEMS[@]}"; do
  name="$(basename -- "$d")"
  IFS=$'\t' read -r d_spec _dm _dr <<< "$(resolve_path_info "$d")"
  d_dst="$(join_spec "$DST_SPEC" "$name")"
  cmd=(rclone "$MODE" "$d_spec" "$d_dst" "${COMMON_FLAGS[@]}")
  if [ "$MODE" = "move" ]; then
    cmd+=(--delete-empty-src-dirs)
  fi
  echo
  echo "${C_DIM}\$ $(print_cmd "${cmd[@]}")${C_RST}"
  if "${cmd[@]}"; then
    OK_OPS=$((OK_OPS + 1))
  else
    rc=$?
    FAIL_OPS+=("${d_spec} -> ${d_dst} (exit ${rc})")
  fi
done

# Refresh VFS caches on affected rclone mounts (best-effort via rc.sock)
for key in "${!REFRESH_TARGETS[@]}"; do
  mnt="${key%%|*}"
  rel="${key#*|}"
  refresh_vfs_dir "$mnt" "$rel"
done

END_TS="$(date +%s)"
ELAPSED=$((END_TS - START_TS))

echo
echo "=================================================================="
if (( ${#FAIL_OPS[@]} == 0 )); then
  echo "${C_GREEN}  DONE (${MODE}): ${OK_OPS} batch(es) completed in ${ELAPSED}s${C_RST}"
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -i folder-remote "rclone ${MODE}" "Done (${TOTAL_ITEMS} item(s)) -> ${DST_SPEC}" 2>/dev/null || true
  fi
  EXIT_CODE=0
else
  echo "${C_RED}  FINISHED WITH ERRORS (${#FAIL_OPS[@]} failed, ${OK_OPS} ok, ${ELAPSED}s):${C_RST}"
  for err in "${FAIL_OPS[@]}"; do
    echo "    - ${err}"
  done
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -i dialog-error "rclone ${MODE}" "Errors: ${#FAIL_OPS[@]} failed -> ${DST_SPEC}" 2>/dev/null || true
  fi
  EXIT_CODE=1
fi
echo "=================================================================="
if (( EXIT_CODE != 0 )) || [ "$WAIT_ON_OK" = "1" ]; then
  read -r -p "Press Enter to close... " _
fi
refresh_dc_ui
exit "$EXIT_CODE"
