/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         08_semantic_layer_cortex.sql
  Description:  Semantic Layer views optimised for Cortex Analyst (NLP-to-SQL).
                Views use business-friendly column names, clear comments, and pre-joined
                structures so tutors can ask natural language questions like:
                  "Show me students at risk of failing in Computer Science"
                  "Which modules have the lowest attendance this semester?"
                  "How many tutoring sessions did James Harrison conduct last month?"
                Also creates the Cortex Search Service for free-text search over
                tutoring session notes and learning flags.
***************************************************************************************************/

USE ROLE uni_data_engineer;
USE WAREHOUSE uni_de_wh;
USE DATABASE uni_learning_db;
USE SCHEMA semantic_layer;

-- ==========================================================
-- SEMANTIC VIEW: STUDENT ENGAGEMENT OVERVIEW
-- Business-facing: for tutors asking about student engagement
-- ==========================================================
CREATE OR REPLACE VIEW semantic_layer.student_engagement_v
COMMENT = 'Business-friendly view of student engagement data. Combines attendance, homework and exam performance. Designed for Cortex Analyst NLP queries by academic staff.'
AS
SELECT
    pp.student_id,
    pp.student_number                   AS "Student Number",
    pp.student_name                     AS "Student Name",
    pp.course_name                      AS "Course",
    pp.course_level                     AS "Course Level",
    pp.department                       AS "Department",
    pp.year_of_study                    AS "Year of Study",
    pp.personal_tutor_name              AS "Personal Tutor",
    pp.disability_flag                  AS "Disability Support Registered",
    pp.attendance_pct                   AS "Attendance Percentage",
    pp.total_absences                   AS "Total Absences",
    pp.avg_homework_grade               AS "Average Homework Grade",
    pp.total_homework_assigned          AS "Total Homework Assigned",
    pp.late_submission_pct              AS "Late Submission Percentage",
    pp.avg_exam_grade                   AS "Average Exam Grade",
    pp.exams_failed_count               AS "Exams Failed",
    pp.tutoring_sessions_count          AS "Tutoring Sessions Attended",
    pp.concern_sessions                 AS "Sessions with Concern Raised",
    pp.engagement_score                 AS "Engagement Score",
    pp.risk_status                      AS "Risk Status"
FROM gold.student_performance_profile pp;

-- Grant analyst access
GRANT SELECT ON VIEW semantic_layer.student_engagement_v TO ROLE PUBLIC;

-- ==========================================================
-- SEMANTIC VIEW: MODULE PERFORMANCE OVERVIEW
-- ==========================================================
CREATE OR REPLACE VIEW semantic_layer.module_performance_v
COMMENT = 'Business-friendly view of module-level performance for academic quality review and Cortex Analyst queries.'
AS
SELECT
    m.module_id,
    m.module_code                       AS "Module Code",
    m.module_name                       AS "Module Name",
    ms.enrolled_students                AS "Enrolled Students",
    ms.avg_attendance_pct               AS "Average Attendance Percentage",
    ms.avg_homework_grade               AS "Average Homework Grade",
    ms.avg_exam_grade                   AS "Average Exam Grade",
    ms.avg_engagement_score             AS "Average Engagement Score",
    ms.high_risk_students               AS "High Risk Students",
    ms.at_risk_students                 AS "At Risk Students",
    ms.high_performers                  AS "High Performing Students",
    m.semester                          AS "Semester",
    m.year_of_study                     AS "Year of Study",
    t.first_name || ' ' || t.last_name  AS "Module Leader"
FROM bronze.module m
JOIN gold.module_engagement_summary ms ON m.module_id = ms.module_id
JOIN bronze.tutor t ON m.lead_tutor_id = t.tutor_id;

GRANT SELECT ON VIEW semantic_layer.module_performance_v TO ROLE PUBLIC;

