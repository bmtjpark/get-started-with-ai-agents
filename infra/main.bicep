targetScope = 'subscription'

// =============================================================
// 메인 Bicep 템플릿 파일
// -------------------------------------------------------------
// 이 파일은 Azure 리소스 그룹을 생성하고, 하위 모듈들을 호출하여
// 전체 인프라(AI, 앱, 스토리지 등)를 프로비저닝합니다.
// =============================================================

@minLength(1)
@maxLength(64)
@description('Name of the the environment which is used to generate a short unique hash used in all resources.')
// 모든 리소스에 사용될 짧은 고유 해시를 생성하는 데 사용되는 환경 이름입니다.
param environmentName string

@description('Location for all resources')
// 모든 리소스가 배포될 리전 위치입니다.
// 모델에 따라 에이전트 생성은 특정 리전에서만 지원될 수 있습니다.
// 아래의 allowed 목록과 usageName 조합은 AZD가 에이전트 생성을 허용된 리전에서만 
// gpt-5-mini 모델 쿼터를 확인하도록 하기 위함입니다.
// 다른 모델을 사용하는 경우, 해당 모델에 맞게 SKU와 capacity를 업데이트하세요.
// https://learn.microsoft.com/azure/ai-services/agents/concepts/model-region-support
@allowed([
  'eastus'
  'eastus2'
  'swedencentral'
  'westus'
  'westus3'
])
@metadata({
  azd: {
    type: 'location'
    // 인공지능 모델(gpt-5-mini)에 대한 쿼터 유효성 검사 설정
    usageName: [
      'OpenAI.GlobalStandard.gpt-5-mini,80'
    ]
  }
})
param location string

// =============================================================
// 리소스 및 프로젝트 설정 파라미터
// =============================================================
@description('Use this parameter to use an existing AI project resource ID')
// 기존 AI 프로젝트 리소스 ID를 사용하려면 이 파라미터를 설정하세요.
param azureExistingAIProjectResourceId string = ''
@description('The Azure resource group where new resources will be deployed')
// 새로운 리소스가 배포될 Azure 리소스 그룹 이름입니다.
param resourceGroupName string = ''
@description('The Microsoft Foundry Hub resource name. If ommited will be generated')
// Microsoft Foundry Hub 리소스 이름입니다. 생략 시 자동 생성됩니다.
param aiProjectName string = ''
@description('The application insights resource name. If ommited will be generated')
// Application Insights 리소스 이름입니다. 생략 시 자동 생성됩니다.
param applicationInsightsName string = ''
@description('The AI Services resource name. If ommited will be generated')
// AI Services 리소스 이름입니다. 생략 시 자동 생성됩니다.
param aiServicesName string = ''
@description('The Azure Search resource name. If ommited will be generated')
// Azure Search 리소스 이름입니다. 생략 시 자동 생성됩니다.
param searchServiceName string = ''

// ... (기타 리소스 이름 설정 파라미터들) ...
@description('The Azure Search connection name. If ommited will use a default value')
param searchConnectionName string = ''
@description('The search index name')
param aiSearchIndexName string = ''
@description('The Azure Storage Account resource name. If ommited will be generated')
param storageAccountName string = ''
@description('The log analytics workspace name. If ommited will be generated')
param logAnalyticsWorkspaceName string = ''

// =============================================================
// 보안 및 권한(Principal) 파라미터
// =============================================================
@description('Type of the user or app to assign application roles')
// 애플리케이션 역할을 할당할 사용자 또는 앱의 유형입니다. (기본값: User)
param principalTypeOverride string = 'User'
@description('The runner principal id')
// 배포를 실행하는 주체의 ID입니다.
param principalId string = ''
@description('Id of the user or app to assign application roles')
// 애플리케이션 역할을 할당할 사용자 또는 앱의 ID입니다.
param principalIdOverride string = principalId

// =============================================================
// AI 모델(Chat Completion) 설정 파라미터
// =============================================================
// Chat completion model
@description('Format of the chat model to deploy')
// 배포할 챗 모델의 형식 (Microsoft 또는 OpenAI)
@allowed(['Microsoft', 'OpenAI'])
param agentModelFormat string = 'OpenAI'
@description('Name of agent to deploy')
// 배포할 에이전트의 이름
param agentName string = 'agent-template-assistant'
@description('(Deprecated) ID of agent to deploy')
param aiAgentID string = ''
@description('ID of the existing agent')
// 기존 에이전트의 ID
param azureExistingAgentId string = ''
@description('Name of the chat model to deploy')
// 배포할 챗 모델의 이름 (예: gpt-5-mini)
param agentModelName string = 'gpt-5-mini'
@description('Name of the model deployment')
// 모델 배포의 이름
param agentDeploymentName string = 'gpt-5-mini'

