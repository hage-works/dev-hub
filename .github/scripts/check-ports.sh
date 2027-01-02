#!/usr/bin/env bash
# .devcontainer/ports.env が、このリポジトリのサービスが使うポートを全部持っているかを確かめる。
# ベースのイメージと Feature は既定の番号を持たないので、ここに無い番号は誰も決めていない。
#   1. workloads の設定と docker-compose.yml が読むポートの変数が、全部 ports.env にある
#   2. 環境変数を読めない設定ファイルに書いた番号が、ports.env と同じ
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
ports=.devcontainer/ports.env
status=0
ng() { echo "ERROR: $*" >&2; status=1; }
value_of() { sed -n "s/^$1=//p" "${ports}"; }

used="$(
  # HOST_<変数> は generate-env.sh が ports.env から作る
  grep -rhoE '(%\(ENV_|\$\{)[A-Z][A-Z0-9_]*_PORT\b' workloads .devcontainer/docker-compose.yml --include='*.conf' --include='*.yaml' --include='*.yml' --include='*.sh' \
    | sed -E -e 's/^(%\(ENV_|\$\{)//' -e 's/^HOST_//' | sort -u
)"
for name in ${used} MDC_CODE_SERVER_PORT PROCESS_COMPOSE_PORT; do
  [[ "$(value_of "${name}")" =~ ^[1-9][0-9]*$ ]] || ng "${name} を使っていますが、${ports} に番号がありません"
done

same() { # same <file> <pattern with one group> <variable>
  local want found
  want="$(value_of "$3")"
  found="$(sed -nE "s#$2#\\1#p" "$1" | sort -u)"
  [ "${found}" = "${want}" ] || ng "$1 の番号（${found//$'\n'/ }）が ${ports} の $3（${want}）と違います"
}
same workloads/supervisord/conf.d/10-inet-http-server.conf '^port=\*:([0-9]+)$' SUPERVISORD_PORT
same workloads/process-compose-dashboard/nginx/process-compose-dashboard.conf '^ *listen ([0-9]+);$' PROCESS_COMPOSE_DASHBOARD_PORT
same workloads/process-compose-dashboard/nginx/process-compose-dashboard.conf '^ *proxy_pass http://localhost:([0-9]+).*;$' PROCESS_COMPOSE_PORT
same workloads/static-file-server/nginx/static-file-server.conf '^ *listen ([0-9]+);$' STATIC_FILE_SERVER_PORT
same workloads/process-compose-dashboard/html/difit.html '^ *const DIFIT_PORT = ([0-9]+);$' DIFIT_PORT
same .mcp.json '^ *"callbackPort": ([0-9]+),?$' SLACK_MCP_OAUTH_PORT

[ "${status}" -eq 0 ] && echo "OK: ${ports} は、使っているポート（$(tr '\n' ' ' <<< "${used}")）を全部持ち、設定ファイルの番号と同じ"
exit "${status}"
