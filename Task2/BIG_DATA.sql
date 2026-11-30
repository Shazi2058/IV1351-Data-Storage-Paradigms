/*
BIG_DATA.sql
This file written 2026 by Muhammad Shahwaiz Abbasi, Samat Chowdhury and Husien Jewad
*/

-- Make the database big 1,000,000+ rows (Husein) 
-- Rerun cleanup: remove only rows created by this script.
DELETE FROM teaching_allocation
WHERE employee_id IN (
    SELECT employee_id
    FROM employee
    WHERE name LIKE 'Synthetic Teacher %'
)
OR course_instance_id LIKE 'B%';

DELETE FROM planned_activity
WHERE course_instance_id LIKE 'B%';

DELETE FROM course_instance
WHERE course_instance_id LIKE 'B%';

DELETE FROM employee
WHERE name LIKE 'Synthetic Teacher %';

-- Insert around 1,000 employees
INSERT INTO employee (name, title, email, phone, department_id, supervisor_id)
SELECT
'Synthetic Teacher ' || gs,
'Lecturer',
'synth' || gs || '@kth.se',
NULL,
1 + ((gs - 1) % 5),
1
FROM generate_series(1, 1000) AS gs;

SELECT COUNT(*) AS employee_count_after_batch_1 FROM employee;

-- Insert around 10,000 course instances (years 2015-2026, periods P1-P4)
-- Reuses existing (course_code, effective_date) pairs from course_layout,
-- placing around 25% in 2026 and the rest across 2015-2025.
WITH layouts AS (
    SELECT
    course_code,
    effective_date,
    ROW_NUMBER() OVER (ORDER BY course_code, effective_date) AS rn,
    COUNT(*) OVER () AS cnt
    FROM course_layout
)
INSERT INTO course_instance (
    course_instance_id,
    course_code,
    effective_date,
    period,
    year,
    num_students
)
SELECT
'B' || LPAD(gs::TEXT, 5, '0'),
l.course_code,
l.effective_date,
(ARRAY['P1', 'P2', 'P3', 'P4'])[1 + floor(random() * 4)::INT],
CASE
    WHEN random() < 0.25 THEN 2026
    ELSE 2015 + floor(random() * 11)::INT
END,
50 + floor(random() * 251)::INT
FROM generate_series(1, 10000) AS gs
JOIN layouts l ON l.rn = 1 + ((gs - 1) % l.cnt) ON CONFLICT (course_instance_id) DO NOTHING;

SELECT COUNT(*) AS course_instance_count_after_batch_2 FROM course_instance;

-- Insert 3 planned activities for each synthetic course instance.
-- Select activity types already present in the database, deterministic hours
-- makeing the generated workload repeatable.
INSERT INTO planned_activity (
    course_instance_id,
    activity_name,
    planned_hours
)
SELECT
    ci.course_instance_id,
    at.activity_name,
    20 + (ROW_NUMBER() OVER (
    ORDER BY ci.course_instance_id, at.activity_name
    ) % 31)::INT
FROM course_instance ci
CROSS JOIN (
    SELECT activity_name
    FROM activity_type
    ORDER BY activity_name
    LIMIT 3
) at
WHERE ci.course_instance_id LIKE 'B%'
ON CONFLICT (course_instance_id, activity_name) DO NOTHING;

SELECT COUNT(*) AS synthetic_planned_activity_count
FROM planned_activity
WHERE course_instance_id LIKE 'B%';

-- Load teaching_allocation (>= 1,000,000 rows)
-- Disable trigger during bulk random load, re-enable right after.
ALTER TABLE teaching_allocation DISABLE TRIGGER trg_max_course_instances;

