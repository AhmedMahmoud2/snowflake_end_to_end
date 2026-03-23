/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         02_getting_started_with_snowflake.sql
  Description:  Getting Started with Snowflake – adapted for the Northfield University
                Student Learning Engagement Platform.

  Topics covered:
    1. Virtual Warehouses & Settings
    2. Using Persisted Query Results
    3. Basic Data Transformation Techniques  (Zero Copy Cloning + VARIANT extraction)
    4. Data Recovery with UNDROP
    5. Resource Monitors
    6. Budgets
    7. Universal Search

  Prerequisites: Run the setup scripts 01–08 first.
    01_setup_roles_warehouses_grants.sql
    02_landing_ddl.sql
    03_landing_data.sql
    04_bronze_tables.sql
    05_silver_views.sql
    06_gold_dynamic_materialised_tables.sql
    07_governance_masking_dq.sql
    08_semantic_layer_cortex.sql
***************************************************************************************************/

-- Before we start, run this query to set the session query tag.
ALTER SESSION SET query_tag = '{"origin":"northfield_uni","name":"uni_learning_platform","version":{"major":1,"minor":0},"attributes":{"workshop":1,"source":"sql","vignette":"getting_started"}}';

-- Set our Worksheet context – database, schema and role.
USE DATABASE uni_learning_db;
USE SCHEMA   landing;
USE ROLE     accountadmin;


/*==================================================================================================
   1. Virtual Warehouses & Settings
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/warehouses-overview
   ================================================================================================

   Virtual Warehouses are the dynamic, scalable, cost-effective compute power that lets you query
   and transform data in Snowflake – without worrying about the underlying infrastructure.

   Key parameters:
     > WAREHOUSE_SIZE
           Specifies the compute resources per cluster.
           Range: X-Small → 6X-Large.   Default: 'XSmall'
     > WAREHOUSE_TYPE
           'STANDARD'           – general-purpose workloads (queries, ELT, reporting)
           'SNOWPARK_OPTIMIZED' – memory-intensive workloads (ML training, large Pandas frames)
           Default: 'STANDARD'
     > AUTO_SUSPEND
           Seconds of inactivity before the warehouse suspends automatically.
           Default: 600 s.  Best practice for dev: 60 s to minimise cost.
     > INITIALLY_SUSPENDED
           Whether the warehouse starts in a suspended state when created.
           Default: TRUE
     > AUTO_RESUME
           Whether the warehouse resumes automatically when a query is submitted to it.
           Default: TRUE

   Let's start by viewing the warehouses that already exist in our account.
==================================================================================================*/

-- View all warehouses your current role has access to
SHOW WAREHOUSES;

/*
   You will see the four platform warehouses created in File 01:
     - uni_de_wh       (Large)  – data engineering pipelines
     - uni_dev_wh      (XSmall) – developer ad hoc work
     - uni_analyst_wh  (Medium, multi-cluster) – tutor dashboards
     - uni_cortex_wh   (Large)  – Cortex Analyst and Search

   You can also manage warehouses visually in Snowsight:
     Admin → Warehouses

   Now, let's create a dedicated workshop warehouse to use throughout this script.
*/

CREATE OR REPLACE WAREHOUSE uni_workshop_wh
    COMMENT           = 'Workshop warehouse for Getting Started exercises'
    WAREHOUSE_TYPE    = 'standard'
    WAREHOUSE_SIZE    = 'xsmall'
    MIN_CLUSTER_COUNT = 1
    MAX_CLUSTER_COUNT = 2
    SCALING_POLICY    = 'standard'
    AUTO_SUSPEND      = 60
    INITIALLY_SUSPENDED = true
    AUTO_RESUME       = false;   -- intentionally disabled so we can demonstrate the error

/*
   Now point this Worksheet at our new warehouse.
*/
USE WAREHOUSE uni_workshop_wh;

