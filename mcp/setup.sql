-- =====================================================================
-- setup.sql  —  One-shot deploy for the MCP orchestration demo
-- =====================================================================
-- Deploys the full MCP multi-agent demo in dependency order.
--
-- !source works in SnowSQL. In Snowsight or Cortex Code, run the
-- numbered files manually in order (01 -> 02 -> 03), then 04 to test.
-- =====================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- 1) Inner / child agent (the data specialist).
!source 01_inner_agent.sql

-- 2) Snowflake-managed MCP server that wraps the child agent as a tool.
!source 02_mcp_server.sql

-- 3) Outer / orchestrator agent that references the MCP server.
!source 03_orchestrator_agent.sql

-- 4) Test end to end.
!source 04_test.sql
