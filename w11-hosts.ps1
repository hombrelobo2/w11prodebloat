<#
=====================================================================
  W11 Pro Debloat - ESCUDO DE RED
  Complemento de w11-debloat.ps1 para cortar telemetría, rastreo e IA
  a nivel de red. Capas:
    1. Archivo hosts con listas mantenidas (HaGeZi / StevenBlack) +
       telemetría de Windows/Office + IA + telemetría de apps, en
       formato comprimido (9 dominios por línea) para no ralentizar
       el cliente DNS de Windows.
    2. DNS cifrado (DoH) con un resolvedor que también filtra, sin
       volver a DNS en claro, y navegadores obligados a usarlo.
    3. Políticas oficiales para apagar telemetría e IA de Office,
       Chrome, Brave, Firefox, Edge, Adobe Reader y .NET/PowerShell.
    4. Firewall: cortar Internet a cualquier programa.
  Se autoactualiza y puede actualizar las listas cada semana.

  Repositorio: https://github.com/hombrelobo2/w11prodebloat
  Parámetros: -Auto (regenera el hosts con la config guardada, sin preguntas)
              -NoUpdate (no busca versión nueva del script)
=====================================================================
#>
[CmdletBinding()]
param(
    [switch]$Auto,
    [switch]$NoUpdate
)

$ScriptVersion = '1.0.1'
$RepoRaw       = 'https://raw.githubusercontent.com/hombrelobo2/w11prodebloat/main'
$UpdateUrl     = "$RepoRaw/w11-hosts.ps1"

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'
$Root        = Join-Path $env:ProgramData 'W11Debloat'
$Base        = Join-Path $Root 'hosts'
$CacheDir    = Join-Path $Base 'cache'
$BackupDir   = Join-Path $Base 'backups'
$ConfigFile  = Join-Path $Base 'config.json'
$BlockFile   = Join-Path $Base 'bloquear.txt'
$AllowFile   = Join-Path $Base 'permitir.txt'
$OrigBackup  = Join-Path $Base 'hosts.original'
$InstalledScript = Join-Path $Root 'w11-hosts.ps1'
$HostsPath   = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$TaskName    = 'W11Debloat-ListasHosts'
$FwGroup     = 'W11 Pro Debloat'
$MarkBegin   = '# >>> W11PRODEBLOAT - no edites entre estas marcas (usa bloquear.txt / permitir.txt)'
$MarkEnd     = '# <<< W11PRODEBLOAT'

try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
foreach ($d in $Root, $Base, $CacheDir, $BackupDir) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

function Write-Info($m) { Write-Host "  [*] $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "  [+] $m" -ForegroundColor Green }
function Write-Warn2($m){ Write-Host "  [!] $m" -ForegroundColor Yellow }
function Write-Err($m)  { Write-Host "  [x] $m" -ForegroundColor Red }
function Pause-Key      { if (-not $Auto) { Write-Host ''; Read-Host '  Pulsa Enter para continuar' | Out-Null } }
function Ask-YesNo($q)  { return ((Read-Host "  $q (S/N)").Trim().ToUpper() -eq 'S') }

function Save-Utf8Bom([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($true)))
}
function Get-WebText([string]$Url) {
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add('User-Agent', 'W11ProDebloat')
    $sep = '?'; if ($Url.Contains('?')) { $sep = '&' }
    $bytes = $wc.DownloadData($Url + $sep + 't=' + [DateTime]::UtcNow.Ticks)
    $text = [Text.Encoding]::UTF8.GetString($bytes)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    return $text
}
function Get-ArgString {
    $a = @(); if ($Auto) { $a += '-Auto' }; if ($NoUpdate) { $a += '-NoUpdate' }
    return ($a -join ' ')
}
function Set-Reg {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    try {
        if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force -ErrorAction Stop | Out-Null }
        New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
    } catch { Write-Verbose "No se pudo escribir $Path\$Name : $_" }
}

