# Copyright (c) Microsoft. All rights reserved.
# Licensed under the MIT license.
# See LICENSE file in the project root for full license information.
# =============================================================
# Gunicorn 서버 설정 및 AI 리소스 초기화 스크립트
# -------------------------------------------------------------
# - 웹 서버(Gunicorn) 시작 시 Azure 리소스 연결 및 AI 에이전트 초기화 수행
# - 파일 인덱싱 및 Vector Store 업로드 관리
# - Azure AI Search 또는 File Search 도구 설정
# =============================================================
from typing import Dict, List, Optional

import asyncio
import multiprocessing
import os
import tempfile

from azure.ai.projects.aio import AIProjectClient
from azure.ai.projects.models import ConnectionType, ApiKeyCredentials, AgentVersionObject
from azure.identity.aio import DefaultAzureCredential
from azure.core.credentials_async import AsyncTokenCredential
from azure.ai.projects.models import PromptAgentDefinition
from azure.ai.projects.models import FileSearchTool, AzureAISearchAgentTool, Tool, AgentVersionObject, AzureAISearchToolResource, AISearchIndexResource
from azure.storage.blob.aio import BlobServiceClient

from azure.ai.projects.models import (
    PromptAgentDefinition,
    EvaluationRule,
    ContinuousEvaluationRuleAction,
    EvaluationRuleFilter,
    EvaluationRuleEventType,
    EvaluationRuleActionType
)


from openai import AsyncOpenAI
from dotenv import load_dotenv
from logging_config import configure_logging
from util import get_env_file_path

# Load environment variables from azd environment folder for local development
env_file = get_env_file_path()
load_dotenv(env_file)

logger = configure_logging(os.getenv("APP_LOG_FILE", ""))
if env_file:
    logger.info(f"Loaded environment variables from {env_file}")
else:
    logger.info("Loaded environment variables from default location")


def list_files_in_files_directory() -> List[str]:    
    # 'files' 디렉토리의 절대 경로를 가져옵니다.
    files_directory = os.path.abspath(os.path.join(os.path.dirname(__file__), 'files'))
    
    # 디렉토리 내의 모든 파일을 리스트로 반환합니다.
    files = [f for f in os.listdir(files_directory) if os.path.isfile(os.path.join(files_directory, f))]
    
    return files

FILES_NAMES = list_files_in_files_directory()


async def execute_step(
    step_name: str,
    step_func,
    resources: Dict,
    steps_order: List[str]
) -> None:
    """
    단계별 실행 함수. 이전 단계가 실패하면 현재 단계를 건너뜁니다.
    
    :param step_name: 실행할 단계 이름
    :param step_func: 실행할 비동기 함수
    :param resources: 리소스 상태 추적용 딕셔너리
    :param steps_order: 단계 실행 순서 리스트
    """
    from api.search_index_manager import ResourceStatus
    
    # 이전 단계가 존재하는지 확인하고, 실패했다면 현재 단계를 실행하지 않음
    step_index = steps_order.index(step_name)
    if step_index > 0:
        prior_step = steps_order[step_index - 1]
        prior_status = resources.get(prior_step)
        if prior_status == ResourceStatus.FAILED:
            logger.error(f"Skipping step '{step_name}' because prior step '{prior_step}' failed.")
            resources[step_name] = ResourceStatus.FAILED
            return
    
    # 단계 실행
    try:
        status = await step_func()
        resources[step_name] = status
    except Exception as e:
        logger.error(f"Step '{step_name}' raised exception: {e}")
        resources[step_name] = ResourceStatus.FAILED


def _print_summary(resources: Dict, steps_order: List[str]) -> None:
    """
    모든 단계의 실행 결과와 상태를 요약하여 로그에 출력합니다.
    """
    logger.info("=" * 80)
    logger.info("Azure AI Search Setup Summary")
    logger.info("=" * 80)
    
    for i, step_name in enumerate(steps_order, 1):
        status = resources.get(step_name)
        if status:
            status_symbol = "✓" if status.value == "created" else "ℹ" if status.value == "existing" else "✗"
            logger.info(f"{i}. {step_name}: {status_symbol} {status.value}")
        else:
            logger.info(f"{i}. {step_name}: ✗ failed")
    
    logger.info("=" * 80)


