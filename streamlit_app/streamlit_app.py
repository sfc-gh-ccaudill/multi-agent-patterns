"""
Multi-Agent Orchestration on Snowflake — interactive demo + observability.

Three ways one Cortex Agent can orchestrate others, side by side:
  - LangGraph        : orchestrator -> proc runs a LangGraph StateGraph -> child agents
  - Stored Procedure : orchestrator -> generic tool -> bridge proc -> child agent
  - MCP Server       : orchestrator -> managed MCP server (CORTEX_AGENT_RUN) -> child agent

Tabs:
  1) How it works  — architecture diagrams + comparison of the three designs
  2) Run it        — pick one orchestrator, ask a question, watch the thought
                     process, and see the execution graph for that run
  3) History       — pick a past run to see its execution graph + answer + trace

Deployed as Streamlit in Snowflake (warehouse runtime). Uses only pre-installed
packages (streamlit, pandas) so no external access integration is needed.
"""

import json
import time

import pandas as pd
import streamlit as st
from snowflake.snowpark.context import get_active_session

# ---------------------------------------------------------------------------
SF_BLUE = "#29B5E8"
SF_DARK = "#11567F"
DB, SCHEMA = "HEALTH_ANALYTICS", "ANALYTICS"

APPROACHES = {
    "LangGraph": {
        "agent": "LG_ORCHESTRATOR_AGENT",
        "demo": "langgraph",
        "color": "#29B5E8",
        "tagline": "Graph-based orchestration: a StateGraph routes to one or both child agents.",
    },
    "Stored Procedure": {
        "agent": "ORCHESTRATOR_AGENT",
        "demo": "stored_procedure",
        "color": "#7D44CF",
        "tagline": "A generic tool runs a Python bridge proc that calls the child agent's REST endpoint.",
    },
    "MCP Server": {
        "agent": "MCP_ORCHESTRATOR_AGENT",
        "demo": "mcp",
        "color": "#28A745",
        "tagline": "A Snowflake-managed MCP server exposes the child agent as a CORTEX_AGENT_RUN tool.",
    },
}

PRESET_QUESTIONS = [
    "What were the total medical claim costs by provider? List the top 3.",
    "Which drug classes had the highest pharmacy spend? Top 3.",
    "Compare total medical claim costs to total pharmacy spend, and name the top provider by cost.",
    "Which 3 drugs had the highest total pharmacy spend?",
]

# Per-demo topology — used to build the live execution graph straight from a run's
# own result (no observability ingest lag). For langgraph the children come from
# the proc's node_events; for stored_procedure / mcp the orchestrator LLM routes,
# so the children that fired are derived from the run's tools_invoked (see
# children_from_tools) — one specialist, the other, or BOTH (fan-out).
TOOL_BY_DEMO = {
    "langgraph": "run_langgraph_workflow",
    "stored_procedure": "bridge procs",
    "mcp": "mcp:CLAIMS_MCP",
}

# Map a fired tool name -> the child agent it delegates to, per demo. MCP tool
# names are server-prefixed (e.g. "claims_mcp_ask_pharmacy_analyst"), so test for
# "pharmacy" before "claims" (the server prefix "claims_mcp" contains "claims").
CHILD_AGENT_BY_DEMO = {
    "stored_procedure": {"claims": "CLAIMS_ANALYST_AGENT", "pharmacy": "PHARMACY_ANALYST_AGENT"},
    "mcp": {"claims": "MCP_CLAIMS_ANALYST_AGENT", "pharmacy": "MCP_PHARMACY_ANALYST_AGENT"},
}


def children_from_tools(demo: str, tools_invoked: list) -> list:
    """Derive which child agent(s) fired from the orchestrator's tools_invoked.
    Returns child agent names in a stable claims-then-pharmacy order."""
    mapping = CHILD_AGENT_BY_DEMO.get(demo, {})
    fired = {"claims": False, "pharmacy": False}
    for t in tools_invoked or []:
        name = (t.get("name") or "").lower()
        if "pharmacy" in name:
            fired["pharmacy"] = True
        elif "claims" in name:
            fired["claims"] = True
    out = []
    for domain in ("claims", "pharmacy"):
        if fired[domain] and mapping.get(domain):
            out.append(mapping[domain])
    return out

st.set_page_config(page_title="Multi-Agent Orchestration on Snowflake",
                   page_icon="🤖", layout="wide")
session = get_active_session()


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
@st.cache_data(ttl=30, show_spinner=False)
def run_df(sql: str) -> pd.DataFrame:
    return session.sql(sql).to_pandas()


