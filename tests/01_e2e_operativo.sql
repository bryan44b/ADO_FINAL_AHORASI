-- =====================================================================
-- ADO_FINAL_AHORASI (ado_terminada) | M_E2E Test 01: Operational & Scale E2E
-- =====================================================================
-- Wrapped in BEGIN; ... ROLLBACK; so zero persistent changes occur.
-- Accepts optional psql variable :e2e_mode ('auto' | 'full' | 'pre_m4').
--   - 'full'   : Requires Stage 6 & factura to be populated; inserts ZERO
--                synthetic rows and validates the full ado_terminada DB.
--   - 'pre_m4' / 'auto' (when Stage 6 & factura are empty): Seeds minimal
--                ROLLBACK-scoped synthetic Stage 6 + pre-sale cutoff +
--                clean-window tariff + 'programada' + Infante fixtures so
--                all operational queries & active triggers execute genuinely.
-- =====================================================================

\set ON_ERROR_STOP on
SET client_encoding = 'UTF8';

\if :{?e2e_mode}
\else
    \set e2e_mode 'auto'
\endif

BEGIN;

SELECT set_config('ado.e2e_mode', COALESCE(NULLIF(lower(trim(:'e2e_mode')), ''), 'auto'), true);

CREATE TEMP TABLE _e2e_ctx (
    is_pre_m4          BOOLEAN NOT NULL,
    win_ini            DATE,
    win_fin            DATE,
    sample_ruta_id     INTEGER,
    sample_marca_id    INTEGER
) ON COMMIT DROP;

CREATE TEMP TABLE _e2e_fx_corrida (
    corrida_id       INTEGER PRIMARY KEY,
    expected_estado  VARCHAR(20) NOT NULL
) ON COMMIT DROP;

-- ---------------------------------------------------------------------
-- [0] Mode Guard & Pre-M4 ROLLBACK-Scoped Synthetic Fixture Setup
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_mode           TEXT := COALESCE(NULLIF(current_setting('ado.e2e_mode', true), ''), 'auto');
    v_stage6_empty   BOOLEAN;
    v_win_ini        DATE;
    v_win_fin        DATE;
    v_ruta_2t        INTEGER;
    v_ruta_2t_dur    INTEGER;
    v_ruta_long      INTEGER;
    v_ruta_long_tr   INTEGER;
    v_t1_orig        INTEGER;
    v_t1_dest        INTEGER;
    v_t2_dest        INTEGER;
    v_bus1           INTEGER;
    v_bus2           INTEGER;
    v_marca_id       INTEGER;
    v_cond1          INTEGER;
    v_cond2          INTEGER;
    v_cond3          INTEGER;
    v_c_prog1        INTEGER;
    v_c_prog2        INTEGER;
    v_c_long         INTEGER;
    v_tarifa_full    INTEGER;
    v_precio_full    NUMERIC(10,2);
    v_tt_reg         INTEGER;
    v_cat_ad         INTEGER;
    v_cat_in         INTEGER;
    v_cli_id         INTEGER;
    v_cta_id         INTEGER;
    v_sm_id          INTEGER;
    v_cb_id          INTEGER;
    v_rfc            VARCHAR(13);
    v_rs             VARCHAR(150);
    v_reg            VARCHAR(5);
    v_uso            VARCHAR(5);
    v_cp             VARCHAR(10);
    v_res_pag        INTEGER;
    v_res_exp        INTEGER;
    v_res_cam        INTEGER;
    v_res_pend       INTEGER;
    v_det1           INTEGER;
    v_det2           INTEGER;
    v_det3           INTEGER;
    v_det4           INTEGER;
    v_det_inf        INTEGER;
    v_det_exp        INTEGER;
    v_det_cam_old    INTEGER;
    v_det_cam_new    INTEGER;
    v_det_pend       INTEGER;
    v_pago_sm        INTEGER;
    v_canc1          INTEGER;
    v_canc2          INTEGER;
    v_canc3          INTEGER;
    v_disp_ids       INTEGER[];
    v_p_base         NUMERIC(10,2);
    v_p_seg          NUMERIC(10,2);
    v_tot_pag        NUMERIC(10,2);
    v_tot_fac1       NUMERIC(10,2);
    v_sub_fac1       NUMERIC(10,2);
    v_imp_fac1       NUMERIC(10,2);
    v_sub_fac2       NUMERIC(10,2);
    v_imp_fac2       NUMERIC(10,2);
    v_chk_tot        NUMERIC(10,2);
    v_pend_expira    TIMESTAMP := TIMESTAMP '2026-12-14 00:30:00';