# ------------------------------------------------------------------
#  PS 5.1, ejecución desde irm|iex y elevación
# ------------------------------------------------------------------
if ($PSVersionTable.PSEdition -eq 'Core' -and $PSCommandPath) {
    Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $(Get-ArgString)"
    exit
}
if (-not $PSCommandPath) {
    try {
        Save-Utf8Bom $InstalledScript (Get-WebText $UpdateUrl)
        Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$InstalledScript`" -NoUpdate $(Get-ArgString)"
    } catch { Write-Err "No se pudo descargar el script: $_" }
    return
}
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    try { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $(Get-ArgString)" }
    catch { Write-Err 'Hace falta ejecutar como administrador.'; Start-Sleep 3 }
    exit
}

function Update-Self {
    if ($NoUpdate) { return }
    Write-Info "Buscando actualizaciones (versión local $ScriptVersion)..."
    try {
        $remote = Get-WebText $UpdateUrl
        if ($remote -notmatch "(?m)^\`$ScriptVersion\s*=\s*'([0-9\.]+)'") { return }
        $rv = [version]$Matches[1]
        if ($rv -le [version]$ScriptVersion) { Write-Ok 'El script está al día.'; return }
        $errs = $null
        [void][Management.Automation.Language.Parser]::ParseInput($remote, [ref]$null, [ref]$errs)
        if ($errs -and $errs.Count -gt 0) { Write-Warn2 'La versión remota tiene errores; no se actualiza.'; return }
        Copy-Item -LiteralPath $PSCommandPath -Destination "$PSCommandPath.bak" -Force
        Save-Utf8Bom $PSCommandPath $remote
        if ((Test-Path $InstalledScript) -and ($InstalledScript -ne $PSCommandPath)) { Save-Utf8Bom $InstalledScript $remote }
        Write-Ok "Actualizado a la versión $rv. Reiniciando..."
        # Relanzar en esta misma ventana (si algo falla, el error queda a la vista)
        $extra = @('-NoUpdate'); if ($Auto) { $extra += '-Auto' }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath @extra
        exit $LASTEXITCODE
    } catch { Write-Warn2 "No se pudo comprobar si hay actualizaciones ($($_.Exception.Message))." }
}

# ------------------------------------------------------------------
#  LISTAS
# ------------------------------------------------------------------
$Hagezi = 'https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists-legacy@latest/hosts'
$SBlack = 'https://raw.githubusercontent.com/StevenBlack/hosts/master'

# Lista general (se elige UNA)
$GeneralLists = @(
    [pscustomobject]@{ Key='hagezi-light'; Name='HaGeZi Light   (~80.000 dominios, casi nunca rompe nada)';       Url="$Hagezi/light.txt" }
    [pscustomobject]@{ Key='hagezi-multi'; Name='HaGeZi Normal  (~180.000, RECOMENDADA)';                         Url="$Hagezi/multi.txt" }
    [pscustomobject]@{ Key='hagezi-pro';   Name='HaGeZi Pro     (~230.000, agresiva: puede romper alguna web)';    Url="$Hagezi/pro.txt" }
    [pscustomobject]@{ Key='stevenblack';  Name='StevenBlack Unified (~79.000, la clásica)';                       Url="$SBlack/hosts" }
    [pscustomobject]@{ Key='none';         Name='Ninguna (solo las listas extra)';                                 Url=$null }
)
# Listas extra (se pueden combinar)
$ExtraLists = @(
    [pscustomobject]@{ Key='ms';       Name='Telemetría de Windows y Office (HaGeZi native.winoffice)'; Url="$Hagezi/native.winoffice.txt"; Default=$true }
    [pscustomobject]@{ Key='ia';       Name='Otras IA: Copilot web, Gemini, ChatGPT, Perplexity, Grok... (Claude se queda)'; Url="$RepoRaw/listas/ia.txt"; Default=$true }
    [pscustomobject]@{ Key='apps';     Name='Telemetría de apps (Office, VS Code, Firefox, NVIDIA...)'; Url="$RepoRaw/listas/telemetria-apps.txt"; Default=$true }
    [pscustomobject]@{ Key='social';   Name='Redes sociales (Facebook, Instagram, TikTok...)';          Url="$SBlack/alternates/social-only/hosts";   Default=$false }
    [pscustomobject]@{ Key='gambling'; Name='Apuestas';                                                 Url="$SBlack/alternates/gambling-only/hosts"; Default=$false }
    [pscustomobject]@{ Key='porn';     Name='Contenido adulto';                                         Url="$SBlack/alternates/porn-only/hosts";     Default=$false }
    [pscustomobject]@{ Key='fakenews'; Name='Webs de bulos (fake news)';                                Url="$SBlack/alternates/fakenews-only/hosts"; Default=$false }
)
$AllowListUrl = "$RepoRaw/listas/permitidos.txt"
$BuiltinAllow = @('claude.ai','claude.com','anthropic.com','claudeusercontent.com','github.com','githubusercontent.com','jsdelivr.net')

function Get-Config {
    $cfg = $null
    if (Test-Path $ConfigFile) { try { $cfg = Get-Content $ConfigFile -Raw | ConvertFrom-Json } catch {} }
    if (-not $cfg) { $cfg = New-Object psobject }
    $defaults = [ordered]@{
        General  = 'hagezi-multi'
        Extras   = @($ExtraLists | Where-Object Default | ForEach-Object Key)
        ReadOnly = $false
        Doh      = ''
    }
    foreach ($k in $defaults.Keys) {
        if ($null -eq $cfg.PSObject.Properties[$k]) { $cfg | Add-Member -NotePropertyName $k -NotePropertyValue $defaults[$k] -Force }
    }
    $cfg.Extras = @($cfg.Extras)
    return $cfg
}
function Save-Config($cfg) {
    $cfg | Add-Member -NotePropertyName Saved -NotePropertyValue (Get-Date).ToString('s') -Force
    $cfg | ConvertTo-Json | Set-Content -Path $ConfigFile -Encoding UTF8
}

function Initialize-UserLists {
    if (-not (Test-Path $BlockFile)) {
        Set-Content -Path $BlockFile -Encoding UTF8 -Value @(
            '# Tus dominios a BLOQUEAR, uno por línea. Ej:',
            '# ejemplo-que-me-espia.com',
            '# Después: menú > 1 > R (regenerar sin descargar)')
    }
    if (-not (Test-Path $AllowFile)) {
        Set-Content -Path $AllowFile -Encoding UTF8 -Value @(
            '# Dominios que NUNCA se bloquean (incluye sus subdominios), uno por línea. Ej:',
            '# mibanco.es',
            '# Después: menú > 1 > R (regenerar sin descargar)')
    }
}

# Descarga (o usa la caché si no hay red / -Offline)
function Get-ListText($key, $url, [switch]$Offline) {
    $cache = Join-Path $CacheDir "$key.txt"
    if (-not $Offline) {
        try {
            $t = Get-WebText $url
            if ($t.Length -gt 20) { [IO.File]::WriteAllText($cache, $t, (New-Object System.Text.UTF8Encoding($false))); return $t }
        } catch { Write-Warn2 "No se pudo descargar '$key' ($($_.Exception.Message)); uso la copia en caché." }
    }
    if (Test-Path $cache) { return [IO.File]::ReadAllText($cache) }
    Write-Warn2 "Sin datos para '$key'."
    return ''
}

$DomainRe = [regex]::new('^(?=.{1,253}$)([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)+[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$', 'Compiled')
$SkipNames = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($x in 'localhost','localhost.localdomain','local','broadcasthost','ip6-localhost','ip6-loopback','ip6-localnet','ip6-mcastprefix','ip6-allnodes','ip6-allrouters','ip6-allhosts','0.0.0.0','wpad') { [void]$SkipNames.Add($x) }
$IpTokens  = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($x in '0.0.0.0','127.0.0.1','::','::1','0','::0') { [void]$IpTokens.Add($x) }

function Add-Domains([string]$Text, $Set) {
    $n = 0
    foreach ($raw in $Text.Split("`n")) {
        $l = $raw.Trim()
        if ($l.Length -eq 0 -or $l[0] -eq '#' -or $l[0] -eq '!') { continue }
        $h = $l.IndexOf('#'); if ($h -ge 0) { $l = $l.Substring(0, $h).Trim() }
        $parts = $l.Split([char[]]@(' ', "`t"), [StringSplitOptions]::RemoveEmptyEntries)
        if ($parts.Count -eq 0) { continue }
        $start = 0
        if ($IpTokens.Contains($parts[0])) { $start = 1 } elseif ($parts.Count -gt 1) { continue }
        for ($i = $start; $i -lt $parts.Count; $i++) {
            $d = $parts[$i].ToLowerInvariant().TrimEnd('.')
            if ($SkipNames.Contains($d)) { continue }
            if ($DomainRe.IsMatch($d)) { if ($Set.Add($d)) { $n++ } }
        }
    }
    return $n
}

