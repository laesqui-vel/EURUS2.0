/* =============================================================================
 EURUS 2.0 | Etapa 6.4: Evolución semanal de compras, traspasos y gastos
             (analytics.vw_weekly_purchases_summary)
 =============================================================================
 Propósito:
   Vista de consumo para Power BI que resume la evolución semanal de compras a
   proveedores, traspasos intersucursal y otros gastos operativos por sucursal.

 Notas de diseño:
   - Construida directamente sobre `analytics.fact_weekly_purchases`,
     `analytics.dim_date` y `analytics.dim_branch`.
   - Granularidad: `(week_start, branch_id)`.
   - Distingue explícitamente:
       * `supplier_purchases_mxn`         : compras a proveedores externos (`COMPRA_PROVEEDOR`).
       * `net_interbranch_transfers_mxn`  : traspasos netos (`TRASPASO_INTERSUCURSAL`,
         negativo en matriz `S` que abastece, positivo en `C` y `Y` que reciben).
       * `net_merchandise_acquisition_mxn`: adquisición neta real de mercancía
         (`supplier_purchases_mxn + net_interbranch_transfers_mxn`), clave para
         evitar sesgos contables por el modelo de compras centralizadas.
       * `other_expenses_mxn`             : gastos operativos (`OTROS_GASTOS`).
       * `total_net_outflow_mxn`          : flujo neto total semanal.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_branch_purchase_distribution;
DROP VIEW IF EXISTS analytics.vw_weekly_purchases_summary;

CREATE VIEW analytics.vw_weekly_purchases_summary AS
SELECT
    wp.week_start,
    d.date_key                                                      AS week_start_date_key,
    d.iso_year,
    d.iso_week,
    d.year_week,
    d.month_start,
    d.year_month,
    d.year_month_key,
    d.year_number,
    d.month_number,
    d.month_name,
    d.is_within_pos_window,
    wp.branch_id,
    b.branch_name,
    COUNT(*)::INTEGER                                               AS total_records,
    COUNT(DISTINCT wp.supplier) FILTER (
        WHERE wp.record_type = 'COMPRA_PROVEEDOR'
    )::INTEGER                                                      AS active_suppliers_count,
    ROUND(
        COALESCE(SUM(wp.amount_mxn) FILTER (WHERE wp.record_type = 'COMPRA_PROVEEDOR'), 0),
        2
    )                                                               AS supplier_purchases_mxn,
    ROUND(
        COALESCE(SUM(wp.amount_mxn) FILTER (WHERE wp.record_type = 'TRASPASO_INTERSUCURSAL'), 0),
        2
    )                                                               AS net_interbranch_transfers_mxn,
    ROUND(
        COALESCE(
            SUM(wp.amount_mxn) FILTER (
                WHERE wp.record_type IN ('COMPRA_PROVEEDOR', 'TRASPASO_INTERSUCURSAL')
            ),
            0
        ),
        2
    )                                                               AS net_merchandise_acquisition_mxn,
    ROUND(
        COALESCE(SUM(wp.amount_mxn) FILTER (WHERE wp.record_type = 'OTROS_GASTOS'), 0),
        2
    )                                                               AS other_expenses_mxn,
    ROUND(COALESCE(SUM(wp.amount_mxn), 0), 2)                       AS total_net_outflow_mxn
FROM analytics.fact_weekly_purchases wp
JOIN analytics.dim_date d
    ON d.date = wp.week_start
JOIN analytics.dim_branch b
    ON b.branch_id = wp.branch_id
GROUP BY
    wp.week_start, d.date_key, d.iso_year, d.iso_week, d.year_week,
    d.month_start, d.year_month, d.year_month_key, d.year_number,
    d.month_number, d.month_name, d.is_within_pos_window,
    wp.branch_id, b.branch_name;

COMMENT ON VIEW analytics.vw_weekly_purchases_summary IS
    'Vista de consumo para Power BI: evolución semanal de compras a proveedores, traspasos intersucursal, adquisición neta de mercancía y otros gastos por sucursal.';

COMMIT;
