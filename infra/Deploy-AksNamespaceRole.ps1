[CmdletBinding(SupportsShouldProcess = $true)]
param(
  [Parameter(Mandatory = $true)]
  [string]$SubscriptionId,

  [Parameter(Mandatory = $true)]
  [string]$Location,

  [Parameter(Mandatory = $true)]
  [string]$TemplateFile,

  [Parameter(Mandatory = $true)]
  [string]$ParametersFile
)

$ErrorActionPreference = 'Stop'

function Ensure-Tool {
  param([Parameter(Mandatory)][string]$Name)
  if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
    throw "Required tool '$Name' is not installed or not on PATH."
  }
}

function Read-ParamValue {
  param(
    [Parameter(Mandatory)][hashtable]$ParamsJson,
    [Parameter(Mandatory)][string]$ParamName
  )
  if ($ParamsJson.parameters.ContainsKey($ParamName) -and $ParamsJson.parameters[$ParamName].ContainsKey('value')) {
    return $ParamsJson.parameters[$ParamName].value
  }
  throw "Parameter '$ParamName' was not found in $ParametersFile (expected at $.parameters.$ParamName.value)."
}

Write-Host "Validating prerequisites..." -ForegroundColor Cyan
Ensure-Tool pwsh
if (-not (Get-Module -ListAvailable -Name Az.Resources)) {
  throw "Az.Resources PowerShell module not found. Install it (Install-Module Az.Resources -Scope CurrentUser) and re-run."
}
Ensure-Tool az

# --- Load parameters we need for the assignment step ---
try {
  $paramsContent = Get-Content -LiteralPath $ParametersFile -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
} catch {
  throw "Failed to read/parse parameters file: $ParametersFile. $_"
}

$principalId     = Read-ParamValue -ParamsJson $paramsContent -ParamName 'principalId'
$aksClusterId    = Read-ParamValue -ParamsJson $paramsContent -ParamName 'aksClusterId'
$targetNamespace = Read-ParamValue -ParamsJson $paramsContent -ParamName 'targetNamespace'
$namespaceScope  = "$aksClusterId/namespaces/$targetNamespace"

# --- Login with the VM's system-assigned managed identity (Az PowerShell) ---
Write-Host "Logging into Az PowerShell with managed identity..." -ForegroundColor Cyan
Connect-AzAccount -Identity | Out-Null
Set-AzContext -SubscriptionId $SubscriptionId | Out-Null

# --- Validate the Bicep deployment (subscription scope) ---
Write-Host "Validating subscription deployment..." -ForegroundColor Cyan
Test-AzSubscriptionDeployment -Location $Location -TemplateFile $TemplateFile -TemplateParameterFile $ParametersFile | Out-Null
Write-Host "Validation OK." -ForegroundColor Green

# --- Deploy role definition (subscription scope) ---
$deploymentName = "aksNamespaceRole-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
Write-Host "Starting subscription deployment: $deploymentName" -ForegroundColor Cyan

$deployParams = @{
  Name                  = $deploymentName
  Location              = $Location
  TemplateFile          = $TemplateFile
  TemplateParameterFile = $ParametersFile
  Verbose               = $true
}

$customRoleId = $null

if ($WhatIfPreference) {
  Write-Host "Running ARM deployment in WhatIf mode..." -ForegroundColor Yellow
  New-AzSubscriptionDeployment @deployParams -WhatIf
  # No real outputs in WhatIf mode
  $customRoleId = '<ROLE_DEFINITION_ID_FROM_DEPLOYMENT_OUTPUTS>'
  Write-Host "NOTE: Outputs aren't produced in WhatIf. The role assignment step will be previewed only." -ForegroundColor Yellow
} else {
  $deployment = New-AzSubscriptionDeployment @deployParams
  Write-Host "`nDeployment complete." -ForegroundColor Green

  if (-not $deployment.Outputs.ContainsKey('customRoleId')) {
    throw "Template did not return 'customRoleId' in outputs. Ensure your Bicep outputs 'customRoleId' and 'assignedScope'."
  }
  $customRoleId = $deployment.Outputs.customRoleId.value

  # Optional: surface outputs for logs
  if ($deployment.Outputs) {
    Write-Host "Template outputs:" -ForegroundColor Cyan
    $deployment.Outputs.GetEnumerator() | ForEach-Object {
      "{0} = {1}" -f $_.Key, ($_.Value.Value) | Write-Host
    }
  }
}

# --- Azure CLI for the namespace-scoped role assignment ---
Write-Host "`nLogging into Azure CLI with managed identity..." -ForegroundColor Cyan
az login --identity --allow-no-subscriptions 1>$null
az account set --subscription "$SubscriptionId"

Write-Host "Checking for existing assignment at scope: $namespaceScope" -ForegroundColor Cyan
# Idempotency check: existing assignment for this assignee, roleDefinitionId, and scope
$existingCount = az role assignment list `
  --assignee-object-id "$principalId" `
  --scope "$namespaceScope" `
  --query "[?roleDefinitionId=='$customRoleId'] | length(@)" `
  -o tsv

if ([string]::IsNullOrWhiteSpace($existingCount)) { $existingCount = "0" }

if ([int]$existingCount -ge 1) {
  Write-Host "Role assignment already exists (count=$existingCount). Nothing to do." -ForegroundColor Green
  return
}

Write-Host "Creating role assignment:" -ForegroundColor Cyan
Write-Host "  Assignee (objectId): $principalId" -ForegroundColor DarkCyan
Write-Host "  RoleDefinitionId   : $customRoleId" -ForegroundColor DarkCyan
Write-Host "  Scope              : $namespaceScope" -ForegroundColor DarkCyan

if ($WhatIfPreference) {
  Write-Host "WhatIf: would run -> az role assignment create --assignee-object-id '$principalId' --role '$customRoleId' --scope '$namespaceScope'" -ForegroundColor Yellow
  return
}

# Create the assignment
az role assignment create `
  --assignee-object-id "$principalId" `
  --role "$customRoleId" `
  --scope "$namespaceScope" `
  -o jsonc

Write-Host "`nRole assignment created successfully." -ForegroundColor Green