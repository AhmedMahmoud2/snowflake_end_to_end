/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         01_setup_roles_warehouses_grants.sql
  Description:  Creates database, schemas (Medallion Architecture), warehouses, roles and grants.
  Architecture: Landing → Bronze → Silver → Gold → Semantic Layer
  Version:      v1.0
  Copyright(c): 2025 Northfield University. All rights reserved.
***************************************************************************************************/

USE ROLE sysadmin;

ALTER SESSION SET query_tag = '{"origin":"northfield_uni","name":"uni_learning_platform","version":{"major":1,"minor":0},"attributes":{"workshop":1,"vignette":"setup"}}';

-- ==========================================================
-- DATABASE
-- ==========================================================
CREATE OR REPLACE DATABASE uni_learning_db
    COMMENT = 'Northfield University - Student Learning Engagement Platform';

-- ==========================================================
-- SCHEMAS  (Medallion Architecture)
-- ==========================================================

-- Landing Zone: raw data exactly as received from source systems (SIS, VLE, Assessment System)
CREATE OR REPLACE SCHEMA uni_learning_db.landing
    COMMENT = 'Landing Zone: raw data as received from Student Information System (SIS), VLE and Assessment System. No transformation applied.';

-- Bronze: raw data loaded with audit metadata (immutable historical record)
CREATE OR REPLACE SCHEMA uni_learning_db.bronze
    COMMENT = 'Bronze Layer: ingested raw data enriched with load metadata. Immutable historical record.';

-- Silver: cleaned, validated, enriched and conformed data
CREATE OR REPLACE SCHEMA uni_learning_db.silver
    COMMENT = 'Silver Layer: cleaned, validated and conformed data. Business keys resolved, nulls handled, types normalised.';

-- Gold: aggregated, business-ready KPIs and analytical datasets
CREATE OR REPLACE SCHEMA uni_learning_db.gold
    COMMENT = 'Gold Layer: aggregated KPIs and business-ready analytical tables for dashboards and reporting.';

-- Semantic Layer: business-friendly views for Cortex Analyst and self-service BI
CREATE OR REPLACE SCHEMA uni_learning_db.semantic_layer
    COMMENT = 'Semantic Layer: business-friendly views with clear naming, optimised for Cortex Analyst NLP queries and self-service BI.';

-- Governance: masking policies, data quality rules, classification tags
CREATE OR REPLACE SCHEMA uni_learning_db.governance
    COMMENT = 'Governance: data masking policies, data quality rules, classification tags and compliance objects.';

-- ==========================================================
-- WAREHOUSES
-- ==========================================================
USE ROLE sysadmin;

-- Data Engineering warehouse – ELT pipelines and initial loads
CREATE OR REPLACE WAREHOUSE uni_de_wh
    WAREHOUSE_SIZE = 'large'
    WAREHOUSE_TYPE = 'standard'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'Data Engineering warehouse: ELT pipelines, initial data loads, dynamic table refreshes.';

-- Developer warehouse – ad hoc development and testing
CREATE OR REPLACE WAREHOUSE uni_dev_wh
    WAREHOUSE_SIZE = 'xsmall'
    WAREHOUSE_TYPE = 'standard'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'Developer warehouse: ad hoc development, unit testing, schema exploration.';

-- Analyst warehouse – tutor dashboards and academic reporting (multi-cluster)
CREATE OR REPLACE WAREHOUSE uni_analyst_wh
    WAREHOUSE_SIZE = 'medium'
    WAREHOUSE_TYPE = 'standard'
    MIN_CLUSTER_COUNT = 1
    MAX_CLUSTER_COUNT = 2
    SCALING_POLICY = 'standard'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'Analyst warehouse: tutor dashboards, academic reporting, multi-cluster for concurrent users.';

-- Cortex warehouse – AI features, Cortex Analyst, embeddings, search
CREATE OR REPLACE WAREHOUSE uni_cortex_wh
    WAREHOUSE_SIZE = 'large'
    WAREHOUSE_TYPE = 'standard'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'Cortex warehouse: Cortex Analyst NLP, Cortex Search, embedding generation, AI features.';

-- ==========================================================
-- ROLES
-- ==========================================================
USE ROLE securityadmin;

CREATE ROLE IF NOT EXISTS uni_admin
    COMMENT = 'Platform administrator: full access across all layers.';

CREATE ROLE IF NOT EXISTS uni_data_engineer
    COMMENT = 'Data Engineer: access to all schemas for pipeline development and execution.';

CREATE ROLE IF NOT EXISTS uni_dev
    COMMENT = 'Developer: access to dev/silver/gold for application feature development.';

CREATE ROLE IF NOT EXISTS uni_analyst
    COMMENT = 'Academic Analyst / Tutor: read access to silver, gold and semantic layer for reporting.';

