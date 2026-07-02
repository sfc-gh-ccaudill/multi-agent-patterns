-- =============================================================================
-- 01_child_agents.sql
-- The two CHILD agents that become NODES in the LangGraph workflow.
--
--   LG_CLAIMS_ANALYST_AGENT    -> medical claims, costs, providers, diagnoses, members
--   LG_PHARMACY_ANALYST_AGENT  -> pharmacy / prescriptions, drug spend, drug class, generics
--
-- Both are Cortex Analyst agents grounded on the same MEMBER_CLAIMS_SV semantic
-- view, but each is SCOPED to a different domain via its instructions. This gives
-- the LangGraph router a real routing decision: claims-style questions go to one
-- node, pharmacy-style questions to the other, and combined questions fan out to
-- both before a synthesis step.
--
-- These agents are intentionally prefixed "LG_" so this demo is self-contained
-- and does not collide with the sibling ../stored_procedure demo's agents.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- -----------------------------------------------------------------------------
-- Child node #1: medical claims analyst
-- -----------------------------------------------------------------------------
CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.LG_CLAIMS_ANALYST_AGENT
COMMENT = 'LangGraph demo child node: medical claims / cost / provider / diagnosis analyst over MEMBER_CLAIMS_SV.'
PROFILE = '{"display_name":"LangGraph Claims Node"}'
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
-- Child node #2: pharmacy analyst
-- -----------------------------------------------------------------------------
CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.LG_PHARMACY_ANALYST_AGENT
COMMENT = 'LangGraph demo child node: pharmacy / prescription / drug-spend analyst over MEMBER_CLAIMS_SV.'
PROFILE = '{"display_name":"LangGraph Pharmacy Node"}'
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
SHOW AGENTS LIKE 'LG_%' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
