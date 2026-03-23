/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         05_governance_with_horizon.sql
  Description:  Governance with Horizon – adapted for the Northfield University
                Student Learning Engagement Platform.

  Topics covered:
    1. Introduction to Roles and Access Control
    2. Tag-Based Classification with Auto Tagging (student PII)
    3. Column-Level Security with Masking Policies
    4. Row-Level Security with Row Access Policies (department-scoped data access)
    5. Data Quality Monitoring with Data Metric Functions
    6. Account Security Monitoring with the Trust Center

  Prerequisites:
    All scripts 01 through 11 must have been executed.
    The governance schema and its base objects (masking policies, tags, DMFs)
    were created in 10_governance_masking_dq.sql – this script builds on and
    extends those foundations with new techniques.
***************************************************************************************************/

-- Set the session query tag
ALTER SESSION SET query_tag = '{"origin":"northfield_uni","name":"uni_learning_platform","version":{"major":1,"minor":0},"attributes":{"workshop":1,"source":"sql","vignette":"governance_with_horizon"}}';

-- Set worksheet context
USE ROLE   useradmin;
USE DATABASE uni_learning_db;
USE WAREHOUSE uni_dev_wh;


/*==================================================================================================
   1. Introduction to Roles and Access Control
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/security-access-control-overview
   ================================================================================================

   Snowflake's Access Control Framework is built on two complementary models:
     - Role-Based Access Control (RBAC): privileges are assigned to roles, roles to users.
     - Discretionary Access Control (DAC): every object has an owner who can grant access.

   Key concepts:
     Securable Object  – anything that access can be controlled on: database, table, view,
                         warehouse, function, policy, etc.
     Role              – a named collection of privileges; roles can be granted to users or
                         to other roles, forming an inheritance hierarchy.
     Privilege         – a specific permission (SELECT, INSERT, USAGE, etc.) on an object.
     User              – an identity Snowflake recognises; may be a human or a service account.

   Snowflake System-Defined Roles:
     ORGADMIN      – manages operations at the organisation level
     ACCOUNTADMIN  – top-level account role; limit to a very small number of users
     SECURITYADMIN – manages grants globally; creates and monitors users and roles
     USERADMIN     – dedicated to user and role management only
     SYSADMIN      – creates warehouses and databases
     PUBLIC        – pseudo-role automatically granted to every user; owns public objects

   The Northfield University platform already has four custom functional roles (File 01):

                       +--------------+
                       | ACCOUNTADMIN |
                       +--------------+
                         ^   ^    ^
                         |   |    |
             +-----------+   |  +-----------+
             |SECURITYADMIN| |  | SYSADMIN  |<-----------+
             +-------------+ |  +-----------+            |
                   ^          |    ^       ^              |
                   |          |    |       |              |
           +-------+------+   |    |  +----+----+   +-----+------+
           |  USERADMIN   |   |    |  |uni_admin|   |uni_data_eng|
           +--------------+   |    |  +---------+   +------------+
                              |    |      ^              ^   ^
                              |    |      |              |   |
                              |    |   uni_dev      uni_analyst
                              |    |
                              +----+------+
                                  PUBLIC

   In this section we create a new DATA STEWARD role – a least-privilege role for the
   University's Data Protection Officer, who needs to audit PII, manage classification
   profiles, and review governance objects without having full admin access.
==================================================================================================*/

-- See all roles currently on the account
SHOW ROLES;

-- Create the data steward role
CREATE OR REPLACE ROLE uni_data_steward
    COMMENT = 'Data Protection Officer role: audits PII, manages classification profiles, reviews governance objects.';

-- Switch to SECURITYADMIN to grant privileges to the new role
USE ROLE securityadmin;

/*
   Warehouse privilege recap:
     MODIFY  – alter warehouse properties (size, auto-suspend, etc.)
     MONITOR – view current and historical queries and usage statistics
     OPERATE – start/stop/suspend/resume the warehouse; view and abort running queries
     USAGE   – use the warehouse to execute queries (required for any query execution)
     ALL     – all privileges except OWNERSHIP
*/

-- Grant the data steward the ability to operate and use the dev warehouse
GRANT OPERATE, USAGE ON WAREHOUSE uni_dev_wh TO ROLE uni_data_steward;

