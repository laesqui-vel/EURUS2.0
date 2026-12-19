# EURUS 2.0 — Arquitectura Analítica, Business Intelligence Farmacéutico y Econometría (PostgreSQL)

Capa analítica dimensional (esquema `analytics` en PostgreSQL), modelado econométrico en Python y vistas de consumo para Business Intelligence construidas sobre el Data Warehouse relacional de 7 tablas de Eurus Farmacias (`2020–2026`, 3 sucursales: `S`, `C`, `Y`).

---

## Hoja de Ruta y Estado del Proyecto

| Etapa | Módulo | Alcance | Estado |
| :--- | :--- | :--- | :--- |
| **Etapa 1** | `sql/01_calendar_and_bridge/` | Dimensión calendario estandarizada (`dim_date`), matriz de cobertura (`bridge_branch_date`) y auditoría referencial | Completada |
| **Etapa 2** | `sql/02_dimensions/` | Dimensiones de negocio enriquecidas (`dim_branch`, `dim_department`, `dim_active_ingredient`, `dim_product`) y controles de calidad | Completada |
| **Etapa 3** | `sql/03_sales_model/` | Modelo de ventas (`fact_daily_sales`, `fact_product_sales`, `fact_daily_sales_reconstructed`, `sales_reconciliation`) | Completada |
| **Etapa 4** | `sql/04_imputation_and_kpis/` & `python/` | Diagnóstico de cobertura, índices de precios (inversa Tikhonov), imputación de brecha `Y` (Control Sintético), vista unificada paralela e indicadores | Completada |
| **Etapa 5** | *Descartada por alcance* | Valuación histórica de inventarios descartada por ausencia de costos históricos unitarios y saldos iniciales pre-POS; compras integradas en Etapa 6 | Descartada por alcance |
| **Etapa 6** | `sql/06_powerbi_mart/` | Capa de consumo BI: 8 vistas estandarizadas sin duplicación de reglas de negocio ni cálculos | Completada |

---

## Estructura del Repositorio

```text
EURUS 2.0/
├── README.md
├── requirements.txt
├── .gitignore
├── docs/
│   ├── 01_architecture_overview.md
│   ├── 02_stage4_methodology_and_experiments.md
│   └── figures/
│       ├── 01_department_mix_anova.png
│       ├── 02_deflator_comparison.png
│       └── 03_branch_y_gap_imputation.png
├── sql/
│   ├── 01_calendar_and_bridge/     # dim_date, bridge_branch_date y auditoría Etapa 1
│   ├── 02_dimensions/              # dim_branch, dim_department, dim_active_ingredient, dim_product
│   ├── 03_sales_model/             # fact_daily_sales, fact_product_sales, reconstructed, reconciliation
│   ├── 04_imputation_and_kpis/     # vw_data_coverage, dim_price_deflator, fact_daily_sales_estimated,
│   │                               # vw_daily_sales_unified, índices de precios y controles QA
│   └── 06_powerbi_mart/            # Capa de consumo BI (8 vistas consolidadas + auditoría cruzada)
└── python/
    ├── 01_stage4_econometric_experiments.py   # ANOVA, Tikhonov, backtest 2024 y backtest brecha Y
    └── 02_populate_stage4_analytics.py        # Pipeline reproducible de carga a PostgreSQL
```

---

## Cobertura de Fuentes Base (esquema `public`)

- **`branches`:** `S` (apertura `2020-01-05`), `C` (carga inicial `2021-01-02`, lanzamiento comercial `2021-01-05`), `Y` (apertura `2022-01-29`).
- **`daily_sales`:** `S` (`2020-01-05` – `2026-01-05`), `C` (`2021-01-05` – `2024-12-31`), `Y` (`2022-01-29` – `2024-12-31`; brecha real `2022-06-25` – `2022-10-31`).
- **`inventory_movements`:** `C` (`2021-01-02` – `2026-07-23`), `S` (`2021-08-23` – `2026-07-23`), `Y` (`2022-11-11` – `2026-07-22`).
- **`weekly_purchases`:** Las tres sucursales (`2023-01-02` – `2026-10-12`, lunes de semana ISO).