def invoke_orchestrator(agent: str, question: str) -> dict:
    row = session.sql(
        f"CALL {DB}.{SCHEMA}.INVOKE_ORCHESTRATOR(?, ?)", params=[agent, question]
    ).collect()
    try:
        return json.loads(row[0][0])
    except Exception:
        return {"answer": str(row[0][0]), "tools_invoked": [], "elapsed_ms": None, "status": "parse_error"}


def header():
    st.markdown(
        f"<h1 style='color:{SF_DARK};margin-bottom:0'>Multi-Agent Orchestration on Snowflake</h1>"
        f"<p style='color:{SF_BLUE};font-size:1.1rem;margin-top:4px'>"
        "One Cortex Agent orchestrating others — three patterns, one observability layer.</p>",
        unsafe_allow_html=True,
    )


# ---------------------------------------------------------------------------
# Tab 1 — How it works
# ---------------------------------------------------------------------------
def diagram_langgraph() -> str:
    return f"""
digraph {{
  rankdir=LR; bgcolor="transparent";
  node [style=filled, fontname="Inter", fontcolor=white, color="{SF_BLUE}", shape=box];
  user [label="User", color="{SF_DARK}"];
  orch [label="LG_ORCHESTRATOR_AGENT"];
  proc [label="RUN_LANGGRAPH_WORKFLOW\\n(StateGraph)", shape=component];
  claims [label="LG_CLAIMS_ANALYST_AGENT"];
  pharm  [label="LG_PHARMACY_ANALYST_AGENT"];
  sv [label="MEMBER_CLAIMS_SV", shape=cylinder, color="{SF_DARK}"];
  user -> orch -> proc;
  proc -> claims [label="route"];
  proc -> pharm [label="route"];
  claims -> sv; pharm -> sv;
}}"""


def diagram_storedproc() -> str:
    return f"""
digraph {{
  rankdir=LR; bgcolor="transparent";
  node [style=filled, fontname="Inter", fontcolor=white, color="#7D44CF", shape=box];
  user [label="User", color="{SF_DARK}"];
  orch [label="ORCHESTRATOR_AGENT\\n(LLM routes)"];
  pc [label="CALL_CLAIMS_AGENT\\n(bridge proc)", shape=component];
  pp [label="CALL_PHARMACY_AGENT\\n(bridge proc)", shape=component];
  claims [label="CLAIMS_ANALYST_AGENT"];
  pharm  [label="PHARMACY_ANALYST_AGENT"];
  sv [label="MEMBER_CLAIMS_SV", shape=cylinder, color="{SF_DARK}"];
  user -> orch;
  orch -> pc [label="ask_claims_analyst"];
  orch -> pp [label="ask_pharmacy_analyst"];
  pc -> claims [label="REST :run"];
  pp -> pharm [label="REST :run"];
  claims -> sv; pharm -> sv;
}}"""


def diagram_mcp() -> str:
    return f"""
digraph {{
  rankdir=LR; bgcolor="transparent";
  node [style=filled, fontname="Inter", fontcolor=white, color="#28A745", shape=box];
  user [label="User", color="{SF_DARK}"];
  orch [label="MCP_ORCHESTRATOR_AGENT\\n(LLM routes)"];
  mcp [label="CLAIMS_MCP\\n(managed MCP server)", shape=component];
  claims [label="MCP_CLAIMS_ANALYST_AGENT"];
  pharm  [label="MCP_PHARMACY_ANALYST_AGENT"];
  sv [label="MEMBER_CLAIMS_SV", shape=cylinder, color="{SF_DARK}"];
  user -> orch -> mcp [label="mcp_servers"];
  mcp -> claims [label="ask_claims_analyst"];
  mcp -> pharm [label="ask_pharmacy_analyst"];
  claims -> sv; pharm -> sv;
}}"""


# ---------------------------------------------------------------------------
# Dynamic per-run execution graph (built from real observability traces)
# ---------------------------------------------------------------------------
def _esc(s) -> str:
    """Escape a label for a DOT string."""
    return str(s).replace('"', "'").replace("\n", " ").strip()


