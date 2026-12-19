/* =============================================================================
 EURUS 2.0 | Etapa 6.3: Desempeño acumulado por producto y clasificación ABC
             (analytics.vw_product_performance)
 =============================================================================
 Propósito:
   Vista de consumo para Power BI con el desempeño integral de cada SKU por
   sucursal (`product_key`), combinando rotación, devoluciones, ventas netas,
   utilidad valorizada a precios julio 2026, clasificación farmacológica y
   segmentación Pareto ABC (80% / 15% / 5% / SIN ROTACIÓN).

 Notas de diseño:
   - Construida exclusivamente sobre `analytics.dim_product`,
     `analytics.fact_product_sales`, `analytics.dim_branch` y
     `analytics.dim_active_ingredient` (sin duplicar reglas del POS).
   - Granularidad: una fila por `(branch_id, upc)` (`product_key`), excluyendo
     códigos centinela (`is_sentinel_upc = TRUE`).
   - Preserva los SKUs de catálogo sin ventas en el periodo POS bajo
     `abc_class = 'NO_ROTATION'` para gestión de surtido e inventario inmovilizado.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_product_performance;

CREATE VIEW analytics.vw_product_performance AS
WITH sku_sales AS (
    SELECT
        product_key,
        MIN(sale_date)                                              AS first_sale_date,
        MAX(sale_date)                                              AS last_sale_date,
        COUNT(DISTINCT sale_date)::INTEGER                          AS active_selling_days,
        SUM(dispensing_events)::INTEGER                             AS dispensing_events,
        ROUND(SUM(units_sold), 2)                                   AS units_sold,
        ROUND(SUM(units_returned), 2)                               AS units_returned,
        ROUND(SUM(net_units), 2)                                    AS net_units,
        ROUND(SUM(gross_sales_jul2026_mxn), 2)                      AS gross_sales_jul2026_mxn,
        ROUND(SUM(returns_jul2026_mxn), 2)                          AS returns_jul2026_mxn,
        ROUND(SUM(net_sales_jul2026_mxn), 2)                        AS net_sales_jul2026_mxn,
        ROUND(SUM(net_cost_jul2026_mxn), 2)                         AS net_cost_jul2026_mxn,
        ROUND(SUM(estimated_gross_profit_jul2026_mxn), 2)           AS estimated_gross_profit_jul2026_mxn
    FROM analytics.fact_product_sales
    GROUP BY product_key
),
combined AS (
    SELECT
        p.product_key,
        p.branch_id,
        b.branch_name,
        p.upc,
        p.product_name,
        p.department_id,
        p.department_name,
        p.is_medication,
        p.active_ingredient_key,
        p.generic_group,
        p.active_ingredient,
        COALESCE(ai.is_combination_drug, FALSE)                     AS is_combination_drug,
        p.price_jul2026,
        p.cost_jul2026,
        p.gross_margin_pct_jul2026                                  AS catalog_margin_pct,
        p.has_valid_cost,
        p.has_negative_margin,
        s.first_sale_date,
        s.last_sale_date,
        COALESCE(s.active_selling_days, 0)                          AS active_selling_days,
        COALESCE(s.dispensing_events, 0)                            AS dispensing_events,
        COALESCE(s.units_sold, 0.00)                                AS units_sold,
        COALESCE(s.units_returned, 0.00)                            AS units_returned,
        COALESCE(s.net_units, 0.00)                                 AS net_units,
        COALESCE(s.gross_sales_jul2026_mxn, 0.00)                   AS gross_sales_jul2026_mxn,
        COALESCE(s.returns_jul2026_mxn, 0.00)                       AS returns_jul2026_mxn,
        COALESCE(s.net_sales_jul2026_mxn, 0.00)                     AS net_sales_jul2026_mxn,
        COALESCE(s.net_cost_jul2026_mxn, 0.00)                      AS net_cost_jul2026_mxn,
        COALESCE(s.estimated_gross_profit_jul2026_mxn, 0.00)        AS estimated_gross_profit_jul2026_mxn
    FROM analytics.dim_product p
    JOIN analytics.dim_branch b
        ON b.branch_id = p.branch_id
    LEFT JOIN analytics.dim_active_ingredient ai
        ON ai.active_ingredient_key = p.active_ingredient_key
    LEFT JOIN sku_sales s
        ON s.product_key = p.product_key
    WHERE NOT p.is_sentinel_upc
),
pareto AS (
    SELECT
        c.*,
        SUM(c.net_sales_jul2026_mxn) OVER (PARTITION BY c.branch_id) AS branch_total_net_sales,
        SUM(c.net_sales_jul2026_mxn) OVER (
            PARTITION BY c.branch_id
            ORDER BY c.net_sales_jul2026_mxn DESC, c.upc
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        )                                                            AS branch_cumulative_sales
    FROM combined c
)
SELECT
    product_key,
    branch_id,
    branch_name,
    upc,
    product_name,
    department_id,
    department_name,
    is_medication,
    active_ingredient_key,
    generic_group,
    active_ingredient,
    is_combination_drug,
    price_jul2026,
    cost_jul2026,
    catalog_margin_pct,
    has_valid_cost,
    has_negative_margin,
    first_sale_date,
    last_sale_date,
    active_selling_days,
    dispensing_events,
    units_sold,
    units_returned,
    net_units,
    ROUND(100.0 * units_returned / NULLIF(units_sold, 0), 2)        AS return_rate_pct,
    gross_sales_jul2026_mxn,
    returns_jul2026_mxn,
    net_sales_jul2026_mxn,
    net_cost_jul2026_mxn,
    estimated_gross_profit_jul2026_mxn,
    ROUND(
        100.0 * estimated_gross_profit_jul2026_mxn / NULLIF(net_sales_jul2026_mxn, 0),
        2
    )                                                               AS realized_margin_pct,
    ROUND(
        100.0 * net_sales_jul2026_mxn / NULLIF(branch_total_net_sales, 0),
        4
    )                                                               AS revenue_share_in_branch_pct,
    ROUND(
        100.0 * branch_cumulative_sales / NULLIF(branch_total_net_sales, 0),
        2
    )                                                               AS cumulative_revenue_pct,
    CASE
        WHEN units_sold = 0 OR net_sales_jul2026_mxn <= 0
            THEN 'NO_ROTATION'
        WHEN branch_cumulative_sales / NULLIF(branch_total_net_sales, 0) <= 0.80
            THEN 'A'
        WHEN branch_cumulative_sales / NULLIF(branch_total_net_sales, 0) <= 0.95
            THEN 'B'
        ELSE 'C'
    END                                                             AS abc_class
FROM pareto;

COMMENT ON VIEW analytics.vw_product_performance IS
    'Vista de consumo para Power BI: desempeño histórico por SKU y sucursal (rotación, devoluciones, rentabilidad Jul-2026, farmacología y clasificación Pareto ABC).';

COMMIT;