function Test-Allowed([string]$d, $Allow) {
    $p = $d
    while ($true) {
        if ($Allow.Contains($p)) { return $true }
        $i = $p.IndexOf('.')
        if ($i -lt 0) { return $false }
        $p = $p.Substring($i + 1)
    }
}

function Build-HostsBlock($cfg, [switch]$Offline) {
    Initialize-UserLists
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    $summary = @()
    $g = $GeneralLists | Where-Object { $_.Key -eq $cfg.General }
    if ($g -and $g.Url) {
        Write-Info "Lista general: $($g.Key)..."
        $n = Add-Domains (Get-ListText $g.Key $g.Url -Offline:$Offline) $set
        $summary += "$($g.Key)=$n"
    }
    foreach ($e in $ExtraLists) {
        if ($cfg.Extras -contains $e.Key) {
            Write-Info "Lista extra: $($e.Key)..."
            $n = Add-Domains (Get-ListText "extra-$($e.Key)" $e.Url -Offline:$Offline) $set
            $summary += "$($e.Key)=+$n"
        }
    }
    $n = Add-Domains ([IO.File]::ReadAllText($BlockFile)) $set
    if ($n) { $summary += "personal=+$n" }

    # Permitidos: integrados + lista del repo + los tuyos
    $allow = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($a in $BuiltinAllow) { [void]$allow.Add($a) }
    [void](Add-Domains (Get-ListText 'permitidos' $AllowListUrl -Offline:$Offline) $allow)
    [void](Add-Domains ([IO.File]::ReadAllText($AllowFile)) $allow)

    $final = New-Object 'System.Collections.Generic.List[string]'
    $removed = 0
    foreach ($d in $set) { if (Test-Allowed $d $allow) { $removed++ } else { $final.Add($d) } }
    $final.Sort([StringComparer]::Ordinal)

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine($MarkBegin)
    [void]$sb.AppendLine("# Generado: $(Get-Date -Format 'yyyy-MM-dd HH:mm')  |  Dominios: $($final.Count)  |  Permitidos quitados: $removed")
    [void]$sb.AppendLine("# Listas: $($summary -join ', ')")
    for ($i = 0; $i -lt $final.Count; $i += 9) {
        $cnt = [Math]::Min(9, $final.Count - $i)
        [void]$sb.AppendLine('0.0.0.0 ' + [string]::Join(' ', $final.GetRange($i, $cnt).ToArray()))
    }
    [void]$sb.Append($MarkEnd)
    return [pscustomobject]@{ Text = $sb.ToString(); Count = $final.Count; Removed = $removed }
}

function Get-HostsWithoutBlock {
    $txt = ''
    if (Test-Path $HostsPath) { $txt = [IO.File]::ReadAllText($HostsPath) }
    $pattern = '(?s)\r?\n?' + [regex]::Escape('# >>> W11PRODEBLOAT') + '.*?' + [regex]::Escape($MarkEnd) + '[^\n]*'
    return ([regex]::Replace($txt, $pattern, '')).TrimEnd()
}

function Write-HostsFile([string]$Content, [bool]$ReadOnly) {
    if (-not (Test-Path $OrigBackup) -and (Test-Path $HostsPath)) { Copy-Item $HostsPath $OrigBackup -Force }
    if (Test-Path $HostsPath) {
        Copy-Item $HostsPath (Join-Path $BackupDir ("hosts-{0:yyyyMMdd-HHmmss}" -f (Get-Date))) -Force
        Get-ChildItem $BackupDir -Filter 'hosts-*' | Sort-Object LastWriteTime -Descending | Select-Object -Skip 5 | Remove-Item -Force -ErrorAction SilentlyContinue
        $item = Get-Item $HostsPath -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReadOnly) { $item.Attributes = $item.Attributes -bxor [IO.FileAttributes]::ReadOnly }
    }
    $ok = $false
    for ($try = 1; $try -le 5 -and -not $ok; $try++) {
        try { [IO.File]::WriteAllText($HostsPath, $Content, [Text.Encoding]::ASCII); $ok = $true }
        catch { Start-Sleep -Milliseconds 800 }
    }
    if (-not $ok) { Write-Err 'No se pudo escribir el hosts (¿lo bloquea el antivirus?).'; return $false }
    if ($ReadOnly) { $it = Get-Item $HostsPath -Force; $it.Attributes = $it.Attributes -bor [IO.FileAttributes]::ReadOnly }
    & ipconfig.exe /flushdns | Out-Null
    return $true
}

