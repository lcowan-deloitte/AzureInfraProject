@description('Target environment')
@allowed(['dev', 'staging', 'prod'])
param env string

param location string = resourceGroup().location

@description('SQL Server administrator login name')
param sqlAdminLogin string = 'feedbackadmin'

@secure()
@description('SQL Server administrator password — never commit this value')
param sqlAdminPassword string

// ── Naming ────────────────────────────────────────────────────────────────────
// suffix makes every globally-scoped name unique per resource group
var suffix = take(uniqueString(resourceGroup().id), 6)

var appPlanName   = 'fb-${env}-asp-${suffix}'
var appName       = 'fb-${env}-app-${suffix}'
var kvName        = 'fb-${env}-kv-${suffix}'
var sqlServerName = 'fb-${env}-sql-${suffix}'
var dbName        = 'feedback'
var aiName        = 'fb-${env}-ai-${suffix}'
var lawName       = 'fb-${env}-law-${suffix}'
var storageName   = 'fb${env}${suffix}'  // no hyphens allowed, max 24 chars

// ── SKU tiers per environment ─────────────────────────────────────────────────
var isProd = env == 'prod'

var appPlanSku = isProd
  ? { name: 'P1v3', tier: 'PremiumV3' }
  : { name: 'B1',   tier: 'Basic'     }

var sqlDbSku = isProd
  ? { name: 'S1',    tier: 'Standard', capacity: 20 }
  : { name: 'Basic', tier: 'Basic',    capacity: 5  }

var storageSkuName = isProd ? 'Standard_GRS' : 'Standard_LRS'

var tags = {
  environment: env
  project: 'feedback'
  managedBy: 'bicep'
}

// ── Log Analytics Workspace ───────────────────────────────────────────────────
resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: lawName
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: isProd ? 90 : 30
  }
}

// ── Application Insights (workspace-based) ────────────────────────────────────
resource ai 'Microsoft.Insights/components@2020-02-02' = {
  name: aiName
  location: location
  kind: 'web'
  tags: tags
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: law.id
  }
}

// ── Storage Account (for static assets / future use) ──────────────────────────
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageName
  location: location
  kind: 'StorageV2'
  tags: tags
  sku: { name: storageSkuName }
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
  }
}

// ── Key Vault (RBAC mode — no legacy access policies) ────────────────────────
resource kv 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: kvName
  location: location
  tags: tags
  properties: {
    sku: { family: 'A', name: 'standard' }
    tenantId: subscription().tenantId
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: isProd ? 90 : 7
  }
}

// ── App Service Plan (Linux) ──────────────────────────────────────────────────
resource appPlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: appPlanName
  location: location
  tags: tags
  kind: 'linux'
  sku: appPlanSku
  properties: {
    reserved: true  // required for Linux plans
  }
}

// ── App Service ───────────────────────────────────────────────────────────────
// System-assigned MI lets the app pull secrets from KV without any stored credentials.
// The KV references below are resolved at runtime by the App Service platform.
resource app 'Microsoft.Web/sites@2023-12-01' = {
  name: appName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: appPlan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'DOTNETCORE|10.0'
      alwaysOn: env != 'dev'
      appSettings: [
        {
          name: 'ApplicationInsights__ConnectionString'
          value: '@Microsoft.KeyVault(VaultName=${kv.name};SecretName=AppInsightsConnectionString)'
        }
        {
          name: 'ASPNETCORE_ENVIRONMENT'
          value: isProd ? 'Production' : 'Development'
        }
        {
          name: 'WEBSITE_RUN_FROM_PACKAGE'
          value: '1'
        }
      ]
      connectionStrings: [
        {
          name: 'DefaultConnection'
          connectionString: '@Microsoft.KeyVault(VaultName=${kv.name};SecretName=SqlConnectionString)'
          type: 'SQLAzure'
        }
      ]
    }
  }
}

// ── Key Vault Secrets User role → App Service MI ──────────────────────────────
// Grants read access to secret *values* — nothing else.
var kvSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e0'

resource kvRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: kv
  name: guid(kv.id, app.id, kvSecretsUserRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRoleId)
    principalId: app.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// ── Azure SQL Server ──────────────────────────────────────────────────────────
resource sqlServer 'Microsoft.Sql/servers@2023-05-01-preview' = {
  name: sqlServerName
  location: location
  tags: tags
  properties: {
    administratorLogin: sqlAdminLogin
    administratorLoginPassword: sqlAdminPassword
    version: '12.0'
    minimalTlsVersion: '1.2'
  }
}

// 0.0.0.0 → 0.0.0.0 is the special rule that allows Azure-internal traffic only
resource sqlFirewallAzure 'Microsoft.Sql/servers/firewallRules@2023-05-01-preview' = {
  parent: sqlServer
  name: 'AllowAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

resource db 'Microsoft.Sql/servers/databases@2023-05-01-preview' = {
  parent: sqlServer
  name: dbName
  location: location
  tags: tags
  sku: sqlDbSku
  properties: {
    collation: 'SQL_Latin1_General_CP1_CI_AS'
  }
}

// ── Key Vault Secrets ─────────────────────────────────────────────────────────
// These are the only two places where sensitive values ever appear — inside KV.
resource sqlSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: kv
  name: 'SqlConnectionString'
  properties: {
    value: 'Server=tcp:${sqlServer.properties.fullyQualifiedDomainName},1433;Initial Catalog=${dbName};Persist Security Info=False;User ID=${sqlAdminLogin};Password=${sqlAdminPassword};MultipleActiveResultSets=False;Encrypt=True;TrustServerCertificate=False;Connection Timeout=30;'
  }
}

resource aiSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: kv
  name: 'AppInsightsConnectionString'
  properties: {
    value: ai.properties.ConnectionString
  }
}

// ── Outputs ───────────────────────────────────────────────────────────────────
output appUrl string = 'https://${app.properties.defaultHostName}'
output appName string = app.name
output kvName string = kv.name
output sqlServerFqdn string = sqlServer.properties.fullyQualifiedDomainName
