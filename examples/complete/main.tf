# Complete example: install Karpenter on an existing EKS cluster.
#
# Portfolio demonstration project, not affiliated with any employer.
#
# Prerequisites:
#   * an EKS cluster (1.29+) with the EKS Pod Identity Agent add-on
#   * private subnets and the node security group tagged
#     karpenter.sh/discovery = <cluster name>, so the EC2NodeClass in
#     ../../k8s can discover them
#   * a small managed node group (or Fargate profile) for system pods, so
#     the Karpenter controller itself never runs on a Karpenter node
#
# Usage:
#   terraform init
#   terraform apply -var cluster_name=<your-cluster> -var region=us-east-1
#   ../../scripts/render-manifests.sh   # fills in k8s/ templates
#   kubectl apply -f ../../k8s/rendered/

terraform {
  required_version = ">= 1.7"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.17"
    }
  }
}

variable "cluster_name" {
  description = "Name of the existing EKS cluster."
  type        = string
}

variable "region" {
  description = "AWS region the cluster lives in."
  type        = string
  default     = "us-east-1"
}

provider "aws" {
  region = var.region
}

data "aws_eks_cluster" "this" {
  name = var.cluster_name
}

data "aws_eks_cluster_auth" "this" {
  name = var.cluster_name
}

provider "helm" {
  kubernetes {
    host                   = data.aws_eks_cluster.this.endpoint
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
    token                  = data.aws_eks_cluster_auth.this.token
  }
}

module "karpenter" {
  source = "../.."

  cluster_name     = var.cluster_name
  cluster_endpoint = data.aws_eks_cluster.this.endpoint

  tags = {
    Project = "eks-karpenter-autoscaling"
  }
}

output "node_role_name" {
  description = "Put this in EC2NodeClass spec.role (render-manifests.sh reads it)."
  value       = module.karpenter.node_role_name
}

output "interruption_queue_name" {
  description = "SQS queue receiving Spot interruption events."
  value       = module.karpenter.interruption_queue_name
}

output "discovery_tag_value" {
  description = "Tag subnets and the node security group karpenter.sh/discovery = this value."
  value       = module.karpenter.discovery_tag_value
}