-- Role hierarchy
GRANT ROLE uni_admin         TO ROLE sysadmin;
GRANT ROLE uni_data_engineer TO ROLE uni_admin;
GRANT ROLE uni_dev           TO ROLE uni_data_engineer;
GRANT ROLE uni_analyst       TO ROLE uni_data_engineer;

-- ==========================================================
-- PRIVILEGE GRANTS
-- ==========================================================
USE ROLE accountadmin;
GRANT IMPORTED PRIVILEGES ON DATABASE snowflake TO ROLE uni_data_engineer;
GRANT CREATE WAREHOUSE ON ACCOUNT TO ROLE uni_admin;

USE ROLE securityadmin;

-- Database usage
GRANT USAGE ON DATABASE uni_learning_db TO ROLE uni_admin;
GRANT USAGE ON DATABASE uni_learning_db TO ROLE uni_data_engineer;
GRANT USAGE ON DATABASE uni_learning_db TO ROLE uni_dev;
GRANT USAGE ON DATABASE uni_learning_db TO ROLE uni_analyst;

-- All schemas to admin and DE
GRANT USAGE ON ALL SCHEMAS IN DATABASE uni_learning_db TO ROLE uni_admin;
GRANT USAGE ON ALL SCHEMAS IN DATABASE uni_learning_db TO ROLE uni_data_engineer;
GRANT USAGE ON ALL SCHEMAS IN DATABASE uni_learning_db TO ROLE uni_dev;

-- Analyst access (read-only to output layers)
GRANT USAGE ON SCHEMA uni_learning_db.silver         TO ROLE uni_analyst;
GRANT USAGE ON SCHEMA uni_learning_db.gold           TO ROLE uni_analyst;
GRANT USAGE ON SCHEMA uni_learning_db.semantic_layer TO ROLE uni_analyst;

-- Schema-level object grants
GRANT ALL ON SCHEMA uni_learning_db.landing       TO ROLE uni_admin;
GRANT ALL ON SCHEMA uni_learning_db.landing       TO ROLE uni_data_engineer;
GRANT ALL ON SCHEMA uni_learning_db.landing       TO ROLE uni_dev;

GRANT ALL ON SCHEMA uni_learning_db.bronze        TO ROLE uni_admin;
GRANT ALL ON SCHEMA uni_learning_db.bronze        TO ROLE uni_data_engineer;
GRANT ALL ON SCHEMA uni_learning_db.bronze        TO ROLE uni_dev;

GRANT ALL ON SCHEMA uni_learning_db.silver        TO ROLE uni_admin;
GRANT ALL ON SCHEMA uni_learning_db.silver        TO ROLE uni_data_engineer;
GRANT ALL ON SCHEMA uni_learning_db.silver        TO ROLE uni_dev;

GRANT ALL ON SCHEMA uni_learning_db.gold          TO ROLE uni_admin;
GRANT ALL ON SCHEMA uni_learning_db.gold          TO ROLE uni_data_engineer;
GRANT ALL ON SCHEMA uni_learning_db.gold          TO ROLE uni_dev;

GRANT ALL ON SCHEMA uni_learning_db.semantic_layer TO ROLE uni_admin;
GRANT ALL ON SCHEMA uni_learning_db.semantic_layer TO ROLE uni_data_engineer;
GRANT ALL ON SCHEMA uni_learning_db.semantic_layer TO ROLE uni_dev;

GRANT ALL ON SCHEMA uni_learning_db.governance    TO ROLE uni_admin;
GRANT ALL ON SCHEMA uni_learning_db.governance    TO ROLE uni_data_engineer;

-- Warehouse grants
GRANT OWNERSHIP ON WAREHOUSE uni_de_wh      TO ROLE uni_admin COPY CURRENT GRANTS;
GRANT ALL       ON WAREHOUSE uni_de_wh      TO ROLE uni_admin;
GRANT ALL       ON WAREHOUSE uni_de_wh      TO ROLE uni_data_engineer;

GRANT ALL ON WAREHOUSE uni_dev_wh           TO ROLE uni_admin;
GRANT ALL ON WAREHOUSE uni_dev_wh           TO ROLE uni_data_engineer;
GRANT ALL ON WAREHOUSE uni_dev_wh           TO ROLE uni_dev;

GRANT ALL ON WAREHOUSE uni_analyst_wh       TO ROLE uni_admin;
GRANT ALL ON WAREHOUSE uni_analyst_wh       TO ROLE uni_data_engineer;
GRANT ALL ON WAREHOUSE uni_analyst_wh       TO ROLE uni_dev;
GRANT OPERATE, USAGE ON WAREHOUSE uni_analyst_wh TO ROLE uni_analyst;

