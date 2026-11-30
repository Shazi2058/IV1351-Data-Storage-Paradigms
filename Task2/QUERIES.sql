/*
QUERIES.sql
This file written 2026 by Muhammad Shahwaiz Abbasi, Samat Chowdhury and Husien Jewad
*/
DROP VIEW IF EXISTS planned_hours_view;
DROP VIEW IF EXISTS allocated_hours_view;

-- Query 1: Planned hours calculations  (Abbasi)
CREATE OR REPLACE VIEW planned_hours_view AS
-- WITH create steps like small temporary table that exists only inside this query
-- rules is Step 1
WITH rules AS (
    SELECT
    MAX(CASE WHEN rule_name = 'exam_base_hours' THEN rule_value END) AS exam_base,
    MAX(CASE WHEN rule_name = 'exam_hours_per_student' THEN rule_value END) AS exam_per_student,
    MAX(CASE WHEN rule_name = 'admin_hours_per_hp' THEN rule_value END) AS admin_per_hp,
    MAX(CASE WHEN rule_name = 'admin_base_hours' THEN rule_value END) AS admin_base,
    MAX(CASE WHEN rule_name = 'admin_hours_per_student' THEN rule_value END) AS admin_per_student
    FROM system_rules
),
-- activity_hours is Step 2, makes one row per course instance with the hours per activity
activity_hours AS (
    SELECT pa.course_instance_id,

    -- If activity matches add (planned hours * multiplication_factor) else add 0

    -- Total adjusted hours for 'Lecture' activities
    SUM(CASE WHEN pa.activity_name = 'Lecture' 
    THEN pa.planned_hours * act.multiplication_factor 
    ELSE 0 
    END) 
    AS lecture_hours,

    -- Total adjusted hours for 'Workshop' activities
    SUM(CASE WHEN pa.activity_name = 'Workshop' 
    THEN pa.planned_hours * act.multiplication_factor 
    ELSE 0 
    END) 
    AS tutorial_hours,

    -- Total adjusted hours for 'Lab' activities
    SUM(CASE WHEN pa.activity_name = 'Lab' 
    THEN pa.planned_hours * act.multiplication_factor 
    ELSE 0 
    END) 
    AS lab_hours,

    -- Total adjusted hours for 'Seminar' activities
    SUM(CASE WHEN pa.activity_name = 'Seminar' 
    THEN pa.planned_hours * act.multiplication_factor 
    ELSE 0 
    END) 
    AS seminar_hours,

    -- Total adjusted hours for 'Project' activities
    SUM(CASE WHEN pa.activity_name = 'Project' 
    THEN pa.planned_hours * act.multiplication_factor 
    ELSE 0 
    END) 
    AS other_hours

    -- Get each activity's multiplication factor
    FROM planned_activity pa
    JOIN activity_type act ON act.activity_name = pa.activity_name

    -- Combine rows into one summary row per course instance
    GROUP BY pa.course_instance_id
),
-- calc is Step 3, builds the full table with course information and the two calculated columns
calc AS (
    SELECT
    cl.course_code,
    ci.course_instance_id,
    cl.hp,
    ci.period,
    ci.year,
    ci.num_students,
    COALESCE(ah.lecture_hours, 0) AS lecture_hours,    -- choose ah.lecture_hours and if empty (NULL) choose 0
    COALESCE(ah.tutorial_hours, 0) AS tutorial_hours,  -- choose ah.tutorial_hours and if empty (NULL) choose 0
    COALESCE(ah.lab_hours, 0) AS lab_hours,            -- choose ah.lab_hours and if empty (NULL) choose 0 
    COALESCE(ah.seminar_hours, 0) AS seminar_hours,    -- choose ah.seminar_hours and if empty (NULL) choose 0
    COALESCE(ah.other_hours, 0) AS other_hours,        -- choose ah.other_hours and if empty (NULL) choose 0
    r.admin_per_hp * cl.hp + r.admin_base + r.admin_per_student * ci.num_students AS admin_hours,
    r.exam_base + r.exam_per_student * ci.num_students AS exam_hours
    FROM course_instance ci

    -- Match course layout for the right course and effective date
    JOIN course_layout cl
    ON cl.course_code = ci.course_code
    AND cl.effective_date = ci.effective_date

    --Include planned activity hours if available
    LEFT JOIN activity_hours ah ON ah.course_instance_id = ci.course_instance_id

    -- Attach the single row of formula rules to each course
    CROSS JOIN rules r
    WHERE ci.year = 2026
)
SELECT
course_code, course_instance_id, hp, period, num_students,
ROUND(lecture_hours, 1) AS lecture_hours,
ROUND(tutorial_hours, 1) AS tutorial_hours,
ROUND(lab_hours, 1) AS lab_hours,
ROUND(seminar_hours, 1) AS seminar_hours,
ROUND(other_hours, 1) AS other_overhead_hours,
ROUND(admin_hours, 1) AS admin_hours,
ROUND(exam_hours, 1) AS exam_hours,
ROUND(lecture_hours + tutorial_hours + lab_hours + seminar_hours + other_hours + admin_hours + exam_hours, 1) AS total_hours
FROM calc;

