-- #####################################################################
-- 99_verificacion.sql - Verificacion integral entre tablas (ADO_FINAL_AHORASI)
-- Comprueba las 75 reglas de negocio e integridad que cruzan varias tablas,
-- incluyendo detalle_carrito.corrida_id, infantes (ocupa_asiento = FALSE),
-- continuidad de ciudad (+1h limpieza / >=24h en vacio), traslapes de anden,
-- NOM-087 (relevo > 300 min y descanso 8h), tarifas saneadas, proporcion 80/20
-- en disponibilidad, FAC-0000001..FAC-1000000 y los 4 triggers activos.
-- Cada regla debe reportar 0 violaciones; si alguna falla, el script
-- termina con ERROR (con psql -v ON_ERROR_STOP=1 la carga se detiene).
-- Corte de preventa: < 2026-12-14 00:00:00 (corridas 2026-12-14..2027-02-28)
-- Uso: psql -X -v ON_ERROR_STOP=1 -U postgres -d ado_terminada -f 99_verificacion.sql
-- Solo lectura: unicamente crea objetos temporales en pg_temp y los elimina al terminar.
-- #####################################################################

\set ON_ERROR_STOP on
SET client_encoding = 'UTF8';

DROP TABLE IF EXISTS pg_temp.verificacion_resultado;
CREATE TEMP TABLE verificacion_resultado (
    n            INTEGER PRIMARY KEY,
    regla        TEXT    NOT NULL,
    violaciones  BIGINT  NOT NULL
);

DROP VIEW  IF EXISTS pg_temp.v_boleto_corrida;
DROP VIEW  IF EXISTS pg_temp.v_corrida_ventana;
DROP TABLE IF EXISTS pg_temp.tmp_dd_det;
DROP TABLE IF EXISTS pg_temp.tmp_disp_stats;
DROP TABLE IF EXISTS pg_temp.tmp_disp_canceladas;
DROP TABLE IF EXISTS pg_temp.tmp_corrida_info;
DROP TABLE IF EXISTS pg_temp.tmp_ruta_meta;

-- Metadatos de ruta (origen, destino y duracion total por tramo)
CREATE TEMP TABLE tmp_ruta_meta AS
SELECT t.ruta_id,
       count(*)::INTEGER AS n_tramos,
       min(t.min_salida) AS min_salida,
       max(t.min_llegada) AS dur_llegada,
       (max(t.min_llegada) - min(t.min_salida)) AS dur_viaje,
       (ARRAY_AGG(t.terminal_origen_id  ORDER BY t.secuencia ASC))[1]  AS terminal_origen_id,
       (ARRAY_AGG(t.terminal_destino_id ORDER BY t.secuencia DESC))[1] AS terminal_destino_id
FROM tramo t
GROUP BY t.ruta_id;

-- Materializacion unica de corridas con autobus, terminales, ciudades y ventanas de limpieza
CREATE TEMP TABLE tmp_corrida_info AS
SELECT co.corrida_id,
       co.autobus_id,
       ab.marca_id,
       ab.estado_autobus,
       ab.numero_asientos,
       co.ruta_id,
       co.tipo_corrida,
       co.estado,
       co.anden,
       co.puerta,
       co.fecha_hora_salida,
       rm.n_tramos,
       rm.dur_llegada,
       rm.dur_viaje,
       rm.terminal_origen_id,
       rm.terminal_destino_id,
       t_orig.ciudad_id AS ciudad_origen_id,
       t_dest.ciudad_id AS ciudad_destino_id,
       co.fecha_hora_salida + rm.dur_llegada * INTERVAL '1 minute' AS llegada,
       co.fecha_hora_salida + rm.dur_llegada * INTERVAL '1 minute' + INTERVAL '1 hour' AS fin_limpieza
FROM corrida co
JOIN autobus ab ON ab.autobus_id = co.autobus_id
JOIN tmp_ruta_meta rm ON rm.ruta_id = co.ruta_id
JOIN terminal t_orig ON t_orig.terminal_id = rm.terminal_origen_id
JOIN terminal t_dest ON t_dest.terminal_id = rm.terminal_destino_id;

-- Vista de ventana operativa (incluye +1 hora de limpieza)
CREATE TEMP VIEW v_corrida_ventana AS
SELECT corrida_id,
       autobus_id,
       marca_id,
       ruta_id,
       tipo_corrida,
       estado,
       anden,
       puerta,
       fecha_hora_salida,
       dur_llegada AS dur,
       dur_viaje,
       llegada,
       fin_limpieza,
       tsrange(fecha_hora_salida, fin_limpieza) AS ventana,
       terminal_origen_id,
       terminal_destino_id,
       ciudad_origen_id,
       ciudad_destino_id
FROM tmp_corrida_info;

-- Corrida a la que pertenece cada boleto (usando dc.corrida_id para incluir infantes)
CREATE TEMP VIEW v_boleto_corrida AS
SELECT b.boleto_id,
       b.estado AS estado_boleto,
       co.corrida_id,
       co.estado AS estado_corrida
FROM boleto b
JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
JOIN corrida co ON co.corrida_id = dc.corrida_id;

-- Escaneo unico de disponibilidad (~55.5M filas)
DROP TABLE IF EXISTS pg_temp.tmp_disp_canceladas;
CREATE TEMP TABLE tmp_disp_canceladas AS
SELECT DISTINCT dd.disponibilidad_id
FROM detalle_disponibilidad dd
JOIN detalle_carrito dc ON dc.detalle_id = dd.detalle_id
JOIN boleto b ON b.detalle_id = dc.detalle_id
JOIN cancelacion c ON c.boleto_id = b.boleto_id
WHERE b.estado = 'cancelado';
CREATE UNIQUE INDEX ON tmp_disp_canceladas (disponibilidad_id);

