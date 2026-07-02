# Multi-Agent Orchestration via a Snowflake-managed MCP server

A working demo of one Snowflake Cortex Agent calling others **through the
Model Context Protocol (MCP)**. An **outer orchestrator agent** references a
**Snowflake-managed MCP server**, which exposes two specialist **child agents** as
MCP tools (`CORTEX_AGENT_RUN`). The orchestrator discovers and invokes those
tools over MCP — **there is no stored procedure in the call path**.

This demo uses the **same two domain-split child agents** as the sibling
[`../stored_procedure`](../stored_procedure) and [`../langgraph`](../langgraph)
demos (claims + pharmacy specialists), so all three are structurally identical
and the only thing that changes is *how the orchestrator reaches the child
agents*. All run on the same `MEMBER_CLAIMS_SV` semantic view (members / medical
claims / pharmacy / providers) in `HEALTH_ANALYTICS.ANALYTICS`. As in the
stored-procedure demo, the **orchestrator's own LLM** decides which specialist(s)
to call — claims, pharmacy, or both.

## Architecture

```
 MCP_ORCHESTRATOR_AGENT  (outer / orchestrator — no tools, no procedure; its LLM routes)
   │  spec references an MCP server:
   │     mcp_servers:
   │       - server_spec:
   │           name: "HEALTH_ANALYTICS.ANALYTICS.CLAIMS_MCP"
   ▼
 CLAIMS_MCP  (Snowflake-managed MCP SERVER)
   │  tool -> name: "ask_claims_analyst"    -> MCP_CLAIMS_ANALYST_AGENT
   │  tool -> name: "ask_pharmacy_analyst"  -> MCP_PHARMACY_ANALYST_AGENT
   ▼  (orchestrator calls tools/list then tools/call over MCP)
 MCP_CLAIMS_ANALYST_AGENT / MCP_PHARMACY_ANALYST_AGENT  →  Cortex Analyst  →  MEMBER_CLAIMS_SV
```

At run time the orchestrator calls `tools/list` on `CLAIMS_MCP`, discovers the
`ask_claims_analyst` and `ask_pharmacy_analyst` tools, and invokes the relevant
one(s) with `tools/call` — passing the user's question as the `message`
argument, and fanning out to both for a cross-domain question. The MCP server
runs each child agent (`CORTEX_AGENT_RUN`), which uses Cortex Analyst to generate
SQL against `MEMBER_CLAIMS_SV` and returns a text answer.

## Why MCP instead of a stored procedure?

| | Stored-procedure bridge (`../stored_procedure`) | Managed MCP server (this demo) |
|---|---|---|
| **Call path** | orchestrator → `generic` tool → Python stored proc → `send_snow_api_request` → child agent | orchestrator → `mcp_servers` ref → MCP server (`CORTEX_AGENT_RUN`) → child agent |
| **Glue code** | A Python procedure you write, deploy, and maintain (request body, event parsing, error handling) | **None** — `CREATE MCP SERVER` is declarative metadata |
| **Reusability** | Tied to one caller; each new caller re-wires the proc | One standardized MCP contract; **any** MCP client can reuse it (other Cortex Agents, Claude, ChatGPT, Cursor via OAuth) |
| **Governance** | RBAC on the procedure + agent | RBAC on the MCP server + agent (`USAGE`) |
| **Best for** | Custom logic, response shaping, side effects | Exposing an agent (or Search/Analyst/UDF) as a clean, standards-based tool for many consumers |

Both patterns are valid. Use the **MCP server** when the callee should be
reachable by many callers behind one standardized, governed contract.

## Files (run in order)

| File | Purpose |
|---|---|
| `01_inner_agent.sql` | Child agents `MCP_CLAIMS_ANALYST_AGENT` + `MCP_PHARMACY_ANALYST_AGENT` — Cortex Analyst over `MEMBER_CLAIMS_SV`. |
| `02_mcp_server.sql` | `CREATE MCP SERVER CLAIMS_MCP` with two `CORTEX_AGENT_RUN` tools wrapping the child agents, plus grants. |
| `03_orchestrator_agent.sql` | Outer agent `MCP_ORCHESTRATOR_AGENT` that references `CLAIMS_MCP` via the `mcp_servers` block. |
| `04_test.sql` | Inner-agent sanity checks + end-to-end orchestrator tests (claims-only, pharmacy-only, fan-out) that prove delegation goes over MCP. |
| `setup.sql` | One-shot deploy (`!source` 01 → 04 in SnowSQL). |
| `teardown.sql` | Drops the orchestrator, MCP server, child agent, and test helpers. |

## Deploy

Build the shared dataset first (`../data/setup_data.sql`), then run the numbered
files in order with role `SYSADMIN`, warehouse `COMPUTE_WH`, in
`HEALTH_ANALYTICS.ANALYTICS`:

