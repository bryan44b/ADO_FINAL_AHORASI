-- =====================================================================
-- BD ADO | Datos: CUENTA (1,400,000 filas) - generador M2 determinista
-- cuenta_id i pertenece al cliente ((i-1)*7 mod 1,800,000)+1 (permutacion:
-- 1,400,000 clientes distintos, repartidos en todo el rango). Nombre y
-- apellidos coinciden con los del cliente (mismo dominio 'C').
-- Idempotente: ON CONFLICT (cuenta_id) DO NOTHING.
-- Depende de: cliente.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_comun.sql

BEGIN;

INSERT INTO cuenta (cuenta_id, cliente_id, nombre, apellidos, fecha_nacimiento, genero, codigo_postal, password_hash)
SELECT i,
       c,
       pg_temp.m2_pnom('C', c),
       pg_temp.m2_pap('C', c) || ' ' || pg_temp.m2_pam('C', c),
       CASE WHEN pg_temp.m2_u('Cbn' || c, 100) < 3 THEN NULL
            ELSE DATE '1950-01-01' + pg_temp.m2_u('Cb' || c, 20089) END,
       CASE WHEN pg_temp.m2_u('Cgn' || c, 100) < 1 THEN NULL
            WHEN pg_temp.m2_u('Cgn' || c, 100) < 3 THEN 'prefiero_no_decir'
            WHEN pg_temp.m2_fem('C', c) THEN 'femenino'
            ELSE 'masculino' END,
       CASE WHEN pg_temp.m2_u('Czn' || c, 100) < 2 THEN NULL
            ELSE lpad((1000 + pg_temp.m2_u('Cz' || c, 98000))::text, 5, '0') END,
       pg_temp.m2_bcrypt('pwd:' || c)
FROM generate_series(1, 1400000) i
CROSS JOIN LATERAL (SELECT (((i - 1)::bigint * 7) % 1800000 + 1)::integer AS c) m
ORDER BY i
ON CONFLICT (cuenta_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('cuenta', 'cuenta_id'),
              COALESCE((SELECT max(cuenta_id) FROM cuenta), 1));

COMMIT;

ANALYZE cuenta;