CREATE TEMP TABLE tmp_disp_stats AS
SELECT count(*) AS total,
       count(*) FILTER (WHERE NOT (d.estado = 'libre' AND c.disponibilidad_id IS NOT NULL)) AS total_80_20,
       count(*) FILTER (WHERE d.estado = 'libre'
                          AND c.disponibilidad_id IS NULL) AS libre,
       count(*) FILTER (WHERE d.estado = 'bloqueado') AS bloqueado,
       count(*) FILTER (WHERE d.estado = 'vendido') AS vendido,
       count(*) FILTER (WHERE (d.estado = 'bloqueado' AND d.bloqueo_expira IS NULL)
                           OR (d.estado <> 'bloqueado' AND d.bloqueo_expira IS NOT NULL)) AS bad_bloqueo
FROM disponibilidad d
LEFT JOIN tmp_disp_canceladas c USING (disponibilidad_id);

-- Agregacion unica de detalle_disponibilidad (~2.2M filas)
CREATE TEMP TABLE tmp_dd_det AS
SELECT dd.detalle_id,
       count(*) AS n_dd,
       count(DISTINCT a.asiento_id) AS n_asientos,
       count(DISTINCT a.corrida_id) AS n_corridas,
       bool_or(a.corrida_id <> dc.corrida_id) AS has_corrida_mismatch,
       count(*) FILTER (WHERE tr.ruta_id <> co.ruta_id) AS n_bad_ruta,
       min(tr.secuencia) AS min_sec,
       max(tr.secuencia) AS max_sec,
       count(DISTINCT tr.secuencia) AS n_dist_sec,
       (ARRAY_AGG(tr.terminal_origen_id  ORDER BY tr.secuencia ASC))[1]  AS orig_term,
       (ARRAY_AGG(tr.terminal_destino_id ORDER BY tr.secuencia DESC))[1] AS dest_term,
       bool_and(d.estado = 'vendido') AS all_vendido
FROM detalle_disponibilidad dd
JOIN detalle_carrito dc ON dc.detalle_id = dd.detalle_id
JOIN corrida co ON co.corrida_id = dc.corrida_id
JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
JOIN asiento a ON a.asiento_id = d.asiento_id
JOIN tramo tr ON tr.tramo_id = d.tramo_id
GROUP BY dd.detalle_id;

-- Regla 2 requiere verificacion segura de existencia de public.v_boleto_corrida
DO $$
DECLARE
    v_reg2 BIGINT := 0;
BEGIN
    IF to_regclass('public.v_boleto_corrida') IS NULL THEN
        v_reg2 := 1;
    ELSE
        EXECUTE $q$
            SELECT abs((SELECT count(*) FROM boleto) - (SELECT count(*) FROM public.v_boleto_corrida))
                 + (SELECT count(*)
                    FROM boleto b
                    JOIN detalle_carrito dc USING (detalle_id)
                    WHERE NOT EXISTS (
                        SELECT 1
                        FROM public.v_boleto_corrida v
                        WHERE v.boleto_id = b.boleto_id
                          AND v.corrida_id = dc.corrida_id
                    ))
        $q$ INTO v_reg2;
    END IF;

    INSERT INTO pg_temp.verificacion_resultado (n, regla, violaciones)
    VALUES (2, 'vista public.v_boleto_corrida: existe y cubre 100% de boletos (incluyendo infantes)', v_reg2);
END
$$;

INSERT INTO verificacion_resultado (n, regla, violaciones) VALUES
-- ===================== Group 1: Triggers (Regla 1) =====================
( 1, 'triggers: 4 requeridos activos (tgenabled = O) y 0 inesperados/deshabilitados',
   (WITH req(tgname) AS (
        VALUES ('trg_bloquear_asiento'),
               ('trg_validar_tramos_tarifa'),
               ('trg_validar_cupo_categoria'),
               ('trg_recalcular_total_carrito')
    ),
    actual AS (
        SELECT t.tgname, t.tgenabled
        FROM pg_trigger t
        JOIN pg_class c ON c.oid = t.tgrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND NOT t.tgisinternal
    )
    SELECT (SELECT count(*) FROM req r
             WHERE NOT EXISTS (SELECT 1 FROM actual a WHERE a.tgname = r.tgname AND a.tgenabled = 'O'))
         + (SELECT count(*) FROM actual a
             WHERE a.tgname NOT IN (SELECT tgname FROM req) OR a.tgenabled <> 'O'))),

-- ===================== Group 2: Catalogos, Rutas, Tramos, Flota y Asientos =====================
( 3, 'catalogos base: conteos exactos (16/310/394/4/18/33/6/9)',
   (SELECT abs(16  - (SELECT count(*) FROM estado))
         + abs(310 - (SELECT count(*) FROM ciudad))
         + abs(394 - (SELECT count(*) FROM terminal))
         + abs(4   - (SELECT count(*) FROM marca))
         + abs(18  - (SELECT count(*) FROM amenidad))
         + abs(33  - (SELECT count(*) FROM marca_amenidad))
         + abs(6   - (SELECT count(*) FROM tipo_tarifa))
         + abs(9   - (SELECT count(*) FROM categoria_pasajero)))),
( 4, 'ruta: exactamente 2,008 rutas y 0 huerfanas sin tramos o sin corridas',
   (SELECT abs(2008 - (SELECT count(*) FROM ruta))
         + (SELECT count(*) FROM ruta r WHERE NOT EXISTS (SELECT 1 FROM tramo t WHERE t.ruta_id = r.ruta_id))
         + (SELECT count(*) FROM ruta r WHERE NOT EXISTS (SELECT 1 FROM corrida co WHERE co.ruta_id = r.ruta_id)))),