@description('Version of the chat model to deploy')
// 배포할 챗 모델의 버전
// 버전 가용성은 다음 테이블을 참조하세요:
// https://learn.microsoft.com/azure/ai-services/openai/concepts/models#global-standard-model-availability
param agentModelVersion string = '2024-07-18'

@description('Sku of the chat deployment')
// 챗 배포의 SKU (예: GlobalStandard)
param agentDeploymentSku string = 'GlobalStandard'

@description('Capacity of the chat deployment')
// 챗 배포의 용량 (TPM 등)
// 증가시킬 수 있으나 모델/리전별 한도가 있으므로 초과 시 오류 발생 가능
// https://learn.microsoft.com/en-us/azure/ai-services/openai/quotas-limits
param agentDeploymentCapacity int = 30

// =============================================================
// 임베딩 모델(Embedding Model) 설정 파라미터
// =============================================================
// Embedding model
@description('Format of the embedding model to deploy')
@allowed(['Microsoft', 'OpenAI'])
param embedModelFormat string = 'OpenAI'

@description('Name of the embedding model to deploy')
// 배포할 임베딩 모델의 이름
param embedModelName string = 'text-embedding-3-small'
@description('Name of the embedding model deployment')
// 임베딩 모델 배포의 이름
param embeddingDeploymentName string = 'text-embedding-3-small'
@description('Embedding model dimensionality')
// 임베딩 모델의 차원 수
param embeddingDeploymentDimensions string = '100'

@description('Version of the embedding model to deploy')
// 배포할 임베딩 모델의 버전
param embedModelVersion string = '1'

@description('Sku of the embeddings model deployment')
// 임베딩 모델 배포의 SKU
param embedDeploymentSku string = 'Standard'

@description('Capacity of the embedding deployment')
// 임베딩 배포의 용량
param embedDeploymentCapacity int = 30

// =============================================================
// 기능 사용 여부 (Feature Flags)
// =============================================================
param useApplicationInsights bool = true
@description('Do we want to use the Azure AI Search')
// Azure AI Search 서비스를 사용할지 여부
param useSearchService bool = false

@description('Do we want to use the Azure Monitor tracing')
// Azure Monitor 추적을 사용할지 여부
param enableAzureMonitorTracing bool = false

@description('Do we want to use the Azure Monitor tracing for GenAI content recording')
// GenAI 콘텐츠 기록을 위해 Azure Monitor 추적을 사용할지 여부
param otelInstrumentationGenAICaptureMessageContent bool = false

param templateValidationMode bool = false

@description('Random seed to be used during generation of new resources suffixes.')
param seed string = newGuid()

param searchServiceEndpoint string = ''
param searchConnectionId string = ''

@description('The name of the blob container for document storage')
param blobContainerName string = 'documents'

// =============================================================
// 변수 및 리소스 준비
// =============================================================
var abbrs = loadJsonContent('./abbreviations.json')

// 리소스 이름에 사용할 고유한 토큰 생성
var resourceToken = templateValidationMode? toLower(uniqueString(subscription().id, environmentName, location, seed)) :  toLower(uniqueString(subscription().id, environmentName, location))

var tags = { 'azd-env-name': environmentName }

var tempAgentID = !empty(aiAgentID) ? aiAgentID : ''
var agentID = !empty(azureExistingAgentId) ? azureExistingAgentId : tempAgentID

// AI 챗 모델 설정 구성
var aiChatModel = [
  {
    name: agentDeploymentName
    model: {
      format: agentModelFormat
      name: agentModelName
      version: agentModelVersion
    }
    sku: {
      name: agentDeploymentSku
      capacity: agentDeploymentCapacity
    }
  }
]
// AI 임베딩 모델 설정 구성
var aiEmbeddingModel = [ 
  {
    name: embeddingDeploymentName
    model: {
      format: embedModelFormat
      name: embedModelName
      version: embedModelVersion
    }
    sku: {
      name: embedDeploymentSku
      capacity: embedDeploymentCapacity
    }
  }
]

// 배포할 AI 모델 목록 병합 (검색 서비스 사용 여부에 따라 임베딩 포함)
var aiDeployments = concat(
  aiChatModel,
  useSearchService ? aiEmbeddingModel : [])


// Organize resources in a resource group
// 리소스 그룹 생성 또는 참조
resource rg 'Microsoft.Resources/resourceGroups@2021-04-01' = {
  name: !empty(resourceGroupName) ? resourceGroupName : '${abbrs.resourcesResourceGroups}${environmentName}'
  location: location
  tags: tags
}


