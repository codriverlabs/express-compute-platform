packer {
  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = "~> 1"
    }
  }
}

variable "aws_region" { type = string }
variable "kubernetes_version" {
  type    = string
  default = "1.35"
}
variable "ami_version" { type = string }
variable "project_name" {
  type    = string
  default = "express-compute-managed-k8s-infra"
}
variable "build_type" {
  type    = string
  default = "internal"
  # "release"  — direct upstream registries (no pull-through cache); used for GitHub releases
  # "internal" — pull-through cache in private ECR; used for internal/customer builds
}
variable "release_stage" {
  type    = string
  default = "development"
  # "development" — local dev builds
  # "staging"     — pre-release validation
  # "ga"          — production release (set by release.yml)
}

source "amazon-ebs" "x86_64" {
  region        = var.aws_region
  instance_type = "c6a.large"

  associate_public_ip_address = true

  source_ami_filter {
    filters = {
      name                = "al2023-ami-2023*-x86_64"
      virtualization-type = "hvm"
      root-device-type    = "ebs"
    }
    owners      = ["amazon"]
    most_recent = true
  }

  ami_name        = "express-compute-x86_64-${var.ami_version}"
  ami_description = "Express Compute ${var.kubernetes_version} x86_64 - ${var.ami_version}"
  ssh_username    = "ec2-user"

  iam_instance_profile = "express-compute-packer-builder"

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  launch_block_device_mappings {
    device_name           = "/dev/xvda"
    volume_type           = "gp3"
    volume_size           = 20
    delete_on_termination = true
  }

  run_tags = {
    Name      = "express-compute-builder-x86_64"
    Platform  = "express-compute"
    ManagedBy = "Packer"
  }

  tags = {
    Name              = "express-compute-x86_64-${var.ami_version}"
    Platform          = "express-compute"
    Project           = var.project_name
    KubernetesVersion = var.kubernetes_version
    ManagedBy         = "Packer"
    Release           = var.release_stage
  }
}

source "amazon-ebs" "arm64" {
  region        = var.aws_region
  instance_type = "c6g.large"

  associate_public_ip_address = true

  source_ami_filter {
    filters = {
      name                = "al2023-ami-2023*-arm64"
      virtualization-type = "hvm"
      root-device-type    = "ebs"
    }
    owners      = ["amazon"]
    most_recent = true
  }

  ami_name        = "express-compute-arm64-${var.ami_version}"
  ami_description = "Express Compute ${var.kubernetes_version} arm64 - ${var.ami_version}"
  ssh_username    = "ec2-user"

  iam_instance_profile = "express-compute-packer-builder"

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  launch_block_device_mappings {
    device_name           = "/dev/xvda"
    volume_type           = "gp3"
    volume_size           = 20
    delete_on_termination = true
  }

  run_tags = {
    Name      = "express-compute-builder-arm64"
    Platform  = "express-compute"
    ManagedBy = "Packer"
  }

  tags = {
    Name              = "express-compute-arm64-${var.ami_version}"
    Platform          = "express-compute"
    Project           = var.project_name
    KubernetesVersion = var.kubernetes_version
    ManagedBy         = "Packer"
    Release           = var.release_stage
  }
}

build {
  sources = ["source.amazon-ebs.x86_64", "source.amazon-ebs.arm64"]

  provisioner "file" {
    source      = "${path.root}/../cluster-setup"
    destination = "/tmp/cluster-setup"
  }

  provisioner "file" {
    source      = "${path.root}/scripts"
    destination = "/tmp/scripts"
  }

  provisioner "file" {
    source      = "${path.root}/../versions"
    destination = "/tmp/versions"
  }

  provisioner "file" {
    source      = "${path.root}/../node-pools"
    destination = "/tmp/node-pools"
  }

  provisioner "file" {
    source      = "${path.root}/files/ecr-credential-provider-${source.name == "x86_64" ? "amd64" : "arm64"}"
    destination = "/tmp/ecr-credential-provider"
  }

  provisioner "shell" {
    inline = [
      "chmod +x /tmp/scripts/*.sh /tmp/scripts/components/*.sh",
      "export KUBERNETES_VERSION=${var.kubernetes_version}",
      "export VERSION_PINS_DIR=/tmp/versions",
      "export BUILD_TYPE=${var.build_type}",
      "sudo -E bash /tmp/scripts/install.sh"
    ]
  }

  # Generate SBOM of the installed filesystem before the AMI is snapshotted
  provisioner "shell" {
    inline = [
      "sudo syft dir:/ --exclude './**/proc/**' --exclude './**/sys/**' --exclude './**/dev/**' --exclude './**/tmp/**' -o spdx-json > /tmp/sbom.spdx.json",
      "echo '✓ SBOM generated'"
    ]
  }

  provisioner "file" {
    source      = "/tmp/sbom.spdx.json"
    destination = "${path.root}/output/sbom-${source.name}-${var.ami_version}.spdx.json"
    direction   = "download"
  }

  post-processor "manifest" {
    output     = "output/packer-manifest.json"
    strip_path = true
  }

  post-processor "shell-local" {
    inline = [
      # Push AMI IDs to SSM and write a clean manifest entry per build.
      # Filter builds by last_run_uuid so previous runs accumulated in
      # packer-manifest.json (which is cumulative by design) don't pollute
      # ami-manifest-entries.json with deregistered AMI IDs.
      "python3 -c \"\nimport json, sys, os\nos.makedirs('output', exist_ok=True)\ndata = json.load(open('output/packer-manifest.json'))\nlast_uuid = data['last_run_uuid']\nbuilds = [b for b in data['builds'] if b.get('packer_run_uuid') == last_uuid]\nentries = []\nfor b in builds:\n    region, ami_id = b['artifact_id'].split(':')\n    arch = b['name']\n    entries.append({'kubernetes_version': '${var.kubernetes_version}', 'arch': arch, 'region': region, 'ami_id': ami_id, 'distribution': 'eks-d'})\n    import subprocess\n    subprocess.run(['aws','ssm','put-parameter','--name',f'/express-compute/infra/ami/eks-d/{arch}/${var.kubernetes_version}','--value',ami_id,'--type','String','--overwrite','--region',region], check=True)\n    print(f'Stored /express-compute/infra/ami/eks-d/{arch}/${var.kubernetes_version} -> {ami_id}')\njson.dump(entries, open('output/ami-manifest-entries.json','w'), indent=2)\n\""
    ]
  }
}
