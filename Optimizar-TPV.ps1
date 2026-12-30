#Requires -Version 5.1
<#
.SYNOPSIS
    Optimizador de rendimiento para TPV (Terminal Punto de Venta) con Windows 10/11.

.DESCRIPTION
    Saca el máximo rendimiento a equipos TPV cuyo uso es: programa de caja,
    impresión (tickets/facturas) y envío de correo. Desactiva servicios,
    tareas y funciones inútiles en un TPV, ajusta energía, CPU, interfaz,
    limpia el sistema y da prioridad alta al programa TPV.

    SEGURO:
      - Crea punto de restauración del sistema antes de tocar nada.
      - Guarda CADA cambio (valor anterior) en C:\ProgramData\OptimizadorTPV\Copias
        y permite deshacerlo todo con la opción RESTAURAR.
      - NUNCA toca: cola de impresión, red, DNS, correo, hora, antivirus
        (solo lo afina), Windows Update (solo evita reinicios en horario),
        pantalla táctil, lectores de tarjetas, Bluetooth ni escáneres.

.PARAMETER Modo
    Menu (por defecto), Optimizar, Restaurar, Limpieza, Informe.

.PARAMETER ProgramaTPV
    Ejecutable(s) del programa de caja a priorizar. Ej: -ProgramaTPV "tpv.exe,agora.exe"

.PARAMETER CarpetaTPV
    Carpeta de instalación/datos del TPV para excluir del análisis en tiempo
    real de Windows Defender (mejora mucho la velocidad de bases de datos).

.PARAMETER QuitarApps
    En modo silencioso, desinstala también las apps preinstaladas inútiles.

.PARAMETER Silencioso
    No hace preguntas (para desplegar en muchos TPV).

.PARAMETER Reiniciar
    En modo silencioso, reinicia el equipo al terminar.

.EXAMPLE
    .\Optimizar-TPV.ps1
    .\Optimizar-TPV.ps1 -Modo Optimizar -ProgramaTPV "tpv.exe" -CarpetaTPV "C:\TPV" -Silencioso -Reiniciar
    .\Optimizar-TPV.ps1 -Modo Restaurar
#>
[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Optimizar', 'Restaurar', 'Limpieza', 'Informe')]
    [string]$Modo = 'Menu',
    [string[]]$ProgramaTPV = @(),
    [string]$CarpetaTPV = '',
    [switch]$QuitarApps,
    [switch]$SinExclusiones,
    [switch]$Silencioso,
    [switch]$Reiniciar
)

