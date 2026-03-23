/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         05_silver_views.sql
  Description:  Creates Silver Layer views. Applies cleaning, validation, null handling,
                type normalisation and business-key joins. No aggregation at this layer.
                Silver views reference Bronze tables to ensure single source of truth.
***************************************************************************************************/

USE ROLE uni_data_engineer;
USE WAREHOUSE uni_de_wh;
USE DATABASE uni_learning_db;
USE SCHEMA silver;

-- ==========================================================
-- SILVER: STUDENT (cleaned + enriched with course/tutor names)
-- ==========================================================
CREATE OR REPLACE VIEW silver.student_v
COMMENT = 'Silver: cleaned student records joined with course and personal tutor details.'
AS
SELECT
    s.student_id,
    s.student_number,
    INITCAP(TRIM(s.first_name))                             AS first_name,
    INITCAP(TRIM(s.last_name))                              AS last_name,
    INITCAP(TRIM(s.first_name)) || ' ' || INITCAP(TRIM(s.last_name)) AS full_name,
    UPPER(s.gender)                                         AS gender,
    s.date_of_birth,
    DATEDIFF('year', s.date_of_birth, CURRENT_DATE())      AS age,
    LOWER(TRIM(s.email))                                    AS email,
    s.phone_number,
    INITCAP(s.city)                                         AS city,
    UPPER(s.postcode)                                       AS postcode,
    COALESCE(s.nationality, 'Unknown')                      AS nationality,
    s.course_id,
    c.course_code,
    c.course_name,
    c.level                                                 AS course_level,
    c.department,
    s.year_of_study,
    s.personal_tutor_id,
    t.first_name || ' ' || t.last_name                     AS personal_tutor_name,
    t.email                                                 AS personal_tutor_email,
    s.disability_flag,
    s.enrolment_status,
    s.enrolment_date,
    s.expected_graduation,
    s._ingestion_ts                                         AS _bronze_ts
FROM bronze.student s
LEFT JOIN bronze.course c  ON s.course_id = c.course_id
LEFT JOIN bronze.tutor  t  ON s.personal_tutor_id = t.tutor_id
WHERE s.enrolment_status != 'Withdrawn';

-- ==========================================================
-- SILVER: ENROLLMENT (enriched with student, module and course context)
-- ==========================================================
CREATE OR REPLACE VIEW silver.enrollment_v
COMMENT = 'Silver: enrolment records enriched with student, module and course details.'
AS
SELECT
    e.enrollment_id,
    e.student_id,
    s.student_number,
    s.full_name                     AS student_name,
    s.course_name,
    s.year_of_study                 AS student_year,
    e.module_id,
    m.module_code,
    m.module_name,
    m.credits,
    m.delivery_mode,
    m.semester,
    m.year_of_study                 AS module_year,
    t.first_name || ' ' || t.last_name AS module_lead_tutor,
    e.academic_year,
    e.enrollment_date,
    e.status                        AS enrollment_status,
    e.completion_date,
    e._ingestion_ts                 AS _bronze_ts
FROM bronze.enrollment e
JOIN silver.student_v   s ON e.student_id = s.student_id
JOIN bronze.module      m ON e.module_id  = m.module_id
JOIN bronze.tutor       t ON m.lead_tutor_id = t.tutor_id;

-- ==========================================================
-- SILVER: ATTENDANCE (enriched + attendance rate computed)
-- ==========================================================
CREATE OR REPLACE VIEW silver.attendance_v
COMMENT = 'Silver: attendance records joined with student and module context. Late arrivals counted as attended.'
AS
SELECT
    a.attendance_id,
    a.student_id,
    s.student_number,
    s.full_name                     AS student_name,
    s.course_name,
    s.year_of_study,
    a.module_id,
    m.module_code,
    m.module_name,
    a.session_date,
    DAYNAME(a.session_date)         AS day_of_week,
    a.session_type,
    a.attended,
    a.late_arrival,
    CASE WHEN a.attended THEN 'Present'
         WHEN a.late_arrival THEN 'Late'
         ELSE 'Absent' END          AS attendance_status,
    a.reason_for_absence,
    rt.first_name || ' ' || rt.last_name AS recorded_by_tutor,
    a._ingestion_ts                 AS _bronze_ts
FROM bronze.attendance a
JOIN silver.student_v   s  ON a.student_id = s.student_id
JOIN bronze.module      m  ON a.module_id  = m.module_id
JOIN bronze.tutor       rt ON a.recorded_by_tutor_id = rt.tutor_id;

