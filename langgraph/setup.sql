-- =============================================================================
-- setup.sql
-- One-shot deploy for the LangGraph multi-agent orchestration demo.
-- Sets context and sources the numbered files in order. Idempotent
-- (every object uses CREATE OR REPLACE).
--
-- `!source` works in SnowSQL. In Snowsight or Cortex Code, run the numbered
-- files manually in order (01 -> 02 -> 03 -> 05), then 04 to test. Or with the
-- Snowflake CLI, run each numbered file individually: snow sql -f 01_child_agents.sql
--
-- Prerequisites:
--   * HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV semantic view (build it first
--     with ../data/setup_data.sql).
--   * Role with CREATE AGENT + CREATE PROCEDURE on HEALTH_ANALYTICS.ANALYTICS
--     (this demo uses SYSADMIN) and USAGE on Cortex.
--   * No PAT / secret / external access integration needed: the proc reaches the
--     child agents' REST endpoints via _snowflake.send_snow_api_request().
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- 1) Child agents (the graph nodes).
!source 01_child_agents.sql

-- 2) The LangGraph stored procedure.
!source 02_langgraph_proc.sql

-- 3) Outer orchestrator agent bound to the proc.
!source 03_orchestrator_agent.sql

-- 4) Routing observability table + node-events view (the proc also creates the
--    table on first run; this defines the view and the demo queries).
!source 05_observability.sql

-- Quick verification
SHOW AGENTS LIKE 'LG_%' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
SHOW PROCEDURES LIKE 'RUN_LANGGRAPH_WORKFLOW' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
SHOW TABLES LIKE 'LG_WORKFLOW_RUNS' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
