#!/usr/bin/env bash
set -euox pipefail

# カレントディレクトリを固定
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPOSITORY_ROOT=$(cd "$SCRIPT_DIR/../.." &>/dev/null && pwd)
cd "${REPOSITORY_ROOT}"

# 旧 repos ボリューム（コンテナの ~/repos-legacy。中身を共有するリポジトリへ移すまでの退避先）
VOLUME_NAME="repos"
# volumeが存在するかチェック
if docker volume inspect "$VOLUME_NAME" >/dev/null 2>&1; then
  echo "Volume '$VOLUME_NAME' は既に存在します"
else
  echo "Volume '$VOLUME_NAME' を作成します"
  docker volume create "$VOLUME_NAME"
fi

echo "🔧 Generating devcontainer.json..."

# ホストOSのアーキテクチャを判定
case "$(uname -m)" in
  x86_64)
    PLATFORM="linux/amd64"
    ;;
  aarch64 | arm64)
    PLATFORM="linux/arm64"
    ;;
  *)
    # サポート外のアーキテクチャの場合はエラー
    echo "Unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# バインドマウントに備えて、ディレクトリとファイル準備
# 参考: 
#   <MDC_REPO_ROOT>/.devcontainer/docker-compose.yml の volumes
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

# Files
# ~/.bash_history
# ~/.gitconfig
# ~/.claude.json
# ~/.tmux.conf
BIND_MOUNT_FILES=(
  ~/.bash_history
  ~/.gitconfig
  ~/.claude.json
  ~/.tmux.conf
)

# Directories
# ~/.git
# ~/.ssh
# ~/.secrets
# ~/.aws
# ~/.gemini
# ~/.claude
# ~/.cursor
# ~/.config/code-server
# ~/.config/gh
# ~/.config/gcloud
# ~/.config/atuin
# ~/.local/share/atuin
# ~/.local/share/code-server
# ~/.local/state/claude
# ~/.codex
# ~/.tmux
BIND_MOUNT_DIRS=(
  ~/.git
  ~/.ssh
  ~/.secrets
  ~/.aws
  ~/.gemini
  ~/.claude
  ~/.cursor
  ~/.config/code-server
  ~/.config/gh
  ~/.config/gcloud
  ~/.config/atuin
  ~/.local/share/atuin
  ~/.local/share/code-server
  ~/.local/state/claude
  ~/.codex
  ~/.tmux
)

for A_BIND_MOUNT_DIR in "${BIND_MOUNT_DIRS[@]}"; do
  mkdir -p "${A_BIND_MOUNT_DIR}" || echo "Warning: Failed to create ${A_BIND_MOUNT_DIR}"
done

# ~/.secrets は秘密の置き場所なので、本人以外から読めないようにする
chmod 700 ~/.secrets || echo "Warning: Failed to chmod ~/.secrets"

for A_BIND_MOUNT_FILE in "${BIND_MOUNT_FILES[@]}"; do
  touch "${A_BIND_MOUNT_FILE}" || echo "Warning: Failed to create ${A_BIND_MOUNT_FILE}"
done

# リポジトリ名を取得（ディレクトリ名から）
MDC_REPO_ROOT=$(basename "${REPOSITORY_ROOT}")

# devcontainer.jsonのみ生成（UNAMEとPLATFORMとMDC_REPO_ROOTを置換）
sed -e "s/__UNAME__/$(whoami)/g" \
    -e "s|__PLATFORM__|${PLATFORM}|g" \
    -e "s|__MDC_REPO_ROOT__|${MDC_REPO_ROOT}|g" \
    ./.devcontainer/devcontainer.json.template > ./.devcontainer/devcontainer.json
# 以前の setup.sh が作っていた生成物。マウントは docker-compose.yml にまとめたので、残っていたら消す
rm -f ./.devcontainer/docker-compose.dev-vm.yml

echo "✅ devcontainer.json generated:"
cat ./.devcontainer/devcontainer.json
# 共有するリポジトリのマウント（無いときだけ作る。作り直すのは generate-repos-mounts.sh を直接打ったときだけ）
./.devcontainer/host-scripts/generate-repos-mounts.sh --startup

echo "✅ Ready to open in Dev Container"