@st.cache_data(ttl=30, show_spinner=False)
def fetch_children(trace_id: str) -> pd.DataFrame:
    """Child agent runs correlated to an orchestrator run (same demo, overlapping
    time window). Child agents are traced separately, so we join on time."""
    return run_df(f"""
        SELECT c.AGENT_NAME, c.DURATION_MS, c.SQL_EXECUTIONS, c.TRACE_ID, c.STARTED_AT
        FROM {DB}.{SCHEMA}.AGENT_ORCH_RUNS o
        JOIN {DB}.{SCHEMA}.AGENT_ORCH_RUNS c
          ON c.DEMO = o.DEMO AND c.ROLE = 'child'
         AND c.STARTED_AT BETWEEN o.STARTED_AT AND DATEADD('second', 5, o.ENDED_AT)
        WHERE o.TRACE_ID = '{trace_id}'
        ORDER BY c.STARTED_AT
    """)


def _parse_node_events(tool_results):
    """LangGraph proc returns JSON with route + per-node timing in TOOL_RESULTS."""
    if not tool_results:
        return None, None
    try:
        payload = json.loads(tool_results)
    except Exception:
        return None, None
    events = {}
    router = None
    for ev in payload.get("node_events", []) or []:
        if ev.get("node") == "router":
            router = ev
        elif ev.get("agent"):
            events[ev["agent"]] = ev
    return router, events


def execution_graph_dot(run: dict, children: pd.DataFrame, color: str) -> str:
    """Reconstruct the graph that actually executed for one orchestrator run:
    User -> orchestrator -> tool -> child agent(s) -> semantic view. LangGraph
    runs additionally get a router/synthesize overlay from node_events."""
    demo = run.get("DEMO")
    orch = run.get("AGENT_NAME") or "orchestrator"
    tool = run.get("TOOL_INVOKED") or "(tool)"
    planning = run.get("TOOL_SELECTED") or ""
    plabel = _esc(planning).strip("[]").replace("'", "") or "invoke"

    if demo == "langgraph":
        tool_label = f"{tool}\\n(LangGraph StateGraph)"
    elif demo == "mcp":
        srv = tool.split(":", 1)[1] if ":" in str(tool) else tool
        tool_label = f"{srv}\\n(managed MCP server)"
    else:
        tool_label = "stored-procedure bridges\\n(orchestrator routes)"

    router, ev_by_agent = _parse_node_events(run.get("TOOL_RESULTS"))

    L = [
        "digraph {",
        '  rankdir=LR; bgcolor="transparent"; pad=0.2; nodesep=0.35; ranksep=0.55;',
        f'  node [style=filled, fontname="Inter", fontcolor=white, color="{color}", shape=box];',
        '  edge [fontname="Inter", fontsize=10, color="#9AA0A6", fontcolor="#5F6368"];',
        f'  user [label="User", color="{SF_DARK}"];',
        f'  orch [label="{_esc(orch)}", color="{color}"];',
        f'  tool [label="{tool_label}", shape=component, color="{color}"];',
        f'  sv [label="MEMBER_CLAIMS_SV", shape=cylinder, color="{SF_DARK}"];',
        "  user -> orch;",
        f'  orch -> tool [label="{plabel}"];',
    ]

    if demo == "langgraph":
        rlabel = "router"
        if router and router.get("ms") is not None:
            rlabel = f"router\\n{router['ms']} ms"
        L.append(f'  router [label="{rlabel}", shape=diamond, color="{color}"];')
        L.append("  tool -> router;")

    child_ids = []
    if children is not None and not children.empty:
        for i, ch in enumerate(children.itertuples()):
            cid = f"child{i}"
            cname = ch.AGENT_NAME
            secs = f"\\n{ch.DURATION_MS / 1000:.1f} s" if pd.notna(ch.DURATION_MS) else ""
            L.append(f'  {cid} [label="{_esc(cname)}{secs}", color="{color}"];')
            child_ids.append(cid)
            if demo == "langgraph":
                ev = (ev_by_agent or {}).get(cname, {})
                route_word = ev.get("node") or "route"
                L.append(f'  router -> {cid} [label="{_esc(route_word)}"];')
            else:
                L.append(f"  tool -> {cid};")
            L.append(f'  {cid} -> sv [label="system_execute_sql"];')

    if demo == "langgraph" and child_ids:
        L.append(f'  synth [label="synthesize", shape=box, color="{color}", style="filled,dashed"];')
        for cid in child_ids:
            L.append(f"  {cid} -> synth;")
        L.append('  synth -> orch [style=dashed, label="answer"];')

    if not child_ids:
        L.append('  note [label="child agent not captured yet\\n(allow a few seconds for ingest)", '
                 'shape=note, color="#BDC1C6", fontcolor="#5F6368", fillcolor="#F1F3F4"];')
        L.append("  tool -> note [style=dotted];")

    L.append("}")
    return "\n".join(L)


