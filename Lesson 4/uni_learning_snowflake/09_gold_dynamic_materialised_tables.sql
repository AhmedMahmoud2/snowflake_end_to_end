/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         06_gold_dynamic_materialised_tables.sql
  Description:  Creates Gold Layer using Snowflake Dynamic Tables (auto-refreshed aggregations)
                and materialised summary tables. This layer powers dashboards, at-risk alerts,
                and tutor reporting. Data is refreshed on a configurable lag.
  Features used:
    - DYNAMIC TABLE (auto-refresh from silver)
    - Materialised summary tables (CTAS for workshop simplicity)
    - At-risk detection logic
    - Student performance scoring
***************************************************************************************************/

USE ROLE uni_data_engineer;
USE WAREHOUSE uni_de_wh;
USE DATABASE uni_learning_db;
USE SCHEMA gold;

-- ==========================================================
-- GOLD DYNAMIC TABLE: STUDENT ATTENDANCE SUMMARY
-- Auto-refreshes within 1 hour of silver layer updates
-- ==========================================================
CREATE OR REPLACE DYNAMIC TABLE gold.student_attendance_summary
    TARGET_LAG = '1 hour'
    WAREHOUSE = uni_de_wh
    COMMENT = 'Gold: per-student per-module attendance summary. Refreshes hourly.'
AS
SELECT
    student_id,
    student_number,
    student_name,
    course_name,
    year_of_study,
    module_id,
    module_code,
    module_name,
    COUNT(*)                                            AS total_sessions,
    SUM(CASE WHEN attended THEN 1 ELSE 0 END)          AS sessions_attended,
    SUM(CASE WHEN late_arrival THEN 1 ELSE 0 END)      AS late_arrivals,
    SUM(CASE WHEN NOT attended THEN 1 ELSE 0 END)      AS absences,
    ROUND(SUM(CASE WHEN attended THEN 1 ELSE 0 END) * 100.0 / NULLIF(COUNT(*),0), 1)  AS attendance_pct,
    MIN(session_date)                                   AS first_session_date,
    MAX(session_date)                                   AS last_session_date
FROM silver.attendance_v
GROUP BY 1,2,3,4,5,6,7,8;

-- ==========================================================
-- GOLD DYNAMIC TABLE: STUDENT HOMEWORK SUMMARY
-- ==========================================================
CREATE OR REPLACE DYNAMIC TABLE gold.student_homework_summary
    TARGET_LAG = '1 hour'
    WAREHOUSE = uni_de_wh
    COMMENT = 'Gold: per-student per-module homework performance summary.'
AS
SELECT
    student_id,
    student_number,
    student_name,
    course_name,
    year_of_study,
    module_id,
    module_code,
    module_name,
    COUNT(*)                                            AS total_assignments,
    SUM(CASE WHEN submitted_late THEN 1 ELSE 0 END)    AS late_submissions,
    ROUND(AVG(grade), 1)                               AS avg_homework_grade,
    MIN(grade)                                          AS min_homework_grade,
    MAX(grade)                                          AS max_homework_grade,
    ROUND(SUM(CASE WHEN submitted_late THEN 1 ELSE 0 END) * 100.0 / NULLIF(COUNT(*),0), 1) AS late_submission_pct,
    ROUND(SUM(CASE WHEN grade_band = 'Distinction' THEN 1 ELSE 0 END) * 100.0 / NULLIF(COUNT(*),0), 1) AS distinction_pct
FROM silver.homework_performance_v
GROUP BY 1,2,3,4,5,6,7,8;

-- ==========================================================
-- GOLD DYNAMIC TABLE: STUDENT EXAM SUMMARY
-- ==========================================================
CREATE OR REPLACE DYNAMIC TABLE gold.student_exam_summary
    TARGET_LAG = '1 hour'
    WAREHOUSE = uni_de_wh
    COMMENT = 'Gold: per-student per-module exam performance summary.'
AS
SELECT
    student_id,
    student_number,
    student_name,
    course_name,
    year_of_study,
    module_id,
    module_code,
    module_name,
    COUNT(*)                                            AS total_exams,
    ROUND(AVG(percentage), 1)                          AS avg_exam_grade,
    MIN(percentage)                                     AS min_exam_grade,
    MAX(percentage)                                     AS max_exam_grade,
    SUM(CASE WHEN is_pass THEN 1 ELSE 0 END)           AS exams_passed,
    SUM(CASE WHEN NOT is_pass THEN 1 ELSE 0 END)       AS exams_failed,
    ROUND(SUM(CASE WHEN is_pass THEN 1 ELSE 0 END) * 100.0 / NULLIF(COUNT(*),0), 1) AS pass_rate_pct
