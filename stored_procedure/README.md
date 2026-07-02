# Agent-to-Agent via Stored Procedure

A working demo of the **recommended pattern** for having one Snowflake Cortex Agent
call another: an **outer orchestrator agent** exposes **custom (generic) tools**
that run **stored procedures**, and each procedure calls a specialist **child
agent's REST endpoint**.

This demo uses the **same two domain-split child agents** as the sibling
`../langgraph` and `../mcp` demos (`CLAIMS_ANALYST_AGENT` + `PHARMACY_ANALYST_AGENT`),
so all three are structurally identical and the **only** difference is the
orchestration mechanism. Here the **orchestrator's own LLM** decides which
specialist(s) to call — claims, pharmacy, or **both** (fan-out) for a cross-domain
question.

All objects live in `HEALTH_ANALYTICS.ANALYTICS` and are grounded on the existing
`MEMBER_CLAIMS_SV` semantic view (members / medical claims / pharmacy / providers).

## How the procedure reaches the REST API — two options

This demo was deployed and tested end-to-end. The **working** procedure uses
Snowflake's built-in **`_snowflake.send_snow_api_request()`**, which calls the
Agent REST API on the caller's session *internally* — **no PAT, no SECRET, no
external access integration**, and it is **not** subject to the account's IP
network policy.

> During this build, the PAT + External Access Integration variant returned
> **HTTP 401 / error 390422** because this account enforces a restrictive IP
> network policy (`ACCOUNT_VPN_POLICY_SE`) that blocks the outbound egress IP.
> The `send_snow_api_request` path sidesteps that entirely. The PAT plumbing is
> kept in `02_external_access.sql` as a documented reference for the
> external-client integration style.

## Architecture

```
 ORCHESTRATOR_AGENT  (outer / orchestrator — its LLM routes)
   │  two custom "generic" tools:
   │    ask_claims_analyst(question)      ask_pharmacy_analyst(question)
   ▼                                       ▼
 CALL_CLAIMS_AGENT(question)            CALL_PHARMACY_AGENT(question)   -- Python stored procs
   │  send_snow_api_request("POST", .../agents/<CHILD>:run, ...)
   ▼                                       ▼
 CLAIMS_ANALYST_AGENT                   PHARMACY_ANALYST_AGENT          (child agents)
   \__________________  Cortex Analyst  __________________/
                          ▼
                    MEMBER_CLAIMS_SV
```

The orchestrator calls one tool, the other, or **both** depending on the
question's domain — fan-out and routing happen in the orchestrator LLM (contrast
with `../langgraph`, where a Python `StateGraph` router does the routing).

## Why a stored procedure (vs. UDF or MCP)?

| Mechanism | Verdict | Why |
|---|---|---|
| **Stored procedure** | ✅ Recommended | Built for orchestration: external HTTP via EAI, secrets, error handling, response parsing. Exposed to the agent as a `generic` tool. Lowest friction, stays inside Snowflake governance. |
| **MCP server** | Good for reuse | Use when the callee should be reachable by many callers behind one standardized contract. More moving parts. |
| **UDF** | ❌ Avoid here | UDFs are for deterministic, stateless scalar/table compute. Awkward for HTTP orchestration and a poor abstraction for "call another agent." |

## Files (run in order)

| File | Purpose |
|---|---|
| `setup.sql` | Sets context and sources the numbered files. Run for a one-shot deploy. |
| `01_inner_agent.sql` | Creates child `CLAIMS_ANALYST_AGENT` + `PHARMACY_ANALYST_AGENT` over `MEMBER_CLAIMS_SV`. **(required)** |
| `02_external_access.sql` | Network rule + PAT secret + external access integration. **(OPTIONAL — only for the PAT variant)** |
| `03_call_agent_proc.sql` | Creates `CALL_CLAIMS_AGENT` + `CALL_PHARMACY_AGENT` (use `send_snow_api_request`). **(required)** |
| `04_outer_agent.sql` | Creates outer `ORCHESTRATOR_AGENT` with two custom tools bound to the procs. **(required)** |
| `05_test.sql` | Direct proc calls + orchestrator delegation tests (claims-only, pharmacy-only, fan-out). |
| `teardown.sql` | Drops everything this demo created. |

