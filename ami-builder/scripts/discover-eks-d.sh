#!/bin/bash
set -e

# EKS-D release manifest resolution. Release tags are centrally pinned to retain
# reproducible AMI builds; this script never discovers and silently consumes a
# newer upstream release.
OUTPUT_DIR="${2:-/opt/eks-d/manifests}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION_PINS_DIR="${VERSION_PINS_DIR:-${SCRIPT_DIR}/../../versions}"

# shellcheck source=/dev/null
source "${VERSION_PINS_DIR}/platform.env"
KUBERNETES_VERSION="${1:-${DEFAULT_KUBERNETES_VERSION}}"

if [[ ! "$KUBERNETES_VERSION" =~ ^1\.[0-9]+$ ]]; then
  echo "Usage: $0 <kubernetes-version> [output-dir]"
  echo "Example: $0 1.35 /opt/eks-d/manifests"
  exit 1
fi

# shellcheck source=/dev/null
source "${VERSION_PINS_DIR}/eks-d.env"
MINOR="${KUBERNETES_VERSION#1.}"
RELEASE_VARIABLE="EKSD_RELEASE_1${MINOR}"
RELEASE_TAG="${!RELEASE_VARIABLE:-}"
EXPECTED_PREFIX="v1-${MINOR}-eks-"

if [[ -z "$RELEASE_TAG" || "$RELEASE_TAG" != "${EXPECTED_PREFIX}"* ]]; then
  echo "ERROR: ${RELEASE_VARIABLE} must contain an EKS-D tag beginning ${EXPECTED_PREFIX}" >&2
  exit 1
fi

EKSD_VERSION="1-${MINOR}"
EKSD_RELEASE="${RELEASE_TAG#"${EXPECTED_PREFIX}"}"
MANIFEST_URL="https://distro.eks.amazonaws.com/kubernetes-${EKSD_VERSION}/kubernetes-${EKSD_VERSION}-eks-${EKSD_RELEASE}.yaml"

echo "==> Using pinned EKS-D ${RELEASE_TAG}"
echo "==> Downloading manifest from: ${MANIFEST_URL}"

# Create output directory
sudo mkdir -p "$OUTPUT_DIR"

# Download the pinned manifest once and fail closed on an unavailable release.
LOCAL_MANIFEST="$(mktemp)"
trap 'rm -f "${LOCAL_MANIFEST}" /tmp/eks-d-versions.env' EXIT
curl -fsSL "${MANIFEST_URL}" -o "${LOCAL_MANIFEST}"
sudo install -m 0644 "${LOCAL_MANIFEST}" "$OUTPUT_DIR/eks-d-release.yaml"

# Extract component versions and images
echo "==> Extracting component information..."

# Create version info file
cat > /tmp/eks-d-versions.env << EOF
# EKS-D Version Information
# Generated on $(date)
EKSD_VERSION="${EKSD_VERSION}"
EKSD_RELEASE="${EKSD_RELEASE}"
KUBERNETES_VERSION="${KUBERNETES_VERSION}"
MANIFEST_URL="${MANIFEST_URL}"
EOF

# Extract component versions
grep -E "^    name:|^    gitTag:" "${LOCAL_MANIFEST}" | paste - - | \
  sed 's/    gitTag: //' | sed 's/    name: //' | \
  awk '{
    name = toupper($2)
    gsub(/-/, "_", name)
    print name"_VERSION=\""$1"\""
  }' >> /tmp/eks-d-versions.env

# Extract container images
echo "" >> /tmp/eks-d-versions.env
echo "# Container Images" >> /tmp/eks-d-versions.env
grep -oP 'uri: public\.ecr\.aws/[^"]+' "${LOCAL_MANIFEST}" | \
  sed 's/uri: //' | sort -u | \
  awk -F'/' '{
    component = $NF
    gsub(/:.*/, "", component)
    gsub(/-/, "_", component)
    print toupper(component)"_IMAGE=\""$0"\""
  }' >> /tmp/eks-d-versions.env

# Move to final location
sudo mv /tmp/eks-d-versions.env "$OUTPUT_DIR/eks-d-versions.env"

echo "==> Component discovery complete!"
echo "    Manifest: $OUTPUT_DIR/eks-d-release.yaml"
echo "    Versions: $OUTPUT_DIR/eks-d-versions.env"

# Show discovered components
echo ""
echo "==> Discovered components:"
grep "_VERSION=" "$OUTPUT_DIR/eks-d-versions.env" | sed 's/_VERSION=/: /' | sed 's/"//g'

echo ""
echo "==> Container images:"
grep "_IMAGE=" "$OUTPUT_DIR/eks-d-versions.env" | wc -l | xargs echo "Found" | sed 's/$/ images/'