BEGIN
    IF v_mode NOT IN ('auto', 'full', 'pre_m4') THEN
        RAISE EXCEPTION 'Invalid :e2e_mode value "%". Expected auto, full, or pre_m4.', v_mode;
    END IF;

    v_stage6_empty := (
        NOT EXISTS (SELECT 1 FROM factura)
        AND NOT EXISTS (SELECT 1 FROM carrito_reservacion)
        AND NOT EXISTS (SELECT 1 FROM detalle_carrito)
        AND NOT EXISTS (SELECT 1 FROM detalle_disponibilidad)
        AND NOT EXISTS (SELECT 1 FROM pago)
        AND NOT EXISTS (SELECT 1 FROM boleto)
        AND NOT EXISTS (SELECT 1 FROM cancelacion)
        AND NOT EXISTS (SELECT 1 FROM detalle_saldo_max)
    );

    IF v_mode = 'full' AND v_stage6_empty THEN
        RAISE EXCEPTION 'FULL mode requested, but factura and Stage 6 tables are empty!';
    END IF;

    IF v_mode = 'pre_m4' AND NOT v_stage6_empty THEN
        RAISE EXCEPTION 'PRE_M4 mode requested, but factura or Stage 6 tables are NOT empty!';
    END IF;

    IF v_stage6_empty THEN
        RAISE NOTICE 'E2E_MODE=PRE_M4: Stage 6 & factura empty; seeding ROLLBACK-scoped synthetic fixtures (0 persistent changes).';

        v_win_ini := GREATEST(COALESCE((SELECT MAX(vigencia_fin) FROM tarifa), DATE '2027-02-28') + 1, DATE '2027-03-01');
        v_win_fin := v_win_ini + 30;

        -- Pick an exact 2-tramo route (A -> B -> C) with distinct endpoints and <= 300 min (no relevo required)
        SELECT t1.ruta_id, t1.terminal_origen_id, t1.terminal_destino_id, t2.terminal_destino_id,
               (rm.dur_min)
        INTO v_ruta_2t, v_t1_orig, v_t1_dest, v_t2_dest, v_ruta_2t_dur
        FROM (
            SELECT ruta_id,
                   COUNT(*) AS n_tr,
                   MAX(min_llegada) - MIN(min_salida) AS dur_min
            FROM tramo
            GROUP BY ruta_id
            HAVING COUNT(*) = 2
        ) rm
        JOIN tramo t1 ON t1.ruta_id = rm.ruta_id AND t1.secuencia = 1
        JOIN tramo t2 ON t2.ruta_id = rm.ruta_id AND t2.secuencia = 2
        WHERE t1.terminal_origen_id <> t2.terminal_destino_id
        ORDER BY (rm.dur_min <= 300) DESC, rm.dur_min ASC, t1.ruta_id ASC
        LIMIT 1;

        -- Pick a >300 min route for NOM-087 relevo fixture (prefer <= 900 min so 48h gaps stay well clear)
        SELECT ruta_id, COUNT(*)
        INTO v_ruta_long, v_ruta_long_tr
        FROM tramo
        GROUP BY ruta_id
        HAVING MAX(min_llegada) - MIN(min_salida) > 300
        ORDER BY (MAX(min_llegada) - MIN(min_salida) <= 900) DESC,
                 (MAX(min_llegada) - MIN(min_salida)) ASC,
                 ruta_id ASC
        LIMIT 1;

        IF v_ruta_2t IS NULL OR v_ruta_long IS NULL THEN
            RAISE EXCEPTION 'Missing prerequisite routes (exact 2-tramo or >300 min) in Stage 2!';
        END IF;

        -- Look up existing valid tariff for A->C (marca_id = 4) covering pre-sale & corrida window (2026-12-10 .. 2026-12-20)
        SELECT tarifa_id, precio_base, marca_id
        INTO v_tarifa_full, v_precio_full, v_marca_id
        FROM tarifa
        WHERE terminal_origen_id = v_t1_orig
          AND terminal_destino_id = v_t2_dest
          AND marca_id = 4
          AND vigencia_inicio <= DATE '2026-12-10'
          AND vigencia_fin >= DATE '2026-12-20'
        ORDER BY tarifa_id
        LIMIT 1;

        -- Fallback for minimal scratch DBs where full tarifa.sql is not loaded
        IF v_tarifa_full IS NULL THEN
            INSERT INTO tarifa (terminal_origen_id, terminal_destino_id, marca_id, precio_base, vigencia_inicio, vigencia_fin)
            VALUES (v_t1_orig, v_t2_dest, 4, 780.00, DATE '2026-12-01', DATE '2026-12-31')
            RETURNING tarifa_id, precio_base, marca_id INTO v_tarifa_full, v_precio_full, v_marca_id;
        END IF;

        -- Clean-window tariffs for A->C, A->B, B->C, and C->A across all 4 brands (Platino=1 >= GL=3 >= ADO=4 >= AU=2)
        INSERT INTO tarifa (terminal_origen_id, terminal_destino_id, marca_id, precio_base, vigencia_inicio, vigencia_fin)
        VALUES
            (v_t1_orig, v_t2_dest, 1, 1200.00, v_win_ini, v_win_fin),
            (v_t1_orig, v_t2_dest, 3,  980.00, v_win_ini, v_win_fin),
            (v_t1_orig, v_t2_dest, 4,  780.00, v_win_ini, v_win_fin),
            (v_t1_orig, v_t2_dest, 2,  620.00, v_win_ini, v_win_fin),
            (v_t1_orig, v_t1_dest, 1,  650.00, v_win_ini, v_win_fin),
            (v_t1_orig, v_t1_dest, 3,  530.00, v_win_ini, v_win_fin),
            (v_t1_orig, v_t1_dest, 4,  420.00, v_win_ini, v_win_fin),
            (v_t1_orig, v_t1_dest, 2,  340.00, v_win_ini, v_win_fin),
            (v_t1_dest, v_t2_dest, 1,  640.00, v_win_ini, v_win_fin),
            (v_t1_dest, v_t2_dest, 3,  520.00, v_win_ini, v_win_fin),
            (v_t1_dest, v_t2_dest, 4,  410.00, v_win_ini, v_win_fin),
            (v_t1_dest, v_t2_dest, 2,  330.00, v_win_ini, v_win_fin),
            (v_t2_dest, v_t1_orig, 1, 1180.00, v_win_ini, v_win_fin),
            (v_t2_dest, v_t1_orig, 3,  960.00, v_win_ini, v_win_fin),
            (v_t2_dest, v_t1_orig, 4,  760.00, v_win_ini, v_win_fin),
            (v_t2_dest, v_t1_orig, 2,  600.00, v_win_ini, v_win_fin);

        INSERT INTO _e2e_ctx VALUES (TRUE, v_win_ini, v_win_fin, v_ruta_2t, v_marca_id);

        -- Select 2 active buses of marca_id = 4 and up to 3 active conductors (0 en_ruta)
        SELECT autobus_id INTO v_bus1 FROM autobus WHERE marca_id = 4 AND estado_autobus = 'activo' ORDER BY autobus_id LIMIT 1;
        SELECT autobus_id INTO v_bus2 FROM autobus WHERE marca_id = 4 AND estado_autobus = 'activo' AND autobus_id <> v_bus1 ORDER BY autobus_id LIMIT 1;

        SELECT empleado_id INTO v_cond1
        FROM conductor
        WHERE estado_actual IN ('disponible', 'asignado') AND vencimiento_licencia >= DATE '2027-03-01'
        ORDER BY empleado_id LIMIT 1;

        SELECT empleado_id INTO v_cond2
        FROM conductor
        WHERE estado_actual IN ('disponible', 'asignado') AND vencimiento_licencia >= DATE '2027-03-01' AND empleado_id <> v_cond1
        ORDER BY empleado_id LIMIT 1;

        SELECT empleado_id INTO v_cond3
        FROM conductor
        WHERE estado_actual IN ('disponible', 'asignado') AND vencimiento_licencia >= DATE '2027-03-01'
          AND empleado_id NOT IN (v_cond1, v_cond2)
        ORDER BY empleado_id LIMIT 1;
        v_cond3 := COALESCE(v_cond3, v_cond1);

        IF v_bus1 IS NULL OR v_bus2 IS NULL OR v_cond1 IS NULL OR v_cond2 IS NULL THEN
            RAISE EXCEPTION 'PRE_M4 FAIL: Missing active ADO buses or valid conductors in prerequisite stages!';
        END IF;

        -- 3 synthetic runs: 100% 'programada', puerta = (anden + 3)/4, >=48h spacing for bus/city/rest isolation
        INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
        VALUES (v_bus1, v_ruta_2t, TIMESTAMP '2026-12-16 10:00:00', 'de_paso', 'programada', 99, (99 + 3) / 4)
        RETURNING corrida_id INTO v_c_prog1;

        INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
        VALUES (v_bus1, v_ruta_2t, TIMESTAMP '2026-12-18 10:00:00', 'de_paso', 'programada', 100, (100 + 3) / 4)
        RETURNING corrida_id INTO v_c_prog2;

        INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
        VALUES (v_bus2, v_ruta_long, TIMESTAMP '2026-12-20 10:00:00',
                CASE WHEN v_ruta_long_tr > 1 THEN 'de_paso' ELSE 'directo' END,
                'programada', 101, (101 + 3) / 4)
        RETURNING corrida_id INTO v_c_long;

        INSERT INTO _e2e_fx_corrida VALUES
            (v_c_prog1, 'programada'),
            (v_c_prog2, 'programada'),
            (v_c_long,  'programada');

        INSERT INTO corrida_conductor (corrida_id, empleado_id, rol) VALUES
            (v_c_prog1, v_cond1, 'titular'),
            (v_c_prog2, v_cond1, 'titular'),
            (v_c_long,  v_cond2, 'titular'),
            (v_c_long,  v_cond3, 'relevo');

        IF v_ruta_2t_dur > 300 THEN
            INSERT INTO corrida_conductor (corrida_id, empleado_id, rol) VALUES
                (v_c_prog1, v_cond2, 'relevo'),
                (v_c_prog2, v_cond2, 'relevo');
        END IF;

        -- Generate 10 seats per synthetic run and initialize disponibilidad as 'libre' FIRST
        INSERT INTO asiento (corrida_id, numero_asiento)
        SELECT fx.corrida_id, gs::varchar(4)
        FROM _e2e_fx_corrida fx
        CROSS JOIN generate_series(1, 10) gs;

        INSERT INTO disponibilidad (asiento_id, tramo_id, estado, bloqueo_expira)
        SELECT a.asiento_id, tr.tramo_id, 'libre', NULL
        FROM _e2e_fx_corrida fx
        JOIN corrida co ON co.corrida_id = fx.corrida_id
        JOIN asiento a ON a.corrida_id = co.corrida_id
        JOIN tramo tr ON tr.ruta_id = co.ruta_id;

        -- Pick active wallet + contribuyente + tarifa types + categories
        SELECT cl.cliente_id, cu.cuenta_id, sm.saldo_max_id, cb.contribuyente_id,
               cb.rfc, cb.razon_social, cb.regimen_fiscal, cb.uso_cfdi, cb.codigo_postal
        INTO v_cli_id, v_cta_id, v_sm_id, v_cb_id, v_rfc, v_rs, v_reg, v_uso, v_cp
        FROM contribuyente cb
        JOIN cuenta cu ON cu.cuenta_id = cb.cuenta_id
        JOIN cliente cl ON cl.cliente_id = cu.cliente_id
        JOIN saldo_max sm ON sm.cuenta_id = cu.cuenta_id
        WHERE sm.saldo >= 500.00
          AND sm.fecha_vigencia >= DATE '2026-12-15'
          AND sm.fecha_creacion < TIMESTAMP '2026-12-10 00:00:00'
        ORDER BY cb.contribuyente_id
        LIMIT 1;

        IF v_cb_id IS NULL THEN
            RAISE EXCEPTION 'PRE_M4 FAIL: Missing eligible contribuyente/saldo_max wallet in Stage 4/5!';
        END IF;

        SELECT tipo_tarifa_id INTO v_tt_reg FROM tipo_tarifa WHERE nombre = 'Tarifa Regular';
        SELECT categoria_id INTO v_cat_ad FROM categoria_pasajero WHERE nombre = 'Adulto';
        SELECT categoria_id INTO v_cat_in FROM categoria_pasajero WHERE ocupa_asiento = FALSE ORDER BY categoria_id LIMIT 1;

        v_p_base   := v_precio_full;
        v_p_seg    := v_precio_full + 45.00;
        v_tot_pag  := v_p_seg + v_p_base + v_p_base + v_p_base + 45.00; -- 4 seated + 1 Infante w/ +45.00 seguro
        v_tot_fac1 := v_p_seg + 45.00; -- Reconciled strictly to BOL-E2E-0001 + BOL-E2E-INF1
        v_sub_fac1 := ROUND(v_tot_fac1 / 1.16, 2);
        v_imp_fac1 := v_tot_fac1 - v_sub_fac1;
        v_sub_fac2 := ROUND(v_p_base / 1.16, 2);
        v_imp_fac2 := v_p_base - v_sub_fac2;

        -- Invoices strictly inside pre-sale window (< 2026-12-14 00:00:00)
        INSERT INTO factura (folio_factura, uuid_sat, contribuyente_id, rfc, razon_social, regimen_fiscal, uso_cfdi, codigo_postal, subtotal, impuestos, total, fecha, estatus)
        VALUES
            ('FAC-E2E-0001', gen_random_uuid(), v_cb_id, v_rfc, v_rs, v_reg, v_uso, v_cp, v_sub_fac1, v_imp_fac1, v_tot_fac1, TIMESTAMP '2026-12-10 12:00:00', 'vigente'),
            ('FAC-E2E-0002', gen_random_uuid(), v_cb_id, v_rfc, v_rs, v_reg, v_uso, v_cp, v_sub_fac2, v_imp_fac2, v_p_base,   TIMESTAMP '2026-12-01 10:00:00', 'cancelada');

        -- Carts initialized with total = 0.00 so trg_recalcular_total_carrito computes totals automatically
        INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
        VALUES (v_cli_id, 'E2E-PAG01', TIMESTAMP '2026-12-10 11:30:00', TIMESTAMP '2026-12-10 13:00:00', 0.00, 'pagado', 'web')
        RETURNING reservacion_id INTO v_res_pag;

        INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
        VALUES (v_cli_id, 'E2E-EXP01', TIMESTAMP '2026-12-05 10:00:00', TIMESTAMP '2026-12-05 12:00:00', 0.00, 'expirado', 'web')
        RETURNING reservacion_id INTO v_res_exp;

        INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
        VALUES (v_cli_id, 'E2E-CAM01', TIMESTAMP '2026-12-11 10:00:00', TIMESTAMP '2026-12-11 11:30:00', 0.00, 'pagado', 'taquilla')
        RETURNING reservacion_id INTO v_res_cam;

        INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
        VALUES (v_cli_id, 'E2E-PND01', TIMESTAMP '2026-12-13 22:35:00', v_pend_expira, 0.00, 'pendiente', 'app')
        RETURNING reservacion_id INTO v_res_pend;

        -- Details WITH corrida_id supplied (4 seated + 1 Infante in v_res_pag)
        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_pag, v_c_prog1, v_tarifa_full, v_tt_reg, v_cat_ad, 'Ana', 'Lopez', v_p_seg, TRUE, 'pagado')
        RETURNING detalle_id INTO v_det1;

        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_pag, v_c_prog1, v_tarifa_full, v_tt_reg, v_cat_ad, 'Luis', 'Lopez', v_p_base, FALSE, 'cancelado')
        RETURNING detalle_id INTO v_det2;

        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_pag, v_c_prog1, v_tarifa_full, v_tt_reg, v_cat_ad, 'Carlos', 'Lopez', v_p_base, FALSE, 'cancelado')
        RETURNING detalle_id INTO v_det3;

        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_pag, v_c_prog1, v_tarifa_full, v_tt_reg, v_cat_ad, 'Elena', 'Lopez', v_p_base, FALSE, 'cancelado')
        RETURNING detalle_id INTO v_det4;

        -- Infante with seguro=TRUE (+45.00, occupies 0 seats)
        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_pag, v_c_prog1, v_tarifa_full, v_tt_reg, v_cat_in, 'Bebe', 'Lopez', 45.00, TRUE, 'pagado')
        RETURNING detalle_id INTO v_det_inf;

        -- Expired cart detail (must be 'cancelado')
        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_exp, v_c_prog2, v_tarifa_full, v_tt_reg, v_cat_ad, 'Expirado', 'User', v_p_base, FALSE, 'cancelado')
        RETURNING detalle_id INTO v_det_exp;

        -- Exchange cart details ('cambiado' + replacement 'pagado')
        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_cam, v_c_prog2, v_tarifa_full, v_tt_reg, v_cat_ad, 'Cambio', 'User', v_p_base, FALSE, 'cambiado')
        RETURNING detalle_id INTO v_det_cam_old;

        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_cam, v_c_prog1, v_tarifa_full, v_tt_reg, v_cat_ad, 'Cambio', 'User', v_p_base, FALSE, 'pagado')
        RETURNING detalle_id INTO v_det_cam_new;

        -- Active pendiente cart detail
        INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res_pend, v_c_prog2, v_tarifa_full, v_tt_reg, v_cat_ad, 'Pendiente', 'User', v_p_base, FALSE, 'pendiente')
        RETURNING detalle_id INTO v_det_pend;

        -- Verify trg_recalcular_total_carrito computed totals automatically (incl. +45.00 Infante, excl. 'cambiado')
        SELECT total INTO v_chk_tot FROM carrito_reservacion WHERE reservacion_id = v_res_pag;
        IF v_chk_tot <> v_tot_pag THEN
            RAISE EXCEPTION 'PRE_M4 TRIGGER FAIL: trg_recalcular_total_carrito expected total=%, got % on v_res_pag!', v_tot_pag, v_chk_tot;
        END IF;

        SELECT total INTO v_chk_tot FROM carrito_reservacion WHERE reservacion_id = v_res_cam;
        IF v_chk_tot <> v_p_base THEN
            RAISE EXCEPTION 'PRE_M4 TRIGGER FAIL: trg_recalcular_total_carrito expected total=% (excl cambiado), got % on v_res_cam!', v_p_base, v_chk_tot;
        END IF;

        -- Insert ALL tramos of each seat into detalle_disponibilidad while disponibilidad.estado = 'libre'
        -- so trg_bloquear_asiento & trg_validar_tramos_tarifa pass cleanly (0 rows for v_det_inf).
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        SELECT v_det1, d.disponibilidad_id FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
        WHERE a.corrida_id = v_c_prog1 AND a.numero_asiento = '1';

        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        SELECT v_det2, d.disponibilidad_id FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
        WHERE a.corrida_id = v_c_prog1 AND a.numero_asiento = '2';

        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        SELECT v_det3, d.disponibilidad_id FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
        WHERE a.corrida_id = v_c_prog1 AND a.numero_asiento = '3';

        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        SELECT v_det4, d.disponibilidad_id FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
        WHERE a.corrida_id = v_c_prog1 AND a.numero_asiento = '4';

        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        SELECT v_det_exp, d.disponibilidad_id FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
        WHERE a.corrida_id = v_c_prog2 AND a.numero_asiento = '5';

        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        SELECT v_det_cam_old, d.disponibilidad_id FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
        WHERE a.corrida_id = v_c_prog2 AND a.numero_asiento = '6';

        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        SELECT v_det_cam_new, d.disponibilidad_id FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
        WHERE a.corrida_id = v_c_prog1 AND a.numero_asiento = '7';

        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        SELECT v_det_pend, d.disponibilidad_id FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
        WHERE a.corrida_id = v_c_prog2 AND a.numero_asiento = '8';

        -- Transition paid active seats -> 'vendido' (bloqueo_expira = NULL)
        UPDATE disponibilidad
        SET estado = 'vendido', bloqueo_expira = NULL
        WHERE disponibilidad_id IN (
            SELECT disponibilidad_id FROM detalle_disponibilidad WHERE detalle_id IN (v_det1, v_det_cam_new)
        );

        -- Release cancelled / expired / exchanged seats -> 'libre' (bloqueo_expira = NULL)
        UPDATE disponibilidad
        SET estado = 'libre', bloqueo_expira = NULL
        WHERE disponibilidad_id IN (
            SELECT disponibilidad_id FROM detalle_disponibilidad WHERE detalle_id IN (v_det2, v_det3, v_det4, v_det_exp, v_det_cam_old)
        );

        -- Payments covering all 5 methods + rechazado inside [fecha_creacion, expira_en] and < 2026-12-14
        INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
        VALUES (v_res_pag, 'saldo_max', 200.00, 'SMX-E2E-001', TIMESTAMP '2026-12-10 11:35:00', 'aprobado')
        RETURNING pago_id INTO v_pago_sm;

        INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado) VALUES
            (v_res_pag, 'tarjeta_credito', 100.00, NULL, TIMESTAMP '2026-12-10 11:32:00', 'rechazado'),
            (v_res_pag, 'tarjeta_debito', v_tot_pag - 200.00, 'AUT-E2E-001', TIMESTAMP '2026-12-10 11:36:00', 'aprobado'),
            (v_res_cam, 'efectivo', v_p_base - ROUND(v_p_base * 0.10, 2), 'TAQ-E2E-001', TIMESTAMP '2026-12-11 10:05:00', 'aprobado'),
            (v_res_cam, 'transferencia', ROUND(v_p_base * 0.10, 2), 'TRF-E2E-001', TIMESTAMP '2026-12-11 10:06:00', 'reembolsado');

        -- Tickets: 0 'usado', incl. Infante 'vigente' ticket ('BOL-E2E-INF1')
        INSERT INTO boleto (boleto_id, folio_factura, detalle_id, boleto_reemplazado_id, estado, fecha_emision) VALUES
            ('BOL-E2E-0001', 'FAC-E2E-0001', v_det1,        NULL,           'vigente',   TIMESTAMP '2026-12-10 11:37:00'),
            ('BOL-E2E-INF1', 'FAC-E2E-0001', v_det_inf,     NULL,           'vigente',   TIMESTAMP '2026-12-10 11:37:00'),
            ('BOL-E2E-0002', NULL,           v_det2,        NULL,           'cancelado', TIMESTAMP '2026-12-10 11:37:00'),
            ('BOL-E2E-0003', NULL,           v_det3,        NULL,           'cancelado', TIMESTAMP '2026-12-10 11:37:00'),
            ('BOL-E2E-0004', 'FAC-E2E-0002', v_det4,        NULL,           'cancelado', TIMESTAMP '2026-12-10 11:37:00'),
            ('BOL-E2E-0005', NULL,           v_det_cam_old, NULL,           'cambiado',  TIMESTAMP '2026-12-11 10:07:00'),
            ('BOL-E2E-0006', NULL,           v_det_cam_new, 'BOL-E2E-0005', 'vigente',   TIMESTAMP '2026-12-11 10:08:00');

        -- Cancellations covering 100%, 80%, 50% tiers and abonado/reembolsado/pendiente (< 2026-12-14)
        INSERT INTO cancelacion (boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
        VALUES ('BOL-E2E-0002', TIMESTAMP '2026-12-11 09:00:00', 'Cambio de planes (>24h)', ROUND(v_p_base * 1.00, 2), 'abonado')
        RETURNING cancelacion_id INTO v_canc1;

        INSERT INTO cancelacion (boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
        VALUES ('BOL-E2E-0003', TIMESTAMP '2026-12-12 14:00:00', 'Cambio de planes (6-24h)', ROUND(v_p_base * 0.80, 2), 'reembolsado')
        RETURNING cancelacion_id INTO v_canc2;

        INSERT INTO cancelacion (boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
        VALUES ('BOL-E2E-0004', TIMESTAMP '2026-12-13 18:00:00', 'Urgencia (<6h)', ROUND(v_p_base * 0.50, 2), 'pendiente')
        RETURNING cancelacion_id INTO v_canc3;

        -- Saldo Max ledger reconciliation
        INSERT INTO detalle_saldo_max (cancelacion_id, saldo_max_id, pago_id, tipo_movimiento, monto, fecha_hora, descripcion) VALUES
            (NULL,    v_sm_id, v_pago_sm, 'cargo', 200.00,                  TIMESTAMP '2026-12-10 11:35:00', 'Pago E2E'),
            (v_canc1, v_sm_id, NULL,      'abono', ROUND(v_p_base * 1.00, 2), TIMESTAMP '2026-12-11 09:00:00', 'Abono E2E');

        UPDATE saldo_max
        SET saldo = saldo - 200.00 + ROUND(v_p_base * 1.00, 2)
        WHERE saldo_max_id = v_sm_id;
    ELSE
        RAISE NOTICE 'E2E_MODE=FULL: Stage 6 & factura populated; executing read-only operational verification (0 synthetic rows).';
        INSERT INTO _e2e_ctx VALUES (FALSE, NULL, NULL, NULL, NULL);
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- [1] Schema, 4 Enabled Triggers, corrida_id, v_boleto_corrida, Catalogs & Fleet
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_is_pre_m4     BOOLEAN;
    v_cnt           INTEGER;
    v_bad           INTEGER;
    v_trig_distinct INTEGER;
    v_trig_disabled INTEGER;
    v_trig_unexp    INTEGER;
    v_trig_bad_fn   INTEGER;
    v_corrida_att   SMALLINT;
    v_cat_att       SMALLINT;
    v_bus_tot       INTEGER;
    v_bus_orig      INTEGER;
    v_bus_new_ado   INTEGER;
    v_bus_min_brand INTEGER;
    v_bus_brands    INTEGER;
BEGIN
    SELECT is_pre_m4 INTO v_is_pre_m4 FROM _e2e_ctx;

    -- Exactly 4 enabled user triggers in public schema; 0 unexpected/disabled
    SELECT COUNT(DISTINCT t.tgname),
           COUNT(*) FILTER (WHERE t.tgenabled <> 'O'),
           COUNT(*) FILTER (WHERE t.tgname NOT IN (
               'trg_bloquear_asiento',
               'trg_validar_tramos_tarifa',
               'trg_validar_cupo_categoria',
               'trg_recalcular_total_carrito'
           ))
    INTO v_trig_distinct, v_trig_disabled, v_trig_unexp
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND NOT t.tgisinternal;

    IF v_trig_distinct <> 4 OR v_trig_disabled <> 0 OR v_trig_unexp <> 0 THEN
        RAISE EXCEPTION 'F11 FAIL: Expected 4 enabled required triggers (0 disabled, 0 unexpected), got distinct=%, disabled=%, unexpected=%!',
            v_trig_distinct, v_trig_disabled, v_trig_unexp;
    END IF;

    SELECT COUNT(*) INTO v_cnt
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.prorettype = 'trigger'::regtype;
    IF v_cnt < 1 THEN
        RAISE EXCEPTION 'F11 FAIL: Expected >= 1 trigger function in public schema, found %!', v_cnt;
    END IF;

    SELECT COUNT(*) INTO v_trig_bad_fn
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    LEFT JOIN pg_proc p ON p.oid = t.tgfoid
    WHERE n.nspname = 'public' AND NOT t.tgisinternal
      AND (p.oid IS NULL OR p.prorettype <> 'trigger'::regtype);
    IF v_trig_bad_fn <> 0 THEN
        RAISE EXCEPTION 'F11 FAIL: % trigger(s) reference missing or non-trigger function!', v_trig_bad_fn;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'btree_gist') THEN
        RAISE EXCEPTION 'F1 FAIL: btree_gist extension is not installed!';
    END IF;

    -- All 30 domain tables present
    SELECT COUNT(*) INTO v_cnt
    FROM pg_tables
    WHERE schemaname = 'public'
      AND tablename IN (
        'estado','ciudad','terminal','ruta','tramo','marca','amenidad','marca_amenidad',
        'autobus','corrida','asiento','disponibilidad','empleado','conductor','corrida_conductor',
        'tipo_tarifa','categoria_pasajero','tarifa','cliente','cuenta','saldo_max',
        'carrito_reservacion','detalle_carrito','detalle_disponibilidad','pago',
        'contribuyente','factura','boleto','cancelacion','detalle_saldo_max'
      );
    IF v_cnt <> 30 THEN
        RAISE EXCEPTION 'F1 FAIL: Expected 30 domain tables in public, found %!', v_cnt;
    END IF;

    -- All 26 named R4 constraints & 3 partial unique indexes exist
    SELECT COUNT(*) INTO v_cnt
    FROM pg_constraint
    WHERE conname IN (
        'uq_tramo_destino','ck_marca_clase','ck_autobus_asientos','ck_autobus_matricula',
        'ck_corrida_puerta_anden','ck_disponibilidad_bloqueo','ck_tarifa_precio',
        'ex_tarifa_sin_traslape','ck_cliente_correo','ck_cliente_celular',
        'ck_cuenta_fecha_nacimiento','ck_cuenta_codigo_postal','ck_saldo_max_vigencia',
        'ck_carrito_reservacion_expira','ck_pago_referencia_estado',
        'ck_contribuyente_rfc','ck_contribuyente_regimen','ck_contribuyente_cp',
        'ck_factura_rfc','ck_factura_regimen','ck_factura_cp',
        'ck_factura_total_positivo','ck_factura_uuid_vigente',
        'ck_detalle_saldo_max_tipo','uq_empleado_id_tipo','fk_conductor_empleado_tipo'
    );
    IF v_cnt <> 26 THEN
        RAISE EXCEPTION 'F1 FAIL: Expected 26 named R4 constraints in pg_constraint, found %!', v_cnt;
    END IF;

    SELECT COUNT(*) INTO v_cnt
    FROM pg_indexes
    WHERE schemaname = 'public'
      AND indexname IN (
        'uq_corrida_conductor_titular',
        'uq_detalle_saldo_max_cancelacion',
        'uq_detalle_saldo_max_pago'
      );
    IF v_cnt <> 3 THEN
        RAISE EXCEPTION 'F1 FAIL: Expected 3 R4 partial unique indexes, found %!', v_cnt;
    END IF;

    -- detalle_carrito.corrida_id (NOT NULL integer), FK to corrida, and index covering (corrida_id, categoria_id)
    SELECT a.attnum INTO v_corrida_att
    FROM pg_attribute a
    WHERE a.attrelid = 'public.detalle_carrito'::regclass
      AND a.attname = 'corrida_id'
      AND NOT a.attisdropped
      AND a.attnotnull = TRUE
      AND format_type(a.atttypid, a.atttypmod) = 'integer';
    IF v_corrida_att IS NULL THEN
        RAISE EXCEPTION 'F1 FAIL: detalle_carrito.corrida_id (INTEGER NOT NULL) missing!';
    END IF;

    SELECT a.attnum INTO v_cat_att
    FROM pg_attribute a
    WHERE a.attrelid = 'public.detalle_carrito'::regclass
      AND a.attname = 'categoria_id'
      AND NOT a.attisdropped;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint c
        WHERE c.contype = 'f'
          AND c.conrelid = 'public.detalle_carrito'::regclass
          AND c.confrelid = 'public.corrida'::regclass
          AND c.conkey = ARRAY[v_corrida_att]
    ) THEN
        RAISE EXCEPTION 'F1 FAIL: Foreign key detalle_carrito(corrida_id) -> corrida missing!';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_index i
        WHERE i.indrelid = 'public.detalle_carrito'::regclass
          AND i.indisvalid = TRUE
          AND i.indisready = TRUE
          AND i.indkey[0] = v_corrida_att
          AND i.indkey[1] = v_cat_att
    ) THEN
        RAISE EXCEPTION 'F1 FAIL: Valid index covering detalle_carrito(corrida_id, categoria_id) missing!';
    END IF;

    IF to_regclass('public.v_boleto_corrida') IS NULL THEN
        RAISE EXCEPTION 'F1 FAIL: public.v_boleto_corrida view missing!';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'v_boleto_corrida'
          AND column_name = 'boleto_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'v_boleto_corrida'
          AND column_name = 'estado_boleto'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'v_boleto_corrida'
          AND column_name = 'corrida_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'v_boleto_corrida'
          AND column_name = 'estado_corrida'
    ) THEN
        RAISE EXCEPTION 'F1 FAIL: public.v_boleto_corrida missing expected columns (boleto_id, estado_boleto, corrida_id, estado_corrida)!';
    END IF;

    -- Real catalogs preservation
    SELECT COUNT(*) INTO v_cnt FROM estado;
    IF v_cnt <> 16 THEN RAISE EXCEPTION 'F2 FAIL: Expected 16 estados, got %', v_cnt; END IF;

    SELECT COUNT(*) INTO v_cnt FROM ciudad;
    IF v_cnt <> 310 THEN RAISE EXCEPTION 'F2 FAIL: Expected 310 ciudades, got %', v_cnt; END IF;

    SELECT COUNT(*) INTO v_cnt FROM marca;
    IF v_cnt <> 4 THEN RAISE EXCEPTION 'F2 FAIL: Expected 4 brands, got %', v_cnt; END IF;

    SELECT COUNT(*) INTO v_bad FROM marca
    WHERE (marca_id = 1 AND nombre = 'ADO Platino' AND clase_servicio = 'Lujo')
       OR (marca_id = 2 AND nombre = 'AU' AND clase_servicio = 'Económico')
       OR (marca_id = 3 AND nombre = 'ADO GL' AND clase_servicio = 'Ejecutivo')
       OR (marca_id = 4 AND nombre = 'ADO' AND clase_servicio = 'Primera');
    IF v_bad <> 4 THEN RAISE EXCEPTION 'F2 FAIL: Brand ID/class mapping mismatch!'; END IF;

    SELECT COUNT(*) INTO v_cnt FROM amenidad;
    IF v_cnt <> 18 THEN RAISE EXCEPTION 'F2 FAIL: Expected 18 amenities, got %', v_cnt; END IF;

    SELECT COUNT(*) INTO v_cnt FROM marca_amenidad;
    IF v_cnt <> 33 THEN RAISE EXCEPTION 'F2 FAIL: Expected 33 marca_amenidad links, got %', v_cnt; END IF;

    SELECT COUNT(*) INTO v_cnt FROM categoria_pasajero;
    IF v_cnt <> 9 THEN RAISE EXCEPTION 'F2 FAIL: Expected 9 passenger categories, got %', v_cnt; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM categoria_pasajero
        WHERE categoria_id = 9
          AND nombre ILIKE 'Infante%'
          AND porcentaje_descuento = 100.00
          AND cupo_por_corrida IS NULL
          AND ocupa_asiento = FALSE
    ) THEN
        RAISE EXCEPTION 'F2 FAIL: Infante category invariant (id=9, 100%%, cupo NULL, ocupa_asiento=FALSE) missing!';
    END IF;

    SELECT COUNT(*) INTO v_cnt FROM tipo_tarifa;
    IF v_cnt <> 6 THEN RAISE EXCEPTION 'F2 FAIL: Expected 6 tariff types, got %', v_cnt; END IF;

    IF (SELECT COUNT(*) FROM tipo_tarifa WHERE cancelable = TRUE) <> 1 THEN
        RAISE EXCEPTION 'F2 FAIL: Expected exactly 1 cancelable tipo_tarifa!';
    END IF;

    -- Fleet verification (F5)
    IF NOT v_is_pre_m4 THEN
        SELECT COUNT(*),
               COUNT(*) FILTER (WHERE autobus_id BETWEEN 1 AND 8500),
               COUNT(*) FILTER (WHERE autobus_id > 8500 AND marca_id = 4 AND estado_autobus = 'activo')
        INTO v_bus_tot, v_bus_orig, v_bus_new_ado
        FROM autobus;

        SELECT COUNT(*), MIN(cnt)
        INTO v_bus_brands, v_bus_min_brand
        FROM (SELECT marca_id, COUNT(*) AS cnt FROM autobus GROUP BY marca_id) b;

        IF v_bus_tot < 11500 OR v_bus_orig <> 8500 OR v_bus_new_ado < 3000
           OR v_bus_brands <> 4 OR v_bus_min_brand < 2125 THEN
            RAISE EXCEPTION 'F5 FAIL: Fleet expansion invariant failed (tot=%, orig_1_8500=%, new_ado_act=%, brands=%, min_brand=%)!',
                v_bus_tot, v_bus_orig, v_bus_new_ado, v_bus_brands, v_bus_min_brand;
        END IF;
    ELSE
        SELECT COUNT(DISTINCT marca_id), COUNT(*)
        INTO v_bus_brands, v_bus_tot
        FROM autobus WHERE estado_autobus = 'activo';
        IF v_bus_tot < 4 OR v_bus_brands < 1 THEN
            RAISE EXCEPTION 'F5(PRE_M4) FAIL: Expected active buses in autobus table, got tot=%, brands=%!', v_bus_tot, v_bus_brands;
        END IF;
    END IF;

    -- setval sequence sync >= MAX(id)
    IF COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'estado_estado_id_seq'), 0) < COALESCE((SELECT MAX(estado_id) FROM estado), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'ciudad_ciudad_id_seq'), 0) < COALESCE((SELECT MAX(ciudad_id) FROM ciudad), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'terminal_terminal_id_seq'), 0) < COALESCE((SELECT MAX(terminal_id) FROM terminal), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'marca_marca_id_seq'), 0) < COALESCE((SELECT MAX(marca_id) FROM marca), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'amenidad_amenidad_id_seq'), 0) < COALESCE((SELECT MAX(amenidad_id) FROM amenidad), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'autobus_autobus_id_seq'), 0) < COALESCE((SELECT MAX(autobus_id) FROM autobus), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'tipo_tarifa_tipo_tarifa_id_seq'), 0) < COALESCE((SELECT MAX(tipo_tarifa_id) FROM tipo_tarifa), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'categoria_pasajero_categoria_id_seq'), 0) < COALESCE((SELECT MAX(categoria_id) FROM categoria_pasajero), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'ruta_ruta_id_seq'), 0) < COALESCE((SELECT MAX(ruta_id) FROM ruta), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'tramo_tramo_id_seq'), 0) < COALESCE((SELECT MAX(tramo_id) FROM tramo), 1)
       OR COALESCE((SELECT last_value FROM pg_sequences WHERE sequencename = 'tarifa_tarifa_id_seq'), 0) < COALESCE((SELECT MAX(tarifa_id) FROM tarifa), 1) THEN
        RAISE EXCEPTION 'F2/F5 FAIL: setval sequence sync behind MAX(id) on catalog, route/tariff, or autobus table!';
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- [2] F3: 394 Terminals (219 Active / 175 Unused in pruned ado_terminada)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_is_pre_m4   BOOLEAN;
    v_total       INTEGER;
    v_unused      INTEGER;
    v_active_nost INTEGER;
    v_unused_emp  INTEGER;
    v_unused_tar  INTEGER;
    v_rep_cnt     INTEGER;