( 5, 'tramo: exactamente 2,245 tramos con secuencia contigua 1..N y conectividad',
   (SELECT abs(2245 - (SELECT count(*) FROM tramo))
         + (SELECT count(*) FROM (
                SELECT ruta_id
                FROM tramo
                GROUP BY ruta_id
                HAVING min(secuencia) <> 1 OR max(secuencia) <> count(*) OR min(min_salida) <> 0
            ) q)
         + (SELECT count(*) FROM tramo a
            JOIN tramo b ON b.ruta_id = a.ruta_id AND b.secuencia = a.secuencia + 1
            WHERE a.terminal_destino_id <> b.terminal_origen_id OR b.min_salida < a.min_llegada))),
( 6, 'autobus: flota >= 11,500 unidades con ids 1..8500 preservados',
   (SELECT (CASE WHEN (SELECT count(*) FROM autobus) < 11500 THEN 1 ELSE 0 END)
         + (8500 - (SELECT count(*) FROM autobus WHERE autobus_id BETWEEN 1 AND 8500)))),
( 7, 'corrida: asignada a autobus con estado_autobus <> activo',
   (SELECT count(*) FROM tmp_corrida_info WHERE estado_autobus <> 'activo')),
( 8, 'asiento: conteo por corrida distinto de autobus.numero_asientos',
   (WITH ac AS (SELECT corrida_id, count(*) AS cnt FROM asiento GROUP BY corrida_id)
    SELECT count(*)
    FROM tmp_corrida_info ci
    LEFT JOIN ac ON ac.corrida_id = ci.corrida_id
    WHERE coalesce(ac.cnt, 0) <> ci.numero_asientos)),

-- ===================== Group 3: Operacion de Corridas, Andenes, Flota y Cupos =====================
( 9, 'corrida: salida fuera de 2026-12-14..2027-02-28',
   (SELECT count(*) FROM tmp_corrida_info
     WHERE fecha_hora_salida < TIMESTAMP '2026-12-14 00:00:00'
        OR fecha_hora_salida >= TIMESTAMP '2027-03-01 00:00:00')),
(10, 'corrida: total <> 1,032,493 o estado <> programada',
   (SELECT abs(1032493 - (SELECT count(*) FROM tmp_corrida_info))
         + (SELECT count(*) FROM tmp_corrida_info WHERE estado <> 'programada'))),
(11, 'corrida: conteo por marca distinto al real (ADO=705936, AU=170016, GL=135366, Platino=21175)',
   (SELECT abs(21175  - count(*) FILTER (WHERE marca_id = 1))
         + abs(170016 - count(*) FILTER (WHERE marca_id = 2))
         + abs(135366 - count(*) FILTER (WHERE marca_id = 3))
         + abs(705936 - count(*) FILTER (WHERE marca_id = 4))
    FROM tmp_corrida_info)),
(12, 'corrida: tipo_corrida inconsistente con tramos o total de_paso <> 80,234',
   (SELECT count(*) FILTER (WHERE (n_tramos = 1 AND tipo_corrida <> 'directo')
                               OR (n_tramos > 1 AND tipo_corrida <> 'de_paso'))
         + abs(80234 - count(*) FILTER (WHERE tipo_corrida = 'de_paso'))
    FROM tmp_corrida_info)),
(13, 'corrida: puerta <> (anden + 3) / 4',
   (SELECT count(*) FROM tmp_corrida_info WHERE puerta <> (anden + 3) / 4)),
(14, 'corrida: traslape de anden en terminal de origen (ventana 30 min)',
   (SELECT count(*) FROM (
        SELECT fecha_hora_salida,
               LAG(fecha_hora_salida) OVER (
                   PARTITION BY terminal_origen_id, anden
                   ORDER BY fecha_hora_salida, corrida_id
               ) AS prev_salida
        FROM tmp_corrida_info
        WHERE estado <> 'cancelada'
    ) q
    WHERE prev_salida IS NOT NULL
      AND fecha_hora_salida < prev_salida + INTERVAL '30 minutes')),
(15, 'autobus: corridas activas traslapadas o limpieza < 1 hora',
   (SELECT count(*) FROM (
        SELECT fecha_hora_salida,
               LAG(fin_limpieza) OVER (
                   PARTITION BY autobus_id
                   ORDER BY fecha_hora_salida, corrida_id
               ) AS prev_fin_limp
        FROM tmp_corrida_info
        WHERE estado <> 'cancelada'
    ) q
    WHERE prev_fin_limp > fecha_hora_salida)),
(16, 'autobus: ruptura de continuidad de ciudad (sin salto >= 24h en vacio)',
   (SELECT count(*) FROM (
        SELECT ciudad_origen_id, fecha_hora_salida,
               LAG(ciudad_destino_id) OVER (
                   PARTITION BY autobus_id
                   ORDER BY fecha_hora_salida, corrida_id
               ) AS prev_dest_ciudad,
               LAG(llegada) OVER (
                   PARTITION BY autobus_id
                   ORDER BY fecha_hora_salida, corrida_id
               ) AS prev_llegada
        FROM tmp_corrida_info
        WHERE estado <> 'cancelada'
    ) q
    WHERE prev_dest_ciudad IS NOT NULL
      AND prev_dest_ciudad <> ciudad_origen_id
      AND fecha_hora_salida < prev_llegada + INTERVAL '24 hours')),
