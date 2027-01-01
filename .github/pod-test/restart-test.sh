#!/usr/bin/env bash
# Pod の完成品（mdc-pod:test）を PVC なしで kind のクラスタに置き、作り直しても人の準備なしで元に戻るかを確かめる。
#   1. 起動すると、リポジトリが clone されている
#   2. Claude のログインがない間は待ち、ログインすると Remote Control（代わりのスクリプト）が mdc のユーザーで動く
#   3. ログインが更新されるたびに Secret へ書き戻される
#   4. Pod を消して作り直すと（ノードが2台以上あれば別のノードで）、更新後のログインとリポジトリが戻り、
#      何もしなくても Remote Control が動く
#   5. SSH のホスト鍵は、作り直しても Secret に置いた鍵のまま
#   6. Claude が作業するコンテナには、Secret に書けるトークンがない。サイドカーのトークンは、ほかの Secret を読めない
# 前提: kind のクラスタがあり、kubectl がそこを向いている。mdc-pod:test が kind に load 済み。
#       手元の代わりのイメージに sshd が無いときは、ホスト鍵の確かめだけを飛ばし、SKIP と出す。
# 変数: POD_TEST_REPOS（clone するリポジトリ。既定は公開の monolithic-dev-container/features）
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
NS=mdc-restart-test
REPOS="${POD_TEST_REPOS:-monolithic-dev-container/features}"
REPO_NAME="$(basename "${REPOS%% *}" .git)"
CFG=/home/mdc/.claude
WORK="$(mktemp -d)"
CORDONED=""
kc() { kubectl -n "${NS}" "$@"; }

cleanup() {
  [ -n "${CORDONED}" ] && kubectl uncordon "${CORDONED}" >/dev/null 2>&1 || true
  kubectl delete namespace "${NS}" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  rm -rf "${WORK}"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  kc describe pod mdc >&2 || true
  kc exec mdc -c mdc -- sh -c 'tail -n 50 /var/log/supervisor/workspace-repos.log /var/log/supervisor/claude-remote-control.log' >&2 || true
  kc logs mdc -c save-claude-login --tail=50 >&2 || true
  kc logs mdc -c mdc --tail=100 >&2 || true
  exit 1
}

wait_for() { # 秒 コマンド...
  local end=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ "${SECONDS}" -lt "${end}" ] || return 1
    sleep 1
  done
}

in_pod() { kc exec mdc -c mdc -- "$@"; }
as_mdc() { in_pod runuser -u mdc -- env HOME=/home/mdc "$@"; }
served() { in_pod grep -qx "mdc /home/mdc/ws remote-control --name pod-test --spawn same-dir --permission-mode auto" /tmp/claude-calls; }
in_secret() { [ "$(kc get secret mdc-claude-login -o jsonpath='{.data.login\.json}' | base64 -d | jq -r .claudeAiOauth.refreshToken)" = "$1" ]; }

# claude auth login と、その後の更新が書くものと同じ形で、ログインのファイルを書く
write_login() { # リフレッシュトークン 期限
  as_mdc bash -c "
    umask 077; cd ${CFG}
    jq -n '{claudeAiOauth: {accessToken: \"a\", refreshToken: \"$1\", expiresAt: $2}}' > .t && mv .t .credentials.json
    jq '.oauthAccount = {organizationUuid: \"org\"}' .claude.json > .t && mv .t .claude.json"
}

start_pod() {
  sed "s#__REPOS__#${REPOS}#" "${HERE}/restart-pod.yaml" | kc apply -f - >/dev/null
  kc wait --for=condition=Ready pod/mdc --timeout=300s >/dev/null || fail "the Pod did not become Ready"
}

cat > "${WORK}/claude" <<'EOF'
#!/bin/bash
echo "$(id -un) $PWD $*" >> /tmp/claude-calls
trap 'exit 0' INT
while :; do sleep 1; done
EOF