--Show all planned hours, sorted by course ID 
SELECT * FROM planned_hours_view
ORDER BY LENGTH(course_instance_id), course_instance_id
LIMIT 50;

-- Query 2: Calculate actual allocated hours for a course (Abbasi)
CREATE OR REPLACE VIEW allocated_hours_view AS
SELECT
cl.course_code,
ci.course_instance_id,
cl.hp,
e.name  AS teacher_name,
e.title AS designation,

--  If activity matches add (allocated hours * multiplication_factor) else add 0

-- Total adjusted hours for 'Lecture' activities
ROUND(SUM(CASE WHEN ta.activity_name = 'Lecture' 
THEN ta.allocated_hours * act.multiplication_factor 
ELSE 0 
END), 1) 
AS lecture_hours,

-- Total adjusted hours for 'Workshop' activities
ROUND(SUM(CASE WHEN ta.activity_name = 'Workshop'
THEN ta.allocated_hours * act.multiplication_factor 
ELSE 0 
END), 1) 
AS tutorial_hours,

-- Total adjusted hours for 'Lab' activities
ROUND(SUM(CASE WHEN ta.activity_name = 'Lab' 
THEN ta.allocated_hours * act.multiplication_factor 
ELSE 0 
END), 1) 
AS lab_hours,

-- Total adjusted hours for 'Seminar' activities
ROUND(SUM(CASE WHEN ta.activity_name = 'Seminar' 
THEN ta.allocated_hours * act.multiplication_factor 
ELSE 0 
END), 1) 
AS seminar_hours,

-- Total adjusted hours for 'Project' activities
ROUND(SUM(CASE WHEN ta.activity_name = 'Project' 
THEN ta.allocated_hours * act.multiplication_factor 
ELSE 0 
END), 1) 
AS other_overhead_hours,

-- Total adjusted hours for 'Administration' activities
ROUND(SUM(CASE WHEN ta.activity_name = 'Administration' 
THEN ta.allocated_hours * act.multiplication_factor 
ELSE 0 
END), 1) 
AS admin_hours,

-- Total adjusted hours for 'Examination' activities
ROUND(SUM(CASE WHEN ta.activity_name = 'Examination' 
THEN ta.allocated_hours * act.multiplication_factor 
ELSE 0 
END), 1) 
AS exam_hours,

-- Total adjusted hours across ALL activities combined
ROUND(SUM(ta.allocated_hours * act.multiplication_factor), 1) 
AS total_hours

FROM teaching_allocation ta
JOIN employee e ON e.employee_id = ta.employee_id -- Teacher name and title
JOIN activity_type act ON act.activity_name = ta.activity_name -- Multiplication factor for each activity
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id -- Period and year of the instance

-- Gets the hp and the course code from the right version of the layout 
JOIN course_layout cl
ON cl.course_code = ci.course_code
AND cl.effective_date = ci.effective_date
WHERE ci.year = 2026

-- How we want to show the table
GROUP BY cl.course_code, ci.course_instance_id, cl.hp, e.employee_id, e.name, e.title;