-- ==========================================================
-- SEMANTIC VIEW: TUTOR ACTIVITY OVERVIEW
-- ==========================================================
CREATE OR REPLACE VIEW semantic_layer.tutor_activity_v
COMMENT = 'Business-friendly view of tutor caseload and session activity for Cortex Analyst queries.'
AS
SELECT
    tc.tutor_id,
    tc.tutor_name                       AS "Tutor Name",
    tc.department                       AS "Department",
    tc.role_title                       AS "Role",
    tc.total_tutees                     AS "Total Tutees",
    tc.high_risk_tutees                 AS "High Risk Tutees",
    tc.at_risk_tutees                   AS "At Risk Tutees",
    tc.high_performer_tutees            AS "High Performing Tutees",
    tc.total_sessions_conducted         AS "Sessions Conducted",
    tc.avg_session_duration_mins        AS "Average Session Duration (mins)",
    tc.most_recent_session_date         AS "Most Recent Session"
FROM gold.tutor_caseload_summary tc;

GRANT SELECT ON VIEW semantic_layer.tutor_activity_v TO ROLE PUBLIC;

-- ==========================================================
-- SEMANTIC VIEW: AT-RISK STUDENTS (simplified for quick queries)
-- ==========================================================
CREATE OR REPLACE VIEW semantic_layer.at_risk_students_v
COMMENT = 'Filtered view of students currently classified as At Risk or High Risk. Primary view for tutor intervention planning.'
AS
SELECT
    "Student Number",
    "Student Name",
    "Course",
    "Year of Study",
    "Personal Tutor",
    "Attendance Percentage",
    "Average Homework Grade",
    "Average Exam Grade",
    "Engagement Score",
    "Risk Status",
    "Tutoring Sessions Attended",
    "Disability Support Registered"
FROM semantic_layer.student_engagement_v
WHERE "Risk Status" IN ('At Risk','High Risk')
ORDER BY "Engagement Score" ASC;

GRANT SELECT ON VIEW semantic_layer.at_risk_students_v TO ROLE PUBLIC;

-- ==========================================================
-- CORTEX SEARCH SERVICE: Tutoring Notes and Learning Flags
-- Enables free-text search over tutoring session notes
-- ==========================================================
USE ROLE uni_admin;
USE WAREHOUSE uni_cortex_wh;

CREATE OR REPLACE CORTEX SEARCH SERVICE uni_learning_db.semantic_layer.tutoring_notes_search
    ON topics_discussed
    ATTRIBUTES student_name, tutor_name, session_date, outcome, session_type
    WAREHOUSE = uni_cortex_wh
    TARGET_LAG = '1 hour'
    AS (
        SELECT
            topics_discussed,
            student_name,
            tutor_name,
            session_date,
            outcome,
            session_type,
            student_number,
            year_of_study,
            course_name
        FROM silver.tutoring_engagement_v
        WHERE topics_discussed IS NOT NULL
    )
    COMMENT = 'Cortex Search Service over tutoring session notes. Enables semantic search: find all sessions mentioning exam anxiety, attendance issues, etc.';

CREATE OR REPLACE CORTEX SEARCH SERVICE uni_learning_db.semantic_layer.learning_flags_search
    ON description
    ATTRIBUTES student_name, flag_type, flag_status, raised_by_tutor, flag_date
    WAREHOUSE = uni_cortex_wh
    TARGET_LAG = '1 hour'
    AS (
        SELECT
            description,
            student_name,
            flag_type,
            flag_status,
            raised_by_tutor,
            flag_date,
            student_number,
            course_name,
            year_of_study
        FROM silver.learning_flag_v
        WHERE description IS NOT NULL
    )
    COMMENT = 'Cortex Search Service over student learning flags. Enables semantic search across all tutor-raised alerts and welfare concerns.';

GRANT USAGE ON CORTEX SEARCH SERVICE uni_learning_db.semantic_layer.tutoring_notes_search  TO ROLE uni_analyst;
GRANT USAGE ON CORTEX SEARCH SERVICE uni_learning_db.semantic_layer.learning_flags_search   TO ROLE uni_analyst;
