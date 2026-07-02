-- =============================================================================
-- shared_observability.sql
-- ONE consistent observability layer across ALL multi-agent demos
-- (langgraph / stored_procedure / mcp), built on Snowflake-managed tables that
-- already capture every Cortex Agent run -- NO instrumentation, NO TRACE_LEVEL
-- changes, NO logging wrappers required.
--
-- SOURCES (both auto-populated by the platform):
--   SNOWFLAKE.LOCAL.AI_OBSERVABILITY_EVENTS          (PRIMARY)
--       Span-level traces per agent run, near real-time (seconds-minutes).
--       Per run it records the planning step's tool_selection (the routing
--       decision), a ToolCall-<tool> span (tool name + results), SqlExecution,
--       and the full request input / response.
--   SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AGENT_USAGE_HISTORY (COST/TOKENS)
--       One row per agent execution with tokens + credits. Higher latency
--       (account_usage, up to a few hours). Used for the cost rollup view.
--
-- WHY NOT the standard event table (snowflake.telemetry.events)?
--   That path needs TRACE_LEVEL enabled and only traces procedures/UDFs --
--   it would miss the MCP demo entirely (no code in its call path). The AI
--   Observability table captures the AGENT itself, so it works for all three
--   patterns uniformly, including interactive Snowsight chats.
--
-- CONSISTENCY MODEL:
--   A single object to query, AGENT_ORCH_RUNS, with a DEMO discriminator column
--   ('langgraph' | 'stored_procedure' | 'mcp') derived from the agent name, plus
--   a ROLE column ('orchestrator' | 'child'). AGENT_ORCH_STEPS gives the
--   per-span drill-down (planning / tool call / SQL) for any run.
--
-- NOTE: implemented as VIEWS because the sources are append-only managed tables;
-- a view is always current. To snapshot into a physical table, schedule a task
-- that does CREATE TABLE ... AS SELECT * FROM AGENT_ORCH_RUNS (see README).
--
-- DEPENDENCY: relies on Cortex AI Observability being active on the account
-- (it auto-captured all three demos here). Availability can be region/edition
-- dependent. Verify with the smoke query at the bottom.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- -----------------------------------------------------------------------------
-- Helper: classify any agent name into a demo + role. Keep this in sync if you
-- rename agents. (LG_* = langgraph, MCP_* = mcp, the SP demo's agents =
-- stored_procedure.)
-- -----------------------------------------------------------------------------
-- Demo mapping:
--   LG_ORCHESTRATOR_AGENT / LG_CLAIMS_ANALYST_AGENT / LG_PHARMACY_ANALYST_AGENT   -> langgraph
--   MCP_ORCHESTRATOR_AGENT / MCP_CLAIMS_ANALYST_AGENT / MCP_PHARMACY_ANALYST_AGENT -> mcp
--   ORCHESTRATOR_AGENT / CLAIMS_ANALYST_AGENT / PHARMACY_ANALYST_AGENT             -> stored_procedure