-- ==========================================================
-- SILVER: HOMEWORK PERFORMANCE (with parsed feedback fields)
-- ==========================================================
CREATE OR REPLACE VIEW silver.homework_performance_v
COMMENT = 'Silver: homework submissions with parsed VARIANT feedback and performance context.'
AS
SELECT
    h.submission_id,
    h.student_id,
    s.student_number,
    s.full_name                                     AS student_name,
    s.course_name,
    s.year_of_study,
    h.module_id,
    m.module_code,
    m.module_name,
    h.assignment_title,
    h.due_date,
    h.submission_date,
    h.days_late,
    CASE WHEN h.days_late > 0 THEN TRUE ELSE FALSE END AS submitted_late,
    h.grade,
    h.grade_band,
    h.feedback:overall::VARCHAR                     AS feedback_overall,
    h.feedback:comment::VARCHAR                     AS feedback_comment,
    h.feedback:area_for_improvement::VARCHAR        AS area_for_improvement,
    t.first_name || ' ' || t.last_name             AS marking_tutor,
    h._ingestion_ts                                 AS _bronze_ts
FROM bronze.homework_submission h
JOIN silver.student_v   s ON h.student_id = s.student_id
JOIN bronze.module      m ON h.module_id  = m.module_id
JOIN bronze.tutor       t ON h.tutor_id   = t.tutor_id;

-- ==========================================================
-- SILVER: EXAM PERFORMANCE
-- ==========================================================
CREATE OR REPLACE VIEW silver.exam_performance_v
COMMENT = 'Silver: exam results enriched with student and module context.'
AS
SELECT
    e.exam_result_id,
    e.student_id,
    s.student_number,
    s.full_name                     AS student_name,
    s.course_name,
    s.year_of_study,
    e.module_id,
    m.module_code,
    m.module_name,
    e.exam_type,
    e.exam_date,
    e.marks_obtained,
    e.max_marks,
    e.percentage,
    e.grade_band,
    e.result,
    e.academic_year,
    CASE WHEN e.result IN ('Pass','Merit','Distinction','CompensatedPass') THEN TRUE ELSE FALSE END AS is_pass,
    e._ingestion_ts                 AS _bronze_ts
FROM bronze.exam_result e
JOIN silver.student_v   s ON e.student_id = s.student_id
JOIN bronze.module      m ON e.module_id  = m.module_id;

-- ==========================================================
-- SILVER: TUTORING ENGAGEMENT (with parsed action points)
-- ==========================================================
CREATE OR REPLACE VIEW silver.tutoring_engagement_v
COMMENT = 'Silver: tutoring sessions with student, tutor context and parsed action points.'
AS
SELECT
    ts.session_id,
    ts.student_id,
    s.student_number,
    s.full_name                             AS student_name,
    s.course_name,
    s.year_of_study,
    ts.tutor_id,
    t.first_name || ' ' || t.last_name     AS tutor_name,
    t.department                            AS tutor_department,
    t.role_title                            AS tutor_role,
    ts.session_date,
    ts.session_type,
    ts.duration_mins,
    ts.topics_discussed,
    ts.action_points:actions::ARRAY         AS action_points_list,
    ts.action_points:review_in_weeks::NUMBER AS review_in_weeks,
    ts.follow_up_required,
    ts.follow_up_date,
    ts.outcome,
    CASE WHEN ts.outcome IN ('Concern Raised','Referral to Support Services') THEN TRUE ELSE FALSE END AS is_concern,
    ts._ingestion_ts                        AS _bronze_ts
FROM bronze.tutoring_session ts
JOIN silver.student_v   s ON ts.student_id = s.student_id
JOIN bronze.tutor       t ON ts.tutor_id   = t.tutor_id;

-- ==========================================================
-- SILVER: LEARNING FLAGS
-- ==========================================================
CREATE OR REPLACE VIEW silver.learning_flag_v
COMMENT = 'Silver: learning flags with student and tutor context.'
AS
SELECT
    lf.flag_id,
    lf.student_id,
    s.student_number,
    s.full_name                             AS student_name,
    s.course_name,
    s.year_of_study,
    lf.flag_type,
    lf.flag_date,
    t.first_name || ' ' || t.last_name     AS raised_by_tutor,
    lf.description,
    lf.status                               AS flag_status,
    lf.resolution_date,
    lf.resolution_notes,
    DATEDIFF('day', lf.flag_date, COALESCE(lf.resolution_date, CURRENT_DATE())) AS days_open,
    lf._ingestion_ts                        AS _bronze_ts
FROM bronze.learning_flag lf
JOIN silver.student_v   s ON lf.student_id = s.student_id
JOIN bronze.tutor       t ON lf.raised_by_tutor_id = t.tutor_id;