async def create_ai_search_tool_maybe(
        ai_client: AIProjectClient, creds: AsyncTokenCredential) -> Optional[Tool]:
    """
    필요한 모든 리소스(인덱스, 데이터소, 스킬셋, 인덱서)와 함께 AI Search 도구를 생성합니다.
    모든 단계가 성공해야 도구를 반환합니다.

    :param ai_client: 리소스 생성에 사용할 프로젝트 클라이언트
    :param creds: 인증 정보
    :return: 성공 시 AzureAISearchAgentTool, 실패 시 None
    """
    from api.search_index_manager import SearchIndexManager, ResourceStatus
    from api.blob_store_manager import BlobStoreManager
    from openai import AsyncAzureOpenAI
    
    endpoint = os.environ.get('AZURE_AI_SEARCH_ENDPOINT')
    embedding = os.getenv('AZURE_AI_EMBED_DEPLOYMENT_NAME')
    container_name = os.getenv('AZURE_BLOB_CONTAINER_NAME', 'documents')
    search_index_name = os.getenv('AZURE_AI_SEARCH_INDEX_NAME', 'index-sample')
    
    if not endpoint or not embedding:
        logger.warning("AI Search endpoint or embedding deployment not configured. Skipping AI Search setup.")
        return None
    
    try:
        aoai_connection = await ai_client.connections.get_default(
            connection_type=ConnectionType.AZURE_OPEN_AI, include_credentials=True)
    except ValueError as e:
        logger.error(f"Failed to get Azure OpenAI connection: {e}")
        return None
    
    # AAD 인증을 사용하는 임베딩 클라이언트 생성
    embedding_client = AsyncAzureOpenAI(
        api_version=os.getenv('AZURE_OPENAI_API_VERSION', '2024-02-15-preview'),
        azure_endpoint=aoai_connection.target,
        azure_ad_token_provider=creds.get_token
    )

    # SearchIndexManager 초기화
    search_mgr = SearchIndexManager(
        endpoint=endpoint,
        credential=creds,
        index_name=search_index_name,
        dimensions=int(os.getenv('AZURE_AI_EMBED_DIMENSIONS', '1536')),
        model=embedding,
        deployment_name=embedding,
        embedding_endpoint=aoai_connection.target,
        embed_api_key=None,
        embedding_client=embedding_client
    )
    
    # Blob 스토리지 연결 정보 가져오기
    try:
        storage_connection = await ai_client.connections.get_default(
            connection_type=ConnectionType.AZURE_STORAGE_ACCOUNT,
            include_credentials=True)
        storage_account_endpoint = storage_connection.target
    except ValueError as e:
        logger.error(f"Failed to get Blob Storage connection: {e}")
        return None
    
    # STORAGE_ACCOUNT_RESOURCE_ID 환경변수 확인
    storage_account_resource_id = os.getenv("STORAGE_ACCOUNT_RESOURCE_ID")
    if not storage_account_resource_id:
        logger.error("Missing required environment variable: STORAGE_ACCOUNT_RESOURCE_ID")
        return None
    
    connection_string = f"ResourceId={storage_account_resource_id};"
    
    # 리소스 이름 생성을 위해 인덱스 이름 정리
    sanitized_name = search_index_name.lower().replace("_", "-")
    datasource_name = f"{sanitized_name}-datasource"
    skillset_name = f"{sanitized_name}-skillset"
    
    # 실행 순서 정의
    steps_order = [
        "blob_container",
        "blob_upload",
        "search_index",
        "search_datasource",
        "search_skillset",
        "indexer_markdown",
        "indexer_documents",
    ]
    
    resources = {}
    
    # 단계 1: Blob 컨테이너 생성
    async def blob_container_step():
        blob_mgr = BlobStoreManager(
            account_url=storage_account_endpoint,
            credential=creds
        )
        return await blob_mgr.create_blob_container_maybe(container_name)
    
    await execute_step("blob_container", blob_container_step, resources, steps_order)
    
    # 단계 2: Blob 스토리지에 파일 업로드
    async def blob_upload_step():
        blob_mgr = BlobStoreManager(
            account_url=storage_account_endpoint,
            credential=creds
        )
        files_dir = os.path.join(os.path.dirname(__file__), 'files')
        return await blob_mgr.upload_to_blob_store_maybe(container_name, files_dir)
    
    await execute_step("blob_upload", blob_upload_step, resources, steps_order)
    
    # 단계 3: 검색 인덱스 생성
    async def search_index_step():
        return await search_mgr.create_index_maybe(
            vector_index_dimensions=int(os.getenv('AZURE_AI_EMBED_DIMENSIONS', '1536'))
        )
    
    await execute_step("search_index", search_index_step, resources, steps_order)
    
    # 단계 4: 데이터소 생성
    async def datasource_step():
        return await search_mgr.create_datasource_maybe(
            datasource_name=datasource_name,
            container_name=container_name,
            connection_string=connection_string
        )
    
    await execute_step("search_datasource", datasource_step, resources, steps_order)
    
    # 단계 5: 스킬셋 생성
    async def skillset_step():
        return await search_mgr.create_skillset_maybe(
            skillset_name=skillset_name,
            target_index_name=search_index_name
        )
    
    await execute_step("search_skillset", skillset_step, resources, steps_order)
    
    # 단계 6: Markdown 인덱서 생성
    async def markdown_indexer_step():
        return await search_mgr.create_indexer_maybe(
            indexer_name=f"{sanitized_name}-markdown-indexer",
            datasource_name=datasource_name,
            target_index_name=search_index_name,
            skillset_name=skillset_name,
            file_extensions=".md",
            parsing_mode="markdown"
        )
    
    await execute_step("indexer_markdown", markdown_indexer_step, resources, steps_order)
    
    # 단계 7: 문서(Documents) 인덱서 생성
    async def documents_indexer_step():
        return await search_mgr.create_indexer_maybe(
            indexer_name=f"{sanitized_name}-documents-indexer",
            datasource_name=datasource_name,
            target_index_name=search_index_name,
            skillset_name=skillset_name,
            file_extensions=".pdf,.docx,.pptx,.xlsx,.txt",
            parsing_mode="default"
        )
    
    await execute_step("indexer_documents", documents_indexer_step, resources, steps_order)
    
    # 모든 단계 성공 여부 확인
    all_succeeded = all(s != ResourceStatus.FAILED for s in resources.values())
    
    # 요약 출력
    _print_summary(resources, steps_order)
    
    # 모든 단계가 성공했을 때만 도구 반환
    if all_succeeded:
        logger.info("✓ All AI Search resources created/configured successfully!")
        conn_id = os.environ.get('SEARCH_CONNECTION_ID')
        if conn_id:
            return AzureAISearchAgentTool(
                azure_ai_search=AzureAISearchToolResource(indexes=[AISearchIndexResource(
                    project_connection_id=conn_id,
                    index_name=search_index_name,
                    query_type="simple"
                )])
            )
    else:
        logger.error("✗ Some AI Search resources failed to create/configure. Falling back to File Search.")
        return None


