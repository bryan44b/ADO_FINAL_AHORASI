-- #####################################################################
-- 98_triggers.sql - Los 4 triggers operativos de ado_terminada
-- Se ejecuta DESPUES de la carga masiva (etapas 1-6): los datos precargados
-- toman sus plazas del pool 'bloqueado' de M1C, algo que trg_bloquear_asiento
-- (correctamente) rechazaria en operacion normal.
--   1. trg_bloquear_asiento          BEFORE INSERT ON detalle_disponibilidad
--   2. trg_validar_tramos_tarifa     CONSTRAINT TRIGGER DEFERRABLE INITIALLY
--                                    DEFERRED en detalle_disponibilidad y
--                                    detalle_carrito
--   3. trg_validar_cupo_categoria    BEFORE INSERT OR UPDATE ON detalle_carrito
--   4. trg_recalcular_total_carrito  AFTER INSERT OR UPDATE OR DELETE ON
--                                    detalle_carrito (total sin 'cambiado' y
--                                    liberacion de plazas al cancelar)
-- Reejecutable: CREATE OR REPLACE FUNCTION + DROP TRIGGER IF EXISTS.
-- Uso: psql -X -v ON_ERROR_STOP=1 -U postgres -d ado_terminada -f 98_triggers.sql
-- #####################################################################

\set ON_ERROR_STOP on
SET client_encoding = 'UTF8';

BEGIN;

-- =====================================================================
-- 1. trg_bloquear_asiento
-- Al ligar un pasajero a un asiento-tramo: bloquea la fila de
-- disponibilidad (FOR UPDATE), exige que este 'libre' y la aparta como
-- 'bloqueado' hasta carrito_reservacion.expira_en (Regla 37). Una plaza
-- liberada por una cancelacion vuelve a estar 'libre' y se puede revender.
-- =====================================================================
CREATE OR REPLACE FUNCTION fn_bloquear_asiento() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_estado     disponibilidad.estado%TYPE;
    v_expira     carrito_reservacion.expira_en%TYPE;
    v_dc_estado  detalle_carrito.estado%TYPE;
BEGIN
    SELECT cr.expira_en, dc.estado
      INTO v_expira, v_dc_estado
      FROM detalle_carrito dc
      JOIN carrito_reservacion cr ON cr.reservacion_id = dc.reservacion_id
     WHERE dc.detalle_id = NEW.detalle_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'trg_bloquear_asiento: el detalle_carrito % no existe', NEW.detalle_id;
    END IF;
    IF v_dc_estado NOT IN ('pendiente', 'pagado') THEN
        RAISE EXCEPTION 'trg_bloquear_asiento: el detalle % esta en estado % y no puede apartar asiento',
            NEW.detalle_id, v_dc_estado;
    END IF;

    SELECT d.estado INTO v_estado
      FROM disponibilidad d
     WHERE d.disponibilidad_id = NEW.disponibilidad_id
       FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'trg_bloquear_asiento: la disponibilidad % no existe', NEW.disponibilidad_id;
    END IF;
    IF v_estado <> 'libre' THEN
        RAISE EXCEPTION 'trg_bloquear_asiento: el asiento-tramo (disponibilidad %) no esta libre (estado = %)',
            NEW.disponibilidad_id, v_estado
            USING HINT = 'Elija otro asiento o tramo; solo se pueden apartar plazas en estado libre.';
    END IF;

    UPDATE disponibilidad
       SET estado = 'bloqueado',
           bloqueo_expira = v_expira
     WHERE disponibilidad_id = NEW.disponibilidad_id;

    RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS trg_bloquear_asiento ON detalle_disponibilidad;
CREATE TRIGGER trg_bloquear_asiento
    BEFORE INSERT ON detalle_disponibilidad
    FOR EACH ROW EXECUTE FUNCTION fn_bloquear_asiento();

-- =====================================================================
-- 2. trg_validar_tramos_tarifa (diferido al COMMIT / SET CONSTRAINTS)
-- Para el detalle afectado valida:
--   * tarifa.marca_id = marca del autobus de dc.corrida_id
--   * salida de la corrida dentro de la vigencia de la tarifa
--   * origen/destino de la tarifa = sub-recorrido de la ruta de la corrida
--   * si tiene detalle_disponibilidad: categoria que ocupa asiento, un solo
--     asiento, de dc.corrida_id, tramos de la ruta de la corrida, contiguos y
--     que empiezan/terminan en el origen/destino de la tarifa.
-- =====================================================================
CREATE OR REPLACE FUNCTION fn_validar_tramos_tarifa() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v       RECORD;
    a       RECORD;
