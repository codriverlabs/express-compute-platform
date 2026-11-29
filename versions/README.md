# Component Version Management

`addons.env`, `eks-d.env`, `k3s.env`, and `platform.env` are the authoritative
pins and supported-track settings for AMI inputs. Build and boot scripts must
load those files rather than embed component or Kubernetes-track versions.

## Automation

Dependabot maintains repository-native dependency manifests:

- GitHub Actions
- Maven dependencies in `ami-builder/cdk`
- Docker base images in `bundle`
- Python dependencies in `uat`

GitHub Dependabot does not support shell `.env` dependency manifests, arbitrary
GitHub release assets, or Helm repositories. Renovate handles the annotated
entries in these files and opens reviewable PRs. Its configuration constrains
EKS-D and k3s updates to their current Kubernetes minor tracks, and blocks
major production-component upgrades automatically.

Install the Renovate GitHub App, or run Renovate in a scheduled workflow, to
enable those PRs. Dependabot and Renovate should both retain the
`dependencies` label.

## Update procedure

1. Review the bot PR against the upstream release notes and compatibility
   matrix.
2. For EKS-D, build and test the specific Kubernetes track that changed.
3. For k3s and Karpenter, test both supported Kubernetes tracks and worker-node
   provisioning.
4. Publish an AMI only after the AMI build and cluster acceptance tests pass.

`KARPENTER_VERSION` refers to the AWS provider distribution installed from
`oci://public.ecr.aws/karpenter/karpenter`. It must not be replaced with the
separate upstream `kubernetes-sigs/karpenter` controller version.
