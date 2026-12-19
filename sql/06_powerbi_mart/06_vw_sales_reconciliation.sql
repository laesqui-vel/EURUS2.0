/* =============================================================================
 EURUS 2.0 | Etapa 6.6: Interfaz Power BI de conciliación de ventas
             (analytics.vw_sales_reconciliation)
 =============================================================================
 Propósito:
   Vista de consumo estandarizada (`vw_*`) sobre `analytics.sales_reconciliation`
   para analizar en Power BI la convergencia entre cortes diarios oficiales
   (nominales) y ventas reconstruidas desde el POS (precios constantes Jul-2026).

 Notas de diseño:
   - Capa delgada sobre `analytics.sales_reconciliation` + `analytics.dim_date`
     + `analytics.dim_branch` (cero duplicación de cálculos).
   - Granularidad: `(branch_id, sale_date)` en los 3,757 días de traslape.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_sales_reconciliation;

CREATE VIEW analytics.vw_sales_reconciliation AS
SELECT
    sr.branch_id,
    b.branch_name,
    sr.sale_date,
    sr.date_key,
    d.year_number,
    d.year_quarter,
    d.month_number,
    d.year_month,
    d.year_month_key,
    d.month_start,
    sr.original_sale_mxn,
    sr.reconstructed_gross_sales_jul2026_mxn,
    sr.reconstructed_returns_jul2026_mxn,
    sr.reconstructed_net_sales_jul2026_mxn,
    sr.monetary_diff_mxn,
    sr.pct_diff,
    sr.implicit_price_ratio,
    sr.original_gross_profit_mxn,
    sr.reconstructed_gross_profit_jul2026_mxn,
    sr.gross_profit_diff_mxn,
    sr.original_gross_margin_pct,
    sr.reconstructed_gross_margin_pct_jul2026,
    sr.margin_diff_pp
FROM analytics.sales_reconciliation sr
JOIN analytics.dim_date d
    ON d.date = sr.sale_date
JOIN analytics.dim_branch b
    ON b.branch_id = sr.branch_id;

COMMENT ON VIEW analytics.vw_sales_reconciliation IS
    'Vista de consumo para Power BI: conciliación diaria entre ventas oficiales nominales y ventas reconstruidas desde POS (precios constantes Jul-2026).';

COMMIT;
