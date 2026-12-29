# Native Terraform tests with mock providers: they plan the module with
# no AWS account and no cluster, and assert the wiring that matters —
# Pod Identity binding, interruption queue naming, Helm settings, and the
# shape of the controller IAM policy.
#
# Run with: terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }
  mock_data "aws_region" {
    defaults = {
      name = "us-east-1"
    }
  }

  # Mock-generated ARNs are random strings that fail the provider's ARN
  # validation on apply, so pin well-formed ones.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/mock-role"
    }
  }
  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/mock-policy"
    }
  }
  mock_resource "aws_sqs_queue" {
    defaults = {
      arn = "arn:aws:sqs:us-east-1:123456789012:Karpenter-demo-cluster"
      id  = "https://sqs.us-east-1.amazonaws.com/123456789012/Karpenter-demo-cluster"
    }
  }
}

mock_provider "helm" {}

variables {
  cluster_name     = "demo-cluster"
  cluster_endpoint = "https://example.eks.amazonaws.com"
}

run "pod_identity_binds_controller_role_to_service_account" {
  command = plan

  assert {
    condition     = aws_eks_pod_identity_association.controller.cluster_name == "demo-cluster"
    error_message = "Pod Identity association must target the given cluster."
  }

  assert {
    condition     = aws_eks_pod_identity_association.controller.namespace == "kube-system"
    error_message = "Controller should run in kube-system by default."
  }

  assert {
    condition     = aws_eks_pod_identity_association.controller.service_account == "karpenter"
    error_message = "Pod Identity association must bind the karpenter service account."
  }
}

run "interruption_queue_and_event_rules" {
  command = plan

  assert {
    condition     = aws_sqs_queue.interruption.name == "Karpenter-demo-cluster"
    error_message = "Interruption queue name must be Karpenter-<cluster>."
  }

  assert {
    condition     = aws_sqs_queue.interruption.sqs_managed_sse_enabled == true
    error_message = "Interruption queue must be encrypted."
  }

  assert {
    condition     = length(aws_cloudwatch_event_rule.interruption) == 4
    error_message = "Expected four EventBridge rules: spot warning, rebalance, state change, scheduled change."
  }
}

run "helm_release_points_at_cluster_and_queue" {
  command = plan

  assert {
    condition     = helm_release.karpenter.version == "1.6.3"
    error_message = "Default Karpenter chart version changed; update the test with it."
  }

  assert {
    condition     = strcontains(helm_release.karpenter.values[0], "demo-cluster")
    error_message = "Helm values must carry the cluster name."
  }

  assert {
    condition     = strcontains(helm_release.karpenter.values[0], "Karpenter-demo-cluster")
    error_message = "Helm values must carry the interruption queue name."
  }
}

run "controller_policy_is_scoped_to_this_cluster" {
  # apply (against mock providers) so the policy string, which embeds the
  # node role ARN and queue ARN, is fully known.
  command = apply

  assert {
    condition     = strcontains(aws_iam_policy.controller.policy, "kubernetes.io/cluster/demo-cluster")
    error_message = "Controller policy must scope instance actions by the cluster tag."
  }

  assert {
    condition     = strcontains(aws_iam_policy.controller.policy, "iam:PassRole")
    error_message = "Controller policy must include PassRole for the node role."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.controller.policy, "\"ec2:*\"")
    error_message = "Controller policy must never grant ec2:*."
  }
}

run "node_role_name_is_predictable_for_ec2nodeclass" {
  command = plan

  assert {
    condition     = output.node_role_name == "KarpenterNodeRole-demo-cluster"
    error_message = "Node role name feeds EC2NodeClass spec.role and must stay predictable."
  }

  assert {
    condition     = output.discovery_tag_value == "demo-cluster"
    error_message = "Discovery tag value must equal the cluster name."
  }
}