/*
   Database and schema privilege recap:
     USAGE   – use a database or schema (required to see it and access its objects)
     MONITOR – execute DESCRIBE commands
     MODIFY  – alter database or schema settings
     ALL     – all privileges except OWNERSHIP
*/

GRANT USAGE ON DATABASE  uni_learning_db TO ROLE uni_data_steward;
GRANT USAGE ON ALL SCHEMAS IN DATABASE uni_learning_db TO ROLE uni_data_steward;

/*
   Table privilege recap:
     SELECT   – read data from a table or view
     INSERT   – add new rows
     UPDATE   – modify existing rows
     DELETE   – remove rows
     TRUNCATE – delete all rows
*/

-- Data steward needs read access to the student and governance schemas
GRANT SELECT ON ALL TABLES IN SCHEMA landing    TO ROLE uni_data_steward;
GRANT SELECT ON ALL TABLES IN SCHEMA bronze     TO ROLE uni_data_steward;
-- Full access to governance schema so the steward can manage policies and tags
GRANT ALL ON SCHEMA governance                   TO ROLE uni_data_steward;
GRANT ALL ON ALL TABLES IN SCHEMA governance     TO ROLE uni_data_steward;

-- Grant the role to the current user so we can switch to it
SET my_user = CURRENT_USER();
GRANT ROLE uni_data_steward TO USER IDENTIFIER($my_user);

-- Also attach the role to the uni_admin hierarchy so it inherits account-level actions
GRANT ROLE uni_data_steward TO ROLE uni_admin;

-- Switch to the new data steward role
USE ROLE uni_data_steward;

-- Preview the student table – the table we will be classifying and protecting
SELECT TOP 100 * FROM landing.student;

/*
   Observation: The landing.student table contains several Personally Identifiable
   Information (PII) columns:
     first_name, last_name – direct identifiers
     date_of_birth         – quasi-identifier
     email, phone_number   – contact identifiers
     postcode, city        – location identifiers
     disability_flag       – sensitive attribute (protected characteristic, Equality Act 2010)

   Under UK GDPR and the university's Data Protection Policy, these fields must be:
     a) Classified and tagged so all data consumers know their sensitivity
     b) Masked to prevent unauthorised access
     c) Auditable to demonstrate compliance

   The next three sections address each of these requirements in turn.
*/


/*==================================================================================================
   2. Tag-Based Classification with Auto Tagging
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/classify-auto
   ================================================================================================

   Snowflake's Auto Classification continuously monitors schema columns, detects sensitive data
   using ML-based pattern recognition, and automatically applies system tags
   (SNOWFLAKE.CORE.PRIVACY_CATEGORY and SNOWFLAKE.CORE.SEMANTIC_CATEGORY) alongside any
   custom tags you map to semantic categories.

   Note: The governance schema already has a pii_tag and data_domain_tag created in
   File 10_governance_masking_dq.sql. Here we create a new, dedicated classification tag
   specifically for the auto-classification workflow and create a classification profile
   scoped to the landing schema.
==================================================================================================*/

USE ROLE accountadmin;

-- Create a dedicated classification tag for auto-tagging results
-- (separate from the manually-applied pii_tag in governance)
CREATE OR REPLACE TAG governance.auto_pii
    COMMENT = 'Automatically applied by classification profile to PII columns in landing schema';

-- Grant the data steward permission to apply this tag to any object in the account
GRANT APPLY TAG ON ACCOUNT TO ROLE uni_data_steward;

-- Grant the data steward the privileges needed to run auto-classification
GRANT EXECUTE AUTO CLASSIFICATION ON SCHEMA landing TO ROLE uni_data_steward;
GRANT DATABASE ROLE SNOWFLAKE.CLASSIFICATION_ADMIN TO ROLE uni_data_steward;
GRANT CREATE SNOWFLAKE.DATA_PRIVACY.CLASSIFICATION_PROFILE
    ON SCHEMA governance TO ROLE uni_data_steward;

-- Switch back to the data steward role for the remaining classification steps
USE ROLE uni_data_steward;

/*
   Create the classification profile.
   Key settings:
     minimum_object_age_for_classification_days: 0
         – classify tables immediately when added to the schema (not after N days)
     maximum_classification_validity_days: 30
         – re-classify every 30 days to catch schema changes
     auto_tag: true
         – automatically apply the tag map defined below without manual intervention
*/
CREATE OR REPLACE SNOWFLAKE.DATA_PRIVACY.CLASSIFICATION_PROFILE
    governance.uni_classification_profile(
    {
        'minimum_object_age_for_classification_days': 0,
        'maximum_classification_validity_days': 30,
        'auto_tag': true
    });

