provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = "orderflow"
      Environment = "production"
      Owner       = "Maslamah"
      ManagedBy   = "terraform"
    }
  }
}

resource "aws_s3_bucket" "state" {
  bucket = "masl4mtk-ecs-project-state-file"

  # Losing this bucket means losing track of everything Terraform built
  lifecycle {
    prevent_destroy = true
  }
}

# Keeps old copies of the state file, so a corrupted or deleted state can be restored
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# The state file can contain sensitive values, so it must never be public
resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

data "aws_iam_policy_document" "github_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only the main branch and the production environment can use this role
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "repo:masl4mtk@283199617/orderflow-aws-ecs@1446870598:ref:refs/heads/main",
        "repo:masl4mtk@283199617/orderflow-aws-ecs@1446870598:environment:production",
      ]
    }
  }
}


resource "aws_iam_role" "github_actions" {
  name               = "github-actions-orderflow"
  assume_role_policy = data.aws_iam_policy_document.github_trust.json
}

data "aws_iam_policy_document" "github_permissions" {
  statement {
    effect = "Allow"
    actions = [
      "ecr:*",
      "ecs:*",
      "ec2:*",
      "elasticloadbalancing:*",
      "rds:*",
      "sqs:*",
      "secretsmanager:*",
      "logs:*",
      "acm:*",
      "route53:*",
      "s3:*",
      "iam:*",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "github_actions" {
  name   = "github-actions-orderflow-permissions"
  role   = aws_iam_role.github_actions.id
  policy = data.aws_iam_policy_document.github_permissions.json
}

output "github_actions_role_arn" {
  value = aws_iam_role.github_actions.arn
}

#########################################
## Read-only role for terraform plan
#########################################

# Any branch or pull request can use this role, but it can only read
data "aws_iam_policy_document" "github_plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:masl4mtk@283199617/orderflow-aws-ecs@1446870598:*"]
    }
  }
}

resource "aws_iam_role" "github_actions_plan" {
  name               = "github-actions-orderflow-plan"
  assume_role_policy = data.aws_iam_policy_document.github_plan_trust.json
}

resource "aws_iam_role_policy_attachment" "github_plan_readonly" {
  role       = aws_iam_role.github_actions_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# Plan also needs to take the state lock
data "aws_iam_policy_document" "github_plan_extra" {
  statement {
    effect    = "Allow"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/statefile.tflock"]
  }
}

resource "aws_iam_role_policy" "github_plan_extra" {
  name   = "github-actions-orderflow-plan-extra"
  role   = aws_iam_role.github_actions_plan.id
  policy = data.aws_iam_policy_document.github_plan_extra.json
}

output "github_actions_plan_role_arn" {
  value = aws_iam_role.github_actions_plan.arn
}

#########################################
## ECR repositories
#########################################

# Created here so the image pipeline only builds and pushes,
# and every change to the app infrastructure goes through the deploy approval
resource "aws_ecr_repository" "app_repos" {
  for_each             = toset(["frontend", "worker", "api"])
  name                 = "orderflow-${each.key}-repo"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true
  image_scanning_configuration {
    scan_on_push = true
  }
}

# The repos already existed in the infra stack, so bring them in instead of recreating them
import {
  for_each = toset(["frontend", "worker", "api"])
  to       = aws_ecr_repository.app_repos[each.key]
  id       = "orderflow-${each.key}-repo"
}
