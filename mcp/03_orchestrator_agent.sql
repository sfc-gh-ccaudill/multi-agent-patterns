-- =====================================================================
-- 03_orchestrator_agent.sql  —  Outer / orchestrator agent
-- =====================================================================
-- The orchestrator has NO direct data access and NO stored procedure.
-- It references the Snowflake-managed MCP server (CLAIMS_MCP) in its
-- `mcp_servers` block. At run time the agent calls tools/list on the
-- MCP server, discovers the `ask_claims_analyst` and `ask_pharmacy_analyst`
-- tools (CORTEX_AGENT_RUN), and invokes the relevant one(s) via tools/call
-- to delegate the question to the child agent(s) — all over the Model
-- Context Protocol. The orchestrator's own LLM picks which tool(s) to call.
--
-- Note: the spec is YAML (CREATE AGENT FROM SPECIFICATION accepts YAML or
-- JSON). The mcp_servers block follows the documented structure:
--   mcp_servers:
--     - server_spec:
--         name: "DB.SCHEMA.MCP_SERVER"
-- =====================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.MCP_ORCHESTRATOR_AGENT
COMMENT = 'MCP demo outer agent: routes healthcare questions to MCP_CLAIMS_ANALYST_AGENT and/or MCP_PHARMACY_ANALYST_AGENT through the CLAIMS_MCP managed MCP server (two CORTEX_AGENT_RUN tools). No stored procedure in the call path; the orchestrator LLM does the routing.'
PROFILE = '{"display_name":"MCP Orchestrator Agent"}'
FROM SPECIFICATION $$
models:
  orchestration: auto
instructions:
  response: "You are an orchestrator with no direct data access. The CLAIMS_MCP MCP server exposes two specialist tools: ask_claims_analyst (medical claims, costs, providers, specialties, diagnoses, members, plan types, regions) and ask_pharmacy_analyst (prescriptions, pharmacy/drug spend, drug names and classes, generic vs brand, days supply). For each question, call the specialist tool(s) whose domain it covers -- call BOTH when the question spans both domains -- then combine their answers into one clear response, preserving all specific numbers. Attribute figures to the claims analyst or pharmacy analyst as appropriate."
  orchestration: "Always delegate data questions to the MCP tools exposed by the CLAIMS_MCP server. Use ask_claims_analyst for medical-claims topics and ask_pharmacy_analyst for pharmacy topics; call BOTH (fan-out) when the question spans both. Pass the user's full question as the 'message' argument to each tool you call. Do not attempt to answer data questions yourself."
  sample_questions:
    - question: "What were the total medical claim costs by provider? List the top 3."
    - question: "Which drug classes had the highest pharmacy spend? Top 3."
    - question: "Compare total medical claim costs to total pharmacy spend, and name the top provider by cost."
mcp_servers:
  - server_spec:
      name: "HEALTH_ANALYTICS.ANALYTICS.CLAIMS_MCP"
$$;

GRANT USAGE ON AGENT HEALTH_ANALYTICS.ANALYTICS.MCP_ORCHESTRATOR_AGENT TO ROLE SYSADMIN;

DESCRIBE AGENT HEALTH_ANALYTICS.ANALYTICS.MCP_ORCHESTRATOR_AGENT;
