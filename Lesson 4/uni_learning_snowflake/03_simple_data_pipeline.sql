/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         03_simple_data_pipeline.sql
  Description:  Simple Data Pipeline – adapted for the Northfield University
                Student Learning Engagement Platform.

  Topics covered:
    1. Ingestion from a Stage (file format, internal stage, staging table, COPY INTO)
    2. Semi-Structured Data and the VARIANT type (action_points JSON in tutoring sessions)
    3. Dynamic Tables (auto-refreshing tutoring action item pipeline)
    4. Chained Dynamic Table Pipeline (action items → student summary → intervention dashboard)
    5. Pipeline Visualisation with the Directed Acyclic Graph (DAG)

  Prerequisites:
    01_setup_roles_warehouses_grants.sql   – database, schemas, roles, warehouses
    02_getting_started_with_snowflake.sql  – optional but recommended
    03_landing_ddl.sql                     – landing zone table DDL
    04_landing_data.sql                    – sample data load
    05_bronze_tables.sql                   – bronze CTAS tables
    06_silver_views.sql                    – silver cleaning views
    07_gold_dynamic_materialised_tables.sql – gold dynamic tables
***************************************************************************************************/

ALTER SESSION SET query_tag = '{"origin":"northfield_uni","name":"uni_learning_platform","version":{"major":1,"minor":0},"attributes":{"workshop":1,"source":"sql","vignette":"data_pipeline"}}';

/*
    We will take the role of a Northfield University data engineer building a new
    data pipeline to ingest Spring 2025 resit exam results arriving as CSV files from
    the Assessment Management System (AMS), explore VARIANT-stored tutoring action
    points, and then wire it all together using chained Dynamic Tables.
*/
USE DATABASE uni_learning_db;
USE ROLE     uni_data_engineer;
USE WAREHOUSE uni_de_wh;


/*==================================================================================================
   1. Ingestion from a Stage
   ================================================================================================
   SQL Reference:
   https://docs.snowflake.com/en/sql-reference/sql/copy-into-table
   ================================================================================================

   The Spring 2025 resit exam results have arrived from the AMS as CSV files.
   In Snowflake, a STAGE is a named database object that points to a storage location –
   either an internal Snowflake location or an external cloud bucket (S3, Azure Blob, GCS).

   Our pipeline:
     AMS exports CSV  →  Upload to Snowflake internal stage  →  COPY INTO staging table
     →  Bronze CTAS  →  Silver view  →  Gold Dynamic Table

   Step 1: Create a CSV file format so Snowflake knows how to parse the incoming files.
   Step 2: Create a named internal stage using that file format.
   Step 3: Create a staging table to land the raw CSV data.
   Step 4: Seed the stage with data (simulating an AMS CSV export).
   Step 5: COPY INTO the staging table from the stage.
==================================================================================================*/

-- Step 1: CSV file format for AMS exam result exports
-- FIELD_OPTIONALLY_ENCLOSED_BY handles quoted string fields
CREATE OR REPLACE FILE FORMAT landing.ams_csv_ff
    TYPE                        = 'CSV'
    FIELD_OPTIONALLY_ENCLOSED_BY = '"'
    SKIP_HEADER                 = 1          -- AMS exports include a header row
    NULL_IF                     = ('NULL','null','')
    EMPTY_FIELD_AS_NULL         = TRUE
    COMMENT = 'File format for Assessment Management System CSV exports';

-- Step 2: Internal stage – this is where AMS will deposit CSV files
--         In production this would point to an external S3/Azure bucket.
--         An internal stage stores files inside Snowflake itself.
CREATE OR REPLACE STAGE landing.ams_resit_stage
    FILE_FORMAT = landing.ams_csv_ff
    COMMENT = 'Internal stage for Spring 2025 resit exam result CSV files from AMS';

