-- =====================================================================
-- BD ADO | Datos: SALDO_MAX (1,000,000 filas) - generador M2 determinista
-- saldo_max_id j pertenece a la cuenta ((j-1)*11 mod 1,400,000)+1.
-- fecha_creacion 2024-01-01..2026-08-31; vigencia = creacion + 3 anios
-- (siempre >= 2027-01-01, es decir >= 2026-12-14).
-- saldo = saldo base (0.00..3,000.00). detalle_saldo_max.sql le suma despues
-- los abonos por cancelacion (saldo final = base + abonos); el saldo inicial
-- implicito (saldo - abonos + cargos) = base + cargos es siempre >= 0.
-- Idempotente: ON CONFLICT (saldo_max_id) DO NOTHING.
-- Depende de: cuenta.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_comun.sql

BEGIN;

INSERT INTO saldo_max (saldo_max_id, cuenta_id, saldo, nip_hash, fecha_creacion, fecha_vigencia)
SELECT j,
       (((j - 1)::bigint * 11) % 1400000 + 1)::integer,
       round(pg_temp.m2_u('Sb' || j, 300001) / 100.0, 2),
       pg_temp.m2_bcrypt('nip:' || j),
       f.fc,
       (f.fc + INTERVAL '3 years')::date
FROM generate_series(1, 1000000) j
CROSS JOIN LATERAL (
    SELECT TIMESTAMP '2024-01-01 00:00:00'
           + pg_temp.m2_u('Sf' || j, 974) * INTERVAL '1 day'
           + pg_temp.m2_u('Ss' || j, 86400) * INTERVAL '1 second' AS fc
) f
ORDER BY j
ON CONFLICT (saldo_max_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('saldo_max', 'saldo_max_id'),
              COALESCE((SELECT max(saldo_max_id) FROM saldo_max), 1));

COMMIT;

ANALYZE saldo_max;
