# Metodología Econométrica y Experimento Comparativo — Etapa 4 (EURUS 2.0)

Este documento resume los supuestos, pruebas estadísticas y resultados del experimento comparativo ejecutado con [01_stage4_econometric_experiments.py](../python/01_stage4_econometric_experiments.py) sobre el esquema `analytics` en PostgreSQL antes de poblar los índices de precios y `analytics.fact_daily_sales_estimated`.

---

## 1. Supuestos del Negocio y Reglas de Alcance

1. **Matriz `S` y compras centralizadas:** `S` concentra el mayor volumen operativo y cobertura de cortes diarios hasta `2026-01-05`. Al existir compras centralizadas, la dinámica de precios relativos de `S` es representativa de `C` y `Y` durante 2025, **condicionada a evaluar si el mix departamental difiere significativamente entre sucursales**.
2. **Regla para 2026 (`2026-01-01` – `2026-07-23`):** la discrepancia observada entre el POS y los cortes en enero de 2026 es mínima (~2% diario en `S`), por lo que en **2026** el POS reconstruye directamente todos los días con actividad registrada (`RECONSTRUCTED`).
3. **Brecha real de sucursal `Y` (`2022-06-25` – `2022-10-31`, 129 días):** no existen cortes diarios ni registros POS para `Y`, pero sí existen registros oficiales completos de `S` y `C` durante toda la ventana.

---

## 2. Experimento 1: Prueba de Transferibilidad del Mix Departamental (ANOVA)

Se calculó la participación por departamento sobre ventas reconstruidas (precios constantes julio 2026) a frecuencia **mensual ($n=12$/sucursal)** y **diaria ($n\approx 360$/sucursal)** para 2024 y 2025.

### Resultados 2025 (Frecuencia Mensual)

| Departamento | Media `S` | Media `C` | Media `Y` | $F$ (ANOVA) | $p$-valor ANOVA | $p$-valor Kruskal | $\eta^2$ |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **GENÉRICO** | 64.07% | 66.18% | **74.94%** | 92.62 | $2.91 \times 10^{-14}$ | $3.94 \times 10^{-6}$ | **0.8488** |
| **PERFUMERIA** | **17.79%** | 12.21% | 9.02% | 64.87 | $3.68 \times 10^{-12}$ | $1.50 \times 10^{-6}$ | **0.7972** |
| **PATENTE** | 12.22% | 14.28% | 10.43% | 18.90 | $3.39 \times 10^{-6}$ | $5.59 \times 10^{-5}$ | 0.5339 |
| **REBOTICA** | 5.92% | 7.32% | 5.61% | 8.98 | 0.0008 | 0.0030 | 0.3524 |

- **Distancia de composición $L_1$ (Total Variation) frente a `S` (2025):** `C vs S = 5.61 pp` | `Y vs S = 10.72 pp`.
- **Conclusión estadística:** se rechaza contundentemente la hipótesis nula de igualdad de mix ($p < 10^{-11}$ y $\eta^2 > 0.79$ en Genérico y Perfumería). Sucursal `Y` concentra ~75% en Genérico frente a ~64% en `S`, mientras `S` duplica el peso de Perfumería (`17.8%` vs `9.0%`). **Trasladar un deflactor por bloque departamental ponderado por el mix propio de cada sucursal es teóricamente superior a trasladar un deflactor agregado ciego.**

![Comparación del Mix Departamental 2025](figures/01_department_mix_anova.png)

---

## 3. Experimento 2: Deflactor Mensual de `S` vs. Deflactor Departamental (Tikhonov) y Backtest 2024

Se resolvió el problema inverso lineal regularizado sobre 3,705 días limpios de traslape (`2021–2025`):

$$\min_{\pi} \; \sum_{b,t} \left(Y_{b,t} - \sum_d \pi_{q(t), d} X_{b,t,d}\right)^2 + \lambda_1 \sum_{q,d} (\pi_{q,d} - \bar{\pi}_q)^2 + \lambda_2 \sum_{q,d} (\pi_{q,d} - \pi_{q-1,d})^2$$