var logAnalyticsWorkspaceResolvedName = !useApplicationInsights
  ? ''
  : !empty(logAnalyticsWorkspaceName)
      ? logAnalyticsWorkspaceName
      : '${abbrs.operationalInsightsWorkspaces}${resourceToken}'

var resolvedSearchServiceName = !useSearchService
  ? ''
  : !empty(searchServiceName) ? searchServiceName : '${abbrs.searchSearchServices}${resourceToken}'
  

// =============================================================
// 모듈 배포 섹션
// =============================================================
// AI 환경(AI Foundry, AI Services 등)을 배포하는 모듈
module ai 'core/host/ai-environment.bicep' = if (empty(azureExistingAIProjectResourceId)) {
  name: 'ai'
  scope: rg
  params: {
    location: location
    tags: tags
    storageAccountName: !empty(storageAccountName)
      ? storageAccountName
      : '${abbrs.storageStorageAccounts}${resourceToken}'
    aiServicesName: !empty(aiServicesName) ? aiServicesName : 'aoai-${resourceToken}'
    aiProjectName: !empty(aiProjectName) ? aiProjectName : 'proj-${resourceToken}'
    aiServiceModelDeployments: aiDeployments
    logAnalyticsName: logAnalyticsWorkspaceResolvedName
    applicationInsightsName: !useApplicationInsights
      ? ''
      : !empty(applicationInsightsName) ? applicationInsightsName : '${abbrs.insightsComponents}${resourceToken}'
    searchServiceName: resolvedSearchServiceName
    appInsightConnectionName: 'appinsights-connection'
    aoaiConnectionName: 'aoai-connection'
  }
}

var searchServiceEndpointFromAIOutput = !useSearchService
  ? ''
  : empty(azureExistingAIProjectResourceId) ? ai!.outputs.searchServiceEndpoint : ''

var searchConnectionIdFromAIOutput = !useSearchService
  ? ''
  : empty(azureExistingAIProjectResourceId) ? ai!.outputs.searchConnectionId : ''

var searchServiceEndpoint_final = empty(searchServiceEndpoint) ? searchServiceEndpointFromAIOutput : searchServiceEndpoint

var searchConnectionId_final = empty(searchConnectionId) ? searchConnectionIdFromAIOutput : searchConnectionId

// If bringing an existing AI project, set up the log analytics workspace here
// 기존 AI 프로젝트를 가져오는 경우, 여기서 Log Analytics 작업 공간을 설정합니다.
module logAnalytics 'core/monitor/loganalytics.bicep' = if (!empty(azureExistingAIProjectResourceId)) {
  name: 'logAnalytics'
  scope: rg
  params: {
    location: location
    tags: tags
    name: logAnalyticsWorkspaceResolvedName
  }
}
var existingProjEndpoint = !empty(azureExistingAIProjectResourceId) ? format('https://{0}.services.ai.azure.com/api/projects/{1}',split(azureExistingAIProjectResourceId, '/')[8], split(azureExistingAIProjectResourceId, '/')[10]) : ''

var projectResourceId = !empty(azureExistingAIProjectResourceId)
  ? azureExistingAIProjectResourceId
  : ai!.outputs.projectResourceId

var projectEndpoint = !empty(azureExistingAIProjectResourceId)
  ? existingProjEndpoint
  : ai!.outputs.aiProjectEndpoint

var resolvedApplicationInsightsName = !useApplicationInsights || !empty(azureExistingAIProjectResourceId)
  ? ''
  : !empty(applicationInsightsName) ? applicationInsightsName : '${abbrs.insightsComponents}${resourceToken}'

module monitoringMetricsContribuitorRoleAzureAIDeveloperRG 'core/security/appinsights-access.bicep' = if (!empty(resolvedApplicationInsightsName)) {
  name: 'monitoringmetricscontributor-role-azureai-developer-rg'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    appInsightsName: resolvedApplicationInsightsName
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
  }
}

resource existingProjectRG 'Microsoft.Resources/resourceGroups@2021-04-01' existing = if (!empty(azureExistingAIProjectResourceId) && contains(azureExistingAIProjectResourceId, '/')) {
  name: split(azureExistingAIProjectResourceId, '/')[4]
}

module userRoleAzureAIDeveloperBackendExistingProjectRG 'core/security/role.bicep' = if (!empty(azureExistingAIProjectResourceId)) {
  name: 'backend-role-azureai-developer-existing-project-rg'
  scope: existingProjectRG
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: '64702f94-c441-49e6-a78b-ef80e0188fee' 
  }
}

