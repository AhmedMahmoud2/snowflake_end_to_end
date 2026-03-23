/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         07_governance_masking_dq.sql
  Description:  Governance layer: data masking policies for student PII, data quality rules
                using Snowflake Data Metric Functions (DMFs), and classification tags.
                Aligned with UK GDPR, FERPA principles and university data protection policy.
***************************************************************************************************/

USE ROLE uni_data_engineer;
USE WAREHOUSE uni_de_wh;
USE DATABASE uni_learning_db;
USE SCHEMA governance;

-- ==========================================================
-- MASKING POLICIES (PII Protection)
-- ==========================================================

-- Email masking: show full email to data engineers, partial to analysts
CREATE OR REPLACE MASKING POLICY governance.email_mask
    AS (val VARCHAR) RETURNS VARCHAR ->
    CASE
        WHEN CURRENT_ROLE() IN ('UNI_ADMIN','UNI_DATA_ENGINEER') THEN val
        WHEN CURRENT_ROLE() = 'UNI_ANALYST'
            THEN REGEXP_REPLACE(val, '(^[^@]{1,3})[^@]*(@.*)', '\\1***\\2')
        ELSE '***REDACTED***'
    END
    COMMENT = 'Masks student email addresses for non-admin roles. Analysts see partial email.';

-- Phone number masking: last 4 digits only for analysts
CREATE OR REPLACE MASKING POLICY governance.phone_mask
    AS (val VARCHAR) RETURNS VARCHAR ->
    CASE
        WHEN CURRENT_ROLE() IN ('UNI_ADMIN','UNI_DATA_ENGINEER') THEN val
        WHEN CURRENT_ROLE() = 'UNI_ANALYST' THEN '****-****-' || RIGHT(val, 4)
        ELSE '***REDACTED***'
    END
    COMMENT = 'Masks student phone numbers. Analysts see last 4 digits only.';

-- Date of birth masking: year only for analysts
CREATE OR REPLACE MASKING POLICY governance.dob_mask
    AS (val DATE) RETURNS DATE ->
    CASE
        WHEN CURRENT_ROLE() IN ('UNI_ADMIN','UNI_DATA_ENGINEER') THEN val
        ELSE DATE_FROM_PARTS(YEAR(val), 1, 1)  -- Return Jan 1st of birth year only
    END
    COMMENT = 'Masks date of birth. Analysts see birth year only (Jan 1st returned).';

-- Apply masking policies to bronze student table
ALTER TABLE bronze.student
    MODIFY COLUMN email              SET MASKING POLICY governance.email_mask;
ALTER TABLE bronze.student
    MODIFY COLUMN phone_number       SET MASKING POLICY governance.phone_mask;
ALTER TABLE bronze.student
    MODIFY COLUMN date_of_birth      SET MASKING POLICY governance.dob_mask;

-- ==========================================================
-- DATA QUALITY RULES (Snowflake Data Metric Functions)
-- ==========================================================

USE ROLE uni_admin;

-- DQ Rule 1: Students with no email address
CREATE OR REPLACE DATA METRIC FUNCTION governance.dq_student_null_email(
    arg_t TABLE(email VARCHAR)
) RETURNS NUMBER
AS $$
    SELECT COUNT_IF(email IS NULL OR TRIM(email) = '') FROM arg_t
$$
COMMENT = 'DQ: Count of student records with NULL or blank email address.';

-- DQ Rule 2: Attendance records with attended=FALSE but no reason given
CREATE OR REPLACE DATA METRIC FUNCTION governance.dq_attendance_missing_reason(
    arg_t TABLE(attended BOOLEAN, reason_for_absence VARCHAR)
) RETURNS NUMBER
AS $$
    SELECT COUNT_IF(attended = FALSE AND reason_for_absence IS NULL) FROM arg_t
$$
COMMENT = 'DQ: Count of absence records where reason_for_absence is NULL.';

