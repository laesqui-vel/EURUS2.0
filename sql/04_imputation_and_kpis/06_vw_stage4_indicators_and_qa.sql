/* =============================================================================
 EURUS 2.0 | Etapa 4.4: Indicadores, índices de precios y controles de calidad
 =============================================================================
 Crea tres vistas analíticas de cierre de la Etapa 4:
   1. `analytics.vw_monthly_price_index`:
      Índice de precios farmacéutico mensual (base julio 2026 = 100), inflación
      interanual (YoY) y mensual (MoM) por bloque departamental.
   2. `analytics.vw_real_vs_nominal_sales_monthly`:
      Serie mensual por sucursal con ventas nominales vs. ventas reales (precios
      constantes julio 2026), descomposición de crecimiento YoY (nominal vs.
      volumen real vs. efecto precio), margen bruto y composición por fuente.
   3. `analytics.vw_stage4_quality_controls`:
      Tablero automatizado de controles de calidad (`PASS` / `FAIL`) sobre
      integridad, cobertura de brecha de Y, calibración 2025, regla 2026 y
      bandas de confianza.
 =============================================================================
*/

BEGIN;

DROP VIEW IF EXISTS analytics.vw_monthly_price_index;
DROP VIEW IF EXISTS analytics.vw_real_vs_nominal_sales_monthly;
DROP VIEW IF EXISTS analytics.vw_stage4_quality_controls;

-- -----------------------------------------------------------------------------
-- 1. Índice mensual de precios e inflación farmacéutica por bloque
-- -----------------------------------------------------------------------------
CREATE VIEW analytics.vw_monthly_price_index AS
SELECT
    p.year_month,
    p.month_start,
    d.year_number,
    d.month_number,
    d.month_name,
    p.year_quarter,
    p.department_block,
    p.deflator_tikhonov,
    p.deflator_smoothed,
    p.price_index_jul2026_100,
    ROUND(
        100.0 * (
            p.price_index_jul2026_100
            / NULLIF(LAG(p.price_index_jul2026_100, 1) OVER (
                PARTITION BY p.department_block ORDER BY p.month_start
            ), 0) - 1.0
        ),
        2
    )                                                               AS mom_inflation_pct,
    p.yoy_inflation_pct,
    p.is_extrapolated,
    p.estimation_method
FROM analytics.dim_price_deflator p
JOIN (
    SELECT DISTINCT year_month, year_number, month_number, month_name
    FROM analytics.dim_date
) d
    ON d.year_month = p.year_month;

COMMENT ON VIEW analytics.vw_monthly_price_index IS
    'Índice mensual de precios farmacéutico (base Jul-2026 = 100) con inflación MoM y YoY por bloque departamental.';

-- -----------------------------------------------------------------------------
-- 2. Descomposición mensual Nominal vs. Real (Efecto Precio vs. Volumen)
-- -----------------------------------------------------------------------------
CREATE VIEW analytics.vw_real_vs_nominal_sales_monthly AS
WITH monthly AS (
    SELECT
        u.branch_id,
        u.branch_name,
        d.month_start,
        d.year_month,
        d.year_month_key,
        d.year_number,
        d.month_number,
        d.month_name,
        d.days_in_month,
        COUNT(*)                                                    AS horizon_days,
        COUNT(*) FILTER (WHERE u.data_source IN ('ORIGINAL', 'RECONSTRUCTED', 'ESTIMATED')) AS sales_days,
        COUNT(*) FILTER (WHERE u.data_source = 'ORIGINAL')          AS original_days,
        COUNT(*) FILTER (WHERE u.data_source = 'RECONSTRUCTED')     AS reconstructed_days,
        COUNT(*) FILTER (WHERE u.data_source = 'ESTIMATED')         AS estimated_days,
        COUNT(*) FILTER (WHERE u.has_nominal_calibration)           AS calibrated_2025_days,
        COUNT(*) FILTER (WHERE u.data_source = 'CLOSED')            AS closed_days,
        COUNT(*) FILTER (WHERE u.data_source = 'MISSING')           AS missing_days,
        ROUND(SUM(u.unified_nominal_sale_mxn), 2)                   AS nominal_sales_mxn,
        ROUND(SUM(u.unified_nominal_gross_profit_mxn), 2)           AS nominal_gross_profit_mxn,
        ROUND(SUM(u.unified_real_jul2026_sale_mxn), 2)              AS real_sales_jul2026_mxn,
        ROUND(SUM(u.unified_sale_mxn), 2)                           AS primary_unified_sales_mxn,
        ROUND(AVG(u.price_index_jul2026_100), 2)                    AS avg_price_index_jul2026_100
    FROM analytics.vw_daily_sales_unified u
    JOIN analytics.dim_date d
        ON d.date = u.sale_date
    GROUP BY
        u.branch_id, u.branch_name, d.month_start, d.year_month,
        d.year_month_key, d.year_number, d.month_number, d.month_name, d.days_in_month
),
with_lags AS (
    SELECT
        m.*,
        LAG(m.nominal_sales_mxn, 12) OVER (PARTITION BY m.branch_id ORDER BY m.month_start) AS prev_yr_nominal_mxn,
        LAG(m.real_sales_jul2026_mxn, 12) OVER (PARTITION BY m.branch_id ORDER BY m.month_start) AS prev_yr_real_mxn
    FROM monthly m
)
SELECT
    branch_id,
    branch_name,
    month_start,
    year_month,
    year_month_key,
    year_number,
    month_number,
    month_name,
    days_in_month,
    sales_days,
    original_days,
    reconstructed_days,
    estimated_days,
    calibrated_2025_days,
    closed_days,
    missing_days,
    nominal_sales_mxn,
    nominal_gross_profit_mxn,
    ROUND(100.0 * nominal_gross_profit_mxn / NULLIF(nominal_sales_mxn, 0), 2) AS nominal_gross_margin_pct,
    real_sales_jul2026_mxn,
    primary_unified_sales_mxn,
    ROUND(nominal_sales_mxn / NULLIF(sales_days, 0), 2)             AS avg_daily_nominal_sales_mxn,
    ROUND(real_sales_jul2026_mxn / NULLIF(sales_days, 0), 2)        AS avg_daily_real_sales_jul2026_mxn,
    avg_price_index_jul2026_100,
    ROUND(
        100.0 * (nominal_sales_mxn / NULLIF(prev_yr_nominal_mxn, 0) - 1.0),
        2
    )                                                               AS yoy_nominal_growth_pct,
    ROUND(
        100.0 * (real_sales_jul2026_mxn / NULLIF(prev_yr_real_mxn, 0) - 1.0),
        2
    )                                                               AS yoy_real_volume_growth_pct,
    ROUND(
        100.0 * (nominal_sales_mxn / NULLIF(prev_yr_nominal_mxn, 0) - 1.0)
        - 100.0 * (real_sales_jul2026_mxn / NULLIF(prev_yr_real_mxn, 0) - 1.0),
        2
    )                                                               AS yoy_implied_price_effect_pp,
    ROUND(100.0 * original_days / NULLIF(sales_days, 0), 1)         AS pct_original_days,
    ROUND(100.0 * reconstructed_days / NULLIF(sales_days, 0), 1)    AS pct_reconstructed_days,
    ROUND(100.0 * estimated_days / NULLIF(sales_days, 0), 1)        AS pct_estimated_days
