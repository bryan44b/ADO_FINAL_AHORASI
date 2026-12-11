-- =====================================================================
-- ADO_FINAL_AHORASI | E2E Test 02: Transactional End-to-End Workflows
-- =====================================================================
-- Executes genuine DML workflows inside BEGIN; ... ROLLBACK; with
-- SAVEPOINTs against PostgreSQL 18 (ado_terminada / scratch DB) with
-- all 4 active triggers enabled:
--   1. trg_bloquear_asiento
--   2. trg_validar_tramos_tarifa (DEFERRABLE INITIALLY DEFERRED)
--   3. trg_validar_cupo_categoria
--   4. trg_recalcular_total_carrito
-- Zero persistent database mutation.
-- =====================================================================

\set ON_ERROR_STOP on
SET client_encoding = 'UTF8';

BEGIN;

-- ---------------------------------------------------------------------
-- [Workflow 1] Full Booking Flow (4 Triggers + detalle_carrito.corrida_id):
--              Multi-passenger (Adulto+seguro, INAPAM, Infante+seguro) ->
--              trg_bloquear_asiento -> trg_recalcular_total_carrito ->
--              trg_validar_tramos_tarifa -> trg_validar_cupo_categoria ->
--              Failed Payment Retry -> Split Saldo Max + Card ->
--              Sell Seats -> CFDI Factura -> 3 Tickets (0 usado) ->
--              Cargo Ledger
-- ---------------------------------------------------------------------
SAVEPOINT sp_wf1;
DO $$
DECLARE
    v_cli_id      INTEGER;
    v_cta_id      INTEGER;
    v_sm_id       INTEGER;
    v_sm_bal_ini  NUMERIC(10,2);
    v_cb_id       INTEGER;
    v_rfc         VARCHAR(13);
    v_rs          VARCHAR(150);
    v_reg         VARCHAR(5);
    v_uso         VARCHAR(5);
    v_cp          VARCHAR(10);
    v_ruta_id     INTEGER;
    v_tramo_id    INTEGER;
    v_marca_id    INTEGER;
    v_bus_id      INTEGER;
    v_tarifa_id   INTEGER;
    v_precio_base NUMERIC(10,2);
    v_tf_ini      DATE;
    v_tf_fin      DATE;
    v_salida      TIMESTAMP;
    v_corrida_id  INTEGER;
    v_asiento_1   INTEGER;
    v_asiento_2   INTEGER;
    v_disp_1      INTEGER;
    v_disp_2      INTEGER;
    v_res_id      INTEGER;
    v_det_1       INTEGER;
    v_det_2       INTEGER;
    v_det_3       INTEGER;
    v_tt_reg      INTEGER;
    v_cat_ad      INTEGER;
    v_cat_inapam  INTEGER;
    v_inapam_cupo SMALLINT;
    v_cat_inf     INTEGER;
    v_p1          NUMERIC(10,2);
    v_p2          NUMERIC(10,2);
    v_p3          NUMERIC(10,2);
    v_total       NUMERIC(10,2);
    v_calc_total  NUMERIC(10,2);
    v_sm_amt      NUMERIC(10,2);
    v_card_amt    NUMERIC(10,2);
    v_pago_rej    INTEGER;
    v_pago_sm     INTEGER;
    v_pago_card   INTEGER;
    v_sub         NUMERIC(10,2);
    v_imp         NUMERIC(10,2);
    v_sm_bal_fin  NUMERIC(10,2);
    v_inapam_cnt  INTEGER;
    v_inf_dd      INTEGER;
    v_bol_cnt     INTEGER;
    v_usado_cnt   INTEGER;
    v_vbc_cnt     INTEGER;
    v_now         TIMESTAMP;
    v_exp         TIMESTAMP;
BEGIN
    SELECT cl.cliente_id, cu.cuenta_id, sm.saldo_max_id, sm.saldo,
           cb.contribuyente_id, cb.rfc, cb.razon_social, cb.regimen_fiscal, cb.uso_cfdi, cb.codigo_postal
    INTO v_cli_id, v_cta_id, v_sm_id, v_sm_bal_ini,
         v_cb_id, v_rfc, v_rs, v_reg, v_uso, v_cp
    FROM contribuyente cb
    JOIN cuenta cu ON cu.cuenta_id = cb.cuenta_id
    JOIN cliente cl ON cl.cliente_id = cu.cliente_id
    JOIN saldo_max sm ON sm.cuenta_id = cu.cuenta_id
    WHERE sm.saldo >= 500.00
      AND sm.fecha_vigencia >= DATE '2026-12-20'
    ORDER BY cb.contribuyente_id
    LIMIT 1;

    -- Dynamically find a 1-tramo route + valid tariff + active bus of same marca
    SELECT t.ruta_id, t.tramo_id, tf.marca_id, tf.tarifa_id, tf.precio_base,
           tf.vigencia_inicio, tf.vigencia_fin
    INTO v_ruta_id, v_tramo_id, v_marca_id, v_tarifa_id, v_precio_base, v_tf_ini, v_tf_fin
    FROM tramo t
    JOIN (SELECT ruta_id FROM tramo GROUP BY ruta_id HAVING COUNT(*) = 1) r1 ON r1.ruta_id = t.ruta_id
    JOIN tarifa tf ON tf.terminal_origen_id = t.terminal_origen_id
                  AND tf.terminal_destino_id = t.terminal_destino_id
    WHERE tf.vigencia_fin >= GREATEST(tf.vigencia_inicio + 6, DATE '2026-12-20')
      AND EXISTS (SELECT 1 FROM autobus ab WHERE ab.marca_id = tf.marca_id AND ab.estado_autobus = 'activo')
    ORDER BY t.ruta_id, tf.marca_id, tf.tarifa_id
    LIMIT 1;

    SELECT autobus_id INTO v_bus_id
    FROM autobus
    WHERE marca_id = v_marca_id AND estado_autobus = 'activo'
    ORDER BY autobus_id LIMIT 1;

    SELECT tipo_tarifa_id INTO v_tt_reg FROM tipo_tarifa WHERE nombre = 'Tarifa Regular';
    SELECT categoria_id INTO v_cat_ad FROM categoria_pasajero WHERE nombre = 'Adulto';
    SELECT categoria_id, cupo_por_corrida INTO v_cat_inapam, v_inapam_cupo
    FROM categoria_pasajero WHERE nombre ILIKE 'INAPAM%' LIMIT 1;
    SELECT categoria_id INTO v_cat_inf FROM categoria_pasajero WHERE ocupa_asiento = FALSE LIMIT 1;

    IF v_cli_id IS NULL OR v_ruta_id IS NULL OR v_bus_id IS NULL THEN
        RAISE EXCEPTION 'WF1 SETUP FAIL: Missing dynamic parent rows!';
    END IF;

    v_now    := GREATEST(v_tf_ini, DATE '2026-12-10')::timestamp + TIME '14:00:00';
    v_exp    := v_now + INTERVAL '1 hour';
    v_salida := GREATEST(v_now::date + 5, DATE '2026-12-15')::timestamp + TIME '10:00:00';

    -- Create corrida, seats, and libre disponibilidad (NO manual pre-lock)
    INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
    VALUES (v_bus_id, v_ruta_id, v_salida, 'directo', 'programada', 5, 2)
    RETURNING corrida_id INTO v_corrida_id;

    INSERT INTO asiento (corrida_id, numero_asiento)
    SELECT v_corrida_id, gs::varchar(4) FROM generate_series(1, 6) gs;

    INSERT INTO disponibilidad (asiento_id, tramo_id, estado, bloqueo_expira)
    SELECT a.asiento_id, v_tramo_id, 'libre', NULL
    FROM asiento a WHERE a.corrida_id = v_corrida_id;

    SELECT d.disponibilidad_id, a.asiento_id INTO v_disp_1, v_asiento_1
    FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
    WHERE a.corrida_id = v_corrida_id AND a.numero_asiento = '1';

    SELECT d.disponibilidad_id, a.asiento_id INTO v_disp_2, v_asiento_2
    FROM disponibilidad d JOIN asiento a ON a.asiento_id = d.asiento_id
    WHERE a.corrida_id = v_corrida_id AND a.numero_asiento = '2';

    -- Step 1: Create cart & details (Adulto+seguro, INAPAM, Infante+seguro) with corrida_id
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli_id, 'E2EWF1001', v_now, v_exp, 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res_id;

    v_p1 := v_precio_base + 45.00; -- real insurance cost
    v_p2 := ROUND(v_precio_base * 0.50, 2); -- INAPAM 50%
    v_p3 := 45.00; -- Infante base 0 + insurance
    v_total := v_p1 + v_p2 + v_p3;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_id, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_ad, 'Maria', 'Gomez', v_p1, TRUE, 'pendiente')
    RETURNING detalle_id INTO v_det_1;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_id, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_inapam, 'Jose', 'Gomez', v_p2, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_2;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_id, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_inf, 'Mateo', 'Gomez', v_p3, TRUE, 'pendiente')
    RETURNING detalle_id INTO v_det_3;

    -- Assert trg_recalcular_total_carrito automatically computed exact centavo total
    SELECT total INTO v_calc_total FROM carrito_reservacion WHERE reservacion_id = v_res_id;
    IF v_calc_total <> v_total THEN
        RAISE EXCEPTION 'WF1 FAIL: trg_recalcular_total_carrito expected %, got %!', v_total, v_calc_total;
    END IF;

    -- Step 2: Assign seats -> trg_bloquear_asiento locks disponibilidad automatically
    INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id) VALUES
        (v_det_1, v_disp_1),
        (v_det_2, v_disp_2);

    IF EXISTS (
        SELECT 1 FROM disponibilidad
        WHERE disponibilidad_id IN (v_disp_1, v_disp_2)
          AND (estado <> 'bloqueado' OR bloqueo_expira IS DISTINCT FROM v_exp)
    ) THEN
        RAISE EXCEPTION 'WF1 FAIL: trg_bloquear_asiento did not set bloqueado + bloqueo_expira = expira_en!';
    END IF;

    -- Validate deferred trg_validar_tramos_tarifa immediately, then restore DEFERRED
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    -- Verify INAPAM cupo via detalle_carrito.corrida_id (trg_validar_cupo_categoria contract)
    SELECT COUNT(*) INTO v_inapam_cnt
    FROM detalle_carrito dc
    WHERE dc.corrida_id = v_corrida_id AND dc.categoria_id = v_cat_inapam AND dc.estado IN ('pendiente', 'pagado');
    IF v_inapam_cnt <> 1 OR v_inapam_cnt > v_inapam_cupo THEN
        RAISE EXCEPTION 'WF1 FAIL: INAPAM cupo check invalid (% vs %)!', v_inapam_cnt, v_inapam_cupo;
    END IF;

    -- Step 3: Failed payment ('rechazado', referencia IS NULL)
    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res_id, 'tarjeta_credito', v_total, NULL, v_now + INTERVAL '2 minutes', 'rechazado')
    RETURNING pago_id INTO v_pago_rej;

    -- Step 4: Retry with split payment ('saldo_max' + 'tarjeta_debito')
    v_sm_amt   := ROUND(LEAST(v_sm_bal_ini - 10.00, v_total * 0.40), 2);
    v_card_amt := v_total - v_sm_amt;

    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res_id, 'saldo_max', v_sm_amt, 'SMX-E2E-TX1', v_now + INTERVAL '4 minutes', 'aprobado')
    RETURNING pago_id INTO v_pago_sm;

    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res_id, 'tarjeta_debito', v_card_amt, 'AUT-E2E-TX1', v_now + INTERVAL '4 minutes', 'aprobado')
    RETURNING pago_id INTO v_pago_card;

    -- Step 5: Confirm seats ('vendido', bloqueo_expira=NULL), details, cart, invoice, tickets, ledger
    UPDATE disponibilidad SET estado = 'vendido', bloqueo_expira = NULL WHERE disponibilidad_id IN (v_disp_1, v_disp_2);
    UPDATE detalle_carrito SET estado = 'pagado' WHERE reservacion_id = v_res_id;
    UPDATE carrito_reservacion SET estado = 'pagado' WHERE reservacion_id = v_res_id;

    v_sub := ROUND(v_total / 1.16, 2);
    v_imp := v_total - v_sub;

    INSERT INTO factura (folio_factura, uuid_sat, contribuyente_id, rfc, razon_social, regimen_fiscal, uso_cfdi, codigo_postal, subtotal, impuestos, total, fecha, estatus)
    VALUES ('FAC-E2E-TX-001', gen_random_uuid(), v_cb_id, v_rfc, v_rs, v_reg, v_uso, v_cp, v_sub, v_imp, v_total, v_now + INTERVAL '5 minutes', 'vigente');

    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, boleto_reemplazado_id, estado, fecha_emision) VALUES
        ('BOL-E2E-TX-001', 'FAC-E2E-TX-001', v_det_1, NULL, 'vigente', v_now + INTERVAL '5 minutes'),
        ('BOL-E2E-TX-002', 'FAC-E2E-TX-001', v_det_2, NULL, 'vigente', v_now + INTERVAL '5 minutes'),
        ('BOL-E2E-TX-003', 'FAC-E2E-TX-001', v_det_3, NULL, 'vigente', v_now + INTERVAL '5 minutes');

    INSERT INTO detalle_saldo_max (cancelacion_id, saldo_max_id, pago_id, tipo_movimiento, monto, fecha_hora, descripcion)
    VALUES (NULL, v_sm_id, v_pago_sm, 'cargo', v_sm_amt, v_now + INTERVAL '4 minutes', 'Cargo E2E WF1');

    UPDATE saldo_max SET saldo = saldo - v_sm_amt WHERE saldo_max_id = v_sm_id RETURNING saldo INTO v_sm_bal_fin;

    -- Post-DML assertions
    SELECT COUNT(*) INTO v_inf_dd FROM detalle_disponibilidad WHERE detalle_id = v_det_3;
    IF v_inf_dd <> 0 THEN
        RAISE EXCEPTION 'WF1 FAIL: Infante detail occupied % seats!', v_inf_dd;
    END IF;

    IF v_sm_bal_fin <> v_sm_bal_ini - v_sm_amt THEN
        RAISE EXCEPTION 'WF1 FAIL: Wallet balance mismatch (expected %, got %)!', v_sm_bal_ini - v_sm_amt, v_sm_bal_fin;
    END IF;

    IF (SELECT SUM(monto) FROM pago WHERE reservacion_id = v_res_id AND estado = 'aprobado') <> v_total THEN
        RAISE EXCEPTION 'WF1 FAIL: Approved split payments do not sum to cart total!';
    END IF;

    IF EXISTS (SELECT 1 FROM disponibilidad WHERE disponibilidad_id IN (v_disp_1, v_disp_2) AND (estado <> 'vendido' OR bloqueo_expira IS NOT NULL)) THEN
        RAISE EXCEPTION 'WF1 FAIL: Sold seats did not clear bloqueo_expira!';
    END IF;

    SELECT COUNT(*) FILTER (WHERE b.estado = 'vigente'),
           COUNT(*) FILTER (WHERE b.estado = 'usado')
    INTO v_bol_cnt, v_usado_cnt
    FROM boleto b
    JOIN detalle_carrito dc USING (detalle_id)
    WHERE dc.corrida_id = v_corrida_id;

    IF v_bol_cnt <> 3 OR v_usado_cnt <> 0 THEN
        RAISE EXCEPTION 'WF1 FAIL: Expected 3 vigente and 0 usado tickets via dc.corrida_id, got % vigente / % usado!', v_bol_cnt, v_usado_cnt;
    END IF;

    IF to_regclass('public.v_boleto_corrida') IS NOT NULL THEN
        EXECUTE 'SELECT COUNT(*) FROM public.v_boleto_corrida WHERE corrida_id = $1 AND estado_boleto = ''vigente'''
        INTO v_vbc_cnt
        USING v_corrida_id;
        IF v_vbc_cnt <> 3 THEN
            RAISE EXCEPTION 'WF1 FAIL: public.v_boleto_corrida expected 3 tickets (incl. Infante), got %!', v_vbc_cnt;
        END IF;
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    RAISE NOTICE 'Workflow 1 PASSED (4 triggers, corrida_id, seguro, Infante, retry, split saldo_max, CFDI, ledger cargo).';
END $$;
RELEASE SAVEPOINT sp_wf1;