(17, 'categoria_pasajero: cupo_por_corrida excedido (usando detalle_carrito.corrida_id, incl. infantes)',
   (SELECT count(*) FROM (
        SELECT dc.corrida_id, dc.categoria_id, count(*) AS n
        FROM detalle_carrito dc
        WHERE dc.estado IN ('pagado', 'pendiente')
        GROUP BY 1, 2
    ) q
    JOIN categoria_pasajero cp USING (categoria_id)
    WHERE cp.cupo_por_corrida IS NOT NULL
      AND q.n > cp.cupo_por_corrida)),

-- ===================== Group 4: Conductores y NOM-087 =====================
(18, 'conductor: estado_actual en en_ruta (debe ser 0)',
   (SELECT count(*) FROM conductor WHERE estado_actual = 'en_ruta')),
(19, 'corrida activa: sin conductor titular',
   (SELECT count(*)
    FROM tmp_corrida_info ci
    WHERE ci.estado <> 'cancelada'
      AND NOT EXISTS (
          SELECT 1 FROM corrida_conductor cc
          WHERE cc.corrida_id = ci.corrida_id AND cc.rol = 'titular'
      ))),
(20, 'corrida NOM-087 (> 300 min): relevo faltante/sobrante, conteo <> 463,078 o corrida_conductor <> 1,495,571',
   (WITH rel AS (
        SELECT corrida_id, count(*) AS n_rel
        FROM corrida_conductor
        WHERE rol = 'relevo'
        GROUP BY corrida_id
    )
    SELECT count(*) FILTER (WHERE ci.estado <> 'cancelada' AND ci.dur_viaje > 300 AND coalesce(r.n_rel, 0) <> 1)
         + count(*) FILTER (WHERE ci.estado <> 'cancelada' AND ci.dur_viaje <= 300 AND coalesce(r.n_rel, 0) <> 0)
         + abs(463078 - count(*) FILTER (WHERE ci.estado <> 'cancelada' AND ci.dur_viaje > 300))
         + abs(1495571 - (SELECT count(*) FROM corrida_conductor))
    FROM tmp_corrida_info ci
    LEFT JOIN rel r ON r.corrida_id = ci.corrida_id)),
(21, 'conductor: licencia vencida en la fecha de la corrida',
   (SELECT count(*)
    FROM corrida_conductor cc
    JOIN tmp_corrida_info ci ON ci.corrida_id = cc.corrida_id
    JOIN conductor d ON d.empleado_id = cc.empleado_id
    WHERE d.vencimiento_licencia < ci.fecha_hora_salida::date)),
(22, 'conductor: asignado a corridas traslapadas o descanso < 8 horas',
   (SELECT count(*) FROM (
        SELECT ci.fecha_hora_salida,
               LAG(ci.llegada + INTERVAL '8 hours') OVER (
                   PARTITION BY cc.empleado_id
                   ORDER BY ci.fecha_hora_salida, ci.corrida_id
               ) AS prev_libre
        FROM corrida_conductor cc
        JOIN tmp_corrida_info ci ON ci.corrida_id = cc.corrida_id
        WHERE ci.estado <> 'cancelada'
    ) q
    WHERE prev_libre > fecha_hora_salida)),

-- ===================== Group 5: Tarifas =====================
(23, 'tarifa: exactamente 10,396 filas (2,599 pares OD x 4 marcas) y 4 marcas por OD',
   (SELECT abs(10396 - (SELECT count(*) FROM tarifa))
         + (SELECT count(*) FROM (
                SELECT terminal_origen_id, terminal_destino_id
                FROM tarifa
                GROUP BY terminal_origen_id, terminal_destino_id
                HAVING count(DISTINCT marca_id) <> 4
            ) q))),
(24, 'tarifa: inversion de jerarquia (ADO Platino >= ADO GL >= ADO >= AU)',
   (SELECT count(*)
    FROM tarifa a
    JOIN tarifa b
      ON a.terminal_origen_id = b.terminal_origen_id
     AND a.terminal_destino_id = b.terminal_destino_id
     AND daterange(a.vigencia_inicio, a.vigencia_fin, '[]')
         && daterange(b.vigencia_inicio, b.vigencia_fin, '[]')
    WHERE (a.marca_id = 1 AND b.marca_id IN (3, 4, 2) AND a.precio_base < b.precio_base)
       OR (a.marca_id = 3 AND b.marca_id IN (4, 2)    AND a.precio_base < b.precio_base)
       OR (a.marca_id = 4 AND b.marca_id = 2          AND a.precio_base < b.precio_base))),
(25, 'tarifa: sub-tramo mas caro que la ruta completa',
   (SELECT count(DISTINCT t.tarifa_id)
    FROM (SELECT ruta_id, min(secuencia) AS mn, max(secuencia) AS mx FROM tramo GROUP BY ruta_id) rr
    JOIN tramo f0 ON f0.ruta_id = rr.ruta_id AND f0.secuencia = rr.mn
    JOIN tramo f1 ON f1.ruta_id = rr.ruta_id AND f1.secuencia = rr.mx
    JOIN tramo s  ON s.ruta_id = rr.ruta_id
    JOIN tramo e  ON e.ruta_id = rr.ruta_id AND e.secuencia >= s.secuencia
    JOIN tarifa t  ON t.terminal_origen_id = s.terminal_origen_id AND t.terminal_destino_id = e.terminal_destino_id
    JOIN tarifa tf ON tf.terminal_origen_id = f0.terminal_origen_id AND tf.terminal_destino_id = f1.terminal_destino_id
                  AND tf.marca_id = t.marca_id
                  AND daterange(t.vigencia_inicio, t.vigencia_fin, '[]')
                      && daterange(tf.vigencia_inicio, tf.vigencia_fin, '[]')
    WHERE NOT (s.secuencia = rr.mn AND e.secuencia = rr.mx)
      AND t.precio_base > tf.precio_base)),
