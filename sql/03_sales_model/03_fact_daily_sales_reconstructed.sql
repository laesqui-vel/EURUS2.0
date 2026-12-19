/* =============================================================================
 EURUS 2.0 | Etapa 3.3: Hechos de ventas diarias reconstruidas
             (analytics.fact_daily_sales_reconstructed)
 =============================================================================
 Propósito:
   Consolidar `analytics.fact_product_sales` a granularidad sucursal-fecha
   `(branch_id, sale_date)` para obtener el volumen diario reconstruido desde el
   POS valorizado a precios constantes de julio 2026.

 Notas de diseño:
   - Mantiene consistencia exacta (suma 1:1) con `analytics.fact_product_sales`.
   - Expone `missing_cost_sales_jul2026_mxn` como indicador de transparencia
     sobre la fracción de venta proveniente de los SKUs sin costo capturado.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.sales_reconciliation;
DROP VIEW IF EXISTS analytics.fact_daily_sales_reconstructed;

CREATE VIEW analytics.fact_daily_sales_reconstructed AS
SELECT
    sale_date,
    date_key,
    branch_id,
    COUNT(DISTINCT upc) FILTER (WHERE units_sold > 0)::INTEGER      AS distinct_skus_sold,
    SUM(dispensing_events)::INTEGER                                 AS dispensing_events,
    ROUND(SUM(units_sold), 2)                                       AS units_sold,
    ROUND(SUM(units_returned), 2)                                   AS units_returned,
    ROUND(SUM(net_units), 2)                                        AS net_units,
    ROUND(SUM(gross_sales_jul2026_mxn), 2)                          AS gross_sales_jul2026_mxn,
    ROUND(SUM(returns_jul2026_mxn), 2)                              AS returns_jul2026_mxn,
    ROUND(SUM(net_sales_jul2026_mxn), 2)                            AS net_sales_jul2026_mxn,
    ROUND(SUM(net_cost_jul2026_mxn), 2)                             AS net_cost_jul2026_mxn,
    ROUND(SUM(estimated_gross_profit_jul2026_mxn), 2)               AS estimated_gross_profit_jul2026_mxn,
    ROUND(
        100.0 * SUM(estimated_gross_profit_jul2026_mxn)
        / NULLIF(SUM(net_sales_jul2026_mxn), 0),
        2
    )                                                               AS estimated_gross_margin_pct_jul2026,
    ROUND(
        COALESCE(SUM(net_sales_jul2026_mxn) FILTER (WHERE NOT has_valid_cost), 0),
        2
    )                                                               AS missing_cost_sales_jul2026_mxn
FROM analytics.fact_product_sales
GROUP BY sale_date, date_key, branch_id;

COMMENT ON VIEW analytics.fact_daily_sales_reconstructed IS
    'Ventas diarias reconstruidas desde el POS a precios constantes de julio 2026 (granularidad sucursal-fecha), agregadas directamente desde fact_product_sales.';

COMMIT;
