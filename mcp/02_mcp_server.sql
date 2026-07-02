-- =====================================================================
-- 02_mcp_server.sql  —  Snowflake-managed MCP server (the bridge)
-- =====================================================================
-- This is the heart of the MCP demo. Instead of a Python stored
-- procedure bridging the orchestrator to the child agents, we create a
-- Snowflake-managed MCP SERVER that exposes BOTH child agents
-- (MCP_CLAIMS_ANALYST_AGENT, MCP_PHARMACY_ANALYST_AGENT) as MCP tools of
-- type CORTEX_AGENT_RUN.
--
-- The orchestrator agent (03_orchestrator_agent.sql) references this
-- MCP server in its `mcp_servers` block and calls the child agents
-- purely through the Model Context Protocol — no stored procedure in
-- the call path. Routing (which tool, or both) is done by the
-- orchestrator's own LLM.
--
-- Docs:
--   CREATE MCP SERVER  -> https://docs.snowflake.com/en/sql-reference/sql/create-mcp-server
--   Managed MCP server -> https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents-mcp
-- =====================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- The MCP server wraps BOTH child agents, each as its own CORTEX_AGENT_RUN tool.
-- A client (the orchestrator) discovers these tools via tools/list and invokes
-- them via tools/call, passing a natural-language `message`. The orchestrator's
-- own LLM decides which tool(s) to call (claims, pharmacy, or both).
CREATE OR REPLACE MCP SERVER HEALTH_ANALYTICS.ANALYTICS.CLAIMS_MCP
FROM SPECIFICATION $$
tools:
  - name: "ask_claims_analyst"
    type: "CORTEX_AGENT_RUN"
    identifier: "HEALTH_ANALYTICS.ANALYTICS.MCP_CLAIMS_ANALYST_AGENT"
    title: "Claims Analyst Agent"
    description: "Delegate a natural-language question about medical claims, claim costs, providers, specialties, diagnoses, members, plan types, or regions to the specialized Claims Analyst agent. Returns a text answer grounded in the MEMBER_CLAIMS_SV semantic view."
  - name: "ask_pharmacy_analyst"
    type: "CORTEX_AGENT_RUN"
    identifier: "HEALTH_ANALYTICS.ANALYTICS.MCP_PHARMACY_ANALYST_AGENT"
    title: "Pharmacy Analyst Agent"
    description: "Delegate a natural-language question about prescriptions, pharmacy/drug spend, drug names or classes, generic vs brand utilization, or days supply to the specialized Pharmacy Analyst agent. Returns a text answer grounded in the MEMBER_CLAIMS_SV semantic view."
$$;

-- Grants: the role that runs the orchestrator must be able to (a) use the
-- MCP server to discover/invoke tools, and (b) invoke BOTH wrapped agents.
-- USAGE on the MCP SERVER  -> connect + tools/list + tools/call
-- USAGE on the Cortex Agents -> invoke the CORTEX_AGENT_RUN tools
GRANT USAGE ON MCP SERVER HEALTH_ANALYTICS.ANALYTICS.CLAIMS_MCP TO ROLE SYSADMIN;
GRANT USAGE ON AGENT HEALTH_ANALYTICS.ANALYTICS.MCP_CLAIMS_ANALYST_AGENT TO ROLE SYSADMIN;
GRANT USAGE ON AGENT HEALTH_ANALYTICS.ANALYTICS.MCP_PHARMACY_ANALYST_AGENT TO ROLE SYSADMIN;

-- Verify
SHOW MCP SERVERS IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
DESCRIBE MCP SERVER HEALTH_ANALYTICS.ANALYTICS.CLAIMS_MCP;
