-- =============================================================================
-- teardown_data.sql
-- Removes the synthetic dataset created by setup_data.sql.
--
-- WARNING: this drops the HEALTH_ANALYTICS and PHARMACY_DATA databases in full,
-- including the MEMBER_CLAIMS_SV semantic view. Run the per-demo teardown scripts
-- first if you only want to remove the agents/procs and keep the data.
-- =============================================================================

USE ROLE SYSADMIN;

DROP DATABASE IF EXISTS HEALTH_ANALYTICS;
DROP DATABASE IF EXISTS PHARMACY_DATA;
