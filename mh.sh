#!/bin/sh

set -u

SCRIPT_AUTHOR="oKafuChino"
SCRIPT_VERSION="1.10.2"
BIN_PATH="/usr/local/bin/mihomo"
CLI_PATH="/usr/local/bin/mh"
CONFIG_DIR="/etc/mihomo"
CONFIG_FILE="$CONFIG_DIR/config.yaml"
NODES_DB="$CONFIG_DIR/nodes.db"
PUBLIC_IP_CACHE_TTL="${MIHOMO_PUBLIC_IP_CACHE_TTL:-21600}"
LOG_DIR="${MH_LOG_DIR:-/var/log/mihomo}"
SERVICE_NAME="mihomo"
LOGROTATE_CONF_FILE="${MH_LOGROTATE_CONF_FILE:-/etc/logrotate.d/mihomo}"
LOGROTATE_STATE_FILE="${MH_LOGROTATE_STATE_FILE:-$CONFIG_DIR/logrotate.status}"
LOG_ROTATE_MAX_SIZE="10M"
LOG_ROTATE_COUNT=7
LOG_TOTAL_MAX_KIB="${MH_LOG_TOTAL_MAX_KIB:-51200}"
RUNTIME_ENV_FILE="$CONFIG_DIR/runtime.env"
NETWORK_ENV_FILE="$CONFIG_DIR/network.env"
PUBLIC_IP_CACHE_FILE="$CONFIG_DIR/public.ip"
MIHOMO_GOMEMLIMIT="${MIHOMO_GOMEMLIMIT:-}"
MIHOMO_GOGC="${MIHOMO_GOGC:-}"
MIHOMO_GOMAXPROCS="${MIHOMO_GOMAXPROCS:-}"
MIHOMO_GODEBUG_DEFAULT="madvdontneed=1"
MIHOMO_GODEBUG="${MIHOMO_GODEBUG:-}"
MIHOMO_IPV6="${MIHOMO_IPV6:-}"
MIHOMO_PREFER_IPV6="${MIHOMO_PREFER_IPV6:-}"
HY2_UP_MBPS=10000
HY2_DOWN_MBPS=10000
HY2_STREAM_RECV_WINDOW=26843546
HY2_CONN_RECV_WINDOW=67108864
SUPPORTED_PROTO_RE='^(vless-reality|hysteria2|anytls|vless-ws|ss2022|tuicv5)$'
GITHUB_API="${MIHOMO_GITHUB_API:-https://api.github.com/repos/MetaCubeX/mihomo/releases/latest}"
SCRIPT_RAW_URL="${MH_SCRIPT_RAW_URL:-https://raw.githubusercontent.com/oKafuChino/Mihomo-lite/main/mh.sh}"

red() { printf '\033[31m%s\033[0m\n' "$*"; }

C_CYAN=$(printf '\033[1;36m')
C_GREEN=$(printf '\033[1;32m')
C_YELLOW=$(printf '\033[1;33m')
C_PURPLE=$(printf '\033[1;35m')
C_RED=$(printf '\033[1;31m')
C_BOLD=$(printf '\033[1m')
C_RESET=$(printf '\033[0m')

ui_line() { printf '%s====================================================%s\n' "$C_CYAN" "$C_RESET"; }
ui_dash() { printf '%s----------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"; }
ui_title() {
  ui_line
  printf ' [*] %s%s%s\n' "$C_BOLD" "$1" "$C_RESET"
  ui_line
}
screen_title() {
  clear 2>/dev/null || true
  ui_title "$1"
}
ui_section() { printf ' %s[+] %s%s\n' "$C_YELLOW" "$1" "$C_RESET"; }
ui_prompt() { printf '%s%s%s' "$C_BOLD" "$1" "$C_RESET"; }
ui_success() { printf '%s[OK]%s %s\n' "$C_GREEN" "$C_RESET" "$1"; }
ui_warn() { printf '%s[!]%s %s\n' "$C_YELLOW" "$C_RESET" "$1"; }
ui_error() { printf '%s[x]%s %s\n' "$C_RED" "$C_RESET" "$1"; }

need_root() {
  if [ "$(id -u)" != "0" ]; then
    red "请使用 root 权限运行：sudo mh"
    exit 1
  fi
}

pause() {
  printf '\n'
  ui_prompt "按回车返回菜单..."
  read -r _ || true
}

detect_os() {
  if [ ! -r /etc/os-release ]; then
    red "无法识别系统：缺少 /etc/os-release"
    exit 1
  fi

  # shellcheck disable=SC1091
  . /etc/os-release
  os_id="${ID:-}"
  os_version="${VERSION_ID:-0}"
  os_major="${os_version%%.*}"

  case "$os_id" in
    ubuntu)
      if [ "${os_major:-0}" -lt 22 ]; then
        red "当前 Ubuntu 版本为 $os_version，本脚本要求 Ubuntu 22+。"
        exit 1
      fi
      ;;
    debian)
      if [ "${os_major:-0}" -lt 12 ]; then
        red "当前 Debian 版本为 $os_version，本脚本要求 Debian 12+。"
        exit 1
      fi
      ;;
    alpine)
      ;;
    *)
      red "暂不支持当前系统：$os_id。支持 Ubuntu 22+、Debian 12+、Alpine。"
      exit 1
      ;;
  esac
}

service_manager() {
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    printf 'systemd'
  elif command -v rc-service >/dev/null 2>&1; then
    printf 'openrc'
  else
    printf 'unknown'
  fi
}

service_status_text() {
  if [ ! -x "$BIN_PATH" ] || [ ! -f "$CONFIG_FILE" ]; then
    printf '未安装'
    return 0
  fi

  manager="$(service_manager)"
  case "$manager" in
    systemd)
      if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        printf '运行中'
      else
        printf '未运行'
      fi
      ;;
    openrc)
      if rc-service "$SERVICE_NAME" status >/dev/null 2>&1; then
        printf '运行中'
      else
        printf '未运行'
      fi
      ;;
    *)
      printf '未知'
      ;;
  esac
}

service_status_badge() {
  status_text="$(service_status_text)"
  case "$status_text" in
    运行中) printf '%s%s%s' "$C_GREEN" "$status_text" "$C_RESET" ;;
    未运行) printf '%s%s%s' "$C_RED" "$status_text" "$C_RESET" ;;
    *) printf '%s%s%s' "$C_YELLOW" "$status_text" "$C_RESET" ;;
  esac
}

node_count() {
  [ -s "$NODES_DB" ] || { printf '0'; return 0; }
  awk -F'|' -v re="$SUPPORTED_PROTO_RE" '$1 ~ re { c++ } END { printf "%d", c + 0 }' "$NODES_DB" 2>/dev/null
}

install_packages() {
  if command -v apk >/dev/null 2>&1; then
    apk add --no-cache ca-certificates "$@" </dev/null
  elif command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=15 -o Acquire::https::Timeout=15 update </dev/null || true
    apt-get install -y --no-install-recommends \
      -o Acquire::Retries=2 -o Acquire::http::Timeout=15 -o Acquire::https::Timeout=15 \
      -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
      ca-certificates "$@" </dev/null
  else
    red "未找到 apk 或 apt-get，无法自动安装依赖。"
    exit 1
  fi
}

ensure_curl() {
  command -v curl >/dev/null 2>&1 || install_packages curl
}

make_temp() {
  mktemp "$1" 2>/dev/null || {
    red "无法创建临时文件：$1"
    exit 1
  }
}

host_cpu_count() {
  if command -v nproc >/dev/null 2>&1; then
    nproc 2>/dev/null && return 0
  fi
  getconf _NPROCESSORS_ONLN 2>/dev/null || printf '1\n'
}

cpu_quota_count() {
  if [ -r /sys/fs/cgroup/cpu.max ]; then
    read -r cpu_quota cpu_period < /sys/fs/cgroup/cpu.max || true
    if [ "${cpu_quota:-max}" != "max" ]; then
      awk -v quota="$cpu_quota" -v period="$cpu_period" 'BEGIN {
        if (quota > 0 && period > 0) {
          value = int((quota + period - 1) / period);
          if (value < 1) value = 1;
          print value;
        }
      }'
      return 0
    fi
  fi

  cpu_quota_file=""
  cpu_period_file=""
  for cpu_base in /sys/fs/cgroup/cpu /sys/fs/cgroup; do
    if [ -r "$cpu_base/cpu.cfs_quota_us" ] && [ -r "$cpu_base/cpu.cfs_period_us" ]; then
      cpu_quota_file="$cpu_base/cpu.cfs_quota_us"
      cpu_period_file="$cpu_base/cpu.cfs_period_us"
      break
    fi
  done

  if [ -n "$cpu_quota_file" ]; then
    cpu_quota="$(cat "$cpu_quota_file" 2>/dev/null || printf '')"
    cpu_period="$(cat "$cpu_period_file" 2>/dev/null || printf '')"
    awk -v quota="$cpu_quota" -v period="$cpu_period" 'BEGIN {
      if (quota > 0 && period > 0) {
        value = int((quota + period - 1) / period);
        if (value < 1) value = 1;
        print value;
      }
    }'
  fi
}

cpu_quota_milli() {
  if [ -r /sys/fs/cgroup/cpu.max ]; then
    read -r cpu_quota cpu_period < /sys/fs/cgroup/cpu.max || true
    if [ "${cpu_quota:-max}" != "max" ]; then
      awk -v quota="$cpu_quota" -v period="$cpu_period" 'BEGIN {
        if (quota > 0 && period > 0) {
          value = int((quota * 1000 + period - 1) / period);
          if (value < 1) value = 1;
          print value;
        }
      }'
      return 0
    fi
  fi

  cpu_quota_file=""
  cpu_period_file=""
  for cpu_base in /sys/fs/cgroup/cpu /sys/fs/cgroup; do
    if [ -r "$cpu_base/cpu.cfs_quota_us" ] && [ -r "$cpu_base/cpu.cfs_period_us" ]; then
      cpu_quota_file="$cpu_base/cpu.cfs_quota_us"
      cpu_period_file="$cpu_base/cpu.cfs_period_us"
      break
    fi
  done

  if [ -n "$cpu_quota_file" ]; then
    cpu_quota="$(cat "$cpu_quota_file" 2>/dev/null || printf '')"
    cpu_period="$(cat "$cpu_period_file" 2>/dev/null || printf '')"
    awk -v quota="$cpu_quota" -v period="$cpu_period" 'BEGIN {
      if (quota > 0 && period > 0) {
        value = int((quota * 1000 + period - 1) / period);
        if (value < 1) value = 1;
        print value;
      }
    }'
  fi
}

cpu_quota_severely_limited() {
  cpu_milli="$(cpu_quota_milli | sed -n '1p')"
  case "$cpu_milli" in ''|*[!0-9]*) return 1 ;; esac
  [ "$cpu_milli" -lt 1000 ]
}

cpuset_cpu_count() {
  for cpuset_file in \
    /sys/fs/cgroup/cpuset.cpus.effective \
    /sys/fs/cgroup/cpuset.cpus \
    /sys/fs/cgroup/cpuset/cpuset.cpus; do
    if [ -r "$cpuset_file" ]; then
      cpuset_value="$(cat "$cpuset_file" 2>/dev/null | tr -d '[:space:]')"
      [ -n "$cpuset_value" ] || continue
      printf '%s\n' "$cpuset_value" | awk -F, '
        {
          total = 0
          for (i = 1; i <= NF; i++) {
            if ($i ~ /^[0-9]+-[0-9]+$/) {
              split($i, range, "-")
              if (range[2] >= range[1]) total += range[2] - range[1] + 1
            } else if ($i ~ /^[0-9]+$/) {
              total++
            }
          }
          if (total > 0) print total
        }'
      return 0
    fi
  done
}

