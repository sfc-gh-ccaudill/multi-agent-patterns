-- =============================================================================
-- setup_data.sql
-- Builds the SELF-CONTAINED synthetic dataset every demo in this repo depends on.
-- Run this FIRST on a fresh account, before deploying any of the demos.
--
-- Creates (all data is SYNTHETIC / randomly generated -- no real PHI):
--   HEALTH_ANALYTICS.CORE.MEMBERS          200 members
--   HEALTH_ANALYTICS.CORE.PROVIDERS         30 providers
--   HEALTH_ANALYTICS.CORE.CLAIMS         2,000 medical claims
--   PHARMACY_DATA.RX.PRESCRIPTIONS       3,000 prescriptions
--   HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV   the semantic view the agents ground on
--
-- The semantic view spans two databases (medical in HEALTH_ANALYTICS.CORE,
-- pharmacy in PHARMACY_DATA.RX) and lives in HEALTH_ANALYTICS.ANALYTICS, matching
-- the object names hard-coded throughout the demos. If you must use different
-- names, change them here AND in every demo folder (see the repo README
-- "Porting to your account" section).
--
-- Deploy:
--   snow sql -c <your_connection> -f setup_data.sql
--   ...or paste this whole file into a Snowsight worksheet and Run All.
--
-- Idempotent: databases/schemas use IF NOT EXISTS; tables and the semantic view
-- use CREATE OR REPLACE, so re-running regenerates fresh random data.
-- =============================================================================

USE ROLE SYSADMIN;
USE WAREHOUSE COMPUTE_WH;

-- -----------------------------------------------------------------------------
-- Databases + schemas
-- -----------------------------------------------------------------------------
CREATE DATABASE IF NOT EXISTS HEALTH_ANALYTICS;
CREATE SCHEMA   IF NOT EXISTS HEALTH_ANALYTICS.CORE;
CREATE SCHEMA   IF NOT EXISTS HEALTH_ANALYTICS.ANALYTICS;
CREATE DATABASE IF NOT EXISTS PHARMACY_DATA;
CREATE SCHEMA   IF NOT EXISTS PHARMACY_DATA.RX;

-- -----------------------------------------------------------------------------
-- Tables (DDL matches the shape the semantic view + agents expect)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE HEALTH_ANALYTICS.CORE.MEMBERS (
  MEMBER_ID       NUMBER(38,0),
  FIRST_NAME      VARCHAR(50),
  LAST_NAME       VARCHAR(50),
  DATE_OF_BIRTH   DATE,
  GENDER          VARCHAR(1),
  REGION          VARCHAR(20),
  PLAN_TYPE       VARCHAR(30),
  ENROLLMENT_DATE DATE
);

CREATE OR REPLACE TABLE HEALTH_ANALYTICS.CORE.PROVIDERS (
  PROVIDER_ID   NUMBER(38,0),
  PROVIDER_NAME VARCHAR(100),
  SPECIALTY     VARCHAR(50),
  REGION        VARCHAR(20)
);

CREATE OR REPLACE TABLE HEALTH_ANALYTICS.CORE.CLAIMS (
  CLAIM_ID              NUMBER(38,0),
  MEMBER_ID             NUMBER(38,0),
  PROVIDER_ID           NUMBER(38,0),
  DIAGNOSIS_CODE        VARCHAR(10),
  DIAGNOSIS_DESCRIPTION VARCHAR(100),
  CLAIM_AMOUNT          NUMBER(10,2),
  CLAIM_DATE            DATE,
  CLAIM_TYPE            VARCHAR(20)
);

CREATE OR REPLACE TABLE PHARMACY_DATA.RX.PRESCRIPTIONS (
  RX_ID        NUMBER(38,0),
  MEMBER_ID    NUMBER(38,0),
  DRUG_NAME    VARCHAR(60),
  DRUG_CLASS   VARCHAR(40),
  FILL_DATE    DATE,
  DAYS_SUPPLY  NUMBER(38,0),
  RX_COST      NUMBER(10,2),
  GENERIC_FLAG BOOLEAN
);