function Invoke-ApplyHosts($cfg, [switch]$Offline) {
    $block = Build-HostsBlock $cfg -Offline:$Offline
    $rest  = Get-HostsWithoutBlock
    if (-not $rest) { $rest = '# Archivo hosts de Windows' }
    $content = $rest + "`r`n`r`n" + $block.Text + "`r`n"
    $content = $content -replace "(?<!\r)\n", "`r`n"
    if (Write-HostsFile $content ([bool]$cfg.ReadOnly)) {
        Write-Ok "hosts actualizado: $($block.Count) dominios bloqueados ($($block.Removed) excluidos por permitidos)."
        Test-DefenderHostsWarning
    }
}

function Test-DefenderHostsWarning {
    try {
        $st = Get-MpComputerStatus -ErrorAction Stop
        $excl = @((Get-MpPreference -ErrorAction Stop).ExclusionPath)
        if ($st.AMRunningMode -eq 'Normal' -and ($excl -notcontains $HostsPath)) {
            Write-Warn2 'Defender puede marcar el hosts como "HostsFileHijack" por bloquear dominios de Microsoft y deshacer parte del bloqueo.'
            Write-Warn2 'Si pasa, usa la opción 8 del menú (excluir el hosts de Defender).'
        }
    } catch {}
}

function Show-HostsMenu {
    $cfg = Get-Config
    while ($true) {
        Clear-Host
        Write-Host "`n  === BLOQUEO POR HOSTS ===`n" -ForegroundColor Magenta
        Write-Host '  Lista general (elige una):' -ForegroundColor DarkCyan
        $i = 1
        foreach ($g in $GeneralLists) {
            $m = ' '; if ($cfg.General -eq $g.Key) { $m = 'o' }
            Write-Host ("  {0,2}. ({1}) {2}" -f $i, $m, $g.Name); $i++
        }
        Write-Host "`n  Listas extra:" -ForegroundColor DarkCyan
        foreach ($e in $ExtraLists) {
            $m = ' '; if ($cfg.Extras -contains $e.Key) { $m = 'X' }
            Write-Host ("  {0,2}. [{1}] {2}" -f $i, $m, $e.Name); $i++
        }
        $ro = 'no'; if ($cfg.ReadOnly) { $ro = 'sí' }
        Write-Host ("`n  {0,2}. Hosts en solo lectura (dificulta que otro programa lo cambie): {1}" -f $i, $ro)
        Write-Host "`n  A = APLICAR (descarga listas)   R = regenerar sin descargar   0 = volver"
        $r = (Read-Host "`n  Opción").Trim().ToUpper()
        if ($r -eq '0') { return }
        if ($r -eq 'A' -or $r -eq 'R') {
            Save-Config $cfg
            Invoke-ApplyHosts $cfg -Offline:($r -eq 'R')
            Pause-Key; return
        }
        if ($r -match '^\d+$') {
            $n = [int]$r
            if ($n -ge 1 -and $n -le $GeneralLists.Count) { $cfg.General = $GeneralLists[$n - 1].Key }
            elseif ($n -le $GeneralLists.Count + $ExtraLists.Count) {
                $k = $ExtraLists[$n - $GeneralLists.Count - 1].Key
                if ($cfg.Extras -contains $k) { $cfg.Extras = @($cfg.Extras | Where-Object { $_ -ne $k }) }
                else { $cfg.Extras = @($cfg.Extras) + $k }
            }
            elseif ($n -eq $GeneralLists.Count + $ExtraLists.Count + 1) { $cfg.ReadOnly = -not $cfg.ReadOnly }
        }
    }
}

function Show-CheckDomain {
    Clear-Host
    Write-Host "`n  === COMPROBAR / DESBLOQUEAR UN DOMINIO ===`n" -ForegroundColor Magenta
    Write-Host '  Útil cuando una web o programa deja de funcionar.'
    $d = (Read-Host "`n  Dominio (ej: tracking.ejemplo.com)").Trim().ToLowerInvariant()
    $d = $d -replace '^https?://', '' -replace '/.*$', ''
    if (-not $d) { return }
    $hosts = ''; if (Test-Path $HostsPath) { $hosts = [IO.File]::ReadAllText($HostsPath) }
    $hit = [regex]::IsMatch($hosts, '(?m)^\s*(0\.0\.0\.0|127\.0\.0\.1)\s.*(?<=\s)' + [regex]::Escape($d) + '(\s|$)')
    if ($hit) {
        Write-Warn2 "$d ESTÁ bloqueado."
        if (Ask-YesNo "¿Añadirlo a permitidos y regenerar ahora?") {
            Add-Content -Path $AllowFile -Value $d -Encoding UTF8
            Invoke-ApplyHosts (Get-Config) -Offline
        }
    } else {
        Write-Ok "$d no está en el hosts."
        Write-Host '  Si aun así no carga, puede bloquearlo el DNS cifrado (opción 4) o el firewall (opción 6).'
        if (Ask-YesNo "¿Quieres BLOQUEARLO?") {
            Add-Content -Path $BlockFile -Value $d -Encoding UTF8
            Invoke-ApplyHosts (Get-Config) -Offline
        }
    }
    Pause-Key
}

