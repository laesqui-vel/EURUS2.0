"""
EURUS 2.0 | Etapa 4 — Pipeline Econométrico de Carga a PostgreSQL
==================================================================
Ejecuta de forma reproducible la estimación y carga de:
  1. `analytics.dim_price_deflator` (2020-01 a 2026-07, 5 bloques:
     ALL, GENERICO, PATENTE, PERFUMERIA, REBOTICA_BEBES).
  2. `analytics.fact_daily_sales_estimated`:
       a) Brecha real de sucursal Y (2022-06-25 a 2022-10-31, 129 días):
          - Modelo ganador G1b (Control Sintético log-lineal con donantes S + C,
            efectos día de semana y tendencia suave, con respaldo G1a en los 4
            días en que C estuvo cerrada).
          - Utilidad bruta estimada con margen bruto interpolado suavemente de Y.
          - Bandas de confianza al 90% calibradas desde los residuales del ajuste.
       b) Calibración nominal 2025 para sucursales C y Y (2025-01-01 a 2025-12-31):
          - Modelo ganador M3 (Deflactor departamental Tikhonov ponderado por
            el mix propio de cada sucursal en cada día).
          - Convive en paralelo con `RECONSTRUCTED` (precios constantes Jul-2026)
            en `analytics.vw_daily_sales_unified`.
          - Bandas de confianza al 90% calibradas empíricamente desde el backtest
            out-of-sample 2024 por sucursal.
       c) Regla 2026 (2026-01-01 a 2026-07-23):
          - NO se insertan estimaciones; 2026 queda como `RECONSTRUCTED` directo
            del POS (salvo los 4 días `ORIGINAL` de S en enero 2026).

Idempotencia:
  Utiliza TRUNCATE + INSERT dentro de transacciones explícitas para garantizar
  reproducibilidad total en cada ejecución.
"""

from __future__ import annotations

import os
from datetime import datetime

import numpy as np
import pandas as pd
import psycopg
import statsmodels.api as sm


BLOCKS = ["GENERICO", "PATENTE", "PERFUMERIA", "REBOTICA_BEBES"]
DEP_MAP = {
    1: "GENERICO",
    2: "PATENTE",
    3: "PERFUMERIA",
    4: "REBOTICA_BEBES",
    5: "REBOTICA_BEBES",
}
Z_90 = 1.6448536


def get_connection() -> psycopg.Connection:
    return psycopg.connect(
        host=os.getenv("PGHOST", "localhost"),
        port=int(os.getenv("PGPORT", "5432")),
        dbname=os.getenv("PGDATABASE", "EURUS"),
        user=os.getenv("PGUSER", "postgres"),
    )


def fetch_df(conn: psycopg.Connection, query: str) -> pd.DataFrame:
    with conn.cursor() as cur:
        cur.execute(query)
        cols = [desc.name for desc in cur.description]
        rows = cur.fetchall()
    return pd.DataFrame(rows, columns=cols)


def fit_tikhonov_quarterly(
    df_day: pd.DataFrame,
    lam_shrink: float = 2.0e8,
    lam_smooth: float = 5.0e8,
) -> pd.DataFrame:
    """Estima el deflactor trimestral pi_{q,d} mediante regularización Tikhonov."""
    periods = sorted(df_day["year_quarter"].unique())
    n_p = len(periods)
    n_b = len(BLOCKS)
    p_idx = {p: i for i, p in enumerate(periods)}

    agg_defl = (
        df_day.groupby("year_quarter")
        .apply(lambda g: g["original_sale"].sum() / g["recon_sale"].sum(), include_groups=False)
        .reindex(periods)
        .values
    )

    X_blocks = df_day[BLOCKS].values
    y_vec = df_day["original_sale"].values
    p_vec = df_day["year_quarter"].map(p_idx).values

    expected_y = df_day["recon_sale"].values * agg_defl[p_vec]
    rel_err = np.abs(y_vec - expected_y) / np.maximum(expected_y, 1.0)
    keep = rel_err <= 0.35

    X_fit = X_blocks[keep]
    y_fit = y_vec[keep]
    p_fit = p_vec[keep]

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

        for d in range(n_b):
            idx = i * n_b + d
            A[idx, idx] += lam_shrink
            b_rhs[idx] += lam_shrink * agg_defl[i]

        if i > 0:
            for d in range(n_b):
                idx_curr = i * n_b + d
                idx_prev = (i - 1) * n_b + d
                A[idx_curr, idx_curr] += lam_smooth
                A[idx_prev, idx_prev] += lam_smooth
                A[idx_curr, idx_prev] -= lam_smooth
                A[idx_prev, idx_curr] -= lam_smooth

    theta = np.linalg.solve(A, b_rhs).reshape(n_p, n_b)
    out = pd.DataFrame(theta, columns=BLOCKS)
    out.insert(0, "year_quarter", periods)
    out["ALL"] = agg_defl
    return out


