-- =====================================================================
-- 04_test.sql  —  Validate the MCP orchestration end to end
-- =====================================================================
-- Two checks:
--   (1) Inner agent works on its own (sanity check the data path).
--   (2) Orchestrator delegates to the child agent THROUGH the MCP server.
--       The proof is in `tools_invoked`: the tool name is prefixed with
--       the MCP server name and its type is "server_mcp" — i.e. the call
--       went over the Model Context Protocol, not a stored procedure.
-- =====================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- ---------------------------------------------------------------------
-- (1) Direct sanity check of the inner agent (child agent -> Analyst -> SV).
--     Helper posts to the inner agent's :run endpoint and returns the text.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_INNER(QUESTION STRING)
RETURNS STRING
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
import _snowflake, json
PATH = "/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/MCP_CLAIMS_ANALYST_AGENT:run"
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
    deltas, final_text = [], None
    for ev in events:
        if not isinstance(ev, dict): continue
        name = ev.get("event"); data = ev.get("data",{}) or {}
        if name == "response.text.delta" and data.get("text"):
            deltas.append(data["text"])
        elif name == "response":
            buf = [i.get("text","") for i in (data.get("content",[]) or [])
                   if isinstance(i,dict) and i.get("type")=="text"]
            if buf: final_text = "".join(buf)
    return (final_text or "".join(deltas)).strip()
$$;

CALL HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_INNER(
  'What were the total medical claim costs by provider? List the top 3.'
);

-- Pharmacy child sanity check (point the helper at the pharmacy child agent).
CREATE OR REPLACE PROCEDURE HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_INNER_RX(QUESTION STRING)
RETURNS STRING
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
import _snowflake, json
PATH = "/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/MCP_PHARMACY_ANALYST_AGENT:run"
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
    deltas, final_text = [], None
    for ev in events:
        if not isinstance(ev, dict): continue
        name = ev.get("event"); data = ev.get("data",{}) or {}
        if name == "response.text.delta" and data.get("text"):
            deltas.append(data["text"])
        elif name == "response":
            buf = [i.get("text","") for i in (data.get("content",[]) or [])
                   if isinstance(i,dict) and i.get("type")=="text"]
            if buf: final_text = "".join(buf)
    return (final_text or "".join(deltas)).strip()
$$;

CALL HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_INNER_RX(
  'Which drug classes had the highest pharmacy spend? Top 3.'
);

-- ---------------------------------------------------------------------
-- (2) End-to-end through the orchestrator. The orchestrator has NO tools
--     and NO procedure of its own — it only references the CLAIMS_MCP
--     MCP server. Inspect `tools_invoked` to confirm delegation went
--     through MCP (name like "claims_mcp_ask_claims_analyst",
--     type "server_mcp").
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_ORCHESTRATOR(QUESTION STRING)
RETURNS STRING
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
import _snowflake, json
PATH = "/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/MCP_ORCHESTRATOR_AGENT:run"
def main(session, question):
    body = {"messages":[{"role":"user","content":[{"type":"text","text":question}]}]}
    resp = _snowflake.send_snow_api_request("POST", PATH, {}, {}, body, {}, 285000)
    status = resp.get("status"); content = resp.get("content","")
    if status != 200:
        return f"ERROR {status}: {str(content)[:2000]}"
    try:
        events = json.loads(content) if isinstance(content,str) else content
    except Exception:
        events = []
    tool_calls, deltas, final_text = [], [], None
    for ev in events:
        if not isinstance(ev, dict): continue
        name = ev.get("event"); data = ev.get("data",{}) or {}
        if name == "response.tool_use":
            tool_calls.append({"name": data.get("name"), "type": data.get("type")})
        elif name == "response.text.delta" and data.get("text"):
            deltas.append(data["text"])
        elif name == "response":
            buf = [i.get("text","") for i in (data.get("content",[]) or [])
                   if isinstance(i,dict) and i.get("type")=="text"]
            if buf: final_text = "".join(buf)
    return json.dumps({"tools_invoked": tool_calls, "answer": (final_text or "".join(deltas)).strip()})
$$;

-- Medical / provider question
CALL HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_ORCHESTRATOR(
  'Which 3 providers had the highest total medical claim costs, and what were the amounts?'
);
-- Expected: tools_invoked = [{"name":"claims_mcp_ask_claims_analyst","type":"server_mcp"}]

-- Pharmacy question (different domain) -> should fire ONLY the pharmacy MCP tool.
CALL HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_ORCHESTRATOR(
  'Which 3 drugs had the highest total pharmacy spend, and what were the amounts?'
);
-- Expected: tools_invoked = [{"name":"claims_mcp_ask_pharmacy_analyst","type":"server_mcp"}]

-- Cross-domain question -> should FAN OUT to BOTH MCP tools.
CALL HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_ORCHESTRATOR(
  'Compare total medical claim costs to total pharmacy spend, and name the top provider by cost.'
);
-- Expected: tools_invoked contains BOTH claims_mcp_ask_claims_analyst and
--           claims_mcp_ask_pharmacy_analyst (type "server_mcp").

-- ---------------------------------------------------------------------
-- Tip: you can also chat with MCP_ORCHESTRATOR_AGENT interactively in
-- Snowsight (AI & ML » Agents) and watch it call the MCP tool.
-- ---------------------------------------------------------------------