---

## Arquitectura Dimensional y Decisiones Clave (Etapas 1–3)

El diagrama de linaje completo se documenta en [docs/01_architecture_overview.md](docs/01_architecture_overview.md):

1. **Calendario y matriz de cobertura (`dim_date`, `bridge_branch_date`):** cobertura continua (`2020-01-05` a `2026-10-18`, cerrando la última semana ISO de compras) con bandera `is_within_pos_window` (`<= 2026-07-23`), `0` registros huérfanos y taxonomía auditable `sales_coverage_status`.
2. **Aislamiento farmacológico (`dim_active_ingredient`, `dim_product`):** grano clínico `(generic_group, active_ingredient)` (`416` entidades = `399` sustancias en `21` grupos terapéuticos) enlazado únicamente a `department_id = 1` (`GENÉRICO`), eliminando `16` colisiones de códigos internos cortos en otros departamentos y preservando los `17` principios activos con doble indicación terapéutica.
3. **Modelo de ventas y conciliación (`fact_daily_sales`, `fact_product_sales`, `fact_daily_sales_reconstructed`, `sales_reconciliation`):** preservación estricta de `NULL` en días cerrados (sin ceros artificiales), cuadre `1:1` (`0.00 MXN` de diferencia entre `fact_product_sales` y `fact_daily_sales_reconstructed`) y extracción del cociente nominal/real diario en `3,757` días de traslape.

---

## Metodología Econométrica y Resolución de Brechas (Etapa 4)

Debido a que las fuentes operativas cubren ventanas heterogéneas y las ventas reconstruidas desde el POS están valorizadas a precios constantes de julio 2026 (`price_jul2026`), la Etapa 4 combinó pruebas de hipótesis, regularización de problemas inversos y validación *out-of-sample* antes de poblar las tablas analíticas (detalle técnico y gráficas en [docs/02_stage4_methodology_and_experiments.md](docs/02_stage4_methodology_and_experiments.md)).

### 1. Diagnóstico de Transferibilidad del Mix Departamental (ANOVA)
Bajo el supuesto operativo de compras centralizadas en la matriz `S`, se evaluó mediante **ANOVA de una vía** y **Kruskal-Wallis** si la participación por departamento en ventas POS era homogénea entre `S`, `C` y `Y` durante 2024 y 2025:
- **Resultado 2025 (mensual):** se rechaza la igualdad de mix ($p < 10^{-11}$, $\eta^2 > 0.79$ en Genérico y Perfumería). Sucursal `Y` concentra **74.9%** en `GENÉRICO` y **9.0%** en `PERFUMERIA`, frente a **64.1%** y **17.8%** en `S` (distancia $L_1$ = **10.72 pp** en `Y` vs. `S`, y **5.61 pp** en `C` vs. `S`).
- **Implicación:** en lugar de trasladar un deflactor agregado ciego desde `S`, se ponderan deflactores por bloque departamental sobre el mix propio de cada sucursal.

