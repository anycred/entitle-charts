Entitle Agent
===========

A Helm Chart for Entitle's Agent.

## What's New in v2.0.0

- **Simplified install:** Just pass `agent.token` — the chart auto-extracts `imageCredentials` from the token blob. No need to decode and pass it separately.
- **Pre-existing Secret support:** New `agent.secretRef` lets you reference a pre-existing Kubernetes Secret instead of passing credentials at install time. A pre-install hook automatically extracts image pull credentials and Datadog API key from the token — single-value install.
- **Sane defaults:** `kmsType` defaults to `kubernetes_secret_manager`, `platform.mode` to `native`.
- **GCP field rename:** `platform.gke` renamed to `platform.gcp` for consistency.
- **Standard Helm patterns:** `nameOverride`, `fullnameOverride`, `serviceAccount` config, `podLabels`.
- **CI/CD:** Integration tests for all install scenarios, automated chart version bump on release.

### Upgrade Notes

If you're upgrading from v1.x:
- Existing `helm install` commands with explicit `--set agent.token=...` and `--set imageCredentials=...` continue to work unchanged.
- `imageCredentials` is now **optional** — it's auto-extracted from the token blob. You can remove it from your install commands.
- **GCP users:** `platform.gke.serviceAccount` and `platform.gke.projectId` are now `platform.gcp.serviceAccount` and `platform.gcp.projectId`.

### Upgrading with an older token (`imageCredentials` / `datadogApiKey` missing)

The chart auto-extracts `imageCredentials` and `datadogApiKey` from the `agent.token` blob.
**Older tokens (issued before this feature) do not contain these fields.** If you upgrade to
v2.x with an old token and don't pass the values, the chart now **fails the install/upgrade**
with a message naming the missing field and how to provide it — instead of deploying into a
broken state (agent pods `ImagePullBackOff`, Datadog pods `CrashLoopBackOff`).

To resolve, pick whichever fits:

- **Issue a new token** from Entitle (Org Settings) — new tokens include both fields — and pass it with `--set agent.token=<TOKEN>`.
- **Reuse your previous values.** If your earlier release already supplied these values (e.g. a v1.x install that passed `--set imageCredentials=...`), keep them on upgrade with `--reuse-values`:

  ```bash
  helm upgrade entitle-agent entitle/entitle-agent --reuse-values -n entitle
  ```

  `--reuse-values` carries over every value from your previous release, so credentials you set
  before are preserved without re-specifying them.

  > **Exception — moving onto a newly issued token.** Run that one upgrade *without*
  > `--reuse-values`, re-passing any values you set yourself with `--set`/`-f`. The flag
  > would carry over the previous release's monitoring configuration, which a newly issued
  > token cannot use. If you run it with the flag and `datadog.enabled=true`, the chart
  > stops the upgrade before changing anything and prints what to do. All other upgrades
  > are unaffected.

- **Pass the values explicitly:** `--set imageCredentials=<base64-dockerconfigjson>` and/or `--set datadog.datadog.apiKey=<datadog-api-key>` (or `--set imagePullSecret.name=<existing-secret>` to use your own registry secret; `--set datadog.enabled=false` to disable Datadog).

**Rolling back.** A release on a newly issued token needs chart 2.13.0 or later. Going below
that fails with `imageCredentials is missing… likely an older token`, which reads backwards
here — the token is newer than the chart, so re-issuing it will not help. Stay on 2.13.0 or
later, or contact Entitle support for a token the older chart accepts.

## Installation Scenarios

The chart supports four installation scenarios. **The minimum required is 1 value.**

### Scenario 1 — Simple Install (Recommended)

Just pass the agent token blob. The chart auto-extracts `imageCredentials` and `datadogApiKey` from it.

```bash
helm upgrade --install entitle-agent entitle/entitle-agent \
  --set agent.token="${TOKEN}" \
  -n entitle --create-namespace
```

> `kmsType` defaults to `kubernetes_secret_manager` — only set it if you need a different KMS (e.g., `aws_secret_manager`, `gcp_secret_manager`, `azure_secret_manager`, `hashicorp_vault`, `password_safe`).

### Scenario 2 — Pre-existing Secret (GitOps / External Secrets)

Reference a pre-existing Kubernetes Secret. The chart reads the secret at deploy time using Helm `lookup`, extracts `imageCredentials` and `datadogApiKey`, and creates the docker-login and Datadog secrets as regular chart resources — fully tracked by ArgoCD.

> **Important:** The referenced secret must exist in the namespace **before** deploying the chart. If you use External Secrets Operator, ensure the ExternalSecret is deployed and reconciled first (e.g., via a Helm pre-install hook in a wrapper chart, or a separate ArgoCD Application).

