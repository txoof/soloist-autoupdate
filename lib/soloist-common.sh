# shellcheck shell=bash
# soloist-common.sh — shared helpers, sourced by the soloist-autoupdate bash scripts.
# Adapted from hifiberry/soloist-wrapper (MIT)
#
# Does not change shell options. Provides: path defaults (all overridable by
# environment variables, which is how the tests keep away from the real home),
# conf_get, log, build_date_from_version, days_since, arch_name, json_get,
# elf_ok.

: "${SOLOIST_AUTOUPDATE_HOME:=${SOLOIST_PI_HOME:-${HOME}/.local/share/soloist-autoupdate}}" # SOLOIST_PI_HOME: deprecated name
: "${SOLOIST_CONF:=${HOME}/.config/soloist/soloist.conf}"
: "${SOLOIST_BIN_DIR:=${HOME}/.local/bin}"
: "${SOLOIST_DATA_DIR:=${HOME}/.local/share/soloist}"
: "${SOLOIST_CACHE_DIR:=${HOME}/.cache/soloist}"
: "${SOLOIST_BASE_URL:=https://soloist-builds.spotifycdn.com}"
: "${SOLOIST_HEALTH_WAIT:=30}"
: "${SOLOIST_NOWPLAYING_CMD:=${SCRIPT_DIR:-.}/soloist-nowplaying}"
export SOLOIST_AUTOUPDATE_HOME SOLOIST_CONF SOLOIST_BIN_DIR SOLOIST_DATA_DIR \
       SOLOIST_CACHE_DIR SOLOIST_BASE_URL SOLOIST_HEALTH_WAIT \
       SOLOIST_NOWPLAYING_CMD

# log MESSAGE... — to stderr, prefixed with the script name.
log() {
  printf '%s: %s\n' "${0##*/}" "$*" >&2
}

# _conf_unquote RAW — shell-like unquoting WITHOUT any expansion: text inside
# single quotes is literal; outside quotes a backslash makes the next
# character literal (this is what the installer's '\'' idiom needs).
_conf_unquote() {
  local s=$1 out="" i=0 n c q=0
  n=${#s}
  while [ "$i" -lt "$n" ]; do
    c=${s:i:1}
    if [ "$q" -eq 1 ]; then
      if [ "$c" = "'" ]; then q=0; else out+=$c; fi
    else
      case $c in
        "'") q=1 ;;
        # shellcheck disable=SC1003  # literal backslash case
        '\')
          i=$((i + 1))
          out+=${s:i:1}
          ;;
        *) out+=$c ;;
      esac
    fi
    i=$((i + 1))
  done
  printf '%s' "$out"
}

# conf_get KEY [DEFAULT] — print the value of KEY from $SOLOIST_CONF, or
# DEFAULT (empty if not given) when the key is missing or its value is empty.
# The file is parsed, never sourced. Last assignment wins. Always returns 0.
conf_get() {
  local key=$1 def=${2-} line raw="" found=0 val
  if [ -r "$SOLOIST_CONF" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line%$'\r'}
      line=${line#"${line%%[![:space:]]*}"}
      case $line in
        ''|'#'*) continue ;;
      esac
      if [[ $line == "$key="* ]]; then
        raw=${line#*=}
        found=1
      fi
    done < "$SOLOIST_CONF"
  fi
  if [ "$found" -eq 1 ]; then
    raw=${raw#"${raw%%[![:space:]]*}"}
    raw=${raw%"${raw##*[![:space:]]}"}
    val=$(_conf_unquote "$raw"; printf x)
    val=${val%x}
  else
    val=""
  fi
  if [ -z "$val" ]; then val=$def; fi
  printf '%s' "$val"
  return 0
}

# build_date_from_version "<--version output>" — print YYYY-MM-DD or nothing.
# Real output: soloist 2.0.0.5 build 1787148122 (20260819) (gb24005ef46) (linux/aarch64)
# There is no ISO date in it; the build date is the YYYYMMDD token in
# parentheses. An ISO date is tried first in case a future build changes format.
build_date_from_version() {
  local text=$1 d raw
  d=$(printf '%s\n' "$text" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}' | head -n 1)
  if [ -z "$d" ]; then
    raw=$(printf '%s\n' "$text" | grep -oE '\(20[0-9]{6}\)' | head -n 1 | tr -d '()')
    if [ -n "$raw" ]; then
      d="${raw:0:4}-${raw:4:2}-${raw:6:2}"
    fi
  fi
  if [ -n "$d" ] && date -u -d "$d" +%s >/dev/null 2>&1; then
    printf '%s' "$d"
  fi
  return 0
}

# days_since YYYY-MM-DD — whole days from that date (UTC) until now; negative
# when the date is in the future. Returns 1 (prints nothing) if unparseable.
days_since() {
  local d=${1-} ts now diff
  [[ $d =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
  ts=$(date -u -d "$d 00:00:00" +%s 2>/dev/null) || return 1
  now=$(date -u +%s)
  if [ "$now" -ge "$ts" ]; then
    printf '%s' $(((now - ts) / 86400))
  else
    diff=$((ts - now))
    printf '%s' $((-((diff + 86399) / 86400)))
  fi
}

# arch_name — arm64 | arm32 | x86_64 ; returns 2 (prints nothing) otherwise.
arch_name() {
  case "$(uname -m)" in
    aarch64|arm64) printf 'arm64' ;;
    armv7l|armv6l|armv8l) printf 'arm32' ;;
    x86_64|amd64) printf 'x86_64' ;;
    *)
      log "Unsupported architecture: $(uname -m)"
      return 2
      ;;
  esac
}

# json_get FILE KEY — read one string value from a version.json written by
# soloist-fetch (one `"key": "value"` per line). Prints nothing if absent.
json_get() {
  [ -r "${1-}" ] || return 0
  sed -n 's/^[[:space:]]*"'"$2"'"[[:space:]]*:[[:space:]]*"\(.*\)",\{0,1\}[[:space:]]*$/\1/p' "$1" | head -n 1
}

# elf_ok FILE — true if FILE is an ELF executable whose machine type matches
# this CPU (uname -m). Reads only the first 20 bytes with head and od.
elf_ok() {
  local hdr endian b1 b2 mach want
  hdr=$(head -c 20 "$1" 2>/dev/null | od -An -tx1 -v | tr -d ' \n')
  [ "${hdr:0:8}" = "7f454c46" ] || return 1
  endian=${hdr:10:2}
  b1=${hdr:36:2}
  b2=${hdr:38:2}
  case $endian in
    01) mach="${b2}${b1}" ;;
    02) mach="${b1}${b2}" ;;
    *) return 1 ;;
  esac
  case "$(uname -m)" in
    aarch64|arm64) want=00b7 ;;
    armv7l|armv6l|armv8l) want=0028 ;;
    x86_64|amd64) want=003e ;;
    *) return 1 ;;
  esac
  [ "$mach" = "$want" ]
}
