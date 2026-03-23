/***************************************************************************************************
  Asset:        University Student Learning Engagement Platform
  File:         04_aisql_functions.sql
  Description:  AI SQL Functions – adapted for the Northfield University
                Student Learning Engagement Platform.

  Topics covered:
    1. SENTIMENT()         – Score tutoring session notes and learning flags
    2. AI_CLASSIFY()       – Categorise homework feedback by intervention theme
    3. EXTRACT_ANSWER()    – Pull specific concerns and recommendations from tutor notes
    4. AI_SUMMARIZE_AGG()  – Generate per-student pastoral summaries for the tutorial team

  Prerequisites:
    01_setup_roles_warehouses_grants.sql through 10_semantic_layer_cortex.sql
    (all platform scripts must have been executed)
***************************************************************************************************/

ALTER SESSION SET query_tag = '{"origin":"northfield_uni","name":"uni_learning_platform","version":{"major":1,"minor":0},"attributes":{"workshop":1,"source":"sql","vignette":"aisql_functions"}}';

/*
    We take the role of a Northfield University academic analyst who wants to use
    Snowflake Cortex AI SQL functions to turn unstructured pastoral and assessment text
    into scalable, automated intelligence — without writing a single line of Python.

    Source text fields we will work with:
      • bronze.tutoring_session.topics_discussed   – free-text tutor session notes
      • bronze.learning_flag.description           – tutor-authored flag descriptions
      • silver.homework_performance_v.feedback_comment  – extracted tutor feedback
      • silver.homework_performance_v.area_for_improvement – extracted improvement area

    Cortex AI SQL functions used:
      • SNOWFLAKE.CORTEX.SENTIMENT()       – returns a score -1 (negative) to +1 (positive)
      • SNOWFLAKE.CORTEX.AI_CLASSIFY()     – classifies text into user-defined categories
      • SNOWFLAKE.CORTEX.EXTRACT_ANSWER()  – answers a specific question from a text passage
      • SNOWFLAKE.CORTEX.AI_SUMMARIZE_AGG()– aggregates many text pieces into one summary
*/

USE DATABASE uni_learning_db;
USE ROLE     uni_analyst;
USE WAREHOUSE uni_cortex_wh;   -- dedicated Cortex warehouse for AI workloads


/*==================================================================================================
   1. Sentiment Analysis at Scale
   ================================================================================================
   The pastoral team currently reads every tutoring session note manually to gauge how
   concerning a student's situation is. With SENTIMENT() we can score all notes in one
   query — instantly surfacing sessions with the most negative tone for priority review.

   SENTIMENT() returns a FLOAT between -1.0 and +1.0:
     Positive :   0.5  to  1.0  (supportive, progressing, satisfied)
     Neutral  :  -0.5  to  0.5  (factual, mixed, inconclusive)
     Negative :  -1.0  to -0.5  (concern, distress, disengagement)
==================================================================================================*/

-- Business question: "Which students have the most negatively-toned tutoring session history,
--                    and how does that correlate with their current risk status?"

SELECT
    ts.student_id,
    s.full_name                                              AS student_name,
    s.course_name,
    s.year_of_study,
    pp.risk_status,
    pp.engagement_score,
    COUNT(ts.session_id)                                     AS total_sessions,
    ROUND(AVG(
        SNOWFLAKE.CORTEX.SENTIMENT(ts.topics_discussed)
    ), 3)                                                    AS avg_sentiment_score,
    -- Classify the average into a readable band
    CASE
        WHEN AVG(SNOWFLAKE.CORTEX.SENTIMENT(ts.topics_discussed)) >=  0.5 THEN 'Positive'
        WHEN AVG(SNOWFLAKE.CORTEX.SENTIMENT(ts.topics_discussed)) <= -0.5 THEN 'Negative'
        ELSE 'Neutral'
    END                                                      AS overall_sentiment_band,
    SUM(CASE
            WHEN SNOWFLAKE.CORTEX.SENTIMENT(ts.topics_discussed) <= -0.5
            THEN 1 ELSE 0
        END)                                                 AS negative_session_count
FROM bronze.tutoring_session                                 ts
JOIN silver.student_v                                        s
    ON ts.student_id = s.student_id
JOIN gold.student_performance_profile                        pp
    ON ts.student_id = pp.student_id
WHERE ts.topics_discussed IS NOT NULL
GROUP BY
    ts.student_id, s.full_name, s.course_name,
    s.year_of_study, pp.risk_status, pp.engagement_score
ORDER BY avg_sentiment_score ASC;   -- most negative first

