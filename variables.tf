variable "cluster_name" {
  description = "Name of the existing EKS cluster Karpenter will manage nodes for. Also used as the default karpenter.sh/discovery tag value for subnet and security-group selection."
  type        = string

  validation {
    condition     = length(trimspace(var.cluster_name)) > 0
    error_message = "cluster_name must not be empty."
  }
}

variable "cluster_endpoint" {
  description = "HTTPS endpoint of the EKS cluster API server, passed to the Karpenter controller so it can reach the cluster from inside AWS."
  type        = string

  validation {
    condition     = startswith(var.cluster_endpoint, "https://")
    error_message = "cluster_endpoint must be an https:// URL."
  }
}

variable "karpenter_version" {
  description = "Karpenter Helm chart version to install from the public ECR OCI registry."
  type        = string
  default     = "1.6.3"
}

variable "namespace" {
  description = "Kubernetes namespace for the Karpenter controller. kube-system keeps it off Karpenter-managed nodes in most clusters."
  type        = string
  default     = "kube-system"
}

variable "service_account_name" {
  description = "Service account the Karpenter controller runs as; the EKS Pod Identity association binds the controller IAM role to it."
  type        = string
  default     = "karpenter"
}

variable "controller_replicas" {
  description = "Number of Karpenter controller replicas. Two gives leader-election failover during node disruption."
  type        = number
  default     = 2

  validation {
    condition     = var.controller_replicas >= 1 && var.controller_replicas <= 3
    error_message = "controller_replicas must be between 1 and 3."
  }
}

variable "controller_cpu_request" {
  description = "CPU request for each Karpenter controller pod."
  type        = string
  default     = "500m"
}

variable "controller_memory_request" {
  description = "Memory request for each Karpenter controller pod."
  type        = string
  default     = "512Mi"
}

variable "tags" {
  description = "Extra AWS tags applied to every resource this module creates."
  type        = map(string)
  default     = {}
}