/*
   Let's try running a query. We expect an error because AUTO_RESUME is FALSE
   and the warehouse starts INITIALLY_SUSPENDED.
*/
-- Try this now – you should see: "Warehouse UNI_WORKSHOP_WH is suspended."
SELECT * FROM landing.student;

/*
   An active warehouse is required for all DML operations and SELECT queries.
   The error message suggests: ALTER WAREHOUSE UNI_WORKSHOP_WH RESUME
   Let's do exactly that.
*/
ALTER WAREHOUSE uni_workshop_wh RESUME;

-- Now enable AUTO_RESUME so the warehouse restarts automatically in future
ALTER WAREHOUSE uni_workshop_wh SET AUTO_RESUME = TRUE;

-- Re-run the query – it should now return our 20 students
SELECT * FROM landing.student;

/*
   Scaling up on demand:

   Snowflake warehouses can be resized at any time with a single ALTER statement.
   The resize takes effect almost instantly for most size changes.
   Larger warehouses process the same query faster, which is useful for heavy ELT jobs
   or when working with millions of student records.
*/
ALTER WAREHOUSE uni_workshop_wh SET WAREHOUSE_SIZE = 'XLarge';

-- Run a moderately complex analytical query against our Gold layer
SELECT
    pp.course_name,
    pp.year_of_study,
    COUNT(*)                                               AS student_count,
    ROUND(AVG(pp.attendance_pct), 1)                      AS avg_attendance_pct,
    ROUND(AVG(pp.avg_homework_grade), 1)                   AS avg_homework_grade,
    ROUND(AVG(pp.avg_exam_grade), 1)                       AS avg_exam_grade,
    ROUND(AVG(pp.engagement_score), 1)                     AS avg_engagement_score,
    SUM(CASE WHEN pp.risk_status = 'High Risk' THEN 1 ELSE 0 END) AS high_risk_count,
    SUM(CASE WHEN pp.risk_status = 'At Risk'   THEN 1 ELSE 0 END) AS at_risk_count
FROM gold.student_performance_profile pp
GROUP BY pp.course_name, pp.year_of_study
ORDER BY pp.course_name, pp.year_of_study;

/*
   With the Results panel open, explore the toolbar in the top-right corner:
     🔍 Search        – filter results by keyword
     ☰  Column select – show/hide columns
     ℹ  Query details – SQL text, rows returned, query ID, role and warehouse used
     ⏱  Query duration – compilation, provisioning and execution breakdown
     📊 Column stats  – distribution of values per column (great for spotting outliers)
     ⬇  Download      – export results as CSV
*/


/*==================================================================================================
   2. Using Persisted Query Results (Query Result Cache)
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/querying-persisted-results
   ================================================================================================

   The first time you ran the Gold layer query above it took a few seconds.
   Re-run it now and watch the duration in the Query Duration pane.

   You will see it completes in milliseconds – this is the Query Result Cache.

   How it works:
     - Results are cached for 24 hours. The timer resets each time the query is executed.
     - Cache hits consume almost zero compute – ideal for frequently-run tutor dashboards.
     - The cache lives in the Cloud Services Layer, completely independent of warehouses,
       so all users and all warehouses on the same account share the same cache.
     - Any change to the underlying data, or any change to the query text (even adding a space),
       will invalidate the cache and trigger a fresh execution.

   Open Query History (clock icon, left navigation) and compare the two run times.
   The second run will show "result_reuse" in the query details.

   Now let's scale the warehouse back down – we no longer need XL for these smaller queries.
==================================================================================================*/
ALTER WAREHOUSE uni_workshop_wh SET WAREHOUSE_SIZE = 'XSmall';