/*
   Define the tag map.
   Any column whose semantic category matches one of the values in the array will be
   automatically tagged with governance.auto_pii = 'pii'.

   We include the full set of categories present in landing.student:
     NAME         → first_name, last_name
     EMAIL        → email
     PHONE_NUMBER → phone_number
     POSTAL_CODE  → postcode
     DATE_OF_BIRTH → date_of_birth
     CITY         → city
*/
CALL governance.uni_classification_profile!SET_TAG_MAP(
    {'column_tag_map': [
        {
            'tag_name':    'uni_learning_db.governance.auto_pii',
            'tag_value':   'pii',
            'semantic_categories': [
                'NAME', 'EMAIL', 'PHONE_NUMBER',
                'POSTAL_CODE', 'DATE_OF_BIRTH', 'CITY'
            ]
        }
    ]}
);

-- Run auto-classification on the student table using our new profile
CALL SYSTEM$CLASSIFY(
    'uni_learning_db.landing.student',
    'uni_learning_db.governance.uni_classification_profile'
);

/*
   Inspect the classification and tagging results.
   The output shows every column alongside:
     PRIVACY_CATEGORY  – sensitivity level (IDENTIFIER, QUASI_IDENTIFIER, SENSITIVE)
     SEMANTIC_CATEGORY – real-world concept (NAME, EMAIL, PHONE_NUMBER, etc.)
     auto_pii tag      – our custom tag applied wherever semantic categories matched
*/
SELECT
    column_name,
    tag_database,
    tag_schema,
    tag_name,
    tag_value,
    apply_method
FROM TABLE(
    INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS(
        'landing.student', 'table'
    )
)
ORDER BY column_name, tag_name;

/*
   You will see:
     first_name, last_name  – SEMANTIC_CATEGORY = NAME;    auto_pii = 'pii'
     email                  – SEMANTIC_CATEGORY = EMAIL;   auto_pii = 'pii'
     phone_number           – SEMANTIC_CATEGORY = PHONE_NUMBER; auto_pii = 'pii'
     postcode               – SEMANTIC_CATEGORY = POSTAL_CODE;  auto_pii = 'pii'
     date_of_birth          – SEMANTIC_CATEGORY = DATE_OF_BIRTH; auto_pii = 'pii'
     city                   – SEMANTIC_CATEGORY = CITY;    auto_pii = 'pii'
     disability_flag        – May not be auto-detected (no standard semantic category);
                              manual tagging via the pii_tag from File 10 is recommended.
*/


/*==================================================================================================
   3. Column-Level Security with Masking Policies
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/security-column-intro
   ================================================================================================

   The platform's base masking policies (email_mask, phone_mask, dob_mask) were created in
   File 10_governance_masking_dq.sql and applied to bronze.student.

   In this section we go a step further: we attach masking policies directly to the
   auto_pii TAG so that any column automatically tagged across any table in the landing
   schema is masked without any per-column ALTER TABLE statement.

   This is TAG-BASED masking – the most scalable masking pattern in Snowflake.
   Add a new PII column to landing.student → auto-classification tags it → masking applies
   automatically. No manual ALTER TABLE required.

   Two policies are needed:
     mask_auto_pii_string – for VARCHAR PII columns (name, email, phone, postcode, city)
     mask_auto_pii_date   – for DATE PII columns (date_of_birth)
==================================================================================================*/

-- String masking policy: only uni_admin and uni_data_engineer see real values
CREATE OR REPLACE MASKING POLICY governance.mask_auto_pii_string
    AS (val VARCHAR) RETURNS VARCHAR ->
    CASE
        WHEN CURRENT_ROLE() IN ('UNI_ADMIN', 'UNI_DATA_ENGINEER', 'UNI_DATA_STEWARD')
            THEN val
        WHEN CURRENT_ROLE() = 'UNI_ANALYST'
            -- Analysts see first character + asterisks (enough to identify format, not person)
            THEN LEFT(val, 1) || REPEAT('*', GREATEST(LENGTH(val) - 1, 4))
        ELSE '*** REDACTED ***'
    END
    COMMENT = 'Tag-based string masking for auto-classified PII columns. Analysts see obfuscated values; all others see REDACTED.';

