@description('AKS cluster resource ID.')
param aksClusterId string
// resourceId('Microsoft.ContainerService/managedClusters', 'myAks')

@description('Azure AD object ID of the assignee (user, group, or service principal).')
param principalId string

@description('Principal type: User, Group, ServicePrincipal, or ForeignGroup.')
@allowed([
  'User'
  'Group'
  'ServicePrincipal'
])
param principalType string = 'Group'

@description('Kubernetes namespace to target.')
param targetNamespace string

@description('Custom role internal name (stable identifier).')
param roleName string = 'AKS.Namespace.Contributor.NoSecrets'

@description('Custom role display name shown in Azure.')
param roleDisplayName string = 'AKS Namespace Contributor (no-secrets)'

@description('Custom role description.')
param roleDescription string = 'Manage most resources within a specific AKS namespace (no Secrets, cannot modify namespaces or resourcequotas).'

@description('Control-plane Azure RBAC actions (maps to actions).')
param kubernetesPermissions array = [
  // Default keeps it minimal; your parameters file can override
  'Microsoft.ContainerService/managedClusters/listClusterUserCredential/action'
  'Microsoft.Authorization/*/read'
  'Microsoft.Resources/subscriptions/read'
  'Microsoft.Resources/subscriptions/resourceGroups/read'
]

@description('Data-plane Azure RBAC for Kubernetes dataActions (maps to dataActions).')
param kubernetesDataActions array = [
  // Safe defaults; your parameters file can provide a tighter list
  'Microsoft.ContainerService/managedClusters/*'
]

/*
  Optional: keep sensitive/unsafe ops blocked by default.
  You can also expose this as a param if you want to control it per-environment.
*/
var defaultNotDataActions = [
  // prevent changing the namespace itself or quotas
  'Microsoft.ContainerService/managedClusters/namespaces/write'
  'Microsoft.ContainerService/managedClusters/namespaces/delete'
  'Microsoft.ContainerService/managedClusters/resourcequotas/write'
  'Microsoft.ContainerService/managedClusters/resourcequotas/delete'
  // block Secret access to avoid token/cred exposure
  'Microsoft.ContainerService/managedClusters/secrets/*'
]

var roleGuid = guid(aksClusterId, roleName)
var namespaceScope = '${aksClusterId}/namespaces/${targetNamespace}'

/*
  Create a custom Azure RBAC role for AKS data-plane operations.
  - assignableScopes stays at the AKS cluster resource
  - dataActions/actions are fed by parameters
  - notDataActions keeps Secrets & namespace/quota mutation out by default
*/
resource customRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: roleGuid
  properties: {
    roleName: roleDisplayName
    description: roleDescription
    type: 'CustomRole'
    assignableScopes: [
      aksClusterId
    ]
    permissions: [
      {
        actions: kubernetesPermissions
        notActions: []
        dataActions: kubernetesDataActions
        notDataActions: defaultNotDataActions
      }
    ]
  }
}

output customRoleId string = customRole.id
output assignedScope string = namespaceScope
