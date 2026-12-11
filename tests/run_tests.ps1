<#
.SYNOPSIS
    Ejecuta la suite independiente E2E y de pruebas negativas de ADO_FINAL_AHORASI en PostgreSQL 18.
.DESCRIPTION
    Verifica que los 4 triggers requeridos en el esquema public existan y esten activos (tgenabled = 'O')
    sin triggers inesperados o deshabilitados, captura conteos de filas previos en 18 tablas clave,
    ejecuta secuencialmente:
      1. 01_e2e_operativo.sql (con -v e2e_mode=...)
      2. 02_e2e_transaccional.sql
      3. 03_pruebas_negativas.sql
    y valida que los conteos de filas posteriores sean identicos (0 mutaciones persistentes).
#>
[CmdletBinding()]
param(
    [string]$Database = 'ado_terminada',

    [Alias('DbHost', 'Server')]
    [string]$HostName = 'localhost',

    [int]$Port = 5432,

    [string]$User = 'postgres',

    [string]$Password = $env:PGPASSWORD,

    [ValidateSet('Auto', 'Full', 'PreM4')]
    [string]$Mode = 'Auto',

    [string]$PsqlPath
)

$ErrorActionPreference = 'Stop'

if ($Database -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
    throw "Nombre de base de datos invalido: '$Database'. Use solo letras, digitos y guion bajo."
}

if ($Port -lt 1 -or $Port -gt 65535) {
    throw "Puerto invalido: $Port. Debe estar entre 1 y 65535."
}

if ([string]::IsNullOrWhiteSpace($PsqlPath)) {
    $cmd = Get-Command psql -ErrorAction SilentlyContinue
    if ($cmd) {
        $PsqlPath = $cmd.Source
    } elseif (Test-Path 'C:\Program Files\PostgreSQL\18\bin\psql.exe') {
        $PsqlPath = 'C:\Program Files\PostgreSQL\18\bin\psql.exe'
    } else {
        throw "No se encontro psql.exe en PATH ni en 'C:\Program Files\PostgreSQL\18\bin\psql.exe'. Especifique -PsqlPath."
    }
}

if (-not (Test-Path $PsqlPath)) {
    throw "No existe el ejecutable de psql especificado: '$PsqlPath'"
}

$script01 = Join-Path $PSScriptRoot '01_e2e_operativo.sql'
$script02 = Join-Path $PSScriptRoot '02_e2e_transaccional.sql'
$script03 = Join-Path $PSScriptRoot '03_pruebas_negativas.sql'

foreach ($s in @($script01, $script02, $script03)) {
    if (-not (Test-Path $s)) {
        throw "No se encontro el script de prueba requerido: '$s'"
    }
}