-- Date masking policy: year preserved, month and day replaced with 01-01
CREATE OR REPLACE MASKING POLICY governance.mask_auto_pii_date
    AS (val DATE) RETURNS DATE ->
    CASE
        WHEN CURRENT_ROLE() IN ('UNI_ADMIN', 'UNI_DATA_ENGINEER', 'UNI_DATA_STEWARD')
            THEN val
        ELSE
            -- Preserve year only; month and day become January 1st
            DATE_TRUNC('year', val)
    END
    COMMENT = 'Tag-based date masking for auto-classified PII columns. Non-privileged roles see birth year only.';

/*
   Attach both policies directly to the auto_pii tag.
   Any column tagged with auto_pii = 'pii' will automatically have these masking
   policies applied at query time – regardless of which table it lives in.
*/
ALTER TAG governance.auto_pii
    SET MASKING POLICY governance.mask_auto_pii_string,
        MASKING POLICY governance.mask_auto_pii_date;

-- ── Observe masking as the PUBLIC role (minimum privilege) ──────────────────
USE ROLE public;
-- The PUBLIC role is not in the allowed list – all PII columns will be masked
SELECT
    student_id,
    student_number,
    first_name,           -- masked → first letter + ****
    last_name,            -- masked → first letter + ****
    email,                -- masked → first letter + ****
    phone_number,         -- masked → first letter + ****
    date_of_birth,        -- masked → YYYY-01-01
    postcode,             -- masked → first letter + ****
    city,                 -- masked → first letter + ****
    nationality,          -- NOT tagged → visible
    year_of_study,        -- NOT tagged → visible
    disability_flag       -- NOT tagged → visible (manual tagging needed for full GDPR compliance)
FROM landing.student
LIMIT 20;

-- ── Observe masking as uni_analyst role ─────────────────────────────────────
USE ROLE uni_analyst;
-- Analysts see partial obfuscation – first character preserved to confirm format
SELECT
    student_number,
    first_name,
    last_name,
    email,
    phone_number,
    date_of_birth,
    year_of_study
FROM landing.student
LIMIT 20;

-- ── Confirm full visibility for uni_data_engineer ───────────────────────────
USE ROLE uni_data_engineer;
-- Data engineers see all PII in clear – needed for pipeline processing
SELECT
    student_number,
    first_name,
    last_name,
    email,
    phone_number,
    date_of_birth,
    postcode
FROM landing.student
LIMIT 20;


/*==================================================================================================
   4. Row-Level Security with Row Access Policies
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/security-row-intro
   ================================================================================================

   Row Access Policies (RAP) control which rows a role can see when querying a table.
   The policy is evaluated per-row at query time – invisible rows are excluded from
   all results, counts and aggregations.

   University use case:
     Departmental data analysts should only see students enrolled on courses within
     their own department. For example, a Mathematics faculty analyst should not be
     able to query Computer Science students.

   We implement this using a policy mapping table that associates roles with the
   departments they are permitted to see.
==================================================================================================*/

USE ROLE uni_data_steward;

-- Create the row policy mapping table in governance
CREATE OR REPLACE TABLE governance.student_row_policy_map (
    role_name          VARCHAR  COMMENT 'Snowflake role name (uppercase)',
    permitted_department VARCHAR COMMENT 'Department the role is allowed to query'
);

/*
   Policy map entries:
     uni_analyst          → Computing   (computing faculty analyst, sees CS/DS/AI/SE students)
     uni_data_engineer    → all depts   (not in map → falls through to admin bypass → sees all)

   You can add further roles and departments to extend this without changing the policy itself.
*/
INSERT INTO governance.student_row_policy_map (role_name, permitted_department)
VALUES
    ('UNI_ANALYST',   'Computing'),
    ('UNI_ANALYST',   'Mathematics');   -- analysts can see both Computing and Mathematics

