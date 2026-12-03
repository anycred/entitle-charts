// Entitle agent on Azure Container Apps - the ACA counterpart of the entitle-agent Helm chart.
//
// Deploys into the target resource group:
//   managed identity -> Key Vault (RBAC) + "Key Vault Secrets Officer" for the identity
//   -> Log Analytics + Container Apps environment (or an existing environment)
//   -> container app: the agent, plus the Datadog logs sidecar (same image and settings as the chart)
//
// Everything Entitle-specific is derived from the agent token, like the chart's hook Job
// (charts/entitle-agent/templates/hook-extract-job.yaml): gateway host, image, clientSecret.
// Only routing v2 tokens are supported.
//
// Install / upgrade (same command; it is declarative, like helm upgrade --install):
//   az deployment group create -g <rg> --template-file main.bicep \
//     --parameters agentToken=@token.txt keyVaultName=<globally unique name>

targetScope = 'resourceGroup'

@description('Entitle agent token (routing v2). Org Settings > Tokens in Entitle.')
@secure()
param agentToken string

@description('Key Vault for integration secrets. Globally unique, 3-24 characters.')
@minLength(3)
@maxLength(24)
param keyVaultName string

@description('Create the Key Vault. Set false to use an existing RBAC Key Vault in this resource group.')
param createKeyVault bool = true

@description('Give the identity "Key Vault Secrets Officer" on the vault. Set false if that role is already assigned (Azure rejects a duplicate).')
param assignKeyVaultRole bool = true

@description('Azure region.')
param location string = resourceGroup().location

@description('Container app name.')
param appName string = 'entitle-agent'

@description('User-assigned managed identity name (the agent\'s Azure login).')
param identityName string = 'entitle-agent-id'

@description('Existing Container Apps environment resource ID. Empty = create a new one (subscriptions may allow only one per region).')
param existingEnvironmentId string = ''

@description('Name of the environment to create when existingEnvironmentId is empty.')
param environmentName string = 'entitle-agent-env'

@description('Agent image tag.')
param imageTag string = 'latest'

@description('Ship agent logs to Entitle\'s Datadog through the gateway (Datadog logs sidecar).')
param enableDatadog bool = true

// ---------------------------------------------------------------------------
// Values from the token (base64 JSON: routing, platform, clientSecret, extra)
// ---------------------------------------------------------------------------
var token = json(base64ToString(agentToken))
var platform = token.platform
var clientSecret = token.clientSecret
var gateway = 'agent.${platform}.entitle.io'
var imageName = platform == 'qa' ? 'entitle-agent-qa' : 'entitle-agent'
var agentImage = '${gateway}/anycred/${imageName}:${imageTag}'
var datadogImage = '${gateway}/monitoring-agent/agent:latest'

var keyVaultSecretsOfficerRoleId = 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7'
var logsPath = '/var/log/entitle-agent'

// ---------------------------------------------------------------------------
// Identity and Key Vault
// ---------------------------------------------------------------------------
resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: identityName
  location: location
}

resource newKeyVault 'Microsoft.KeyVault/vaults@2023-07-01' = if (createKeyVault) {
  name: keyVaultName
  location: location
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
  }
}

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: keyVaultName
}

resource keyVaultRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (assignKeyVaultRole) {
  name: guid(keyVault.id, identity.id, keyVaultSecretsOfficerRoleId)
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', keyVaultSecretsOfficerRoleId)
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
  }
  dependsOn: [newKeyVault]
}

// ---------------------------------------------------------------------------
// Container Apps environment (new, with Log Analytics) or an existing one
// ---------------------------------------------------------------------------
resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = if (empty(existingEnvironmentId)) {
  name: '${environmentName}-logs'
  location: location
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
  }
}

resource environment 'Microsoft.App/managedEnvironments@2024-03-01' = if (empty(existingEnvironmentId)) {
  name: environmentName
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        // Same condition as this environment, so the workspace always exists here.
        customerId: logs!.properties.customerId
        sharedKey: logs!.listKeys().primarySharedKey
      }
    }
  }
}

var environmentId = empty(existingEnvironmentId) ? environment.id : existingEnvironmentId

// ---------------------------------------------------------------------------
// Container app: agent (+ Datadog logs sidecar)
// ---------------------------------------------------------------------------
var agentEnv = concat([
  { name: 'ENTITLE_JSON_CONFIGURATION', secretRef: 'entitle-config' }
  { name: 'ENTITLE_KMS_TYPE', value: 'azure_secret_manager' }
  { name: 'AZURE_KEY_VAULT_NAME', value: keyVaultName }
  { name: 'AZURE_CLIENT_ID', value: identity.properties.clientId }
  { name: 'ENTITLE_ROUTING_VERSION', value: 'v2' }
  { name: 'ENTITLE_PLATFORM', value: platform }
  { name: 'ENTITLE_PROXY_URL', value: 'http://${gateway}:8080' }
  { name: 'ENTITLE_MAX_ROUTING_VERSION', value: 'v2' }
  { name: 'ENTITLE_JOB_MODE_ENABLED', value: 'false' }   // no Kubernetes Jobs
  { name: 'ENTITLE_VALIDATION_TYPES', value: '["KMS"]' } // skip the Kubernetes service-account validator
], enableDatadog ? [
  { name: 'ENTITLE_LOG_TO_FILE', value: 'true' }         // the file the sidecar tails
] : [])