**Step 1 — Create the Secret:**

```bash
kubectl create secret generic entitle-agent-token \
  --from-literal=ENTITLE_JSON_CONFIGURATION='{"BASE64_CONFIGURATION":"<your-token>"}' \
  -n entitle
```

Or as YAML (for External Secrets Operator, Sealed Secrets, etc.):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: entitle-agent-token
  namespace: entitle
stringData:
  ENTITLE_JSON_CONFIGURATION: '{"BASE64_CONFIGURATION":"<your-token>"}'
```

**Step 2 — Install the chart:**

```bash
helm upgrade --install entitle-agent entitle/entitle-agent \
  --set agent.secretRef.name="entitle-agent-token" \
  -n entitle --create-namespace
```

The chart automatically extracts and creates:
- `entitle-agent-docker-login` (image pull credentials)
- `entitle-agent-datadog-secret` (Datadog API key)

**Egress limited to the agent gateway?** The extraction runs in hook Jobs that use Google's
public `gcr.io/cloud-builders/kubectl` image. By default it is pulled from `gcr.io`. If your
firewall only allows `agent.<platform>.entitle.io`, tell the chart your platform so the image is
pulled through the gateway instead. The chart can't read it from the Secret before the hooks run.

```bash
helm upgrade --install entitle-agent entitle/entitle-agent \
  --set agent.secretRef.name="entitle-agent-token" \
  --set agent.platform="us" \
  -n entitle --create-namespace
```

The Datadog logs sidecar follows `agent.platform` the same way. If you run the full Datadog
DaemonSet instead (`datadog.enabled=true`), its image comes from the Datadog subchart: add
`--set datadog.registry=agent.<platform>.entitle.io/monitoring-agent` (with any install method).

`agent.platform` is one of `eu`, `us`, `ca`, and must match the domain you allowed
(`agent.us.entitle.io` → `us`) and your token. To mirror the image into your own registry instead,
set `hook.image.repository` (and `imagePullSecret.name` if the mirror needs credentials).

> **Troubleshooting:** if the install times out and the `entitle-agent-extract-pull-secret` pod is
> in `ImagePullBackOff`, the hook image can't be pulled: `agent.platform` doesn't match the
> `agent.<platform>.entitle.io` domain your firewall allows, or your nodes (not only the pods) can't
> reach it on `:443`. Check with
> `kubectl -n <namespace> describe pod -l job-name=entitle-agent-extract-pull-secret`.

### Scenario 3 — Explicit Override (Backwards-Compatible)

If you have existing automation that passes credentials explicitly, this still works:

```bash
helm upgrade --install entitle-agent entitle/entitle-agent \
  --set agent.token="${TOKEN}" \
  --set imageCredentials="${IMAGE_CREDENTIALS}" \
  --set kmsType="kubernetes_secret_manager" \
  -n entitle --create-namespace
```

## Helm Events

With a routing v2 token, each `helm install`, `upgrade`, `rollback` and `uninstall` runs a short
Job (`entitle-agent-helm-event`, `-rollback`, `-uninstall`) that reports the action to Entitle
through the agent gateway, so support can see what changed on the agent. It sends the release and
the chart, agent, Helm and Kubernetes versions, never the token or credentials. The Job always
succeeds, so it never fails your helm command. Turn it off with `--set helmEvents.enabled=false`.

## OpenShift

The agent runs under the default `restricted-v2` SCC; no extra SCC grant is needed. On other
clusters the hook Jobs run as UID 1001 (the hook image defaults to root). On OpenShift that UID is
left out and OpenShift assigns one from the namespace range, which `restricted-v2` requires. The
chart detects OpenShift by the `security.openshift.io/v1` API. Helm queries the cluster for it on
`install`/`upgrade`; when rendering offline with `helm template`, pass
`--api-versions security.openshift.io/v1`, or set the hook `securityContext` yourself with
`--set hook.securityContext.runAsNonRoot=true` (a non-empty `hook.securityContext` replaces the default).

## Pre-Install

Allow outbound traffic from the agent's pods to `agent.<platform>.entitle.io` on **:8080 and
:443**. Older agents used :8080 alone; :443 carries monitoring for current agents, so opening
only :8080 leaves monitoring silently unable to report.

```shell
helm repo add datadog https://helm.datadoghq.com
helm repo add entitle https://anycred.github.io/entitle-charts/
```

### Verifying signatures (optional)

The agent image and the chart package are signed with [cosign](https://docs.sigstore.dev/cosign/system_config/installation/)
(v3 or later) using an ECDSA P-256 key. Releases published before signing was introduced carry no signature. Fetch the public key:

```shell
curl -fsSLO https://raw.githubusercontent.com/anycred/entitle-charts/master/cosign.pub
```

Verify the agent image you are about to deploy:

```shell
cosign verify --key cosign.pub ghcr.io/anycred/entitle-agent:<agent-version>
```

Verify a chart package. The signature bundle is attached to the chart's
[GitHub release](https://github.com/anycred/entitle-charts/releases):

```shell
VERSION=<chart-version>
BASE="https://github.com/anycred/entitle-charts/releases/download/entitle-agent-${VERSION}"
curl -fsSLO "${BASE}/entitle-agent-${VERSION}.tgz"
curl -fsSLO "${BASE}/entitle-agent-${VERSION}.tgz.sigstore.json"
cosign verify-blob --key cosign.pub \
  --bundle "entitle-agent-${VERSION}.tgz.sigstore.json" "entitle-agent-${VERSION}.tgz"
