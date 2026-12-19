/* =============================================================================
 EURUS 2.0 | Etapa 4.3: Dimensión de deflactores e índice de precios
             (analytics.dim_price_deflator)
 =============================================================================
 Propósito:
   Almacenar la serie mensual de deflactores implícitos de precios (Paasche
   agregado y bloques departamentales vía regularización Tikhonov) e índice de
   precios normalizado base julio 2026 = 100.

 Notas de diseño:
   - Granularidad: `(year_month, department_block)` con bloques:
       * `ALL`            : deflactor agregado de toda la farmacia.
       * `GENERICO`       : departamento 1 (~67% de ventas).
       * `PATENTE`        : departamento 2 (~12% de ventas).
       * `PERFUMERIA`     : departamento 3 (~14% de ventas).
       * `REBOTICA_BEBES` : departamentos 4 y 5 (~7% de ventas).
   - `deflator_raw`: razón implícita observada o estimada Tikhonov antes de
     normalizar por el factor estructural de cobertura POS->Caja.
   - `price_index_jul2026_100`: índice de precios puro normalizado a base
     julio 2026 = 100.00 (elimina el sesgo constante de escala POS->Caja para
     medición limpia de inflación acumulada e interanual YoY).
   - Poblada de forma reproducible por `python/02_populate_stage4_analytics.py`.
 =============================================================================
*/

BEGIN;

CREATE TABLE IF NOT EXISTS analytics.dim_price_deflator (
    year_month              CHAR(7)        NOT NULL,
    month_start             DATE           NOT NULL,
    year_quarter            VARCHAR(7)     NOT NULL,
    department_block        VARCHAR(20)    NOT NULL CHECK (
        department_block IN ('ALL', 'GENERICO', 'PATENTE', 'PERFUMERIA', 'REBOTICA_BEBES')
    ),
    deflator_tikhonov       NUMERIC(10, 6) NOT NULL CHECK (deflator_tikhonov > 0),
    deflator_smoothed       NUMERIC(10, 6) NOT NULL CHECK (deflator_smoothed > 0),
    price_index_jul2026_100 NUMERIC(8, 2)  NOT NULL CHECK (price_index_jul2026_100 > 0),
    yoy_inflation_pct       NUMERIC(8, 2),
    is_extrapolated         BOOLEAN        NOT NULL DEFAULT FALSE,
    estimation_method       VARCHAR(80)    NOT NULL,
    updated_at              TIMESTAMP      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (year_month, department_block)
);

CREATE INDEX IF NOT EXISTS idx_dim_price_deflator_block_month
    ON analytics.dim_price_deflator (department_block, month_start);

COMMENT ON TABLE analytics.dim_price_deflator IS
    'Serie mensual de deflactores implícitos por bloque departamental (inversa Tikhonov) e índice de precios farmacéutico base julio 2026 = 100.';

COMMIT;