(26, 'tarifa: asimetria ida/vuelta mayor a 1.5x',
   (SELECT count(*)
    FROM tarifa a
    JOIN tarifa b
      ON a.terminal_origen_id = b.terminal_destino_id
     AND a.terminal_destino_id = b.terminal_origen_id
     AND a.marca_id = b.marca_id
     AND daterange(a.vigencia_inicio, a.vigencia_fin, '[]')
         && daterange(b.vigencia_inicio, b.vigencia_fin, '[]')
    WHERE a.precio_base > 1.5 * b.precio_base)),

-- ===================== Group 6: Disponibilidad 80/20 e Integridad detalle_carrito / detalle_disponibilidad =====================
(27, 'disponibilidad: proporcion fuera de 80/20 (+-0.5 pp), excluye libres por cancelacion',
   (SELECT CASE WHEN total_80_20 = 0
                  OR abs(((vendido + bloqueado)::numeric * 100.0 / total_80_20) - 80.0) > 0.5
                  OR abs((libre::numeric * 100.0 / total_80_20) - 20.0) > 0.5
                THEN 1 ELSE 0 END
    FROM tmp_disp_stats)),
(28, 'disponibilidad: ck_disponibilidad_bloqueo o total <> SUM(asientos * tramos)',
   (SELECT (SELECT bad_bloqueo FROM tmp_disp_stats)
         + abs((SELECT total FROM tmp_disp_stats)
               - (SELECT coalesce(sum(numero_asientos::bigint * n_tramos::bigint), 0) FROM tmp_corrida_info)))),
(29, 'detalle_carrito: doble asignacion de disponibilidad_id en pendiente/pagado',
   (SELECT count(*) FROM (
        SELECT dd.disponibilidad_id
        FROM detalle_disponibilidad dd
        JOIN detalle_carrito dc ON dc.detalle_id = dd.detalle_id
        WHERE dc.estado IN ('pendiente', 'pagado')
        GROUP BY dd.disponibilidad_id
        HAVING count(*) > 1
    ) q)),
(30, 'detalle_disponibilidad: >1 asiento, >1 corrida o asiento.corrida_id <> dc.corrida_id',
   (SELECT count(*) FROM tmp_dd_det
    WHERE n_asientos <> 1 OR n_corridas <> 1 OR has_corrida_mismatch)),
(31, 'detalle_carrito: infante con disponibilidad o activo ocupa_asiento=TRUE sin disponibilidad',
   (SELECT count(*)
    FROM detalle_carrito dc
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    LEFT JOIN tmp_dd_det t ON t.detalle_id = dc.detalle_id
    WHERE (cp.ocupa_asiento = FALSE AND coalesce(t.n_dd, 0) > 0)
       OR (cp.ocupa_asiento = TRUE AND dc.estado IN ('pendiente', 'pagado') AND coalesce(t.n_dd, 0) = 0))),
(32, 'detalle_disponibilidad: tramos no contiguos en secuencia',
   (SELECT count(*) FROM tmp_dd_det
    WHERE n_dd <> (max_sec - min_sec + 1) OR n_dd <> n_dist_sec)),
(33, 'detalle_disponibilidad: tramo no pertenece a corrida.ruta_id',
   (SELECT count(*) FROM tmp_dd_det WHERE n_bad_ruta > 0)),
(34, 'detalle_carrito: terminales origen/destino <> tarifa (e infantes en ruta valida)',
   (SELECT (
        SELECT count(*)
        FROM tmp_dd_det t
        JOIN detalle_carrito dc ON dc.detalle_id = t.detalle_id
        JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
        WHERE t.orig_term <> tf.terminal_origen_id
           OR t.dest_term <> tf.terminal_destino_id
    ) + (
        SELECT count(*)
        FROM detalle_carrito dc
        JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
        JOIN tmp_corrida_info ci ON ci.corrida_id = dc.corrida_id
        JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
        WHERE cp.ocupa_asiento = FALSE
          AND NOT EXISTS (
              SELECT 1
              FROM tramo t1
              JOIN tramo t2 ON t2.ruta_id = t1.ruta_id AND t2.secuencia >= t1.secuencia
              WHERE t1.ruta_id = ci.ruta_id
                AND t1.terminal_origen_id = tf.terminal_origen_id
                AND t2.terminal_destino_id = tf.terminal_destino_id
          )
    ))),
(35, 'detalle_carrito: tarifa.marca_id <> autobus.marca_id',
   (SELECT count(*)
    FROM detalle_carrito dc
    JOIN tmp_corrida_info ci ON ci.corrida_id = dc.corrida_id
    JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
    WHERE tf.marca_id <> ci.marca_id)),
(36, 'detalle_carrito: fecha_hora_salida de la corrida fuera de vigencia de tarifa',
   (SELECT count(*)
    FROM detalle_carrito dc
    JOIN tmp_corrida_info ci ON ci.corrida_id = dc.corrida_id
    JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
    WHERE ci.fecha_hora_salida::date < tf.vigencia_inicio
       OR ci.fecha_hora_salida::date > tf.vigencia_fin)),