-- ---------------------------------------------------------------------
-- [Workflow 2] Cancellation & 100%/80%/50% Refund Tiers + Wallet Abono
-- ---------------------------------------------------------------------
SAVEPOINT sp_wf2;
DO $$
DECLARE
    v_cli_id     INTEGER;
    v_sm_id      INTEGER;
    v_sm_ini     NUMERIC(10,2);
    v_sm_fin     NUMERIC(10,2);
    v_ruta_id    INTEGER;
    v_tramo_id   INTEGER;
    v_marca_id   INTEGER;
    v_bus_id     INTEGER;
    v_tarifa_id  INTEGER;
    v_precio     NUMERIC(10,2);
    v_tf_ini     DATE;
    v_tf_fin     DATE;
    v_crea       TIMESTAMP;
    v_exp        TIMESTAMP;
    v_salida     TIMESTAMP;
    v_corrida_id INTEGER;
    v_tt_reg     INTEGER;
    v_cat_ad     INTEGER;
    v_res_id     INTEGER;
    v_d1         INTEGER; v_d2 INTEGER; v_d3 INTEGER;
    v_s1         INTEGER; v_s2 INTEGER; v_s3 INTEGER;
    v_p2         INTEGER;
    v_c1         INTEGER;
    v_r100       NUMERIC(10,2);
    v_r80        NUMERIC(10,2);
    v_r50        NUMERIC(10,2);
    v_free_cnt   INTEGER;