-- =============================================================================
-- AGENT_ORCH_RUNS : one row per agent run, across all demos.
-- =============================================================================
CREATE OR REPLACE VIEW HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS AS
WITH spans AS (
    SELECT
        TRACE:trace_id::string                                                       AS TRACE_ID,
        TIMESTAMP                                                                    AS TS,
        RECORD:name::string                                                          AS SPAN_NAME,
        RECORD_ATTRIBUTES                                                            AS RA
    FROM SNOWFLAKE.LOCAL.AI_OBSERVABILITY_EVENTS
    WHERE RECORD_TYPE = 'SPAN'
      AND RECORD_ATTRIBUTES:"snow.ai.observability.object.type"::string = 'Cortex Agent'
      AND TRACE:trace_id IS NOT NULL
),
agg AS (
    SELECT
        TRACE_ID,
        MAX(RA:"snow.ai.observability.object.name"::string)    AS AGENT_NAME,
        MAX(RA:"snow.ai.observability.database.name"::string)  AS AGENT_DB,
        MAX(RA:"snow.ai.observability.schema.name"::string)    AS AGENT_SCHEMA,
        -- Question + answer come from the AgentV2RequestResponseInfo span
        MAX(CASE WHEN SPAN_NAME = 'AgentV2RequestResponseInfo'
                 THEN RA:"ai.observability.record_root.input"::string END)           AS QUESTION,
        MAX(CASE WHEN SPAN_NAME = 'AgentV2RequestResponseInfo'
                 THEN RA:"snow.ai.observability.agent.response"::string END)         AS ANSWER,
        MAX(CASE WHEN SPAN_NAME = 'AgentV2RequestResponseInfo'
                 THEN RA:"snow.ai.observability.agent.duration"::number END)         AS DURATION_MS,
        MAX(CASE WHEN SPAN_NAME = 'AgentV2RequestResponseInfo'
                 THEN RA:"snow.ai.observability.agent.request_id"::string END)       AS REQUEST_ID,
        -- Routing decision: the tool(s) the planner selected
        MAX(CASE WHEN SPAN_NAME LIKE 'ReasoningAgentStepPlanning%'
                 THEN RA:"snow.ai.observability.agent.planning.tool_selection.name"::string END) AS TOOL_SELECTED,
        -- The tool actually invoked. Span naming differs by mechanism:
        --   custom tool / proc  -> 'ToolCall-<tool>'        (langgraph, stored_procedure)
        --   managed MCP server  -> 'ServerMCPTool_<server>' (mcp)
        MAX(CASE
              WHEN SPAN_NAME LIKE 'ToolCall-%'                  THEN SUBSTR(SPAN_NAME, 10)
              WHEN SPAN_NAME LIKE 'ServerMCPTool\\_%' ESCAPE '\\' THEN 'mcp:' || SUBSTR(SPAN_NAME, 15)
            END)                                                                     AS TOOL_INVOKED,
        MAX(CASE WHEN SPAN_NAME LIKE 'ToolCall-%'
                 THEN RA:"snow.ai.observability.agent.tool.custom_tool.results"::string END)     AS TOOL_RESULTS,
        COUNT(CASE WHEN SPAN_NAME = 'SqlExecution' THEN 1 END)                       AS SQL_EXECUTIONS,
        MIN(TS) AS STARTED_AT,
        MAX(TS) AS ENDED_AT
    FROM spans
    GROUP BY TRACE_ID
)
SELECT
    CASE
        WHEN AGENT_NAME LIKE 'LG\\_%'  ESCAPE '\\' THEN 'langgraph'
        WHEN AGENT_NAME LIKE 'MCP\\_%' ESCAPE '\\' THEN 'mcp'
        WHEN AGENT_NAME IN ('ORCHESTRATOR_AGENT','CLAIMS_ANALYST_AGENT','PHARMACY_ANALYST_AGENT','CALL_CLAIMS_AGENT','CALL_PHARMACY_AGENT') THEN 'stored_procedure'
        ELSE 'other'
    END                                                          AS DEMO,
    CASE WHEN AGENT_NAME ILIKE '%ORCHESTRATOR%' THEN 'orchestrator' ELSE 'child' END AS ROLE,
    AGENT_NAME,
    QUESTION,
    TOOL_SELECTED,            -- routing decision (orchestrator runs)
    TOOL_INVOKED,             -- tool the orchestrator called
    ANSWER,
    SQL_EXECUTIONS,
    DURATION_MS,
    STARTED_AT,
    ENDED_AT,
    REQUEST_ID,
    TRACE_ID,
    TOOL_RESULTS              -- raw tool output (langgraph: JSON w/ route + node_events)
FROM agg;