```

Both commands also check that the signature is recorded in the public Sigstore transparency log.

<details>
<summary> Kubernetes Secret Manager Installation (Default) </summary>

## Kubernetes Secret Manager Installation (Default)

### General Note
Kubernetes Secret Manager is the default secret manager even if your K8s cluster is hosted on GCP/AWS/Azure.

### [Chart Installation](https://helm.sh/docs/helm/helm_upgrade/)

Helm Chart installation:

- `agent.token` is given to you by Entitle (imageCredentials is auto-extracted from the token)
- You can replace namespace `entitle` with your own namespace, but it's highly discouraged

```shell
export TOKEN=<TOKEN_FROM_ENTITLE>
export NAMESPACE=entitle

helm upgrade --install entitle-agent entitle/entitle-agent \
    --set kmsType="kubernetes_secret_manager" \
    --set agent.token="${TOKEN}" \
    -n ${NAMESPACE} --create-namespace
```

<br /><br />
You are ready to go!

</details>

<details>
<summary> GCP Secret Manager Installation </summary>

## GCP Secret Manager installation

### A. Workload Identity

**Notice:** If you installed our IaC then you may now skip to the [chart installation part](#gcp-chart-installation).

Follow the following GCP (GKE) guides:

- [Google Kubernetes Engine (GKE) > Documentation > Guides > About Workload Identity](https://cloud.google.com/kubernetes-engine/docs/concepts/workload-identity)
- [Google Kubernetes Engine (GKE) > Documentation > Guides > Use Workload Identity](https://cloud.google.com/kubernetes-engine/docs/how-to/workload-identity)

In the step "**Configure applications to use Workload Identity**", use the following roles for the gcp service account:

- `roles/secretmanager.admin`
- `roles/iam.securityAdmin`
- `roles/container.developer`
- `roles/iam.workloadIdentityUser`

### B. Update `kubeconfig`

* If you have installed Entitle's Terraform IaC:

  You can set the environment variables using terraform output file `terraform_output.json`:
    ```shell
    BASTION_HOSTNAME=$(jq -r '.bastion_hostname.value' terraform_output.json)
    PROJECT_ID=$(jq -r '.project_id.value' terraform_output.json)
    ZONE=$(jq -r '.zone.value' terraform_output.json)
    REGION=$(jq -r '.region.value' terraform_output.json)
    CLUSTER_NAME=$(jq -r '.cluster_name.value' terraform_output.json)
    ENTITLE_AGENT_GKE_SERVICE_ACCOUNT_NAME=$(jq -r '.entitle_agent_gke_service_account_name.value' terraform_output.json)
    TOKEN=$(jq -r '.token.value' terraform_output.json)
    COSTUMER_NAME=$(jq -r '.costumer_name.value' terraform_output.json)
    NAMESPACE=$(jq -r '.namespace.value' terraform_output.json)
    AUTOPILOT=$(jq -r '.autopilot.value' terraform_output.json)
    AGENT_MODE=$(jq -r '.agent_mode.value' terraform_output.json)
    ```

* ### Setting up IAP-tunnel:
    ```shell
    gcloud beta compute ssh "<BASTION_HOSTNAME>" --tunnel-through-iap --project "<PROJECT_ID>" --zone "<ZONE>" -- -4 -N -L 8888:127.0.0.1:8888 -o "ExitOnForwardFailure yes" -o "ServerAliveInterval 10" &
    ```

In the following: If AutoPilot is enabled, replace --zone with --region

* If your cluster isn't configured on kubeconfig yet:
    ```shell
    gcloud container clusters get-credentials "<CLUSTER_NAME>" --zone "<ZONE>" --project "<PROJECT_ID>" --internal-ip
    ```

* Otherwise, simply replace `<CLUSTER_NAME>` and `<ZONE>` and run the following command:
    ```shell
    gcloud container clusters get-credentials <CLUSTER_NAME> --zone <ZONE>
    ```

### C. [GCP Chart Installation](https://helm.sh/docs/helm/helm_upgrade/)

- `agent.token` is given to you by Entitle

- If you have installed Entitle's Terraform IaC, you need to set up proxy(after [Setting up IAP-tunnel](#setting-up-iap-tunnel)):

```shell
export HTTPS_PROXY=localhost:8888
```

- If you want to use hashicorp vault, set kmsType to `hashicorp_vault`

```shell
helm upgrade --install entitle-agent entitle/entitle-agent \
  --set platform.mode="gcp" \
  --set kmsType="gcp_secret_manager" \
  --set platform.gcp.serviceAccount="<ENTITLE_AGENT_GKE_SERVICE_ACCOUNT_NAME>" \
  --set platform.gcp.projectId="<PROJECT_ID>" \
  --set agent.token="<TOKEN>" \
  -n "<NAMESPACE>" --create-namespace