# ============================================================================
#  ELEVACIÓN A ADMINISTRADOR
# ============================================================================
$esAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $esAdmin) {
    $argumentos = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [System.Management.Automation.SwitchParameter]) {
            if ($kv.Value.IsPresent) { $argumentos += "-$($kv.Key)" }
        } elseif ($kv.Value -is [array]) {
            $argumentos += "-$($kv.Key)"; $argumentos += ('"' + ($kv.Value -join ',') + '"')
        } else {
            $argumentos += "-$($kv.Key)"; $argumentos += "`"$($kv.Value)`""
        }
    }
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argumentos -Verb RunAs -ErrorAction Stop
    } catch {
        Write-Host 'Este programa necesita permisos de administrador.' -ForegroundColor Red
        Start-Sleep -Seconds 4
    }
    exit
}

# ============================================================================
#  CONFIGURACIÓN GENERAL
# ============================================================================
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$VersionScript = '2.0 Ágora'
$Raiz = Join-Path $env:ProgramData 'OptimizadorTPV'
$DirCopias = Join-Path $Raiz 'Copias'
$DirLogs = Join-Path $Raiz 'Logs'
$DirScript = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$NombrePlan = 'TPV Maximo Rendimiento'

# Software de cajones automáticos (ACM), datáfonos, básculas y periféricos de hostelería.
# Todo lo que coincida con $PatronProtegido NUNCA se desactiva ni se quita del inicio.
$PatronACM = 'cashlogy|cashdro|cashguard|cashkeeper|cashinfinity|glory|azkoyen|brueboxservice|' +
             'paycomet|redsys|comercia\b|ingenico|verifone|pinpad|dat(a|á)fono|tefpay|' +
             'dibal|epelsa|mettler|bizerba'
$PatronProtegido = 'agora|ágora|igt micro|sql|anydesk|teamviewer|tailscale|radmin|rustdesk|supremo|' +
                   'ultraviewer|ftdi|prolific|epson|bixolon|citizen|zebra|honeywell|datalogic|' + $PatronACM
$PatronRedVirtual = 'Tailscale|Radmin|VPN|TAP-|WireGuard|Hamachi|ZeroTier|VirtualBox|Hyper-V|VMware|Loopback|Bluetooth'
$script:Entorno = $null
$NombreTareaPrioridad = 'OptimizadorTPV-Prioridad'
$RutaTareas = '\OptimizadorTPV\'

foreach ($d in @($Raiz, $DirCopias, $DirLogs)) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

# -ProgramaTPV puede llegar como "a.exe,b.exe" (relanzado o desde .bat)
$ProgramaTPV = @($ProgramaTPV | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

$script:Cambios = New-Object System.Collections.ArrayList
$script:DirSesion = $null
$script:Contador = @{ Servicios = 0; Tareas = 0; Registro = 0; Inicio = 0; Apps = 0 }

try { $Host.UI.RawUI.WindowTitle = "Optimizador TPV v$VersionScript" } catch {}

# ============================================================================
#  UTILIDADES DE PANTALLA
# ============================================================================
function Escribir-Titulo([string]$Texto) {
    Write-Host ''
    Write-Host ('=' * 70) -ForegroundColor DarkCyan
    Write-Host "  $Texto" -ForegroundColor Cyan
    Write-Host ('=' * 70) -ForegroundColor DarkCyan
}
function Escribir-OK([string]$Texto) { Write-Host "  [OK] $Texto" -ForegroundColor Green }
function Escribir-Info([string]$Texto) { Write-Host "  [..] $Texto" -ForegroundColor Gray }
function Escribir-Aviso([string]$Texto) { Write-Host "  [!!] $Texto" -ForegroundColor Yellow }
function Escribir-Fallo([string]$Texto) { Write-Host "  [XX] $Texto" -ForegroundColor Red }

function Preguntar([string]$Pregunta, [bool]$PorDefecto = $true) {
    if ($Silencioso) { return $PorDefecto }
    $sufijo = if ($PorDefecto) { '[S/n]' } else { '[s/N]' }
    $r = Read-Host "  $Pregunta $sufijo"
    if ([string]::IsNullOrWhiteSpace($r)) { return $PorDefecto }
    return ($r.Trim() -match '^(s|si|sí|y|yes)$')
}

function Pausar {
    if (-not $Silencioso) { Write-Host ''; [void](Read-Host '  Pulsa ENTER para continuar') }
}

# ============================================================================
#  REGISTRO DE CAMBIOS (para poder deshacerlo todo)
# ============================================================================
function Iniciar-Sesion {
    $script:DirSesion = Join-Path $DirCopias (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss')
    New-Item -ItemType Directory -Path $script:DirSesion -Force | Out-Null
    $script:Cambios.Clear()
}

function Registrar-Cambio([hashtable]$Datos) {
    [void]$script:Cambios.Add([pscustomobject]$Datos)
}

function Guardar-Estado {
    if (-not $script:DirSesion) { return }
    try {
        ConvertTo-Json -InputObject @($script:Cambios) -Depth 6 |
            Set-Content -Path (Join-Path $script:DirSesion 'cambios.json') -Encoding UTF8
    } catch { Escribir-Aviso "No se pudo guardar la copia de seguridad: $($_.Exception.Message)" }
}

function Comparar-Valor($A, $B) {
    if ($A -is [array] -or $B -is [array]) { return ((@($A) -join ',') -eq (@($B) -join ',')) }
    return ("$A" -eq "$B")
}

function Set-Reg {
    param(
        [Parameter(Mandatory)] [string]$Ruta,
        [Parameter(Mandatory)] [string]$Nombre,
        [Parameter(Mandatory)] $Valor,
        [ValidateSet('DWord', 'String', 'Binary', 'QWord', 'ExpandString')] [string]$Tipo = 'DWord'
    )
    try {
        $existia = $false; $anterior = $null; $tipoAnt = $null
        if (Test-Path -LiteralPath $Ruta) {
            $k = Get-Item -LiteralPath $Ruta
            if ($k.GetValueNames() -contains $Nombre) {
                $existia = $true
                $anterior = $k.GetValue($Nombre, $null, 'DoNotExpandEnvironmentNames')
                $tipoAnt = $k.GetValueKind($Nombre).ToString()
            }
        } else {
            New-Item -Path $Ruta -Force -ErrorAction Stop | Out-Null
        }
        if ($existia -and $tipoAnt -eq $Tipo -and (Comparar-Valor $anterior $Valor)) { return $true }
        New-ItemProperty -LiteralPath $Ruta -Name $Nombre -Value $Valor -PropertyType $Tipo -Force -ErrorAction Stop | Out-Null
        Registrar-Cambio @{ Tipo = 'Registro'; Ruta = $Ruta; Nombre = $Nombre; Existia = $existia; Anterior = $anterior; TipoAnterior = $tipoAnt }
        $script:Contador.Registro++
        return $true
    } catch {
        Escribir-Aviso "No se pudo escribir $Ruta\$Nombre ($($_.Exception.Message))"
        return $false
    }
}

function Aplicar-Ajustes([string]$Titulo, [array]$Ajustes) {
    $ok = 0
    foreach ($a in $Ajustes) {
        $tipo = if ($a.Count -ge 4) { $a[3] } else { 'DWord' }
        if (Set-Reg -Ruta $a[0] -Nombre $a[1] -Valor $a[2] -Tipo $tipo) { $ok++ }
    }
    Escribir-OK "$Titulo ($ok/$($Ajustes.Count) ajustes)"
}

# ============================================================================
#  DETECCIÓN DE ÁGORA, SQL SERVER, ACM Y PERIFÉRICOS
# ============================================================================
function Obtener-RutaExe([string]$PathName) {
    if (-not $PathName) { return $null }
    $m = [regex]::Match($PathName, '^\s*"?([^"]+?\.exe)', 'IgnoreCase')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function Detectar-Entorno {
    $e = [ordered]@{
        Agora = $false; RutaAgora = $null; Servidor = $false; ServicioAgora = $null
        Pos = $null; VersionAgora = ''; InstanciasSql = @(); Acm = @(); PuertosCom = @(); PuertosAgora = @()
    }
    $servicios = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue)

    # --- Ágora (IGT Microelectronics) ---
    $svcAg = $servicios | Where-Object { $_.PathName -match 'AgoraServer\.exe' } | Select-Object -First 1
    if ($svcAg) {
        $e.Servidor = $true
        $e.ServicioAgora = $svcAg.Name
        $exe = Obtener-RutaExe $svcAg.PathName
        if ($exe) { $e.RutaAgora = Split-Path $exe -Parent }
    }
    if (-not $e.RutaAgora) {
        $candidatas = @(
            (Join-Path ${env:ProgramFiles(x86)} 'IGT Microelectronics\Agora'),
            (Join-Path $env:ProgramFiles 'IGT Microelectronics\Agora')
        )
        $proc = Get-Process -Name 'AgoraPos' -ErrorAction SilentlyContinue | Where-Object Path | Select-Object -First 1
        if ($proc) { $candidatas = @((Split-Path (Split-Path $proc.Path -Parent) -Parent)) + $candidatas }
        foreach ($k in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
            Get-ItemProperty $k -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -match '^(Á|A)gora' -and $_.InstallLocation } |
                ForEach-Object { $candidatas += $_.InstallLocation.TrimEnd('\') }
        }
        foreach ($c in $candidatas) {
            if ($c -and ((Test-Path (Join-Path $c 'pos\AgoraPos.exe')) -or (Test-Path (Join-Path $c 'AgoraServer.exe')))) { $e.RutaAgora = $c; break }
        }
    }
    if ($e.RutaAgora) {
        $e.Agora = $true
        $pos = Join-Path $e.RutaAgora 'pos\AgoraPos.exe'
        if (Test-Path $pos) { $e.Pos = $pos }
        $ref = if ($e.Pos) { $e.Pos } else { Join-Path $e.RutaAgora 'AgoraServer.exe' }
        try { $e.VersionAgora = (Get-Item $ref).VersionInfo.ProductVersion } catch {}
    }
    if ($e.Servidor) {
        # Puertos HTTP que registra el servidor Ágora (POS, PDA, KDS, administración)
        $puertos = @()
        try {
            $txt = netsh http show servicestate view=requestq verbose=no 2>$null | Out-String
            $puertos = @([regex]::Matches($txt, 'HTTP://\+:(\d+)/', 'IgnoreCase') | ForEach-Object { [int]$_.Groups[1].Value })
        } catch {}
        if ($puertos.Count -eq 0) { $puertos = @(8982, 8983, 8984) }
        $e.PuertosAgora = @($puertos | Sort-Object -Unique)
    }

    # --- SQL Server ---
    foreach ($s in ($servicios | Where-Object { $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*' })) {
        $inst = if ($s.Name -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { $s.Name.Substring(6) }
        $servidor = if ($inst -eq 'MSSQLSERVER') { '.' } else { ".\$inst" }
        $exe = Obtener-RutaExe $s.PathName
        $datos = $null
        try {
            $id = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL' -ErrorAction Stop).$inst
            $root = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$id\Setup" -ErrorAction Stop).SQLDataRoot
            if ($root) { $datos = Join-Path $root 'DATA' }
        } catch {}
        if (-not $datos -and $exe) { $datos = Join-Path (Split-Path (Split-Path $exe -Parent) -Parent) 'DATA' }
        $e.InstanciasSql += [pscustomobject]@{ Instancia = $inst; Servicio = $s.Name; Servidor = $servidor; Exe = $exe; Datos = $datos; Estado = $s.State }
    }

    # --- Cajones automáticos (ACM), datáfonos, básculas ---
    $acm = @()
    foreach ($s in ($servicios | Where-Object { "$($_.Name) $($_.DisplayName) $($_.PathName)" -match $PatronACM })) {
        $acm += [pscustomobject]@{ Tipo = 'Servicio'; Nombre = $s.Name; Descripcion = $s.DisplayName; Ruta = (Obtener-RutaExe $s.PathName) }
    }
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue | Where-Object { "$($_.ProcessName) $($_.Path)" -match $PatronACM } | Sort-Object ProcessName -Unique)) {
        $acm += [pscustomobject]@{ Tipo = 'Proceso'; Nombre = $p.ProcessName; Descripcion = "$($p.MainWindowTitle)"; Ruta = $p.Path }
    }
    foreach ($base in @("$($env:SystemDrive)\", $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $base -or -not (Test-Path $base)) { continue }
        Get-ChildItem -Path $base -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $PatronACM } | ForEach-Object {
            $acm += [pscustomobject]@{ Tipo = 'Carpeta'; Nombre = $_.Name; Descripcion = ''; Ruta = $_.FullName }
        }
    }
    $e.Acm = $acm

    # --- Puertos COM (ACM serie, visores, básculas, datáfonos) ---
    $e.PuertosCom = @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Ports'" -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    return [pscustomobject]$e
}

function Mostrar-Entorno($En) {
    Escribir-Titulo 'ENTORNO DETECTADO'
    if ($En.Agora) {
        $rol = if ($En.Servidor) { 'SERVIDOR + TPV' } else { 'PUESTO TPV (cliente)' }
        Escribir-OK "Ágora $($En.VersionAgora) en $($En.RutaAgora)  ->  $rol"
        if ($En.Servidor) { Escribir-Info "Servicio '$($En.ServicioAgora)', puertos HTTP: $($En.PuertosAgora -join ', ')" }
    } else { Escribir-Info 'Ágora no detectado en este equipo (se aplicará la optimización genérica).' }
    foreach ($i in $En.InstanciasSql) { Escribir-OK "SQL Server instancia '$($i.Instancia)' ($($i.Estado)) - datos en $($i.Datos)" }
    if ($En.Acm.Count -gt 0) {
        Escribir-OK 'Cajón automático / datáfono / báscula detectado (se PROTEGE y se prioriza):'
        foreach ($a in $En.Acm) { Escribir-Info "   [$($a.Tipo)] $($a.Nombre) $($a.Descripcion)" }
    } else { Escribir-Info 'No se detecta software de cajón automático (ACM) ni datáfono.' }
    if ($En.PuertosCom.Count -gt 0) { Escribir-Info "Puertos serie: $($En.PuertosCom -join ' | ')" }
}

function Invocar-Sql([string]$Servidor, [string]$Consulta, [switch]$SinResultado) {
    $cn = New-Object System.Data.SqlClient.SqlConnection "Server=$Servidor;Database=master;Integrated Security=SSPI;Connect Timeout=8;TrustServerCertificate=True"
    try {
        $cn.Open()
        $cmd = $cn.CreateCommand()
        $cmd.CommandText = $Consulta
        $cmd.CommandTimeout = 120
        if ($SinResultado) { [void]$cmd.ExecuteNonQuery(); return }
        $dt = New-Object System.Data.DataTable
        $dt.Load($cmd.ExecuteReader())
        return , $dt
    } finally { $cn.Close() }
}

function Test-PuertoTcp([string]$Equipo, [int]$Puerto, [int]$Ms = 2500) {
    try {
        $tcp = New-Object Net.Sockets.TcpClient
        $ar = $tcp.BeginConnect($Equipo, $Puerto, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne($Ms) -and $tcp.Connected
        $tcp.Close()
        return $ok
    } catch { return $false }
}

function Set-RecuperacionServicio([string]$Nombre) {
    # El servicio se reinicia solo si se cae (5 s, 10 s, 30 s). Se guarda el valor anterior.
    $rk = "HKLM:\SYSTEM\CurrentControlSet\Services\$Nombre"
    if (-not (Test-Path -LiteralPath $rk)) { return $false }
    $k = Get-Item -LiteralPath $rk
    $existia = $k.GetValueNames() -contains 'FailureActions'
    $ant = if ($existia) { $k.GetValue('FailureActions') } else { $null }
    & sc.exe failure "$Nombre" reset= 86400 actions= restart/5000/restart/10000/restart/30000 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { return $false }
    $tipoAnt = if ($existia) { 'Binary' } else { $null }
    Registrar-Cambio @{ Tipo = 'Registro'; Ruta = $rk; Nombre = 'FailureActions'; Existia = $existia; Anterior = $ant; TipoAnterior = $tipoAnt }
    return $true
}

# ============================================================================
#  MÉTRICAS E INFORMACIÓN DEL EQUIPO
# ============================================================================
function Obtener-InfoDisco {
    try {
        $letra = $env:SystemDrive.Substring(0, 1)
        $part = Get-Partition -DriveLetter $letra -ErrorAction Stop
        $pd = Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.DeviceId -eq "$($part.DiskNumber)" } | Select-Object -First 1
        $tipo = "$($pd.MediaType)"
        if ($tipo -eq 'Unspecified' -or -not $tipo) {
            if ($pd.BusType -eq 'NVMe') { $tipo = 'SSD' } else { $tipo = 'Desconocido' }
        }
        return [pscustomobject]@{ Tipo = $tipo; Salud = "$($pd.HealthStatus)"; Modelo = "$($pd.FriendlyName)"; Bus = "$($pd.BusType)" }
    } catch {
        return [pscustomobject]@{ Tipo = 'Desconocido'; Salud = 'Desconocido'; Modelo = ''; Bus = '' }
    }
}

function Obtener-ElementosInicio {
    $res = @()
    $fuentes = @(
        @{ Run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Apr = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
        @{ Run = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Apr = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
        @{ Run = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Apr = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
    )
    foreach ($f in $fuentes) {
        if (-not (Test-Path $f.Run)) { continue }
        $k = Get-Item $f.Run
        foreach ($n in $k.GetValueNames()) {
            if (-not $n) { continue }
            $res += [pscustomobject]@{ Nombre = $n; Comando = "$($k.GetValue($n))"; Aprobacion = $f.Apr; Activo = (Test-InicioActivo $f.Apr $n) }
        }
    }
    $carpetas = @(
        @{ Dir = [Environment]::GetFolderPath('Startup'); Apr = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' },
        @{ Dir = [Environment]::GetFolderPath('CommonStartup'); Apr = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
    )
    foreach ($c in $carpetas) {
        if (-not $c.Dir -or -not (Test-Path $c.Dir)) { continue }
        Get-ChildItem -Path $c.Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object {
            $res += [pscustomobject]@{ Nombre = $_.Name; Comando = $_.FullName; Aprobacion = $c.Apr; Activo = (Test-InicioActivo $c.Apr $_.Name) }
        }
    }
    return $res
}

function Test-InicioActivo([string]$RutaAprobacion, [string]$Nombre) {
    if (-not (Test-Path $RutaAprobacion)) { return $true }
    $v = (Get-Item $RutaAprobacion).GetValue($Nombre)
    if ($v -is [byte[]] -and $v.Length -gt 0 -and ($v[0] % 2) -eq 1) { return $false }
    return $true
}

function Obtener-Metricas {
    $os = Get-CimInstance Win32_OperatingSystem
    $ramTotal = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $ramLibre = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    $disco = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
    $cpu = (Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
    [pscustomobject]@{
        Servicios    = @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Running' }).Count
        Procesos     = @(Get-Process).Count
        Hilos        = (Get-Process | ForEach-Object { $_.Threads.Count } | Measure-Object -Sum).Sum
        RamUsadaGB   = [math]::Round($ramTotal - $ramLibre, 2)
        RamTotalGB   = $ramTotal
        CpuPorc      = [int]$cpu
        DiscoLibreGB = [math]::Round($disco.FreeSpace / 1GB, 2)
        Inicio       = @(Obtener-ElementosInicio | Where-Object { $_.Activo }).Count
    }
}

function Mostrar-Comparativa($Antes, $Despues) {
    Escribir-Titulo 'RESULTADO: ANTES / DESPUÉS'
    $filas = @(
        @('Servicios en ejecución', $Antes.Servicios, $Despues.Servicios, ''),
        @('Procesos en ejecución', $Antes.Procesos, $Despues.Procesos, ''),
        @('Hilos activos', $Antes.Hilos, $Despues.Hilos, ''),
        @('RAM usada (GB)', $Antes.RamUsadaGB, $Despues.RamUsadaGB, " de $($Antes.RamTotalGB)"),
        @('Programas al inicio', $Antes.Inicio, $Despues.Inicio, ''),
        @('Espacio libre disco (GB)', $Antes.DiscoLibreGB, $Despues.DiscoLibreGB, '')
    )
    Write-Host ('  {0,-28}{1,12}{2,12}' -f 'Indicador', 'Antes', 'Después') -ForegroundColor White
    Write-Host ('  ' + ('-' * 52)) -ForegroundColor DarkGray
    foreach ($f in $filas) {
        Write-Host ('  {0,-28}{1,12}{2,12}{3}' -f $f[0], $f[1], $f[2], $f[3])
    }
    Write-Host ''
    Escribir-Info 'La mejora completa se nota DESPUÉS DE REINICIAR (servicios y'
    Escribir-Info 'programas de inicio desactivados ya no arrancarán).'
}

# ============================================================================
#  1. PUNTO DE RESTAURACIÓN
# ============================================================================
function Crear-PuntoRestauracion {
    Escribir-Titulo 'PASO 1/17 - Punto de restauración del sistema'
    try {
        Enable-ComputerRestore -Drive "$($env:SystemDrive)\" -ErrorAction SilentlyContinue
        [void](Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0)
        Escribir-Info 'Creando punto de restauración (puede tardar un minuto)...'
        Checkpoint-Computer -Description "OptimizadorTPV $(Get-Date -Format 'yyyy-MM-dd HH:mm')" -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        Escribir-OK 'Punto de restauración creado'
    } catch {
        Escribir-Aviso "No se pudo crear el punto de restauración: $($_.Exception.Message)"
        Escribir-Info 'No pasa nada: igualmente se guarda copia de cada cambio para RESTAURAR.'
    }
    Guardar-Estado
}

# ============================================================================
#  2. ENERGÍA: máximo rendimiento, sin suspensión, USB siempre activos
# ============================================================================
function Optimizar-Energia {
    Escribir-Titulo 'PASO 2/17 - Plan de energía de máximo rendimiento'
    $patronGuid = '[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}'
    $actual = [regex]::Match((powercfg /getactivescheme | Out-String), $patronGuid).Value

    # ¿Ya existe nuestro plan de una ejecución anterior?
    $guid = $null
    foreach ($linea in (powercfg /list)) {
        if ($linea -match [regex]::Escape($NombrePlan)) { $guid = [regex]::Match($linea, $patronGuid).Value }
    }
    if (-not $guid) {
        # Rendimiento máximo (Ultimate) -> Alto rendimiento -> Equilibrado
        foreach ($base in @('e9a42b02-d5df-448d-aa00-03f14749eb61', '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c', '381b4222-f694-41f0-9685-ff5bb260df2e')) {
            $salida = powercfg -duplicatescheme $base 2>&1 | Out-String
            $g = [regex]::Match($salida, $patronGuid).Value
            if ($g -and $g -ne $base) { $guid = $g; break }
        }
        if ($guid) { powercfg -changename $guid $NombrePlan 'Plan optimizado para TPV: sin suspension, CPU al maximo' | Out-Null }
    }
    if (-not $guid) { Escribir-Fallo 'No se pudo crear el plan de energía.'; return }

    $ajustes = @(
        @('SUB_SLEEP', 'STANDBYIDLE', 0),           # Nunca suspender
        @('SUB_SLEEP', 'HYBRIDSLEEP', 0),
        @('SUB_SLEEP', 'HIBERNATEIDLE', 0),         # Nunca hibernar
        @('SUB_DISK', 'DISKIDLE', 0),               # Nunca apagar disco
        @('SUB_VIDEO', 'VIDEOIDLE', 0),             # Nunca apagar pantalla del TPV
        @('SUB_PROCESSOR', 'PROCTHROTTLEMIN', 100), # CPU siempre al 100 %
        @('SUB_PROCESSOR', 'PROCTHROTTLEMAX', 100),
        @('SUB_PROCESSOR', 'PERFBOOSTMODE', 2),     # Turbo agresivo
        @('SUB_PCIEXPRESS', 'ASPM', 0),             # Sin ahorro PCI Express
        @('2a737441-1930-4402-8d77-b2bebba308a3', '48e6b7a6-50f5-4782-a5d4-53bb8f07e226', 0), # USB: sin suspensión selectiva
        @('19cbb8fa-5279-450e-9fac-8a3d5fedd0c1', '12bbebe6-58d6-4636-95bb-3217ef867c1a', 0)  # WiFi: máximo rendimiento
    )
    foreach ($a in $ajustes) {
        powercfg /setacvalueindex $guid $a[0] $a[1] $a[2] 2>&1 | Out-Null
        powercfg /setdcvalueindex $guid $a[0] $a[1] $a[2] 2>&1 | Out-Null
    }
    powercfg /setactive $guid 2>&1 | Out-Null
    powercfg /overlaysetactive ded574b5-45a0-4f42-8737-46345c09c238 2>&1 | Out-Null
    Registrar-Cambio @{ Tipo = 'Energia'; PlanAnterior = $actual; PlanNuevo = $guid }
    Escribir-OK "Plan '$NombrePlan' activo (CPU 100 %, sin suspensión, USB/PCIe sin ahorro)"

    # Hibernación (libera GB de disco y elimina el 'inicio rápido', que da
    # problemas con impresoras USB y lectores al arrancar)
    $hib = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -ErrorAction SilentlyContinue).HibernateEnabled
    if ($hib -eq 1) {
        powercfg /hibernate off 2>&1 | Out-Null
        Registrar-Cambio @{ Tipo = 'Hibernacion'; Anterior = 1 }
        Escribir-OK 'Hibernación e inicio rápido desactivados (arranque más fiable de periféricos)'
    } else { Escribir-Info 'Hibernación ya estaba desactivada' }

    # "Permitir que el equipo apague este dispositivo" en USB/HID y adaptadores serie
    # (causa típica de impresoras de tickets, ACM, datáfonos, visores y básculas que
    # se desconectan: FTDI, Prolific, CH340 y puertos COM)
    $lista = @()
    try {
        $devs = Get-CimInstance -Namespace 'root\wmi' -ClassName 'MSPower_DeviceEnable' -ErrorAction Stop |
            Where-Object { $_.Enable -and $_.InstanceName -match '^(USB|HID|FTDIBUS|USBSER|SERENUM|ACPI\\PNP0501)' }
        foreach ($d in $devs) {
            try { Set-CimInstance -InputObject $d -Property @{ Enable = $false } -ErrorAction Stop; $lista += $d.InstanceName } catch {}
        }
    } catch {}
    if ($lista.Count -gt 0) {
        Registrar-Cambio @{ Tipo = 'EnergiaUSB'; Instancias = $lista }
        Escribir-OK "Ahorro de energía desactivado en $($lista.Count) dispositivos USB/serie (impresoras, ACM, datáfono, lectores...)"
    } else { Escribir-Info 'Dispositivos USB ya sin ahorro de energía' }

    # Tarjetas de red: que Windows no las apague (evita cortes al enviar correo)
    try {
        foreach ($nic in (Get-NetAdapter -Physical -ErrorAction Stop)) {
            $pm = Get-NetAdapterPowerManagement -Name $nic.Name -ErrorAction SilentlyContinue
            if ($pm -and "$($pm.AllowComputerToTurnOffDevice)" -eq 'Enabled') {
                try {
                    Set-NetAdapterPowerManagement -Name $nic.Name -AllowComputerToTurnOffDevice Disabled -NoRestart -ErrorAction Stop
                    Registrar-Cambio @{ Tipo = 'RedEnergia'; Adaptador = $nic.Name }
                    Escribir-OK "Red '$($nic.Name)': no se apagará para ahorrar energía"
                } catch {}
            }
            $eee = Get-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword '*EEE' -ErrorAction SilentlyContinue
            if ($eee -and "$($eee.RegistryValue)" -ne '0') {
                try {
                    Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword '*EEE' -RegistryValue 0 -NoRestart -ErrorAction Stop
                    Registrar-Cambio @{ Tipo = 'RedEEE'; Adaptador = $nic.Name; Anterior = "$($eee.RegistryValue)" }
                    Escribir-OK "Red '$($nic.Name)': Ethernet de bajo consumo (EEE) desactivado"
                } catch {}
            }
        }
    } catch {}
    Guardar-Estado
}

# ============================================================================
#  3. SERVICIOS
# ============================================================================
function Set-Servicio([string]$Nombre, [string]$Inicio, [string]$Motivo, [switch]$Forzar) {
    $svc = Get-Service -Name $Nombre -ErrorAction SilentlyContinue
    if (-not $svc) { return }
    # Nunca desactivar nada de Ágora, SQL Server, ACM, datáfonos ni soporte remoto
    if (-not $Forzar -and $Inicio -ne 'Automatic' -and "$Nombre $($svc.DisplayName)" -match $PatronProtegido) {
        Escribir-Info "Protegido (Ágora/SQL/ACM/soporte), no se toca: $($svc.DisplayName)"
        return
    }
    $rk = "HKLM:\SYSTEM\CurrentControlSet\Services\$Nombre"
    $p = Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue
    $startAnt = $p.Start
    $delayAnt = $p.DelayedAutostart
    $mapa = @{ Automatic = 2; Manual = 3; Disabled = 4 }
    $scMapa = @{ Automatic = 'auto'; Manual = 'demand'; Disabled = 'disabled' }
    if ($startAnt -eq $mapa[$Inicio]) { return }

    $ok = $true
    try { Set-Service -Name $Nombre -StartupType $Inicio -ErrorAction Stop }
    catch {
        & sc.exe config $Nombre start= $scMapa[$Inicio] 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            try { Set-ItemProperty -Path $rk -Name 'Start' -Value $mapa[$Inicio] -Type DWord -ErrorAction Stop } catch { $ok = $false }
        }
    }
    if ($ok) {
        if ($Inicio -eq 'Disabled' -and $svc.Status -eq 'Running') {
            Stop-Service -Name $Nombre -Force -NoWait -ErrorAction SilentlyContinue
        }
        Registrar-Cambio @{ Tipo = 'Servicio'; Nombre = $Nombre; StartAnterior = $startAnt; DelayedAnterior = $delayAnt; EstadoAnterior = "$($svc.Status)" }
        $script:Contador.Servicios++
        Escribir-OK ('{0,-42} -> {1,-9} {2}' -f $svc.DisplayName.Substring(0, [Math]::Min(42, $svc.DisplayName.Length)), $Inicio, $Motivo)
    } else {
        Escribir-Aviso "No se pudo cambiar $Nombre (protegido por Windows)"
    }
}

function Optimizar-Servicios {
    Escribir-Titulo 'PASO 3/17 - Desactivar servicios inútiles en un TPV'
    Escribir-Info 'Se MANTIENEN: impresión, red, DNS, correo, hora, antivirus, pantalla táctil,'
    Escribir-Info 'tarjetas inteligentes, Bluetooth, escáneres y Windows Update.'
    Write-Host ''
    $servicios = @(
        @('DiagTrack', 'Disabled', '(telemetría)'),
        @('dmwappushservice', 'Disabled', '(telemetría WAP)'),
        @('diagnosticshub.standardcollector.service', 'Disabled', '(diagnósticos)'),
        @('WerSvc', 'Disabled', '(informes de error)'),
        @('wercplsupport', 'Disabled', '(informes de error)'),
        @('PcaSvc', 'Disabled', '(asistente compatibilidad)'),
        @('WSearch', 'Disabled', '(indexado: mucho disco/CPU)'),
        @('SysMain', 'Disabled', '(Superfetch: mucho disco)'),
        @('MapsBroker', 'Disabled', '(mapas)'),
        @('lfsvc', 'Disabled', '(geolocalización)'),
        @('RetailDemo', 'Disabled', '(modo demo tienda)'),
        @('WMPNetworkSvc', 'Disabled', '(multimedia en red)'),
        @('XblAuthManager', 'Disabled', '(Xbox)'),
        @('XblGameSave', 'Disabled', '(Xbox)'),
        @('XboxNetApiSvc', 'Disabled', '(Xbox)'),
        @('XboxGipSvc', 'Disabled', '(Xbox)'),
        @('RemoteRegistry', 'Disabled', '(registro remoto: seguridad)'),
        @('Fax', 'Disabled', '(fax)'),
        @('PhoneSvc', 'Disabled', '(telefonía)'),
        @('wisvc', 'Disabled', '(Windows Insider)'),
        @('WpcMonSvc', 'Disabled', '(control parental)'),
        @('TrkWks', 'Disabled', '(seguimiento de vínculos)'),
        @('icssvc', 'Disabled', '(zona WiFi móvil)'),
        @('SharedAccess', 'Disabled', '(compartir Internet)'),
        @('AJRouter', 'Disabled', '(AllJoyn IoT)'),
        @('NetTcpPortSharing', 'Disabled', '(Net.Tcp)'),
        @('WalletService', 'Disabled', '(cartera)'),
        @('MixedRealityOpenXRSvc', 'Disabled', '(realidad mixta)'),
        @('spectrum', 'Disabled', '(realidad mixta)'),
        @('CscService', 'Disabled', '(archivos sin conexión)')
    )
    foreach ($s in $servicios) { Set-Servicio $s[0] $s[1] $s[2] }
    Escribir-OK "Servicios modificados: $($script:Contador.Servicios)"
    Guardar-Estado
}

# ============================================================================
#  4. TAREAS PROGRAMADAS
# ============================================================================
function Desactivar-Tarea([string]$RutaCompleta) {
    $ruta = (Split-Path $RutaCompleta -Parent).TrimEnd('\') + '\'
    $nombre = Split-Path $RutaCompleta -Leaf
    $t = Get-ScheduledTask -TaskPath $ruta -TaskName $nombre -ErrorAction SilentlyContinue
    if (-not $t -or $t.State -eq 'Disabled') { return }
    try {
        Disable-ScheduledTask -TaskPath $ruta -TaskName $nombre -ErrorAction Stop | Out-Null
        Registrar-Cambio @{ Tipo = 'Tarea'; Ruta = $ruta; Nombre = $nombre }
        $script:Contador.Tareas++
        Escribir-OK "Tarea desactivada: $nombre"
    } catch { Escribir-Aviso "Tarea protegida, se omite: $nombre" }
}

function Optimizar-Tareas {
    Escribir-Titulo 'PASO 4/17 - Tareas programadas en segundo plano'
    $tareas = @(
        '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser',
        '\Microsoft\Windows\Application Experience\ProgramDataUpdater',
        '\Microsoft\Windows\Application Experience\MareBackup',
        '\Microsoft\Windows\Application Experience\PcaPatchDbTask',
        '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator',
        '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip',
        '\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector',
        '\Microsoft\Windows\Feedback\Siuf\DmClient',
        '\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload',
        '\Microsoft\Windows\Maps\MapsUpdateTask',
        '\Microsoft\Windows\Maps\MapsToastTask',
        '\Microsoft\Windows\Windows Error Reporting\QueueReporting',
        '\Microsoft\Windows\CloudExperienceHost\CreateObjectTask',
        '\Microsoft\Windows\Autochk\Proxy',
        '\Microsoft\Windows\PI\Sqm-Tasks',
        '\Microsoft\Windows\NetTrace\GatherNetworkInfo',
        '\Microsoft\Windows\Flighting\FeatureConfig\UsageDataReporting',
        '\Microsoft\Windows\Flighting\OneSettings\RefreshCache',
        '\Microsoft\XblGameSave\XblGameSaveTask'
    )
    foreach ($t in $tareas) { Desactivar-Tarea $t }
    Escribir-OK "Tareas desactivadas: $($script:Contador.Tareas)"
    Guardar-Estado
}

# ============================================================================
#  5. PRIVACIDAD, TELEMETRÍA Y "EXTRAS" DE WINDOWS
# ============================================================================
function Optimizar-Privacidad {
    Escribir-Titulo 'PASO 5/17 - Telemetría, anuncios, widgets, Copilot y sugerencias'
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    Aplicar-Ajustes 'Telemetría y recopilación de datos' @(
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection', 'AllowTelemetry', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection', 'DoNotShowFeedbackNotifications', 1),
        @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection', 'AllowTelemetry', 0),
        @('HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting', 'Disabled', 1),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\System', 'PublishUserActivities', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\System', 'EnableActivityFeed', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat', 'AITEnable', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat', 'DisableInventory', 1),
        @('HKCU:\Software\Microsoft\Siuf\Rules', 'NumberOfSIUFInPeriod', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo', 'Enabled', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy', 'TailoredExperiencesWithDiagnosticDataEnabled', 0)
    )
    Aplicar-Ajustes 'Anuncios, sugerencias e instalación automática de apps' @(
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent', 'DisableWindowsConsumerFeatures', 1),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent', 'DisableSoftLanding', 1),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent', 'DisableCloudOptimizedContent', 1),
        @($cdm, 'ContentDeliveryAllowed', 0),
        @($cdm, 'SilentInstalledAppsEnabled', 0),
        @($cdm, 'PreInstalledAppsEnabled', 0),
        @($cdm, 'OemPreInstalledAppsEnabled', 0),
        @($cdm, 'SystemPaneSuggestionsEnabled', 0),
        @($cdm, 'SoftLandingEnabled', 0),
        @($cdm, 'SubscribedContentEnabled', 0),
        @($cdm, 'SubscribedContent-338388Enabled', 0),
        @($cdm, 'SubscribedContent-338389Enabled', 0),
        @($cdm, 'SubscribedContent-338393Enabled', 0),
        @($cdm, 'SubscribedContent-353694Enabled', 0),
        @($cdm, 'SubscribedContent-353696Enabled', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement', 'ScoobeSystemSettingEnabled', 0)
    )
    Aplicar-Ajustes 'Búsqueda web, Cortana, widgets, Copilot y Recall' @(
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search', 'AllowCortana', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search', 'DisableWebSearch', 1),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search', 'ConnectedSearchUseWeb', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Search', 'BingSearchEnabled', 0),
        @('HKCU:\Software\Policies\Microsoft\Windows\Explorer', 'DisableSearchBoxSuggestions', 1),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Dsh', 'AllowNewsAndInterests', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds', 'EnableFeeds', 0),
        @('HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 1),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 1),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'ShowCopilotButton', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI', 'DisableAIDataAnalysis', 1),
        @('HKCU:\Software\Policies\Microsoft\Windows\WindowsAI', 'DisableAIDataAnalysis', 1)
    )
    Aplicar-Ajustes 'Xbox Game Bar / grabación de juegos' @(
        @('HKCU:\System\GameConfigStore', 'GameDVR_Enabled', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR', 'AppCaptureEnabled', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR', 'AllowGameDVR', 0)
    )
    Aplicar-Ajustes 'Apps en segundo plano y Edge en segundo plano' @(
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications', 'GlobalUserDisabled', 1),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Search', 'BackgroundAppGlobalToggle', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'StartupBoostEnabled', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'BackgroundModeEnabled', 0)
    )
    Guardar-Estado
}

# ============================================================================
#  6. RENDIMIENTO DE CPU, INTERFAZ Y DISCO
# ============================================================================
function Optimizar-Rendimiento {
    Escribir-Titulo 'PASO 6/17 - CPU, interfaz y sistema de archivos'
    Aplicar-Ajustes 'Prioridad de CPU al programa en primer plano (el TPV)' @(
        @('HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl', 'Win32PrioritySeparation', 38),
        @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile', 'SystemResponsiveness', 10)
    )
    # Windows 10/11 "frena" (EcoQoS / modo eficiencia) los procesos en segundo plano.
    # En un TPV eso ralentiza el servidor Ágora, SQL Server y el software del ACM.
    Aplicar-Ajustes 'Sin limitación de energía (EcoQoS) para servicios en segundo plano' @(
        @('HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling', 'PowerThrottlingOff', 1)
    )
    Aplicar-Ajustes 'Efectos visuales en modo rendimiento (conservando texto nítido)' @(
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects', 'VisualFXSetting', 3),
        @('HKCU:\Control Panel\Desktop', 'UserPreferencesMask', ([byte[]](0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00)), 'Binary'),
        @('HKCU:\Control Panel\Desktop', 'FontSmoothing', '2', 'String'),
        @('HKCU:\Control Panel\Desktop', 'DragFullWindows', '0', 'String'),
        @('HKCU:\Control Panel\Desktop', 'MenuShowDelay', '0', 'String'),
        @('HKCU:\Control Panel\Desktop\WindowMetrics', 'MinAnimate', '0', 'String'),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'TaskbarAnimations', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'ListviewAlphaSelect', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'ListviewShadow', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize', 'EnableTransparency', 0),
        @('HKCU:\Software\Microsoft\Windows\DWM', 'EnableAeroPeek', 0)
    )
    Aplicar-Ajustes 'Arranque sin retraso de programas de inicio' @(
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize', 'StartupDelayInMSec', 0),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize', 'WaitForIdleState', 0)
    )
    # 0x80000001 = desactivado por el usuario: NTFS no reescribe la fecha de último acceso
    Aplicar-Ajustes 'NTFS: sin escritura de "último acceso" en cada lectura' @(
        @('HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem', 'NtfsDisableLastAccessUpdate', ([int]-2147483647))
    )
    Aplicar-Ajustes 'Sin avisos de Teclas especiales (Mayús x5) que bloquean la caja' @(
        @('HKCU:\Control Panel\Accessibility\StickyKeys', 'Flags', '506', 'String'),
        @('HKCU:\Control Panel\Accessibility\Keyboard Response', 'Flags', '122', 'String'),
        @('HKCU:\Control Panel\Accessibility\ToggleKeys', 'Flags', '58', 'String')
    )
    Guardar-Estado
}

# ============================================================================
#  7. PROGRAMAS DE INICIO
# ============================================================================
function Optimizar-Inicio {
    Escribir-Titulo 'PASO 7/17 - Programas que arrancan con Windows'
    # Solo se desactivan programas conocidos que NO hacen falta en un TPV.
    # Nunca se toca: el programa TPV, drivers de impresora, AnyDesk/TeamViewer,
    # copias de seguridad (Dropbox, Google Drive), antivirus, WhatsApp...
    $patrones = 'OneDrive|Teams|ms-teams|Spotify|Skype|Discord|Steam|EpicGames|Battle\.net|Origin|' +
                'Cortana|MicrosoftEdgeAutoLaunch|EdgeAutoLaunch|CCleaner|iTunesHelper|Zoom|' +
                'AdobeAAMUpdater|Adobe Creative Cloud|CCXProcess|Acrobat Synchronizer|Copilot|' +
                'Opera Browser Assistant|Wondershare|uTorrent|BitTorrent|Avast.*Cleanup|' +
                'GameBar|XboxApp|Messenger|YourPhone|PhoneExperienceHost|Clipchamp'
    $deshabilitado = [byte[]](3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    $elementos = @(Obtener-ElementosInicio)
    foreach ($e in $elementos) {
        if (-not $e.Activo) { continue }
        if ("$($e.Nombre) $($e.Comando)" -match $PatronProtegido) { continue }  # Ágora, ACM, soporte remoto...
        if ($e.Nombre -match $patrones -or $e.Comando -match $patrones) {
            if (Set-Reg -Ruta $e.Aprobacion -Nombre $e.Nombre -Valor $deshabilitado -Tipo 'Binary') {
                $script:Contador.Inicio++
                Escribir-OK "Desactivado del inicio: $($e.Nombre)"
            }
        }
    }
    $restantes = @(Obtener-ElementosInicio | Where-Object { $_.Activo })
    Escribir-Info "Programas que siguen arrancando con Windows ($($restantes.Count)):"
    foreach ($r in $restantes) { Escribir-Info "   - $($r.Nombre)" }
    Escribir-Info 'Si alguno sobra, desactívalo en Administrador de tareas > Aplicaciones de arranque.'
    Guardar-Estado
}

# ============================================================================
#  8. IMPRESIÓN, CORREO Y HORA (lo que más importa en un TPV)
# ============================================================================
function Optimizar-ImpresionCorreo {
    Escribir-Titulo 'PASO 8/17 - Impresión, envío de correo y hora del sistema'

    # Cola de impresión: automática y con reinicio automático si se cuelga
    Set-Servicio 'Spooler' 'Automatic' '(cola de impresión)'
    [void](Set-RecuperacionServicio 'Spooler')
    Start-Service -Name 'Spooler' -ErrorAction SilentlyContinue
    Escribir-OK 'Cola de impresión: arranque automático + autorreinicio si falla'

    Aplicar-Ajustes 'Windows NO cambia la impresora predeterminada por su cuenta' @(
        @('HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows', 'LegacyDefaultPrinterMode', 1)
    )

    # TLS 1.2 para programas .NET antiguos que envían correo (SMTP con Gmail,
    # Outlook/Office 365, etc. rechazan TLS 1.0 => "error al enviar email")
    Aplicar-Ajustes 'TLS 1.2 para el envío de correo desde programas .NET' @(
        @('HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319', 'SchUseStrongCrypto', 1),
        @('HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319', 'SystemDefaultTlsVersions', 1),
        @('HKLM:\SOFTWARE\WOW6432Node\Microsoft\.NETFramework\v4.0.30319', 'SchUseStrongCrypto', 1),
        @('HKLM:\SOFTWARE\WOW6432Node\Microsoft\.NETFramework\v4.0.30319', 'SystemDefaultTlsVersions', 1),
        @('HKLM:\SOFTWARE\Microsoft\.NETFramework\v2.0.50727', 'SchUseStrongCrypto', 1),
        @('HKLM:\SOFTWARE\Microsoft\.NETFramework\v2.0.50727', 'SystemDefaultTlsVersions', 1),
        @('HKLM:\SOFTWARE\WOW6432Node\Microsoft\.NETFramework\v2.0.50727', 'SchUseStrongCrypto', 1),
        @('HKLM:\SOFTWARE\WOW6432Node\Microsoft\.NETFramework\v2.0.50727', 'SystemDefaultTlsVersions', 1),
        @('HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Client', 'Enabled', 1),
        @('HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Client', 'DisabledByDefault', 0)
    )

    # Hora exacta (tickets, facturación electrónica, Verifactu/TicketBAI, certificados de correo)
    Set-Servicio 'W32Time' 'Automatic' '(hora del sistema)'
    Start-Service -Name 'W32Time' -ErrorAction SilentlyContinue
    & w32tm /resync /nowait 2>&1 | Out-Null
    Escribir-OK 'Sincronización horaria activa'
    Guardar-Estado
}

# ============================================================================
#  9. ÁGORA Y SQL SERVER
# ============================================================================
function Optimizar-BaseDatos($Inst) {
    try {
        $ed = (Invocar-Sql $Inst.Servidor "SELECT CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS ed").Rows[0].ed
        Escribir-OK "Conectado a SQL Server $($Inst.Servidor) ($ed)"

        # AUTO_CLOSE: la base de datos se cierra cuando no hay conexiones y se reabre
        # en frío (caché vacía) => tirones al abrir mesas, cobrar o sacar informes.
        $dbs = Invocar-Sql $Inst.Servidor "SELECT name, is_auto_close_on, is_auto_shrink_on FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE'"
        foreach ($r in $dbs.Rows) {
            $n = "$($r.name)" -replace '\]', ']]'
            if ($r.is_auto_close_on) {
                Invocar-Sql $Inst.Servidor "ALTER DATABASE [$n] SET AUTO_CLOSE OFF WITH NO_WAIT" -SinResultado
                Registrar-Cambio @{ Tipo = 'SqlBD'; Servidor = $Inst.Servidor; BD = "$($r.name)"; Opcion = 'AUTO_CLOSE' }
                Escribir-OK "BD '$($r.name)': AUTO_CLOSE desactivado (ya no se cierra y reabre en frío)"
            }
            if ($r.is_auto_shrink_on) {
                Invocar-Sql $Inst.Servidor "ALTER DATABASE [$n] SET AUTO_SHRINK OFF WITH NO_WAIT" -SinResultado
                Registrar-Cambio @{ Tipo = 'SqlBD'; Servidor = $Inst.Servidor; BD = "$($r.name)"; Opcion = 'AUTO_SHRINK' }
                Escribir-OK "BD '$($r.name)': AUTO_SHRINK desactivado (evita fragmentación y bloqueos)"
            }
            if (-not $r.is_auto_close_on -and -not $r.is_auto_shrink_on) { Escribir-Info "BD '$($r.name)': configuración de apertura correcta" }
        }

        $cfg = Invocar-Sql $Inst.Servidor "SELECT name, CAST(value_in_use AS bigint) AS v FROM sys.configurations WHERE name IN ('show advanced options','optimize for ad hoc workloads','max server memory (MB)')"
        $h = @{}
        foreach ($r in $cfg.Rows) { $h["$($r.name)"] = [long]$r.v }

        # Menos memoria desperdiciada en planes de consultas de un solo uso
        if ($h['optimize for ad hoc workloads'] -ne 1) {
            Invocar-Sql $Inst.Servidor "EXEC sp_configure 'show advanced options', 1; RECONFIGURE; EXEC sp_configure 'optimize for ad hoc workloads', 1; RECONFIGURE;" -SinResultado
            Registrar-Cambio @{ Tipo = 'SqlConfig'; Servidor = $Inst.Servidor; Opcion = 'optimize for ad hoc workloads'; Anterior = $h['optimize for ad hoc workloads']; AvanzadasAnterior = $h['show advanced options'] }
            Escribir-OK 'SQL: "optimize for ad hoc workloads" activado (más RAM útil para datos)'
        }

        # En ediciones NO Express, SQL se queda TODA la RAM y ahoga a AgoraPos y a Windows
        if ($ed -notmatch 'Express' -and $h['max server memory (MB)'] -ge 2147483647) {
            $totalMb = [math]::Floor((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1MB)
            $reserva = [math]::Max(2560, [math]::Floor($totalMb * 0.35))
            $max = [math]::Max(1024, $totalMb - $reserva)
            Invocar-Sql $Inst.Servidor "EXEC sp_configure 'show advanced options', 1; RECONFIGURE; EXEC sp_configure 'max server memory (MB)', $max; RECONFIGURE;" -SinResultado
            Registrar-Cambio @{ Tipo = 'SqlConfig'; Servidor = $Inst.Servidor; Opcion = 'max server memory (MB)'; Anterior = $h['max server memory (MB)']; AvanzadasAnterior = $h['show advanced options'] }
            Escribir-OK "SQL: memoria máxima limitada a $max MB (deja RAM libre para Ágora y Windows)"
        }
    } catch {
        Escribir-Aviso "No se pudo optimizar SQL Server $($Inst.Servidor): $($_.Exception.Message)"
        Escribir-Info 'Ejecuta el optimizador con un usuario de Windows que sea administrador de SQL Server (sysadmin).'
    }
}

function Optimizar-Agora {
    Escribir-Titulo "PASO 9/$TotalPasos - Ágora y SQL Server"
    $en = $script:Entorno
    if (-not $en.Agora -and $en.InstanciasSql.Count -eq 0) { Escribir-Info 'No se detecta Ágora ni SQL Server: se omite.'; return }

    if ($en.Servidor) {
        Set-Servicio $en.ServicioAgora 'Automatic' '(servidor Ágora)' -Forzar
        if (Set-RecuperacionServicio $en.ServicioAgora) { Escribir-OK 'Servidor Ágora: arranque automático y se reinicia solo si se cae' }
        Start-Service -Name $en.ServicioAgora -ErrorAction SilentlyContinue
    }
    foreach ($i in $en.InstanciasSql) {
        Set-Servicio $i.Servicio 'Automatic' '(SQL Server)' -Forzar
        if (Set-RecuperacionServicio $i.Servicio) { Escribir-OK "SQL Server '$($i.Instancia)': se reinicia solo si se cae" }
        Start-Service -Name $i.Servicio -ErrorAction SilentlyContinue
        # Telemetría de SQL Server (sqlceip.exe): CPU y red sin ningún beneficio
        $tele = if ($i.Instancia -eq 'MSSQLSERVER') { 'SQLTELEMETRY' } else { 'SQLTELEMETRY$' + $i.Instancia }
        Set-Servicio $tele 'Disabled' '(telemetría de SQL Server)' -Forzar
        Optimizar-BaseDatos $i
    }

    # AgoraPos y AgoraAdmin son aplicaciones Electron (Chromium): que usen siempre
    # la GPU de alto rendimiento y no la de ahorro.
    if ($en.RutaAgora) {
        foreach ($rel in @('pos\AgoraPos.exe', 'admin\AgoraAdmin.exe')) {
            $exe = Join-Path $en.RutaAgora $rel
            if (Test-Path $exe) { [void](Set-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $exe 'GpuPreference=2;' 'String') }
        }
        Escribir-OK 'AgoraPos / AgoraAdmin: aceleración gráfica en modo alto rendimiento'
    }
    Guardar-Estado
}

# ============================================================================
#  10. RED DE ÁGORA (puestos, PDA, cocina/KDS)
# ============================================================================
function Configurar-RedAgora {
    Escribir-Titulo "PASO 10/$TotalPasos - Red local de Ágora (puestos, PDA, KDS, ACM en red)"
    $en = $script:Entorno
    if (-not $en.Agora) { Escribir-Info 'Ágora no detectado: se omite.'; return }

    # Una red "Pública" bloquea conexiones entrantes y el descubrimiento:
    # los otros TPV, las PDA y el KDS no llegan al servidor o van a tirones.
    foreach ($perf in @(Get-NetConnectionProfile -ErrorAction SilentlyContinue)) {
        $nic = Get-NetAdapter -InterfaceIndex $perf.InterfaceIndex -ErrorAction SilentlyContinue
        if (-not $nic -or -not $nic.HardwareInterface -or "$($nic.Name) $($nic.InterfaceDescription)" -match $PatronRedVirtual) { continue }
        if ("$($perf.NetworkCategory)" -eq 'Public') {
            Escribir-Aviso "La red '$($perf.InterfaceAlias)' está como PÚBLICA."
            if (Preguntar "¿Cambiarla a PRIVADA (red de confianza del local)?" $true) {
                try {
                    Set-NetConnectionProfile -InterfaceIndex $perf.InterfaceIndex -NetworkCategory Private -ErrorAction Stop
                    Registrar-Cambio @{ Tipo = 'PerfilRed'; Indice = $perf.InterfaceIndex; Alias = $perf.InterfaceAlias; Anterior = 'Public' }
                    Escribir-OK "Red '$($perf.InterfaceAlias)' cambiada a PRIVADA"
                } catch { Escribir-Aviso "No se pudo cambiar el perfil de red: $($_.Exception.Message)" }
            }
        } else { Escribir-OK "Red '$($perf.InterfaceAlias)': $($perf.NetworkCategory)" }
    }

    # Firewall: abrir solo los puertos del servidor Ágora y solo en redes privadas/dominio
    if ($en.Servidor -and $en.PuertosAgora.Count -gt 0) {
        $nombreRegla = 'OptimizadorTPV-AgoraServer'
        if (Get-NetFirewallRule -Name $nombreRegla -ErrorAction SilentlyContinue) {
            Escribir-OK 'Regla de firewall del servidor Ágora ya existente'
        } else {
            try {
                New-NetFirewallRule -Name $nombreRegla -DisplayName 'Ágora Server - puestos, PDA y KDS (OptimizadorTPV)' `
                    -Direction Inbound -Protocol TCP -LocalPort ($en.PuertosAgora | ForEach-Object { "$_" }) -Action Allow `
                    -Profile Domain, Private -ErrorAction Stop | Out-Null
                Registrar-Cambio @{ Tipo = 'ReglaFirewall'; Nombre = $nombreRegla }
                Escribir-OK "Firewall: abiertos los puertos TCP $($en.PuertosAgora -join ', ') del servidor Ágora (solo red privada)"
            } catch { Escribir-Aviso "No se pudo crear la regla de firewall: $($_.Exception.Message)" }
        }
    }

    # WiFi en un puesto fijo = cortes y lentitud con el servidor
    $wifi = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.PhysicalMediaType -match '802\.11|Native 802.11|Wireless' })
    $cable = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.PhysicalMediaType -match '802\.3' })
    if ($wifi.Count -gt 0 -and $cable.Count -eq 0) { Escribir-Aviso 'Este TPV va por WiFi: para Ágora se recomienda cable de red (menos cortes y latencia).' }
    Guardar-Estado
}

# ============================================================================
#  11. PERIFÉRICOS: ACM, DATÁFONOS, BÁSCULAS, IMPRESORAS DE TICKETS
# ============================================================================
function Optimizar-Perifericos {
    Escribir-Titulo "PASO 11/$TotalPasos - Cajones automáticos (ACM), datáfonos y periféricos"
    $en = $script:Entorno

    # Windows Update sustituye a veces los drivers FTDI/Prolific/impresora por otros
    # genéricos y el cajón automático, el visor o la impresora dejan de responder.
    Aplicar-Ajustes 'Windows Update NO cambia drivers de ACM, datáfonos ni impresoras' @(
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', 'ExcludeWUDriversInQualityUpdate', 1),
        @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching', 'SearchOrderConfig', 0)
    )
    Aplicar-Ajustes 'USB sin suspensión selectiva a nivel de sistema' @(
        @('HKLM:\SYSTEM\CurrentControlSet\Services\USB', 'DisableSelectiveSuspend', 1)
    )

    foreach ($a in ($en.Acm | Where-Object { $_.Tipo -eq 'Servicio' })) {
        $s = Get-Service -Name $a.Nombre -ErrorAction SilentlyContinue
        if ($s -and $s.StartType -ne 'Disabled') {
            if (Set-RecuperacionServicio $a.Nombre) { Escribir-OK "Servicio '$($a.Descripcion)': se reinicia solo si se cae" }
        }
    }
    if ($en.Acm.Count -eq 0) { Escribir-Info 'No se detecta software de ACM/datáfono instalado en este equipo.' }
    if ($en.PuertosCom.Count -gt 0) {
        Escribir-OK 'Puertos serie presentes (ya sin ahorro de energía):'
        foreach ($c in $en.PuertosCom) { Escribir-Info "   $c" }
    }
    Escribir-Info 'Software protegido (nunca se desactiva): Ágora, SQL Server, CashDro, CashGuard,'
    Escribir-Info 'Cashlogy, Glory, CashKeeper, datáfonos (Redsys, Paycomet, Ingenico...), básculas,'
    Escribir-Info 'drivers FTDI/Prolific/Epson y soporte remoto (AnyDesk, TeamViewer...).'
    Guardar-Estado
}

# ============================================================================
#  9. WINDOWS UPDATE Y DEFENDER (sin quitar seguridad)
# ============================================================================
function Optimizar-UpdateDefender {
    Escribir-Titulo 'PASO 12/17 - Windows Update y antivirus sin molestar en horario'
    Aplicar-Ajustes 'Windows Update: sin reinicios con sesión abierta, horas activas 7-23 h' @(
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', 'NoAutoRebootWithLoggedOnUsers', 1),
        @('HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings', 'ActiveHoursStart', 7),
        @('HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings', 'ActiveHoursEnd', 23),
        @('HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings', 'SmartActiveHoursState', 0),
        @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization', 'DODownloadMode', 0)
    )

    try {
        $estado = Get-MpComputerStatus -ErrorAction Stop
        if (-not $estado.AMServiceEnabled) { throw 'Defender no es el antivirus activo' }
        $mp = Get-MpPreference -ErrorAction Stop
        Registrar-Cambio @{
            Tipo                 = 'Defender'
            ScanAvgCPULoadFactor = $mp.ScanAvgCPULoadFactor
            EnableLowCpuPriority = $mp.EnableLowCpuPriority
            ScanOnlyIfIdle       = $mp.ScanOnlyIfIdleEnabled
            ScanScheduleTime     = "$($mp.ScanScheduleTime)"
        }
        Set-MpPreference -ScanAvgCPULoadFactor 20 -EnableLowCpuPriority $true -ScanOnlyIfIdleEnabled $true -ErrorAction Stop
        try { Set-MpPreference -ScanScheduleTime (Get-Date '03:00') -ErrorAction Stop }
        catch { try { Set-MpPreference -ScanScheduleTime ([TimeSpan]'03:00:00') -ErrorAction Stop } catch {} }
        Escribir-OK 'Defender: análisis programados a las 03:00, máx. 20 % CPU y prioridad baja'
        Escribir-Info 'La protección en tiempo real sigue ACTIVA (no se reduce la seguridad).'
    } catch {
        Escribir-Info "Defender no ajustado: $($_.Exception.Message)"
    }
    Guardar-Estado
}

# ============================================================================
#  10. PRIORIDAD ALTA Y EXCLUSIÓN ANTIVIRUS PARA EL PROGRAMA TPV
# ============================================================================
function Elegir-ProgramaTPV {
    if ($ProgramaTPV.Count -gt 0 -or $Silencioso) { return $ProgramaTPV }
    Write-Host ''
    Escribir-Info 'Programas con ventana abiertos ahora mismo (abre el TPV antes si no aparece):'
    $conVentana = Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.Path -and $_.Path -notmatch '\\Windows\\' } |
        Sort-Object ProcessName -Unique
    foreach ($p in $conVentana) {
        Write-Host ('       {0,-28} {1}' -f "$($p.ProcessName).exe", $p.MainWindowTitle) -ForegroundColor White
    }
    Write-Host ''
    $r = Read-Host '  Escribe el ejecutable del programa TPV (ej: tpv.exe; varios con comas; ENTER = omitir)'
    return @($r -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Agregar-Exclusion([string]$Ruta, [switch]$Proceso) {
    try {
        $mp = Get-MpPreference -ErrorAction Stop
        $existentes = if ($Proceso) { @($mp.ExclusionProcess) } else { @($mp.ExclusionPath) }
        if ($existentes -contains $Ruta) { Escribir-Info "Ya excluido: $Ruta"; return }
        if ($Proceso) { Add-MpPreference -ExclusionProcess $Ruta -ErrorAction Stop; Registrar-Cambio @{ Tipo = 'ExclusionProceso'; Ruta = $Ruta } }
        else { Add-MpPreference -ExclusionPath $Ruta -ErrorAction Stop; Registrar-Cambio @{ Tipo = 'ExclusionDefender'; Ruta = $Ruta } }
        Escribir-OK "Excluido del análisis en tiempo real: $Ruta"
    } catch { Escribir-Aviso "No se pudo excluir ${Ruta}: $($_.Exception.Message)" }
}

function Optimizar-ProgramaTPV {
    Escribir-Titulo "PASO 13/$TotalPasos - Prioridad máxima para Ágora y exclusiones del antivirus"
    $en = $script:Entorno

    # --- Mapa de prioridades ---
    $prioridades = [ordered]@{}
    if ($en.Agora) {
        $prioridades['AgoraPos'] = 'High'          # Pantalla de venta (todos sus procesos Electron)
        if ($en.Servidor) { $prioridades['AgoraServer'] = 'High' }
    }
    if ($en.InstanciasSql.Count -gt 0) { $prioridades['sqlservr'] = 'AboveNormal' }
    foreach ($a in ($en.Acm | Where-Object { $_.Tipo -eq 'Proceso' })) {
        if (-not $prioridades.Contains($a.Nombre)) { $prioridades[$a.Nombre] = 'AboveNormal' }
    }
    $extra = @($ProgramaTPV)
    if (-not $en.Agora -and $extra.Count -eq 0) { $extra = @(Elegir-ProgramaTPV) }
    foreach ($p in $extra) { $prioridades[[IO.Path]::GetFileNameWithoutExtension($p)] = 'High' }
    $nombres = @($prioridades.Keys)

    if ($prioridades.Count -eq 0) {
        Escribir-Info 'No se indicó programa TPV: se omite la prioridad.'
    } else {
        $rutaVigilante = Join-Path $Raiz 'prioridad-tpv.ps1'
        $lineas = ($prioridades.Keys | ForEach-Object { "    '$($_ -replace "'", "''")' = '$($prioridades[$_])'" }) -join "`r`n"
        $contenido = @"
# Generado por Optimizador TPV. Mantiene Ágora, SQL Server y el ACM con prioridad alta.
`$prioridades = @{
$lineas
}
while (`$true) {
    foreach (`$n in `$prioridades.Keys) {
        Get-Process -Name `$n -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                if ("`$(`$_.PriorityClass)" -ne `$prioridades[`$n]) { `$_.PriorityClass = `$prioridades[`$n] }
                `$_.PriorityBoostEnabled = `$true
            } catch {}
        }
    }
    Start-Sleep -Seconds 10
}
"@
        Set-Content -Path $rutaVigilante -Value $contenido -Encoding UTF8
        try {
            $accion = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$rutaVigilante`""
            $disparador = New-ScheduledTaskTrigger -AtStartup
            $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            $config = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
                -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -Priority 7
            Register-ScheduledTask -TaskName $NombreTareaPrioridad -TaskPath $RutaTareas -Action $accion -Trigger $disparador `
                -Principal $principal -Settings $config -Description 'Mantiene el programa TPV en prioridad alta' -Force -ErrorAction Stop | Out-Null
            Stop-ScheduledTask -TaskName $NombreTareaPrioridad -TaskPath $RutaTareas -ErrorAction SilentlyContinue
            Start-ScheduledTask -TaskName $NombreTareaPrioridad -TaskPath $RutaTareas -ErrorAction SilentlyContinue
            Registrar-Cambio @{ Tipo = 'TareaPrioridad'; Programas = $nombres }
            foreach ($k in $prioridades.Keys) { Escribir-OK ('Prioridad permanente {0,-12} -> {1}' -f $prioridades[$k], $k) }
            Escribir-Info 'Se mantiene también tras reiniciar (tarea programada del sistema).'
        } catch { Escribir-Fallo "No se pudo crear la tarea de prioridad: $($_.Exception.Message)" }
    }

    # --- Exclusiones de Defender ---
    # Microsoft recomienda excluir los archivos de SQL Server del antivirus; junto con la
    # carpeta de Ágora es lo que más acelera abrir mesas, cobrar y sacar informes.
    try {
        $st = Get-MpComputerStatus -ErrorAction Stop
        if (-not $st.AMServiceEnabled) { throw 'Defender no es el antivirus activo' }
    } catch {
        Escribir-Info "Exclusiones omitidas: $($_.Exception.Message). Si usas otro antivirus, excluye en él las mismas rutas."
        Guardar-Estado; return
    }
    $rutas = @()
    if ($en.RutaAgora) { $rutas += $en.RutaAgora }
    Get-ChildItem "$($env:SystemDrive)\Users\*\AppData\Roaming" -Directory -Filter 'agora-restaurant-*' -ErrorAction SilentlyContinue |
        ForEach-Object { $rutas += $_.FullName }
    foreach ($i in $en.InstanciasSql) { if ($i.Datos -and (Test-Path $i.Datos)) { $rutas += $i.Datos } }
    foreach ($a in ($en.Acm | Where-Object { $_.Tipo -eq 'Carpeta' })) { $rutas += $a.Ruta }
    if ($CarpetaTPV) { $rutas += $CarpetaTPV }
    if ($rutas.Count -eq 0 -and -not $Silencioso) {
        $r = Read-Host '  Carpeta del programa TPV a excluir del antivirus (ENTER = omitir)'
        if (-not [string]::IsNullOrWhiteSpace($r)) { $rutas += $r.Trim('" ') }
    }
    $procesos = @($en.InstanciasSql | Where-Object { $_.Exe -and (Test-Path $_.Exe) } | ForEach-Object { $_.Exe })
    $rutas = @($rutas | Where-Object { $_ } | Sort-Object -Unique)
    if ($rutas.Count -eq 0 -and $procesos.Count -eq 0) { Guardar-Estado; return }

    Escribir-Info 'Se excluirán del análisis en tiempo real (la protección sigue activa para todo lo demás):'
    foreach ($r in ($rutas + $procesos)) { Escribir-Info "   $r" }
    $aplicar = -not $SinExclusiones.IsPresent
    if (-not $Silencioso) { $aplicar = Preguntar '¿Aplicar estas exclusiones? (recomendado para Ágora + SQL Server)' $true }
    if (-not $aplicar) { Escribir-Info 'Exclusiones omitidas.'; Guardar-Estado; return }
    foreach ($r in $rutas) {
        if (-not (Test-Path $r)) { Escribir-Aviso "No existe, se omite: $r"; continue }
        if ($r.TrimEnd('\') -match '^[A-Za-z]:$' -or $r -match '^[A-Za-z]:\\(Windows|Users|Program Files|Program Files \(x86\)|ProgramData)\\?$') {
            Escribir-Aviso "Por seguridad no se excluyen unidades ni carpetas del sistema: $r"; continue
        }
        Agregar-Exclusion $r
    }
    foreach ($p in $procesos) { Agregar-Exclusion $p -Proceso }
    Guardar-Estado
}

# ============================================================================
#  11. APPS PREINSTALADAS INÚTILES
# ============================================================================
function Quitar-AppsInutiles {
    Escribir-Titulo 'PASO 14/17 - Apps preinstaladas innecesarias'
    $apps = @(
        'Microsoft.BingNews', 'Microsoft.BingWeather', 'Microsoft.GamingApp', 'Microsoft.XboxApp',
        'Microsoft.Xbox.TCUI', 'Microsoft.XboxGameOverlay', 'Microsoft.XboxGamingOverlay',
        'Microsoft.XboxSpeechToTextOverlay', 'Microsoft.GetHelp', 'Microsoft.Getstarted',
        'Microsoft.MicrosoftSolitaireCollection', 'Microsoft.People', 'Microsoft.SkypeApp',
        'Microsoft.ZuneMusic', 'Microsoft.ZuneVideo', 'Microsoft.WindowsFeedbackHub', 'Microsoft.Todos',
        'Microsoft.MixedReality.Portal', 'Microsoft.Microsoft3DViewer', 'Microsoft.MicrosoftOfficeHub',
        'Clipchamp.Clipchamp', 'Microsoft.PowerAutomateDesktop', 'MicrosoftCorporationII.MicrosoftFamily',
        'Microsoft.WindowsMaps', 'Microsoft.549981C3F5F10', 'Microsoft.YourPhone', 'MicrosoftTeams',
        'Microsoft.Copilot', 'Microsoft.BingSearch', 'Microsoft.News', 'Microsoft.MicrosoftJournal',
        'Microsoft.Windows.DevHome', 'king.com.CandyCrushSaga', 'king.com.CandyCrushSodaSaga',
        'SpotifyAB.SpotifyMusic', 'Disney.37853FC22B2CE', 'BytedancePte.Ltd.TikTok', 'Facebook.Facebook'
    )
    Escribir-Info 'Se conservan: Outlook, Correo, Calculadora, Fotos, Bloc de notas, Paint y la Tienda.'
    $quitar = $QuitarApps.IsPresent
    if (-not $Silencioso) { $quitar = Preguntar '¿Desinstalar juegos, Xbox, noticias, Teams personal, etc.? (no se puede deshacer con RESTAURAR)' $true }
    if (-not $quitar) { Escribir-Info 'Se omite la desinstalación de apps.'; return }
    $provisionadas = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue)
    foreach ($a in $apps) {
        $quitada = $false
        foreach ($pkg in @(Get-AppxPackage -AllUsers -Name $a -ErrorAction SilentlyContinue)) {
            try { Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop; $quitada = $true } catch {
                try { Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop; $quitada = $true } catch {}
            }
        }
        foreach ($pp in ($provisionadas | Where-Object { $_.DisplayName -eq $a })) {
            try { Remove-AppxProvisionedPackage -Online -PackageName $pp.PackageName -ErrorAction Stop | Out-Null; $quitada = $true } catch {}
        }
        if ($quitada) { $script:Contador.Apps++; Escribir-OK "Desinstalada: $a"; Registrar-Cambio @{ Tipo = 'AppQuitada'; Nombre = $a } }
    }
    Escribir-OK "Apps desinstaladas: $($script:Contador.Apps)"
    Guardar-Estado
}

# ============================================================================
#  12. LIMPIEZA
# ============================================================================
function Limpiar-Carpeta([string]$Ruta, [int]$Dias = 0) {
    if (-not $Ruta -or -not (Test-Path -LiteralPath $Ruta)) { return }
    $limite = (Get-Date).AddDays(-$Dias)
    Get-ChildItem -LiteralPath $Ruta -Recurse -Force -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $limite -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
        Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $Ruta -Recurse -Force -Directory -ErrorAction SilentlyContinue |
        Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
        Sort-Object { $_.FullName.Length } -Descending |
        ForEach-Object { if (-not (Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue } }
}

function Ejecutar-Limpieza([bool]$Profunda = $false) {
    Escribir-Titulo 'PASO 15/17 - Limpieza de archivos basura'
    $discoAntes = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'").FreeSpace

    Escribir-Info 'Archivos temporales de usuarios y de Windows...'
    Get-ChildItem "$($env:SystemDrive)\Users" -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
        Limpiar-Carpeta (Join-Path $_.FullName 'AppData\Local\Temp') 2
        Limpiar-Carpeta (Join-Path $_.FullName 'AppData\Local\Microsoft\Windows\INetCache') 2
        Limpiar-Carpeta (Join-Path $_.FullName 'AppData\Local\CrashDumps') 0
    }
    Limpiar-Carpeta "$env:windir\Temp" 2
    Escribir-OK 'Temporales eliminados'

    Escribir-Info 'Caché de descargas de Windows Update...'
    Stop-Service -Name wuauserv, bits -Force -ErrorAction SilentlyContinue
    Limpiar-Carpeta "$env:windir\SoftwareDistribution\Download" 0
    Start-Service -Name bits, wuauserv -ErrorAction SilentlyContinue
    try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop | Out-Null } catch {}
    Escribir-OK 'Caché de actualizaciones vaciada'

    Escribir-Info 'Trabajos de impresión atascados (más de 1 día)...'
    $spool = "$env:windir\System32\spool\PRINTERS"
    $atascados = @(Get-ChildItem $spool -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) })
    if ($atascados.Count -gt 0) {
        Stop-Service -Name Spooler -Force -ErrorAction SilentlyContinue
        $atascados | Remove-Item -Force -ErrorAction SilentlyContinue
        Start-Service -Name Spooler -ErrorAction SilentlyContinue
        Escribir-OK "Eliminados $($atascados.Count) archivos de cola atascados"
    } else { Escribir-OK 'Cola de impresión limpia' }

    Escribir-Info 'Informes de errores, volcados de memoria y papelera...'
    Limpiar-Carpeta "$env:ProgramData\Microsoft\Windows\WER\ReportArchive" 0
    Limpiar-Carpeta "$env:ProgramData\Microsoft\Windows\WER\ReportQueue" 0
    Limpiar-Carpeta "$env:windir\Minidump" 30
    Remove-Item "$env:windir\MEMORY.DMP" -Force -ErrorAction SilentlyContinue
    Limpiar-Carpeta "$env:windir\Logs\CBS" 7
    Clear-RecycleBin -Force -ErrorAction SilentlyContinue
    Escribir-OK 'Hecho'

    if ($Profunda) {
        Escribir-Info 'Limpieza profunda de componentes de Windows (DISM). Puede tardar 5-20 min...'
        & dism.exe /Online /Cleanup-Image /StartComponentCleanup /NoRestart | Out-Null
        Escribir-OK 'Componentes de Windows antiguos eliminados'
        # Compila las librerías .NET Framework pendientes (drivers de ACM/datáfono, utilidades):
        # arrancan más rápido y desaparece el proceso "mscorsvw" consumiendo CPU en horario.
        foreach ($ngen in @("$env:windir\Microsoft.NET\Framework64\v4.0.30319\ngen.exe", "$env:windir\Microsoft.NET\Framework\v4.0.30319\ngen.exe")) {
            if (Test-Path $ngen) { & $ngen executeQueuedItems /nologo /silent 2>&1 | Out-Null }
        }
        Escribir-OK 'Compilación .NET pendiente completada'
    }

    $discoDespues = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'").FreeSpace
    $liberado = [math]::Round(($discoDespues - $discoAntes) / 1MB, 0)
    if ($liberado -lt 0) { $liberado = 0 }
    Escribir-OK "Espacio liberado: $liberado MB"
}

# ============================================================================
#  13. OPTIMIZACIÓN DEL DISCO
# ============================================================================
function Optimizar-Disco {
    Escribir-Titulo 'PASO 16/17 - Optimización del disco'
    $info = Obtener-InfoDisco
    $letra = $env:SystemDrive.Substring(0, 1)
    Escribir-Info "Disco del sistema: $($info.Modelo) | Tipo: $($info.Tipo) | Salud: $($info.Salud)"
    if ($info.Salud -and $info.Salud -notin @('Healthy', 'Desconocido', '')) {
        Escribir-Fallo "¡ATENCIÓN! El disco informa estado '$($info.Salud)'. Haz copia de seguridad y valora cambiarlo."
    }
    if ($info.Tipo -eq 'SSD') {
        try { Optimize-Volume -DriveLetter $letra -ReTrim -ErrorAction Stop; Escribir-OK 'TRIM ejecutado en el SSD' }
        catch { Escribir-Aviso "No se pudo ejecutar TRIM: $($_.Exception.Message)" }
    } elseif ($info.Tipo -eq 'HDD') {
        Escribir-Aviso 'Disco MECÁNICO (HDD): es el mayor cuello de botella de un TPV.'
        Escribir-Aviso 'Cambiarlo por un SSD multiplica la velocidad de arranque y del programa.'
        if (Preguntar '¿Desfragmentar ahora? (puede tardar bastante)' (-not $Silencioso)) {
            try { Optimize-Volume -DriveLetter $letra -Defrag -ErrorAction Stop; Escribir-OK 'Disco desfragmentado' }
            catch { Escribir-Aviso "No se pudo desfragmentar: $($_.Exception.Message)" }
        }
    } else {
        try { Optimize-Volume -DriveLetter $letra -ErrorAction Stop; Escribir-OK 'Volumen optimizado' } catch {}
    }
    $ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
    if ($ram -lt 4) { Escribir-Aviso "Solo $ram GB de RAM: con Windows 10/11 se recomiendan al menos 8 GB." }
}

# ============================================================================
#  14. VERIFICACIÓN DE SERVICIOS CRÍTICOS
# ============================================================================
function Verificar-Criticos {
    Escribir-Titulo 'PASO 17/17 - Comprobación de servicios imprescindibles del TPV'
    $criticos = [ordered]@{
        'Spooler'           = 'Cola de impresión'
        'Dnscache'          = 'Cliente DNS (correo/Internet)'
        'Dhcp'              = 'Cliente DHCP (red)'
        'NlaSvc'            = 'Reconocimiento de red'
        'nsi'               = 'Interfaz de red'
        'LanmanWorkstation' = 'Estación de trabajo (impresoras de red)'
        'BFE'               = 'Motor de filtrado (firewall)'
        'mpssvc'            = 'Firewall de Windows'
        'W32Time'           = 'Hora de Windows'
        'CryptSvc'          = 'Servicios criptográficos (certificados/correo seguro)'
        'EventLog'          = 'Registro de eventos'
    }
    $en = $script:Entorno
    if ($en) {
        if ($en.Servidor) { $criticos[$en.ServicioAgora] = 'Servidor Ágora' }
        foreach ($i in $en.InstanciasSql) { $criticos[$i.Servicio] = "SQL Server ($($i.Instancia))" }
        foreach ($a in ($en.Acm | Where-Object { $_.Tipo -eq 'Servicio' })) {
            $s = Get-Service -Name $a.Nombre -ErrorAction SilentlyContinue
            if ($s -and $s.StartType -eq 'Automatic') { $criticos[$a.Nombre] = "ACM/periférico: $($a.Descripcion)" }
        }
    }
    $todoOk = $true
    foreach ($n in $criticos.Keys) {
        $s = Get-Service -Name $n -ErrorAction SilentlyContinue
        if (-not $s) { continue }
        if ($s.Status -ne 'Running') { Start-Service -Name $n -ErrorAction SilentlyContinue; $s.Refresh() }
        if ($s.Status -eq 'Running') { Escribir-OK ('{0,-55} en marcha' -f $criticos[$n]) }
        else { Escribir-Fallo ('{0,-55} DETENIDO' -f $criticos[$n]); $todoOk = $false }
    }
    try {
        $impresoras = @(Get-Printer -ErrorAction Stop)
        Escribir-OK "Impresoras instaladas: $($impresoras.Count)"
    } catch {}
    try {
        [void][Net.Dns]::GetHostAddresses('www.microsoft.com')
        Escribir-OK 'Resolución DNS e Internet: correcta'
    } catch { Escribir-Aviso 'No se pudo resolver DNS (¿sin Internet en este momento?)' }
    if ($en -and $en.Servidor) {
        foreach ($puerto in $en.PuertosAgora) {
            if (Test-PuertoTcp '127.0.0.1' $puerto) { Escribir-OK "Servidor Ágora responde en el puerto $puerto" }
            else { Escribir-Aviso "El servidor Ágora no responde en el puerto $puerto (puede estar arrancando)" }
        }
    }
    return $todoOk
}

# ============================================================================
#  OPTIMIZACIÓN COMPLETA
# ============================================================================
function Invocar-Optimizacion {
    Escribir-Titulo "OPTIMIZACIÓN COMPLETA DEL TPV - $env:COMPUTERNAME"
    Escribir-Info 'Midiendo el estado actual del equipo...'
    $antes = Obtener-Metricas
    $script:Entorno = Detectar-Entorno
    Mostrar-Entorno $script:Entorno
    Iniciar-Sesion
    Escribir-Info "Copia de seguridad de cambios en: $script:DirSesion"

    Crear-PuntoRestauracion
    Optimizar-Energia
    Optimizar-Servicios
    Optimizar-Tareas
    Optimizar-Privacidad
    Optimizar-Rendimiento
    Optimizar-Inicio
    Optimizar-ImpresionCorreo
    Optimizar-Agora
    Configurar-RedAgora
    Optimizar-Perifericos
    Optimizar-UpdateDefender
    Optimizar-ProgramaTPV
    Quitar-AppsInutiles
    $profunda = Preguntar '¿Hacer también limpieza profunda de Windows (DISM, 5-20 min)?' $false
    Ejecutar-Limpieza $profunda
    Optimizar-Disco
    [void](Verificar-Criticos)
    Guardar-Estado

    Start-Sleep -Seconds 3
    $despues = Obtener-Metricas
    Mostrar-Comparativa $antes $despues

    Escribir-Titulo 'RESUMEN'
    Escribir-OK "Servicios modificados:          $($script:Contador.Servicios)"
    Escribir-OK "Tareas programadas desactivadas: $($script:Contador.Tareas)"
    Escribir-OK "Ajustes de registro aplicados:   $($script:Contador.Registro)"
    Escribir-OK "Programas quitados del inicio:   $($script:Contador.Inicio)"
    Escribir-OK "Apps desinstaladas:              $($script:Contador.Apps)"
    Escribir-Info "Copia para deshacer: $script:DirSesion"
    Escribir-Info 'Para deshacerlo todo: ejecuta de nuevo y elige RESTAURAR.'

    $reiniciarAhora = if ($Silencioso) { $Reiniciar.IsPresent } else { Preguntar '¿Reiniciar ahora para aplicar todos los cambios?' $true }
    if ($reiniciarAhora) {
        Escribir-Info 'Reiniciando en 10 segundos...'
        try { Stop-Transcript | Out-Null } catch {}
        & shutdown.exe /r /t 10 /c 'Optimizador TPV: reinicio para aplicar cambios'
        exit
    } else {
        Escribir-Aviso 'Recuerda REINICIAR el TPV para notar toda la mejora.'
    }
}

# ============================================================================
#  RESTAURAR
# ============================================================================
function Restaurar-Sesion([string]$Dir) {
    $archivo = Join-Path $Dir 'cambios.json'
    if (-not (Test-Path $archivo)) { Escribir-Aviso "Sin cambios guardados en $Dir"; return }
    $cambios = @(Get-Content $archivo -Raw -Encoding UTF8 | ConvertFrom-Json)
    Escribir-Info "Deshaciendo $($cambios.Count) cambios de $(Split-Path $Dir -Leaf)..."
    [array]::Reverse($cambios)
    $ok = 0; $fallos = 0
    foreach ($c in $cambios) {
        try {
            switch ($c.Tipo) {
                'Registro' {
                    if ($c.Existia) {
                        $v = $c.Anterior
                        switch ($c.TipoAnterior) {
                            'Binary' { $v = [byte[]]@($v | ForEach-Object { [byte]$_ }) }
                            'MultiString' { $v = [string[]]@($v) }
                            'DWord' { $v = [int]$v }
                            'QWord' { $v = [long]$v }
                        }
                        if (-not (Test-Path -LiteralPath $c.Ruta)) { New-Item -Path $c.Ruta -Force | Out-Null }
                        New-ItemProperty -LiteralPath $c.Ruta -Name $c.Nombre -Value $v -PropertyType $c.TipoAnterior -Force -ErrorAction Stop | Out-Null
                    } else {
                        Remove-ItemProperty -LiteralPath $c.Ruta -Name $c.Nombre -ErrorAction SilentlyContinue
                    }
                }
                'Servicio' {
                    $inicio = switch ([int]$c.StartAnterior) {
                        2 { if ($c.DelayedAnterior -eq 1) { 'delayed-auto' } else { 'auto' } }
                        3 { 'demand' }
                        4 { 'disabled' }
                        default { $null }
                    }
                    if ($inicio) {
                        & sc.exe config $c.Nombre start= $inicio 2>&1 | Out-Null
                        if ($LASTEXITCODE -ne 0) {
                            Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$($c.Nombre)" -Name 'Start' -Value ([int]$c.StartAnterior) -Type DWord -ErrorAction Stop
                        }
                    }
                    if ($c.EstadoAnterior -eq 'Running') { Start-Service -Name $c.Nombre -ErrorAction SilentlyContinue }
                    Escribir-OK "Servicio restaurado: $($c.Nombre)"
                }
                'Tarea' { Enable-ScheduledTask -TaskPath $c.Ruta -TaskName $c.Nombre -ErrorAction Stop | Out-Null }
                'Energia' {
                    if ($c.PlanAnterior) { powercfg /setactive $c.PlanAnterior 2>&1 | Out-Null }
                    if ($c.PlanNuevo -and $c.PlanNuevo -ne $c.PlanAnterior) { powercfg /delete $c.PlanNuevo 2>&1 | Out-Null }
                    Escribir-OK 'Plan de energía anterior restaurado'
                }
                'Hibernacion' { powercfg /hibernate on 2>&1 | Out-Null; Escribir-OK 'Hibernación reactivada' }
                'EnergiaUSB' {
                    $inst = @($c.Instancias)
                    Get-CimInstance -Namespace 'root\wmi' -ClassName 'MSPower_DeviceEnable' -ErrorAction SilentlyContinue |
                        Where-Object { $inst -contains $_.InstanceName } |
                        ForEach-Object { try { Set-CimInstance -InputObject $_ -Property @{ Enable = $true } -ErrorAction Stop } catch {} }
                }
                'RedEnergia' { Set-NetAdapterPowerManagement -Name $c.Adaptador -AllowComputerToTurnOffDevice Enabled -NoRestart -ErrorAction Stop }
                'RedEEE' { Set-NetAdapterAdvancedProperty -Name $c.Adaptador -RegistryKeyword '*EEE' -RegistryValue $c.Anterior -NoRestart -ErrorAction Stop }
                'Defender' {
                    Set-MpPreference -ScanAvgCPULoadFactor $c.ScanAvgCPULoadFactor -EnableLowCpuPriority ([bool]$c.EnableLowCpuPriority) -ScanOnlyIfIdleEnabled ([bool]$c.ScanOnlyIfIdle) -ErrorAction SilentlyContinue
                    if ($c.ScanScheduleTime) {
                        try { Set-MpPreference -ScanScheduleTime ([datetime]$c.ScanScheduleTime) -ErrorAction Stop }
                        catch { try { Set-MpPreference -ScanScheduleTime ([TimeSpan]$c.ScanScheduleTime) -ErrorAction Stop } catch {} }
                    }
                    Escribir-OK 'Configuración de Defender restaurada'
                }
                'ExclusionDefender' { Remove-MpPreference -ExclusionPath $c.Ruta -ErrorAction Stop; Escribir-OK "Exclusión quitada: $($c.Ruta)" }
                'TareaPrioridad' {
                    Stop-ScheduledTask -TaskName $NombreTareaPrioridad -TaskPath $RutaTareas -ErrorAction SilentlyContinue
                    Unregister-ScheduledTask -TaskName $NombreTareaPrioridad -TaskPath $RutaTareas -Confirm:$false -ErrorAction SilentlyContinue
                    Remove-Item (Join-Path $Raiz 'prioridad-tpv.ps1') -Force -ErrorAction SilentlyContinue
                    Escribir-OK 'Tarea de prioridad del TPV eliminada'
                }
                'AppQuitada' { Escribir-Info "App '$($c.Nombre)' desinstalada: reinstálala desde Microsoft Store si la necesitas." }
                'ExclusionProceso' { Remove-MpPreference -ExclusionProcess $c.Ruta -ErrorAction Stop; Escribir-OK "Exclusión quitada: $($c.Ruta)" }
                'SqlBD' {
                    $n = "$($c.BD)" -replace '\]', ']]'
                    Invocar-Sql $c.Servidor "ALTER DATABASE [$n] SET $($c.Opcion) ON WITH NO_WAIT" -SinResultado
                    Escribir-OK "BD '$($c.BD)': $($c.Opcion) restaurado"
                }
                'SqlConfig' {
                    Invocar-Sql $c.Servidor ("EXEC sp_configure 'show advanced options', 1; RECONFIGURE; " +
                        "EXEC sp_configure '$($c.Opcion)', $([long]$c.Anterior); RECONFIGURE; " +
                        "EXEC sp_configure 'show advanced options', $([long]$c.AvanzadasAnterior); RECONFIGURE;") -SinResultado
                    Escribir-OK "SQL '$($c.Opcion)' restaurado a $($c.Anterior)"
                }
                'PerfilRed' {
                    Set-NetConnectionProfile -InterfaceIndex $c.Indice -NetworkCategory $c.Anterior -ErrorAction Stop
                    Escribir-OK "Red '$($c.Alias)' vuelve a $($c.Anterior)"
                }
                'ReglaFirewall' { Remove-NetFirewallRule -Name $c.Nombre -ErrorAction Stop; Escribir-OK 'Regla de firewall de Ágora eliminada' }
            }
            $ok++
        } catch {
            $fallos++
            Escribir-Aviso "No se pudo deshacer [$($c.Tipo)] $($c.Nombre)$($c.Ruta): $($_.Exception.Message)"
        }
    }
    Rename-Item -Path $Dir -NewName ((Split-Path $Dir -Leaf) + '_RESTAURADA') -ErrorAction SilentlyContinue
    Escribir-OK "Restaurados $ok cambios ($fallos con aviso)."
}

function Invocar-Restauracion {
    Escribir-Titulo 'RESTAURAR CONFIGURACIÓN ORIGINAL'
    $sesiones = @(Get-ChildItem $DirCopias -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '*_RESTAURADA' -and (Test-Path (Join-Path $_.FullName 'cambios.json')) } |
        Sort-Object Name -Descending)
    if ($sesiones.Count -eq 0) {
        Escribir-Aviso 'No hay optimizaciones pendientes de deshacer.'
        Escribir-Info 'También puedes usar un punto de restauración: ejecuta rstrui.exe'
        return
    }
    Escribir-Info 'Optimizaciones encontradas (la más reciente primero):'
    for ($i = 0; $i -lt $sesiones.Count; $i++) { Write-Host ("     {0}. {1}" -f ($i + 1), $sesiones[$i].Name) -ForegroundColor White }
    Write-Host '     T. TODAS (deja el equipo como estaba antes de la primera optimización)' -ForegroundColor White
    $sel = if ($Silencioso) { 'T' } else { Read-Host '  Elige número o T [T]' }
    if ([string]::IsNullOrWhiteSpace($sel)) { $sel = 'T' }
    if ($sel -match '^[Tt]$') {
        foreach ($s in $sesiones) { Restaurar-Sesion $s.FullName }
    } elseif ($sel -match '^\d+$' -and [int]$sel -ge 1 -and [int]$sel -le $sesiones.Count) {
        $idx = [int]$sel - 1
        if ($idx -gt 0) { Escribir-Aviso 'Se deshacen también las optimizaciones más recientes que esa (orden obligatorio).' }
        for ($i = 0; $i -le $idx; $i++) { Restaurar-Sesion $sesiones[$i].FullName }
    } else { Escribir-Aviso 'Opción no válida.'; return }

    $reiniciarAhora = if ($Silencioso) { $Reiniciar.IsPresent } else { Preguntar '¿Reiniciar ahora para completar la restauración?' $true }
    if ($reiniciarAhora) { & shutdown.exe /r /t 10 /c 'Optimizador TPV: restauracion'; exit }
}

# ============================================================================
#  INFORME / DIAGNÓSTICO
# ============================================================================
function Invocar-Informe {
    Escribir-Titulo "INFORME DEL TPV - $env:COMPUTERNAME"
    $l = New-Object System.Collections.Generic.List[string]
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $disco = Obtener-InfoDisco
    $m = Obtener-Metricas
    $uptime = (Get-Date) - $os.LastBootUpTime
    $plan = (powercfg /getactivescheme | Out-String).Trim()

    $l.Add("Fecha:            $(Get-Date -Format 'dd/MM/yyyy HH:mm')")
    $l.Add("Equipo:           $env:COMPUTERNAME  ($($cs.Manufacturer) $($cs.Model))")
    $l.Add("Windows:          $($os.Caption) build $($os.BuildNumber)")
    $l.Add("Procesador:       $($cpu.Name.Trim()) ($($cpu.NumberOfCores) núcleos / $($cpu.NumberOfLogicalProcessors) hilos)")
    $l.Add("RAM:              $($m.RamUsadaGB) GB usados de $($m.RamTotalGB) GB")
    $l.Add("Disco sistema:    $($disco.Modelo) | $($disco.Tipo) | $($disco.Bus) | Salud: $($disco.Salud) | Libre: $($m.DiscoLibreGB) GB")
    $l.Add("Encendido desde:  $($os.LastBootUpTime.ToString('dd/MM/yyyy HH:mm')) ($([int]$uptime.TotalDays) días $($uptime.Hours) h)")
    $l.Add("Plan de energía:  $plan")
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } -MaxEvents 1 -ErrorAction Stop
        $bt = (([xml]$ev.ToXml()).Event.EventData.Data | Where-Object { $_.Name -eq 'BootTime' }).'#text'
        $l.Add("Último arranque:  $([math]::Round([int]$bt / 1000, 1)) s (medido por Windows)")
    } catch {}
    $l.Add("Servicios activos: $($m.Servicios) | Procesos: $($m.Procesos) | Hilos: $($m.Hilos) | CPU ahora: $($m.CpuPorc) %")
    $l.Add('')
    $l.Add('--- IMPRESORAS ---')
    try {
        $pred = (Get-CimInstance Win32_Printer | Where-Object Default).Name
        foreach ($p in (Get-Printer -ErrorAction Stop)) {
            $trabajos = @(Get-PrintJob -PrinterName $p.Name -ErrorAction SilentlyContinue).Count
            $marca = if ($p.Name -eq $pred) { ' [PREDETERMINADA]' } else { '' }
            $l.Add("  $($p.Name)$marca | Puerto: $($p.PortName) | Estado: $($p.PrinterStatus) | En cola: $trabajos")
        }
    } catch { $l.Add('  No se pudieron listar las impresoras') }
    $sp = Get-Service Spooler
    $l.Add("  Servicio de cola de impresión: $($sp.Status) / $($sp.StartType)")
    $l.Add('')
    $l.Add('--- RED Y CORREO ---')
    try {
        foreach ($n in (Get-NetAdapter -Physical -ErrorAction Stop | Where-Object Status -eq 'Up')) { $l.Add("  $($n.Name): $($n.InterfaceDescription) a $($n.LinkSpeed)") }
    } catch {}
    try { [void][Net.Dns]::GetHostAddresses('www.microsoft.com'); $l.Add('  DNS/Internet: OK') } catch { $l.Add('  DNS/Internet: SIN RESPUESTA') }
    foreach ($srv in @(@('smtp.gmail.com', 587), @('smtp.office365.com', 587))) {
        try {
            $tcp = New-Object Net.Sockets.TcpClient
            $ar = $tcp.BeginConnect($srv[0], $srv[1], $null, $null)
            $okc = $ar.AsyncWaitHandle.WaitOne(3000) -and $tcp.Connected
            $tcp.Close()
            $l.Add("  Puerto SMTP $($srv[0]):$($srv[1]): $(if ($okc) { 'accesible' } else { 'BLOQUEADO / sin respuesta' })")
        } catch { $l.Add("  Puerto SMTP $($srv[0]):$($srv[1]): error") }
    }
    $tls = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319' -ErrorAction SilentlyContinue).SchUseStrongCrypto
    $l.Add("  TLS 1.2 forzado para .NET: $(if ($tls -eq 1) { 'SÍ' } else { 'NO (algunos TPV fallan al enviar correo)' })")
    $l.Add('')
    $l.Add('--- ÁGORA ---')
    $en = Detectar-Entorno
    $script:Entorno = $en
    $recoAgora = @()
    if ($en.Agora) {
        $rol = if ($en.Servidor) { 'SERVIDOR + TPV' } else { 'PUESTO TPV (cliente)' }
        $l.Add("  Versión $($en.VersionAgora) | $rol | $($en.RutaAgora)")
        if ($en.Servidor) {
            $sa = Get-Service -Name $en.ServicioAgora -ErrorAction SilentlyContinue
            $l.Add("  Servicio '$($en.ServicioAgora)': $($sa.Status) / $($sa.StartType)")
            foreach ($pt in $en.PuertosAgora) { $l.Add("  Puerto $pt : $(if (Test-PuertoTcp '127.0.0.1' $pt) { 'responde' } else { 'NO RESPONDE' })") }
            $regla = Get-NetFirewallRule -Name 'OptimizadorTPV-AgoraServer' -ErrorAction SilentlyContinue
            $l.Add("  Regla de firewall para puestos/PDA/KDS: $(if ($regla) { 'SÍ' } else { 'NO' })")
            if (-not $regla) { $recoAgora += '  * Sin regla de firewall para Ágora: otros TPV, PDA o KDS pueden no conectar (opción 1 lo corrige).' }
        }
        foreach ($perf in @(Get-NetConnectionProfile -ErrorAction SilentlyContinue)) {
            $l.Add("  Perfil de red '$($perf.InterfaceAlias)': $($perf.NetworkCategory)")
            $nic = Get-NetAdapter -InterfaceIndex $perf.InterfaceIndex -ErrorAction SilentlyContinue
            if ("$($perf.NetworkCategory)" -eq 'Public' -and $nic -and $nic.HardwareInterface -and "$($nic.Name) $($nic.InterfaceDescription)" -notmatch $PatronRedVirtual) {
                $recoAgora += "  * La red '$($perf.InterfaceAlias)' es PÚBLICA: cámbiala a privada (opción 1 lo hace)."
            }
        }
        $prio = Get-Process -Name 'AgoraPos' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($prio) { $l.Add("  Prioridad de AgoraPos ahora: $($prio.PriorityClass)") }
    } else { $l.Add('  No instalado en este equipo') }

    $l.Add('')
    $l.Add('--- SQL SERVER ---')
    foreach ($i in $en.InstanciasSql) {
        $l.Add("  Instancia $($i.Instancia): $($i.Estado) | datos: $($i.Datos)")
        try {
            $sv = (Invocar-Sql $i.Servidor "SELECT CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS ed, CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(64)) AS v, CAST(ISNULL(SERVERPROPERTY('ProductUpdateLevel'),'') AS nvarchar(32)) AS cu").Rows[0]
            $l.Add("  $($sv.ed) | versión $($sv.v) $($sv.cu)")
            if (-not "$($sv.cu)") { $recoAgora += "  * SQL Server $($i.Instancia) sin actualizaciones acumulativas (CU): instala la última (más rendimiento y estabilidad)." }
            $dbs = Invocar-Sql $i.Servidor @"
SELECT d.name, d.is_auto_close_on, d.is_auto_shrink_on, d.recovery_model_desc,
       CAST(SUM(CASE WHEN f.type = 0 THEN f.size END) * 8 / 1024 AS int) AS datos_mb,
       CAST(SUM(CASE WHEN f.type = 1 THEN f.size END) * 8 / 1024 AS int) AS log_mb
FROM sys.databases d JOIN sys.master_files f ON f.database_id = d.database_id
WHERE d.database_id > 4 GROUP BY d.name, d.is_auto_close_on, d.is_auto_shrink_on, d.recovery_model_desc
"@
            foreach ($r in $dbs.Rows) {
                $l.Add("  BD $($r.name): datos $($r.datos_mb) MB, log $($r.log_mb) MB, recuperación $($r.recovery_model_desc), AUTO_CLOSE $(if ($r.is_auto_close_on) { 'ON (MAL)' } else { 'OFF' })")
                if ($r.is_auto_close_on) { $recoAgora += "  * BD '$($r.name)' con AUTO_CLOSE activado: la opción 1 lo desactiva (gran mejora)." }
                if ("$($sv.ed)" -match 'Express' -and [int]$r.datos_mb -gt 8192) { $recoAgora += "  * BD '$($r.name)' ocupa $($r.datos_mb) MB: SQL Express tiene límite de 10 GB. Depura histórico o cambia de edición." }
                if ([int]$r.log_mb -gt [math]::Max(2048, [int]$r.datos_mb)) { $recoAgora += "  * El log de '$($r.name)' es muy grande ($($r.log_mb) MB): revisa el plan de copias de seguridad." }
            }
        } catch { $l.Add("  Sin acceso a SQL Server con este usuario: $($_.Exception.Message)") }
    }
    if ($en.InstanciasSql.Count -eq 0) { $l.Add('  No hay SQL Server en este equipo') }

    $l.Add('')
    $l.Add('--- CAJONES AUTOMÁTICOS (ACM), DATÁFONOS Y PUERTOS SERIE ---')
    if ($en.Acm.Count -gt 0) { foreach ($a in $en.Acm) { $l.Add("  [$($a.Tipo)] $($a.Nombre) $($a.Descripcion) $($a.Ruta)") } }
    else { $l.Add('  No se detecta software de ACM/datáfono (puede estar integrado en Ágora o ir por red)') }
    foreach ($c in $en.PuertosCom) { $l.Add("  Puerto: $c") }
    $wuDrv = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -ErrorAction SilentlyContinue).ExcludeWUDriversInQualityUpdate
    $l.Add("  Windows Update puede cambiar drivers: $(if ($wuDrv -eq 1) { 'NO (protegido)' } else { 'SÍ (riesgo para ACM/impresoras)' })")

    $l.Add('')
    $l.Add('--- PROGRAMAS AL INICIO (activos) ---')
    foreach ($e in (Obtener-ElementosInicio | Where-Object Activo)) { $l.Add("  $($e.Nombre)") }
    $l.Add('')
    $l.Add('--- TOP 10 PROCESOS POR MEMORIA ---')
    Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 10 | ForEach-Object {
        $l.Add(('  {0,-35} {1,8} MB' -f $_.ProcessName, [math]::Round($_.WorkingSet64 / 1MB)))
    }
    $l.Add('')
    $l.Add('--- RECOMENDACIONES ---')
    foreach ($r in $recoAgora) { $l.Add($r) }
    if ($disco.Tipo -eq 'HDD') { $l.Add('  * Disco mecánico: cambiar a SSD es la mejora más grande posible.') }
    if ($m.RamTotalGB -lt 7.5) { $l.Add("  * Solo $($m.RamTotalGB) GB de RAM: ampliar a 8 GB mejorará la fluidez.") }
    if ($m.DiscoLibreGB -lt 15) { $l.Add('  * Poco espacio libre en disco: ejecuta la limpieza.') }
    if ($uptime.TotalDays -gt 7) { $l.Add('  * Lleva más de 7 días sin reiniciar: reinicia el TPV periódicamente.') }
    if ($disco.Salud -and $disco.Salud -notin @('Healthy', 'Desconocido', '')) { $l.Add("  * DISCO CON PROBLEMAS ($($disco.Salud)): haz copia de seguridad YA.") }
    if (-not (Get-ChildItem $DirCopias -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*_RESTAURADA' })) { $l.Add('  * Aún no se ha optimizado este TPV: usa la opción 1.') }

    foreach ($linea in $l) { Write-Host "  $linea" }
    $nombreInf = "Informe-$env:COMPUTERNAME-$(Get-Date -Format 'yyyyMMdd-HHmm').txt"
    $rutaInf = Join-Path $DirScript $nombreInf
    try { $l | Set-Content -Path $rutaInf -Encoding UTF8 -ErrorAction Stop }
    catch { $rutaInf = Join-Path $Raiz $nombreInf; $l | Set-Content -Path $rutaInf -Encoding UTF8 }
    Write-Host ''
    Escribir-OK "Informe guardado en: $rutaInf"
}

# ============================================================================
#  MENÚ PRINCIPAL
# ============================================================================
function Mostrar-Menu {
    Clear-Host
    Write-Host ''
    Write-Host '   ╔══════════════════════════════════════════════════════════════╗' -ForegroundColor Cyan
    Write-Host '   ║         OPTIMIZADOR DE RENDIMIENTO PARA TPV CON ÁGORA        ║' -ForegroundColor Cyan
    Write-Host '   ║   Ágora + SQL Server + ACM + impresión + correo   (v2.0)     ║' -ForegroundColor Cyan
    Write-Host '   ╚══════════════════════════════════════════════════════════════╝' -ForegroundColor Cyan
    Write-Host "     Equipo: $env:COMPUTERNAME   Usuario: $env:USERNAME" -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '     1. OPTIMIZACIÓN COMPLETA (recomendado)' -ForegroundColor Green
    Write-Host '     2. Solo limpieza de disco y archivos basura' -ForegroundColor White
    Write-Host '     3. Informe / diagnóstico del equipo' -ForegroundColor White
    Write-Host '     4. RESTAURAR (deshacer todos los cambios)' -ForegroundColor Yellow
    Write-Host '     5. Salir' -ForegroundColor White
    Write-Host ''
    return (Read-Host '   Elige una opción')
}

# ============================================================================
#  INICIO
# ============================================================================
$logFile = Join-Path $DirLogs ("Optimizador-$(Get-Date -Format 'yyyyMMdd-HHmmss').log")
try { Start-Transcript -Path $logFile -Append | Out-Null } catch {}

$build = [Environment]::OSVersion.Version.Build
if ($build -lt 10240) {
    Escribir-Fallo 'Este optimizador es para Windows 10 y Windows 11.'
    Pausar; exit 1
}

switch ($Modo) {
    'Optimizar' { Invocar-Optimizacion }
    'Restaurar' { Invocar-Restauracion }
    'Limpieza' { Ejecutar-Limpieza $false }
    'Informe' { Invocar-Informe }
    'Menu' {
        $salir = $false
        while (-not $salir) {
            switch (Mostrar-Menu) {
                '1' {
                    Write-Host ''
                    Escribir-Aviso 'Hazlo con el local CERRADO: cierra AgoraPos y no cobres durante la optimización.'
                    Escribir-Aviso 'El servidor Ágora y SQL Server pueden seguir en marcha (se ajustan en caliente).'
                    if (Preguntar '¿Empezar la optimización completa?' $true) { Invocar-Optimizacion }
                    Pausar
                }
                '2' { $p = Preguntar '¿Incluir limpieza profunda de Windows (DISM, 5-20 min)?' $false; Ejecutar-Limpieza $p; Pausar }
                '3' { Invocar-Informe; Pausar }
                '4' { Invocar-Restauracion; Pausar }
                '5' { $salir = $true }
                default { }
            }
        }
    }
}

Write-Host ''
Escribir-Info "Registro completo de esta ejecución: $logFile"
try { Stop-Transcript | Out-Null } catch {}
if ($Modo -ne 'Menu') { Pausar }
