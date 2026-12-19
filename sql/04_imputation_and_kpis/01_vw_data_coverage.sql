/* =============================================================================
 EURUS 2.0 | Etapa 4.1: Diagnóstico de cobertura de datos
             (analytics.vw_data_coverage)
 =============================================================================
 Propósito:
   Proveer una matriz auditable por sucursal y fecha que indique la existencia
   de cada fuente de datos (ventas oficiales, movimientos de inventario/POS y
   compras semanales), el estado operativo de la sucursal y la fuente de ventas
   utilizable para cada periodo.

 Notas de diseño:
   - Granularidad: una fila por `(branch_id, date)` de `analytics.bridge_branch_date`
     (6,319 filas, desde `opened_on` de cada sucursal hasta `2026-10-18`).
   - `is_branch_operational` distingue días de operación comercial real frente a
     pre-apertura (`C`: 2021-01-02..04), cierres documentados en cortes diarios
     (`OBSERVED_CLOSED`) y feriados sin actividad POS dentro de la ventana POS
     post-corte de cada sucursal.
   - `usable_sales_source` establece de forma determinista la fuente recomendada:
       * `ORIGINAL`          : corte diario oficial con monto válido.
       * `RECONSTRUCTED`     : reconstrucción POS (cuando no hay corte oficial).
       * `ESTIMATED_NEEDED`  : día sin corte ni POS dentro del horizonte de ventas
                               (incluye los 129 días de brecha real de Y en 2022).
       * `NONE_CLOSED`       : día cerrado confirmado.
       * `NONE_PRE_OPENING`  : preparación previa al lanzamiento comercial.
       * `NONE_POST_POS`     : horizonte posterior al cierre POS (solo compras).
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_daily_sales_unified;
DROP VIEW IF EXISTS analytics.vw_data_coverage;

CREATE VIEW analytics.vw_data_coverage AS
WITH base AS (
    SELECT
        bbd.branch_id,
        b.branch_name,
        bbd.date,
        d.date_key,
        d.year_number,
        d.month_number,
        d.year_month,
        bbd.week_start,
        bbd.branch_age_days,
        bbd.is_pre_opening,
        bbd.is_within_pos_window,
        bbd.is_within_branch_pos_window,
        bbd.has_daily_sales_record                                  AS has_original_sales_record,
        bbd.has_daily_sales_amount                                  AS has_original_sales,
        bbd.is_recorded_closed_day,
        bbd.has_inventory_movements,
        bbd.has_sales_movements                                     AS has_pos_sales_movements,
        bbd.has_weekly_purchases,
        bbd.sales_coverage_status,
        (
            bbd.sales_coverage_status = 'POS_ONLY_POST_CUTOFF'
            AND bbd.is_within_branch_pos_window
            AND NOT bbd.has_sales_movements
        )                                                           AS is_inferred_pos_closed_day
    FROM analytics.bridge_branch_date bbd
    JOIN analytics.dim_date d
        ON d.date = bbd.date
    JOIN analytics.dim_branch b
        ON b.branch_id = bbd.branch_id
)
SELECT
    branch_id,
    branch_name,
    date,
    date_key,
    year_number,
    month_number,
    year_month,
    week_start,
    branch_age_days,
    has_original_sales,
    has_original_sales_record,
    has_inventory_movements,
    has_pos_sales_movements,
    has_weekly_purchases,
    NOT (
        is_pre_opening
        OR is_recorded_closed_day
        OR is_inferred_pos_closed_day
    )                                                               AS is_branch_operational,
    CASE
        WHEN is_pre_opening
            THEN 'PRE_OPENING'
        WHEN is_recorded_closed_day OR is_inferred_pos_closed_day
            THEN 'CLOSED_CONFIRMED'
        WHEN NOT is_within_pos_window
            THEN 'POST_POS_HORIZON'
        WHEN has_original_sales OR has_pos_sales_movements
            THEN 'OPERATING'
        ELSE 'UNOBSERVED_GAP'
    END                                                             AS operational_status,
    CASE
        WHEN is_pre_opening
            THEN 'NONE_PRE_OPENING'
        WHEN NOT is_within_pos_window
            THEN 'NONE_POST_POS'
        WHEN has_original_sales
            THEN 'ORIGINAL'
        WHEN is_recorded_closed_day OR is_inferred_pos_closed_day
            THEN 'NONE_CLOSED'
        WHEN has_pos_sales_movements
            THEN 'RECONSTRUCTED'
        ELSE 'ESTIMATED_NEEDED'
    END                                                             AS usable_sales_source,
    is_within_pos_window,
    is_within_branch_pos_window,
    sales_coverage_status
FROM base;

COMMENT ON VIEW analytics.vw_data_coverage IS
    'Diagnóstico diario de cobertura de fuentes (ventas oficiales, inventario/POS y compras), estado operativo de sucursal y fuente de ventas utilizable por periodo.';

COMMIT;