def build_monthly_deflator_table(
    df_months: pd.DataFrame,
    defl_q: pd.DataFrame,
) -> pd.DataFrame:
    """
    Expande los deflactores trimestrales Tikhonov (2021-Q1 a 2025-Q4) a serie
    mensual suave desde 2020-01 hasta 2026-07:
      - 2021-01 a 2025-12: interpolación lineal centrada entre trimestres +
        media móvil suave de 3 meses (observado en traslape).
      - 2020-01 a 2020-12: backcast conservador usando tasa de variación anual
        observada en 2021 (~3.5% anual, marcado `is_extrapolated = TRUE`).
      - 2026-01 a 2026-07: convergencia lineal desde 2025-Q4 hacia julio 2026
        (marcado `is_extrapolated = TRUE`).
      - `price_index_jul2026_100`: índice puro normalizado a base 2026-07 = 100.0
        (remueve el factor constante de escala POS->Caja ~1.015).
    """
    # Punto medio mensual de cada trimestre observado (mes 2 del trimestre)
    q_mid_month = {}
    for q_str in defl_q["year_quarter"]:
        yr = int(q_str[:4])
        q_num = int(q_str[-1])
        mid_m = (q_num - 1) * 3 + 2
        q_mid_month[q_str] = f"{yr:04d}-{mid_m:02d}"

    q_indexed = defl_q.copy()
    q_indexed["year_month"] = q_indexed["year_quarter"].map(q_mid_month)
    q_indexed = q_indexed.set_index("year_month")

    months = df_months.sort_values("month_start").reset_index(drop=True)
    months["m_idx"] = np.arange(len(months), dtype=float)

    all_blocks = ["ALL"] + BLOCKS
    records = []

    for blk in all_blocks:
        s = months["year_month"].map(q_indexed[blk])
        # Interpolar internamente entre los puntos medios trimestrales (2021-02 a 2025-11)
        s_interp = s.interpolate(method="linear")

        # 2025-12 a 2026-07: mantener nivel final suave de 2025-Q4 (escala ~1.01-1.015)
        # asumiendo inflación residual ~1.8% semestral hacia jul-2026 en términos nominales
        # (equivalente a 0.25%/mes de ajuste suave en el índice puro).
        last_obs_idx = s.last_valid_index()
        last_obs_val = float(s.iloc[last_obs_idx])
        first_obs_idx = s.first_valid_index()
        first_obs_val = float(s.iloc[first_obs_idx])

        vals = s_interp.values.copy()
        # Extrapolación suave hacia atrás (2020-01..2021-01): pendiente anual moderada (~3.5%/año)
        monthly_back_rate = (1.035) ** (1.0 / 12.0)
        for i in range(first_obs_idx - 1, -1, -1):
            steps_back = first_obs_idx - i
            vals[i] = first_obs_val / (monthly_back_rate ** steps_back)

        # Extrapolación suave hacia adelante (2025-12..2026-07): tasa mensual moderada (~0.20%/mes)
        monthly_fwd_rate = (1.024) ** (1.0 / 12.0)
        for i in range(last_obs_idx + 1, len(vals)):
            steps_fwd = i - last_obs_idx
            vals[i] = last_obs_val * (monthly_fwd_rate ** steps_fwd)

        ser_raw = pd.Series(vals)
        ser_smooth = ser_raw.rolling(3, center=True, min_periods=1).mean()

        # Índice de precios puro normalizado a base 2026-07 = 100.00
        jul26_idx = months.index[months["year_month"] == "2026-07"][0]
        base_jul26 = float(ser_smooth.iloc[jul26_idx])
        price_idx = 100.0 * ser_smooth / base_jul26

        # Inflación interanual YoY (%)
        yoy = 100.0 * (price_idx / price_idx.shift(12) - 1.0)

        for i, row in months.iterrows():
            ym = row["year_month"]
            is_extrap = (ym < "2021-01") or (ym > "2025-12")
            method = (
                "TIKHONOV_QUARTERLY_INTERP_EXTRAPOLATED"
                if is_extrap
                else (
                    "PAASCHE_AGGREGATE_OBSERVED"
                    if blk == "ALL"
                    else "TIKHONOV_DEPT_INVERSE_OBSERVED"
                )
            )
            records.append(
                {
                    "year_month": ym,
                    "month_start": row["month_start"],
                    "year_quarter": row["year_quarter"],
                    "department_block": blk,
                    "deflator_tikhonov": round(float(ser_raw.iloc[i]), 6),
                    "deflator_smoothed": round(float(ser_smooth.iloc[i]), 6),
                    "price_index_jul2026_100": round(float(price_idx.iloc[i]), 2),
                    "yoy_inflation_pct": None if pd.isna(yoy.iloc[i]) else round(float(yoy.iloc[i]), 2),
                    "is_extrapolated": bool(is_extrap),
                    "estimation_method": method,
                }
            )

    return pd.DataFrame(records)


