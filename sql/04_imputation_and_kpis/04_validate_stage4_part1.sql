/* =============================================================================
 EURUS 2.0 | Etapa 4.2c: Auditoría de cobertura y vista unificada de ventas
 =============================================================================
 Valida:
   1. Unicidad exacta `(branch_id, date)` en `vw_data_coverage` y
      `vw_daily_sales_unified`.
   2. Ausencia de ceros artificiales en días `CLOSED` o `MISSING`.
   3. Consistencia entre `vw_data_coverage.usable_sales_source` y
      `vw_daily_sales_unified.data_source`.
   4. Resumen ejecutivo por sucursal y año listo para diseñar la metodología de
      estimación de los días `MISSING`.
 =============================================================================
*/

\echo '=== 1. CONTROLES DE INTEGRIDAD (TODOS DEBEN SER 0) ==='
SELECT 'vw_data_coverage: duplicados (branch_id, date)' AS check_name,
       COUNT(*) - COUNT(DISTINCT (branch_id, date)) AS issue_count
FROM analytics.vw_data_coverage
UNION ALL
SELECT 'vw_daily_sales_unified: duplicados (branch_id, sale_date)',
       COUNT(*) - COUNT(DISTINCT (branch_id, sale_date))
FROM analytics.vw_daily_sales_unified
UNION ALL
SELECT 'vw_daily_sales_unified: montos no nulos en CLOSED/MISSING',
       COUNT(*)
FROM analytics.vw_daily_sales_unified
WHERE data_source IN ('CLOSED', 'MISSING')
  AND (unified_sale_mxn IS NOT NULL OR unified_gross_profit_mxn IS NOT NULL)
UNION ALL
SELECT 'vw_daily_sales_unified: montos nulos o <= 0 en ORIGINAL/RECONSTRUCTED/ESTIMATED',
       COUNT(*)
FROM analytics.vw_daily_sales_unified
WHERE data_source IN ('ORIGINAL', 'RECONSTRUCTED', 'ESTIMATED')
  AND (unified_sale_mxn IS NULL OR unified_sale_mxn <= 0)
UNION ALL
SELECT 'vw_daily_sales_unified: discrepancia usable_sales_source vs data_source',
       COUNT(*)
FROM analytics.vw_daily_sales_unified
WHERE (usable_sales_source = 'ORIGINAL'         AND data_source <> 'ORIGINAL')
   OR (usable_sales_source = 'RECONSTRUCTED'    AND data_source <> 'RECONSTRUCTED')
   OR (usable_sales_source = 'NONE_CLOSED'      AND data_source <> 'CLOSED')
   OR (usable_sales_source = 'ESTIMATED_NEEDED' AND data_source NOT IN ('MISSING', 'ESTIMATED'));

\echo '=== 2. DIAGNÓSTICO DE COBERTURA POR SUCURSAL (VW_DATA_COVERAGE) ==='
SELECT
    branch_id,
    usable_sales_source,
    operational_status,
    COUNT(*)                                           AS days,
    MIN(date)                                          AS first_date,
    MAX(date)                                          AS last_date,
    COUNT(*) FILTER (WHERE has_original_sales)         AS days_orig,
    COUNT(*) FILTER (WHERE has_inventory_movements)    AS days_inv_mov,
    COUNT(*) FILTER (WHERE has_weekly_purchases)       AS days_purch_wk
FROM analytics.vw_data_coverage
GROUP BY branch_id, usable_sales_source, operational_status
ORDER BY branch_id, first_date, usable_sales_source;

\echo '=== 3. COMPOSICIÓN DE VW_DAILY_SALES_UNIFIED POR SUCURSAL Y PROCEDENCIA ==='
SELECT
    branch_id,
    data_source,
    valuation_basis,
    COUNT(*)                                           AS days,
    MIN(sale_date)                                     AS first_date,
    MAX(sale_date)                                     AS last_date,
    ROUND(SUM(unified_sale_mxn), 2)                    AS total_unified_sale_mxn,
    ROUND(SUM(unified_gross_profit_mxn), 2)            AS total_unified_profit_mxn
FROM analytics.vw_daily_sales_unified
GROUP BY branch_id, data_source, valuation_basis
ORDER BY branch_id, first_date, data_source;

\echo '=== 4. DESGLOSE ANUAL DE PROCEDENCIA EN VW_DAILY_SALES_UNIFIED ==='
SELECT
    branch_id,
    year_number                                                    AS yr,
    COUNT(*) FILTER (WHERE data_source = 'ORIGINAL')               AS d_orig,
    COUNT(*) FILTER (WHERE data_source = 'RECONSTRUCTED')          AS d_recon,
    COUNT(*) FILTER (WHERE data_source = 'ESTIMATED')              AS d_est,
    COUNT(*) FILTER (WHERE data_source = 'CLOSED')                 AS d_closed,
    COUNT(*) FILTER (WHERE data_source = 'MISSING')                AS d_missing
FROM analytics.vw_daily_sales_unified
GROUP BY branch_id, year_number
ORDER BY branch_id, year_number;
