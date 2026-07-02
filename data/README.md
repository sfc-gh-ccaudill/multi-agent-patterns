# Shared dataset — run this first

Every demo in this repo (`stored_procedure`, `mcp`, `langgraph`), the shared
`observability` layer, and the `streamlit_app` all ground on **one semantic
view**: `HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV`. This folder builds that
view and the synthetic data behind it so the whole repo runs on a fresh account.

**Run `setup_data.sql` before deploying any demo.**

## What it creates

| Object | Rows | Notes |
|---|---|---|
| `HEALTH_ANALYTICS.CORE.MEMBERS` | 200 | demographics, region, plan type |
| `HEALTH_ANALYTICS.CORE.PROVIDERS` | 30 | `Dr. <name>`, specialty, region |
| `HEALTH_ANALYTICS.CORE.CLAIMS` | 2,000 | medical claims, diagnosis, cost |
| `PHARMACY_DATA.RX.PRESCRIPTIONS` | 3,000 | drug, class, cost, generic flag |
| `HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV` | — | semantic view spanning all four tables |

All data is **synthetic** — randomly generated with Snowflake generators. There
is no real PHI. The semantic view intentionally spans two databases (medical in
`HEALTH_ANALYTICS.CORE`, pharmacy in `PHARMACY_DATA.RX`) so the claims and
pharmacy specialist agents have a real domain split to route between.

## Deploy

```bash
snow sql -c <your_connection> -f setup_data.sql
```

…or paste `setup_data.sql` into a Snowsight worksheet and **Run All**.

It is idempotent: databases/schemas use `IF NOT EXISTS`; tables and the semantic
view use `CREATE OR REPLACE`, so re-running regenerates fresh random data.

## Prerequisites

- Role that can create databases (the scripts use `SYSADMIN`) and a warehouse
  (`COMPUTE_WH`).
- Cortex enabled on the account (needed later by the demos, not by this script).

## Teardown

```bash
snow sql -c <your_connection> -f teardown_data.sql
```

Drops both databases. Run the per-demo `teardown.sql` scripts first if you want
to remove only the agents/procedures and keep the data.

## Using different object names

The demos hard-code `HEALTH_ANALYTICS`, `ANALYTICS`, `CORE`, `PHARMACY_DATA`,
`RX`, `COMPUTE_WH`, and `SYSADMIN`. If you must use different names, change them
here **and** in every demo folder — see the repo root `README.md`
("Porting to your account").
