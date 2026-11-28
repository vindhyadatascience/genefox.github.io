# Install the genefox command-line tool on Windows, per user, and optionally
# the GeneFox account helper: per user by default, or as the hardened
# service.
#
#   irm <release base>/install.ps1 | iex
#   powershell -ExecutionPolicy RemoteSigned -File install-genefox-cli.ps1 [-Prefix DIR] [-Version X.Y.Z] [-Base URL]
#   powershell -ExecutionPolicy RemoteSigned -File install-genefox-cli.ps1 -Helper [-HelperProject ID -HelperApiKey KEY]
#   powershell -ExecutionPolicy RemoteSigned -File install-genefox-cli.ps1 -UninstallHelper
#   powershell -ExecutionPolicy RemoteSigned -File install-genefox-cli.ps1 -HelperHardened [-HelperProject ID -HelperApiKey KEY]
#   powershell -ExecutionPolicy RemoteSigned -File install-genefox-cli.ps1 -UninstallHelperHardened
#
# Never use -ExecutionPolicy Bypass: RemoteSigned is enough. If Windows refuses the
# downloaded copy (Mark of the Web), unblock the file you verified instead of widening
# the policy:
#   Unblock-File -LiteralPath .\install-genefox-cli.ps1
#
# The Windows twin of install-genefox-cli.sh, with the same checks in the same order, and
# nothing unpacked before both pass:
#
#   1. Reads latest.json to learn the current version (or takes -Version). That file is only
#      a pointer here; nothing in it is trusted yet.
#   2. Downloads <version>/manifest.json and its minisign signature and verifies the signature
#      against GeneFox's release key, pinned below. The trusted comment must name this product
#      and exactly this version, so an old, genuinely signed manifest cannot be replayed.
#   3. Downloads this machine's archive (windows-x64 or windows-arm64) and checks its SHA-256
#      and size against the verified manifest.
#   4. Unpacks it, runs the unpacked genefox.exe --version, then installs the layout under the
#      prefix (default %LOCALAPPDATA%\Programs\GeneFox):
#        <prefix>\bin\genefox.exe, bin\genefox.commit, and any runtime DLLs the archive's
#        bin\ holds
#        <prefix>\share\genefox\Resources, share\genefox\GeneFoxCLI-ThirdParty-NOTICE.txt
#      replacing a previous genefox install there and nothing else (including the
#      bin\locus_genefox.{bundle,resources} an older release carried).
#   5. Adds <prefix>\bin to the user PATH (not with -NoModifyPath or GENEFOX_NO_MODIFY_PATH=1)
#      and runs genefox --version.
#
# -Helper (or GENEFOX_HELPER=1) then sets up the per-user account helper, with no administrator
# approval. The helper is genefox.exe itself, as `genefox helper`:
# `genefox helper setup` (this account's private folder under
# %LOCALAPPDATA%\GeneFox\Helper, and its configuration); a `GeneFoxHelper` value under this
# account's Run key (HKCU\Software\Microsoft\Windows\CurrentVersion\Run) that runs
# `"<prefix>\bin\genefoxw.exe" helper start` at sign-in (genefoxw.exe is genefox with no window,
# `start` runs `genefox helper run` with no window; an older archive with no
# genefoxw.exe gets `"<prefix>\bin\genefox.exe" helper start`, as before); and `genefox helper
# start` now. An update rewrites an earlier version's genefox.exe value to genefoxw.exe. Refused from an elevated PowerShell. It runs as you, so
# AI tools that run as you can use its sign-in: `setup` says so. It holds no sync key and does
# not sync. An update moves a per-user helper an earlier version set up (bin\genefox-helper.exe
# and its Run value) to genefox.exe. -UninstallHelper signs it (and only it) out, stops it,
# deletes its folder and credential, and removes the Run value; -HelperHardened does the same
# first. genefox.exe stays.
#
# -HelperStrictAdminPrompt (or GENEFOX_HELPER_STRICT_ADMIN_PROMPT=1), with -HelperHardened, installs
# the service in strict mode: link and unlink need Windows set to ask administrators every time.
# Strict mode is sticky: a later -HelperHardened keeps it, unless given
# -HelperAdminPromptDefault (or GENEFOX_HELPER_ADMIN_PROMPT_DEFAULT=1).
#
# -HelperHardened (or GENEFOX_HELPER_HARDENED=1) instead installs the account helper service,
# with one UAC prompt: it keeps its sign-in under an account of its own, which AI tools running
# as you cannot read. The elevated step reads no script from a folder you can write: it is
# passed as a command. In a
# new folder under %ProgramData%\GeneFox\HelperStaging that only SYSTEM and Administrators can
# change, it downloads and verifies the signed release again, from the start (nothing the
# unelevated step fetched is trusted), using only a verifier that sits in an administrators-only
# location (never one found on your PATH, which you could replace), unpacks it there, and runs
# `genefox helper install` from it, which copies genefox.exe to %ProgramFiles%\GeneFox\Helper and
# runs it as the service (`genefox.exe helper service`). The staging folder is removed whatever
# happens. -UninstallHelperHardened stages the same way and runs `genefox helper uninstall` from
# that copy.
#
# -Helper and -HelperHardened need a release that offers the account helper: while the downloaded
# genefox's `doctor` reports "account helper: unavailable" (GeneFox 1.1.0), they are refused before
# anything is installed or changed. The uninstall switches always run.
#
# Signature verification uses minisign.exe when it is on PATH (winget install jedisct1.minisign),
# and otherwise OpenSSL 3's Ed25519: openssl on PATH, or the one Git for Windows ships. .NET
# has no Ed25519. With neither it stops: it never installs unverified.
#
# Windows PowerShell 5.1 compatible. Through `irm | iex` there are no parameters, so each has an
# environment variable too: GENEFOX_PREFIX, GENEFOX_VERSION, GENEFOX_CLI_BASE, GENEFOX_HELPER,
# GENEFOX_HELPER_HARDENED.
param(
    [string]$Prefix = $(if ($env:GENEFOX_PREFIX) { $env:GENEFOX_PREFIX } else { Join-Path $env:LOCALAPPDATA 'Programs\GeneFox' }),
    [string]$Version = $env:GENEFOX_VERSION,
    [string]$Base = $env:GENEFOX_CLI_BASE,
    [string]$PubkeyFile = '',
    [switch]$NoModifyPath,
    [switch]$Helper = ($env:GENEFOX_HELPER -eq '1'),
    [switch]$UninstallHelper,
    [switch]$HelperHardened = ($env:GENEFOX_HELPER_HARDENED -eq '1'),
    # With -HelperHardened: the service's strict mode, which accepts a link or
    # unlink only while Windows asks administrators every time (ConsentPromptBehaviorAdmin 2).
    [switch]$HelperStrictAdminPrompt = ($env:GENEFOX_HELPER_STRICT_ADMIN_PROMPT -eq '1'),
    # With -HelperHardened: leave strict mode. Strict mode is sticky, so without this a reinstall
    # keeps it.
    [switch]$HelperAdminPromptDefault = ($env:GENEFOX_HELPER_ADMIN_PROMPT_DEFAULT -eq '1'),
    [switch]$UninstallHelperHardened,
    [string]$HelperProject = '',
    [string]$HelperApiKey = '',
    # Tests only: run the hardened helper step's
    # verification unelevated against this folder, with the same administrators-only verifiers,
    # applying no permissions and running nothing.
    [string]$HelperDryRunRoot = '',
    # Tests only: the per-user helper step with its Run value under HKCU\Software\GeneFoxTest\
    # <root's name>\Run (never the real Run key), and `genefox helper` itself never run.
    [string]$HelperUserTestRoot = ''
)

# ---------------------------------------------------------------------------------------
# Pinned by the release, identical to install-genefox-cli.sh.
# GENEFOX_CLI_PUBKEY is the second line of the minisign .pub file (base64).
$GENEFOX_CLI_PUBKEY = 'RWTc+F0bd3qlNlApONI2qRpbBAcrDfUhxdVUrsoaVYGdkaHjUWAB75BL'
$GENEFOX_CLI_BASE_URL = 'https://storage.googleapis.com/vds-genefox-releases/genefox-cli'
# The account helper's Firebase project id and web API key: public client identifiers, the
# same ones the apps carry, never secrets. -HelperProject and -HelperApiKey override them.
$GENEFOX_HELPER_PROJECT = 'vds-genefox'
$GENEFOX_HELPER_API_KEY = 'AIzaSyCdBtmkreiH3q-rPdSdDhlcSd7BsYGyT_c'
# ---------------------------------------------------------------------------------------

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$PRODUCT = 'genefox-cli'

# What both the unelevated install and the elevated helper step run, byte for byte: the elevated
# step receives this same text, so the checks it makes are the ones here.
$GeneFoxShared = @'
# Windows PowerShell 5.1 turns a native program's stderr into a terminating error under
# ErrorActionPreference Stop, so native calls run with Continue here and are judged by their
# exit code alone. Returns stdout lines; $LASTEXITCODE is the program's.
function Invoke-Native([string]$program, [string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    & $program @arguments 2>$null
}

function Say([string]$message) { Write-Host "genefox install: $message" }
function Fail([string]$message) { throw "genefox install: $message" }

function Get-Remote([string]$url, [string]$destination) {
    if ($url.StartsWith('file://')) {
        $path = ([Uri]$url).LocalPath
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
        Copy-Item -LiteralPath $path -Destination $destination
        return $true
    }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Invoke-WebRequest -Uri $url -OutFile $destination -UseBasicParsing -TimeoutSec 600
            return $true
        } catch {
            if ($attempt -eq 3) { return $false }
            Start-Sleep -Seconds 2
        }
    }
}

function Same-Bytes([byte[]]$a, [byte[]]$b) {
    if ($a.Length -ne $b.Length) { return $false }
    for ($i = 0; $i -lt $a.Length; $i++) { if ($a[$i] -ne $b[$i]) { return $false } }
    return $true
}

# Verify <file> against <sig> (minisign format) and return the trusted comment, or $null if the
# signature does not verify. Throws 'no-verifier' when neither minisign nor OpenSSL 3 exists.
# Where it looks for them is Find-Minisign and Find-OpenSSL3, defined per step.
function Test-Minisign([string]$file, [string]$sig, [string]$pubkey, [string]$work) {
    $ErrorActionPreference = 'Continue'  # native calls; see Invoke-Native
    $minisign = Find-Minisign
    if ($minisign) {
        $keyFile = Join-Path $work 'key.pub'
        [IO.File]::WriteAllText($keyFile, "untrusted comment: genefox-cli release key`n$pubkey`n")
        # -Q prints only the trusted comment, and only when the signature verifies.
        $trusted = & $minisign -V -p $keyFile -m $file -x $sig -Q 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        return ($trusted | Select-Object -First 1)
    }

    # OpenSSL 3: the minisign format, checked by hand, exactly as install-genefox-cli.sh does.
    #   public key  base64("Ed" | key id (8) | Ed25519 public key (32))
    #   signature   line 2: base64(alg (2) | key id (8) | sig (64)); alg "ED" = prehashed with
    #               BLAKE2b-512 (minisign's default) or "Ed" = the file itself
    #               line 3: "trusted comment: <text>"
    #               line 4: base64(Ed25519 over sig (64) | <text>)
    $openssl = Find-OpenSSL3
    if (-not $openssl) { throw 'no-verifier' }
    $d = Join-Path $work 'ms'
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    try {
        $pk = [Convert]::FromBase64String($pubkey)
        $lines = [IO.File]::ReadAllLines($sig)
        if ($lines.Length -lt 4) { return $null }
        $sigBytes = [Convert]::FromBase64String($lines[1])
        $globalBytes = [Convert]::FromBase64String($lines[3])
    } catch { return $null }
    if ($pk.Length -ne 42 -or [Text.Encoding]::ASCII.GetString($pk, 0, 2) -ne 'Ed') { return $null }
    if ($sigBytes.Length -ne 74 -or $globalBytes.Length -ne 64) { return $null }
    if (-not $lines[2].StartsWith('trusted comment: ')) { return $null }
    $trusted = $lines[2].Substring('trusted comment: '.Length)
    # Key ids must match: a signature from another key is refused before any crypto.
    if (-not (Same-Bytes $pk[2..9] $sigBytes[2..9])) { return $null }
    # SubjectPublicKeyInfo for Ed25519 = fixed 12-byte prefix + the raw key.
    $spki = [byte[]](0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00) + $pk[10..41]
    [IO.File]::WriteAllBytes((Join-Path $d 'pk.der'), [byte[]]$spki)
    & $openssl pkey -pubin -inform DER -in (Join-Path $d 'pk.der') -out (Join-Path $d 'pk.pem') 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    [IO.File]::WriteAllBytes((Join-Path $d 'sig64.bin'), [byte[]]$sigBytes[10..73])
    $msg = Join-Path $d 'msg.bin'
    switch -CaseSensitive ([Text.Encoding]::ASCII.GetString($sigBytes, 0, 2)) {
        'ED' { & $openssl dgst -blake2b512 -binary -out $msg $file 2>$null; if ($LASTEXITCODE -ne 0) { return $null } }
        'Ed' { Copy-Item -LiteralPath $file -Destination $msg }
        default { return $null }
    }
    & $openssl pkeyutl -verify -pubin -inkey (Join-Path $d 'pk.pem') -rawin -in $msg `
        -sigfile (Join-Path $d 'sig64.bin') *> $null
    if ($LASTEXITCODE -ne 0) { return $null }
    $globalMessage = [byte[]]$sigBytes[10..73] + [Text.Encoding]::UTF8.GetBytes($trusted)
    [IO.File]::WriteAllBytes((Join-Path $d 'global.msg'), [byte[]]$globalMessage)
    [IO.File]::WriteAllBytes((Join-Path $d 'global.bin'), $globalBytes)
    & $openssl pkeyutl -verify -pubin -inkey (Join-Path $d 'pk.pem') -rawin -in (Join-Path $d 'global.msg') `
        -sigfile (Join-Path $d 'global.bin') *> $null
    if ($LASTEXITCODE -ne 0) { return $null }
    return $trusted
}

