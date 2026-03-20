#!/usr/bin/env bash

# 根据 clash/config.yaml 自动设置代理环境变量
# 规则：
# - 读取 port、socks-port、allow-lan
# - 默认主机为 127.0.0.1；若 allow-lan: true，则尝试自动探测局域网 IP（失败仍回退到 127.0.0.1）

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLASH_CONFIG="${CLASH_CONFIG:-${SCRIPT_DIR}/config.yaml}"

trim() {
  # 去掉 Windows 回车与首尾空白（避免使用 \+，以兼容基本 sed）
  sed -e 's/\r$//' -e 's/^[[:space:]][[:space:]]*//' -e 's/[[:space:]][[:space:]]*$//'
}

get_yaml_value() {
  local key="$1"
  local file="$2"
  # 用 grep+sed 提取：匹配行 -> 去注释 -> 取冒号右侧 -> 去引号与首尾空白
  grep -m1 -E "^[[:space:]]*${key}[[:space:]]*:" "$file" \
    | sed -e 's/\r$//' -e 's/#.*$//' -e 's/^[^:]*:[[:space:]]*//' \
    | tr -d '"' \
    | tr -d "'" \
    | sed -e 's/\r$//' -e 's/^[[:space:]][[:space:]]*//' -e 's/[[:space:]][[:space:]]*$//'
}

detect_host() {
  # allow-lan 为 true 时尽量给出一个本机可达 IP；失败回退 127.0.0.1
  if command -v ip >/dev/null 2>&1; then
    ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++){if($i=="src"){print $(i+1); exit}}}' | head -n1
  fi
}

is_port_listening() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -lntp 2>/dev/null | grep -q ":${port} "
  else
    netstat -tulpn 2>/dev/null | grep -q ":${port}"
  fi
}

resolve_config() {
  if [ ! -f "$CLASH_CONFIG" ]; then
    echo -e "\033[31m[!] 未找到配置文件：$CLASH_CONFIG\033[0m"
    return 1
  fi

  HTTP_PORT="$(get_yaml_value port "$CLASH_CONFIG")"
  SOCKS_PORT="$(get_yaml_value socks-port "$CLASH_CONFIG")"
  ALLOW_LAN="$(get_yaml_value allow-lan "$CLASH_CONFIG")"

  # 兜底（当配置未写对应项时）
  [ -z "$HTTP_PORT" ] && HTTP_PORT=7890
  [ -z "$SOCKS_PORT" ] && SOCKS_PORT=7891

  # 默认本机使用回环地址，除非显式指定 PROXY_HOST
  HOST="${PROXY_HOST:-127.0.0.1}"
}

print_proxy_vars() {
  echo "http_proxy=$http_proxy"
  echo "https_proxy=$https_proxy"
  echo "all_proxy=$all_proxy"
  echo "no_proxy=$no_proxy"
}

# 开启系统代理
proxy_on() {
  resolve_config || return 1

  # 检查 Clash 是否在监听 HTTP 端口
  if ! is_port_listening "$HTTP_PORT"; then
    echo -e "\033[31m[!] Clash未监听端口 :${HTTP_PORT}，无法设置代理\033[0m"
    echo -e "\033[32m[+] 尝试重启Clash...\033[0m"

    # 若外部定义了 stop_clash/start_clash，就调用；否则跳过
    if declare -f stop_clash >/dev/null 2>&1; then
      stop_clash || true
    fi
    if declare -f start_clash >/dev/null 2>&1; then
      if start_clash; then
        echo -e "\033[32m[√] Clash重启成功，继续设置代理\033[0m"
      else
        echo -e "\033[31m[×] Clash重启失败，无法设置代理\033[0m"
        return 1
      fi
    else
      echo -e "\033[33m[!] 未定义 start_clash，跳过重启步骤\033[0m"
    fi

    # 再次检查
    if ! is_port_listening "$HTTP_PORT"; then
      echo -e "\033[31m[×] Clash仍未监听 :${HTTP_PORT}，放弃设置代理\033[0m"
      return 1
    fi
  fi

  # 统一设置环境变量（小写与大写）
  export http_proxy="http://${HOST}:${HTTP_PORT}"
  export https_proxy="http://${HOST}:${HTTP_PORT}"
  export all_proxy="socks5://${HOST}:${SOCKS_PORT}"
  export no_proxy="localhost,127.0.0.1,::1"
  export HTTP_PROXY="$http_proxy"
  export HTTPS_PROXY="$https_proxy"
  export ALL_PROXY="$all_proxy"
  export NO_PROXY="$no_proxy"

  echo -e "\033[32m[√] 已开启代理 -> ${HOST} (HTTP:${HTTP_PORT}, SOCKS5:${SOCKS_PORT})\033[0m"
  print_proxy_vars
}

