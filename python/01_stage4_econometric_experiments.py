"""
EURUS 2.0 | Etapa 4 — Experimento Comparativo Econométrico y Estadístico
========================================================================
Evalúa con datos reales de PostgreSQL (esquema `analytics`) tres hipótesis clave
antes de poblar `analytics.fact_daily_sales_estimated`:

1. Transferibilidad del mix departamental (2024 y 2025):
   - Participación por departamento (POS, precios julio 2026) entre S, C y Y.
   - Pruebas ANOVA de una vía, Kruskal-Wallis, tamaño de efecto (eta-cuadrado)
     y distancia L1 (Total Variation) a frecuencia diaria y mensual.

2. Deflactor mensual de S vs. Deflactor departamental regularizado (Tikhonov):
   - Serie mensual del deflactor implícito de S (2021-2026) y verificación 2026.
   - Estimación inversa regularizada del deflactor por bloque departamental
     (GENÉRICO, PATENTE, PERFUMERIA, REBOTICA+BEBÉS) para contrastar la
     hipótesis de mayor inflación en genéricos durante 2021-2022.
   - Backtest out-of-sample en 2024 (enmascarando C y Y) comparando:
       M0: POS sin deflactar (Jul-2026)
       M1: Deflactor mensual directo de S
       M2: Deflactor mensual de S + ajuste de escala relativa (gamma_b / gamma_S)
       M3: Deflactor departamental regularizado aplicado al mix propio de C y Y

3. Imputación de la brecha real de sucursal Y (2022-06-25 a 2022-10-31, 129 días):
   - Backtesting por bloques de 129 días observados en Y comparando:
       G0: Interpolación lineal + estacionalidad semanal (univariada)
       G1: Control sintético log-lineal con donantes S y C + día de semana
       G2: Razón suavizada Y/S anclada en fronteras + efecto día de semana
   - Proyección ilustrativa de la brecha real 2022 con bandas de confianza 90%.

Requisitos:
   - PostgreSQL accesible en localhost:5432 (variables de entorno PGHOST, PGPORT,
     PGDATABASE, PGUSER y credenciales via ~/.pgpass o %APPDATA%/postgresql/pgpass.conf).
   - Solo lectura sobre la base de datos (no modifica ninguna tabla).
"""

from __future__ import annotations

import os
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import psycopg
from scipy import stats
from scipy.optimize import minimize
import statsmodels.api as sm


ROOT_DIR = Path(__file__).resolve().parents[1]
FIG_DIR = ROOT_DIR / "docs" / "figures"
FIG_DIR.mkdir(parents=True, exist_ok=True)


def get_connection() -> psycopg.Connection:
    return psycopg.connect(
        host=os.getenv("PGHOST", "localhost"),
        port=int(os.getenv("PGPORT", "5432")),
        dbname=os.getenv("PGDATABASE", "EURUS"),
        user=os.getenv("PGUSER", "postgres"),
    )


def load_data() -> tuple[pd.DataFrame, pd.DataFrame, pd.DataFrame]:
    with get_connection() as conn:
        df_dept = pd.read_sql(
            """
            SELECT
                fps.branch_id,
                fps.sale_date,
                d.year_number,
                d.year_month,
                d.year_quarter,
                fps.department_id,
                dep.department_name,
                SUM(fps.net_sales_jul2026_mxn)::DOUBLE PRECISION AS net_sales_jul26,
                SUM(fps.net_units)::DOUBLE PRECISION             AS net_units
            FROM analytics.fact_product_sales fps
            JOIN analytics.dim_date d
              ON d.date = fps.sale_date
            JOIN analytics.dim_department dep
              ON dep.department_id = fps.department_id
            WHERE fps.department_id > 0
            GROUP BY 1, 2, 3, 4, 5, 6, 7
            ORDER BY 1, 2, 6
            """,
            conn,
        )

        df_recon = pd.read_sql(
            """
            SELECT
                sr.branch_id,
                sr.sale_date,
                d.year_number,
                d.month_number,
                d.year_month,
                d.year_quarter,
                d.iso_day_of_week,
                sr.original_sale_mxn::DOUBLE PRECISION                    AS original_sale,
                sr.reconstructed_net_sales_jul2026_mxn::DOUBLE PRECISION  AS recon_sale,
                sr.original_gross_profit_mxn::DOUBLE PRECISION            AS original_profit,
                sr.reconstructed_gross_profit_jul2026_mxn::DOUBLE PRECISION AS recon_profit,
                sr.implicit_price_ratio::DOUBLE PRECISION                 AS price_ratio
            FROM analytics.sales_reconciliation sr
            JOIN analytics.dim_date d
              ON d.date = sr.sale_date
            ORDER BY sr.branch_id, sr.sale_date
            """,
            conn,
        )

        df_unified = pd.read_sql(
            """
            SELECT
                u.branch_id,
                u.sale_date,
                d.year_number,
                d.month_number,
                d.year_month,
                d.iso_day_of_week,
                d.day_of_year,
                u.data_source,
                u.operational_status,
                u.original_sale_mxn::DOUBLE PRECISION                     AS original_sale,
                u.original_gross_profit_mxn::DOUBLE PRECISION             AS original_profit,
                u.reconstructed_net_sales_jul2026_mxn::DOUBLE PRECISION   AS recon_sale
            FROM analytics.vw_daily_sales_unified u
            JOIN analytics.dim_date d
              ON d.date = u.sale_date
            ORDER BY u.branch_id, u.sale_date
            """,
            conn,
        )

    for df in (df_dept, df_recon, df_unified):
        df["sale_date"] = pd.to_datetime(df["sale_date"])
        df["branch_id"] = df["branch_id"].str.strip()

    return df_dept, df_recon, df_unified


