-- Pruebas focalizadas de los cuatro triggers y de pasajeros Infante.
-- Todo el DML de prueba corre en una unica transaccion terminada en ROLLBACK.
-- Las excepciones negativas se capturan en subtransacciones PL/pgSQL.
\set ON_ERROR_STOP on
SET client_encoding = 'UTF8';

BEGIN;

DO $m3$
DECLARE
    v_cliente       INTEGER;
    v_bus           INTEGER;
    v_marca         INTEGER;
    v_ruta          INTEGER;
    v_corrida       INTEGER;
    v_tarifa_full   INTEGER;
    v_tarifa_seg1   INTEGER;
    v_tarifa_otra   INTEGER;
    v_sec1          INTEGER;
    v_sec2          INTEGER;
    v_sec3          INTEGER;
    v_cat_adulto    INTEGER;
    v_cat_infante   INTEGER;
    v_cat_cupo      INTEGER;
    v_cupo          INTEGER;
    v_res           INTEGER;
    v_res_total     INTEGER;
    v_det_a         INTEGER;
    v_det_b         INTEGER;
    v_det_blocked   INTEGER;
    v_det_gap       INTEGER;
    v_det_od        INTEGER;
    v_det_infant    INTEGER;
    v_det_infant_bad INTEGER;
    v_asiento       INTEGER;
    v_disp1         INTEGER;
    v_disp2         INTEGER;
    v_disp3         INTEGER;
    v_disp_blocked  INTEGER;
    v_disp_infant   INTEGER;
    v_total         NUMERIC(10,2);
    v_caught        BOOLEAN;
    v_error         TEXT;
    v_i             INTEGER;