function Invoke-PsqlCommand {
    param(
        [Parameter(Mandatory = $true)][string]$Executable,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$ErrorPrefix
    )
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $rawOutput = @()
    try {
        $rawOutput = & $Executable @Arguments 2>&1
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($item in $rawOutput) {
        if ($item -is [System.Management.Automation.ErrorRecord]) {
            $lines.Add($item.Exception.Message)
        } elseif ($null -ne $item) {
            $lines.Add("$item")
        }
    }

    if ($LASTEXITCODE -ne 0) {
        $detail = ($lines | Where-Object { $_ -match 'ERROR:|FATAL:|PANIC:|psql:' } | Select-Object -Last 5) -join ' | '
        if ([string]::IsNullOrWhiteSpace($detail)) {
            $detail = ($lines | Select-Object -Last 5) -join ' | '
        }
        if ([string]::IsNullOrWhiteSpace($detail)) {
            throw "$ErrorPrefix (exit code $LASTEXITCODE)."
        }
        throw "$ErrorPrefix (exit code $LASTEXITCODE): $detail"
    }
    return $lines.ToArray()
}

function Get-TableRowCounts {
    param(
        [Parameter(Mandatory = $true)][string]$Executable,
        [Parameter(Mandatory = $true)][string]$TargetHost,
        [Parameter(Mandatory = $true)][int]$TargetPort,
        [Parameter(Mandatory = $true)][string]$TargetUser,
        [Parameter(Mandatory = $true)][string]$TargetDb
    )
    $sql = @"
SELECT tbl || '=' || cnt FROM (
    SELECT 'corrida' AS tbl, COUNT(*)::bigint AS cnt FROM corrida
    UNION ALL SELECT 'autobus', COUNT(*)::bigint FROM autobus
    UNION ALL SELECT 'asiento', COUNT(*)::bigint FROM asiento
    UNION ALL SELECT 'disponibilidad', COUNT(*)::bigint FROM disponibilidad
    UNION ALL SELECT 'carrito_reservacion', COUNT(*)::bigint FROM carrito_reservacion
    UNION ALL SELECT 'detalle_carrito', COUNT(*)::bigint FROM detalle_carrito
    UNION ALL SELECT 'detalle_disponibilidad', COUNT(*)::bigint FROM detalle_disponibilidad
    UNION ALL SELECT 'pago', COUNT(*)::bigint FROM pago
    UNION ALL SELECT 'factura', COUNT(*)::bigint FROM factura
    UNION ALL SELECT 'boleto', COUNT(*)::bigint FROM boleto
    UNION ALL SELECT 'cancelacion', COUNT(*)::bigint FROM cancelacion
    UNION ALL SELECT 'saldo_max', COUNT(*)::bigint FROM saldo_max
    UNION ALL SELECT 'detalle_saldo_max', COUNT(*)::bigint FROM detalle_saldo_max
    UNION ALL SELECT 'empleado', COUNT(*)::bigint FROM empleado
    UNION ALL SELECT 'conductor', COUNT(*)::bigint FROM conductor
    UNION ALL SELECT 'corrida_conductor', COUNT(*)::bigint FROM corrida_conductor
    UNION ALL SELECT 'cliente', COUNT(*)::bigint FROM cliente
    UNION ALL SELECT 'tarifa', COUNT(*)::bigint FROM tarifa
) t ORDER BY tbl;
"@
    $lines = Invoke-PsqlCommand -Executable $Executable -Arguments @(
        '-X', '-t', '-A', '-v', 'ON_ERROR_STOP=1',
        '-h', $TargetHost, '-p', "$TargetPort", '-U', $TargetUser, '-d', $TargetDb,
        '-c', $sql
    ) -ErrorPrefix 'Error capturando conteo de filas'

    $map = [ordered]@{}
    foreach ($line in $lines) {
        $trimmed = "$line".Trim()
        if ($trimmed -match '^([a-z_]+)=(\d+)$') {
            $map[$Matches[1]] = [int64]$Matches[2]
        }
    }
    if ($map.Count -ne 18) {
        throw "Se esperaban 18 tablas en el snapshot de conteos, se obtuvieron $($map.Count)."
    }
    return $map
}

$hasPrevPassword = Test-Path Env:PGPASSWORD
$prevPassword = $env:PGPASSWORD
$hasPrevEncoding = Test-Path Env:PGCLIENTENCODING
$prevEncoding = $env:PGCLIENTENCODING
$prevConsoleEncoding = [Console]::OutputEncoding

$results = [System.Collections.Generic.List[pscustomobject]]::new()
$overallExit = 0

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    if (-not [string]::IsNullOrEmpty($Password)) {
        $env:PGPASSWORD = $Password
    }
    $env:PGCLIENTENCODING = 'UTF8'

    # 1. Pre-check: 4 triggers requeridos activos (tgenabled = 'O') y 0 inesperados/deshabilitados
    $trigSql = @"
WITH trig AS (
    SELECT t.tgname, c.relname AS table_name, t.tgenabled::text AS tgenabled
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND NOT t.tgisinternal
),
expected(tgname) AS (
    VALUES
        ('trg_bloquear_asiento'),
        ('trg_validar_tramos_tarifa'),
        ('trg_validar_cupo_categoria'),
        ('trg_recalcular_total_carrito')
)
SELECT
    (SELECT COUNT(DISTINCT tgname) FROM trig WHERE tgname IN (SELECT tgname FROM expected) AND tgenabled = 'O'),
    (SELECT COUNT(*) FROM trig WHERE tgname IN (SELECT tgname FROM expected) AND tgenabled <> 'O'),
    (SELECT COUNT(*) FROM trig WHERE tgname NOT IN (SELECT tgname FROM expected)),
    COALESCE((SELECT string_agg(e.tgname, ',' ORDER BY e.tgname)
              FROM expected e
              WHERE NOT EXISTS (SELECT 1 FROM trig t WHERE t.tgname = e.tgname AND t.tgenabled = 'O')), ''),
    COALESCE((SELECT string_agg(t.tgname || '@' || t.table_name || '[' || t.tgenabled || ']', ',' ORDER BY t.tgname, t.table_name)
              FROM trig t
              WHERE t.tgname NOT IN (SELECT tgname FROM expected) OR t.tgenabled <> 'O'), '');
"@
    $trigRaw = Invoke-PsqlCommand -Executable $PsqlPath -Arguments @(
        '-X', '-t', '-A', '-F', '|', '-v', 'ON_ERROR_STOP=1',
        '-h', $HostName, '-p', "$Port", '-U', $User, '-d', $Database,
        '-c', $trigSql
    ) -ErrorPrefix 'Error verificando triggers requeridos en public'

    $trigLine = ($trigRaw | Where-Object { "$_" -match '^\d+\|\d+\|\d+\|' } | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($trigLine)) {
        $results.Add([pscustomobject]@{ Step = '00_precheck_four_triggers'; Status = 'FAIL'; Detail = 'Salida inesperada al consultar pg_trigger' })
        throw "Pre-check fallido: salida inesperada al consultar pg_trigger."
    }

    $parts = "$trigLine".Trim().Split('|', 5)
    $okDistinct = [int]$parts[0]
    $disabledExpected = [int]$parts[1]
    $unexpectedCnt = [int]$parts[2]
    $missingList = $parts[3]
    $badList = $parts[4]

    if ($okDistinct -ne 4 -or $disabledExpected -ne 0 -or $unexpectedCnt -ne 0) {
        $detailMsg = "Activos=$okDistinct/4; Deshabilitados=$disabledExpected; Inesperados=$unexpectedCnt; Faltantes=[$missingList]; Anomalos=[$badList]"
        $results.Add([pscustomobject]@{ Step = '00_precheck_four_triggers'; Status = 'FAIL'; Detail = $detailMsg })
        throw "Pre-check fallido (4 triggers requeridos): $detailMsg"
    }
    $results.Add([pscustomobject]@{ Step = '00_precheck_four_triggers'; Status = 'PASS'; Detail = '4/4 triggers activos (tgenabled=O), 0 inesperados/deshabilitados' })

    # 2. Resolucion de modo efectivo (Auto -> full en ado_terminada/ado_final o Stage 6 poblado, else pre_m4)
    $effectiveMode = switch ($Mode) {
        'Full'  { 'full' }
        'PreM4' { 'pre_m4' }
        default {
            if ($Database -in @('ado_terminada', 'ado_final')) {
                'full'
            } else {
                $stage6Sql = @"
SELECT CASE WHEN EXISTS (SELECT 1 FROM factura)
             AND EXISTS (SELECT 1 FROM carrito_reservacion)
             AND EXISTS (SELECT 1 FROM detalle_carrito)
             AND EXISTS (SELECT 1 FROM pago)
             AND EXISTS (SELECT 1 FROM boleto)
            THEN 'full' ELSE 'pre_m4' END;
"@
                $stage6Raw = Invoke-PsqlCommand -Executable $PsqlPath -Arguments @(
                    '-X', '-t', '-A', '-v', 'ON_ERROR_STOP=1',
                    '-h', $HostName, '-p', "$Port", '-U', $User, '-d', $Database,
                    '-c', $stage6Sql
                ) -ErrorPrefix 'Error detectando datos Stage 6 para modo Auto'
                $resolved = ($stage6Raw | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^(full|pre_m4)$' } | Select-Object -First 1)
                if ([string]::IsNullOrWhiteSpace($resolved)) { 'pre_m4' } else { "$resolved".Trim() }
            }
        }
    }

    Write-Host "=== ADO_FINAL_AHORASI E2E Suite Runner ==="
    Write-Host "Target: ${HostName}:${Port}/$Database (User: $User, RequestedMode: $Mode, EffectiveMode: $effectiveMode)"

    # 3. Pre-test row count snapshot (18 tablas)
    $preCounts = Get-TableRowCounts -Executable $PsqlPath -TargetHost $HostName -TargetPort $Port -TargetUser $User -TargetDb $Database

    # 4. Execute test scripts in order
    $tests = @(
        @{ Name = '01_e2e_operativo.sql'; Path = $script01; ExtraArgs = @('-v', "e2e_mode=$effectiveMode") },
        @{ Name = '02_e2e_transaccional.sql'; Path = $script02; ExtraArgs = @() },
        @{ Name = '03_pruebas_negativas.sql'; Path = $script03; ExtraArgs = @() }
    )

    foreach ($t in $tests) {
        Write-Host "`n--- Ejecutando $($t.Name) ---"
        $argsList = @('-X', '-v', 'ON_ERROR_STOP=1') + $t.ExtraArgs + @(
            '-h', $HostName, '-p', "$Port", '-U', $User, '-d', $Database,
            '-f', $t.Path
        )
        try {
            $out = Invoke-PsqlCommand -Executable $PsqlPath -Arguments $argsList -ErrorPrefix "Fallo en $($t.Name)"
            $out | ForEach-Object { Write-Host $_ }
            $results.Add([pscustomobject]@{ Step = $t.Name; Status = 'PASS'; Detail = 'OK' })
        }
        catch {
            $results.Add([pscustomobject]@{ Step = $t.Name; Status = 'FAIL'; Detail = $_.Exception.Message })
            throw
        }
    }

    # 5. Post-test row count snapshot & zero-mutation check (18 tablas)
    $postCounts = Get-TableRowCounts -Executable $PsqlPath -TargetHost $HostName -TargetPort $Port -TargetUser $User -TargetDb $Database
    $diffs = [System.Collections.Generic.List[string]]::new()
    foreach ($tbl in $preCounts.Keys) {
        if ($preCounts[$tbl] -ne $postCounts[$tbl]) {
            $diffs.Add("${tbl}: $($preCounts[$tbl]) -> $($postCounts[$tbl])")
        }
    }
    if ($diffs.Count -gt 0) {
        $diffText = $diffs -join '; '
        $results.Add([pscustomobject]@{ Step = '99_postcheck_zero_mutations'; Status = 'FAIL'; Detail = $diffText })
        throw "Fallo de integridad ROLLBACK: mutaciones detectadas ($diffText)"
    }
    $results.Add([pscustomobject]@{ Step = '99_postcheck_zero_mutations'; Status = 'PASS'; Detail = '18/18 tablas sin cambios' })
}
catch {
    $overallExit = 1
    Write-Error -ErrorAction Continue $_.Exception.Message
}
finally {
    if ($hasPrevPassword) {
        $env:PGPASSWORD = $prevPassword
    } else {
        Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    }

    if ($hasPrevEncoding) {
        $env:PGCLIENTENCODING = $prevEncoding
    } else {
        Remove-Item Env:PGCLIENTENCODING -ErrorAction SilentlyContinue
    }

    [Console]::OutputEncoding = $prevConsoleEncoding

    Write-Host "`n=== Resumen Suite E2E ==="
    $results | Format-Table -AutoSize | Out-String | Write-Host
}

exit $overallExit