```

If you set up environment variables you can use:

```shell
helm upgrade --install entitle-agent entitle/entitle-agent \
  --set platform.mode="gcp" \
  --set kmsType="gcp_secret_manager" \
  --set datadog.providers.gke.autopilot="${AUTOPILOT}" \
  --set platform.gcp.serviceAccount="${ENTITLE_AGENT_GKE_SERVICE_ACCOUNT_NAME}" \
  --set platform.gcp.projectId="${PROJECT_ID}" \
  --set agent.token="${TOKEN}" \
  -n "${NAMESPACE}" --create-namespace
```

</details>

<details>
<summary> AWS Secret Manager Installation </summary>

## AWS Secret Manager installation

### First things first:

#### A. Declare Variables

1. Define your cluster's name:
   ```shell
    export CLUSTER_NAME=<your-cluster-name>
   ```

2. Update kubeconfig:
   ```shell
    aws eks update-kubeconfig --name $CLUSTER_NAME --region us-east-2   # (or any other region)
   ```

3. **Notice:** If you installed our IaC then you may skip to the [chart installation part](#chart-installation).

#### B. [Create OIDC Provider](https://docs.aws.amazon.com/eks/latest/userguide/enable-iam-roles-for-service-accounts.html)

You can check if you already have the Identity Provider for your cluster using one of the following:

- Run the following command:
  ```shell
    aws eks describe-cluster --name $CLUSTER_NAME --query "cluster.identity.oidc.issuer" --output text
  ```
- Alternatively, refer to [IAM Identity Providers](https://console.aws.amazon.com/iamv2/home#/identity_providers) page in AWS Console.

If you don't have an OIDC provider, create new one:

```shell
eksctl utils associate-iam-oidc-provider --cluster $CLUSTER_NAME --approve
```

#### C. [Create IAM Policy and Role](https://docs.aws.amazon.com/eks/latest/userguide/create-service-account-iam-policy-and-role.html)

##### Create policy

  ```shell
  ACCOUNT_ID=$(aws sts get-caller-identity --query "Account" --output text)
  echo $ACCOUNT_ID

  cat > entitle-agent-policy.json <<ENDOF
  {
      "Version": "2012-10-17",
      "Statement": [
          {
              "Sid": "VisualEditor0",
              "Effect": "Allow",
              "Action": [
                "secretsmanager:UpdateSecret",
                "secretsmanager:TagResource",
                "secretsmanager:PutSecretValue",
                "secretsmanager:ListSecretVersionIds",
                "secretsmanager:GetSecretValue",
                "secretsmanager:GetResourcePolicy",
                "secretsmanager:DescribeSecret",
                "secretsmanager:DeleteSecret",
                "secretsmanager:CreateSecret"
              ],
              "Resource": "arn:aws:secretsmanager:*:${ACCOUNT_ID}:secret:Entitle/*"
          },
          {
              "Sid": "VisualEditor1",
              "Effect": "Allow",
              "Action": "secretsmanager:ListSecrets",
              "Resource" : "*"
          }
      ]
  }
  ENDOF

  aws iam create-policy --policy-name entitle-agent-policy --policy-document file://entitle-agent-policy.json
  ```

##### Create IAM role and attach policy

```shell
ACCOUNT_ID=$(aws sts get-caller-identity --query "Account" --output text)
echo $ACCOUNT_ID
OIDC_PROVIDER=$(aws eks describe-cluster --name ${CLUSTER_NAME} --query "cluster.identity.oidc.issuer" --output text | sed -e "s/^https:\/\///")
echo $OIDC_PROVIDER

