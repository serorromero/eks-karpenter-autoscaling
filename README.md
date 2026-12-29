# eks-karpenter-autoscaling

> **Portfolio demonstration project.** This is not affiliated with any employer and contains no employer code or data. It was built to showcase Terraform, Amazon EKS, and Kubernetes platform skills.

Terraform module that installs [Karpenter](https://karpenter.sh) on an existing Amazon EKS cluster for fast, cost-aware node autoscaling: Spot capacity with an On-Demand fallback, consolidation of underutilized nodes, and interruption handling so Spot reclaims drain pods instead of killing them.

## Architecture

```
Existing EKS cluster
├── Karpenter controller (Helm, kube-system, 2 replicas)
│   └── IAM role via EKS Pod Identity — no static credentials
├── NodePools (k8s/nodepools.yaml)
│   ├── default — Spot + On-Demand, c/m/r families, 100 CPU ceiling
│   └── batch   — Spot only, tainted, for interruptible jobs
├── EC2NodeClass (k8s/ec2nodeclass.yaml.tmpl)
│   └── AL2023 AMI, tag-discovered subnets/security groups,
│       encrypted gp3 disks, IMDSv2 only
└── Interruption handling
    └── EventBridge rules → SQS queue → controller drains nodes
        before AWS reclaims them
```

What this demonstrates:

- Karpenter v1 APIs (`NodePool`, `EC2NodeClass`) with two pools: general workloads on Spot with On-Demand fallback, batch jobs Spot-only behind a taint
- Consolidation (`WhenEmptyOrUnderutilized`), disruption budgets, pool limits as a cost ceiling, and scheduled node expiry for AMI rollouts — see [docs/cost-and-consolidation.md](docs/cost-and-consolidation.md)
- Least-privilege controller IAM scoped by cluster tag, following the upstream Karpenter policy shape; the controller can only launch and terminate this cluster's instances and pass this cluster's node role
- EKS Pod Identity for controller credentials instead of IRSA/OIDC plumbing
- Spot interruption handling wired end to end: four EventBridge rules (interruption warning, rebalance recommendation, state change, scheduled change) into an encrypted SQS queue
- Native Terraform tests with mock providers, so the module's wiring is verified in CI with no AWS account

## Usage

Prerequisites: an EKS cluster (1.29+) with the EKS Pod Identity Agent add-on, private subnets and the node security group tagged `karpenter.sh/discovery = <cluster name>`, and a small managed node group or Fargate profile for system pods so the controller never runs on a Karpenter-managed node.

```bash
cd examples/complete
terraform init
terraform apply -var cluster_name=<your-cluster> -var region=us-east-1

# Render the EC2NodeClass with the node role name from Terraform, then apply
../../scripts/render-manifests.sh
kubectl apply -f ../../k8s/rendered/
kubectl get nodepools,ec2nodeclasses
```

Watch it scale with the demo workload:

```bash
kubectl apply -f k8s/inflate.yaml
kubectl scale deployment/inflate --replicas=10
kubectl get nodeclaims -w
kubectl scale deployment/inflate --replicas=0   # consolidation removes the nodes
```

> **Cost warning:** applying this configuration launches real EC2 instances through Karpenter that cost money. The pool limits cap the total, but run `terraform destroy` and delete the NodePools when you are done with the demo.

## Files

| File | Purpose |
|---|---|
| `main.tf` | Controller + node IAM, Pod Identity association, interruption queue and EventBridge rules, Karpenter Helm release |
| `variables.tf` | Inputs (cluster name/endpoint, chart version, controller sizing) |
| `outputs.tf` | Node role name for the EC2NodeClass, queue name, discovery tag value |
| `versions.tf` | Terraform >= 1.7, AWS provider ~> 5.0, Helm provider ~> 2.17 |
| `k8s/nodepools.yaml` | `default` and `batch` NodePools |
| `k8s/ec2nodeclass.yaml.tmpl` | EC2NodeClass template, rendered from Terraform outputs |
| `k8s/inflate.yaml` | Demo workload for watching scale-up and consolidation |
| `examples/complete/main.tf` | Full working example against an existing cluster |
| `tests/karpenter.tftest.hcl` | Native Terraform tests with mock providers |
| `tests/validate_manifests.py` | Manifest invariants (APIs, limits, budgets, encryption, IMDSv2) |
| `docs/cost-and-consolidation.md` | Why each cost knob is set the way it is |

## CI

Every push runs `terraform fmt -check`, `terraform validate` on the module and the example, `terraform test` with mock providers, a tfsec scan, and the manifest validator (see `.github/workflows/ci.yml`). Locally: `make validate`.