WITH
emp_ids AS (
    SELECT
    array_agg(employee_id ORDER BY employee_id) AS ids,
    COUNT(*)::BIGINT AS cnt
    FROM employee
    WHERE name LIKE 'Synthetic Teacher %'
),
ci_ids AS (
    SELECT
    array_agg(course_instance_id ORDER BY course_instance_id) AS ids,
    COUNT(*)::BIGINT AS cnt
    FROM course_instance
    WHERE course_instance_id LIKE 'B%'
),
act_ids AS (
    SELECT
    array_agg(activity_name ORDER BY activity_name) AS ids,
    COUNT(*)::BIGINT AS cnt
    FROM activity_type
)
INSERT INTO teaching_allocation (
    employee_id,
    course_instance_id,
    activity_name,
    allocated_hours
)
SELECT
    e.ids[1 + (combo_no % e.cnt)::INT],
    c.ids[1 + ((combo_no / e.cnt) % c.cnt)::INT],
    a.ids[1 + ((combo_no / (e.cnt * c.cnt)) % a.cnt)::INT],
    1 + floor(random() * 40)::INT
FROM generate_series(0, 1099999) AS gs
CROSS JOIN emp_ids e
CROSS JOIN ci_ids c
CROSS JOIN act_ids a
CROSS JOIN LATERAL (
SELECT (gs::BIGINT * 7919) % (e.cnt * c.cnt * a.cnt) AS combo_no
) AS combos
ON CONFLICT (employee_id, course_instance_id, activity_name) DO NOTHING;

-- Enabling Trigger
ALTER TABLE teaching_allocation ENABLE TRIGGER trg_max_course_instances;

-- Update planner statistics after bulk load
ANALYZE;

-- Display row counts per table
SELECT 'employee' AS table_name, COUNT(*) AS row_count FROM employee UNION ALL
SELECT 'course_layout', COUNT(*) FROM course_layout UNION ALL
SELECT 'course_instance', COUNT(*) FROM course_instance UNION ALL
SELECT 'activity_type', COUNT(*) FROM activity_type UNION ALL
SELECT 'planned_activity', COUNT(*) FROM planned_activity UNION ALL
SELECT 'teaching_allocation', COUNT(*) FROM teaching_allocation UNION ALL
SELECT 'department', COUNT(*) FROM department UNION ALL
SELECT 'salary_history', COUNT(*) FROM salary_history UNION ALL
SELECT 'system_rules', COUNT(*) FROM system_rules;


-- Mismatches (>15 %) + wrong version with row multiplication (Abbasi) 

-- Making a small table one planned total per instance
WITH planned AS (
    SELECT pa.course_instance_id,
    SUM(pa.planned_hours * act.multiplication_factor) AS planned_total -- Total planned hours
    FROM planned_activity pa
    JOIN activity_type act ON act.activity_name = pa.activity_name -- Getting the multiplication_factor
    WHERE pa.activity_name NOT IN ('Examination', 'Administration') -- Excluding Examination and Administration
    GROUP BY pa.course_instance_id -- One result row per instance
),
-- Making another small table one allocated total per instance
allocated AS (
    SELECT ta.course_instance_id,
    SUM(ta.allocated_hours * act.multiplication_factor) AS allocated_total -- Total allocated hours
    FROM teaching_allocation ta
    JOIN activity_type act ON act.activity_name = ta.activity_name -- Getting the multiplication_factor
    WHERE ta.activity_name NOT IN ('Examination', 'Administration') -- Excluding Examination and Administration
    GROUP BY ta.course_instance_id -- One result row per instance
)
-- Joining two small tables, calculate the difference and keep the rows over 15%
SELECT p.course_instance_id,
ci.course_code, ci.period, ci.year, -- course code, period and year to see which course it is.
ROUND(p.planned_total, 1) AS planned_hours, -- Rounding the planned hours to 1
ROUND(COALESCE(a.allocated_total, 0), 1) AS allocated_hours, 
ROUND(100 * ABS(COALESCE(a.allocated_total, 0) - p.planned_total)/ p.planned_total, 1) AS difference_percent 
FROM planned p
JOIN course_instance ci ON ci.course_instance_id = p.course_instance_id -- Get the course code, period and year 
LEFT JOIN allocated a ON a.course_instance_id = p.course_instance_id -- Keeps instances with no allocation at all
WHERE p.planned_total > 0 -- Cannot divide by 0
AND ABS(COALESCE(a.allocated_total, 0) - p.planned_total) / p.planned_total > 0.15 -- Total Calculaton since WHERE can't use the name difference_percent that we create in the SELECT
ORDER BY difference_percent DESC -- The top 10 biggest mismatch first
LIMIT 10; 

