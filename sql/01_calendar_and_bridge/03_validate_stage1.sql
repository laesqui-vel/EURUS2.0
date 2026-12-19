/*
=============================================================================
 EURUS 2.0 | Stage 1.3: Quality Assurance & Referential Integrity Audit
 =============================================================================
 Validates:
   1. dim_date completeness (0 missing calendar days, English names)
   2. bridge_branch_date constraints (no duplicate FKs, exact start/end bounds)
   3. Zero orphan records from all 3 fact tables against dim_date & bridge
   4. Auditable breakdown of sales_coverage_status by branch
 =============================================================================
*/
\echo '=== 1. DIM_DATE COMPLETENESS & LANGUAGE CHECK ==='
SELECT
    COUNT(*)                                       AS total_rows,
    MIN(date)                                      AS min_date,
    MAX(date)                                      AS max_date,
    (MAX(date) - MIN(date) + 1)                    AS expected_days,
    (MAX(date) - MIN(date) + 1) - COUNT(*)         AS missing_calendar_days,
    COUNT(*) FILTER (WHERE is_within_pos_window)   AS days_within_pos_window,
    COUNT(*) FILTER (WHERE NOT is_within_pos_window) AS days_post_pos_window
FROM analytics.dim_date;

SELECT DISTINCT month_number, month_name, month_short
FROM analytics.dim_date
ORDER BY month_number;

SELECT DISTINCT iso_day_of_week, day_name, day_short, is_weekend
FROM analytics.dim_date
ORDER BY iso_day_of_week;

\echo '=== 2. BRIDGE_BRANCH_DATE BOUNDS & CONSTRAINT CHECK ==='
SELECT
    b.branch_id,
    b.opened_on,
    MIN(bbd.date)                                        AS bridge_min_date,
    MAX(bbd.date)                                        AS bridge_max_date,
    COUNT(*)                                             AS total_branch_days,
    COUNT(*) FILTER (WHERE bbd.is_pre_opening)           AS pre_opening_days,
    COUNT(*) FILTER (WHERE bbd.is_within_pos_window)     AS in_pos_window_days,
    COUNT(*) FILTER (WHERE bbd.is_within_branch_pos_window) AS in_branch_pos_days
FROM public.branches b
JOIN analytics.bridge_branch_date bbd ON bbd.branch_id = b.branch_id
GROUP BY b.branch_id, b.opened_on
ORDER BY b.branch_id;

SELECT constraint_name, constraint_type
FROM information_schema.table_constraints
WHERE table_schema = 'analytics'
  AND table_name IN ('dim_date', 'bridge_branch_date')
  AND constraint_type IN ('PRIMARY KEY', 'FOREIGN KEY', 'UNIQUE')
ORDER BY table_name, constraint_type, constraint_name;

\echo '=== 3. ORPHAN RECORD AUDIT (ALL MUST BE 0) ==='
SELECT 'daily_sales -> dim_date' AS check_name, COUNT(*) AS orphans
FROM public.daily_sales ds
LEFT JOIN analytics.dim_date d ON d.date = ds.sale_date
WHERE d.date IS NULL
UNION ALL
SELECT 'daily_sales -> bridge_branch_date', COUNT(*)
FROM public.daily_sales ds
LEFT JOIN analytics.bridge_branch_date bbd
  ON bbd.date = ds.sale_date AND bbd.branch_id = ds.branch_id
WHERE bbd.date IS NULL
UNION ALL
SELECT 'inventory_movements -> dim_date', COUNT(*)
FROM public.inventory_movements im
LEFT JOIN analytics.dim_date d ON d.date = im.occurred_at::DATE
WHERE d.date IS NULL
UNION ALL
SELECT 'inventory_movements -> bridge_branch_date', COUNT(*)
FROM public.inventory_movements im
LEFT JOIN analytics.bridge_branch_date bbd
  ON bbd.date = im.occurred_at::DATE AND bbd.branch_id = im.branch_id
WHERE bbd.date IS NULL
UNION ALL
SELECT 'weekly_purchases -> dim_date', COUNT(*)
FROM public.weekly_purchases wp
LEFT JOIN analytics.dim_date d ON d.date = wp.week_start
WHERE d.date IS NULL
UNION ALL
SELECT 'weekly_purchases -> bridge_branch_date', COUNT(*)
FROM public.weekly_purchases wp
LEFT JOIN analytics.bridge_branch_date bbd
  ON bbd.date = wp.week_start AND bbd.branch_id = wp.branch_id
WHERE bbd.date IS NULL;

\echo '=== 4. SALES COVERAGE TAXONOMY BY BRANCH ==='
SELECT
    branch_id,
    sales_coverage_status,
    COUNT(*)       AS days,
    MIN(date)      AS first_date,
    MAX(date)      AS last_date,
    COUNT(*) FILTER (WHERE has_sales_movements)  AS days_with_pos_sales,
    COUNT(*) FILTER (WHERE has_weekly_purchases) AS days_in_purchase_weeks
FROM analytics.bridge_branch_date
GROUP BY branch_id, sales_coverage_status
ORDER BY branch_id, first_date;