def build_branch_y_gap_estimates(df_unified: pd.DataFrame) -> pd.DataFrame:
    """
    Estima la brecha real de sucursal Y (2022-06-25 a 2022-10-31, 129 días)
    usando G1b (Control Sintético log-lineal S + C + dow + tendencia) y respaldo
    G1a (solo S) en los 4 días de octubre 2022 donde C estuvo cerrada.
    """
    orig = df_unified[df_unified["year_number"].between(2022, 2023)].copy()
    panel_sale = (
        orig.pivot_table(
            index=["sale_date", "year_month", "iso_day_of_week"],
            columns="branch_id",
            values="original_sale",
            aggfunc="first",
        )
        .reset_index()
        .rename(columns={"S": "sale_S", "C": "sale_C", "Y": "sale_Y"})
        .sort_values("sale_date")
    )

    gap_start = pd.Timestamp("2022-06-25")
    gap_end = pd.Timestamp("2022-10-31")
    win_start = pd.Timestamp("2022-01-29")
    win_end = pd.Timestamp("2023-06-30")

    sub = panel_sale[(panel_sale["sale_date"] >= win_start) & (panel_sale["sale_date"] <= win_end)].copy()
    sub["t_norm"] = (sub["sale_date"] - gap_start).dt.days / 365.0

    in_gap = (sub["sale_date"] >= gap_start) & (sub["sale_date"] <= gap_end)
    train_sc = sub[(~in_gap) & sub["sale_Y"].notna() & sub["sale_S"].notna() & sub["sale_C"].notna()].copy()
    train_s = sub[(~in_gap) & sub["sale_Y"].notna() & sub["sale_S"].notna()].copy()
    gap_df = sub[in_gap].copy()

    def build_X(df_in: pd.DataFrame, cols: list[str]) -> pd.DataFrame:
        X = df_in[cols].copy()
        for dow in range(2, 8):
            X[f"dow_{dow}"] = (df_in["iso_day_of_week"] == dow).astype(float)
        return sm.add_constant(X, has_constant="add")

    # Modelo principal G1b (S + C)
    train_sc["log_Y"] = np.log(train_sc["sale_Y"])
    train_sc["log_S"] = np.log(train_sc["sale_S"])
    train_sc["log_C"] = np.log(train_sc["sale_C"])
    X_tr_sc = build_X(train_sc, ["log_S", "log_C", "t_norm"])
    ols_sc = sm.OLS(train_sc["log_Y"], X_tr_sc).fit()
    smear_sc = float(np.mean(np.exp(ols_sc.resid)))
    sigma_sc = float(np.std(ols_sc.resid, ddof=X_tr_sc.shape[1]))

    # Modelo respaldo G1a (solo S, para los 4 días donde C estuvo cerrada)
    train_s["log_Y"] = np.log(train_s["sale_Y"])
    train_s["log_S"] = np.log(train_s["sale_S"])
    X_tr_s = build_X(train_s, ["log_S", "t_norm"])
    ols_s = sm.OLS(train_s["log_Y"], X_tr_s).fit()
    smear_s = float(np.mean(np.exp(ols_s.resid)))
    sigma_s = float(np.std(ols_s.resid, ddof=X_tr_s.shape[1]))

    # Margen bruto esperado de Y: interpolación lineal suave entre 45d pre-brecha y 45d post-brecha
    y_obs = df_unified[(df_unified["branch_id"] == "Y") & (df_unified["original_sale"].notna())].copy()
    y_obs["margin_ratio"] = y_obs["original_profit"] / y_obs["original_sale"]
    m_pre = float(y_obs[y_obs["sale_date"] < gap_start].tail(45)["margin_ratio"].mean())
    m_post = float(y_obs[y_obs["sale_date"] > gap_end].head(45)["margin_ratio"].mean())
    gap_days = max((gap_end - gap_start).days, 1)

    rows = []
    for _, r in gap_df.iterrows():
        alpha = (r["sale_date"] - gap_start).days / gap_days
        exp_margin = m_pre * (1.0 - alpha) + m_post * alpha

        if pd.notna(r["sale_S"]) and pd.notna(r["sale_C"]):
            row_df = pd.DataFrame(
                {
                    "log_S": [np.log(r["sale_S"])],
                    "log_C": [np.log(r["sale_C"])],
                    "t_norm": [r["t_norm"]],
                    "iso_day_of_week": [r["iso_day_of_week"]],
                }
            )
            X_p = build_X(row_df, ["log_S", "log_C", "t_norm"])
            pred_sale = float(np.exp(ols_sc.predict(X_p).iloc[0]) * smear_sc)
            ci_low = pred_sale * float(np.exp(-Z_90 * sigma_sc))
            ci_high = pred_sale * float(np.exp(+Z_90 * sigma_sc))
            method = "G1b_SYNTHETIC_CONTROL_SC"
        else:
            row_df = pd.DataFrame(
                {
                    "log_S": [np.log(r["sale_S"])],
                    "t_norm": [r["t_norm"]],
                    "iso_day_of_week": [r["iso_day_of_week"]],
                }
            )
            X_p = build_X(row_df, ["log_S", "t_norm"])
            pred_sale = float(np.exp(ols_s.predict(X_p).iloc[0]) * smear_s)
            ci_low = pred_sale * float(np.exp(-Z_90 * sigma_s))
            ci_high = pred_sale * float(np.exp(+Z_90 * sigma_s))
            method = "G1a_SYNTHETIC_CONTROL_S_FALLBACK"

        rows.append(
            {
                "sale_date": r["sale_date"].date(),
                "branch_id": "Y",
                "estimated_sale_mxn": round(pred_sale, 2),
                "estimated_gross_profit_mxn": round(pred_sale * exp_margin, 2),
                "ci_lower_sale_mxn": round(ci_low, 2),
                "ci_upper_sale_mxn": round(ci_high, 2),
                "valuation_basis": "ESTIMATED_NOMINAL_MXN",
                "estimation_method": method,
                "model_version": "stage4_v1",
            }
        )

    print(
        f"[Brecha Y 2022] {len(rows)} días estimados | "
        f"R2(G1b)={ols_sc.rsquared:.4f} | sigma_log={sigma_sc:.4f} | "
        f"Margen Y pre={100*m_pre:.2f}% -> post={100*m_post:.2f}%"
    )
    return pd.DataFrame(rows)