FROM silver.exam_performance_v
GROUP BY 1,2,3,4,5,6,7,8;

-- ==========================================================
-- GOLD: STUDENT OVERALL PERFORMANCE PROFILE
-- Combines attendance + homework + exam into a single profile per student
-- ==========================================================
CREATE OR REPLACE DYNAMIC TABLE gold.student_performance_profile
    TARGET_LAG = '1 hour'
    WAREHOUSE = uni_de_wh
    COMMENT = 'Gold: holistic per-student performance profile combining attendance, homework and exam data. Source for at-risk identification.'
AS
WITH att AS (
    SELECT student_id,
           ROUND(AVG(attendance_pct),1)    AS overall_attendance_pct,
           SUM(absences)                   AS total_absences
    FROM gold.student_attendance_summary
    GROUP BY 1
),
hw AS (
    SELECT student_id,
           ROUND(AVG(avg_homework_grade),1) AS overall_avg_homework_grade,
           SUM(total_assignments)           AS total_homework_assigned,
           SUM(late_submissions)            AS total_late_submissions,
           ROUND(SUM(late_submissions)*100.0/NULLIF(SUM(total_assignments),0),1) AS overall_late_pct
    FROM gold.student_homework_summary
    GROUP BY 1
),
ex AS (
    SELECT student_id,
           ROUND(AVG(avg_exam_grade),1)    AS overall_avg_exam_grade,
           SUM(exams_failed)               AS total_exams_failed
    FROM gold.student_exam_summary
    GROUP BY 1
),
ts AS (
    SELECT student_id,
           COUNT(*) AS tutoring_sessions_count,
           SUM(CASE WHEN is_concern THEN 1 ELSE 0 END) AS concern_sessions
    FROM silver.tutoring_engagement_v
    GROUP BY 1
)
SELECT
    s.student_id,
    s.student_number,
    s.full_name                                         AS student_name,
    s.course_name,
    s.course_level,
    s.department,
    s.year_of_study,
    s.personal_tutor_name,
    s.disability_flag,
    COALESCE(att.overall_attendance_pct, 0)            AS attendance_pct,
    COALESCE(att.total_absences, 0)                    AS total_absences,
    COALESCE(hw.overall_avg_homework_grade, 0)         AS avg_homework_grade,
    COALESCE(hw.total_homework_assigned, 0)            AS total_homework_assigned,
    COALESCE(hw.overall_late_pct, 0)                   AS late_submission_pct,
    COALESCE(ex.overall_avg_exam_grade, 0)             AS avg_exam_grade,
    COALESCE(ex.total_exams_failed, 0)                 AS exams_failed_count,
    COALESCE(ts.tutoring_sessions_count, 0)            AS tutoring_sessions_count,
    COALESCE(ts.concern_sessions, 0)                   AS concern_sessions,

    -- Composite engagement score (0-100)
    ROUND(
        (COALESCE(att.overall_attendance_pct,0) * 0.35) +
        (COALESCE(hw.overall_avg_homework_grade,0) * 0.35) +
        (COALESCE(ex.overall_avg_exam_grade,0) * 0.30)
    , 1)                                                AS engagement_score,

    -- At-risk classification
    CASE
        WHEN COALESCE(att.overall_attendance_pct,0) < 50
          OR COALESCE(hw.overall_avg_homework_grade,0) < 40
          OR COALESCE(ex.overall_avg_exam_grade,0) < 40
          THEN 'High Risk'
        WHEN COALESCE(att.overall_attendance_pct,0) < 70
          OR COALESCE(hw.overall_avg_homework_grade,0) < 50
          OR COALESCE(ex.overall_avg_exam_grade,0) < 50
          THEN 'At Risk'
        WHEN COALESCE(att.overall_attendance_pct,0) >= 90
         AND COALESCE(hw.overall_avg_homework_grade,0) >= 70
         AND COALESCE(ex.overall_avg_exam_grade,0) >= 70
          THEN 'High Performer'
        ELSE 'On Track'
    END                                                 AS risk_status

FROM silver.student_v s
LEFT JOIN att ON s.student_id = att.student_id
LEFT JOIN hw  ON s.student_id = hw.student_id
LEFT JOIN ex  ON s.student_id = ex.student_id
LEFT JOIN ts  ON s.student_id = ts.student_id;

