-- =====================================================================
-- teardown.sql  —  Remove all objects created by the MCP demo
-- =====================================================================
-- Drops the orchestrator first, then the MCP server, then the child
-- agent (reverse dependency order), plus the test helper procedures.
-- Does NOT touch the shared dataset or the MEMBER_CLAIMS_SV semantic
-- view, and does NOT affect the stored_procedure or langgraph demos.
-- =====================================================================

USE ROLE SYSADMIN;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- Outer agent (references the MCP server)
DROP AGENT IF EXISTS HEALTH_ANALYTICS.ANALYTICS.MCP_ORCHESTRATOR_AGENT;

-- Managed MCP server (wraps the child agent)
DROP MCP SERVER IF EXISTS HEALTH_ANALYTICS.ANALYTICS.CLAIMS_MCP;

-- Inner / child agents
DROP AGENT IF EXISTS HEALTH_ANALYTICS.ANALYTICS.MCP_CLAIMS_ANALYST_AGENT;
DROP AGENT IF EXISTS HEALTH_ANALYTICS.ANALYTICS.MCP_PHARMACY_ANALYST_AGENT;

-- Test helper procedures
DROP PROCEDURE IF EXISTS HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_INNER(STRING);
DROP PROCEDURE IF EXISTS HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_INNER_RX(STRING);
DROP PROCEDURE IF EXISTS HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_ORCHESTRATOR(STRING);
