/* =============================================================================
 EURUS 2.0 | Etapa 6.7: Validación integral de la capa de consumo Power BI
 =============================================================================
 Audita las 8 vistas del catálogo Power BI:
   1. vw_daily_sales_unified
   2. vw_monthly_sales_summary
   3. vw_department_sales
   4. vw_product_performance
   5. vw_weekly_purchases_summary
   6. vw_branch_purchase_distribution
   7. vw_data_coverage
   8. vw_sales_reconciliation

 Verifica unicidad, cuadres cruzados 1:1 (cero deriva entre capas) y resúmenes
 ejecutivos listos para validar contra los tableros de Power BI.
 =============================================================================
*/

\echo '=== 1. CONTROLES DE UNICIDAD Y CUADRE CRUZADO (TODOS DEBEN SER 0) ==='
SELECT 'vw_daily_sales_unified: duplicados (branch_id, sale_date)' AS check_name,
       (COUNT(*) - COUNT(DISTINCT (branch_id, sale_date)))::BIGINT AS issue_count
FROM analytics.vw_daily_sales_unified
UNION ALL
SELECT 'vw_monthly_sales_summary: duplicados (month_start, branch_id)',
       (COUNT(*) - COUNT(DISTINCT (month_start, branch_id)))::BIGINT
FROM analytics.vw_monthly_sales_summary
UNION ALL
SELECT 'vw_department_sales: duplicados (month_start, branch_id, department_id)',
       (COUNT(*) - COUNT(DISTINCT (month_start, branch_id, department_id)))::BIGINT
FROM analytics.vw_department_sales
UNION ALL
SELECT 'vw_product_performance: duplicados (product_key)',
       (COUNT(*) - COUNT(DISTINCT product_key))::BIGINT
FROM analytics.vw_product_performance
UNION ALL
SELECT 'vw_weekly_purchases_summary: duplicados (week_start, branch_id)',
       (COUNT(*) - COUNT(DISTINCT (week_start, branch_id)))::BIGINT
FROM analytics.vw_weekly_purchases_summary
UNION ALL
SELECT 'vw_branch_purchase_distribution: duplicados (month_start, branch_id)',
       (COUNT(*) - COUNT(DISTINCT (month_start, branch_id)))::BIGINT
FROM analytics.vw_branch_purchase_distribution
UNION ALL
SELECT 'vw_data_coverage: duplicados (branch_id, date)',
       (COUNT(*) - COUNT(DISTINCT (branch_id, date)))::BIGINT
FROM analytics.vw_data_coverage
UNION ALL
SELECT 'vw_sales_reconciliation: duplicados (branch_id, sale_date)',
       (COUNT(*) - COUNT(DISTINCT (branch_id, sale_date)))::BIGINT
FROM analytics.vw_sales_reconciliation;

\echo '=== 2. CUADRE MONETARIO ENTRE CAPAS (TODAS LAS DIFERENCIAS DEBEN SER 0.00) ==='
SELECT
    'monthly_sales vs daily_sales_unified (nominal)' AS reconciliation_check,
    ROUND(
        (SELECT SUM(nominal_sales_mxn) FROM analytics.vw_monthly_sales_summary) -
        (SELECT SUM(unified_nominal_sale_mxn) FROM analytics.vw_daily_sales_unified),
        2
    ) AS diff_mxn
UNION ALL
SELECT
    'product_performance vs fact_product_sales (net_sales Jul-26)',
    ROUND(
        (SELECT SUM(net_sales_jul2026_mxn) FROM analytics.vw_product_performance) -
        (SELECT SUM(net_sales_jul2026_mxn) FROM analytics.fact_product_sales),
        2
    )
UNION ALL
SELECT
    'department_sales vs fact_product_sales (depto > 0)',
    ROUND(
        (SELECT SUM(net_sales_jul2026_mxn) FROM analytics.vw_department_sales) -
        (SELECT SUM(net_sales_jul2026_mxn) FROM analytics.fact_product_sales WHERE department_id > 0),
        2
    )