BEGIN
    SELECT dc.detalle_id, dc.corrida_id, co.ruta_id, co.fecha_hora_salida,
           ab.marca_id AS marca_bus, tf.marca_id AS marca_tarifa,
           tf.terminal_origen_id, tf.terminal_destino_id, tf.vigencia_inicio, tf.vigencia_fin,
           cp.ocupa_asiento
      INTO v
      FROM detalle_carrito dc
      JOIN corrida co ON co.corrida_id = dc.corrida_id
      JOIN autobus ab ON ab.autobus_id = co.autobus_id
      JOIN tarifa tf ON tf.tarifa_id = dc.tarifa_id
      JOIN categoria_pasajero cp ON cp.categoria_id = dc.categoria_id
     WHERE dc.detalle_id = NEW.detalle_id;

    IF NOT FOUND THEN
        RETURN NULL;   -- el detalle fue borrado en la misma transaccion
    END IF;

    IF v.marca_tarifa <> v.marca_bus THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: la tarifa es de la marca % y el autobus de la corrida % es de la marca %',
            v.detalle_id, v.marca_tarifa, v.corrida_id, v.marca_bus;
    END IF;
    IF v.fecha_hora_salida::date NOT BETWEEN v.vigencia_inicio AND v.vigencia_fin THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: la salida % esta fuera de la vigencia de la tarifa (% a %)',
            v.detalle_id, v.fecha_hora_salida, v.vigencia_inicio, v.vigencia_fin;
    END IF;
    IF NOT EXISTS (
        SELECT 1
          FROM tramo t1
          JOIN tramo t2 ON t2.ruta_id = t1.ruta_id AND t2.secuencia >= t1.secuencia
         WHERE t1.ruta_id = v.ruta_id
           AND t1.terminal_origen_id = v.terminal_origen_id
           AND t2.terminal_destino_id = v.terminal_destino_id
    ) THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: el origen/destino de la tarifa (% -> %) no es un recorrido de la ruta % de la corrida %',
            v.detalle_id, v.terminal_origen_id, v.terminal_destino_id, v.ruta_id, v.corrida_id;
    END IF;

    SELECT count(*)                                         AS n,
           count(DISTINCT d.asiento_id)                     AS n_asientos,
           bool_and(a2.corrida_id = v.corrida_id)           AS misma_corrida,
           bool_and(t.ruta_id = v.ruta_id)                  AS misma_ruta,
           min(t.secuencia)                                 AS sec_min,
           max(t.secuencia)                                 AS sec_max,
           count(DISTINCT t.secuencia)                      AS n_sec,
           (array_agg(t.terminal_origen_id  ORDER BY t.secuencia ASC))[1]  AS orig,
           (array_agg(t.terminal_destino_id ORDER BY t.secuencia DESC))[1] AS dest
      INTO a
      FROM detalle_disponibilidad dd
      JOIN disponibilidad d ON d.disponibilidad_id = dd.disponibilidad_id
      JOIN asiento a2 ON a2.asiento_id = d.asiento_id
      JOIN tramo t ON t.tramo_id = d.tramo_id
     WHERE dd.detalle_id = v.detalle_id;

    IF a.n = 0 THEN
        RETURN NULL;
    END IF;
    IF NOT v.ocupa_asiento THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: la categoria no ocupa asiento (infante) y no puede tener disponibilidad',
            v.detalle_id;
    END IF;
    IF a.n_asientos <> 1 THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: usa % asientos (debe ser 1)', v.detalle_id, a.n_asientos;
    END IF;
    IF NOT a.misma_corrida THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: el asiento no pertenece a la corrida %', v.detalle_id, v.corrida_id;
    END IF;
    IF NOT a.misma_ruta THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: hay tramos fuera de la ruta % de la corrida', v.detalle_id, v.ruta_id;
    END IF;
    IF a.n <> a.n_sec OR a.n <> a.sec_max - a.sec_min + 1 THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: tramos no contiguos (secuencias % a %, % filas)',
            v.detalle_id, a.sec_min, a.sec_max, a.n;
    END IF;
    IF a.orig <> v.terminal_origen_id OR a.dest <> v.terminal_destino_id THEN
        RAISE EXCEPTION 'trg_validar_tramos_tarifa: detalle %: los tramos van de % a % y la tarifa de % a %',
            v.detalle_id, a.orig, a.dest, v.terminal_origen_id, v.terminal_destino_id;
    END IF;

    RETURN NULL;
END
$$;

DROP TRIGGER IF EXISTS trg_validar_tramos_tarifa ON detalle_disponibilidad;
CREATE CONSTRAINT TRIGGER trg_validar_tramos_tarifa
    AFTER INSERT OR UPDATE ON detalle_disponibilidad
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION fn_validar_tramos_tarifa();

DROP TRIGGER IF EXISTS trg_validar_tramos_tarifa ON detalle_carrito;
CREATE CONSTRAINT TRIGGER trg_validar_tramos_tarifa
    AFTER INSERT OR UPDATE OF corrida_id, tarifa_id, categoria_id ON detalle_carrito
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION fn_validar_tramos_tarifa();

-- =====================================================================
-- 3. trg_validar_cupo_categoria
-- Cupo por corrida (categoria_pasajero.cupo_por_corrida) contando los
-- detalles 'pendiente' y 'pagado' de la misma dc.corrida_id. Serializa por
-- (corrida, categoria) con un candado consultivo de transaccion.
-- =====================================================================
CREATE OR REPLACE FUNCTION fn_validar_cupo_categoria() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_cupo  categoria_pasajero.cupo_por_corrida%TYPE;
    v_nom   categoria_pasajero.nombre%TYPE;
    v_n     INTEGER;