/*
   Key Insight:
       Notice how SENTIMENT() transitions us from reading individual session notes one at a
       time to processing the full cohort in a single query. Students whose tutoring sessions
       consistently score below -0.5 are flagged as Negative — a signal for the pastoral team
       to prioritise contact even before a formal learning flag has been raised.

   Sentiment Score Ranges:
       Positive :   0.5  to  1.0
       Neutral  :  -0.5  to  0.5
       Negative :  -1.0  to -0.5
*/

-- ── Deeper cut: sentiment on learning flag descriptions ─────────────────────
-- Business question: "Which types of student flag carry the most negative language,
--                    and is there a pattern by department or year of study?"

SELECT
    lf.flag_type,
    s.course_name,
    s.year_of_study,
    COUNT(*)                                                 AS flag_count,
    ROUND(AVG(
        SNOWFLAKE.CORTEX.SENTIMENT(lf.description)
    ), 3)                                                    AS avg_sentiment,
    MIN(SNOWFLAKE.CORTEX.SENTIMENT(lf.description))         AS most_negative_score,
    MAX(SNOWFLAKE.CORTEX.SENTIMENT(lf.description))         AS most_positive_score
FROM bronze.learning_flag                                    lf
JOIN silver.student_v                                        s
    ON lf.student_id = s.student_id
WHERE lf.description IS NOT NULL
GROUP BY lf.flag_type, s.course_name, s.year_of_study
ORDER BY avg_sentiment ASC;


/*==================================================================================================
   2. Classify Tutor Feedback by Intervention Theme
   ================================================================================================
   The assessment team receives hundreds of tutor feedback comments across all modules.
   AI_CLASSIFY() automatically categorises each feedback comment into one of our defined
   academic support themes — without keyword lists or manual tagging.

   Unlike simple keyword matching, AI_CLASSIFY() understands meaning:
     "Student struggles to articulate ideas clearly"   → Written Communication
     "Calculations are correct but reasoning is thin"  → Academic Depth
     "Submitted three days after the deadline"          → Time Management
==================================================================================================*/

-- Business question: "What are the dominant support themes in tutor homework feedback,
--                    and which modules generate the most Time Management concerns?"

WITH classified_feedback AS (
    SELECT
        hp.student_id,
        hp.student_name,
        hp.course_name,
        hp.year_of_study,
        hp.module_code,
        hp.module_name,
        hp.assignment_title,
        hp.grade,
        hp.grade_band,
        hp.submitted_late,
        hp.feedback_comment,
        -- AI_CLASSIFY returns a VARIANT; :labels[0] extracts the top-ranked category
        SNOWFLAKE.CORTEX.AI_CLASSIFY(
            hp.feedback_comment,
            ['Academic Depth',
             'Time Management',
             'Written Communication',
             'Mathematical Rigour',
             'Code Quality',
             'Conceptual Understanding']
        ):labels[0]::VARCHAR                              AS feedback_theme
    FROM silver.homework_performance_v                    hp
    WHERE hp.feedback_comment IS NOT NULL
      AND LENGTH(hp.feedback_comment) > 10
)
SELECT
    module_name,
    feedback_theme,
    COUNT(*)                                              AS occurrence_count,
    ROUND(AVG(grade), 1)                                 AS avg_grade_for_theme,
    SUM(CASE WHEN submitted_late THEN 1 ELSE 0 END)      AS late_submissions,
    ROUND(
        SUM(CASE WHEN submitted_late THEN 1 ELSE 0 END)
        * 100.0 / NULLIF(COUNT(*), 0), 1
    )                                                     AS late_pct
FROM classified_feedback
GROUP BY module_name, feedback_theme
ORDER BY module_name, occurrence_count DESC;

/*
   Key Insight:
       AI_CLASSIFY() automatically groups feedback comments into the themes most relevant
       to academic support — without any manual labelling. The module-level breakdown
       lets programme leaders see at a glance whether a module's primary challenge is
       conceptual (Conceptual Understanding), practical (Code Quality) or behavioural
       (Time Management). This replaces hours of manual feedback review with a single query.
*/

-- ── Student-level view: what themes follow each student across modules? ──────
-- Business question: "Which students are repeatedly flagged for the same theme,
--                    suggesting a systemic issue rather than a one-off?"

WITH per_student_themes AS (
    SELECT
        hp.student_id,
        hp.student_name,
        hp.course_name,
        hp.year_of_study,
        SNOWFLAKE.CORTEX.AI_CLASSIFY(
            hp.feedback_comment,
            ['Academic Depth',
             'Time Management',
             'Written Communication',
             'Mathematical Rigour',
             'Code Quality',
             'Conceptual Understanding']
        ):labels[0]::VARCHAR                              AS feedback_theme
    FROM silver.homework_performance_v                    hp
    WHERE hp.feedback_comment IS NOT NULL
      AND LENGTH(hp.feedback_comment) > 10
)
SELECT
    student_name,
    course_name,
    year_of_study,
    feedback_theme,
    COUNT(*)                                              AS times_flagged