BEGIN
    SELECT t.ruta_id, t.tramo_id, tf.marca_id, tf.tarifa_id, tf.precio_base,
           tf.vigencia_inicio, tf.vigencia_fin
    INTO v_ruta_id, v_tramo_id, v_marca_id, v_tarifa_id, v_precio, v_tf_ini, v_tf_fin
    FROM tramo t
    JOIN (SELECT ruta_id FROM tramo GROUP BY ruta_id HAVING COUNT(*) = 1) r1 ON r1.ruta_id = t.ruta_id
    JOIN tarifa tf ON tf.terminal_origen_id = t.terminal_origen_id
                  AND tf.terminal_destino_id = t.terminal_destino_id
    WHERE tf.vigencia_fin >= GREATEST(tf.vigencia_inicio + 10, DATE '2026-12-20')
      AND EXISTS (SELECT 1 FROM autobus ab WHERE ab.marca_id = tf.marca_id AND ab.estado_autobus = 'activo')
    ORDER BY t.ruta_id, tf.marca_id, tf.tarifa_id LIMIT 1;

    v_crea   := GREATEST(v_tf_ini, DATE '2026-12-10')::timestamp + TIME '09:00:00';
    v_exp    := v_crea + INTERVAL '90 minutes';
    v_salida := GREATEST(v_crea::date + 5, DATE '2026-12-20')::timestamp + TIME '12:00:00';

    SELECT cl.cliente_id, sm.saldo_max_id, sm.saldo
    INTO v_cli_id, v_sm_id, v_sm_ini
    FROM saldo_max sm
    JOIN cuenta cu ON cu.cuenta_id = sm.cuenta_id
    JOIN cliente cl ON cl.cliente_id = cu.cliente_id
    WHERE sm.fecha_vigencia >= v_salida::date
    ORDER BY sm.saldo_max_id LIMIT 1;

    SELECT autobus_id INTO v_bus_id FROM autobus WHERE marca_id = v_marca_id AND estado_autobus = 'activo' ORDER BY autobus_id LIMIT 1;
    SELECT tipo_tarifa_id INTO v_tt_reg FROM tipo_tarifa WHERE nombre = 'Tarifa Regular';
    SELECT categoria_id INTO v_cat_ad FROM categoria_pasajero WHERE nombre = 'Adulto';

    IF v_cli_id IS NULL OR v_ruta_id IS NULL OR v_bus_id IS NULL THEN
        RAISE EXCEPTION 'WF2 SETUP FAIL: Missing dynamic parent rows!';
    END IF;

    INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
    VALUES (v_bus_id, v_ruta_id, v_salida, 'directo', 'programada', 8, 2)
    RETURNING corrida_id INTO v_corrida_id;

    INSERT INTO asiento (corrida_id, numero_asiento)
    SELECT v_corrida_id, gs::varchar(4) FROM generate_series(1, 3) gs;

    -- Insert disponibilidad as 'libre' so trg_bloquear_asiento governs locking
    INSERT INTO disponibilidad (asiento_id, tramo_id, estado, bloqueo_expira)
    SELECT a.asiento_id, v_tramo_id, 'libre', NULL
    FROM asiento a WHERE a.corrida_id = v_corrida_id;

    SELECT d.disponibilidad_id INTO v_s1 FROM disponibilidad d JOIN asiento a USING (asiento_id) WHERE a.corrida_id = v_corrida_id AND a.numero_asiento = '1';
    SELECT d.disponibilidad_id INTO v_s2 FROM disponibilidad d JOIN asiento a USING (asiento_id) WHERE a.corrida_id = v_corrida_id AND a.numero_asiento = '2';
    SELECT d.disponibilidad_id INTO v_s3 FROM disponibilidad d JOIN asiento a USING (asiento_id) WHERE a.corrida_id = v_corrida_id AND a.numero_asiento = '3';

    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli_id, 'E2EWF2001', v_crea, v_exp, 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res_id;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_id, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_ad, 'P1', 'Test', v_precio, FALSE, 'pendiente') RETURNING detalle_id INTO v_d1;
    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_id, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_ad, 'P2', 'Test', v_precio, FALSE, 'pendiente') RETURNING detalle_id INTO v_d2;
    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_id, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_ad, 'P3', 'Test', v_precio, FALSE, 'pendiente') RETURNING detalle_id INTO v_d3;

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_id) <> v_precio * 3 THEN
        RAISE EXCEPTION 'WF2 FAIL: trg_recalcular_total_carrito did not compute %!', v_precio * 3;
    END IF;

    INSERT INTO detalle_disponibilidad VALUES (v_d1, v_s1), (v_d2, v_s2), (v_d3, v_s3);

    IF EXISTS (
        SELECT 1 FROM disponibilidad
        WHERE disponibilidad_id IN (v_s1, v_s2, v_s3)
          AND (estado <> 'bloqueado' OR bloqueo_expira IS DISTINCT FROM v_exp)
    ) THEN
        RAISE EXCEPTION 'WF2 FAIL: trg_bloquear_asiento did not lock seats!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res_id, 'tarjeta_credito', v_precio * 3, 'AUT-WF2-001', v_crea + INTERVAL '5 minutes', 'aprobado')
    RETURNING pago_id INTO v_p2;

    UPDATE disponibilidad SET estado = 'vendido', bloqueo_expira = NULL WHERE disponibilidad_id IN (v_s1, v_s2, v_s3);
    UPDATE detalle_carrito SET estado = 'pagado' WHERE reservacion_id = v_res_id;
    UPDATE carrito_reservacion SET estado = 'pagado' WHERE reservacion_id = v_res_id;

    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, estado, fecha_emision) VALUES
        ('BOL-E2E-CN-1', NULL, v_d1, 'vigente', v_crea + INTERVAL '6 minutes'),
        ('BOL-E2E-CN-2', NULL, v_d2, 'vigente', v_crea + INTERVAL '6 minutes'),
        ('BOL-E2E-CN-3', NULL, v_d3, 'vigente', v_crea + INTERVAL '6 minutes');

    -- Tier 1 (>=24h -> 100%, abonado to Saldo Max)
    v_r100 := ROUND(v_precio * 1.00, 2);
    INSERT INTO cancelacion (boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
    VALUES ('BOL-E2E-CN-1', v_salida - INTERVAL '30 hours', 'Cancelacion >=24h', v_r100, 'abonado')
    RETURNING cancelacion_id INTO v_c1;

    -- Tier 2 (6..24h -> 80%, reembolsado)
    v_r80 := ROUND(v_precio * 0.80, 2);
    INSERT INTO cancelacion (boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
    VALUES ('BOL-E2E-CN-2', v_salida - INTERVAL '12 hours', 'Cancelacion 6-24h', v_r80, 'reembolsado');

    -- Tier 3 (<6h -> 50%, pendiente)
    v_r50 := ROUND(v_precio * 0.50, 2);
    INSERT INTO cancelacion (boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
    VALUES ('BOL-E2E-CN-3', v_salida - INTERVAL '2 hours', 'Cancelacion <6h', v_r50, 'pendiente');

    -- Update tickets, details, seats, ledger & wallet balance
    UPDATE boleto SET estado = 'cancelado' WHERE boleto_id IN ('BOL-E2E-CN-1', 'BOL-E2E-CN-2', 'BOL-E2E-CN-3');
    UPDATE detalle_carrito SET estado = 'cancelado' WHERE detalle_id IN (v_d1, v_d2, v_d3);
    UPDATE disponibilidad SET estado = 'libre', bloqueo_expira = NULL WHERE disponibilidad_id IN (v_s1, v_s2, v_s3);

    -- trg_recalcular_total_carrito must keep carrito_reservacion.total intact for 'cancelado'
    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_id) <> v_precio * 3 THEN
        RAISE EXCEPTION 'WF2 FAIL: Cart total changed on cancelado (only cambiado is excluded)!';
    END IF;

    INSERT INTO detalle_saldo_max (cancelacion_id, saldo_max_id, pago_id, tipo_movimiento, monto, fecha_hora, descripcion)
    VALUES (v_c1, v_sm_id, NULL, 'abono', v_r100, v_salida - INTERVAL '30 hours', 'Abono E2E WF2');

    UPDATE saldo_max SET saldo = saldo + v_r100 WHERE saldo_max_id = v_sm_id RETURNING saldo INTO v_sm_fin;

    SELECT COUNT(*) INTO v_free_cnt FROM disponibilidad WHERE disponibilidad_id IN (v_s1, v_s2, v_s3) AND estado = 'libre' AND bloqueo_expira IS NULL;
    IF v_free_cnt <> 3 THEN
        RAISE EXCEPTION 'WF2 FAIL: Expected 3 released seats, got %!', v_free_cnt;
    END IF;

    IF v_sm_fin <> v_sm_ini + v_r100 THEN
        RAISE EXCEPTION 'WF2 FAIL: Expected wallet balance %, got %!', v_sm_ini + v_r100, v_sm_fin;
    END IF;

    -- Boundary: draining a wallet to exact 0.00 must succeed
    UPDATE saldo_max SET saldo = 0.00 WHERE saldo_max_id = v_sm_id;
    IF (SELECT saldo FROM saldo_max WHERE saldo_max_id = v_sm_id) <> 0.00 THEN
        RAISE EXCEPTION 'WF2 FAIL: Exact zero wallet drain failed!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    RAISE NOTICE 'Workflow 2 PASSED (100%%/80%%/50%% refund tiers, trigger lock/release, wallet abono reconciliation, 0.00 drain).';
END $$;
RELEASE SAVEPOINT sp_wf2;

-- ---------------------------------------------------------------------
-- [Workflow 3] Multi-Tramo de_paso Disjoint Segment Reuse +
--              Overlapping A->C Rejection (trg_bloquear_asiento) +
--              Ticket Exchange (cambiado -> boleto_reemplazado_id)
-- ---------------------------------------------------------------------
SAVEPOINT sp_wf3;
DO $$
DECLARE
    v_ruta_id    INTEGER;
    v_t1_id      INTEGER;
    v_t2_id      INTEGER;
    v_orig       INTEGER;
    v_mid        INTEGER;
    v_dest       INTEGER;
    v_win_ini    DATE;
    v_crea1      TIMESTAMP;
    v_crea2      TIMESTAMP;
    v_tf_ab      INTEGER;
    v_tf_bc      INTEGER;
    v_tf_ac      INTEGER;
    v_bus_id     INTEGER;
    v_c1_id      INTEGER;
    v_c2_id      INTEGER;
    v_a1_c1      INTEGER;
    v_a1_c2      INTEGER;
    v_d_c1_t1    INTEGER;
    v_d_c1_t2    INTEGER;
    v_d_c2_t1    INTEGER;
    v_cli1       INTEGER;
    v_cli2       INTEGER;
    v_tt_reg     INTEGER;
    v_cat_ad     INTEGER;
    v_res1       INTEGER;
    v_det_p1_old INTEGER;
BEGIN
    SELECT t1.ruta_id, t1.tramo_id, t2.tramo_id, t1.terminal_origen_id, t1.terminal_destino_id, t2.terminal_destino_id
    INTO v_ruta_id, v_t1_id, v_t2_id, v_orig, v_mid, v_dest
    FROM tramo t1
    JOIN tramo t2 ON t2.ruta_id = t1.ruta_id AND t2.secuencia = 2
    WHERE t1.secuencia = 1
      AND t1.terminal_destino_id = t2.terminal_origen_id
      AND t1.terminal_origen_id <> t2.terminal_destino_id
    ORDER BY t1.ruta_id LIMIT 1;

    v_win_ini := GREATEST(COALESCE((SELECT MAX(vigencia_fin) FROM tarifa), DATE '2027-02-28') + 1, DATE '2027-04-01');
    v_crea1   := v_win_ini::timestamp + TIME '10:00:00';
    v_crea2   := v_win_ini::timestamp + TIME '10:10:00';

    INSERT INTO tarifa (terminal_origen_id, terminal_destino_id, marca_id, precio_base, vigencia_inicio, vigencia_fin)
    VALUES (v_orig, v_mid, 4, 300.00, v_win_ini, v_win_ini + 10) RETURNING tarifa_id INTO v_tf_ab;
    INSERT INTO tarifa (terminal_origen_id, terminal_destino_id, marca_id, precio_base, vigencia_inicio, vigencia_fin)
    VALUES (v_mid, v_dest, 4, 320.00, v_win_ini, v_win_ini + 10) RETURNING tarifa_id INTO v_tf_bc;
    INSERT INTO tarifa (terminal_origen_id, terminal_destino_id, marca_id, precio_base, vigencia_inicio, vigencia_fin)
    VALUES (v_orig, v_dest, 4, 550.00, v_win_ini, v_win_ini + 10) RETURNING tarifa_id INTO v_tf_ac;

    SELECT autobus_id INTO v_bus_id FROM autobus WHERE marca_id = 4 AND estado_autobus = 'activo' ORDER BY autobus_id LIMIT 1;
    SELECT cliente_id INTO v_cli1 FROM cliente ORDER BY cliente_id LIMIT 1;
    SELECT cliente_id INTO v_cli2 FROM cliente WHERE cliente_id <> v_cli1 ORDER BY cliente_id LIMIT 1;
    SELECT tipo_tarifa_id INTO v_tt_reg FROM tipo_tarifa WHERE nombre = 'Tarifa Regular';
    SELECT categoria_id INTO v_cat_ad FROM categoria_pasajero WHERE nombre = 'Adulto';

    IF v_ruta_id IS NULL OR v_bus_id IS NULL OR v_cli1 IS NULL OR v_cli2 IS NULL THEN
        RAISE EXCEPTION 'WF3 SETUP FAIL: Missing dynamic parent rows!';
    END IF;

    INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
    VALUES (v_bus_id, v_ruta_id, (v_win_ini + 1)::timestamp + TIME '08:00:00', 'de_paso', 'programada', 1, 1)
    RETURNING corrida_id INTO v_c1_id;

    INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
    VALUES (v_bus_id, v_ruta_id, (v_win_ini + 1)::timestamp + TIME '16:00:00', 'de_paso', 'programada', 2, 1)
    RETURNING corrida_id INTO v_c2_id;

    INSERT INTO asiento (corrida_id, numero_asiento) VALUES (v_c1_id, '1') RETURNING asiento_id INTO v_a1_c1;
    INSERT INTO asiento (corrida_id, numero_asiento) VALUES (v_c2_id, '1') RETURNING asiento_id INTO v_a1_c2;

    INSERT INTO disponibilidad (asiento_id, tramo_id, estado) VALUES (v_a1_c1, v_t1_id, 'libre') RETURNING disponibilidad_id INTO v_d_c1_t1;
    INSERT INTO disponibilidad (asiento_id, tramo_id, estado) VALUES (v_a1_c1, v_t2_id, 'libre') RETURNING disponibilidad_id INTO v_d_c1_t2;
    INSERT INTO disponibilidad (asiento_id, tramo_id, estado) VALUES (v_a1_c2, v_t1_id, 'libre') RETURNING disponibilidad_id INTO v_d_c2_t1;

    -- Passenger 1 buys A->B (t1) on Run 1 Seat 1
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli1, 'E2EWF3001', v_crea1, v_crea1 + INTERVAL '1 hour', 0, 'pendiente', 'taquilla')
    RETURNING reservacion_id INTO v_res1;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res1, v_c1_id, v_tf_ab, v_tt_reg, v_cat_ad, 'Pasajero', 'Uno', 300.00, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_p1_old;

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res1) <> 300.00 THEN
        RAISE EXCEPTION 'WF3 FAIL: trg_recalcular_total_carrito expected 300.00 for res1!';
    END IF;

    INSERT INTO detalle_disponibilidad VALUES (v_det_p1_old, v_d_c1_t1);
    IF EXISTS (
        SELECT 1 FROM disponibilidad
        WHERE disponibilidad_id = v_d_c1_t1
          AND (estado <> 'bloqueado' OR bloqueo_expira IS DISTINCT FROM (v_crea1 + INTERVAL '1 hour'))
    ) THEN
        RAISE EXCEPTION 'WF3 FAIL: trg_bloquear_asiento did not lock v_d_c1_t1 with expected bloqueo_expira!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    UPDATE disponibilidad SET estado = 'vendido', bloqueo_expira = NULL WHERE disponibilidad_id = v_d_c1_t1;
    UPDATE detalle_carrito SET estado = 'pagado' WHERE detalle_id = v_det_p1_old;
    UPDATE carrito_reservacion SET estado = 'pagado' WHERE reservacion_id = v_res1;
    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res1, 'efectivo', 300.00, 'TAQ-WF3-001', v_crea1 + INTERVAL '5 minutes', 'aprobado');
    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, estado, fecha_emision)
    VALUES ('BOL-E2E-EX-OLD', NULL, v_det_p1_old, 'vigente', v_crea1 + INTERVAL '5 minutes');

    DROP TABLE IF EXISTS pg_temp._e2e_wf3_ctx;
    CREATE TEMP TABLE pg_temp._e2e_wf3_ctx (
        ruta_id    INTEGER,
        t1_id      INTEGER,
        t2_id      INTEGER,
        tf_ab      INTEGER,
        tf_bc      INTEGER,
        tf_ac      INTEGER,
        c1_id      INTEGER,
        c2_id      INTEGER,
        d_c1_t1    INTEGER,
        d_c1_t2    INTEGER,
        d_c2_t1    INTEGER,
        cli1       INTEGER,
        cli2       INTEGER,
        tt_reg     INTEGER,
        cat_ad     INTEGER,
        crea1      TIMESTAMP,
        crea2      TIMESTAMP,
        res1       INTEGER,
        det_p1_old INTEGER
    ) ON COMMIT DROP;

    INSERT INTO pg_temp._e2e_wf3_ctx VALUES (
        v_ruta_id, v_t1_id, v_t2_id, v_tf_ab, v_tf_bc, v_tf_ac,
        v_c1_id, v_c2_id, v_d_c1_t1, v_d_c1_t2, v_d_c2_t1,
        v_cli1, v_cli2, v_tt_reg, v_cat_ad, v_crea1, v_crea2,
        v_res1, v_det_p1_old
    );