# =============================================================================
# EXPERIMENTO 1: ANOVA Y TRANSFERIBILIDAD DEL MIX DEPARTAMENTAL (S, C, Y)
# =============================================================================
def run_experiment_1_anova(df_dept: pd.DataFrame) -> dict[str, pd.DataFrame]:
    print("\n" + "=" * 88)
    print("EXPERIMENTO 1: PRUEBA DE TRANSFERIBILIDAD DEL MIX DEPARTAMENTAL (S vs C vs Y)")
    print("=" * 88)

    results = {}
    for year in (2024, 2025):
        sub = df_dept[df_dept["year_number"] == year].copy()

        # Frecuencia diaria: pivote por (branch_id, sale_date) x department_name
        daily_piv = (
            sub.pivot_table(
                index=["branch_id", "sale_date"],
                columns="department_name",
                values="net_sales_jul26",
                aggfunc="sum",
                fill_value=0.0,
            )
            .reset_index()
        )
        dept_cols = [c for c in daily_piv.columns if c not in ("branch_id", "sale_date")]
        daily_tot = daily_piv[dept_cols].sum(axis=1)
        daily_piv = daily_piv[daily_tot > 0].copy()
        for c in dept_cols:
            daily_piv[c] = 100.0 * daily_piv[c] / daily_tot[daily_tot > 0]

        # Frecuencia mensual: pivote por (branch_id, year_month) x department_name
        monthly_piv = (
            sub.pivot_table(
                index=["branch_id", "year_month"],
                columns="department_name",
                values="net_sales_jul26",
                aggfunc="sum",
                fill_value=0.0,
            )
            .reset_index()
        )
        monthly_tot = monthly_piv[dept_cols].sum(axis=1)
        for c in dept_cols:
            monthly_piv[c] = 100.0 * monthly_piv[c] / monthly_tot

        rows = []
        for freq_label, frame in (("MENSUAL (n=12/suc)", monthly_piv), ("DIARIA (n~360/suc)", daily_piv)):
            for dept in dept_cols:
                g_s = frame.loc[frame["branch_id"] == "S", dept].values
                g_c = frame.loc[frame["branch_id"] == "C", dept].values
                g_y = frame.loc[frame["branch_id"] == "Y", dept].values

                f_stat, p_anova = stats.f_oneway(g_s, g_c, g_y)
                h_stat, p_kw = stats.kruskal(g_s, g_c, g_y)
                lev_stat, p_lev = stats.levene(g_s, g_c, g_y)

                # Eta-cuadrado (tamaño del efecto)
                all_vals = np.concatenate([g_s, g_c, g_y])
                grand_mean = all_vals.mean()
                ss_between = (
                    len(g_s) * (g_s.mean() - grand_mean) ** 2
                    + len(g_c) * (g_c.mean() - grand_mean) ** 2
                    + len(g_y) * (g_y.mean() - grand_mean) ** 2
                )
                ss_total = np.sum((all_vals - grand_mean) ** 2)
                eta_sq = ss_between / ss_total if ss_total > 0 else 0.0

                rows.append(
                    {
                        "año": year,
                        "frecuencia": freq_label,
                        "departamento": dept,
                        "media_S_%": round(g_s.mean(), 2),
                        "media_C_%": round(g_c.mean(), 2),
                        "media_Y_%": round(g_y.mean(), 2),
                        "F_anova": round(f_stat, 2),
                        "p_anova": p_anova,
                        "p_kruskal": p_kw,
                        "p_levene": round(p_lev, 4),
                        "eta_sq": round(eta_sq, 4),
                    }
                )

        res_df = pd.DataFrame(rows)
        results[str(year)] = res_df

        print(f"\n--- Resultados Año {year} ---")
        disp = res_df.copy()
        disp["p_anova"] = disp["p_anova"].map(lambda x: f"{x:.2e}" if x < 0.001 else f"{x:.4f}")
        disp["p_kruskal"] = disp["p_kruskal"].map(lambda x: f"{x:.2e}" if x < 0.001 else f"{x:.4f}")
        print(disp.to_string(index=False))

        # Distancia L1 (Total Variation) de composición anual vs matriz S
        ann_mix = (
            sub.groupby(["branch_id", "department_name"])["net_sales_jul26"]
            .sum()
            .unstack(fill_value=0.0)
        )
        ann_share = ann_mix.div(ann_mix.sum(axis=1), axis=0)
        l1_cs = 0.5 * np.abs(ann_share.loc["C"] - ann_share.loc["S"]).sum()
        l1_ys = 0.5 * np.abs(ann_share.loc["Y"] - ann_share.loc["S"]).sum()
        print(
            f"Distancia composición L1 (Total Variation) vs S en {year}: "
            f"C vs S = {100 * l1_cs:.2f} pp | Y vs S = {100 * l1_ys:.2f} pp"
        )

        if year == 2025:
            # Gráfica 1: Mix mensual 2025 por sucursal
            fig, axes = plt.subplots(1, 3, figsize=(14, 4.8), sharey=True)
            main_depts = ["GENÉRICO", "PERFUMERIA", "PATENTE", "REBOTICA", "BEBÉS"]
            colors = ["#1f77b4", "#ff7f0e", "#2ca02c", "#d62728", "#9467bd"]
            for ax, br in zip(axes, ["S", "C", "Y"]):
                sub_m = monthly_piv[monthly_piv["branch_id"] == br].sort_values("year_month")
                months = [m[-2:] for m in sub_m["year_month"]]
                bottom = np.zeros(len(sub_m))
                for d_name, col in zip(main_depts, colors):
                    vals = sub_m[d_name].values if d_name in sub_m.columns else np.zeros(len(sub_m))
                    ax.bar(months, vals, bottom=bottom, label=d_name, color=col, alpha=0.88)
                    bottom += vals
                ax.set_title(f"Sucursal {br} — Mix Mensual 2025", fontsize=11, fontweight="bold")
                ax.set_xlabel("Mes (2025)")
                ax.grid(axis="y", alpha=0.25)
            axes[0].set_ylabel("Participación en Venta Reconstruida (%)")
            axes[-1].legend(loc="upper right", fontsize=8, framealpha=0.92)
            fig.suptitle(
                "EURUS 2.0 | Comparación de Estructura Departamental 2025 (Precios Constantes Jul-2026)",
                fontsize=12,
                fontweight="bold",
            )
            plt.tight_layout()
            plt.savefig(FIG_DIR / "01_department_mix_anova.png", dpi=150)
            plt.close(fig)

    return results


