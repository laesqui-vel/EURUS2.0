/* =============================================================================
 EURUS 2.0 | Etapa 3.4: Conciliación de ventas (analytics.sales_reconciliation)
 =============================================================================
 Propósito:
   Comparar las ventas diarias oficiales (nominales a precios corrientes en
   `analytics.fact_daily_sales`) contra las ventas diarias reconstruidas desde
   el POS (reales a precios constantes de julio 2026 en
   `analytics.fact_daily_sales_reconstructed`) en los periodos de coincidencia.

 Notas de diseño:
   - Incluye únicamente días donde existe corte diario con monto válido
     (`sale_mxn IS NOT NULL`) y registro reconstruido desde POS
     (`net_sales_jul2026_mxn > 0`).
   - Además de las diferencias monetarias y porcentuales, expone:
       * `implicit_price_ratio`: cociente `original_sale_mxn / reconstructed_net_sales_jul2026_mxn`,
         base econométrica del deflactor implícito de precios tipo Paasche
         (base julio 2026 = 1.0) que se modelará en la Etapa 4.
       * Comparativo de utilidad bruta y margen porcentual (puntos porcentuales).
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.sales_reconciliation;

CREATE VIEW analytics.sales_reconciliation AS
SELECT
    ds.branch_id,
    ds.sale_date,
    ds.date_key,
    ds.sale_mxn                                                     AS original_sale_mxn,
    r.gross_sales_jul2026_mxn                                       AS reconstructed_gross_sales_jul2026_mxn,
    r.returns_jul2026_mxn                                           AS reconstructed_returns_jul2026_mxn,
    r.net_sales_jul2026_mxn                                         AS reconstructed_net_sales_jul2026_mxn,
    ROUND(ds.sale_mxn - r.net_sales_jul2026_mxn, 2)                 AS monetary_diff_mxn,
    ROUND(
        100.0 * (ds.sale_mxn - r.net_sales_jul2026_mxn)
        / NULLIF(r.net_sales_jul2026_mxn, 0),
        2
    )                                                               AS pct_diff,
    ROUND(
        ds.sale_mxn / NULLIF(r.net_sales_jul2026_mxn, 0),
        6
    )                                                               AS implicit_price_ratio,
    ds.gross_profit_mxn                                             AS original_gross_profit_mxn,
    r.estimated_gross_profit_jul2026_mxn                            AS reconstructed_gross_profit_jul2026_mxn,
    ROUND(
        ds.gross_profit_mxn - r.estimated_gross_profit_jul2026_mxn,
        2
    )                                                               AS gross_profit_diff_mxn,
    ds.gross_margin_pct                                             AS original_gross_margin_pct,
    r.estimated_gross_margin_pct_jul2026                            AS reconstructed_gross_margin_pct_jul2026,
    ROUND(
        ds.gross_margin_pct - r.estimated_gross_margin_pct_jul2026,
        2
    )                                                               AS margin_diff_pp
FROM analytics.fact_daily_sales ds
JOIN analytics.fact_daily_sales_reconstructed r
    ON r.branch_id = ds.branch_id
   AND r.sale_date = ds.sale_date
WHERE ds.sale_mxn IS NOT NULL
  AND r.net_sales_jul2026_mxn > 0;

COMMENT ON VIEW analytics.sales_reconciliation IS
    'Conciliación diaria entre ventas oficiales (nominales) y ventas reconstruidas desde POS (precios constantes julio 2026), incluyendo razón implícita de precios y margen.';

COMMIT;