def _node_events_payload(result: dict):
    """The langgraph proc result carries route + per-node timing; find it."""
    for tr in result.get("tool_results") or []:
        if isinstance(tr, dict) and tr.get("node_events"):
            return tr
    return None


def result_to_run_and_children(agent: str, demo: str, result: dict):
    """Turn a live INVOKE_ORCHESTRATOR result into the (run_row, children_df)
    inputs that execution_graph_dot already understands — so the live graph and
    the History graph share one renderer. Children come from the run itself."""
    ne = _node_events_payload(result)
    children = []
    tool_results_str = None
    if demo == "langgraph" and ne:
        for ev in ne.get("node_events", []) or []:
            if ev.get("agent"):
                children.append({"AGENT_NAME": ev["agent"], "DURATION_MS": ev.get("ms")})
        tool_results_str = json.dumps(ne)
    else:
        # stored_procedure / mcp: the orchestrator LLM routes, so the child(ren)
        # that fired come straight from the run's tools_invoked (1 or 2).
        for cname in children_from_tools(demo, result.get("tools_invoked")):
            children.append({"AGENT_NAME": cname, "DURATION_MS": None})

    run_row = {
        "DEMO": demo,
        "AGENT_NAME": agent,
        "TOOL_INVOKED": TOOL_BY_DEMO.get(demo),
        "TOOL_SELECTED": TOOL_BY_DEMO.get(demo),
        "TOOL_RESULTS": tool_results_str,
        "DURATION_MS": result.get("elapsed_ms"),
    }
    children_df = (pd.DataFrame(children) if children
                   else pd.DataFrame(columns=["AGENT_NAME", "DURATION_MS"]))
    return run_row, children_df


def build_timeline(meta: dict, result: dict) -> list:
    """Compose a human-readable 'thought process' from a completed run. Grounded
    in the real result (tools fired, langgraph route/node_events, model thinking)."""
    demo = meta["demo"]
    steps = [f"**Planning** — `{meta['agent']}` received the question and selected a tool."]

    think = (result.get("thinking") or "").strip()
    if think:
        snip = think[:200] + ("…" if len(think) > 200 else "")
        steps.append(f"**Reasoning** — {snip}")

    tool_names = ", ".join(t.get("name") or "?" for t in (result.get("tools_invoked") or [])) or "—"
    ne = _node_events_payload(result)

    if demo == "langgraph":
        steps.append("**Tool** — delegating to `run_langgraph_workflow` (LangGraph StateGraph).")
        if ne:
            route = ", ".join(ne.get("route") or []) or "—"
            steps.append(f"**Router** — chose **{route}** ({ne.get('router_method', '?')}).")
            for ev in ne.get("node_events", []) or []:
                if ev.get("agent"):
                    ms = ev.get("ms")
                    secs = f" ({ms / 1000:.1f}s)" if ms else ""
                    steps.append(f"**Child** — `{ev['agent']}` ran over MEMBER_CLAIMS_SV{secs}.")
            steps.append("**Synthesize** — merged the specialist answer(s) into one response.")
    elif demo == "mcp":
        steps.append(f"**Tool** — calling the `CLAIMS_MCP` managed MCP server (tool(s): `{tool_names}`).")
        fired = children_from_tools(demo, result.get("tools_invoked"))
        if len(fired) > 1:
            steps.append(f"**Children** — fan-out to {', '.join(f'`{c}`' for c in fired)} over MEMBER_CLAIMS_SV.")
        elif fired:
            steps.append(f"**Child** — `{fired[0]}` answered over MEMBER_CLAIMS_SV.")
        else:
            steps.append("**Child** — specialist agent answered over MEMBER_CLAIMS_SV.")
    else:
        steps.append(f"**Tool(s)** — calling the bridge proc(s) via tool(s) `{tool_names}`.")
        fired = children_from_tools(demo, result.get("tools_invoked"))
        if len(fired) > 1:
            steps.append(f"**Children** — fan-out to {', '.join(f'`{c}`' for c in fired)} over MEMBER_CLAIMS_SV.")
        elif fired:
            steps.append(f"**Child** — `{fired[0]}` answered over MEMBER_CLAIMS_SV.")
        else:
            steps.append("**Child** — specialist agent answered over MEMBER_CLAIMS_SV.")

    steps.append("**Answer** — final response ready.")
    return steps


