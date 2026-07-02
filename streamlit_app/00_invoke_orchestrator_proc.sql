-- =============================================================================
-- 00_invoke_orchestrator_proc.sql
-- Generic helper the Streamlit app uses to run ANY of the three orchestrator
-- agents and get back a normalized result. Keeps all REST/SSE handling in
-- proven stored-procedure code (the Streamlit app just calls this via SQL).
--
--   INVOKE_ORCHESTRATOR('LG_ORCHESTRATOR_AGENT',  'question')   -- langgraph
--   INVOKE_ORCHESTRATOR('ORCHESTRATOR_AGENT',     'question')   -- stored_procedure
--   INVOKE_ORCHESTRATOR('MCP_ORCHESTRATOR_AGENT', 'question')   -- mcp
--
-- Returns JSON string:
--   {answer, tools_invoked:[{name,type}], tool_results:[...], thinking, elapsed_ms, status}
-- Reaches the agent :run endpoint via _snowflake.send_snow_api_request() -- no
-- PAT/EAI, not subject to the account network policy.
-- The transport buffers the full SSE response (no live token streaming), so the
-- app reconstructs a "thought process" timeline from tools_invoked + tool_results
-- after the run, and builds the execution graph from tool_results (langgraph's
-- node_events/route arrive here, so the graph is accurate with no ingest lag).
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

CREATE OR REPLACE PROCEDURE HEALTH_ANALYTICS.ANALYTICS.INVOKE_ORCHESTRATOR(AGENT_NAME STRING, QUESTION STRING)
RETURNS STRING
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
import _snowflake
import json
import time


def main(session, agent_name, question):
    path = f"/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/{agent_name}:run"
    body = {"messages": [{"role": "user", "content": [{"type": "text", "text": question}]}]}
    t0 = time.perf_counter()
    resp = _snowflake.send_snow_api_request("POST", path, {}, {}, body, {}, 290000)
    elapsed_ms = round((time.perf_counter() - t0) * 1000)
    status = resp.get("status")
    content = resp.get("content", "")
    if status != 200:
        return json.dumps({"answer": f"ERROR {status}: {str(content)[:1500]}",
                           "tools_invoked": [], "tool_results": [], "thinking": "",
                           "elapsed_ms": elapsed_ms, "status": f"http_{status}"})
    try:
        events = json.loads(content) if isinstance(content, str) else content
    except Exception:
        events = []

    tools, deltas, thinking, tool_results, final_text = [], [], [], [], None
    for ev in events:
        if not isinstance(ev, dict):
            continue
        name = ev.get("event")
        data = ev.get("data", {}) or {}
        if name == "response.tool_use":
            tools.append({"name": data.get("name"), "type": data.get("type")})
        elif name == "response.tool_result":
            # tool output: content items are {type:'json',json:{...}} or {type:'text',text:'...'}
            for item in (data.get("content") or []):
                if not isinstance(item, dict):
                    continue
                if item.get("type") == "json" and item.get("json") is not None:
                    tool_results.append(item["json"])
                elif item.get("type") == "text" and item.get("text"):
                    txt = item["text"]
                    try:
                        tool_results.append(json.loads(txt))
                    except Exception:
                        tool_results.append(txt)
        elif name == "response.thinking.delta" and data.get("text"):
            thinking.append(data["text"])
        elif name == "response.text.delta" and data.get("text"):
            deltas.append(data["text"])
        elif name == "response":
            buf = [i.get("text", "") for i in (data.get("content", []) or [])
                   if isinstance(i, dict) and i.get("type") == "text"]
            if buf:
                final_text = "".join(buf)

    return json.dumps({
        "answer": (final_text or "".join(deltas)).strip(),
        "tools_invoked": tools,
        "tool_results": tool_results,
        "thinking": "".join(thinking).strip(),
        "elapsed_ms": elapsed_ms,
        "status": "ok",
    })
$$;

-- Smoke test (one per demo)
CALL HEALTH_ANALYTICS.ANALYTICS.INVOKE_ORCHESTRATOR('LG_ORCHESTRATOR_AGENT', 'Which drug classes had the highest pharmacy spend? Top 3.');