# =============================================================================
# EXPERIMENTO 2: DEFLACTOR MENSUAL DE S vs DEFLACTOR DEPARTAMENTAL REGULARIZADO
#                + BACKTEST OUT-OF-SAMPLE EN 2024 + VERIFICACIÓN 2026
# =============================================================================
def fit_tikhonov_department_deflator(
    df_day_dept: pd.DataFrame,
    period_col: str = "year_quarter",
    lam_shrink: float = 2.0e8,
    lam_smooth: float = 5.0e8,
    use_branch_gamma: bool = False,
) -> tuple[pd.DataFrame, dict[str, float]]:
    """
    Resuelve el problema inverso lineal regularizado (Tikhonov):
        min_{pi} sum_{b,t} (Y_{b,t} - sum_d pi_{p(t),d} * X_{b,t,d})^2
                 + lam_shrink * sum_{p,d} (pi_{p,d} - pi_bar_p)^2
                 + lam_smooth * sum_{p>0,d} (pi_{p,d} - pi_{p-1,d})^2
    agrupando en 4 bloques estables: GENERICO, PATENTE, PERFUMERIA, REBOTICA_BEBES.
    """
    blocks = ["GENERICO", "PATENTE", "PERFUMERIA", "REBOTICA_BEBES"]
    periods = sorted(df_day_dept[period_col].unique())
    n_p = len(periods)
    n_b = len(blocks)
    p_idx = {p: i for i, p in enumerate(periods)}

    # Deflactor agregado por periodo (objetivo de encogimiento)
    agg_defl = (
        df_day_dept.groupby(period_col)
        .apply(lambda g: g["original_sale"].sum() / g["recon_sale"].sum(), include_groups=False)
        .reindex(periods)
        .values
    )

    X_blocks = df_day_dept[blocks].values
    y_vec = df_day_dept["original_sale"].values
    p_vec = df_day_dept[period_col].map(p_idx).values

    # Remover outliers extremos de desfase diario (>40% fuera del deflactor del periodo)
    # para que los cortes corridos domingo-lunes no sesguen el problema inverso
    expected_y = df_day_dept["recon_sale"].values * agg_defl[p_vec]
    rel_err = np.abs(y_vec - expected_y) / np.maximum(expected_y, 1.0)
    keep = rel_err <= 0.35
    X_fit = X_blocks[keep]
    y_fit = y_vec[keep]
    p_fit = p_vec[keep]

    # Sistema lineal normal A * theta = b (forma cerrada exacta de Tikhonov!)
    dim = n_p * n_b
    A = np.zeros((dim, dim), dtype=float)
    b_rhs = np.zeros(dim, dtype=float)

    for i in range(n_p):
        mask = p_fit == i
        if mask.any():
            Xi = X_fit[mask]
            yi = y_fit[mask]
            sl = slice(i * n_b, (i + 1) * n_b)
            A[sl, sl] += Xi.T @ Xi
            b_rhs[sl] += Xi.T @ yi

        # Penalización de encogimiento hacia deflactor agregado del periodo
        for d in range(n_b):
            idx = i * n_b + d
            A[idx, idx] += lam_shrink
            b_rhs[idx] += lam_shrink * agg_defl[i]

        # Penalización de suavidad temporal (primera diferencia)
        if i > 0:
            for d in range(n_b):
                idx_curr = i * n_b + d
                idx_prev = (i - 1) * n_b + d
                A[idx_curr, idx_curr] += lam_smooth
                A[idx_prev, idx_prev] += lam_smooth
                A[idx_curr, idx_prev] -= lam_smooth
                A[idx_prev, idx_curr] -= lam_smooth

    theta = np.linalg.solve(A, b_rhs).reshape(n_p, n_b)
    defl_df = pd.DataFrame(theta, columns=blocks)
    defl_df.insert(0, period_col, periods)
    defl_df["AGREGADO"] = agg_defl

    return defl_df, {"n_obs_total": len(y_vec), "n_obs_clean": int(keep.sum())}


