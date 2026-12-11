-- =====================================================================
-- m2_plan_ventas.sql - Plan determinista de la preventa (tablas pg_temp).
-- Lo incluyen factura.sql, carrito_reservacion.sql, detalle_carrito.sql,
-- detalle_disponibilidad.sql, pago.sql, boleto.sql, cancelacion.sql y
-- detalle_saldo_max.sql. Si el plan ya existe en la sesion no se recalcula.
-- No escribe en tablas permanentes.
--
-- Carritos (1,500,000; reservacion_id crece con fecha_creacion; ventana
-- 2026-09-15 00:00 .. 2026-12-13 23:59, corte de preventa 2026-12-14 00:00):
--   P  pendiente : ids 1,497,001..1,500,000, creados 2026-12-13 22:00..23:59,
--                  expira_en = creacion + 2 h (> corte). Sus plazas quedan
--                  'bloqueado' con bloqueo_expira = expira_en (Regla 37).
--   S  pagado    : boletos 'vigente'; sus plazas pasan a 'vendido'.
--   C  cancelado : todo el carrito pagado y despues cancelado (tarifa regular,
--                  cancelable). Boletos 'cancelado' + cancelacion. Conservan
--                  su detalle_disponibilidad y sus plazas quedan 'libre'
--                  (decision del usuario: la cancelacion libera la plaza).
--   E  expirado  : detalles 'cancelado', sin boleto ni detalle_disponibilidad
--                  (la plaza nunca salio del pool 'bloqueado').
--   X  cambio    : 1 pasajero; el boleto original queda 'cambiado' (detalle
--                  'cambiado', sin detalle_disponibilidad) y se emite un
--                  boleto nuevo en la corrida del dia siguiente (o anterior)
--                  de la misma ruta y marca, mismo precio; plaza 'vendido'.
-- Las plazas vendidas/apartadas salen del pool 'bloqueado' de M1C: la plaza
-- k-esima de una corrida es el k-esimo numero de asiento con
-- mod(hashtextextended(corrida_id||':'||numero, 0), 5) <> 0 (misma formula
-- que disponibilidad.sql); por eso el plan es reproducible sin leer estados.
-- Reparto de corridas: dia uniforme (10% de los carritos creados desde el
-- 2026-12-12 12:00 compran para el dia 0), a lo sumo 2 carritos por corrida
-- (ronda 0 -> plazas 1..4, ronda 1 -> plazas 5..8, cambios -> plazas 9..12);
-- las categorias con cupo solo se usan en el pasajero 1, asi que ninguna
-- corrida supera el cupo de 2.
-- =====================================================================

\ir m2_comun.sql

DO $plan$
DECLARE
    v_delta   BIGINT;
    v_bad     BIGINT;