-- DQ Rule 3: Exam results with percentage out of valid range
CREATE OR REPLACE DATA METRIC FUNCTION governance.dq_exam_invalid_percentage(
    arg_t TABLE(percentage NUMBER)
) RETURNS NUMBER
AS $$
    SELECT COUNT_IF(percentage < 0 OR percentage > 100 OR percentage IS NULL) FROM arg_t
$$
COMMENT = 'DQ: Count of exam result records with percentage outside 0-100 range.';

-- DQ Rule 4: Homework submissions with negative days_late
CREATE OR REPLACE DATA METRIC FUNCTION governance.dq_homework_negative_late(
    arg_t TABLE(days_late NUMBER)
) RETURNS NUMBER
AS $$
    SELECT COUNT_IF(days_late < 0) FROM arg_t
$$
COMMENT = 'DQ: Count of homework submissions with negative days_late value (data defect).';

-- DQ Rule 5: Students enrolled in modules from wrong year level
CREATE OR REPLACE DATA METRIC FUNCTION governance.dq_enrollment_year_mismatch(
    arg_t TABLE(student_year NUMBER, module_year NUMBER)
) RETURNS NUMBER
AS $$
    SELECT COUNT_IF(ABS(student_year - module_year) > 1) FROM arg_t
$$
COMMENT = 'DQ: Count of enrolments where student year and module year differ by more than 1.';

-- Attach DMFs to bronze tables for automated quality monitoring
ALTER TABLE bronze.student
    ADD DATA METRIC FUNCTION governance.dq_student_null_email
    ON (email)
    SCHEDULE = 'USING CRON 0 6 * * * UTC';

ALTER TABLE bronze.attendance
    ADD DATA METRIC FUNCTION governance.dq_attendance_missing_reason
    ON (attended, reason_for_absence)
    SCHEDULE = 'USING CRON 0 6 * * * UTC';

ALTER TABLE bronze.exam_result
    ADD DATA METRIC FUNCTION governance.dq_exam_invalid_percentage
    ON (percentage)
    SCHEDULE = 'USING CRON 0 6 * * * UTC';

ALTER TABLE bronze.homework_submission
    ADD DATA METRIC FUNCTION governance.dq_homework_negative_late
    ON (days_late)
    SCHEDULE = 'USING CRON 0 6 * * * UTC';

-- ==========================================================
-- OBJECT TAGS (Data Classification)
-- ==========================================================

CREATE OR REPLACE TAG governance.pii_tag
    ALLOWED_VALUES 'DIRECT_PII','INDIRECT_PII','SENSITIVE','INTERNAL','PUBLIC'
    COMMENT = 'Data classification tag for GDPR and university data protection policy compliance.';

CREATE OR REPLACE TAG governance.data_domain_tag
    ALLOWED_VALUES 'STUDENT','ACADEMIC','ASSESSMENT','PASTORAL','ADMINISTRATIVE'
    COMMENT = 'Business domain tag for data lineage and ownership.';

-- Apply classification tags
ALTER TABLE bronze.student MODIFY COLUMN email            SET TAG governance.pii_tag = 'DIRECT_PII';
ALTER TABLE bronze.student MODIFY COLUMN phone_number     SET TAG governance.pii_tag = 'DIRECT_PII';
ALTER TABLE bronze.student MODIFY COLUMN date_of_birth    SET TAG governance.pii_tag = 'DIRECT_PII';
ALTER TABLE bronze.student MODIFY COLUMN student_number   SET TAG governance.pii_tag = 'DIRECT_PII';
ALTER TABLE bronze.student                                SET TAG governance.data_domain_tag = 'STUDENT';
ALTER TABLE bronze.exam_result                            SET TAG governance.data_domain_tag = 'ASSESSMENT';
ALTER TABLE bronze.homework_submission                    SET TAG governance.data_domain_tag = 'ASSESSMENT';
ALTER TABLE bronze.attendance                             SET TAG governance.data_domain_tag = 'ACADEMIC';
ALTER TABLE bronze.tutoring_session                       SET TAG governance.data_domain_tag = 'PASTORAL';
