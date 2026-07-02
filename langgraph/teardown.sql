-- =============================================================================
-- teardown.sql
-- Drops everything this LangGraph demo created (in dependency order).
-- The MEMBER_CLAIMS_SV semantic view and CORE/RX data are NOT touched.
-- =============================================================================

USE ROLE SYSADMIN;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- Outer agent first (depends on the proc)
DROP AGENT IF EXISTS HEALTH_ANALYTICS.ANALYTICS.LG_ORCHESTRATOR_AGENT;

-- The LangGraph procedure (depends on the child agents)
DROP PROCEDURE IF EXISTS HEALTH_ANALYTICS.ANALYTICS.RUN_LANGGRAPH_WORKFLOW(STRING);

-- Child agent nodes
DROP AGENT IF EXISTS HEALTH_ANALYTICS.ANALYTICS.LG_CLAIMS_ANALYST_AGENT;
DROP AGENT IF EXISTS HEALTH_ANALYTICS.ANALYTICS.LG_PHARMACY_ANALYST_AGENT;

-- Routing observability objects
DROP VIEW IF EXISTS HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_NODE_EVENTS_V;
DROP TABLE IF EXISTS HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS;

-- Verify nothing remains
SHOW AGENTS LIKE 'LG_%' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
SHOW PROCEDURES LIKE 'RUN_LANGGRAPH_WORKFLOW' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