UNION ALL
SELECT
    'weekly_purchases_summary vs fact_weekly_purchases (total)',
    ROUND(
        (SELECT SUM(total_net_outflow_mxn) FROM analytics.vw_weekly_purchases_summary) -
        (SELECT SUM(amount_mxn) FROM analytics.fact_weekly_purchases),
        2
    )
UNION ALL
SELECT
    'branch_purchase_distribution vs weekly_purchases_summary (total)',
    ROUND(
        (SELECT SUM(total_net_outflow_mxn) FROM analytics.vw_branch_purchase_distribution) -
        (SELECT SUM(total_net_outflow_mxn) FROM analytics.vw_weekly_purchases_summary),
        2
    )
UNION ALL
SELECT
    'vw_sales_reconciliation vs sales_reconciliation (original)',
    ROUND(
        (SELECT SUM(original_sale_mxn) FROM analytics.vw_sales_reconciliation) -
        (SELECT SUM(original_sale_mxn) FROM analytics.sales_reconciliation),
        2
    );

\echo '=== 3. CONTEO DE FILAS DE LAS 8 VISTAS POWER BI ==='
SELECT '1. vw_daily_sales_unified'        AS view_name, COUNT(*) AS row_count FROM analytics.vw_daily_sales_unified
UNION ALL SELECT '2. vw_monthly_sales_summary',        COUNT(*) FROM analytics.vw_monthly_sales_summary
UNION ALL SELECT '3. vw_department_sales',             COUNT(*) FROM analytics.vw_department_sales
UNION ALL SELECT '4. vw_product_performance',          COUNT(*) FROM analytics.vw_product_performance
UNION ALL SELECT '5. vw_weekly_purchases_summary',     COUNT(*) FROM analytics.vw_weekly_purchases_summary
UNION ALL SELECT '6. vw_branch_purchase_distribution', COUNT(*) FROM analytics.vw_branch_purchase_distribution
UNION ALL SELECT '7. vw_data_coverage',                COUNT(*) FROM analytics.vw_data_coverage
UNION ALL SELECT '8. vw_sales_reconciliation',         COUNT(*) FROM analytics.vw_sales_reconciliation
ORDER BY view_name;

\echo '=== 4. RESUMEN ABC DE PRODUCTOS POR SUCURSAL (VW_PRODUCT_PERFORMANCE) ==='
SELECT
    branch_id,
    abc_class,
    COUNT(*)                              AS sku_count,
    ROUND(SUM(net_sales_jul2026_mxn), 2)  AS net_sales_jul26,
    ROUND(100.0 * SUM(net_sales_jul2026_mxn)
        / NULLIF(SUM(SUM(net_sales_jul2026_mxn)) OVER (PARTITION BY branch_id), 0), 2) AS pct_sales
FROM analytics.vw_product_performance
GROUP BY branch_id, abc_class
ORDER BY branch_id, abc_class;

\echo '=== 5. DISTRIBUCIÓN ANUAL DE COMPRAS Y TRASPASOS POR SUCURSAL ==='
SELECT
    year_number AS yr,
    branch_id,
    ROUND(SUM(supplier_purchases_mxn), 2)          AS supplier_purchases,
    ROUND(SUM(net_interbranch_transfers_mxn), 2)   AS net_transfers,
    ROUND(SUM(net_merchandise_acquisition_mxn), 2) AS net_acquisition,
    ROUND(SUM(other_expenses_mxn), 2)              AS other_expenses,
    ROUND(
        100.0 * SUM(net_merchandise_acquisition_mxn) FILTER (WHERE nominal_sales_mxn IS NOT NULL AND year_month < '2026-07')
        / NULLIF(SUM(nominal_sales_mxn) FILTER (WHERE nominal_sales_mxn IS NOT NULL AND year_month < '2026-07'), 0),
        2
    )                                              AS purchase_to_sales_full_months_pct
FROM analytics.vw_branch_purchase_distribution
GROUP BY year_number, branch_id
ORDER BY year_number, branch_id;
