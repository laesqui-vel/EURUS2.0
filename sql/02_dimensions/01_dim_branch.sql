/* =============================================================================
 EURUS 2.0 | Etapa 2.1: Dimensión de sucursales (analytics.dim_branch)
 =============================================================================
 Propósito:
   Consolidar el catálogo de sucursales con sus atributos operativos, fechas
   reales de cobertura por fuente (cortes diarios, POS y compras semanales) y
   tamaño de catálogo activo, listo para el modelo estrella en Power BI.

 Notas de diseño:
   - `opened_on` refleja el inicio operativo real en el sistema (incluyendo la
     carga inicial de inventario en sucursal C del 2021-01-02 al 2021-01-04).
   - `commercial_launch_date` registra el primer corte oficial de ventas.
   - `active_catalog_skus` excluye códigos centinela (`00`, `000`).
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.dim_branch;

CREATE VIEW analytics.dim_branch AS
WITH ds_bounds AS (
    SELECT
        branch_id,
        MIN(sale_date) AS first_daily_sales_date,
        MAX(sale_date) AS last_daily_sales_date
    FROM public.daily_sales
    GROUP BY branch_id
),
pos_bounds AS (
    SELECT
        branch_id,
        MIN(occurred_at)::DATE AS first_pos_date,
        MAX(occurred_at)::DATE AS last_pos_date
    FROM public.inventory_movements
    GROUP BY branch_id
),
wp_bounds AS (
    SELECT
        branch_id,
        MIN(week_start) AS first_purchase_week,
        MAX(week_start) AS last_purchase_week
    FROM public.weekly_purchases
    GROUP BY branch_id
),
sku_counts AS (
    SELECT
        branch_id,
        COUNT(*) FILTER (WHERE upc NOT IN ('00', '000')) AS active_catalog_skus
    FROM public.products
    GROUP BY branch_id
)
SELECT
    b.branch_id,
    b.name                                           AS branch_name,
    b.opened_on,
    ds.first_daily_sales_date                        AS commercial_launch_date,
    b.status,
    (b.status NOT ILIKE '%cierre%')                  AS is_active,
    ds.first_daily_sales_date,
    ds.last_daily_sales_date,
    pos.first_pos_date,
    pos.last_pos_date,
    wp.first_purchase_week,
    wp.last_purchase_week,
    COALESCE(sc.active_catalog_skus, 0)::INTEGER     AS active_catalog_skus
FROM public.branches b
LEFT JOIN ds_bounds  ds  ON ds.branch_id  = b.branch_id
LEFT JOIN pos_bounds pos ON pos.branch_id = b.branch_id
LEFT JOIN wp_bounds  wp  ON wp.branch_id  = b.branch_id
LEFT JOIN sku_counts sc  ON sc.branch_id  = b.branch_id;

COMMENT ON VIEW analytics.dim_branch IS
    'Dimensión maestra de sucursales con fechas de lanzamiento comercial, ventanas de cobertura por fuente y tamaño de catálogo activo.';

COMMIT;
