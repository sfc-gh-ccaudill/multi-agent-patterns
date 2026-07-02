-- =============================================================================
-- 02_external_access.sql
-- External access plumbing so the stored procedure can call the inner agent's
-- REST endpoint: a NETWORK RULE (egress to this account host), a SECRET holding
-- a Programmatic Access Token (PAT), and an EXTERNAL ACCESS INTEGRATION (EAI).
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 0) Generate a PAT for your user (run once; PATs require a network policy on
--    the user/account). Copy the token_secret value into the SECRET below.
--    ROLE_RESTRICTION scopes what the token can do via the API.
-- ---------------------------------------------------------------------------
-- ALTER USER <YOUR_USER> ADD PROGRAMMATIC ACCESS TOKEN AGENT_API_DEMO_PAT
--   ROLE_RESTRICTION = 'SYSADMIN'
--   DAYS_TO_EXPIRY = 30
--   COMMENT = 'Agent-to-agent stored procedure demo (HEALTH_ANALYTICS)';

USE ROLE SYSADMIN;
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

-- 1) Egress network rule: ONLY this account's host.
CREATE OR REPLACE NETWORK RULE HEALTH_ANALYTICS.ANALYTICS.AGENT_API_RULE
  MODE = EGRESS
  TYPE = HOST_PORT
  -- Replace with YOUR account host (see SELECT CURRENT_ORGANIZATION_NAME(), CURRENT_ACCOUNT_NAME()).
  VALUE_LIST = ('<your-account-host>.snowflakecomputing.com');

-- 2) Secret holding the PAT. Replace the placeholder with your token_secret.
CREATE OR REPLACE SECRET HEALTH_ANALYTICS.ANALYTICS.AGENT_API_PAT_SECRET
  TYPE = GENERIC_STRING
  SECRET_STRING = '<PASTE_YOUR_PAT_token_secret_HERE>';

-- 3) External access integration (requires ACCOUNTADMIN, or a role with
--    CREATE INTEGRATION). Binds the network rule + secret.
USE ROLE ACCOUNTADMIN;
CREATE OR REPLACE EXTERNAL ACCESS INTEGRATION AGENT_API_INTEGRATION
  ALLOWED_NETWORK_RULES = (HEALTH_ANALYTICS.ANALYTICS.AGENT_API_RULE)
  ALLOWED_AUTHENTICATION_SECRETS = (HEALTH_ANALYTICS.ANALYTICS.AGENT_API_PAT_SECRET)
  ENABLED = TRUE
  COMMENT = 'Agent-to-agent demo: lets CALL_CLAIMS_AGENT reach the Cortex Agent REST API.';

-- 4) Let the procedure owner role use the integration.
GRANT USAGE ON INTEGRATION AGENT_API_INTEGRATION TO ROLE SYSADMIN;

-- Verify
USE ROLE SYSADMIN;
SHOW NETWORK RULES LIKE 'AGENT_API_RULE' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
SHOW SECRETS LIKE 'AGENT_API_PAT_SECRET' IN SCHEMA HEALTH_ANALYTICS.ANALYTICS;
SHOW EXTERNAL ACCESS INTEGRATIONS LIKE 'AGENT_API_INTEGRATION';