-- =============================================================================
-- Synthetic data. All values are randomly generated with Snowflake generators
-- and curated value arrays; foreign keys stay valid (MEMBER_ID 1..200,
-- PROVIDER_ID 1..30). Dates span ~2024-03 through ~2026-03.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- MEMBERS (200) : age 18-85, five regions, six plan types.
-- -----------------------------------------------------------------------------
INSERT INTO HEALTH_ANALYTICS.CORE.MEMBERS
WITH dims AS (
  SELECT
    ARRAY_CONSTRUCT('James','Mary','John','Patricia','Robert','Jennifer','Michael',
                    'Linda','William','Elizabeth','David','Barbara','Richard','Susan',
                    'Joseph','Jessica','Thomas','Sarah','Charles','Karen')          AS first_names,
    ARRAY_CONSTRUCT('Smith','Johnson','Williams','Brown','Jones','Garcia','Miller',
                    'Davis','Rodriguez','Martinez','Hernandez','Lopez','Gonzalez',
                    'Wilson','Anderson','Thomas','Taylor','Moore','Jackson','Martin') AS last_names,
    ARRAY_CONSTRUCT('Northeast','Southeast','Midwest','West','Southwest')            AS regions,
    ARRAY_CONSTRUCT('EPO','HMO','PPO','POS','Medicare Advantage','Medicaid')         AS plans,
    ARRAY_CONSTRUCT('M','F')                                                         AS genders
)
SELECT
  SEQ4() + 1                                                                         AS MEMBER_ID,
  GET(first_names, UNIFORM(0, 19, RANDOM()))::STRING                                AS FIRST_NAME,
  GET(last_names,  UNIFORM(0, 19, RANDOM()))::STRING                                AS LAST_NAME,
  DATEADD(day, -UNIFORM(0, 364, RANDOM()),
    DATEADD(year, -UNIFORM(18, 85, RANDOM()), CURRENT_DATE()))                       AS DATE_OF_BIRTH,
  GET(genders, UNIFORM(0, 1, RANDOM()))::STRING                                      AS GENDER,
  GET(regions, UNIFORM(0, 4, RANDOM()))::STRING                                      AS REGION,
  GET(plans,   UNIFORM(0, 5, RANDOM()))::STRING                                      AS PLAN_TYPE,
  DATEADD(day, -UNIFORM(30, 1825, RANDOM()), CURRENT_DATE())                         AS ENROLLMENT_DATE
FROM TABLE(GENERATOR(ROWCOUNT => 200)) CROSS JOIN dims;

-- -----------------------------------------------------------------------------
-- PROVIDERS (30) : one distinct "Dr. <name>" per row, ten specialties.
-- -----------------------------------------------------------------------------
INSERT INTO HEALTH_ANALYTICS.CORE.PROVIDERS
WITH dims AS (
  SELECT
    ARRAY_CONSTRUCT('Jensen','Nguyen','Carter','Patel','Kim','Rossi','Okafor','Schmidt',
                    'Andersson','Cohen','Rivera','Chen','Kowalski','Dubois','Ivanov',
                    'Haddad','Silva','Nakamura','O''Brien','Fischer','Moreau','Bianchi',
                    'Novak','Petrov','Reyes','Larsson','Weber','Adebayo','Costa','Yilmaz') AS prov_last,
    ARRAY_CONSTRUCT('Primary Care','Cardiology','Oncology','Endocrinology','Pulmonology',
                    'Neurology','Dermatology','Orthopedics','Gastroenterology','Psychiatry') AS specialties,
    ARRAY_CONSTRUCT('Northeast','Southeast','Midwest','West','Southwest')                   AS regions
)
SELECT
  SEQ4() + 1                                                          AS PROVIDER_ID,
  'Dr. ' || GET(prov_last, SEQ4())::STRING                            AS PROVIDER_NAME,
  GET(specialties, UNIFORM(0, 9, RANDOM()))::STRING                   AS SPECIALTY,
  GET(regions,     UNIFORM(0, 4, RANDOM()))::STRING                   AS REGION