def reveal_timeline(placeholder, steps: list, title: str = "Thought process"):
    """Progressively reveal the timeline into one placeholder (SiS has no
    st.write_stream); the full list remains rendered at the end."""
    shown = []
    for s in steps:
        shown.append(s)
        body = "\n".join(f"{i + 1}. {line}" for i, line in enumerate(shown))
        placeholder.markdown(f"**{title}**\n\n{body}")
        time.sleep(0.4)


def tab_how_it_works():
    st.subheader("Three ways to orchestrate agents")
    st.markdown(
        "All three patterns answer the same healthcare questions over the same "
        f"`{DB}.{SCHEMA}.MEMBER_CLAIMS_SV` semantic view. What differs is **how the "
        "orchestrator reaches the specialist (child) agents**."
    )

    cmp = pd.DataFrame(
        {
            "Approach": ["LangGraph", "Stored Procedure", "MCP Server"],
            "Call path": [
                "orchestrator → proc (LangGraph StateGraph) → child agents",
                "orchestrator → 2 generic tools → bridge procs → child agents",
                "orchestrator → managed MCP server (2 CORTEX_AGENT_RUN tools) → child agents",
            ],
            "Glue code": ["Python graph (router/fan-out/synthesize)", "Python bridge procs", "None (declarative metadata)"],
            "Routing decision": ["Python StateGraph router", "Orchestrator LLM", "Orchestrator LLM"],
            "Child agents": ["Claims + Pharmacy specialists", "Claims + Pharmacy specialists", "Claims + Pharmacy specialists"],
            "Best for": ["Complex workflows, branching, explicit fan-out", "Custom logic / response shaping", "Reusable, standardized tools for many callers"],
            "Tool span (observability)": ["ToolCall-run_langgraph_workflow", "ToolCall-ask_claims_analyst / ask_pharmacy_analyst", "ServerMCPTool_CLAIMS_MCP"],
        }
    )
    st.dataframe(cmp, use_container_width=True)
    st.caption("All three use the **same two domain-split child agents** over the same "
               "semantic view. The only real difference is **where routing happens** and "
               "**how the orchestrator reaches the children**.")

    for name, dot in [("LangGraph", diagram_langgraph()),
                      ("Stored Procedure", diagram_storedproc()),
                      ("MCP Server", diagram_mcp())]:
        meta = APPROACHES[name]
        st.markdown(f"#### {name}")
        st.caption(meta["tagline"])
        st.graphviz_chart(dot, use_container_width=True)


# ---------------------------------------------------------------------------
# Tab 2 — Run it
# ---------------------------------------------------------------------------
def tab_run_it():
    st.subheader("Run an orchestrator")
    st.caption("Pick one orchestrator, ask a question, and watch the thought process. "
               "The execution graph on the right shows exactly what fired for this run.")

    c_pick, c_q = st.columns([2, 3])
    with c_pick:
        name = st.selectbox("Orchestrator", list(APPROACHES.keys()))
        meta = APPROACHES[name]
        st.markdown(f"<span style='color:{meta['color']};font-weight:600'>{meta['agent']}</span>",
                    unsafe_allow_html=True)
        st.caption(meta["tagline"])
    with c_q:
        preset = st.selectbox("Preset question", PRESET_QUESTIONS, index=2)
        question = st.text_area("Question", value=preset, height=80)

    if st.button("Run", type="primary", disabled=not question):
        left, right = st.columns([3, 2])
        with left:
            timeline = st.empty()
            timeline.markdown(f"**Thought process**\n\n_Running `{meta['agent']}`…_")
            with st.spinner(f"Running {name}…"):
                res = invoke_orchestrator(meta["agent"], question)
            reveal_timeline(timeline, build_timeline(meta, res))

            st.markdown("#### Answer")
            if res.get("status") != "ok":
                st.error(res.get("status"))
            st.markdown(res.get("answer") or "_(no answer)_")
        with right:
            st.markdown("#### Execution graph")
            run_row, children_df = result_to_run_and_children(meta["agent"], meta["demo"], res)
            st.graphviz_chart(execution_graph_dot(run_row, children_df, meta["color"]),
                              use_container_width=True)
            secs = (res.get("elapsed_ms") or 0) / 1000
            st.metric("Latency", f"{secs:.1f}s")
            tools = ", ".join(t.get("name") or "?" for t in res.get("tools_invoked") or []) or "—"
            st.markdown(f"**Tool invoked:** `{tools}`")
            st.caption("See the **History** tab for the trace-sourced view of this run.")


