/*
=====================================================================================
EURUS 2.0 | Etapa 1.2: Puente de covertura Branch-Date (analytics.bridge_branch_date)
=====================================================================================
PROPÓSITO:
    Generar un puente de cobertura branch-date que comienza a partir de la fecha de 
    apertura de cada sucursal (`opened_on`) enriquecida con indicadores de cobertura 
    según la fuente de  datos, la madurez de cada sucursal (`branch_age_days`) y una 
    taxonomía de estado de cobertura de ventas (`sales_coverage_status`) con categorias 
    mutuamente excluyentes.
IMPORTANCIA 
    Dado que las 3 sucursales presentan una cobertura heterogénea en cuanto a ventas
    diarias (`daily_sales`), movimientos de inventario (`inventory_movements`) y compras
    semanales (`weekly_purchases`) —incluyendo la brecha real en la Sucursal Y del 
    25/06/2022 al 31/10/2022, y la configuración de existencias previa a la apertura 
    en la Sucursal C del 02/01/2021 al 04/01/2021—, todas las tablas de hechos, los 
    modelos de imputación y los denominadores en Power BI se vinculan a esta tabla
    puente para evitar sesgos inadvertidos. 
======================================================================================
*/
BEGIN;

DROP TABLE IF EXISTS analytics.bridge_branch_date CASCADE;

CREATE TABLE analytics.bridge_branch_date (
    date                        DATE        NOT NULL,
    branch_id                   CHAR(1)     NOT NULL,
    week_start                  DATE        NOT NULL,
    branch_age_days             INTEGER     NOT NULL CHECK (branch_age_days >= 0),
    is_pre_opening              BOOLEAN     NOT NULL,
    is_within_pos_window        BOOLEAN     NOT NULL,
    is_within_branch_pos_window BOOLEAN     NOT NULL,
    has_daily_sales_record      BOOLEAN     NOT NULL,
    has_daily_sales_amount      BOOLEAN     NOT NULL,
    is_recorded_closed_day      BOOLEAN     NOT NULL,
    has_inventory_movements     BOOLEAN     NOT NULL,
    has_sales_movements         BOOLEAN     NOT NULL,
    has_weekly_purchases        BOOLEAN     NOT NULL,
    sales_coverage_status       VARCHAR(30) NOT NULL CHECK (
        sales_coverage_status IN (
            'PRE_OPENING',
            'OBSERVED_BOTH',
            'OBSERVED_SALES_ONLY',
            'OBSERVED_CLOSED',
            'POS_ONLY_POST_CUTOFF',
            'REAL_GAP_Y_2022',
            'MISSING_SALES_IN_WINDOW',
            'POST_POS_PURCHASES_ONLY'
        )
    ),
    PRIMARY KEY (date, branch_id),
    CONSTRAINT fk_bridge_branch_date_date
        FOREIGN KEY (date) REFERENCES analytics.dim_date (date),
    CONSTRAINT fk_bridge_branch_date_branch
        FOREIGN KEY (branch_id) REFERENCES public.branches (branch_id)
);