FROM TABLE(GENERATOR(ROWCOUNT => 30)) CROSS JOIN dims;

-- -----------------------------------------------------------------------------
-- CLAIMS (2,000) : diagnosis code + description picked together (shared index),
-- claim amount ~$51-4,998, six claim types.
-- -----------------------------------------------------------------------------
INSERT INTO HEALTH_ANALYTICS.CORE.CLAIMS
WITH dims AS (
  SELECT
    ARRAY_CONSTRUCT('E03.9','E11.9','J45.9','E78.5','N39.0','I25.10','K21.0','M17.11',
                    'I10','F32.9','E11.65','J44.1','G47.33','L30.9','M54.5','R10.9',
                    'J06.9','G43.9','F41.1','K58.9')                                 AS codes,
    ARRAY_CONSTRUCT('Hypothyroidism','Type 2 Diabetes','Asthma','Hyperlipidemia',
                    'Urinary Tract Infection','Coronary Artery Disease','GERD',
                    'Knee Osteoarthritis','Hypertension','Major Depression',
                    'Diabetes with Complications','COPD Exacerbation','Sleep Apnea',
                    'Dermatitis','Low Back Pain','Abdominal Pain',
                    'Upper Respiratory Infection','Migraine','Anxiety Disorder',
                    'Irritable Bowel Syndrome')                                      AS descs,
    ARRAY_CONSTRUCT('Office Visit','Specialist Visit','Emergency','Imaging',
                    'Lab Work','Procedure')                                          AS ctypes
),
gen AS (
  SELECT
    SEQ4() + 1                          AS CLAIM_ID,
    UNIFORM(1, 200, RANDOM())           AS MEMBER_ID,
    UNIFORM(1, 30,  RANDOM())           AS PROVIDER_ID,
    UNIFORM(0, 19,  RANDOM())           AS DIDX,       -- shared diagnosis index
    UNIFORM(0, 5,   RANDOM())           AS TIDX,
    UNIFORM(51, 4998, RANDOM())         AS AMT,
    UNIFORM(0, 730, RANDOM())           AS DOFF
  FROM TABLE(GENERATOR(ROWCOUNT => 2000))
)
SELECT
  g.CLAIM_ID, g.MEMBER_ID, g.PROVIDER_ID,
  GET(d.codes, g.DIDX)::STRING          AS DIAGNOSIS_CODE,
  GET(d.descs, g.DIDX)::STRING          AS DIAGNOSIS_DESCRIPTION,
  g.AMT::NUMBER(10,2)                   AS CLAIM_AMOUNT,
  DATEADD(day, g.DOFF, DATE '2024-03-18') AS CLAIM_DATE,
  GET(d.ctypes, g.TIDX)::STRING         AS CLAIM_TYPE
FROM gen g CROSS JOIN dims d;