/*==================================================================================================
   3. Basic Data Transformation Techniques
   ================================================================================================

   We want to build a clean, queryable view of student homework performance that makes the
   tutor feedback VARIANT column easy to analyse – separating the overall grade, the tutor
   comment, and the area for improvement into their own columns.

   The feedback column in landing.homework_submission stores a semi-structured JSON object:
     {
       "overall":                "Distinction",
       "grade":                  81.3,
       "comment":                "Excellent analytical depth",
       "area_for_improvement":   "code quality"
     }

   Our plan:
     1. Zero Copy Clone bronze.homework_submission into a development table
     2. Add three new VARCHAR columns for each feedback property
     3. Populate the columns by extracting values from the VARIANT using the : operator
     4. Fix a data quality issue we discover along the way
     5. SWAP the dev table back to production
     6. UNDROP a table we accidentally drop (Section 4)
==================================================================================================*/

-- First, inspect the raw VARIANT column
SELECT
    student_id,
    assignment_title,
    grade,
    feedback
FROM bronze.homework_submission
LIMIT 10;

/*
   Zero Copy Cloning
   -----------------
   Snowflake's Zero Copy Clone creates an identical, fully functional copy of any database
   object instantly, without duplicating storage. It works by sharing the underlying
   micro-partitions between the original and the clone.

   Any subsequent changes to either object create new, exclusively owned micro-partitions
   for the modified data only – the unchanged data is never copied. This makes it the
   perfect pattern for creating development or sandbox copies of production data.
*/

-- Create a development clone of the bronze homework table
CREATE OR REPLACE TABLE bronze.homework_submission_dev
    CLONE bronze.homework_submission;

-- Verify the clone – should return the same rows as the original
SELECT COUNT(*) AS row_count FROM bronze.homework_submission_dev;

/*
   Add three new columns to hold the extracted feedback properties.
   Note: Running multiple ALTER TABLE statements at once:
     Mac:     Cmd + Return
     Windows: Ctrl + Enter
*/
ALTER TABLE bronze.homework_submission_dev ADD COLUMN IF NOT EXISTS feedback_overall        VARCHAR(20);
ALTER TABLE bronze.homework_submission_dev ADD COLUMN IF NOT EXISTS feedback_comment        VARCHAR(500);
ALTER TABLE bronze.homework_submission_dev ADD COLUMN IF NOT EXISTS area_for_improvement    VARCHAR(100);

/*
   Now populate the new columns by extracting values from the VARIANT feedback column.
   The colon (:) operator navigates into a VARIANT object by key name.
   The ::VARCHAR suffix casts the extracted value to a standard SQL type.
*/
UPDATE bronze.homework_submission_dev
SET
    feedback_overall      = feedback:overall::VARCHAR,
    feedback_comment      = feedback:comment::VARCHAR,
    area_for_improvement  = feedback:area_for_improvement::VARCHAR;

-- Verify the extraction
SELECT
    student_id,
    assignment_title,
    grade,
    grade_band,
    feedback_overall,
    feedback_comment,
    area_for_improvement
FROM bronze.homework_submission_dev
ORDER BY student_id, due_date
LIMIT 20;

/*
   Now run an analysis on the most common improvement areas flagged by tutors.
*/
SELECT
    area_for_improvement,
    COUNT(*)                           AS flagged_count,
    ROUND(AVG(grade), 1)              AS avg_grade_when_flagged,
    COUNT(DISTINCT student_id)         AS distinct_students
FROM bronze.homework_submission_dev
WHERE area_for_improvement IS NOT NULL
GROUP BY area_for_improvement
ORDER BY flagged_count DESC;

/*
   You may notice that some feedback_overall values read 'CompensatedPass' while
   the grade_band column on the same row shows a slightly different capitalisation
   or spacing from the original AMS source system.

   Let's check for any such inconsistencies between the two columns.
*/
SELECT DISTINCT grade_band, feedback_overall, COUNT(*) AS cnt
FROM bronze.homework_submission_dev
GROUP BY grade_band, feedback_overall
ORDER BY grade_band;

/*
   If there are any mismatches, we can standardise them using UPDATE.
   The example below corrects any 'Compensated Pass' (with a space) to 'CompensatedPass'
   to match the agreed grade band convention across the platform.
*/
UPDATE bronze.homework_submission_dev
SET feedback_overall = 'CompensatedPass'
WHERE LOWER(feedback_overall) IN ('compensated pass', 'compensatedpass ')
   OR feedback_overall = 'CompensatedPass ';  -- trailing space variant

