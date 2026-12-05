provider "aws" {
  region = "us-east-1"
}

resource "aws_s3_bucket" "state" {
  bucket = "masl4mtk-ecs-project-state-file"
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

# Plan also needs to take the state lock and read the DB secret
data "aws_iam_policy_document" "github_plan_extra" {
  statement {
    effect    = "Allow"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/statefile.tflock"]
  }

  statement {
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:aws:secretsmanager:us-east-1:*:secret:orderflow-db-secret-*"]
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