BEGIN
    IF to_regclass('pg_temp.m2_fac') IS NOT NULL THEN
        RETURN;
    END IF;

    -- ---------- Pools de clientes ----------
    CREATE TEMP TABLE m2_pool1 AS   -- principal PF con monedero
    SELECT row_number() OVER (ORDER BY cu.cliente_id)::integer - 1 AS rn, cu.cliente_id
    FROM contribuyente cb
    JOIN cuenta cu ON cu.cuenta_id = cb.cuenta_id
    JOIN saldo_max sm ON sm.cuenta_id = cu.cuenta_id
    WHERE cb.contribuyente_id <= 1000000;
    CREATE UNIQUE INDEX ON m2_pool1 (rn);

    CREATE TEMP TABLE m2_pool2 AS   -- principal PF
    SELECT row_number() OVER (ORDER BY cu.cliente_id)::integer - 1 AS rn, cu.cliente_id
    FROM contribuyente cb
    JOIN cuenta cu ON cu.cuenta_id = cb.cuenta_id
    WHERE cb.contribuyente_id <= 1000000;
    CREATE UNIQUE INDEX ON m2_pool2 (rn);

    CREATE TEMP TABLE m2_ruta AS
    SELECT ruta_id, count(*)::integer AS n_tramos FROM tramo GROUP BY ruta_id;
    CREATE UNIQUE INDEX ON m2_ruta (ruta_id);

    -- ---------- Carritos: rol, tiempo, tamano ----------
    CREATE TEMP TABLE m2_cr0 AS
    SELECT r,
           CASE WHEN r > 1497000 THEN 'P'
                WHEN pg_temp.m2_u('Vrol' || r, 1000) < 139 THEN 'C'
                WHEN pg_temp.m2_u('Vrol' || r, 1000) < 152 THEN 'E'
                WHEN pg_temp.m2_u('Vrol' || r, 1000) < 165 THEN 'X'
                ELSE 'S' END::char(1) AS rol,
           CASE WHEN r <= 1497000
                THEN TIMESTAMP '2026-09-15 00:00:00'
                     + floor(7768800 * (1.4 * u - 0.4 * u * u)) * INTERVAL '1 second'
                ELSE TIMESTAMP '2026-12-13 22:00:30'
                     + floor((r - 1497001) * 2.38) * INTERVAL '1 second'
           END AS t_cr,
           CASE WHEN r <= 1497000 AND pg_temp.m2_u('Vrol' || r, 1000) BETWEEN 152 AND 164 THEN 1
                WHEN pg_temp.m2_u('Vn' || r, 100) < 75 THEN 1
                WHEN pg_temp.m2_u('Vn' || r, 100) < 95 THEN 2
                WHEN pg_temp.m2_u('Vn' || r, 100) < 98 THEN 3
                ELSE 4 END AS n0
    FROM generate_series(1, 1500000) r
    CROSS JOIN LATERAL (SELECT (r - 0.5) / 1497000.0 AS u) uu;

    -- Ajuste exacto a 2,000,000 detalles (Sum n + 1 detalle nuevo por cambio)
    SELECT 2000000 - (sum(n0) + count(*) FILTER (WHERE rol = 'X')) INTO v_delta FROM m2_cr0;

    CREATE TEMP TABLE m2_cr1 AS
    WITH adj AS (
        SELECT r, row_number() OVER (ORDER BY pg_temp.m2_h('Vadj' || r), r) AS k
        FROM m2_cr0
        WHERE rol = 'S' AND n0 = CASE WHEN v_delta > 0 THEN 1 ELSE 2 END
    )
    SELECT c.r, c.rol, c.t_cr,
           c.n0 + CASE WHEN a.k <= abs(v_delta) THEN sign(v_delta)::integer ELSE 0 END AS n,
           CASE WHEN c.t_cr >= TIMESTAMP '2026-12-12 12:00:00' AND pg_temp.m2_u('Vd0' || c.r, 100) < 10 THEN 0
                ELSE pg_temp.m2_u('Vdia' || c.r, 77) END AS dia
    FROM m2_cr0 c LEFT JOIN adj a USING (r);

    CREATE TEMP TABLE m2_cr AS
    WITH s AS (
        SELECT c.*, (row_number() OVER (PARTITION BY dia ORDER BY r) - 1)::integer AS rk
        FROM m2_cr1 c
    ),
    s2 AS (
        SELECT s.*, rk / 13409 AS ronda,
               dia * 13409 + 1 + ((rk % 13409)::bigint * 7919 % 13409)::integer AS corrida_id
        FROM s
    ),
    s3 AS (
        SELECT s2.*, co.ruta_id, co.fecha_hora_salida AS salida, ab.marca_id, ru.n_tramos,
               CASE WHEN ru.n_tramos = 1 THEN 1
                    WHEN pg_temp.m2_u('Vseg' || r, 100) < 45 THEN 1
                    ELSE 1 + pg_temp.m2_u('Vs' || r, ru.n_tramos) END AS sec_ini,
               CASE pg_temp.m2_u('Vcan' || r, 100) / 35 WHEN 0 THEN 'taquilla'
                    ELSE CASE WHEN pg_temp.m2_u('Vcan' || r, 100) < 75 THEN 'web' ELSE 'app' END END AS canal,
               CASE WHEN pg_temp.m2_u('Vcli' || r, 100) < 80 THEN 1
                    WHEN pg_temp.m2_u('Vcli' || r, 100) < 90 THEN 2 ELSE 3 END AS pool
        FROM s2
        JOIN corrida co ON co.corrida_id = s2.corrida_id
        JOIN autobus ab ON ab.autobus_id = co.autobus_id
        JOIN m2_ruta ru ON ru.ruta_id = co.ruta_id
    ),
    s4 AS (
        SELECT s3.*,
               CASE WHEN n_tramos = 1 THEN 1
                    WHEN pg_temp.m2_u('Vseg' || r, 100) < 45 THEN n_tramos
                    ELSE sec_ini + pg_temp.m2_u('Ve' || r, n_tramos - sec_ini + 1) END AS sec_fin,
               CASE WHEN rol = 'C' THEN 1
                    WHEN pg_temp.m2_u('Vtt' || r, 100) < 45 THEN 1
                    WHEN canal = 'taquilla' THEN
                        CASE WHEN pg_temp.m2_u('Vtt' || r, 100) < 75 THEN 4
                             WHEN pg_temp.m2_u('Vtt' || r, 100) < 90 THEN 5 ELSE 6 END
                    ELSE CASE WHEN pg_temp.m2_u('Vtt' || r, 100) < 55 THEN 2
                              WHEN pg_temp.m2_u('Vtt' || r, 100) < 75 THEN 3
                              WHEN pg_temp.m2_u('Vtt' || r, 100) < 90 THEN 5 ELSE 6 END
               END AS tipo_tarifa_id,
               CASE pool WHEN 1 THEN p1.cliente_id WHEN 2 THEN p2.cliente_id
                         ELSE 1 + pg_temp.m2_u('Vc3' || r, 1800000) END AS cliente_id
        FROM s3
        LEFT JOIN m2_pool1 p1 ON s3.pool = 1 AND p1.rn = pg_temp.m2_u('Vc1' || s3.r, (SELECT count(*)::integer FROM m2_pool1))
        LEFT JOIN m2_pool2 p2 ON s3.pool = 2 AND p2.rn = pg_temp.m2_u('Vc2' || s3.r, (SELECT count(*)::integer FROM m2_pool2))
    ),
    s5 AS (
        SELECT s4.*,
               t1.terminal_origen_id AS term_o, t2.terminal_destino_id AS term_d,
               tf.tarifa_id, tf.precio_base,
               cu.cuenta_id, sm.saldo_max_id,
               (SELECT min(cb.contribuyente_id) FROM contribuyente cb
                 WHERE cb.cuenta_id = cu.cuenta_id AND cb.contribuyente_id <= 1000000) AS contrib_pf,
               (SELECT min(cb.contribuyente_id) FROM contribuyente cb
                 WHERE cb.cuenta_id = cu.cuenta_id AND cb.contribuyente_id > 1000000) AS contrib_pm,
               CASE WHEN rol = 'P' THEN t_cr + INTERVAL '2 hours' ELSE t_cr + INTERVAL '30 minutes' END AS expira_en,
               t_cr + (240 + pg_temp.m2_u('Vtp' || r, 360)) * INTERVAL '1 second' AS t_pago,
               t_cr + (90 + pg_temp.m2_u('Vtr' || r, 60)) * INTERVAL '1 second' AS t_rech,
               CASE WHEN rol = 'P' THEN FALSE
                    WHEN rol = 'E' THEN pg_temp.m2_u('Vrej' || r, 100) < 30
                    ELSE pg_temp.m2_u('Vrej' || r, 100) < 3 END AS con_rechazo
        FROM s4
        JOIN tramo t1 ON t1.ruta_id = s4.ruta_id AND t1.secuencia = s4.sec_ini
        JOIN tramo t2 ON t2.ruta_id = s4.ruta_id AND t2.secuencia = s4.sec_fin
        JOIN tarifa tf ON tf.terminal_origen_id = t1.terminal_origen_id
                      AND tf.terminal_destino_id = t2.terminal_destino_id
                      AND tf.marca_id = s4.marca_id
        LEFT JOIN cuenta cu ON cu.cliente_id = s4.cliente_id
        LEFT JOIN saldo_max sm ON sm.cuenta_id = cu.cuenta_id
    )
    SELECT s5.*,
           -- corrida destino del cambio (misma ruta y marca, +/- 1 dia)
           CASE WHEN rol <> 'X' THEN NULL
                WHEN corrida_id <= 1032493 - 13409 THEN corrida_id + 13409
                ELSE corrida_id - 13409 END AS corrida_cambio,
           CASE WHEN rol <> 'X' THEN NULL
                WHEN corrida_id <= 1032493 - 13409 THEN 9 + ronda ELSE 11 + ronda END AS rk_cambio,
           -- momento de cancelacion / cambio: entre pago+1h y el corte-10min
           CASE WHEN rol IN ('C', 'X') THEN
               t_pago + INTERVAL '1 hour'
               + floor(pg_temp.m2_u('Vtc' || r, 1000000) / 1000000.0
                       * extract(epoch FROM (TIMESTAMP '2026-12-13 23:50:00' - (t_pago + INTERVAL '1 hour'))))
                 * INTERVAL '1 second'
           END AS t_evento,
           (rol IN ('S', 'C', 'X') AND saldo_max_id IS NOT NULL AND pg_temp.m2_u('Vsm' || r, 100) < 68) AS usa_sm,
           pg_temp.m2_u('Vsp' || r, 100) < 15 AS split,
           CASE WHEN canal = 'taquilla' THEN
                    CASE WHEN pg_temp.m2_u('Vme' || r, 100) < 55 THEN 'efectivo'
                         WHEN pg_temp.m2_u('Vme' || r, 100) < 80 THEN 'tarjeta_debito'
                         ELSE 'tarjeta_credito' END
                ELSE CASE WHEN pg_temp.m2_u('Vme' || r, 100) < 50 THEN 'tarjeta_credito'
                          WHEN pg_temp.m2_u('Vme' || r, 100) < 90 THEN 'tarjeta_debito'
                          ELSE 'transferencia' END
           END AS metodo
    FROM s5;

    CREATE UNIQUE INDEX ON m2_cr (r);
    ANALYZE m2_cr;

    IF (SELECT count(*) FROM m2_cr) <> 1500000 THEN
        RAISE EXCEPTION 'm2_plan_ventas: % carritos en el plan (se esperaban 1,500,000; falta tarifa?)',
            (SELECT count(*) FROM m2_cr);
    END IF;
    IF (SELECT max(ronda) FROM m2_cr) > 1 THEN
        RAISE EXCEPTION 'm2_plan_ventas: mas de 2 carritos por corrida';
    END IF;

    -- ---------- Detalles ----------
    CREATE TEMP TABLE m2_dc AS
    WITH b AS (
        SELECT c.r, c.rol, p,
               CASE WHEN p = 1 THEN
                        CASE WHEN c.rol = 'X' THEN 1
                             ELSE CASE WHEN pg_temp.m2_u('Vc1' || c.r, 100) < 72 THEN 1
                                       WHEN pg_temp.m2_u('Vc1' || c.r, 100) < 78 THEN 3
                                       WHEN pg_temp.m2_u('Vc1' || c.r, 100) < 82 THEN 4
                                       WHEN pg_temp.m2_u('Vc1' || c.r, 100) < 84 THEN 5
                                       WHEN pg_temp.m2_u('Vc1' || c.r, 100) < 86 THEN 6
                                       WHEN pg_temp.m2_u('Vc1' || c.r, 100) < 88 THEN 7
                                       WHEN pg_temp.m2_u('Vc1' || c.r, 100) < 90 THEN 8
                                       ELSE 1 END END
                    WHEN c.rol IN ('S', 'P') THEN
                        CASE WHEN pg_temp.m2_u('Vcp' || c.r || ':' || p, 100) < 55 THEN 1
                             WHEN pg_temp.m2_u('Vcp' || c.r || ':' || p, 100) < 85 THEN 2 ELSE 9 END
                    ELSE CASE WHEN pg_temp.m2_u('Vcp' || c.r || ':' || p, 100) < 62 THEN 1 ELSE 2 END
               END AS categoria_id,
               pg_temp.m2_u('Vsg' || c.r || ':' || p, 100) < 30 AS seguro
        FROM m2_cr c
        CROSS JOIN LATERAL generate_series(1, c.n) p
    ),
    b2 AS (
        SELECT b.*,
               CASE WHEN b.categoria_id <> 9
                    THEN row_number() OVER (PARTITION BY b.r, (b.categoria_id <> 9) ORDER BY b.p) END AS seat_idx
        FROM b
    )
    SELECT row_number() OVER (ORDER BY b2.r, b2.p)::integer AS detalle_id,
           b2.r, b2.p, b2.rol, FALSE AS es_cambio,
           c.corrida_id, c.tarifa_id, c.tipo_tarifa_id, b2.categoria_id,
           pg_temp.m2_pnom('D', b2.r * 8 + b2.p) AS nombre,
           pg_temp.m2_pap('D', b2.r * 8 + b2.p) || ' ' || pg_temp.m2_pam('D', b2.r * 8 + b2.p) AS apellidos,
           round(c.precio_base * (1 - tt.porcentaje_descuento / 100.0) * (1 - cp.porcentaje_descuento / 100.0), 2)
             + CASE WHEN b2.seguro THEN 45.00 ELSE 0 END AS precio,
           b2.seguro,
           CASE b2.rol WHEN 'S' THEN 'pagado' WHEN 'P' THEN 'pendiente'
                       WHEN 'X' THEN 'cambiado' ELSE 'cancelado' END::varchar(20) AS estado,
           CASE WHEN b2.rol IN ('S', 'P', 'C') AND b2.seat_idx IS NOT NULL
                THEN c.ronda * 4 + b2.seat_idx::integer END AS plaza_rk,
           c.sec_ini, c.sec_fin, c.ruta_id
    FROM b2
    JOIN m2_cr c ON c.r = b2.r
    JOIN tipo_tarifa tt ON tt.tipo_tarifa_id = c.tipo_tarifa_id
    JOIN categoria_pasajero cp ON cp.categoria_id = b2.categoria_id;

    -- Detalles nuevos de los cambios (ids al final, en orden del cambio)
    INSERT INTO m2_dc
    SELECT (SELECT count(*) FROM m2_dc) + row_number() OVER (ORDER BY c.t_evento, c.r)::integer,
           d.r, 2, 'X', TRUE,
           c.corrida_cambio, d.tarifa_id, d.tipo_tarifa_id, d.categoria_id,
           d.nombre, d.apellidos, d.precio, d.seguro, 'pagado', c.rk_cambio,
           d.sec_ini, d.sec_fin, d.ruta_id
    FROM m2_dc d JOIN m2_cr c ON c.r = d.r
    WHERE d.rol = 'X';

    CREATE UNIQUE INDEX ON m2_dc (detalle_id);
    CREATE INDEX ON m2_dc (r);
    ANALYZE m2_dc;

    IF (SELECT count(*) FROM m2_dc) <> 2000000 THEN
        RAISE EXCEPTION 'm2_plan_ventas: % detalles (se esperaban 2,000,000)', (SELECT count(*) FROM m2_dc);
    END IF;

    -- Cupo por categoria (pendiente + pagado) por corrida
    SELECT count(*) INTO v_bad FROM (
        SELECT d.corrida_id, d.categoria_id, count(*) AS n
        FROM m2_dc d
        WHERE d.estado IN ('pendiente', 'pagado')
        GROUP BY 1, 2
    ) q JOIN categoria_pasajero cp USING (categoria_id)
    WHERE cp.cupo_por_corrida IS NOT NULL AND q.n > cp.cupo_por_corrida;
    IF v_bad > 0 THEN
        RAISE EXCEPTION 'm2_plan_ventas: % pares corrida/categoria exceden cupo', v_bad;
    END IF;

    -- ---------- Plazas del pool 'bloqueado' por corrida (k-esima) ----------
    CREATE TEMP TABLE m2_plaza AS
    WITH need AS (
        SELECT d.corrida_id, max(d.plaza_rk) AS max_rk
        FROM m2_dc d WHERE d.plaza_rk IS NOT NULL GROUP BY d.corrida_id
    )
    SELECT n.corrida_id, x.rk::integer AS rk, x.numero::text AS numero_asiento
    FROM need n
    JOIN corrida co ON co.corrida_id = n.corrida_id
    JOIN autobus ab ON ab.autobus_id = co.autobus_id
    CROSS JOIN LATERAL (
        SELECT row_number() OVER (ORDER BY g) AS rk, g AS numero
        FROM generate_series(1, ab.numero_asientos) g
        WHERE mod(hashtextextended(n.corrida_id::text || ':' || g, 0), 5) <> 0
        ORDER BY g
        LIMIT n.max_rk
    ) x;
    CREATE UNIQUE INDEX ON m2_plaza (corrida_id, rk);
    ANALYZE m2_plaza;

    SELECT count(*) INTO v_bad
    FROM m2_dc d LEFT JOIN m2_plaza p ON p.corrida_id = d.corrida_id AND p.rk = d.plaza_rk
    WHERE d.plaza_rk IS NOT NULL AND p.rk IS NULL;
    IF v_bad > 0 THEN
        RAISE EXCEPTION 'm2_plan_ventas: % detalles sin plaza bloqueada disponible', v_bad;
    END IF;

    -- ---------- Totales y cancelaciones por carrito ----------
    CREATE TEMP TABLE m2_tot AS
    SELECT r, sum(precio) FILTER (WHERE estado <> 'cambiado') AS total
    FROM m2_dc GROUP BY r;
    CREATE UNIQUE INDEX ON m2_tot (r);

    -- ---------- Pagos ----------
    CREATE TEMP TABLE m2_pg0 AS
    SELECT c.r, 0 AS seq, c.t_rech AS fecha_hora,
           CASE WHEN pg_temp.m2_u('Vrm' || c.r, 2) = 0 THEN 'tarjeta_credito' ELSE 'tarjeta_debito' END AS metodo_pago,
           t.total AS monto, 'rechazado' AS estado
    FROM m2_cr c JOIN m2_tot t USING (r)
    WHERE c.con_rechazo
    UNION ALL
    SELECT c.r, 1, c.t_pago,
           CASE WHEN c.usa_sm THEN 'saldo_max' ELSE c.metodo END,
           CASE WHEN c.usa_sm AND c.split
                THEN round(t.total * (30 + pg_temp.m2_u('Vsx' || c.r, 41)) / 100.0, 2)
                ELSE t.total END,
           'aprobado'
    FROM m2_cr c JOIN m2_tot t USING (r)
    WHERE c.rol IN ('S', 'C', 'X')
    UNION ALL
    SELECT c.r, 2, c.t_pago, c.metodo,
           t.total - round(t.total * (30 + pg_temp.m2_u('Vsx' || c.r, 41)) / 100.0, 2),
           'aprobado'
    FROM m2_cr c JOIN m2_tot t USING (r)
    WHERE c.rol IN ('S', 'C', 'X') AND c.usa_sm AND c.split;

    -- ---------- Cancelaciones (carritos C, todo el carrito) ----------
    CREATE TEMP TABLE m2_can0 AS
    SELECT c.r, c.t_evento AS fecha_cancelacion, c.salida,
           CASE WHEN c.usa_sm THEN 'abonado'
                WHEN c.saldo_max_id IS NOT NULL THEN
                    CASE WHEN pg_temp.m2_u('Vre' || c.r, 100) < 45 THEN 'abonado'
                         WHEN pg_temp.m2_u('Vre' || c.r, 100) < 85 THEN 'reembolsado'
                         ELSE 'pendiente' END
                ELSE CASE WHEN pg_temp.m2_u('Vre' || c.r, 100) < 80 THEN 'reembolsado' ELSE 'pendiente' END
           END AS estado_reembolso,
           CASE WHEN c.salida - c.t_evento >= INTERVAL '24 hours' THEN 1.00
                WHEN c.salida - c.t_evento >= INTERVAL '6 hours' THEN 0.80
                ELSE 0.50 END AS factor
    FROM m2_cr c WHERE c.rol = 'C';
    CREATE UNIQUE INDEX ON m2_can0 (r);

    -- Pagos con id, estado final y referencia
    CREATE TEMP TABLE m2_pg AS
    SELECT row_number() OVER (ORDER BY p.fecha_hora, p.r, p.seq)::integer AS pago_id,
           p.r, p.seq, p.fecha_hora, p.metodo_pago, p.monto,
           CASE WHEN p.estado = 'aprobado' AND k.estado_reembolso = 'reembolsado' AND p.metodo_pago <> 'saldo_max'
                THEN 'reembolsado' ELSE p.estado END AS estado
    FROM m2_pg0 p LEFT JOIN m2_can0 k USING (r);
    CREATE UNIQUE INDEX ON m2_pg (pago_id);
    CREATE INDEX ON m2_pg (r);

    -- ---------- Boletos ----------
    CREATE TEMP TABLE m2_bol AS
    WITH b AS (
        SELECT d.detalle_id, d.r, d.es_cambio,
               CASE WHEN d.es_cambio THEN c.t_evento ELSE c.t_pago END AS fecha_emision,
               CASE WHEN d.rol = 'S' THEN 'vigente' WHEN d.rol = 'C' THEN 'cancelado'
                    WHEN d.es_cambio THEN 'vigente' ELSE 'cambiado' END AS estado
        FROM m2_dc d JOIN m2_cr c ON c.r = d.r
        WHERE d.rol IN ('S', 'C', 'X')
    )
    SELECT 'BOL-2026' || lpad(row_number() OVER (ORDER BY fecha_emision, detalle_id)::text, 7, '0') AS boleto_id,
           b.*
    FROM b;
    CREATE UNIQUE INDEX ON m2_bol (detalle_id);
    CREATE INDEX ON m2_bol (r);

    -- ---------- Facturas: 1,000,000 carritos pagados de clientes con RFC ----------
    CREATE TEMP TABLE m2_fac AS
    WITH el AS (
        SELECT c.r, c.rol, c.contrib_pf, c.contrib_pm,
               CASE WHEN c.rol = 'X'
                    THEN c.t_evento + (60 + pg_temp.m2_u('Vff' || c.r, 480)) * INTERVAL '1 second'
                    ELSE c.t_pago + (300 + pg_temp.m2_u('Vff' || c.r, 3000)) * INTERVAL '1 second' END AS fecha
        FROM m2_cr c
        WHERE c.rol IN ('S', 'X') AND c.contrib_pf IS NOT NULL
        ORDER BY pg_temp.m2_h('Vfac' || c.r), c.r
        LIMIT 1000000
    )
    SELECT 'FAC-' || lpad(row_number() OVER (ORDER BY el.fecha, el.r)::text, 7, '0') AS folio_factura,
           el.r, el.fecha,
           CASE WHEN el.contrib_pm IS NOT NULL AND pg_temp.m2_u('Vpm' || el.r, 2) = 0
                THEN el.contrib_pm ELSE el.contrib_pf END AS contribuyente_id
    FROM el;
    CREATE UNIQUE INDEX ON m2_fac (r);

    IF (SELECT count(*) FROM m2_fac) <> 1000000 THEN
        RAISE EXCEPTION 'm2_plan_ventas: solo % carritos elegibles para factura', (SELECT count(*) FROM m2_fac);
    END IF;

    ANALYZE m2_pg; ANALYZE m2_bol; ANALYZE m2_fac; ANALYZE m2_can0; ANALYZE m2_tot;
END
$plan$;