-- Step 3: Staging table – mirrors the CSV column layout exactly.
--         Raw types only; no constraints, no business logic at this layer.
CREATE OR REPLACE TABLE landing.exam_result_staging
(
    exam_result_id  NUMBER(10,0),
    student_id      NUMBER(10,0),
    module_id       NUMBER(10,0),
    exam_type       VARCHAR(50),          -- 'Resit'
    exam_date       DATE,
    marks_obtained  NUMBER(5,2),
    max_marks       NUMBER(5,2),
    percentage      NUMBER(5,2),
    grade_band      VARCHAR(20),
    result          VARCHAR(25),
    academic_year   VARCHAR(10),
    src_system      VARCHAR(50)
)
COMMENT = 'Staging table for Spring 2025 resit exam results. Raw CSV layout from AMS.';

/*
   Step 4: Seed the internal stage with a CSV file.

   In production a data engineer or automated pipeline would PUT a real AMS export:
       PUT file:///exports/spring_2025_resits.csv @landing.ams_resit_stage;

   In this workshop we simulate the AMS export by writing data from our
   existing landing.exam_result table directly to the stage as a CSV file,
   then reading it back in. This demonstrates both the COPY TO stage and
   COPY FROM stage patterns in one exercise.
*/

-- Write a representative sample from landing.exam_result into the stage as CSV
-- (simulating the AMS dropping a file into the stage)
COPY INTO @landing.ams_resit_stage/spring_2025_resits.csv
FROM (
    SELECT
        (MAX(exam_result_id) OVER () + ROW_NUMBER() OVER (ORDER BY exam_result_id)) AS exam_result_id,
        student_id,
        module_id,
        'Resit'                                          AS exam_type,
        DATEADD('month', 6, exam_date)                   AS exam_date,   -- shift to Spring 2025
        ROUND(LEAST(marks_obtained + (RANDOM() % 12 + 3), 100.0), 2) AS marks_obtained,
        100.0                                            AS max_marks,
        ROUND(LEAST(percentage    + (RANDOM() % 12 + 3), 100.0), 2) AS percentage,
        grade_band,
        result,
        '2024/25'                                        AS academic_year,
        'AMS'                                            AS src_system
    FROM landing.exam_result
    WHERE result IN ('Fail','CompensatedPass')  -- only students who need a resit
    LIMIT 20
)
FILE_FORMAT       = landing.ams_csv_ff
OVERWRITE         = TRUE
SINGLE            = TRUE        -- single file output
HEADER            = TRUE;

-- Verify the file landed in the stage
LIST @landing.ams_resit_stage;

-- Optional: preview the raw file contents directly from the stage
SELECT $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12
FROM @landing.ams_resit_stage/spring_2025_resits.csv
(FILE_FORMAT => 'landing.ams_csv_ff')
LIMIT 10;

-- Step 5: COPY the staged CSV into the landing staging table
COPY INTO landing.exam_result_staging
FROM  @landing.ams_resit_stage/spring_2025_resits.csv
FILE_FORMAT = (FORMAT_NAME = 'landing.ams_csv_ff')
ON_ERROR    = 'SKIP_FILE';     -- skip files with errors; log them in COPY history

-- Verify successful load
SELECT COUNT(*) AS rows_loaded FROM landing.exam_result_staging;

SELECT
    exam_type,
    grade_band,
    COUNT(*)                   AS student_count,
    ROUND(AVG(percentage), 1)  AS avg_percentage
FROM landing.exam_result_staging
GROUP BY exam_type, grade_band
ORDER BY grade_band;

/*
   COPY INTO – key points:
     - Files that have already been loaded are tracked by Snowflake and skipped
       automatically on subsequent runs (idempotent by default).
     - ON_ERROR = 'SKIP_FILE' logs problematic files without aborting the whole load.
     - Use VALIDATION_MODE = 'RETURN_ERRORS' first to dry-run and see errors
       before committing any data.
     - COPY history is visible in SNOWFLAKE.ACCOUNT_USAGE.COPY_HISTORY.
*/