BEGIN
    SELECT is_pre_m4 INTO v_is_pre_m4 FROM _e2e_ctx;

    SELECT COUNT(*) INTO v_total FROM terminal;
    IF v_total <> 394 THEN
        RAISE EXCEPTION 'F2/F3 FAIL: Expected 394 terminals, found %', v_total;
    END IF;

    WITH active_terms AS (
        SELECT terminal_origen_id AS terminal_id FROM tramo
        UNION
        SELECT terminal_destino_id AS terminal_id FROM tramo
    )
    SELECT COUNT(*) INTO v_unused
    FROM terminal t
    WHERE NOT EXISTS (SELECT 1 FROM active_terms a WHERE a.terminal_id = t.terminal_id);

    IF NOT v_is_pre_m4 THEN
        IF v_unused <> 175 THEN
            RAISE EXCEPTION 'F3 FAIL: Expected exactly 175 unused terminals (219 active), found %!', v_unused;
        END IF;

        WITH active_terms AS (
            SELECT terminal_origen_id AS terminal_id FROM tramo
            UNION
            SELECT terminal_destino_id AS terminal_id FROM tramo
        )
        SELECT COUNT(*) INTO v_active_nost
        FROM active_terms a
        WHERE NOT EXISTS (SELECT 1 FROM empleado e WHERE e.terminal_id = a.terminal_id);

        IF v_active_nost <> 0 THEN
            RAISE EXCEPTION 'F3/F8 FAIL: % active terminals have 0 employees!', v_active_nost;
        END IF;
    ELSE
        IF v_unused < 1 THEN
            RAISE EXCEPTION 'F3(PRE_M4) FAIL: Expected >= 1 unused terminals, found %!', v_unused;
        END IF;
    END IF;

    -- Confirm representative unused terminals (14, 85, 104, 105, 113, 231) have 0 tramos
    SELECT COUNT(*) INTO v_rep_cnt
    FROM terminal t
    WHERE t.terminal_id IN (14, 85, 104, 105, 113, 231)
      AND NOT EXISTS (SELECT 1 FROM tramo tr WHERE tr.terminal_origen_id = t.terminal_id OR tr.terminal_destino_id = t.terminal_id);
    IF v_rep_cnt <> 6 THEN
        RAISE EXCEPTION 'F3 FAIL: Representative unused terminals (14,85,104,105,113,231) have unexpected tramos!';
    END IF;

    -- Unused terminals must also have 0 employees and 0 tariffs
    WITH unused_terms AS (
        SELECT t.terminal_id
        FROM terminal t
        WHERE NOT EXISTS (
            SELECT 1 FROM tramo tr WHERE tr.terminal_origen_id = t.terminal_id OR tr.terminal_destino_id = t.terminal_id
        )
    )
    SELECT (SELECT COUNT(*) FROM empleado e JOIN unused_terms u ON u.terminal_id = e.terminal_id),
           (SELECT COUNT(*) FROM tarifa tf JOIN unused_terms u ON u.terminal_id IN (tf.terminal_origen_id, tf.terminal_destino_id))
    INTO v_unused_emp, v_unused_tar;

    IF v_unused_emp <> 0 OR v_unused_tar <> 0 THEN
        RAISE EXCEPTION 'F3 FAIL: Unused terminals have staff (%) or tariffs (%)!', v_unused_emp, v_unused_tar;
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- [3] F8 (Staff/Conductors, 0 'en_ruta') & F9 (Customer/Account/Taxpayer)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_is_pre_m4   BOOLEAN;
    v_emp_cnt     INTEGER;
    v_cond_cnt    INTEGER;
    v_mecanicos   INTEGER;
    v_tapo_staff  INTEGER;
    v_small_staff INTEGER;
    v_orphan_cond INTEGER;
    v_non_cond    INTEGER;
    v_en_ruta     INTEGER;
    v_bad_lic     INTEGER;
    v_cli_cnt     INTEGER;
    v_cta_cnt     INTEGER;
    v_cb_cnt      INTEGER;
    v_princ_mism  INTEGER;
    v_pm_cnt      INTEGER;
    v_pf_cnt      INTEGER;