-- -----------------------------------------------------------------------------
-- PRESCRIPTIONS (3,000) : drug name -> class -> generic-flag picked together
-- (shared index) so classes and generic rate stay realistic (~67% generic).
-- Generic fills cost ~$5-300; brand fills ~$200-3,500.
-- -----------------------------------------------------------------------------
INSERT INTO PHARMACY_DATA.RX.PRESCRIPTIONS
WITH dims AS (
  SELECT
    ARRAY_CONSTRUCT('Gabapentin 300mg','Losartan 50mg','Fluticasone Spray','Insulin Glargine',
                    'Montelukast 10mg','Prednisone 10mg','Keytruda 200mg','Levothyroxine 50mcg',
                    'Amlodipine 5mg','Omeprazole 20mg','Pantoprazole 40mg','Escitalopram 10mg',
                    'Amlodipine 10mg','Humira Pen','Jardiance 25mg','Entresto 49/51mg',
                    'Lisinopril 20mg','Metformin 500mg','Sertraline 100mg','Eliquis 5mg',
                    'Trulicity 1.5mg','Metformin 1000mg','Sertraline 50mg','Xarelto 20mg',
                    'Albuterol Inhaler','Ozempic 1mg','Lisinopril 10mg','Atorvastatin 20mg',
                    'Dupixent 300mg','Atorvastatin 40mg')                              AS names,
    ARRAY_CONSTRUCT('Anticonvulsant','ARB','Corticosteroid','Antidiabetic',
                    'Leukotriene Inhibitor','Corticosteroid','Immunotherapy','Thyroid Hormone',
                    'Calcium Channel Blocker','Proton Pump Inhibitor','Proton Pump Inhibitor','Antidepressant',
                    'Calcium Channel Blocker','Biologic','SGLT2 Inhibitor','Heart Failure',
                    'ACE Inhibitor','Antidiabetic','Antidepressant','Anticoagulant',
                    'GLP-1 Agonist','Antidiabetic','Antidepressant','Anticoagulant',
                    'Bronchodilator','GLP-1 Agonist','ACE Inhibitor','Statin',
                    'Biologic','Statin')                                               AS classes,
    -- TRUE = generic, FALSE = brand (10 brand / 30 -> ~67% generic)
    ARRAY_CONSTRUCT(TRUE,TRUE,TRUE,FALSE,TRUE,TRUE,FALSE,TRUE,TRUE,TRUE,
                    TRUE,TRUE,TRUE,FALSE,FALSE,FALSE,TRUE,TRUE,TRUE,FALSE,
                    FALSE,TRUE,TRUE,FALSE,TRUE,FALSE,TRUE,TRUE,FALSE,TRUE)             AS gens,
    ARRAY_CONSTRUCT(30,30,30,60,90,90,7,14)                                            AS supplies
),
gen AS (
  SELECT
    SEQ4() + 1                    AS RX_ID,
    UNIFORM(1, 200, RANDOM())     AS MEMBER_ID,
    UNIFORM(0, 29,  RANDOM())     AS DGI,     -- shared drug index
    UNIFORM(0, 7,   RANDOM())     AS DSI,
    UNIFORM(0, 730, RANDOM())     AS FOFF
  FROM TABLE(GENERATOR(ROWCOUNT => 3000))
)
SELECT
  g.RX_ID, g.MEMBER_ID,
  GET(d.names,   g.DGI)::STRING          AS DRUG_NAME,
  GET(d.classes, g.DGI)::STRING          AS DRUG_CLASS,
  DATEADD(day, g.FOFF, DATE '2024-03-18') AS FILL_DATE,
  GET(d.supplies, g.DSI)::NUMBER         AS DAYS_SUPPLY,
  (CASE WHEN GET(d.gens, g.DGI)::BOOLEAN
        THEN UNIFORM(5, 300, RANDOM())
        ELSE UNIFORM(200, 3500, RANDOM()) END)::NUMBER(10,2) AS RX_COST,
  GET(d.gens, g.DGI)::BOOLEAN            AS GENERIC_FLAG
FROM gen g CROSS JOIN dims d;

-- =============================================================================
-- Semantic view the demo agents ground on. Recreated verbatim from the source
-- account; spans HEALTH_ANALYTICS.CORE (+ PHARMACY_DATA.RX) and is owned here in
-- HEALTH_ANALYTICS.ANALYTICS.
-- =============================================================================
USE DATABASE HEALTH_ANALYTICS;
USE SCHEMA ANALYTICS;