/*==================================================================================================
   2. Semi-Structured Data and the VARIANT Type
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/sql-reference/data-types-semistructured
   ================================================================================================

   The tutoring_session table stores each session's agreed action points as a VARIANT
   column. This is the raw JSON as written by the tutoring system – an object containing:
     - actions:          an ARRAY of string action items
     - review_in_weeks:  a NUMBER indicating when the next check-in is due

   Example VARIANT value:
   {
     "actions": [
       "Attend all sessions",
       "Complete outstanding work",
       "Book study skills workshop"
     ],
     "review_in_weeks": 3
   }

   We will explore three key VARIANT operations:
     (a) Navigating with the colon (:) operator and array indexing ([])
     (b) Type casting with ::type syntax
     (c) FLATTEN – unwrapping arrays into individual rows
==================================================================================================*/

-- First, inspect the raw VARIANT column
SELECT
    session_id,
    student_id,
    session_date,
    outcome,
    action_points                       -- raw VARIANT
FROM bronze.tutoring_session
LIMIT 10;

/*
   (a) Colon operator and array indexing
   ─────────────────────────────────────
   The colon (:) navigates into a VARIANT object by key name.
   Square brackets ([n]) index into a VARIANT array by position (0-based).
   Chaining them lets us drill into nested structures.
*/
SELECT
    session_id,
    student_id,
    session_date,
    -- Extract the review_in_weeks scalar value and cast to NUMBER
    action_points:review_in_weeks::NUMBER          AS review_in_weeks,
    -- Extract the first action item from the array (index 0)
    action_points:actions[0]::VARCHAR              AS first_action_item,
    -- Extract the second action item
    action_points:actions[1]::VARCHAR              AS second_action_item,
    -- Count how many actions are in the array
    ARRAY_SIZE(action_points:actions::ARRAY)        AS total_action_count
FROM bronze.tutoring_session
WHERE action_points IS NOT NULL
ORDER BY session_id;

/*
   (b) Casting extracted values
   ─────────────────────────────
   Elements extracted from a VARIANT remain VARIANT type until explicitly cast.
   Always cast to the target type for:
     - Correct comparisons (e.g. "3" as STRING vs 3 as NUMBER)
     - Better query performance (Snowflake can optimise typed predicates)
     - Data quality assurance (a bad cast surfaces a source system error early)

   Two equivalent casting syntaxes:
     CAST(action_points:review_in_weeks AS NUMBER)
     action_points:review_in_weeks::NUMBER          ← shorthand (preferred)
*/
SELECT
    CAST(action_points:review_in_weeks AS NUMBER)         AS review_in_weeks_cast,
    action_points:review_in_weeks::NUMBER                 AS review_in_weeks_shorthand,
    -- They produce identical results:
    IFF(CAST(action_points:review_in_weeks AS NUMBER) =
        action_points:review_in_weeks::NUMBER, 'MATCH', 'MISMATCH') AS comparison
FROM bronze.tutoring_session
WHERE action_points IS NOT NULL
LIMIT 5;

/*
   (c) FLATTEN – unwrapping arrays into individual rows
   ──────────────────────────────────────────────────────
   The actions array contains 2–4 action items per session. To analyse,
   report on, or aggregate individual action items we need one row per item.

   FLATTEN(INPUT => <array expr>) combined with LATERAL returns a new row
   for each element in the array. The element value is available as f.VALUE.
*/
SELECT
    ts.session_id,
    ts.student_id,
    ts.session_date,
    ts.outcome,
    f.index::NUMBER        AS action_item_position,  -- 0-based position in the array
    f.value::VARCHAR       AS action_item            -- the action item text
FROM
    bronze.tutoring_session ts,
    LATERAL FLATTEN(INPUT => ts.action_points:actions::ARRAY) f
WHERE ts.action_points IS NOT NULL
ORDER BY ts.session_id, f.index;

/*
   Now combine FLATTEN with aggregation to find the most frequently assigned
   action items across all tutoring sessions – a useful insight for the
   pastoral support team.
*/
SELECT
    f.value::VARCHAR   AS action_item,
    COUNT(*)           AS times_assigned,
    COUNT(DISTINCT ts.student_id) AS distinct_students,
    -- Most common outcome when this action item is assigned
    MODE(ts.outcome)   AS most_common_outcome
FROM
    bronze.tutoring_session ts,
    LATERAL FLATTEN(INPUT => ts.action_points:actions::ARRAY) f