BEGIN
    SELECT is_pre_m4 INTO v_is_pre_m4 FROM _e2e_ctx;

    SELECT COUNT(*) INTO v_mecanicos FROM empleado WHERE tipo_empleado = 'mecanico';
    IF v_mecanicos <= 0 THEN
        RAISE EXCEPTION 'F8 FAIL: No mecanico employees found!';
    END IF;

    -- Proportional staffing: TAPO (terminal_id=1) > min active terminal staff > 0
    SELECT COUNT(*) INTO v_tapo_staff FROM empleado WHERE terminal_id = 1;
    SELECT MIN(cnt) INTO v_small_staff FROM (
        SELECT COUNT(*) AS cnt FROM empleado GROUP BY terminal_id
    ) s;
    IF v_tapo_staff <= v_small_staff OR v_small_staff <= 0 THEN
        RAISE EXCEPTION 'F8 FAIL: Staffing not proportional (TAPO=%, min_active=%)!', v_tapo_staff, v_small_staff;
    END IF;

    -- 1:1 conductor <-> empleado(tipo_empleado='conductor'), 0 'en_ruta', valid license format
    SELECT COUNT(*) INTO v_orphan_cond
    FROM empleado e
    WHERE e.tipo_empleado = 'conductor'
      AND NOT EXISTS (SELECT 1 FROM conductor c WHERE c.empleado_id = e.empleado_id);
    IF v_orphan_cond <> 0 THEN
        RAISE EXCEPTION 'F8 FAIL: % conductor employees missing from conductor table!', v_orphan_cond;
    END IF;

    SELECT COUNT(*) INTO v_non_cond
    FROM conductor c
    JOIN empleado e ON e.empleado_id = c.empleado_id
    WHERE e.tipo_empleado <> 'conductor' OR c.tipo_empleado <> 'conductor';
    IF v_non_cond <> 0 THEN
        RAISE EXCEPTION 'F8 FAIL: % non-conductor rows found in conductor table!', v_non_cond;
    END IF;

    SELECT COUNT(*) INTO v_en_ruta FROM conductor WHERE estado_actual = 'en_ruta';
    IF v_en_ruta <> 0 THEN
        RAISE EXCEPTION 'F8 FAIL: Found % conductors in estado_actual=''en_ruta'' (expected 0)!', v_en_ruta;
    END IF;

    SELECT COUNT(*) INTO v_bad_lic
    FROM conductor c
    JOIN empleado e ON e.empleado_id = c.empleado_id
    JOIN terminal t ON t.terminal_id = e.terminal_id
    JOIN ciudad ci ON ci.ciudad_id = t.ciudad_id
    JOIN estado es ON es.estado_id = ci.estado_id
    WHERE c.numero_licencia <> es.codigo_estado || lpad(e.empleado_id::text, 7, '0');
    IF v_bad_lic <> 0 THEN
        RAISE EXCEPTION 'F8 FAIL: % conductors have mismatched license format!', v_bad_lic;
    END IF;

    IF NOT v_is_pre_m4 THEN
        SELECT COUNT(*) INTO v_emp_cnt  FROM empleado;
        SELECT COUNT(*) INTO v_cond_cnt FROM conductor;
        SELECT COUNT(*) INTO v_cli_cnt  FROM cliente;
        SELECT COUNT(*) INTO v_cta_cnt  FROM cuenta;
        SELECT COUNT(*) INTO v_cb_cnt   FROM contribuyente;

        IF v_emp_cnt < 1400000 OR v_cond_cnt < 900000 THEN
            RAISE EXCEPTION 'F8 FAIL: Expected empleado >= 1,400,000 and conductor >= 900,000; got %, %!', v_emp_cnt, v_cond_cnt;
        END IF;
        IF v_cli_cnt <> 1800000 OR v_cta_cnt <> 1400000 OR v_cb_cnt <> 1050000 THEN
            RAISE EXCEPTION 'F9 FAIL: Expected 1,800,000 clientes, 1,400,000 cuentas, 1,050,000 contribuyentes; got %, %, %!',
                v_cli_cnt, v_cta_cnt, v_cb_cnt;
        END IF;
    END IF;

    -- Principal contribuyente (MIN(contribuyente_id) per cuenta_id) email = cliente.correo
    WITH principal AS (
        SELECT cuenta_id, MIN(contribuyente_id) AS min_cb_id
        FROM contribuyente
        GROUP BY cuenta_id
    )
    SELECT COUNT(*) INTO v_princ_mism
    FROM principal p
    JOIN contribuyente cb ON cb.contribuyente_id = p.min_cb_id
    JOIN cuenta cu ON cu.cuenta_id = cb.cuenta_id
    JOIN cliente cl ON cl.cliente_id = cu.cliente_id
    WHERE lower(cb.correo) <> lower(cl.correo);
    IF v_princ_mism <> 0 THEN
        RAISE EXCEPTION 'F9 FAIL: % principal contribuyentes have correo <> cliente.correo!', v_princ_mism;
    END IF;

    SELECT COUNT(*) FILTER (WHERE LENGTH(rfc) = 12),
           COUNT(*) FILTER (WHERE LENGTH(rfc) = 13)
    INTO v_pm_cnt, v_pf_cnt
    FROM contribuyente;
    IF v_pm_cnt <= 0 OR v_pf_cnt <= 0 THEN
        RAISE EXCEPTION 'F9 FAIL: Expected > 0 PM (12-char) and PF (13-char) RFCs, got PM=%, PF=%!', v_pm_cnt, v_pf_cnt;
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- [4] F6 & F8: 100% 'programada', Brands, de_paso, City Continuity, Anden & NOM-087
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_is_pre_m4   BOOLEAN;
    v_corr_cnt    INTEGER;
    v_bad_states  INTEGER;
    v_out_range   INTEGER;
    v_bad_puerta  INTEGER;
    v_cnt_ado     INTEGER;
    v_cnt_au      INTEGER;
    v_cnt_gl      INTEGER;
    v_cnt_plat    INTEGER;
    v_cnt_other   INTEGER;
    v_bad_tipo    INTEGER;
    v_depaso_cnt  INTEGER;
    v_bus_ovl     INTEGER;
    v_city_break  INTEGER;
    v_anden_ovl   INTEGER;
    v_max_anden   INTEGER;
    v_cc_tot      INTEGER;
    v_cc_tit      INTEGER;
    v_cc_rel      INTEGER;
    v_missing_tit INTEGER;
    v_missing_rel INTEGER;
    v_extra_rel   INTEGER;
    v_exp_lic     INTEGER;
    v_drv_ovl     INTEGER;
