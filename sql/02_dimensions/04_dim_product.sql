/* =============================================================================
 EURUS 2.0 | Etapa 2.4: Dimensión de productos (analytics.dim_product)
 =============================================================================
 Propósito:
   Dimensión maestra de productos a nivel UPC por sucursal `(branch_id, upc)`,
   integrada con `dim_department` y `dim_active_ingredient`, con llaves de una
   sola columna para Power BI, métricas unitarias de rentabilidad y banderas
   explícitas de calidad de catálogo.

 Notas de diseño:
   - Llave única de negocio para Power BI: `product_key = branch_id || '|' || upc`.
   - Corrección crítica de integridad farmacológica: la unión con
     `public.active_ingredients` se restringe a `p.department_id = 1` (GENÉRICO),
     eliminando 16 falsas asignaciones causadas por códigos internos cortos
     (`12`, `18`, `25`, `28`, `35`, `41`, `47`, `49`, `56`, `70`) reutilizados en
     otros departamentos entre sucursales.
   - `gross_margin_pct_jul2026` y `markup_pct_jul2026` devuelven `NULL` cuando
     `cost_jul2026 <= 0` o `price_jul2026 <= 0` para evitar márgenes artificiales
     del 100% en los 40 SKUs sin costo capturado.
   - `is_sentinel_upc` identifica los 5 registros administrativos (`00`, `000`).
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.dim_product;

CREATE VIEW analytics.dim_product AS
SELECT
    (p.branch_id || '|' || p.upc)                                   AS product_key,
    p.branch_id,
    p.upc,
    p.description                                                   AS product_name,
    p.department_id,
    d.description                                                   AS department_name,
    (p.department_id IN (1, 2))                                     AS is_medication,
    CASE
        WHEN ai.upc IS NOT NULL
            THEN (ai.generic_group || '|' || ai.description)
        ELSE NULL
    END                                                             AS active_ingredient_key,
    ai.generic_group,
    ai.description                                                  AS active_ingredient,
    p.price_jul2026,
    p.cost_jul2026,
    CASE
        WHEN p.price_jul2026 > 0 AND p.cost_jul2026 > 0
            THEN ROUND(p.price_jul2026 - p.cost_jul2026, 2)
        ELSE NULL
    END                                                             AS unit_gross_profit_jul2026,
    CASE
        WHEN p.price_jul2026 > 0 AND p.cost_jul2026 > 0
            THEN ROUND(100.0 * (p.price_jul2026 - p.cost_jul2026) / p.price_jul2026, 2)
        ELSE NULL
    END                                                             AS gross_margin_pct_jul2026,
    CASE
        WHEN p.price_jul2026 > 0 AND p.cost_jul2026 > 0
            THEN ROUND(100.0 * (p.price_jul2026 - p.cost_jul2026) / p.cost_jul2026, 2)
        ELSE NULL
    END                                                             AS markup_pct_jul2026,
    (p.upc IN ('00', '000'))                                        AS is_sentinel_upc,
    NOT (p.upc ~ '^[0-9]{8,14}$')                                   AS is_internal_code,
    (p.price_jul2026 > 0)                                           AS has_valid_price,
    (p.cost_jul2026 > 0)                                            AS has_valid_cost,
    (p.price_jul2026 > 0 AND p.cost_jul2026 > 0 AND p.price_jul2026 < p.cost_jul2026) AS has_negative_margin,
    (ai.upc IS NOT NULL)                                            AS has_active_ingredient,
    (p.upc NOT IN ('00', '000') AND p.price_jul2026 > 0)            AS is_analyzable_sku
FROM public.products p
JOIN public.departments d
    ON d.department_id = p.department_id
LEFT JOIN public.active_ingredients ai
    ON ai.upc = p.upc
   AND p.department_id = 1;

COMMENT ON VIEW analytics.dim_product IS
    'Dimensión maestra de productos por sucursal (branch_id, upc) con product_key para Power BI, clasificación farmacológica auditada, rentabilidad unitaria y banderas de calidad.';

COMMIT;