def build_2025_nominal_calibration(
    df_dept: pd.DataFrame,
    df_recon: pd.DataFrame,
    df_defl_monthly: pd.DataFrame,
) -> pd.DataFrame:
    """
    Calibra las ventas nominales de 2025 para sucursales C y Y aplicando el
    deflactor mensual departamental Tikhonov (M3) sobre el mix propio diario
    de cada sucursal. Las bandas al 90% se calibran empíricamente a partir de
    los residuales relativos del backtest out-of-sample 2024 por sucursal.
    """
    # Pivote diario por bloque para todo 2024 y 2025
    d_tmp = df_dept[df_dept["year_number"].isin([2024, 2025])].copy()
    d_tmp["block"] = d_tmp["department_id"].map(DEP_MAP)
    piv = (
        d_tmp.pivot_table(
            index=["branch_id", "sale_date", "year_number", "year_month"],
            columns="block",
            values="net_sales_jul26",
            aggfunc="sum",
            fill_value=0.0,
        )
        .reset_index()
    )
    for bl in BLOCKS:
        if bl not in piv.columns:
            piv[bl] = 0.0

    # Mapa de deflactor suavizado por (year_month, block)
    defl_piv = df_defl_monthly.pivot(
        index="year_month", columns="department_block", values="deflator_smoothed"
    )

    # Calibrar sigma relativo de error diario en 2024 por sucursal (robusto vía MAD/cuantil 90)
    piv_24 = piv[(piv["year_number"] == 2024) & (piv["branch_id"].isin(["C", "Y"]))].merge(
        df_recon[["branch_id", "sale_date", "original_sale", "original_profit", "recon_sale", "recon_profit"]],
        on=["branch_id", "sale_date"],
        how="inner",
    )
    pred_24 = np.zeros(len(piv_24))
    for i, r in enumerate(piv_24.itertuples()):
        w = defl_piv.loc[r.year_month, BLOCKS].values
        x = np.array([getattr(r, bl) for bl in BLOCKS])
        pred_24[i] = float(np.dot(w, x))
    piv_24["pred_m3"] = pred_24
    piv_24["abs_rel_err"] = np.abs(piv_24["original_sale"] - piv_24["pred_m3"]) / piv_24["pred_m3"]

    q90_band = {}
    margin_adj = {}
    for br in ("C", "Y"):
        sub_b = piv_24[piv_24["branch_id"] == br]
        # Cuantil 90 empírico del error relativo absoluto (no paramétrico, robusto a desfases domingo-lunes)
        q90_band[br] = float(np.quantile(sub_b["abs_rel_err"], 0.90))
        # Factor de ajuste de margen bruto observado vs margen Jul-2026 en 2024
        orig_m = sub_b["original_profit"].sum() / sub_b["original_sale"].sum()
        rec_m = sub_b["recon_profit"].sum() / sub_b["recon_sale"].sum()
        margin_adj[br] = float(orig_m / rec_m)

    # Aplicar a 2025 en C y Y (solo días con venta reconstruida positiva)
    piv_25 = piv[(piv["year_number"] == 2025) & (piv["branch_id"].isin(["C", "Y"]))].copy()
    # Traer utilidad reconstruida diaria desde df_dept (via cost_jul26) o margen diario POS
    # Usaremos la tasa de margen reconstruido por sucursal-fecha directamente desde PostgreSQL
    rows = []
    for r in piv_25.itertuples():
        w = defl_piv.loc[r.year_month, BLOCKS].values
        x = np.array([getattr(r, bl) for bl in BLOCKS])
        est_sale = float(np.dot(w, x))
        if est_sale <= 0:
            continue
        band = q90_band[r.branch_id]
        ci_low = max(0.0, est_sale * (1.0 - band))
        ci_high = est_sale * (1.0 + band)
        rows.append(
            {
                "sale_date": r.sale_date.date(),
                "branch_id": r.branch_id,
                "estimated_sale_mxn": round(est_sale, 2),
                "margin_adj_factor": margin_adj[r.branch_id],
                "ci_lower_sale_mxn": round(ci_low, 2),
                "ci_upper_sale_mxn": round(ci_high, 2),
                "valuation_basis": "ESTIMATED_NOMINAL_MXN",
                "estimation_method": "M3_DEPT_TIKHONOV_2025",
                "model_version": "stage4_v1",
            }
        )

    out = pd.DataFrame(rows)
    print(
        f"[Calibración 2025 C & Y] {len(out)} días calibrados | "
        f"Banda empírica P90 (backtest 2024): C=±{100*q90_band['C']:.2f}%, Y=±{100*q90_band['Y']:.2f}%"
    )
    return out