```sql
-- In Snowsight or Cortex Code, run each file in order:
--   01_inner_agent.sql
--   02_mcp_server.sql
--   03_orchestrator_agent.sql
--   04_test.sql

-- With the Snowflake CLI, run each numbered file: snow sql -f 01_inner_agent.sql
-- In SnowSQL you can one-shot it:
!source setup.sql
```

### Prerequisites

- The `HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV` semantic view — build it with
  `../data/setup_data.sql` (shared with the `stored_procedure` and `langgraph`
  demos).
- `COMPUTE_WH` warehouse and `SYSADMIN` role.
- Cortex Agents enabled on the account.

## Test & expected results

`04_test.sql` runs two checks. The orchestrator test returns JSON like:

```json
{
  "tools_invoked": [
    { "name": "claims_mcp_ask_claims_analyst", "type": "server_mcp" }
  ],
  "answer": "The top 3 providers with the highest total medical claim costs are: ... (values depend on your data)"
}
```

The proof that MCP — not a procedure — carried the call is in `tools_invoked`:

- **`type: "server_mcp"`** — the tool was served by an MCP server.
- **`name: "claims_mcp_ask_claims_analyst"`** — the tool name is the MCP server
  name (`claims_mcp`) prefixed onto the tool (`ask_claims_analyst`).

A pharmacy-domain question fires `claims_mcp_ask_pharmacy_analyst` instead, and a
cross-domain question fans out to **both** MCP tools — confirming the
orchestrator routes *any* data question to the right child agent(s) via the MCP
server.

You can also open **`MCP_ORCHESTRATOR_AGENT`** in Snowsight (**AI & ML »
Agents**) and chat with it interactively.

## How an external MCP client connects (optional)

Because `CLAIMS_MCP` is a standard Snowflake-managed MCP server, external MCP
clients (Claude, ChatGPT, Cursor, etc.) can use it directly over OAuth at:

```
https://<account_url>/api/v2/databases/HEALTH_ANALYTICS/schemas/ANALYTICS/mcp-servers/CLAIMS_MCP
```

This requires an OAuth security integration and `USAGE` on the MCP server and
the wrapped agents. See the Snowflake docs:
[Snowflake-managed MCP server](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents-mcp).
(The in-Snowflake orchestrator path in this demo does **not** need OAuth — it
references the MCP server directly in its agent spec.)

## Objects created

| Object | Type |
|---|---|
| `HEALTH_ANALYTICS.ANALYTICS.MCP_CLAIMS_ANALYST_AGENT` | Cortex Agent (child) |
| `HEALTH_ANALYTICS.ANALYTICS.MCP_PHARMACY_ANALYST_AGENT` | Cortex Agent (child) |
| `HEALTH_ANALYTICS.ANALYTICS.CLAIMS_MCP` | Snowflake-managed MCP server |
| `HEALTH_ANALYTICS.ANALYTICS.MCP_ORCHESTRATOR_AGENT` | Cortex Agent (orchestrator) |
| `HEALTH_ANALYTICS.ANALYTICS._TEST_MCP_INNER` / `_TEST_MCP_INNER_RX` / `_TEST_MCP_ORCHESTRATOR` | Test helper procedures |

Run `teardown.sql` to remove them all. The shared dataset and
`MEMBER_CLAIMS_SV` are left untouched.

## Notes & gotchas

- **MCP tool type `CORTEX_AGENT_RUN`** is what makes an agent callable as an MCP
  tool. The MCP server can also wrap Cortex Search, Cortex Analyst, UDFs, and
  stored procedures (up to 50 tools per server).
- **Recursion guard:** Snowflake enforces a maximum recursion depth of 10 for
  MCP/agent invocations. This demo's chain (orchestrator → MCP → child agent) is
  well within that limit; just avoid circular configurations (e.g., an MCP
  server that calls back into its own caller).
- **Grants matter:** the role running the orchestrator needs `USAGE` on the MCP
  server **and** `USAGE` on the wrapped agents. Access to the MCP server alone
  does not grant access to its tools.

## Observability — which subagent was invoked?

This demo has no code in its call path to log from, so routing is observed from
**Cortex AI Observability** (which captures the agent itself). See the shared
[`../observability`](../observability) layer — one `AGENT_ORCH_RUNS` view across
all demos. For this demo the orchestrator's MCP call surfaces as a
`ServerMCPTool_CLAIMS_MCP` span, normalized to `TOOL_INVOKED = 'mcp:CLAIMS_MCP'`:

```sql
SELECT DEMO, AGENT_NAME, TOOL_INVOKED, DURATION_MS, STARTED_AT
FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS
WHERE DEMO='mcp' AND ROLE='orchestrator' ORDER BY STARTED_AT DESC;
```
