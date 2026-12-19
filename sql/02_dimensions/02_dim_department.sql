/* =============================================================================
 EURUS 2.0 | Etapa 2.2: Dimensión de departamentos (analytics.dim_department)
 =============================================================================
 Propósito:
   Dimensión de departamentos comerciales y farmacéuticos enriquecida con
   agrupación macro (Medicamentos vs. Cuidado y Consumo), banderas operativas
   y conteo de catálogo.

 Notas de diseño:
   - `is_medication` identifica los departamentos farmacéuticos (`1: GENÉRICO`
     y `2: PATENTE`).
   - `is_assigned` separa productos clasificados (`department_id > 0`) de
     registros sin departamento o códigos centinela (`department_id = 0`).
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.dim_department;

CREATE VIEW analytics.dim_department AS
WITH dept_stats AS (
    SELECT
        department_id,
        COUNT(*) FILTER (WHERE upc NOT IN ('00', '000'))            AS catalog_sku_count,
        COUNT(DISTINCT upc) FILTER (WHERE upc NOT IN ('00', '000')) AS unique_upc_count
    FROM public.products
    GROUP BY department_id
)
SELECT
    d.department_id,
    d.description                                    AS department_name,
    CASE
        WHEN d.department_id IN (1, 2) THEN 'MEDICAMENTOS'
        WHEN d.department_id IN (3, 4, 5) THEN 'CUIDADO Y CONSUMO'
        ELSE 'NO CLASIFICADO'
    END                                              AS department_group,
    (d.department_id IN (1, 2))                      AS is_medication,
    (d.department_id > 0)                            AS is_assigned,
    COALESCE(ds.catalog_sku_count, 0)::INTEGER       AS catalog_sku_count,
    COALESCE(ds.unique_upc_count, 0)::INTEGER        AS unique_upc_count
FROM public.departments d
LEFT JOIN dept_stats ds ON ds.department_id = d.department_id;

COMMENT ON VIEW analytics.dim_department IS
    'Dimensión de departamentos comerciales y farmacéuticos con agrupación macro y métricas de catálogo.';

COMMIT;
