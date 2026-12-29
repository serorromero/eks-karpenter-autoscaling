# Cost and consolidation: the knobs that matter

Karpenter saves money three ways, and each one is a deliberate setting in
this repo rather than a default you hope for.

## 1. Right-sized nodes, launched on demand

Cluster Autoscaler scales node groups: fixed instance types, fixed
minimums. Karpenter looks at pending pods and launches the cheapest node
that fits them, from the instance families the NodePool allows
(`k8s/nodepools.yaml`: c/m/r categories, generation 6+, no tiny sizes).
When nothing is pending, it launches nothing. There is no minimum node
count to pay for at 3 a.m.

## 2. Spot capacity with an On-Demand fallback

The `default` pool allows both `spot` and `on-demand` capacity types.
Karpenter prices Spot first across every allowed instance type and
availability zone, and falls back to On-Demand when Spot capacity is not
available, so a Spot shortage delays nothing. The `batch` pool is Spot
only and tainted: interruptible jobs opt in with a toleration, and
nothing else can land there.

Spot only works if interruptions are handled. That is what the SQS queue
and EventBridge rules in `main.tf` are for: Spot interruption warnings,
rebalance recommendations, instance state changes, and scheduled-change
health events land in the queue, the controller reads them, and the node
is cordoned and drained before AWS reclaims it instead of pods dying
with the instance.

## 3. Consolidation and expiry

`consolidationPolicy: WhenEmptyOrUnderutilized` lets Karpenter replace a
half-empty node with a cheaper one (including Spot-to-Spot) and delete
empty nodes, after a 1-minute wait so short load dips do not churn
nodes. Disruption budgets cap how much of a pool can be disrupted at
once (10% for `default`, 20% for `batch`), so consolidation never takes
out a whole workload in one pass. `expireAfter` (720h on `default`,
168h on `batch`) forces node replacement on a schedule, which is how
AMI and kubelet updates roll through without a separate upgrade project.

## Guardrails

- **Pool limits** (`limits.cpu` / `limits.memory`) are a hard ceiling on
  total capacity per pool. A buggy deployment can request a thousand
  pods; it cannot grow the bill past the limit.
- **Controller IAM** is scoped by cluster tag: the controller can only
  launch, tag, and terminate instances belonging to this cluster, pass
  only this cluster's node role, and read only this cluster's queue.
- **Node hardening** lives in the EC2NodeClass: encrypted gp3 disks and
  IMDSv2-only metadata with a hop limit of 1, so pods cannot reach
  instance credentials.

## Watching it work

```bash
kubectl apply -f k8s/inflate.yaml
kubectl scale deployment/inflate --replicas=10
kubectl get nodeclaims -w          # nodes appear for the pending pods
kubectl scale deployment/inflate --replicas=0
kubectl get nodes -w               # consolidation removes them again
```
