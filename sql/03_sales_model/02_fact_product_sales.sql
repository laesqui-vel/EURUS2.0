/* =============================================================================
 EURUS 2.0 | Etapa 3.2: Hechos de ventas por producto (analytics.fact_product_sales)
 =============================================================================
 Propósito:
   Reconstruir las ventas, devoluciones, costos y utilidad bruta a nivel SKU
   `(branch_id, sale_date, upc)` a partir de los movimientos transaccionales del
   POS (`analytics.fact_inventory_movements`) valorizados a precios y costos
   constantes de julio 2026 (`analytics.dim_product`).

 Notas de diseño:
   - Interpretación económica: al valorar cada unidad a precios fijos de julio
     2026 (`price_jul2026`, `cost_jul2026`), esta vista produce una serie de
     volumen real a precios constantes.
   - Reglas de limpieza auditadas:
       1. Incluye únicamente salidas por venta (`type_of_move = 's'`) y
          devoluciones (`type_of_move = 'd'`) con `quantity > 0`.
       2. Excluye códigos centinela (`is_sentinel_upc = TRUE`: `'00'`, `'000'`).
       3. Excluye días de pre-apertura (`is_pre_opening = TRUE`: pruebas POS en
          sucursal C del 2021-01-02 al 2021-01-04).
       4. Convierte `quantity` de `real` a `NUMERIC` antes de multiplicar para
          evitar deriva de redondeo en punto flotante.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.sales_reconciliation;
DROP VIEW IF EXISTS analytics.fact_daily_sales_reconstructed;
DROP VIEW IF EXISTS analytics.fact_product_sales;

CREATE VIEW analytics.fact_product_sales AS
WITH aggregated_moves AS (
    SELECT
        im.occurred_at::DATE                                        AS sale_date,
        d.date_key,
        im.branch_id,
        im.upc,
        p.product_key,
        p.department_id,
        p.active_ingredient_key,
        p.price_jul2026,
        p.cost_jul2026,
        p.has_valid_cost,
        COUNT(*) FILTER (WHERE im.type_of_move = 's')::INTEGER      AS dispensing_events,
        COALESCE(
            SUM(im.quantity::NUMERIC) FILTER (WHERE im.type_of_move = 's'),
            0::NUMERIC
        )                                                           AS units_sold,
        COALESCE(
            SUM(im.quantity::NUMERIC) FILTER (WHERE im.type_of_move = 'd'),
            0::NUMERIC
        )                                                           AS units_returned
    FROM analytics.fact_inventory_movements im
    JOIN analytics.dim_product p
        ON p.branch_id = im.branch_id
       AND p.upc = im.upc
    JOIN analytics.dim_date d
        ON d.date = im.occurred_at::DATE
    JOIN analytics.bridge_branch_date bbd
        ON bbd.branch_id = im.branch_id
       AND bbd.date = im.occurred_at::DATE
    WHERE im.type_of_move IN ('s', 'd')
      AND im.quantity > 0
      AND NOT p.is_sentinel_upc
      AND NOT bbd.is_pre_opening
    GROUP BY
        im.occurred_at::DATE,
        d.date_key,
        im.branch_id,
        im.upc,
        p.product_key,
        p.department_id,
        p.active_ingredient_key,
        p.price_jul2026,
        p.cost_jul2026,
        p.has_valid_cost
)
SELECT
    sale_date,
    date_key,
    branch_id,
    upc,
    product_key,
    department_id,
    active_ingredient_key,
    dispensing_events,
    ROUND(units_sold, 2)                                            AS units_sold,
    ROUND(units_returned, 2)                                        AS units_returned,
    ROUND(units_sold - units_returned, 2)                           AS net_units,
    ROUND(units_sold * price_jul2026, 2)                            AS gross_sales_jul2026_mxn,
    ROUND(units_returned * price_jul2026, 2)                        AS returns_jul2026_mxn,
    ROUND((units_sold - units_returned) * price_jul2026, 2)         AS net_sales_jul2026_mxn,
    ROUND((units_sold - units_returned) * cost_jul2026, 2)          AS net_cost_jul2026_mxn,
    ROUND(
        (units_sold - units_returned) * (price_jul2026 - cost_jul2026),
        2
    )                                                               AS estimated_gross_profit_jul2026_mxn,
    has_valid_cost
FROM aggregated_moves;

COMMENT ON VIEW analytics.fact_product_sales IS
    'Ventas, devoluciones, costo y utilidad estimada a precios constantes de julio 2026 por producto, sucursal y fecha.';

COMMIT;