def _get_file_path(file_name: str) -> str:
    """
    파일의 절대 경로를 반환합니다.
    """
    return os.path.abspath(
        os.path.join(os.path.dirname(__file__),
                     'files',
                     file_name))


async def get_available_tool(
        project_client: AIProjectClient,
        openai_client: AsyncOpenAI,
        creds: AsyncTokenCredential) -> Optional[Tool]:
    """
    에이전트가 사용할 도구 세트를 결정하고 반환합니다.

    :param project_client: 리소스 생성에 사용할 프로젝트 클라이언트
    :param openai_client: OpenAI 클라이언트
    :param creds: 인증 정보
    :return: AI Search 도구 (성공 시), File Search 도구 (대체 시), 또는 None
    """
    use_ai_search = os.environ.get('USE_AZURE_AI_SEARCH_SERVICE', 'false').lower() == 'true'
    conn_id = os.environ.get('SEARCH_CONNECTION_ID')
    search_index_name = os.environ.get('AZURE_AI_SEARCH_INDEX_NAME')
    
    # AI Search가 필수 요구사항인 경우
    if use_ai_search:
        if not search_index_name or not conn_id:
            logger.warning(
                "USE_AZURE_AI_SEARCH_SERVICE is set to 'true' but required environment variables are missing. "
                "Please ensure SEARCH_CONNECTION_ID and AZURE_AI_SEARCH_INDEX_NAME are configured. "
                "Creating agent without search tool."
            )
            return None
        
        logger.info("AI Search is required. Attempting to create AI Search tool...")
        ai_search_tool = await create_ai_search_tool_maybe(project_client, creds)
        
        if ai_search_tool:
            return ai_search_tool
        else:
            logger.warning(
                "AI Search initialization failed. "
                "Please check the logs above for details on which step failed. "
                "Creating agent without search tool."
            )
            return None
    
    # AI Search를 사용하지 않는 경우, File Search 도구 사용
    logger.info("AI Search is not enabled. Using File Search tool.")
    
    # File Search를 위한 파일 업로드
    file_streams = [open(_get_file_path(file_name), "rb") for file_name in FILES_NAMES]

    try:
        vector_store = await openai_client.vector_stores.create()
        await openai_client.vector_stores.file_batches.upload_and_poll(
            vector_store_id=vector_store.id, files=file_streams
        )
        logger.info(f"Files uploaded to vector store (id: {vector_store.id})")
        logger.info("File Search tool ready")
        return FileSearchTool(vector_store_ids=[vector_store.id])
    except FileNotFoundError:
        logger.warning(f"Asset file not found.")
        logger.error("Failed to initialize File Search tool due to missing files.")
        return None
    except Exception as e:
        logger.error(f"Failed to initialize File Search tool: {e}")
        return None


