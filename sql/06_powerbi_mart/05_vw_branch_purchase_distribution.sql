/* =============================================================================
 EURUS 2.0 | Etapa 6.5: Distribución de compras entre sucursales
             (analytics.vw_branch_purchase_distribution)
 =============================================================================
 Propósito:
   Vista de consumo para Power BI que compara la distribución mensual de compras
   externas, traspasos intersucursal y adquisición neta de mercancía entre las
   tres sucursales (`S`, `C`, `Y`), vinculándola con las ventas nominales del
   mes para calcular el Purchase-to-Sales Ratio (%).

 Notas de diseño:
   - Capa de consumo construida sobre `analytics.vw_weekly_purchases_summary` y
     `analytics.vw_monthly_sales_summary` (sin duplicar cálculos).
   - Granularidad: `(month_start, branch_id)` para todo el horizonte con compras
     (`2023-01` a `2026-10`).
   - Contrasta dos participaciones clave del modelo de compras centralizadas:
       * `branch_share_of_supplier_purchases_pct`: dónde se factura la compra.
       * `branch_share_of_net_acquisition_pct`   : dónde se queda realmente la
         mercancía después de los traspasos desde matriz `S` hacia `C` y `Y`.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_branch_purchase_distribution;

CREATE VIEW analytics.vw_branch_purchase_distribution AS
WITH monthly_purch AS (
    SELECT
        month_start,
        year_month,
        year_month_key,
        year_number,
        month_number,
        month_name,
        BOOL_OR(is_within_pos_window)                               AS has_pos_window_overlap,
        branch_id,
        branch_name,
        COUNT(*)::INTEGER                                           AS purchase_weeks,
        ROUND(SUM(supplier_purchases_mxn), 2)                       AS supplier_purchases_mxn,
        ROUND(SUM(net_interbranch_transfers_mxn), 2)                AS net_interbranch_transfers_mxn,
        ROUND(SUM(net_merchandise_acquisition_mxn), 2)              AS net_merchandise_acquisition_mxn,
        ROUND(SUM(other_expenses_mxn), 2)                           AS other_expenses_mxn,
        ROUND(SUM(total_net_outflow_mxn), 2)                        AS total_net_outflow_mxn
    FROM analytics.vw_weekly_purchases_summary
    GROUP BY
        month_start, year_month, year_month_key, year_number,
        month_number, month_name, branch_id, branch_name
)
SELECT
    p.month_start,
    p.year_month,
    p.year_month_key,
    p.year_number,
    p.month_number,
    p.month_name,
    p.has_pos_window_overlap,
    p.branch_id,
    p.branch_name,
    p.purchase_weeks,
    p.supplier_purchases_mxn,
    p.net_interbranch_transfers_mxn,
    p.net_merchandise_acquisition_mxn,
    p.other_expenses_mxn,
    p.total_net_outflow_mxn,
    ROUND(
        100.0 * p.supplier_purchases_mxn
        / NULLIF(SUM(p.supplier_purchases_mxn) OVER (PARTITION BY p.month_start), 0),
        2
    )                                                               AS branch_share_of_supplier_purchases_pct,
    ROUND(
        100.0 * p.net_merchandise_acquisition_mxn
        / NULLIF(SUM(p.net_merchandise_acquisition_mxn) OVER (PARTITION BY p.month_start), 0),
        2
    )                                                               AS branch_share_of_net_acquisition_pct,
    ROUND(
        100.0 * p.other_expenses_mxn
        / NULLIF(SUM(p.other_expenses_mxn) OVER (PARTITION BY p.month_start), 0),
        2
    )                                                               AS branch_share_of_other_expenses_pct,
    s.nominal_sales_mxn,
    s.nominal_gross_profit_mxn,
    ROUND(
        100.0 * p.net_merchandise_acquisition_mxn / NULLIF(s.nominal_sales_mxn, 0),
        2
    )                                                               AS purchase_to_sales_ratio_pct
FROM monthly_purch p
LEFT JOIN analytics.vw_monthly_sales_summary s
    ON s.month_start = p.month_start
   AND s.branch_id = p.branch_id;

COMMENT ON VIEW analytics.vw_branch_purchase_distribution IS
    'Vista de consumo para Power BI: distribución mensual de compras externas, traspasos netos y adquisición de mercancía entre sucursales, con Purchase-to-Sales Ratio (%).';

COMMIT;