### 2. Índices de Precios y Calibración 2025 (Problema Inverso Tikhonov)
Sobre 3,705 días limpios de traslape (`2021–2025`) se estimaron deflactores trimestrales $\pi_{q,d}$ para 4 bloques (`GENÉRICO`, `PATENTE`, `PERFUMERIA`, `REBOTICA+BEBÉS`) mediante regularización Tikhonov (penalización por suavidad temporal y encogimiento hacia el deflactor agregado Paasche), expandidos a serie mensual en `analytics.dim_price_deflator` con índice puro normalizado a base **julio 2026 = 100**:
- **Hallazgo inflacionario:** `GENÉRICO` registró la mayor aceleración en el periodo pospandemia (`+11.56%` de `2021-Q1` a `2022-Q4`; `+25.65%` acumulado a `2025-Q4`), con una inflación interanual pico de **8.16%** promedio en 2022 y moderación hacia **4.36%** en 2025.
- **Backtest *out-of-sample* en 2024** (enmascarando `C` y `Y` para replicar el escenario 2025): el modelo departamental Tikhonov (`M3`) redujo el MAPE mensual de `4.31% → 1.19%` en `C` (sesgo anual `+0.35%`) y a `2.97%` en `Y` (menor RMSE diario: `$319.68`).
- **Arquitectura paralela 2025 y regla 2026:**
  - En **2025 (`C` y `Y`, 719 días)** conviven en paralelo en `analytics.vw_daily_sales_unified`: el volumen POS a precios julio 2026 (`RECONSTRUCTED`) y la calibración nominal Tikhonov (`M3_DEPT_TIKHONOV_2025` en `unified_nominal_sale_mxn`), con bandas empíricas P90 (`±4.04%` en `C`, `±5.09%` en `Y`).
  - En **2026 (`2026-01-01` – `2026-07-23`)** el POS reconstruye directamente todos los días con información (`RECONSTRUCTED`, salvo los 4 días `ORIGINAL` de `S` en enero).

### 3. Imputación de la Brecha Real de Sucursal `Y` (`2022-06-25` – `2022-10-31`)
Al no existir cortes diarios ni movimientos POS en esa ventana de **129 días**, se realizó un backtest sobre **3 bloques artificiales de 129 días observados** en `Y`:
- **Modelo ganador (`G1b`, Control Sintético log-lineal con donantes `S + C` + día de semana + tendencia suave, con respaldo `G1a` en los 4 días en que `C` cerró):** obtuvo el mejor desempeño consolidado (**MAPE mensual `8.16%`**, RMSE `$519.81`), superando a la interpolación univariada (`9.89%`).
- **Consistencia epidemiológica:** reproduce el pico de la 5.ª ola respiratoria de julio 2022 (`$1,231/día`), la contracción de agosto (`$1,101/día`) y el repunte otoñal de sep–oct (`$1,218` y `$1,290/día`), totalizando **`$155,941.81`** en la brecha con bandas de confianza al 90% y margen bruto interpolado (`45.0% → 46.8%`).

### 4. Controles de Calidad Automatizados (`analytics.vw_stage4_quality_controls`)
**7/7 controles en `PASS`:** unicidad, preservación de `NULL` sin ceros artificiales, cobertura 129/129 días de brecha `Y`, 719/719 calibraciones paralelas en 2025, 0 estimaciones en 2026, orden de intervalos de confianza (`ci_lower <= est <= ci_upper`) e índice base `100.00` en `2026-07`.

---

## Capa de Consumo BI (Etapa 6)

> **Decisión de alcance sobre Etapa 5:** se descartó construir una valuación histórica de inventarios (`fact_inventory_valuation`) por ausencia de historiales de costo unitario y saldos iniciales previos al POS, priorizando rigor analítico frente a supuestos no verificables. El análisis de compras y traspasos (`fact_weekly_purchases`, cobertura `2023–2026`) se integró directamente en la capa de consumo.

Las **8 vistas de consumo** en el esquema `analytics` sirven como interfaz directa hacia herramientas de visualización **sin duplicar cálculos ni reglas de negocio** (`0` duplicados y diferencia `0.00 MXN` en los 6 cuadres entre capas):

| Vista (`analytics.*`) | Objetivo Analítico | Granularidad | Filas |
| :--- | :--- | :--- | :---: |
| `vw_daily_sales_unified` | Ventas diarias consolidadas (Nominal y Real Jul-2026 en paralelo) | `(branch_id, sale_date)` | 6,055 |
| `vw_monthly_sales_summary` | Ventas mensuales por sucursal, YoY Precio vs. Volumen y participación | `(month_start, branch_id)` | 201 |
| `vw_department_sales` | Participación mensual en ventas y unidades por departamento | `(month_start, branch_id, department_id)` | 745 |
| `vw_product_performance` | Desempeño por SKU, devoluciones, farmacología y Pareto ABC | `(product_key)` | 8,243 |
| `vw_weekly_purchases_summary` | Evolución semanal de compras, traspasos netos y gastos operativos | `(week_start, branch_id)` | 590 |
| `vw_branch_purchase_distribution` | Distribución mensual entre sucursales y *Purchase-to-Sales Ratio* | `(month_start, branch_id)` | 138 |
| `vw_data_coverage` | Cobertura y estado operativo de las fuentes | `(branch_id, date)` | 6,319 |
| `vw_sales_reconciliation` | Conciliación diaria Excel (nominal) vs. POS (Jul-2026) | `(branch_id, sale_date)` | 3,757 |

