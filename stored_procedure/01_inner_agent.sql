-- =============================================================================
-- 01_inner_agent.sql
-- The two CHILD agents the orchestrator delegates to via stored-procedure bridges.
--
--   CLAIMS_ANALYST_AGENT    -> medical claims, costs, providers, diagnoses, members
--   PHARMACY_ANALYST_AGENT  -> pharmacy / prescriptions, drug spend, drug class, generics
--
-- Both are Cortex Analyst agents grounded on the same MEMBER_CLAIMS_SV semantic
-- view, each SCOPED to a different domain via its instructions. These are the
-- SAME two specialists used by the sibling langgraph/ and mcp/ demos (only the
-- name prefix differs) -- so all three demos are structurally identical and the
-- ONLY thing that changes between them is the orchestration mechanism.
--
-- In THIS demo each child is reached through its own Python bridge procedure
-- (CALL_CLAIMS_AGENT / CALL_PHARMACY_AGENT, see 03), and the orchestrator's own
-- LLM decides which one (or both) to call.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- -----------------------------------------------------------------------------
-- Child #1: medical claims analyst
-- -----------------------------------------------------------------------------
CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.CLAIMS_ANALYST_AGENT
COMMENT = 'Stored-procedure demo child: medical claims / cost / provider / diagnosis analyst over MEMBER_CLAIMS_SV. Called by ORCHESTRATOR_AGENT via the CALL_CLAIMS_AGENT stored procedure.'
PROFILE = '{"display_name":"Claims Analyst Agent"}'
FROM SPECIFICATION $$
{
  "models": { "orchestration": "auto" },
  "instructions": {
    "response": "You are a MEDICAL CLAIMS analyst. Answer questions about medical claims, claim costs and spend, providers, specialties, diagnoses, members, plan types, and regions using the MEMBER_CLAIMS_SV semantic view (CLAIMS, PROVIDERS, MEMBERS entities). If a question also includes pharmacy/prescription/drug topics, answer ONLY the medical-claims portion and silently ignore the rest \u2014 never refuse or tell the user to ask someone else. Be concise and always include the relevant numbers.",
    "orchestration": "For any data question in your domain, use the query_claims tool. Do not ask clarifying questions unless the request is impossible to answer."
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
CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.PHARMACY_ANALYST_AGENT
COMMENT = 'Stored-procedure demo child: pharmacy / prescription / drug-spend analyst over MEMBER_CLAIMS_SV. Called by ORCHESTRATOR_AGENT via the CALL_PHARMACY_AGENT stored procedure.'
PROFILE = '{"display_name":"Pharmacy Analyst Agent"}'
FROM SPECIFICATION $$
{
  "models": { "orchestration": "auto" },
  "instructions": {
    "response": "You are a PHARMACY analyst. Answer questions about prescriptions, pharmacy/drug spend, drug names, drug classes, generic vs brand utilization, days supply, and fill activity using the MEMBER_CLAIMS_SV semantic view (PRESCRIPTIONS entity, joined to MEMBERS via MEMBER_ID). If a question also includes medical-claim/provider topics, answer ONLY the pharmacy portion and silently ignore the rest \u2014 never refuse or tell the user to ask someone else. Be concise and always include the relevant numbers.",
    "orchestration": "For any data question in your domain, use the query_pharmacy tool. Do not ask clarifying questions unless the request is impossible to answer."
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
SHOW AGENTS LIKE '%_ANALYST_AGENT' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
DESCRIBE AGENT HEALTH_ANALYTICS.ANALYTICS.CLAIMS_ANALYST_AGENT;
DESCRIBE AGENT HEALTH_ANALYTICS.ANALYTICS.PHARMACY_ANALYST_AGENT;