async def create_agent(ai_project: AIProjectClient,
                       openai_client: AsyncOpenAI,
                       creds: AsyncTokenCredential) -> AgentVersionObject:
    logger.info("Creating new agent with resources")
    tool = await get_available_tool(ai_project, openai_client, creds)

    instructions = "You are a helpful assistant."
    tools: List[Tool] = []

    if tool:
        tools = [tool]
        if isinstance(tool, AzureAISearchAgentTool):
            instructions = (
                "Use AI Search always. "
                "You must always provide citations for answers using the tool and render them as: `\u3010message_idx:search_idx\u2020source\u3011`. "
                "Avoid to use base knowledge."
            )
        else:
            instructions = "Use File Search always with citations. Avoid to use base knowledge."
    else:
        logger.warning("No search tool available. Creating agent without search tool.")

    agent = await ai_project.agents.create_version(
        agent_name=os.environ["AZURE_AI_AGENT_NAME"],
        definition=PromptAgentDefinition(
            model=os.environ["AZURE_AI_AGENT_DEPLOYMENT_NAME"],
            instructions=instructions,
            tools=tools,
        ),
    )
    return agent


async def initialize_eval(project_client: AIProjectClient, openai_client: AsyncOpenAI, agent_obj: AgentVersionObject, credential: AsyncTokenCredential):
    eval_rule_id = f"eval-rule-for-{agent_obj.name}"
    try:
        eval_rules = project_client.evaluation_rules.list(
            action_type=EvaluationRuleActionType.CONTINUOUS_EVALUATION,
            agent_name=agent_obj.name)
        rules_list = [rule async for rule in eval_rules]

        if len(rules_list) >= 1:
            logger.info(f"Continuous Evaluation Rule for agent {agent_obj.name} already exists")
        else:
            # Create an evaluation with testing criteria
            data_source_config = {"type": "azure_ai_source", "scenario": "responses"}
            testing_criteria = [
                {   "type": "azure_ai_evaluator", 
                    "name": "violence",
                    "evaluator_name": "builtin.violence",
                    "initialization_parameters": {"deployment_name": os.environ["AZURE_AI_AGENT_DEPLOYMENT_NAME"]},
                }
            ]
            eval_object = await openai_client.evals.create(
                name=f"{agent_obj.name} Continuous Evaluation",
                data_source_config=data_source_config,  # type: ignore
                testing_criteria=testing_criteria,  # type: ignore
            )
            logger.info(f"Evaluation created (id: {eval_object.id}, name: {eval_object.name})")

            # Configure a rule that triggers the evaluation on agent responses
            continuous_eval_rule = await project_client.evaluation_rules.create_or_update(
                id=eval_rule_id,
                evaluation_rule=EvaluationRule(
                    display_name=f"{agent_obj.name} Continuous Eval Rule",
                    description="An eval rule that runs on agent response completions",
                    action=ContinuousEvaluationRuleAction(
                        eval_id=eval_object.id, # link to evaluation created above
                        max_hourly_runs=5), # set max eval run limit per hour
                    event_type=EvaluationRuleEventType.RESPONSE_COMPLETED,
                    filter=EvaluationRuleFilter(agent_name=agent_obj.name),
                    enabled=True,
                ),
            )
            logger.info(
                f"Continuous Evaluation Rule created (id: {continuous_eval_rule.id}, name: {continuous_eval_rule.display_name})"
            )
    except Exception as e:
        logger.error(f"Error creating Continuous Evaluation Rule: {e}", exc_info=True)