# Steps 2 and 3: the signed manifest for <version>, then this platform's archive checked against
# it. Returns the archive's path in <work>; fails, installing nothing, on any mismatch.
function Get-VerifiedArchive([string]$base, [string]$version, [string]$pubkey, [string]$platform, [string]$work) {
    $product = 'genefox-cli'
    $manifest = Join-Path $work 'manifest.json'
    $signature = Join-Path $work 'manifest.json.minisig'
    if (-not (Get-Remote "$base/$version/manifest.json" $manifest)) { Fail "no manifest for $version at $base/$version/" }
    if (-not (Get-Remote "$base/$version/manifest.json.minisig" $signature)) { Fail "no signature for the $version manifest" }
    try {
        $trusted = Test-Minisign $manifest $signature $pubkey $work
    } catch {
        if ("$_" -eq 'no-verifier') {
            Fail 'cannot verify the release signature: install minisign (winget install jedisct1.minisign) or Git for Windows (which ships OpenSSL 3), then re-run. Nothing was installed.'
        }
        throw
    }
    if ($null -eq $trusted) { Fail "the $version manifest's signature does NOT verify against GeneFox's release key. Nothing was installed." }
    if (" $trusted " -notlike "* product:$product *") { Fail "the signature is for another product ($trusted). Nothing was installed." }
    if (" $trusted " -notlike "* version:$version *") { Fail "the signature names another version ($trusted), not $version. Nothing was installed." }
    $manifestLines = [IO.File]::ReadAllLines($manifest)
    if ($manifestLines -cnotcontains "  `"id`": `"$product`",") { Fail "the manifest is not a $product manifest" }
    if ($manifestLines -cnotcontains "  `"version`": `"$version`",") { Fail "the manifest does not describe $version" }
    Say "verified the signed manifest for $product $version"

    $line = $manifestLines | Where-Object { $_.StartsWith("    {`"id`": `"$platform`",") } | Select-Object -First 1
    if (-not $line) { Fail "$version has no build for $platform" }
    $entry = $line.TrimEnd(',') | ConvertFrom-Json
    $filename = "genefox-cli-$version-$platform.zip"
    if ($entry.filename -cne $filename) { Fail "unexpected artefact name '$($entry.filename)'" }
    if ($entry.path -cne "$version/$filename") { Fail "unexpected artefact path '$($entry.path)'" }
    if ($entry.sha256 -cnotmatch '^[0-9a-f]{64}$') { Fail "the manifest has no usable SHA-256 for $filename" }
    Say "downloading $filename"
    $archive = Join-Path $work $filename
    if (-not (Get-Remote "$base/$($entry.path)" $archive)) { Fail "could not download $base/$($entry.path)" }
    if ((Get-Item -LiteralPath $archive).Length -ne [int64]$entry.sizeBytes) { Fail "$filename has the wrong size. Nothing was installed." }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() -cne $entry.sha256) {
        Fail "$filename does not match the signed SHA-256. Nothing was installed."
    }
    Say 'SHA-256 matches the signed manifest'
    return $archive
}
'@

# The elevated helper step's own pieces. Defined here too, so the step can be
# exercised unelevated against a test root (Install-HelperStaged -DryRun).
$GeneFoxHelperStage = @'
$GENEFOX_TRUSTED_SIDS = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')

# Whether only SYSTEM, Administrators and TrustedInstaller can change <path>: the owner is one of
# them, and no other account is allowed any right that writes, deletes or re-permissions it.
function Test-AdminOnly([string]$path) {
    try { $acl = Get-Acl -LiteralPath $path } catch { return $false }
    try {
        $owner = (New-Object Security.Principal.NTAccount($acl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
    } catch { return $false }
    if ($GENEFOX_TRUSTED_SIDS -notcontains $owner) { return $false }
    $writes = [Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteExtendedAttributes, WriteAttributes, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -ne 'Allow') { continue }
        if (($rule.FileSystemRights -band $writes) -eq 0) { continue }
        if ($GENEFOX_TRUSTED_SIDS -notcontains $rule.IdentityReference.Value) { return $false }
    }
    return $true
}

# Owner Administrators; SYSTEM and Administrators full control; inheritance from above cut.
function Protect-AdminOnly([string]$path) {
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')))
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $rule = New-Object Security.AccessControl.FileSystemAccessRule(
            (New-Object Security.Principal.SecurityIdentifier($sid)), 'FullControl',
            'ContainerInherit, ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $path -AclObject $acl
}

function Test-ReparsePoint([string]$path) {
    $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    return [bool]($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))
}

# The helper step: everything verified again, in a folder only administrators can change, then
# `genefox helper install` (or uninstall) run from it. <stagingRoot> is %ProgramData%\GeneFox\
# HelperStaging for real. -DryRun (tests, unelevated) applies no ACL and runs nothing.
function Install-HelperStaged([string]$mode, [string]$version, [string]$base, [string]$pubkey, [string]$platform,
                              [string]$project, [string]$apiKey, [string]$stagingRoot, [string]$adminPrompt = '',
                              [switch]$DryRun) {
    $parent = Split-Path -Parent $stagingRoot
    foreach ($path in @($parent, $stagingRoot)) {
        if (-not (Test-Path -LiteralPath $path)) { New-Item -ItemType Directory -Path $path | Out-Null }
        if (Test-ReparsePoint $path) { Fail "$path is a link or junction; refusing to stage there. Nothing was installed." }
    }
    if (-not $DryRun) { Protect-AdminOnly $stagingRoot }
    $stage = Join-Path $stagingRoot ([Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    try {
        if (-not $DryRun) {
            Protect-AdminOnly $stage
            if (-not (Test-AdminOnly $stage)) { Fail "the staging folder $stage is not administrators-only. Nothing was installed." }
        }
        $archive = Get-VerifiedArchive $base $version $pubkey $platform $stage
        $unpack = Join-Path $stage 'unpack'
        Expand-Archive -LiteralPath $archive -DestinationPath $unpack
        # The helper is genefox.exe itself.
        $exe = Join-Path $unpack "genefox-cli-$version-$platform\bin\genefox.exe"
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { Fail "the $version release has no genefox.exe. Nothing was installed." }
        $arguments = @('helper', $mode)
        if ($mode -eq 'install' -and $project -and $apiKey) {
            $arguments += @('--project', $project, '--api-key', $apiKey)
            if ($adminPrompt -eq 'strict') { $arguments += '--strict-admin-prompt' }
            if ($adminPrompt -eq 'default') { $arguments += '--admin-prompt-default' }
        }
        if ($DryRun) {
            Say "verified in $stage; would run genefox helper $mode"
            return
        }
        & $exe @arguments
        if ($LASTEXITCODE -ne 0) { Fail "genefox helper $mode exited $LASTEXITCODE" }
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
}
'@

# Where the elevated step may find a verifier: only in administrators-only locations. A program
# on your PATH, or in a folder you can write, could be replaced by anything running as you, and
# would then run elevated.
$GeneFoxAdminVerifiers = @'
function Find-Minisign {
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $root) { continue }
        foreach ($candidate in @((Join-Path $root 'minisign\minisign.exe'), (Join-Path $root 'Minisign\minisign.exe'))) {
            if ((Test-Path -LiteralPath $candidate -PathType Leaf) -and (Test-AdminOnly $candidate) -and
                (Test-AdminOnly (Split-Path -Parent $candidate))) { return $candidate }
        }
    }
    return $null
}
function Find-OpenSSL3 {
    $ErrorActionPreference = 'Continue'
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $root) { continue }
        $candidate = Join-Path $root 'Git\usr\bin\openssl.exe'
        if ((Test-Path -LiteralPath $candidate -PathType Leaf) -and (Test-AdminOnly $candidate) -and
            (Test-AdminOnly (Split-Path -Parent $candidate))) {
            $banner = & $candidate version 2>$null
            if ($banner -match '^OpenSSL 3') { return $candidate }
        }
    }
    return $null
}
'@

. ([ScriptBlock]::Create($GeneFoxShared))
. ([ScriptBlock]::Create($GeneFoxHelperStage))

# The unelevated install's verifiers: minisign on PATH, else OpenSSL 3 on PATH or Git's.
function Find-Minisign {
    $found = Get-Command minisign.exe -ErrorAction SilentlyContinue
    if ($found) { return $found.Source }
    return $null
}

function Find-OpenSSL3 {
    $ErrorActionPreference = 'Continue'  # native calls; see Invoke-Native
    $candidates = @()
    $onPath = Get-Command openssl.exe -ErrorAction SilentlyContinue
    if ($onPath) { $candidates += $onPath.Source }
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, (Join-Path $env:LOCALAPPDATA 'Programs'))) {
        if ($root) { $candidates += (Join-Path $root 'Git\usr\bin\openssl.exe') }
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $banner = & $candidate version 2>$null
            if ($banner -match '^OpenSSL 3') { return $candidate }
        }
    }
    return $null
}

function Get-Platform {
    $arch = $null
    try { $arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() } catch { }
    if (-not $arch) {
        # A 32-bit host on 64-bit Windows reports the real machine in PROCESSOR_ARCHITEW6432.
        $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    }
    switch -Regex ($arch) {
        '^(X64|AMD64)$' { return 'windows-x64' }
        '^(Arm64|ARM64)$' { return 'windows-arm64' }
        default { Fail "no genefox build for Windows on $arch" }
    }
}