(37, 'disponibilidad bloqueada en detalle_disponibilidad: sin pendiente o bloqueo_expira <> cr.expira_en',
   (WITH dd_pend AS (
        SELECT DISTINCT dd.disponibilidad_id
        FROM detalle_disponibilidad dd
        JOIN detalle_carrito dc ON dc.detalle_id = dd.detalle_id
        WHERE dc.estado = 'pendiente'
    )
    SELECT (
        SELECT count(*)
        FROM detalle_disponibilidad dd
        JOIN detalle_carrito dc ON dc.detalle_id = dd.detalle_id
        JOIN carrito_reservacion cr ON cr.reservacion_id = dc.reservacion_id
        JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
        WHERE dc.estado = 'pendiente'
          AND (d.estado <> 'bloqueado' OR d.bloqueo_expira IS DISTINCT FROM cr.expira_en)
    ) + (
        SELECT count(*)
        FROM (
            SELECT DISTINCT dd.disponibilidad_id
            FROM detalle_disponibilidad dd
            JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
            WHERE d.estado = 'bloqueado'
        ) blk
        LEFT JOIN dd_pend p ON p.disponibilidad_id = blk.disponibilidad_id
        WHERE p.disponibilidad_id IS NULL
    ))),
(38, 'disponibilidad vendida sin boleto vigente/usado',
   (WITH vendido_ok AS MATERIALIZED (
        SELECT DISTINCT dd.disponibilidad_id
        FROM detalle_disponibilidad dd
        JOIN boleto b ON b.detalle_id = dd.detalle_id
        WHERE b.estado IN ('vigente', 'usado')
    )
    SELECT count(*)
    FROM disponibilidad d
    LEFT JOIN vendido_ok v ON v.disponibilidad_id = d.disponibilidad_id
    WHERE d.estado = 'vendido'
      AND v.disponibilidad_id IS NULL)),

-- ===================== Group 7: Carritos, Pagos y Boletos =====================
(39, 'carrito: fecha_creacion fuera de ventana de 90 dias previa a 2026-12-14 00:00:00',
   (SELECT count(*) FROM carrito_reservacion
    WHERE fecha_creacion < TIMESTAMP '2026-09-15 00:00:00'
       OR fecha_creacion >= TIMESTAMP '2026-12-14 00:00:00')),
(40, 'carrito: expirado o cancelado con detalles en pendiente',
   (SELECT count(*)
    FROM carrito_reservacion cr
    JOIN detalle_carrito dc USING (reservacion_id)
    WHERE cr.estado IN ('expirado', 'cancelado')
      AND dc.estado = 'pendiente')),
(41, 'carrito: pendiente ya expirado al corte 2026-12-14 00:00:00',
   (SELECT count(*) FROM carrito_reservacion
    WHERE estado = 'pendiente'
      AND expira_en <= TIMESTAMP '2026-12-14 00:00:00')),
(42, 'carrito: total <> suma de detalles vigentes (excluye cambiados)',
   (WITH det_sum AS (
        SELECT reservacion_id, coalesce(sum(precio), 0) AS sum_precio
        FROM detalle_carrito
        WHERE estado <> 'cambiado'
        GROUP BY reservacion_id
    )
    SELECT count(*)
    FROM carrito_reservacion cr
    LEFT JOIN det_sum ds ON ds.reservacion_id = cr.reservacion_id
    WHERE cr.total <> coalesce(ds.sum_precio, 0))),
(43, 'carrito pagado: pagos aprobados/reembolsados <> total',
   (WITH pag_sum AS (
        SELECT reservacion_id, coalesce(sum(monto), 0) AS sum_monto
        FROM pago
        WHERE estado IN ('aprobado', 'reembolsado')
        GROUP BY reservacion_id
    )
    SELECT count(*)
    FROM carrito_reservacion cr
    LEFT JOIN pag_sum ps ON ps.reservacion_id = cr.reservacion_id
    WHERE cr.estado = 'pagado'
      AND cr.total <> coalesce(ps.sum_monto, 0))),
(44, 'pago: fecha fuera de vigencia del carrito o >= 2026-12-14 00:00:00',
   (SELECT count(*)
    FROM pago p
    JOIN carrito_reservacion cr USING (reservacion_id)
    WHERE p.fecha_hora < cr.fecha_creacion
       OR p.fecha_hora > cr.expira_en
       OR p.fecha_hora >= TIMESTAMP '2026-12-14 00:00:00')),
(45, 'boleto: emitido en carrito no pagado y no cancelado por completo',
   (SELECT count(*)
    FROM boleto b
    JOIN detalle_carrito dc USING (detalle_id)
    JOIN carrito_reservacion cr USING (reservacion_id)
    WHERE cr.estado <> 'pagado'
      AND NOT (cr.estado = 'cancelado' AND b.estado = 'cancelado'))),
(46, 'boleto vigente/usado con disponibilidad <> vendido (o infante con disponibilidad)',
   (SELECT count(*)
    FROM boleto b
    JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    LEFT JOIN tmp_dd_det t ON t.detalle_id = b.detalle_id
    WHERE b.estado IN ('vigente', 'usado')
      AND ((cp.ocupa_asiento = TRUE AND (t.detalle_id IS NULL OR NOT t.all_vendido))
        OR (cp.ocupa_asiento = FALSE AND coalesce(t.n_dd, 0) > 0)))),
(47, 'asiento-tramo vendido a mas de un boleto activo',
   (SELECT count(*) FROM (
        SELECT dd.disponibilidad_id
        FROM detalle_disponibilidad dd
        JOIN boleto b USING (detalle_id)
        WHERE b.estado IN ('vigente', 'usado')
        GROUP BY 1
        HAVING count(*) > 1
    ) q)),
(48, 'boleto: estado usado presente (debe ser 0)',
   (SELECT count(*) FROM v_boleto_corrida WHERE estado_boleto = 'usado')),
(49, 'boleto vigente en corrida finalizada o cancelada',
   (SELECT count(*) FROM v_boleto_corrida
    WHERE estado_boleto = 'vigente'
      AND estado_corrida IN ('finalizada', 'cancelada'))),
