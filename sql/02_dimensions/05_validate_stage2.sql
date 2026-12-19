/* =============================================================================
 EURUS 2.0 | Etapa 2.5: Auditoría y controles de calidad de dimensiones
 =============================================================================
 Valida:
   1. Unicidad exacta de `dim_product` por `(branch_id, upc)` y `product_key`.
   2. Unicidad exacta de `dim_active_ingredient` por `active_ingredient_key`.
   3. Integridad referencial (0 huérfanos) con `dim_branch`, `dim_department` y
      `dim_active_ingredient`.
   4. Cobertura 100% farmacológica en Depto 1 (GENÉRICO) y 0 contaminación
      cruzada en otros departamentos.
   5. Resumen ejecutivo de calidad de precios, costos, márgenes y farmacología.
 =============================================================================
*/

\echo '=== 1. RESUMEN DE DIM_BRANCH ==='
SELECT * FROM analytics.dim_branch ORDER BY branch_id;

\echo '=== 2. RESUMEN DE DIM_DEPARTMENT ==='
SELECT * FROM analytics.dim_department ORDER BY department_id;

\echo '=== 3. AUDITORÍA DE UNICIDAD Y LLAVES (TODOS LOS ERRORES DEBEN SER 0) ==='
SELECT 'dim_product: filas vs (branch_id, upc) únicos' AS check_name,
       COUNT(*) - COUNT(DISTINCT (branch_id, upc)) AS issue_count
FROM analytics.dim_product
UNION ALL
SELECT 'dim_product: duplicados en product_key',
       COUNT(*) - COUNT(DISTINCT product_key)
FROM analytics.dim_product
UNION ALL
SELECT 'dim_active_ingredient: duplicados en active_ingredient_key',
       COUNT(*) - COUNT(DISTINCT active_ingredient_key)
FROM analytics.dim_active_ingredient
UNION ALL
SELECT 'dim_product -> dim_branch (huérfanos)',
       COUNT(*)
FROM analytics.dim_product p
LEFT JOIN analytics.dim_branch b ON b.branch_id = p.branch_id
WHERE b.branch_id IS NULL
UNION ALL
SELECT 'dim_product -> dim_department (huérfanos)',
       COUNT(*)
FROM analytics.dim_product p
LEFT JOIN analytics.dim_department d ON d.department_id = p.department_id
WHERE d.department_id IS NULL
UNION ALL
SELECT 'dim_product -> dim_active_ingredient (huérfanos)',
       COUNT(*)
FROM analytics.dim_product p
LEFT JOIN analytics.dim_active_ingredient ai
  ON ai.active_ingredient_key = p.active_ingredient_key
WHERE p.active_ingredient_key IS NOT NULL
  AND ai.active_ingredient_key IS NULL
UNION ALL
SELECT 'dim_product: GENÉRICO (depto 1) sin principio activo',
       COUNT(*)
FROM analytics.dim_product
WHERE department_id = 1 AND active_ingredient_key IS NULL
UNION ALL
SELECT 'dim_product: otros deptos con principio activo (contaminación)',
       COUNT(*)
FROM analytics.dim_product
WHERE department_id <> 1 AND active_ingredient_key IS NOT NULL;

\echo '=== 4. CALIDAD DE CATÁLOGO EN DIM_PRODUCT POR DEPARTAMENTO ==='
SELECT
    department_id,
    department_name,
    COUNT(*)                                           AS total_skus,
    COUNT(*) FILTER (WHERE is_sentinel_upc)            AS sentinel_skus,
    COUNT(*) FILTER (WHERE is_internal_code)           AS internal_code_skus,
    COUNT(*) FILTER (WHERE NOT has_valid_cost AND NOT is_sentinel_upc) AS missing_cost_skus,
    COUNT(*) FILTER (WHERE has_negative_margin)        AS negative_margin_skus,
    COUNT(*) FILTER (WHERE has_active_ingredient)      AS with_active_ingredient,
    ROUND(AVG(gross_margin_pct_jul2026), 2)            AS avg_margin_pct,
    ROUND(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY gross_margin_pct_jul2026)::NUMERIC, 2) AS median_margin_pct
FROM analytics.dim_product
GROUP BY department_id, department_name
ORDER BY department_id;

\echo '=== 5. RESUMEN DE DIM_ACTIVE_INGREDIENT ==='
SELECT
    COUNT(*)                                                 AS total_rows,
    COUNT(DISTINCT generic_group)                            AS therapeutic_groups,
    COUNT(DISTINCT active_ingredient)                        AS distinct_substances,
    COUNT(*) FILTER (WHERE is_combination_drug)              AS combination_formulas,
    COUNT(*) FILTER (WHERE is_multi_group_ingredient)        AS multi_group_entries,
    SUM(unique_upc_count)                                    AS total_mapped_upcs,
    SUM(catalog_sku_count)                                   AS total_mapped_skus
FROM analytics.dim_active_ingredient;