/*
   The Row Access Policy.

   Logic:
     1. Administrators (uni_admin, accountadmin) bypass – they see every row.
     2. uni_data_engineer bypasses – needed for full pipeline access.
     3. All other roles: must have an entry in the mapping table where
        their role name matches and the permitted_department matches the
        student's enrolled course department.

   The policy is applied on the bronze.student table (joined to bronze.course
   at query time via silver.student_v to determine department).
   For simplicity we apply it directly on landing.student using the course_id.
*/
CREATE OR REPLACE ROW ACCESS POLICY governance.student_department_policy
    AS (course_id NUMBER) RETURNS BOOLEAN ->
        -- Admins and pipeline roles always bypass
        CURRENT_ROLE() IN ('UNI_ADMIN', 'ACCOUNTADMIN', 'SYSADMIN',
                           'UNI_DATA_ENGINEER', 'UNI_DATA_STEWARD')
        OR
        -- Role is in the map for the department associated with this course_id
        EXISTS (
            SELECT 1
            FROM governance.student_row_policy_map     rpm
            JOIN landing.course                        c
                ON  UPPER(rpm.permitted_department) = UPPER(c.department)
            WHERE
                UPPER(rpm.role_name) = CURRENT_ROLE()
                AND c.course_id      = course_id
        );

-- Apply the row access policy to landing.student on the course_id column
ALTER TABLE landing.student
    ADD ROW ACCESS POLICY governance.student_department_policy ON (course_id);

/*
   Test the policy as uni_analyst.
   uni_analyst is mapped to 'Computing' and 'Mathematics' in the policy map.
   BSc Computer Science (course_id 1), BSc Data Science (2), MSc AI (4),
   BSc Software Engineering (5) belong to Computing.
   BSc Mathematics (3) belongs to Mathematics.
   → uni_analyst should see all 20 students (all courses are Computing or Mathematics).

   To make the restriction visible, temporarily remove the Mathematics entry:
*/
DELETE FROM governance.student_row_policy_map
WHERE role_name = 'UNI_ANALYST' AND permitted_department = 'Mathematics';

USE ROLE uni_analyst;

-- Now uni_analyst should see only Computing students (BSc CS, BSc DS, MSc AI, BSc SE)
-- BSc Mathematics students (Chloe Roberts SN2024007, Zara Taylor SN2023007, etc.) are excluded
SELECT
    student_number,
    year_of_study,
    course_id,
    enrolment_status
FROM landing.student
ORDER BY course_id, student_number;

/*
   Result: Students on course_id = 3 (BSc Mathematics) are no longer visible.
   The total row count will be lower than 20.
   This is row-level security in action – the excluded rows are invisible at every layer.
*/

-- Restore Mathematics access for the analyst role before moving on
USE ROLE uni_data_steward;
INSERT INTO governance.student_row_policy_map (role_name, permitted_department)
VALUES ('UNI_ANALYST', 'Mathematics');

-- Confirm uni_data_engineer still sees all rows (policy bypass)
USE ROLE uni_data_engineer;
SELECT COUNT(*) AS total_students FROM landing.student;   -- expect 20


/*==================================================================================================
   5. Data Quality Monitoring with Data Metric Functions
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/data-quality-intro
   ================================================================================================

   File 10_governance_masking_dq.sql created five DMFs covering:
     - NULL student emails
     - Attendance records missing absence reasons
     - Exam percentages outside 0–100
     - Negative days_late values
     - Enrolment year mismatches

   In this section we:
     (a) Run the three system-provided DMFs for immediate ad hoc DQ insight
     (b) Create a new custom DMF: percentage consistency check (marks / max * 100 ≠ percentage)
     (c) Schedule it on bronze.exam_result and seed a bad row to trigger a violation
==================================================================================================*/

USE ROLE uni_admin;
USE WAREHOUSE uni_dev_wh;

-- ── (a) System-provided DMFs ────────────────────────────────────────────────

-- What percentage of student records have a NULL email?
SELECT SNOWFLAKE.CORE.NULL_PERCENT(
    SELECT email FROM landing.student
) AS pct_null_email;

-- Are there any duplicate student numbers? (should be 0)
SELECT SNOWFLAKE.CORE.DUPLICATE_COUNT(
    SELECT student_number FROM landing.student
) AS duplicate_student_numbers;

-- Average exam grade across all sitting records
SELECT SNOWFLAKE.CORE.AVG(
    SELECT percentage FROM landing.exam_result
) AS avg_exam_percentage;

-- What percentage of attendance records are missing a reason for absence?
SELECT SNOWFLAKE.CORE.NULL_PERCENT(
    SELECT reason_for_absence
    FROM landing.attendance
    WHERE attended = FALSE
) AS pct_absences_missing_reason;

