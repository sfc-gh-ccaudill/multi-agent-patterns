# Shared Observability — consistent across all three demos

One observability layer that works **identically** for the `langgraph`,
`stored_procedure`, and `mcp` demos — so you can answer "which subagent did the
orchestrator invoke?" the same way regardless of *how* the orchestration is
wired.

## TL;DR — no setup required

This account's Cortex agents are **already** captured by two Snowflake-managed
tables. You do **not** need to enable `TRACE_LEVEL`, associate an event table, or
add any logging code:

| Source | What it gives you | Latency |
|---|---|---|
| `SNOWFLAKE.LOCAL.AI_OBSERVABILITY_EVENTS` | **Span-level traces per agent run** — planning/tool-selection, the `ToolCall`/`ServerMCPTool` span, `SqlExecution`, full input/response. **(primary)** | near real-time (seconds–minutes) |
| `SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AGENT_USAGE_HISTORY` | One row per agent run with **tokens + credits** | account_usage (up to a few hours) |

`shared_observability.sql` builds three views over these, all tagged with a
**`DEMO`** column so a single query spans every demo.

## Why this instead of the standard event table?

The standard event table (`snowflake.telemetry.events`) needs `TRACE_LEVEL`
enabled and only traces **procedures/UDFs** — it would miss the `mcp` demo
entirely (no code in its call path). AI Observability captures the **agent
itself**, so it covers all three orchestration styles uniformly *and* captures
interactive Snowsight chats.

## The views

| View | Grain | Use for |
|---|---|---|
| `AGENT_ORCH_RUNS` | one row per agent run | "which subagent/tool did each orchestrator invoke?" |
| `AGENT_ORCH_STEPS` | one row per span | step-by-step trace of a single run |
| `AGENT_ORCH_COST` | one row per run (account_usage) | tokens / credits per demo |

`DEMO` is derived from the agent name (`LG_*` → langgraph, `MCP_*` → mcp, the
SP-demo agents → stored_procedure). `ROLE` is `orchestrator` vs `child`.

### The key column: `TOOL_INVOKED`

Each orchestration mechanism emits a differently-named span; the view normalizes
them so `TOOL_INVOKED` is consistent:

| Demo | Mechanism | Span captured | `TOOL_INVOKED` |
|---|---|---|---|
| langgraph | custom tool → proc | `ToolCall-run_langgraph_workflow` | `run_langgraph_workflow` |
| stored_procedure | generic tool → proc | `ToolCall-ask_claims_analyst` | `ask_claims_analyst` |
| mcp | managed MCP server | `ServerMCPTool_CLAIMS_MCP` | `mcp:CLAIMS_MCP` |

## Deploy

```sql
-- snow sql -c DEMO -f shared_observability.sql
-- (creates AGENT_ORCH_RUNS, AGENT_ORCH_STEPS, AGENT_ORCH_COST in HEALTH_ANALYTICS.ANALYTICS)
```

## Use

```sql
-- Which subagent/tool each orchestrator invoked, across all demos:
SELECT DEMO, AGENT_NAME, LEFT(QUESTION,50) AS QUESTION,
       TOOL_INVOKED, SQL_EXECUTIONS, DURATION_MS, STARTED_AT
FROM AGENT_ORCH_RUNS
WHERE ROLE='orchestrator' AND DEMO<>'other'
ORDER BY STARTED_AT DESC;

-- Step-by-step trace of the latest orchestrator run (any demo):
SELECT TS, SPAN_NAME, PLANNING_TOOL_SELECTED, TOOLCALL_NAME
FROM AGENT_ORCH_STEPS
WHERE TRACE_ID = (SELECT TRACE_ID FROM AGENT_ORCH_RUNS
                  WHERE ROLE='orchestrator' AND DEMO<>'other'
                  ORDER BY STARTED_AT DESC LIMIT 1)
ORDER BY TS;
```

### Verified output

```
DEMO             | AGENT_NAME             | TOOL_INVOKED
langgraph        | LG_ORCHESTRATOR_AGENT  | run_langgraph_workflow
mcp              | MCP_ORCHESTRATOR_AGENT | mcp:CLAIMS_MCP
stored_procedure | ORCHESTRATOR_AGENT     | ask_claims_analyst
```

The six child agents (`LG_CLAIMS_ANALYST_AGENT`, `LG_PHARMACY_ANALYST_AGENT`,
`MCP_CLAIMS_ANALYST_AGENT`, `MCP_PHARMACY_ANALYST_AGENT`, `CLAIMS_ANALYST_AGENT`,
`PHARMACY_ANALYST_AGENT`) also appear as their own
`ROLE='child'` rows, so you can see the subagent executions directly.

## How this complements each demo's built-in telemetry

- **langgraph** also has its own in-proc table (`LG_WORKFLOW_RUNS`) with richer,
  graph-native detail (per-node routing, fan-out, node timing) captured at the
  source. The orchestrator's `TOOL_RESULTS` here even contains that JSON. Use
  `LG_WORKFLOW_RUNS` for graph internals; use `AGENT_ORCH_RUNS` for the
  cross-demo, agent-level view.
- **stored_procedure** and **mcp** have no per-run table of their own — this
  shared layer is their observability.

## Caveats & notes

- **Dependency:** relies on Cortex AI Observability being active on the account
  (it auto-captured all three demos here). Availability can be region/edition
  dependent — run query `(0)` in `shared_observability.sql` to confirm capture.
- **Parent→child linkage:** `PARENT_REQUEST_ID` in `CORTEX_AGENT_USAGE_HISTORY`
  is not populated for the proc-spawned child calls (langgraph/sp), so child runs
  are correlated by agent name + time, not a hard FK. The langgraph in-proc table
  has exact linkage if you need it.
- **Views, not tables:** the sources are append-only managed tables, so views are
  always current. To snapshot, schedule a task:
  `CREATE OR REPLACE TABLE AGENT_ORCH_RUNS_SNAPSHOT AS SELECT * FROM AGENT_ORCH_RUNS;`
- **Teardown:** `DROP VIEW IF EXISTS HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS;`
  (and `AGENT_ORCH_STEPS`, `AGENT_ORCH_COST`). The source tables are
  Snowflake-managed — leave them alone.
