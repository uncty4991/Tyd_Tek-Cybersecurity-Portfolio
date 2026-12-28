<#
.SYNOPSIS
  Read-only local exposure inventory for Ollama-style services.

.DESCRIPTION
  Portfolio-safe reference implementation reconstructed from a documented project
  description. It inventories local TCP listeners, owning processes, the effective
  firewall profiles and inbound allow rules, and local IPv4 and IPv6 addresses.
  It makes no network connections and changes no firewall, router, or service
  settings. The only thing it writes is the report file.

  A section that could not be collected is reported as QUERY FAILED, never as empty.

.NOTES
  Reconstructed reference implementation; not the original Tyd_Tek source file.
  Run only on systems you own or are authorized to assess.
#>
[CmdletBinding()]
param(
  [ValidateRange(1, 65535)]
  [int[]]$Ports = @(11434, 3001),
  [string]$OutputPath = (Join-Path $env:LOCALAPPDATA ("Tyd_Tek\Tyd_Tek_Ollama_Exposure_Audit_{0}.md" -f (Get-Date -Format "yyyyMMdd_HHmmss")))
)

$ErrorActionPreference = "Stop"
$fence = '~~~~'
$failedSections = @()

# Runs one collection step. Separates "found nothing" from "could not look".
function Get-Section {
  param([string]$Title, [scriptblock]$Query)
  try {
    $data = @(& $Query)
    if ($data.Count -eq 0) { $body = "None found." }
    else { $body = ($data | Format-Table -AutoSize | Out-String -Width 4096).Trim() }
  }
  catch {
    $script:failedSections += $Title
    $body = "QUERY FAILED: $($_.Exception.Message)"
  }
  return @("## $Title", "", $fence, $body, $fence, "")
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
$isElevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$listenerSection = Get-Section -Title "Matching local listeners" -Query {
  # List every listener first, so a failed query cannot look like a closed port.
  # -ErrorAction Stop is explicit on these cmdlets because they come from modules,
  # which do not pick up a preference variable set in the calling script.
  Get-NetTCPConnection -State Listen -ErrorAction Stop |
    Where-Object { $Ports -contains $_.LocalPort } |
    ForEach-Object {
      $listener = $_
      $process = Get-Process -Id $listener.OwningProcess -ErrorAction SilentlyContinue
      $path = $process.Path
      if (-not $path) { $path = "(not readable)" }
      $reach = switch ($listener.LocalAddress) {
        "127.0.0.1" { "Loopback only" }
        "::1" { "Loopback only" }
        "0.0.0.0" { "All IPv4 interfaces" }
        "::" { "All interfaces, IPv6 included" }
        default { "One interface" }
      }
      [pscustomobject]@{
        Port = $listener.LocalPort
        LocalAddress = $listener.LocalAddress
        Binding = $reach
        OwningProcess = $listener.OwningProcess
        ProcessName = $process.ProcessName
        Path = $path
      }
    }
}

# ActiveStore is the effective policy: local rules plus anything pushed by policy.
$profileSection = Get-Section -Title "Firewall profiles (effective)" -Query {
  Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop |
    Select-Object Name, Enabled, DefaultInboundAction, DefaultOutboundAction
}

$ruleSection = Get-Section -Title "Enabled inbound allow rules (effective)" -Query {
  Get-NetFirewallRule -PolicyStore ActiveStore -Enabled True -Direction Inbound -Action Allow -ErrorAction Stop |
    ForEach-Object {
      $rule = $_
      $portFilter = $rule | Get-NetFirewallPortFilter -ErrorAction Stop
      $addressFilter = $rule | Get-NetFirewallAddressFilter -ErrorAction Stop
      $applicationFilter = $rule | Get-NetFirewallApplicationFilter -ErrorAction Stop
      [pscustomobject]@{
        DisplayName = $rule.DisplayName
        Source = $rule.PolicyStoreSourceType
        Profile = $rule.Profile
        Protocol = $portFilter.Protocol
        LocalPort = $portFilter.LocalPort -join ", "
        RemoteAddress = $addressFilter.RemoteAddress -join ", "
        Program = $applicationFilter.Program
      }
    }
}

$addressSection = Get-Section -Title "Local IPv4 and IPv6 addresses" -Query {
  Get-NetIPAddress -ErrorAction Stop |
    Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -ne "::1" } |
    Select-Object InterfaceAlias, AddressFamily, IPAddress, PrefixLength, AddressState
}

if ($failedSections.Count -gt 0) {
  $status = "INCOMPLETE. Could not collect: $($failedSections -join '; '). Do not read this report as a clean result."
}
else { $status = "All sections collected." }

$lines = @(
  "# Tyd_Tek Ollama Exposure Audit"
  ""
  "Generated: $(Get-Date -Format o)"
  "Run elevated: $isElevated"
  "Collection status: $status"
  ""
  "## Scope and safety"
  ""
  "Local inventory only. No external scans, firewall changes, router changes, or service changes were performed."
  ""
  $listenerSection
  $profileSection
  $ruleSection
  $addressSection
  "## Review notes"
  ""
  "- A listener is not proof of unsafe exposure; verify bind address, authentication, firewall scope, and intended use."
  "- Only allow rules are listed. A matching block rule overrides an allow rule, so check for one before calling a port open."
  "- A path marked (not readable) usually needs an elevated run."
  "- Redact local IP addresses, usernames, process paths, and host identifiers before sharing output."
  "- This script does not test reachability from another host."
)

$folder = Split-Path -Parent $OutputPath
if ($folder -and -not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder | Out-Null }
$lines | Set-Content -LiteralPath $OutputPath -Encoding UTF8
if ($failedSections.Count -gt 0) { Write-Warning $status }
Write-Output "Wrote $OutputPath"