-- The wrong version 
SELECT ci.course_instance_id,
COUNT(*) AS rows_after_join, -- Counts how many rows exist after the joins
ROUND(SUM(pa.planned_hours * pact.multiplication_factor), 1) AS planned_hours_wrong, -- Get planned hour but with duplicates
ROUND(SUM(ta.allocated_hours * aact.multiplication_factor), 1) AS allocated_hours_wrong, -- Get allocated hour but with duplicates

--same percentage formula as in
ROUND(100 * ABS(SUM(ta.allocated_hours * aact.multiplication_factor) - SUM(pa.planned_hours * pact.multiplication_factor)) / SUM(pa.planned_hours * pact.multiplication_factor), 1) AS difference_percent_wrong 

FROM course_instance ci
JOIN planned_activity pa ON pa.course_instance_id = ci.course_instance_id -- Attach all planned rows of the instance
JOIN activity_type pact ON pact.activity_name = pa.activity_name -- Get the factor for each planned row
JOIN teaching_allocation ta ON ta.course_instance_id = ci.course_instance_id -- Attach all allocation rows of the same instance
JOIN activity_type aact ON aact.activity_name = ta.activity_name --  factor for each allocation row
WHERE pa.activity_name NOT IN ('Examination', 'Administration') -- Excluding Examination 
AND ta.activity_name NOT IN ('Examination', 'Administration')-- Excluding Administration
GROUP BY ci.course_instance_id --One result row per instance

-- Getting the top 10 instances with the most joined rows first where the mistake is biggest
ORDER BY rows_after_join DESC, ci.course_instance_id 
LIMIT 10;

-- Baseline EXPLAIN ANALYZE of the workload queries (Husein) 

-- Baseline plans before adding Part 4 indexes, run after BIG_DATA.sql so the
-- plans measure the populated database rather than only the original sample.
EXPLAIN (ANALYZE, BUFFERS)
SELECT
cl.course_code,
ci.course_instance_id,
cl.hp,
ci.period,
e.name AS teacher_name,
COALESCE(SUM(ta.allocated_hours * at.multiplication_factor) 
FILTER (WHERE at.activity_name = 'Lecture'), 0) AS lecture,

COALESCE(SUM(ta.allocated_hours * at.multiplication_factor) 
FILTER (WHERE at.activity_name = 'Workshop'), 0) AS workshop,

COALESCE(SUM(ta.allocated_hours * at.multiplication_factor) 
FILTER (WHERE at.activity_name = 'Lab'), 0) AS lab,

COALESCE(SUM(ta.allocated_hours * at.multiplication_factor) 
FILTER (WHERE at.activity_name = 'Seminar'), 0) AS seminar,

COALESCE(SUM(ta.allocated_hours * at.multiplication_factor) 
FILTER (WHERE at.activity_name = 'Project'), 0) AS other,

COALESCE(SUM(ta.allocated_hours * at.multiplication_factor) 
FILTER (WHERE at.activity_name = 'Administration'), 0) AS admin,

COALESCE(SUM(ta.allocated_hours * at.multiplication_factor) 
FILTER (WHERE at.activity_name = 'Examination'), 0) AS exam,

COALESCE(SUM(ta.allocated_hours * at.multiplication_factor), 0) AS total
FROM teaching_allocation ta
JOIN employee e ON e.employee_id = ta.employee_id
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
JOIN course_layout cl ON cl.course_code = ci.course_code
AND cl.effective_date = ci.effective_date
JOIN activity_type at ON at.activity_name = ta.activity_name
WHERE e.employee_id = (SELECT MIN(employee_id) FROM employee WHERE name LIKE 'Synthetic Teacher %')  -- a synthetic teacher (about 1,100 allocations) so the big table is really used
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
GROUP BY
    e.employee_id,
    e.name,
    ci.period
HAVING COUNT(DISTINCT ci.course_instance_id) > 1
ORDER BY e.employee_id;


-- Indexes, before/after + the index PostgreSQL will not use (Samat)

