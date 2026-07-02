-- =============================================================================
-- 05_test.sql
-- Exercise the agent-to-agent demo.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- ---------------------------------------------------------------------------
-- 1) Direct test of each bridge procedure (proc -> child agent).
-- ---------------------------------------------------------------------------
CALL HEALTH_ANALYTICS.ANALYTICS.CALL_CLAIMS_AGENT(
  'What were the total medical claim costs by provider? List the top 3.'
);

CALL HEALTH_ANALYTICS.ANALYTICS.CALL_PHARMACY_AGENT(
  'Which drug classes had the highest pharmacy spend? Top 3.'
);

-- ---------------------------------------------------------------------------
-- 2) End-to-end via the orchestrator (orchestrator -> tool -> proc -> inner
--    agent). The orchestrator is a Cortex Agent, so it runs through the Agent
--    REST API. Two easy ways to drive it:
--
--    (a) Snowsight: open ORCHESTRATOR_AGENT in the Agents UI (or Snowflake
--        Intelligence) and ask: "Which 3 providers had the highest total
--        medical claim costs?" — watch it call the ask_claims_analyst tool.
--
--    (b) Programmatically with this throwaway helper that hits the
--        orchestrator's :run endpoint and reports which tools fired.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE HEALTH_ANALYTICS.ANALYTICS._TEST_ORCHESTRATOR(QUESTION STRING)
RETURNS STRING
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
import _snowflake, json
PATH = "/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/ORCHESTRATOR_AGENT:run"
def main(session, question):
    body = {"messages":[{"role":"user","content":[{"type":"text","text":question}]}]}
    resp = _snowflake.send_snow_api_request("POST", PATH, {}, {}, body, {}, 285000)
    status = resp.get("status"); content = resp.get("content","")
    if status != 200:
        return f"ERROR {status}: {str(content)[:1500]}"
    try:
        events = json.loads(content) if isinstance(content,str) else content
    except Exception:
        events = []
    tool_calls, deltas, final_text = [], [], None
    for ev in events:
        if not isinstance(ev, dict): continue
        name = ev.get("event"); data = ev.get("data",{}) or {}
        if name == "response.tool_use":
            tool_calls.append(data.get("name"))
        elif name == "response.text.delta":
            if data.get("text"): deltas.append(data["text"])
        elif name == "response":
            cont = data.get("content",[]) or []
            buf = [i.get("text","") for i in cont if isinstance(i,dict) and i.get("type")=="text"]
            if buf: final_text = "".join(buf)
    return json.dumps({"tools_invoked": tool_calls, "answer": (final_text or "".join(deltas)).strip()})
$$;

CALL HEALTH_ANALYTICS.ANALYTICS._TEST_ORCHESTRATOR(
  'Which 3 providers had the highest total medical claim costs, and what were the amounts?'
);
-- Expected: {"tools_invoked": ["ask_claims_analyst"], "answer": "...top 3 providers..."}

-- Pharmacy-only question -> orchestrator should fire ONLY ask_pharmacy_analyst.
CALL HEALTH_ANALYTICS.ANALYTICS._TEST_ORCHESTRATOR(
  'Which 3 drug classes had the highest total pharmacy spend, and what were the amounts?'
);
-- Expected: {"tools_invoked": ["ask_pharmacy_analyst"], "answer": "...top 3 drug classes..."}

-- Cross-domain question -> orchestrator should FAN OUT to BOTH tools.
CALL HEALTH_ANALYTICS.ANALYTICS._TEST_ORCHESTRATOR(
  'Compare total medical claim costs to total pharmacy spend, and name the top provider by cost.'
);
-- Expected: tools_invoked contains BOTH ask_claims_analyst and ask_pharmacy_analyst.

-- Cleanup the throwaway helper.
DROP PROCEDURE IF EXISTS HEALTH_ANALYTICS.ANALYTICS._TEST_ORCHESTRATOR(STRING);
