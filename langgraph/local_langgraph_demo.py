# =============================================================================
# local_langgraph_demo.py
# Run the SAME LangGraph multi-agent workflow LOCALLY, using the
# langchain-snowflake `SnowflakeCortexAgent` wrapper to call the two child
# Cortex agents (LG_CLAIMS_ANALYST_AGENT, LG_PHARMACY_ANALYST_AGENT) as graph nodes.
#
# This is the external-client counterpart to the in-Snowflake stored procedure
# (02_langgraph_proc.sql). Same topology:
#
#            START -> [router] --+--> [claims_node]   (LG_CLAIMS_ANALYST_AGENT)
#                                +--> [pharmacy_node] (LG_PHARMACY_ANALYST_AGENT)
#                                        |
#                                   [synthesize] -> END
#
# Why two implementations?
#   * The stored proc reaches the agents via _snowflake.send_snow_api_request()
#     (no credentials, runs inside Snowflake). That's what the orchestrator
#     Cortex agent calls.
#   * THIS script uses langchain-snowflake's SnowflakeCortexAgent, the official
#     LangChain wrapper for the Cortex Agents REST API. It runs from your laptop
#     against the same child agents and is handy for local development / CI.
#
# Prereqs:
#   pip install -r requirements.txt
#   A Snow CLI connection named DEMO (key-pair auth) OR set env vars below.
#
# Run:
#   python local_langgraph_demo.py "Compare medical claim costs to pharmacy spend."
#   python local_langgraph_demo.py            # runs 3 built-in sample questions
# =============================================================================

import json
import operator
import os
import sys
from typing import Annotated, List, Optional, TypedDict

from snowflake.snowpark import Session

from langgraph.graph import END, START, StateGraph

DATABASE = "HEALTH_ANALYTICS"
SCHEMA = "ANALYTICS"
CLAIMS_AGENT = "LG_CLAIMS_ANALYST_AGENT"
PHARMACY_AGENT = "LG_PHARMACY_ANALYST_AGENT"
ROUTER_MODEL = "llama3.1-70b"
SYNTH_MODEL = "llama3.1-70b"


# --- Snowflake session (dual-mode: active session, else DEMO connection) ------
def get_session() -> Session:
    try:
        from snowflake.snowpark.context import get_active_session

        return get_active_session()
    except Exception:
        conn = os.getenv("SNOWFLAKE_CONNECTION_NAME", "DEMO")
        return Session.builder.config("connection_name", conn).create()


# --- langchain-snowflake child-agent wrappers ---------------------------------
def build_agents(session):
    """Return SnowflakeCortexAgent runnables for the two child agents."""
    from langchain_snowflake import SnowflakeCortexAgent

    claims = SnowflakeCortexAgent(
        name=CLAIMS_AGENT, database=DATABASE, schema=SCHEMA, session=session
    )
    pharmacy = SnowflakeCortexAgent(
        name=PHARMACY_AGENT, database=DATABASE, schema=SCHEMA, session=session
    )
    return claims, pharmacy


def _extract_text(resp) -> str:
    """SnowflakeCortexAgent.invoke returns a JSON string (per package docs).
    Pull the human-readable answer out of whatever shape comes back."""
    if resp is None:
        return ""
    obj = resp
    if isinstance(resp, str):
        try:
            obj = json.loads(resp)
        except Exception:
            return resp.strip()
    # Assistant turn as a list of content blocks: take the final text block(s).
    if isinstance(obj, list):
        texts = [
            b.get("text")
            for b in obj
            if isinstance(b, dict) and b.get("type") == "text" and b.get("text")
        ]
        if texts:
            return texts[-1].strip()
        return json.dumps(obj)[:2000]
    if isinstance(obj, dict):
        for key in ("output", "answer", "text", "response", "content", "message"):
            v = obj.get(key)
            if isinstance(v, str) and v.strip():
                return v.strip()
        # Cortex content-block shape: {"content":[{"type":"text","text":...}]}
        content = obj.get("content")
        if isinstance(content, list):
            texts = [
                c.get("text")
                for c in content
                if isinstance(c, dict) and c.get("type") == "text" and c.get("text")
            ]
            if texts:
                return "".join(texts).strip()
        return json.dumps(obj)[:2000]
    return str(obj)


# --- Cortex COMPLETE helper (routing + synthesis) -----------------------------
def complete(session, model, prompt) -> str:
    rows = session.sql(
        "SELECT SNOWFLAKE.CORTEX.COMPLETE(?, ?) AS R", params=[model, prompt]
    ).collect()
    return rows[0]["R"] if rows else ""


# --- LangGraph state ----------------------------------------------------------
class GState(TypedDict):
    question: str
    route: List[str]
    claims_answer: Optional[str]
    pharmacy_answer: Optional[str]
    final_answer: Optional[str]
    trace: Annotated[List[str], operator.add]


