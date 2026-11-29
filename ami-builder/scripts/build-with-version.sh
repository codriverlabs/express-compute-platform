#!/bin/bash
set -e

# EKS-D Version Selection for AMI Build
# This script allows customers to select Kubernetes version during AMI build
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION_PINS_DIR="${VERSION_PINS_DIR:-${SCRIPT_DIR}/../../versions}"
# shellcheck source=/dev/null
source "${VERSION_PINS_DIR}/platform.env"

echo "=========================================="
echo "EKS-D Version Selection"
echo "=========================================="
echo ""

# Available versions are defined in versions/platform.env.
read -r -a AVAILABLE_VERSIONS <<< "${SUPPORTED_KUBERNETES_VERSIONS}"

if [ -n "$1" ]; then
  KUBERNETES_VERSION="$1"
else
  echo "Available Kubernetes versions:"
  for i in "${!AVAILABLE_VERSIONS[@]}"; do
    echo "  $((i+1)). ${AVAILABLE_VERSIONS[$i]}"
  done
  echo ""
  read -p "Select Kubernetes version (1-${#AVAILABLE_VERSIONS[@]}): " choice
  
  if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#AVAILABLE_VERSIONS[@]}" ]; then
    KUBERNETES_VERSION="${AVAILABLE_VERSIONS[$((choice-1))]}"
  else
    echo "Invalid selection. Using default: ${DEFAULT_KUBERNETES_VERSION}"
    KUBERNETES_VERSION="${DEFAULT_KUBERNETES_VERSION}"
  fi
fi

echo "Selected Kubernetes version: $KUBERNETES_VERSION"
echo ""

# Export for use by install.sh
export KUBERNETES_VERSION

# Run the main installation
exec "$(dirname "$0")/install.sh"