-- Confirm the fix
SELECT DISTINCT feedback_overall
FROM bronze.homework_submission_dev
ORDER BY feedback_overall;

/*
   The data looks clean. Now let's SWAP the dev table with the production bronze table.
   SWAP atomically exchanges the metadata and data between two tables – it is instantaneous
   and requires no downtime. The dev table becomes the new production table, fully enriched
   with the three extracted columns.
*/
ALTER TABLE bronze.homework_submission SWAP WITH bronze.homework_submission_dev;

-- Verify the production table now has the three new extracted columns
SELECT
    student_id,
    assignment_title,
    feedback_overall,
    feedback_comment,
    area_for_improvement
FROM bronze.homework_submission
ORDER BY student_id
LIMIT 10;

/*
   Excellent! The enriched data is now in production. Let's drop the old dev table
   since we no longer need it.
*/
-- Drop the dev table
DROP TABLE bronze.homework_submission_dev;

/*
   While we are tidying up, let's also drop the original feedback VARIANT column
   from the production table now that we have extracted its contents.
*/
ALTER TABLE bronze.homework_submission DROP COLUMN IF EXISTS feedback;

-- Now run the improvement-area analysis directly on the production table – no VARIANT needed!
SELECT
    area_for_improvement,
    COUNT(*)                                           AS flagged_count,
    ROUND(AVG(grade), 1)                              AS avg_grade_when_flagged,
    COUNT(DISTINCT student_id)                         AS distinct_students,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 1) AS pct_of_all_feedback
FROM bronze.homework_submission
WHERE area_for_improvement IS NOT NULL
GROUP BY area_for_improvement
ORDER BY flagged_count DESC;

/*
   But wait – we need to check on the bronze.student table too.
   Let's review which students have the highest number of late submissions.
*/
SELECT
    s.student_number,
    s.first_name || ' ' || s.last_name  AS student_name,
    s.course_id,
    s.year_of_study,
    COUNT(*)                            AS total_submissions,
    SUM(CASE WHEN h.days_late > 0 THEN 1 ELSE 0 END) AS late_submissions,
    ROUND(AVG(h.grade), 1)             AS avg_grade
FROM bronze.homework_submission h
JOIN bronze.student s ON h.student_id = s.student_id
GROUP BY 1, 2, 3, 4
ORDER BY late_submissions DESC;

/*
   Now let's accidentally drop a table we shouldn't have...
*/
DROP TABLE bronze.homework_submission;


/*==================================================================================================
   4. Data Recovery with UNDROP
   ================================================================================================

   Oh no! We just dropped the production bronze.homework_submission table. 😱

   Thankfully, Snowflake's Time Travel feature has us covered. The UNDROP command restores
   any dropped database object to its exact state just before the DROP statement was executed.

   Time Travel retention period:
     - Standard Edition: 1 day (default)
     - Enterprise Edition: up to 90 days (configurable per object)

   UNDROP works for TABLE, SCHEMA, and DATABASE objects.

   Let's restore the table immediately.
==================================================================================================*/

-- Optional: confirm the table is gone (expect: "Table does not exist or not authorized")
DESCRIBE TABLE bronze.homework_submission;

-- Restore the table using UNDROP
UNDROP TABLE bronze.homework_submission;

-- Verify the table is fully restored, including all the enriched columns we added
SELECT
    feedback_overall,
    COUNT(*)          AS submission_count,
    ROUND(AVG(grade), 1) AS avg_grade
FROM bronze.homework_submission
GROUP BY feedback_overall
ORDER BY avg_grade DESC;

/*
   The table is back, exactly as it was before the DROP – including our three newly
   extracted feedback columns and all the data. 

   Time Travel also enables you to QUERY historical data using the AT or BEFORE syntax:
     SELECT * FROM bronze.homework_submission AT (OFFSET => -600);   -- 10 minutes ago
     SELECT * FROM bronze.homework_submission BEFORE (STATEMENT => '<query_id>');

   This is extremely useful for auditing changes and debugging data pipeline issues.
*/