BEGIN
    SELECT is_pre_m4 INTO v_is_pre_m4 FROM _e2e_ctx;

    IF NOT v_is_pre_m4 THEN
        SELECT COUNT(*),
               COUNT(*) FILTER (WHERE estado <> 'programada'),
               COUNT(*) FILTER (WHERE fecha_hora_salida < TIMESTAMP '2026-12-14 00:00:00'
                                   OR fecha_hora_salida >= TIMESTAMP '2027-03-01 00:00:00'),
               COUNT(*) FILTER (WHERE puerta <> (anden + 3) / 4 OR anden <= 0 OR puerta <= 0)
        INTO v_corr_cnt, v_bad_states, v_out_range, v_bad_puerta
        FROM corrida;

        IF v_corr_cnt <> 1032493 OR v_bad_states <> 0 OR v_out_range <> 0 OR v_bad_puerta <> 0 THEN
            RAISE EXCEPTION 'F6 FAIL: corrida invariants failed (cnt=%, bad_states=%, out_range=%, bad_puerta=%)!',
                v_corr_cnt, v_bad_states, v_out_range, v_bad_puerta;
        END IF;

        -- Exact brand distribution
        SELECT COUNT(*) FILTER (WHERE m.nombre = 'ADO'),
               COUNT(*) FILTER (WHERE m.nombre = 'AU'),
               COUNT(*) FILTER (WHERE m.nombre = 'ADO GL'),
               COUNT(*) FILTER (WHERE m.nombre = 'ADO Platino'),
               COUNT(*) FILTER (WHERE m.nombre NOT IN ('ADO', 'AU', 'ADO GL', 'ADO Platino'))
        INTO v_cnt_ado, v_cnt_au, v_cnt_gl, v_cnt_plat, v_cnt_other
        FROM corrida co
        JOIN autobus ab ON ab.autobus_id = co.autobus_id
        JOIN marca m ON m.marca_id = ab.marca_id;

        IF v_cnt_ado <> 705936 OR v_cnt_au <> 170016 OR v_cnt_gl <> 135366 OR v_cnt_plat <> 21175 OR v_cnt_other <> 0 THEN
            RAISE EXCEPTION 'F6 FAIL: Brand distribution mismatch (ADO=%, AU=%, GL=%, Platino=%, other=%)!',
                v_cnt_ado, v_cnt_au, v_cnt_gl, v_cnt_plat, v_cnt_other;
        END IF;

        -- tipo_corrida alignment & 80,234 multi-tramo 'de_paso'
        WITH ruta_meta AS (
            SELECT ruta_id, COUNT(*) AS n_tramos
            FROM tramo
            GROUP BY ruta_id
        )
        SELECT COUNT(*) FILTER (WHERE (rm.n_tramos > 1 AND co.tipo_corrida <> 'de_paso')
                                   OR (rm.n_tramos = 1 AND co.tipo_corrida <> 'directo')),
               COUNT(*) FILTER (WHERE co.tipo_corrida = 'de_paso')
        INTO v_bad_tipo, v_depaso_cnt
        FROM corrida co
        JOIN ruta_meta rm ON rm.ruta_id = co.ruta_id;

        IF v_bad_tipo <> 0 OR v_depaso_cnt <> 80234 THEN
            RAISE EXCEPTION 'F6 FAIL: tipo_corrida mismatch (bad_tipo=%, de_paso_cnt=%)!', v_bad_tipo, v_depaso_cnt;
        END IF;

        -- Single ruta_geo + LAG() pass: bus 1h cleaning, city continuity (or >=24h gap), origin anden 30m non-overlap
        WITH ruta_endpoints AS (
            SELECT s.ruta_id,
                   (MAX(s.min_llegada) - MIN(s.min_salida)) AS dur_min,
                   MIN(CASE WHEN s.secuencia = s.min_seq THEN s.terminal_origen_id END) AS orig_term_id,
                   MAX(CASE WHEN s.secuencia = s.max_seq THEN s.terminal_destino_id END) AS dest_term_id
            FROM (
                SELECT ruta_id, terminal_origen_id, terminal_destino_id, secuencia, min_salida, min_llegada,
                       MIN(secuencia) OVER (PARTITION BY ruta_id) AS min_seq,
                       MAX(secuencia) OVER (PARTITION BY ruta_id) AS max_seq
                FROM tramo
            ) s
            GROUP BY s.ruta_id
        ),
        ruta_geo AS (
            SELECT re.ruta_id, re.dur_min, re.orig_term_id,
                   ot.ciudad_id AS orig_ciudad_id, dt.ciudad_id AS dest_ciudad_id
            FROM ruta_endpoints re
            JOIN terminal ot ON ot.terminal_id = re.orig_term_id
            JOIN terminal dt ON dt.terminal_id = re.dest_term_id
        ),
        runs AS (
            SELECT co.corrida_id, co.autobus_id, co.anden, rg.orig_term_id,
                   rg.orig_ciudad_id, rg.dest_ciudad_id,
                   co.fecha_hora_salida AS ini,
                   co.fecha_hora_salida + rg.dur_min * INTERVAL '1 minute' AS llegada,
                   co.fecha_hora_salida + rg.dur_min * INTERVAL '1 minute' + INTERVAL '1 hour' AS fin_limp
            FROM corrida co
            JOIN ruta_geo rg ON rg.ruta_id = co.ruta_id
            WHERE co.estado <> 'cancelada'
        ),
        bus_lag AS (
            SELECT ini, orig_ciudad_id,
                   LAG(llegada)        OVER (PARTITION BY autobus_id ORDER BY ini, corrida_id) AS prev_llegada,
                   LAG(fin_limp)       OVER (PARTITION BY autobus_id ORDER BY ini, corrida_id) AS prev_fin_limp,
                   LAG(dest_ciudad_id) OVER (PARTITION BY autobus_id ORDER BY ini, corrida_id) AS prev_dest_ciudad_id
            FROM runs
        ),
        anden_lag AS (
            SELECT ini,
                   LAG(ini) OVER (PARTITION BY orig_term_id, anden ORDER BY ini, corrida_id) AS prev_ini
            FROM runs
        )
        SELECT (SELECT COUNT(*) FROM bus_lag WHERE prev_fin_limp > ini),
               (SELECT COUNT(*) FROM bus_lag WHERE prev_dest_ciudad_id IS NOT NULL
                                               AND prev_dest_ciudad_id <> orig_ciudad_id
                                               AND ini - prev_llegada < INTERVAL '24 hours'),
               (SELECT COUNT(*) FROM anden_lag WHERE prev_ini IS NOT NULL
                                                 AND ini < prev_ini + INTERVAL '30 minutes'),
               (SELECT MAX(anden) FROM runs)
        INTO v_bus_ovl, v_city_break, v_anden_ovl, v_max_anden;

        IF v_bus_ovl <> 0 OR v_city_break <> 0 OR v_anden_ovl <> 0 OR COALESCE(v_max_anden, 0) < 44 THEN
            RAISE EXCEPTION 'F6 FAIL: Fleet/Platform continuity failed (bus_ovl=%, city_break=%, anden_ovl=%, max_anden=%)!',
                v_bus_ovl, v_city_break, v_anden_ovl, v_max_anden;
        END IF;

        -- NOM-087 Driver Assignments: 1,495,571 (1,032,493 titular + 463,078 relevo strictly for dur_min > 300)
        SELECT COUNT(*),
               COUNT(*) FILTER (WHERE rol = 'titular'),
               COUNT(*) FILTER (WHERE rol = 'relevo')
        INTO v_cc_tot, v_cc_tit, v_cc_rel
        FROM corrida_conductor;

        IF v_cc_tot <> 1495571 OR v_cc_tit <> 1032493 OR v_cc_rel <> 463078 THEN
            RAISE EXCEPTION 'F8 FAIL: corrida_conductor counts mismatch (tot=%, tit=%, rel=%)!', v_cc_tot, v_cc_tit, v_cc_rel;
        END IF;

        WITH ruta_dur AS (
            SELECT ruta_id, MAX(min_llegada) - MIN(min_salida) AS dur_min
            FROM tramo
            GROUP BY ruta_id
        ),
        cc_agg AS (
            SELECT corrida_id,
                   BOOL_OR(rol = 'titular') AS has_tit,
                   BOOL_OR(rol = 'relevo')  AS has_rel
            FROM corrida_conductor
            GROUP BY corrida_id
        )
        SELECT COUNT(*) FILTER (WHERE NOT COALESCE(cc.has_tit, FALSE)),
               COUNT(*) FILTER (WHERE rd.dur_min > 300  AND NOT COALESCE(cc.has_rel, FALSE)),
               COUNT(*) FILTER (WHERE rd.dur_min <= 300 AND COALESCE(cc.has_rel, FALSE))
        INTO v_missing_tit, v_missing_rel, v_extra_rel
        FROM corrida co
        JOIN ruta_dur rd ON rd.ruta_id = co.ruta_id
        LEFT JOIN cc_agg cc ON cc.corrida_id = co.corrida_id;

        IF v_missing_tit <> 0 OR v_missing_rel <> 0 OR v_extra_rel <> 0 THEN
            RAISE EXCEPTION 'F8 FAIL: NOM-087 driver assignment mismatch (miss_tit=%, miss_rel=%, extra_rel=%)!',
                v_missing_tit, v_missing_rel, v_extra_rel;
        END IF;

        SELECT COUNT(*) INTO v_exp_lic
        FROM corrida_conductor cc
        JOIN corrida co ON co.corrida_id = cc.corrida_id
        JOIN conductor cd ON cd.empleado_id = cc.empleado_id
        WHERE cd.vencimiento_licencia < co.fecha_hora_salida::date;
        IF v_exp_lic <> 0 THEN
            RAISE EXCEPTION 'F8 FAIL: % driver assignments have expired license!', v_exp_lic;
        END IF;

        WITH ruta_dur AS (
            SELECT ruta_id, MAX(min_llegada) - MIN(min_salida) AS dur_min
            FROM tramo
            GROUP BY ruta_id
        ),
        drv_lag AS (
            SELECT cc.empleado_id,
                   co.fecha_hora_salida AS ini,
                   LAG(co.fecha_hora_salida + rd.dur_min * INTERVAL '1 minute')
                       OVER (PARTITION BY cc.empleado_id ORDER BY co.fecha_hora_salida, co.corrida_id) AS prev_fin
            FROM corrida_conductor cc
            JOIN corrida co ON co.corrida_id = cc.corrida_id
            JOIN ruta_dur rd ON rd.ruta_id = co.ruta_id
        )
        SELECT COUNT(*) INTO v_drv_ovl
        FROM drv_lag
        WHERE prev_fin IS NOT NULL AND prev_fin + INTERVAL '8 hours' > ini;

        IF v_drv_ovl <> 0 THEN
            RAISE EXCEPTION 'F8 FAIL: % driver assignments violate 8h NOM-087 rest or overlap!', v_drv_ovl;
        END IF;
    ELSE
        -- PRE_M4 mode: verify synthetic 'programada' fixture runs + NOM-087 + continuity
        SELECT COUNT(*) INTO v_corr_cnt FROM _e2e_fx_corrida;
        IF v_corr_cnt < 3 THEN
            RAISE EXCEPTION 'F6(PRE_M4) FAIL: Expected >= 3 fixture runs, got %!', v_corr_cnt;
        END IF;

        WITH ruta_endpoints AS (
            SELECT s.ruta_id,
                   COUNT(*) AS n_tramos,
                   (MAX(s.min_llegada) - MIN(s.min_salida)) AS dur_min,
                   MIN(CASE WHEN s.secuencia = s.min_seq THEN s.terminal_origen_id END) AS orig_term_id,
                   MAX(CASE WHEN s.secuencia = s.max_seq THEN s.terminal_destino_id END) AS dest_term_id
            FROM (
                SELECT ruta_id, terminal_origen_id, terminal_destino_id, secuencia, min_salida, min_llegada,
                       MIN(secuencia) OVER (PARTITION BY ruta_id) AS min_seq,
                       MAX(secuencia) OVER (PARTITION BY ruta_id) AS max_seq
                FROM tramo
            ) s
            GROUP BY s.ruta_id
        ),
        ruta_geo AS (
            SELECT re.ruta_id, re.n_tramos, re.dur_min, re.orig_term_id,
                   ot.ciudad_id AS orig_ciudad_id, dt.ciudad_id AS dest_ciudad_id
            FROM ruta_endpoints re
            JOIN terminal ot ON ot.terminal_id = re.orig_term_id
            JOIN terminal dt ON dt.terminal_id = re.dest_term_id
        ),
        fx_runs AS (
            SELECT co.corrida_id, co.autobus_id, co.anden, co.puerta, co.estado, co.tipo_corrida,
                   fx.expected_estado, rg.n_tramos, rg.dur_min, rg.orig_term_id,
                   rg.orig_ciudad_id, rg.dest_ciudad_id,
                   co.fecha_hora_salida AS ini,
                   co.fecha_hora_salida + rg.dur_min * INTERVAL '1 minute' AS llegada,
                   co.fecha_hora_salida + rg.dur_min * INTERVAL '1 minute' + INTERVAL '1 hour' AS fin_limp
            FROM _e2e_fx_corrida fx
            JOIN corrida co ON co.corrida_id = fx.corrida_id
            JOIN ruta_geo rg ON rg.ruta_id = co.ruta_id
        ),
        bus_lag AS (
            SELECT ini, orig_ciudad_id,
                   LAG(llegada)        OVER (PARTITION BY autobus_id ORDER BY ini, corrida_id) AS prev_llegada,
                   LAG(fin_limp)       OVER (PARTITION BY autobus_id ORDER BY ini, corrida_id) AS prev_fin_limp,
                   LAG(dest_ciudad_id) OVER (PARTITION BY autobus_id ORDER BY ini, corrida_id) AS prev_dest_ciudad_id
            FROM fx_runs
        ),
        anden_lag AS (
            SELECT ini,
                   LAG(ini) OVER (PARTITION BY orig_term_id, anden ORDER BY ini, corrida_id) AS prev_ini
            FROM fx_runs
        )
        SELECT (SELECT COUNT(*) FROM fx_runs WHERE estado <> 'programada' OR estado <> expected_estado),
               (SELECT COUNT(*) FROM fx_runs WHERE ini < TIMESTAMP '2026-12-14 00:00:00' OR ini >= TIMESTAMP '2027-03-01 00:00:00'),
               (SELECT COUNT(*) FROM fx_runs WHERE puerta <> (anden + 3) / 4),
               (SELECT COUNT(*) FROM fx_runs WHERE (n_tramos > 1 AND tipo_corrida <> 'de_paso') OR (n_tramos = 1 AND tipo_corrida <> 'directo')),
               (SELECT COUNT(*) FROM bus_lag WHERE prev_fin_limp > ini),
               (SELECT COUNT(*) FROM bus_lag WHERE prev_dest_ciudad_id IS NOT NULL
                                               AND prev_dest_ciudad_id <> orig_ciudad_id
                                               AND ini - prev_llegada < INTERVAL '24 hours'),
               (SELECT COUNT(*) FROM anden_lag WHERE prev_ini IS NOT NULL AND ini < prev_ini + INTERVAL '30 minutes')
        INTO v_bad_states, v_out_range, v_bad_puerta, v_bad_tipo, v_bus_ovl, v_city_break, v_anden_ovl;

        IF v_bad_states <> 0 OR v_out_range <> 0 OR v_bad_puerta <> 0 OR v_bad_tipo <> 0
           OR v_bus_ovl <> 0 OR v_city_break <> 0 OR v_anden_ovl <> 0 THEN
            RAISE EXCEPTION 'F6(PRE_M4) FAIL: Fixture corrida check failed (states=%, range=%, puerta=%, tipo=%, bus_ovl=%, city=%, anden=%)!',
                v_bad_states, v_out_range, v_bad_puerta, v_bad_tipo, v_bus_ovl, v_city_break, v_anden_ovl;
        END IF;

        WITH ruta_dur AS (
            SELECT ruta_id, MAX(min_llegada) - MIN(min_salida) AS dur_min
            FROM tramo GROUP BY ruta_id
        ),
        cc_agg AS (
            SELECT corrida_id,
                   BOOL_OR(rol = 'titular') AS has_tit,
                   BOOL_OR(rol = 'relevo')  AS has_rel
            FROM corrida_conductor
            GROUP BY corrida_id
        )
        SELECT COUNT(*) FILTER (WHERE NOT COALESCE(cc.has_tit, FALSE)),
               COUNT(*) FILTER (WHERE rd.dur_min > 300  AND NOT COALESCE(cc.has_rel, FALSE)),
               COUNT(*) FILTER (WHERE rd.dur_min <= 300 AND COALESCE(cc.has_rel, FALSE))
        INTO v_missing_tit, v_missing_rel, v_extra_rel
        FROM _e2e_fx_corrida fx
        JOIN corrida co ON co.corrida_id = fx.corrida_id
        JOIN ruta_dur rd ON rd.ruta_id = co.ruta_id
        LEFT JOIN cc_agg cc ON cc.corrida_id = co.corrida_id;

        IF v_missing_tit <> 0 OR v_missing_rel <> 0 OR v_extra_rel <> 0 THEN
            RAISE EXCEPTION 'F8(PRE_M4) FAIL: Fixture NOM-087 mismatch (miss_tit=%, miss_rel=%, extra_rel=%)!',
                v_missing_tit, v_missing_rel, v_extra_rel;
        END IF;

        SELECT COUNT(*) INTO v_exp_lic
        FROM _e2e_fx_corrida fx
        JOIN corrida co ON co.corrida_id = fx.corrida_id
        JOIN corrida_conductor cc ON cc.corrida_id = co.corrida_id
        JOIN conductor cd ON cd.empleado_id = cc.empleado_id
        WHERE cd.vencimiento_licencia < co.fecha_hora_salida::date;
        IF v_exp_lic <> 0 THEN
            RAISE EXCEPTION 'F8(PRE_M4) FAIL: % fixture driver assignments have expired license!', v_exp_lic;
        END IF;

        WITH ruta_dur AS (
            SELECT ruta_id, MAX(min_llegada) - MIN(min_salida) AS dur_min
            FROM tramo GROUP BY ruta_id
        ),
        drv_lag AS (
            SELECT cc.empleado_id,
                   co.fecha_hora_salida AS ini,
                   LAG(co.fecha_hora_salida + rd.dur_min * INTERVAL '1 minute')
                       OVER (PARTITION BY cc.empleado_id ORDER BY co.fecha_hora_salida, co.corrida_id) AS prev_fin
            FROM _e2e_fx_corrida fx
            JOIN corrida co ON co.corrida_id = fx.corrida_id
            JOIN corrida_conductor cc ON cc.corrida_id = co.corrida_id
            JOIN ruta_dur rd ON rd.ruta_id = co.ruta_id
        )
        SELECT COUNT(*) INTO v_drv_ovl
        FROM drv_lag
        WHERE prev_fin IS NOT NULL AND prev_fin + INTERVAL '8 hours' > ini;
        IF v_drv_ovl <> 0 THEN
            RAISE EXCEPTION 'F8(PRE_M4) FAIL: % fixture driver assignments violate 8h rest!', v_drv_ovl;
        END IF;
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- [5] F3 & F4: Pruned Routes/Tramos & Sanitized Tariffs
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_is_pre_m4    BOOLEAN;
    v_win_ini      DATE;
    v_ruta_cnt     INTEGER;
    v_ruta_notr    INTEGER;
    v_ruta_noco    INTEGER;
    v_tramo_cnt    INTEGER;
    v_tarifa_cnt   INTEGER;
    v_od_cnt       INTEGER;
    v_od_bad_br    INTEGER;
    v_bad_seq      INTEGER;
    v_bad_chain    INTEGER;
    v_gist_ovl     INTEGER;
    v_sub_anom     INTEGER;
    v_sym_anom     INTEGER;
    v_brand_bad    INTEGER;