(50, 'boleto: reemplazado por cambio sin estado cambiado',
   (SELECT count(*) FROM boleto b JOIN boleto o ON o.boleto_id = b.boleto_reemplazado_id
    WHERE o.estado <> 'cambiado')),
(51, 'carrito creado despues de la salida de su corrida (usando dc.corrida_id, incl. infantes)',
   (SELECT count(*)
    FROM detalle_carrito dc
    JOIN carrito_reservacion cr ON cr.reservacion_id = dc.reservacion_id
    JOIN tmp_corrida_info ci ON ci.corrida_id = dc.corrida_id
    WHERE cr.fecha_creacion > ci.fecha_hora_salida)),
(52, 'detalle con seguro = TRUE sin costo o <= tarifa con descuentos',
   (SELECT count(*)
    FROM detalle_carrito dc
    JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
    JOIN tipo_tarifa tt ON tt.tipo_tarifa_id = dc.tipo_tarifa_id
    JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
    WHERE dc.seguro = TRUE
      AND (dc.precio <= 0
        OR dc.precio <= ROUND(tf.precio_base * (1 - tt.porcentaje_descuento / 100.0) * (1 - cp.porcentaje_descuento / 100.0), 2)))),

-- ===================== Group 8: Cancelaciones =====================
(53, 'boleto cancelado sin registro de cancelacion',
   (SELECT count(*) FROM boleto b LEFT JOIN cancelacion c ON c.boleto_id = b.boleto_id
    WHERE b.estado = 'cancelado' AND c.boleto_id IS NULL)),
(54, 'cancelacion de boleto que no esta cancelado',
   (SELECT count(*) FROM cancelacion c JOIN boleto b USING (boleto_id)
    WHERE b.estado <> 'cancelado')),
(55, 'cancelacion posterior al corte 2026-12-14 00:00:00',
   (SELECT count(*) FROM cancelacion
    WHERE fecha_cancelacion >= TIMESTAMP '2026-12-14 00:00:00')),
(56, 'cancelacion: reembolso mayor al precio pagado',
   (SELECT count(*)
    FROM cancelacion c
    JOIN boleto b USING (boleto_id)
    JOIN detalle_carrito dc USING (detalle_id)
    WHERE c.monto_reembolso > dc.precio)),

-- ===================== Group 9: Facturacion =====================
(57, 'factura: folios distintos de FAC-0000001..FAC-1000000 (1,000,000)',
   (SELECT (SELECT count(*) FROM factura
             WHERE folio_factura !~ '^FAC-[0-9]{7}$'
                OR substr(folio_factura, 5)::int NOT BETWEEN 1 AND 1000000)
         + abs(1000000 - (SELECT count(*) FROM factura)))),
(58, 'factura huerfana (sin boletos)',
   (WITH fac_bol AS (SELECT DISTINCT folio_factura FROM boleto WHERE folio_factura IS NOT NULL)
    SELECT count(*)
    FROM factura f
    LEFT JOIN fac_bol fb ON fb.folio_factura = f.folio_factura
    WHERE fb.folio_factura IS NULL)),
(59, 'factura cancelada con boletos vigentes/usados',
   (SELECT count(*) FROM factura f JOIN boleto b USING (folio_factura)
    WHERE f.estatus = 'cancelada' AND b.estado IN ('vigente', 'usado'))),
(60, 'factura vigente sin uuid_sat',
   (SELECT count(*) FROM factura WHERE estatus = 'vigente' AND uuid_sat IS NULL)),
(61, 'factura: RFC distinto al del contribuyente',
   (SELECT count(*) FROM factura f JOIN contribuyente co USING (contribuyente_id)
    WHERE f.rfc <> co.rfc)),
(62, 'factura: boletos de un cliente distinto al del contribuyente',
   (SELECT count(*)
    FROM boleto b
    JOIN factura f USING (folio_factura)
    JOIN contribuyente co USING (contribuyente_id)
    JOIN cuenta cu ON cu.cuenta_id = co.cuenta_id
    JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
    JOIN carrito_reservacion cr ON cr.reservacion_id = dc.reservacion_id
    WHERE cr.cliente_id <> cu.cliente_id)),
(63, 'factura: total <> suma de precios de sus boletos',
   (WITH bol_sum AS (
        SELECT b.folio_factura, sum(dc.precio) AS sum_precio
        FROM boleto b
        JOIN detalle_carrito dc USING (detalle_id)
        WHERE b.folio_factura IS NOT NULL
        GROUP BY b.folio_factura
    )
    SELECT count(*)
    FROM factura f
    LEFT JOIN bol_sum bs ON bs.folio_factura = f.folio_factura
    WHERE f.total <> coalesce(bs.sum_precio, -1))),
(64, 'factura emitida antes del primer pago o >= 2026-12-14 00:00:00',
   (WITH fac_min_pago AS (
        SELECT b.folio_factura, min(p.fecha_hora) AS min_pago
        FROM boleto b
        JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
        JOIN pago p ON p.reservacion_id = dc.reservacion_id
        WHERE b.folio_factura IS NOT NULL
        GROUP BY b.folio_factura
    )
    SELECT count(*)
    FROM factura f
    LEFT JOIN fac_min_pago fp ON fp.folio_factura = f.folio_factura
    WHERE fp.min_pago IS NULL
       OR f.fecha < fp.min_pago
       OR f.fecha >= TIMESTAMP '2026-12-14 00:00:00')),

-- ===================== Group 10: Monedero Saldo Max =====================
(65, 'cancelacion abonada sin movimiento abono por el mismo monto',
   (SELECT count(*)
    FROM cancelacion c
    LEFT JOIN detalle_saldo_max m
      ON m.cancelacion_id = c.cancelacion_id
     AND m.tipo_movimiento = 'abono'
     AND m.monto = c.monto_reembolso
    WHERE c.estado_reembolso = 'abonado' AND m.cancelacion_id IS NULL)),