/*==================================================================================================
   5. Resource Monitors
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/resource-monitors
   ================================================================================================

   Monitoring compute spend is critical in any cloud-based data platform. Resource Monitors
   let you define credit quotas for warehouses and trigger actions automatically when
   defined usage thresholds are reached.

   Available actions:
     NOTIFY            – sends an email alert. Queries continue running.
     SUSPEND           – suspends the warehouse. Running queries are allowed to finish.
     SUSPEND_IMMEDIATE – suspends immediately and cancels all running queries.

   Thresholds are expressed as a percentage of the defined credit quota.

   Let's create a Resource Monitor for our workshop warehouse.
==================================================================================================*/

USE ROLE accountadmin;

-- Create the resource monitor
CREATE OR REPLACE RESOURCE MONITOR uni_workshop_monitor
    WITH CREDIT_QUOTA  = 50               -- 50 credits per period
    FREQUENCY          = MONTHLY          -- resets monthly (also: DAILY, WEEKLY, YEARLY, NEVER)
    START_TIMESTAMP    = IMMEDIATELY
    TRIGGERS
        ON 75 PERCENT  DO NOTIFY          -- email alert at 75% (37.5 credits used)
        ON 90 PERCENT  DO SUSPEND         -- suspend at 90%,  running queries complete
        ON 100 PERCENT DO SUSPEND_IMMEDIATE;  -- hard stop at 100%

-- Apply the resource monitor to our workshop warehouse
ALTER WAREHOUSE uni_workshop_wh
    SET RESOURCE_MONITOR = uni_workshop_monitor;

/*
   The resource monitor is now protecting uni_workshop_wh.

   You can view all resource monitors and their current consumption in Snowsight:
     Admin → Cost Management → Resource Monitors

   From there you can also create and edit resource monitors via the UI, assign
   them to multiple warehouses, and see real-time credit burn rates.

   Resource Monitor best practices for a university data platform:
     - Assign a monitor to each environment (DEV / UAT / PROD) with appropriate quotas
     - Use NOTIFY at 70-75% so teams have time to react before suspension
     - Use SUSPEND (not SUSPEND_IMMEDIATE) on dev/UAT warehouses to let queries finish
     - Reserve SUSPEND_IMMEDIATE for strict budget-cap scenarios
*/


/*==================================================================================================
   6. Budgets
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/budgets
   ================================================================================================

   Resource Monitors are great for warehouse-level compute tracking, but Budgets offer a more
   holistic view of all Snowflake costs – compute, storage, data transfer, Cortex AI credits,
   Snowpipe, and more – in a single dollar-denominated spending limit.

   Key differences:
     Resource Monitor  → tracks CREDITS consumed by virtual warehouses only
     Budget            → tracks DOLLAR SPEND across any Snowflake object or service

   This makes Budgets particularly valuable for the University platform where costs come from
   multiple sources: warehouse compute, Cortex Search indexing, Dynamic Table refresh, etc.
==================================================================================================*/

-- Create a budget for the university learning platform
CREATE OR REPLACE SNOWFLAKE.CORE.BUDGET uni_platform_budget()
    COMMENT = 'Monthly spend budget for the Northfield University Learning Engagement Platform';

