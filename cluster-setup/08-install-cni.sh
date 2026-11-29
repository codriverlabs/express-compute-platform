#!/bin/bash
set -e

source /opt/eks-d/version.env
: "${VPC_CNI_VERSION:?VPC_CNI_VERSION missing from /opt/eks-d/version.env}"

# Disable amazon-ec2-net-utils policy-routes before CNI install.
#
# On AL2023, policy-routes@.service creates "from <ip> lookup <table>" ip rules
# for ENI secondary IPs. VPC CNI assigns those same IPs to pods — when the
# policy-routes rules exist, pod traffic to 169.254.169.254 (IMDS) gets routed
# through per-ENI tables that lack a link-local route, making IMDS unreachable.
# This breaks EBS CSI, cloud-provider-aws, and any pod relying on instance metadata.
echo "Disabling ec2-net-utils policy-routes (conflicts with VPC CNI)..."
sudo systemctl disable --now policy-routes@ens5.service policy-routes@ens6.service 2>/dev/null || true
sudo systemctl disable --now refresh-policy-routes@ens5.timer refresh-policy-routes@ens6.timer 2>/dev/null || true

sudo rm -f /run/systemd/network/70-ens*.network.d/ec2net_alias.conf
sudo networkctl reload 2>/dev/null || true
for iface in $(ip -o link show | awk -F: '/ens/{print $2}' | tr -d ' '); do
  ip -4 addr show dev "$iface" scope global | grep '/32' | awk '{print $2}' | while read addr; do
    sudo ip addr del "$addr" dev "$iface" 2>/dev/null || true
  done
done
ip rule show | grep "proto static" | while read line; do
  prio=$(echo "$line" | cut -d: -f1)
  rule=$(echo "$line" | sed "s/^[0-9]*:\t//")
  sudo ip rule del priority "$prio" $rule 2>/dev/null || true
done
sudo ip route flush cache 2>/dev/null || true
echo "✓ ec2-net-utils policy-routes disabled"

# Quick EC2 API connectivity check (non-blocking, informational only).
# IPAMD handles its own retries for DescribeNetworkInterfaces — no need to
# gate the install on this. Just log the status for debugging.
if curl -s --connect-timeout 2 "https://ec2.${AWS_REGION}.amazonaws.com" >/dev/null 2>&1; then
  echo "✓ EC2 API reachable (${AWS_REGION})"
else
  echo "Note: EC2 API not immediately reachable — IPAMD will retry internally"
fi

echo "Installing AWS VPC CNI ${VPC_CNI_VERSION}..."

# If CNI binaries aren't pre-baked in the AMI, extract them from the init container
# image now so the daemonset init container finds them and skips extraction.
# This is a safety-net fallback — normally the AMI bake pre-populates /opt/cni/bin.
if [ -z "$(ls /opt/cni/bin/ 2>/dev/null)" ]; then
  echo "WARNING: CNI binaries not pre-baked in AMI — extracting at boot (AMI bake may have failed)"
  CNI_INIT_IMG=$(grep "image:" /opt/eks-d/manifests/aws-vpc-cni.yaml 2>/dev/null | grep "cni-init" | head -1 | awk '{print $2}')
  if [ -n "$CNI_INIT_IMG" ]; then
    sudo mkdir -p /opt/cni/bin
    # Use ctr images mount (pure rootfs copy, no docker required, no exec inside
    # the image). This avoids the failure mode where 'ctr run ... sh -c cp' silently
    # copies 0 files because the minimal cni-init image lacks a usable shell.
    CNI_MNT="$(mktemp -d)"
    if sudo ctr -n k8s.io images mount "$CNI_INIT_IMG" "$CNI_MNT"; then
      sudo cp -a "$CNI_MNT"/opt/cni/bin/. /opt/cni/bin/
      sudo ctr -n k8s.io images unmount "$CNI_MNT"
      rmdir "$CNI_MNT"
      echo "✓ CNI binaries extracted to /opt/cni/bin ($(ls /opt/cni/bin | wc -l) files)"
    else
      rmdir "$CNI_MNT" 2>/dev/null || true
      echo "WARNING: CNI binary extraction failed — init container will handle it (adds ~24s)"
    fi
  else
    echo "WARNING: Could not determine cni-init image from manifest"
  fi
else
  echo "✓ CNI binaries already present at /opt/cni/bin — skipping extraction"
fi

# AWS_VPC_K8S_CNI_EXTERNALSNAT=false is set in the manifest (default).
# SNAT pod traffic to node's primary IP for external destinations — required because
# secondary ENI IPs (pod IPs) have no public IP. Without SNAT, internet-bound
# packets from pods are dropped.

# Use pre-downloaded manifest if available
if [ -f /opt/eks-d/manifests/aws-vpc-cni.yaml ]; then
  kubectl apply -f /opt/eks-d/manifests/aws-vpc-cni.yaml
else
  kubectl apply -f "https://raw.githubusercontent.com/aws/amazon-vpc-cni-k8s/${VPC_CNI_VERSION}/config/master/aws-k8s-cni.yaml"
fi

# Patch aws-node to use the API server's direct IP instead of ClusterIP.
# On non-EKS clusters, kube-proxy on Karpenter worker nodes may not be ready
# when aws-node starts, so the IPAMD can't reach the API server via ClusterIP.
#
# Root cause: Kubernetes injects KUBERNETES_SERVICE_HOST=<ClusterIP> into every pod.
# On worker nodes, ClusterIP routing depends on kube-proxy iptables rules, which depend
# on the CNI being initialized — creating a deadlock. Overriding with the API server's
# actual IP bypasses ClusterIP routing entirely.
#
# References:
#   - https://github.com/aws/amazon-vpc-cni-k8s/issues/1797 (API service timeout)
#   - https://github.com/aws/amazon-vpc-cni-k8s/issues/2839 (using VPC CNI outside EKS)
#   - https://github.com/k3s-io/k3s/issues/1807 (chicken-egg problem with external CCM)
API_SERVER_IP=$(kubectl get endpoints kubernetes -n default -o jsonpath='{.subsets[0].addresses[0].ip}')
echo "Patching aws-node to use API server ${API_SERVER_IP}:6443 directly..."
kubectl set env daemonset/aws-node -n kube-system \
  KUBERNETES_SERVICE_HOST="${API_SERVER_IP}" \
  KUBERNETES_SERVICE_PORT="6443"

echo "Waiting for CNI pods to be ready..."
kubectl rollout status daemonset aws-node -n kube-system --timeout=120s || true

echo "✓ AWS VPC CNI installed"
kubectl get pods -n kube-system -l k8s-app=aws-node