-- Indexes, before/after
ANALYZE;


-- W1 Planned hours per course instance (8 times/day)
-- Simplified copy of Query1 same joins and aggregation but without the admin and exam formulas (They do not change the plan shape)
EXPLAIN (ANALYZE, BUFFERS)
SELECT
cl.course_code,
ci.course_instance_id,
cl.hp,
ci.period,
ci.num_students,
COALESCE(SUM(pa.planned_hours * act.multiplication_factor), 0) AS activity_hours
FROM course_instance ci
JOIN course_layout cl ON cl.course_code = ci.course_code
AND cl.effective_date = ci.effective_date
LEFT JOIN planned_activity pa ON pa.course_instance_id = ci.course_instance_id
LEFT JOIN activity_type act ON act.activity_name = pa.activity_name
WHERE ci.year = 2026
GROUP BY cl.course_code, ci.course_instance_id, cl.hp, ci.period, ci.num_students;

-- W2 Actual allocated hours per teacher per course instance (12 times/day)
EXPLAIN (ANALYZE, BUFFERS)
SELECT
cl.course_code,
ci.course_instance_id,
cl.hp,
e.name,
e.title,
SUM(ta.allocated_hours * act.multiplication_factor) AS total_hours
FROM teaching_allocation ta
JOIN employee e ON e.employee_id = ta.employee_id
JOIN activity_type act ON act.activity_name = ta.activity_name
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
JOIN course_layout cl ON cl.course_code = ci.course_code
AND cl.effective_date = ci.effective_date
WHERE ci.course_instance_id = 'B00003'
GROUP BY cl.course_code, ci.course_instance_id, cl.hp, e.employee_id, e.name, e.title;

-- W3 Teacher load per period (5 times/day)
EXPLAIN (ANALYZE, BUFFERS)
SELECT
ci.period,
cl.course_code,
ci.course_instance_id,
SUM(ta.allocated_hours * act.multiplication_factor) AS total_hours
FROM teaching_allocation ta
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
JOIN course_layout cl ON cl.course_code = ci.course_code
AND cl.effective_date = ci.effective_date
JOIN activity_type act ON act.activity_name = ta.activity_name
WHERE ta.employee_id = 100
AND ci.year = 2026
GROUP BY ci.period, cl.course_code, ci.course_instance_id;

-- W4 Course instances where planned and allocated hours differ by more than 15% (3 times/day)
-- Planned and allocated hours are summed SEPARATELY in two subqueries and joined afterwards (joining first would multiply rows)
EXPLAIN (ANALYZE, BUFFERS)
WITH planned AS (
    SELECT pa.course_instance_id,
    SUM(pa.planned_hours * act.multiplication_factor) AS hours
    FROM planned_activity pa
    JOIN activity_type act ON act.activity_name = pa.activity_name
    GROUP BY pa.course_instance_id
),
allocated AS (
    SELECT ta.course_instance_id,
    SUM(ta.allocated_hours * act.multiplication_factor) AS hours
    FROM teaching_allocation ta
    JOIN activity_type act ON act.activity_name = ta.activity_name
    JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
    WHERE ci.year = 2026
    GROUP BY ta.course_instance_id
)
SELECT
ci.course_instance_id,
COALESCE(p.hours, 0) AS planned_hours,
COALESCE(a.hours, 0) AS allocated_hours
FROM course_instance ci
LEFT JOIN planned p ON p.course_instance_id = ci.course_instance_id
LEFT JOIN allocated a ON a.course_instance_id = ci.course_instance_id
WHERE ci.year = 2026
AND ABS(COALESCE(a.hours, 0) - COALESCE(p.hours, 0)) > 0.15 * COALESCE(p.hours, 0);

-- W5 Teachers allocated to more than N course instances in the current period (20 times/day)
-- Same as my Query 4 copy (period = 'P1' and N = 1)
EXPLAIN (ANALYZE, BUFFERS)
SELECT
e.employee_id,
e.name,
ci.period,
COUNT(DISTINCT ci.course_instance_id) AS no_of_courses
FROM employee e
JOIN teaching_allocation ta ON ta.employee_id = e.employee_id
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
WHERE ci.year = 2026
AND ci.period = 'P1'
GROUP BY e.employee_id, e.name, ci.period
HAVING COUNT(DISTINCT ci.course_instance_id) > 1;


