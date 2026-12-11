-- =====================================================================
-- BD ADO | Datos: CONTRIBUYENTE (1,050,000 filas) - generador M2
-- 1..1,000,000: contribuyente principal (persona fisica, RFC de 13) de la
--   cuenta ((j-1)*13 mod 1,400,000)+1, con correo = cliente.correo.
-- 1,000,001..1,050,000: segundo RFC (persona moral, RFC de 12) de la misma
--   cuenta que el principal (j-1,000,000)*20; su id es mayor, asi que el
--   principal (MIN(contribuyente_id) por cuenta) sigue siendo la persona fisica.
-- Idempotente: ON CONFLICT (contribuyente_id) DO NOTHING.
-- Depende de: cuenta, cliente.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_comun.sql

BEGIN;

-- Personas fisicas (principal de cada cuenta)
INSERT INTO contribuyente (contribuyente_id, cuenta_id, rfc, razon_social, regimen_fiscal, uso_cfdi, codigo_postal, correo)
SELECT j,
       cu.cuenta_id,
       upper(pg_temp.m2_ascii(left(pg_temp.m2_pap('C', cl.cliente_id), 2)
                              || left(pg_temp.m2_pam('C', cl.cliente_id), 1)
                              || left(pg_temp.m2_pnom('C', cl.cliente_id), 1)))
       || to_char(coalesce(cu.fecha_nacimiento, DATE '1960-01-01' + pg_temp.m2_u('Rb' || j, 15000)), 'YYMMDD')
       || substr('ABCDEFGHJKLMNPQRSTUVWXYZ0123456789', 1 + pg_temp.m2_u('Rh1' || j, 34), 1)
       || substr('ABCDEFGHJKLMNPQRSTUVWXYZ0123456789', 1 + pg_temp.m2_u('Rh2' || j, 34), 1)
       || substr('0123456789A', 1 + pg_temp.m2_u('Rh3' || j, 11), 1),
       upper(translate(cu.nombre || ' ' || cu.apellidos, 'ÁÉÍÓÚÜáéíóúü', 'AEIOUUaeiouu')),
       (ARRAY['605','612','626','606','621'])[1 + pg_temp.m2_u('Rr' || j, 5)],
       (ARRAY['G03','S01','D01'])[1 + pg_temp.m2_u('Ru' || j, 3)],
       coalesce(cu.codigo_postal, lpad((1000 + pg_temp.m2_u('Rz' || j, 98000))::text, 5, '0')),
       cl.correo
FROM generate_series(1, 1000000) j
JOIN cuenta cu ON cu.cuenta_id = (((j - 1)::bigint * 13) % 1400000 + 1)::integer
JOIN cliente cl ON cl.cliente_id = cu.cliente_id
ORDER BY j
ON CONFLICT (contribuyente_id) DO NOTHING;

-- Personas morales (segundo RFC de 50,000 cuentas)
INSERT INTO contribuyente (contribuyente_id, cuenta_id, rfc, razon_social, regimen_fiscal, uso_cfdi, codigo_postal, correo)
SELECT j,
       p.cuenta_id,
       upper(pg_temp.m2_ascii(left(x.ap, 1) || left(x.am, 1) || left(x.giro, 1)))
       || to_char(DATE '2000-01-01' + pg_temp.m2_u('Mb' || j, 7300), 'YYMMDD')
       || substr('ABCDEFGHJKLMNPQRSTUVWXYZ0123456789', 1 + pg_temp.m2_u('Mh1' || j, 34), 1)
       || substr('ABCDEFGHJKLMNPQRSTUVWXYZ0123456789', 1 + pg_temp.m2_u('Mh2' || j, 34), 1)
       || substr('0123456789A', 1 + pg_temp.m2_u('Mh3' || j, 11), 1),
       x.giro || ' ' || upper(translate(x.ap || ' ' || x.am, 'ÁÉÍÓÚÜáéíóúü', 'AEIOUUaeiouu')) || ' SA DE CV',
       '601',
       'G03',
       lpad((1000 + pg_temp.m2_u('Mz' || j, 98000))::text, 5, '0'),
       'facturacion' || j || '@' || pg_temp.m2_ascii(x.ap) || pg_temp.m2_ascii(x.am) || '.com.mx'
FROM generate_series(1000001, 1050000) j
JOIN contribuyente p ON p.contribuyente_id = (j - 1000000) * 20
CROSS JOIN LATERAL (
    SELECT pg_temp.m2_apellido(pg_temp.m2_u('Ma' || j, 60)) AS ap,
           pg_temp.m2_apellido(pg_temp.m2_u('Mm' || j, 60)) AS am,
           (ARRAY['GRUPO','COMERCIALIZADORA','SERVICIOS','DISTRIBUIDORA','CONSTRUCTORA','TRANSPORTES'])
               [1 + pg_temp.m2_u('Mg' || j, 6)] AS giro
) x
ORDER BY j
ON CONFLICT (contribuyente_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('contribuyente', 'contribuyente_id'),
              COALESCE((SELECT max(contribuyente_id) FROM contribuyente), 1));

COMMIT;

ANALYZE contribuyente;