def keyword_route(q):
    ql = q.lower()
    claims_kw = [
        "claim",
        "provider",
        "doctor",
        "physician",
        "specialty",
        "diagnosis",
        "medical",
        "member",
        "plan",
        "region",
        "encounter",
    ]
    pharma_kw = [
        "drug",
        "pharmacy",
        "prescription",
        "rx",
        "medication",
        "generic",
        "brand",
        "dispense",
        "fill",
        "days supply",
        "therapeutic",
    ]
    route = []
    if any(k in ql for k in claims_kw):
        route.append("claims")
    if any(k in ql for k in pharma_kw):
        route.append("pharmacy")
    return route or ["claims", "pharmacy"]


def build_graph(session, claims_agent, pharmacy_agent):
    def router_node(state: GState):
        q = state["question"]
        prompt = (
            "You route a healthcare question to specialist agents. Respond with ONLY "
            'a JSON object: {"claims": <true|false>, "pharmacy": <true|false>}. '
            "claims=true for medical claims, costs, providers, specialties, diagnoses, "
            "members, plan types, regions. pharmacy=true for prescriptions, drug/pharmacy "
            "spend, drug names/classes, generic vs brand, days supply. Both may be true.\n\n"
            f"Question: {q}"
        )
        route = None
        try:
            raw = complete(session, ROUTER_MODEL, prompt)
            obj = json.loads(raw[raw.find("{") : raw.rfind("}") + 1])
            route = [k for k in ("claims", "pharmacy") if obj.get(k)]
        except Exception:
            route = None
        route = route or keyword_route(q)
        return {"route": route, "trace": [f"router -> {route}"]}

    def claims_node(state: GState):
        ans = _extract_text(claims_agent.invoke(state["question"]))
        return {"claims_answer": ans, "trace": [f"claims_node ({CLAIMS_AGENT})"]}

    def pharmacy_node(state: GState):
        ans = _extract_text(pharmacy_agent.invoke(state["question"]))
        return {"pharmacy_answer": ans, "trace": [f"pharmacy_node ({PHARMACY_AGENT})"]}

    def synthesize_node(state: GState):
        parts = []
        if state.get("claims_answer"):
            parts.append(("Medical claims analyst", state["claims_answer"]))
        if state.get("pharmacy_answer"):
            parts.append(("Pharmacy analyst", state["pharmacy_answer"]))
        if not parts:
            return {
                "final_answer": "No specialist produced an answer.",
                "trace": ["synthesize (empty)"],
            }
        if len(parts) == 1:
            return {"final_answer": parts[0][1], "trace": ["synthesize (passthrough)"]}
        combined = "\n\n".join(f"[{n}]\n{t}" for n, t in parts)
        prompt = (
            "Combine the specialist answers into one clear, concise response. Preserve "
            f"all numbers; do not invent data.\n\nQuestion: {state['question']}\n\n"
            f"{combined}\n\nCombined answer:"
        )
        try:
            final = complete(session, SYNTH_MODEL, prompt).strip()
        except Exception:
            final = combined
        return {"final_answer": final, "trace": ["synthesize (merged)"]}

    g = StateGraph(GState)
    g.add_node("router", router_node)
    g.add_node("claims", claims_node)
    g.add_node("pharmacy", pharmacy_node)
    g.add_node("synthesize", synthesize_node)
    g.add_edge(START, "router")
    g.add_conditional_edges(
        "router", lambda s: s["route"], {"claims": "claims", "pharmacy": "pharmacy"}
    )
    g.add_edge("claims", "synthesize")
    g.add_edge("pharmacy", "synthesize")
    g.add_edge("synthesize", END)
    return g.compile()


def run(question, app):
    state = app.invoke(
        {
            "question": question,
            "route": [],
            "claims_answer": None,
            "pharmacy_answer": None,
            "final_answer": None,
            "trace": [],
        }
    )
    print("\n" + "=" * 70)
    print(f"Q: {question}")
    print(f"route: {state['route']}")
    print(f"trace: {state['trace']}")
    print("-" * 70)
    print(state["final_answer"])
    print("=" * 70)


def main():
    session = get_session()
    claims_agent, pharmacy_agent = build_agents(session)
    app = build_graph(session, claims_agent, pharmacy_agent)

    if len(sys.argv) > 1:
        run(" ".join(sys.argv[1:]), app)
    else:
        for q in [
            "What were the total medical claim costs by provider? List the top 3.",
            "Which drug classes had the highest pharmacy spend? Top 3.",
            "Compare total medical claim costs to total pharmacy spend, and name the top provider by cost.",
        ]:
            run(q, app)


if __name__ == "__main__":
    main()
