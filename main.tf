# eks-karpenter-autoscaling
#
# Portfolio demonstration project. This is NOT affiliated with any employer
# and contains no employer code or data. It installs Karpenter on an
# existing Amazon EKS cluster with Terraform so the pattern can be reviewed
# and reused.
#
# What this module creates:
#   * an IAM role for the Karpenter controller, bound to its service
#     account with EKS Pod Identity (no static credentials, no OIDC setup)
#   * an IAM role + instance profile for the nodes Karpenter launches
#   * an SQS interruption queue fed by EventBridge rules (Spot
#     interruption warnings, rebalance recommendations, instance state
#     changes), so Karpenter can drain nodes before AWS reclaims them
#   * the Karpenter Helm release itself
#
# The NodePool and EC2NodeClass manifests live in k8s/ and are applied
# with kubectl after this module, because their CRDs only exist once the
# Helm release is in. See README.md.
#
# The calling configuration sets up the `aws` and `helm` providers (see
# examples/complete/main.tf).

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.name

  cluster_tag_key = "kubernetes.io/cluster/${var.cluster_name}"

  common_tags = merge(var.tags, {
    "karpenter.sh/discovery" = var.cluster_name
  })
}

# ---------------------------------------------------------------------------
# Controller IAM role (EKS Pod Identity)
# ---------------------------------------------------------------------------

resource "aws_iam_role" "controller" {
  name = "KarpenterController-${var.cluster_name}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action = [
        "sts:AssumeRole",
        "sts:TagSession",
      ]
    }]
  })

  tags = local.common_tags
}

