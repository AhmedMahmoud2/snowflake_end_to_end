/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         04_bronze_tables.sql
  Description:  Creates Bronze Layer tables. Data is ingested from Landing with audit metadata added.
                Bronze is the immutable historical record - data is appended, never updated.
                Additional columns: _batch_id, _record_hash, _src_system, _ingestion_ts
  Pattern:      CTAS from Landing + audit columns. In production this would be driven by
                Snowflake Tasks + Streams for incremental loading.
***************************************************************************************************/

USE ROLE uni_data_engineer;
USE WAREHOUSE uni_de_wh;
USE DATABASE uni_learning_db;
USE SCHEMA bronze;

-- ==========================================================
-- BRONZE: STUDENT
-- ==========================================================
CREATE OR REPLACE TABLE bronze.student
COMMENT = 'Bronze: student records with full audit trail. Immutable - append only.'
AS
SELECT
    student_id,
    student_number,
    first_name,
    last_name,
    gender,
    date_of_birth,
    email,
    phone_number,
    city,
    postcode,
    nationality,
    course_id,
    year_of_study,
    personal_tutor_id,
    disability_flag,
    enrolment_status,
    enrolment_date,
    expected_graduation,
    src_system                                          AS _src_system,
    _load_ts                                            AS _landing_ts,
    CURRENT_TIMESTAMP()                                 AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD')     AS _batch_id,
    MD5(student_number || email || enrolment_status)    AS _record_hash
FROM landing.student;

-- ==========================================================
-- BRONZE: TUTOR
-- ==========================================================
CREATE OR REPLACE TABLE bronze.tutor
COMMENT = 'Bronze: tutor and academic staff records with audit metadata.'
AS
SELECT
    tutor_id, staff_number, first_name, last_name, email,
    department, specialisation, role_title, is_active,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(staff_number || email) AS _record_hash
FROM landing.tutor;

-- ==========================================================
-- BRONZE: COURSE
-- ==========================================================
CREATE OR REPLACE TABLE bronze.course
COMMENT = 'Bronze: course catalogue with audit metadata.'
AS
SELECT
    course_id, course_code, course_name, department, level,
    duration_years, max_credits, is_active,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(course_code || course_name) AS _record_hash
FROM landing.course;

-- ==========================================================
-- BRONZE: MODULE
-- ==========================================================
CREATE OR REPLACE TABLE bronze.module
COMMENT = 'Bronze: module catalogue with audit metadata.'
AS
SELECT
    module_id, module_code, module_name, course_id, year_of_study,
    credits, delivery_mode, lead_tutor_id, semester, is_active,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(module_code || module_name) AS _record_hash
FROM landing.module;

-- ==========================================================
-- BRONZE: ENROLLMENT
-- ==========================================================
CREATE OR REPLACE TABLE bronze.enrollment
COMMENT = 'Bronze: enrolment records. Partitioned by academic year for efficient pruning.'
CLUSTER BY (academic_year)
AS
SELECT
    enrollment_id, student_id, module_id, academic_year,
    enrollment_date, status, completion_date,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(enrollment_id::VARCHAR || student_id::VARCHAR || module_id::VARCHAR) AS _record_hash
FROM landing.enrollment;

-- ==========================================================
-- BRONZE: ATTENDANCE
-- ==========================================================
CREATE OR REPLACE TABLE bronze.attendance
COMMENT = 'Bronze: attendance records. Clustered by session_date for time-series queries.'
CLUSTER BY (session_date)
AS
SELECT
    attendance_id, student_id, module_id, session_date,
    session_type, attended, late_arrival, reason_for_absence,
    recorded_by_tutor_id,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(attendance_id::VARCHAR || student_id::VARCHAR || session_date::VARCHAR) AS _record_hash
FROM landing.attendance;

-- ==========================================================
-- BRONZE: HOMEWORK SUBMISSION
-- ==========================================================
CREATE OR REPLACE TABLE bronze.homework_submission
COMMENT = 'Bronze: homework submissions. VARIANT feedback field preserved as-is from AMS.'
CLUSTER BY (submission_date)
AS
SELECT
    submission_id, student_id, module_id, assignment_title,
    due_date, submission_date, days_late, grade, grade_band,
    feedback,  -- VARIANT preserved as-is from source
    tutor_id,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(submission_id::VARCHAR || student_id::VARCHAR || assignment_title) AS _record_hash
FROM landing.homework_submission;

-- ==========================================================
-- BRONZE: EXAM RESULT
-- ==========================================================
CREATE OR REPLACE TABLE bronze.exam_result
COMMENT = 'Bronze: exam results. Clustered by exam_date for time-series analysis.'
CLUSTER BY (exam_date)
AS
SELECT
    exam_result_id, student_id, module_id, exam_type,
    exam_date, marks_obtained, max_marks, percentage,
    grade_band, result, academic_year,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(exam_result_id::VARCHAR || student_id::VARCHAR || module_id::VARCHAR || exam_type) AS _record_hash
FROM landing.exam_result;

-- ==========================================================
-- BRONZE: TUTORING SESSION
-- ==========================================================
CREATE OR REPLACE TABLE bronze.tutoring_session
COMMENT = 'Bronze: tutoring sessions with VARIANT action_points preserved from TMS.'
AS
SELECT
    session_id, student_id, tutor_id, session_date,
    session_type, duration_mins, topics_discussed,
    action_points,  -- VARIANT
    follow_up_required, follow_up_date, outcome,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(session_id::VARCHAR || student_id::VARCHAR || session_date::VARCHAR) AS _record_hash
FROM landing.tutoring_session;

-- ==========================================================
-- BRONZE: LEARNING FLAG
-- ==========================================================
CREATE OR REPLACE TABLE bronze.learning_flag
COMMENT = 'Bronze: student learning flags. Append-only audit of all flags ever raised.'
AS
SELECT
    flag_id, student_id, flag_type, flag_date,
    raised_by_tutor_id, description, status,
    resolution_date, resolution_notes,
    src_system AS _src_system, _load_ts AS _landing_ts,
    CURRENT_TIMESTAMP() AS _ingestion_ts,
    'BATCH_' || TO_CHAR(CURRENT_DATE(),'YYYYMMDD') AS _batch_id,
    MD5(flag_id::VARCHAR || student_id::VARCHAR || flag_type) AS _record_hash
FROM landing.learning_flag;