GRANT ALL ON WAREHOUSE uni_cortex_wh        TO ROLE uni_admin;
GRANT ALL ON WAREHOUSE uni_cortex_wh        TO ROLE uni_data_engineer;
GRANT ALL ON WAREHOUSE uni_cortex_wh        TO ROLE uni_dev;
GRANT OPERATE, USAGE ON WAREHOUSE uni_cortex_wh  TO ROLE uni_analyst;

-- Future grants – landing
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.landing TO ROLE uni_admin;
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.landing TO ROLE uni_data_engineer;
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.landing TO ROLE uni_dev;

-- Future grants – bronze
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.bronze TO ROLE uni_admin;
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.bronze TO ROLE uni_data_engineer;
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.bronze TO ROLE uni_dev;

-- Future grants – silver
GRANT ALL ON FUTURE VIEWS IN SCHEMA uni_learning_db.silver TO ROLE uni_admin;
GRANT ALL ON FUTURE VIEWS IN SCHEMA uni_learning_db.silver TO ROLE uni_data_engineer;
GRANT ALL ON FUTURE VIEWS IN SCHEMA uni_learning_db.silver TO ROLE uni_dev;
GRANT SELECT ON FUTURE VIEWS IN SCHEMA uni_learning_db.silver TO ROLE uni_analyst;

-- Future grants – gold
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.gold TO ROLE uni_admin;
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.gold TO ROLE uni_data_engineer;
GRANT ALL ON FUTURE TABLES IN SCHEMA uni_learning_db.gold TO ROLE uni_dev;
GRANT SELECT ON FUTURE TABLES IN SCHEMA uni_learning_db.gold TO ROLE uni_analyst;
GRANT ALL ON FUTURE DYNAMIC TABLES IN SCHEMA uni_learning_db.gold TO ROLE uni_admin;
GRANT ALL ON FUTURE DYNAMIC TABLES IN SCHEMA uni_learning_db.gold TO ROLE uni_data_engineer;
GRANT SELECT ON FUTURE DYNAMIC TABLES IN SCHEMA uni_learning_db.gold TO ROLE uni_analyst;

-- Future grants – semantic layer
GRANT ALL ON FUTURE VIEWS IN SCHEMA uni_learning_db.semantic_layer TO ROLE uni_admin;
GRANT ALL ON FUTURE VIEWS IN SCHEMA uni_learning_db.semantic_layer TO ROLE uni_data_engineer;
GRANT ALL ON FUTURE VIEWS IN SCHEMA uni_learning_db.semantic_layer TO ROLE uni_dev;
GRANT SELECT ON FUTURE VIEWS IN SCHEMA uni_learning_db.semantic_layer TO ROLE uni_analyst;

-- Masking and Data Metric Function grants
USE ROLE accountadmin;
GRANT APPLY MASKING POLICY ON ACCOUNT TO ROLE uni_admin;
GRANT APPLY MASKING POLICY ON ACCOUNT TO ROLE uni_data_engineer;
GRANT EXECUTE DATA METRIC FUNCTION ON ACCOUNT TO ROLE uni_admin;
GRANT EXECUTE DATA METRIC FUNCTION ON ACCOUNT TO ROLE uni_data_engineer;

-- Cortex AI access
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE uni_dev;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE uni_analyst;
GRANT USAGE ON SCHEMA uni_learning_db.bronze TO ROLE uni_dev;
GRANT USAGE ON WAREHOUSE uni_de_wh TO ROLE uni_dev;

-- Cross-region Cortex (allows AI models from other regions if not available locally)
ALTER ACCOUNT SET CORTEX_ENABLED_CROSS_REGION = 'ANY_REGION';

-- Snowflake Intelligence / Agents
CREATE DATABASE IF NOT EXISTS snowflake_intelligence;
CREATE SCHEMA  IF NOT EXISTS snowflake_intelligence.agents;
GRANT USAGE ON DATABASE snowflake_intelligence TO ROLE uni_dev;
GRANT USAGE ON SCHEMA  snowflake_intelligence.agents TO ROLE uni_dev;
GRANT CREATE AGENT ON SCHEMA snowflake_intelligence.agents TO ROLE uni_dev;

-- Stage for Cortex Analyst semantic model YAML files
USE ROLE uni_admin;
USE WAREHOUSE uni_de_wh;
CREATE OR REPLACE STAGE uni_learning_db.semantic_layer.semantic_model_stage
    DIRECTORY = (ENABLE = TRUE)
    COMMENT = 'Internal stage for Cortex Analyst semantic model YAML files.';

GRANT READ  ON STAGE uni_learning_db.semantic_layer.semantic_model_stage TO ROLE uni_analyst;
GRANT WRITE ON STAGE uni_learning_db.semantic_layer.semantic_model_stage TO ROLE uni_admin;
GRANT WRITE ON STAGE uni_learning_db.semantic_layer.semantic_model_stage TO ROLE uni_data_engineer;