DROP INDEX IF EXISTS idx_ta_course_instance;  -- so the file can be run again
CREATE INDEX idx_ta_course_instance ON teaching_allocation (course_instance_id);
ANALYZE teaching_allocation;
SELECT indexname FROM pg_indexes WHERE indexname = 'idx_ta_course_instance';


-- An index that PostgreSQL refuses to use

-- look at the statistics the planner uses
SELECT n_distinct, most_common_vals, most_common_freqs
FROM pg_stats
WHERE tablename = 'teaching_allocation' AND attname = 'activity_name';

-- baseline without the index 
-- SUM(allocated_hours) is used instead of COUNT(*) so that the table rows
-- must be read, otherwise an Index only scan could hide the effect
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(allocated_hours)
FROM teaching_allocation
WHERE activity_name = 'Lecture';

-- create the index and refresh statistics
DROP INDEX IF EXISTS idx_ta_activity;
CREATE INDEX idx_ta_activity 
ON teaching_allocation (activity_name);
ANALYZE teaching_allocation;

-- same query again
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(allocated_hours)
FROM teaching_allocation
WHERE activity_name = 'Lecture';

-- Create index
DROP INDEX IF EXISTS idx_ta_hours;
CREATE INDEX idx_ta_hours 
ON teaching_allocation (allocated_hours);
ANALYZE teaching_allocation;

-- Same query again
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(allocation_id) 
FROM teaching_allocation 
WHERE allocated_hours > 10;

-- Size
SELECT pg_size_pretty(pg_relation_size('idx_ta_hours'));

-- index size to show what it costs even though it is not used
SELECT pg_size_pretty(pg_relation_size('idx_ta_activity')) AS index_size,
pg_size_pretty(pg_relation_size('teaching_allocation')) AS table_size;

-- force the index and compare the time (optional)
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(allocated_hours)
FROM teaching_allocation
WHERE activity_name = 'Lecture';
RESET enable_seqscan;
RESET enable_bitmapscan;

-- clean up
DROP INDEX idx_ta_activity;
DROP INDEX idx_ta_hours;


-- Materialized views + stale data demo + REFRESH timing (Samat) 

-- Materialized views

-- W5 teacher load per period 
DROP MATERIALIZED VIEW IF EXISTS mv_teacher_period_load;

CREATE MATERIALIZED VIEW mv_teacher_period_load AS
SELECT
e.employee_id,
e.name,
ci.year,
ci.period,
COUNT(DISTINCT ci.course_instance_id) AS no_of_courses
FROM employee e
JOIN teaching_allocation ta ON ta.employee_id = e.employee_id
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
GROUP BY e.employee_id, e.name, ci.year, ci.period;

-- Unique index, required for REFRESH, CONCURRENTLY ( lets readers
-- keep querying the old data while the refresh runs, at the cost of a slower
-- refresh) and it also serves lookups by teacher
CREATE UNIQUE INDEX uq_mv_teacher_period_load 
ON mv_teacher_period_load (employee_id, year, period);

-- Serves the actual W5 filter (year and period)
CREATE INDEX idx_mv_teacher_period_load_yp
ON mv_teacher_period_load (year, period);

ANALYZE mv_teacher_period_load;

-- W5 against the view 
EXPLAIN (ANALYZE, BUFFERS)
SELECT employee_id, name, period, no_of_courses
FROM mv_teacher_period_load
WHERE year = 2026
AND period = 'P1'
AND no_of_courses > 1
ORDER BY employee_id;

-- W4 planned vs allocated hours 
-- Planned and allocated hours are summed SEPARATELY then joined (joining first would multiply rows)
DROP MATERIALIZED VIEW IF EXISTS mv_hours_mismatch;

