-- =============================================================================
-- 02_langgraph_proc.sql
-- RUN_LANGGRAPH_WORKFLOW(question) : the "function" the orchestrator agent calls.
--
-- This Python stored procedure runs a REAL LangGraph StateGraph *inside*
-- Snowflake. Both `langgraph` and `snowflake-snowpark-python` are available in
-- the Snowflake Anaconda channel, so no external packaging is needed.
--
-- Graph topology
-- --------------
--            START
--              |
--           [router]                  <- LLM classifies the question
--           /      \                     (Cortex COMPLETE, keyword fallback)
--   [claims_node] [pharmacy_node]     <- each node calls a CHILD CORTEX AGENT
--           \      /                     (LG_CLAIMS_ANALYST_AGENT / LG_PHARMACY_ANALYST_AGENT)
--          [synthesize]                <- merges branch answers into one reply
--              |
--             END
--
-- OBSERVABILITY: every run is logged to HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS
-- (one row per run) capturing the router decision, which subagents were invoked,
-- per-node timing, and answers. This is ground-truth routing telemetry captured
-- at the source -- see 05_observability.sql for the table DDL + query script.
-- The proc creates the table defensively (CREATE TABLE IF NOT EXISTS) so it is
-- self-sufficient; logging failures never break the answer.
--
-- The router may pick ONE branch or BOTH (fan-out). Child-agent nodes call the
-- agents' REST :run endpoint via _snowflake.send_snow_api_request() -> runs on
-- the caller's session, no PAT / secret / external access integration, and not
-- subject to the account IP network policy.
--
-- Returns a JSON string:
--   {run_id, answer, route, router_method, trace, node_events,
--    claims_answer, pharmacy_answer}
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

CREATE OR REPLACE PROCEDURE HEALTH_ANALYTICS.ANALYTICS.RUN_LANGGRAPH_WORKFLOW(QUESTION STRING)
RETURNS STRING
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python', 'langgraph')
HANDLER = 'main'
AS
$$
import _snowflake
import json
import time
import uuid
import operator
from typing import Annotated, List, Optional, TypedDict

from langgraph.graph import StateGraph, START, END

# --- Child agent REST endpoints (the graph "nodes" call these) ---------------
CLAIMS_PATH = "/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/LG_CLAIMS_ANALYST_AGENT:run"
PHARMACY_PATH = "/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/LG_PHARMACY_ANALYST_AGENT:run"

ROUTER_MODEL = "llama3.1-70b"
SYNTH_MODEL = "llama3.1-70b"

RUNS_TABLE = "HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS"


# --- Cortex Agent REST response parsing --------------------------------------
def _texts_from_content(content):
    out = []
    if isinstance(content, list):
        for i in content:
            if isinstance(i, dict) and i.get("type") == "text" and i.get("text"):
                out.append(i["text"])
    return out


def _parse_events(events):
    """The agent:run stream is a JSON array of {event, data} objects."""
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


def _call_child_agent(path, question):
    """Invoke a child Cortex Agent via its REST :run endpoint on this session.
    Returns (answer_text, status_str)."""
    body = {"messages": [{"role": "user", "content": [{"type": "text", "text": question}]}]}
    # Signature: (method, path, headers, query_params, body, request_guid, timeout_ms)
    resp = _snowflake.send_snow_api_request("POST", path, {}, {}, body, {}, 120000)
    status = resp.get("status")
    content = resp.get("content", "")
    if status != 200:
        return f"ERROR {status}: {str(content)[:800]}", f"http_{status}"
    try:
        events = json.loads(content) if isinstance(content, str) else content
    except Exception:
        events = None
    if isinstance(events, list):
        answer = _parse_events(events)
        if answer:
            return answer, "ok"
    return f"(No text parsed.) Raw: {str(content)[:800]}", "no_text"


def _complete(session, model, prompt):
    """Call Cortex COMPLETE for routing / synthesis."""
    rows = session.sql(
        "SELECT SNOWFLAKE.CORTEX.COMPLETE(?, ?) AS R", params=[model, prompt]
    ).collect()
    return rows[0]["R"] if rows else ""


# --- LangGraph state ----------------------------------------------------------
class GState(TypedDict):
    question: str
    route: List[str]
    router_method: Optional[str]
    claims_answer: Optional[str]
    pharmacy_answer: Optional[str]
    final_answer: Optional[str]
    # trace + node_events get appended from multiple (possibly parallel) nodes
    # -> additive reducer keeps concurrent branch writes from clobbering.
    trace: Annotated[List[str], operator.add]
    node_events: Annotated[List[dict], operator.add]