WHERE ts.action_points IS NOT NULL
GROUP BY f.value::VARCHAR
ORDER BY times_assigned DESC;


/*==================================================================================================
   3. Dynamic Tables
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/dynamic-tables-about
   ================================================================================================

   We now want the flattened action items stored in a structured, queryable table
   that stays automatically up to date as new tutoring sessions are recorded.

   Dynamic Tables are ideal here because:
     - They use a declarative query definition – you describe the result, not the process.
     - Snowflake refreshes them automatically using incremental computation when
       the TARGET_LAG (maximum acceptable staleness) is exceeded.
     - Downstream Dynamic Tables that depend on this one are also refreshed
       automatically – no scheduler, no custom pipelines.

   We will create our first Dynamic Table: silver.tutoring_action_items_dt
   This flattens the action_points VARIANT into one row per action item per session.
==================================================================================================*/

CREATE OR REPLACE DYNAMIC TABLE silver.tutoring_action_items_dt
    TARGET_LAG = '1 minute'
    WAREHOUSE  = uni_de_wh
    COMMENT    = 'Silver: one row per action item per tutoring session. Auto-refreshes within 1 minute.'
AS
SELECT
    ts.session_id,
    ts.student_id,
    s.student_number,
    s.full_name                               AS student_name,
    s.course_name,
    s.year_of_study,
    ts.tutor_id,
    t.first_name || ' ' || t.last_name        AS tutor_name,
    ts.session_date,
    ts.session_type,
    ts.outcome,
    ts.follow_up_required,
    ts.follow_up_date,
    ts.action_points:review_in_weeks::NUMBER  AS review_in_weeks,
    f.index::NUMBER                           AS action_item_position,
    f.value::VARCHAR                          AS action_item
FROM
    bronze.tutoring_session ts
    JOIN silver.student_v s ON ts.student_id = s.student_id
    JOIN bronze.tutor     t ON ts.tutor_id   = t.tutor_id,
    LATERAL FLATTEN(INPUT => ts.action_points:actions::ARRAY) f
WHERE ts.action_points IS NOT NULL;

-- Verify the Dynamic Table was created and populated
SELECT * FROM silver.tutoring_action_items_dt
ORDER BY session_date, session_id, action_item_position;

/*
   A new tutoring session has just been recorded for Kai Johnson (student_id = 4),
   one of our at-risk Year 1 Computer Science students, following his Spring progress review.

   Insert the new session now. The Dynamic Table will automatically detect the change
   to bronze.tutoring_session and refresh within 1 minute.
*/
INSERT INTO landing.tutoring_session
    (session_id, student_id, tutor_id, session_date, session_type,
     duration_mins, topics_discussed, action_points, follow_up_required,
     follow_up_date, outcome, src_system)
VALUES
    (100, 4, 1, '2025-02-17', 'Personal Tutor', 75,
     'Spring progress review and exam resit planning',
     PARSE_JSON('{"actions": ["Complete all outstanding coursework by week 8",
                               "Attend every lecture and lab session",
                               "Book weekly drop-in with module leader",
                               "Submit extension request for Database Systems"],
                  "review_in_weeks": 2}'),
     TRUE, '2025-03-03', 'Action Plan Set', 'TMS');

-- Propagate to bronze (in production a Stream + Task handles this automatically)
INSERT INTO bronze.tutoring_session
SELECT
    session_id, student_id, tutor_id, session_date, session_type,
    duration_mins, topics_discussed, action_points, follow_up_required,
    follow_up_date, outcome,
    'TMS'                                          AS _src_system,
    _load_ts                                       AS _landing_ts,
    CURRENT_TIMESTAMP()                            AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(session_id::VARCHAR || student_id::VARCHAR || session_date::VARCHAR) AS _record_hash
FROM landing.tutoring_session
WHERE session_id = 100;

/*
   Verify that Kai Johnson's new session and all four action items now appear.
   You may see 'Query produced no results' if the Dynamic Table has not yet refreshed.
   Allow up to 1 minute for the TARGET_LAG to trigger an automatic refresh.
   You can also force an immediate refresh:
       ALTER DYNAMIC TABLE silver.tutoring_action_items_dt REFRESH;
*/
SELECT *
FROM silver.tutoring_action_items_dt
WHERE student_id = 4
ORDER BY session_date, action_item_position;