function Edit-UserLists {
    Initialize-UserLists
    Clear-Host
    Write-Host "`n  === MIS LISTAS ===`n" -ForegroundColor Magenta
    Write-Host '  1. Editar dominios a BLOQUEAR'
    Write-Host '  2. Editar dominios PERMITIDOS'
    Write-Host '  0. Volver'
    switch ((Read-Host "`n  Opción").Trim()) {
        '1' { Start-Process notepad.exe $BlockFile -Wait }
        '2' { Start-Process notepad.exe $AllowFile -Wait }
        default { return }
    }
    if (Ask-YesNo '¿Regenerar el hosts ahora con los cambios?') { Invoke-ApplyHosts (Get-Config) -Offline }
    Pause-Key
}

function Remove-HostsBlock {
    Clear-Host
    Write-Host "`n  === QUITAR BLOQUEO ===`n" -ForegroundColor Magenta
    Write-Host '  1. Quitar solo lo añadido por este script (conserva tus entradas propias)'
    Write-Host '  2. Restaurar el hosts tal como estaba antes del primer uso'
    Write-Host '  0. Volver'
    switch ((Read-Host "`n  Opción").Trim()) {
        '1' { if (Write-HostsFile ((Get-HostsWithoutBlock) + "`r`n") $false) { Write-Ok 'Bloqueo quitado.' } }
        '2' {
            if (Test-Path $OrigBackup) { if (Write-HostsFile ([IO.File]::ReadAllText($OrigBackup)) $false) { Write-Ok 'hosts original restaurado.' } }
            else { Write-Warn2 'No hay copia del original (nunca se aplicó el bloqueo).' }
        }
    }
    Pause-Key
}

# ------------------------------------------------------------------
#  DNS CIFRADO (DoH)
# ------------------------------------------------------------------
$DohProviders = @(
    [pscustomobject]@{ Key='quad9';      Name='Quad9 (bloquea malware/phishing; Suiza, sin registros de IP)'; V4=@('9.9.9.9','149.112.112.112'); V6=@('2620:fe::fe','2620:fe::9'); Tpl='https://dns.quad9.net/dns-query' }
    [pscustomobject]@{ Key='adguard';    Name='AdGuard DNS (bloquea anuncios y rastreadores; Chipre)';       V4=@('94.140.14.14','94.140.15.15'); V6=@('2a10:50c0::ad1:ff','2a10:50c0::ad2:ff'); Tpl='https://dns.adguard-dns.com/dns-query' }
    [pscustomobject]@{ Key='cloudflare'; Name='Cloudflare for Families (bloquea malware; el más rápido)';     V4=@('1.1.1.2','1.0.0.2'); V6=@('2606:4700:4700::1112','2606:4700:4700::1002'); Tpl='https://security.cloudflare-dns.com/dns-query' }
)

function Set-BrowserSystemDns([bool]$On) {
    # Obliga a los navegadores a usar el DNS de Windows (así respetan el hosts y el DoH del sistema)
    foreach ($p in 'HKLM:\SOFTWARE\Policies\Google\Chrome', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave') {
        if ($On) { Set-Reg $p 'DnsOverHttpsMode' 'off' 'String' }
        else { Remove-ItemProperty -LiteralPath $p -Name 'DnsOverHttpsMode' -ErrorAction SilentlyContinue }
    }
    $ff = 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS'
    if ($On) { Set-Reg $ff 'Enabled' 0; Set-Reg $ff 'Locked' 1 }
    else { Remove-Item -LiteralPath $ff -Recurse -Force -ErrorAction SilentlyContinue }
}

function Get-ActiveAdapters { @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object Status -eq 'Up') }

function Enable-Doh($p) {
    if (-not (Get-Command Add-DnsClientDohServerAddress -ErrorAction SilentlyContinue)) { Write-Err 'Este Windows no soporta DoH nativo.'; return }
    Write-Info "Configurando $($p.Name)..."
    foreach ($ip in ($p.V4 + $p.V6)) {
        try {
            if (Get-DnsClientDohServerAddress -ServerAddress $ip -ErrorAction SilentlyContinue) {
                Set-DnsClientDohServerAddress -ServerAddress $ip -DohTemplate $p.Tpl -AllowFallbackToUdp $false -AutoUpgrade $true -ErrorAction Stop | Out-Null
            } else {
                Add-DnsClientDohServerAddress -ServerAddress $ip -DohTemplate $p.Tpl -AllowFallbackToUdp $false -AutoUpgrade $true -ErrorAction Stop | Out-Null
            }
        } catch { Write-Warn2 "DoH para $ip : $($_.Exception.Message)" }
    }
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' 'EnableAutoDoh' 2
    $ads = Get-ActiveAdapters
    if ($ads.Count -eq 0) { Write-Warn2 'No hay adaptadores de red físicos conectados.' }
    foreach ($a in $ads) {
        try {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses ($p.V4 + $p.V6) -ErrorAction Stop
            Write-Ok "DNS aplicado en '$($a.Name)'."
        } catch { Write-Warn2 "No se pudo cambiar el DNS de '$($a.Name)': $($_.Exception.Message)" }
    }
    Set-BrowserSystemDns $true
    & ipconfig.exe /flushdns | Out-Null
    $cfg = Get-Config; $cfg.Doh = $p.Key; Save-Config $cfg
    try {
        $null = Resolve-DnsName -Name 'example.com' -DnsOnly -ErrorAction Stop
        Write-Ok 'Resolución DNS funcionando, cifrada y sin caída a DNS en claro.'
    } catch { Write-Err 'La resolución DNS falla. Si estás en una red con portal cautivo (hotel, aeropuerto), usa "Restaurar DNS automático".' }
    Write-Host '  Compruébalo en Configuración > Red e Internet > (tu conexión): debe poner "Cifrado".' -ForegroundColor DarkGray
    Write-Host '  Los navegadores ahora usan el DNS de Windows (no su DoH propio), para que no se salten el bloqueo.' -ForegroundColor DarkGray
}