def _keyword_route(q):
    ql = q.lower()
    claims_kw = ["claim", "provider", "doctor", "physician", "specialty", "diagnosis",
                 "medical", "member", "plan", "region", "encounter"]
    pharma_kw = ["drug", "pharmacy", "prescription", "rx", "medication", "generic",
                 "brand", "dispense", "fill", "days supply", "therapeutic"]
    want_claims = any(k in ql for k in claims_kw)
    want_pharma = any(k in ql for k in pharma_kw)
    route = []
    if want_claims:
        route.append("claims")
    if want_pharma:
        route.append("pharmacy")
    return route or ["claims", "pharmacy"]  # ambiguous -> ask both


# --- Nodes --------------------------------------------------------------------
def router_node(session):
    def _node(state: GState):
        t0 = time.perf_counter()
        q = state["question"]
        prompt = (
            "You route a healthcare question to specialist agents. "
            "Respond with ONLY a JSON object, no prose, of the form "
            '{"claims": <true|false>, "pharmacy": <true|false>}. '
            "Set claims=true for medical claims, claim costs, providers, specialties, "
            "diagnoses, members, plan types, or regions. "
            "Set pharmacy=true for prescriptions, drug/pharmacy spend, drug names or "
            "classes, generic vs brand, or days supply. "
            "Both may be true if the question spans both domains.\n\n"
            f"Question: {q}"
        )
        route = None
        method = "llm"
        try:
            raw = _complete(session, ROUTER_MODEL, prompt)
            start, end = raw.find("{"), raw.rfind("}")
            obj = json.loads(raw[start:end + 1])
            route = []
            if obj.get("claims"):
                route.append("claims")
            if obj.get("pharmacy"):
                route.append("pharmacy")
        except Exception:
            route = None
        if not route:
            route = _keyword_route(q)
            method = "keyword_fallback"
        ms = round((time.perf_counter() - t0) * 1000)
        ev = {"node": "router", "method": method, "route": route, "ms": ms, "status": "ok"}
        return {"route": route, "router_method": method,
                "trace": [f"router -> {route} ({method})"], "node_events": [ev]}
    return _node


def claims_node(state: GState):
    t0 = time.perf_counter()
    ans, status = _call_child_agent(CLAIMS_PATH, state["question"])
    ms = round((time.perf_counter() - t0) * 1000)
    ev = {"node": "claims", "agent": "LG_CLAIMS_ANALYST_AGENT", "ms": ms, "status": status}
    return {"claims_answer": ans, "trace": ["claims_node (LG_CLAIMS_ANALYST_AGENT)"],
            "node_events": [ev]}


def pharmacy_node(state: GState):
    t0 = time.perf_counter()
    ans, status = _call_child_agent(PHARMACY_PATH, state["question"])
    ms = round((time.perf_counter() - t0) * 1000)
    ev = {"node": "pharmacy", "agent": "LG_PHARMACY_ANALYST_AGENT", "ms": ms, "status": status}
    return {"pharmacy_answer": ans, "trace": ["pharmacy_node (LG_PHARMACY_ANALYST_AGENT)"],
            "node_events": [ev]}


def synthesize_node(session):
    def _node(state: GState):
        t0 = time.perf_counter()
        parts = []
        if state.get("claims_answer"):
            parts.append(("Medical claims analyst", state["claims_answer"]))
        if state.get("pharmacy_answer"):
            parts.append(("Pharmacy analyst", state["pharmacy_answer"]))
        if not parts:
            ms = round((time.perf_counter() - t0) * 1000)
            return {"final_answer": "No specialist produced an answer.",
                    "trace": ["synthesize (empty)"],
                    "node_events": [{"node": "synthesize", "mode": "empty", "ms": ms, "status": "ok"}]}
        if len(parts) == 1:
            ms = round((time.perf_counter() - t0) * 1000)
            return {"final_answer": parts[0][1], "trace": ["synthesize (passthrough)"],
                    "node_events": [{"node": "synthesize", "mode": "passthrough", "ms": ms, "status": "ok"}]}
        combined = "\n\n".join(f"[{name}]\n{txt}" for name, txt in parts)
        prompt = (
            "You are a healthcare orchestrator. Combine the specialist answers below "
            "into one clear, concise response to the user's question. Preserve all "
            "specific numbers. Do not invent data.\n\n"
            f"User question: {state['question']}\n\n{combined}\n\nCombined answer:"
        )
        try:
            final = _complete(session, SYNTH_MODEL, prompt).strip()
        except Exception:
            final = combined
        ms = round((time.perf_counter() - t0) * 1000)
        return {"final_answer": final, "trace": ["synthesize (merged)"],
                "node_events": [{"node": "synthesize", "mode": "merged", "ms": ms, "status": "ok"}]}
    return _node