CREATE OR REPLACE SEMANTIC VIEW HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV
  TABLES (
    MEMBERS       AS HEALTH_ANALYTICS.CORE.MEMBERS       PRIMARY KEY (MEMBER_ID)   WITH SYNONYMS=('patients','enrollees','health plan members'),
    CLAIMS        AS HEALTH_ANALYTICS.CORE.CLAIMS        PRIMARY KEY (CLAIM_ID)    WITH SYNONYMS=('medical claims','healthcare claims','encounters'),
    PROVIDERS     AS HEALTH_ANALYTICS.CORE.PROVIDERS     PRIMARY KEY (PROVIDER_ID) WITH SYNONYMS=('doctors','physicians','clinicians'),
    PRESCRIPTIONS AS PHARMACY_DATA.RX.PRESCRIPTIONS      PRIMARY KEY (RX_ID)       WITH SYNONYMS=('prescriptions','pharmacy','medications','rx')
  )
  RELATIONSHIPS (
    CLAIMS(MEMBER_ID)        REFERENCES MEMBERS(MEMBER_ID),
    CLAIMS(PROVIDER_ID)      REFERENCES PROVIDERS(PROVIDER_ID),
    PRESCRIPTIONS(MEMBER_ID) REFERENCES MEMBERS(MEMBER_ID)
  )
  FACTS (
    CLAIMS.CLAIM_AMOUNT      AS CLAIM_AMOUNT WITH SYNONYMS=('cost','charge','billed amount') COMMENT='Dollar amount of the medical claim',
    CLAIMS.DAYS_SINCE_CLAIM  AS DATEDIFF(DAY, CLAIM_DATE, CURRENT_DATE()) COMMENT='Number of days since the claim was filed',
    PRESCRIPTIONS.RX_COST    AS RX_COST WITH SYNONYMS=('prescription cost','drug cost','medication cost') COMMENT='Cost of the prescription fill',
    PRESCRIPTIONS.DAYS_SUPPLY AS DAYS_SUPPLY WITH SYNONYMS=('supply duration','days of medication') COMMENT='Number of days the prescription supply covers'
  )
  DIMENSIONS (
    MEMBERS.MEMBER_NAME AS CONCAT(FIRST_NAME, ' ', LAST_NAME) WITH SYNONYMS=('patient name','enrollee name') COMMENT='Full name of the member',
    MEMBERS.GENDER      AS GENDER COMMENT='Gender of the member',
    MEMBERS.REGION      AS REGION WITH SYNONYMS=('area','location','geography') COMMENT='Geographic region of the member',
    MEMBERS.PLAN_TYPE   AS PLAN_TYPE WITH SYNONYMS=('insurance plan','coverage type','health plan') COMMENT='Type of health insurance plan',
    MEMBERS.AGE         AS DATEDIFF(YEAR, DATE_OF_BIRTH, CURRENT_DATE()) WITH SYNONYMS=('member age','patient age') COMMENT='Age of the member in years',
    CLAIMS.DIAGNOSIS_CODE        AS DIAGNOSIS_CODE WITH SYNONYMS=('ICD code','condition code') COMMENT='ICD-10 diagnosis code on the claim',
    CLAIMS.DIAGNOSIS_DESCRIPTION AS DIAGNOSIS_DESCRIPTION WITH SYNONYMS=('condition','diagnosis','disease') COMMENT='Human-readable description of the diagnosis',
    CLAIMS.CLAIM_TYPE   AS CLAIM_TYPE WITH SYNONYMS=('service type','visit type') COMMENT='Type of medical service',
    CLAIMS.CLAIM_DATE   AS CLAIM_DATE WITH SYNONYMS=('date of service','service date') COMMENT='Date the claim was incurred',
    PROVIDERS.PROVIDER_NAME   AS PROVIDER_NAME WITH SYNONYMS=('doctor name','physician name') COMMENT='Name of the healthcare provider',
    PROVIDERS.SPECIALTY       AS SPECIALTY WITH SYNONYMS=('medical specialty','provider type','practice area') COMMENT='Medical specialty of the provider',
    PROVIDERS.PROVIDER_REGION AS REGION WITH SYNONYMS=('provider location','practice region') COMMENT='Geographic region of the provider',
    PRESCRIPTIONS.DRUG_NAME    AS DRUG_NAME WITH SYNONYMS=('medication name','drug','medication') COMMENT='Name of the prescribed drug',
    PRESCRIPTIONS.DRUG_CLASS   AS DRUG_CLASS WITH SYNONYMS=('therapeutic class','drug category','medication class') COMMENT='Therapeutic classification of the drug',
    PRESCRIPTIONS.FILL_DATE    AS FILL_DATE WITH SYNONYMS=('prescription date','rx date','dispense date') COMMENT='Date the prescription was filled',
    PRESCRIPTIONS.GENERIC_FLAG AS GENERIC_FLAG WITH SYNONYMS=('is generic','brand vs generic','generic indicator') COMMENT='Whether the drug is a generic formulation'
  )
  METRICS (
    MEMBERS.MEMBER_COUNT           AS COUNT(MEMBER_ID) WITH SYNONYMS=('number of members','patient count','enrollment count') COMMENT='Total number of distinct members',
    CLAIMS.TOTAL_CLAIMS_COST       AS SUM(claims.claim_amount) WITH SYNONYMS=('total cost','total spend','total medical spend') COMMENT='Sum of all claim amounts',
    CLAIMS.AVERAGE_CLAIM_COST      AS AVG(claims.claim_amount) WITH SYNONYMS=('average cost','mean claim amount') COMMENT='Average cost per claim',
    CLAIMS.CLAIM_COUNT             AS COUNT(CLAIM_ID) WITH SYNONYMS=('number of claims','claim volume') COMMENT='Total number of claims',
    PRESCRIPTIONS.TOTAL_RX_COST    AS SUM(prescriptions.rx_cost) WITH SYNONYMS=('total drug spend','total pharmacy cost','total medication cost') COMMENT='Sum of all prescription costs',
    PRESCRIPTIONS.AVERAGE_RX_COST  AS AVG(prescriptions.rx_cost) WITH SYNONYMS=('average drug cost','mean prescription cost') COMMENT='Average cost per prescription',
    PRESCRIPTIONS.PRESCRIPTION_COUNT AS COUNT(RX_ID) WITH SYNONYMS=('number of prescriptions','rx count','fill count') COMMENT='Total number of prescriptions filled',
    PRESCRIPTIONS.GENERIC_RATE     AS AVG(CASE WHEN GENERIC_FLAG THEN 1 ELSE 0 END) WITH SYNONYMS=('generic utilization rate','generic percentage') COMMENT='Proportion of prescriptions that are generic'
  )
  COMMENT='Semantic view for member demographics, medical claims, pharmacy prescriptions, and provider information. Use this to analyze healthcare costs, prescription utilization, drug spending, and provider performance.';

-- =============================================================================
-- Verify
-- =============================================================================
SELECT 'MEMBERS' AS TBL, COUNT(*) AS ROW_COUNT FROM HEALTH_ANALYTICS.CORE.MEMBERS
UNION ALL SELECT 'PROVIDERS', COUNT(*) FROM HEALTH_ANALYTICS.CORE.PROVIDERS
UNION ALL SELECT 'CLAIMS', COUNT(*) FROM HEALTH_ANALYTICS.CORE.CLAIMS
UNION ALL SELECT 'PRESCRIPTIONS', COUNT(*) FROM PHARMACY_DATA.RX.PRESCRIPTIONS
ORDER BY TBL;

-- Sanity-check the semantic view answers a metric query.
SELECT * FROM SEMANTIC_VIEW(
  HEALTH_ANALYTICS.ANALYTICS.MEMBER_CLAIMS_SV
  METRICS TOTAL_CLAIMS_COST, TOTAL_RX_COST, GENERIC_RATE
);