effective_cpu_count() {
  quota_count="$(cpu_quota_count | sed -n '1p')"
  cpuset_count="$(cpuset_cpu_count | sed -n '1p')"
  host_count="$(host_cpu_count | sed -n '1p')"
  case "$quota_count" in ''|*[!0-9]*) quota_count="" ;; esac
  case "$cpuset_count" in ''|*[!0-9]*) cpuset_count="" ;; esac
  case "$host_count" in ''|*[!0-9]*) host_count=1 ;; esac

  cpu_count="$host_count"
  if [ -n "$quota_count" ] && [ "$quota_count" -lt "$cpu_count" ]; then
    cpu_count="$quota_count"
  fi
  if [ -n "$cpuset_count" ] && [ "$cpuset_count" -lt "$cpu_count" ]; then
    cpu_count="$cpuset_count"
  fi
  printf '%s\n' "$cpu_count"
}

cap_cpu_count() {
  cap_value="${1:-1}"
  cap_max="${2:-1}"
  case "$cap_value" in ''|*[!0-9]*) cap_value=1 ;; esac
  case "$cap_max" in ''|*[!0-9]*) cap_max=1 ;; esac
  [ "$cap_value" -ge 1 ] || cap_value=1
  [ "$cap_max" -ge 1 ] || cap_max=1
  if [ "$cap_value" -gt "$cap_max" ]; then
    printf '%s\n' "$cap_max"
  else
    printf '%s\n' "$cap_value"
  fi
}

remember_memory_limit_value() {
  memory_limit_value="$1"
  case "$memory_limit_value" in ''|max|*[!0-9]*) return 0 ;; esac
  memory_limit_value="$(awk -v value="$memory_limit_value" 'BEGIN {
    max = 4 * 1024 * 1024 * 1024 * 1024;
    if (value > 0 && value < max) printf "%.0f\n", value;
  }')"
  [ -n "$memory_limit_value" ] || return 0

  if [ -z "${best_memory_limit:-}" ]; then
    best_memory_limit="$memory_limit_value"
  else
    best_memory_limit="$(awk -v old="$best_memory_limit" -v new="$memory_limit_value" 'BEGIN {
      if (new > 0 && new < old) printf "%.0f\n", new;
      else printf "%.0f\n", old;
    }')"
  fi
}

remember_memory_limit_file() {
  memory_limit_file="$1"
  [ -r "$memory_limit_file" ] || return 0
  memory_limit_value="$(cat "$memory_limit_file" 2>/dev/null | tr -d '[:space:]')"
  remember_memory_limit_value "$memory_limit_value"
}

memory_limit_bytes() {
  best_memory_limit=""
  for memory_limit_file in \
    /sys/fs/cgroup/memory.max \
    /sys/fs/cgroup/memory/memory.limit_in_bytes \
    /sys/fs/cgroup/memory.limit_in_bytes; do
    remember_memory_limit_file "$memory_limit_file"
  done

  if [ -r /proc/self/cgroup ]; then
    while IFS=: read -r cgroup_id cgroup_controllers cgroup_path; do
      [ -n "$cgroup_id" ] || continue
      case "${cgroup_path:-/}" in
        /) cgroup_base="/sys/fs/cgroup" ;;
        *) cgroup_base="/sys/fs/cgroup$cgroup_path" ;;
      esac
      case "$cgroup_controllers" in
        '')
          remember_memory_limit_file "$cgroup_base/memory.max"
          ;;
        *memory*)
          remember_memory_limit_file "/sys/fs/cgroup/memory$cgroup_path/memory.limit_in_bytes"
          remember_memory_limit_file "$cgroup_base/memory.limit_in_bytes"
          ;;
      esac
    done < /proc/self/cgroup
  fi

  [ -n "$best_memory_limit" ] && printf '%s\n' "$best_memory_limit"
}

memory_limit_mib() {
  memory_limit_value="$(memory_limit_bytes)"
  case "$memory_limit_value" in ''|*[!0-9]*) return 0 ;; esac
  awk -v value="$memory_limit_value" 'BEGIN { printf "%d\n", int(value / 1048576) }'
}

memlimit_from_percent() {
  total_mib="$1"
  percent_value="$2"
  min_mib="$3"
  headroom_mib="$4"
  max_limit_mib="${5:-0}"
  awk -v total="$total_mib" -v percent="$percent_value" -v min="$min_mib" -v headroom="$headroom_mib" -v maxlimit="$max_limit_mib" 'BEGIN {
    value = int(total * percent / 100);
    value = int(value / 16) * 16;
    max = total - headroom;
    if (max < 32) max = int(total * 70 / 100);
    max = int(max / 16) * 16;
    if (max < 32) max = 32;
    if (value > max) value = max;
    if (maxlimit > 0 && value > maxlimit) value = maxlimit;
    if (value < min && min < max) value = min;
    if (value < 32) value = 32;
    printf "%dMiB", value;
  }'
}

recommended_runtime() {
  cpu_count="$(effective_cpu_count)"
  cpu_limited=0
  if cpu_quota_severely_limited; then
    cpu_limited=1
  fi
  memory_mib="$(memory_limit_mib)"
  case "$memory_mib" in
    ''|*[!0-9]*)
      ;;
    *)
      if [ "$memory_mib" -le 192 ]; then
        recommended_mem="$(memlimit_from_percent "$memory_mib" 60 64 48)"
        recommended_gogc="75"
        cpu_count="$(cap_cpu_count "$cpu_count" 1)"
      elif [ "$memory_mib" -le 256 ]; then
        recommended_mem="$(memlimit_from_percent "$memory_mib" 60 64 64)"
        recommended_gogc="100"
        cpu_count="$(cap_cpu_count "$cpu_count" 1)"
      elif [ "$memory_mib" -le 512 ]; then
        recommended_mem="$(memlimit_from_percent "$memory_mib" 60 96 96)"
        recommended_gogc="125"
        cpu_count="$(cap_cpu_count "$cpu_count" 2)"
      elif [ "$memory_mib" -le 1024 ]; then
        recommended_mem="$(memlimit_from_percent "$memory_mib" 60 128 128)"
        recommended_gogc="150"
      else
        case "${os_id:-}" in
          alpine)
            recommended_mem="384MiB"
            recommended_gogc="150"
            ;;
          debian|ubuntu)
            recommended_mem="512MiB"
            recommended_gogc="200"
            ;;
          *)
            recommended_mem="512MiB"
            recommended_gogc="150"
            ;;
        esac
      fi
      if [ "$cpu_limited" = "1" ]; then
        case "$recommended_gogc" in ''|*[!0-9]*) recommended_gogc="175" ;; esac
        if [ "$recommended_gogc" -lt 175 ]; then
          recommended_gogc="175"
        fi
        cpu_count="$(cap_cpu_count "$cpu_count" 1)"
      fi
      printf '%s|%s|%s' "$recommended_mem" "$recommended_gogc" "$cpu_count"
      return 0
      ;;
  esac

  case "${os_id:-}" in
    alpine)
      fallback_mem="192MiB"
      fallback_gogc="125"
      ;;
    debian|ubuntu)
      fallback_mem="384MiB"
      fallback_gogc="200"
      ;;
    *)
      fallback_mem="256MiB"
      fallback_gogc="150"
      ;;
  esac
  if [ "$cpu_limited" = "1" ]; then
    [ "$fallback_gogc" -lt 175 ] && fallback_gogc="175"
    cpu_count="$(cap_cpu_count "$cpu_count" 1)"
  fi
  printf '%s|%s|%s' "$fallback_mem" "$fallback_gogc" "$cpu_count"
}

load_runtime_tuning() {
  if [ -r "$RUNTIME_ENV_FILE" ]; then
    while IFS='=' read -r runtime_key runtime_value; do
      case "$runtime_key" in
        MIHOMO_GOMEMLIMIT)
          [ -n "$MIHOMO_GOMEMLIMIT" ] || MIHOMO_GOMEMLIMIT="$runtime_value"
          ;;
        MIHOMO_GOGC)
          [ -n "$MIHOMO_GOGC" ] || MIHOMO_GOGC="$runtime_value"
          ;;
        MIHOMO_GOMAXPROCS)
          [ -n "$MIHOMO_GOMAXPROCS" ] || MIHOMO_GOMAXPROCS="$runtime_value"
          ;;
        MIHOMO_GODEBUG)
          [ -n "$MIHOMO_GODEBUG" ] || MIHOMO_GODEBUG="$runtime_value"
          ;;
      esac
    done < "$RUNTIME_ENV_FILE"
  fi
  [ -n "$MIHOMO_GODEBUG" ] || MIHOMO_GODEBUG="$MIHOMO_GODEBUG_DEFAULT"
}

validate_runtime_tuning() {
  [ -n "$MIHOMO_GODEBUG" ] || MIHOMO_GODEBUG="$MIHOMO_GODEBUG_DEFAULT"
  case "$MIHOMO_GOGC" in
    ''|*[!0-9]*)
      red "GOGC 必须是数字。"
      exit 1
      ;;
  esac
  case "$MIHOMO_GOMEMLIMIT" in
    *[!A-Za-z0-9]*|'')
      red "GOMEMLIMIT 只能包含字母和数字，例如 192MiB。"
      exit 1
      ;;
  esac
  case "${MIHOMO_GOMAXPROCS:-}" in
    ''|*[!0-9]*)
      red "GOMAXPROCS 必须是正整数。"
      exit 1
      ;;
  esac
  if [ "$MIHOMO_GOMAXPROCS" -lt 1 ]; then
    red "GOMAXPROCS 必须大于 0。"
    exit 1
  fi
  case "$MIHOMO_GODEBUG" in
    *[!A-Za-z0-9_=,.:+-]*)
      red "GODEBUG 只能包含字母、数字和常见分隔符。"
      exit 1
      ;;
  esac
}

write_runtime_tuning() {
  mkdir -p "$CONFIG_DIR"
  {
    printf 'MIHOMO_GOMEMLIMIT=%s\n' "$MIHOMO_GOMEMLIMIT"
    printf 'MIHOMO_GOGC=%s\n' "$MIHOMO_GOGC"
    printf 'MIHOMO_GOMAXPROCS=%s\n' "$MIHOMO_GOMAXPROCS"
    printf 'MIHOMO_GODEBUG=%s\n' "$MIHOMO_GODEBUG"
  } > "$RUNTIME_ENV_FILE"
  chmod 600 "$RUNTIME_ENV_FILE"
}

apply_optimal_runtime_tuning() {
  load_runtime_tuning
  recommended="$(recommended_runtime)"
  recommended_mem="${recommended%%|*}"
  recommended_rest="${recommended#*|}"
  recommended_gogc="${recommended_rest%%|*}"
  recommended_gomaxprocs="${recommended_rest#*|}"
  [ "$recommended_gomaxprocs" = "$recommended_rest" ] && recommended_gomaxprocs="$(effective_cpu_count)"

  [ -n "$MIHOMO_GOMEMLIMIT" ] || MIHOMO_GOMEMLIMIT="$recommended_mem"
  [ -n "$MIHOMO_GOGC" ] || MIHOMO_GOGC="$recommended_gogc"
  [ -n "$MIHOMO_GOMAXPROCS" ] || MIHOMO_GOMAXPROCS="$recommended_gomaxprocs"
  [ -n "$MIHOMO_GODEBUG" ] || MIHOMO_GODEBUG="$MIHOMO_GODEBUG_DEFAULT"

  validate_runtime_tuning
  write_runtime_tuning
}

bool_value() {
  case "${1:-}" in
    1|y|Y|yes|YES|true|TRUE|on|ON|enable|ENABLE|enabled|ENABLED) printf 'true' ;;
    *) printf 'false' ;;
  esac
}

load_network_settings() {
  if [ -r "$NETWORK_ENV_FILE" ]; then
    while IFS='=' read -r network_key network_value; do
      case "$network_key" in
        MIHOMO_IPV6)
          [ -n "$MIHOMO_IPV6" ] || MIHOMO_IPV6="$network_value"
          ;;
        MIHOMO_PREFER_IPV6)
          [ -n "$MIHOMO_PREFER_IPV6" ] || MIHOMO_PREFER_IPV6="$network_value"
          ;;
      esac
    done < "$NETWORK_ENV_FILE"
  fi

  MIHOMO_IPV6="$(bool_value "${MIHOMO_IPV6:-false}")"
  MIHOMO_PREFER_IPV6="$(bool_value "${MIHOMO_PREFER_IPV6:-false}")"
}

