-- =============================================================================
-- 05_observability.sql
-- Routing observability for the LangGraph workflow.
--
-- WHY IN-PROC LOGGING (not the event/telemetry tables):
--   RUN_LANGGRAPH_WORKFLOW computes the router decision, the set of subagents
--   invoked, and per-node timing AT THE SOURCE. Persisting that here gives
--   deterministic, immediate, correlated ground truth -- whereas Cortex agent
--   telemetry/event tables are async, require per-agent telemetry config, and
--   make it hard to attribute the nested send_snow_api_request child calls back
--   to a single orchestration run. Use this table to demo "which subagent fired";
--   use event-table telemetry for production-grade, agent-internal tracing.
--
-- The proc creates this table on first run (CREATE TABLE IF NOT EXISTS). The
-- DDL is repeated here so you can also create it up front / run these queries
-- standalone.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- One row per workflow run (proc writes this).
CREATE TABLE IF NOT EXISTS HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS (
  RUN_ID            STRING,
  RUN_TS            TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),
  QUESTION          STRING,
  ROUTE             ARRAY,          -- e.g. ["claims"] or ["claims","pharmacy"]
  ROUTER_METHOD     STRING,         -- "llm" or "keyword_fallback"
  CLAIMS_INVOKED    BOOLEAN,
  PHARMACY_INVOKED  BOOLEAN,
  NODE_EVENTS       VARIANT,        -- [{node, agent?, ms, status, ...}, ...]
  CLAIMS_ANSWER     STRING,
  PHARMACY_ANSWER   STRING,
  FINAL_ANSWER      STRING,
  TOTAL_MS          NUMBER
);

-- Per-node event view: one row per graph node that ran, in execution order.
CREATE OR REPLACE VIEW HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_NODE_EVENTS_V AS
SELECT
  r.RUN_ID,
  r.RUN_TS,
  r.QUESTION,
  e.INDEX                              AS NODE_SEQ,
  e.VALUE:node::STRING                 AS NODE,
  e.VALUE:agent::STRING                AS AGENT,        -- child agent for claims/pharmacy nodes
  e.VALUE:method::STRING               AS ROUTER_METHOD,-- router node only
  e.VALUE:mode::STRING                 AS SYNTH_MODE,   -- synthesize node only
  e.VALUE:status::STRING               AS STATUS,
  e.VALUE:ms::NUMBER                   AS NODE_MS
FROM HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS r,
     LATERAL FLATTEN(input => r.NODE_EVENTS) e;

-- =============================================================================
-- DEMO QUERIES
-- =============================================================================

-- 1) Recent runs: which subagents were invoked + the router decision + latency.
SELECT
  RUN_TS,
  QUESTION,
  ROUTE,
  ROUTER_METHOD,
  CLAIMS_INVOKED,
  PHARMACY_INVOKED,
  TOTAL_MS
FROM HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS
ORDER BY RUN_TS DESC
LIMIT 20;

-- 2) Node-by-node trace of the most recent run (shows exactly which child
--    agents fired, in order, with per-node timing).
SELECT NODE_SEQ, NODE, AGENT, ROUTER_METHOD, SYNTH_MODE, STATUS, NODE_MS
FROM HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_NODE_EVENTS_V
WHERE RUN_ID = (
  SELECT RUN_ID FROM HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS
  ORDER BY RUN_TS DESC LIMIT 1
)
ORDER BY NODE_SEQ;

-- 3) Subagent invocation counts (how often each child agent was used).
SELECT
  COUNT(*)                                         AS TOTAL_RUNS,
  SUM(IFF(CLAIMS_INVOKED, 1, 0))                   AS CLAIMS_RUNS,
  SUM(IFF(PHARMACY_INVOKED, 1, 0))                 AS PHARMACY_RUNS,
  SUM(IFF(CLAIMS_INVOKED AND PHARMACY_INVOKED, 1, 0)) AS BOTH_RUNS,
  ROUND(AVG(TOTAL_MS))                             AS AVG_TOTAL_MS
FROM HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS;

-- 4) Average latency per child agent node.
SELECT AGENT, COUNT(*) AS INVOCATIONS, ROUND(AVG(NODE_MS)) AS AVG_MS
FROM HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_NODE_EVENTS_V
WHERE AGENT IS NOT NULL
GROUP BY AGENT
ORDER BY INVOCATIONS DESC;