# The release key, base and version, settled and checked once for every step.
function Resolve-Release([string]$work) {
    # Windows PowerShell 5.1 may default to TLS 1.0, which storage.googleapis.com refuses.
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

    $pubkey = $GENEFOX_CLI_PUBKEY
    if ($PubkeyFile) {
        if (-not (Test-Path -LiteralPath $PubkeyFile -PathType Leaf)) { Fail "no public key file at $PubkeyFile" }
        $pubkey = ([IO.File]::ReadAllLines($PubkeyFile))[1]
    }
    if (-not $pubkey) { Fail 'this installer has no release public key pinned, so it cannot verify anything. Nothing was installed.' }
    if ($pubkey -notmatch '^[A-Za-z0-9+/]+={0,2}$') { Fail 'the release public key is not base64' }
    $base = if ($Base) { $Base } else { $GENEFOX_CLI_BASE_URL }
    $base = $base.TrimEnd('/')
    if (-not ($base.StartsWith('https://') -or $base.StartsWith('file://'))) {
        Fail 'the release location must be https:// (or file:// for a local copy)'
    }
    # Carried into the elevated step inside a quoted command, so no quote may be in it.
    if ($base.IndexOfAny([char[]]@([char]39, [char]34, [char]96)) -ge 0) { Fail 'the release location may not contain quotes' }

    # ---- 1. which version --------------------------------------------------------------
    $version = $Version
    if (-not $version) {
        $latest = Join-Path $work 'latest.json'
        if (-not (Get-Remote "$base/latest.json" $latest)) { Fail "could not read $base/latest.json" }
        $match = Select-String -LiteralPath $latest -Pattern '^ *"version": "([^"]*)",?$' | Select-Object -First 1
        if ($match) { $version = $match.Matches[0].Groups[1].Value }
    }
    if ($version -like 'v*') { Fail 'pass the version without a leading v (e.g. 1.1.0)' }
    if ($version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$') { Fail "'$version' is not a release version" }
    return @{ Pubkey = $pubkey; Base = $base; Version = $version; Platform = (Get-Platform) }
}

# Whether this run sets up an account helper, however it was asked for: -Helper or
# -HelperHardened, or their GENEFOX_HELPER=1 / GENEFOX_HELPER_HARDENED=1 spellings, which set the
# same switches. Every helper install is gated by this one predicate.
function Test-InstallsHelper { return [bool]($Helper -or $HelperHardened) }

function Install-GeneFoxCli($release, [string]$work) {
    $version = $release.Version
    $platform = $release.Platform
    $archive = Get-VerifiedArchive $release.Base $version $release.Pubkey $platform $work

    # ---- 4. unpack and install ---------------------------------------------------------
    $unpack = Join-Path $work 'unpack'
    Expand-Archive -LiteralPath $archive -DestinationPath $unpack
    $src = Join-Path $unpack "genefox-cli-$version-$platform"
    $exe = Join-Path $src 'bin\genefox.exe'
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf) -or
        -not (Test-Path -LiteralPath (Join-Path $src 'share\genefox\Resources\ScientificResources.json') -PathType Leaf)) {
        Fail 'the archive does not hold the expected layout. Nothing was installed.'
    }
    # Run it from the unpacked copy BEFORE touching the prefix, so a binary this machine
    # cannot run never replaces one that works.
    $null = Invoke-Native $exe @('--version')
    if ($LASTEXITCODE -ne 0) { Fail 'the downloaded genefox does not run on this machine. Nothing was installed.' }
    # The account helper is offered per release: while this genefox's doctor reports
    # "account helper: unavailable", -Helper and -HelperHardened stop here, before anything is
    # changed. A release from before that line prints none and had no such gate.
    if (Test-InstallsHelper) {
        $doctor = @(Invoke-Native $exe @('doctor', '--output-dir', (Join-Path $work 'doctor')))
        if (@($doctor | Where-Object { "$_".TrimEnd() -ceq 'account helper: unavailable' }).Count) {
            Fail "the account helper is not available in GeneFox $version, so -Helper and -HelperHardened cannot set it up. Nothing was installed or changed; run without them to install genefox."
        }
    }

    $bin = Join-Path $Prefix 'bin'
    $share = Join-Path $Prefix 'share'
    New-Item -ItemType Directory -Force -Path $bin, $share | Out-Null
    # The account helper is genefox.exe itself; a genefox-helper.exe an
    # older archive carries is never copied, and the hardened service is installed from its own
    # staged copy, never from here.
    $shipped = @(Get-ChildItem -LiteralPath (Join-Path $src 'bin') | Where-Object { $_.Name -ne 'genefox-helper.exe' })
    # Replace a previous genefox install (and only that): genefox's own names, and every
    # name this archive's bin\ ships (its runtime DLLs).
    $owned = @('genefox.exe', 'genefoxw.exe', 'genefox.commit', 'locus_genefox.resources', 'locus_genefox.bundle', 'locus_GenefoxTools.resources', 'locus_GenefoxTools.bundle') +
        @($shipped | ForEach-Object { $_.Name })
    # A running per-user helper from this prefix holds genefox.exe and bin\'s runtime DLLs: stopped here, as late
    # as possible (everything is verified), and started again when the install ends either way.
    Suspend-UserHelper
    # Set aside, never deleted in place: a genefox still running from this
    # prefix (an MCP server a Claude client started) holds genefox.exe and its DLLs, which Windows
    # lets be renamed but not deleted or overwritten. Each is moved into <prefix>\.genefox-replaced
    # (the same volume), so the running server keeps its files and the new ones take the names.
    # All or nothing: if anything cannot be moved (a file open without delete sharing), what was
    # moved goes back and the install stops with the old install whole. The next install clears
    # what is no longer in use.
    $aside = Join-Path $Prefix '.genefox-replaced'
    Clear-SetAside $aside
    $shareGenefox = Join-Path $share 'genefox'
    $targets = @(($owned | Sort-Object -Unique) | ForEach-Object { Join-Path $bin $_ }) + @($shareGenefox)
    Move-Aside @($targets | Where-Object { Test-Path -LiteralPath $_ }) $aside
    # A `genefox update` whose undo failed leaves this marker; this full install clears it.
    $updateMarker = Join-Path $Prefix '.genefox-update-inconsistent'
    if (Test-Path -LiteralPath $updateMarker) { Remove-Item -LiteralPath $updateMarker -Force }
    Copy-Item -LiteralPath (Join-Path $src 'share\genefox') -Destination $shareGenefox -Recurse
    $shipped | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $bin -Recurse
    }

    # ---- 5. PATH and smoke -------------------------------------------------------------
    $installedExe = Join-Path $bin 'genefox.exe'
    $installed = Invoke-Native $installedExe @('--version')
    if ($LASTEXITCODE -ne 0) { Fail 'the installed genefox did not run' }
    Say "installed $installed at $installedExe"
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $entries = @(if ($userPath) { $userPath.Split(';') | Where-Object { $_ } })
    if ($entries | Where-Object { $_.TrimEnd('\') -ieq $bin.TrimEnd('\') }) {
        # Already on the user PATH.
    } elseif ($NoModifyPath -or $env:GENEFOX_NO_MODIFY_PATH -eq '1') {
        Say "add $bin to your PATH to run genefox by name"
    } else {
        [Environment]::SetEnvironmentVariable('Path', (($entries + $bin) -join ';'), 'User')
        Say "added $bin to your user PATH; open a new terminal to run genefox by name"
    }
}

# What earlier installs set aside, deleted where nothing holds it any more.
function Clear-SetAside([string]$aside) {
    if (-not (Test-Path -LiteralPath $aside)) { return }
    Get-ChildItem -LiteralPath $aside -Force | ForEach-Object {
        try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop } catch { }
    }
}

# Moves each path into $aside under a fresh name, or none of them: on the first that cannot be
# moved, the ones already moved go back and the install stops.
function Move-Aside([string[]]$paths, [string]$aside) {
    if ($paths.Count -eq 0) { return }
    New-Item -ItemType Directory -Force -Path $aside | Out-Null
    $moved = @()
    foreach ($path in $paths) {
        $destination = Join-Path $aside ([guid]::NewGuid().ToString('N') + '-' + (Split-Path -Leaf $path))
        try {
            Move-Item -LiteralPath $path -Destination $destination -ErrorAction Stop
            $moved += , @($path, $destination)
        } catch {
            [array]::Reverse($moved)
            foreach ($pair in $moved) { Move-Item -LiteralPath $pair[1] -Destination $pair[0] -ErrorAction SilentlyContinue }
            Fail "$path is in use and cannot be replaced; close the program using it and run the installer again. Nothing was changed."
        }
    }
    foreach ($pair in $moved) {
        try { Remove-Item -LiteralPath $pair[1] -Recurse -Force -ErrorAction Stop } catch { }
    }
}

# The helper's Firebase project id and web API key, validated (they are passed to `genefox helper`
# as arguments): -HelperProject and -HelperApiKey, else the pinned ones.
function Get-HelperConfiguration {
    $project = if ($HelperProject) { $HelperProject } else { $GENEFOX_HELPER_PROJECT }
    $apiKey = if ($HelperApiKey) { $HelperApiKey } else { $GENEFOX_HELPER_API_KEY }
    if ($project -and $project -notmatch '^[a-z][a-z0-9-]{4,28}[a-z0-9]$') { Fail "'$project' is not a Firebase project id" }
    if ($apiKey -and $apiKey -notmatch '^AIza[0-9A-Za-z_-]{35}$') { Fail 'the helper API key is not a Firebase web API key' }
    return @{ Project = $project; ApiKey = $apiKey }
}

# ---- the per-user account helper ------------------------------------
# It is this prefix's genefox.exe, run as `genefox helper run`, and
# started at sign-in by a value under this account's Run key:
# "<prefix>\bin\genefoxw.exe" helper start (earlier, genefox.exe). An earlier
# version's was bin\genefox-helper.exe, with the value "<genefox-helper.exe>" start;
# Move-LegacyUserHelper moves it to genefox.exe.
$HELPER_RUN_VALUE = 'GeneFoxHelper'

function Get-GenefoxExe { return Join-Path (Join-Path $Prefix 'bin') 'genefox.exe' }
# genefox with no window: a Windows-subsystem launcher that runs the
# genefox.exe beside it with its arguments and CREATE_NO_WINDOW. Explorer starts Run values at
# sign-in with no console, so genefox.exe itself gets a console window for as long as
# `helper start` runs (measured); genefoxw.exe gets none.
function Get-GenefoxwExe { return Join-Path (Join-Path $Prefix 'bin') 'genefoxw.exe' }
function Get-LegacyHelperExe { return Join-Path (Join-Path $Prefix 'bin') 'genefox-helper.exe' }

function Get-HelperRunKey {
    # Tests only: a key of their own under HKCU\Software\GeneFoxTest, never the real Run key.
    if ($HelperUserTestRoot) { return "HKCU:\Software\GeneFoxTest\$(Split-Path -Leaf $HelperUserTestRoot)\Run" }
    return 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
}

function Get-HelperRunEntry {
    try { return (Get-ItemProperty -LiteralPath (Get-HelperRunKey) -Name $HELPER_RUN_VALUE -ErrorAction Stop).$HELPER_RUN_VALUE }
    catch { return $null }
}

# The sign-in entry: `"<genefoxw.exe>" helper start`, so nothing shows at sign-in; with an
# archive that has no genefoxw.exe (an older release), `"<genefox.exe>" helper start` as before.
function Get-HelperRunCommand {
    $launcher = if (Test-Path -LiteralPath (Get-GenefoxwExe) -PathType Leaf) { Get-GenefoxwExe } else { Get-GenefoxExe }
    return "`"$launcher`" helper start"
}

function Set-HelperRunEntry {
    $key = Get-HelperRunKey
    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }
    New-ItemProperty -LiteralPath $key -Name $HELPER_RUN_VALUE -Value (Get-HelperRunCommand) -PropertyType String -Force | Out-Null
}

# An update rewrites this prefix's sign-in entry to the current form: an
# earlier version's `"<genefox.exe>" helper start` becomes `"<genefoxw.exe>" helper start`. Only
# a value this installer wrote for this prefix is touched; no value, or anyone else's, is left.
function Update-HelperRunEntry {
    $entry = Get-HelperRunEntry
    if ($null -eq $entry) { return }
    $ours = @("`"$(Get-GenefoxExe)`" helper start", "`"$(Get-GenefoxwExe)`" helper start")
    if (-not ($ours | Where-Object { $_ -ieq $entry })) { return }
    $wanted = Get-HelperRunCommand
    if ($entry -ceq $wanted) { return }
    Set-HelperRunEntry
    if ($wanted -like '*genefoxw.exe*') { Say 'the per-user helper now starts at sign-in with no window (genefoxw.exe)' }
}

function Remove-HelperRunEntry {
    if ($null -ne (Get-HelperRunEntry)) { Remove-ItemProperty -LiteralPath (Get-HelperRunKey) -Name $HELPER_RUN_VALUE }
}

# The helper's stable copies and its supplier ledger: since the Claude extension
# can supply the per-user helper too, each install that bundles it registers its own genefox, and the
# Run value then runs a copy from here. Tests use a folder under their root.
function Get-HelperBundlesRoot {
    if ($HelperUserTestRoot) { return Join-Path $HelperUserTestRoot 'HelperBundles' }
    return Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'GeneFox\HelperBundles'
}

function Test-HelperSuppliers { return Test-Path -LiteralPath (Join-Path (Get-HelperBundlesRoot) 'suppliers.json') -PathType Leaf }