write_network_settings() {
  mkdir -p "$CONFIG_DIR"
  {
    printf 'MIHOMO_IPV6=%s\n' "$MIHOMO_IPV6"
    printf 'MIHOMO_PREFER_IPV6=%s\n' "$MIHOMO_PREFER_IPV6"
  } > "$NETWORK_ENV_FILE"
  chmod 600 "$NETWORK_ENV_FILE"
}

listener_address() {
  load_network_settings
  if [ "$MIHOMO_IPV6" = "true" ]; then
    printf '::'
  else
    printf '0.0.0.0'
  fi
}

sanitize_db_field() {
  printf '%s' "$1" | tr -d '|\r\n'
}

sanitize_sni_field() {
  printf '%s' "$1" | tr -cd 'A-Za-z0-9._-'
}

yaml_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

is_supported_proto() {
  case "${1:-}" in
    vless-reality|hysteria2|anytls|vless-ws|ss2022|tuicv5) return 0 ;;
    *) return 1 ;;
  esac
}

detect_arch() {
  machine="$(uname -m)"
  case "$machine" in
    x86_64 | amd64) printf 'amd64' ;;
    aarch64 | arm64) printf 'arm64' ;;
    armv7l | armv7) printf 'armv7' ;;
    armv6l | armv6) printf 'armv6' ;;
    i386 | i686) printf '386' ;;
    riscv64) printf 'riscv64' ;;
    *)
      red "暂不支持当前 CPU 架构：$machine"
      exit 1
      ;;
  esac
}

latest_download_url() {
  arch="$(detect_arch)"
  printf ' %s[+] %s%s\n' "$C_YELLOW" "获取 Mihomo 最新版本信息" "$C_RESET" >&2
  download_url=""

  if [ -z "${MIHOMO_GITHUB_API:-}" ]; then
    tag_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' --connect-timeout 10 --max-time 20 "https://github.com/MetaCubeX/mihomo/releases/latest" 2>/dev/null || curl -4 -fsSLI -o /dev/null -w '%{url_effective}' --connect-timeout 10 --max-time 20 "https://github.com/MetaCubeX/mihomo/releases/latest" 2>/dev/null || true)"
    tag="${tag_url##*/}"
    case "$tag" in
      v[0-9]*)
        assets_html="$(curl -fsSL --connect-timeout 10 --max-time 20 "https://github.com/MetaCubeX/mihomo/releases/expanded_assets/$tag" 2>/dev/null || curl -4 -fsSL --connect-timeout 10 --max-time 20 "https://github.com/MetaCubeX/mihomo/releases/expanded_assets/$tag" 2>/dev/null || true)"
        if [ -n "$assets_html" ]; then
          rel_urls="$(printf '%s\n' "$assets_html" | grep -Eo "/MetaCubeX/mihomo/releases/download/[^\"]*mihomo-linux-${arch}[^\"]*\.gz" || true)"
          rel_path="$(printf '%s\n' "$rel_urls" | grep -Ei "compatible.*\.gz$" | head -n 1 || true)"
          [ -n "$rel_path" ] || rel_path="$(printf '%s\n' "$rel_urls" | head -n 1 || true)"
          [ -n "$rel_path" ] && download_url="https://github.com${rel_path}"
        fi
        ;;
    esac
  fi

  if [ -z "$download_url" ]; then
    release_json="$(curl -fsSL --connect-timeout 10 --max-time 30 "$GITHUB_API" 2>/dev/null || curl -4 -fsSL --connect-timeout 10 --max-time 30 "$GITHUB_API" 2>/dev/null || true)"
    if [ -n "$release_json" ]; then
      urls="$(printf '%s\n' "$release_json" | sed -n 's/.*"browser_download_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
      download_url="$(printf '%s\n' "$urls" | grep -Ei "mihomo-linux-${arch}.*compatible.*\.gz$" | head -n 1 || true)"
      if [ -z "$download_url" ]; then
        download_url="$(printf '%s\n' "$urls" | grep -Ei "mihomo-linux-${arch}.*\.gz$" | head -n 1 || true)"
      fi
    fi
  fi

  if [ -z "$download_url" ]; then
    red "无法获取适配 linux-$arch 的 Mihomo 下载地址（超时、GitHub API 限流或网络受限）。" >&2
    exit 1
  fi

  printf '%s' "$download_url"
}

rand_alnum() {
  length="${1:-32}"
  LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$length"
}

rand_hex() {
  bytes="${1:-4}"
  od -An -N "$bytes" -tx1 /dev/urandom | tr -d ' \n'
}

new_uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    cat /proc/sys/kernel/random/uuid
  else
    h="$(rand_hex 16)"
    printf '%s-%s-%s-%s-%s\n' \
      "$(printf '%s' "$h" | cut -c1-8)" \
      "$(printf '%s' "$h" | cut -c9-12)" \
      "$(printf '%s' "$h" | cut -c13-16)" \
      "$(printf '%s' "$h" | cut -c17-20)" \
      "$(printf '%s' "$h" | cut -c21-32)"
  fi
}

url_path() {
  value="${1:-node}"
  printf '%s' "$value" | sed 's/%/%25/g; s/ /%20/g; s/\//%2F/g; s/#/%23/g; s/?/%3F/g; s/&/%26/g; s/@/%40/g; s/:/%3A/g; s/"/%22/g; s/'\''/%27/g; s/+/%2B/g; s/=/%3D/g'
}

url_query() {
  value="${1:-}"
  printf '%s' "$value" | sed 's/%/%25/g; s/ /%20/g; s/#/%23/g; s/?/%3F/g; s/&/%26/g; s/\[/%5B/g; s/\]/%5D/g; s/:/%3A/g; s/"/%22/g; s/'\''/%27/g; s/+/%2B/g; s/=/%3D/g'
}

need_openssl() {
  if ! command -v openssl >/dev/null 2>&1; then
    red "缺少 openssl，请先在菜单输入 1 安装/补齐依赖。"
    exit 1
  fi
}

base64_urlsafe() {
  base64 | tr '+/' '-_' | tr -d '=\n'
}

base64_one_line() {
  base64 | tr -d '\n'
}

create_reality_keypair() {
  need_openssl
  key_file="$(make_temp "$CONFIG_DIR/reality.key.XXXXXX")"
  openssl genpkey -algorithm X25519 -out "$key_file" >/dev/null 2>&1 || {
    rm -f "$key_file"
    red "生成 Reality X25519 密钥失败。"
    exit 1
  }
  private_key="$(openssl pkey -in "$key_file" -outform DER 2>/dev/null | tail -c 32 | base64_urlsafe)"
  public_key="$(openssl pkey -in "$key_file" -pubout -outform DER 2>/dev/null | tail -c 32 | base64_urlsafe)"
  rm -f "$key_file"

  if [ -z "$private_key" ] || [ -z "$public_key" ]; then
    red "解析 Reality 密钥失败。"
    exit 1
  fi

  printf '%s|%s' "$private_key" "$public_key"
}

create_ss2022_password() {
  ss_cipher="${1:-2022-blake3-aes-128-gcm}"
  need_openssl
  case "$ss_cipher" in
    2022-blake3-aes-128-gcm) key_bytes=16 ;;
    2022-blake3-aes-256-gcm|2022-blake3-chacha20-poly1305) key_bytes=32 ;;
    *) key_bytes=16 ;;
  esac
  ss_key="$(openssl rand -base64 "$key_bytes" 2>/dev/null | tr -d '\r\n')"
  if [ -z "$ss_key" ]; then
    red "生成 Shadowsocks 2022 密钥失败。"
    exit 1
  fi
  printf '%s' "$ss_key"
}

create_tuicv5_credential() {
  printf '%s:%s' "$(new_uuid)" "$(rand_alnum 32)"
}

ensure_tls_cert() {
  need_openssl
  cert_name="$1"
  sni="$2"
  cert_dir="$CONFIG_DIR/certs"
  cert_file="$cert_dir/${cert_name}.crt"
  key_file="$cert_dir/${cert_name}.key"
  mkdir -p "$cert_dir"

  if [ ! -s "$cert_file" ] || [ ! -s "$key_file" ]; then
    openssl req -x509 -nodes -newkey ec \
      -pkeyopt ec_paramgen_curve:prime256v1 \
      -keyout "$key_file" \
      -out "$cert_file" \
      -subj "/CN=$sni" \
      -days 3650 >/dev/null 2>&1 || {
        red "生成 TLS 自签证书失败。"
        exit 1
      }
    chmod 600 "$key_file" "$cert_file"
  fi

  printf '%s|%s' "$cert_file" "$key_file"
}

random_port() {
  od -An -N2 -tu2 /dev/urandom | awk '{ print 20000 + ($1 % 30000) }'
}

is_ipv4() {
  printf '%s\n' "$1" | awk -F. '
    NF != 4 { exit 1 }
    {
      for (i = 1; i <= 4; i++) {
        if ($i !~ /^[0-9]+$/ || $i < 0 || $i > 255) exit 1
      }
      exit 0
    }
  '
}

is_ipv6() {
  case "$1" in
    *:*) ;;
    *) return 1 ;;
  esac
  printf '%s\n' "$1" | awk '
    {
      if ($0 !~ /^[0-9A-Fa-f:]+$/) exit 1
      value = $0
      double_colon = gsub(/::/, "", value)
      if (double_colon > 1 || $0 ~ /:::/) exit 1
      split($0, parts, ":")
      nonempty = 0
      for (i in parts) {
        if (parts[i] != "") {
          if (length(parts[i]) > 4) exit 1
          nonempty++
        }
      }
      if (double_colon == 1 && nonempty <= 7) exit 0
      if (double_colon == 0 && nonempty == 8) exit 0
      exit 1
    }
  '
}

is_ip_address() {
  is_ipv4 "$1" || is_ipv6 "$1"
}

format_link_host() {
  if is_ipv6 "$1"; then
    printf '[%s]' "$1"
  else
    printf '%s' "$1"
  fi
}

fetch_public_ipv4() {
  command -v curl >/dev/null 2>&1 || return 1
  ip="$(curl -4 -m 4 -fsSL https://api.ipify.org 2>/dev/null || true)"
  if [ -z "$ip" ]; then
    ip="$(curl -4 -m 4 -fsSL https://ifconfig.me 2>/dev/null || true)"
  fi
  ip="$(printf '%s' "$ip" | tr -d '[:space:]')"
  is_ipv4 "$ip" || return 1
  printf '%s' "$ip"
}

fetch_public_ipv6() {
  command -v curl >/dev/null 2>&1 || return 1
  ip="$(curl -6 -m 4 -fsSL https://api6.ipify.org 2>/dev/null || true)"
  if [ -z "$ip" ]; then
    ip="$(curl -6 -m 4 -fsSL https://ifconfig.me 2>/dev/null || true)"
  fi
  ip="$(printf '%s' "$ip" | tr -d '[:space:]')"
  is_ipv6 "$ip" || return 1
  printf '%s' "$ip"
}

cached_public_ip() {
  cache_family="$1"
  cache_ip=""
  cache_time=""
  cache_now="$(date +%s 2>/dev/null || printf '0')"
  if [ -r "$PUBLIC_IP_CACHE_FILE" ]; then
    cache_ip="$(awk -F= -v family="$cache_family" '$1 == family { value = $2 } END { print value }' "$PUBLIC_IP_CACHE_FILE" 2>/dev/null | tr -d '[:space:]')"
    cache_time="$(awk -F= -v family="${cache_family}_time" '$1 == family { value = $2 } END { print value }' "$PUBLIC_IP_CACHE_FILE" 2>/dev/null | tr -d '[:space:]')"
    if [ -n "$cache_ip" ]; then
      case "$cache_time" in
        '') ;;
        *[!0-9]*) return 1 ;;
        *)
          case "$PUBLIC_IP_CACHE_TTL" in ''|*[!0-9]*) return 1 ;; esac
          if [ "$cache_now" -lt "$cache_time" ] || [ $((cache_now - cache_time)) -gt "$PUBLIC_IP_CACHE_TTL" ]; then
            return 1
          fi
          ;;
      esac
      case "$cache_family" in
        ipv6) is_ipv6 "$cache_ip" || return 1 ;;
        *) is_ipv4 "$cache_ip" || return 1 ;;
      esac
      printf '%s' "$cache_ip"
      return 0
    fi

    cache_ip="$(sed -n '1p' "$PUBLIC_IP_CACHE_FILE" 2>/dev/null | sed 's/^ipv[46]=//' | tr -d '[:space:]')"
    case "$cache_family" in
      ipv6) is_ipv6 "$cache_ip" || return 1 ;;
      *) is_ipv4 "$cache_ip" || return 1 ;;
    esac
    printf '%s' "$cache_ip"
    return 0
  fi
  return 1
}

