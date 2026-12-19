/* =============================================================================
 EURUS 2.0 | Etapa 3.1: Hechos de ventas diarias observadas (analytics.fact_daily_sales)
 =============================================================================
 Propósito:
   Exponer los cortes diarios oficiales de ventas y utilidad bruta a granularidad
   `(branch_id, sale_date)`, preservando estrictamente los valores `NULL` en días
   cerrados y sin imputar ceros artificiales en días sin registro (como la brecha
   real de sucursal Y entre 2022-06-25 y 2022-10-31).

 Notas de diseño:
   - Granularidad: una fila por `(branch_id, sale_date)` presente en `public.daily_sales`.
   - Se agregan métricas derivadas limpias (`implied_cogs_mxn`, `gross_margin_pct`,
     `is_closed_day`) y llaves de enlace (`date_key`, `sales_coverage_status`)
     para integración directa con Power BI y auditoría.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.sales_reconciliation;
DROP VIEW IF EXISTS analytics.fact_daily_sales;

CREATE VIEW analytics.fact_daily_sales AS
SELECT
    ds.sale_date,
    d.date_key,
    ds.branch_id,
    ds.sale_mxn,
    ds.gross_profit_mxn,
    CASE
        WHEN ds.sale_mxn IS NOT NULL AND ds.gross_profit_mxn IS NOT NULL
            THEN ROUND(ds.sale_mxn - ds.gross_profit_mxn, 2)
        ELSE NULL
    END                                                             AS implied_cogs_mxn,
    CASE
        WHEN ds.sale_mxn IS NOT NULL AND ds.sale_mxn > 0
            THEN ROUND(100.0 * ds.gross_profit_mxn / ds.sale_mxn, 2)
        ELSE NULL
    END                                                             AS gross_margin_pct,
    (ds.sale_mxn IS NULL)                                           AS is_closed_day,
    bbd.sales_coverage_status
FROM public.daily_sales ds
JOIN analytics.dim_date d
    ON d.date = ds.sale_date
JOIN analytics.bridge_branch_date bbd
    ON bbd.branch_id = ds.branch_id
   AND bbd.date = ds.sale_date;

COMMENT ON VIEW analytics.fact_daily_sales IS
    'Hechos de ventas diarias observadas desde cortes oficiales (granularidad sucursal-fecha). Preserva NULL en días cerrados y excluye imputaciones artificiales.';

COMMIT;