/*
   Before configuring the budget, verify your email address in Snowsight:
     - Click the User Icon (bottom-left)
     - Click Settings
     - Enter and save your email address
     - Check your inbox and click the verification link

   Then navigate to the Budget configuration:
     Admin → Cost Management → Budgets → uni_platform_budget

   In the Edit Budget panel:
     1. Keep the budget name as-is
     2. Set the spending limit to $200 (representative monthly cap)
     3. Enter your verified email address for notifications
     4. Click '+ Tags & Resources' to attach Snowflake objects to this budget:
          - Expand Databases → UNI_LEARNING_DB
            ✓ Check: gold schema           (Dynamic Table refresh costs)
            ✓ Check: semantic_layer schema  (Cortex Search indexing costs)
          - Expand Warehouses
            ✓ Check: UNI_DE_WH
            ✓ Check: UNI_CORTEX_WH
     5. Click 'Done' → 'Save Changes'

   Snowflake will now track all costs associated with these objects against your $200 limit
   and send email notifications as spend accumulates.

   For the university platform, consider setting separate budgets per environment:
     - DEV budget  → low limit, alert at 50%
     - UAT budget  → medium limit, alert at 75%
     - PROD budget → main limit, alert at 80% notify, 95% suspend
*/


/*==================================================================================================
   7. Universal Search
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/ui-snowsight-universal-search
   ================================================================================================

   Universal Search lets you discover any object in your Snowflake account alongside relevant
   Marketplace listings, official Documentation, and Community Knowledge Base articles –
   all from a single search bar.

   Let's explore it using the University Learning Platform data.

   Exercise 1 – Object discovery:
     - Click 'Search' in the left Navigation Menu
     - Type: student
     - Observe the results: tables (landing.student, bronze.student), views
       (silver.student_v, semantic_layer.student_engagement_v), and more.
     - Click on 'silver.student_v' to see the column list and a preview of the data.

   Exercise 2 – Natural language search:
     Type: "which students are at risk of failing?"
     Universal Search will surface relevant tables and views – look for:
       - semantic_layer.at_risk_students_v  (directly answers this question!)
       - gold.student_performance_profile   (contains the risk_status column)
       - silver.learning_flag_v             (tutor-raised flags)
     Click 'View all >' next to 'Tables & Views' to see all matches.

   Exercise 3 – Cross-layer discovery:
     Type: attendance
     You should see objects across all four layers of our platform:
       - landing.attendance               (raw register data)
       - bronze.attendance                (with audit metadata)
       - silver.attendance_v              (cleaned, with attendance_status)
       - gold.student_attendance_summary  (aggregated per student per module)
     This demonstrates how Universal Search understands your full data lineage.

   Exercise 4 – Find governance objects:
     Type: masking policy
     You should see:
       - governance.email_mask
       - governance.phone_mask
       - governance.dob_mask
     Click any of them to see which columns they are applied to.
==================================================================================================*/


/*==================================================================================================
   RESET – Clean up workshop objects
   ================================================================================================
   Run this section to remove all objects created during this workshop script.
   The core platform objects (landing, bronze, silver, gold, semantic_layer) are preserved.
==================================================================================================*/

-- Drop the resource monitor
DROP RESOURCE MONITOR IF EXISTS uni_workshop_monitor;

-- Drop the workshop warehouse
DROP WAREHOUSE IF EXISTS uni_workshop_wh;

-- Drop the budget (if no longer needed)
-- DROP SNOWFLAKE.CORE.BUDGET IF EXISTS uni_platform_budget;

-- Restore the feedback VARIANT column (optional – re-load from landing for a clean state)
-- To fully reset bronze to its original state, re-run 04_bronze_tables.sql

-- Unset query tag
ALTER SESSION UNSET query_tag;

/*
   Workshop complete! You have covered:
     ✓ Creating and managing Virtual Warehouses (size, auto-suspend, auto-resume, multi-cluster)
     ✓ Query Result Cache – how Snowflake eliminates redundant compute automatically
     ✓ Zero Copy Cloning – instant dev/prod isolation with no extra storage
     ✓ VARIANT data extraction – : operator and ::type casting for semi-structured JSON
     ✓ Table SWAP – atomic promotion of dev to production
     ✓ UNDROP and Time Travel – recovering accidentally dropped objects
     ✓ Resource Monitors – warehouse-level credit quotas and automated actions
     ✓ Budgets – dollar-denominated cross-service spend tracking
     ✓ Universal Search – discovering objects, documentation and natural language queries

   Next: 03_data_loading_and_staging.sql
*/