cache_public_ip() {
  cache_family="$1"
  cache_ip="$2"
  mkdir -p "$CONFIG_DIR" 2>/dev/null || true
  if [ ! -w "$CONFIG_DIR" ] && [ ! -w "$PUBLIC_IP_CACHE_FILE" ]; then
    return 0
  fi

  tmp_file="$(make_temp "$CONFIG_DIR/public-ip.XXXXXX")"
  cache_time="$(date +%s 2>/dev/null || printf '0')"
  if [ -r "$PUBLIC_IP_CACHE_FILE" ]; then
    awk -F= -v family="$cache_family" '$1 != family && $1 != family "_time" && $1 ~ /^ipv[46](_time)?$/ { print }' "$PUBLIC_IP_CACHE_FILE" > "$tmp_file" 2>/dev/null || : > "$tmp_file"
  else
    : > "$tmp_file"
  fi
  printf '%s=%s\n' "$cache_family" "$cache_ip" >> "$tmp_file"
  printf '%s_time=%s\n' "$cache_family" "$cache_time" >> "$tmp_file"
  mv "$tmp_file" "$PUBLIC_IP_CACHE_FILE"
  chmod 600 "$PUBLIC_IP_CACHE_FILE"
}

local_ip_by_family() {
  local_family="$1"
  hostname -I 2>/dev/null | tr ' ' '\n' | awk -v family="$local_family" '
    family == "ipv6" && index($0, ":") > 0 { print; exit }
    family != "ipv6" && index($0, ":") == 0 && $0 != "" { print; exit }
  '
}

public_ip_by_family() {
  ip_family="$1"

  if ip="$(cached_public_ip "$ip_family" 2>/dev/null)"; then
    printf '%s' "$ip"
    return 0
  fi

  case "$ip_family" in
    ipv6)
      if ip="$(fetch_public_ipv6 2>/dev/null)"; then
        cache_public_ip ipv6 "$ip"
        printf '%s' "$ip"
        return 0
      fi
      ip="$(local_ip_by_family ipv6)"
      ;;
    *)
      if ip="$(fetch_public_ipv4 2>/dev/null)"; then
        cache_public_ip ipv4 "$ip"
        printf '%s' "$ip"
        return 0
      fi
      ip="$(local_ip_by_family ipv4)"
      ;;
  esac

  if is_ip_address "$ip"; then
    printf '%s' "$ip"
    return 0
  fi
  return 1
}

public_ip() {
  load_network_settings

  if [ "$MIHOMO_PREFER_IPV6" = "true" ]; then
    if ip="$(public_ip_by_family ipv6 2>/dev/null)"; then
      printf '%s' "$ip"
      return 0
    fi
    if ip="$(public_ip_by_family ipv4 2>/dev/null)"; then
      printf '%s' "$ip"
      return 0
    fi
  else
    if ip="$(public_ip_by_family ipv4 2>/dev/null)"; then
      printf '%s' "$ip"
      return 0
    fi
    if [ "$MIHOMO_IPV6" = "true" ] && ip="$(public_ip_by_family ipv6 2>/dev/null)"; then
      printf '%s' "$ip"
      return 0
    fi
  fi

  printf 'YOUR_SERVER_IP'
}

render_listener_block() {
  listener_proto="$1"
  listener_name="$2"
  listener_port="$3"
  listener_address_value="$4"
  listener_cred="$5"
  listener_value2="${6:-}"
  listener_value3="${7:-}"
  listener_value4="${8:-}"
  listener_value5="${9:-}"
  listener_value6="${10:-}"

  listener_name_yaml="$(yaml_escape "$listener_name")"
  listener_address_yaml="$(yaml_escape "$listener_address_value")"

  case "$listener_proto" in
    vless-reality)
      listener_uuid_yaml="$(yaml_escape "$listener_cred")"
      listener_sni_yaml="$(yaml_escape "$listener_value2")"
      listener_dest_yaml="$(yaml_escape "$listener_value3")"
      listener_private_key_yaml="$(yaml_escape "$listener_value4")"
      listener_short_id_yaml="$(yaml_escape "$listener_value6")"
      cat <<EOF
  - name: "$listener_name_yaml"
    type: vless
    port: $listener_port
    listen: "$listener_address_yaml"
    users:
      - username: "$listener_name_yaml"
        uuid: "$listener_uuid_yaml"
    tls: true
    reality-config:
      dest: "$listener_dest_yaml"
      private-key: "$listener_private_key_yaml"
      short-id:
        - "$listener_short_id_yaml"
      server-names:
        - "$listener_sni_yaml"
EOF
      ;;
    hysteria2)
      listener_password_yaml="$(yaml_escape "$listener_cred")"
      listener_sni_yaml="$(yaml_escape "$listener_value2")"
      listener_cert_yaml="$(yaml_escape "$listener_value3")"
      listener_key_yaml="$(yaml_escape "$listener_value4")"
      listener_salamander_yaml="$(yaml_escape "$listener_value5")"
      hy2_bw="$(hy2_bandwidth_pair "$listener_value6")"
      hy2_up_mbps="${hy2_bw%%|*}"
      hy2_down_mbps="${hy2_bw#*|}"
      cat <<EOF
  - name: "$listener_name_yaml"
    type: hysteria2
    port: $listener_port
    listen: "$listener_address_yaml"
    users:
      "$listener_name_yaml": "$listener_password_yaml"
    certificate: "$listener_cert_yaml"
    private-key: "$listener_key_yaml"
    up: ${hy2_up_mbps} Mbps
    down: ${hy2_down_mbps} Mbps
    ignore-client-bandwidth: false
    bbr-profile: standard
    initial-stream-receive-window: ${HY2_STREAM_RECV_WINDOW}
    max-stream-receive-window: ${HY2_STREAM_RECV_WINDOW}
    initial-connection-receive-window: ${HY2_CONN_RECV_WINDOW}
    max-connection-receive-window: ${HY2_CONN_RECV_WINDOW}
    alpn:
      - h3
EOF
      if [ -n "$listener_value2" ] && ! is_ip_address "$listener_value2"; then
        cat <<EOF
    masquerade: "https://${listener_sni_yaml}"
EOF
      fi
      if [ -n "$listener_salamander_yaml" ]; then
        cat <<EOF
    obfs: salamander
    obfs-password: "$listener_salamander_yaml"
EOF
      fi
      ;;
    anytls)
      listener_password_yaml="$(yaml_escape "$listener_cred")"
      listener_cert_yaml="$(yaml_escape "$listener_value3")"
      listener_key_yaml="$(yaml_escape "$listener_value4")"
      cat <<EOF
  - name: "$listener_name_yaml"
    type: anytls
    port: $listener_port
    listen: "$listener_address_yaml"
    users:
      "$listener_name_yaml": "$listener_password_yaml"
    certificate: "$listener_cert_yaml"
    private-key: "$listener_key_yaml"
    padding-scheme: |
      stop=8
      0=30-45
      1=100-400
      2=400-550,c,500-1100,c,500-1100,c,450-1000,c,450-1000
      3=9-16,450-1000
      4=450-1000
      5=450-1000
      6=400-950
      7=400-950
EOF
      ;;
    vless-ws)
      listener_uuid_yaml="$(yaml_escape "$listener_cred")"
      listener_ws_path_yaml="$(yaml_escape "$listener_value2")"
      cat <<EOF
  - name: "$listener_name_yaml"
    type: vless
    port: $listener_port
    listen: "$listener_address_yaml"
    allow-insecure: true
    users:
      - username: "$listener_name_yaml"
        uuid: "$listener_uuid_yaml"
    ws-path: "$listener_ws_path_yaml"
EOF
      ;;
    ss2022)
      listener_password_yaml="$(yaml_escape "$listener_cred")"
      listener_cipher_yaml="$(yaml_escape "${listener_value2:-2022-blake3-aes-128-gcm}")"
      cat <<EOF
  - name: "$listener_name_yaml"
    type: shadowsocks
    port: $listener_port
    listen: "$listener_address_yaml"
    cipher: "$listener_cipher_yaml"
    password: "$listener_password_yaml"
    udp: true
EOF
      ;;
    tuicv5)
      tuic_uuid="${listener_cred%%:*}"
      tuic_password="${listener_cred#*:}"
      [ "$tuic_password" != "$listener_cred" ] || tuic_password="$tuic_uuid"
      tuic_uuid_yaml="$(yaml_escape "$tuic_uuid")"
      tuic_password_yaml="$(yaml_escape "$tuic_password")"
      listener_cert_yaml="$(yaml_escape "$listener_value3")"
      listener_key_yaml="$(yaml_escape "$listener_value4")"
      cat <<EOF
  - name: "$listener_name_yaml"
    type: tuic
    port: $listener_port
    listen: "$listener_address_yaml"
    users:
      "$tuic_uuid_yaml": "$tuic_password_yaml"
    certificate: "$listener_cert_yaml"
    private-key: "$listener_key_yaml"
    congestion-controller: bbr
    max-idle-time: 15000
    authentication-timeout: 1000
    alpn:
      - h3
    max-udp-relay-packet-size: 1500
EOF
      ;;
  esac
}

render_config() {
  mkdir -p "$CONFIG_DIR" "$LOG_DIR"
  load_network_settings
  cfg_ipv6="$MIHOMO_IPV6"
  cfg_listen_address="$(listener_address)"
  tmp_file="$(make_temp "$CONFIG_DIR/config.XXXXXX")"
  secret_file="$CONFIG_DIR/controller.secret"

  if [ ! -s "$secret_file" ]; then
    rand_alnum 32 > "$secret_file"
    chmod 600 "$secret_file"
  fi
  controller_secret="$(cat "$secret_file")"

  cat > "$tmp_file" <<EOF
mixed-port: 7890
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: warning
ipv6: $cfg_ipv6
external-controller: 127.0.0.1:9090
secret: "$controller_secret"
profile:
  store-selected: true
  store-fake-ip: false
dns:
  enable: true
  listen: 127.0.0.1:1053
  ipv6: $cfg_ipv6
  enhanced-mode: redir-host
  nameserver:
    - 1.1.1.1
    - 8.8.8.8
EOF

  if [ "$cfg_ipv6" = "true" ]; then
    cat >> "$tmp_file" <<'EOF'
    - 2606:4700:4700::1111
    - 2001:4860:4860::8888
EOF
  fi

  if [ -s "$NODES_DB" ]; then
    printf 'listeners:\n' >> "$tmp_file"
    while IFS='|' read -r cfg_proto cfg_node_name cfg_node_port cfg_value1 cfg_value2 cfg_value3 cfg_value4 cfg_value5 cfg_value6; do
      [ -n "$cfg_proto" ] || continue
      render_listener_block "$cfg_proto" "$cfg_node_name" "$cfg_node_port" "$cfg_listen_address" "$cfg_value1" "$cfg_value2" "$cfg_value3" "$cfg_value4" "$cfg_value5" "$cfg_value6" >> "$tmp_file"
    done < "$NODES_DB"
  else
    printf 'listeners: []\n' >> "$tmp_file"
  fi

  cat >> "$tmp_file" <<'EOF'
proxies: []
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - DIRECT
rules:
  - MATCH,DIRECT
EOF

  mv "$tmp_file" "$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE"
}

ensure_logrotate() {
  command -v logrotate >/dev/null 2>&1 || install_packages logrotate
}

write_logrotate_config() {
  mkdir -p "$LOG_DIR" "$(dirname "$LOGROTATE_CONF_FILE")"
  cat > "$LOGROTATE_CONF_FILE" <<EOF
$LOG_DIR/${SERVICE_NAME}.log $LOG_DIR/${SERVICE_NAME}.err {
    daily
    maxsize $LOG_ROTATE_MAX_SIZE
    rotate $LOG_ROTATE_COUNT
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
    su root root
}
EOF
  chmod 644 "$LOGROTATE_CONF_FILE"
}

