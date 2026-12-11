<#
.SYNOPSIS
    Crea (si no existe) y carga la base ado_terminada en PostgreSQL 18.
.DESCRIPTION
    1. Si la base no existe la crea con ENCODING 'UTF8' y TEMPLATE template0.
    2. Ejecuta cargar_ado.sql con psql (ON_ERROR_STOP=1, UTF8): esquema solo si
       falta, catalogos, red, flota, corridas, inventario, personal, clientes,
       preventa, 98_triggers.sql y 99_verificacion.sql. Es reejecutable.
    La contrasena se toma de -Password o de la variable de entorno PGPASSWORD;
    nunca se guarda en ningun archivo y PGPASSWORD se restaura al terminar.
.EXAMPLE
    $env:PGPASSWORD = '<contrasena>'; .\cargar_ado.ps1
.EXAMPLE
    .\cargar_ado.ps1 -Password '<contrasena>' -SkipVerification
#>
[CmdletBinding()]
param(
    [string]$DbHost = 'localhost',
    [int]$Port = 5432,
    [string]$Database = 'ado_terminada',
    [string]$User = 'postgres',
    [string]$Password = $env:PGPASSWORD,
    [switch]$Recrear,
    [switch]$SkipVerification,
    [string]$PsqlPath
)

$ErrorActionPreference = 'Stop'

if ($Database -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
    throw "Nombre de base de datos invalido: '$Database'. Use solo letras, digitos y guion bajo."
}
if ($Port -lt 1 -or $Port -gt 65535) {
    throw "Puerto invalido: $Port."
}

if ([string]::IsNullOrWhiteSpace($PsqlPath)) {
    $cmd = Get-Command psql -ErrorAction SilentlyContinue
    if ($cmd) {
        $PsqlPath = $cmd.Source
    } elseif (Test-Path 'C:\Program Files\PostgreSQL\18\bin\psql.exe') {
        $PsqlPath = 'C:\Program Files\PostgreSQL\18\bin\psql.exe'
    } else {
        throw "No se encontro psql.exe en PATH ni en 'C:\Program Files\PostgreSQL\18\bin'. Use -PsqlPath."
    }
}
if (-not (Test-Path $PsqlPath)) {
    throw "No existe el ejecutable de psql: '$PsqlPath'"
}

$masterScript = Join-Path $PSScriptRoot 'cargar_ado.sql'
if (-not (Test-Path $masterScript)) {
    throw "No se encontro el script maestro: '$masterScript'"
}

function Invoke-Psql {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$ErrorPrefix
    )
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $PsqlPath @Arguments
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
    if ($LASTEXITCODE -ne 0) {
        throw "$ErrorPrefix (exit code $LASTEXITCODE)."
    }
}

$hadPassword = Test-Path Env:PGPASSWORD
$prevPassword = $env:PGPASSWORD
$hadEncoding = Test-Path Env:PGCLIENTENCODING
$prevEncoding = $env:PGCLIENTENCODING
$inicio = Get-Date

try {
    if (-not [string]::IsNullOrEmpty($Password)) {
        $env:PGPASSWORD = $Password
    }
    $env:PGCLIENTENCODING = 'UTF8'

    $conn = @('-X', '-h', $DbHost, '-p', "$Port", '-U', $User)

    Write-Host "Verificando la base '$Database' en ${DbHost}:${Port}..."
    $exists = Invoke-Psql -Arguments ($conn + @('-d', 'postgres', '-t', '-A', '-v', 'ON_ERROR_STOP=1',
        '-c', "SELECT 1 FROM pg_database WHERE datname = '$Database';")) -ErrorPrefix 'Error consultando pg_database'

    if ((($exists | Out-String).Trim()) -ne '1') {
        Write-Host "Creando la base '$Database' (UTF8, template0)..."
        Invoke-Psql -Arguments ($conn + @('-d', 'postgres', '-v', 'ON_ERROR_STOP=1',
            '-c', "CREATE DATABASE `"$Database`" WITH ENCODING 'UTF8' TEMPLATE template0;")) -ErrorPrefix 'Error creando la base'
    } else {
        Write-Host "La base '$Database' ya existe; la carga continua sobre ella (idempotente)."
    }

    $loadArgs = $conn + @('-d', $Database, '-v', 'ON_ERROR_STOP=1')
    if ($Recrear) { $loadArgs += @('-v', 'recrear=1') }
    if ($SkipVerification) { $loadArgs += @('-v', 'skip_verificacion=1') }
    $loadArgs += @('-f', $masterScript)

    Push-Location $PSScriptRoot
    try {
        Invoke-Psql -Arguments $loadArgs -ErrorPrefix 'La carga (cargar_ado.sql) fallo'
    }
    finally {
        Pop-Location
    }

    Write-Host ("Carga de '{0}' completada en {1:N1} min." -f $Database, ((Get-Date) - $inicio).TotalMinutes)
}
finally {
    if ($hadPassword) { $env:PGPASSWORD = $prevPassword } else { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    if ($hadEncoding) { $env:PGCLIENTENCODING = $prevEncoding } else { Remove-Item Env:PGCLIENTENCODING -ErrorAction SilentlyContinue }
}