/*==================================================================================================
   4. Chained Dynamic Table Pipeline
   ================================================================================================

   Now let's build a full three-tier pipeline using chained Dynamic Tables.
   Each table depends on the one above it – Snowflake propagates refreshes
   automatically down the dependency chain.

   Pipeline:
     bronze.tutoring_session  (source)
           │
           ▼  TARGET_LAG = 1 minute
     silver.tutoring_action_items_dt     ← already created above
           │
           ▼  TARGET_LAG = 2 minutes
     silver.student_action_summary_dt    ← per-student action item counts + latest outcome
           │
           ▼  TARGET_LAG = 5 minutes
     gold.at_risk_intervention_dt        ← join with performance profile for tutor dashboard
==================================================================================================*/

-- ── Tier 2: Per-student action summary ────────────────────────────────────────
-- Aggregates all action items per student to give a snapshot of support intensity.
CREATE OR REPLACE DYNAMIC TABLE silver.student_action_summary_dt
    TARGET_LAG = '2 minutes'
    WAREHOUSE  = uni_de_wh
    COMMENT    = 'Silver: per-student summary of tutoring action items. Refreshes every 2 minutes.'
AS
SELECT
    student_id,
    student_number,
    student_name,
    course_name,
    year_of_study,
    tutor_name,
    COUNT(DISTINCT session_id)                                    AS total_sessions,
    COUNT(*)                                                      AS total_action_items,
    COUNT(DISTINCT action_item)                                   AS unique_action_items,
    SUM(CASE WHEN follow_up_required THEN 1 ELSE 0 END)          AS sessions_requiring_followup,
    SUM(CASE WHEN outcome = 'Referral to Support Services'
                 THEN 1 ELSE 0 END)                               AS referral_count,
    SUM(CASE WHEN outcome = 'Action Plan Set'
                 THEN 1 ELSE 0 END)                               AS action_plan_count,
    MAX(session_date)                                             AS most_recent_session,
    MIN(follow_up_date)                                           AS next_followup_due,
    -- Aggregate all unique action items as a pipe-delimited string for easy reading
    LISTAGG(DISTINCT action_item, ' | ')
        WITHIN GROUP (ORDER BY action_item)                       AS all_action_items
FROM silver.tutoring_action_items_dt
GROUP BY
    student_id, student_number, student_name,
    course_name, year_of_study, tutor_name;

-- Verify
SELECT * FROM silver.student_action_summary_dt
ORDER BY total_action_items DESC;

-- ── Tier 3: At-risk intervention dashboard ────────────────────────────────────
-- Joins the action summary with the Gold performance profile to create a
-- single intervention view for personal tutors.
CREATE OR REPLACE DYNAMIC TABLE gold.at_risk_intervention_dt
    TARGET_LAG = '5 minutes'
    WAREHOUSE  = uni_de_wh
    COMMENT    = 'Gold: at-risk student intervention dashboard. Joins tutoring actions with engagement scores. Refreshes every 5 minutes.'
AS
SELECT
    pp.student_id,
    pp.student_number,
    pp.student_name,
    pp.course_name,
    pp.year_of_study,
    pp.personal_tutor_name,
    pp.risk_status,
    pp.engagement_score,
    pp.attendance_pct,
    pp.avg_homework_grade,
    pp.avg_exam_grade,
    pp.exams_failed_count,
    -- Tutoring support intensity
    COALESCE(sa.total_sessions, 0)                    AS tutoring_sessions,
    COALESCE(sa.total_action_items, 0)                AS total_action_items,
    COALESCE(sa.referral_count, 0)                    AS referral_count,
    COALESCE(sa.action_plan_count, 0)                 AS action_plan_count,
    sa.most_recent_session,
    sa.next_followup_due,
    -- Urgency flag: high-risk students with no session in the last 14 days
    CASE
        WHEN pp.risk_status IN ('High Risk','At Risk')
         AND (sa.most_recent_session IS NULL
              OR DATEDIFF('day', sa.most_recent_session, CURRENT_DATE()) > 14)
        THEN TRUE
        ELSE FALSE
    END                                               AS overdue_for_contact,
    -- Support gap: at-risk students with no active action plan
    CASE
        WHEN pp.risk_status IN ('High Risk','At Risk')
         AND COALESCE(sa.action_plan_count, 0) = 0
        THEN TRUE
        ELSE FALSE
    END                                               AS no_action_plan,
    sa.all_action_items
