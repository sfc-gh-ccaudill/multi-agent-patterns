-- =============================================================================
-- 03_call_agent_proc.sql
-- The TWO Python stored procedures the orchestrator's generic tools invoke:
--
--   CALL_CLAIMS_AGENT(question)    -> CLAIMS_ANALYST_AGENT   (medical claims)
--   CALL_PHARMACY_AGENT(question)  -> PHARMACY_ANALYST_AGENT (pharmacy)
--
-- Each proc calls its child agent via the Cortex Agent REST :run API and returns
-- the final text answer. These are the bridges the orchestrator's two custom
-- tools map to. The orchestrator's own LLM decides which one (or both) to call,
-- so routing/fan-out lives in the ORCHESTRATOR -- not in glue code. (Contrast
-- with langgraph/, where a StateGraph router does the routing.)
--
-- IMPLEMENTATION NOTE -- two ways to reach the REST API:
--   (A) _snowflake.send_snow_api_request()  <-- USED HERE (primary)
--       Calls the API on the caller's session, internally. No PAT, no secret,
--       no external access integration. Crucially, it is NOT subject to the
--       account's IP network policy, so it works even when egress is locked
--       down. This is the recommended approach for agent-to-agent inside one
--       account.
--   (B) PAT + External Access Integration + requests  (see 02_external_access.sql)
--       Portable / mirrors how an EXTERNAL client integrates, but the outbound
--       egress IP is subject to the account network policy. On accounts with a
--       restrictive policy (this one has ACCOUNT_VPN_POLICY_SE) the PAT login is
--       rejected with HTTP 401 / error 390422. Kept as documented reference.
-- =============================================================================

USE ROLE SYSADMIN;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- -----------------------------------------------------------------------------
-- Bridge #1: orchestrator -> CALL_CLAIMS_AGENT -> CLAIMS_ANALYST_AGENT
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE HEALTH_ANALYTICS.ANALYTICS.CALL_CLAIMS_AGENT(QUESTION STRING)
RETURNS STRING
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
import _snowflake
import json

INNER_PATH = "/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/CLAIMS_ANALYST_AGENT:run"


def _texts_from_content(content):
    out = []
    if isinstance(content, list):
        for i in content:
            if isinstance(i, dict) and i.get("type") == "text" and i.get("text"):
                out.append(i["text"])
    return out


def _parse_events(events):
    # The agent:run stream is returned as a JSON array of {event, data} objects.
    # The final assistant answer arrives as event "response" (full message) and/or
    # incremental "response.text.delta" events.
    deltas = []
    final_text = None
    for ev in events:
        if not isinstance(ev, dict):
            continue
        name = ev.get("event")
        data = ev.get("data", {}) or {}
        if name == "response.text.delta":
            t = data.get("text")
            if t:
                deltas.append(t)
        elif name == "response":
            buf = _texts_from_content(data.get("content", []))
            if buf:
                final_text = "".join(buf)
    if final_text:
        return final_text.strip()
    if deltas:
        return "".join(deltas).strip()
    return None


def main(session, question):
    body = {"messages": [{"role": "user", "content": [{"type": "text", "text": question}]}]}
    # Signature: (method, path, headers, query_params, body, request_guid, timeout_ms)
    resp = _snowflake.send_snow_api_request("POST", INNER_PATH, {}, {}, body, {}, 285000)
    status = resp.get("status")
    content = resp.get("content", "")
    if status != 200:
        return f"ERROR {status}: {str(content)[:1500]}"

    try:
        events = json.loads(content) if isinstance(content, str) else content
    except Exception:
        events = None

    if isinstance(events, list):
        answer = _parse_events(events)
        if answer:
            return answer

    return f"(No text parsed.) Raw: {str(content)[:1500]}"
$$;

-- -----------------------------------------------------------------------------
-- Bridge #2: orchestrator -> CALL_PHARMACY_AGENT -> PHARMACY_ANALYST_AGENT
-- (identical mechanism, different child agent endpoint)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE HEALTH_ANALYTICS.ANALYTICS.CALL_PHARMACY_AGENT(QUESTION STRING)
RETURNS STRING
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'main'
AS
$$
import _snowflake
import json

INNER_PATH = "/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/PHARMACY_ANALYST_AGENT:run"


def _texts_from_content(content):
    out = []
    if isinstance(content, list):
        for i in content:
            if isinstance(i, dict) and i.get("type") == "text" and i.get("text"):
                out.append(i["text"])
    return out


def _parse_events(events):
    deltas = []
    final_text = None
    for ev in events:
        if not isinstance(ev, dict):
            continue
        name = ev.get("event")
        data = ev.get("data", {}) or {}
        if name == "response.text.delta":
            t = data.get("text")
            if t:
                deltas.append(t)
        elif name == "response":
            buf = _texts_from_content(data.get("content", []))
            if buf:
                final_text = "".join(buf)
    if final_text:
        return final_text.strip()
    if deltas:
        return "".join(deltas).strip()
    return None


def main(session, question):
    body = {"messages": [{"role": "user", "content": [{"type": "text", "text": question}]}]}
    resp = _snowflake.send_snow_api_request("POST", INNER_PATH, {}, {}, body, {}, 285000)
    status = resp.get("status")
    content = resp.get("content", "")
    if status != 200:
        return f"ERROR {status}: {str(content)[:1500]}"

    try:
        events = json.loads(content) if isinstance(content, str) else content
    except Exception:
        events = None

    if isinstance(events, list):
        answer = _parse_events(events)
        if answer:
            return answer

    return f"(No text parsed.) Raw: {str(content)[:1500]}"
$$;

-- Verify + smoke test each bridge
SHOW PROCEDURES LIKE 'CALL_%_AGENT' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
CALL HEALTH_ANALYTICS.ANALYTICS.CALL_CLAIMS_AGENT(
  'What were the total medical claim costs by provider? List the top 3.'
);
CALL HEALTH_ANALYTICS.ANALYTICS.CALL_PHARMACY_AGENT(
  'Which drug classes had the highest pharmacy spend? Top 3.'
);