# ---------------------------------------------------------------------------
# Tab 3 — History
# ---------------------------------------------------------------------------
def tab_history():
    st.subheader("Run history")
    st.caption("Every orchestrator run, sourced from Cortex AI Observability "
               "(SNOWFLAKE.LOCAL.AI_OBSERVABILITY_EVENTS) via the shared AGENT_ORCH_* views — "
               "zero instrumentation. Pick a run to see its execution graph and details.")
    if st.button("↻ Refresh"):
        st.cache_data.clear()

    try:
        runs = run_df(f"""
            SELECT DEMO, AGENT_NAME, QUESTION, TOOL_SELECTED, TOOL_INVOKED,
                   SQL_EXECUTIONS, DURATION_MS, STARTED_AT, TRACE_ID,
                   ANSWER, TOOL_RESULTS
            FROM {DB}.{SCHEMA}.AGENT_ORCH_RUNS
            WHERE ROLE='orchestrator' AND DEMO<>'other'
            ORDER BY STARTED_AT DESC LIMIT 200
        """)
    except Exception as e:
        st.error(f"Could not read AGENT_ORCH_RUNS: {e}")
        return

    if runs.empty:
        st.warning("No orchestrator runs captured yet. Run a question in the **Run it** tab, "
                   "then refresh (allow a few seconds for AI Observability to ingest).")
        return

    pick = st.selectbox(
        "Select a run",
        list(runs["TRACE_ID"]),
        format_func=lambda tid: (
            lambda r: f"{r.STARTED_AT:%Y-%m-%d %H:%M} · {r.DEMO} · {str(r.QUESTION)[:60]}"
        )(runs[runs["TRACE_ID"] == tid].iloc[0]),
    )
    if not pick:
        return

    run_row = runs[runs["TRACE_ID"] == pick].iloc[0].to_dict()
    color = next((m["color"] for m in APPROACHES.values()
                  if m["demo"] == run_row.get("DEMO")), SF_BLUE)

    try:
        children = fetch_children(pick)
    except Exception as e:
        children = pd.DataFrame()
        st.warning(f"Could not correlate child agents: {e}")

    m1, m2, m3 = st.columns(3)
    m1.metric("Approach", run_row.get("DEMO") or "—")
    m2.metric("Child agents", 0 if children is None or children.empty else len(children))
    secs = run_row.get("DURATION_MS")
    m3.metric("Latency", f"{secs/1000:.1f}s" if pd.notna(secs) else "—")

    st.markdown("#### Execution graph")
    st.caption("Reconstructed from the trace: tool the orchestrator invoked, child agent(s) that "
               "ran (correlated by time), and the semantic view they queried.")
    st.graphviz_chart(execution_graph_dot(run_row, children, color), use_container_width=True)

    st.markdown(f"**Question:** {run_row.get('QUESTION') or '—'}")
    ans = run_row.get("ANSWER")
    with st.expander("Final answer from this run", expanded=bool(ans)):
        st.markdown(str(ans) if ans else "_(no answer captured)_")

    with st.expander("Raw span-by-span trace"):
        try:
            steps = run_df(f"""
                SELECT TS, SPAN_NAME, PLANNING_TOOL_SELECTED, TOOLCALL_NAME
                FROM {DB}.{SCHEMA}.AGENT_ORCH_STEPS
                WHERE TRACE_ID = '{pick}'
                ORDER BY TS
            """)
            st.dataframe(steps, use_container_width=True)
        except Exception as e:
            st.error(f"Could not read steps: {e}")

    with st.expander("Token / credit cost per approach (ACCOUNT_USAGE — higher latency)"):
        try:
            cost = run_df(f"""
                SELECT DEMO, ROLE, COUNT(*) AS RUNS, SUM(TOKENS) AS TOKENS,
                       ROUND(SUM(TOKEN_CREDITS),4) AS CREDITS
                FROM {DB}.{SCHEMA}.AGENT_ORCH_COST
                WHERE DEMO<>'other'
                GROUP BY 1,2 ORDER BY DEMO, ROLE
            """)
            st.dataframe(cost, use_container_width=True)
        except Exception as e:
            st.info(f"Cost view unavailable for this role: {e}")


# ---------------------------------------------------------------------------
header()
t1, t2, t3 = st.tabs(["How it works", "Run it", "History"])
with t1:
    tab_how_it_works()
with t2:
    tab_run_it()
with t3:
    tab_history()
