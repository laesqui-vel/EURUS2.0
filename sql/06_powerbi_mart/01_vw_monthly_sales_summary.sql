/* =============================================================================
 EURUS 2.0 | Etapa 6.1: Resumen mensual de ventas por sucursal
             (analytics.vw_monthly_sales_summary)
 =============================================================================
 Propósito:
   Vista de consumo para Power BI con el desempeño mensual de ventas nominales,
   ventas reales (precios constantes julio 2026), utilidad bruta, crecimiento
   interanual (volumen vs. precio) y participación de cada sucursal en el total
   mensual de la red.

 Notas de diseño:
   - Capa de consumo delgada sobre `analytics.vw_real_vs_nominal_sales_monthly`
     (sin duplicar reglas de negocio ni lógica de consolidación).
   - Granularidad: `(month_start, branch_id)`.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_branch_purchase_distribution;
DROP VIEW IF EXISTS analytics.vw_monthly_sales_summary;

CREATE VIEW analytics.vw_monthly_sales_summary AS
SELECT
    m.month_start,
    m.year_month,
    m.year_month_key,
    m.year_number,
    m.month_number,
    m.month_name,
    m.days_in_month,
    m.branch_id,
    m.branch_name,
    m.sales_days,
    m.original_days,
    m.reconstructed_days,
    m.estimated_days,
    m.calibrated_2025_days,
    m.closed_days,
    m.missing_days,
    m.nominal_sales_mxn,
    m.nominal_gross_profit_mxn,
    m.nominal_gross_margin_pct,
    m.real_sales_jul2026_mxn,
    m.primary_unified_sales_mxn,
    m.avg_daily_nominal_sales_mxn,
    m.avg_daily_real_sales_jul2026_mxn,
    m.avg_price_index_jul2026_100,
    m.yoy_nominal_growth_pct,
    m.yoy_real_volume_growth_pct,
    m.yoy_implied_price_effect_pp,
    ROUND(
        100.0 * m.nominal_sales_mxn
        / NULLIF(SUM(m.nominal_sales_mxn) OVER (PARTITION BY m.month_start), 0),
        2
    )                                                               AS branch_share_of_monthly_nominal_pct,
    ROUND(
        100.0 * m.real_sales_jul2026_mxn
        / NULLIF(SUM(m.real_sales_jul2026_mxn) OVER (PARTITION BY m.month_start), 0),
        2
    )                                                               AS branch_share_of_monthly_real_pct,
    m.pct_original_days,
    m.pct_reconstructed_days,
    m.pct_estimated_days
FROM analytics.vw_real_vs_nominal_sales_monthly m;

COMMENT ON VIEW analytics.vw_monthly_sales_summary IS
    'Vista de consumo para Power BI: ventas mensuales por sucursal (nominales y reales Jul-2026), márgenes, crecimiento YoY y participación de red.';

COMMIT;