END $$;

-- Verify overlapping A->C on Run 1 Seat 1 is rejected by trg_bloquear_asiento
SAVEPOINT sp_wf3_ac_probe;
DO $$
DECLARE
    v_ctx         RECORD;
    v_res_ac      INTEGER;
    v_det_ac      INTEGER;
    v_ac_rejected BOOLEAN := FALSE;
    v_sqlstate    TEXT;
    v_sqlerrm     TEXT;
BEGIN
    SELECT * INTO v_ctx FROM pg_temp._e2e_wf3_ctx;

    -- Setup inserts OUTSIDE BEGIN ... EXCEPTION so any setup/schema/trigger error aborts immediately
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_ctx.cli2, 'E2EWF3AC1', v_ctx.crea2, v_ctx.crea2 + INTERVAL '1 hour', 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res_ac;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_ac, v_ctx.c1_id, v_ctx.tf_ac, v_ctx.tt_reg, v_ctx.cat_ad, 'Overlap', 'Tester', 550.00, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_ac;

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_ac) <> 550.00 THEN
        RAISE EXCEPTION 'WF3 FAIL: trg_recalcular_total_carrito expected 550.00 for E2EWF3AC1!';
    END IF;

    -- Isolate ONLY INSERT INTO detalle_disponibilidad inside inner subtransaction
    BEGIN
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id) VALUES
            (v_det_ac, v_ctx.d_c1_t1),
            (v_det_ac, v_ctx.d_c1_t2);
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS
            v_sqlstate = RETURNED_SQLSTATE,
            v_sqlerrm  = MESSAGE_TEXT;
        v_ac_rejected := TRUE;
    END;
    SET CONSTRAINTS ALL DEFERRED;

    IF NOT v_ac_rejected THEN
        RAISE EXCEPTION 'WF3 FAIL: trg_bloquear_asiento did not reject overlapping A->C on sold A->B!';
    END IF;

    IF v_sqlstate NOT IN ('P0001', '23514') AND v_sqlstate NOT LIKE 'P0%' THEN
        RAISE EXCEPTION 'WF3 FAIL: Overlapping A->C raised unexpected SQLSTATE % (%) instead of trg_bloquear_asiento!', v_sqlstate, v_sqlerrm;
    END IF;

    IF v_sqlerrm ~* 'violates (check|foreign key|unique|not-null) constraint|null value in column|does not exist' THEN
        RAISE EXCEPTION 'WF3 FAIL: Native constraint/SQL error (%) caught instead of trg_bloquear_asiento!', v_sqlerrm;
    END IF;

    IF v_sqlerrm !~* '(asiento|disponib|libre|ocupad|vendid|bloquead|seat|availab|free|sold|lock|trg_bloquear_asiento)' THEN
        RAISE EXCEPTION 'WF3 FAIL: Trigger message (%) does not match trg_bloquear_asiento non-libre rejection!', v_sqlerrm;
    END IF;

    IF EXISTS (SELECT 1 FROM disponibilidad WHERE disponibilidad_id = v_ctx.d_c1_t1 AND (estado <> 'vendido' OR bloqueo_expira IS NOT NULL)) THEN
        RAISE EXCEPTION 'WF3 FAIL: Subtransaction rollback altered sold A->B seat!';
    END IF;

    IF EXISTS (SELECT 1 FROM disponibilidad WHERE disponibilidad_id = v_ctx.d_c1_t2 AND (estado <> 'libre' OR bloqueo_expira IS NOT NULL)) THEN
        RAISE EXCEPTION 'WF3 FAIL: Subtransaction rollback did not keep B->C libre with NULL bloqueo_expira!';
    END IF;
END $$;
ROLLBACK TO SAVEPOINT sp_wf3_ac_probe;
RELEASE SAVEPOINT sp_wf3_ac_probe;

DO $$
DECLARE
    v_ctx        RECORD;
    v_res2       INTEGER;
    v_det_p2     INTEGER;
    v_det_p1_new INTEGER;
    v_t2_state   VARCHAR(20);
    v_t1_state   VARCHAR(20);
    v_c2_state   VARCHAR(20);
BEGIN
    SELECT * INTO v_ctx FROM pg_temp._e2e_wf3_ctx;

    IF EXISTS (SELECT 1 FROM carrito_reservacion WHERE clave_reservacion = 'E2EWF3AC1') THEN
        RAISE EXCEPTION 'WF3 FAIL: sp_wf3_ac_probe did not roll back E2EWF3AC1!';
    END IF;

    -- Passenger 2 buys B->C (t2) on the SAME Run 1 Seat 1
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_ctx.cli2, 'E2EWF3002', v_ctx.crea2, v_ctx.crea2 + INTERVAL '1 hour', 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res2;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res2, v_ctx.c1_id, v_ctx.tf_bc, v_ctx.tt_reg, v_ctx.cat_ad, 'Pasajero', 'Dos', 320.00, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_p2;

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res2) <> 320.00 THEN
        RAISE EXCEPTION 'WF3 FAIL: trg_recalcular_total_carrito expected 320.00 for res2!';
    END IF;

    INSERT INTO detalle_disponibilidad VALUES (v_det_p2, v_ctx.d_c1_t2);
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    UPDATE disponibilidad SET estado = 'vendido', bloqueo_expira = NULL WHERE disponibilidad_id = v_ctx.d_c1_t2;
    UPDATE detalle_carrito SET estado = 'pagado' WHERE detalle_id = v_det_p2;
    UPDATE carrito_reservacion SET estado = 'pagado' WHERE reservacion_id = v_res2;
    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res2, 'tarjeta_debito', 320.00, 'AUT-WF3-002', v_ctx.crea2 + INTERVAL '2 minutes', 'aprobado');
    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, estado, fecha_emision)
    VALUES ('BOL-E2E-EX-P2', NULL, v_det_p2, 'vigente', v_ctx.crea2 + INTERVAL '2 minutes');

    -- Exchange Passenger 1's A->B ticket from Run 1 to Run 2
    UPDATE boleto SET estado = 'cambiado' WHERE boleto_id = 'BOL-E2E-EX-OLD';
    UPDATE detalle_carrito SET estado = 'cambiado' WHERE detalle_id = v_ctx.det_p1_old;

    -- Assert trg_recalcular_total_carrito automatically excluded 'cambiado' (0.00 before new detail)
    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_ctx.res1) <> 0.00 THEN
        RAISE EXCEPTION 'WF3 FAIL: trg_recalcular_total_carrito did not drop cambiado detail from total!';
    END IF;

    UPDATE disponibilidad SET estado = 'libre', bloqueo_expira = NULL WHERE disponibilidad_id = v_ctx.d_c1_t1;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_ctx.res1, v_ctx.c2_id, v_ctx.tf_ab, v_ctx.tt_reg, v_ctx.cat_ad, 'Pasajero', 'Uno', 300.00, FALSE, 'pagado')
    RETURNING detalle_id INTO v_det_p1_new;

    INSERT INTO detalle_disponibilidad VALUES (v_det_p1_new, v_ctx.d_c2_t1);
    IF (SELECT estado FROM disponibilidad WHERE disponibilidad_id = v_ctx.d_c2_t1) <> 'bloqueado' THEN
        RAISE EXCEPTION 'WF3 FAIL: trg_bloquear_asiento did not lock exchange seat v_d_c2_t1!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    UPDATE disponibilidad SET estado = 'vendido', bloqueo_expira = NULL WHERE disponibilidad_id = v_ctx.d_c2_t1;
    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, boleto_reemplazado_id, estado, fecha_emision)
    VALUES ('BOL-E2E-EX-NEW', NULL, v_det_p1_new, 'BOL-E2E-EX-OLD', 'vigente', v_ctx.crea1 + INTERVAL '15 minutes');

    SELECT estado INTO v_t1_state FROM disponibilidad WHERE disponibilidad_id = v_ctx.d_c1_t1;
    SELECT estado INTO v_t2_state FROM disponibilidad WHERE disponibilidad_id = v_ctx.d_c1_t2;
    SELECT estado INTO v_c2_state FROM disponibilidad WHERE disponibilidad_id = v_ctx.d_c2_t1;

    IF v_t1_state <> 'libre' OR v_t2_state <> 'vendido' OR v_c2_state <> 'vendido' THEN
        RAISE EXCEPTION 'WF3 FAIL: Disjoint segment / exchange seat states invalid (t1=%, t2=%, c2=%)!', v_t1_state, v_t2_state, v_c2_state;
    END IF;

    -- Assert trg_recalcular_total_carrito automatically maintained total = 300.00 (no manual overwrite)
    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_ctx.res1) <> 300.00 THEN
        RAISE EXCEPTION 'WF3 FAIL: Cart total included cambiado detail or missed replacement!';
    END IF;

    DROP TABLE IF EXISTS pg_temp._e2e_wf3_ctx;

    RAISE NOTICE 'Workflow 3 PASSED (de_paso disjoint A->B + B->C, A->C blocked by trigger, cambiado exchange & auto-total).';