function Reset-Doh {
    foreach ($a in (Get-ActiveAdapters)) { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue }
    Set-BrowserSystemDns $false
    & ipconfig.exe /flushdns | Out-Null
    $cfg = Get-Config; $cfg.Doh = ''; Save-Config $cfg
    Write-Ok 'DNS automático (del router) restaurado y navegadores liberados.'
}

function Show-DohMenu {
    Clear-Host
    Write-Host "`n  === DNS CIFRADO (DoH) ===`n" -ForegroundColor Magenta
    Write-Host '  Cifra las consultas DNS (tu operadora deja de ver qué webs visitas) y añade'
    Write-Host '  una segunda capa de filtrado en el servidor. Sin vuelta atrás a DNS en claro.'
    Write-Host ''
    $i = 1
    foreach ($p in $DohProviders) { Write-Host ("  {0}. {1}" -f $i, $p.Name); $i++ }
    Write-Host ("  {0}. Restaurar DNS automático (del router)" -f $i)
    Write-Host '  0. Volver'
    Write-Host "`n  Si usas VPN, ella gestiona su propio DNS: este ajuste aplica fuera de la VPN." -ForegroundColor DarkGray
    $r = (Read-Host "`n  Opción").Trim()
    if ($r -match '^\d+$') {
        $n = [int]$r
        if ($n -ge 1 -and $n -le $DohProviders.Count) { Enable-Doh $DohProviders[$n - 1] }
        elseif ($n -eq $DohProviders.Count + 1) { Reset-Doh }
        else { return }
        Pause-Key
    }
}

# ------------------------------------------------------------------
#  TELEMETRÍA E IA DE APLICACIONES (políticas oficiales)
# ------------------------------------------------------------------
function Invoke-AppPolicies {
    Write-Info 'Microsoft Office...'
    Set-Reg 'HKCU:\Software\Policies\Microsoft\office\common\clienttelemetry' 'DisableTelemetry' 1
    Set-Reg 'HKCU:\Software\Policies\Microsoft\office\16.0\common\clienttelemetry' 'SendTelemetry' 3
    Set-Reg 'HKCU:\Software\Policies\Microsoft\office\16.0\common\feedback' 'enabled' 0
    Set-Reg 'HKCU:\Software\Policies\Microsoft\office\16.0\common\feedback' 'surveyenabled' 0
    $priv = 'HKCU:\Software\Policies\Microsoft\office\16.0\common\privacy'
    Set-Reg $priv 'usercontentdisabled' 2                 # experiencias que analizan tu contenido (incl. IA)
    Set-Reg $priv 'downloadcontentdisabled' 2             # descarga de contenido online
    Set-Reg $priv 'controllerconnectedservicesenabled' 2  # experiencias conectadas opcionales
    foreach ($t in 'OfficeTelemetryAgentLogOn2016', 'OfficeTelemetryAgentFallBack2016') {
        Get-ScheduledTask -TaskPath '\Microsoft\Office\' -TaskName $t -ErrorAction SilentlyContinue | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null
    }

    Write-Info 'Google Chrome...'
    $c = 'HKLM:\SOFTWARE\Policies\Google\Chrome'
    Set-Reg $c 'MetricsReportingEnabled' 0
    Set-Reg $c 'UserFeedbackAllowed' 0
    Set-Reg $c 'UrlKeyedAnonymizedDataCollectionEnabled' 0
    Set-Reg $c 'ChromeCleanupReportingEnabled' 0
    Set-Reg $c 'GenAiDefaultSettings' 2                   # 2 = IA generativa desactivada
    Set-Reg $c 'PrivacySandboxPromptEnabled' 0
    Set-Reg $c 'PrivacySandboxAdTopicsEnabled' 0
    Set-Reg $c 'PrivacySandboxSiteEnabledAdsEnabled' 0
    Set-Reg $c 'PrivacySandboxAdMeasurementEnabled' 0
    Set-Reg $c 'BlockThirdPartyCookies' 1

    Write-Info 'Brave...'
    $b = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'
    Set-Reg $b 'BraveAIChatEnabled' 0                     # Leo (IA)
    Set-Reg $b 'BraveRewardsDisabled' 1
    Set-Reg $b 'BraveWalletDisabled' 1
    Set-Reg $b 'BraveVPNDisabled' 1
    Set-Reg $b 'BraveP3AEnabled' 0
    Set-Reg $b 'BraveStatsPingEnabled' 0
    Set-Reg $b 'MetricsReportingEnabled' 0

    Write-Info 'Microsoft Edge (extra a lo que ya quita el debloat)...'
    $e = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    Set-Reg $e 'DiagnosticData' 0
    Set-Reg $e 'UserFeedbackAllowed' 0
    Set-Reg $e 'BlockThirdPartyCookies' 1

    Write-Info 'Mozilla Firefox...'
    $f = 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox'
    Set-Reg $f 'DisableTelemetry' 1
    Set-Reg $f 'DisableFirefoxStudies' 1
    Set-Reg $f 'DisablePocket' 1
    Set-Reg $f 'DisableDefaultBrowserAgent' 1

    Write-Info 'Adobe Acrobat Reader...'
    $a = 'HKLM:\SOFTWARE\Policies\Adobe\Acrobat Reader\DC\FeatureLockDown'
    Set-Reg $a 'bUsageMeasurement' 0
    Set-Reg $a 'bEnableGentech' 0                         # Asistente de IA
    Set-Reg "$a\cServices" 'bToggleAdobeDocumentServices' 1
    Set-Reg "$a\cServices" 'bToggleAdobeSign' 1

    Write-Info '.NET y PowerShell...'
    [Environment]::SetEnvironmentVariable('DOTNET_CLI_TELEMETRY_OPTOUT', '1', 'Machine')
    [Environment]::SetEnvironmentVariable('POWERSHELL_TELEMETRY_OPTOUT', '1', 'Machine')

    Write-Ok 'Políticas aplicadas. Reinicia los navegadores; en chrome://policy o edge://policy puedes verlas.'
    Write-Host '  Nota: Chrome/Edge mostrarán "Administrado por tu organización". Es normal: así se aplican las políticas.' -ForegroundColor DarkGray
}