*(Nota: los tableros ejecutivos y el modelo semántico de visualización se mantienen en un repositorio independiente de reportes ejecutivos).*

---

## Reproducción Completa del Esquema `analytics`

Requisitos: PostgreSQL 15+ con el esquema `public` poblado (7 tablas base) y Python 3.11+ (`pip install -r requirements.txt`). Configurar las variables de entorno `PGHOST`, `PGPORT`, `PGDATABASE` y `PGUSER` (y credenciales en `~/.pgpass` o `%APPDATA%\postgresql\pgpass.conf`).

```powershell
# Etapa 1 — Calendario y puente sucursal-fecha
psql -v ON_ERROR_STOP=1 `
  -f sql/01_calendar_and_bridge/01_dim_date.sql `
  -f sql/01_calendar_and_bridge/02_bridge_branch_date.sql `
  -f sql/01_calendar_and_bridge/03_validate_stage1.sql

# Etapa 2 — Dimensiones del negocio
psql -v ON_ERROR_STOP=1 `
  -f sql/02_dimensions/01_dim_branch.sql `
  -f sql/02_dimensions/02_dim_department.sql `
  -f sql/02_dimensions/03_dim_active_ingredient.sql `
  -f sql/02_dimensions/04_dim_product.sql `
  -f sql/02_dimensions/05_validate_stage2.sql

# Etapa 3 — Modelo de ventas y conciliación
psql -v ON_ERROR_STOP=1 `
  -f sql/03_sales_model/01_fact_daily_sales.sql `
  -f sql/03_sales_model/02_fact_product_sales.sql `
  -f sql/03_sales_model/03_fact_daily_sales_reconstructed.sql `
  -f sql/03_sales_model/04_sales_reconciliation.sql `
  -f sql/03_sales_model/05_validate_stage3.sql

# Etapa 4 — Cobertura, modelado econométrico, estimación e indicadores
psql -v ON_ERROR_STOP=1 `
  -f sql/04_imputation_and_kpis/01_vw_data_coverage.sql `
  -f sql/04_imputation_and_kpis/02_fact_daily_sales_estimated_shell.sql `
  -f sql/04_imputation_and_kpis/05_dim_price_deflator.sql

python python/01_stage4_econometric_experiments.py
python python/02_populate_stage4_analytics.py

psql -v ON_ERROR_STOP=1 `
  -f sql/04_imputation_and_kpis/03_vw_daily_sales_unified.sql `
  -f sql/04_imputation_and_kpis/06_vw_stage4_indicators_and_qa.sql `
  -f sql/04_imputation_and_kpis/07_validate_stage4_final.sql

# Etapa 6 — Capa de consumo BI (8 vistas) y auditoría final
psql -v ON_ERROR_STOP=1 `
  -f sql/06_powerbi_mart/01_vw_monthly_sales_summary.sql `
  -f sql/06_powerbi_mart/02_vw_department_sales.sql `
  -f sql/06_powerbi_mart/03_vw_product_performance.sql `
  -f sql/06_powerbi_mart/04_vw_weekly_purchases_summary.sql `
  -f sql/06_powerbi_mart/05_vw_branch_purchase_distribution.sql `
  -f sql/06_powerbi_mart/06_vw_sales_reconciliation.sql `
  -f sql/06_powerbi_mart/07_validate_stage6.sql
```
