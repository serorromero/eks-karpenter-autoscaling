#!/usr/bin/env python3
"""Validate the Karpenter Kubernetes manifests without a cluster.

Renders the EC2NodeClass template with dummy values, parses every
manifest in k8s/, and asserts the invariants the README promises:
current v1 APIs, pool limits, consolidation, disruption budgets,
encrypted gp3 disks, and IMDSv2-only node metadata.

Usage: python3 tests/validate_manifests.py   (needs PyYAML)
"""

from __future__ import annotations

import string
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
K8S = ROOT / "k8s"

FAILURES: list[str] = []


def check(condition: bool, message: str) -> None:
    if condition:
        print(f"ok   {message}")
    else:
        FAILURES.append(message)
        print(f"FAIL {message}")


def load(path: Path) -> list[dict]:
    return [doc for doc in yaml.safe_load_all(path.read_text()) if doc]


def main() -> int:
    # --- EC2NodeClass (rendered from the template with dummy values) ---
    template = string.Template((K8S / "ec2nodeclass.yaml.tmpl").read_text())
    rendered = template.substitute(
        CLUSTER_NAME="demo-cluster",
        NODE_ROLE_NAME="KarpenterNodeRole-demo-cluster",
    )
    node_classes = [d for d in yaml.safe_load_all(rendered) if d]
    check(len(node_classes) == 1, "exactly one EC2NodeClass")
    node_class = node_classes[0]
    check(node_class["apiVersion"] == "karpenter.k8s.aws/v1",
          "EC2NodeClass uses karpenter.k8s.aws/v1")
    check(node_class["spec"]["role"] == "KarpenterNodeRole-demo-cluster",
          "EC2NodeClass role comes from the Terraform output")
    check(node_class["spec"]["subnetSelectorTerms"][0]["tags"]
          ["karpenter.sh/discovery"] == "demo-cluster",
          "subnets are discovered by the karpenter.sh/discovery tag")
    ebs = node_class["spec"]["blockDeviceMappings"][0]["ebs"]
    check(ebs["encrypted"] is True and ebs["volumeType"] == "gp3",
          "node disks are encrypted gp3")
    metadata = node_class["spec"]["metadataOptions"]
    check(metadata["httpTokens"] == "required"
          and metadata["httpPutResponseHopLimit"] == 1,
          "IMDSv2 required, hop limit 1 (pods cannot reach metadata)")

    # --- NodePools ---
    pools = {p["metadata"]["name"]: p for p in load(K8S / "nodepools.yaml")}
    check(set(pools) == {"default", "batch"}, "default and batch NodePools exist")
    for name, pool in pools.items():
        check(pool["apiVersion"] == "karpenter.sh/v1",
              f"{name} pool uses karpenter.sh/v1")
        check("cpu" in pool["spec"]["limits"],
              f"{name} pool has a CPU limit ceiling")
        disruption = pool["spec"]["disruption"]
        check(disruption["consolidationPolicy"] == "WhenEmptyOrUnderutilized",
              f"{name} pool consolidates underutilized nodes")
        check(bool(disruption.get("budgets")),
              f"{name} pool has a disruption budget")
        template_spec = pool["spec"]["template"]["spec"]
        check(template_spec["nodeClassRef"]["name"] == "default",
              f"{name} pool references the default EC2NodeClass")
        check("expireAfter" in template_spec,
              f"{name} pool expires nodes on a schedule")

    def capacity_types(pool: dict) -> list[str]:
        for req in pool["spec"]["template"]["spec"]["requirements"]:
            if req["key"] == "karpenter.sh/capacity-type":
                return req["values"]
        return []

    check(set(capacity_types(pools["default"])) == {"spot", "on-demand"},
          "default pool allows Spot with On-Demand fallback")
    check(capacity_types(pools["batch"]) == ["spot"],
          "batch pool is Spot only")
    batch_taints = pools["batch"]["spec"]["template"]["spec"].get("taints", [])
    check(any(t["key"] == "workload-type" and t["effect"] == "NoSchedule"
              for t in batch_taints),
          "batch pool is tainted so general workloads stay off it")

    # --- Demo workload ---
    inflate = load(K8S / "inflate.yaml")[0]
    check(inflate["spec"]["replicas"] == 0,
          "inflate demo starts at zero replicas")
    container = inflate["spec"]["template"]["spec"]["containers"][0]
    check(container["resources"]["requests"]["cpu"] == "1",
          "inflate pods request 1 CPU so scaling is visible")

    if FAILURES:
        print(f"\n{len(FAILURES)} check(s) failed")
        return 1
    print("\nAll manifest checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