FROM gold.student_performance_profile pp
LEFT JOIN silver.student_action_summary_dt sa
    ON pp.student_id = sa.student_id
WHERE pp.risk_status IN ('High Risk','At Risk','On Track')
ORDER BY pp.engagement_score ASC;

-- Verify: view the full intervention dashboard
SELECT
    student_name,
    course_name,
    year_of_study,
    risk_status,
    engagement_score,
    attendance_pct,
    avg_exam_grade,
    tutoring_sessions,
    total_action_items,
    overdue_for_contact,
    no_action_plan,
    next_followup_due
FROM gold.at_risk_intervention_dt
ORDER BY engagement_score ASC;

/*
   Now let's see what happens when we add another new tutoring session –
   this time for Zara Taylor (student_id = 14), who is also at risk.
   The change will cascade automatically through all three Dynamic Tables.
*/
INSERT INTO landing.tutoring_session
    (session_id, student_id, tutor_id, session_date, session_type,
     duration_mins, topics_discussed, action_points, follow_up_required,
     follow_up_date, outcome, src_system)
VALUES
    (101, 14, 4, '2025-02-18', 'Personal Tutor', 60,
     'Attendance and academic performance discussion',
     PARSE_JSON('{"actions": ["Attend all remaining Maths lectures",
                               "Submit Problem Set 2 by end of week",
                               "Meet module leader during office hours"],
                  "review_in_weeks": 3}'),
     TRUE, '2025-03-11', 'Action Plan Set', 'TMS');

-- Propagate to bronze
INSERT INTO bronze.tutoring_session
SELECT
    session_id, student_id, tutor_id, session_date, session_type,
    duration_mins, topics_discussed, action_points, follow_up_required,
    follow_up_date, outcome,
    'TMS'                                          AS _src_system,
    _load_ts                                       AS _landing_ts,
    CURRENT_TIMESTAMP()                            AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(session_id::VARCHAR || student_id::VARCHAR || session_date::VARCHAR) AS _record_hash
FROM landing.tutoring_session
WHERE session_id = 101;

/*
   Allow up to 5 minutes for the full pipeline to propagate, or force a manual refresh:
       ALTER DYNAMIC TABLE silver.tutoring_action_items_dt REFRESH;
       ALTER DYNAMIC TABLE silver.student_action_summary_dt REFRESH;
       ALTER DYNAMIC TABLE gold.at_risk_intervention_dt REFRESH;

   Then query the final dashboard to see both Kai Johnson and Zara Taylor
   now appear with action plans and updated support counts.
*/
SELECT
    student_name,
    risk_status,
    tutoring_sessions,
    total_action_items,
    most_recent_session,
    next_followup_due,
    all_action_items
FROM gold.at_risk_intervention_dt
WHERE student_name IN ('Kai Johnson', 'Zara Taylor')
ORDER BY student_name;

/*
   Also check the resit results are now queryable alongside the intervention data.
   A tutor can use this to see which at-risk students sat resits and whether
   their performance improved.
*/
SELECT
    s.full_name              AS student_name,
    m.module_name,
    er.exam_type,
    er.exam_date,
    er.percentage,
    er.grade_band,
    er.result
FROM landing.exam_result_staging er
JOIN silver.student_v           s ON er.student_id = s.student_id
JOIN bronze.module              m ON er.module_id  = m.module_id
ORDER BY er.percentage ASC;