CREATE MATERIALIZED VIEW mv_hours_mismatch AS
WITH planned AS (
    SELECT pa.course_instance_id,
    SUM(pa.planned_hours * act.multiplication_factor) AS hours
    FROM planned_activity pa
    JOIN activity_type act ON act.activity_name = pa.activity_name
    GROUP BY pa.course_instance_id
),
allocated AS (
    SELECT ta.course_instance_id,
    SUM(ta.allocated_hours * act.multiplication_factor) AS hours
    FROM teaching_allocation ta
    JOIN activity_type act ON act.activity_name = ta.activity_name
    GROUP BY ta.course_instance_id
)
SELECT
ci.course_instance_id,
ci.year,
COALESCE(p.hours, 0) AS planned_hours,
COALESCE(a.hours, 0) AS allocated_hours
FROM course_instance ci
LEFT JOIN planned p ON p.course_instance_id = ci.course_instance_id
LEFT JOIN allocated a ON a.course_instance_id = ci.course_instance_id;

CREATE UNIQUE INDEX uq_mv_hours_mismatch ON mv_hours_mismatch (course_instance_id);
CREATE INDEX idx_mv_hours_mismatch_year ON mv_hours_mismatch (year);
ANALYZE mv_hours_mismatch;

-- W4 against the view, the 15% rule is applied at query time so the threshold can change without a refresh
EXPLAIN (ANALYZE, BUFFERS)
SELECT course_instance_id, planned_hours, allocated_hours
FROM mv_hours_mismatch
WHERE year = 2026
AND ABS(allocated_hours - planned_hours) > 0.15 * planned_hours;

-- Stale-data demo (W5 view) 

-- Before: view and live query agree (expect no_of_courses = 2)
SELECT * FROM mv_teacher_period_load
WHERE employee_id = 6 AND year = 2026 AND period = 'P1';

-- Insert a new allocation
INSERT INTO teaching_allocation (employee_id, course_instance_id, activity_name, allocated_hours)
VALUES (6, '3', 'Lecture', 10);

-- The live query now says 3, the view still says 2 (stale)
SELECT COUNT(DISTINCT ci.course_instance_id) AS live_count
FROM teaching_allocation ta
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
WHERE ta.employee_id = 6 
AND ci.year = 2026 
AND ci.period = 'P1';

SELECT no_of_courses AS view_count FROM mv_teacher_period_load
WHERE employee_id = 6 
AND year = 2026 
AND period = 'P1';

-- Refresh and time it
DO $$
DECLARE t0 timestamptz := clock_timestamp();
BEGIN
    REFRESH MATERIALIZED VIEW mv_teacher_period_load;
    RAISE NOTICE 'Refresh mv_teacher_period_load took %', clock_timestamp() - t0;
END $$;

DO $$
DECLARE t0 timestamptz := clock_timestamp();
BEGIN
    REFRESH MATERIALIZED VIEW mv_hours_mismatch;
    RAISE NOTICE 'Refresh mv_hours_mismatch took %', clock_timestamp() - t0;
END $$;

-- After: view now matches (expect no_of_courses = 3)
SELECT no_of_courses FROM mv_teacher_period_load
WHERE employee_id = 6 
AND year = 2026 
AND period = 'P1';

-- Clean up, remove the test allocation and refresh so views are correct
DELETE FROM teaching_allocation
WHERE employee_id = 6 
AND course_instance_id = '3' 
AND activity_name = 'Lecture';
REFRESH MATERIALIZED VIEW mv_teacher_period_load;
REFRESH MATERIALIZED VIEW mv_hours_mismatch;

SELECT COUNT(DISTINCT ci.course_instance_id) AS live_count
FROM teaching_allocation ta
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
WHERE ta.employee_id = 6 
AND ci.year = 2026 
AND ci.period = 'P1';

SELECT COUNT(DISTINCT ci.course_instance_id) AS live_count
FROM teaching_allocation ta
JOIN course_instance ci ON ci.course_instance_id = ta.course_instance_id
WHERE ta.employee_id = 6 
AND ci.year = 2026 
AND ci.period = 'P1';

SELECT no_of_courses AS view_count FROM mv_teacher_period_load
WHERE employee_id = 6 
AND year = 2026 
AND period = 'P1';