def _route_decider(state: GState):
    # Returns the list of branch nodes to run (fan-out when both).
    return state["route"]


def _build_graph(session):
    g = StateGraph(GState)
    g.add_node("router", router_node(session))
    g.add_node("claims", claims_node)
    g.add_node("pharmacy", pharmacy_node)
    g.add_node("synthesize", synthesize_node(session))
    g.add_edge(START, "router")
    g.add_conditional_edges(
        "router", _route_decider, {"claims": "claims", "pharmacy": "pharmacy"}
    )
    g.add_edge("claims", "synthesize")
    g.add_edge("pharmacy", "synthesize")
    g.add_edge("synthesize", END)
    return g.compile()


# --- Observability logging ----------------------------------------------------
def _ensure_runs_table(session):
    session.sql(
        f"""CREATE TABLE IF NOT EXISTS {RUNS_TABLE} (
              RUN_ID STRING,
              RUN_TS TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),
              QUESTION STRING,
              ROUTE ARRAY,
              ROUTER_METHOD STRING,
              CLAIMS_INVOKED BOOLEAN,
              PHARMACY_INVOKED BOOLEAN,
              NODE_EVENTS VARIANT,
              CLAIMS_ANSWER STRING,
              PHARMACY_ANSWER STRING,
              FINAL_ANSWER STRING,
              TOTAL_MS NUMBER
            )"""
    ).collect()


def _log_run(session, run_id, question, state, total_ms):
    route = state.get("route") or []
    session.sql(
        f"""INSERT INTO {RUNS_TABLE}
              (RUN_ID, QUESTION, ROUTE, ROUTER_METHOD, CLAIMS_INVOKED, PHARMACY_INVOKED,
               NODE_EVENTS, CLAIMS_ANSWER, PHARMACY_ANSWER, FINAL_ANSWER, TOTAL_MS)
            SELECT ?, ?, PARSE_JSON(?), ?, ?, ?, PARSE_JSON(?), ?, ?, ?, ?""",
        params=[
            run_id,
            question,
            json.dumps(route),
            state.get("router_method"),
            "claims" in route,
            "pharmacy" in route,
            json.dumps(state.get("node_events") or []),
            state.get("claims_answer"),
            state.get("pharmacy_answer"),
            state.get("final_answer"),
            total_ms,
        ],
    ).collect()


def main(session, question):
    run_id = str(uuid.uuid4())
    app = _build_graph(session)
    init: GState = {
        "question": question,
        "route": [],
        "router_method": None,
        "claims_answer": None,
        "pharmacy_answer": None,
        "final_answer": None,
        "trace": [],
        "node_events": [],
    }
    t0 = time.perf_counter()
    final_state = app.invoke(init)
    total_ms = round((time.perf_counter() - t0) * 1000)

    # Persist routing telemetry (never let a logging failure break the answer).
    try:
        _ensure_runs_table(session)
        _log_run(session, run_id, question, final_state, total_ms)
    except Exception as e:
        final_state.setdefault("trace", []).append(f"log_warning: {str(e)[:200]}")

    out = {
        "run_id": run_id,
        "answer": final_state.get("final_answer"),
        "route": final_state.get("route"),
        "router_method": final_state.get("router_method"),
        "trace": final_state.get("trace"),
        "node_events": final_state.get("node_events"),
        "claims_answer": final_state.get("claims_answer"),
        "pharmacy_answer": final_state.get("pharmacy_answer"),
    }
    return json.dumps(out)
$$;

-- Verify + smoke test
SHOW PROCEDURES LIKE 'RUN_LANGGRAPH_WORKFLOW' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;

CALL HEALTH_ANALYTICS.ANALYTICS.RUN_LANGGRAPH_WORKFLOW(
  'What were the total medical claim costs by provider? List the top 3.'
);