cat > trust.json <<ENDOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::${ACCOUNT_ID}:oidc-provider/${OIDC_PROVIDER}"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "${OIDC_PROVIDER}:aud": "sts.amazonaws.com",
          "${OIDC_PROVIDER}:sub": "system:serviceaccount:entitle:entitle-agent-sa"
        }
      }
    }
  ]
}
ENDOF

aws iam create-role --role-name entitle-agent-role --assume-role-policy-document file://trust.json --description "Entitle Agent's AWS Role"
aws iam attach-role-policy --role-name entitle-agent-role --policy-arn=arn:aws:iam::${ACCOUNT_ID}:policy/entitle-agent-policy
```

### [Chart Installation](https://helm.sh/docs/helm/helm_upgrade/)

Eventually, you can install our Helm chart:

- `agent.token` is given to you by Entitle
- Replace `platform.aws.iamRole` with Entitle's AWS IAM Role you've created
- You can replace namespace `entitle` with your own namespace, but it's highly discouraged
- If you want to use hashicorp vault, set kmsType to `hashicorp_vault`

```shell
export TOKEN=<TOKEN_FROM_ENTITLE>
export NAMESPACE=entitle

helm upgrade --install entitle-agent entitle/entitle-agent \
    --set platform.mode="aws" \
    --set kmsType="aws_secret_manager" \
    --set platform.aws.iamRole="arn:aws:iam::${ACCOUNT_ID}:role/entitle-agent-role" \
    --set agent.token="${TOKEN}" \
    -n ${NAMESPACE} --create-namespace