// Every Datadog destination points at the gateway, and the proxy is a dead end, so the clientSecret
// (DD_API_KEY) can never reach datadoghq.com directly. Same list as hook-extract-job.yaml.
var datadogLogsIntakes = [
  'DATABASE_MONITORING_METRICS', 'DATABASE_MONITORING_SAMPLES', 'DATABASE_MONITORING_ACTIVITY'
  'NETWORK_DEVICES_METADATA', 'NETWORK_DEVICES_NETFLOW_FORWARDER', 'NETWORK_DEVICES_SNMP_TRAPS_FORWARDER'
  'NETWORK_PATH_FORWARDER', 'CONTAINER_LIFECYCLE', 'CONTAINER_IMAGE', 'SBOM', 'GENRESOURCES'
  'SYNTHETICS_FORWARDER', 'DATA_STREAMS_FORWARDER', 'NETWORK_DEVICES_CONFIG_MANAGEMENT_FORWARDER'
  'AGENT_TELEMETRY', 'CONFIG_FILES_DISCOVERY_FORWARDER', 'DATA_OBSERVABILITY_FORWARDER'
  'EVENT_MANAGEMENT_FORWARDER', 'KUBEACTIONS_FORWARDER', 'SDS_RESULT_FORWARDER', 'SOFTWARE_INVENTORY_FORWARDER'
]
var datadogEnv = concat([
  { name: 'DD_API_KEY', secretRef: 'dd-api-key' }
  { name: 'DD_HOSTNAME', value: appName }
  { name: 'DD_LOGS_ENABLED', value: 'true' }
  { name: 'DD_APM_ENABLED', value: 'false' }
  { name: 'DD_REMOTE_CONFIGURATION_ENABLED', value: 'false' }
  { name: 'DD_INVENTORIES_DIAGNOSTICS_ENABLED', value: 'false' }
  { name: 'DD_LOG_LEVEL', value: 'info' }
  { name: 'KUBERNETES', value: '' }
  { name: 'KUBERNETES_SERVICE_PORT', value: '' }
  { name: 'DD_DD_URL', value: 'https://${gateway}' }
  { name: 'DD_PROCESS_CONFIG_PROCESS_DD_URL', value: 'https://${gateway}' }
  { name: 'DD_REMOTE_CONFIGURATION_RC_DD_URL', value: 'https://${gateway}' }
  { name: 'DD_LOGS_CONFIG_LOGS_DD_URL', value: '${gateway}:443' }
  { name: 'DD_LOGS_CONFIG_USE_HTTP', value: 'true' }
  { name: 'DD_PROXY_HTTP', value: 'http://127.0.0.1:9' }
  { name: 'DD_PROXY_HTTPS', value: 'http://127.0.0.1:9' }
  { name: 'DD_PROXY_NO_PROXY', value: gateway }
  { name: 'DD_NO_PROXY_NONEXACT_MATCH', value: 'true' }
], map(datadogLogsIntakes, intake => { name: 'DD_${intake}_LOGS_DD_URL', value: '${gateway}:443' }))

var datadogLogsConf = join([
  'init_config:'
  'instances:'
  'logs:'
  '  - type: file'
  '    path: ${logsPath}/entitle-agent.log'
  '    service: entitle-agent-onprem'
  '    source: entitle-agent'
  '    sourcecategory: sourcecode'
], '\n')

var agentContainer = {
  name: 'entitle-agent'
  image: agentImage
  env: agentEnv
  resources: enableDatadog ? { cpu: json('1.75'), memory: '3.5Gi' } : { cpu: json('2.0'), memory: '4Gi' }
  volumeMounts: enableDatadog ? [{ volumeName: 'agent-logs', mountPath: logsPath }] : []
}

var datadogContainer = {
  name: 'datadog-agent'
  image: datadogImage
  env: datadogEnv
  resources: { cpu: json('0.25'), memory: '0.5Gi' }
  volumeMounts: [
    { volumeName: 'agent-logs', mountPath: logsPath }
    { volumeName: 'dd-conf', mountPath: '/conf.d/python.d' }
  ]
}

resource app 'Microsoft.App/containerApps@2024-03-01' = {
  name: appName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${identity.id}': {} }
  }
  properties: {
    managedEnvironmentId: environmentId
    configuration: {
      activeRevisionsMode: 'Single'
      secrets: concat([
        { name: 'entitle-config', value: '{"BASE64_CONFIGURATION":"${agentToken}"}' }
        { name: 'registry-password', value: clientSecret }
      ], enableDatadog ? [
        { name: 'dd-api-key', value: clientSecret }
        { name: 'dd-logs-conf', value: datadogLogsConf }
      ] : [])
      registries: [
        { server: gateway, username: 'proxy-auth', passwordSecretRef: 'registry-password' }
      ]
    }
    template: {
      containers: enableDatadog ? [agentContainer, datadogContainer] : [agentContainer]
      volumes: enableDatadog ? [
        { name: 'agent-logs', storageType: 'EmptyDir' }
        { name: 'dd-conf', storageType: 'Secret', secrets: [{ secretRef: 'dd-logs-conf', path: 'conf.yaml' }] }
      ] : []
      scale: { minReplicas: 1, maxReplicas: 1 }
    }
  }
  // The agent's Key Vault validator runs at startup; give it the role first.
  dependsOn: [keyVaultRole]
}

output appName string = app.name
output agentImage string = agentImage
output keyVaultName string = keyVaultName
output identityClientId string = identity.properties.clientId