-- ── (b) Custom DMF: exam percentage consistency check ───────────────────────
/*
   The AMS exports three columns: marks_obtained, max_marks, and percentage.
   The percentage should equal ROUND(marks_obtained / max_marks * 100, 2).
   Rounding errors beyond 0.5 percentage points indicate a calculation defect
   in the AMS export pipeline.
*/
CREATE OR REPLACE DATA METRIC FUNCTION governance.dq_exam_pct_consistency(
    arg_t TABLE(
        marks_obtained NUMBER,
        max_marks      NUMBER,
        percentage     NUMBER
    )
)
RETURNS NUMBER
AS
$$
    SELECT COUNT(*)
    FROM arg_t
    WHERE max_marks > 0
      AND ABS(
            percentage - ROUND((marks_obtained / max_marks) * 100, 2)
          ) > 0.5   -- flag discrepancies greater than 0.5 percentage points
$$
COMMENT = 'DQ: Count of exam result rows where percentage field does not match marks_obtained / max_marks * 100 (within 0.5pp tolerance).';

-- ── (c) Seed a bad row to test the DMF ──────────────────────────────────────
-- Insert a row where percentage (95.0) does not match marks_obtained/max_marks*100 (72.0/100*100 = 72.0)
INSERT INTO landing.exam_result
    (exam_result_id, student_id, module_id, exam_type, exam_date,
     marks_obtained, max_marks, percentage, grade_band, result, academic_year, src_system)
VALUES
    (9999, 1, 1, 'Final', '2025-01-24',
     72.0, 100.0, 95.0,           -- intentional mismatch: 72/100*100 = 72.0, not 95.0
     'Distinction', 'Distinction', '2024/25', 'AMS_TEST');

-- Also insert into bronze (simulating a pipeline that did not catch the error)
INSERT INTO bronze.exam_result
    (exam_result_id, student_id, module_id, exam_type, exam_date,
     marks_obtained, max_marks, percentage, grade_band, result, academic_year,
     _src_system, _landing_ts, _ingestion_ts, _batch_id, _record_hash)
VALUES
    (9999, 1, 1, 'Final', '2025-01-24',
     72.0, 100.0, 95.0,
     'Distinction', 'Distinction', '2024/25',
     'AMS_TEST', CURRENT_TIMESTAMP(), CURRENT_TIMESTAMP(),
     'BATCH_TEST',
     MD5('9999' || '1' || '1' || 'Final'));

-- Ad hoc: call the DMF to count inconsistent rows immediately
SELECT governance.dq_exam_pct_consistency(
    SELECT marks_obtained, max_marks, percentage
    FROM bronze.exam_result
) AS inconsistent_percentage_rows;
-- Expected: 1 (the row we just inserted)

-- Schedule the DMF to run automatically whenever data changes on the table
ALTER TABLE bronze.exam_result
    SET DATA_METRIC_SCHEDULE = 'TRIGGER_ON_CHANGES';

-- Attach the DMF to the bronze exam_result table
ALTER TABLE bronze.exam_result
    ADD DATA METRIC FUNCTION governance.dq_exam_pct_consistency
    ON (marks_obtained, max_marks, percentage);

/*
   The DMF will now fire automatically after every INSERT, UPDATE or MERGE
   on bronze.exam_result. Results accumulate in:
     SNOWFLAKE.LOCAL.DATA_QUALITY_MONITORING_RESULTS
   and are visible in Snowsight via:
     Data → Quality Monitoring

   You can also attach DMFs already created in File 10 to additional schedules.
   For example, to run the null-email check every 6 hours:
*/
ALTER TABLE bronze.student
    SET DATA_METRIC_SCHEDULE = 'USING CRON 0 */6 * * * UTC';

/*
   Recall the five DMFs defined in File 10_governance_masking_dq.sql
   and already attached to their tables with daily 06:00 UTC schedules:
     dq_student_null_email           → bronze.student
     dq_attendance_missing_reason    → bronze.attendance
     dq_exam_invalid_percentage      → bronze.exam_result
     dq_homework_negative_late       → bronze.homework_submission
     dq_enrollment_year_mismatch     → (ad hoc use)
*/