# Whether the Run value runs a copy from the store (installs supply the helper) rather than this prefix.
function Test-HelperRunEntryInStore {
    $entry = Get-HelperRunEntry
    if ($null -eq $entry) { return $false }
    $root = (Get-HelperBundlesRoot).TrimEnd('\') + '\'
    return $entry.TrimStart('"').StartsWith($root, [StringComparison]::OrdinalIgnoreCase)
}

# Elevated (review M2): an elevated token's default owner is Administrators, so a per-user helper
# set up, started or removed from it would not be this account's. GENEFOX_TEST_ELEVATED (tests,
# with -HelperUserTestRoot) only makes this refuse; it can never make it allow.
function Test-Elevated {
    if ($HelperUserTestRoot -and $env:GENEFOX_TEST_ELEVATED -eq '1') { return $true }
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-NotElevated {
    if (Test-Elevated) {
        Fail ('run this from a normal (not elevated) PowerShell: the per-user helper runs as you, without ' +
            'administrator rights; for the service, use -HelperHardened.')
    }
}

# This prefix's per-user helper, owned by this account (review L4): genefox.exe at exactly this
# path whose command line is `helper run`, or an earlier version's genefox-helper.exe at exactly
# its path. Never any other genefox command (an MCP server, say), never another program, never
# another account's process.
function Get-UserHelperProcess {
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $genefox = Get-GenefoxExe
    $legacy = Get-LegacyHelperExe
    $helperRun = '^\s*"?' + [regex]::Escape($genefox) + '"?\s+helper\s+run(\s|$)'
    return @(Get-CimInstance Win32_Process -Filter "Name = 'genefox.exe' OR Name = 'genefox-helper.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and
            ((($_.ExecutablePath -ieq $genefox) -and ($_.CommandLine -match $helperRun)) -or ($_.ExecutablePath -ieq $legacy)) -and
            ((Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid -ErrorAction SilentlyContinue).Sid -eq $me) })
}

function Stop-UserHelper {
    foreach ($process in (Get-UserHelperProcess)) {
        Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
        Wait-Process -Id $process.ProcessId -Timeout 5 -ErrorAction SilentlyContinue
    }
}

function Test-UserHelperRunning { return [bool](@(Get-UserHelperProcess).Count) }

# This prefix's per-user helper, if it is running, is stopped before bin\ is replaced, and
# Resume-UserHelper starts it again when the install ends, succeeded or failed, as long as its
# Run value and its program are still there. Only a helper that was running is started (review
# L1): an update never starts one the user did not already have.
$script:ResumeUserHelper = $false

function Suspend-UserHelper {
    if (Test-UserHelperRunning) {
        Stop-UserHelper
        $script:ResumeUserHelper = $true
        Say 'stopped this account''s per-user helper while its folder is updated; it starts again afterwards'
    }
}

function Resume-UserHelper {
    if (-not $script:ResumeUserHelper) { return }
    $script:ResumeUserHelper = $false
    $entry = Get-HelperRunEntry
    # Retired (-HelperHardened) or removed: nothing to start.
    if ($null -eq $entry) { return }
    # An install that failed before Move-LegacyUserHelper leaves an earlier version's helper as it was.
    $legacy = Get-LegacyHelperExe
    $started = if (($entry -like '*genefox-helper.exe*') -and (Test-Path -LiteralPath $legacy -PathType Leaf)) {
        Invoke-UserHelper @('start') $legacy
    } elseif (Test-Path -LiteralPath (Get-GenefoxExe) -PathType Leaf) {
        Invoke-UserHelper @('start')
    } else { 1 }
    if ($started -ne 0) {
        Say 'could not start the per-user helper again; it starts at your next sign-in, or run genefox helper start'
    }
}

# Runs `genefox helper` (or, given an earlier version's genefox-helper.exe, that) with these
# arguments, showing what it prints, and returns its exit code; under -HelperUserTestRoot it only
# says it would (the API key value is never shown).
function Invoke-UserHelper([string[]]$arguments, [string]$legacyExe = '') {
    $shown = (@($arguments | Where-Object { $_ -notmatch '^AIza' })) -join ' '
    if ($HelperUserTestRoot) {
        if ($legacyExe) { Say "would run genefox-helper $shown" } else { Say "would run genefox helper $shown" }
        return 0
    }
    if ($legacyExe) { Invoke-Native $legacyExe $arguments | ForEach-Object { Say $_ } }
    else { Invoke-Native (Get-GenefoxExe) (@('helper') + $arguments) | ForEach-Object { Say $_ } }
    return $LASTEXITCODE
}

# An earlier version's per-user helper (bin\genefox-helper.exe, with its Run value) becomes
# genefox.exe's: the old program, stopped already (Suspend-UserHelper), is deleted, and the Run
# value is rewritten to `"<genefox.exe>" helper start`. Its folder and sign-in stay as they are:
# `genefox helper run` uses the same ones. A genefox-helper.exe with no Run value is left alone,
# as before.
function Move-LegacyUserHelper {
    $legacy = Get-LegacyHelperExe
    if (-not (Test-Path -LiteralPath $legacy -PathType Leaf) -or $null -eq (Get-HelperRunEntry)) { return }
    Stop-UserHelper
    Remove-Item -LiteralPath $legacy -Force
    Set-HelperRunEntry
    Say 'moved the per-user helper into genefox.exe (genefox helper); its sign-in is kept'
}

# -Helper: the per-user helper, set up and started, with its sign-in entry.
function Install-HelperUser($configuration) {
    Assert-NotElevated
    Move-LegacyUserHelper
    $arguments = @('setup')
    if ($configuration.Project -and $configuration.ApiKey) {
        $arguments += @('--project', $configuration.Project, '--api-key', $configuration.ApiKey)
    }
    if ((Invoke-UserHelper $arguments) -ne 0) { Fail 'genefox helper setup did not finish' }
    $script:ResumeUserHelper = $false
    if (Test-HelperSuppliers) {
        # Installs supply the helper: this prefix registers its genefox as one of
        # them (cli:direct, the name -UninstallHelper removes), and never takes over the Run value.
        $bin = Split-Path -Parent (Get-GenefoxExe)
        if ((Invoke-UserHelper @('install', '--user', '--supplier', 'cli:direct', '--from', $bin)) -ne 0) {
            Fail 'genefox helper install --user did not register this prefix with the helper'
        }
    } else {
        Set-HelperRunEntry
        if ((Invoke-UserHelper @('start')) -ne 0) { Fail 'genefox helper start did not start the helper' }
    }
    Say 'the GeneFox account helper is set up for this account (no administrator approval); it starts when you sign in'
    if (-not ($configuration.Project -and $configuration.ApiKey)) {
        Say 'it has no account configuration, so it cannot link yet; re-run with -HelperProject and -HelperApiKey'
    }
    Say "next: `"$(Get-GenefoxExe)`" helper link"
}

# -UninstallHelper (and before -HelperHardened): signs the per-user helper out, never the service
# (`unlink --per-user`, review M1), starting it first if it is not running; stops it; deletes its
# folder and credential; removes its sign-in entry and an earlier version's program. genefox.exe
# stays. No download. Nothing is run when no per-user helper was set up (no Run value and no
# earlier program).
function Uninstall-HelperUser {
    Assert-NotElevated
    if (Test-HelperSuppliers) {
        # Installs supply the helper: this prefix removes only its own registration
        # (adopted as cli:direct); the last one out signs it out and removes its credential and Run value.
        $removed = Invoke-UserHelper @('uninstall', '--user', '--supplier', 'cli:direct')
        if ($removed -eq 3) {
            Say 'this prefix does not supply the per-user helper, which other installs (such as the Claude extension) do; it is left as it is'
            return
        }
        if ($removed -ne 0) { Fail 'genefox helper uninstall --user did not finish; nothing else was removed' }
        Say 'this prefix no longer supplies the per-user GeneFox account helper'
        return
    }
    $legacy = Get-LegacyHelperExe
    $legacyExe = if (Test-Path -LiteralPath $legacy -PathType Leaf) { $legacy } else { '' }
    $setUp = $legacyExe -or ($null -ne (Get-HelperRunEntry))
    if ($setUp -and ($legacyExe -or (Test-Path -LiteralPath (Get-GenefoxExe) -PathType Leaf))) {
        $unlinked = Invoke-UserHelper @('unlink', '--per-user') $legacyExe
        # 3: not running. Started to be signed out, so the link is revoked at GeneFox too.
        if ($unlinked -eq 3 -and (Invoke-UserHelper @('start') $legacyExe) -eq 0) {
            $unlinked = Invoke-UserHelper @('unlink', '--per-user') $legacyExe
        }
        if ($unlinked -ne 0) {
            Say ("could not sign the per-user helper out here, so GeneFox may still list this computer's link: " +
                "remove it from your account's linked computers when that screen is available")
        }
        Stop-UserHelper
        if ((Invoke-UserHelper @('remove-data') $legacyExe) -ne 0) { Fail "genefox helper remove-data did not remove the helper's folder" }
    }
    if ($legacyExe) { Remove-Item -LiteralPath $legacyExe -Force }
    # A Run value that runs a copy from the store belongs to the installs that supply the helper.
    if (-not (Test-HelperRunEntryInStore)) { Remove-HelperRunEntry }
    Say 'the per-user GeneFox account helper and its credential are removed'
}

# The elevated helper step's whole program: the shared checks, the staging step and the
# admin-only verifiers, then one call. Every value in the call was validated above, and none can
# carry a quote. Compressed, so it fits a command line as -EncodedCommand.
function Get-HelperCommand([string]$mode, $release, [string]$project, [string]$apiKey, [string]$adminPrompt) {
    $call = "try { Install-HelperStaged '$mode' '$($release.Version)' '$($release.Base)' '$($release.Pubkey)' " +
        "'$($release.Platform)' '$project' '$apiKey' (Join-Path `$env:ProgramData 'GeneFox\HelperStaging') '$adminPrompt'; exit 0 } " +
        "catch { Write-Host `$_.Exception.Message -ForegroundColor Red; Read-Host 'Press Enter to close'; exit 1 }"
    $program = "`$ErrorActionPreference = 'Stop'`nSet-StrictMode -Version 2`n" + $GeneFoxShared + "`n" +
        $GeneFoxHelperStage + "`n" + $GeneFoxAdminVerifiers + "`n" + $call
    $bytes = [Text.Encoding]::UTF8.GetBytes($program)
    $buffer = New-Object IO.MemoryStream
    $gzip = New-Object IO.Compression.GZipStream($buffer, [IO.Compression.CompressionMode]::Compress)
    $gzip.Write($bytes, 0, $bytes.Length)
    $gzip.Close()
    $payload = [Convert]::ToBase64String($buffer.ToArray())
    $bootstrap = "`$z = New-Object IO.Compression.GZipStream((New-Object IO.MemoryStream(,[Convert]::FromBase64String('$payload'))), " +
        "[IO.Compression.CompressionMode]::Decompress); `$r = New-Object IO.StreamReader(`$z, [Text.Encoding]::UTF8); " +
        "Invoke-Expression `$r.ReadToEnd()"
    return [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($bootstrap))
}

function Invoke-HelperStep([string]$mode, $release) {
    # Only 'strict', 'default' or nothing reaches the elevated step's command (validated like the others).
    $adminPrompt = ''
    if ($mode -eq 'install' -and $HelperStrictAdminPrompt) { $adminPrompt = 'strict' }
    if ($mode -eq 'install' -and $HelperAdminPromptDefault) { $adminPrompt = 'default' }
    # Tests only, with -HelperUserTestRoot: the elevated step is never run; GENEFOX_TEST_HARDENED
    # says how it ends ('declined' as a refused UAC prompt, anything else as installed).
    if ($HelperUserTestRoot) {
        if ($env:GENEFOX_TEST_HARDENED -eq 'declined') { Fail 'the account helper step did not finish (exit 1223); see its window for why' }
        Say "would run the elevated helper step: $mode$(if ($adminPrompt) { " ($adminPrompt admin prompt)" })"
        return
    }
    $configuration = Get-HelperConfiguration
    $project = $configuration.Project
    $apiKey = $configuration.ApiKey
    $encoded = Get-HelperCommand $mode $release $project $apiKey $adminPrompt
    Say "the account helper needs administrator approval to $mode; approve the prompt to continue"
    $child = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -Wait -PassThru `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'RemoteSigned', '-EncodedCommand', $encoded)
    if ($child.ExitCode -ne 0) { Fail "the account helper step did not finish (exit $($child.ExitCode)); see its window for why" }
    if ($mode -eq 'install') {
        Say 'the GeneFox account helper is installed'
        if (-not ($project -and $apiKey)) {
            Say 'it runs without an account configuration, so it cannot link yet; re-run with -HelperProject and -HelperApiKey'
        }
        Say "next: `"$(Get-GenefoxExe)`" helper link"
    } else {
        Say 'the GeneFox account helper and its credential are removed'
    }
}