-- =============================================================================
-- AGENT_ORCH_STEPS : per-span drill-down for any run (planning / tool / SQL).
-- =============================================================================
CREATE OR REPLACE VIEW HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_STEPS AS
SELECT
    TRACE:trace_id::string                                       AS TRACE_ID,
    RECORD_ATTRIBUTES:"snow.ai.observability.object.name"::string AS AGENT_NAME,
    CASE
        WHEN RECORD_ATTRIBUTES:"snow.ai.observability.object.name"::string LIKE 'LG\\_%'  ESCAPE '\\' THEN 'langgraph'
        WHEN RECORD_ATTRIBUTES:"snow.ai.observability.object.name"::string LIKE 'MCP\\_%' ESCAPE '\\' THEN 'mcp'
        WHEN RECORD_ATTRIBUTES:"snow.ai.observability.object.name"::string IN ('ORCHESTRATOR_AGENT','CLAIMS_ANALYST_AGENT','PHARMACY_ANALYST_AGENT') THEN 'stored_procedure'
        ELSE 'other'
    END                                                          AS DEMO,
    TIMESTAMP                                                    AS TS,
    RECORD_TYPE,
    RECORD:name::string                                          AS SPAN_NAME,
    -- convenience extracts (null for spans that don't carry them)
    RECORD_ATTRIBUTES:"snow.ai.observability.agent.planning.tool_selection.name"::string AS PLANNING_TOOL_SELECTED,
    RECORD_ATTRIBUTES:"snow.ai.observability.agent.tool.custom_tool.name"::string         AS TOOLCALL_NAME,
    RECORD_ATTRIBUTES:"snow.ai.observability.agent.tool.sql_execution.query"::string      AS SQL_QUERY,
    RECORD_ATTRIBUTES                                            AS RECORD_ATTRIBUTES
FROM SNOWFLAKE.LOCAL.AI_OBSERVABILITY_EVENTS
WHERE RECORD_ATTRIBUTES:"snow.ai.observability.object.type"::string = 'Cortex Agent';

-- =============================================================================
-- AGENT_ORCH_COST : token / credit rollup per run (from ACCOUNT_USAGE).
-- Higher latency than the trace views; use for cost, not live demos.
-- =============================================================================
CREATE OR REPLACE VIEW HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_COST AS
SELECT
    CASE
        WHEN AGENT_NAME LIKE 'LG\\_%'  ESCAPE '\\' THEN 'langgraph'
        WHEN AGENT_NAME LIKE 'MCP\\_%' ESCAPE '\\' THEN 'mcp'
        WHEN AGENT_NAME IN ('ORCHESTRATOR_AGENT','CLAIMS_ANALYST_AGENT','PHARMACY_ANALYST_AGENT') THEN 'stored_procedure'
        ELSE 'other'
    END                                                          AS DEMO,
    CASE WHEN AGENT_NAME ILIKE '%ORCHESTRATOR%' THEN 'orchestrator' ELSE 'child' END AS ROLE,
    AGENT_NAME, REQUEST_ID, PARENT_REQUEST_ID,
    START_TIME, END_TIME, TOKENS, TOKEN_CREDITS
FROM SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AGENT_USAGE_HISTORY
WHERE AGENT_SCHEMA_NAME = 'ANALYTICS';

-- =============================================================================
-- DEMO QUERIES
-- =============================================================================

-- 0) Smoke test: is AI Observability capturing our agents at all?
SELECT DEMO, ROLE, AGENT_NAME, COUNT(*) AS RUNS, MAX(ENDED_AT) AS LAST_RUN
FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS
WHERE DEMO <> 'other'
GROUP BY 1,2,3 ORDER BY DEMO, ROLE;

-- 1) Recent ORCHESTRATOR runs across all demos: which subagent/tool was invoked.
SELECT DEMO, AGENT_NAME, LEFT(QUESTION,50) AS QUESTION,
       TOOL_SELECTED, TOOL_INVOKED, SQL_EXECUTIONS, DURATION_MS, STARTED_AT
FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS
WHERE ROLE = 'orchestrator' AND DEMO <> 'other'
ORDER BY STARTED_AT DESC
LIMIT 25;

-- 2) Step-by-step trace of the most recent orchestrator run (any demo).
SELECT TS, SPAN_NAME, PLANNING_TOOL_SELECTED, TOOLCALL_NAME
FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_STEPS
WHERE TRACE_ID = (
    SELECT TRACE_ID FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS
    WHERE ROLE = 'orchestrator' AND DEMO <> 'other'
    ORDER BY STARTED_AT DESC LIMIT 1
)
ORDER BY TS;

-- 3) Tool-invocation counts per demo (how the orchestrators delegate).
SELECT DEMO, TOOL_INVOKED, COUNT(*) AS INVOCATIONS, ROUND(AVG(DURATION_MS)) AS AVG_MS
FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS
WHERE ROLE = 'orchestrator' AND TOOL_INVOKED IS NOT NULL
GROUP BY 1,2 ORDER BY DEMO, INVOCATIONS DESC;

-- 4) Child-agent executions per demo (the subagents that actually ran).
SELECT DEMO, AGENT_NAME, COUNT(*) AS RUNS, MAX(ENDED_AT) AS LAST_RUN
FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS
WHERE ROLE = 'child' AND DEMO <> 'other'
GROUP BY 1,2 ORDER BY DEMO, RUNS DESC;

-- 5) Cost rollup per demo (tokens + credits; account_usage latency applies).
SELECT DEMO, ROLE, COUNT(*) AS RUNS, SUM(TOKENS) AS TOKENS, ROUND(SUM(TOKEN_CREDITS),4) AS CREDITS
FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_COST
WHERE DEMO <> 'other'
GROUP BY 1,2 ORDER BY DEMO, ROLE;