BEGIN
    SELECT is_pre_m4, win_ini INTO v_is_pre_m4, v_win_ini FROM _e2e_ctx;

    IF NOT v_is_pre_m4 THEN
        SELECT COUNT(*) INTO v_ruta_cnt FROM ruta;
        SELECT COUNT(*) INTO v_ruta_notr FROM ruta r WHERE NOT EXISTS (SELECT 1 FROM tramo tr WHERE tr.ruta_id = r.ruta_id);
        SELECT COUNT(*) INTO v_ruta_noco FROM ruta r WHERE NOT EXISTS (SELECT 1 FROM corrida co WHERE co.ruta_id = r.ruta_id);
        SELECT COUNT(*) INTO v_tramo_cnt FROM tramo;

        IF v_ruta_cnt <> 2008 OR v_ruta_notr <> 0 OR v_ruta_noco <> 0 OR v_tramo_cnt <> 2245 THEN
            RAISE EXCEPTION 'F3 FAIL: Pruned route/tramo mismatch (ruta=%, no_tramo=%, no_corrida=%, tramo=%)!',
                v_ruta_cnt, v_ruta_notr, v_ruta_noco, v_tramo_cnt;
        END IF;

        SELECT COUNT(*) INTO v_tarifa_cnt FROM tarifa;
        SELECT COUNT(*), COUNT(*) FILTER (WHERE br_cnt <> 4)
        INTO v_od_cnt, v_od_bad_br
        FROM (
            SELECT terminal_origen_id, terminal_destino_id, COUNT(DISTINCT marca_id) AS br_cnt
            FROM tarifa
            GROUP BY terminal_origen_id, terminal_destino_id
        ) od;

        IF v_tarifa_cnt <> 10396 OR v_od_cnt <> 2599 OR v_od_bad_br <> 0 THEN
            RAISE EXCEPTION 'F4 FAIL: Expected 10,396 tariffs across 2,599 OD x 4 brands; got cnt=%, od=%, bad_br=%!',
                v_tarifa_cnt, v_od_cnt, v_od_bad_br;
        END IF;
    END IF;

    -- Contiguous tramo.secuencia (1..N) & terminal/minute continuity
    SELECT COUNT(*) INTO v_bad_seq
    FROM (
        SELECT ruta_id, MIN(secuencia) AS mn, MAX(secuencia) AS mx, COUNT(*) AS cnt
        FROM tramo
        GROUP BY ruta_id
        HAVING MIN(secuencia) <> 1 OR MAX(secuencia) <> COUNT(*) OR MIN(min_salida) <> 0
    ) b;
    IF v_bad_seq <> 0 THEN
        RAISE EXCEPTION 'F3 FAIL: % routes have non-contiguous tramo secuencia!', v_bad_seq;
    END IF;

    SELECT COUNT(*) INTO v_bad_chain
    FROM tramo a
    JOIN tramo b ON b.ruta_id = a.ruta_id AND b.secuencia = a.secuencia + 1
    WHERE a.terminal_destino_id <> b.terminal_origen_id
       OR b.min_salida < a.min_llegada;
    IF v_bad_chain <> 0 THEN
        RAISE EXCEPTION 'F3 FAIL: % consecutive tramo pairs break terminal or time continuity!', v_bad_chain;
    END IF;

    -- Explicit GiST zero date-overlap check on scoped tariffs
    WITH scoped_tarifa AS (
        SELECT * FROM tarifa
        WHERE (NOT v_is_pre_m4) OR vigencia_inicio = v_win_ini
    )
    SELECT COUNT(*) INTO v_gist_ovl
    FROM scoped_tarifa a
    JOIN scoped_tarifa b
      ON a.terminal_origen_id = b.terminal_origen_id
     AND a.terminal_destino_id = b.terminal_destino_id
     AND a.marca_id = b.marca_id
     AND a.tarifa_id < b.tarifa_id
     AND daterange(a.vigencia_inicio, a.vigencia_fin, '[]') && daterange(b.vigencia_inicio, b.vigencia_fin, '[]');
    IF v_gist_ovl <> 0 THEN
        RAISE EXCEPTION 'F4 FAIL: Found % overlapping tariff date ranges!', v_gist_ovl;
    END IF;

    -- All sub-spans (s..e) <= full route price (daterange &&)
    WITH scoped_tarifa AS (
        SELECT * FROM tarifa
        WHERE (NOT v_is_pre_m4) OR vigencia_inicio = v_win_ini
    ),
    ruta_range AS (
        SELECT ruta_id, MIN(secuencia) AS mn, MAX(secuencia) AS mx
        FROM tramo
        GROUP BY ruta_id
    ),
    ruta_extremos AS (
        SELECT rr.ruta_id, rr.mn, rr.mx,
               s.terminal_origen_id AS full_orig,
               e.terminal_destino_id AS full_dest
        FROM ruta_range rr
        JOIN tramo s ON s.ruta_id = rr.ruta_id AND s.secuencia = rr.mn
        JOIN tramo e ON e.ruta_id = rr.ruta_id AND e.secuencia = rr.mx
    ),
    sub_pairs AS (
        SELECT DISTINCT re.ruta_id,
               s.terminal_origen_id AS sub_orig,
               e.terminal_destino_id AS sub_dest,
               re.full_orig,
               re.full_dest
        FROM ruta_extremos re
        JOIN tramo s ON s.ruta_id = re.ruta_id
        JOIN tramo e ON e.ruta_id = re.ruta_id AND e.secuencia >= s.secuencia
        WHERE NOT (s.secuencia = re.mn AND e.secuencia = re.mx)
    )
    SELECT COUNT(*) INTO v_sub_anom
    FROM sub_pairs sp
    JOIN scoped_tarifa tf_sub  ON tf_sub.terminal_origen_id = sp.sub_orig AND tf_sub.terminal_destino_id = sp.sub_dest
    JOIN scoped_tarifa tf_full ON tf_full.terminal_origen_id = sp.full_orig AND tf_full.terminal_destino_id = sp.full_dest
                              AND tf_full.marca_id = tf_sub.marca_id
                              AND daterange(tf_sub.vigencia_inicio, tf_sub.vigencia_fin, '[]')
                                  && daterange(tf_full.vigencia_inicio, tf_full.vigencia_fin, '[]')
    WHERE tf_sub.precio_base > tf_full.precio_base;

    IF v_sub_anom <> 0 THEN
        RAISE EXCEPTION 'F4 FAIL: Found % sub-span(s) more expensive than full route!', v_sub_anom;
    END IF;

    -- Directional asymmetry <= 1.5x (daterange &&)
    WITH scoped_tarifa AS (
        SELECT * FROM tarifa
        WHERE (NOT v_is_pre_m4) OR vigencia_inicio = v_win_ini
    )
    SELECT COUNT(*) INTO v_sym_anom
    FROM scoped_tarifa a
    JOIN scoped_tarifa b
      ON a.terminal_origen_id = b.terminal_destino_id
     AND a.terminal_destino_id = b.terminal_origen_id
     AND a.marca_id = b.marca_id
     AND daterange(a.vigencia_inicio, a.vigencia_fin, '[]') && daterange(b.vigencia_inicio, b.vigencia_fin, '[]')
     AND a.tarifa_id < b.tarifa_id
    WHERE GREATEST(a.precio_base, b.precio_base) > LEAST(a.precio_base, b.precio_base) * 1.5;

    IF v_sym_anom <> 0 THEN
        RAISE EXCEPTION 'F4 FAIL: Found % A->B vs B->A tariff pair(s) with > 1.5x asymmetry!', v_sym_anom;
    END IF;

    -- Brand hierarchy: Platino (1) >= GL (3) >= ADO (4) >= AU (2)
    WITH scoped_tarifa AS (
        SELECT * FROM tarifa
        WHERE (NOT v_is_pre_m4) OR vigencia_inicio = v_win_ini
    ),
    piv AS (
        SELECT terminal_origen_id, terminal_destino_id, vigencia_inicio,
               MAX(CASE WHEN marca_id = 1 THEN precio_base END) AS p_plat,
               MAX(CASE WHEN marca_id = 3 THEN precio_base END) AS p_gl,
               MAX(CASE WHEN marca_id = 4 THEN precio_base END) AS p_ado,
               MAX(CASE WHEN marca_id = 2 THEN precio_base END) AS p_au
        FROM scoped_tarifa
        GROUP BY terminal_origen_id, terminal_destino_id, vigencia_inicio
    )
    SELECT COUNT(*) INTO v_brand_bad
    FROM piv
    WHERE (p_plat IS NOT NULL AND p_gl  IS NOT NULL AND p_plat < p_gl)
       OR (p_gl   IS NOT NULL AND p_ado IS NOT NULL AND p_gl   < p_ado)
       OR (p_ado  IS NOT NULL AND p_au  IS NOT NULL AND p_ado  < p_au);

    IF v_brand_bad <> 0 THEN
        RAISE EXCEPTION 'F4/F2 FAIL: % O-D pairs violate brand hierarchy (Platino >= GL >= ADO >= AU)!', v_brand_bad;
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- [6] F7 & F10: Pre-Sale Reservations, Facturas, Infantes, Cupo, Tramos & 80%/20% Disponibilidad
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_is_pre_m4     BOOLEAN;
    v_cr_cnt        INTEGER;
    v_dc_cnt        INTEGER;
    v_pago_cnt      INTEGER;
    v_pago_met      INTEGER;
    v_bol_cnt       INTEGER;
    v_bol_usado     INTEGER;
    v_bol_st        INTEGER;
    v_canc_cnt      INTEGER;
    v_canc_rate     NUMERIC;
    v_canc_st       INTEGER;
    v_canc_ts       INTEGER;
    v_tier_100      INTEGER;
    v_tier_80       INTEGER;
    v_tier_50       INTEGER;
    v_fac_cnt       INTEGER;
    v_fac_min       TEXT;
    v_fac_max       TEXT;
    v_fac_bad_fmt   INTEGER;
    v_pend_act      INTEGER;
    v_bad_cr_win    INTEGER;
    v_bad_pend_exp  INTEGER;
    v_bad_pago_win  INTEGER;
    v_bad_fac_win   INTEGER;
    v_bad_bol_win   INTEGER;
    v_bad_canc_win  INTEGER;
    v_orphan_fac    INTEGER;
    v_fac_tot_bad   INTEGER;
    v_null_uuid     INTEGER;
    v_canc_active   INTEGER;
    v_fac_owner     INTEGER;
    v_cr_tot_bad    INTEGER;
    v_pago_tot_bad  INTEGER;
    v_pago_ts_bad   INTEGER;
    v_exp_pend      INTEGER;
    v_exp_held      INTEGER;
    v_pend_unheld   INTEGER;
    v_bad_seguro    INTEGER;
    v_inf_dc_cnt    INTEGER;
    v_inf_bol_cnt   INTEGER;
    v_inf_seats     INTEGER;
    v_inf_no_corr   INTEGER;
    v_inf_view_bad  INTEGER;
    v_cupo_bad      INTEGER;
    v_oversell      INTEGER;
    v_seated_noseat INTEGER;
    v_dd_bad        INTEGER;
    v_inf_bad_od    INTEGER;
    v_asiento_cnt   BIGINT;
    v_disp_tot      BIGINT;
    v_disp_libre    BIGINT;
    v_disp_bloq     BIGINT;
    v_disp_vend     BIGINT;
    v_disp_cancel_free BIGINT;
    v_disp_80_tot   BIGINT;
    v_bad_bloq      BIGINT;
    v_vend_nobol    BIGINT;
    v_bol_notvend   BIGINT;
    v_dup_sold      BIGINT;
    v_occ_pct       NUMERIC;
    v_lib_pct       NUMERIC;