# ------------------------------------------------------------------
#  FIREWALL
# ------------------------------------------------------------------
function Show-FirewallMenu {
    while ($true) {
        Clear-Host
        Write-Host "`n  === FIREWALL: CORTAR INTERNET A UN PROGRAMA ===`n" -ForegroundColor Magenta
        $progs = @(Get-NetFirewallRule -Group $FwGroup -ErrorAction SilentlyContinue | Get-NetFirewallApplicationFilter | ForEach-Object Program | Sort-Object -Unique)
        if ($progs.Count) {
            Write-Host '  Programas bloqueados:'
            $i = 1
            foreach ($pr in $progs) { Write-Host ("   {0,2}. {1}" -f $i, $pr); $i++ }
        } else { Write-Host '  (ningún programa bloqueado)' }
        Write-Host "`n  B = bloquear un .exe   C = bloquear todos los .exe de una carpeta"
        Write-Host '  Q = quitar un bloqueo   T = quitar todos   0 = volver'
        $o = (Read-Host "`n  Opción").Trim().ToUpper()
        switch ($o) {
            '0' { return }
            'B' {
                $p = (Read-Host '  Ruta completa del .exe').Trim('" ')
                if (Test-Path -LiteralPath $p -PathType Leaf) { Add-FwBlock $p } else { Write-Err 'No existe.'; Pause-Key }
            }
            'C' {
                $p = (Read-Host '  Carpeta').Trim('" ')
                if (Test-Path -LiteralPath $p -PathType Container) {
                    $exes = @(Get-ChildItem -LiteralPath $p -Filter '*.exe' -Recurse -File -ErrorAction SilentlyContinue)
                    Write-Host "  Se bloquearán $($exes.Count) ejecutables."
                    if ($exes.Count -and (Ask-YesNo '¿Seguir?')) { foreach ($x in $exes) { Add-FwBlock $x.FullName -NoPause } ; Pause-Key }
                } else { Write-Err 'No existe.'; Pause-Key }
            }
            'Q' {
                $n = Read-Host '  Número'
                if ($n -match '^\d+$' -and [int]$n -ge 1 -and [int]$n -le $progs.Count) {
                    $target = $progs[[int]$n - 1]
                    Get-NetFirewallRule -Group $FwGroup -ErrorAction SilentlyContinue | Where-Object { ($_ | Get-NetFirewallApplicationFilter).Program -eq $target } | Remove-NetFirewallRule
                    Write-Ok "Desbloqueado: $target"
                }
                Pause-Key
            }
            'T' { if (Ask-YesNo '¿Quitar todos los bloqueos?') { Get-NetFirewallRule -Group $FwGroup -ErrorAction SilentlyContinue | Remove-NetFirewallRule; Write-Ok 'Quitados.' }; Pause-Key }
        }
    }
}
function Add-FwBlock([string]$Exe, [switch]$NoPause) {
    $name = "W11 Bloqueo - $([IO.Path]::GetFileName($Exe))"
    if (Get-NetFirewallRule -Group $FwGroup -ErrorAction SilentlyContinue | Get-NetFirewallApplicationFilter | Where-Object Program -eq $Exe) {
        Write-Warn2 "Ya estaba bloqueado: $Exe"
    } else {
        try {
            New-NetFirewallRule -DisplayName $name -Group $FwGroup -Direction Outbound -Program $Exe -Action Block -Profile Any -ErrorAction Stop | Out-Null
            New-NetFirewallRule -DisplayName "$name (entrada)" -Group $FwGroup -Direction Inbound -Program $Exe -Action Block -Profile Any -ErrorAction Stop | Out-Null
            Write-Ok "Bloqueado: $Exe"
        } catch { Write-Err "No se pudo bloquear: $($_.Exception.Message)" }
    }
    if (-not $NoPause) { Pause-Key }
}

# ------------------------------------------------------------------
#  Defender y tarea semanal
# ------------------------------------------------------------------
function Toggle-DefenderExclusion {
    Clear-Host
    Write-Host "`n  === EXCLUIR EL HOSTS DE DEFENDER ===`n" -ForegroundColor Magenta
    try { $excl = @((Get-MpPreference -ErrorAction Stop).ExclusionPath) } catch { Write-Warn2 'Defender no está activo (¿tienes otro antivirus?). No hace falta.'; Pause-Key; return }
    if ($excl -contains $HostsPath) {
        Write-Host '  El hosts ESTÁ excluido de Defender.'
        if (Ask-YesNo '¿Quitar la exclusión?') { Remove-MpPreference -ExclusionPath $HostsPath; Write-Ok 'Exclusión quitada.' }
    } else {
        Write-Host '  Defender considera "secuestro del hosts" bloquear ciertos dominios de Microsoft y puede'
        Write-Host '  deshacerlo. Excluirlo lo evita, pero entonces Defender tampoco vigilará si un malware'
        Write-Host '  modifica el hosts. Compensación: activa "solo lectura" en la opción 1.' -ForegroundColor Yellow
        if (Ask-YesNo '¿Excluir el hosts de Defender?') { Add-MpPreference -ExclusionPath $HostsPath; Write-Ok 'Excluido.' }
    }
    Pause-Key
}

