/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         09_run_all.sql
  Description:  Master orchestration script. Executes all setup files in sequence.
                Run this to set up the entire platform from scratch.
  Execution order:
    1. Roles, warehouses, database, schemas, grants
    2. Landing zone DDL
    3. Landing zone sample data
    4. Bronze layer (CTAS from landing)
    5. Silver layer (views)
    6. Gold layer (dynamic tables)
    7. Governance (masking, DQ, tags)
    8. Semantic layer + Cortex
***************************************************************************************************/

-- Step 1: Infrastructure setup
-- Run: 01_setup_roles_warehouses_grants.sql

-- Step 2: Landing zone tables
-- Run: 02_landing_ddl.sql

-- Step 3: Sample data load
-- Run: 03_landing_data.sql

-- Step 4: Bronze layer
-- Run: 04_bronze_tables.sql

-- Step 5: Silver views
-- Run: 05_silver_views.sql

-- Step 6: Gold dynamic tables
-- Run: 06_gold_dynamic_materialised_tables.sql

-- Step 7: Governance
-- Run: 07_governance_masking_dq.sql

-- Step 8: Semantic layer + Cortex
-- Run: 08_semantic_layer_cortex.sql

-- ============================================================
-- VERIFICATION QUERIES  (run after full setup to validate)
-- ============================================================

USE ROLE uni_analyst;
USE WAREHOUSE uni_analyst_wh;
USE DATABASE uni_learning_db;

-- Check student count by course
SELECT course_name, year_of_study, COUNT(*) AS students
FROM silver.student_v
GROUP BY 1,2 ORDER BY 1,2;

-- Check at-risk students
SELECT * FROM semantic_layer.at_risk_students_v;

-- Attendance summary across all modules
SELECT module_name, avg_attendance_pct, enrolled_students
FROM semantic_layer.module_performance_v
ORDER BY avg_attendance_pct ASC;

-- Tutor caseloads
SELECT * FROM semantic_layer.tutor_activity_v ORDER BY "High Risk Tutees" DESC;

-- Student performance profile for a specific student
SELECT * FROM gold.student_performance_profile
WHERE student_number = 'SN2024004';

-- Weekly engagement trend
SELECT * FROM gold.weekly_engagement_trend ORDER BY week_start;