END $$;
RELEASE SAVEPOINT sp_wf3;

-- ---------------------------------------------------------------------
-- [Workflow 4] Cart Expiration Cleanup (Exact +2h Boundary -> expirado)
-- ---------------------------------------------------------------------
SAVEPOINT sp_wf4;
DO $$
DECLARE
    v_cli_id     INTEGER;
    v_corrida_id INTEGER;
    v_tarifa_id  INTEGER;
    v_precio     NUMERIC(10,2);
    v_tf_ini     DATE;
    v_salida     TIMESTAMP;
    v_tt_reg     INTEGER;
    v_cat_ad     INTEGER;
    v_disp_id    INTEGER;
    v_res_id     INTEGER;
    v_det_id     INTEGER;
    v_crea       TIMESTAMP;
    v_exp        TIMESTAMP;
BEGIN
    SELECT cliente_id INTO v_cli_id FROM cliente ORDER BY cliente_id LIMIT 1;
    SELECT tipo_tarifa_id INTO v_tt_reg FROM tipo_tarifa WHERE nombre = 'Tarifa Regular';
    SELECT categoria_id INTO v_cat_ad FROM categoria_pasajero WHERE nombre = 'Adulto';

    -- Coherent bounded JOIN LATERAL over 1-tramo 'directo' 'programada' run (55.5M-row perf-safe)
    SELECT co.corrida_id, tf.tarifa_id, tf.precio_base, tf.vigencia_inicio, co.fecha_hora_salida, lat.disponibilidad_id
    INTO v_corrida_id, v_tarifa_id, v_precio, v_tf_ini, v_salida, v_disp_id
    FROM corrida co
    JOIN autobus ab ON ab.autobus_id = co.autobus_id
    JOIN tramo t ON t.ruta_id = co.ruta_id
    JOIN tarifa tf ON tf.terminal_origen_id = t.terminal_origen_id
                  AND tf.terminal_destino_id = t.terminal_destino_id
                  AND tf.marca_id = ab.marca_id
                  AND co.fecha_hora_salida::date BETWEEN tf.vigencia_inicio AND tf.vigencia_fin
    CROSS JOIN LATERAL (
        SELECT d2.disponibilidad_id
        FROM asiento a
        JOIN disponibilidad d2 ON d2.asiento_id = a.asiento_id AND d2.tramo_id = t.tramo_id
        WHERE a.corrida_id = co.corrida_id AND d2.estado = 'libre' AND d2.bloqueo_expira IS NULL
        ORDER BY a.asiento_id
        LIMIT 1
    ) lat
    WHERE co.estado = 'programada'
      AND co.tipo_corrida = 'directo'
      AND co.fecha_hora_salida >= tf.vigencia_inicio::timestamp + INTERVAL '10 hours'
      AND NOT EXISTS (SELECT 1 FROM tramo t2 WHERE t2.ruta_id = co.ruta_id AND t2.tramo_id <> t.tramo_id)
    ORDER BY co.corrida_id
    LIMIT 1;

    IF v_cli_id IS NULL OR v_corrida_id IS NULL OR v_disp_id IS NULL THEN
        RAISE EXCEPTION 'WF4 SETUP FAIL: Missing coherent directo corrida/tarifa/libre seat!';
    END IF;

    v_crea := LEAST(v_salida - INTERVAL '4 hours', GREATEST(v_tf_ini::timestamp + TIME '08:00:00', TIMESTAMP '2026-12-10 08:00:00'));
    v_exp  := v_crea + INTERVAL '2 hours'; -- exact +2 hours boundary

    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli_id, 'E2EWF4001', v_crea, v_exp, 0, 'pendiente', 'app')
    RETURNING reservacion_id INTO v_res_id;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_id, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_ad, 'Exp', 'Boundary', v_precio, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_id;

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_id) <> v_precio THEN
        RAISE EXCEPTION 'WF4 FAIL: trg_recalcular_total_carrito expected %!', v_precio;
    END IF;

    -- Insert detalle_disponibilidad without manual pre-lock; assert trg_bloquear_asiento
    INSERT INTO detalle_disponibilidad VALUES (v_det_id, v_disp_id);

    IF EXISTS (
        SELECT 1 FROM disponibilidad
        WHERE disponibilidad_id = v_disp_id
          AND (estado <> 'bloqueado' OR bloqueo_expira IS DISTINCT FROM v_exp)
    ) THEN
        RAISE EXCEPTION 'WF4 FAIL: trg_bloquear_asiento did not set bloqueado + bloqueo_expira = v_exp!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    -- Expire cart
    UPDATE carrito_reservacion SET estado = 'expirado' WHERE reservacion_id = v_res_id;
    UPDATE detalle_carrito SET estado = 'cancelado' WHERE reservacion_id = v_res_id AND estado = 'pendiente';
    UPDATE disponibilidad SET estado = 'libre', bloqueo_expira = NULL
    WHERE disponibilidad_id IN (SELECT disponibilidad_id FROM detalle_disponibilidad WHERE detalle_id = v_det_id);

    IF EXISTS (SELECT 1 FROM detalle_carrito WHERE reservacion_id = v_res_id AND estado <> 'cancelado')
       OR EXISTS (SELECT 1 FROM disponibilidad WHERE disponibilidad_id = v_disp_id AND (estado <> 'libre' OR bloqueo_expira IS NOT NULL)) THEN
        RAISE EXCEPTION 'WF4 FAIL: Expired cart cleanup left pending details or locked seats!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    RAISE NOTICE 'Workflow 4 PASSED (exact +2h cart expiration, trigger auto-lock & release).';
END $$;
RELEASE SAVEPOINT sp_wf4;

-- ---------------------------------------------------------------------
-- [Workflow 5] Long-Haul NOM-087 Run + New Customer/Wallet/Contribuyente
--              + Dynamic Explicit-ID setval nextval Checks
-- ---------------------------------------------------------------------
SAVEPOINT sp_seq_probe;
DO $$
DECLARE
    v_pre_max_marca INTEGER;
    v_pre_max_amen  INTEGER;
    v_pre_max_bus   INTEGER;
    v_next_marca    INTEGER;
    v_next_amen     INTEGER;
    v_next_bus      INTEGER;
BEGIN
    SELECT COALESCE(MAX(marca_id), 0) INTO v_pre_max_marca FROM marca;
    SELECT COALESCE(MAX(amenidad_id), 0) INTO v_pre_max_amen FROM amenidad;
    SELECT COALESCE(MAX(autobus_id), 0) INTO v_pre_max_bus FROM autobus;

    -- Probe setval nextval on marca, amenidad, autobus inside SQL savepoint
    INSERT INTO marca (nombre, clase_servicio) VALUES ('ADO E2E Test Brand', 'Primera') RETURNING marca_id INTO v_next_marca;
    INSERT INTO amenidad (nombre) VALUES ('Amenidad E2E Test') RETURNING amenidad_id INTO v_next_amen;
    INSERT INTO autobus (marca_id, matricula, modelo, numero_asientos, estado_autobus)
    VALUES (1, 'E2EBUS01', 'Volvo 9800', 40, 'activo') RETURNING autobus_id INTO v_next_bus;

    IF v_next_marca <= v_pre_max_marca OR v_next_amen <= v_pre_max_amen OR v_next_bus <= v_pre_max_bus THEN
        RAISE EXCEPTION 'WF5 FAIL: setval nextval probe <= MAX(id): marca=% (max %), amen=% (max %), bus=% (max %)!',
            v_next_marca, v_pre_max_marca, v_next_amen, v_pre_max_amen, v_next_bus, v_pre_max_bus;
    END IF;

    IF v_pre_max_bus >= 11500 AND v_next_bus <= 11500 THEN
        RAISE EXCEPTION 'WF5 FAIL: autobus IDENTITY sequence <= 11500 (%)!', v_next_bus;
    END IF;
END $$;
ROLLBACK TO SAVEPOINT sp_seq_probe;

SAVEPOINT sp_wf5;
DO $$
DECLARE
    v_pre_max_cli INTEGER;
    v_pre_max_cta INTEGER;
    v_pre_max_sm  INTEGER;
    v_pre_max_cb  INTEGER;
    v_ruta_long   INTEGER;
    v_tipo_corr   VARCHAR(20);
    v_bus_id      INTEGER;
    v_c_id        INTEGER;
    v_cond1       INTEGER;
    v_cond2       INTEGER;
    v_cli_new     INTEGER;
    v_cta_new     INTEGER;
    v_sm_new      INTEGER;
    v_cb_new      INTEGER;