/*==================================================================================================
   6. Account Security Monitoring with the Trust Center
   ================================================================================================
   User-Guide:
   https://docs.snowflake.com/en/user-guide/trust-center/overview
   ================================================================================================

   The Trust Center provides automated, scheduled security scanning of your Snowflake account.
   Scanners check for common risks and compliance gaps, group findings by severity, and suggest
   remediation steps – without requiring manual SQL audits.

   Common Trust Center use cases relevant to a university platform:
     - Identify admin users without MFA enabled (UK Cyber Essentials requirement)
     - Find overly broad role grants (principle of least privilege)
     - Detect inactive service accounts not rotated in 90+ days
     - Flag network policy gaps (unrestricted IP access)
     - Identify tables storing PII without masking policies

   Before opening the Trust Center we need to grant admin access to it.
==================================================================================================*/

USE ROLE accountadmin;
GRANT APPLICATION ROLE SNOWFLAKE.TRUST_CENTER_ADMIN TO ROLE uni_admin;
USE ROLE uni_admin;

/*
   Navigate to the Trust Center in Snowsight:
   Hover over 'Governance & Security' in the Navigation Menu → click 'Trust Center'.
   You can open it in a separate browser tab if preferred.

   What you see on first load:
     1. Tabs: Findings | Scanner Packages
     2. Password Readiness pane    – shows accounts with weak password policies
     3. Open Security Violations   – summary count by severity
     4. Violations list            – filterable by status, severity and scanner package

   ── Enable the CIS Benchmarks Scanner Package ─────────────────────────────
   1. Click the 'Scanner Packages' tab
   2. Click 'CIS Benchmarks' to see its details and scanner list
   3. Click 'Enable Package'
   4. In the modal: set Frequency = Monthly
   5. Set minimum severity trigger = 'High' (appropriate for a university)
   6. Under Recipients: select 'Admin users' (will notify uni_admin role members)
   7. Click 'Continue' → confirm enablement

   Relevant CIS Benchmark scanners for the University platform:
     - MFA_ENFORCEMENT_CHECK    : confirms MFA is required for all admin users
     - NETWORK_POLICY_CHECK     : verifies IP allowlist policies are in place
     - PASSWORD_POLICY_CHECK    : validates password complexity requirements
     - PRIVILEGED_ACCESS_CHECK  : flags users with ACCOUNTADMIN granted directly

   ── Enable the Threat Intelligence Scanner Package ─────────────────────────
   Repeat the process for 'Threat Intelligence':
   1. Click 'Threat Intelligence' in the Scanner Packages list
   2. Click 'Enable Package' → set same Monthly schedule
   3. Confirm enablement

   Relevant Threat Intelligence scanners:
     - INACTIVE_USER_CHECK      : flags users who have not logged in for 90+ days
     - LEAKED_PASSWORD_CHECK    : detects credentials found in known breach databases
     - RISKY_IP_CHECK           : flags logins from unusual or high-risk IP ranges

   ── Review Findings ────────────────────────────────────────────────────────
   Once both packages are enabled (allow 1–2 minutes for initial scans):
   1. Click the 'Findings' tab
   2. Review the severity graph – Critical, High, Medium, Low
   3. Expand individual findings to see:
        - A plain-English summary of the violation
        - The affected object (user, role, table, etc.)
        - Recommended remediation steps with SQL examples

   Filtering tips:
     - Click a severity bar in the chart to filter the violations list
     - Use the Status dropdown to see only Open or Resolved findings
     - Use the Scanner Package dropdown to isolate CIS vs Threat Intelligence findings
     - Click the X next to any active filter pill to clear it

   University-specific action plan based on typical findings:
     CRITICAL  – Any finding: remediate within 24 hours (GDPR breach window)
     HIGH      – Remediate within 5 working days; notify Data Protection Officer
     MEDIUM    – Address in the next sprint cycle
     LOW       – Review quarterly; document accepted risks in DPO register
==================================================================================================*/


/*==================================================================================================
   RESET – Remove all objects created in this script
   ================================================================================================
   Run this block to restore the account to its state before this workshop.
   Core platform objects (from Files 01–11) are preserved.
==================================================================================================*/

USE ROLE accountadmin;

-- 1. Drop the data steward role
DROP ROLE IF EXISTS uni_data_steward;

-- 2. Remove tag-based masking from the auto_pii tag
ALTER TAG IF EXISTS governance.auto_pii
    UNSET MASKING POLICY governance.mask_auto_pii_string,
          MASKING POLICY governance.mask_auto_pii_date;

