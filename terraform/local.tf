locals {
  component = "${{ values.component_name }}"

  vpc = {
    name = "${local.component}-vpc"
    cidr = "10.0.0.0/16"

    azs = [ap-northeast-1a]

    public_subnets = [
      "10.0.0.0/24",
    ]

    private_subnets = [
      "10.0.1.0/24",
    ]

    tags = {
      Terraform = "true"
    }
  }

  security_group = {
    name        = "${local.component}-security-group"
    description = "Allow SSH inbound traffic"

    ingress = {
      description = "SSH to Instance"
      from_port   = 0
      to_port     = 0
      protocol    = -1
      cidr_blocks = [
        "0.0.0.0/0",
      ]
    }

    egress = {
      from_port = 0
      to_port   = 0
      protocol  = -1
      cidr_blocks = [
        "0.0.0.0/0",
      ]
    }

    tags = {
      Name = "${local.component}-security-group"
    }
  }

  key = {
    key_name   = "${local.component}-key"
    public_key = "${{ values.public_key }}"
  }

  instance = {
    ami                         = "ami-0bec28fc3a7a9547f" # JBoss EAP RHEL 8.10
    instance_type               = "${{ values.instance_type }}"
    associate_public_ip_address = true

    root_block_device = {
      volume_size = 50
      volume_type = "gp3"
    }

    jvm_heap_size  = "${{ values.jvm_heap_size }}"
    eap_admin_user = "${{ values.eap_admin_user }}"
    app_s3_uri     = "s3://eap-sample-app-war/eap-sample-app.war"
    tags = {
      Name = "${local.component}-instance"
      Env  = "Dev"
    }
  }

  bucket_name = "eap-sample-app-war"
  domain_name = "sandbox1237.opentlc.com"
}