kubectl delete namespace "${NS}" --ignore-not-found --wait=true >/dev/null
kubectl create namespace "${NS}" >/dev/null
# 本番の名前空間と同じ Pod Security の baseline で入ることも確かめる
kubectl label namespace "${NS}" pod-security.kubernetes.io/enforce=baseline >/dev/null
kc create configmap claude-stand-in --from-file="${WORK}/claude" >/dev/null
ssh-keygen -q -t ed25519 -N '' -f "${WORK}/ssh_host_ed25519_key"
kc create secret generic mdc-ssh-host-keys --from-file="${WORK}/ssh_host_ed25519_key" >/dev/null
wait_for 60 kc get configmap kube-root-ca.crt || fail "no kube-root-ca.crt"

# --- 1回目 ---
start_pod
wait_for 120 in_pod test -d "/home/mdc/ws/${REPO_NAME}/.git" || fail "the repository was not cloned"
echo "PASS: the repository was cloned at start"
wait_for 60 in_pod grep -q 'no login yet' /var/log/supervisor/claude-remote-control.log || fail "did not wait for a login"
write_login first 1000
wait_for 30 served || fail "Remote Control did not start after the login"
echo "PASS: Remote Control starts after a login, as mdc, in the workspace, in auto mode"
in_pod mdc-check-startup || fail "the start did not finish (mdc-check-startup)"
wait_for 30 in_secret first || fail "the login was not saved"
write_login renewed 2000
wait_for 30 in_secret renewed || fail "the renewed login was not saved"
echo "PASS: the login is saved to the Secret each time it is renewed"

in_pod test ! -e /var/run/secrets/kubernetes.io/serviceaccount/token || fail "the container of Claude has a service account token"
can() { kubectl auth can-i "$@" -n "${NS}" --as="system:serviceaccount:${NS}:mdc-claude-login" 2>/dev/null || true; }
[ "$(can patch secret/mdc-claude-login)" = yes ] || fail "the sidecar cannot patch its Secret"
[ "$(can get secret/another)" = no ] || fail "the sidecar can read another Secret"
[ "$(can list secrets)" = no ] || fail "the sidecar can list Secrets"
echo "PASS: only the sidecar can write the Secret, and no other Secret"

# --- Pod を作り直す ---
node="$(kc get pod mdc -o jsonpath='{.spec.nodeName}')"
kc delete pod mdc --wait=true >/dev/null
others="$(kubectl get nodes -o json | jq -r --arg n "${node}" '.items[] | select(.metadata.name != $n and ((.spec.taints // []) | map(select(.effect == "NoSchedule")) | length == 0)) | .metadata.name')"
if [ -n "${others}" ]; then
  kubectl cordon "${node}" >/dev/null
  CORDONED="${node}"
fi
start_pod
echo "the Pod moved: ${node} -> $(kc get pod mdc -o jsonpath='{.spec.nodeName}')"
wait_for 60 served || fail "Remote Control did not start by itself after the Pod was made again"
echo "PASS: Remote Control starts by itself after the Pod was made again"
[ "$(in_pod jq -r .claudeAiOauth.refreshToken "${CFG}/.credentials.json")" = renewed ] || fail "the renewed login did not come back"
echo "PASS: the renewed login came back"
wait_for 120 in_pod test -d "/home/mdc/ws/${REPO_NAME}/.git" || fail "the repository was not cloned again"
echo "PASS: the repository was cloned again"
in_pod mdc-check-startup || fail "the start did not finish (mdc-check-startup)"
if in_pod test -x /usr/sbin/sshd; then
  same_host_key() { [ "$(in_pod cut -d' ' -f2 /var/lib/mdc-sshd/ssh_host_ed25519_key.pub)" = "$(cut -d' ' -f2 "${WORK}/ssh_host_ed25519_key.pub")" ]; }
  wait_for 60 same_host_key || fail "the SSH host key is not the one in the Secret"
  echo "PASS: the SSH host key is the one in the Secret"
else
  echo "SKIP: no sshd in this image"
fi