-- Show allocated hours for course instance 11 only and sorted A-Z by teacher name
SELECT * FROM allocated_hours_view
WHERE course_instance_id = '11'
ORDER BY teacher_name;

-- Query 3: Total allocated hours for one teacher, current year (Husein)
SELECT
cl.course_code,
ci.course_instance_id,
cl.hp,
ci.period,
e.name AS teacher_name,
ROUND(COALESCE(SUM(ta.allocated_hours * at.multiplication_factor)
FILTER (WHERE at.activity_name = 'Lecture'), 0), 1) AS lecture_hours,

ROUND(COALESCE(SUM(ta.allocated_hours * at.multiplication_factor)
FILTER (WHERE at.activity_name = 'Workshop'), 0), 1) AS tutorial_hours,

ROUND(COALESCE(SUM(ta.allocated_hours * at.multiplication_factor)
FILTER (WHERE at.activity_name = 'Lab'), 0), 1) AS lab_hours,

ROUND(COALESCE(SUM(ta.allocated_hours * at.multiplication_factor)
FILTER (WHERE at.activity_name = 'Seminar'), 0), 1) AS seminar_hours,

ROUND(COALESCE(SUM(ta.allocated_hours * at.multiplication_factor)
FILTER (WHERE at.activity_name = 'Project'), 0), 1) AS other_overhead_hours,

ROUND(COALESCE(SUM(ta.allocated_hours * at.multiplication_factor)
FILTER (WHERE at.activity_name = 'Administration'), 0), 1) AS admin_hours,

ROUND(COALESCE(SUM(ta.allocated_hours * at.multiplication_factor)
FILTER (WHERE at.activity_name = 'Examination'), 0), 1) AS exam_hours,

ROUND(COALESCE(SUM(ta.allocated_hours * at.multiplication_factor), 0), 1) AS total_hours

FROM teaching_allocation ta
JOIN employee e ON e.employee_id = ta.employee_id
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
JOIN course_layout cl ON cl.course_code = ci.course_code
AND cl.effective_date = ci.effective_date
JOIN activity_type at ON at.activity_name = ta.activity_name
WHERE e.employee_id = 1
AND ci.year = 2026
GROUP BY
    cl.course_code,
    ci.course_instance_id,
    cl.hp,
    ci.period,
    e.name
ORDER BY
    ci.period,
    cl.course_code,
    ci.course_instance_id;

-- Query 4: Teachers allocated to more than N course instances in the current period (Husein)
SELECT 
e.employee_id,
e.name,
ci.period,
COUNT(DISTINCT ci.course_instance_id) AS number_of_courses
FROM employee e
JOIN teaching_allocation ta ON ta.employee_id = e.employee_id
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
WHERE ci.year = 2026
AND ci.period = 'P1'
GROUP BY
    e.employee_id,
    e.name,
    ci.period
HAVING COUNT(DISTINCT ci.course_instance_id) > 1
ORDER BY e.employee_id;


-- EXPLAIN ANALYZE of Query 4 (Samat)

SELECT
    e.employee_id,
    e.name,
    ci.period,
    COUNT(DISTINCT ci.course_instance_id) AS number_of_courses
FROM employee e
JOIN teaching_allocation ta ON ta.employee_id = e.employee_id
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
WHERE ci.year = 2026
AND ci.period = 'P1'                                  -- current period (parameter)
GROUP BY e.employee_id, e.name, ci.period
HAVING COUNT(DISTINCT ci.course_instance_id) > 1        -- N = 1 (parameter)
ORDER BY e.employee_id;

-- Step 2: the same query analysed. ANALYZE actually executes the query and
-- reports real times and row counts. BUFFERS shows how many pages were read.
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    e.employee_id,
    e.name,
    ci.period,
    COUNT(DISTINCT ci.course_instance_id) AS number_of_courses
FROM employee e
JOIN teaching_allocation ta ON ta.employee_id = e.employee_id
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
WHERE ci.year = 2026
AND ci.period = 'P1'
GROUP BY e.employee_id, e.name, ci.period
HAVING COUNT(DISTINCT ci.course_instance_id) > 1
ORDER BY e.employee_id;
