-- =============================================================================
-- 04_test.sql
-- Exercises the LangGraph workflow at two layers:
--   (A) Direct stored-procedure calls  -> shows the graph route + trace as JSON.
--   (B) Orchestrator agent delegation  -> commands to test LG_ORCHESTRATOR_AGENT.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- -----------------------------------------------------------------------------
-- (A) Direct proc calls. The returned JSON includes "route" and "trace" so you
--     can SEE which child-agent nodes the LangGraph ran.
-- -----------------------------------------------------------------------------

-- Route -> ["claims"] only (single branch, synthesize passthrough)
CALL RUN_LANGGRAPH_WORKFLOW('What were the total medical claim costs by provider? List the top 3.');

-- Route -> ["pharmacy"] only
CALL RUN_LANGGRAPH_WORKFLOW('Which drug classes had the highest pharmacy spend? Top 3.');

-- Route -> ["claims","pharmacy"] (fan-out to BOTH nodes, then LLM synthesize/merge)
CALL RUN_LANGGRAPH_WORKFLOW('Compare total medical claim costs to total pharmacy spend, and name the top provider by cost.');

-- Pretty-print just the route + trace from a call (optional helper view of the JSON)
SELECT
  PARSE_JSON(RUN_LANGGRAPH_WORKFLOW('What is the generic utilization rate, and how many providers are there?')) AS RESULT,
  RESULT:route   AS ROUTE,
  RESULT:trace   AS GRAPH_TRACE,
  RESULT:answer  AS FINAL_ANSWER;

-- -----------------------------------------------------------------------------
-- (B) Orchestrator agent end-to-end.
--     The agent calls the run_langgraph_workflow tool -> proc -> LangGraph ->
--     child agents -> synthesized answer.
--
--     Easiest: open LG_ORCHESTRATOR_AGENT in Snowsight (AI & ML » Agents) or
--     Snowflake Intelligence and ask a question — watch it call
--     run_langgraph_workflow.
--
--     Programmatically: post to the orchestrator's :run endpoint (see the
--     _TEST_ORCHESTRATOR helper pattern in ../stored_procedure/05_test.sql), or
--     use the Cortex Code cortex-agent skill's test_agent.py script if you have
--     it installed.
-- -----------------------------------------------------------------------------

SHOW AGENTS LIKE 'LG_%' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
SHOW PROCEDURES LIKE 'RUN_LANGGRAPH_WORKFLOW' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