//Container apps host and api
// Container apps host (including container registry)
// 컨테이너 앱 환경(Container Registry 포함) 배포 모듈
module containerApps 'core/host/container-apps.bicep' = {
  name: 'container-apps'
  scope: rg
  params: {
    name: 'app'
    location: location
    containerRegistryName: '${abbrs.containerRegistryRegistries}${resourceToken}'
    tags: tags
    containerAppsEnvironmentName: 'containerapps-env-${resourceToken}'
    logAnalyticsWorkspaceName: empty(azureExistingAIProjectResourceId)
      ? ai!.outputs.logAnalyticsWorkspaceName
      : logAnalytics!.outputs.name
  }
}

// API app
// 백엔드 API 애플리케이션 배포 모듈
module api 'api.bicep' = {
  name: 'api'
  scope: rg
  params: {
    name: 'ca-api-${resourceToken}'
    location: location
    tags: tags
    identityName: '${abbrs.managedIdentityUserAssignedIdentities}api-${resourceToken}'
    containerAppsEnvironmentName: containerApps.outputs.environmentName
    azureExistingAIProjectResourceId: projectResourceId
    containerRegistryName: containerApps.outputs.registryName
    agentDeploymentName: agentDeploymentName
    searchConnectionName: searchConnectionName
    aiSearchIndexName: aiSearchIndexName
    searchServiceEndpoint: searchServiceEndpoint_final
    embeddingDeploymentName: embeddingDeploymentName
    embeddingDeploymentDimensions: embeddingDeploymentDimensions
    agentName: agentName
    agentID: agentID
    enableAzureMonitorTracing: enableAzureMonitorTracing
    otelInstrumentationGenAICaptureMessageContent: otelInstrumentationGenAICaptureMessageContent
    projectEndpoint: projectEndpoint
    searchConnectionId: searchConnectionId_final
    storageAccountResourceId: ai!.outputs.storageAccountId
    blobContainerName: blobContainerName
    useAzureAISearch: useSearchService
  }
}


// =============================================================
// 역할 할당 (Role Assignments)
// -------------------------------------------------------------
// 사용자와 백엔드 서비스(Managed Identity)에 필요한 권한을 부여합니다.
// =============================================================

// Azure AI Developer 역할 부여 (사용자)
module userRoleAzureAIDeveloper 'core/security/role.bicep' = {
  name: 'user-role-azureai-developer'
  scope: rg
  params: {
    principalType: principalTypeOverride
    principalId: principalIdOverride
    roleDefinitionId: '64702f94-c441-49e6-a78b-ef80e0188fee'
  }
}

// Cognitive Services User 역할 부여 (사용자)
module userCognitiveServicesUser  'core/security/role.bicep' = if (empty(azureExistingAIProjectResourceId)) {
  name: 'user-role-cognitive-services-user'
  scope: rg
  params: {
    principalType: principalTypeOverride
    principalId: principalIdOverride
    roleDefinitionId: 'a97b65f3-24c7-4388-baec-2e87135dc908'
  }
}

// Azure AI User 역할 부여 (사용자)
module userAzureAIUser  'core/security/role.bicep' = if (empty(azureExistingAIProjectResourceId)) {
  name: 'user-role-azure-ai-user'
  scope: rg
  params: {
    principalType: principalTypeOverride
    principalId: principalIdOverride
    roleDefinitionId: '53ca6127-db72-4b80-b1b0-d745d6d5456d'
  }
}

// Azure AI User 역할 부여 (백엔드 서비스)
module backendAzureAIUser  'core/security/role.bicep' = if (empty(azureExistingAIProjectResourceId)) {
  name: 'backend-role-azure-ai-user'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: '53ca6127-db72-4b80-b1b0-d745d6d5456d'
  }
}

// Cognitive Services User 역할 부여 (백엔드 서비스)
module backendCognitiveServicesUser  'core/security/role.bicep' = if (empty(azureExistingAIProjectResourceId)) {
  name: 'backend-role-cognitive-services-user'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: 'a97b65f3-24c7-4388-baec-2e87135dc908'
  }
}

module backendCognitiveServicesUser2  'core/security/role.bicep' = if (!empty(azureExistingAIProjectResourceId)) {
  name: 'backend-role-cognitive-services-user2'
  scope: existingProjectRG
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: 'a97b65f3-24c7-4388-baec-2e87135dc908'
  }
}

// 검색 관련 역할 (Azure Index Data Contributor, Reader 등) 부여
module backendRoleSearchIndexDataContributorRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'backend-role-azure-index-data-contributor-rg'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
  }
}

module backendRoleSearchIndexDataReaderRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'backend-role-azure-index-data-reader-rg'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: '1407120a-92aa-4202-b7e9-c0e197c71c8f'
  }
}

module backendRoleSearchServiceContributorRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'backend-role-azure-search-service-contributor-rg'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
  }
}

// 스토리지 관련 역할 (Storage Account Contributor, Blob Data Contributor) 부여
module backendRoleStorageAccountContributorRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'backend-role-storage-account-contributor-rg'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: '17d1049b-9a84-46fb-8f53-869881c3d3ab'
  }
}

module backendRoleStorageBlobDataContributorRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'backend-role-storage-blob-data-contributor-rg'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
  }
}

module userRoleSearchIndexDataContributorRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'user-role-azure-index-data-contributor-rg'
  scope: rg
  params: {
    principalType: principalTypeOverride
    principalId: principalIdOverride
    roleDefinitionId: '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
  }
}

module userRoleSearchIndexDataReaderRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'user-role-azure-index-data-reader-rg'
  scope: rg
  params: {
    principalType: principalTypeOverride
    principalId: principalIdOverride
    roleDefinitionId: '1407120a-92aa-4202-b7e9-c0e197c71c8f'
  }
}

module userRoleSearchServiceContributorRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'user-role-azure-search-service-contributor-rg'
  scope: rg
  params: {
    principalType: principalTypeOverride
    principalId: principalIdOverride
    roleDefinitionId: '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
  }
}

module userRoleStorageAccountContributorRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'user-role-storage-account-contributor-rg'
  scope: rg
  params: {
    principalType: principalTypeOverride
    principalId: principalIdOverride
    roleDefinitionId: '17d1049b-9a84-46fb-8f53-869881c3d3ab'
  }
}

module userRoleStorageBlobDataContributorRG 'core/security/role.bicep' = if (useSearchService) {
  name: 'user-role-storage-blob-data-contributor-rg'
  scope: rg
  params: {
    principalType: principalTypeOverride
    principalId: principalIdOverride
    roleDefinitionId: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
  }
}

module backendRoleAzureAIDeveloperRG 'core/security/role.bicep' = {
  name: 'backend-role-azureai-developer-rg'
  scope: rg
  params: {
    principalType: 'ServicePrincipal'
    principalId: api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
    roleDefinitionId: '64702f94-c441-49e6-a78b-ef80e0188fee'
  }
}

output AZURE_RESOURCE_GROUP string = rg.name

// Outputs required for local development server
// 로컬 개발 서버에 필요한 출력값들
output AZURE_TENANT_ID string = tenant().tenantId
output AZURE_EXISTING_AIPROJECT_RESOURCE_ID string = projectResourceId
output AZURE_AI_AGENT_DEPLOYMENT_NAME string = agentDeploymentName
output AZURE_AI_SEARCH_CONNECTION_NAME string = searchConnectionName
output AZURE_AI_EMBED_DEPLOYMENT_NAME string = embeddingDeploymentName
output AZURE_AI_SEARCH_INDEX_NAME string = aiSearchIndexName
output AZURE_AI_SEARCH_ENDPOINT string = searchServiceEndpoint_final
output AZURE_AI_EMBED_DIMENSIONS string = embeddingDeploymentDimensions
output AZURE_AI_AGENT_NAME string = agentName
output AZURE_EXISTING_AGENT_ID string = agentID
output AZURE_EXISTING_AIPROJECT_ENDPOINT string = projectEndpoint
output ENABLE_AZURE_MONITOR_TRACING bool = enableAzureMonitorTracing
output OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT bool = otelInstrumentationGenAICaptureMessageContent
output STORAGE_ACCOUNT_RESOURCE_ID string = ai!.outputs.storageAccountId
output AZURE_BLOB_CONTAINER_NAME string = blobContainerName

// Outputs required by azd for ACA
// Azure Container Apps (ACA) 배포를 위해 azd가 필요로 하는 출력값들
output AZURE_CONTAINER_ENVIRONMENT_NAME string = containerApps.outputs.environmentName
output SERVICE_API_IDENTITY_PRINCIPAL_ID string = api.outputs.SERVICE_API_IDENTITY_PRINCIPAL_ID
output SERVICE_API_NAME string = api.outputs.SERVICE_API_NAME
output SERVICE_API_URI string = api.outputs.SERVICE_API_URI
output SERVICE_API_ENDPOINTS array = ['${api.outputs.SERVICE_API_URI}']
output SEARCH_CONNECTION_ID string = searchConnectionId_final
output AZURE_CONTAINER_REGISTRY_ENDPOINT string = containerApps.outputs.registryLoginServer