```

<br /><br />
You are ready to go!

</details>

<details>
<summary> Azure Secret Manager Installation </summary>

## Azure Secret Manager installation

By the end of installation, you will have fully working Entitle Agent on your Azure Kubernetes cluster.
The installation will be based upon the follow reading materials:

### Reading Material

- [Azure Resource Manager overview](https://docs.microsoft.com/en-us/azure/azure-resource-manager/management/overview)
- [Workload Identity](https://learn.microsoft.com/en-us/azure/aks/concepts-identity)
- [Use a workload identity with an application on Azure Kubernetes Service (AKS)](https://learn.microsoft.com/en-us/azure/aks/learn/tutorial-kubernetes-workload-identity)
- [Modernize application authentication with workload identity](https://learn.microsoft.com/en-us/azure/aks/workload-identity-migrate-from-pod-identity)
- [Provide an identity to access the Azure Key Vault Provider for Secrets Store CSI Driver](https://learn.microsoft.com/en-us/azure/aks/csi-secrets-store-identity-access)
- [Deploy and configure workload identity on an Azure Kubernetes Service (AKS) cluster](https://learn.microsoft.com/en-us/azure/aks/workload-identity-deploy-cluster)

### Prerequisites

- An Azure subscription
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli)
- [Helm v3 installed](https://helm.sh/docs/intro/install/)
- [kubectl installed](https://kubernetes.io/docs/tasks/tools/install-kubectl/)
- [kubelogin installed](https://learn.microsoft.com/en-us/azure/aks/managed-aad#prerequisites)
- AKS cluster
- Verify the Azure CLI version 2.40.0 or later. Run `az --version` to find the version, and run az upgrade to upgrade the version. If you need to install or upgrade, see
  Install [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli).

#### Setup Environment Variables

```shell
export CLUSTER_NAME=<YOUR_AKS_CLUSTER_NAME>
export RESOURCE_GROUP=<YOUR_AKS_RESOURCE_GROUP>
export SUBSCRIPTION_ID=<YOUR_AZURE_SUBSCRIPTION_ID>
export LOCATION=<YOUR_AKS_LOCATION>
export NAMESPACE="entitle"
export SERVICE_ACCOUNT_NAME="entitle-agent-sa"
export WORKLOAD_IDENTITY_NAME=<YOUR_WORKLOAD_IDENTITY_NAME>
export FEDERATED_IDENTITY_NAME=<YOUR_FEDERATED_IDENTITY_NAME>
export KEY_VAULT_NAME=<YOUR_KEY_VAULT_NAME>
export AAD_GROUP_OBJECT_ID=<YOUR_AAD_GROUP_OBJECT_ID>
```

The variables `CLUSTER_NAME`, `RESOURCE_GROUP`, `SUBSCRIPTION_ID`, `LOCATION` can be found on the AKS cluster overview page.
The other variables are up to you. (we highly recommend to not change the `NAMESPACE` and `SERVICE_ACCOUNT_NAME`)

If you don't have a managed identity created and assigned to your pod, perform the following steps to create and grant the necessary permissions to Key Vault.

1. Set account subscription
    ```shell
    az account set --subscription ${SUBSCRIPTION_ID}
    ```
2. Install `aks-preview` extension
    ```shell
    az extension add --name aks-preview
    az extension update --name aks-preview
    ```
3. Register EnablePodIdentityPreview feature
    ```shell
    az feature register --namespace Microsoft.ContainerService --name EnablePodIdentityPreview
    ```
   It takes a few minutes for the status to show Registered. Verify the registration status by using the command:
   ```shell
    watch -g -n 5 az feature show --namespace "Microsoft.ContainerService" --name "EnableWorkloadIdentityPreview"
    ```
   Then run:
   ```shell
    az provider register --namespace Microsoft.ContainerService
    ```
4. Enabled AAD/OIDC/WORKLOAD IDENTITY for the cluster

   Verify that all the below not False/Null
    ```shell
   echo "$(az aks show -n ${CLUSTER_NAME} -g ${RESOURCE_GROUP} --query "oidcIssuerProfile.issuerUrl" -otsv)"
   echo "$(az aks show -n ${CLUSTER_NAME} -g ${RESOURCE_GROUP} --query "securityProfile.workloadIdentity" -otsv)"
   echo "$(az aks show -n ${CLUSTER_NAME} -g ${RESOURCE_GROUP} --query "aadProfile" -otsv)"
   ```
   If any of the above is False/Null, run the following command (with the right flags) to enable AAD/OIDC/WORKLOAD IDENTITY for the cluster:
    ```shell
    az aks update --resource-group ${RESOURCE_GROUP} --name ${CLUSTER_NAME} --enable-aad --aad-admin-group-object-ids ${AAD_GROUP_OBJECT_ID}  --enable-workload-identity --enable-oidc-issuer
    ```
5. Use the `az identity create` command to create a managed identity.
    ```shell
    az identity create --name "${WORKLOAD_IDENTITY_NAME}" --resource-group "${RESOURCE_GROUP}" --location "${LOCATION}" --subscription "${SUBSCRIPTION_ID}"
    export USER_ASSIGNED_CLIENT_ID="$(az identity show --resource-group "${RESOURCE_GROUP}" --name "${WORKLOAD_IDENTITY_NAME}" --query 'clientId' -otsv)"
    export TENANT_ID=$(az aks show --name ${CLUSTER_NAME} --resource-group "${RESOURCE_GROUP}" --query aadProfile.tenantId -o tsv)
    ```
6. Grant the managed identity the permissions required to access the resources in Azure it requires.
    ```shell
   az keyvault set-policy -n ${KEY_VAULT_NAME} --secret-permissions get set list delete --spn $USER_ASSIGNED_CLIENT_ID
    ```
7. To get the OIDC Issuer URL and save it to an environmental variable, run the following command
    ```shell
    export AKS_OIDC_ISSUER="$(az aks show -n ${CLUSTER_NAME} -g ${RESOURCE_GROUP} --query "oidcIssuerProfile.issuerUrl" -otsv)"
    echo "AKS_OIDC_ISSUER: ${AKS_OIDC_ISSUER}"
    ```
8. Set credentials for kubectl to connect to your AKS cluster
    ```shell
    az aks get-credentials -n ${CLUSTER_NAME} -g "${RESOURCE_GROUP}" --admin
    ```
   (`--admin` is optional, if you have a user with sufficient permissions you can omit it)
9. Use the `az identity federated-credential create` command to create the federated identity credential between the managed identity, the service account issuer, and the subject.
    ```shell
    az identity federated-credential create --name ${FEDERATED_IDENTITY_NAME} --identity-name ${WORKLOAD_IDENTITY_NAME} --resource-group ${RESOURCE_GROUP} --issuer ${AKS_OIDC_ISSUER} --subject system:serviceaccount:${NAMESPACE}:${SERVICE_ACCOUNT_NAME}
    ```

10. Login with kubelogin
    There are several ways login with kubelogin according to the [documentation](https://github.com/Azure/kubelogin)
    But we recommend to use the interactive login:
    ```shell
    export KUBECONFIG=<PATH_TO_KUBECONFIG>
    kubelogin convert-kubeconfig
    kubectl get no
    ```
    You will get the following message:
    `To sign in, use a web browser to open the page https://microsoft.com/devicelogin and enter the code ARJFDH6FU to authenticate.`
    Follow the instructions and login with your Azure account. After that you should see the nodes of your cluster.

11. helm install
    ```shell
    export TOKEN=<TOKEN_FROM_ENTITLE>
    ```

