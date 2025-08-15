# --- 1. VPCの作成 ---
module "vpc" {
  source = "terraform-aws-modules/vpc/aws"

  name                 = local.vpc.name
  cidr                 = local.vpc.cidr
  enable_dns_hostnames = true

  azs = local.vpc.azs

  public_subnets  = local.vpc.public_subnets
  private_subnets = local.vpc.private_subnets

  enable_nat_gateway     = true
  single_nat_gateway     = false
  one_nat_gateway_per_az = true

  tags = local.vpc.tags
}

# --- 2. JBoss EAPのパスワードとシークレットの生成 ---
resource "random_password" "eap_admin_password" {
  length  = 16
  special = true
}

resource "aws_secretsmanager_secret" "eap_admin_secret" {
  name = "${local.component}-eap-admin-password"
}

resource "aws_secretsmanager_secret_version" "eap_admin_secret_version" {
  secret_id     = aws_secretsmanager_secret.eap_admin_secret.id
  secret_string = random_password.eap_admin_password.result
}

# --- 3. EC2用のIAMロールとポリシーの作成 ---
data "aws_iam_policy_document" "assume_role_policy" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "secrets_manager_policy" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.eap_admin_secret.arn]
  }
}

data "aws_iam_policy_document" "s3_read_policy" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["arn:aws:s3:::${local.bucket_name}/*"] # 作成したバケット名に変更
  }
}

resource "aws_iam_role" "ec2_role" {
  name               = "${local.component}-ec2-role"
  assume_role_policy = data.aws_iam_policy_document.assume_role_policy.json
}

resource "aws_iam_policy" "secrets_manager_access" {
  name   = "${local.component}-secrets-manager-access"
  policy = data.aws_iam_policy_document.secrets_manager_policy.json
}

resource "aws_iam_policy" "s3_read_access" {
  name   = "${local.component}-s3-read-access"
  policy = data.aws_iam_policy_document.s3_read_policy.json
}

resource "aws_iam_role_policy_attachment" "ec2_secrets_manager_attachment" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = aws_iam_policy.secrets_manager_access.arn
}

resource "aws_iam_role_policy_attachment" "ec2_s3_attachment" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = aws_iam_policy.s3_read_access.arn
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "${local.component}-ec2-profile"
  role = aws_iam_role.ec2_role.name
}


# --- 4. セキュリティグループの生成 ---
resource "aws_security_group" "sg" {
  name        = local.security_group.name
  description = local.security_group.description
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = local.security_group.ingress.description
    from_port   = local.security_group.ingress.from_port
    to_port     = local.security_group.ingress.to_port
    protocol    = local.security_group.ingress.protocol
    cidr_blocks = local.security_group.ingress.cidr_blocks
  }

  egress {
    from_port   = local.security_group.egress.from_port
    to_port     = local.security_group.egress.to_port
    protocol    = local.security_group.egress.protocol
    cidr_blocks = local.security_group.egress.cidr_blocks
  }

  tags = local.security_group.tags
}


# --- 5. EC2インスタンス用のキーペアの生成 ---
resource "random_id" "key_pair_suffix" {
  keepers = {
    key_name   = local.key.key_name
    public_key = local.key.public_key
  }
  byte_length = 3
}

resource "aws_key_pair" "key" {
  key_name   = "${random_id.key_pair_suffix.keepers.key_name}-${random_id.key_pair_suffix.hex}"
  public_key = random_id.key_pair_suffix.keepers.public_key
}

# --- 6. EC2インスタンスの作成 ---
resource "aws_instance" "eap_server" {
  ami                         = local.instance.ami
  instance_type               = local.instance.instance_type
  subnet_id                   = module.vpc.public_subnets[0]
  associate_public_ip_address = local.instance.associate_public_ip_address
  key_name                    = aws_key_pair.key.key_name

  root_block_device {
    volume_type = local.instance.root_block_device.volume_type
    volume_size = local.instance.root_block_device.volume_size
  }

  vpc_security_group_ids = [
    aws_security_group.sg.id,
  ]

  # IAMプロファイルをアタッチ
  iam_instance_profile = aws_iam_instance_profile.ec2_profile.name

  # レンダリングされたユーザデータを渡す
  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    heap_size  = local.instance.jvm_heap_size
    admin_user = local.instance.eap_admin_user
    secret_arn = aws_secretsmanager_secret.eap_admin_secret.arn
    app_s3_uri = local.instance.app_s3_uri
  })

  tags = local.instance.tags
}

# --- 7. Elastic IP (EIP)の作成 ---
resource "aws_eip" "eap_server_eip" {
  domain = "vpc"

  tags = {
    Name = "${local.component}-instance-eip"
  }
}

# --- 8. EIPとEC2インスタンスの関連付け ---
resource "aws_eip_association" "eip_assoc" {
  instance_id   = aws_instance.eap_server.id
  allocation_id = aws_eip.eap_server_eip.id
}

# --- 9. Route 53レコードの作成 ---
data "aws_route53_zone" "selected" {
  name         = local.domain_name
  private_zone = false
}

resource "aws_route53_record" "app_dns" {
  zone_id = data.aws_route53_zone.selected.zone_id
  name    = "helloworld.${local.domain_name}"
  type    = "A"
  ttl     = 300
  records = [aws_eip.eap_server_eip.public_ip]
}