### Inflación acumulada implícita por bloque (`2021-Q1 → 2025-Q4`)

- **GENÉRICO:** `+11.56%` (`2021-Q1 → 2022-Q4`) | **`+25.65%`** (`2021-Q1 → 2025-Q4`) — *confirma la hipótesis de mayor aceleración inflacionaria en genéricos durante el tramo pospandemia.*
- **PATENTE:** `+10.56%` | `+25.19%`
- **PERFUMERIA:** `+10.45%` | `+25.10%`
- **REBOTICA + BEBÉS:** `+10.61%` | `+24.70%`

### Backtest *Out-of-Sample* en 2024 (enmascarando `C` y `Y`, usando solo `S` en 2024)

| Sucursal | Modelo | MAPE Diario | MAPE Mensual | RMSE Diario (MXN) | Sesgo Anual |
| :---: | :--- | :---: | :---: | :---: | :---: |
| **`C`** | M0: POS sin deflactar (Jul-2026) | 4.48% | 4.31% | 116.33 | +4.38% |
| **`C`** | M1b: Deflactor mensual suavizado de `S` (MA3) | 2.53% | 1.55% | 91.52 | +0.55% |
| **`C`** | **M3: Deflactor departamental Tikhonov (mix propio)** | **2.32%** | **1.19%** | **89.45** | **+0.35%** |
| **`Y`** | M0: POS sin deflactar (Jul-2026) | 4.24% | 3.25% | 327.02 | +3.05% |
| **`Y`** | M1b: Deflactor mensual suavizado de `S` (MA3) | 4.39% | 3.19% | 320.59 | -0.63% |
| **`Y`** | M2: Deflactor `S` (MA3) × escala relativa 2023 | **4.05%** | **2.94%** | 323.63 | **+0.52%** |
| **`Y`** | **M3: Deflactor departamental Tikhonov (mix propio)** | 4.37% | 2.97% | **319.68** | -0.75% |

- **Hallazgo en `S` durante 2025:** el deflactor mensual pasa de `0.9917` (Ene-2025) a `1.0151` (Dic-2025), reflejando un factor estructural de cobertura POS→Caja cercano a `1.015–1.02` (pequeña fracción de ventas en caja no escaneadas).

![Análisis Econométrico de Deflactores 2021–2025](figures/02_deflator_comparison.png)

---

## 4. Experimento 3: Backtesting para la Brecha Real de Sucursal `Y` (`2022-06-25` – `2022-10-31`)

Se evaluaron 4 modelos en **3 bloques artificiales de 129 días observados** de `Y` (`2023–2024`):

| Modelo | MAPE Diario Prom. | MAPE Mensual Prom. | Sesgo Abs. Bloque | RMSE Prom. (MXN) |
| :--- | :---: | :---: | :---: | :---: |
| **G1b: Control sintético log-lineal (donantes `S` + `C` + dow)** | **27.04%** | **8.16%** | 4.60% | **519.81** |
| G1a: Control sintético log-lineal (donante `S` + dow) | 28.56% | 8.82% | 7.49% | 542.75 |
| G2: Puente de razón `Y/S` + dow | 31.40% | 9.26% | **2.66%** | 604.41 |
| G0: Interpolación lineal + dow (univariado) | 30.05% | 9.89% | 5.55% | 532.65 |

### Proyección sobre la brecha real de `Y` (`2022-06-25` a `2022-10-31`)

- **`G1b` (Control Sintético `S + C`)** captura fielmente la 5.ª ola respiratoria de julio 2022 (`$1,231/día`), la contracción de agosto (`$1,101/día`) y el repunte de septiembre–octubre (`$1,218` y `$1,290/día`), sumando **`$156,046.97`** en el periodo (en concordancia estrecha con `G1a = $157,552` y `G2 = $152,515`).
- En contraste, el modelo univariado `G0` ignora la contracción de agosto y sobreestima el bloque en ~`+$13,192` (`$169,239`).

![Reconstrucción de la Brecha Real de Sucursal Y](figures/03_branch_y_gap_imputation.png)