FROM per_student_themes
GROUP BY student_name, course_name, year_of_study, feedback_theme
HAVING COUNT(*) >= 2                                      -- recurring theme only
ORDER BY times_flagged DESC, student_name;


/*==================================================================================================
   3. Extract Specific Concerns and Recommendations from Tutor Notes
   ================================================================================================
   Tutoring session notes are written in free text by different tutors using different
   styles and vocabularies. EXTRACT_ANSWER() lets us ask a specific question about
   each note and receive a precise extracted answer — turning unstructured text into
   queryable, structured intelligence.

   Unlike SENTIMENT() (a score) or AI_CLASSIFY() (a label), EXTRACT_ANSWER() returns
   a VARIANT containing a candidate answer string with a confidence score.
   Use :answer::VARCHAR to extract the text and :score::FLOAT for confidence.
==================================================================================================*/

-- Business question: "What specific concern or risk factor is mentioned in each tutoring session?"

SELECT
    ts.session_id,
    s.full_name                                           AS student_name,
    s.course_name,
    ts.session_date,
    ts.outcome,
    LEFT(ts.topics_discussed, 80) || '...'               AS session_note_preview,
    -- Ask a targeted question about each session note
    SNOWFLAKE.CORTEX.EXTRACT_ANSWER(
        ts.topics_discussed,
        'What is the main concern or risk mentioned in this tutoring session?'
    ):answer::VARCHAR                                     AS extracted_concern,
    ROUND(
        SNOWFLAKE.CORTEX.EXTRACT_ANSWER(
            ts.topics_discussed,
            'What is the main concern or risk mentioned in this tutoring session?'
        ):score::FLOAT, 3
    )                                                     AS confidence_score
FROM bronze.tutoring_session                              ts
JOIN silver.student_v                                     s
    ON ts.student_id = s.student_id
WHERE ts.topics_discussed IS NOT NULL
  AND LENGTH(ts.topics_discussed) > 20
  AND ts.outcome IN (
        'Concern Raised',
        'Action Plan Set',
        'Referral to Support Services',
        'Monitoring'
  )                                                       -- focus on at-risk sessions
ORDER BY ts.session_date DESC, confidence_score DESC;

/*
   Key Insight:
       EXTRACT_ANSWER() distils each tutor's individual writing style into a consistent,
       queryable answer. A pastoral coordinator can scan the extracted_concern column
       in seconds rather than reading dozens of session notes. The confidence_score
       indicates how clearly the concern was stated — low-confidence answers may signal
       vague or generalised notes that need follow-up with the tutor.
*/

-- ── Cross-reference: extracted concerns + current performance ────────────────
-- Business question: "For students with documented concerns in their tutoring notes,
--                    what does their current engagement score look like?"

SELECT
    s.full_name                                           AS student_name,
    s.course_name,
    pp.risk_status,
    pp.engagement_score,
    pp.attendance_pct,
    ts.session_date                                       AS concern_session_date,
    SNOWFLAKE.CORTEX.EXTRACT_ANSWER(
        ts.topics_discussed,
        'What action or recommendation was made for this student?'
    ):answer::VARCHAR                                     AS recommended_action,
    ROUND(
        SNOWFLAKE.CORTEX.EXTRACT_ANSWER(
            ts.topics_discussed,
            'What action or recommendation was made for this student?'
        ):score::FLOAT, 3
    )                                                     AS confidence_score
FROM bronze.tutoring_session                              ts
JOIN silver.student_v                                     s
    ON ts.student_id = s.student_id
JOIN gold.student_performance_profile                     pp
    ON ts.student_id = pp.student_id
WHERE ts.topics_discussed IS NOT NULL
  AND LENGTH(ts.topics_discussed) > 20
  AND pp.risk_status IN ('High Risk', 'At Risk')
ORDER BY pp.engagement_score ASC, confidence_score DESC;


/*==================================================================================================
   4. Generate Per-Student Pastoral Summaries
   ================================================================================================
   Personal tutors review student notes before their annual progress reviews.
   Reading through every individual session note is time-consuming, especially for
   tutors carrying large caseloads.

   AI_SUMMARIZE_AGG() aggregates multiple text rows into a single coherent summary —
   one summary per GROUP BY value. This gives each tutor an instant, readable overview
   of each student's pastoral history without reading every note individually.
==================================================================================================*/

-- Business question: "What is the overall pastoral picture for each at-risk student,
--                    based on all their tutoring session notes combined?"

SELECT
    s.full_name                                           AS student_name,
    s.course_name,
    s.year_of_study,
    pp.risk_status,
    pp.engagement_score,
    COUNT(ts.session_id)                                  AS session_count,
    SNOWFLAKE.CORTEX.AI_SUMMARIZE_AGG(ts.topics_discussed) AS pastoral_summary