- If you want to use hashicorp vault, set kmsType to `hashicorp_vault`
    ```shell
    helm upgrade --install entitle-agent entitle/entitle-agent \
    --set platform.mode="azure" \
    --set kmsType="azure_secret_manager" \
    --set datadog.datadog.kubelet.tlsVerify=false \
    --set datadog.datadog.kubelet.host.valueFrom.fieldRef.fieldPath="spec.nodeName" \
    --set datadog.datadog.kubelet.hostCAPath="/etc/kubernetes/certs/kubeletserver.crt" \
    --set platform.azure.clientId=${USER_ASSIGNED_CLIENT_ID} \
    --set platform.azure.tenantId=${TENANT_ID} \
    --set platform.azure.keyVaultName=${KEY_VAULT_NAME} \
    --set agent.token="${TOKEN}" \
    -n ${NAMESPACE} --create-namespace
    ```
</details>

## Configuration

The following table lists the configurable parameters of the Entitle-agent chart and their default values.

| Parameter                        | Description                                                                                                                                                      | Default                           | Required                          |
|----------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------|-----------------------------------|-----------------------------------|
| `imageCredentials`               | Base64-encoded dockerconfigjson. **Optional** — auto-extracted from `agent.token` if not set.                                                                    | `"MISSING_CUSTOMER_DATA"`         | `false`                           |
| `imagePullSecret.name`           | Name of existing `kubernetes.io/dockerconfigjson` Secret for image pull.                                                                                         | `""`                              | `false`                           |
| `customCa.secretName`            | Name of a pre-existing Secret holding a combined CA bundle to trust (see [Custom CA bundle](#custom-ca-bundle)). Mutually exclusive with `customCa.configMapName`. | `""`                              | `false`                           |
| `customCa.configMapName`         | Name of a pre-existing ConfigMap holding a combined CA bundle to trust. Mutually exclusive with `customCa.secretName`.                                           | `""`                              | `false`                           |
| `customCa.key`                   | Key within the Secret/ConfigMap that holds the combined PEM bundle.                                                                                              | `"ca-bundle.pem"`                 | `false`                           |
| `kmsType`                        | KMS for agent to save secrets. Values: `kubernetes_secret_manager`, `aws_secret_manager`, `gcp_secret_manager`, `azure_secret_manager`, `hashicorp_vault`, `password_safe` | `"kubernetes_secret_manager"`     | `true`                            |
| `externalKmsParams.passwordSafe.url` | BeyondTrust Password Safe API URL, with the API path: `https://<host>/BeyondTrust/api/public/v3`. A server certificate from a private CA is trusted through `customCa` | `""`                              | `true` if `kmsType="password_safe"` |
| `externalKmsParams.passwordSafe.clientId` | Client ID of the Password Safe application user                                                                                                                  | `""`                              | `true` if `kmsType="password_safe"` |
| `externalKmsParams.passwordSafe.clientSecret` | Client secret of the Password Safe application user                                                                                                              | `""`                              | `true` if `kmsType="password_safe"` |
| `externalKmsParams.passwordSafe.assetName` | Name of the Password Safe asset (managed system) that holds the agent's secrets                                                                                  | `""`                              | `true` if `kmsType="password_safe"` |
| `platform.mode`                  | Cloud platform. Values: `native`, `aws`, `gcp`, `azure`                                                                                                         | `"native"`                        | `true`                            |
| `platform.aws.iamRole`           | IAM role ARN for agent's IRSA service account annotation                                                                                                         | `""`                              | `true` if `platform.mode="aws"`   |
| `platform.gcp.serviceAccount`    | GKE service account for agent's Workload Identity annotation                                                                                                     | `""`                              | `true` if `platform.mode="gcp"`   |
| `platform.gcp.projectId`         | GCP project ID for agent's Workload Identity annotation                                                                                                          | `""`                              | `true` if `platform.mode="gcp"`   |
| `platform.azure.clientId`        | Azure AD application client ID for workload identity                                                                                                             | `""`                              | `true` if `platform.mode="azure"` |
| `platform.azure.tenantId`        | Azure AD tenant ID for workload identity                                                                                                                         | `""`                              | `true` if `platform.mode="azure"` |
| `platform.azure.keyVaultName`    | Azure Key Vault name for storing agent secrets                                                                                                                   | `""`                              | `true` if `platform.mode="azure"` |
| `podAnnotations`                 | Additional annotations for agent pods                                                                                                                            | `{}`                              | `false`                           |
| `podLabels`                      | Additional labels for agent pods                                                                                                                                 | `{}`                              | `false`                           |
| `nodeSelector`                   | Node selector for agent pods                                                                                                                                     | `{}`                              | `false`                           |
| `affinity`                       | Affinity rules for agent pods                                                                                                                                    | `{}`                              | `false`                           |
| `tolerations`                    | Tolerations for agent pods                                                                                                                                       | `[]`                              | `false`                           |
| `global.environment`             | Deployment environment label; used in Datadog tags                                                                                                               | `"onprem"`                        | `false`                           |
| `agent.token`                    | Base64-encoded agent token blob from Entitle. Leave empty if using `agent.secretRef`.                                                                            | `"MISSING_CUSTOMER_DATA"`         | `true` (or `agent.secretRef.name`)  |
| `agent.secretRef.name`           | Name of existing Secret with agent configuration. When set, `agent.token` is ignored.                                                                            | `""`                              | `false`                           |
| `agent.secretRef.key`            | Key within the Secret that holds the agent configuration JSON.                                                                                                   | `"ENTITLE_JSON_CONFIGURATION"`    | `false`                           |
| `agent.platform`                 | Entitle environment of the token (`eu`, `us`, `ca`). With `agent.secretRef`, pulls the hook and Datadog sidecar images through `agent.<platform>.entitle.io`. Must match the token. | `""`                              | `true` if `agent.secretRef` with gateway-only egress |
| `hook.image.repository`          | Image for the `agent.secretRef` hook Jobs (needs bash, kubectl, python3). Override to use a private mirror (never rewritten to the gateway).                   | `"gcr.io/cloud-builders/kubectl"` | `false`                           |
| `hook.image.digest`              | Digest the hook image is pinned to (`sha256:...`)                                                                                                                | pinned in `values.yaml`           | `false`                           |
| `agent.image.repository`         | Docker image repository                                                                                                                                          | `"ghcr.io/anycred/entitle-agent"` | `false`                           |
| `agent.image.tag`                | Tag for docker image of agent                                                                                                                                    | `"latest"`                        | `false`                           |
| `agent.replicas`                 | Number of agent pods                                                                                                                                             | `3`                               | `false`                           |
| `agent.resources.requests.cpu`   | CPU request for agent pod                                                                                                                                        | `"1000m"`                         | `false`                           |
| `agent.resources.requests.memory`| Memory request for agent pod                                                                                                                                     | `"1Gi"`                           | `false`                           |
| `agent.resources.limits.cpu`     | CPU limit for agent pod                                                                                                                                          | `"5000m"`                         | `false`                           |
| `agent.resources.limits.memory`  | Memory limit for agent pod                                                                                                                                       | `"3Gi"`                           | `false`                           |
| `datadog.enabled`                | Enable the Datadog Helm subchart                                                                                                                                 | `true`                            | `false`                           |
| `datadog.sidecarLogs`            | Enable Datadog sidecar for log shipping (when datadog.enabled=false)                                                                                             | `true`                            | `false`                           |
| `datadog.datadog.apiKey`         | Datadog API key                                                                                                                                                  | `""`                              | `false`                           |
| `datadog.providers.gke.autopilot`| Whether to enable GKE autopilot mode                                                                                                                             | `false`                           | `false`                           |

## Custom CA bundle

If the agent's outbound TLS is intercepted by an enterprise proxy, or it must reach services signed by a private CA, mount a custom CA bundle via chart values and the agent (image version **2.9.10+**) will trust it for all outbound connections (Kafka, remote settings, integrations).

**IMPORTANT**: the bundle must be a **combined** PEM file — the standard public CAs **plus** your enterprise CA concatenated. The agent points its entire trust store at this file (it does not append to the system store), so a file containing only the enterprise CA breaks trust for public endpoints.

1. Build the combined bundle (on any Linux host with system CA certs):
    ```shell
    cat /etc/ssl/certs/ca-certificates.crt my-enterprise-ca.pem > ca-bundle.pem
    ```
2. Create a Secret **or** ConfigMap from it in the agent's namespace:
    ```shell
    kubectl create secret generic entitle-custom-ca --from-file=ca-bundle.pem -n ${NAMESPACE}
    # or:
    kubectl create configmap entitle-custom-ca --from-file=ca-bundle.pem -n ${NAMESPACE}
    ```
3. Point the chart at it (set exactly one of the two):
    ```shell
    --set customCa.secretName=entitle-custom-ca
    # or:
    --set customCa.configMapName=entitle-custom-ca
    ```
    If your Secret/ConfigMap uses a key other than `ca-bundle.pem`, also set `customCa.key`.

The chart mounts the bundle read-only at `/etc/entitle/custom-ca/<key>` and sets the `ENTITLE_CUSTOM_CA_CERT_PATH` env var automatically, so the configuration survives `helm upgrade` (no manual Deployment edits needed).