trim_mihomo_logs() {
  case "$LOG_TOTAL_MAX_KIB" in ''|*[!0-9]*) return 1 ;; esac
  while :; do
    log_total_kib="$(du -sk "$LOG_DIR" 2>/dev/null | awk '{ print $1 + 0 }')"
    case "$log_total_kib" in ''|*[!0-9]*) return 0 ;; esac
    [ "$log_total_kib" -gt "$LOG_TOTAL_MAX_KIB" ] || return 0
    oldest_log="$(ls -1tr "$LOG_DIR/${SERVICE_NAME}.log".* "$LOG_DIR/${SERVICE_NAME}.err".* 2>/dev/null | sed -n '1p')"
    [ -n "$oldest_log" ] && [ -f "$oldest_log" ] || return 0
    rm -f "$oldest_log"
  done
}

apply_log_maintenance() {
  mkdir -p "$LOG_DIR"
  ensure_logrotate || return 1
  write_logrotate_config || return 1
  logrotate -s "$LOGROTATE_STATE_FILE" "$LOGROTATE_CONF_FILE" </dev/null >/dev/null 2>&1 || true
  trim_mihomo_logs
}

log_directory_usage() {
  du -sh "$LOG_DIR" 2>/dev/null | awk '{ print $1 }'
}

log_maintenance_menu() {
  need_root
  ensure_installed
  screen_title "日志维护与清理"
  before_usage="$(log_directory_usage)"
  [ -n "$before_usage" ] || before_usage="0"
  ui_warn "当前 Mihomo 日志占用：$before_usage"
  apply_log_maintenance || {
    ui_error "无法应用日志轮转配置。"
    return 1
  }
  ui_prompt "是否立即强制轮转并清理历史日志？输入 y 确认："
  read -r logrotate_confirm || true
  case "$logrotate_confirm" in
    y|Y|yes|YES)
      logrotate -f -s "$LOGROTATE_STATE_FILE" "$LOGROTATE_CONF_FILE" >/dev/null 2>&1 || {
        ui_error "日志轮转失败，请检查 logrotate 配置。"
        return 1
      }
      trim_mihomo_logs
      ;;
    *) ui_warn "已应用自动轮转配置，未立即强制轮转。" ;;
  esac
  after_usage="$(log_directory_usage)"
  [ -n "$after_usage" ] || after_usage="0"
  ui_success "日志维护完成，当前占用：$after_usage。"
}

write_systemd_service() {
  cat > "/etc/systemd/system/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=mihomo proxy service
Documentation=https://wiki.metacubex.one/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Environment=GOMEMLIMIT=$MIHOMO_GOMEMLIMIT
Environment=GOGC=$MIHOMO_GOGC
Environment=GOMAXPROCS=$MIHOMO_GOMAXPROCS
Environment=GODEBUG=$MIHOMO_GODEBUG
StandardOutput=append:$LOG_DIR/${SERVICE_NAME}.log
StandardError=append:$LOG_DIR/${SERVICE_NAME}.err
ExecStart=$BIN_PATH -d $CONFIG_DIR -f $CONFIG_FILE
Restart=on-failure
RestartSec=2s
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload </dev/null
  systemctl enable "$SERVICE_NAME" </dev/null >/dev/null
  systemctl restart "$SERVICE_NAME" </dev/null
}

write_openrc_service() {
  cat > "/etc/init.d/${SERVICE_NAME}" <<EOF
#!/sbin/openrc-run

description="mihomo proxy service"
command="$BIN_PATH"
command_args="-d $CONFIG_DIR -f $CONFIG_FILE"
output_log="$LOG_DIR/${SERVICE_NAME}.log"
error_log="$LOG_DIR/${SERVICE_NAME}.err"
supervisor="supervise-daemon"
respawn_delay=2
respawn_max=0
rc_ulimit="-n 1048576"
export GOMEMLIMIT="$MIHOMO_GOMEMLIMIT"
export GOGC="$MIHOMO_GOGC"
export GOMAXPROCS="$MIHOMO_GOMAXPROCS"
export GODEBUG="$MIHOMO_GODEBUG"

depend() {
  need net
}
EOF
  chmod +x "/etc/init.d/${SERVICE_NAME}"
  rc-update add "$SERVICE_NAME" default </dev/null >/dev/null
  rc-service "$SERVICE_NAME" restart </dev/null
}

restart_service() {
  manager="$(service_manager)"
  case "$manager" in
    systemd)
      systemctl daemon-reload
      systemctl restart "$SERVICE_NAME"
      ;;
    openrc)
      rc-service "$SERVICE_NAME" restart
      ;;
    *)
      red "未找到 systemd 或 OpenRC，无法管理 mihomo 服务。"
      exit 1
      ;;
  esac
}

install_core() {
  need_root
  screen_title "自动安装 Mihomo 内核"
  detect_os
  apply_optimal_runtime_tuning
  ui_success "已自动配置最优运行参数：GOMEMLIMIT=$MIHOMO_GOMEMLIMIT，GOGC=$MIHOMO_GOGC，GOMAXPROCS=$MIHOMO_GOMAXPROCS，GODEBUG=$MIHOMO_GODEBUG"
  missing_pkgs=""
  command -v curl >/dev/null 2>&1 || missing_pkgs="$missing_pkgs curl"
  command -v gzip >/dev/null 2>&1 || missing_pkgs="$missing_pkgs gzip"
  command -v openssl >/dev/null 2>&1 || missing_pkgs="$missing_pkgs openssl"
  if [ -n "$missing_pkgs" ]; then
    ui_section "安装系统依赖：$missing_pkgs"
    # shellcheck disable=SC2086
    install_packages $missing_pkgs
  else
    ui_success "系统依赖已就绪（curl / gzip / openssl）。"
  fi
  mkdir -p "$CONFIG_DIR" "$LOG_DIR"
  ui_section "配置日志轮转"
  apply_log_maintenance || ui_warn "日志轮转配置未完全应用，安装完成后可在面板中进入日志维护重试。"

  download_url="$(latest_download_url)" || exit 1
  tmp_file="$(make_temp /tmp/mihomo.XXXXXX)"
  bin_tmp="$(make_temp /tmp/mihomo-bin.XXXXXX)"

  ui_warn "下载地址：$download_url"
  ui_section "下载并安装 Mihomo 内核"
  if ! curl -fL --connect-timeout 10 --max-time 180 "$download_url" -o "$tmp_file"; then
    ui_warn "下载失败，尝试使用 IPv4 重新下载..."
    curl -4 -fL --connect-timeout 10 --max-time 180 "$download_url" -o "$tmp_file" || {
      rm -f "$tmp_file" "$bin_tmp"
      red "下载 Mihomo 内核失败：$download_url"
      exit 1
    }
  fi
  if ! gzip -dc "$tmp_file" > "$bin_tmp" || [ ! -s "$bin_tmp" ]; then
    rm -f "$tmp_file" "$bin_tmp"
    red "解压 Mihomo 内核失败，请检查下载文件是否完整。"
    exit 1
  fi
  mkdir -p "$(dirname "$BIN_PATH")"
  chmod +x "$bin_tmp"
  mv "$bin_tmp" "$BIN_PATH"
  rm -f "$tmp_file"
  chmod +x "$BIN_PATH"

  [ -f "$NODES_DB" ] || : > "$NODES_DB"
  chmod 600 "$NODES_DB"
  render_config

  ui_section "启动 Mihomo 服务"
  manager="$(service_manager)"
  case "$manager" in
    systemd) write_systemd_service ;;
    openrc) write_openrc_service ;;
    *)
      ui_error "未找到 systemd 或 OpenRC，mihomo 已安装但服务未创建。"
      exit 1
      ;;
  esac

  ui_success "mihomo 内核安装完成，服务已启动。"
}

ensure_installed() {
  if [ ! -x "$BIN_PATH" ] || [ ! -f "$CONFIG_FILE" ]; then
    red "mihomo 尚未安装，请先运行安装脚本或直接执行 mh 完成自动安装。"
    exit 1
  fi
}

node_name_exists() {
  name="$1"
  awk -F'|' -v n="$name" -v re="$SUPPORTED_PROTO_RE" '
    $1 ~ re {
      if ($2 == n) found = 1
    }
    END { exit found ? 0 : 1 }
  ' "$NODES_DB" 2>/dev/null
}

port_in_use() {
  port="$1"
  awk -F'|' -v p="$port" -v re="$SUPPORTED_PROTO_RE" '
    $1 ~ re {
      if ($3 == p) found = 1
    }
    END { exit found ? 0 : 1 }
  ' "$NODES_DB" 2>/dev/null
}

prompt_node_name() {
  proto_prefix="$1"
  default_name="$proto_prefix"
  ui_prompt "请输入节点名称（默认 $default_name）："
  read -r node_name || true
  if [ -z "$node_name" ]; then
    node_name="$default_name"
  fi
  node_name="$(printf '%s' "$node_name" | tr -cd 'A-Za-z0-9_.-')"
  if [ -z "$node_name" ]; then
    red "节点名称无效，只能包含字母、数字、下划线、点和短横线。"
    exit 1
  fi

  if node_name_exists "$node_name"; then
    red "节点 $node_name 已存在。"
    exit 1
  fi
  SELECTED_NODE_NAME="$node_name"
}

prompt_port() {
  default_port="$(random_port)"
  ui_prompt "请输入监听端口（默认 $default_port）："
  read -r node_port || true
  [ -n "$node_port" ] || node_port="$default_port"

  case "$node_port" in
    ''|*[!0-9]*)
      red "端口必须是数字。"
      exit 1
      ;;
  esac
  if [ "$node_port" -lt 1 ] || [ "$node_port" -gt 65535 ]; then
    red "端口范围必须为 1-65535。"
    exit 1
  fi

  if port_in_use "$node_port"; then
    red "端口 $node_port 已被脚本内的其他节点使用。"
    exit 1
  fi
  SELECTED_NODE_PORT="$node_port"
}

append_node() {
  printf '%s\n' "$1" >> "$NODES_DB"
  chmod 600 "$NODES_DB"
  render_config
  restart_service
}

country_profile() {
  country="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$country" in
    cn|china|中国|中國) printf '🇨🇳|China' ;;
    hk|hongkong|hong\ kong|香港) printf '🇭🇰|Hong Kong' ;;
    tw|taiwan|台湾|台灣) printf '🇹🇼|Taiwan' ;;
    jp|japan|日本) printf '🇯🇵|Japan' ;;
    kr|korea|south\ korea|韩国|韓國|南韩|南韓) printf '🇰🇷|South Korea' ;;
    sg|singapore|新加坡) printf '🇸🇬|Singapore' ;;
    us|usa|united\ states|america|美国|美國) printf '🇺🇸|United States' ;;
    uk|gb|united\ kingdom|britain|英国|英國) printf '🇬🇧|United Kingdom' ;;
    de|germany|德国|德國) printf '🇩🇪|Germany' ;;
    fr|france|法国|法國) printf '🇫🇷|France' ;;
    nl|netherlands|荷兰|荷蘭) printf '🇳🇱|Netherlands' ;;
    ch|switzerland|瑞士) printf '🇨🇭|Switzerland' ;;
    it|italy|意大利) printf '🇮🇹|Italy' ;;
    es|spain|西班牙) printf '🇪🇸|Spain' ;;
    se|sweden|瑞典) printf '🇸🇪|Sweden' ;;
    ca|canada|加拿大) printf '🇨🇦|Canada' ;;
    au|australia|澳大利亚|澳洲|澳大利亞) printf '🇦🇺|Australia' ;;
    ru|russia|俄罗斯|俄羅斯) printf '🇷🇺|Russia' ;;
    ae|uae|united\ arab\ emirates|阿联酋|阿聯酋) printf '🇦🇪|United Arab Emirates' ;;
    in|india|印度) printf '🇮🇳|India' ;;
    br|brazil|巴西) printf '🇧🇷|Brazil' ;;
    tr|turkey|土耳其) printf '🇹🇷|Turkey' ;;
    th|thailand|泰国|泰國) printf '🇹🇭|Thailand' ;;
    vn|vietnam|越南) printf '🇻🇳|Vietnam' ;;
    my|malaysia|马来西亚|馬來西亞) printf '🇲🇾|Malaysia' ;;
    id|indonesia|印度尼西亚|印尼|印度尼西亞) printf '🇮🇩|Indonesia' ;;
    ph|philippines|菲律宾|菲律賓) printf '🇵🇭|Philippines' ;;
    *) return 1 ;;
  esac
}