$work = Join-Path ([IO.Path]::GetTempPath()) ('genefox-install-' + [Guid]::NewGuid().ToString('N').Substring(0, 12))
try {
    $helperSteps = @(@($Helper.IsPresent, $HelperHardened.IsPresent, $UninstallHelper.IsPresent,
        $UninstallHelperHardened.IsPresent) | Where-Object { $_ })
    if ($helperSteps.Count -gt 1) { Fail 'choose one of -Helper, -HelperHardened, -UninstallHelper or -UninstallHelperHardened' }
    if ($HelperStrictAdminPrompt -and -not $HelperHardened) { Fail '-HelperStrictAdminPrompt goes with -HelperHardened (the service), not on its own' }
    if ($HelperAdminPromptDefault -and -not $HelperHardened) { Fail '-HelperAdminPromptDefault goes with -HelperHardened (the service), not on its own' }
    if ($HelperStrictAdminPrompt -and $HelperAdminPromptDefault) { Fail 'choose one of -HelperStrictAdminPrompt or -HelperAdminPromptDefault' }
    if ($UninstallHelper) {
        # Nothing to download: the per-user helper is removed from this prefix and this account.
        Uninstall-HelperUser
        return
    }
    # Checked before anything is downloaded or installed.
    if ($Helper) { Assert-NotElevated }
    $configuration = if ($Helper -or $HelperHardened -or $UninstallHelperHardened) { Get-HelperConfiguration } else { $null }
    New-Item -ItemType Directory -Path $work | Out-Null
    $release = Resolve-Release $work
    if ($HelperDryRunRoot) {
        . ([ScriptBlock]::Create($GeneFoxAdminVerifiers))
        Install-HelperStaged 'install' $release.Version $release.Base $release.Pubkey $release.Platform '' '' $HelperDryRunRoot -DryRun
    } elseif ($UninstallHelperHardened) {
        Invoke-HelperStep 'uninstall' $release
    } else {
        Install-GeneFoxCli $release $work
        if ($Helper) { Install-HelperUser $configuration }
        elseif (-not $HelperHardened) { Move-LegacyUserHelper; Update-HelperRunEntry }
        if ($HelperHardened) {
            # One helper per account, the one chosen. The service is installed first;
            # only once it is (the UAC prompt accepted, the step finished) is a per-user helper
            # retired, signed out and removed, so declining the prompt leaves the user with the
            # helper they had.
            Invoke-HelperStep 'install' $release
            if ((Test-Path -LiteralPath (Get-LegacyHelperExe) -PathType Leaf) -or $null -ne (Get-HelperRunEntry)) {
                Say 'the service is installed; retiring this account''s per-user helper'
                Uninstall-HelperUser
            }
        }
    }
    Resume-UserHelper
} catch {
    # Whatever failed, a per-user helper stopped for this install runs again if its program is intact.
    Resume-UserHelper
    Write-Host $_.Exception.Message -ForegroundColor Red
    # As a script file, a failure is exit 1. Through `irm | iex` there is no script file,
    # and `exit` would close the user's shell, so the error is reported and the script stops.
    if ($PSCommandPath) { exit 1 }
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

# SIG # Begin signature block
# MII9igYJKoZIhvcNAQcCoII9ezCCPXcCAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCAN4wcMHgj3T5Za
# rJ6K9Nd1pd8IF6OSg25iokr8KF4fOaCCIkwwggXMMIIDtKADAgECAhBUmNLR1FsZ
# lUgTecgRwIeZMA0GCSqGSIb3DQEBDAUAMHcxCzAJBgNVBAYTAlVTMR4wHAYDVQQK
# ExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xSDBGBgNVBAMTP01pY3Jvc29mdCBJZGVu
# dGl0eSBWZXJpZmljYXRpb24gUm9vdCBDZXJ0aWZpY2F0ZSBBdXRob3JpdHkgMjAy
# MDAeFw0yMDA0MTYxODM2MTZaFw00NTA0MTYxODQ0NDBaMHcxCzAJBgNVBAYTAlVT
# MR4wHAYDVQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xSDBGBgNVBAMTP01pY3Jv
# c29mdCBJZGVudGl0eSBWZXJpZmljYXRpb24gUm9vdCBDZXJ0aWZpY2F0ZSBBdXRo
# b3JpdHkgMjAyMDCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBALORKgeD
# Bmf9np3gx8C3pOZCBH8Ppttf+9Va10Wg+3cL8IDzpm1aTXlT2KCGhFdFIMeiVPvH
# or+Kx24186IVxC9O40qFlkkN/76Z2BT2vCcH7kKbK/ULkgbk/WkTZaiRcvKYhOuD
# PQ7k13ESSCHLDe32R0m3m/nJxxe2hE//uKya13NnSYXjhr03QNAlhtTetcJtYmrV
# qXi8LW9J+eVsFBT9FMfTZRY33stuvF4pjf1imxUs1gXmuYkyM6Nix9fWUmcIxC70
# ViueC4fM7Ke0pqrrBc0ZV6U6CwQnHJFnni1iLS8evtrAIMsEGcoz+4m+mOJyoHI1
# vnnhnINv5G0Xb5DzPQCGdTiO0OBJmrvb0/gwytVXiGhNctO/bX9x2P29Da6SZEi3
# W295JrXNm5UhhNHvDzI9e1eM80UHTHzgXhgONXaLbZ7LNnSrBfjgc10yVpRnlyUK
# xjU9lJfnwUSLgP3B+PR0GeUw9gb7IVc+BhyLaxWGJ0l7gpPKWeh1R+g/OPTHU3mg
# trTiXFHvvV84wRPmeAyVWi7FQFkozA8kwOy6CXcjmTimthzax7ogttc32H83rwjj
# O3HbbnMbfZlysOSGM1l0tRYAe1BtxoYT2v3EOYI9JACaYNq6lMAFUSw0rFCZE4e7
# swWAsk0wAly4JoNdtGNz764jlU9gKL431VulAgMBAAGjVDBSMA4GA1UdDwEB/wQE
# AwIBhjAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBTIftJqhSobyhmYBAcnz1AQ
# T2ioojAQBgkrBgEEAYI3FQEEAwIBADANBgkqhkiG9w0BAQwFAAOCAgEAr2rd5hnn
# LZRDGU7L6VCVZKUDkQKL4jaAOxWiUsIWGbZqWl10QzD0m/9gdAmxIR6QFm3FJI9c
# Zohj9E/MffISTEAQiwGf2qnIrvKVG8+dBetJPnSgaFvlVixlHIJ+U9pW2UYXeZJF
# xBA2CFIpF8svpvJ+1Gkkih6PsHMNzBxKq7Kq7aeRYwFkIqgyuH4yKLNncy2RtNwx
# AQv3Rwqm8ddK7VZgxCwIo3tAsLx0J1KH1r6I3TeKiW5niB31yV2g/rarOoDXGpc8
# FzYiQR6sTdWD5jw4vU8w6VSp07YEwzJ2YbuwGMUrGLPAgNW3lbBeUU0i/OxYqujY
# lLSlLu2S3ucYfCFX3VVj979tzR/SpncocMfiWzpbCNJbTsgAlrPhgzavhgplXHT2
# 6ux6anSg8Evu75SjrFDyh+3XOjCDyft9V77l4/hByuVkrrOj7FjshZrM77nq81YY
# uVxzmq/FdxeDWds3GhhyVKVB0rYjdaNDmuV3fJZ5t0GNv+zcgKCf0Xd1WF81E+Al
# GmcLfc4l+gcK5GEh2NQc5QfGNpn0ltDGFf5Ozdeui53bFv0ExpK91IjmqaOqu/dk
# ODtfzAzQNb50GQOmxapMomE2gj4d8yu8l13bS3g7LfU772Aj6PXsCyM2la+YZr9T
# 03u4aUoqlmZpxJTG9F9urJh4iIAGXKKy7aIwggbTMIIEu6ADAgECAhMzAAsdg6uv
# 8RK1DeuAAAAACx2DMA0GCSqGSIb3DQEBDAUAMFoxCzAJBgNVBAYTAlVTMR4wHAYD
# VQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xKzApBgNVBAMTIk1pY3Jvc29mdCBJ
# RCBWZXJpZmllZCBDUyBFT0MgQ0EgMDMwHhcNMjYxMTI1MDM1MDM4WhcNMjYxMTI4
# MDM1MDM4WjCBlDEOMAwGA1UEERMFMjc1NjAxCzAJBgNVBAYTAlVTMRcwFQYDVQQI
# Ew5Ob3J0aCBDYXJvbGluYTEUMBIGA1UEBxMLTW9ycmlzdmlsbGUxIjAgBgNVBAoT
# GVZpbmRoeWEgRGF0YSBTY2llbmNlIEluYy4xIjAgBgNVBAMTGVZpbmRoeWEgRGF0
# YSBTY2llbmNlIEluYy4wggGiMA0GCSqGSIb3DQEBAQUAA4IBjwAwggGKAoIBgQCO
# tjc7KT/+a8OkKZ+b61/lKx3sOzxefX6w8MS+T34e4bUnK7iFniHq/nd7yuN+tMp2
# ITjnjXT90EN/+czbWpq8AeiZCR46PaN1lFt7Q/HRwTwUv66SexOb5LSuflW248iO
# pq7XJdvd8/sxk8mYnqDLSoG/Ie/Pr4FQnMnlW1NUWu69dSRWgRwRztTVoUIrFtfT
# e2b8ou6KviPqBgMgp1h5EWccFHepW47FDdNhdxwp2HKkPrhZMYX+UgcT4OhJZ3jr
# +HGfxqk1bQWU6Z2NgJfShJrD1V+fSBh0RZPJfZE7kQ6QYs4COzJxJMYDVUgHgrVH
# zMKuzQjT62QK23ejc3cJHZyuwWnuFFNxnC16d5ybjdirzoosPxN0Hik6wRiI8VWw
# i4PlEPG7uTu/3MAwNjAA05zG40UIrppnAh/KaVqHPsR7fST5jFyQ/8QrmqsT9Emj
# sE3kpo6zFX8sdDX+e7rrjr7d/U/KjGCfgyw/m/Q/cLbOPnQKBadxx2Y/+jwH8OsC
# AwEAAaOCAdUwggHRMAwGA1UdEwEB/wQCMAAwDgYDVR0PAQH/BAQDAgeAMDwGA1Ud
# JQQ1MDMGCisGAQQBgjdhAQAGCCsGAQUFBwMDBhsrBgEEAYI3YYaYzlyBgJi6eoOc
# wv88g4jT2gQwHQYDVR0OBBYEFCOVnkXERHqWkRyp+e8IBrPESdg7MB8GA1UdIwQY
# MBaAFGtepTTDBcViSiFajqtzYGLUrGOFMGcGA1UdHwRgMF4wXKBaoFiGVmh0dHA6
# Ly93d3cubWljcm9zb2Z0LmNvbS9wa2lvcHMvY3JsL01pY3Jvc29mdCUyMElEJTIw
# VmVyaWZpZWQlMjBDUyUyMEVPQyUyMENBJTIwMDMuY3JsMHQGCCsGAQUFBwEBBGgw
# ZjBkBggrBgEFBQcwAoZYaHR0cDovL3d3dy5taWNyb3NvZnQuY29tL3BraW9wcy9j
# ZXJ0cy9NaWNyb3NvZnQlMjBJRCUyMFZlcmlmaWVkJTIwQ1MlMjBFT0MlMjBDQSUy
# MDAzLmNydDBUBgNVHSAETTBLMEkGBFUdIAAwQTA/BggrBgEFBQcCARYzaHR0cDov
# L3d3dy5taWNyb3NvZnQuY29tL3BraW9wcy9Eb2NzL1JlcG9zaXRvcnkuaHRtMA0G
# CSqGSIb3DQEBDAUAA4ICAQDf/QP2k/nJ+aYgsf4H6MZi0M1lRRYNrm7DRyYfy51O
# cIBoH3Ke0GePQPfmtv2FmPgEuJFXu6sNrx8SvQXbIwgxzTwD/rJjLTqB6p+PJxWn
# wAvtcZK/h4mbI26rykpkbZOae+i+zJonmxuzZFD9r25hIVdfJEz1TNYhoqg4TtqD
# KlHbIyFBl5lJM6xbMs2ZwWOj2bF/Ryv3ofe0bZbfsH5zRRZt+LusGkcaPWs7W4Dq
# 3HKO9WMbd5NkH0Afs4PusLBGHGAOE/wwo7AuhqBYTFEpkunPMAT5XbjzqnxYgd7+
# eRWS+nJ/8u4VQ+gegAUettvMvaP1OSFgfrtz0HeMCKkEzve/PB+kX6CLmYnGxfPV
# 7QXEe/+lemVdNt+ncCmlmkS4neLvlwuc3iEaA6D3a93gWBuiXz4O7GwqA2U0NMVw
# mbTwk5fkHQER2taLXgRLvZDV8zxRBRRZ3puDXGRmJMJQ8auN5RzlcaUDW/A55VlD
# 9LcEIgmxil3fyxVgjDw0wxdK1NkdRiHq9KPXxAgYK6VBLGHMyDc02gay9c6Bfmta
# oRbncVXEXw9O2apDsSwN8iE9Dr1+XSLZ5eojTEqx1y5cETkSJh7F1r2bxo5SMkAo
# zXi7UmqfjhV/inWS6UCKcAtn8uWEcPGT3hjjmafor+jA5DHNMN86AJALwWX05y6x
# WDCCBtMwggS7oAMCAQICEzMACx2Dq6/xErUN64AAAAALHYMwDQYJKoZIhvcNAQEM
# BQAwWjELMAkGA1UEBhMCVVMxHjAcBgNVBAoTFU1pY3Jvc29mdCBDb3Jwb3JhdGlv
# bjErMCkGA1UEAxMiTWljcm9zb2Z0IElEIFZlcmlmaWVkIENTIEVPQyBDQSAwMzAe
# Fw0yNjExMjUwMzUwMzhaFw0yNjExMjgwMzUwMzhaMIGUMQ4wDAYDVQQREwUyNzU2
# MDELMAkGA1UEBhMCVVMxFzAVBgNVBAgTDk5vcnRoIENhcm9saW5hMRQwEgYDVQQH
# EwtNb3JyaXN2aWxsZTEiMCAGA1UEChMZVmluZGh5YSBEYXRhIFNjaWVuY2UgSW5j
# LjEiMCAGA1UEAxMZVmluZGh5YSBEYXRhIFNjaWVuY2UgSW5jLjCCAaIwDQYJKoZI
# hvcNAQEBBQADggGPADCCAYoCggGBAI62NzspP/5rw6Qpn5vrX+UrHew7PF59frDw
# xL5Pfh7htScruIWeIer+d3vK4360ynYhOOeNdP3QQ3/5zNtamrwB6JkJHjo9o3WU
# W3tD8dHBPBS/rpJ7E5vktK5+VbbjyI6mrtcl293z+zGTyZieoMtKgb8h78+vgVCc
# yeVbU1Ra7r11JFaBHBHO1NWhQisW19N7Zvyi7oq+I+oGAyCnWHkRZxwUd6lbjsUN
# 02F3HCnYcqQ+uFkxhf5SBxPg6ElneOv4cZ/GqTVtBZTpnY2Al9KEmsPVX59IGHRF
# k8l9kTuRDpBizgI7MnEkxgNVSAeCtUfMwq7NCNPrZArbd6NzdwkdnK7Bae4UU3Gc
# LXp3nJuN2KvOiiw/E3QeKTrBGIjxVbCLg+UQ8bu5O7/cwDA2MADTnMbjRQiummcC
# H8ppWoc+xHt9JPmMXJD/xCuaqxP0SaOwTeSmjrMVfyx0Nf57uuuOvt39T8qMYJ+D
# LD+b9D9wts4+dAoFp3HHZj/6PAfw6wIDAQABo4IB1TCCAdEwDAYDVR0TAQH/BAIw
# ADAOBgNVHQ8BAf8EBAMCB4AwPAYDVR0lBDUwMwYKKwYBBAGCN2EBAAYIKwYBBQUH
# AwMGGysGAQQBgjdhhpjOXIGAmLp6g5zC/zyDiNPaBDAdBgNVHQ4EFgQUI5WeRcRE
# epaRHKn57wgGs8RJ2DswHwYDVR0jBBgwFoAUa16lNMMFxWJKIVqOq3NgYtSsY4Uw
# ZwYDVR0fBGAwXjBcoFqgWIZWaHR0cDovL3d3dy5taWNyb3NvZnQuY29tL3BraW9w
# cy9jcmwvTWljcm9zb2Z0JTIwSUQlMjBWZXJpZmllZCUyMENTJTIwRU9DJTIwQ0El
# MjAwMy5jcmwwdAYIKwYBBQUHAQEEaDBmMGQGCCsGAQUFBzAChlhodHRwOi8vd3d3
# Lm1pY3Jvc29mdC5jb20vcGtpb3BzL2NlcnRzL01pY3Jvc29mdCUyMElEJTIwVmVy
# aWZpZWQlMjBDUyUyMEVPQyUyMENBJTIwMDMuY3J0MFQGA1UdIARNMEswSQYEVR0g
# ADBBMD8GCCsGAQUFBwIBFjNodHRwOi8vd3d3Lm1pY3Jvc29mdC5jb20vcGtpb3Bz
# L0RvY3MvUmVwb3NpdG9yeS5odG0wDQYJKoZIhvcNAQEMBQADggIBAN/9A/aT+cn5
# piCx/gfoxmLQzWVFFg2ubsNHJh/LnU5wgGgfcp7QZ49A9+a2/YWY+AS4kVe7qw2v
# HxK9BdsjCDHNPAP+smMtOoHqn48nFafAC+1xkr+HiZsjbqvKSmRtk5p76L7Mmieb
# G7NkUP2vbmEhV18kTPVM1iGiqDhO2oMqUdsjIUGXmUkzrFsyzZnBY6PZsX9HK/eh
# 97Rtlt+wfnNFFm34u6waRxo9aztbgOrcco71Yxt3k2QfQB+zg+6wsEYcYA4T/DCj
# sC6GoFhMUSmS6c8wBPlduPOqfFiB3v55FZL6cn/y7hVD6B6ABR6228y9o/U5IWB+
# u3PQd4wIqQTO9788H6RfoIuZicbF89XtBcR7/6V6ZV0236dwKaWaRLid4u+XC5ze
# IRoDoPdr3eBYG6JfPg7sbCoDZTQ0xXCZtPCTl+QdARHa1oteBEu9kNXzPFEFFFne
# m4NcZGYkwlDxq43lHOVxpQNb8DnlWUP0twQiCbGKXd/LFWCMPDTDF0rU2R1GIer0
# o9fECBgrpUEsYczINzTaBrL1zoF+a1qhFudxVcRfD07ZqkOxLA3yIT0OvX5dItnl
# 6iNMSrHXLlwRORImHsXWvZvGjlIyQCjNeLtSap+OFX+KdZLpQIpwC2fy5YRw8ZPe
# GOOZp+iv6MDkMc0w3zoAkAvBZfTnLrFYMIIHKDCCBRCgAwIBAgITMwAAABUFPm4Z
# jpMp2QAAAAAAFTANBgkqhkiG9w0BAQwFADBjMQswCQYDVQQGEwJVUzEeMBwGA1UE
# ChMVTWljcm9zb2Z0IENvcnBvcmF0aW9uMTQwMgYDVQQDEytNaWNyb3NvZnQgSUQg
# VmVyaWZpZWQgQ29kZSBTaWduaW5nIFBDQSAyMDIxMB4XDTI2MDMyNjE4MTEyOFoX
# DTMxMDMyNjE4MTEyOFowWjELMAkGA1UEBhMCVVMxHjAcBgNVBAoTFU1pY3Jvc29m
# dCBDb3Jwb3JhdGlvbjErMCkGA1UEAxMiTWljcm9zb2Z0IElEIFZlcmlmaWVkIENT
# IEVPQyBDQSAwMzCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAOD0yz0C
# qi8Ocx4+8w574rJuEJ3z6WiTNg5GVLeQFVex55xvIbAFyx6eWblsu0wY+OIgUvMF
# AX6CGVVX9Tb2rkZx14QQEIdNMaEvaSgistzhSuWIxFxu/2Y4y1H+Xv/ECa/QXHgE
# kefV0e3ft++sGpeYqMp8Z/kOnI7/6GdXtMSt4y1LX2I75uNn/0eemDc8KTR7thJt
# FMWTH3sVnBFakLizc16lF9FdCH9YwCPsmaxh5VmiGLhMXnJbYkyslmrAdzLMlli0
# PYeWejlkQmR2JlwRrEc6hubA7TpnUn1zbemz08YiEZqrWwosQDP0OhzmsuRhYa14
# OuxwqECnaQhz+hiUf0iPoGQ6qqBYg0SQS0Lxk0bUxqT6HejrlqPSJAqZ3Fbshloc
# 7ly7KgyL4q1h9d4giDexUhtLYQvyRS2wMZ0So2oCr+KypOLWNeot7qIqnWeLVI92
# 89b0bTcJOxgXrxv/K4hBHBt2gEJd6Yw0kJLR2isJFjhvZYADLieDtIA1wSCsGBl/
# nfn5B8tTmEbOsqMilsxptq5ZvkUpZQqQyw9xcWRdFY7iego+bgpaUXKmo6lsn8o4
# 1VF4iXEdBF6AA4HMiFEHuCv0gNDWxzYyA6BD7FUZbiirgcPSZ8CLCLIuyRmuRpDs
# mhqdiME1xH1FLbpjEBVtwG0uK0VPMIgSDll1AgMBAAGjggHcMIIB2DAOBgNVHQ8B
# Af8EBAMCAYYwEAYJKwYBBAGCNxUBBAMCAQAwHQYDVR0OBBYEFGtepTTDBcViSiFa
# jqtzYGLUrGOFMFQGA1UdIARNMEswSQYEVR0gADBBMD8GCCsGAQUFBwIBFjNodHRw
# Oi8vd3d3Lm1pY3Jvc29mdC5jb20vcGtpb3BzL0RvY3MvUmVwb3NpdG9yeS5odG0w
# GQYJKwYBBAGCNxQCBAweCgBTAHUAYgBDAEEwEgYDVR0TAQH/BAgwBgEB/wIBADAf
# BgNVHSMEGDAWgBTZQSmwDw9jbO9p1/XNKZ6kSGow5jBwBgNVHR8EaTBnMGWgY6Bh
# hl9odHRwOi8vd3d3Lm1pY3Jvc29mdC5jb20vcGtpb3BzL2NybC9NaWNyb3NvZnQl
# MjBJRCUyMFZlcmlmaWVkJTIwQ29kZSUyMFNpZ25pbmclMjBQQ0ElMjAyMDIxLmNy
# bDB9BggrBgEFBQcBAQRxMG8wbQYIKwYBBQUHMAKGYWh0dHA6Ly93d3cubWljcm9z
# b2Z0LmNvbS9wa2lvcHMvY2VydHMvTWljcm9zb2Z0JTIwSUQlMjBWZXJpZmllZCUy
# MENvZGUlMjBTaWduaW5nJTIwUENBJTIwMjAyMS5jcnQwDQYJKoZIhvcNAQEMBQAD
# ggIBAF1uIjzPBctfyCUkSH/xDbZQwJSFYE7jpn0U+HA5HeZ2WpFUuRg6if8xzNTC
# uMOHHdf31I8fk9J+WQahO+c71lYczlgVVik7s1i4H6Z9VIYAZnCIY4BJaTSLYHu+
# f2cSUkmaiJfG6B8flh0GytSBO3QAU1eTOapOCT5LUfFvW7/QcKoQdVk+TYD/p4ld
# hu2lEzkVzPTSOKxSX0FFmBJ5s4NXzlsHM696rILd/Q+ccLFEk2ExvzE/+wH9Ujul
# /auF5JXvOpRK/y+f98gxuVd5pUiWmqirxI/0EkyMT8KhVcnGeRlBEzUVruQ33LO2
# 9F46HFKA+ClnH9eX+OTDIQVUlMF8GnexOB8hz+maq/Z6G1qQvYASPvwSY49CiHEl
# PfDJf4/vwYDbm0ukC/OPdEwwd3zPXxm65WL7rQwDMak4BIfUvw2Wvd9lFmdA76nL
# J7YMK9iYdoh91SBgmqfuejHEZW/z35FoROHW2AIO/A2kUJIbu+XkDhqSj7Z/HjT2
# v1NaNcLs6J/UhDlknMHhF/wa8GIdiO8yYemV52nUUZEt1JEVWkLf84qlljpq8ipm
# nv7yk/9ZA/3TcN2Cu8BPpbjE84HFc9ri0aSw3dK6olqIVgdI3J4G5+fyKx66Nbgh
# sFJscPgE+psXepn7ucb13938bb8vHiQf1wKYF+axl1KQea6QMIIHnjCCBYagAwIB
# AgITMwAAAAeHozSje6WOHAAAAAAABzANBgkqhkiG9w0BAQwFADB3MQswCQYDVQQG
# EwJVUzEeMBwGA1UEChMVTWljcm9zb2Z0IENvcnBvcmF0aW9uMUgwRgYDVQQDEz9N
# aWNyb3NvZnQgSWRlbnRpdHkgVmVyaWZpY2F0aW9uIFJvb3QgQ2VydGlmaWNhdGUg
# QXV0aG9yaXR5IDIwMjAwHhcNMjEwNDAxMjAwNTIwWhcNMzYwNDAxMjAxNTIwWjBj
# MQswCQYDVQQGEwJVUzEeMBwGA1UEChMVTWljcm9zb2Z0IENvcnBvcmF0aW9uMTQw
# MgYDVQQDEytNaWNyb3NvZnQgSUQgVmVyaWZpZWQgQ29kZSBTaWduaW5nIFBDQSAy
# MDIxMIICIjANBgkqhkiG9w0BAQEFAAOCAg8AMIICCgKCAgEAsvDArxmIKOLdVHpM
# SWxpCFUJtFL/ekr4weslKPdnF3cpTeuV8veqtmKVgok2rO0D05BpyvUDCg1wdsoE
# tuxACEGcgHfjPF/nZsOkg7c0mV8hpMT/GvB4uhDvWXMIeQPsDgCzUGzTvoi76YDp
# xDOxhgf8JuXWJzBDoLrmtThX01CE1TCCvH2sZD/+Hz3RDwl2MsvDSdX5rJDYVuR3
# bjaj2QfzZFmwfccTKqMAHlrz4B7ac8g9zyxlTpkTuJGtFnLBGasoOnn5NyYlf0xF
# 9/bjVRo4Gzg2Yc7KR7yhTVNiuTGH5h4eB9ajm1OCShIyhrKqgOkc4smz6obxO+Hx
# KeJ9bYmPf6KLXVNLz8UaeARo0BatvJ82sLr2gqlFBdj1sYfqOf00Qm/3B4XGFPDK
# /H04kteZEZsBRc3VT2d/iVd7OTLpSH9yCORV3oIZQB/Qr4nD4YT/lWkhVtw2v2s0
# TnRJubL/hFMIQa86rcaGMhNsJrhysLNNMeBhiMezU1s5zpusf54qlYu2v5sZ5zL0
# KvBDLHtL8F9gn6jOy3v7Jm0bbBHjrW5yQW7S36ALAt03QDpwW1JG1Hxu/FUXJbBO
# 2AwwVG4Fre+ZQ5Od8ouwt59FpBxVOBGfN4vN2m3fZx1gqn52GvaiBz6ozorgIEjn
# +PhUXILhAV5Q/ZgCJ0u2+ldFGjcCAwEAAaOCAjUwggIxMA4GA1UdDwEB/wQEAwIB
# hjAQBgkrBgEEAYI3FQEEAwIBADAdBgNVHQ4EFgQU2UEpsA8PY2zvadf1zSmepEhq
# MOYwVAYDVR0gBE0wSzBJBgRVHSAAMEEwPwYIKwYBBQUHAgEWM2h0dHA6Ly93d3cu
# bWljcm9zb2Z0LmNvbS9wa2lvcHMvRG9jcy9SZXBvc2l0b3J5Lmh0bTAZBgkrBgEE
# AYI3FAIEDB4KAFMAdQBiAEMAQTAPBgNVHRMBAf8EBTADAQH/MB8GA1UdIwQYMBaA
# FMh+0mqFKhvKGZgEByfPUBBPaKiiMIGEBgNVHR8EfTB7MHmgd6B1hnNodHRwOi8v
# d3d3Lm1pY3Jvc29mdC5jb20vcGtpb3BzL2NybC9NaWNyb3NvZnQlMjBJZGVudGl0
# eSUyMFZlcmlmaWNhdGlvbiUyMFJvb3QlMjBDZXJ0aWZpY2F0ZSUyMEF1dGhvcml0
# eSUyMDIwMjAuY3JsMIHDBggrBgEFBQcBAQSBtjCBszCBgQYIKwYBBQUHMAKGdWh0
# dHA6Ly93d3cubWljcm9zb2Z0LmNvbS9wa2lvcHMvY2VydHMvTWljcm9zb2Z0JTIw
# SWRlbnRpdHklMjBWZXJpZmljYXRpb24lMjBSb290JTIwQ2VydGlmaWNhdGUlMjBB
# dXRob3JpdHklMjAyMDIwLmNydDAtBggrBgEFBQcwAYYhaHR0cDovL29uZW9jc3Au
# bWljcm9zb2Z0LmNvbS9vY3NwMA0GCSqGSIb3DQEBDAUAA4ICAQB/JSqe/tSr6t1m
# CttXI0y6XmyQ41uGWzl9xw+WYhvOL47BV09Dgfnm/tU4ieeZ7NAR5bguorTCNr58
# HOcA1tcsHQqt0wJsdClsu8bpQD9e/al+lUgTUJEV80Xhco7xdgRrehbyhUf4pkeA
# hBEjABvIUpD2LKPho5Z4DPCT5/0TlK02nlPwUbv9URREhVYCtsDM+31OFU3fDV8B
# mQXv5hT2RurVsJHZgP4y26dJDVF+3pcbtvh7R6NEDuYHYihfmE2HdQRq5jRvLE1E
# b59PYwISFCX2DaLZ+zpU4bX0I16ntKq4poGOFaaKtjIA1vRElItaOKcwtc04CBrX
# SfyL2Op6mvNIxTk4OaswIkTXbFL81ZKGD+24uMCwo/pLNhn7VHLfnxlMVzHQVL+b
# Ha9KhTyzwdG/L6uderJQn0cGpLQMStUuNDArxW2wF16QGZ1NtBWgKA8Kqv48M8Hf
# FqNifN6+zt6J0GwzvU8g0rYGgTZR8zDEIJfeZxwWDHpSxB5FJ1VVU1LIAtB7o9PX
# bjXzGifaIMYTzU4YKt4vMNwwBmetQDHhdAtTPplOXrnI9SI6HeTtjDD3iUN/7ygb
# ahmYOHk7VB7fwT4ze+ErCbMh6gHV1UuXPiLciloNxH6K4aMfZN1oLVk6YFeIJEok
# uPgNPa6EnTiOL60cPqfny+Fq8UiuZzGCGpQwghqQAgEBMHEwWjELMAkGA1UEBhMC
# VVMxHjAcBgNVBAoTFU1pY3Jvc29mdCBDb3Jwb3JhdGlvbjErMCkGA1UEAxMiTWlj
# cm9zb2Z0IElEIFZlcmlmaWVkIENTIEVPQyBDQSAwMwITMwALHYOrr/EStQ3rgAAA
# AAsdgzANBglghkgBZQMEAgEFAKBeMBAGCisGAQQBgjcCAQwxAjAAMBkGCSqGSIb3
# DQEJAzEMBgorBgEEAYI3AgEEMC8GCSqGSIb3DQEJBDEiBCBIZbCPKq5zZqmK/b0I
# 92v/KVxWVwMa7rtbzN/+OkY6PTANBgkqhkiG9w0BAQEFAASCAYBb85IBAwN2163x
# GatTDCG/N+FLBPWHK55kRd6nrJ3YxxTRV+WHjvf2ptMJaRnzz9y+AnLWvPMvXlOA
# QBxiBZvLML0J485E/JtAE5iU55KAg/HteBuDxnxEsIowfzQCpyxuVdIbawD9laXW
# aUQywljvpZANZ2EXNrIsDFDPJhIQKj7UpccPEwSFOd9tdmVL5nuGYCq1uTKDmQVR
# 8cDI0gLiLkEkL5iT8uswgISQHvPAwEbEA0mN9sUeo8fRLd8jwIatfmLk+wYLoGqH
# EHq2OLpaFRi9eNc9QyN17Ff37dGsvubli1XeahHNCJ0Cx842U2mrCv+T7SqJA+WN
# 2OPSFkJiEyvAK4w17dz8bxklHXbtpG9LPOTSdhoBJFT5PlJPiQiOJkpADwEQz0l+
# 10l4Rr+agnkZJxUaOb2Ey/CI1+4elY54OSHlIRUiIAB58A6c0nUCd8HHjv9E8hLU
# I/8ILl8YBrg/VJS09LrY0ZR50LhVyNAqPRlsaubhBs3fdiTabLShghgUMIIYEAYK
# KwYBBAGCNwMDATGCGAAwghf8BgkqhkiG9w0BBwKgghftMIIX6QIBAzEPMA0GCWCG
# SAFlAwQCAQUAMIIBYgYLKoZIhvcNAQkQAQSgggFRBIIBTTCCAUkCAQEGCisGAQQB
# hFkKAwEwMTANBglghkgBZQMEAgEFAAQgFYpJpxw5pn3VTUg9t7mUATyLvbkXBej9
# C9X1xWjanU4CBmr8aW3J9BgTMjAyNjExMjYxOTM1MjYuOTQ2WjAEgAIB9KCB4aSB
# 3jCB2zELMAkGA1UEBhMCVVMxEzARBgNVBAgTCldhc2hpbmd0b24xEDAOBgNVBAcT
# B1JlZG1vbmQxHjAcBgNVBAoTFU1pY3Jvc29mdCBDb3Jwb3JhdGlvbjElMCMGA1UE
# CxMcTWljcm9zb2Z0IEFtZXJpY2EgT3BlcmF0aW9uczEnMCUGA1UECxMeblNoaWVs
# ZCBUU1MgRVNOOkE1MDAtMDVFMC1EOTQ3MTUwMwYDVQQDEyxNaWNyb3NvZnQgUHVi
# bGljIFJTQSBUaW1lIFN0YW1waW5nIEF1dGhvcml0eaCCDyEwggeCMIIFaqADAgEC
# AhMzAAAABeXPD/9mLsmHAAAAAAAFMA0GCSqGSIb3DQEBDAUAMHcxCzAJBgNVBAYT
# AlVTMR4wHAYDVQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xSDBGBgNVBAMTP01p
# Y3Jvc29mdCBJZGVudGl0eSBWZXJpZmljYXRpb24gUm9vdCBDZXJ0aWZpY2F0ZSBB
# dXRob3JpdHkgMjAyMDAeFw0yMDExMTkyMDMyMzFaFw0zNTExMTkyMDQyMzFaMGEx
# CzAJBgNVBAYTAlVTMR4wHAYDVQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xMjAw
# BgNVBAMTKU1pY3Jvc29mdCBQdWJsaWMgUlNBIFRpbWVzdGFtcGluZyBDQSAyMDIw
# MIICIjANBgkqhkiG9w0BAQEFAAOCAg8AMIICCgKCAgEAnnznUmP94MWfBX1jtQYi
# oxwe1+eXM9ETBb1lRkd3kcFdcG9/sqtDlwxKoVIcaqDb+omFio5DHC4RBcbyQHjX
# CwMk/l3TOYtgoBjxnG/eViS4sOx8y4gSq8Zg49REAf5huXhIkQRKe3Qxs8Sgp02K
# HAznEa/Ssah8nWo5hJM1xznkRsFPu6rfDHeZeG1Wa1wISvlkpOQooTULFm809Z0Z
# YlQ8Lp7i5F9YciFlyAKwn6yjN/kR4fkquUWfGmMopNq/B8U/pdoZkZZQbxNlqJOi
# BGgCWpx69uKqKhTPVi3gVErnc/qi+dR8A2MiAz0kN0nh7SqINGbmw5OIRC0EsZ31
# WF3Uxp3GgZwetEKxLms73KG/Z+MkeuaVDQQheangOEMGJ4pQZH55ngI0Tdy1bi69
# INBV5Kn2HVJo9XxRYR/JPGAaM6xGl57Ei95HUw9NV/uC3yFjrhc087qLJQawSC3x
# zY/EXzsT4I7sDbxOmM2rl4uKK6eEpurRduOQ2hTkmG1hSuWYBunFGNv21Kt4N20A
# KmbeuSnGnsBCd2cjRKG79+TX+sTehawOoxfeOO/jR7wo3liwkGdzPJYHgnJ54Uxb
# ckF914AqHOiEV7xTnD1a69w/UTxwjEugpIPMIIE67SFZ2PMo27xjlLAHWW3l1CEA
# FjLNHd3EQ79PUr8FUXetXr0CAwEAAaOCAhswggIXMA4GA1UdDwEB/wQEAwIBhjAQ
# BgkrBgEEAYI3FQEEAwIBADAdBgNVHQ4EFgQUa2koOjUvSGNAz3vYr0npPtk92yEw
# VAYDVR0gBE0wSzBJBgRVHSAAMEEwPwYIKwYBBQUHAgEWM2h0dHA6Ly93d3cubWlj
# cm9zb2Z0LmNvbS9wa2lvcHMvRG9jcy9SZXBvc2l0b3J5Lmh0bTATBgNVHSUEDDAK
# BggrBgEFBQcDCDAZBgkrBgEEAYI3FAIEDB4KAFMAdQBiAEMAQTAPBgNVHRMBAf8E
# BTADAQH/MB8GA1UdIwQYMBaAFMh+0mqFKhvKGZgEByfPUBBPaKiiMIGEBgNVHR8E
# fTB7MHmgd6B1hnNodHRwOi8vd3d3Lm1pY3Jvc29mdC5jb20vcGtpb3BzL2NybC9N
# aWNyb3NvZnQlMjBJZGVudGl0eSUyMFZlcmlmaWNhdGlvbiUyMFJvb3QlMjBDZXJ0
# aWZpY2F0ZSUyMEF1dGhvcml0eSUyMDIwMjAuY3JsMIGUBggrBgEFBQcBAQSBhzCB
# hDCBgQYIKwYBBQUHMAKGdWh0dHA6Ly93d3cubWljcm9zb2Z0LmNvbS9wa2lvcHMv
# Y2VydHMvTWljcm9zb2Z0JTIwSWRlbnRpdHklMjBWZXJpZmljYXRpb24lMjBSb290
# JTIwQ2VydGlmaWNhdGUlMjBBdXRob3JpdHklMjAyMDIwLmNydDANBgkqhkiG9w0B
# AQwFAAOCAgEAX4h2x35ttVoVdedMeGj6TuHYRJklFaW4sTQ5r+k77iB79cSLNe+G
# zRjv4pVjJviceW6AF6ycWoEYR0LYhaa0ozJLU5Yi+LCmcrdovkl53DNt4EXs87KD
# ogYb9eGEndSpZ5ZM74LNvVzY0/nPISHz0Xva71QjD4h+8z2XMOZzY7YQ0Psw+ety
# NZ1CesufU211rLslLKsO8F2aBs2cIo1k+aHOhrw9xw6JCWONNboZ497mwYW5EfN0
# W3zL5s3ad4Xtm7yFM7Ujrhc0aqy3xL7D5FR2J7x9cLWMq7eb0oYioXhqV2tgFqbK
# HeDick+P8tHYIFovIP7YG4ZkJWag1H91KlELGWi3SLv10o4KGag42pswjybTi4to
# QcC/irAodDW8HNtX+cbz0sMptFJK+KObAnDFHEsukxD+7jFfEV9Hh/+CSxKRsmnu
# iovCWIOb+H7DRon9TlxydiFhvu88o0w35JkNbJxTk4MhF/KgaXn0GxdH8elEa2Im
# q45gaa8D+mTm8LWVydt4ytxYP/bqjN49D9NZ81coE6aQWm88TwIf4R4YZbOpMKN0
# CyejaPNN41LGXHeCUMYmBx3PkP8ADHD1J2Cr/6tjuOOCztfp+o9Nc+ZoIAkpUcA/
# X2gSMkgHAPUvIdtoSAHEUKiBhI6JQivRepyvWcl+JYbYbBh7pmgAXVswggeXMIIF
# f6ADAgECAhMzAAAAYHIGJIpKBbjZAAAAAABgMA0GCSqGSIb3DQEBDAUAMGExCzAJ
# BgNVBAYTAlVTMR4wHAYDVQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xMjAwBgNV
# BAMTKU1pY3Jvc29mdCBQdWJsaWMgUlNBIFRpbWVzdGFtcGluZyBDQSAyMDIwMB4X
# DTI2MDkxNzE4NTcyN1oXDTI3MDkxNDE4NTcyN1owgdsxCzAJBgNVBAYTAlVTMRMw
# EQYDVQQIEwpXYXNoaW5ndG9uMRAwDgYDVQQHEwdSZWRtb25kMR4wHAYDVQQKExVN
# aWNyb3NvZnQgQ29ycG9yYXRpb24xJTAjBgNVBAsTHE1pY3Jvc29mdCBBbWVyaWNh
# IE9wZXJhdGlvbnMxJzAlBgNVBAsTHm5TaGllbGQgVFNTIEVTTjpBNTAwLTA1RTAt
# RDk0NzE1MDMGA1UEAxMsTWljcm9zb2Z0IFB1YmxpYyBSU0EgVGltZSBTdGFtcGlu
# ZyBBdXRob3JpdHkwggIiMA0GCSqGSIb3DQEBAQUAA4ICDwAwggIKAoICAQCaE2NL
# wFPHivpDfMeASpyJR/YkExXCIhEJXza+XHOY1hGkA6ao2ad71PwUkWBnp707PqB7
# OFEH4XwXj1KLqcH76xP65J0WzFdOUXyufOYEF5+L9niiFkra3EJXSc1wzDuEgJO8
# QSo2ArhmWlyFdWvxyFj7FQsrJFRqs1cYjvJpuC+I9amZgH5b8ageWd9Xot3lqdg3
# IfhRI5NJVVAD/Uilf70bg7vS52a97Sc1dMwdpmq1y25Pv6ItqWnoAPZRaSDRT+jO
# 8vVlU8Zjdciqmg/hEg5TZIn5D2/wgDd5l4g20AicErzwL7sAW9/J2qu7o++A7JnC
# bvvwkCat8EID4WM5jh/J9qKDWUlzXX/2xH4vrsFsteuPGZubow2DGMn3ov0uPJVU
# pFbjkxsTChZ9inGRJns3lXP3Tz9ri2iDJdiqGmNybNR3BhB9e8pJdkwQXnFQYp5/
# N+FZx845ERvqd9QoxNc0ggoRA9RWtKnTjAp/2pA7WyToq2gQ/XhkTWEjYHyQsCmk
# b/8JYoPMoxQJNQ3LPxMZ5L8zBnyxPlq3ifwZhOPfUtO9rj1g1OKEkAsFJmJzJGfu
# LwTc1AbkuGVTpFOco0YJWcx0gr9QVfFOVZhBAXew3cXNGlJebmTUM9qOI5Cor38Y
# MQUWc4KijuiQsKGqfpUekuS4i1BA8G49scji3wIDAQABo4IByzCCAccwHQYDVR0O
# BBYEFIhUKHRhUAQ7Ewm4gt6So7de2mpiMB8GA1UdIwQYMBaAFGtpKDo1L0hjQM97
# 2K9J6T7ZPdshMGwGA1UdHwRlMGMwYaBfoF2GW2h0dHA6Ly93d3cubWljcm9zb2Z0
# LmNvbS9wa2lvcHMvY3JsL01pY3Jvc29mdCUyMFB1YmxpYyUyMFJTQSUyMFRpbWVz
# dGFtcGluZyUyMENBJTIwMjAyMC5jcmwweQYIKwYBBQUHAQEEbTBrMGkGCCsGAQUF
# BzAChl1odHRwOi8vd3d3Lm1pY3Jvc29mdC5jb20vcGtpb3BzL2NlcnRzL01pY3Jv
# c29mdCUyMFB1YmxpYyUyMFJTQSUyMFRpbWVzdGFtcGluZyUyMENBJTIwMjAyMC5j
# cnQwDAYDVR0TAQH/BAIwADAWBgNVHSUBAf8EDDAKBggrBgEFBQcDCDAOBgNVHQ8B
# Af8EBAMCB4AwZgYDVR0gBF8wXTBRBgwrBgEEAYI3TIN9AQEwQTA/BggrBgEFBQcC
# ARYzaHR0cDovL3d3dy5taWNyb3NvZnQuY29tL3BraW9wcy9Eb2NzL1JlcG9zaXRv
# cnkuaHRtMAgGBmeBDAEEAjANBgkqhkiG9w0BAQwFAAOCAgEAV4vmfykFNJc9GbTl
# 2Jxub4K5oulwAz+QKHvLEpujstjXFiHDnIhr96U5YuOmFVa58aCecRcGqrja4YM8
# 4DMVEUe4GXDyHbsLGW6ixMxzGzwSuz2uBBvs2Cccc259zOavuXOft2QhOcvBijiX
# XbFuSSPZXALUvR5i1uEkSOypuBedo4fUCs49v+vGpe2dqsS4O9mIEzBs2XsuRBeV
# OYNKOHwCcXlXw4Ka8B5LPsMwbfMO3GYVt/NXQGx4lZPPVmInNNe84JUaHSwILSb7
# FUHGmf58TySy2QohU7wPgxmsC32uhAVgf8Aqjd2dOOurzxS4DvqqlFpmGvT7N/aI
# XSAoAcGAZg82c9nvcgdBEkxCJ9IKr8yhZBrfw7ex9pwNHa+DG8Nn6N+jstAVeD4I
# KAfaHPodl+F8PxKdN72YBgdj9ExoeFH36MnSqVu8WMdoQEXeKwCpaimxMlZUMw8T
# LjuHA4h+QDIv1zj9xwiXNLScUdErGE3ng5fU39s3BnHBtIcuhftj5VJ1YR+n/Cud
# tSh8jkrKFqB7iBk4xle3fdzHFUUYGtOSqk27E2sBha/22Ex91IRC8ZV6UCAvJ50y
# NCRX97xQP+Vrs3nx1Z3Nw2VcVt81F78WHOx/hKtbUiWXIW5cjYaxnJdjUoeEKcAa
# Tyni13gki4MhW2rpGgFeECXSABYxggdGMIIHQgIBATB4MGExCzAJBgNVBAYTAlVT
# MR4wHAYDVQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xMjAwBgNVBAMTKU1pY3Jv
# c29mdCBQdWJsaWMgUlNBIFRpbWVzdGFtcGluZyBDQSAyMDIwAhMzAAAAYHIGJIpK
# BbjZAAAAAABgMA0GCWCGSAFlAwQCAQUAoIIEnzARBgsqhkiG9w0BCRACDzECBQAw
# GgYJKoZIhvcNAQkDMQ0GCyqGSIb3DQEJEAEEMBwGCSqGSIb3DQEJBTEPFw0yNjEx
# MjYxOTM1MjZaMC8GCSqGSIb3DQEJBDEiBCBwgKqzDM7UQ/8AzYlJScritHocP417
# CN3DF6SZXRhexTCBuQYLKoZIhvcNAQkQAi8xgakwgaYwgaMwgaAEIDfLjLnwvS54
# utKqPKxmcYlH7Orna0xc019MpXpStgKzMHwwZaRjMGExCzAJBgNVBAYTAlVTMR4w
# HAYDVQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xMjAwBgNVBAMTKU1pY3Jvc29m
# dCBQdWJsaWMgUlNBIFRpbWVzdGFtcGluZyBDQSAyMDIwAhMzAAAAYHIGJIpKBbjZ
# AAAAAABgMIIDYQYLKoZIhvcNAQkQAhIxggNQMIIDTKGCA0gwggNEMIICLAIBATCC
# AQmhgeGkgd4wgdsxCzAJBgNVBAYTAlVTMRMwEQYDVQQIEwpXYXNoaW5ndG9uMRAw
# DgYDVQQHEwdSZWRtb25kMR4wHAYDVQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24x
# JTAjBgNVBAsTHE1pY3Jvc29mdCBBbWVyaWNhIE9wZXJhdGlvbnMxJzAlBgNVBAsT
# Hm5TaGllbGQgVFNTIEVTTjpBNTAwLTA1RTAtRDk0NzE1MDMGA1UEAxMsTWljcm9z
# b2Z0IFB1YmxpYyBSU0EgVGltZSBTdGFtcGluZyBBdXRob3JpdHmiIwoBATAHBgUr
# DgMCGgMVAJe/M8jCvUlk8+ItY60JUWKjdUI3oGcwZaRjMGExCzAJBgNVBAYTAlVT
# MR4wHAYDVQQKExVNaWNyb3NvZnQgQ29ycG9yYXRpb24xMjAwBgNVBAMTKU1pY3Jv
# c29mdCBQdWJsaWMgUlNBIFRpbWVzdGFtcGluZyBDQSAyMDIwMA0GCSqGSIb3DQEB
# CwUAAgUA7rLFUTAiGA8yMDI2MTEyNjE0NDg0OVoYDzIwMjYxMTI3MTQ0ODQ5WjB3
# MD0GCisGAQQBhFkKBAExLzAtMAoCBQDussVRAgEAMAoCAQACAiFKAgH/MAcCAQAC
# AhNtMAoCBQDutBbRAgEAMDYGCisGAQQBhFkKBAIxKDAmMAwGCisGAQQBhFkKAwKg
# CjAIAgEAAgMHoSChCjAIAgEAAgMBhqAwDQYJKoZIhvcNAQELBQADggEBAASwdwej
# 6m8KSJaByADM5GLH+Vdxw4pi7UiZH1nz1FRm89w8K4/AxmTgawM5wvrbYiiAG9MU
# Wo/nVJKjm7buoCs870zJi04Au0I90oH3rn7nznED0Wvwmi8jTh/PushYsffyTkuU
# N7QYAcZlOaVGmlqsQ7HD74WlS2il27hZxO2B1289Wd/psFxZQVaF/gZqaQ43pTdt
# jtFEs8MmKULVH9Kx3GU1H/mg1776g9BclTui5U61S5G6IelPQVk+xpo2jEm5Izy9
# OBoaXBYdFYhyZ41Awfigo5p6Dxjk9XfOYaWPDPaZHjrEVv87pvbrYVPMiIsCWN75
# 2tKAxYtB+CTC3qUwDQYJKoZIhvcNAQEBBQAEggIAbsAU/8dpk5ziKz5eof81p4vO
# rPnc4hnktxZwhgB6VPTV9bM4o2DEsquiSfmlYi6YOiADxENJxBGqHi3KEMD/e29N
# 4OTkQP/2d1MKRRC2lCUMYmJigyWZ4FI4fnRY137lMouBDf95xY3VfORRWqdR8U+h
# zr7jmtEn6r6JtCnMBdEDHrZmhufxBnaNuh+P6wYKAo4gLyxZTcm5vTOO1He0wkWc
# LfXN5zFYkW549NHqfQ74ytStN02kHoCmJNxnlPwg0qFHzbbIBzs+vNNpaomf7+2F
# lXVS6r6pe6/LsWQRr9d3bVuGFsO/41ruCsaWJzgYN0dwagRXr5HA/91ngd9Yjosf
# GbeSGOILHudg3aZkF40YOCLsiaRGTG0OvK43vQsvDw4R8Kbap7okh3MxVPXdl0/C
# dhI6UWhpUwlCsVM8SC+pHePmSQXPOahSmY1HfOmwF5BKYYxN6p6+hYoYF+1RUh1i
# BXytEH52YKIvltwPt/Zkb/hrkx7T4+iMt/hi9zcQzrmKWye1A0s+IzJ6CieUQCpM
# 445D5CpM1gpa+yCuDeH7UlGnQRYjJC0DUwwaNPvrWHnI8ne3l0qRfPpLo57hCIsZ
# xU8i+1qSQhrqlXgjzZO810He+HPmcTSGEBwUe+Aiqo2TENNXNGGNRIkNJmp5B9Qd
# fx/CorAgQSsp7zADh1w=
# SIG # End signature block