BEGIN
    SELECT is_pre_m4 INTO v_is_pre_m4 FROM _e2e_ctx;

    IF NOT v_is_pre_m4 THEN
        SELECT COUNT(*) INTO v_cr_cnt FROM carrito_reservacion;
        SELECT COUNT(*) INTO v_dc_cnt FROM detalle_carrito;
        IF v_cr_cnt <> 1500000 OR v_dc_cnt <> 2000000 THEN
            RAISE EXCEPTION 'F10 FAIL: Expected 1,500,000 carritos and 2,000,000 detalles; got %, %!', v_cr_cnt, v_dc_cnt;
        END IF;

        SELECT COUNT(*), COUNT(DISTINCT metodo_pago) INTO v_pago_cnt, v_pago_met FROM pago;
        IF v_pago_cnt < 1400000 OR v_pago_met <> 5 THEN
            RAISE EXCEPTION 'F10 FAIL: Expected pago >= 1,400,000 across 5 methods; got cnt=%, methods=%!', v_pago_cnt, v_pago_met;
        END IF;

        SELECT COUNT(*),
               COUNT(*) FILTER (WHERE estado = 'usado'),
               COUNT(DISTINCT estado)
        INTO v_bol_cnt, v_bol_usado, v_bol_st
        FROM boleto;
        IF v_bol_cnt < 1800000 OR v_bol_cnt > 2000000 OR v_bol_usado <> 0 OR v_bol_st <> 3 THEN
            RAISE EXCEPTION 'F10 FAIL: Expected boleto in [1.8M..2.0M], 0 usado, 3 active/hist states; got cnt=%, usado=%, st=%!',
                v_bol_cnt, v_bol_usado, v_bol_st;
        END IF;

        SELECT COUNT(*) INTO v_canc_cnt FROM cancelacion;
        v_canc_rate := v_canc_cnt::numeric / v_bol_cnt;
        IF v_canc_rate < 0.12 OR v_canc_rate > 0.15 THEN
            RAISE EXCEPTION 'F10 FAIL: Cancelacion rate % out of [0.12, 0.15] (canc=%, bol=%)!',
                ROUND(v_canc_rate, 4), v_canc_cnt, v_bol_cnt;
        END IF;

        SELECT COUNT(*), MIN(folio_factura), MAX(folio_factura),
               COUNT(*) FILTER (WHERE folio_factura !~ '^FAC-[0-9]{7}$')
        INTO v_fac_cnt, v_fac_min, v_fac_max, v_fac_bad_fmt
        FROM factura;
        IF v_fac_cnt <> 1000000 OR v_fac_min <> 'FAC-0000001' OR v_fac_max <> 'FAC-1000000' OR v_fac_bad_fmt <> 0 THEN
            RAISE EXCEPTION 'F10 FAIL: Expected 1,000,000 invoices FAC-0000001..FAC-1000000; got cnt=%, min=%, max=%, bad_fmt=%!',
                v_fac_cnt, v_fac_min, v_fac_max, v_fac_bad_fmt;
        END IF;

        SELECT COUNT(*) INTO v_pend_act
        FROM carrito_reservacion
        WHERE estado = 'pendiente' AND expira_en > TIMESTAMP '2026-12-14 00:00:00';
        IF v_pend_act <= 0 THEN
            RAISE EXCEPTION 'F10 FAIL: Expected > 0 active pendiente carts with expira_en > 2026-12-14 00:00:00!';
        END IF;
    ELSE
        SELECT COUNT(*) FILTER (WHERE estado = 'usado'), COUNT(DISTINCT estado)
        INTO v_bol_usado, v_bol_st
        FROM boleto;
        IF v_bol_usado <> 0 OR v_bol_st <> 3 THEN
            RAISE EXCEPTION 'F10(PRE_M4) FAIL: Expected 0 usado and 3 boleto states (vigente,cancelado,cambiado), got usado=%, st=%!',
                v_bol_usado, v_bol_st;
        END IF;
    END IF;

    -- Pre-sale 90d cutoff (< 2026-12-14 00:00:00)
    SELECT COUNT(*) INTO v_bad_cr_win
    FROM carrito_reservacion
    WHERE fecha_creacion < TIMESTAMP '2026-09-15 00:00:00'
       OR fecha_creacion >= TIMESTAMP '2026-12-14 00:00:00';

    SELECT COUNT(*) INTO v_bad_pend_exp
    FROM carrito_reservacion
    WHERE estado = 'pendiente' AND expira_en <= TIMESTAMP '2026-12-14 00:00:00';

    SELECT COUNT(*) INTO v_bad_pago_win FROM pago WHERE fecha_hora >= TIMESTAMP '2026-12-14 00:00:00';
    SELECT COUNT(*) INTO v_bad_fac_win  FROM factura WHERE fecha >= TIMESTAMP '2026-12-14 00:00:00';
    SELECT COUNT(*) INTO v_bad_bol_win  FROM boleto WHERE fecha_emision >= TIMESTAMP '2026-12-14 00:00:00';
    SELECT COUNT(*) INTO v_bad_canc_win FROM cancelacion WHERE fecha_cancelacion >= TIMESTAMP '2026-12-14 00:00:00';

    IF v_bad_cr_win <> 0 OR v_bad_pend_exp <> 0 OR v_bad_pago_win <> 0
       OR v_bad_fac_win <> 0 OR v_bad_bol_win <> 0 OR v_bad_canc_win <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: Pre-sale cutoff (< 2026-12-14 00:00:00) violated (cr=%, pend_exp=%, pago=%, fac=%, bol=%, canc=%)!',
            v_bad_cr_win, v_bad_pend_exp, v_bad_pago_win, v_bad_fac_win, v_bad_bol_win, v_bad_canc_win;
    END IF;

    -- Cancellation states, timestamps & refund tiers
    SELECT COUNT(DISTINCT estado_reembolso), COUNT(DISTINCT fecha_cancelacion)
    INTO v_canc_st, v_canc_ts
    FROM cancelacion
    WHERE estado_reembolso IN ('reembolsado', 'abonado', 'pendiente');
    IF v_canc_st < 3 OR v_canc_ts < 3 THEN
        RAISE EXCEPTION 'F10 FAIL: Missing cancelacion states (%) or single-timestamp anomaly (%)!', v_canc_st, v_canc_ts;
    END IF;

    SELECT COUNT(*) FILTER (WHERE dc.precio > 0 AND ABS(cn.monto_reembolso - ROUND(dc.precio * 1.00, 2)) <= 0.05),
           COUNT(*) FILTER (WHERE dc.precio > 0 AND ABS(cn.monto_reembolso - ROUND(dc.precio * 0.80, 2)) <= 0.05),
           COUNT(*) FILTER (WHERE dc.precio > 0 AND ABS(cn.monto_reembolso - ROUND(dc.precio * 0.50, 2)) <= 0.05)
    INTO v_tier_100, v_tier_80, v_tier_50
    FROM cancelacion cn
    JOIN boleto b ON b.boleto_id = cn.boleto_id
    JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id;
    IF v_tier_100 = 0 OR v_tier_80 = 0 OR v_tier_50 = 0 THEN
        RAISE EXCEPTION 'F10 FAIL: Missing refund tier(s): 100%%=%, 80%%=%, 50%%=%!', v_tier_100, v_tier_80, v_tier_50;
    END IF;

    -- Aggregated CTE invoice checks: 0 orphans, exact total = SUM(dc.precio), uuid_sat, owner alignment
    WITH fac_bol AS (
        SELECT b.folio_factura,
               COUNT(*) AS bol_cnt,
               SUM(dc.precio) AS sum_precio,
               COUNT(*) FILTER (WHERE b.estado IN ('vigente', 'usado')) AS active_cnt
        FROM boleto b
        JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
        WHERE b.folio_factura IS NOT NULL
        GROUP BY b.folio_factura
    )
    SELECT COUNT(*) FILTER (WHERE COALESCE(fb.bol_cnt, 0) = 0),
           COUNT(*) FILTER (WHERE fb.bol_cnt > 0 AND f.total <> fb.sum_precio),
           COUNT(*) FILTER (WHERE f.estatus = 'vigente' AND f.uuid_sat IS NULL),
           COUNT(*) FILTER (WHERE f.estatus = 'cancelada' AND COALESCE(fb.active_cnt, 0) > 0)
    INTO v_orphan_fac, v_fac_tot_bad, v_null_uuid, v_canc_active
    FROM factura f
    LEFT JOIN fac_bol fb ON fb.folio_factura = f.folio_factura;

    IF v_orphan_fac <> 0 OR v_fac_tot_bad <> 0 OR v_null_uuid <> 0 OR v_canc_active <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: Invoice audit failed (orphan=%, total_bad=%, null_uuid=%, canc_active=%)!',
            v_orphan_fac, v_fac_tot_bad, v_null_uuid, v_canc_active;
    END IF;

    SELECT COUNT(*) INTO v_fac_owner
    FROM boleto b
    JOIN factura f ON f.folio_factura = b.folio_factura
    JOIN contribuyente cb ON cb.contribuyente_id = f.contribuyente_id
    JOIN cuenta cu ON cu.cuenta_id = cb.cuenta_id
    JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
    JOIN carrito_reservacion cr ON cr.reservacion_id = dc.reservacion_id
    WHERE cu.cliente_id <> cr.cliente_id;
    IF v_fac_owner <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: % invoiced tickets belong to a different cliente than factura.contribuyente!', v_fac_owner;
    END IF;

    -- Cart & Payment CTE reconciliation
    WITH dc_sum AS (
        SELECT reservacion_id,
               COALESCE(SUM(precio) FILTER (WHERE estado <> 'cambiado'), 0.00) AS expected_total
        FROM detalle_carrito
        GROUP BY reservacion_id
    )
    SELECT COUNT(*) INTO v_cr_tot_bad
    FROM carrito_reservacion cr
    LEFT JOIN dc_sum ds ON ds.reservacion_id = cr.reservacion_id
    WHERE cr.total <> COALESCE(ds.expected_total, 0.00);
    IF v_cr_tot_bad <> 0 THEN
        RAISE EXCEPTION 'F10/F11 FAIL: % carts have total <> SUM(detalle_carrito.precio WHERE estado<>''cambiado'')!', v_cr_tot_bad;
    END IF;

    WITH p_sum AS (
        SELECT reservacion_id,
               COALESCE(SUM(monto) FILTER (WHERE estado IN ('aprobado', 'reembolsado')), 0.00) AS paid_sum
        FROM pago
        GROUP BY reservacion_id
    )
    SELECT COUNT(*) INTO v_pago_tot_bad
    FROM carrito_reservacion cr
    LEFT JOIN p_sum ps ON ps.reservacion_id = cr.reservacion_id
    WHERE cr.estado = 'pagado'
      AND cr.total <> COALESCE(ps.paid_sum, 0.00);
    IF v_pago_tot_bad <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: % paid carts have total <> SUM(aprobado/reembolsado pagos)!', v_pago_tot_bad;
    END IF;

    SELECT COUNT(*) INTO v_pago_ts_bad
    FROM pago p
    JOIN carrito_reservacion cr ON cr.reservacion_id = p.reservacion_id
    WHERE p.fecha_hora < cr.fecha_creacion OR p.fecha_hora > cr.expira_en;
    IF v_pago_ts_bad <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: % pagos fall outside [cr.fecha_creacion, cr.expira_en]!', v_pago_ts_bad;
    END IF;

    -- Expired carts & active holds
    SELECT COUNT(*) INTO v_exp_pend
    FROM carrito_reservacion cr
    JOIN detalle_carrito dc ON dc.reservacion_id = cr.reservacion_id
    WHERE cr.estado = 'expirado' AND dc.estado = 'pendiente';
    IF v_exp_pend <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: % expired carts still have pendiente detalle_carrito!', v_exp_pend;
    END IF;

    SELECT COUNT(*) INTO v_exp_held
    FROM detalle_carrito dc
    JOIN detalle_disponibilidad dd ON dd.detalle_id = dc.detalle_id
    JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
    WHERE d.estado = 'bloqueado'
      AND NOT EXISTS (
          SELECT 1
          FROM detalle_disponibilidad dd2
          JOIN detalle_carrito dc2 ON dc2.detalle_id = dd2.detalle_id
          WHERE dd2.disponibilidad_id = d.disponibilidad_id
            AND dc2.estado = 'pendiente'
      );
    IF v_exp_held <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: % detalle_disponibilidad rows hold bloqueado seats without an active pendiente detail!', v_exp_held;
    END IF;

    SELECT COUNT(*) INTO v_pend_unheld
    FROM detalle_carrito dc
    JOIN carrito_reservacion cr ON cr.reservacion_id = dc.reservacion_id
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    JOIN detalle_disponibilidad dd ON dd.detalle_id = dc.detalle_id
    JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
    WHERE dc.estado = 'pendiente'
      AND cr.estado = 'pendiente'
      AND cp.ocupa_asiento = TRUE
      AND (d.estado <> 'bloqueado' OR d.bloqueo_expira IS DISTINCT FROM cr.expira_en);
    IF v_pend_unheld <> 0 THEN
        RAISE EXCEPTION 'F10/F11 FAIL: % active pendiente seated holds do not match disponibilidad bloqueado/expira_en!', v_pend_unheld;
    END IF;

    -- Positive seguro=TRUE surcharge
    SELECT COUNT(*) INTO v_bad_seguro
    FROM detalle_carrito dc
    JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
    JOIN tipo_tarifa tt ON tt.tipo_tarifa_id = dc.tipo_tarifa_id
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    WHERE dc.seguro = TRUE
      AND dc.precio <= ROUND(tf.precio_base * (1 - tt.porcentaje_descuento / 100.0) * (1 - cp.porcentaje_descuento / 100.0), 2);
    IF v_bad_seguro <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: % seguro=TRUE items do not include a positive insurance surcharge!', v_bad_seguro;
    END IF;

    -- Infante (ocupa_asiento = FALSE): >0 details & tickets, 0 seats, valid corrida_id & v_boleto_corrida inclusion
    SELECT COUNT(*) INTO v_inf_dc_cnt
    FROM detalle_carrito dc
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    WHERE cp.ocupa_asiento = FALSE;

    SELECT COUNT(*) INTO v_inf_bol_cnt
    FROM boleto b
    JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    WHERE cp.ocupa_asiento = FALSE;

    SELECT COUNT(*) INTO v_inf_seats
    FROM detalle_carrito dc
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    JOIN detalle_disponibilidad dd ON dd.detalle_id = dc.detalle_id
    WHERE cp.ocupa_asiento = FALSE;

    SELECT COUNT(*) INTO v_inf_no_corr
    FROM boleto b
    JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    LEFT JOIN corrida co ON co.corrida_id = dc.corrida_id
    WHERE cp.ocupa_asiento = FALSE AND co.corrida_id IS NULL;

    IF v_inf_dc_cnt = 0 OR v_inf_bol_cnt = 0 OR v_inf_seats <> 0 OR v_inf_no_corr <> 0 THEN
        RAISE EXCEPTION 'F1/F10 FAIL: Infante invariant failed (dc=%, bol=%, seats=%, no_corr=%)!',
            v_inf_dc_cnt, v_inf_bol_cnt, v_inf_seats, v_inf_no_corr;
    END IF;

    IF to_regclass('public.v_boleto_corrida') IS NOT NULL THEN
        EXECUTE $v$
            SELECT COUNT(*)
            FROM boleto b
            JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
            JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
            LEFT JOIN public.v_boleto_corrida vbc ON vbc.boleto_id = b.boleto_id
            WHERE cp.ocupa_asiento = FALSE
              AND (vbc.boleto_id IS NULL OR vbc.corrida_id IS DISTINCT FROM dc.corrida_id)
        $v$ INTO v_inf_view_bad;
        IF v_inf_view_bad <> 0 THEN
            RAISE EXCEPTION 'F1/F13 FAIL: % Infante ticket(s) missing or corrida_id-mismatched in public.v_boleto_corrida!', v_inf_view_bad;
        END IF;
    END IF;

    -- cupo_por_corrida via dc.corrida_id (pendiente + pagado)
    SELECT COUNT(*) INTO v_cupo_bad
    FROM (
        SELECT dc.corrida_id, dc.categoria_id, COUNT(*) AS cnt, cp.cupo_por_corrida
        FROM detalle_carrito dc
        JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
        WHERE dc.estado IN ('pendiente', 'pagado')
          AND cp.cupo_por_corrida IS NOT NULL
        GROUP BY dc.corrida_id, dc.categoria_id, cp.cupo_por_corrida
        HAVING COUNT(*) > cp.cupo_por_corrida
    ) q;
    IF v_cupo_bad <> 0 THEN
        RAISE EXCEPTION 'F11 FAIL: % (corrida_id, categoria_id) pairs exceed cupo_por_corrida!', v_cupo_bad;
    END IF;

    -- Zero double-booking on active detalle_carrito rows
    SELECT COUNT(*) INTO v_oversell
    FROM (
        SELECT dd.disponibilidad_id
        FROM detalle_disponibilidad dd
        JOIN detalle_carrito dc ON dc.detalle_id = dd.detalle_id
        WHERE dc.estado IN ('pendiente', 'pagado')
        GROUP BY dd.disponibilidad_id
        HAVING COUNT(*) > 1
    ) o;
    IF v_oversell <> 0 THEN
        RAISE EXCEPTION 'F10/F11 FAIL: % disponibilidad slots oversold by active detalle_carrito rows!', v_oversell;
    END IF;

    -- Single-pass dd_agg (ARRAY_AGG): 1 asiento, 1 corrida matching dc.corrida_id, contiguous tramos, ruta & tariff OD/marca
    WITH dd_agg AS (
        SELECT dd.detalle_id,
               COUNT(*) AS n_rows,
               COUNT(DISTINCT a.asiento_id) AS n_asientos,
               MIN(a.asiento_id) AS asiento_id,
               COUNT(DISTINCT a.corrida_id) AS n_corridas,
               MIN(a.corrida_id) AS dd_corrida_id,
               COUNT(DISTINCT tr.ruta_id) AS n_rutas,
               MIN(tr.ruta_id) AS dd_ruta_id,
               COUNT(DISTINCT tr.secuencia) AS n_seq,
               MIN(tr.secuencia) AS min_seq,
               MAX(tr.secuencia) AS max_seq,
               (ARRAY_AGG(tr.terminal_origen_id ORDER BY tr.secuencia ASC))[1] AS start_orig_id,
               (ARRAY_AGG(tr.terminal_destino_id ORDER BY tr.secuencia DESC))[1] AS end_dest_id
        FROM detalle_disponibilidad dd
        JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
        JOIN asiento a ON a.asiento_id = d.asiento_id
        JOIN tramo tr ON tr.tramo_id = d.tramo_id
        GROUP BY dd.detalle_id
    )
    SELECT COUNT(*) FILTER (WHERE cp.ocupa_asiento = TRUE AND dc.estado IN ('pendiente', 'pagado') AND da.detalle_id IS NULL),
           COUNT(*) FILTER (WHERE da.detalle_id IS NOT NULL AND (
               da.n_asientos <> 1
               OR da.n_corridas <> 1
               OR da.dd_corrida_id <> dc.corrida_id
               OR da.n_rutas <> 1
               OR da.dd_ruta_id <> co.ruta_id
               OR da.n_rows <> (da.max_seq - da.min_seq + 1)
               OR da.n_seq <> (da.max_seq - da.min_seq + 1)
               OR da.start_orig_id <> tf.terminal_origen_id
               OR da.end_dest_id <> tf.terminal_destino_id
               OR tf.marca_id <> ab.marca_id
               OR co.fecha_hora_salida::date < tf.vigencia_inicio
               OR co.fecha_hora_salida::date > tf.vigencia_fin
           ))
    INTO v_seated_noseat, v_dd_bad
    FROM detalle_carrito dc
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    JOIN corrida co ON co.corrida_id = dc.corrida_id
    JOIN autobus ab ON ab.autobus_id = co.autobus_id
    JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
    LEFT JOIN dd_agg da ON da.detalle_id = dc.detalle_id;

    IF v_seated_noseat <> 0 OR v_dd_bad <> 0 THEN
        RAISE EXCEPTION 'F11 FAIL: detalle_disponibilidad integrity failed (seated_without_seat=%, bad_tramos_or_tarifa=%)!',
            v_seated_noseat, v_dd_bad;
    END IF;

    -- Infante tariff OD & marca alignment with dc.corrida_id
    SELECT COUNT(*) INTO v_inf_bad_od
    FROM detalle_carrito dc
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    JOIN corrida co ON co.corrida_id = dc.corrida_id
    JOIN autobus ab ON ab.autobus_id = co.autobus_id
    JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
    WHERE cp.ocupa_asiento = FALSE
      AND dc.estado IN ('pendiente', 'pagado')
      AND (
          tf.marca_id <> ab.marca_id
          OR co.fecha_hora_salida::date < tf.vigencia_inicio
          OR co.fecha_hora_salida::date > tf.vigencia_fin
          OR NOT EXISTS (
              SELECT 1
              FROM tramo ts
              JOIN tramo te ON te.ruta_id = ts.ruta_id AND te.secuencia >= ts.secuencia
              WHERE ts.ruta_id = co.ruta_id
                AND ts.terminal_origen_id = tf.terminal_origen_id
                AND te.terminal_destino_id = tf.terminal_destino_id
          )
      );
    IF v_inf_bad_od <> 0 THEN
        RAISE EXCEPTION 'F11 FAIL: % Infante details have tariff marca or OD mismatch vs corrida!', v_inf_bad_od;
    END IF;

    -- Single-pass disponibilidad (~55.5M+) + asiento (~43.35M+) audit
    IF NOT v_is_pre_m4 THEN
        SELECT COUNT(*) INTO v_asiento_cnt FROM asiento;
        IF v_asiento_cnt < 43000000 THEN
            RAISE EXCEPTION 'F7 FAIL: Expected >= 43,000,000 asientos, got %!', v_asiento_cnt;
        END IF;
    END IF;

    WITH active_sold_dd AS MATERIALIZED (
        SELECT dd.disponibilidad_id, COUNT(*) AS cnt
        FROM boleto b
        JOIN detalle_disponibilidad dd ON dd.detalle_id = b.detalle_id
        WHERE b.estado IN ('vigente', 'usado')
        GROUP BY dd.disponibilidad_id
    ),
    canceled_release AS MATERIALIZED (
        SELECT DISTINCT dd.disponibilidad_id
        FROM detalle_disponibilidad dd
        JOIN boleto b ON b.detalle_id = dd.detalle_id
        JOIN cancelacion ca ON ca.boleto_id = b.boleto_id
        WHERE b.estado = 'cancelado'
    )
    SELECT COUNT(*),
           COUNT(*) FILTER (WHERE d.estado = 'libre'),
           COUNT(*) FILTER (WHERE d.estado = 'bloqueado'),
           COUNT(*) FILTER (WHERE d.estado = 'vendido'),
           COUNT(*) FILTER (WHERE d.estado = 'libre' AND cr.disponibilidad_id IS NOT NULL),
           COUNT(*) FILTER (WHERE (d.estado = 'bloqueado' AND d.bloqueo_expira IS NULL)
                               OR (d.estado <> 'bloqueado' AND d.bloqueo_expira IS NOT NULL)),
           COUNT(*) FILTER (WHERE d.estado = 'vendido' AND a.disponibilidad_id IS NULL),
           COUNT(*) FILTER (WHERE d.estado <> 'vendido' AND a.disponibilidad_id IS NOT NULL),
           COUNT(*) FILTER (WHERE COALESCE(a.cnt, 0) > 1)
    INTO v_disp_tot, v_disp_libre, v_disp_bloq, v_disp_vend,
         v_disp_cancel_free, v_bad_bloq, v_vend_nobol, v_bol_notvend, v_dup_sold
    FROM disponibilidad d
    LEFT JOIN active_sold_dd a ON a.disponibilidad_id = d.disponibilidad_id
    LEFT JOIN canceled_release cr ON cr.disponibilidad_id = d.disponibilidad_id;

    IF v_bad_bloq <> 0 OR v_vend_nobol <> 0 OR v_bol_notvend <> 0 OR v_dup_sold <> 0 THEN
        RAISE EXCEPTION 'F7 FAIL: disponibilidad coherence failed (bad_bloq=%, vend_nobol=%, bol_notvend=%, dup_sold=%)!',
            v_bad_bloq, v_vend_nobol, v_bol_notvend, v_dup_sold;
    END IF;

    IF NOT v_is_pre_m4 THEN
        IF v_disp_tot < 55000000 THEN
            RAISE EXCEPTION 'F7 FAIL: Expected >= 55,000,000 disponibilidad rows, got %!', v_disp_tot;
        END IF;

        v_disp_80_tot := v_disp_tot - v_disp_cancel_free;
        v_occ_pct := (v_disp_vend + v_disp_bloq) * 100.0 / v_disp_80_tot;
        v_lib_pct := (v_disp_libre - v_disp_cancel_free) * 100.0 / v_disp_80_tot;

        IF v_disp_vend <= 0 OR v_disp_bloq <= 0 OR v_disp_libre - v_disp_cancel_free <= 0
           OR ABS(v_occ_pct - 80.0) > 0.5 OR ABS(v_lib_pct - 20.0) > 0.5 THEN
            RAISE EXCEPTION 'F7 FAIL: 80%%/20%% occupancy excluding cancelled releases out of bounds (total=%, excluded_cancelled_free=%, denominator=%, vend=%, bloq=%, libre_total=%, occ_pct=%, lib_pct=%)!',
                v_disp_tot, v_disp_cancel_free, v_disp_80_tot, v_disp_vend, v_disp_bloq,
                v_disp_libre, ROUND(v_occ_pct, 2), ROUND(v_lib_pct, 2);
        END IF;
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- [7] F9 & F10: Saldo Max Vigencias, 1:1 Ledger & Implied Initial Balance
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_is_pre_m4   BOOLEAN;
    v_sm_cnt      INTEGER;
    v_dsm_cnt     INTEGER;
    v_bad_vig     INTEGER;
    v_neg_bal     INTEGER;
    v_sm_pay_cnt  INTEGER;
    v_abono_cnt   INTEGER;
    v_miss_abono  INTEGER;
    v_miss_cargo  INTEGER;
    v_bad_amt     INTEGER;
    v_bad_wallet  INTEGER;
    v_neg_init    INTEGER;
