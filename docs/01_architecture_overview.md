# Arquitectura del Modelo Analítico — EURUS 2.0

Este documento describe la arquitectura dimensional del esquema `analytics` en PostgreSQL y su conexión con Python (analítica econométrica) y Power BI (modelo estrella).

## Capas del Esquema `analytics`

```mermaid
flowchart LR
    subgraph Raw["Esquema public (7 tablas base)"]
        T1["branches / departments"]
        T2["products / active_ingredients"]
        T3["daily_sales"]
        T4["inventory_movements"]
        T5["weekly_purchases"]
    end

    subgraph Dim["Etapas 1–2: Calendario y Dimensiones"]
        D1["dim_date (tabla)"]
        D2["bridge_branch_date (tabla)"]
        D3["dim_branch / dim_department"]
        D4["dim_active_ingredient / dim_product"]
    end

    subgraph Facts["Etapas 3–4 y Compras: Hechos y Reconciliación"]
        F1["fact_daily_sales"]
        F2["fact_product_sales"]
        F3["fact_daily_sales_reconstructed"]
        F4["sales_reconciliation"]
        F5["fact_daily_sales_estimated"]
        F6["fact_weekly_purchases"]
    end

    subgraph Mart["Etapas 4 y 6: Interfaz Analítica y Capa BI"]
        M1["vw_data_coverage"]
        M2["vw_daily_sales_unified"]
        M3["8 Vistas de Consumo BI"]
    end

    T1 --> D3
    T2 --> D4
    T3 --> F1
    T4 --> F2 --> F3
    F1 --> F4
    F3 --> F4
    D1 --> D2 --> M1 --> M2
    F1 --> M2
    F3 --> M2
    F5 --> M2
    T5 --> F6
    M2 --> M3
    F6 --> M3
```

## Decisiones clave de diseño

1. **Integridad referencial completa (`dim_date` y `bridge_branch_date`):** el calendario cubre `2020-01-05` a `2026-10-18` (cerrando la última semana ISO de `weekly_purchases`) y separa el horizonte POS mediante `is_within_pos_window`.
2. **Aislamiento farmacológico (`dim_active_ingredient` y `dim_product`):** `active_ingredients` se enlaza únicamente sobre `department_id = 1` (`GENÉRICO`) con llave natural `active_ingredient_key = generic_group || '|' || active_ingredient`, eliminando colisiones de códigos internos cortos y preservando principios activos con doble indicación terapéutica.
3. **Separación nominal vs. precios constantes:** `fact_daily_sales` conserva montos nominales (`NOMINAL_CURRENT_MXN`) y `NULL` en días cerrados; `fact_product_sales` y `fact_daily_sales_reconstructed` miden volumen real a precios constantes de julio 2026 (`CONSTANT_JUL2026_MXN`).
4. **Trazabilidad de procedencia (`vw_daily_sales_unified`):** cada registro diario expone explícitamente su origen (`ORIGINAL`, `RECONSTRUCTED`, `ESTIMATED`, `CLOSED`, `MISSING`) y base de valoración monetaria.
