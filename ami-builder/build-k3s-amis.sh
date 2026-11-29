#!/usr/bin/env bash
# Interactive wrapper for local k3s-Xpress AMI builds — delegates to ami-builder/Makefile.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../versions/platform.env"

prompt() {
  local var="$1" msg="$2" default="$3"
  [ -n "${!var:-}" ] && { echo "    ${msg}: ${!var} (from env)"; return; }
  read -rp "  ${msg} [${default}]: " input
  printf -v "$var" '%s' "${input:-$default}"
}

AWS_REGION="${AWS_REGION:-}"
KUBERNETES_VERSION="${KUBERNETES_VERSION:-}"
ARCH="${ARCH:-arm64}"
BUILD_TYPE="${BUILD_TYPE:-internal}"

echo ""
echo "╔══════════════════════════════════════════════╗"
echo "║   k3s-Xpress — Build Golden AMI              ║"
echo "╚══════════════════════════════════════════════╝"
echo ""
prompt AWS_REGION         "AWS region"                     "us-east-1"
prompt KUBERNETES_VERSION "Kubernetes version"             "${DEFAULT_KUBERNETES_VERSION}"
prompt ARCH               "Architecture"                   "arm64"
prompt BUILD_TYPE         "Build type (internal/release)"  "internal"

make -C "${SCRIPT_DIR}" k3s-ami \
  AWS_REGION="${AWS_REGION}" \
  KUBERNETES_VERSION="${KUBERNETES_VERSION}" \
  ARCH="${ARCH}" \
  BUILD_TYPE="${BUILD_TYPE}"
