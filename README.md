# Multi-Agent Orchestration on Snowflake

One Snowflake Cortex Agent orchestrating others — **three patterns**, over **one
shared dataset**, with **one observability layer**. Each pattern answers the same
healthcare questions using the same two specialist child agents; the only thing
that changes is **how the orchestrator reaches the specialists**.

This repo is a self-contained demo kit: build the synthetic data, deploy any (or
all) of the three demos, then explore them in SQL, in Snowsight, or through the
included Streamlit app.

## The three patterns

| Pattern | Folder | Call path | Where routing happens | Best for |
|---|---|---|---|---|
| **Stored procedure** | [`stored_procedure/`](stored_procedure) | orchestrator → 2 generic tools → bridge procs → child agents | Orchestrator LLM | Custom logic / response shaping; lowest-friction agent-to-agent inside one account |
| **Managed MCP server** | [`mcp/`](mcp) | orchestrator → managed MCP server (2 `CORTEX_AGENT_RUN` tools) → child agents | Orchestrator LLM | Reusable, standardized tools many callers can share |
| **LangGraph** | [`langgraph/`](langgraph) | orchestrator → proc runs a LangGraph `StateGraph` → child agents | Python `StateGraph` router | Complex workflows: branching, explicit fan-out, synthesis |

All three use the **same two domain-split child agents** — a medical-claims
specialist and a pharmacy specialist — grounded on the same
`HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV` semantic view. A cross-domain
question fans out to both and the answers are merged.

Supporting pieces:

- [`data/`](data) — builds the synthetic dataset + semantic view (**run first**).
- [`observability/`](observability) — one `AGENT_ORCH_RUNS` view across all three
  demos (built on Cortex AI Observability; no instrumentation required).
- [`streamlit_app/`](streamlit_app) — a Streamlit-in-Snowflake app that runs any
  orchestrator, shows the per-run execution graph, and browses run history.

The root `.html` files (slide decks + a customer demo guide) are presentation
collateral for walking someone through the concepts.

## Prerequisites

- A Snowflake account with **Cortex Agents** enabled.
- A role that can create databases, agents, and procedures (the scripts use
  `SYSADMIN`) and a warehouse (the scripts use `COMPUTE_WH`).
- [Snowflake CLI](https://docs.snowflake.com/en/developer-guide/snowflake-cli/index)
  with a connection configured, if you want to deploy from the command line. In
  the examples below, `<your_connection>` is the name of that connection
  (`snow connection list` shows yours).

## Run order

```text
1. data/                 ── build the dataset + MEMBER_CLAIMS_SV   (required, first)
2. stored_procedure/  |  ── deploy any one (or all) of the demos
   mcp/               |     each is self-contained; agent names are prefixed so
   langgraph/         |     the three can coexist in the same schema
3. observability/        ── shared cross-demo views (optional but recommended)
4. streamlit_app/        ── interactive UI over all three (optional)
```

Each folder has its own `README.md` with deploy, test, and teardown steps. The
reliable, tool-agnostic way to deploy any folder is to **run its numbered `.sql`
files in order** (in Snowsight, in Cortex Code, or with `snow sql -f <file>`).

### Quick start (stored-procedure demo)

```bash
# 1) Build the shared data + semantic view
snow sql -c <your_connection> -f data/setup_data.sql

# 2) Deploy the stored-procedure demo (run the numbered files in order)
snow sql -c <your_connection> -f stored_procedure/01_inner_agent.sql
snow sql -c <your_connection> -f stored_procedure/03_call_agent_proc.sql
snow sql -c <your_connection> -f stored_procedure/04_outer_agent.sql
snow sql -c <your_connection> -f stored_procedure/05_test.sql
```

Then chat with `ORCHESTRATOR_AGENT` in Snowsight (**AI & ML » Agents**), or see
the folder README for the other two patterns.

## Teardown

Each demo folder has a `teardown.sql` that drops only that demo's objects. To
remove the shared data as well:

```bash
snow sql -c <your_connection> -f data/teardown_data.sql   # drops both databases
```

## Porting to your account

The scripts hard-code a small set of identifiers so the demos stay simple and the
agent specs / REST paths remain readable. To run under different names, change
them consistently across `data/` **and** every demo folder:

| Identifier | Default | Used for |
|---|---|---|
| Database | `HEALTH_ANALYTICS` | semantic view, agents, procs (medical data) |
| Schema | `ANALYTICS` | semantic view, agents, procs |
| Schema | `CORE` | medical tables (members / claims / providers) |
| Database | `PHARMACY_DATA` | pharmacy data |
| Schema | `RX` | prescriptions table |
| Warehouse | `COMPUTE_WH` | agent tool execution + queries |
| Role | `SYSADMIN` | object ownership + grants |

The database/schema also appear inside agent specifications and in the REST
`:run` paths embedded in the Python bridge procedures (e.g.
`/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/agents/...`) — search for
`HEALTH_ANALYTICS` and `ANALYTICS` across the repo to catch every occurrence.

The optional PAT variant in `stored_procedure/02_external_access.sql` also has a
placeholder account host (`<your-account-host>.snowflakecomputing.com`) you must
set if you use that path.