def run_experiment_2_deflator(df_dept: pd.DataFrame, df_recon: pd.DataFrame) -> None:
    print("\n" + "=" * 88)
    print("EXPERIMENTO 2: DEFLACTOR MENSUAL DE S vs DEFLACTOR POR DEPARTAMENTO + BACKTEST 2024")
    print("=" * 88)

    # Construir tabla diaria por 4 bloques departamentales en el traslape
    dep_map = {
        1: "GENERICO",
        2: "PATENTE",
        3: "PERFUMERIA",
        4: "REBOTICA_BEBES",
        5: "REBOTICA_BEBES",
    }
    d_tmp = df_dept.copy()
    d_tmp["block"] = d_tmp["department_id"].map(dep_map)
    piv_blocks = (
        d_tmp.pivot_table(
            index=["branch_id", "sale_date"],
            columns="block",
            values="net_sales_jul26",
            aggfunc="sum",
            fill_value=0.0,
        )
        .reset_index()
    )
    df_day = df_recon.merge(piv_blocks, on=["branch_id", "sale_date"], how="inner")

    # 2A. Deflactor mensual de S en 2025 y verificación 2026
    s_2025_2026 = df_recon[(df_recon["branch_id"] == "S") & (df_recon["year_number"] >= 2025)].copy()
    s_monthly = (
        s_2025_2026.groupby("year_month")
        .agg(
            days=("sale_date", "count"),
            orig_sum=("original_sale", "sum"),
            recon_sum=("recon_sale", "sum"),
        )
        .reset_index()
    )
    s_monthly["deflator_S"] = s_monthly["orig_sum"] / s_monthly["recon_sum"]
    s_monthly["deflator_S_ma3"] = s_monthly["deflator_S"].rolling(3, center=True, min_periods=1).mean()
    s_monthly["mape_raw_vs_orig_%"] = (
        s_2025_2026.groupby("year_month")
        .apply(lambda g: 100.0 * np.mean(np.abs(g["original_sale"] - g["recon_sale"]) / g["original_sale"]), include_groups=False)
        .values
    )

    print("\n--- 2A. Deflactor mensual observado en matriz S (2025–2026) ---")
    print(
        s_monthly.assign(
            orig_sum=lambda x: x["orig_sum"].round(2),
            recon_sum=lambda x: x["recon_sum"].round(2),
            deflator_S=lambda x: x["deflator_S"].round(4),
            deflator_S_ma3=lambda x: x["deflator_S_ma3"].round(4),
            mape_raw_vs_orig=lambda x: x["mape_raw_vs_orig_%"].round(2),
        )[["year_month", "days", "orig_sum", "recon_sum", "deflator_S", "deflator_S_ma3", "mape_raw_vs_orig"]]
        .to_string(index=False)
    )

    # 2B. Deflactor departamental regularizado (2021-Q1 a 2025-Q4)
    df_21_25 = df_day[df_day["year_number"].between(2021, 2025)].copy()
    defl_q, fit_meta = fit_tikhonov_department_deflator(df_21_25, period_col="year_quarter")
    print(
        f"\n--- 2B. Deflactor por bloque departamental (Tikhonov, "
        f"{fit_meta['n_obs_clean']}/{fit_meta['n_obs_total']} días limpios) ---"
    )
    print(defl_q.round(4).to_string(index=False))

    # Calcular inflación acumulada 2021-Q1 -> 2025-Q4 por bloque
    print("\nInflación acumulada implícita (2021-Q1 -> 2025-Q4) por bloque departamental:")
    for col in ["GENERICO", "PATENTE", "PERFUMERIA", "REBOTICA_BEBES", "AGREGADO"]:
        inf_21_25 = 100.0 * (defl_q[col].iloc[-1] / defl_q[col].iloc[0] - 1.0)
        inf_21_22 = 100.0 * (defl_q.loc[defl_q["year_quarter"] == "2022-Q4", col].values[0] / defl_q[col].iloc[0] - 1.0)
        print(f"  {col:<16}: 2021-Q1->2022-Q4 = +{inf_21_22:5.2f}% | 2021-Q1->2025-Q4 = +{inf_21_25:5.2f}%")

    # 2C. BACKTEST OUT-OF-SAMPLE EN 2024 (enmascarando C y Y en 2024)
    print("\n--- 2C. BACKTEST OUT-OF-SAMPLE 2024 (enmascarando C y Y; solo se observa S en 2024) ---")
    # Entrenamiento permitido: todo <= 2023 de las 3 sucursales + 2024 SOLO de S
    train_24 = df_day[(df_day["year_number"] <= 2023) | (df_day["branch_id"] == "S")].copy()
    train_24 = train_24[train_24["year_number"] <= 2024].copy()
    test_24 = df_day[(df_day["year_number"] == 2024) & (df_day["branch_id"].isin(["C", "Y"]))].copy()

    # Deflactor mensual de S en 2024 (suavizado 3 meses y directo)
    s_24_m = (
        train_24[(train_24["branch_id"] == "S") & (train_24["year_number"] == 2024)]
        .groupby("year_month")
        .apply(lambda g: g["original_sale"].sum() / g["recon_sale"].sum(), include_groups=False)
    )
    s_24_m_ma3 = s_24_m.rolling(3, center=True, min_periods=1).mean()

    # Factor relativo de escala (gamma_b / gamma_S) calibrado SOLO en 2023 (sin fuga de datos!)
    ratio_23 = (
        train_24[train_24["year_number"] == 2023]
        .groupby("branch_id")
        .apply(lambda g: g["original_sale"].sum() / g["recon_sale"].sum(), include_groups=False)
    )
    rel_scale = {b: ratio_23[b] / ratio_23["S"] for b in ("C", "Y")}
    print(
        f"Factor relativo de escala calibrado en 2023 (sin fuga): "
        f"gamma_C/gamma_S = {rel_scale['C']:.4f} | gamma_Y/gamma_S = {rel_scale['Y']:.4f}"
    )

    # Deflactor departamental entrenado solo con train_24 (S en 2024 + todas <=2023)
    defl_dept_24, _ = fit_tikhonov_department_deflator(train_24, period_col="year_quarter")
    defl_dept_map = defl_dept_24.set_index("year_quarter")

    blocks = ["GENERICO", "PATENTE", "PERFUMERIA", "REBOTICA_BEBES"]
    test_24["pred_M0_pos_raw"] = test_24["recon_sale"]
    test_24["pred_M1_defl_S_mes"] = test_24["recon_sale"] * test_24["year_month"].map(s_24_m)
    test_24["pred_M1b_defl_S_ma3"] = test_24["recon_sale"] * test_24["year_month"].map(s_24_m_ma3)
    test_24["pred_M2_defl_S_rel_scale"] = (
        test_24["recon_sale"]
        * test_24["year_month"].map(s_24_m_ma3)
        * test_24["branch_id"].map(rel_scale)
    )
    pred_m3 = np.zeros(len(test_24))
    for i, row in enumerate(test_24.itertuples()):
        w = defl_dept_map.loc[row.year_quarter, blocks].values
        x_b = np.array([getattr(row, bl) for bl in blocks])
        pred_m3[i] = float(np.dot(w, x_b))
    test_24["pred_M3_dept_tikhonov"] = pred_m3

    bt_rows = []
    models = [
        ("M0: POS sin deflactar (Jul-2026)", "pred_M0_pos_raw"),
        ("M1: Deflactor mensual directo de S", "pred_M1_defl_S_mes"),
        ("M1b: Deflactor mensual suavizado S (MA3)", "pred_M1b_defl_S_ma3"),
        ("M2: Deflactor S (MA3) * escala relativa 2023", "pred_M2_defl_S_rel_scale"),
        ("M3: Deflactor departamental Tikhonov (mix propio)", "pred_M3_dept_tikhonov"),
    ]
    for br in ("C", "Y"):
        sub_b = test_24[test_24["branch_id"] == br]
        m_sub = sub_b.groupby("year_month")[["original_sale"] + [c for _, c in models]].sum()
        for label, col in models:
            daily_mape = 100.0 * np.mean(np.abs(sub_b["original_sale"] - sub_b[col]) / sub_b["original_sale"])
            daily_rmse = float(np.sqrt(np.mean((sub_b["original_sale"] - sub_b[col]) ** 2)))
            monthly_mape = 100.0 * np.mean(np.abs(m_sub["original_sale"] - m_sub[col]) / m_sub["original_sale"])
            annual_bias = 100.0 * (sub_b[col].sum() / sub_b["original_sale"].sum() - 1.0)
            bt_rows.append(
                {
                    "sucursal": br,
                    "modelo": label,
                    "MAPE_diario_%": round(daily_mape, 2),
                    "MAPE_mensual_%": round(monthly_mape, 2),
                    "RMSE_diario_MXN": round(daily_rmse, 2),
                    "Sesgo_anual_%": round(annual_bias, 2),
                }
            )
    bt_df = pd.DataFrame(bt_rows)
    print(bt_df.to_string(index=False))

    # Gráfica 2: Deflactor implícito por sucursal + por departamento (Tikhonov)
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(14, 5.0))

    q_br = (
        df_recon[df_recon["year_number"] <= 2025]
        .groupby(["year_quarter", "branch_id"])
        .apply(lambda g: g["original_sale"].sum() / g["recon_sale"].sum(), include_groups=False)
        .unstack()
    )
    for br, col, mk in [("S", "#1f77b4", "o"), ("C", "#ff7f0e", "s"), ("Y", "#2ca02c", "^")]:
        ax1.plot(q_br.index, q_br[br], marker=mk, linewidth=2, label=f"Sucursal {br}", color=col)
    ax1.axhline(1.0, color="gray", linestyle="--", linewidth=1, label="Paridad Jul-2026 (1.00)")
    ax1.set_title("Deflactor Implícito Trimestral por Sucursal (Nominal / Jul-2026)", fontsize=10.5, fontweight="bold")
    ax1.set_ylabel("Índice de Precios Implícito (Base Jul-2026 ≈ 1.0)")
    ax1.tick_params(axis="x", rotation=45, labelsize=8)
    ax1.grid(alpha=0.25)
    ax1.legend(fontsize=8.5)

    for col_name, clr in [
        ("GENERICO", "#1f77b4"),
        ("PATENTE", "#2ca02c"),
        ("PERFUMERIA", "#ff7f0e"),
        ("REBOTICA_BEBES", "#d62728"),
        ("AGREGADO", "#222222"),
    ]:
        ls = "--" if col_name == "AGREGADO" else "-"
        lw = 2.4 if col_name in ("GENERICO", "AGREGADO") else 1.8
        ax2.plot(defl_q["year_quarter"], defl_q[col_name], label=col_name, color=clr, linestyle=ls, linewidth=lw)
    ax2.axhline(1.0, color="gray", linestyle=":", linewidth=1)
    ax2.set_title("Deflactor por Bloque Departamental (Inversa Tikhonov)", fontsize=10.5, fontweight="bold")
    ax2.set_ylabel("Deflactor Estimado π(t, d)")
    ax2.tick_params(axis="x", rotation=45, labelsize=8)
    ax2.grid(alpha=0.25)
    ax2.legend(fontsize=8.5)

    fig.suptitle("EURUS 2.0 | Análisis Econométrico de Índices de Precios (2021–2025)", fontsize=12, fontweight="bold")
    plt.tight_layout()
    plt.savefig(FIG_DIR / "02_deflator_comparison.png", dpi=150)
    plt.close(fig)