BEGIN
    SELECT COALESCE(MAX(cliente_id), 0) INTO v_pre_max_cli FROM cliente;
    SELECT COALESCE(MAX(cuenta_id), 0) INTO v_pre_max_cta FROM cuenta;
    SELECT COALESCE(MAX(saldo_max_id), 0) INTO v_pre_max_sm FROM saldo_max;
    SELECT COALESCE(MAX(contribuyente_id), 0) INTO v_pre_max_cb FROM contribuyente;

    -- Register new customer + account + same-day vigencia wallet + contribuyente
    INSERT INTO cliente (correo, numero_celular)
    VALUES ('e2e.nuevo.cliente@example.com', '5599887766')
    RETURNING cliente_id INTO v_cli_new;

    INSERT INTO cuenta (cliente_id, nombre, apellidos, fecha_nacimiento, genero, codigo_postal, password_hash)
    VALUES (v_cli_new, 'Nuevo', 'Cliente E2E', DATE '1900-01-01', 'prefiero_no_decir', '01000', '$2b$12$e2etesthash000000000000000000000')
    RETURNING cuenta_id INTO v_cta_new;

    INSERT INTO saldo_max (cuenta_id, saldo, nip_hash, fecha_creacion, fecha_vigencia)
    VALUES (v_cta_new, 100.00, '$2b$12$e2eniphash', TIMESTAMP '2026-12-10 12:00:00', DATE '2026-12-10')
    RETURNING saldo_max_id INTO v_sm_new;

    INSERT INTO contribuyente (cuenta_id, rfc, razon_social, regimen_fiscal, uso_cfdi, codigo_postal, correo)
    VALUES (v_cta_new, 'XEXX010101000', 'NUEVO CLIENTE E2E', '612', 'G03', '01000', 'e2e.nuevo.cliente@example.com')
    RETURNING contribuyente_id INTO v_cb_new;

    IF v_cli_new <= v_pre_max_cli OR v_cta_new <= v_pre_max_cta OR v_sm_new <= v_pre_max_sm OR v_cb_new <= v_pre_max_cb THEN
        RAISE EXCEPTION 'WF5 FAIL: IDENTITY sequences behind pre-insert MAX(id)!';
    END IF;

    IF v_pre_max_cli >= 1800000 AND (
        v_cli_new <= 1800000 OR v_cta_new <= 1400000 OR v_sm_new <= 1000000 OR v_cb_new <= 1050000
    ) THEN
        RAISE EXCEPTION 'WF5 FAIL: Production IDENTITY sequences behind ado_terminada floors!';
    END IF;

    -- Schedule >300 min run with puerta = (anden + 3)/4 and titular + relevo
    SELECT ruta_id INTO v_ruta_long
    FROM tramo GROUP BY ruta_id HAVING MAX(min_llegada) - MIN(min_salida) > 300 ORDER BY ruta_id LIMIT 1;

    SELECT autobus_id INTO v_bus_id FROM autobus WHERE estado_autobus = 'activo' ORDER BY autobus_id LIMIT 1;
    SELECT empleado_id INTO v_cond1 FROM conductor WHERE estado_actual = 'disponible' AND vencimiento_licencia >= DATE '2027-03-01' ORDER BY empleado_id LIMIT 1;
    SELECT empleado_id INTO v_cond2 FROM conductor WHERE estado_actual = 'disponible' AND vencimiento_licencia >= DATE '2027-03-01' AND empleado_id <> v_cond1 ORDER BY empleado_id LIMIT 1;

    IF v_ruta_long IS NULL OR v_bus_id IS NULL OR v_cond1 IS NULL OR v_cond2 IS NULL THEN
        RAISE EXCEPTION 'WF5 SETUP FAIL: Missing >300m route, active bus, or available conductors!';
    END IF;

    SELECT CASE WHEN COUNT(*) > 1 THEN 'de_paso' ELSE 'directo' END
    INTO v_tipo_corr
    FROM tramo WHERE ruta_id = v_ruta_long;

    INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
    VALUES (v_bus_id, v_ruta_long, TIMESTAMP '2027-01-15 09:00:00', v_tipo_corr, 'programada', 7, 2)
    RETURNING corrida_id INTO v_c_id;

    INSERT INTO corrida_conductor (corrida_id, empleado_id, rol) VALUES
        (v_c_id, v_cond1, 'titular'),
        (v_c_id, v_cond2, 'relevo');

    UPDATE conductor SET estado_actual = 'asignado' WHERE empleado_id IN (v_cond1, v_cond2);

    IF (SELECT COUNT(*) FROM corrida_conductor WHERE corrida_id = v_c_id) <> 2 THEN
        RAISE EXCEPTION 'WF5 FAIL: Long-haul run missing titular + relevo!';
    END IF;

    RAISE NOTICE 'Workflow 5 PASSED (NOM-087 >300m run, new customer/wallet/contribuyente, dynamic setval nextval checks).';
END $$;
RELEASE SAVEPOINT sp_wf5;

-- ---------------------------------------------------------------------
-- [Workflow 6] Contiguous Multi-Tramo Booking (de_paso 2/3 tramos +
--              Full OD Tarifa + Deferred trg_validar_tramos_tarifa)
-- ---------------------------------------------------------------------
SAVEPOINT sp_wf6;
DO $$
DECLARE
    v_cli_id      INTEGER;
    v_tt_reg      INTEGER;
    v_cat_ad      INTEGER;
    v_corrida_id  INTEGER;
    v_ruta_id     INTEGER;
    v_n_tramos    INTEGER;
    v_tarifa_id   INTEGER;
    v_precio_base NUMERIC(10,2);
    v_salida      TIMESTAMP;
    v_asiento_id  INTEGER;
    v_bus_id      INTEGER;
    v_marca_id    INTEGER;
    v_orig_t      INTEGER;
    v_dest_t      INTEGER;
    v_win_ini     DATE;
    v_now         TIMESTAMP;
    v_exp         TIMESTAMP;
    v_res_id      INTEGER;
    v_det_id      INTEGER;
    v_tr_rec      RECORD;
    v_dd_cnt      INTEGER;
    v_seat_cnt    INTEGER;
    v_cor_cnt     INTEGER;
    v_min_seq     INTEGER;
    v_max_seq     INTEGER;
    v_first_orig  INTEGER;
    v_last_dest   INTEGER;
    v_route_ok    BOOLEAN;
    v_tf_marca    INTEGER;
    v_ab_marca    INTEGER;
    v_tf_orig     INTEGER;
    v_tf_dest     INTEGER;
    v_t1          INTEGER;
    v_t2          INTEGER;
    v_t3          INTEGER;
BEGIN
    SELECT cliente_id INTO v_cli_id FROM cliente ORDER BY cliente_id LIMIT 1;
    SELECT tipo_tarifa_id INTO v_tt_reg FROM tipo_tarifa WHERE nombre = 'Tarifa Regular';
    SELECT categoria_id INTO v_cat_ad FROM categoria_pasajero WHERE nombre = 'Adulto';

    IF v_cli_id IS NULL OR v_tt_reg IS NULL OR v_cat_ad IS NULL THEN
        RAISE EXCEPTION 'WF6 SETUP FAIL: Missing cliente / tipo_tarifa / categoria_pasajero!';
    END IF;

    -- Step 1A: Hybrid dynamic lookup (bounded JOIN LATERAL on 'de_paso' 2/3-tramo runs)
    WITH multi_ruta AS (
        SELECT ruta_id, COUNT(*)::int AS n_tramos, MIN(secuencia) AS mn, MAX(secuencia) AS mx
        FROM tramo
        GROUP BY ruta_id
        HAVING COUNT(*) BETWEEN 2 AND 3
           AND MAX(secuencia) - MIN(secuencia) + 1 = COUNT(*)
    )
    SELECT co.corrida_id, co.ruta_id, mr.n_tramos, tf.tarifa_id, tf.precio_base,
           co.fecha_hora_salida, lat.asiento_id
    INTO v_corrida_id, v_ruta_id, v_n_tramos, v_tarifa_id, v_precio_base,
         v_salida, v_asiento_id
    FROM (
        SELECT corrida_id, autobus_id, ruta_id, fecha_hora_salida
        FROM corrida
        WHERE tipo_corrida = 'de_paso' AND estado = 'programada'
        ORDER BY corrida_id
        LIMIT 200
    ) co
    JOIN multi_ruta mr ON mr.ruta_id = co.ruta_id
    JOIN tramo t_ini ON t_ini.ruta_id = mr.ruta_id AND t_ini.secuencia = mr.mn
    JOIN tramo t_fin ON t_fin.ruta_id = mr.ruta_id AND t_fin.secuencia = mr.mx
    JOIN autobus ab ON ab.autobus_id = co.autobus_id
    JOIN tarifa tf ON tf.terminal_origen_id = t_ini.terminal_origen_id
                  AND tf.terminal_destino_id = t_fin.terminal_destino_id
                  AND tf.marca_id = ab.marca_id
                  AND co.fecha_hora_salida::date BETWEEN tf.vigencia_inicio AND tf.vigencia_fin
                  AND (co.fecha_hora_salida - INTERVAL '2 hours')::date >= tf.vigencia_inicio
    CROSS JOIN LATERAL (
        SELECT a.asiento_id
        FROM asiento a
        WHERE a.corrida_id = co.corrida_id
          AND (
              SELECT COUNT(*)
              FROM disponibilidad d
              JOIN tramo tr ON tr.tramo_id = d.tramo_id
              WHERE d.asiento_id = a.asiento_id
                AND tr.ruta_id = co.ruta_id
                AND d.estado = 'libre'
                AND d.bloqueo_expira IS NULL
          ) = mr.n_tramos
        ORDER BY a.asiento_id
        LIMIT 1
    ) lat
    WHERE t_ini.terminal_origen_id <> t_fin.terminal_destino_id
    ORDER BY co.corrida_id
    LIMIT 1;

    -- Step 1B: Deterministic synthetic fallback if no existing run satisfied all criteria
    IF v_corrida_id IS NULL THEN
        SELECT mr.ruta_id, mr.n_tramos, t_ini.terminal_origen_id, t_fin.terminal_destino_id
        INTO v_ruta_id, v_n_tramos, v_orig_t, v_dest_t
        FROM (
            SELECT ruta_id, COUNT(*)::int AS n_tramos, MIN(secuencia) AS mn, MAX(secuencia) AS mx
            FROM tramo
            GROUP BY ruta_id
            HAVING COUNT(*) BETWEEN 2 AND 3
               AND MAX(secuencia) - MIN(secuencia) + 1 = COUNT(*)
        ) mr
        JOIN tramo t_ini ON t_ini.ruta_id = mr.ruta_id AND t_ini.secuencia = mr.mn
        JOIN tramo t_fin ON t_fin.ruta_id = mr.ruta_id AND t_fin.secuencia = mr.mx
        WHERE t_ini.terminal_origen_id <> t_fin.terminal_destino_id
        ORDER BY mr.n_tramos DESC, mr.ruta_id
        LIMIT 1;

        IF v_ruta_id IS NULL THEN
            SELECT terminal_id INTO v_t1 FROM terminal ORDER BY terminal_id LIMIT 1;
            SELECT terminal_id INTO v_t2 FROM terminal WHERE terminal_id <> v_t1 ORDER BY terminal_id LIMIT 1;
            SELECT terminal_id INTO v_t3 FROM terminal WHERE terminal_id NOT IN (v_t1, v_t2) ORDER BY terminal_id LIMIT 1;
            INSERT INTO ruta (nombre) VALUES ('Ruta Sintetica E2E WF6') RETURNING ruta_id INTO v_ruta_id;
            INSERT INTO tramo (ruta_id, terminal_origen_id, terminal_destino_id, secuencia, min_salida, min_llegada) VALUES
                (v_ruta_id, v_t1, v_t2, 1, 0, 90),
                (v_ruta_id, v_t2, v_t3, 2, 100, 210);
            v_n_tramos := 2;
            v_orig_t := v_t1;
            v_dest_t := v_t3;
        END IF;

        SELECT autobus_id, marca_id INTO v_bus_id, v_marca_id
        FROM autobus WHERE estado_autobus = 'activo' ORDER BY autobus_id LIMIT 1;

        v_win_ini := GREATEST(COALESCE((SELECT MAX(vigencia_fin) FROM tarifa), DATE '2027-02-28') + 1, DATE '2027-04-15');
        v_precio_base := 680.00;
        INSERT INTO tarifa (terminal_origen_id, terminal_destino_id, marca_id, precio_base, vigencia_inicio, vigencia_fin)
        VALUES (v_orig_t, v_dest_t, v_marca_id, v_precio_base, v_win_ini, v_win_ini + 10)
        RETURNING tarifa_id INTO v_tarifa_id;

        v_salida := v_win_ini::timestamp + TIME '12:00:00';
        INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
        VALUES (v_bus_id, v_ruta_id, v_salida, 'de_paso', 'programada', 2, 1)
        RETURNING corrida_id INTO v_corrida_id;

        INSERT INTO asiento (corrida_id, numero_asiento) VALUES (v_corrida_id, '1') RETURNING asiento_id INTO v_asiento_id;
        INSERT INTO disponibilidad (asiento_id, tramo_id, estado, bloqueo_expira)
        SELECT v_asiento_id, tr.tramo_id, 'libre', NULL
        FROM tramo tr WHERE tr.ruta_id = v_ruta_id ORDER BY tr.secuencia;
    END IF;

    v_now := v_salida - INTERVAL '2 hours';
    v_exp := v_now + INTERVAL '1 hour';

    -- Step 2: Create cart & detalle_carrito (with corrida_id)
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli_id, 'E2EWF6001', v_now, v_exp, 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res_id;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_id, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_ad, 'Lucia', 'Fernandez', v_precio_base, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_id;

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_id) <> v_precio_base THEN
        RAISE EXCEPTION 'WF6 FAIL: trg_recalcular_total_carrito expected %!', v_precio_base;
    END IF;

    -- Step 3: Insert detalle_disponibilidad tramo-by-tramo in secuencia order (proving DEFERRABLE trigger)
    FOR v_tr_rec IN
        SELECT d.disponibilidad_id, tr.secuencia
        FROM disponibilidad d
        JOIN tramo tr ON tr.tramo_id = d.tramo_id
        WHERE d.asiento_id = v_asiento_id AND tr.ruta_id = v_ruta_id
        ORDER BY tr.secuencia
    LOOP
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        VALUES (v_det_id, v_tr_rec.disponibilidad_id);
    END LOOP;

    IF (
        SELECT COUNT(*)
        FROM disponibilidad d
        JOIN detalle_disponibilidad dd ON dd.disponibilidad_id = d.disponibilidad_id
        WHERE dd.detalle_id = v_det_id
          AND d.estado = 'bloqueado'
          AND d.bloqueo_expira = v_exp
    ) <> v_n_tramos THEN
        RAISE EXCEPTION 'WF6 FAIL: trg_bloquear_asiento did not lock all % contiguous tramos!', v_n_tramos;
    END IF;

    -- Flush deferred trg_validar_tramos_tarifa, then restore DEFERRED
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    -- Assert single-seat, single-corrida, route, brand, OD, and contiguous secuencia invariants
    SELECT COUNT(*), COUNT(DISTINCT a.asiento_id), COUNT(DISTINCT a.corrida_id),
           MIN(tr.secuencia), MAX(tr.secuencia), BOOL_AND(tr.ruta_id = v_ruta_id)
    INTO v_dd_cnt, v_seat_cnt, v_cor_cnt, v_min_seq, v_max_seq, v_route_ok
    FROM detalle_disponibilidad dd
    JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
    JOIN asiento a ON a.asiento_id = d.asiento_id
    JOIN tramo tr ON tr.tramo_id = d.tramo_id
    WHERE dd.detalle_id = v_det_id;

    SELECT tr.terminal_origen_id INTO v_first_orig
    FROM detalle_disponibilidad dd
    JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
    JOIN tramo tr ON tr.tramo_id = d.tramo_id
    WHERE dd.detalle_id = v_det_id
    ORDER BY tr.secuencia ASC LIMIT 1;

    SELECT tr.terminal_destino_id INTO v_last_dest
    FROM detalle_disponibilidad dd
    JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
    JOIN tramo tr ON tr.tramo_id = d.tramo_id
    WHERE dd.detalle_id = v_det_id
    ORDER BY tr.secuencia DESC LIMIT 1;

    SELECT tf.marca_id, tf.terminal_origen_id, tf.terminal_destino_id, ab.marca_id
    INTO v_tf_marca, v_tf_orig, v_tf_dest, v_ab_marca
    FROM detalle_carrito dc
    JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
    JOIN corrida co ON co.corrida_id = dc.corrida_id
    JOIN autobus ab ON ab.autobus_id = co.autobus_id
    WHERE dc.detalle_id = v_det_id;

    IF v_dd_cnt <> v_n_tramos OR v_seat_cnt <> 1 OR v_cor_cnt <> 1
       OR (v_max_seq - v_min_seq + 1) <> v_n_tramos OR NOT v_route_ok
       OR v_first_orig <> v_tf_orig OR v_last_dest <> v_tf_dest OR v_tf_marca <> v_ab_marca THEN
        RAISE EXCEPTION 'WF6 FAIL: Contiguous multi-tramo invariants violated!';
    END IF;

    -- Step 4: Payment -> vendido -> boleto
    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res_id, 'tarjeta_credito', v_precio_base, 'AUT-E2E-WF6', v_now + INTERVAL '5 minutes', 'aprobado');

    UPDATE disponibilidad SET estado = 'vendido', bloqueo_expira = NULL
    WHERE disponibilidad_id IN (SELECT disponibilidad_id FROM detalle_disponibilidad WHERE detalle_id = v_det_id);

    UPDATE detalle_carrito SET estado = 'pagado' WHERE detalle_id = v_det_id;
    UPDATE carrito_reservacion SET estado = 'pagado' WHERE reservacion_id = v_res_id;

    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, estado, fecha_emision)
    VALUES ('BOL-E2E-WF6-001', NULL, v_det_id, 'vigente', v_now + INTERVAL '6 minutes');

    IF (
        SELECT COUNT(*)
        FROM disponibilidad d
        JOIN detalle_disponibilidad dd ON dd.disponibilidad_id = d.disponibilidad_id
        WHERE dd.detalle_id = v_det_id AND d.estado = 'vendido' AND d.bloqueo_expira IS NULL
    ) <> v_n_tramos THEN
        RAISE EXCEPTION 'WF6 FAIL: Not all tramos transitioned to vendido + NULL bloqueo_expira!';
    END IF;

    IF (SELECT estado FROM boleto WHERE boleto_id = 'BOL-E2E-WF6-001') <> 'vigente' THEN
        RAISE EXCEPTION 'WF6 FAIL: Boleto is not vigente!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    RAISE NOTICE 'Workflow 6 PASSED (%-tramo contiguous de_paso booking, full-OD tarifa, deferred trigger validation).', v_n_tramos;
