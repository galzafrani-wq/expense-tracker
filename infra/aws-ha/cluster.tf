# Three k3s server nodes, one per Availability Zone, forming a highly available
# Kubernetes cluster with embedded etcd. Every node runs the control plane AND the
# app, so the cluster keeps working (2 of 3 = etcd quorum) if a node or a zone fails.

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720112685"] # Canonical
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

locals {
  # The first node gets a fixed private IP; the others join the cluster through it
  first_node_ip = cidrhost(local.private_cidrs[0], 10)
}

# ------------------------------------------------------------------ cluster join token (never in user data or Git)

resource "random_password" "k3s_token" {
  length  = 48
  special = false
}

resource "aws_ssm_parameter" "k3s_token" {
  name   = "/${var.project_name}/k3s/token"
  type   = "SecureString"
  key_id = aws_kms_key.main.arn
  value  = random_password.k3s_token.result
}

# ------------------------------------------------------------------ etcd snapshots (cluster state backup)

resource "aws_s3_bucket" "etcd_snapshots" {
  bucket_prefix = "${var.project_name}-etcd-"
  force_destroy = false
}

resource "aws_s3_bucket_public_access_block" "etcd_snapshots" {
  bucket                  = aws_s3_bucket.etcd_snapshots.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "etcd_snapshots" {
  bucket = aws_s3_bucket.etcd_snapshots.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "etcd_snapshots" {
  bucket = aws_s3_bucket.etcd_snapshots.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.main.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "etcd_snapshots" {
  bucket = aws_s3_bucket.etcd_snapshots.id
  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

resource "aws_s3_bucket_policy" "etcd_snapshots" {
  bucket = aws_s3_bucket.etcd_snapshots.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.etcd_snapshots.arn, "${aws_s3_bucket.etcd_snapshots.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

# ------------------------------------------------------------------ node permissions (least privilege)

resource "aws_iam_role" "node" {
  name = "${var.project_name}-node"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Systems Manager: shell and port forwarding for admins, without SSH or open ports
resource "aws_iam_role_policy_attachment" "node_ssm" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "node" {
  name = "k3s-node"
  role = aws_iam_role.node.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadJoinToken"
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = aws_ssm_parameter.k3s_token.arn
      },
      {
        Sid      = "EtcdSnapshotsList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = aws_s3_bucket.etcd_snapshots.arn
      },
      {
        Sid      = "EtcdSnapshotsObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.etcd_snapshots.arn}/*"
      },
      {
        Sid      = "UseDataKey"
        Effect   = "Allow"
        Action   = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource = aws_kms_key.main.arn
      }
    ]
  })
}

resource "aws_iam_instance_profile" "node" {
  name = "${var.project_name}-node"
  role = aws_iam_role.node.name
}

# ------------------------------------------------------------------ the 3 nodes

resource "aws_instance" "node" {
  count = var.node_count

  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.node_instance_type
  subnet_id              = aws_subnet.private[count.index % 3].id
  private_ip             = count.index == 0 ? local.first_node_ip : null
  vpc_security_group_ids = [aws_security_group.nodes.id]
  iam_instance_profile   = aws_iam_instance_profile.node.name

  user_data = templatefile("${path.module}/templates/node-user-data.sh.tftpl", {
    is_first_node   = count.index == 0
    first_node_ip   = local.first_node_ip
    token_parameter = aws_ssm_parameter.k3s_token.name
    region          = var.aws_region
    k3s_channel     = var.k3s_channel
    snapshot_bucket = aws_s3_bucket.etcd_snapshots.id
    project_name    = var.project_name
  })
  user_data_replace_on_change = false # never rebuild a running node because a script changed

  root_block_device {
    volume_size           = var.node_disk_gb
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 2          # pods cannot reach the instance credentials through a hop
  }


  tags = {
    Name   = "${var.project_name}-node-${count.index + 1}"
    Role   = "k3s-server"
    Backup = "daily" # picked up by the AWS Backup plan
  }

  lifecycle {
    ignore_changes = [ami] # new Ubuntu images do not replace running nodes
  }
}
