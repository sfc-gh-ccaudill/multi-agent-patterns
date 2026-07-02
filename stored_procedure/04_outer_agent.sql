-- =============================================================================
-- 04_outer_agent.sql
-- Outer agent: ORCHESTRATOR_AGENT
-- Exposes TWO custom "generic" tools, each bound to a bridge procedure:
--   ask_claims_analyst   -> CALL_CLAIMS_AGENT   -> CLAIMS_ANALYST_AGENT
--   ask_pharmacy_analyst -> CALL_PHARMACY_AGENT -> PHARMACY_ANALYST_AGENT
--
-- The orchestrator's OWN LLM decides which specialist(s) to call: claims-only,
-- pharmacy-only, or BOTH (fan-out) for a cross-domain question. This is the
-- key contrast with the other two demos:
--   stored_procedure (this) : routing happens in the ORCHESTRATOR LLM, children
--                             reached via stored-procedure bridges.
--   langgraph               : routing happens in a Python StateGraph router.
--   mcp                     : routing happens in the ORCHESTRATOR LLM, children
--                             reached via a managed MCP server's tools.
-- Same two child agents, same data, same questions -- only the path differs.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.ORCHESTRATOR_AGENT
COMMENT = 'Outer agent: routes healthcare questions to a claims specialist and/or a pharmacy specialist via the CALL_CLAIMS_AGENT / CALL_PHARMACY_AGENT stored procedures (agent-to-agent pattern). The orchestrator LLM does the routing.'
PROFILE = '{"display_name":"Orchestrator Agent"}'
FROM SPECIFICATION $$
{
  "models": { "orchestration": "auto" },
  "instructions": {
    "response": "You are an orchestrator with no direct data access. You have two specialist tools: ask_claims_analyst (medical claims, costs, providers, specialties, diagnoses, members, plan types, regions) and ask_pharmacy_analyst (prescriptions, pharmacy/drug spend, drug names and classes, generic vs brand, days supply). For each user question, call the specialist(s) whose domain it covers -- call BOTH when the question spans both domains -- then combine their answers into one clear response, preserving all specific numbers. Attribute figures to the claims analyst or pharmacy analyst as appropriate.",
    "orchestration": "Route every data question to the right specialist tool(s). Use ask_claims_analyst for medical-claims topics and ask_pharmacy_analyst for pharmacy topics; call BOTH (fan-out) when the question spans both. Pass the user's full question through verbatim as the 'question' argument to each tool you call. Do not attempt to answer data questions yourself.",
    "sample_questions": [
      { "question": "What were the total medical claim costs by provider? List the top 3." },
      { "question": "Which drug classes had the highest pharmacy spend? Top 3." },
      { "question": "Compare total medical claim costs to total pharmacy spend, and name the top provider by cost." }
    ]
  },
  "tools": [
    {
      "tool_spec": {
        "type": "generic",
        "name": "ask_claims_analyst",
        "description": "Delegate a natural-language question about medical claims, claim costs, providers, specialties, diagnoses, members, plan types, or regions to the specialized Claims Analyst agent. Returns a text answer.",
        "input_schema": {
          "type": "object",
          "properties": {
            "question": {
              "type": "string",
              "description": "The full natural-language question to send to the claims analyst agent."
            }
          },
          "required": ["question"]
        }
      }
    },
    {
      "tool_spec": {
        "type": "generic",
        "name": "ask_pharmacy_analyst",
        "description": "Delegate a natural-language question about prescriptions, pharmacy/drug spend, drug names or classes, generic vs brand utilization, or days supply to the specialized Pharmacy Analyst agent. Returns a text answer.",
        "input_schema": {
          "type": "object",
          "properties": {
            "question": {
              "type": "string",
              "description": "The full natural-language question to send to the pharmacy analyst agent."
            }
          },
          "required": ["question"]
        }
      }
    }
  ],
  "tool_resources": {
    "ask_claims_analyst": {
      "type": "procedure",
      "identifier": "HEALTH_ANALYTICS.ANALYTICS.CALL_CLAIMS_AGENT",
      "execution_environment": { "type": "warehouse", "warehouse": "COMPUTE_WH", "query_timeout": 300 }
    },
    "ask_pharmacy_analyst": {
      "type": "procedure",
      "identifier": "HEALTH_ANALYTICS.ANALYTICS.CALL_PHARMACY_AGENT",
      "execution_environment": { "type": "warehouse", "warehouse": "COMPUTE_WH", "query_timeout": 300 }
    }
  }
}
$$;

-- Verify
SHOW AGENTS LIKE 'ORCHESTRATOR_AGENT' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
DESCRIBE AGENT HEALTH_ANALYTICS.ANALYTICS.ORCHESTRATOR_AGENT;