/*==================================================================================================
   5. Pipeline Visualisation with the Directed Acyclic Graph (DAG)
   ================================================================================================

   The three Dynamic Tables we created form a DAG – a Directed Acyclic Graph.
   The DAG is Snowflake's visual representation of the pipeline dependency chain.
   It shows:
     - Which Dynamic Tables depend on which source tables or other Dynamic Tables
     - The TARGET_LAG configured for each table
     - The current data freshness (last refresh timestamp)
     - Refresh status: Success / Running / Failed
     - A manual refresh button for forcing an immediate update

   To open the DAG for our pipeline:

   Option A – via the Data browser:
     1. Click 'Data' in the left Navigation Menu
     2. Expand UNI_LEARNING_DB  →  SILVER  →  Dynamic Tables
     3. Click TUTORING_ACTION_ITEMS_DT
     4. Select the 'Graph' tab in the right-hand panel

   Option B – via the Dynamic Tables section:
     1. Click 'Data'  →  'Dynamic Tables'  in the Navigation Menu
     2. Find TUTORING_ACTION_ITEMS_DT in the list
     3. Click 'View Graph'

   What you should see in the DAG:
   ─────────────────────────────────
   BRONZE.TUTORING_SESSION  ──→  SILVER.TUTORING_ACTION_ITEMS_DT  (lag: 1 min)
                                          │
                                          ▼
                           SILVER.STUDENT_ACTION_SUMMARY_DT  (lag: 2 min)
                                          │
                                          ▼
                           GOLD.AT_RISK_INTERVENTION_DT       (lag: 5 min)

   Also present in the account DAG (from File 07_gold_dynamic_materialised_tables.sql):
   SILVER.ATTENDANCE_V  →  GOLD.STUDENT_ATTENDANCE_SUMMARY  (lag: 1 hr)
   SILVER.ATTENDANCE_V  →  GOLD.STUDENT_HOMEWORK_SUMMARY    (lag: 1 hr)
   ...etc for all 6 gold tables

   The lag values (1 min, 2 min, 5 min) are deliberately staggered.
   Snowflake fans the refreshes outward down the dependency chain —
   the root table refreshes first, then the mid-tier, then the final dashboard.
   This ensures each tier has fresh upstream data before it recalculates.
==================================================================================================*/


/*==================================================================================================
   RESET – Clean up pipeline objects created in this workshop
   ================================================================================================
   Run this section to remove all objects created during this script.
   Core platform objects (landing data, bronze tables, silver/gold from Files 05-09) are preserved.
==================================================================================================*/

USE ROLE accountadmin;

-- Drop the three new Dynamic Tables from this pipeline
DROP DYNAMIC TABLE IF EXISTS gold.at_risk_intervention_dt;
DROP DYNAMIC TABLE IF EXISTS silver.student_action_summary_dt;
DROP DYNAMIC TABLE IF EXISTS silver.tutoring_action_items_dt;

-- Drop the staging objects
DROP TABLE  IF EXISTS landing.exam_result_staging;
DROP STAGE  IF EXISTS landing.ams_resit_stage;
DROP FILE FORMAT IF EXISTS landing.ams_csv_ff;

-- Remove the two tutoring session rows inserted during the demo
DELETE FROM bronze.tutoring_session WHERE session_id IN (100, 101);
DELETE FROM landing.tutoring_session WHERE session_id IN (100, 101);

-- Unset query tag and suspend warehouse
ALTER SESSION UNSET query_tag;
ALTER WAREHOUSE uni_de_wh SUSPEND;

/*
   Workshop complete! You have covered:
     ✓ File formats and named stages (internal and external patterns)
     ✓ COPY INTO – loading CSV files from a stage into a landing table
     ✓ COPY INTO @stage – exporting query results to a stage as CSV
     ✓ VARIANT queries – colon (:) operator, array indexing, ::type casting
     ✓ LATERAL FLATTEN – unwrapping JSON arrays into individual rows
     ✓ Dynamic Tables – declarative auto-refreshing pipeline nodes
     ✓ Chained Dynamic Tables – cascading refresh down a dependency chain
     ✓ Manual refresh – ALTER DYNAMIC TABLE … REFRESH
     ✓ DAG visualisation – pipeline graph in Snowsight

   Next: 04_data_governance.sql
*/
