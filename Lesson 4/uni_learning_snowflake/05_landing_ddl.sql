/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         02_landing_ddl.sql
  Description:  Creates all Landing Zone tables. Raw data exactly as received from source systems.
                No transformation, no business rules applied at this layer.
  Source Systems: SIS (Student Information System), VLE (Virtual Learning Environment),
                  AMS (Assessment Management System), TMS (Tutoring Management System)
***************************************************************************************************/

USE ROLE uni_data_engineer;
USE WAREHOUSE uni_de_wh;
USE DATABASE uni_learning_db;
USE SCHEMA landing;

-- ==========================================================
-- REFERENCE / DIMENSION TABLES
-- ==========================================================

CREATE OR REPLACE TABLE landing.student (
    student_id          NUMBER(10,0)    NOT NULL        COMMENT 'Surrogate key from SIS',
    student_number      VARCHAR(12)     NOT NULL        COMMENT 'Official student number e.g. SN2024001',
    first_name          VARCHAR(60)     NOT NULL,
    last_name           VARCHAR(60)     NOT NULL,
    gender              VARCHAR(10),
    date_of_birth       DATE,
    email               VARCHAR(120)    NOT NULL        COMMENT 'University email address',
    phone_number        VARCHAR(20),
    city                VARCHAR(80),
    postcode            VARCHAR(10),
    nationality         VARCHAR(60),
    course_id           NUMBER(10,0)                    COMMENT 'FK to course table',
    year_of_study       NUMBER(1,0)                     COMMENT '1, 2, 3 or 4 for extended programmes',
    personal_tutor_id   NUMBER(10,0)                    COMMENT 'FK to tutor table',
    disability_flag     BOOLEAN         DEFAULT FALSE   COMMENT 'Disability Support Services registered',
    enrolment_status    VARCHAR(20)     DEFAULT 'Active' COMMENT 'Active | Suspended | Withdrawn | Graduated',
    enrolment_date      DATE,
    expected_graduation DATE,
    src_system          VARCHAR(50)     DEFAULT 'SIS'   COMMENT 'Source system identifier',
    _load_ts            TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw student demographic and enrolment records from Student Information System (SIS).';

CREATE OR REPLACE TABLE landing.tutor (
    tutor_id        NUMBER(10,0)    NOT NULL,
    staff_number    VARCHAR(12)     NOT NULL            COMMENT 'HR staff number e.g. T001',
    first_name      VARCHAR(60)     NOT NULL,
    last_name       VARCHAR(60)     NOT NULL,
    email           VARCHAR(120)    NOT NULL,
    department      VARCHAR(100),
    specialisation  VARCHAR(200),
    role_title      VARCHAR(100),
    is_active       BOOLEAN         DEFAULT TRUE,
    src_system      VARCHAR(50)     DEFAULT 'HR_SYSTEM',
    _load_ts        TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw tutor and academic staff records from HR System.';

CREATE OR REPLACE TABLE landing.course (
    course_id       NUMBER(10,0)    NOT NULL,
    course_code     VARCHAR(20)     NOT NULL            COMMENT 'e.g. CS-BSC, AI-MSC',
    course_name     VARCHAR(200)    NOT NULL,
    department      VARCHAR(100),
    level           VARCHAR(20)                         COMMENT 'Undergraduate | Postgraduate',
    duration_years  NUMBER(1,0),
    max_credits     NUMBER(5,0),
    is_active       BOOLEAN         DEFAULT TRUE,
    src_system      VARCHAR(50)     DEFAULT 'SIS',
    _load_ts        TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw course catalogue from Student Information System.';

CREATE OR REPLACE TABLE landing.module (
    module_id       NUMBER(10,0)    NOT NULL,
    module_code     VARCHAR(20)     NOT NULL            COMMENT 'e.g. CS1001, AI7002',
    module_name     VARCHAR(200)    NOT NULL,
    course_id       NUMBER(10,0)                        COMMENT 'Primary course offering this module',
    year_of_study   NUMBER(1,0),
    credits         NUMBER(3,0),
    delivery_mode   VARCHAR(50)                         COMMENT 'Lecture | Lecture+Lab | Seminar | Online',
    lead_tutor_id   NUMBER(10,0),
    semester        VARCHAR(20)                         COMMENT 'Autumn | Spring | Full Year',
    is_active       BOOLEAN         DEFAULT TRUE,
    src_system      VARCHAR(50)     DEFAULT 'SIS',
    _load_ts        TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw module catalogue. A module is a unit of study within a course.';

-- ==========================================================
-- TRANSACTIONAL / FACT TABLES
-- ==========================================================

CREATE OR REPLACE TABLE landing.enrollment (
    enrollment_id       NUMBER(10,0)    NOT NULL,
    student_id          NUMBER(10,0)    NOT NULL,
    module_id           NUMBER(10,0)    NOT NULL,
    academic_year       VARCHAR(10)                     COMMENT 'e.g. 2024/25',
    enrollment_date     DATE,
    status              VARCHAR(20)     DEFAULT 'Active' COMMENT 'Active | Withdrawn | Completed | Deferred',
    completion_date     DATE,
    src_system          VARCHAR(50)     DEFAULT 'SIS',
    _load_ts            TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw student module enrolment records. One row per student-module combination per academic year.';

CREATE OR REPLACE TABLE landing.attendance (
    attendance_id           NUMBER(10,0)    NOT NULL,
    student_id              NUMBER(10,0)    NOT NULL,
    module_id               NUMBER(10,0)    NOT NULL,
    session_date            DATE            NOT NULL,
    session_type            VARCHAR(30)                 COMMENT 'Lecture | Seminar | Lab | Tutorial',
    attended                BOOLEAN,
    late_arrival            BOOLEAN         DEFAULT FALSE,
    reason_for_absence      VARCHAR(200),
    recorded_by_tutor_id    NUMBER(10,0),
    src_system              VARCHAR(50)     DEFAULT 'VLE',
    _load_ts                TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw attendance records. One row per student per scheduled session. Source: VLE register.';

CREATE OR REPLACE TABLE landing.homework_submission (
    submission_id       NUMBER(10,0)    NOT NULL,
    student_id          NUMBER(10,0)    NOT NULL,
    module_id           NUMBER(10,0)    NOT NULL,
    assignment_title    VARCHAR(250),
    due_date            DATE,
    submission_date     DATE,
    days_late           NUMBER(5,0)     DEFAULT 0,
    grade               NUMBER(5,2)                     COMMENT 'Percentage score 0-100',
    grade_band          VARCHAR(20)                     COMMENT 'Distinction | Merit | Pass | CompensatedPass | Fail',
    feedback            VARIANT                         COMMENT 'Semi-structured tutor feedback JSON object',
    tutor_id            NUMBER(10,0),
    src_system          VARCHAR(50)     DEFAULT 'AMS',
    _load_ts            TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw homework and coursework submission records. Feedback stored as semi-structured VARIANT. Source: Assessment Management System.';

CREATE OR REPLACE TABLE landing.exam_result (
    exam_result_id  NUMBER(10,0)    NOT NULL,
    student_id      NUMBER(10,0)    NOT NULL,
    module_id       NUMBER(10,0)    NOT NULL,
    exam_type       VARCHAR(50)                     COMMENT 'Midterm | Final | Resit | Coursework',
    exam_date       DATE,
    marks_obtained  NUMBER(5,2),
    max_marks       NUMBER(5,2)     DEFAULT 100.0,
    percentage      NUMBER(5,2),
    grade_band      VARCHAR(20),
    result          VARCHAR(25)                     COMMENT 'Distinction | Merit | Pass | CompensatedPass | Fail',
    academic_year   VARCHAR(10),
    src_system      VARCHAR(50)     DEFAULT 'AMS',
    _load_ts        TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw exam and formal assessment results. Source: Assessment Management System.';

CREATE OR REPLACE TABLE landing.tutoring_session (
    session_id              NUMBER(10,0)    NOT NULL,
    student_id              NUMBER(10,0)    NOT NULL,
    tutor_id                NUMBER(10,0)    NOT NULL,
    session_date            DATE            NOT NULL,
    session_type            VARCHAR(60)                 COMMENT 'Personal Tutor | Academic Support | Pastoral | Drop-in',
    duration_mins           NUMBER(5,0),
    topics_discussed        VARCHAR(500),
    action_points           VARIANT                     COMMENT 'Structured action points and follow-up items as JSON',
    follow_up_required      BOOLEAN         DEFAULT FALSE,
    follow_up_date          DATE,
    outcome                 VARCHAR(100)                COMMENT 'Satisfactory | Concern Raised | Action Plan Set | Referral | Monitoring',
    src_system              VARCHAR(50)     DEFAULT 'TMS',
    _load_ts                TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw tutoring and personal tutor session records. Action points stored as VARIANT. Source: Tutoring Management System.';

CREATE OR REPLACE TABLE landing.learning_flag (
    flag_id                 NUMBER(10,0)    NOT NULL,
    student_id              NUMBER(10,0)    NOT NULL,
    flag_type               VARCHAR(60)                 COMMENT 'At Risk | Academic Concern | Welfare | Attendance Alert | Exceptional Performance',
    flag_date               DATE,
    raised_by_tutor_id      NUMBER(10,0),
    description             VARCHAR(2000),
    status                  VARCHAR(20)     DEFAULT 'Open'   COMMENT 'Open | Resolved | Escalated | Monitoring',
    resolution_date         DATE,
    resolution_notes        VARCHAR(1000),
    src_system              VARCHAR(50)     DEFAULT 'TMS',
    _load_ts                TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Raw student learning flags raised by tutors. Covers at-risk alerts, welfare concerns and performance flags.';