WITH daily_sales_bounds AS (
    SELECT
        branch_id,
        MAX(sale_date) AS max_daily_sales_date
    FROM public.daily_sales
    GROUP BY branch_id
),
pos_bounds AS (
    SELECT
        branch_id,
        MIN(occurred_at)::DATE AS min_pos_date,
        MAX(occurred_at)::DATE AS max_pos_date
    FROM public.inventory_movements
    GROUP BY branch_id
),
pos_daily AS (
    SELECT
        branch_id,
        occurred_at::DATE AS mov_date,
        TRUE AS has_any_mov,
        BOOL_OR(type_of_move = 's') AS has_sales_mov
    FROM public.inventory_movements
    GROUP BY branch_id, occurred_at::DATE
),
purchases_weekly AS (
    SELECT DISTINCT
        branch_id,
        week_start
    FROM public.weekly_purchases
)
INSERT INTO analytics.bridge_branch_date (
    date,
    branch_id,
    week_start,
    branch_age_days,
    is_pre_opening,
    is_within_pos_window,
    is_within_branch_pos_window,
    has_daily_sales_record,
    has_daily_sales_amount,
    is_recorded_closed_day,
    has_inventory_movements,
    has_sales_movements,
    has_weekly_purchases,
    sales_coverage_status
)
SELECT
    d.date,
    b.branch_id,
    d.week_start,
    (d.date - b.opened_on)::INTEGER                                            AS branch_age_days,
    (b.branch_id = 'C' AND d.date < DATE '2021-01-05')                         AS is_pre_opening,
    d.is_within_pos_window,
    (d.date BETWEEN pb.min_pos_date AND pb.max_pos_date)                       AS is_within_branch_pos_window,
    (ds.sale_date IS NOT NULL)                                                 AS has_daily_sales_record,
    (ds.sale_mxn IS NOT NULL)                                                  AS has_daily_sales_amount,
    (ds.sale_date IS NOT NULL AND ds.sale_mxn IS NULL)                         AS is_recorded_closed_day,
    COALESCE(pd.has_any_mov, FALSE)                                            AS has_inventory_movements,
    COALESCE(pd.has_sales_mov, FALSE)                                          AS has_sales_movements,
    (pw.week_start IS NOT NULL)                                                AS has_weekly_purchases,
    CASE
        WHEN b.branch_id = 'C' AND d.date < DATE '2021-01-05'
            THEN 'PRE_OPENING'
        WHEN NOT d.is_within_pos_window
            THEN 'POST_POS_PURCHASES_ONLY'
        WHEN ds.sale_mxn IS NOT NULL AND COALESCE(pd.has_sales_mov, FALSE)
            THEN 'OBSERVED_BOTH'
        WHEN ds.sale_mxn IS NOT NULL AND NOT COALESCE(pd.has_sales_mov, FALSE)
            THEN 'OBSERVED_SALES_ONLY'
        WHEN ds.sale_date IS NOT NULL AND ds.sale_mxn IS NULL
            THEN 'OBSERVED_CLOSED'
        WHEN b.branch_id = 'Y' AND d.date BETWEEN DATE '2022-06-25' AND DATE '2022-10-31'
            THEN 'REAL_GAP_Y_2022'
        WHEN ds.sale_date IS NULL AND d.date > dsb.max_daily_sales_date
            THEN 'POS_ONLY_POST_CUTOFF'
        ELSE 'MISSING_SALES_IN_WINDOW'
    END                                                                        AS sales_coverage_status
FROM analytics.dim_date d
JOIN public.branches b
    ON d.date >= b.opened_on
LEFT JOIN daily_sales_bounds dsb
    ON dsb.branch_id = b.branch_id
LEFT JOIN pos_bounds pb
    ON pb.branch_id = b.branch_id
LEFT JOIN public.daily_sales ds
    ON ds.branch_id = b.branch_id
   AND ds.sale_date = d.date
LEFT JOIN pos_daily pd
    ON pd.branch_id = b.branch_id
   AND pd.mov_date = d.date
LEFT JOIN purchases_weekly pw
    ON pw.branch_id = b.branch_id
   AND pw.week_start = d.week_start
ORDER BY b.branch_id, d.date;

CREATE INDEX idx_bridge_branch_date_branch_date
    ON analytics.bridge_branch_date (branch_id, date);
CREATE INDEX idx_bridge_branch_date_status
    ON analytics.bridge_branch_date (branch_id, sales_coverage_status);
CREATE INDEX idx_bridge_branch_date_week
    ON analytics.bridge_branch_date (branch_id, week_start);

COMMENT ON TABLE analytics.bridge_branch_date IS
    'Authoritative branch-date grid with source coverage flags, branch maturity, and auditable sales coverage taxonomy.';

COMMIT;
