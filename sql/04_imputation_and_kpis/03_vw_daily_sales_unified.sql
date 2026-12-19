/* =============================================================================
 EURUS 2.0 | Etapa 4.2b: Vista consolidada de ventas diarias
             (analytics.vw_daily_sales_unified)
 =============================================================================
 Propósito:
   Interfaz única de consulta para informes, análisis econométrico y Power BI
   que consolida las ventas diarias por sucursal con trazabilidad explícita de
   procedencia (`data_source`) y expone **en paralelo** la serie nominal
   calibrada (`unified_nominal_sale_mxn`) y la serie real a precios constantes
   de julio 2026 (`unified_real_jul2026_sale_mxn`).

 Reglas de negocio y jerarquía (`data_source`):
   1. `ORIGINAL`      : corte diario oficial de Excel (`fact_daily_sales`).
   2. `CLOSED`        : día cerrado confirmado (preserva `NULL`, nunca `0`).
   3. `RECONSTRUCTED` : venta neta reconstruida desde POS a precios julio 2026
                        (`2025` y `2026` en C y Y; `2026` en S).
                        - En **2025 (C y Y)** convive en paralelo con la
                          calibración nominal por deflactor departamental
                          Tikhonov (`M3_DEPT_TIKHONOV_2025`) en
                          `estimated_sale_mxn` / `unified_nominal_sale_mxn`.
                        - En **2026** se utiliza directamente `RECONSTRUCTED`
                          tanto en la serie nominal como en la real.
   4. `ESTIMATED`     : brecha real de sucursal Y (`2022-06-25` a `2022-10-31`)
                        estimada por Control Sintético log-lineal (`S + C`).
   5. `MISSING`       : días aislados pre-POS sin observación ni estimación
                        (montos en `NULL`, nunca `0`).
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_real_vs_nominal_sales_monthly;
DROP VIEW IF EXISTS analytics.vw_stage4_quality_controls;
DROP VIEW IF EXISTS analytics.vw_daily_sales_unified;

CREATE VIEW analytics.vw_daily_sales_unified AS
WITH resolved AS (
    SELECT
        cov.date                                                    AS sale_date,
        cov.date_key,
        cov.branch_id,
        cov.branch_name,
        cov.year_number,
        cov.month_number,
        cov.year_month,
        cov.week_start,
        cov.is_branch_operational,
        cov.operational_status,
        cov.usable_sales_source,
        cov.sales_coverage_status,
        ds.sale_mxn                                                 AS original_sale_mxn,
        ds.gross_profit_mxn                                         AS original_gross_profit_mxn,
        r.net_units                                                 AS reconstructed_net_units,
        r.net_sales_jul2026_mxn                                     AS reconstructed_net_sales_jul2026_mxn,
        r.net_cost_jul2026_mxn                                      AS reconstructed_net_cost_jul2026_mxn,
        r.estimated_gross_profit_jul2026_mxn                        AS reconstructed_gross_profit_jul2026_mxn,
        e.estimated_sale_mxn,
        e.estimated_gross_profit_mxn,
        e.ci_lower_sale_mxn,
        e.ci_upper_sale_mxn,
        e.valuation_basis                                           AS estimated_valuation_basis,
        e.estimation_method,
        defl.deflator_smoothed                                      AS monthly_deflator_all,
        defl.price_index_jul2026_100,
        CASE
            WHEN ds.sale_mxn IS NOT NULL
                THEN 'ORIGINAL'
            WHEN cov.operational_status = 'CLOSED_CONFIRMED'
                THEN 'CLOSED'
            WHEN r.net_sales_jul2026_mxn IS NOT NULL AND r.net_sales_jul2026_mxn > 0
                THEN 'RECONSTRUCTED'
            WHEN e.estimated_sale_mxn IS NOT NULL
                THEN 'ESTIMATED'
            ELSE 'MISSING'
        END                                                         AS data_source
    FROM analytics.vw_data_coverage cov
    LEFT JOIN analytics.fact_daily_sales ds
        ON ds.branch_id = cov.branch_id
       AND ds.sale_date = cov.date
    LEFT JOIN analytics.fact_daily_sales_reconstructed r
        ON r.branch_id = cov.branch_id
       AND r.sale_date = cov.date
    LEFT JOIN analytics.fact_daily_sales_estimated e
        ON e.branch_id = cov.branch_id
       AND e.sale_date = cov.date
    LEFT JOIN analytics.dim_price_deflator defl
        ON defl.year_month = cov.year_month
       AND defl.department_block = 'ALL'
    WHERE cov.operational_status <> 'PRE_OPENING'
      AND cov.is_within_pos_window
),
enriched AS (
    SELECT
        *,
        (data_source = 'RECONSTRUCTED' AND estimated_sale_mxn IS NOT NULL) AS has_nominal_calibration,
        -- Serie principal consolidada (respeta data_source)
        CASE data_source
            WHEN 'ORIGINAL'      THEN original_sale_mxn
            WHEN 'RECONSTRUCTED' THEN reconstructed_net_sales_jul2026_mxn
            WHEN 'ESTIMATED'     THEN estimated_sale_mxn
            ELSE NULL
        END                                                         AS unified_sale_mxn,
        CASE data_source
            WHEN 'ORIGINAL'      THEN original_gross_profit_mxn
            WHEN 'RECONSTRUCTED' THEN reconstructed_gross_profit_jul2026_mxn
            WHEN 'ESTIMATED'     THEN estimated_gross_profit_mxn
            ELSE NULL
        END                                                         AS unified_gross_profit_mxn,
        -- Serie paralela 1: Nominal homogénea (2025 C&Y calibrado M3 Tikhonov; 2026 POS directo)
        CASE
            WHEN data_source = 'ORIGINAL'
                THEN original_sale_mxn
            WHEN data_source = 'RECONSTRUCTED' AND estimated_sale_mxn IS NOT NULL
                THEN estimated_sale_mxn
            WHEN data_source = 'RECONSTRUCTED'
                THEN reconstructed_net_sales_jul2026_mxn
            WHEN data_source = 'ESTIMATED'
                THEN estimated_sale_mxn
            ELSE NULL
        END                                                         AS unified_nominal_sale_mxn,
        CASE
            WHEN data_source = 'ORIGINAL'
                THEN original_gross_profit_mxn
            WHEN data_source = 'RECONSTRUCTED' AND estimated_gross_profit_mxn IS NOT NULL
                THEN estimated_gross_profit_mxn
            WHEN data_source = 'RECONSTRUCTED'
                THEN reconstructed_gross_profit_jul2026_mxn
            WHEN data_source = 'ESTIMATED'
                THEN estimated_gross_profit_mxn
            ELSE NULL
        END                                                         AS unified_nominal_gross_profit_mxn,
        -- Serie paralela 2: Real a precios constantes julio 2026 (volumen puro)
        CASE
            WHEN data_source IN ('CLOSED', 'MISSING')
                THEN NULL
            WHEN reconstructed_net_sales_jul2026_mxn IS NOT NULL AND reconstructed_net_sales_jul2026_mxn > 0
                THEN reconstructed_net_sales_jul2026_mxn
            WHEN data_source = 'ORIGINAL' AND monthly_deflator_all > 0
                THEN ROUND(original_sale_mxn / monthly_deflator_all, 2)
            WHEN data_source = 'ESTIMATED' AND monthly_deflator_all > 0
                THEN ROUND(estimated_sale_mxn / monthly_deflator_all, 2)
            ELSE NULL
        END                                                         AS unified_real_jul2026_sale_mxn
    FROM resolved
)
SELECT
    sale_date,
    date_key,
    branch_id,
    branch_name,
    year_number,
    month_number,
    year_month,
    week_start,
    data_source,
    has_nominal_calibration,
    CASE data_source
        WHEN 'ORIGINAL'      THEN 'NOMINAL_CURRENT_MXN'
        WHEN 'RECONSTRUCTED' THEN 'CONSTANT_JUL2026_MXN'
        WHEN 'ESTIMATED'     THEN estimated_valuation_basis
        ELSE NULL
    END                                                             AS valuation_basis,
    unified_sale_mxn,
    unified_gross_profit_mxn,
    ROUND(
        100.0 * unified_gross_profit_mxn / NULLIF(unified_sale_mxn, 0),
        2
    )                                                               AS unified_gross_margin_pct,
    unified_nominal_sale_mxn,
    unified_nominal_gross_profit_mxn,
    unified_real_jul2026_sale_mxn,
    monthly_deflator_all,
    price_index_jul2026_100,
    original_sale_mxn,
    original_gross_profit_mxn,
    reconstructed_net_units,
    reconstructed_net_sales_jul2026_mxn,
    reconstructed_net_cost_jul2026_mxn,
    reconstructed_gross_profit_jul2026_mxn,
    estimated_sale_mxn,
    estimated_gross_profit_mxn,
    ci_lower_sale_mxn,
    ci_upper_sale_mxn,
    estimation_method,
    is_branch_operational,
    operational_status,
    usable_sales_source,
    sales_coverage_status
FROM enriched;

COMMENT ON VIEW analytics.vw_daily_sales_unified IS
    'Vista consolidada de ventas diarias con procedencia explícita (ORIGINAL, RECONSTRUCTED, ESTIMATED, CLOSED, MISSING) y series paralelas nominal calibrada y real a precios julio 2026.';

COMMIT;
