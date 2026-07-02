# LangGraph Orchestrating Cortex Agents

A working demo of **LangGraph performing multi-agent orchestration where each
graph node is a Snowflake Cortex Agent**. A top-level **Cortex orchestrator
agent** calls a **stored procedure** that runs a **LangGraph `StateGraph`**; the
graph routes the question to one or both **child Cortex agents** (the graph
nodes) and synthesizes a single answer.

All objects live in `HEALTH_ANALYTICS.ANALYTICS` and are grounded on the existing
`MEMBER_CLAIMS_SV` semantic view (members / medical claims / pharmacy / providers).

> Sibling demo: `../stored_procedure` shows the simpler agent-to-agent pattern
> (one agent calls one other agent via a proc). **This** demo adds LangGraph in
> the middle so the orchestration logic — routing, fan-out, and synthesis —
> lives in a real graph with Cortex agents as nodes.

## Architecture

```
 LG_ORCHESTRATOR_AGENT  (Cortex agent the user talks to)
   │  custom "generic" tool: run_langgraph_workflow(question)
   ▼
 RUN_LANGGRAPH_WORKFLOW(question)        -- Python stored proc, imports langgraph
   │
   │   LangGraph StateGraph:
   │            START
   │              │
   │           [router]                  ← Cortex COMPLETE classifies the question
   │           /      \                     (keyword fallback)
   │   [claims_node]  [pharmacy_node]    ← each node calls a CHILD CORTEX AGENT
   │      │   via _snowflake.send_snow_api_request(.../agents/<AGENT>:run)
   │      ▼              ▼
   │  LG_CLAIMS_ANALYST_AGENT  LG_PHARMACY_ANALYST_AGENT  ← Cortex Analyst agents over MEMBER_CLAIMS_SV
   │           \      /
   │          [synthesize]               ← merges branch answers (Cortex COMPLETE)
   │              │
   │             END
   ▼
 JSON: { run_id, answer, route, router_method, trace, node_events, claims_answer, pharmacy_answer }
```

The router may pick **one** branch (claims *or* pharmacy) or **both** (fan-out,
then merge). The `trace` field in the result shows exactly which nodes ran.

## The three agents

| Agent | Role | Grounding |
|---|---|---|
| `LG_ORCHESTRATOR_AGENT` | **Orchestrator** (outer). No data access; delegates everything to the LangGraph workflow tool. | — |
| `LG_CLAIMS_ANALYST_AGENT` | **Child node**: medical claims, costs, providers, specialties, diagnoses, members. | `MEMBER_CLAIMS_SV` |
| `LG_PHARMACY_ANALYST_AGENT` | **Child node**: prescriptions, drug spend, drug classes, generics, days supply. | `MEMBER_CLAIMS_SV` |

Both child agents are grounded on the same semantic view but scoped to different
domains, so the LangGraph router has a real routing decision to make.

## Why a stored procedure runs LangGraph

`langgraph` (1.2.x) and `langchain-snowflake` (0.2.x) are both in the **Snowflake
Anaconda channel**, so the graph runs *inside* Snowflake — no external packaging,
no container. A Cortex agent can only call Snowflake-callable tools, so the
LangGraph script is wrapped as a `PROCEDURE` and exposed to the orchestrator as a
`generic` tool.

### How the nodes reach the child agents — no credentials

Each graph node calls its child agent's REST `:run` endpoint with Snowflake's
built-in **`_snowflake.send_snow_api_request()`**, which runs on the caller's
session *internally* — **no PAT, no SECRET, no external access integration**, and
**not** subject to the account's IP network policy. (This account enforces
`ACCOUNT_VPN_POLICY_SE`, which blocks the PAT + EAI egress path; `send_snow_api_request`
sidesteps it entirely.) RBAC on the child agents and `MEMBER_CLAIMS_SV` still
applies automatically.

## Files (run in order)