(66, 'abono ligado a cancelacion no abonada',
   (SELECT count(*) FROM detalle_saldo_max m JOIN cancelacion c USING (cancelacion_id)
    WHERE c.estado_reembolso <> 'abonado')),
(67, 'pago saldo_max aprobado sin cargo por el mismo monto',
   (SELECT count(*)
    FROM pago p
    LEFT JOIN detalle_saldo_max m
      ON m.pago_id = p.pago_id
     AND m.tipo_movimiento = 'cargo'
     AND m.monto = p.monto
    WHERE p.metodo_pago = 'saldo_max' AND p.estado = 'aprobado' AND m.pago_id IS NULL)),
(68, 'cargo ligado a pago que no es saldo_max',
   (SELECT count(*) FROM detalle_saldo_max m JOIN pago p USING (pago_id)
    WHERE p.metodo_pago <> 'saldo_max')),
(69, 'cargo/abono en monedero de otro cliente',
   (SELECT count(*)
    FROM detalle_saldo_max m
    JOIN saldo_max s USING (saldo_max_id)
    JOIN cuenta cu ON cu.cuenta_id = s.cuenta_id
    LEFT JOIN pago p ON p.pago_id = m.pago_id
    LEFT JOIN cancelacion c ON c.cancelacion_id = m.cancelacion_id
    LEFT JOIN boleto b ON b.boleto_id = c.boleto_id
    LEFT JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
    JOIN carrito_reservacion cr ON cr.reservacion_id = coalesce(p.reservacion_id, dc.reservacion_id)
    WHERE cr.cliente_id <> cu.cliente_id)),
(70, 'saldo_max: saldo inicial implicito negativo (saldo - abonos + cargos < 0)',
   (WITH mov_neto AS (
        SELECT saldo_max_id, sum(CASE tipo_movimiento WHEN 'abono' THEN monto ELSE -monto END) AS delta
        FROM detalle_saldo_max
        GROUP BY saldo_max_id
    )
    SELECT count(*)
    FROM saldo_max s
    LEFT JOIN mov_neto m ON m.saldo_max_id = s.saldo_max_id
    WHERE s.saldo - coalesce(m.delta, 0) < 0)),
(71, 'saldo_max: monedero vencido al corte (< 2026-12-14)',
   (SELECT count(*) FROM saldo_max WHERE fecha_vigencia < DATE '2026-12-14')),

-- ===================== Group 11: Personal e Identidades =====================
(72, 'terminal con rutas sin personal asignado',
   (WITH term_ruta AS (
        SELECT terminal_origen_id AS terminal_id FROM tramo
        UNION
        SELECT terminal_destino_id AS terminal_id FROM tramo
    ),
    term_emp AS (
        SELECT DISTINCT terminal_id FROM empleado
    )
    SELECT count(*)
    FROM term_ruta tr
    LEFT JOIN term_emp te ON te.terminal_id = tr.terminal_id
    WHERE te.terminal_id IS NULL)),
(73, 'no existen empleados mecanicos',
   (SELECT CASE WHEN EXISTS (SELECT 1 FROM empleado WHERE tipo_empleado = 'mecanico') THEN 0 ELSE 1 END)),
(74, 'empleado conductor sin registro en conductor',
   (SELECT count(*)
    FROM empleado e
    LEFT JOIN conductor d ON d.empleado_id = e.empleado_id
    WHERE e.tipo_empleado = 'conductor' AND d.empleado_id IS NULL)),
(75, 'contribuyente principal con correo distinto al del cliente',
   (WITH principal AS (
        SELECT DISTINCT ON (cuenta_id) cuenta_id, correo
        FROM contribuyente
        ORDER BY cuenta_id, contribuyente_id
    )
    SELECT count(*)
    FROM principal p
    JOIN cuenta cu ON cu.cuenta_id = p.cuenta_id
    JOIN cliente cl ON cl.cliente_id = cu.cliente_id
    WHERE lower(p.correo) <> lower(cl.correo)));

\echo '=== 99_verificacion.sql: reglas entre tablas (deben ser 0) ==='
SELECT n AS "#", regla AS "Regla", violaciones AS "Violaciones",
       CASE WHEN violaciones = 0 THEN 'OK' ELSE 'FALLA' END AS "Resultado"
FROM verificacion_resultado
ORDER BY n;

DO $$
DECLARE
    v_fallas INTEGER;
    v_total  INTEGER;
BEGIN
    SELECT count(*) FILTER (WHERE violaciones <> 0), count(*)
    INTO v_fallas, v_total
    FROM verificacion_resultado;

    IF v_fallas > 0 THEN
        RAISE EXCEPTION '99_verificacion.sql: % de % reglas con violaciones', v_fallas, v_total;
    END IF;
    RAISE NOTICE '99_verificacion.sql: % de % reglas OK (0 violaciones)', v_total, v_total;
END
$$;

DROP VIEW  IF EXISTS pg_temp.v_boleto_corrida;
DROP VIEW  IF EXISTS pg_temp.v_corrida_ventana;
DROP TABLE IF EXISTS pg_temp.tmp_dd_det;
DROP TABLE IF EXISTS pg_temp.tmp_disp_stats;
DROP TABLE IF EXISTS pg_temp.tmp_disp_canceladas;
DROP TABLE IF EXISTS pg_temp.tmp_corrida_info;
DROP TABLE IF EXISTS pg_temp.tmp_ruta_meta;
DROP TABLE IF EXISTS pg_temp.verificacion_resultado;