# 关闭系统代理
proxy_off() {
  unset http_proxy https_proxy all_proxy no_proxy
  unset HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY
  echo -e "\033[31m[×] 已关闭代理\033[0m"
}

# 仅输出 export/unset 语句，供 eval 使用（不在脚本进程内直接 export）
emit_env_on() {
  resolve_config || return 1
  echo "export http_proxy=http://${HOST}:${HTTP_PORT}"
  echo "export https_proxy=http://${HOST}:${HTTP_PORT}"
  echo "export all_proxy=socks5://${HOST}:${SOCKS_PORT}"
  echo "export no_proxy=localhost,127.0.0.1,::1"
  echo "export HTTP_PROXY=\$http_proxy"
  echo "export HTTPS_PROXY=\$https_proxy"
  echo "export ALL_PROXY=\$all_proxy"
  echo "export NO_PROXY=\$no_proxy"
}

emit_env_off() {
  echo "unset http_proxy https_proxy all_proxy no_proxy"
  echo "unset HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY"
}

# === Clash 控制接口（选节点）===

get_controller_info() {
  local ext
  ext="$(get_yaml_value external-controller "$CLASH_CONFIG")"
  if [ -z "$ext" ]; then
    echo ""; return 1
  fi
  local host="${ext%%:*}"
  local port="${ext##*:}"
  # 0.0.0.0 / :: 只用于监听，作为客户端访问时用 127.0.0.1
  if [ "$host" = "0.0.0.0" ] || [ "$host" = "::" ]; then
    host="127.0.0.1"
  fi
  echo "http://${host}:${port}"
}

get_controller_secret() {
  get_yaml_value secret "$CLASH_CONFIG"
}

clash_api() {
  # 用法：clash_api METHOD PATH [DATA_JSON]
  local method="$1"; shift
  local path="$1"; shift
  local data_json="${1:-}"
  local base
  base="$(get_controller_info)" || return 1
  if [ -z "$base" ]; then
    echo -e "\033[31m[!] external-controller 未配置\033[0m" >&2
    return 1
  fi
  local secret
  secret="$(get_controller_secret)"
  local auth_arg=()
  [ -n "$secret" ] && auth_arg=(-H "Authorization: Bearer ${secret}")
  if [ -n "$data_json" ]; then
    curl -sS -X "$method" "${base}${path}" -H 'Content-Type: application/json' "${auth_arg[@]}" --data "$data_json"
  else
    curl -sS -X "$method" "${base}${path}" "${auth_arg[@]}"
  fi
}

list_groups() {
  clash_api GET /proxies | sed -n '1,200p'
}

group_status() {
  local group="$1"
  if [ -z "$group" ]; then
    echo "用法: group_status <分组名> (如: Proxy)"; return 1
  fi
  clash_api GET "/proxies/${group}" | sed -n '1,200p'
}

list_group_choices() {
  local group="$1"
  if [ -z "$group" ]; then
    echo "用法: list_group_choices <分组名>"; return 1
  fi
  # 简单提取 now 与 all 列表
  local json
  json="$(clash_api GET "/proxies/${group}")" || return 1
  echo "$json" | awk -v RS= '{print}' | sed -n '1,200p' | {
    read -r all
    printf "当前: %s\n" "$(printf '%s' "$json" | sed -n 's/.*\"now\"\s*:\s*\"\([^\"]*\)\".*/\1/p')"
    printf "可选: \n"
    printf '%s\n' "$json" | sed -n 's/.*\"all\"\s*:\s*\[\(.*\)\].*/\1/p' | tr ',' '\n' | sed 's/[\"\[\]]//g;s/^\s\+//;s/\s\+$//'
  }
}

select_node() {
  local group="$1"; shift
  local node="$*"
  if [ -z "$group" ] || [ -z "$node" ]; then
    echo "用法: select_node <分组名> <节点名>"; return 1
  fi
  clash_api PUT "/proxies/${group}" "{\"name\":\"${node}\"}" | sed -n '1,200p'
}

# 简易命令行入口：
if [ "${1:-}" = "list" ]; then
  list_groups; exit $?
elif [ "${1:-}" = "group" ] && [ -n "${2:-}" ]; then
  group_status "$2"; exit $?
elif [ "${1:-}" = "choices" ] && [ -n "${2:-}" ]; then
  list_group_choices "$2"; exit $?
elif [ "${1:-}" = "select" ] && [ -n "${2:-}" ] && [ -n "${3:-}" ]; then
  shift
  grp="$1"; shift
  select_node "$grp" "$*"; exit $?
elif [ "${1:-}" = "proxy_on" ]; then
  proxy_on; exit $?
elif [ "${1:-}" = "proxy_off" ]; then
  proxy_off; exit $?
elif [ "${1:-}" = "env_on" ]; then
  emit_env_on; exit $?
elif [ "${1:-}" = "env_off" ]; then
  emit_env_off; exit $?
fi