# =============================================================================
# EXPERIMENTO 3: IMPUTACIÓN DE LA BRECHA DE Y (2022-06-25 A 2022-10-31, 129 DÍAS)
# =============================================================================
def fit_predict_gap_models(
    panel: pd.DataFrame,
    gap_start: pd.Timestamp,
    gap_end: pd.Timestamp,
    train_window_days: int = 365,
) -> pd.DataFrame:
    """
    Entrena modelos G0, G1_S, G1_SC y G2 usando SOLO días observados fuera del
    bloque [gap_start, gap_end] (dentro de +/- train_window_days alrededor de la brecha)
    y predice los días operativos dentro del bloque.
    """
    win_start = gap_start - pd.Timedelta(days=train_window_days)
    win_end = gap_end + pd.Timedelta(days=train_window_days)

    sub = panel[(panel["sale_date"] >= win_start) & (panel["sale_date"] <= win_end)].copy()
    sub["t_norm"] = (sub["sale_date"] - gap_start).dt.days / 365.0

    in_gap = (sub["sale_date"] >= gap_start) & (sub["sale_date"] <= gap_end)
    train = sub[(~in_gap) & sub["sale_Y"].notna() & sub["sale_S"].notna() & sub["sale_C"].notna()].copy()
    pred_df = sub[in_gap & sub["sale_S"].notna()].copy()

    # G0: Interpolación lineal por día de la semana (univariado: sin S ni C)
    # Promedio pre-brecha (30d) y post-brecha (30d) interpolado linealmente * factor dow
    pre_30 = train[train["sale_date"] < gap_start].tail(30)["sale_Y"].mean()
    post_30 = train[train["sale_date"] > gap_end].head(30)["sale_Y"].mean()
    dow_factor = train.groupby("iso_day_of_week")["sale_Y"].mean() / train["sale_Y"].mean()
    gap_len = max((gap_end - gap_start).days, 1)
    alpha = (pred_df["sale_date"] - gap_start).dt.days / gap_len
    pred_df["pred_G0_univariado"] = (pre_30 * (1.0 - alpha) + post_30 * alpha) * pred_df["iso_day_of_week"].map(dow_factor)

    # Dummies de día de semana (base = Lunes = 1)
    def build_X(df_in: pd.DataFrame, cols: list[str]) -> pd.DataFrame:
        X = df_in[cols].copy()
        for dow in range(2, 8):
            X[f"dow_{dow}"] = (df_in["iso_day_of_week"] == dow).astype(float)
        return sm.add_constant(X, has_constant="add")

    train["log_Y"] = np.log(train["sale_Y"])
    train["log_S"] = np.log(train["sale_S"])
    train["log_C"] = np.log(train["sale_C"])
    pred_df["log_S"] = np.log(pred_df["sale_S"])
    pred_df["log_C"] = np.log(pred_df["sale_C"].fillna(train["sale_C"].median()))

    # G1a: Control sintético log-lineal con donante S + dow + tendencia lineal suave
    X_tr_s = build_X(train, ["log_S", "t_norm"])
    X_pr_s = build_X(pred_df, ["log_S", "t_norm"])
    ols_s = sm.OLS(train["log_Y"], X_tr_s).fit()
    smearing_s = np.mean(np.exp(ols_s.resid))  # Duan smearing estimator (corrección sesgo log-normal)
    pred_df["pred_G1a_synth_S"] = np.exp(ols_s.predict(X_pr_s)) * smearing_s

    # G1b: Control sintético log-lineal con donantes S + C + dow + tendencia
    X_tr_sc = build_X(train, ["log_S", "log_C", "t_norm"])
    X_pr_sc = build_X(pred_df, ["log_S", "log_C", "t_norm"])
    ols_sc = sm.OLS(train["log_Y"], X_tr_sc).fit()
    smearing_sc = np.mean(np.exp(ols_sc.resid))
    pred_df["pred_G1b_synth_SC"] = np.exp(ols_sc.predict(X_pr_sc)) * smearing_sc
    pred_df["resid_std_G1b"] = float(np.std(ols_sc.resid, ddof=X_tr_sc.shape[1]))

    # G2: Razón estructural Y/S anclada en ambas fronteras (30d pre y 30d post) * factor relativo dow
    train["ratio_YS"] = train["sale_Y"] / train["sale_S"]
    r_pre = train[train["sale_date"] < gap_start].tail(45)["ratio_YS"].median()
    r_post = train[train["sale_date"] > gap_end].head(45)["ratio_YS"].median()
    dow_rel = train.groupby("iso_day_of_week")["ratio_YS"].median() / train["ratio_YS"].median()
    pred_df["pred_G2_ratio_bridge"] = (
        (r_pre * (1.0 - alpha) + r_post * alpha)
        * pred_df["iso_day_of_week"].map(dow_rel)
        * pred_df["sale_S"]
    )

    return pred_df


