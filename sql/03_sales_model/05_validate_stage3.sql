/* =============================================================================
 EURUS 2.0 | Etapa 3.5: Auditoría y controles de calidad del modelo de ventas
 =============================================================================
 Valida:
   1. Integridad y unicidad de `fact_daily_sales` (sin duplicados, NULL intactos,
      brecha exacta de sucursal Y entre 2022-06-25 y 2022-10-31).
   2. Integridad, unicidad e identidades algebraicas de `fact_product_sales`.
   3. Reconciliación exacta 1:1 entre `fact_product_sales` y
      `fact_daily_sales_reconstructed`.
   4. Resumen anual por sucursal de `sales_reconciliation` (diferencias,
      deflactor implícito y correlación de Pearson) y detección de outliers.
 =============================================================================
*/

\echo '=== 1. CONTROLES DE CALIDAD Y UNICIDAD (TODOS DEBEN SER 0) ==='
SELECT 'fact_daily_sales: duplicados (branch_id, sale_date)' AS check_name,
       COUNT(*) - COUNT(DISTINCT (branch_id, sale_date)) AS issue_count
FROM analytics.fact_daily_sales
UNION ALL
SELECT 'fact_daily_sales: ventas <= 0 (cero artificial)',
       COUNT(*)
FROM analytics.fact_daily_sales
WHERE sale_mxn IS NOT NULL AND sale_mxn <= 0
UNION ALL
SELECT 'fact_daily_sales: registros en brecha real Y (2022-06-25..10-31)',
       COUNT(*)
FROM analytics.fact_daily_sales
WHERE branch_id = 'Y' AND sale_date BETWEEN DATE '2022-06-25' AND DATE '2022-10-31'
UNION ALL
SELECT 'fact_product_sales: duplicados (branch_id, sale_date, upc)',
       COUNT(*) - COUNT(DISTINCT (branch_id, sale_date, upc))
FROM analytics.fact_product_sales
UNION ALL
SELECT 'fact_product_sales: error identidad net_units',
       COUNT(*)
FROM analytics.fact_product_sales
WHERE net_units <> ROUND(units_sold - units_returned, 2)
UNION ALL
SELECT 'fact_product_sales: error identidad net_sales',
       COUNT(*)
FROM analytics.fact_product_sales
WHERE net_sales_jul2026_mxn <> ROUND(gross_sales_jul2026_mxn - returns_jul2026_mxn, 2)
UNION ALL
SELECT 'fact_product_sales: error identidad utilidad',
       COUNT(*)
FROM analytics.fact_product_sales
WHERE estimated_gross_profit_jul2026_mxn <> ROUND(net_sales_jul2026_mxn - net_cost_jul2026_mxn, 2)
UNION ALL
SELECT 'fact_daily_sales_reconstructed: duplicados (branch_id, sale_date)',
       COUNT(*) - COUNT(DISTINCT (branch_id, sale_date))
FROM analytics.fact_daily_sales_reconstructed
UNION ALL
SELECT 'sales_reconciliation: duplicados (branch_id, sale_date)',
       COUNT(*) - COUNT(DISTINCT (branch_id, sale_date))
FROM analytics.sales_reconciliation;

\echo '=== 2. CONCILIACIÓN 1:1 ENTRE FACT_PRODUCT_SALES Y FACT_DAILY_SALES_RECONSTRUCTED ==='
SELECT
    (SELECT ROUND(SUM(net_sales_jul2026_mxn), 2) FROM analytics.fact_product_sales) -
    (SELECT ROUND(SUM(net_sales_jul2026_mxn), 2) FROM analytics.fact_daily_sales_reconstructed) AS diff_net_sales_mxn,
    (SELECT ROUND(SUM(net_cost_jul2026_mxn), 2) FROM analytics.fact_product_sales) -
    (SELECT ROUND(SUM(net_cost_jul2026_mxn), 2) FROM analytics.fact_daily_sales_reconstructed)  AS diff_net_cost_mxn,
    (SELECT ROUND(SUM(net_units), 2) FROM analytics.fact_product_sales) -
    (SELECT ROUND(SUM(net_units), 2) FROM analytics.fact_daily_sales_reconstructed)             AS diff_net_units;

\echo '=== 3. COBERTURA DE FACT_DAILY_SALES Y FACT_DAILY_SALES_RECONSTRUCTED ==='
SELECT
    branch_id,
    COUNT(*)                                  AS total_rows,
    COUNT(sale_mxn)                           AS operating_days,
    COUNT(*) FILTER (WHERE is_closed_day)     AS closed_null_days,
    MIN(sale_date)                            AS first_date,
    MAX(sale_date)                            AS last_date,
    ROUND(SUM(sale_mxn), 2)                   AS total_sale_mxn,
    ROUND(SUM(gross_profit_mxn), 2)           AS total_gross_profit_mxn
FROM analytics.fact_daily_sales
GROUP BY branch_id
ORDER BY branch_id;

SELECT
    branch_id,
    COUNT(*)                                  AS reconstructed_days,
    MIN(sale_date)                            AS first_date,
    MAX(sale_date)                            AS last_date,
    ROUND(SUM(units_sold), 0)                 AS total_units_sold,
    ROUND(SUM(units_returned), 0)             AS total_units_returned,
    ROUND(SUM(net_sales_jul2026_mxn), 2)      AS total_net_sales_jul2026,
    ROUND(SUM(missing_cost_sales_jul2026_mxn), 2) AS total_missing_cost_sales
FROM analytics.fact_daily_sales_reconstructed
GROUP BY branch_id
ORDER BY branch_id;

\echo '=== 4. RESUMEN ANUAL DE SALES_RECONCILIATION POR SUCURSAL ==='
SELECT
    sr.branch_id,
    d.year_number                                                   AS yr,
    COUNT(*)                                                        AS overlap_days,
    ROUND(SUM(sr.original_sale_mxn), 2)                             AS sum_original_mxn,
    ROUND(SUM(sr.reconstructed_net_sales_jul2026_mxn), 2)           AS sum_reconstructed_mxn,
    ROUND(SUM(sr.monetary_diff_mxn), 2)                             AS sum_diff_mxn,
    ROUND(
        100.0 * SUM(sr.monetary_diff_mxn)
        / NULLIF(SUM(sr.reconstructed_net_sales_jul2026_mxn), 0),
        2
    )                                                               AS agg_pct_diff,
    ROUND(
        SUM(sr.original_sale_mxn)
        / NULLIF(SUM(sr.reconstructed_net_sales_jul2026_mxn), 0),
        4
    )                                                               AS implicit_deflator,
    ROUND(
        CORR(sr.original_sale_mxn::DOUBLE PRECISION, sr.reconstructed_net_sales_jul2026_mxn::DOUBLE PRECISION)::NUMERIC,
        4
    )                                                               AS pearson_corr
FROM analytics.sales_reconciliation sr
JOIN analytics.dim_date d ON d.date = sr.sale_date
GROUP BY sr.branch_id, d.year_number
ORDER BY sr.branch_id, d.year_number;

\echo '=== 5. TOP 10 DISCREPANCIAS DIARIAS EN SALES_RECONCILIATION (CONTROL DE OUTLIERS) ==='
SELECT
    branch_id,
    sale_date,
    original_sale_mxn,
    reconstructed_net_sales_jul2026_mxn,
    monetary_diff_mxn,
    pct_diff,
    implicit_price_ratio
FROM analytics.sales_reconciliation
ORDER BY ABS(pct_diff) DESC
LIMIT 10;
