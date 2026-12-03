# Entitle agent on Azure Container Apps

`main.bicep` is the Azure Container Apps (ACA) counterpart of the `entitle-agent` Helm chart: one
declarative template, versioned and released from this repository, that customers install and
upgrade the same way they would a chart.

| Helm | ACA template |
|---|---|
| `helm install` / `helm upgrade --install` | `az deployment group create` (run it again to upgrade) |
| `values.yaml` | a parameters file (`main.parameters.example.json`) |
| chart version | template release (tag in this repo) |
| token decoded by the hook Job | token decoded in the template (`json(base64ToString(agentToken))`) |
| Datadog logs sidecar | the same sidecar (`enableDatadog`, on by default) |

## What it deploys

Into the target resource group:

- a user-assigned **managed identity** (the agent's Azure login)
- a **Key Vault** with role-based access, and **Key Vault Secrets Officer** for the identity
  (`createKeyVault=false` / `assignKeyVaultRole=false` to reuse existing ones)
- a **Container Apps environment** with Log Analytics, or an existing one (`existingEnvironmentId`;
  some subscriptions allow only one environment per region)
- the **container app**: the agent, 2 CPU / 4 GiB in total, exactly one replica, no ingress, plus the
  Datadog logs sidecar

From the agent token (routing v2 only) it derives the gateway `agent.<platform>.entitle.io`, the image
(`entitle-agent`, or `entitle-agent-qa` on QA) and the `clientSecret` (registry password and Datadog key),
exactly like `charts/entitle-agent/templates/hook-extract-job.yaml`.

Not available without Kubernetes: auto-update and job mode. The Kubernetes-only service-account
validator is skipped (`ENTITLE_VALIDATION_TYPES=["KMS"]`).

## Install

```bash
az group create -n entitle-agent-rg -l westeurope
az deployment group create -g entitle-agent-rg --template-file main.bicep \
  --parameters agentToken="$(tr -d '[:space:]' < token.txt)" keyVaultName=<globally-unique-name>
```

Strip whitespace from the token as shown: a trailing newline breaks the base64 decoding.

## Upgrade

Run the same command again (or with a newer template release). The deployment is declarative: Azure
changes only what differs, and the app gets a new revision. Pin the agent version with `imageTag=<tag>`.

## Check

```bash
az containerapp logs show -g entitle-agent-rg -n entitle-agent --container entitle-agent --tail 300 \
  | grep -oE 'Healthcheck validator [A-Za-z]+ (ran successfully|failed)' | sort | uniq -c
```