# Scoped after the upstream Karpenter controller policy: the controller can
# only launch, tag, and terminate instances that belong to this cluster,
# pass only this cluster's node role, and read only this cluster's
# interruption queue. Describe/pricing/SSM reads stay unscoped because
# those APIs do not support resource-level permissions.
resource "aws_iam_policy" "controller" {
  name        = "KarpenterController-${var.cluster_name}"
  description = "Karpenter controller permissions for EKS cluster ${var.cluster_name}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "LaunchInstancesFromTaggedLaunchTemplate"
        Effect = "Allow"
        Action = ["ec2:RunInstances"]
        Resource = [
          "arn:${local.partition}:ec2:${local.region}:*:launch-template/*",
        ]
        Condition = {
          StringEquals = {
            "aws:ResourceTag/${local.cluster_tag_key}" = "owned"
          }
        }
      },
      {
        Sid    = "LaunchInstancesInDiscoveredSubnetsAndSecurityGroups"
        Effect = "Allow"
        Action = ["ec2:RunInstances"]
        Resource = [
          "arn:${local.partition}:ec2:${local.region}:*:subnet/*",
          "arn:${local.partition}:ec2:${local.region}:*:security-group/*",
        ]
        Condition = {
          StringEquals = {
            "aws:ResourceTag/karpenter.sh/discovery" = var.cluster_name
          }
        }
      },
      {
        Sid    = "LaunchTaggedInstancesVolumesAndInterfaces"
        Effect = "Allow"
        Action = [
          "ec2:RunInstances",
          "ec2:CreateFleet",
        ]
        Resource = [
          "arn:${local.partition}:ec2:${local.region}:*:instance/*",
          "arn:${local.partition}:ec2:${local.region}:*:volume/*",
          "arn:${local.partition}:ec2:${local.region}:*:network-interface/*",
          "arn:${local.partition}:ec2:${local.region}:*:spot-instances-request/*",
          "arn:${local.partition}:ec2:${local.region}:*:launch-template/*",
          "arn:${local.partition}:ec2:${local.region}:*:fleet/*",
        ]
        Condition = {
          StringEquals = {
            "aws:RequestTag/${local.cluster_tag_key}" = "owned"
            "aws:RequestTag/eks:eks-cluster-name"     = var.cluster_name
          }
        }
      },
      {
        Sid    = "TagInstancesOnLaunch"
        Effect = "Allow"
        Action = ["ec2:CreateTags"]
        Resource = [
          "arn:${local.partition}:ec2:${local.region}:*:instance/*",
          "arn:${local.partition}:ec2:${local.region}:*:volume/*",
          "arn:${local.partition}:ec2:${local.region}:*:network-interface/*",
          "arn:${local.partition}:ec2:${local.region}:*:launch-template/*",
          "arn:${local.partition}:ec2:${local.region}:*:spot-instances-request/*",
          "arn:${local.partition}:ec2:${local.region}:*:fleet/*",
        ]
        Condition = {
          StringEquals = {
            "aws:RequestTag/${local.cluster_tag_key}" = "owned"
            "ec2:CreateAction" = [
              "RunInstances",
              "CreateFleet",
              "CreateLaunchTemplate",
            ]
          }
        }
      },
      {
        Sid    = "TerminateOwnInstances"
        Effect = "Allow"
        Action = [
          "ec2:TerminateInstances",
          "ec2:DeleteLaunchTemplate",
        ]
        Resource = [
          "arn:${local.partition}:ec2:${local.region}:*:instance/*",
          "arn:${local.partition}:ec2:${local.region}:*:launch-template/*",
        ]
        Condition = {
          StringEquals = {
            "aws:ResourceTag/${local.cluster_tag_key}" = "owned"
          }
        }
      },
      {
        Sid    = "ReadCapacityPricingAndAmiParameters"
        Effect = "Allow"
        Action = [
          "ec2:DescribeAvailabilityZones",
          "ec2:DescribeImages",
          "ec2:DescribeInstances",
          "ec2:DescribeInstanceTypeOfferings",
          "ec2:DescribeInstanceTypes",
          "ec2:DescribeLaunchTemplates",
          "ec2:DescribeSecurityGroups",
          "ec2:DescribeSpotPriceHistory",
          "ec2:DescribeSubnets",
          "pricing:GetProducts",
          "ssm:GetParameter",
        ]
        Resource = ["*"]
      },
      {
        Sid      = "DescribeOwnCluster"
        Effect   = "Allow"
        Action   = ["eks:DescribeCluster"]
        Resource = ["arn:${local.partition}:eks:${local.region}:${local.account_id}:cluster/${var.cluster_name}"]
      },
      {
        Sid      = "PassNodeRoleToEc2Only"
        Effect   = "Allow"
        Action   = ["iam:PassRole"]
        Resource = [aws_iam_role.node.arn]
        Condition = {
          StringEquals = {
            "iam:PassedToService" = "ec2.amazonaws.com"
          }
        }
      },
      {
        # EC2NodeClass spec.role mode: Karpenter builds the instance
        # profile for the node role itself, so it needs profile management
        # scoped to this cluster's profile name pattern.
        Sid    = "ManageNodeInstanceProfiles"
        Effect = "Allow"
        Action = [
          "iam:CreateInstanceProfile",
          "iam:TagInstanceProfile",
          "iam:AddRoleToInstanceProfile",
          "iam:RemoveRoleFromInstanceProfile",
          "iam:DeleteInstanceProfile",
          "iam:GetInstanceProfile",
        ]
        Resource = ["arn:${local.partition}:iam::${local.account_id}:instance-profile/${var.cluster_name}_*"]
        Condition = {
          StringEquals = {
            "aws:ResourceTag/${local.cluster_tag_key}"      = "owned"
            "aws:ResourceTag/topology.kubernetes.io/region" = local.region
          }
        }
      },
      {
        Sid    = "ReadInterruptionQueue"
        Effect = "Allow"
        Action = [
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueUrl",
        ]
        Resource = [aws_sqs_queue.interruption.arn]
      },
    ]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "controller" {
  role       = aws_iam_role.controller.name
  policy_arn = aws_iam_policy.controller.arn
}

resource "aws_eks_pod_identity_association" "controller" {
  cluster_name    = var.cluster_name
  namespace       = var.namespace
  service_account = var.service_account_name
  role_arn        = aws_iam_role.controller.arn
}

