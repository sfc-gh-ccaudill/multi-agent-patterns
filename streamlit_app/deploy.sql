-- =============================================================================
-- deploy.sql — deploy the Streamlit app via stage + CREATE STREAMLIT.
--
-- This is the RELIABLE path used for this account. `snow streamlit deploy`
-- (container runtime) hit a Snowflake CLI host-format bug on this connection
-- ("connection host ... not in the expected format <account>.<deployment>..."),
-- so we deploy with a stage + DDL on the warehouse runtime instead. The app only
-- uses pre-installed packages (streamlit, pandas, altair), so warehouse runtime
-- is fully sufficient and avoids compute-pool spin-up.
--
-- PUT is a client-side command — run it from the snow CLI (see step 2), not from
-- a worksheet.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- 1) Stage to hold the app file
CREATE STAGE IF NOT EXISTS HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_APP_STAGE
  ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
  DIRECTORY  = (ENABLE = TRUE);

-- 2) Upload the app (run from this directory in the snow CLI):
--    snow sql -c DEMO -q "PUT file://$PWD/streamlit_app.py \
--      @HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_APP_STAGE OVERWRITE=TRUE AUTO_COMPRESS=FALSE"

-- 3) Create / replace the Streamlit object
CREATE OR REPLACE STREAMLIT HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_ORCHESTRATION
  ROOT_LOCATION = '@HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_APP_STAGE'
  MAIN_FILE     = 'streamlit_app.py'
  QUERY_WAREHOUSE = 'COMPUTE_WH'
  TITLE = 'Multi-Agent Orchestration';

-- 4) Verify
SHOW STREAMLITS LIKE 'MULTI_AGENT_ORCHESTRATION' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;

-- Optional: share with another role
-- GRANT USAGE ON STREAMLIT HEALTH_ANALYTICS.ANALYTICS.MULTI_AGENT_ORCHESTRATION TO ROLE <role>;
