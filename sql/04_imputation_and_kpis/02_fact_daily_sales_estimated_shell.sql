/* =============================================================================
 EURUS 2.0 | Etapa 4.2a: Estructura destino de ventas estimadas
             (analytics.fact_daily_sales_estimated)
 =============================================================================
 Propósito:
   Definir el contrato estructural de la tabla física donde se almacenarán las
   estimaciones estadísticas/econométricas de ventas diarias para periodos sin
   observación directa (p. ej., brecha real de Y en 2022 y/o calibraciones
   nominales).

 Notas de diseño:
   - Se crea vacía (0 filas) de forma idempotente (`CREATE TABLE IF NOT EXISTS`)
     para que `analytics.vw_daily_sales_unified` integre desde ya la procedencia
     `ESTIMATED` sin requerir cambios de esquema al cargar el modelo definitivo.
   - Incluye bandas de incertidumbre (`ci_lower_sale_mxn`, `ci_upper_sale_mxn`),
     metadatos de trazabilidad (`estimation_method`, `valuation_basis`,
     `model_version`) y restricciones de integridad referencial.
 =============================================================================
*/

BEGIN;

CREATE TABLE IF NOT EXISTS analytics.fact_daily_sales_estimated (
    sale_date                  DATE           NOT NULL,
    branch_id                  CHAR(1)        NOT NULL,
    estimated_sale_mxn         NUMERIC(12, 2) NOT NULL CHECK (estimated_sale_mxn > 0),
    estimated_gross_profit_mxn NUMERIC(12, 2) CHECK (
        estimated_gross_profit_mxn IS NULL
        OR (estimated_gross_profit_mxn >= 0 AND estimated_gross_profit_mxn <= estimated_sale_mxn)
    ),
    ci_lower_sale_mxn          NUMERIC(12, 2) CHECK (ci_lower_sale_mxn IS NULL OR ci_lower_sale_mxn >= 0),
    ci_upper_sale_mxn          NUMERIC(12, 2) CHECK (ci_upper_sale_mxn IS NULL OR ci_upper_sale_mxn >= estimated_sale_mxn),
    valuation_basis            VARCHAR(30)    NOT NULL DEFAULT 'ESTIMATED_NOMINAL_MXN',
    estimation_method          VARCHAR(80)    NOT NULL,
    model_version              VARCHAR(30)    NOT NULL DEFAULT 'v1',
    created_at                 TIMESTAMP      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (sale_date, branch_id),
    CONSTRAINT fk_fact_est_sales_date
        FOREIGN KEY (sale_date) REFERENCES analytics.dim_date (date),
    CONSTRAINT fk_fact_est_sales_branch
        FOREIGN KEY (branch_id) REFERENCES public.branches (branch_id)
);

CREATE INDEX IF NOT EXISTS idx_fact_daily_sales_estimated_branch_date
    ON analytics.fact_daily_sales_estimated (branch_id, sale_date);

COMMENT ON TABLE analytics.fact_daily_sales_estimated IS
    'Tabla destino para estimaciones estadísticas/econométricas de ventas diarias en periodos faltantes o calibrados (lista para poblarse en la segunda fase de la Etapa 4).';

COMMIT;