-- ==========================================================
-- GOLD: MODULE ENGAGEMENT SUMMARY
-- ==========================================================
CREATE OR REPLACE DYNAMIC TABLE gold.module_engagement_summary
    TARGET_LAG = '1 hour'
    WAREHOUSE = uni_de_wh
    COMMENT = 'Gold: per-module engagement and performance metrics for academic quality reporting.'
AS
SELECT
    m.module_id,
    m.module_code,
    m.module_name,
    m.semester,
    m.year_of_study,
    COUNT(DISTINCT e.student_id)                                   AS enrolled_students,
    ROUND(AVG(att.attendance_pct),1)                              AS avg_attendance_pct,
    ROUND(AVG(hw.avg_homework_grade),1)                           AS avg_homework_grade,
    ROUND(AVG(ex.avg_exam_grade),1)                               AS avg_exam_grade,
    SUM(CASE WHEN pp.risk_status = 'High Risk' THEN 1 ELSE 0 END) AS high_risk_students,
    SUM(CASE WHEN pp.risk_status = 'At Risk'   THEN 1 ELSE 0 END) AS at_risk_students,
    SUM(CASE WHEN pp.risk_status = 'High Performer' THEN 1 ELSE 0 END) AS high_performers,
    ROUND(AVG(pp.engagement_score),1)                             AS avg_engagement_score
FROM bronze.module m
LEFT JOIN bronze.enrollment e  ON m.module_id = e.module_id
LEFT JOIN gold.student_attendance_summary att ON e.student_id=att.student_id AND e.module_id=att.module_id
LEFT JOIN gold.student_homework_summary   hw  ON e.student_id=hw.student_id  AND e.module_id=hw.module_id
LEFT JOIN gold.student_exam_summary       ex  ON e.student_id=ex.student_id  AND e.module_id=ex.module_id
LEFT JOIN gold.student_performance_profile pp ON e.student_id=pp.student_id
WHERE m.is_active = TRUE
GROUP BY 1,2,3,4,5;

-- ==========================================================
-- GOLD: TUTOR CASELOAD SUMMARY
-- ==========================================================
CREATE OR REPLACE DYNAMIC TABLE gold.tutor_caseload_summary
    TARGET_LAG = '1 hour'
    WAREHOUSE = uni_de_wh
    COMMENT = 'Gold: per-tutor caseload overview including at-risk student counts and session activity.'
AS
SELECT
    t.tutor_id,
    t.first_name || ' ' || t.last_name     AS tutor_name,
    t.department,
    t.role_title,
    COUNT(DISTINCT s.student_id)           AS total_tutees,
    SUM(CASE WHEN pp.risk_status = 'High Risk' THEN 1 ELSE 0 END) AS high_risk_tutees,
    SUM(CASE WHEN pp.risk_status = 'At Risk'   THEN 1 ELSE 0 END) AS at_risk_tutees,
    SUM(CASE WHEN pp.risk_status = 'High Performer' THEN 1 ELSE 0 END) AS high_performer_tutees,
    COUNT(DISTINCT ts.session_id)          AS total_sessions_conducted,
    ROUND(AVG(ts.duration_mins),0)         AS avg_session_duration_mins,
    MAX(ts.session_date)                   AS most_recent_session_date
FROM bronze.tutor t
LEFT JOIN silver.student_v              s  ON s.personal_tutor_id = t.tutor_id
LEFT JOIN gold.student_performance_profile pp ON s.student_id = pp.student_id
LEFT JOIN bronze.tutoring_session       ts ON ts.tutor_id = t.tutor_id
WHERE t.is_active = TRUE
GROUP BY 1,2,3,4;

-- ==========================================================
-- GOLD: WEEKLY ENGAGEMENT TREND (time-series)
-- ==========================================================
CREATE OR REPLACE DYNAMIC TABLE gold.weekly_engagement_trend
    TARGET_LAG = '1 hour'
    WAREHOUSE = uni_de_wh
    COMMENT = 'Gold: weekly attendance and submission activity for trend analysis and early warning.'
AS
SELECT
    DATE_TRUNC('week', session_date)                    AS week_start,
    COUNT(*)                                            AS total_sessions_scheduled,
    SUM(CASE WHEN attended THEN 1 ELSE 0 END)          AS sessions_attended,
    ROUND(SUM(CASE WHEN attended THEN 1 ELSE 0 END)*100.0/NULLIF(COUNT(*),0),1) AS weekly_attendance_pct,
    COUNT(DISTINCT student_id)                          AS active_students
FROM silver.attendance_v
GROUP BY 1
ORDER BY 1;