protocol_label() {
  case "$1" in
    vless-reality) printf 'Reality' ;;
    hysteria2) printf 'Hysteria2' ;;
    anytls) printf 'AnyTLS' ;;
    vless-ws) printf 'VLESS-WS' ;;
    ss2022) printf 'SS2022' ;;
    tuicv5) printf 'TUICv5' ;;
    *) printf '%s' "$1" ;;
  esac
}

sanitize_label() {
  sanitize_db_field "$1" | tr -d '/'
}

hy2_bandwidth_pair() {
  bw_spec="${1:-}"
  bw_up="$HY2_UP_MBPS"
  bw_down="$HY2_DOWN_MBPS"
  case "$bw_spec" in
    *:*)
      raw_up="${bw_spec%%:*}"
      raw_down="${bw_spec#*:}"
      case "$raw_up" in ''|*[!0-9]*) ;; *) [ "$raw_up" -ge 1 ] && bw_up="$raw_up" ;; esac
      case "$raw_down" in ''|*[!0-9]*) ;; *) [ "$raw_down" -ge 1 ] && bw_down="$raw_down" ;; esac
      ;;
  esac
  printf '%s|%s' "$bw_up" "$bw_down"
}

hy2_parse_bandwidth_mbps() {
  bw_input="$(printf '%s' "${1:-}" | tr -d '[:space:]')"
  bw_default="${2:-$HY2_UP_MBPS}"
  [ -n "$bw_input" ] || { printf '%s' "$bw_default"; return 0; }
  case "$bw_input" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "$bw_input" -ge 1 ] || return 1
  printf '%s' "$bw_input"
}

node_share_link() {
  proto="$1"
  node_name="$2"
  node_port="$3"
  value1="${4:-}"
  value2="${5:-}"
  value3="${6:-}"
  value4="${7:-}"
  value5="${8:-}"
  value6="${9:-}"
  server_ip="${SHARE_SERVER_IP:-$(public_ip)}"
  server_host="$(format_link_host "$server_ip")"
  link_name="$(url_path "$node_name")"

  case "$proto" in
    vless-reality)
      node_uuid="$value1"
      sni="$(url_query "$value2")"
      public_key="$(url_query "$value5")"
      short_id="$(url_query "$value6")"
      printf 'vless://%s@%s:%s?encryption=none&security=reality&sni=%s&fp=chrome&pbk=%s&sid=%s&type=tcp#%s\n' \
        "$node_uuid" "$server_host" "$node_port" "$sni" "$public_key" "$short_id" "$link_name"
      ;;
    hysteria2)
      node_password="$(url_path "$value1")"
      sni="$(url_query "$value2")"
      salamander_password="$(url_query "$value5")"
      hy2_bw="$(hy2_bandwidth_pair "$value6")"
      hy2_up_mbps="${hy2_bw%%|*}"
      hy2_down_mbps="${hy2_bw#*|}"
      if [ -n "$salamander_password" ]; then
        printf 'hysteria2://%s@%s:%s?insecure=1&sni=%s&alpn=h3&upmbps=%s&downmbps=%s&obfs=salamander&obfs-password=%s#%s\n' \
          "$node_password" "$server_host" "$node_port" "$sni" "$hy2_up_mbps" "$hy2_down_mbps" "$salamander_password" "$link_name"
      else
        printf 'hysteria2://%s@%s:%s?insecure=1&sni=%s&alpn=h3&upmbps=%s&downmbps=%s#%s\n' \
          "$node_password" "$server_host" "$node_port" "$sni" "$hy2_up_mbps" "$hy2_down_mbps" "$link_name"
      fi
      ;;
    anytls)
      node_password="$(url_path "$value1")"
      sni="$(url_query "$value2")"
      printf 'anytls://%s@%s:%s?insecure=1&sni=%s&fp=chrome#%s\n' \
        "$node_password" "$server_host" "$node_port" "$sni" "$link_name"
      ;;
    vless-ws)
      node_uuid="$value1"
      ws_path="$(url_path "$value2")"
      ws_host="${value3:-$server_host}"
      ws_host_query="$(url_query "$ws_host")"
      printf 'vless://%s@%s:%s?encryption=none&security=none&type=ws&host=%s&path=%s#%s\n' \
        "$node_uuid" "$server_host" "$node_port" "$ws_host_query" "$ws_path" "$link_name"
      ;;
    ss2022)
      node_password="$(url_path "$value1")"
      ss_cipher="$(url_path "${value2:-2022-blake3-aes-128-gcm}")"
      printf 'ss://%s:%s@%s:%s#%s\n' \
        "$ss_cipher" "$node_password" "$server_host" "$node_port" "$link_name"
      ;;
    tuicv5)
      tuic_uuid="${value1%%:*}"
      tuic_raw_password="${value1#*:}"
      [ "$tuic_raw_password" != "$value1" ] || tuic_raw_password="$tuic_uuid"
      tuic_password="$(url_path "$tuic_raw_password")"
      sni="$(url_query "$value2")"
      printf 'tuic://%s:%s@%s:%s?congestion_control=bbr&alpn=h3&sni=%s&udp_relay_mode=native&allow_insecure=1#%s\n' \
        "$tuic_uuid" "$tuic_password" "$server_host" "$node_port" "$sni" "$link_name"
      ;;
  esac
}

print_node_link() {
  proto="$1"
  node_name="$2"
  node_port="$3"
  value1="${4:-}"
  value2="${5:-}"
  value3="${6:-}"
  value4="${7:-}"
  value5="${8:-}"
  value6="${9:-}"
  if [ -z "$node_name" ] || [ -z "$node_port" ]; then
    red "生成节点链接失败：节点名称或端口为空。"
    return 1
  fi
  node_link="$(node_share_link "$proto" "$node_name" "$node_port" "$value1" "$value2" "$value3" "$value4" "$value5" "$value6")"
  cat <<EOF

${C_CYAN}----------------------------------------------------${C_RESET}
 ${C_YELLOW}[!]${C_RESET} 请确认 VPS 防火墙和云厂商安全组已放行 TCP/UDP ${C_BOLD}$node_port${C_RESET}

 ${C_GREEN}[+] 节点链接${C_RESET}
$node_link
${C_CYAN}----------------------------------------------------${C_RESET}
EOF
}

add_vless_reality_node() {
  screen_title "创建 VLESS + Reality 节点"
  prompt_node_name vless-reality
  node_name="$SELECTED_NODE_NAME"
  prompt_port
  node_port="$SELECTED_NODE_PORT"
  ui_prompt "请输入 Reality SNI（默认 www.amd.com）："
  read -r sni || true
  [ -n "$sni" ] || sni="www.amd.com"
  sni="$(sanitize_sni_field "$sni")"
  [ -n "$sni" ] || sni="www.amd.com"
  dest="${sni}:443"
  node_uuid="$(new_uuid)"
  key_pair="$(create_reality_keypair)" || exit 1
  private_key="${key_pair%%|*}"
  public_key="${key_pair#*|}"
  short_id="$(rand_hex 8)"
  append_node "vless-reality|$node_name|$node_port|$node_uuid|$sni|$dest|$private_key|$public_key|$short_id"
  ui_success "VLESS + Reality 节点已生成并重启服务。"
  print_node_link vless-reality "$node_name" "$node_port" "$node_uuid" "$sni" "$dest" "$private_key" "$public_key" "$short_id"
}

add_hysteria2_node() {
  screen_title "创建 Hysteria2 节点"
  prompt_node_name hy2
  node_name="$SELECTED_NODE_NAME"
  prompt_port
  node_port="$SELECTED_NODE_PORT"
  ui_prompt "请输入 TLS SNI / 证书域名（默认 www.amd.com）："
  read -r sni || true
  [ -n "$sni" ] || sni="www.amd.com"
  sni="$(sanitize_sni_field "$sni")"
  [ -n "$sni" ] || sni="www.amd.com"
  default_password="$(rand_alnum 32)"
  ui_prompt "请输入 Hysteria2 密码（默认随机生成）："
  read -r node_password || true
  [ -n "$node_password" ] || node_password="$default_password"
  node_password="$(printf '%s' "$node_password" | tr -cd 'A-Za-z0-9._~-')"
  [ -n "$node_password" ] || node_password="$default_password"
  ui_prompt "请输入上行最大带宽 Mbps（默认 $HY2_UP_MBPS）："
  read -r up_mbps_input || true
  hy2_up_mbps="$(hy2_parse_bandwidth_mbps "$up_mbps_input" "$HY2_UP_MBPS")" || {
    red "上行最大带宽必须是大于 0 的整数（单位 Mbps）。"
    exit 1
  }
  ui_prompt "请输入下行最大带宽 Mbps（默认 $HY2_DOWN_MBPS）："
  read -r down_mbps_input || true
  hy2_down_mbps="$(hy2_parse_bandwidth_mbps "$down_mbps_input" "$HY2_DOWN_MBPS")" || {
    red "下行最大带宽必须是大于 0 的整数（单位 Mbps）。"
    exit 1
  }
  salamander_password=""
  cert_pair="$(ensure_tls_cert "$node_name" "$sni")" || exit 1
  cert_file="${cert_pair%%|*}"
  key_file="${cert_pair#*|}"
  hy2_bandwidth="${hy2_up_mbps}:${hy2_down_mbps}"
  append_node "hysteria2|$node_name|$node_port|$node_password|$sni|$cert_file|$key_file|$salamander_password|$hy2_bandwidth"
  ui_success "Hysteria2 节点已生成并重启服务（已默认启用 HTTP/3 ALPN、BBR 回退与回落伪装）。"
  print_node_link hysteria2 "$node_name" "$node_port" "$node_password" "$sni" "$cert_file" "$key_file" "$salamander_password" "$hy2_bandwidth"
}

add_anytls_node() {
  screen_title "创建 AnyTLS 节点"
  prompt_node_name anytls
  node_name="$SELECTED_NODE_NAME"
  prompt_port
  node_port="$SELECTED_NODE_PORT"
  ui_prompt "请输入 TLS SNI / 证书域名（默认 www.amd.com）："
  read -r sni || true
  [ -n "$sni" ] || sni="www.amd.com"
  sni="$(sanitize_sni_field "$sni")"
  [ -n "$sni" ] || sni="www.amd.com"
  node_password="$(rand_alnum 32)"
  cert_pair="$(ensure_tls_cert "$node_name" "$sni")" || exit 1
  cert_file="${cert_pair%%|*}"
  key_file="${cert_pair#*|}"
  append_node "anytls|$node_name|$node_port|$node_password|$sni|$cert_file|$key_file||"
  ui_success "AnyTLS 节点已生成并重启服务（已默认启用优化填充策略与 Chrome 指纹）。"
  print_node_link anytls "$node_name" "$node_port" "$node_password" "$sni" "$cert_file" "$key_file" "" ""
}

