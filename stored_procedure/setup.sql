-- =============================================================================
-- setup.sql
-- One-shot deploy of the agent-to-agent (stored procedure) demo.
-- Run top to bottom, or source the numbered files individually.
--
-- NOTE: The working bridge procedure (03) uses _snowflake.send_snow_api_request,
-- which needs NO PAT / secret / external access integration. Step 2 below
-- (external access plumbing) is therefore OPTIONAL — include it only if you
-- want to run the PAT + requests variant. On accounts with a restrictive IP
-- network policy, the PAT variant is blocked (HTTP 401 / 390422); the
-- send_snow_api_request path works regardless.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- 1) Inner agent (required)
!source 01_inner_agent.sql

-- 2) External access plumbing (OPTIONAL — only for the PAT/requests variant)
-- !source 02_external_access.sql

-- 3) Bridge stored procedure (required)
!source 03_call_agent_proc.sql

-- 4) Outer orchestrator agent (required)
!source 04_outer_agent.sql

-- 5) Test
!source 05_test.sql

-- NOTE: `!source` works in SnowSQL. In Snowsight worksheets or Cortex Code,
-- run the numbered files in order instead.
