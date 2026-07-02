# Multi-Agent Orchestration — Streamlit app

An interactive Streamlit-in-Snowflake app that **tests all three orchestration
patterns side by side** and shows the **shared observability** results, with
visual explanations of each design.

Deployed object: `HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_ORCHESTRATION`
Open in Snowsight: **Projects » Streamlit » Multi-Agent Orchestration** (or
`https://app.snowflake.com/<org>/<account>/#/streamlit-apps/HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_ORCHESTRATION`).

## What it does

| Tab | Purpose |
|---|---|
| **How it works** | Architecture diagrams (graphviz) + a comparison table of the three designs (langgraph / stored_procedure / mcp). |
| **Run it** | Pick or type a question, run it through any/all of the three orchestrator agents, see each answer, the **tool/subagent invoked**, and latency. |
| **History** | Pick a past run and see its reconstructed execution graph, answer, and span-by-span trace — sourced from the shared `AGENT_ORCH_RUNS` / `AGENT_ORCH_STEPS` / `AGENT_ORCH_COST` views (which subagent fired, latency, token/credit cost). |

## How it talks to the agents

The app calls one helper proc — `INVOKE_ORCHESTRATOR(agent_name, question)` —
which runs any orchestrator agent's REST `:run` endpoint via
`_snowflake.send_snow_api_request` and returns `{answer, tools_invoked, elapsed_ms}`.
Keeping the REST/SSE handling in the proc means the app just calls SQL.

## Files

| File | Purpose |
|---|---|
| `streamlit_app.py` | The app (3 tabs). Uses only pre-installed packages: streamlit, pandas. |
| `00_invoke_orchestrator_proc.sql` | Creates `INVOKE_ORCHESTRATOR` (required by the app). |
| `deploy.sql` | Stage + `CREATE STREAMLIT` deploy (the path used on this account). |
| `snowflake.yml` | `snow streamlit deploy` manifest (kept for reference — see note below). |

## Deploy

```bash
# 1) Helper proc the app calls
snow sql -c <your_connection> -f 00_invoke_orchestrator_proc.sql

# 2) Stage + upload + create the Streamlit object
snow sql -c <your_connection> -q "CREATE STAGE IF NOT EXISTS HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_APP_STAGE ENCRYPTION=(TYPE='SNOWFLAKE_SSE') DIRECTORY=(ENABLE=TRUE);"
snow sql -c <your_connection> -q "PUT file://$PWD/streamlit_app.py @HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_APP_STAGE OVERWRITE=TRUE AUTO_COMPRESS=FALSE"
snow sql -c <your_connection> -f deploy.sql   # CREATE OR REPLACE STREAMLIT + verify
```

To update the app later, re-run the `PUT` (step 2) — the Streamlit object reads
the latest file from the stage on next load.

> **Deploy note:** `snow streamlit deploy` (container runtime) hit a Snowflake CLI
> host-format bug on this account's connection. The app uses only pre-installed
> packages, so it's deployed on the **warehouse runtime** via `deploy.sql` —
> reliable, and no compute-pool spin-up. The `snowflake.yml` is kept for accounts
> where the container-runtime CLI path works.

## Prerequisites

- The three demos deployed: `../langgraph`, `../stored_procedure`, `../mcp`
  (their orchestrator + child agents).
- The shared observability views: `../observability/shared_observability.sql`.
- `INVOKE_ORCHESTRATOR` proc (`00_invoke_orchestrator_proc.sql`).
- Role with access to the agents and to `SNOWFLAKE.LOCAL.AI_OBSERVABILITY_EVENTS`
  (the app runs with owner's rights; owner here is `SYSADMIN`).

## Teardown

```sql
DROP STREAMLIT IF EXISTS HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_ORCHESTRATION;
DROP STAGE     IF EXISTS HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_APP_STAGE;
DROP PROCEDURE IF EXISTS HEALTH_ANALYTICS.ANALYTICS.INVOKE_ORCHESTRATOR(STRING, STRING);
```