BEGIN
    SELECT cliente_id INTO STRICT v_cliente FROM cliente ORDER BY cliente_id LIMIT 1;
    SELECT categoria_id INTO STRICT v_cat_adulto
    FROM categoria_pasajero
    WHERE ocupa_asiento AND cupo_por_corrida IS NULL
    ORDER BY categoria_id LIMIT 1;
    SELECT categoria_id INTO STRICT v_cat_infante
    FROM categoria_pasajero
    WHERE NOT ocupa_asiento
    ORDER BY categoria_id LIMIT 1;
    SELECT categoria_id, cupo_por_corrida INTO STRICT v_cat_cupo, v_cupo
    FROM categoria_pasajero
    WHERE cupo_por_corrida IS NOT NULL
    ORDER BY categoria_id LIMIT 1;

    WITH ruta_meta AS (
        SELECT t.ruta_id, count(*)::INTEGER AS n_tramos,
               (array_agg(t.terminal_origen_id ORDER BY t.secuencia))[1] AS origen,
               (array_agg(t.terminal_destino_id ORDER BY t.secuencia DESC))[1] AS destino
        FROM tramo t
        GROUP BY t.ruta_id
        HAVING count(*) >= 3
    )
    SELECT rm.ruta_id, tf.marca_id, tf.tarifa_id, t1.tarifa_id, s1.tramo_id, s2.tramo_id, s3.tramo_id
      INTO STRICT v_ruta, v_marca, v_tarifa_full, v_tarifa_seg1, v_sec1, v_sec2, v_sec3
      FROM ruta_meta rm
      JOIN tarifa tf ON tf.terminal_origen_id = rm.origen
                    AND tf.terminal_destino_id = rm.destino
                    AND DATE '2026-12-20' BETWEEN tf.vigencia_inicio AND tf.vigencia_fin
      JOIN tramo s1 ON s1.ruta_id = rm.ruta_id AND s1.secuencia = 1
      JOIN tramo s2 ON s2.ruta_id = rm.ruta_id AND s2.secuencia = 2
      JOIN tramo s3 ON s3.ruta_id = rm.ruta_id AND s3.secuencia = 3
      JOIN tarifa t1 ON t1.terminal_origen_id = s1.terminal_origen_id
                    AND t1.terminal_destino_id = s1.terminal_destino_id
                    AND t1.marca_id = tf.marca_id
                    AND DATE '2026-12-20' BETWEEN t1.vigencia_inicio AND t1.vigencia_fin
     WHERE EXISTS (SELECT 1 FROM autobus a
                   WHERE a.marca_id = tf.marca_id AND a.estado_autobus = 'activo'
                     AND a.numero_asientos >= 8)
     ORDER BY rm.ruta_id, tf.marca_id
     LIMIT 1;

    SELECT a.autobus_id INTO STRICT v_bus
    FROM autobus a
    WHERE a.marca_id = v_marca AND a.estado_autobus = 'activo'
      AND a.numero_asientos >= 8
    ORDER BY a.autobus_id LIMIT 1;

    SELECT tf.tarifa_id INTO STRICT v_tarifa_otra
    FROM tarifa tf
    WHERE tf.terminal_origen_id = (SELECT terminal_origen_id FROM tramo WHERE tramo_id = v_sec1)
      AND tf.terminal_destino_id = (SELECT terminal_destino_id FROM tramo WHERE tramo_id = v_sec1)
      AND tf.marca_id <> v_marca
      AND DATE '2026-12-20' BETWEEN tf.vigencia_inicio AND tf.vigencia_fin
    ORDER BY tf.marca_id LIMIT 1;

    INSERT INTO corrida
        (autobus_id, ruta_id, fecha_hora_salida, tipo_corrida, estado, anden, puerta)
    VALUES (v_bus, v_ruta, TIMESTAMP '2026-12-20 10:00:00',
            'de_paso', 'programada', 1, 1)
    RETURNING corrida_id INTO v_corrida;

    INSERT INTO asiento (corrida_id, numero_asiento)
    SELECT v_corrida, n::TEXT FROM generate_series(1, 8) AS n;

    INSERT INTO disponibilidad (asiento_id, tramo_id, estado)
    SELECT a.asiento_id, t.tramo_id, 'libre'
    FROM asiento a
    JOIN tramo t ON t.ruta_id = v_ruta AND t.secuencia BETWEEN 1 AND 3
    WHERE a.corrida_id = v_corrida;

    SELECT a.asiento_id INTO STRICT v_asiento
    FROM asiento a
    WHERE a.corrida_id = v_corrida AND a.numero_asiento = '1';

    SELECT disponibilidad_id INTO STRICT v_disp1 FROM disponibilidad
    WHERE asiento_id = v_asiento AND tramo_id = v_sec1;
    SELECT disponibilidad_id INTO STRICT v_disp2 FROM disponibilidad
    WHERE asiento_id = v_asiento AND tramo_id = v_sec2;
    SELECT disponibilidad_id INTO STRICT v_disp3 FROM disponibilidad
    WHERE asiento_id = v_asiento AND tramo_id = v_sec3;

    SELECT a.asiento_id INTO STRICT v_asiento
    FROM asiento a
    WHERE a.corrida_id = v_corrida AND a.numero_asiento = '2';
    SELECT disponibilidad_id INTO STRICT v_disp_blocked FROM disponibilidad
    WHERE asiento_id = v_asiento AND tramo_id = v_sec1;

    SELECT a.asiento_id INTO STRICT v_asiento
    FROM asiento a
    WHERE a.corrida_id = v_corrida AND a.numero_asiento = '3';
    SELECT disponibilidad_id INTO STRICT v_disp_infant FROM disponibilidad
    WHERE asiento_id = v_asiento AND tramo_id = v_sec1;

    INSERT INTO carrito_reservacion
        (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cliente, 'NEG03MAIN', TIMESTAMP '2026-12-13 10:00',
            TIMESTAMP '2026-12-13 11:00', 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res;

    INSERT INTO carrito_reservacion
        (cliente_id, clave_reservacion, fecha_creacion, expira_en, total, estado, canal_venta)
    VALUES (v_cliente, 'NEG03TOTAL', TIMESTAMP '2026-12-13 10:00',
            TIMESTAMP '2026-12-13 11:00', 0, 'pendiente', 'web')
    RETURNING reservacion_id INTO v_res_total;

    INSERT INTO detalle_carrito
        (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
         nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res, v_corrida, v_tarifa_seg1, 1, v_cat_adulto,
            'Prueba', 'Bloqueo A', 100, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_a;
    INSERT INTO detalle_carrito
        (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
         nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res, v_corrida, v_tarifa_seg1, 1, v_cat_adulto,
            'Prueba', 'Bloqueo B', 100, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_b;
    INSERT INTO detalle_carrito
        (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
         nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res, v_corrida, v_tarifa_seg1, 1, v_cat_adulto,
            'Prueba', 'No Libre', 100, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_blocked;
    INSERT INTO detalle_carrito
        (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
         nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res, v_corrida, v_tarifa_full, 1, v_cat_adulto,
            'Prueba', 'Tramo Discontinuo', 100, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_gap;
    INSERT INTO detalle_carrito
        (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
         nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res, v_corrida, v_tarifa_full, 1, v_cat_adulto,
            'Prueba', 'OD Invalido', 100, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_od;
    INSERT INTO detalle_carrito
        (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
         nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res, v_corrida, v_tarifa_full, 1, v_cat_infante,
            'Prueba', 'Infante Valido', 100, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_infant;
    INSERT INTO detalle_carrito
        (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
         nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
    VALUES (v_res_total, v_corrida, v_tarifa_seg1, 1, v_cat_adulto,
            'Prueba', 'Total', 100, FALSE, 'pendiente')
    RETURNING detalle_id INTO v_det_infant_bad;

    SELECT total INTO v_total FROM carrito_reservacion WHERE reservacion_id = v_res_total;
    IF v_total <> 100 THEN
        RAISE EXCEPTION 'NEG-07 FAIL: total tras INSERT = %, se esperaba 100', v_total;
    END IF;
    UPDATE detalle_carrito SET precio = 125 WHERE detalle_id = v_det_infant_bad;
    SELECT total INTO v_total FROM carrito_reservacion WHERE reservacion_id = v_res_total;
    IF v_total <> 125 THEN
        RAISE EXCEPTION 'NEG-07 FAIL: total tras UPDATE = %, se esperaba 125', v_total;
    END IF;
    DELETE FROM detalle_carrito WHERE detalle_id = v_det_infant_bad;
    SELECT total INTO v_total FROM carrito_reservacion WHERE reservacion_id = v_res_total;
    IF v_total <> 0 THEN
        RAISE EXCEPTION 'NEG-07 FAIL: total tras DELETE = %, se esperaba 0', v_total;
    END IF;
    RAISE NOTICE 'NEG-07 PASS: el total del carrito se recalcula en INSERT/UPDATE/DELETE.';

    UPDATE disponibilidad
       SET estado = 'bloqueado', bloqueo_expira = TIMESTAMP '2026-12-13 11:00'
     WHERE disponibilidad_id = v_disp_blocked;
    v_caught := FALSE;
    BEGIN
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        VALUES (v_det_blocked, v_disp_blocked);
    EXCEPTION WHEN OTHERS THEN
        v_error := SQLERRM;
        IF position('no esta libre' IN v_error) = 0 THEN
            RAISE EXCEPTION 'NEG-02 FAIL: excepción inesperada al apartar plaza ocupada: %', v_error;
        END IF;
        v_caught := TRUE;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'NEG-02 FAIL: el trigger aceptó una plaza no libre.';
    END IF;
    RAISE NOTICE 'NEG-02 PASS: trg_bloquear_asiento rechaza una plaza no libre.';

    v_caught := FALSE;
    BEGIN
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        VALUES (v_det_a, v_disp1);
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        VALUES (v_det_b, v_disp1);
    EXCEPTION WHEN OTHERS THEN
        v_error := SQLERRM;
        IF position('no esta libre' IN v_error) = 0 THEN
            RAISE EXCEPTION 'NEG-01 FAIL: excepción inesperada en doble asignación: %', v_error;
        END IF;
        v_caught := TRUE;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'NEG-01 FAIL: el trigger permitió doble bloqueo.';
    END IF;
    RAISE NOTICE 'NEG-01 PASS: trg_bloquear_asiento impide doble bloqueo.';

    v_caught := FALSE;
    BEGIN
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        VALUES (v_det_gap, v_disp1), (v_det_gap, v_disp3);
        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN OTHERS THEN
        v_error := SQLERRM;
        IF position('tramos no contiguos' IN v_error) = 0 THEN
            RAISE EXCEPTION 'NEG-03 FAIL: excepción inesperada para tramos discontinuos: %', v_error;
        END IF;
        v_caught := TRUE;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'NEG-03 FAIL: el trigger aceptó tramos no contiguos.';
    END IF;
    RAISE NOTICE 'NEG-03 PASS: trg_validar_tramos_tarifa rechaza tramos no contiguos.';

    v_caught := FALSE;
    BEGIN
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        VALUES (v_det_od, v_disp2);
        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN OTHERS THEN
        v_error := SQLERRM;
        IF position('los tramos van de' IN v_error) = 0 THEN
            RAISE EXCEPTION 'NEG-04 FAIL: excepción inesperada para origen/destino inválido: %', v_error;
        END IF;
        v_caught := TRUE;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'NEG-04 FAIL: el trigger aceptó origen/destino distinto de tarifa.';
    END IF;
    RAISE NOTICE 'NEG-04 PASS: trg_validar_tramos_tarifa rechaza OD distinto de tarifa.';

    v_caught := FALSE;
    BEGIN
        INSERT INTO detalle_carrito
            (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
             nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res, v_corrida, v_tarifa_otra, 1, v_cat_adulto,
                'Prueba', 'Marca Invalida', 100, FALSE, 'pendiente');
        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN OTHERS THEN
        v_error := SQLERRM;
        IF position('la tarifa es de la marca' IN v_error) = 0 THEN
            RAISE EXCEPTION 'NEG-05 FAIL: excepción inesperada para marca de tarifa: %', v_error;
        END IF;
        v_caught := TRUE;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'NEG-05 FAIL: el trigger aceptó tarifa de otra marca.';
    END IF;
    RAISE NOTICE 'NEG-05 PASS: trg_validar_tramos_tarifa rechaza marca de tarifa incorrecta.';

    FOR v_i IN 1..v_cupo LOOP
        INSERT INTO detalle_carrito
            (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
             nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res, v_corrida, v_tarifa_full, 1, v_cat_cupo,
                'Prueba', 'Cupo ' || v_i, 100, FALSE, 'pendiente');
    END LOOP;
    v_caught := FALSE;
    BEGIN
        INSERT INTO detalle_carrito
            (reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
             nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
        VALUES (v_res, v_corrida, v_tarifa_full, 1, v_cat_cupo,
                'Prueba', 'Cupo Excedido', 100, FALSE, 'pendiente');
    EXCEPTION WHEN OTHERS THEN
        v_error := SQLERRM;
        IF position('cupo agotado' IN v_error) = 0 THEN
            RAISE EXCEPTION 'NEG-06 FAIL: excepción inesperada al exceder cupo: %', v_error;
        END IF;
        v_caught := TRUE;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'NEG-06 FAIL: trg_validar_cupo_categoria permitió exceder cupo %.', v_cupo;
    END IF;
    RAISE NOTICE 'NEG-06 PASS: trg_validar_cupo_categoria rechaza cupo excedido.';

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    RAISE NOTICE 'NEG-08 PASS: Infante válido sin disponibilidad pasa las restricciones diferidas.';

    v_caught := FALSE;
    BEGIN
        INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
        VALUES (v_det_infant, v_disp_infant);
        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN OTHERS THEN
        v_error := SQLERRM;
        IF position('no ocupa asiento' IN v_error) = 0 THEN
            RAISE EXCEPTION 'NEG-09 FAIL: excepción inesperada para Infante con asiento: %', v_error;
        END IF;
        v_caught := TRUE;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'NEG-09 FAIL: el trigger aceptó disponibilidad para Infante.';
    END IF;
    RAISE NOTICE 'NEG-09 PASS: trg_validar_tramos_tarifa impide asignar asiento al Infante.';
END
$m3$;

ROLLBACK;
\echo '03_pruebas_negativas.sql PASSED (9 pruebas, todos los cambios revertidos).'