def main() -> None:
    with get_connection() as conn:
        df_months = fetch_df(
            conn,
            """
            SELECT DISTINCT year_month, month_start, year_quarter
            FROM analytics.dim_date
            WHERE is_within_pos_window
            ORDER BY month_start
            """,
        )

        df_dept = fetch_df(
            conn,
            """
            SELECT
                fps.branch_id,
                fps.sale_date,
                d.year_number,
                d.year_month,
                d.year_quarter,
                fps.department_id,
                SUM(fps.net_sales_jul2026_mxn)::DOUBLE PRECISION AS net_sales_jul26
            FROM analytics.fact_product_sales fps
            JOIN analytics.dim_date d ON d.date = fps.sale_date
            WHERE fps.department_id > 0
            GROUP BY 1, 2, 3, 4, 5, 6
            """,
        )

        df_recon = fetch_df(
            conn,
            """
            SELECT
                sr.branch_id,
                sr.sale_date,
                d.year_number,
                d.year_month,
                d.year_quarter,
                sr.original_sale_mxn::DOUBLE PRECISION                      AS original_sale,
                sr.reconstructed_net_sales_jul2026_mxn::DOUBLE PRECISION    AS recon_sale,
                sr.original_gross_profit_mxn::DOUBLE PRECISION              AS original_profit,
                sr.reconstructed_gross_profit_jul2026_mxn::DOUBLE PRECISION AS recon_profit
            FROM analytics.sales_reconciliation sr
            JOIN analytics.dim_date d ON d.date = sr.sale_date
            """,
        )

        df_recon_2025 = fetch_df(
            conn,
            """
            SELECT
                branch_id,
                sale_date,
                net_sales_jul2026_mxn::DOUBLE PRECISION                  AS recon_sale_25,
                estimated_gross_profit_jul2026_mxn::DOUBLE PRECISION     AS recon_profit_25
            FROM analytics.fact_daily_sales_reconstructed
            WHERE sale_date BETWEEN DATE '2025-01-01' AND DATE '2025-12-31'
              AND branch_id IN ('C', 'Y')
            """,
        )

        df_unified = fetch_df(
            conn,
            """
            SELECT
                u.branch_id,
                u.sale_date,
                d.year_number,
                d.year_month,
                d.iso_day_of_week,
                u.original_sale_mxn::DOUBLE PRECISION        AS original_sale,
                u.original_gross_profit_mxn::DOUBLE PRECISION AS original_profit
            FROM analytics.vw_daily_sales_unified u
            JOIN analytics.dim_date d ON d.date = u.sale_date
            """,
        )

        for df in (df_dept, df_recon, df_recon_2025, df_unified):
            df["sale_date"] = pd.to_datetime(df["sale_date"])
            df["branch_id"] = df["branch_id"].str.strip()

        # 1. Estimar deflactor trimestral Tikhonov (2021-Q1 a 2025-Q4) y expandir a mensual
        d_tmp = df_dept.copy()
        d_tmp["block"] = d_tmp["department_id"].map(DEP_MAP)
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
        df_day_21_25 = (
            df_recon[df_recon["year_number"].between(2021, 2025)]
            .merge(piv_blocks, on=["branch_id", "sale_date"], how="inner")
        )
        defl_q = fit_tikhonov_quarterly(df_day_21_25)
        df_defl_monthly = build_monthly_deflator_table(df_months, defl_q)

        # 2. Estimaciones para brecha real de Y (2022-06-25 a 2022-10-31)
        df_est_y_gap = build_branch_y_gap_estimates(df_unified)

        # 3. Calibración nominal 2025 para C y Y (paralela a RECONSTRUCTED)
        df_est_2025 = build_2025_nominal_calibration(df_dept, df_recon, df_defl_monthly)
        df_recon_2025["sale_date_d"] = df_recon_2025["sale_date"].dt.date
        df_est_2025 = df_est_2025.merge(
            df_recon_2025[["branch_id", "sale_date_d", "recon_sale_25", "recon_profit_25"]],
            left_on=["branch_id", "sale_date"],
            right_on=["branch_id", "sale_date_d"],
            how="inner",
        )
        # Utilidad estimada = venta estimada * (margen POS del día * ajuste de margen 2024)
        daily_margin = (df_est_2025["recon_profit_25"] / df_est_2025["recon_sale_25"]).clip(0.0, 0.95)
        adj_margin = (daily_margin * df_est_2025["margin_adj_factor"]).clip(0.0, 0.95)
        df_est_2025["estimated_gross_profit_mxn"] = (df_est_2025["estimated_sale_mxn"] * adj_margin).round(2)

        est_cols = [
            "sale_date",
            "branch_id",
            "estimated_sale_mxn",
            "estimated_gross_profit_mxn",
            "ci_lower_sale_mxn",
            "ci_upper_sale_mxn",
            "valuation_basis",
            "estimation_method",
            "model_version",
        ]
        df_est_all = pd.concat([df_est_y_gap[est_cols], df_est_2025[est_cols]], ignore_index=True)

        # 4. Cargar ambas tablas en PostgreSQL de forma transaccional e idempotente
        now = datetime.now()
        with conn.cursor() as cur:
            cur.execute("TRUNCATE TABLE analytics.dim_price_deflator;")
            cur.executemany(
                """
                INSERT INTO analytics.dim_price_deflator (
                    year_month, month_start, year_quarter, department_block,
                    deflator_tikhonov, deflator_smoothed, price_index_jul2026_100,
                    yoy_inflation_pct, is_extrapolated, estimation_method, updated_at
                ) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
                """,
                [
                    (
                        r.year_month,
                        r.month_start,
                        r.year_quarter,
                        r.department_block,
                        r.deflator_tikhonov,
                        r.deflator_smoothed,
                        r.price_index_jul2026_100,
                        None if pd.isna(r.yoy_inflation_pct) else float(r.yoy_inflation_pct),
                        r.is_extrapolated,
                        r.estimation_method,
                        now,
                    )
                    for r in df_defl_monthly.itertuples(index=False)
                ],
            )

            cur.execute("TRUNCATE TABLE analytics.fact_daily_sales_estimated;")
            cur.executemany(
                """
                INSERT INTO analytics.fact_daily_sales_estimated (
                    sale_date, branch_id, estimated_sale_mxn, estimated_gross_profit_mxn,
                    ci_lower_sale_mxn, ci_upper_sale_mxn, valuation_basis,
                    estimation_method, model_version, created_at
                ) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
                """,
                [
                    (
                        r.sale_date,
                        r.branch_id,
                        r.estimated_sale_mxn,
                        r.estimated_gross_profit_mxn,
                        r.ci_lower_sale_mxn,
                        r.ci_upper_sale_mxn,
                        r.valuation_basis,
                        r.estimation_method,
                        r.model_version,
                        now,
                    )
                    for r in df_est_all.itertuples(index=False)
                ],
            )
        conn.commit()

        print(
            f"[PostgreSQL] Carga exitosa: "
            f"dim_price_deflator={len(df_defl_monthly)} filas | "
            f"fact_daily_sales_estimated={len(df_est_all)} filas "
            f"(Brecha Y={len(df_est_y_gap)}, Calibración 2025 C&Y={len(df_est_2025)})."
        )


if __name__ == "__main__":
    main()