def run_experiment_3_branch_y_gap(df_unified: pd.DataFrame) -> None:
    print("\n" + "=" * 88)
    print("EXPERIMENTO 3: BACKTESTING DE IMPUTACIÓN PARA LA BRECHA DE SUCURSAL Y (129 DÍAS)")
    print("=" * 88)

    # Pivote diario de ventas originales (S, C, Y) en 2022–2024
    orig = df_unified[df_unified["year_number"].between(2022, 2024)].copy()
    panel = (
        orig.pivot_table(
            index=["sale_date", "year_number", "year_month", "iso_day_of_week"],
            columns="branch_id",
            values="original_sale",
            aggfunc="first",
        )
        .reset_index()
        .rename(columns={"S": "sale_S", "C": "sale_C", "Y": "sale_Y"})
        .sort_values("sale_date")
    )

    # 3 bloques artificiales de 129 días observados en Y para backtesting riguroso
    fake_gaps = [
        ("Bloque 1 (2023-03 a 2023-07)", pd.Timestamp("2023-03-01"), pd.Timestamp("2023-07-07")),
        ("Bloque 2 (2023-07 a 2023-11)", pd.Timestamp("2023-07-08"), pd.Timestamp("2023-11-13")),
        ("Bloque 3 (2024-02 a 2024-06)", pd.Timestamp("2024-02-01"), pd.Timestamp("2024-06-08")),
    ]
    model_cols = [
        ("G0: Interpolación lineal + dow (univariado)", "pred_G0_univariado"),
        ("G1a: Control sintético log-lineal (donante S)", "pred_G1a_synth_S"),
        ("G1b: Control sintético log-lineal (donantes S+C)", "pred_G1b_synth_SC"),
        ("G2: Puente de razón Y/S + dow", "pred_G2_ratio_bridge"),
    ]

    bt_rows = []
    for blk_name, gs, ge in fake_gaps:
        preds = fit_predict_gap_models(panel, gs, ge, train_window_days=300)
        eval_df = preds[preds["sale_Y"].notna()].copy()
        m_eval = eval_df.groupby("year_month")[["sale_Y"] + [c for _, c in model_cols]].sum()

        for label, col in model_cols:
            d_mape = 100.0 * np.mean(np.abs(eval_df["sale_Y"] - eval_df[col]) / eval_df["sale_Y"])
            m_mape = 100.0 * np.mean(np.abs(m_eval["sale_Y"] - m_eval[col]) / m_eval["sale_Y"])
            blk_err = 100.0 * (eval_df[col].sum() / eval_df["sale_Y"].sum() - 1.0)
            rmse = float(np.sqrt(np.mean((eval_df["sale_Y"] - eval_df[col]) ** 2)))
            bt_rows.append(
                {
                    "bloque": blk_name,
                    "modelo": label,
                    "MAPE_diario_%": round(d_mape, 2),
                    "MAPE_mensual_%": round(m_mape, 2),
                    "Sesgo_bloque_%": round(blk_err, 2),
                    "RMSE_MXN": round(rmse, 2),
                }
            )

    bt_df = pd.DataFrame(bt_rows)
    print("\n--- Resultados por bloque artificial de 129 días ---")
    print(bt_df.to_string(index=False))

    print("\n--- Promedio consolidado del backtest (3 bloques x 129 días) ---")
    summary = (
        bt_df.groupby("modelo")
        .agg(
            MAPE_diario_prom=("MAPE_diario_%", "mean"),
            MAPE_mensual_prom=("MAPE_mensual_%", "mean"),
            Sesgo_abs_prom=("Sesgo_bloque_%", lambda s: np.mean(np.abs(s))),
            RMSE_prom=("RMSE_MXN", "mean"),
        )
        .round(2)
        .sort_values("MAPE_mensual_prom")
    )
    print(summary.to_string())

    # Proyección ilustrativa sobre la brecha REAL de Y (2022-06-25 a 2022-10-31)
    real_gs = pd.Timestamp("2022-06-25")
    real_ge = pd.Timestamp("2022-10-31")
    real_pred = fit_predict_gap_models(panel, real_gs, real_ge, train_window_days=240)

    # Intervalo de confianza empírico al 90% (z=1.645 en escala log) para G1b
    z90 = 1.645
    real_pred["ci_low_90"] = real_pred["pred_G1b_synth_SC"] * np.exp(-z90 * real_pred["resid_std_G1b"])
    real_pred["ci_high_90"] = real_pred["pred_G1b_synth_SC"] * np.exp(+z90 * real_pred["resid_std_G1b"])

    print("\n--- Estimación mensual comparativa sobre la BRECHA REAL de Y (Jun–Oct 2022) ---")
    m_real = (
        real_pred.groupby("year_month")
        .agg(
            dias_operativos_S=("sale_S", "count"),
            prom_diario_S=("sale_S", "mean"),
            G0_univariado_prom=("pred_G0_univariado", "mean"),
            G1a_synth_S_prom=("pred_G1a_synth_S", "mean"),
            G1b_synth_SC_prom=("pred_G1b_synth_SC", "mean"),
            G2_ratio_bridge_prom=("pred_G2_ratio_bridge", "mean"),
            total_G1b_MXN=("pred_G1b_synth_SC", "sum"),
        )
        .round(2)
    )
    print(m_real.to_string())
    print(
        f"\nTotal estimado en la brecha real de Y (129 días calendario, {len(real_pred)} días operativos en S): "
        f"G0=${real_pred['pred_G0_univariado'].sum():,.2f} | "
        f"G1a(S)=${real_pred['pred_G1a_synth_S'].sum():,.2f} | "
        f"G1b(S+C)=${real_pred['pred_G1b_synth_SC'].sum():,.2f} | "
        f"G2(Puente)=${real_pred['pred_G2_ratio_bridge'].sum():,.2f}"
    )

    # Gráfica 3: Serie semanal 2022–2023 de Y observada + brecha reconstruida + referencia S
    fig, ax = plt.subplots(figsize=(13.5, 5.2))
    p22_23 = panel[panel["sale_date"].between("2022-02-01", "2023-04-30")].copy()
    p22_23 = p22_23.merge(
        real_pred[["sale_date", "pred_G0_univariado", "pred_G1b_synth_SC", "pred_G2_ratio_bridge", "ci_low_90", "ci_high_90"]],
        on="sale_date",
        how="left",
    )
    wk = p22_23.set_index("sale_date").resample("W-MON").mean(numeric_only=True)

    ax.plot(wk.index, wk["sale_Y"], color="#1f77b4", linewidth=2.2, label="Y Observada (promedio diario semanal)")
    ax.plot(wk.index, wk["pred_G1b_synth_SC"], color="#d62728", linewidth=2.2, linestyle="-", label="Brecha Y — G1b Control Sintético (S+C)")
    ax.fill_between(wk.index, wk["ci_low_90"], wk["ci_high_90"], color="#d62728", alpha=0.18, label="Banda de confianza 90% (G1b)")
    ax.plot(wk.index, wk["pred_G2_ratio_bridge"], color="#2ca02c", linewidth=1.8, linestyle="--", label="Brecha Y — G2 Puente Y/S")
    ax.plot(wk.index, wk["pred_G0_univariado"], color="gray", linewidth=1.5, linestyle=":", label="Brecha Y — G0 Lineal Univariado (sin choques)")
    ax.plot(wk.index, 0.45 * wk["sale_S"], color="#ff7f0e", linewidth=1.3, alpha=0.75, label="Referencia: 0.45 × Sucursal S (5.ª ola Jul-2022)")

    ax.axvspan(real_gs, real_ge, color="#fff3cd", alpha=0.45, zorder=0)
    ax.set_title("EURUS 2.0 | Reconstrucción de la Brecha Real de Sucursal Y (Jun–Oct 2022)", fontsize=12, fontweight="bold")
    ax.set_ylabel("Venta Diaria Promedio Semanal (MXN)")
    ax.set_xlabel("Fecha")
    ax.grid(alpha=0.25)
    ax.legend(loc="upper left", fontsize=8.5, framealpha=0.92)
    plt.tight_layout()
    plt.savefig(FIG_DIR / "03_branch_y_gap_imputation.png", dpi=150)
    plt.close(fig)


def main() -> None:
    df_dept, df_recon, df_unified = load_data()
    run_experiment_1_anova(df_dept)
    run_experiment_2_deflator(df_dept, df_recon)
    run_experiment_3_branch_y_gap(df_unified)
    print(f"\nGráficas guardadas en: {FIG_DIR}")


if __name__ == "__main__":
    main()