# ---------------------------------------------------------------------------
# Node IAM role (assumed by every instance Karpenter launches)
# ---------------------------------------------------------------------------

resource "aws_iam_role" "node" {
  name = "KarpenterNodeRole-${var.cluster_name}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "node_worker" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "node_cni" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonEKS_CNI_Policy"
}

resource "aws_iam_role_policy_attachment" "node_registry" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonEC2ContainerRegistryPullOnly"
}

# ---------------------------------------------------------------------------
# Interruption queue: EventBridge -> SQS -> Karpenter controller
# ---------------------------------------------------------------------------

resource "aws_sqs_queue" "interruption" {
  name                      = "Karpenter-${var.cluster_name}"
  message_retention_seconds = 300
  sqs_managed_sse_enabled   = true

  tags = local.common_tags
}

resource "aws_sqs_queue_policy" "interruption" {
  queue_url = aws_sqs_queue.interruption.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowEventBridgeToSend"
      Effect    = "Allow"
      Principal = { Service = ["events.amazonaws.com", "sqs.amazonaws.com"] }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.interruption.arn
    }]
  })
}

locals {
  interruption_events = {
    spot_interruption = {
      description = "EC2 Spot Instance Interruption Warning"
      pattern = {
        source        = ["aws.ec2"]
        "detail-type" = ["EC2 Spot Instance Interruption Warning"]
      }
    }
    rebalance_recommendation = {
      description = "EC2 Instance Rebalance Recommendation"
      pattern = {
        source        = ["aws.ec2"]
        "detail-type" = ["EC2 Instance Rebalance Recommendation"]
      }
    }
    instance_state_change = {
      description = "EC2 Instance State-change Notification"
      pattern = {
        source        = ["aws.ec2"]
        "detail-type" = ["EC2 Instance State-change Notification"]
      }
    }
    scheduled_change = {
      description = "AWS Health Event (scheduled instance change)"
      pattern = {
        source        = ["aws.health"]
        "detail-type" = ["AWS Health Event"]
        detail = {
          service           = ["EC2"]
          eventTypeCategory = ["scheduledChange"]
        }
      }
    }
  }
}

resource "aws_cloudwatch_event_rule" "interruption" {
  for_each = local.interruption_events

  name          = "Karpenter-${var.cluster_name}-${replace(each.key, "_", "-")}"
  description   = "Karpenter interruption handling: ${each.value.description}"
  event_pattern = jsonencode(each.value.pattern)

  tags = local.common_tags
}

resource "aws_cloudwatch_event_target" "interruption" {
  for_each = aws_cloudwatch_event_rule.interruption

  rule      = each.value.name
  target_id = "KarpenterInterruptionQueue"
  arn       = aws_sqs_queue.interruption.arn
}

# ---------------------------------------------------------------------------
# Karpenter controller (Helm, public ECR OCI chart)
# ---------------------------------------------------------------------------

resource "helm_release" "karpenter" {
  name       = "karpenter"
  namespace  = var.namespace
  repository = "oci://public.ecr.aws/karpenter"
  chart      = "karpenter"
  version    = var.karpenter_version

  wait    = true
  timeout = 600

  values = [yamlencode({
    replicas = var.controller_replicas
    serviceAccount = {
      name = var.service_account_name
    }
    controller = {
      resources = {
        requests = {
          cpu    = var.controller_cpu_request
          memory = var.controller_memory_request
        }
        limits = {
          cpu    = "1"
          memory = "1Gi"
        }
      }
    }
    settings = {
      clusterName       = var.cluster_name
      clusterEndpoint   = var.cluster_endpoint
      interruptionQueue = aws_sqs_queue.interruption.name
    }
  })]

  # The Pod Identity association must exist before the controller pods
  # start, or their first AWS calls fail until the pods restart.
  depends_on = [
    aws_eks_pod_identity_association.controller,
    aws_iam_role_policy_attachment.controller,
    aws_sqs_queue_policy.interruption,
  ]
}
