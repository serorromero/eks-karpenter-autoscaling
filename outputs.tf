output "controller_role_arn" {
  description = "ARN of the IAM role the Karpenter controller assumes through EKS Pod Identity."
  value       = aws_iam_role.controller.arn
}

output "node_role_name" {
  description = "Name of the IAM role Karpenter-launched nodes assume. Put this in EC2NodeClass spec.role."
  value       = aws_iam_role.node.name
}

output "node_role_arn" {
  description = "ARN of the IAM role Karpenter-launched nodes assume."
  value       = aws_iam_role.node.arn
}

output "interruption_queue_name" {
  description = "Name of the SQS queue that receives Spot interruption and instance state-change events."
  value       = aws_sqs_queue.interruption.name
}

output "discovery_tag_value" {
  description = "Value for the karpenter.sh/discovery tag. Tag the private subnets and the node security group with karpenter.sh/discovery = this value so the EC2NodeClass can find them."
  value       = var.cluster_name
}
