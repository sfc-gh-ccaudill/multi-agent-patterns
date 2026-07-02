-- =============================================================================
-- 03_orchestrator_agent.sql
-- LG_ORCHESTRATOR_AGENT : the outer Cortex Agent the user talks to.
--
-- It exposes ONE custom ("generic") tool, run_langgraph_workflow, whose
-- tool_resource is the RUN_LANGGRAPH_WORKFLOW stored procedure. When the user
-- asks a healthcare data question, the agent calls the tool -> the proc runs the
-- LangGraph StateGraph -> the graph routes to one or both child agents
-- (LG_CLAIMS_ANALYST_AGENT / LG_PHARMACY_ANALYST_AGENT) -> the merged answer flows back.
--
-- This is the "Cortex agent calls a function that invokes a custom LangGraph
-- script, which orchestrates child agents as graph nodes" pattern.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

CREATE OR REPLACE AGENT HEALTH_ANALYTICS.ANALYTICS.LG_ORCHESTRATOR_AGENT
COMMENT = 'Outer agent: delegates all healthcare data questions to a LangGraph workflow (RUN_LANGGRAPH_WORKFLOW) that orchestrates LG_CLAIMS_ANALYST_AGENT and LG_PHARMACY_ANALYST_AGENT as graph nodes.'
PROFILE = '{"display_name":"LangGraph Orchestrator"}'
FROM SPECIFICATION $$
{
  "models": { "orchestration": "auto" },
  "instructions": {
    "response": "You are an orchestrator with no direct data access. For ANY question about members, medical claims, claim costs, providers, specialties, diagnoses, prescriptions, pharmacy or drug spend, drug classes, or generics, call the run_langgraph_workflow tool with the user's full question. The tool returns a JSON object with fields: answer, route, trace, claims_answer, pharmacy_answer. Present the 'answer' field as your reply, and briefly note which specialists were consulted using the 'route' field (e.g. 'consulted: claims, pharmacy'). Do not fabricate data.",
    "orchestration": "Always delegate data questions to run_langgraph_workflow. Pass the user's question through verbatim as the 'question' argument. Do not attempt to answer data questions yourself.",
    "sample_questions": [
      { "question": "What were the total medical claim costs by provider? List the top 3." },
      { "question": "Which drug classes had the highest pharmacy spend?" },
      { "question": "Compare total medical claim costs to total pharmacy spend." }
    ]
  },
  "tools": [
    {
      "tool_spec": {
        "type": "generic",
        "name": "run_langgraph_workflow",
        "description": "Run the LangGraph multi-agent workflow. It routes the question to a medical-claims specialist agent and/or a pharmacy specialist agent (graph nodes) and returns a synthesized JSON answer. Use for any healthcare data question.",
        "input_schema": {
          "type": "object",
          "properties": {
            "question": {
              "type": "string",
              "description": "The full natural-language question to send into the LangGraph workflow."
            }
          },
          "required": ["question"]
        }
      }
    }
  ],
  "tool_resources": {
    "run_langgraph_workflow": {
      "type": "procedure",
      "identifier": "HEALTH_ANALYTICS.ANALYTICS.RUN_LANGGRAPH_WORKFLOW",
      "execution_environment": { "type": "warehouse", "warehouse": "COMPUTE_WH", "query_timeout": 300 }
    }
  }
}
$$;

-- Verify
SHOW AGENTS LIKE 'LG_ORCHESTRATOR_AGENT' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
DESCRIBE AGENT HEALTH_ANALYTICS.ANALYTICS.LG_ORCHESTRATOR_AGENT;