BEGIN
    IF NEW.estado NOT IN ('pendiente', 'pagado') THEN
        RETURN NEW;
    END IF;
    IF TG_OP = 'UPDATE'
       AND OLD.estado IN ('pendiente', 'pagado')
       AND OLD.corrida_id = NEW.corrida_id
       AND OLD.categoria_id = NEW.categoria_id THEN
        RETURN NEW;   -- ya contaba dentro del cupo
    END IF;

    SELECT cupo_por_corrida, nombre INTO v_cupo, v_nom
      FROM categoria_pasajero WHERE categoria_id = NEW.categoria_id;
    IF v_cupo IS NULL THEN
        RETURN NEW;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('cupo:' || NEW.corrida_id || ':' || NEW.categoria_id, 0));

    SELECT count(*) INTO v_n
      FROM detalle_carrito
     WHERE corrida_id = NEW.corrida_id
       AND categoria_id = NEW.categoria_id
       AND estado IN ('pendiente', 'pagado')
       AND detalle_id <> NEW.detalle_id;

    IF v_n + 1 > v_cupo THEN
        RAISE EXCEPTION 'trg_validar_cupo_categoria: cupo agotado para "%" en la corrida % (cupo %, ya ocupados %)',
            v_nom, NEW.corrida_id, v_cupo, v_n;
    END IF;
    RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS trg_validar_cupo_categoria ON detalle_carrito;
CREATE TRIGGER trg_validar_cupo_categoria
    BEFORE INSERT OR UPDATE ON detalle_carrito
    FOR EACH ROW EXECUTE FUNCTION fn_validar_cupo_categoria();

-- =====================================================================
-- 4. trg_recalcular_total_carrito
-- carrito_reservacion.total = suma de precio de sus detalles con estado
-- <> 'cambiado' (los cancelados siguen sumando: el pago ya se hizo).
-- Ademas, cuando un detalle pasa de 'pendiente'/'pagado' a 'cancelado',
-- libera sus asientos-tramo: disponibilidad -> 'libre', bloqueo_expira NULL
-- (salvo que otro detalle activo los tenga). El enlace en
-- detalle_disponibilidad se conserva como historial.
-- =====================================================================
CREATE OR REPLACE FUNCTION fn_recalcular_total_carrito() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_res  INTEGER;
BEGIN
    IF TG_OP = 'UPDATE'
       AND NEW.estado = 'cancelado'
       AND OLD.estado IN ('pendiente', 'pagado') THEN
        UPDATE disponibilidad d
           SET estado = 'libre',
               bloqueo_expira = NULL
          FROM detalle_disponibilidad dd
         WHERE dd.detalle_id = NEW.detalle_id
           AND d.disponibilidad_id = dd.disponibilidad_id
           AND d.estado <> 'libre'
           AND NOT EXISTS (
               SELECT 1
                 FROM detalle_disponibilidad dd2
                 JOIN detalle_carrito dc2 ON dc2.detalle_id = dd2.detalle_id
                WHERE dd2.disponibilidad_id = dd.disponibilidad_id
                  AND dd2.detalle_id <> NEW.detalle_id
                  AND dc2.estado IN ('pendiente', 'pagado'));
    END IF;

    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        v_res := OLD.reservacion_id;
        UPDATE carrito_reservacion cr
           SET total = s.total
          FROM (SELECT coalesce(sum(precio), 0) AS total
                  FROM detalle_carrito
                 WHERE reservacion_id = v_res AND estado <> 'cambiado') s
         WHERE cr.reservacion_id = v_res
           AND cr.total IS DISTINCT FROM s.total;
    END IF;

    IF TG_OP = 'INSERT' OR (TG_OP = 'UPDATE' AND NEW.reservacion_id IS DISTINCT FROM OLD.reservacion_id) THEN
        v_res := NEW.reservacion_id;
        UPDATE carrito_reservacion cr
           SET total = s.total
          FROM (SELECT coalesce(sum(precio), 0) AS total
                  FROM detalle_carrito
                 WHERE reservacion_id = v_res AND estado <> 'cambiado') s
         WHERE cr.reservacion_id = v_res
           AND cr.total IS DISTINCT FROM s.total;
    END IF;

    RETURN NULL;
END
$$;

DROP TRIGGER IF EXISTS trg_recalcular_total_carrito ON detalle_carrito;
CREATE TRIGGER trg_recalcular_total_carrito
    AFTER INSERT OR UPDATE OR DELETE ON detalle_carrito
    FOR EACH ROW EXECUTE FUNCTION fn_recalcular_total_carrito();

COMMIT;

\echo '=== 98_triggers.sql: triggers instalados ==='
SELECT c.relname AS tabla, t.tgname AS trigger_name, t.tgenabled AS habilitado,
       t.tgdeferrable AS diferible, t.tginitdeferred AS inicialmente_diferido
FROM pg_trigger t
JOIN pg_class c ON c.oid = t.tgrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND NOT t.tgisinternal
ORDER BY t.tgname, c.relname;
