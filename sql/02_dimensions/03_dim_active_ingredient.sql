/* =============================================================================
 EURUS 2.0 | Etapa 2.3: Dimensión de principios activos (analytics.dim_active_ingredient)
 =============================================================================
 Propósito:
   Dimensión farmacológica dedicada para análisis terapéutico, epidemiológico y
   farmacoeconómico sobre el catálogo de medicamentos genéricos (Depto 1).

 Notas de diseño:
   - Granularidad: una fila única por par (`generic_group`, `active_ingredient`).
     Este grano preserva con exactitud clínica los 17 principios activos con
     doble indicación terapéutica según vía/dosis (p. ej., Ácido Acetilsalicílico
     en Analgesia vs. Cardiología; Ciprofloxacino en Infecciosas vs. Oftalmología).
   - `active_ingredient_key` (`generic_group || '|' || active_ingredient`) sirve
     como llave natural estable de una sola columna para relaciones 1:N con
     `analytics.dim_product` en Power BI, evitando colisiones por códigos cortos.
   - `is_combination_drug` y `active_component_count` distinguen monofármacos de
     formulaciones combinadas (`/`).
   - Los promedios de precio, costo y margen se calculan exclusivamente sobre
     SKUs de Depto 1 con precio y costo positivos (`> 0`).
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.dim_active_ingredient;

CREATE VIEW analytics.dim_active_ingredient AS
WITH ingredient_groups AS (
    SELECT
        description AS active_ingredient,
        COUNT(DISTINCT generic_group)::SMALLINT AS therapeutic_group_count
    FROM public.active_ingredients
    GROUP BY description
),
base_agg AS (
    SELECT
        ai.generic_group,
        ai.description                                              AS active_ingredient,
        COUNT(DISTINCT ai.upc)::INTEGER                             AS unique_upc_count,
        COUNT(DISTINCT (p.branch_id, p.upc))::INTEGER               AS catalog_sku_count,
        COUNT(DISTINCT p.branch_id)::SMALLINT                       AS branches_carrying_count,
        ROUND(
            AVG(p.price_jul2026) FILTER (WHERE p.price_jul2026 > 0),
            2
        )                                                           AS avg_price_jul2026,
        ROUND(
            AVG(p.cost_jul2026) FILTER (WHERE p.cost_jul2026 > 0),
            2
        )                                                           AS avg_cost_jul2026,
        ROUND(
            AVG(
                100.0 * (p.price_jul2026 - p.cost_jul2026) / NULLIF(p.price_jul2026, 0)
            ) FILTER (WHERE p.price_jul2026 > 0 AND p.cost_jul2026 > 0),
            2
        )                                                           AS avg_gross_margin_pct
    FROM public.active_ingredients ai
    LEFT JOIN public.products p
        ON p.upc = ai.upc
       AND p.department_id = 1
    GROUP BY ai.generic_group, ai.description
)
SELECT
    (b.generic_group || '|' || b.active_ingredient)                 AS active_ingredient_key,
    ROW_NUMBER() OVER (
        ORDER BY b.generic_group, b.active_ingredient
    )::INTEGER                                                      AS active_ingredient_id,
    b.generic_group,
    b.active_ingredient,
    (b.active_ingredient LIKE '%/%')                                AS is_combination_drug,
    ARRAY_LENGTH(STRING_TO_ARRAY(b.active_ingredient, '/'), 1)::SMALLINT AS active_component_count,
    (ig.therapeutic_group_count > 1)                                AS is_multi_group_ingredient,
    ig.therapeutic_group_count,
    b.unique_upc_count,
    b.catalog_sku_count,
    b.branches_carrying_count,
    b.avg_price_jul2026,
    b.avg_cost_jul2026,
    b.avg_gross_margin_pct
FROM base_agg b
JOIN ingredient_groups ig
    ON ig.active_ingredient = b.active_ingredient;

COMMENT ON VIEW analytics.dim_active_ingredient IS
    'Dimensión farmacológica a grano (generic_group, active_ingredient) para análisis terapéutico y relación 1:N con dim_product.';

COMMIT;