FROM bronze.tutoring_session                              ts
JOIN silver.student_v                                     s
    ON ts.student_id = s.student_id
JOIN gold.student_performance_profile                     pp
    ON ts.student_id = pp.student_id
WHERE ts.topics_discussed IS NOT NULL
  AND pp.risk_status IN ('High Risk', 'At Risk')
GROUP BY
    s.full_name, s.course_name, s.year_of_study,
    pp.risk_status, pp.engagement_score
ORDER BY pp.engagement_score ASC;

/*
   Key Insight:
       AI_SUMMARIZE_AGG() condenses every tutoring session note for a student into a single
       coherent paragraph. A personal tutor reviewing their caseload before progress review
       week can read one summary per student rather than scrolling through multiple dated
       notes. The summaries highlight recurring themes and the trajectory of support — far
       more useful than a list of raw session topics.
*/

-- ── Tutor-level summary: pastoral caseload overview per tutor ────────────────
-- Business question: "For each tutor, what are the dominant pastoral themes
--                    across their entire at-risk caseload this term?"

SELECT
    t.first_name || ' ' || t.last_name                   AS tutor_name,
    t.department,
    COUNT(DISTINCT ts.student_id)                         AS students_covered,
    COUNT(ts.session_id)                                  AS total_sessions,
    SNOWFLAKE.CORTEX.AI_SUMMARIZE_AGG(
        'Student: ' || s.full_name ||
        '. Session date: ' || ts.session_date::VARCHAR ||
        '. Notes: ' || ts.topics_discussed
    )                                                     AS caseload_summary
FROM bronze.tutoring_session                              ts
JOIN silver.student_v                                     s
    ON ts.student_id = s.student_id
JOIN bronze.tutor                                         t
    ON ts.tutor_id = t.tutor_id
JOIN gold.student_performance_profile                     pp
    ON ts.student_id = pp.student_id
WHERE ts.topics_discussed IS NOT NULL
  AND pp.risk_status IN ('High Risk', 'At Risk')
GROUP BY t.first_name, t.last_name, t.department
ORDER BY students_covered DESC;

-- ── Module-level feedback summary: what is each module's quality story? ──────
-- Business question: "For each module, what are the recurring feedback themes
--                    from tutor homework comments this term?"

SELECT
    hp.module_code,
    hp.module_name,
    hp.marking_tutor,
    COUNT(*)                                              AS submissions_reviewed,
    ROUND(AVG(hp.grade), 1)                              AS avg_grade,
    SNOWFLAKE.CORTEX.AI_SUMMARIZE_AGG(
        'Grade: ' || hp.grade::VARCHAR ||
        ' (' || hp.grade_band || '). ' ||
        'Comment: ' || hp.feedback_comment || '. ' ||
        'Improvement area: ' || COALESCE(hp.area_for_improvement, 'not specified')
    )                                                     AS module_feedback_summary
FROM silver.homework_performance_v                        hp
WHERE hp.feedback_comment IS NOT NULL
  AND LENGTH(hp.feedback_comment) > 10
GROUP BY hp.module_code, hp.module_name, hp.marking_tutor
ORDER BY submissions_reviewed DESC;

/*
   Key Insight:
       AI_SUMMARIZE_AGG() generates a module-level feedback narrative that module leaders
       can use directly in their Annual Module Review reports. The function aggregates
       all individual tutor comments into a coherent qualitative summary — replacing
       the manual process of reading and synthesising feedback spreadsheets.
       Enriching the input text with grade and grade band gives the model richer context,
       producing more specific and useful summaries.
*/

/***************************************************************************************************
   CONCLUSION

   We have demonstrated how four Cortex AI SQL functions transform unstructured pastoral
   and assessment text into scalable, production-grade intelligence:

   SENTIMENT()         → Automatically scored every tutoring session note and learning flag,
                         surfacing the most negatively-toned pastoral interactions without
                         any manual review.

   AI_CLASSIFY()       → Categorised hundreds of tutor homework feedback comments into
                         academic support themes (Time Management, Code Quality, etc.),
                         providing module leaders with instant operational insight.

   EXTRACT_ANSWER()    → Extracted specific concerns and recommended actions from free-text
                         tutor notes, turning inconsistent writing styles into structured,
                         queryable data.

   AI_SUMMARIZE_AGG()  → Aggregated full pastoral histories per student and per tutor into
                         single-paragraph summaries ready for progress review meetings and
                         Annual Module Review reports.

   What previously required a member of staff to read and manually tag every note now runs
   in seconds across the entire student cohort — systematic, repeatable, and scalable as the
   platform grows.

   Next: 05_cortex_analyst.sql
***************************************************************************************************/

-- Unset query tag
ALTER SESSION UNSET query_tag;