## Deploy

Build the shared dataset first (`../data/setup_data.sql`), then run the numbered
files in order — in Snowsight, in Cortex Code, or with the Snowflake CLI:

```bash
snow sql -c <your_connection> -f 01_inner_agent.sql
snow sql -c <your_connection> -f 03_call_agent_proc.sql
snow sql -c <your_connection> -f 04_outer_agent.sql
snow sql -c <your_connection> -f 05_test.sql            # optional: exercise it
```

`02_external_access.sql` is optional — only for the PAT variant. In SnowSQL you
can one-shot the required steps with `!source setup.sql`.

## Example result

> Dollar figures depend on your (randomly generated) data; the routing behavior
> is the point.

```
-- Direct proc calls:
CALL CALL_CLAIMS_AGENT('What were the total medical claim costs by provider? List the top 3.');
-- → the top 3 providers by total medical claim cost, with amounts
CALL CALL_PHARMACY_AGENT('Which drug classes had the highest pharmacy spend? Top 3.');

-- Orchestrator delegation (which tool(s) fired + the answer):
-- claims-only   → {"tools_invoked": ["ask_claims_analyst"], ...}
-- pharmacy-only → {"tools_invoked": ["ask_pharmacy_analyst"], ...}
-- cross-domain  → {"tools_invoked": ["ask_claims_analyst","ask_pharmacy_analyst"], ...}  (fan-out)
```

## Prerequisites

- Role with `CREATE AGENT` and `CREATE PROCEDURE` on `HEALTH_ANALYTICS.ANALYTICS`
  (this demo uses `SYSADMIN`).
- The `MEMBER_CLAIMS_SV` semantic view — build it with `../data/setup_data.sql`.
- `USAGE` on Cortex (Agent REST API). No PAT/EAI needed for the working path.
- For the optional PAT variant only: `CREATE SECRET`, `CREATE NETWORK RULE`,
  `CREATE INTEGRATION`, plus a network policy that permits the egress IP.

## Security notes

- The working procedure holds **no credentials**: `send_snow_api_request` runs on
  the caller's session, and RBAC on the inner agent / `MEMBER_CLAIMS_SV` applies
  automatically.
- Governance: the calling identity's role must have access to the inner agent and
  whatever its tools touch.
- Guard against recursion/cost — the inner agent is scoped narrowly to claims, and
  the orchestrator is instructed to delegate only data questions.
- **PAT variant (`02_external_access.sql`) only:** the PAT is stored as a Snowflake
  `SECRET`, referenced by name (`_snowflake.get_generic_secret_string`), never
  logged; the EAI restricts egress to only this account's host; scope the PAT's
  `ROLE_RESTRICTION` to the least-privileged role that can run the inner agent.

## When to use a UDF or MCP instead

- **UDF:** avoid for the agent call itself — UDFs are for deterministic, stateless
  compute, not HTTP orchestration.
- **MCP server:** prefer when the inner agent must be reused by many callers
  (other agents, IDEs, external clients) behind one standardized contract. More
  setup; worth it for the reuse/interoperability.

## Observability — which subagent was invoked?

Use the shared [`../observability`](../observability) layer (Cortex AI
Observability, no setup). The orchestrator's call to the bridge proc surfaces as
`TOOL_INVOKED = 'ask_claims_analyst'` and/or `'ask_pharmacy_analyst'` in the
cross-demo `AGENT_ORCH_RUNS` view:

```sql
SELECT DEMO, AGENT_NAME, TOOL_INVOKED, SQL_EXECUTIONS, DURATION_MS, STARTED_AT
FROM HEALTH_ANALYTICS.ANALYTICS.AGENT_ORCH_RUNS
WHERE DEMO='stored_procedure' AND ROLE='orchestrator' ORDER BY STARTED_AT DESC;
```
