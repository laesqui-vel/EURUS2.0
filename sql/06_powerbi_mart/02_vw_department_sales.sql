/* =============================================================================
 EURUS 2.0 | Etapa 6.2: Participación de departamentos
             (analytics.vw_department_sales)
 =============================================================================
 Propósito:
   Vista de consumo para Power BI que agrega las ventas reconstruidas por mes,
   sucursal y departamento, exponiendo participación en ventas y unidades,
   devoluciones, costo valorizado y margen bruto estimado.

 Notas de diseño:
   - Construida exclusivamente sobre `analytics.fact_product_sales` y las
     dimensiones de `analytics` (sin duplicar filtros de limpieza del POS).
   - Granularidad: `(month_start, branch_id, department_id)`.
   - Excluye `department_id = 0` (`SIN DEPARTAMENTO`, 0.00% de ventas) para
     mantener limpia la participación departamental comercial.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_department_sales;

CREATE VIEW analytics.vw_department_sales AS
WITH dept_monthly AS (
    SELECT
        d.month_start,
        d.year_month,
        d.year_month_key,
        d.year_number,
        d.month_number,
        d.month_name,
        fps.branch_id,
        b.branch_name,
        fps.department_id,
        dep.department_name,
        dep.department_group,
        dep.is_medication,
        COUNT(DISTINCT fps.upc) FILTER (WHERE fps.units_sold > 0)::INTEGER AS active_skus_sold,
        SUM(fps.dispensing_events)::INTEGER                                AS dispensing_events,
        ROUND(SUM(fps.units_sold), 2)                                      AS units_sold,
        ROUND(SUM(fps.units_returned), 2)                                  AS units_returned,
        ROUND(SUM(fps.net_units), 2)                                       AS net_units,
        ROUND(SUM(fps.gross_sales_jul2026_mxn), 2)                         AS gross_sales_jul2026_mxn,
        ROUND(SUM(fps.returns_jul2026_mxn), 2)                             AS returns_jul2026_mxn,
        ROUND(SUM(fps.net_sales_jul2026_mxn), 2)                           AS net_sales_jul2026_mxn,
        ROUND(SUM(fps.net_cost_jul2026_mxn), 2)                            AS net_cost_jul2026_mxn,
        ROUND(SUM(fps.estimated_gross_profit_jul2026_mxn), 2)              AS estimated_gross_profit_jul2026_mxn
    FROM analytics.fact_product_sales fps
    JOIN analytics.dim_date d
        ON d.date = fps.sale_date
    JOIN analytics.dim_branch b
        ON b.branch_id = fps.branch_id
    JOIN analytics.dim_department dep
        ON dep.department_id = fps.department_id
    WHERE fps.department_id > 0
    GROUP BY
        d.month_start, d.year_month, d.year_month_key, d.year_number,
        d.month_number, d.month_name, fps.branch_id, b.branch_name,
        fps.department_id, dep.department_name, dep.department_group,
        dep.is_medication
)
SELECT
    month_start,
    year_month,
    year_month_key,
    year_number,
    month_number,
    month_name,
    branch_id,
    branch_name,
    department_id,
    department_name,
    department_group,
    is_medication,
    active_skus_sold,
    dispensing_events,
    units_sold,
    units_returned,
    net_units,
    gross_sales_jul2026_mxn,
    returns_jul2026_mxn,
    net_sales_jul2026_mxn,
    net_cost_jul2026_mxn,
    estimated_gross_profit_jul2026_mxn,
    ROUND(
        100.0 * estimated_gross_profit_jul2026_mxn / NULLIF(net_sales_jul2026_mxn, 0),
        2
    )                                                               AS estimated_gross_margin_pct,
    ROUND(
        100.0 * net_sales_jul2026_mxn
        / NULLIF(SUM(net_sales_jul2026_mxn) OVER (PARTITION BY month_start, branch_id), 0),
        2
    )                                                               AS dept_share_of_branch_month_sales_pct,
    ROUND(
        100.0 * net_units
        / NULLIF(SUM(net_units) OVER (PARTITION BY month_start, branch_id), 0),
        2
    )                                                               AS dept_share_of_branch_month_units_pct
FROM dept_monthly;

COMMENT ON VIEW analytics.vw_department_sales IS
    'Vista de consumo para Power BI: ventas mensuales reconstruidas, rentabilidad y participación por departamento y sucursal (precios constantes Jul-2026).';

COMMIT;