BEGIN
    SELECT is_pre_m4 INTO v_is_pre_m4 FROM _e2e_ctx;

    IF NOT v_is_pre_m4 THEN
        SELECT COUNT(*) INTO v_sm_cnt FROM saldo_max;
        SELECT COUNT(*) INTO v_dsm_cnt FROM detalle_saldo_max;
        IF v_sm_cnt <> 1000000 OR v_dsm_cnt <= 0 THEN
            RAISE EXCEPTION 'F9/F10 FAIL: Expected 1,000,000 saldo_max wallets and >0 detalle_saldo_max; got %, %!',
                v_sm_cnt, v_dsm_cnt;
        END IF;
    END IF;

    SELECT COUNT(*) INTO v_bad_vig
    FROM saldo_max
    WHERE fecha_vigencia < DATE '2026-12-14' OR fecha_vigencia < fecha_creacion::date;
    IF v_bad_vig <> 0 THEN
        RAISE EXCEPTION 'F9 FAIL: % saldo_max wallets have expired or invalid vigencia!', v_bad_vig;
    END IF;

    SELECT COUNT(*) INTO v_neg_bal FROM saldo_max WHERE saldo < 0;
    IF v_neg_bal <> 0 THEN
        RAISE EXCEPTION 'F9 FAIL: % saldo_max wallets have negative balance!', v_neg_bal;
    END IF;

    SELECT COUNT(*) INTO v_sm_pay_cnt FROM pago WHERE metodo_pago = 'saldo_max' AND estado IN ('aprobado', 'reembolsado') AND monto > 0;
    SELECT COUNT(*) INTO v_abono_cnt  FROM cancelacion WHERE estado_reembolso = 'abonado' AND monto_reembolso > 0;
    IF v_sm_pay_cnt = 0 OR v_abono_cnt = 0 THEN
        RAISE EXCEPTION 'F10 FAIL: Expected >0 saldo_max payments (%) and >0 abonado cancellations (%)!', v_sm_pay_cnt, v_abono_cnt;
    END IF;

    SELECT COUNT(*) INTO v_dsm_cnt FROM detalle_saldo_max;
    IF v_dsm_cnt <> (v_sm_pay_cnt + v_abono_cnt) THEN
        RAISE EXCEPTION 'F10 FAIL: detalle_saldo_max row count (%) <> expected pagos (%) + abonos (%)!',
            v_dsm_cnt, v_sm_pay_cnt, v_abono_cnt;
    END IF;

    SELECT COUNT(*) INTO v_miss_abono
    FROM cancelacion cn
    WHERE cn.estado_reembolso = 'abonado' AND cn.monto_reembolso > 0
      AND NOT EXISTS (SELECT 1 FROM detalle_saldo_max d WHERE d.cancelacion_id = cn.cancelacion_id);

    SELECT COUNT(*) INTO v_miss_cargo
    FROM pago p
    WHERE p.metodo_pago = 'saldo_max' AND p.estado IN ('aprobado', 'reembolsado') AND p.monto > 0
      AND NOT EXISTS (SELECT 1 FROM detalle_saldo_max d WHERE d.pago_id = p.pago_id);

    SELECT (SELECT COUNT(*) FROM detalle_saldo_max d JOIN cancelacion cn ON cn.cancelacion_id = d.cancelacion_id
            WHERE d.tipo_movimiento <> 'abono' OR d.monto <> cn.monto_reembolso)
         + (SELECT COUNT(*) FROM detalle_saldo_max d JOIN pago p ON p.pago_id = d.pago_id
            WHERE d.tipo_movimiento <> 'cargo' OR d.monto <> p.monto)
    INTO v_bad_amt;

    SELECT (SELECT COUNT(*) FROM detalle_saldo_max d
            JOIN cancelacion cn ON cn.cancelacion_id = d.cancelacion_id
            JOIN boleto b ON b.boleto_id = cn.boleto_id
            JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
            JOIN carrito_reservacion cr ON cr.reservacion_id = dc.reservacion_id
            LEFT JOIN cuenta cu ON cu.cliente_id = cr.cliente_id
            LEFT JOIN saldo_max sm ON sm.cuenta_id = cu.cuenta_id
            WHERE d.saldo_max_id IS DISTINCT FROM sm.saldo_max_id)
         + (SELECT COUNT(*) FROM detalle_saldo_max d
            JOIN pago p ON p.pago_id = d.pago_id
            JOIN carrito_reservacion cr ON cr.reservacion_id = p.reservacion_id
            LEFT JOIN cuenta cu ON cu.cliente_id = cr.cliente_id
            LEFT JOIN saldo_max sm ON sm.cuenta_id = cu.cuenta_id
            WHERE d.saldo_max_id IS DISTINCT FROM sm.saldo_max_id)
    INTO v_bad_wallet;

    IF v_miss_abono <> 0 OR v_miss_cargo <> 0 OR v_bad_amt <> 0 OR v_bad_wallet <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: Saldo Max ledger mismatch (miss_abono=%, miss_cargo=%, bad_amt=%, bad_wallet=%)!',
            v_miss_abono, v_miss_cargo, v_bad_amt, v_bad_wallet;
    END IF;

    -- Implied initial balance >= 0 via aggregated CTE LEFT JOIN
    WITH led AS (
        SELECT saldo_max_id,
               COALESCE(SUM(CASE WHEN tipo_movimiento = 'abono' THEN monto ELSE -monto END), 0) AS net_mov
        FROM detalle_saldo_max
        GROUP BY saldo_max_id
    )
    SELECT COUNT(*) INTO v_neg_init
    FROM saldo_max sm
    LEFT JOIN led l ON l.saldo_max_id = sm.saldo_max_id
    WHERE (sm.saldo - COALESCE(l.net_mov, 0)) < 0;

    IF v_neg_init <> 0 THEN
        RAISE EXCEPTION 'F10 FAIL: % saldo_max wallets have negative implied initial balance!', v_neg_init;
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- [8] F7/F14 Performance-Safe Seat Availability Query (JOIN LATERAL)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_found_corrida INTEGER;
    v_found_asiento INTEGER;
BEGIN
    SELECT co.corrida_id, lat.asiento_id
    INTO v_found_corrida, v_found_asiento
    FROM corrida co
    CROSS JOIN LATERAL (
        SELECT a.asiento_id
        FROM asiento a
        WHERE a.corrida_id = co.corrida_id
          AND EXISTS (
              SELECT 1
              FROM disponibilidad d0
              WHERE d0.asiento_id = a.asiento_id
          )
          AND NOT EXISTS (
              SELECT 1
              FROM disponibilidad d
              WHERE d.asiento_id = a.asiento_id
                AND d.estado <> 'libre'
          )
        ORDER BY a.asiento_id
        LIMIT 1
    ) lat
    WHERE co.estado = 'programada'
    ORDER BY co.corrida_id
    LIMIT 1;

    IF v_found_corrida IS NULL OR v_found_asiento IS NULL THEN
        RAISE EXCEPTION 'F7/F14 FAIL: Performance-safe JOIN LATERAL availability lookup returned no free seat!';
    END IF;
END $$;

DO $$
BEGIN
    RAISE NOTICE '01_e2e_operativo.sql PASSED (mode=%, rolling back transaction cleanly).',
        CASE WHEN (SELECT is_pre_m4 FROM _e2e_ctx) THEN 'PRE_M4' ELSE 'FULL' END;
END $$;

ROLLBACK;
