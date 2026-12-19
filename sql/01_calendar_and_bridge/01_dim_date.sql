/* =============================================================================
 EURUS 2.0 | Etapa 1.1: Dimensión de calendatio (analytics.dim_date)
 =============================================================================
 Propósito:
   Dimensión de calendario maestro en inglés con covertura de toda la operación
   a tráves de las tablas de hechos (daily_sales, inventory_movements, and
   weekly_purchases through the closing Sunday of the final ISO week).

 Design notes:
   -Los límites de fechas y el POS se derivan de forma dinámica a partir de las
    tablas `public`, a fin de preservar el 100% de la integridad referencial en
    todas las tablas de hechos.
   - Claves de orden tipo Integer (`date_key`, `year_month_key`, `iso_day_of_week`)
    siguiendo las mejores prácticas para el Star Schema en Power BI.
   - `days_in_month` sostiene la duración del calendario normalizada para el análisis
    econométrico y de series de tiempo.
   - `is_within_pos_window` Permite filtrar con un solo clic hasta el horizonte POS
    sin romper las uniones con los registros de `weekly_purchases` posteriores al POS.  
 =============================================================================
*/
BEGIN;

CREATE SCHEMA IF NOT EXISTS analytics;

DROP TABLE IF EXISTS analytics.dim_date CASCADE;

CREATE TABLE analytics.dim_date (
    date                 DATE        PRIMARY KEY,
    date_key             INTEGER     NOT NULL UNIQUE,
    year_number          SMALLINT    NOT NULL,
    quarter_number       SMALLINT    NOT NULL CHECK (quarter_number BETWEEN 1 AND 4),
    year_quarter         VARCHAR(7)  NOT NULL,
    month_number         SMALLINT    NOT NULL CHECK (month_number BETWEEN 1 AND 12),
    month_name           VARCHAR(15) NOT NULL,
    month_short          CHAR(3)     NOT NULL,
    year_month           CHAR(7)     NOT NULL,
    year_month_key       INTEGER     NOT NULL,
    month_start          DATE        NOT NULL,
    month_end            DATE        NOT NULL,
    days_in_month        SMALLINT    NOT NULL CHECK (days_in_month BETWEEN 28 AND 31),
    iso_year             SMALLINT    NOT NULL,
    iso_week             SMALLINT    NOT NULL CHECK (iso_week BETWEEN 1 AND 53),
    week_start           DATE        NOT NULL,
    year_week            CHAR(8)     NOT NULL,
    day_of_month         SMALLINT    NOT NULL CHECK (day_of_month BETWEEN 1 AND 31),
    day_of_year          SMALLINT    NOT NULL CHECK (day_of_year BETWEEN 1 AND 366),
    iso_day_of_week      SMALLINT    NOT NULL CHECK (iso_day_of_week BETWEEN 1 AND 7),
    day_name             VARCHAR(10) NOT NULL,
    day_short            CHAR(3)     NOT NULL,
    is_weekend           BOOLEAN     NOT NULL,
    is_month_start       BOOLEAN     NOT NULL,
    is_month_end         BOOLEAN     NOT NULL,
    is_within_pos_window BOOLEAN     NOT NULL
);

WITH bounds AS (
    SELECT
        LEAST(
            (SELECT MIN(opened_on)          FROM public.branches),
            (SELECT MIN(sale_date)          FROM public.daily_sales),
            (SELECT MIN(occurred_at)::DATE  FROM public.inventory_movements),
            (SELECT MIN(week_start)         FROM public.weekly_purchases)
        ) AS min_date,
        GREATEST(
            (SELECT MAX(sale_date)              FROM public.daily_sales),
            (SELECT MAX(occurred_at)::DATE      FROM public.inventory_movements),
            (SELECT MAX(week_start) + 6         FROM public.weekly_purchases)
        ) AS max_date,
        (SELECT MAX(occurred_at)::DATE FROM public.inventory_movements) AS pos_cutoff_date
),
dates AS (
    SELECT
        gs::DATE AS dt,
        b.pos_cutoff_date
    FROM bounds b
    CROSS JOIN LATERAL generate_series(b.min_date, b.max_date, INTERVAL '1 day') AS gs
)
INSERT INTO analytics.dim_date (
    date,
    date_key,
    year_number,
    quarter_number,
    year_quarter,
    month_number,
    month_name,
    month_short,
    year_month,
    year_month_key,
    month_start,
    month_end,
    days_in_month,
    iso_year,
    iso_week,
    week_start,
    year_week,
    day_of_month,
    day_of_year,
    iso_day_of_week,
    day_name,
    day_short,
    is_weekend,
    is_month_start,
    is_month_end,
    is_within_pos_window
)
SELECT
    dt                                                                         AS date,
    TO_CHAR(dt, 'YYYYMMDD')::INTEGER                                           AS date_key,
    EXTRACT(YEAR FROM dt)::SMALLINT                                            AS year_number,
    EXTRACT(QUARTER FROM dt)::SMALLINT                                         AS quarter_number,
    TO_CHAR(dt, 'YYYY') || '-Q' || EXTRACT(QUARTER FROM dt)::TEXT              AS year_quarter,
    EXTRACT(MONTH FROM dt)::SMALLINT                                           AS month_number,
    TO_CHAR(dt, 'FMMonth')                                                     AS month_name,
    TO_CHAR(dt, 'Mon')                                                         AS month_short,
    TO_CHAR(dt, 'YYYY-MM')                                                     AS year_month,
    TO_CHAR(dt, 'YYYYMM')::INTEGER                                             AS year_month_key,
    DATE_TRUNC('month', dt)::DATE                                              AS month_start,
    (DATE_TRUNC('month', dt) + INTERVAL '1 month - 1 day')::DATE               AS month_end,
    EXTRACT(DAY FROM (DATE_TRUNC('month', dt) + INTERVAL '1 month - 1 day'))::SMALLINT AS days_in_month,
    EXTRACT(ISOYEAR FROM dt)::SMALLINT                                         AS iso_year,
    EXTRACT(WEEK FROM dt)::SMALLINT                                            AS iso_week,
    DATE_TRUNC('week', dt)::DATE                                               AS week_start,
    TO_CHAR(dt, 'IYYY-"W"IW')                                                  AS year_week,
    EXTRACT(DAY FROM dt)::SMALLINT                                             AS day_of_month,
    EXTRACT(DOY FROM dt)::SMALLINT                                             AS day_of_year,
    EXTRACT(ISODOW FROM dt)::SMALLINT                                          AS iso_day_of_week,
    TO_CHAR(dt, 'FMDay')                                                       AS day_name,
    TO_CHAR(dt, 'Dy')                                                          AS day_short,
    (EXTRACT(ISODOW FROM dt) IN (6, 7))                                        AS is_weekend,
    (dt = DATE_TRUNC('month', dt)::DATE)                                       AS is_month_start,
    (dt = (DATE_TRUNC('month', dt) + INTERVAL '1 month - 1 day')::DATE)        AS is_month_end,
    (dt <= pos_cutoff_date)                                                    AS is_within_pos_window
FROM dates
ORDER BY dt;

CREATE INDEX idx_dim_date_week_start     ON analytics.dim_date (week_start);
CREATE INDEX idx_dim_date_year_month_key ON analytics.dim_date (year_month_key);
CREATE INDEX idx_dim_date_pos_window     ON analytics.dim_date (is_within_pos_window);

COMMENT ON TABLE analytics.dim_date IS
    'Master calendar dimension in English spanning all operational facts (2020-01-05 through closing Sunday of final weekly_purchases ISO week).';

COMMIT;