FROM with_lags;

COMMENT ON VIEW analytics.vw_real_vs_nominal_sales_monthly IS
    'Indicadores mensuales por sucursal: ventas nominales vs. reales (precios Jul-2026), descomposición de crecimiento YoY (volumen vs. precio) y trazabilidad por fuente.';

-- -----------------------------------------------------------------------------
-- 3. Tablero automatizado de controles de calidad de Etapa 4
-- -----------------------------------------------------------------------------
CREATE VIEW analytics.vw_stage4_quality_controls AS
WITH checks AS (
    SELECT
        'QC_01_UNIFIED_NO_DUPLICATES' AS check_id,
        'Unicidad (branch_id, sale_date) en vw_daily_sales_unified' AS check_description,
        (COUNT(*) - COUNT(DISTINCT (branch_id, sale_date)))::BIGINT AS issue_count
    FROM analytics.vw_daily_sales_unified

    UNION ALL
    SELECT
        'QC_02_NO_ZERO_IN_CLOSED_OR_MISSING',
        'Preservación de NULL (sin ceros artificiales) en días CLOSED o MISSING',
        COUNT(*)::BIGINT
    FROM analytics.vw_daily_sales_unified
    WHERE data_source IN ('CLOSED', 'MISSING')
      AND (
          unified_sale_mxn IS NOT NULL
          OR unified_nominal_sale_mxn IS NOT NULL
          OR unified_real_jul2026_sale_mxn IS NOT NULL
      )

    UNION ALL
    SELECT
        'QC_03_Y_GAP_2022_100PCT_RESOLVED',
        'Cobertura completa de los 129 días de brecha real de Y (2022-06-25..10-31)',
        (129 - COUNT(*))::BIGINT
    FROM analytics.vw_daily_sales_unified
    WHERE branch_id = 'Y'
      AND sale_date BETWEEN DATE '2022-06-25' AND DATE '2022-10-31'
      AND data_source = 'ESTIMATED'
      AND unified_nominal_sale_mxn > 0

    UNION ALL
    SELECT
        'QC_04_2025_CY_PARALLEL_CALIBRATION',
        'Días RECONSTRUCTED en 2025 (C y Y) sin calibración nominal paralela M3',
        COUNT(*)::BIGINT
    FROM analytics.vw_daily_sales_unified
    WHERE year_number = 2025
      AND branch_id IN ('C', 'Y')
      AND data_source = 'RECONSTRUCTED'
      AND NOT has_nominal_calibration

    UNION ALL
    SELECT
        'QC_05_2026_DIRECT_RECONSTRUCTED_RULE',
        'Cumplimiento regla 2026: cero filas en fact_daily_sales_estimated para 2026',
        COUNT(*)::BIGINT
    FROM analytics.fact_daily_sales_estimated
    WHERE sale_date >= DATE '2026-01-01'

    UNION ALL
    SELECT
        'QC_06_CONFIDENCE_INTERVAL_ORDER',
        'Integridad de intervalos de confianza (ci_lower <= estimated <= ci_upper)',
        COUNT(*)::BIGINT
    FROM analytics.fact_daily_sales_estimated
    WHERE ci_lower_sale_mxn IS NULL
       OR ci_upper_sale_mxn IS NULL
       OR ci_lower_sale_mxn > estimated_sale_mxn
       OR estimated_sale_mxn > ci_upper_sale_mxn

    UNION ALL
    SELECT
        'QC_07_DEFLATOR_BASE_JUL2026',
        'Normalización exacta del índice de precios en 2026-07 (base = 100.00)',
        COUNT(*)::BIGINT
    FROM analytics.dim_price_deflator
    WHERE year_month = '2026-07'
      AND price_index_jul2026_100 <> 100.00
)
SELECT
    check_id,
    check_description,
    issue_count,
    CASE WHEN issue_count = 0 THEN 'PASS' ELSE 'FAIL' END AS status
FROM checks;

COMMENT ON VIEW analytics.vw_stage4_quality_controls IS
    'Controles de calidad automatizados de la Etapa 4 (unicidad, NULLs, brecha de Y, calibración 2025, regla 2026, bandas de confianza e índice base 100).';

COMMIT;