function Install-WeeklyTask {
    Clear-Host
    Write-Host "`n  === ACTUALIZACIÓN SEMANAL DE LISTAS ===`n" -ForegroundColor Magenta
    Write-Host '  Cada domingo (o al encender, si el PC estaba apagado) el script se actualiza,'
    Write-Host '  descarga las listas nuevas y regenera el hosts con tu configuración.'
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        if (Ask-YesNo 'La tarea ya existe. ¿Quitarla?') { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Write-Ok 'Tarea eliminada.' }
        Pause-Key; return
    }
    if (-not (Ask-YesNo '¿Crear la tarea?')) { return }
    Install-WeeklyTaskSilent
    Pause-Key
}

function Invoke-Paranoid {
    Clear-Host
    Write-Host "`n  === MODO PARANOICO (todo lo recomendado) ===`n" -ForegroundColor Magenta
    Write-Host '  - hosts: HaGeZi Normal + telemetría Windows/Office + otras IA + telemetría de apps'
    Write-Host '  - DNS cifrado con Quad9, sin caída a DNS en claro, navegadores forzados a usarlo'
    Write-Host '  - Políticas de telemetría e IA en Office, Chrome, Brave, Edge, Firefox, Adobe y .NET'
    Write-Host '  - Actualización semanal automática de las listas'
    if (-not (Ask-YesNo '¿Aplicar?')) { return }
    $cfg = Get-Config
    $cfg.General = 'hagezi-multi'
    $cfg.Extras  = @('ms', 'ia', 'apps')
    Save-Config $cfg
    Invoke-ApplyHosts $cfg
    Enable-Doh ($DohProviders | Where-Object Key -eq 'quad9')
    Invoke-AppPolicies
    if (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) { Install-WeeklyTaskSilent }
    Write-Host ''
    Write-Ok 'Modo paranoico aplicado. Reinicia el PC.'
    Pause-Key
}
function Install-WeeklyTaskSilent {
    if (-not (Test-Path $ConfigFile)) { Save-Config (Get-Config) }
    if ($PSCommandPath -ne $InstalledScript) { Copy-Item -LiteralPath $PSCommandPath -Destination $InstalledScript -Force }
    $action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$InstalledScript`" -Auto"
    $trigger   = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '12:47'
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 20)
    try { Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null; Write-Ok 'Actualización semanal programada.' }
    catch { Write-Warn2 "No se pudo programar la actualización semanal: $($_.Exception.Message)" }
}

function Get-Status {
    $count = 0; $date = '-'
    if (Test-Path $HostsPath) {
        $t = [IO.File]::ReadAllText($HostsPath)
        if ($t -match 'Generado: ([0-9\- :]+)\s+\|\s+Dominios: (\d+)') { $date = $Matches[1].Trim(); $count = [int]$Matches[2] }
    }
    $cfg = Get-Config
    $doh = 'no'; if ($cfg.Doh) { $doh = $cfg.Doh }
    $task = 'no'; if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) { $task = 'sí' }
    return "hosts: $count dominios ($date)   DoH: $doh   Semanal: $task"
}

# ------------------------------------------------------------------
#  Arranque
# ------------------------------------------------------------------
$logDir = Join-Path $Root 'logs'
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
try { Start-Transcript -Path (Join-Path $logDir ("hosts-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))) -ErrorAction SilentlyContinue | Out-Null } catch {}

Update-Self

if ($Auto) {
    Invoke-ApplyHosts (Get-Config)
    try { Stop-Transcript | Out-Null } catch {}
    exit
}

while ($true) {
    Clear-Host
    Write-Host ''
    Write-Host '  ==============================================' -ForegroundColor Magenta
    Write-Host "     W11 ESCUDO DE RED  v$ScriptVersion" -ForegroundColor Magenta
    Write-Host '  ==============================================' -ForegroundColor Magenta
    Write-Host "  $(Get-Status)" -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '  P. MODO PARANOICO (aplica todo lo recomendado)'
    Write-Host ''
    Write-Host '  1. Bloqueo por hosts (elegir listas y aplicar)'
    Write-Host '  2. Comprobar / desbloquear un dominio'
    Write-Host '  3. Editar mis listas (bloquear / permitir)'
    Write-Host '  4. DNS cifrado (DoH) con filtrado'
    Write-Host '  5. Telemetría e IA de apps (Office, Chrome, Brave, Firefox, Adobe, .NET)'
    Write-Host '  6. Firewall: cortar Internet a un programa'
    Write-Host '  7. Actualización semanal de las listas'
    Write-Host '  8. Excluir el hosts de Defender'
    Write-Host '  9. Quitar bloqueo / restaurar hosts'
    Write-Host '  0. Salir'
    switch ((Read-Host "`n  Opción").Trim().ToUpper()) {
        'P' { Invoke-Paranoid }
        '1' { Show-HostsMenu }
        '2' { Show-CheckDomain }
        '3' { Edit-UserLists }
        '4' { Show-DohMenu }
        '5' { Invoke-AppPolicies; Pause-Key }
        '6' { Show-FirewallMenu }
        '7' { Install-WeeklyTask }
        '8' { Toggle-DefenderExclusion }
        '9' { Remove-HostsBlock }
        '0' { try { Stop-Transcript | Out-Null } catch {}; exit }
    }
}