| File | Purpose |
|---|---|
| `setup.sql` | One-shot deploy: sets context and sources 01→03. |
| `01_child_agents.sql` | Creates `LG_CLAIMS_ANALYST_AGENT` + `LG_PHARMACY_ANALYST_AGENT` (the graph nodes). **(required)** |
| `02_langgraph_proc.sql` | Creates `RUN_LANGGRAPH_WORKFLOW` — the LangGraph `StateGraph`. **(required)** |
| `03_orchestrator_agent.sql` | Creates `LG_ORCHESTRATOR_AGENT` with the custom tool bound to the proc. **(required)** |
| `04_test.sql` | Direct proc calls (shows route + trace) + orchestrator delegation test. |
| `05_observability.sql` | Routing telemetry: `LG_WORKFLOW_RUNS` table DDL, `LG_WORKFLOW_NODE_EVENTS_V` view, and demo queries showing which subagent fired. |
| `local_langgraph_demo.py` | Runs the **same graph locally** using the `langchain-snowflake` `SnowflakeCortexAgent` wrapper. |
| `requirements.txt` | Deps for the local runner. |
| `teardown.sql` | Drops everything this demo created. |

## Deploy

Build the shared dataset first (`../data/setup_data.sql`), then run the numbered
files in order — in Snowsight, in Cortex Code, or with the Snowflake CLI:

```bash
snow sql -c <your_connection> -f 01_child_agents.sql
snow sql -c <your_connection> -f 02_langgraph_proc.sql
snow sql -c <your_connection> -f 03_orchestrator_agent.sql
snow sql -c <your_connection> -f 05_observability.sql   # routing telemetry
snow sql -c <your_connection> -f 04_test.sql            # optional: exercise it
```

In SnowSQL you can one-shot it with `!source setup.sql`.

## Test

**Direct proc** (the JSON shows which nodes the graph ran):

```sql
CALL RUN_LANGGRAPH_WORKFLOW('What were the total medical claim costs by provider? List the top 3.');
-- route: ["claims"]                     → single node, synthesize passthrough

CALL RUN_LANGGRAPH_WORKFLOW('Which drug classes had the highest pharmacy spend? Top 3.');
-- route: ["pharmacy"]                    → single node

CALL RUN_LANGGRAPH_WORKFLOW('Compare total medical claim costs to total pharmacy spend, and name the top provider by cost.');
-- route: ["claims","pharmacy"]           → fan-out to BOTH nodes, then merge
```

**Orchestrator agent** (end-to-end delegation) — the simplest way is to open
`LG_ORCHESTRATOR_AGENT` in Snowsight (**AI & ML » Agents**) or Snowflake
Intelligence and ask a question. To drive it programmatically, post to the
orchestrator's `:run` endpoint (see the `_TEST_ORCHESTRATOR` helper in
`../stored_procedure/05_test.sql`), or use the Cortex Code `cortex-agent` skill's
`test_agent.py` script if you have it installed.

### Example results

> Figures depend on your (randomly generated) data — the shape is what matters,
> not the exact dollars.

```
-- Direct proc, combined route:
route:  ["claims","pharmacy"]
trace:  router -> ['claims','pharmacy'] | claims_node (LG_CLAIMS_ANALYST_AGENT)
        | pharmacy_node (LG_PHARMACY_ANALYST_AGENT) | synthesize (merged)
answer: Total medical claim cost vs total pharmacy spend, combined total, and the
        top provider by cost — merged into one response.

-- Orchestrator agent: invokes run_langgraph_workflow → proc → graph → both
--   child agents → merged answer, and reports "Consulted: claims, pharmacy".
```

## Observability — which subagent was invoked?

Every run of `RUN_LANGGRAPH_WORKFLOW` logs one row to
`HEALTH_ANALYTICS.ANALYTICS.LG_WORKFLOW_RUNS` capturing the router decision, which
child agents were invoked, per-node timing, and the answers. This is **ground-truth
routing telemetry captured in the proc** — deterministic and immediate.

> **Design choice:** we log inside the proc rather than reconstructing routing from
> Cortex agent event/telemetry tables. The proc already *computes* the routing
> decision, so it's the source of truth; event tables are async, need per-agent
> telemetry config, and can't cleanly attribute the nested `send_snow_api_request`
> child calls back to one orchestration run. Use event-table telemetry for
> production-grade, agent-internal tracing; use this table to demo routing.

The proc creates the table on first run; `05_observability.sql` defines the
`LG_WORKFLOW_NODE_EVENTS_V` view and the demo queries:

```sql
-- Which subagents fired per run + router decision + latency
SELECT RUN_TS, QUESTION, ROUTE, ROUTER_METHOD, CLAIMS_INVOKED, PHARMACY_INVOKED, TOTAL_MS
FROM LG_WORKFLOW_RUNS ORDER BY RUN_TS DESC;

-- Node-by-node trace of the latest run (the graph nodes, in order)
SELECT NODE_SEQ, NODE, AGENT, ROUTER_METHOD, SYNTH_MODE, STATUS, NODE_MS
FROM LG_WORKFLOW_NODE_EVENTS_V
WHERE RUN_ID = (SELECT RUN_ID FROM LG_WORKFLOW_RUNS ORDER BY RUN_TS DESC LIMIT 1)
ORDER BY NODE_SEQ;
```

Example node-by-node trace for a combined-route run (timings vary):

```
NODE_SEQ | NODE       | AGENT             | ROUTER_METHOD | SYNTH_MODE | STATUS | NODE_MS
0        | router     |                   | llm           |            | ok     | 2627
1        | claims     | LG_CLAIMS_ANALYST_AGENT   |               |            | ok     | 17832
2        | pharmacy   | LG_PHARMACY_ANALYST_AGENT |               |            | ok     | 20066
3        | synthesize |                   |               | merged     | ok     | 4701
```

The proc's return JSON also carries `run_id`, `router_method`, and `node_events`,
so a single call is self-documenting without a follow-up query.

> **Cross-demo view:** for observability that is *consistent* with the sibling
> `stored_procedure` and `mcp` demos, see [`../observability`](../observability) —
> a shared `AGENT_ORCH_RUNS` view (built on Cortex AI Observability, no setup) where
> this demo shows `TOOL_INVOKED = 'run_langgraph_workflow'`. Use `LG_WORKFLOW_RUNS`
> (this demo) for graph-native internals; use the shared view for the agent-level,
> all-demos picture.

## Local runner — the `langchain-snowflake` wrapper

`local_langgraph_demo.py` runs the **identical graph topology** from your laptop,
but the nodes call the child agents through LangChain's official
`SnowflakeCortexAgent` wrapper instead of `send_snow_api_request`. Useful for
local development / CI.

```bash
cd langgraph
python -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
python local_langgraph_demo.py            # 3 built-in sample questions
python local_langgraph_demo.py "Which drug classes had the highest pharmacy spend?"
```

The runner is dual-mode: it uses an active Snowpark session if present, otherwise
the `SNOWFLAKE_CONNECTION_NAME` env var (default `DEMO`). Verified working against
`LG_CLAIMS_ANALYST_AGENT` / `LG_PHARMACY_ANALYST_AGENT`.

> Note: the **stored-proc** path (`send_snow_api_request`) is what the
> orchestrator agent uses and is the credential-free, network-policy-immune
> option. The local `SnowflakeCortexAgent` path is a normal external REST client
> (your laptop's IP must be permitted by any account network policy).

## Two ways to reach a child agent — when to use which

| Mechanism | Where it runs | Credentials | Network policy |
|---|---|---|---|
| `_snowflake.send_snow_api_request()` | inside the stored proc | none (session) | not subject to it |
| `langchain-snowflake` `SnowflakeCortexAgent` | external client (laptop/CI) | connection / PAT / key-pair | egress IP must be allowed |

## Teardown

```sql
-- runs DROP AGENT / DROP PROCEDURE for all LG_* objects; leaves MEMBER_CLAIMS_SV intact
-- snow sql -c DEMO -f teardown.sql
```

## Prerequisites

- Role with `CREATE AGENT` + `CREATE PROCEDURE` on `HEALTH_ANALYTICS.ANALYTICS`
  (this demo uses `SYSADMIN`) and `USAGE` on Cortex.
- The `MEMBER_CLAIMS_SV` semantic view — build it with `../data/setup_data.sql`.
- No PAT / EAI needed for the in-Snowflake path.
- For the local runner: a Snow CLI connection named `DEMO` (key-pair auth) and
  the deps in `requirements.txt`.

## Notes & guardrails

- **Recursion / cost:** child agents are scoped narrowly; the orchestrator only
  delegates and never loops back into itself.
- **Routing model:** `llama3.1-70b` for both routing and synthesis (cheap, fast);
  swap `ROUTER_MODEL` / `SYNTH_MODEL` in the proc to taste.
- **Fan-in safety:** the LangGraph `trace` field uses an additive reducer so the
  two parallel branches can both append without clobbering each other; each
  branch writes only its own `*_answer` key.