-- 3. Drop the masking policies created in this script
DROP MASKING POLICY IF EXISTS governance.mask_auto_pii_string;
DROP MASKING POLICY IF EXISTS governance.mask_auto_pii_date;

-- 4. Unset classification profile from landing schema and drop the profile
ALTER SCHEMA landing UNSET CLASSIFICATION_PROFILE;
DROP SNOWFLAKE.DATA_PRIVACY.CLASSIFICATION_PROFILE IF EXISTS
    uni_learning_db.governance.uni_classification_profile;

-- 5. Remove auto-applied system tags and custom auto_pii tag from landing.student
ALTER TABLE landing.student
    MODIFY
        COLUMN first_name    UNSET TAG governance.auto_pii,
                                        SNOWFLAKE.CORE.PRIVACY_CATEGORY,
                                        SNOWFLAKE.CORE.SEMANTIC_CATEGORY,
        COLUMN last_name     UNSET TAG governance.auto_pii,
                                        SNOWFLAKE.CORE.PRIVACY_CATEGORY,
                                        SNOWFLAKE.CORE.SEMANTIC_CATEGORY,
        COLUMN email         UNSET TAG governance.auto_pii,
                                        SNOWFLAKE.CORE.PRIVACY_CATEGORY,
                                        SNOWFLAKE.CORE.SEMANTIC_CATEGORY,
        COLUMN phone_number  UNSET TAG governance.auto_pii,
                                        SNOWFLAKE.CORE.PRIVACY_CATEGORY,
                                        SNOWFLAKE.CORE.SEMANTIC_CATEGORY,
        COLUMN postcode      UNSET TAG governance.auto_pii,
                                        SNOWFLAKE.CORE.PRIVACY_CATEGORY,
                                        SNOWFLAKE.CORE.SEMANTIC_CATEGORY,
        COLUMN date_of_birth UNSET TAG governance.auto_pii,
                                        SNOWFLAKE.CORE.PRIVACY_CATEGORY,
                                        SNOWFLAKE.CORE.SEMANTIC_CATEGORY,
        COLUMN city          UNSET TAG governance.auto_pii,
                                        SNOWFLAKE.CORE.PRIVACY_CATEGORY,
                                        SNOWFLAKE.CORE.SEMANTIC_CATEGORY;

-- 6. Drop the auto_pii tag
DROP TAG IF EXISTS governance.auto_pii;

-- 7. Remove row access policy from landing.student and drop it
ALTER TABLE landing.student
    DROP ROW ACCESS POLICY governance.student_department_policy;
DROP ROW ACCESS POLICY IF EXISTS governance.student_department_policy;

-- 8. Drop the row policy map
DROP TABLE IF EXISTS governance.student_row_policy_map;

-- 9. Remove the new DMF from bronze.exam_result and drop it
ALTER TABLE bronze.exam_result
    DROP DATA METRIC FUNCTION governance.dq_exam_pct_consistency
    ON (marks_obtained, max_marks, percentage);

ALTER TABLE bronze.exam_result
    UNSET DATA_METRIC_SCHEDULE;

ALTER TABLE bronze.student
    UNSET DATA_METRIC_SCHEDULE;

DROP FUNCTION IF EXISTS governance.dq_exam_pct_consistency(TABLE(NUMBER, NUMBER, NUMBER));

-- 10. Remove the seeded bad exam result rows
DELETE FROM landing.exam_result WHERE exam_result_id = 9999;
DELETE FROM bronze.exam_result  WHERE exam_result_id = 9999;

-- 11. Unset query tag and suspend warehouse
ALTER SESSION UNSET query_tag;
ALTER WAREHOUSE uni_dev_wh SUSPEND;

/*
   Workshop complete! You have covered:
     ✓ Creating a least-privilege Data Steward role with scoped grants
     ✓ Auto-classification profiles – automatic PII detection and tagging
     ✓ Tag-based masking – policies that follow columns across tables automatically
     ✓ Tiered masking – different visibility for public, analyst, engineer and admin roles
     ✓ Row Access Policies – department-scoped data visibility for faculty analysts
     ✓ System DMFs – NULL_PERCENT, DUPLICATE_COUNT, AVG on university data
     ✓ Custom DMF – exam percentage consistency validation with TRIGGER_ON_CHANGES
     ✓ Trust Center – enabling CIS Benchmarks and Threat Intelligence scanner packages

   Next: 06_cortex_analyst.sql
*/