END $$;
RELEASE SAVEPOINT sp_wf6;

-- ---------------------------------------------------------------------
-- [Workflow 7] Infante End-to-End (7A Accompanied + 7B Standalone Free +
--              7C Standalone Seguro+SaldoMax+Cancel + 7D >2 Cupo NULL)
-- ---------------------------------------------------------------------
SAVEPOINT sp_wf7;
DO $$
DECLARE
    v_cli_id       INTEGER;
    v_sm_id        INTEGER;
    v_sm_ini       NUMERIC(10,2);
    v_sm_fin       NUMERIC(10,2);
    v_ruta_id      INTEGER;
    v_tramo_id     INTEGER;
    v_marca_id     INTEGER;
    v_bus_id       INTEGER;
    v_tarifa_id    INTEGER;
    v_precio_base  NUMERIC(10,2);
    v_tf_ini       DATE;
    v_tf_fin       DATE;
    v_now          TIMESTAMP;
    v_exp          TIMESTAMP;
    v_salida       TIMESTAMP;
    v_corrida_id   INTEGER;
    v_disp_1       INTEGER;
    v_tt_reg       INTEGER;
    v_cat_ad       INTEGER;
    v_cat_inf      INTEGER;
    v_res_1        INTEGER;
    v_res_2        INTEGER;
    v_res_3        INTEGER;
    v_res_4        INTEGER;
    v_det_ad       INTEGER;
    v_det_inf_acc  INTEGER;
    v_det_inf_free INTEGER;
    v_det_inf_seg  INTEGER;
    v_pago_sm      INTEGER;
    v_canc_seg     INTEGER;
    v_vendido_cnt  INTEGER;
    v_libre_cnt    INTEGER;
    v_inf_join_cnt INTEGER;
    v_view_cnt     INTEGER;
    v_inf_active   INTEGER;
    v_inf_dd_cnt   INTEGER;
