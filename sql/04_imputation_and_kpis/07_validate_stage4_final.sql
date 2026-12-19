/* =============================================================================
 EURUS 2.0 | Etapa 4.5: Auditoría final de cierre de Etapa 4
 =============================================================================
 Verifica:
   1. Tablero completo `analytics.vw_stage4_quality_controls` (todos PASS).
   2. Resumen de `analytics.fact_daily_sales_estimated` por método y sucursal.
   3. Evolución anual del índice de precios (base Jul-2026 = 100) por bloque.
   4. Comparativo anual Nominal vs. Real (volumen Jul-2026) por sucursal.
 =============================================================================
*/

\echo '=== 1. TABLERO DE CONTROLES DE CALIDAD ETAPA 4 ==='
SELECT * FROM analytics.vw_stage4_quality_controls ORDER BY check_id;

\echo '=== 2. RESUMEN DE FACT_DAILY_SALES_ESTIMATED ==='
SELECT
    branch_id,
    estimation_method,
    COUNT(*)                                  AS days,
    MIN(sale_date)                            AS first_date,
    MAX(sale_date)                            AS last_date,
    ROUND(SUM(estimated_sale_mxn), 2)         AS sum_est_sale_mxn,
    ROUND(SUM(estimated_gross_profit_mxn), 2) AS sum_est_profit_mxn,
    ROUND(AVG(ci_upper_sale_mxn - ci_lower_sale_mxn), 2) AS avg_ci90_width_mxn
FROM analytics.fact_daily_sales_estimated
GROUP BY branch_id, estimation_method
ORDER BY branch_id, first_date;

\echo '=== 3. COMPOSICIÓN FINAL DE VW_DAILY_SALES_UNIFIED ==='
SELECT
    branch_id,
    data_source,
    has_nominal_calibration,
    COUNT(*)                                     AS days,
    ROUND(SUM(unified_sale_mxn), 2)              AS sum_primary_mxn,
    ROUND(SUM(unified_nominal_sale_mxn), 2)      AS sum_nominal_mxn,
    ROUND(SUM(unified_real_jul2026_sale_mxn), 2) AS sum_real_jul26_mxn
FROM analytics.vw_daily_sales_unified
GROUP BY branch_id, data_source, has_nominal_calibration
ORDER BY branch_id, data_source, has_nominal_calibration;

\echo '=== 4. ÍNDICE DE PRECIOS ANUAL PROMEDIO POR BLOQUE (BASE JUL-2026 = 100) ==='
SELECT
    year_number AS yr,
    ROUND(AVG(price_index_jul2026_100) FILTER (WHERE department_block = 'ALL'), 2)            AS idx_all,
    ROUND(AVG(price_index_jul2026_100) FILTER (WHERE department_block = 'GENERICO'), 2)       AS idx_generico,
    ROUND(AVG(price_index_jul2026_100) FILTER (WHERE department_block = 'PATENTE'), 2)        AS idx_patente,
    ROUND(AVG(price_index_jul2026_100) FILTER (WHERE department_block = 'PERFUMERIA'), 2)     AS idx_perfumeria,
    ROUND(AVG(price_index_jul2026_100) FILTER (WHERE department_block = 'REBOTICA_BEBES'), 2) AS idx_rebotica_bebes,
    ROUND(AVG(yoy_inflation_pct)       FILTER (WHERE department_block = 'ALL'), 2)            AS avg_yoy_inf_all_pct
FROM analytics.vw_monthly_price_index
GROUP BY year_number
ORDER BY year_number;

\echo '=== 5. VENTAS ANUALES NOMINALES VS. REALES (PRECIOS JUL-2026) POR SUCURSAL ==='
SELECT
    branch_id,
    year_number AS yr,
    SUM(sales_days)                        AS sales_days,
    SUM(original_days)                     AS d_orig,
    SUM(reconstructed_days)                AS d_recon,
    SUM(estimated_days)                    AS d_est,
    ROUND(SUM(nominal_sales_mxn), 2)       AS nominal_sales_mxn,
    ROUND(SUM(real_sales_jul2026_mxn), 2)  AS real_sales_jul26_mxn,
    ROUND(100.0 * SUM(nominal_gross_profit_mxn) / NULLIF(SUM(nominal_sales_mxn), 0), 2) AS gross_margin_pct
FROM analytics.vw_real_vs_nominal_sales_monthly
GROUP BY branch_id, year_number
ORDER BY branch_id, year_number;
