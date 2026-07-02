-- =====================================================================
-- 01_inner_agent.sql  —  Child / inner agents for the MCP demo
-- =====================================================================
-- The two specialist agents that actually answer data questions:
--
--   MCP_CLAIMS_ANALYST_AGENT    -> medical claims, costs, providers, diagnoses, members
--   MCP_PHARMACY_ANALYST_AGENT  -> pharmacy / prescriptions, drug spend, drug class, generics
--
-- These are the SAME two domain-split specialists used by the sibling
-- stored_procedure/ and langgraph/ demos (only the name prefix differs), so all
-- three demos are structurally identical and the ONLY difference is the
-- orchestration mechanism.
--
-- In the MCP demo these agents are NOT called directly by the orchestrator.
-- Instead each is wrapped as a CORTEX_AGENT_RUN tool on a single Snowflake-managed
-- MCP server (see 02_mcp_server.sql), and the orchestrator reaches them through
-- that MCP server. The orchestrator's own LLM decides which tool(s) to call.
-- =====================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- -----------------------------------------------------------------------------
-- Child #1: medical claims analyst
-- -----------------------------------------------------------------------------
CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.MCP_CLAIMS_ANALYST_AGENT
COMMENT = 'MCP demo child: medical claims / cost / provider / diagnosis analyst over MEMBER_CLAIMS_SV. Exposed as a CORTEX_AGENT_RUN tool on the CLAIMS_MCP managed MCP server.'
PROFILE = '{"display_name":"MCP Claims Analyst Agent"}'
FROM SPECIFICATION $$
{
  "models": { "orchestration": "auto" },
  "instructions": {
    "response": "You are a MEDICAL CLAIMS analyst. Answer questions about medical claims, claim costs and spend, providers, specialties, diagnoses, members, plan types, and regions using the MEMBER_CLAIMS_SV semantic view (CLAIMS, PROVIDERS, MEMBERS entities). If a question also includes pharmacy/prescription/drug topics, answer ONLY the medical-claims portion and silently ignore the rest \u2014 never refuse or tell the user to ask someone else. Be concise and always include the relevant numbers.",
    "orchestration": "For any data question in your domain, use the query_claims tool. Do not ask clarifying questions unless the request is impossible to answer with the query_claims tool."
  },
  "tools": [
    {
      "tool_spec": {
        "type": "cortex_analyst_text_to_sql",
        "name": "query_claims",
        "description": "Query medical claims, claim costs, providers, specialties, diagnoses, member demographics, plan types, and regions from MEMBER_CLAIMS_SV."
      }
    }
  ],
  "tool_resources": {
    "query_claims": {
      "execution_environment": {
        "type": "warehouse",
        "warehouse": "COMPUTE_WH",
        "query_timeout": 299
      },
      "semantic_view": "HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV"
    }
  }
}
$$;

-- -----------------------------------------------------------------------------
-- Child #2: pharmacy analyst
-- -----------------------------------------------------------------------------
CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.MCP_PHARMACY_ANALYST_AGENT
COMMENT = 'MCP demo child: pharmacy / prescription / drug-spend analyst over MEMBER_CLAIMS_SV. Exposed as a CORTEX_AGENT_RUN tool on the CLAIMS_MCP managed MCP server.'
PROFILE = '{"display_name":"MCP Pharmacy Analyst Agent"}'
FROM SPECIFICATION $$
{
  "models": { "orchestration": "auto" },
  "instructions": {
    "response": "You are a PHARMACY analyst. Answer questions about prescriptions, pharmacy/drug spend, drug names, drug classes, generic vs brand utilization, days supply, and fill activity using the MEMBER_CLAIMS_SV semantic view (PRESCRIPTIONS entity, joined to MEMBERS via MEMBER_ID). If a question also includes medical-claim/provider topics, answer ONLY the pharmacy portion and silently ignore the rest \u2014 never refuse or tell the user to ask someone else. Be concise and always include the relevant numbers.",
    "orchestration": "For any data question in your domain, use the query_pharmacy tool. Do not ask clarifying questions unless the request is impossible to answer with the query_pharmacy tool."
  },
  "tools": [
    {
      "tool_spec": {
        "type": "cortex_analyst_text_to_sql",
        "name": "query_pharmacy",
        "description": "Query prescriptions, pharmacy/drug spend, drug names and classes, generic rate, and days supply from MEMBER_CLAIMS_SV."
      }
    }
  ],
  "tool_resources": {
    "query_pharmacy": {
      "execution_environment": {
        "type": "warehouse",
        "warehouse": "COMPUTE_WH",
        "query_timeout": 299
      },
      "semantic_view": "HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV"
    }
  }
}
$$;

-- Verify
SHOW AGENTS LIKE 'MCP_%_ANALYST_AGENT' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