BEGIN
    SELECT t.ruta_id, t.tramo_id, tf.marca_id, tf.tarifa_id, tf.precio_base,
           tf.vigencia_inicio, tf.vigencia_fin
    INTO v_ruta_id, v_tramo_id, v_marca_id, v_tarifa_id, v_precio_base, v_tf_ini, v_tf_fin
    FROM tramo t
    JOIN (SELECT ruta_id FROM tramo GROUP BY ruta_id HAVING COUNT(*) = 1) r1 ON r1.ruta_id = t.ruta_id
    JOIN tarifa tf ON tf.terminal_origen_id = t.terminal_origen_id
                  AND tf.terminal_destino_id = t.terminal_destino_id
    WHERE tf.vigencia_fin >= GREATEST(tf.vigencia_inicio + 6, DATE '2026-12-20')
      AND EXISTS (SELECT 1 FROM autobus ab WHERE ab.marca_id = tf.marca_id AND ab.estado_autobus = 'activo')
    ORDER BY t.ruta_id, tf.marca_id, tf.tarifa_id LIMIT 1;

    v_now    := GREATEST(v_tf_ini, DATE '2026-12-10')::timestamp + TIME '11:00:00';
    v_exp    := v_now + INTERVAL '1 hour';
    v_salida := GREATEST(v_now::date + 5, DATE '2026-12-16')::timestamp + TIME '10:00:00';

    SELECT cl.cliente_id, sm.saldo_max_id, sm.saldo
    INTO v_cli_id, v_sm_id, v_sm_ini
    FROM saldo_max sm
    JOIN cuenta cu ON cu.cuenta_id = sm.cuenta_id
    JOIN cliente cl ON cl.cliente_id = cu.cliente_id
    WHERE sm.saldo >= 500.00
      AND sm.fecha_vigencia >= GREATEST(v_now::date, DATE '2026-12-20')
    ORDER BY sm.saldo_max_id LIMIT 1;

    SELECT autobus_id INTO v_bus_id FROM autobus WHERE marca_id = v_marca_id AND estado_autobus = 'activo' ORDER BY autobus_id LIMIT 1;
    SELECT tipo_tarifa_id INTO v_tt_reg FROM tipo_tarifa WHERE nombre = 'Tarifa Regular';
    SELECT categoria_id INTO v_cat_ad FROM categoria_pasajero WHERE nombre = 'Adulto';
    SELECT categoria_id INTO v_cat_inf FROM categoria_pasajero WHERE ocupa_asiento = FALSE LIMIT 1;

    IF v_cli_id IS NULL OR v_ruta_id IS NULL OR v_bus_id IS NULL OR v_cat_inf IS NULL THEN
        RAISE EXCEPTION 'WF7 SETUP FAIL: Missing dynamic parent rows!';
    END IF;

    INSERT INTO corrida (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
    VALUES (v_bus_id, v_ruta_id, v_salida, 'directo', 'programada', 4, 1)
    RETURNING corrida_id INTO v_corrida_id;

    INSERT INTO asiento (corrida_id, numero_asiento)
    SELECT v_corrida_id, gs::varchar(4) FROM generate_series(1, 4) gs;

    INSERT INTO disponibilidad (asiento_id, tramo_id, estado, bloqueo_expira)
    SELECT a.asiento_id, v_tramo_id, 'libre', NULL
    FROM asiento a WHERE a.corrida_id = v_corrida_id;

    SELECT d.disponibilidad_id INTO v_disp_1
    FROM disponibilidad d JOIN asiento a USING (asiento_id)
    WHERE a.corrida_id = v_corrida_id AND a.numero_asiento = '1';

    -- 7A: Accompanied Adulto + Infante (seguro = FALSE, precio = 0.00)
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli_id, 'E2EWF7001', v_now, v_exp, 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res_1;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_1, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_ad, 'Ana', 'Lopez', v_precio_base, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_ad;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_1, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_inf, 'Bebe1', 'Lopez', 0.00, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_inf_acc;

    INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id) VALUES (v_det_ad, v_disp_1);

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_1) <> v_precio_base THEN
        RAISE EXCEPTION 'WF7-7A FAIL: trg_recalcular_total_carrito expected %!', v_precio_base;
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res_1, 'tarjeta_debito', v_precio_base, 'AUT-E2E-WF7A', v_now + INTERVAL '3 minutes', 'aprobado');

    UPDATE disponibilidad SET estado = 'vendido', bloqueo_expira = NULL WHERE disponibilidad_id = v_disp_1;
    UPDATE detalle_carrito SET estado = 'pagado' WHERE reservacion_id = v_res_1;
    UPDATE carrito_reservacion SET estado = 'pagado' WHERE reservacion_id = v_res_1;

    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, estado, fecha_emision) VALUES
        ('BOL-WF7-AD',      NULL, v_det_ad,      'vigente', v_now + INTERVAL '4 minutes'),
        ('BOL-WF7-INF-ACC', NULL, v_det_inf_acc, 'vigente', v_now + INTERVAL '4 minutes');

    -- 7B: Standalone Infante (seguro = FALSE, precio = 0.00; 0 pagos & reembolsado cancelacion)
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli_id, 'E2EWF7002', v_now + INTERVAL '5 minutes', v_exp + INTERVAL '5 minutes', 0, 'pendiente', 'app')
    RETURNING reservacion_id INTO v_res_2;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_2, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_inf, 'Bebe2', 'Lopez', 0.00, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_inf_free;

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_2) <> 0.00 THEN
        RAISE EXCEPTION 'WF7-7B FAIL: Cart 2 total is not 0.00!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    UPDATE detalle_carrito SET estado = 'pagado' WHERE detalle_id = v_det_inf_free;
    UPDATE carrito_reservacion SET estado = 'pagado' WHERE reservacion_id = v_res_2;
    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, estado, fecha_emision)
    VALUES ('BOL-WF7-INF-FREE', NULL, v_det_inf_free, 'vigente', v_now + INTERVAL '6 minutes');

    -- Cancel free Infante (0.00 refund must use 'reembolsado', never 'abonado' with 0.00 detalle_saldo_max)
    INSERT INTO cancelacion (boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
    VALUES ('BOL-WF7-INF-FREE', v_now + INTERVAL '8 minutes', 'Cancelacion Infante sin seguro', 0.00, 'reembolsado');
    UPDATE boleto SET estado = 'cancelado' WHERE boleto_id = 'BOL-WF7-INF-FREE';
    UPDATE detalle_carrito SET estado = 'cancelado' WHERE detalle_id = v_det_inf_free;

    -- 7C: Standalone Infante (seguro = TRUE, precio = 45.00) + full saldo_max lifecycle + v_boleto_corrida
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli_id, 'E2EWF7003', v_now + INTERVAL '10 minutes', v_exp + INTERVAL '10 minutes', 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res_3;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_3, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_inf, 'Bebe3', 'Lopez', 45.00, TRUE, 'pendiente')
    RETURNING detalle_id INTO v_det_inf_seg;

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_3) <> 45.00 THEN
        RAISE EXCEPTION 'WF7-7C FAIL: trg_recalcular_total_carrito expected 45.00!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    INSERT INTO pago (reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
    VALUES (v_res_3, 'saldo_max', 45.00, 'SMX-E2E-WF7', v_now + INTERVAL '11 minutes', 'aprobado')
    RETURNING pago_id INTO v_pago_sm;

    INSERT INTO detalle_saldo_max (cancelacion_id, saldo_max_id, pago_id, tipo_movimiento, monto, fecha_hora, descripcion)
    VALUES (NULL, v_sm_id, v_pago_sm, 'cargo', 45.00, v_now + INTERVAL '11 minutes', 'Cargo Infante Seguro E2E WF7');

    UPDATE saldo_max SET saldo = saldo - 45.00 WHERE saldo_max_id = v_sm_id;
    UPDATE detalle_carrito SET estado = 'pagado' WHERE detalle_id = v_det_inf_seg;
    UPDATE carrito_reservacion SET estado = 'pagado' WHERE reservacion_id = v_res_3;

    INSERT INTO boleto (boleto_id, folio_factura, detalle_id, estado, fecha_emision)
    VALUES ('BOL-WF7-INF-SEG', NULL, v_det_inf_seg, 'vigente', v_now + INTERVAL '12 minutes');

    -- Verify 0 usado tickets, 1 vendido seat (Adulto) and 3 libre seats (0 seats consumed by Infantes)
    IF EXISTS (SELECT 1 FROM boleto b JOIN detalle_carrito dc USING (detalle_id) WHERE dc.corrida_id = v_corrida_id AND b.estado = 'usado') THEN
        RAISE EXCEPTION 'WF7-7C FAIL: Found unexpected usado ticket!';
    END IF;

    SELECT COUNT(*) FILTER (WHERE d.estado = 'vendido'),
           COUNT(*) FILTER (WHERE d.estado = 'libre')
    INTO v_vendido_cnt, v_libre_cnt
    FROM disponibilidad d
    JOIN asiento a ON a.asiento_id = d.asiento_id
    WHERE a.corrida_id = v_corrida_id;

    IF v_vendido_cnt <> 1 OR v_libre_cnt <> 3 THEN
        RAISE EXCEPTION 'WF7-7C FAIL: Expected 1 vendido + 3 libre seats, got % / %!', v_vendido_cnt, v_libre_cnt;
    END IF;

    -- Verify Infante ticket visibility via detalle_carrito.corrida_id & public.v_boleto_corrida
    SELECT COUNT(*) INTO v_inf_join_cnt
    FROM boleto b
    JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
    JOIN corrida co ON co.corrida_id = dc.corrida_id
    LEFT JOIN detalle_disponibilidad dd ON dd.detalle_id = dc.detalle_id
    WHERE b.boleto_id IN ('BOL-WF7-INF-ACC', 'BOL-WF7-INF-FREE', 'BOL-WF7-INF-SEG')
      AND co.corrida_id = v_corrida_id
      AND dd.detalle_id IS NULL;

    IF v_inf_join_cnt <> 3 THEN
        RAISE EXCEPTION 'WF7-7C FAIL: Direct dc.corrida_id join missed Infante tickets (%/3)!', v_inf_join_cnt;
    END IF;

    IF to_regclass('public.v_boleto_corrida') IS NOT NULL THEN
        EXECUTE 'SELECT COUNT(*) FROM public.v_boleto_corrida WHERE boleto_id IN ($1, $2, $3) AND corrida_id = $4'
        INTO v_view_cnt
        USING 'BOL-WF7-INF-ACC', 'BOL-WF7-INF-FREE', 'BOL-WF7-INF-SEG', v_corrida_id;
        IF v_view_cnt <> 3 THEN
            RAISE EXCEPTION 'WF7-7C FAIL: public.v_boleto_corrida missed Infante tickets (%/3)!', v_view_cnt;
        END IF;
    END IF;

    -- Cancel standalone Infante seguro=TRUE via saldo_max abono (0 seats released)
    INSERT INTO cancelacion (boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
    VALUES ('BOL-WF7-INF-SEG', v_now + INTERVAL '15 minutes', 'Cancelacion Infante con seguro', 45.00, 'abonado')
    RETURNING cancelacion_id INTO v_canc_seg;

    UPDATE boleto SET estado = 'cancelado' WHERE boleto_id = 'BOL-WF7-INF-SEG';
    UPDATE detalle_carrito SET estado = 'cancelado' WHERE detalle_id = v_det_inf_seg;

    INSERT INTO detalle_saldo_max (cancelacion_id, saldo_max_id, pago_id, tipo_movimiento, monto, fecha_hora, descripcion)
    VALUES (v_canc_seg, v_sm_id, NULL, 'abono', 45.00, v_now + INTERVAL '15 minutes', 'Abono Infante Seguro E2E WF7');

    UPDATE saldo_max SET saldo = saldo + 45.00 WHERE saldo_max_id = v_sm_id RETURNING saldo INTO v_sm_fin;
    IF v_sm_fin <> v_sm_ini THEN
        RAISE EXCEPTION 'WF7-7C FAIL: saldo_max reconciliation failed (expected %, got %)!', v_sm_ini, v_sm_fin;
    END IF;

    -- 7D: trg_validar_cupo_categoria allows >= 3 active Infantes on same corrida (cupo_por_corrida IS NULL)
    INSERT INTO carrito_reservacion (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cli_id, 'E2EWF7004', v_now + INTERVAL '20 minutes', v_exp + INTERVAL '20 minutes', 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res_4;

    INSERT INTO detalle_carrito (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id, nombre_pasajero, apellidos_pasajero, precio, seguro, estado) VALUES
        (v_res_4, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_inf, 'Bebe4', 'Lopez', 45.00, TRUE,  'pendiente'),
        (v_res_4, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_inf, 'Bebe5', 'Lopez', 45.00, TRUE,  'pendiente'),
        (v_res_4, v_corrida_id, v_tarifa_id, v_tt_reg, v_cat_inf, 'Bebe6', 'Lopez',  0.00, FALSE, 'pendiente');

    IF (SELECT total FROM carrito_reservacion WHERE reservacion_id = v_res_4) <> 90.00 THEN
        RAISE EXCEPTION 'WF7-7D FAIL: trg_recalcular_total_carrito expected 90.00!';
    END IF;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;

    SELECT COUNT(*) INTO v_inf_active
    FROM detalle_carrito
    WHERE corrida_id = v_corrida_id AND categoria_id = v_cat_inf AND estado IN ('pendiente', 'pagado');

    SELECT COUNT(*) INTO v_inf_dd_cnt
    FROM detalle_disponibilidad dd
    JOIN detalle_carrito dc ON dc.detalle_id = dd.detalle_id
    WHERE dc.corrida_id = v_corrida_id AND dc.categoria_id = v_cat_inf;

    IF v_inf_active < 4 OR v_inf_dd_cnt <> 0 THEN
        RAISE EXCEPTION 'WF7-7D FAIL: Expected >=4 active Infantes and 0 seats, got % / %!', v_inf_active, v_inf_dd_cnt;
    END IF;

    RAISE NOTICE 'Workflow 7 PASSED (7A-7D Infante accompanied/standalone, 0.00 & 45.00 seguro, saldo_max, v_boleto_corrida, cupo NULL).';
END $$;
RELEASE SAVEPOINT sp_wf7;

DO $$
BEGIN
    RAISE NOTICE '02_e2e_transaccional.sql PASSED (WF1..WF7 + sp_seq_probe, rolling back all workflows cleanly).';
END $$;

ROLLBACK;