add_vless_ws_node() {
  screen_title "创建 VLESS + WebSocket 节点"
  prompt_node_name vless-ws
  node_name="$SELECTED_NODE_NAME"
  prompt_port
  node_port="$SELECTED_NODE_PORT"
  server_ip="$(public_ip)"
  ui_prompt "请输入 WebSocket 域名/Host（你托管在Cloudflare的域名）："
  read -r ws_host || true
  [ -n "$ws_host" ] || ws_host="$server_ip"
  ws_host="$(sanitize_db_field "$ws_host")"
  default_path="/$(rand_alnum 10)"
  ui_prompt "请输入 WebSocket 路径（默认 $default_path）："
  read -r ws_path || true
  [ -n "$ws_path" ] || ws_path="$default_path"
  ws_path="$(sanitize_db_field "$ws_path")"
  case "$ws_path" in
    /*) ;;
    *) ws_path="/$ws_path" ;;
  esac
  node_uuid="$(new_uuid)"
  append_node "vless-ws|$node_name|$node_port|$node_uuid|$ws_path|$ws_host|||"
  ui_success "VLESS + WS 节点已生成并重启服务。"
  print_node_link vless-ws "$node_name" "$node_port" "$node_uuid" "$ws_path" "$ws_host" "" "" ""
}

add_ss2022_node() {
  screen_title "创建 Shadowsocks 2022 节点"
  prompt_node_name ss2022
  node_name="$SELECTED_NODE_NAME"
  prompt_port
  node_port="$SELECTED_NODE_PORT"
  cat <<EOF
 ${C_YELLOW}[+] 请选择加密方式${C_RESET}
   ${C_GREEN}1.${C_RESET} 2022-blake3-aes-128-gcm（默认）
   ${C_GREEN}2.${C_RESET} 2022-blake3-aes-256-gcm
   ${C_GREEN}3.${C_RESET} 2022-blake3-chacha20-poly1305
EOF
  ui_prompt "请输入数字选择 (1-3，默认 1)："
  read -r cipher_choice || true
  case "${cipher_choice:-1}" in
    1) ss_cipher="2022-blake3-aes-128-gcm" ;;
    2) ss_cipher="2022-blake3-aes-256-gcm" ;;
    3) ss_cipher="2022-blake3-chacha20-poly1305" ;;
    *) red "无效加密方式选择。"; exit 1 ;;
  esac
  node_password="$(create_ss2022_password "$ss_cipher")"
  append_node "ss2022|$node_name|$node_port|$node_password|$ss_cipher||||"
  ui_success "Shadowsocks 2022 节点已生成并重启服务。"
  print_node_link ss2022 "$node_name" "$node_port" "$node_password" "$ss_cipher" "" "" "" ""
}

add_tuicv5_node() {
  screen_title "创建 TUIC v5 节点"
  prompt_node_name tuicv5
  node_name="$SELECTED_NODE_NAME"
  prompt_port
  node_port="$SELECTED_NODE_PORT"
  ui_prompt "请输入 TLS SNI / 证书域名（默认 www.amd.com）："
  read -r sni || true
  [ -n "$sni" ] || sni="www.amd.com"
  sni="$(sanitize_sni_field "$sni")"
  [ -n "$sni" ] || sni="www.amd.com"
  tuic_cred="$(create_tuicv5_credential)"
  cert_pair="$(ensure_tls_cert "$node_name" "$sni")" || exit 1
  cert_file="${cert_pair%%|*}"
  key_file="${cert_pair#*|}"
  append_node "tuicv5|$node_name|$node_port|$tuic_cred|$sni|$cert_file|$key_file||"
  ui_success "TUIC v5 节点已生成并重启服务。"
  print_node_link tuicv5 "$node_name" "$node_port" "$tuic_cred" "$sni" "$cert_file" "$key_file" "" ""
}

rename_all_nodes() {
  need_root
  ensure_installed
  screen_title "一键重命名所有节点"

  if [ ! -s "$NODES_DB" ]; then
    ui_warn "当前没有节点。"
    return 0
  fi

  ui_prompt "请输入国家/地区（如 Japan、日本、US、美国）："
  read -r country_input || true
  country_input="$(sanitize_label "$country_input")"
  if [ -z "$country_input" ]; then
    ui_error "国家/地区不能为空。"
    exit 1
  fi

  country_info="$(country_profile "$country_input" || true)"
  if [ -n "$country_info" ]; then
    country_emoji="${country_info%%|*}"
    country_name="${country_info#*|}"
  else
    ui_prompt "未识别该国家，请手动输入国家旗帜 Emoji："
    read -r country_emoji || true
    country_name="$country_input"
    if [ -z "$country_emoji" ]; then
      ui_error "国家旗帜 Emoji 不能为空。"
      exit 1
    fi
  fi

  ui_prompt "请输入服务商名称："
  read -r provider || true
  provider="$(sanitize_label "$provider")"
  if [ -z "$provider" ]; then
    ui_error "服务商名称不能为空。"
    exit 1
  fi

  tmp_file="$(make_temp "$CONFIG_DIR/nodes.XXXXXX")"
  rename_map_file="$(make_temp "$CONFIG_DIR/rename-map.XXXXXX")"
  reality_count=0
  hy2_count=0
  anytls_count=0
  ws_count=0
  ss2022_count=0
  tuicv5_count=0
  while IFS='|' read -r proto node_name node_port value1 value2 value3 value4 value5 value6; do
    db_line="$(printf '%s|%s|%s|%s|%s|%s|%s|%s|%s' "$proto" "$node_name" "$node_port" "$value1" "$value2" "$value3" "$value4" "$value5" "$value6")"
    [ -n "$proto" ] || continue
    if is_supported_proto "$proto"; then
      proto_name="$(protocol_label "$proto")"
      case "$proto" in
        vless-reality) reality_count=$((reality_count + 1)); proto_count="$reality_count" ;;
        hysteria2) hy2_count=$((hy2_count + 1)); proto_count="$hy2_count" ;;
        anytls) anytls_count=$((anytls_count + 1)); proto_count="$anytls_count" ;;
        vless-ws) ws_count=$((ws_count + 1)); proto_count="$ws_count" ;;
        ss2022) ss2022_count=$((ss2022_count + 1)); proto_count="$ss2022_count" ;;
        tuicv5) tuicv5_count=$((tuicv5_count + 1)); proto_count="$tuicv5_count" ;;
      esac
      new_name="${country_emoji}${country_name}-${provider}-${proto_name}"
      if [ "$proto_count" -gt 1 ]; then
        new_name="${new_name}-${proto_count}"
      fi
      new_name="$(sanitize_db_field "$new_name")"
      printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
        "$proto" "$new_name" "$node_port" "$value1" "$value2" "$value3" "$value4" "$value5" "$value6" >> "$tmp_file"
      printf '%s|%s|%s\n' "$proto" "$node_name" "$new_name" >> "$rename_map_file"
    else
      printf '%s\n' "$db_line" >> "$tmp_file"
    fi
  done < "$NODES_DB"

  mv "$tmp_file" "$NODES_DB"
  chmod 600 "$NODES_DB"
  rm -f "$rename_map_file"
  render_config
  restart_service
  ui_success "所有节点已按 ${country_emoji}${country_name}-${provider}-协议 格式重命名。"
}

add_node() {
  need_root
  ensure_installed

  screen_title "创建代理节点"
  cat <<EOF
 ${C_YELLOW}[+] 请选择协议类型${C_RESET}
   ${C_GREEN}1.${C_RESET} VLESS + Reality
   ${C_GREEN}2.${C_RESET} Hysteria2
   ${C_GREEN}3.${C_RESET} AnyTLS
   ${C_GREEN}4.${C_RESET} VLESS + WebSocket
   ${C_GREEN}5.${C_RESET} Shadowsocks 2022
   ${C_GREEN}6.${C_RESET} TUIC v5
${C_CYAN}----------------------------------------------------${C_RESET}
   ${C_GREEN}0.${C_RESET} 返回主菜单
${C_CYAN}====================================================${C_RESET}
EOF
  ui_prompt "请输入数字选择 (0-6)："
  read -r protocol_choice || true

  case "$protocol_choice" in
    1) add_vless_reality_node ;;
    2) add_hysteria2_node ;;
    3) add_anytls_node ;;
    4) add_vless_ws_node ;;
    5) add_ss2022_node ;;
    6) add_tuicv5_node ;;
    0) return 0 ;;
    *) ui_error "无效选择，请输入 0-6。"; return 1 ;;
  esac
}

show_all_nodes() {
  if [ ! -s "$NODES_DB" ]; then
    clear 2>/dev/null || true
    ui_title "查看所有节点"
    ui_warn "当前没有节点。"
    return 1
  fi

  screen_title "查看所有节点"
  ui_section "节点列表"
  i=1
  SHARE_SERVER_IP="$(public_ip)"
  export SHARE_SERVER_IP
  sub_file="$(make_temp /tmp/mihomo-sub.XXXXXX)"
  : > "$sub_file"
  while IFS='|' read -r proto node_name node_port value1 value2 value3 value4 value5 value6; do
    [ -n "$proto" ] || continue
    if is_supported_proto "$proto"; then
      node_link="$(node_share_link "$proto" "$node_name" "$node_port" "$value1" "$value2" "$value3" "$value4" "$value5" "$value6")"
      printf ' %s%s.%s %s%s%s  protocol=%s  port=%s\n' "$C_GREEN" "$i" "$C_RESET" "$C_BOLD" "$node_name" "$C_RESET" "$proto" "$node_port"
      printf '   %s\n\n' "$node_link"
      printf '%s\n' "$node_link" >> "$sub_file"
      i=$((i + 1))
    fi
  done < "$NODES_DB"

  if [ -s "$sub_file" ]; then
    sub_base64="$(base64_one_line < "$sub_file")"
    cat <<EOF

${C_CYAN}----------------------------------------------------${C_RESET}
 ${C_YELLOW}[+] 聚合订阅 Base64${C_RESET}
$sub_base64
${C_CYAN}----------------------------------------------------${C_RESET}
EOF
  fi
  rm -f "$sub_file"
}

list_nodes() {
  if [ ! -s "$NODES_DB" ]; then
    ui_warn "当前没有节点。"
    return 1
  fi

  ui_section "可删除节点"
  i=1
  while IFS='|' read -r proto node_name node_port value1 value2 value3 value4 value5 value6; do
    [ -n "$proto" ] || continue
    if is_supported_proto "$proto"; then
      printf ' %s%s.%s %s%s%s  protocol=%s  port=%s\n' "$C_GREEN" "$i" "$C_RESET" "$C_BOLD" "$node_name" "$C_RESET" "$proto" "$node_port"
      i=$((i + 1))
    fi
  done < "$NODES_DB"
}

delete_node() {
  need_root
  ensure_installed

  screen_title "删除节点"
  list_nodes || return 0
  ui_dash
  printf ' %s0.%s 返回上一级\n' "$C_GREEN" "$C_RESET"
  printf ' %s99.%s 一键删除所有节点\n' "$C_GREEN" "$C_RESET"
  ui_dash
  ui_prompt "请输入要删除的节点编号："
  read -r choice || true

  case "$choice" in
    ''|*[!0-9]*)
      ui_error "请输入有效数字。"
      exit 1
      ;;
  esac

  if [ "$choice" = "0" ]; then
    ui_warn "已退出删除节点页面。"
    return 0
  fi

  if [ "$choice" = "99" ]; then
    ui_prompt "确认删除所有节点？输入 y 确认："
    read -r confirm_all || true
    case "$confirm_all" in
      y|Y|yes|YES) ;;
      *)
        ui_warn "已取消删除所有节点。"
        return 0
        ;;
    esac
    : > "$NODES_DB"
    chmod 600 "$NODES_DB"
    render_config
    restart_service
    ui_success "所有节点已删除，服务已重启。"
    return 0
  fi

  deleted="$(awk -F'|' -v n="$choice" -v re="$SUPPORTED_PROTO_RE" '
    $1 ~ re {
      i++
      if (i == n) { print $2; exit }
    }
  ' "$NODES_DB")"
  if [ -z "$deleted" ]; then
    ui_error "未找到编号 $choice。"
    exit 1
  fi

  ui_prompt "确认删除节点 $deleted？输入 y 确认："
  read -r confirm || true
  case "$confirm" in
    y|Y|yes|YES) ;;
    *)
      ui_warn "已取消删除。"
      return 0
      ;;
  esac

  tmp_file="$(make_temp "$CONFIG_DIR/nodes.XXXXXX")"
  awk -F'|' -v n="$choice" -v re="$SUPPORTED_PROTO_RE" '
    $1 ~ re {
      i++
      if (i == n) next
    }
    { print }
  ' "$NODES_DB" > "$tmp_file"
  mv "$tmp_file" "$NODES_DB"
  chmod 600 "$NODES_DB"
  render_config
  restart_service
  ui_success "节点 $deleted 已删除，服务已重启。"
}

show_config() {
  need_root
  ensure_installed
  screen_title "查看 YAML 配置文件"
  ui_warn "配置文件路径：$CONFIG_FILE"
  ui_dash
  if command -v less >/dev/null 2>&1; then
    less "$CONFIG_FILE"
  else
    cat "$CONFIG_FILE"
  fi
}

show_logs() {
  ensure_installed
  screen_title "查看服务实时日志"
  ui_warn "按 Ctrl+C 可停止查看日志并返回终端。"
  ui_dash
  manager="$(service_manager)"
  case "$manager" in
    systemd) journalctl -u "$SERVICE_NAME" -f --no-pager ;;
    openrc)
      touch "$LOG_DIR/${SERVICE_NAME}.log" "$LOG_DIR/${SERVICE_NAME}.err"
      tail -F "$LOG_DIR/${SERVICE_NAME}.log" "$LOG_DIR/${SERVICE_NAME}.err"
      ;;
    *)
      red "未找到 systemd 或 OpenRC，无法查看服务日志。"
      exit 1
      ;;
  esac
}

apply_runtime_service() {
  manager="$(service_manager)"
  case "$manager" in
    systemd)
      write_systemd_service
      ;;
    openrc)
      write_openrc_service
      ;;
    *)
      red "未找到 systemd 或 OpenRC，无法应用性能参数。"
      exit 1
      ;;
  esac
}

apply_saved_runtime_service() {
  need_root
  ensure_installed
  detect_os
  apply_optimal_runtime_tuning
  apply_log_maintenance
  apply_runtime_service
}

ipv6_settings_menu() {
  need_root
  ensure_installed
  load_network_settings
  current_listen="$(listener_address)"
  if [ "$MIHOMO_IPV6" = "true" ]; then
    current_ipv6="已开启"
  else
    current_ipv6="已关闭"
  fi
  if [ "$MIHOMO_PREFER_IPV6" = "true" ]; then
    current_share="优先 IPv6"
  else
    current_share="优先 IPv4"
  fi

  screen_title "IPv6 支持设置"
  cat <<EOF
 当前状态：IPv6 $current_ipv6，分享链接 $current_share，监听地址 $current_listen
${C_CYAN}----------------------------------------------------${C_RESET}
   ${C_GREEN}1.${C_RESET} 关闭 IPv6，恢复 IPv4 监听
   ${C_GREEN}2.${C_RESET} 开启 IPv6 监听，分享链接继续优先 IPv4
   ${C_GREEN}3.${C_RESET} 开启 IPv6 监听，分享链接优先 IPv6
   ${C_GREEN}4.${C_RESET} 手动设置分享 IP（IPv4 或 IPv6）
   ${C_GREEN}5.${C_RESET} 刷新公网 IP 缓存
${C_CYAN}----------------------------------------------------${C_RESET}
   ${C_GREEN}0.${C_RESET} 返回主菜单
${C_CYAN}====================================================${C_RESET}
EOF
  ui_prompt "请输入数字选择 (0-5)："
  read -r ipv6_choice || true

  case "$ipv6_choice" in
    1)
      MIHOMO_IPV6="false"
      MIHOMO_PREFER_IPV6="false"
      write_network_settings
      render_config
      restart_service
      ui_success "已关闭 IPv6，监听地址恢复为 0.0.0.0。"
      ;;
    2)
      MIHOMO_IPV6="true"
      MIHOMO_PREFER_IPV6="false"
      write_network_settings
      render_config
      restart_service
      ui_success "已开启 IPv6 监听，分享链接继续优先使用 IPv4。"
      ;;
    3)
      MIHOMO_IPV6="true"
      MIHOMO_PREFER_IPV6="true"
      write_network_settings
      render_config
      restart_service
      ui_success "已开启 IPv6 监听，分享链接将优先使用 IPv6。"
      ;;
    4)
      ui_prompt "请输入要写入分享链接的公网 IP（IPv4 或 IPv6）："
      read -r manual_ip || true
      manual_ip="$(printf '%s' "$manual_ip" | tr -d '[:space:]')"
      if is_ipv6 "$manual_ip"; then
        MIHOMO_IPV6="true"
        MIHOMO_PREFER_IPV6="true"
        write_network_settings
        cache_public_ip ipv6 "$manual_ip"
        render_config
        restart_service
        ui_success "已保存 IPv6 分享地址：$manual_ip。"
      elif is_ipv4 "$manual_ip"; then
        MIHOMO_PREFER_IPV6="false"
        write_network_settings
        cache_public_ip ipv4 "$manual_ip"
        render_config
        restart_service
        ui_success "已保存 IPv4 分享地址：$manual_ip。"
      else
        ui_error "IP 地址格式无效。"
        return 1
      fi
      ;;
    5)
      rm -f "$PUBLIC_IP_CACHE_FILE"
      ui_success "公网 IP 缓存已清空，下次查看或生成节点时会重新获取。"
      ;;
    0)
      ui_warn "已取消 IPv6 设置。"
      return 0
      ;;
    *)
      ui_error "无效选择。"
      return 1
      ;;
  esac
}

update_script() {
  need_root
  ensure_curl

  screen_title "更新管理脚本"
  tmp_file="$(make_temp /tmp/mh-update.XXXXXX)"
  ui_warn "更新来源：$SCRIPT_RAW_URL"
  ui_section "下载最新脚本"
  curl -fsSL "$SCRIPT_RAW_URL" -o "$tmp_file" || {
    rm -f "$tmp_file"
    ui_error "更新失败：无法下载最新脚本。"
    exit 1
  }

  if ! grep -q 'mihomo 一键配置管理面板' "$tmp_file"; then
    rm -f "$tmp_file"
    ui_error "更新失败：下载内容不像 mh 脚本，已取消替换。"
    exit 1
  fi

  if ! sh -n "$tmp_file" 2>/dev/null; then
    rm -f "$tmp_file"
    ui_error "更新失败：下载脚本语法检查未通过，已取消替换。"
    exit 1
  fi

  chmod +x "$tmp_file"
  mv "$tmp_file" "$CLI_PATH"
  ui_success "脚本更新完成。重新输入 mh 可打开新版管理面板。"
  if [ -x "$BIN_PATH" ] && [ -f "$CONFIG_FILE" ]; then
    ui_prompt "是否立即使用新版脚本重写服务运行参数并重启 Mihomo？[y/N]："
    read -r apply_runtime_confirm || true
    case "$apply_runtime_confirm" in
      y|Y|yes|YES)
        if "$CLI_PATH" apply-runtime >/dev/null 2>&1; then
          ui_success "已重写服务运行参数并重启 Mihomo。"
        else
          ui_warn "服务运行参数未自动应用，请手动执行 mh apply-runtime。"
        fi
        ;;
      *)
        ui_warn "如本次更新包含运行参数或服务模板变化，请执行 mh apply-runtime 后生效。"
        ;;
    esac
  fi
}

uninstall_all() {
  need_root
  screen_title "彻底卸载脚本"
  ui_warn "将停止服务，并删除 mihomo 内核、配置目录、日志目录和 mh 命令。"
  ui_prompt "确认卸载 mihomo、删除配置和 mh 命令？输入 y 确认："
  read -r confirm || true
  case "$confirm" in
    y|Y|yes|YES) ;;
    *)
      ui_warn "已取消卸载。"
      return 0
      ;;
  esac

  manager="$(service_manager)"
  case "$manager" in
    systemd)
      systemctl disable --now "$SERVICE_NAME" 2>/dev/null || true
      rm -f "/etc/systemd/system/${SERVICE_NAME}.service"
      systemctl daemon-reload 2>/dev/null || true
      ;;
    openrc)
      rc-service "$SERVICE_NAME" stop 2>/dev/null || true
      rc-update del "$SERVICE_NAME" default 2>/dev/null || true
      rm -f "/etc/init.d/${SERVICE_NAME}"
      ;;
  esac

  rm -f "$BIN_PATH" "$CLI_PATH" "$LOGROTATE_CONF_FILE"
  rm -rf "$CONFIG_DIR" "$LOG_DIR"
  ui_success "卸载完成。"
}

menu() {
  if [ ! -x "$BIN_PATH" ] || [ ! -f "$CONFIG_FILE" ]; then
    install_core
    pause
  fi

  while true; do
    clear 2>/dev/null || true
    current_status_badge="$(service_status_badge)"
    current_nodes="$(node_count)"
    load_network_settings
    if [ "$MIHOMO_IPV6" = "true" ]; then
      if [ "$MIHOMO_PREFER_IPV6" = "true" ]; then
        ipv6_summary="开启(优先v6)"
      else
        ipv6_summary="开启(优先v4)"
      fi
    else
      ipv6_summary="关闭"
    fi

    menu_choices="0-11"
    invalid_choices="0-11"

    cat <<EOF
${C_CYAN}====================================================${C_RESET}
 [*] ${C_BOLD}Mihomo 一键配置管理面板${C_RESET}
${C_CYAN}====================================================${C_RESET}
  >  ${C_BOLD}作者${C_RESET}：${C_PURPLE}${SCRIPT_AUTHOR}${C_RESET}    ${C_BOLD}版本${C_RESET}：${C_PURPLE}${SCRIPT_VERSION}${C_RESET}
  >  ${C_BOLD}状态${C_RESET}：${current_status_badge}      ${C_BOLD}节点${C_RESET}：${current_nodes} 个    ${C_BOLD}IPv6${C_RESET}：${ipv6_summary}
${C_CYAN}----------------------------------------------------${C_RESET}
 ${C_YELLOW}[+] 节点管理${C_RESET}
   ${C_GREEN} 1.${C_RESET} 创建代理节点
   ${C_GREEN} 2.${C_RESET} 查看节点与订阅
   ${C_GREEN} 3.${C_RESET} 批量重命名节点
   ${C_GREEN} 4.${C_RESET} 删除代理节点

 ${C_YELLOW}[+] 服务与网络${C_RESET}
   ${C_GREEN} 5.${C_RESET} 查看 YAML 配置
   ${C_GREEN} 6.${C_RESET} 重启 Mihomo 服务
   ${C_GREEN} 7.${C_RESET} 查看实时日志
   ${C_GREEN} 8.${C_RESET} IPv6 与分享 IP 设置
   ${C_GREEN} 9.${C_RESET} 日志维护与清理

 ${C_YELLOW}[+] 系统维护${C_RESET}
   ${C_GREEN}10.${C_RESET} 更新管理脚本
   ${C_GREEN}11.${C_RESET} 彻底卸载脚本
${C_CYAN}----------------------------------------------------${C_RESET}
   ${C_GREEN} 0.${C_RESET} 退出管理面板
${C_CYAN}====================================================${C_RESET}
EOF
    printf "${C_BOLD}请输入数字选择 ($menu_choices)：${C_RESET}"
    read -r choice || exit 0

    case "$choice" in
      1) add_node; pause ;;
      2) show_all_nodes; pause ;;
      3|33) rename_all_nodes; pause ;;
      4) delete_node; pause ;;
      5) show_config; pause ;;
      6) need_root; ensure_installed; clear 2>/dev/null || true; ui_title "重启 Mihomo 服务"; restart_service; ui_success "服务已重启。"; pause ;;
      7) show_logs ;;
      8|66) ipv6_settings_menu; pause ;;
      9|88) log_maintenance_menu; pause ;;
      10) update_script; pause ;;
      11) uninstall_all; pause ;;
      0) clear; exit 0 ;;
      *) ui_error "无效选择，请输入 $invalid_choices。"; pause ;;
    esac
  done
}

if [ "${MH_LIB_ONLY:-0}" != "1" ]; then
  case "${1:-}" in
    install) install_core ;;
    add) add_node ;;
    rename|rename-all|33) rename_all_nodes ;;
    apply-runtime|runtime-apply) apply_saved_runtime_service ;;
    ipv6|ip6|66) ipv6_settings_menu ;;
    list|nodes) show_all_nodes ;;
    config) show_config ;;
    delete|del|remove) delete_node ;;
    restart) need_root; ensure_installed; restart_service ;;
    logs|log) show_logs ;;
    logs-clean|logrotate|88) log_maintenance_menu ;;
    update) update_script ;;
    uninstall) uninstall_all ;;
    *) menu ;;
  esac
fi