async def initialize_resources():
    proj_endpoint = os.environ.get("AZURE_EXISTING_AIPROJECT_ENDPOINT")
    try:
        async with (
            DefaultAzureCredential() as credential,
            AIProjectClient(endpoint=proj_endpoint, credential=credential) as project_client,
            project_client.get_openai_client() as openai_client,
        ):
            agent_obj: Optional[AgentVersionObject] = None

            agentID = os.environ.get("AZURE_EXISTING_AGENT_ID")

            if agentID:
                try:
                    agent_name = agentID.split(":")[0]
                    agent_version = agentID.split(":")[1]
                    agent_obj = await project_client.agents.get_version(agent_name, agent_version)
                    logger.info(f"Found agent by ID: {agent_obj.id}")
                except Exception as e:
                    logger.warning(
                        "Could not retrieve agent by AZURE_EXISTING_AGENT_ID = "
                        f"{agentID}, error: {e}")
            else:
                logger.info("No existing agent ID found.")

            # Check if an agent with the same name already exists
            if not agent_obj:
                try:
                    agent_name = os.environ["AZURE_AI_AGENT_NAME"]
                    logger.info(f"Retrieving agent by name: {agent_name}")
                    agents = await project_client.agents.get(agent_name)
                    agent_obj = agents.versions.latest
                    logger.info(f"Agent with agent id, {agent_obj.id} retrieved.")
                except Exception as e:
                    logger.info(f"Agent name, {agent_name} not found.")
                    
            # Create a new agent
            if not agent_obj:
                agent_obj = await create_agent(project_client, openai_client, credential)
                logger.info(f"Created agent, agent ID: {agent_obj.id}")

            os.environ["AZURE_EXISTING_AGENT_ID"] = agent_obj.id

            await initialize_eval(project_client, openai_client, agent_obj, credential)
    except Exception as e:
        logger.info("Error creating agent: {e}", exc_info=True)
        raise RuntimeError(f"Failed to create the agent: {e}")  


def on_starting(server):
    """This code runs once before the workers will start."""
    asyncio.get_event_loop().run_until_complete(initialize_resources())


max_requests = 1000
max_requests_jitter = 50
log_file = "-"
bind = "0.0.0.0:50505"

if not os.getenv("RUNNING_IN_PRODUCTION"):
    reload = True

# 워커 프로세스가 포크(fork)되기 전에 애플리케이션 코드를 미리 로드합니다.
# on_starting 훅을 실행하기 위해 필요합니다.
# 자세한 내용은 gunicorn 문서 참조: https://docs.gunicorn.org/en/stable/settings.html
preload_app = True
num_cpus = multiprocessing.cpu_count()
workers = (num_cpus * 2) + 1 # 권장 워커 수: (CPU 코어 수 * 2) + 1
worker_class = "uvicorn.workers.UvicornWorker" # ASGI 지원을 위한 Uvicorn 워커 사용

timeout = 120 # 요청 타임아웃 120초

if __name__ == "__main__":
    logger.info("Running initialize_resources directly...")
    asyncio.run(initialize_resources())
    logger.info("initialize_resources finished.")