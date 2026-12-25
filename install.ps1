<#
    Azimuth installer for Windows: installs the tested 3D Slicer, the newest Azimuth release,
    DentalSegmentator and Azimuth's Python packages, and puts Azimuth on the desktop and Start menu.

    Run (no administrator rights needed; safe to run again: what is already there is kept):
        powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1
    or Azimuth-Setup.exe (setup/azimuth-setup.iss, the same script in a wizard),
    or double-click install-windows.bat next to it. In one line, from the public copy:
        powershell -NoProfile -ExecutionPolicy Bypass -Command "$f = Join-Path $env:TEMP 'azimuth-install.ps1'; iwr -useb https://raw.githubusercontent.com/Jason920092/Azimuth-releases/main/install.ps1 -OutFile $f; & $f"
    (Downloaded to a file first, not piped into iex: the file is UTF-8 with BOM for its Chinese
    messages, which Windows PowerShell 5.1 reads correctly only from a file.)

    Where it looks for the release (the three assets tools/build_release.py makes):
        1. Jason920092/Azimuth-releases (public; no token)
        2. Jason920092/Azimuth (private): asks once for a read-only fine-grained token, stored with
           Windows DPAPI in %USERPROFILE%\.azimuth\update.json, where the in-app update reads it.

    What goes where (the same layout as azimuth/apps/update.py):
        %LOCALAPPDATA%\slicer.org\3D Slicer <x.y.z>\   the Slicer the release was tested on (its JSON's
                                                       "slicer"), by Slicer's official installer
                                                       (https://download.slicer.org/install.ps1)
        %LOCALAPPDATA%\Azimuth\                         Azimuth.exe, current.txt, previous.txt, versions\<v>\

    Environment overrides (all optional):
        AZIMUTH_REPO            only this repository (owner/name), instead of the two above
        AZIMUTH_TOKEN           token to use instead of asking (saved only with AZIMUTH_SAVE_TOKEN=1)
        AZIMUTH_SAVE_TOKEN      1: save AZIMUTH_TOKEN for the update check (Azimuth-Setup.exe sets it)
        AZIMUTH_PAUSE_ON_ERROR  1: wait for Enter before closing on an error; exit code 1 on any error
        AZIMUTH_PRERELEASE      1: take the newest pre-release (beta) even when a stable one exists
        AZIMUTH_NO_SEGMENTATOR  1: skip DentalSegmentator (install later from the Extensions Manager)
        AZIMUTH_SEG_CHOICE      how this computer segments: threshold, onnx or pytorch; keep: as chosen
                                before. Not set: as chosen before, or asks (Azimuth-Setup.exe asks in its
                                wizard)
        AZIMUTH_SEG_OPTIONS     a file: write what the wizard shows about the three choices there, and
                                install nothing (Azimuth-Setup.exe)
        AZIMUTH_SEG             0: do not ask and set nothing up now. 1 with AZIMUTH_SEG_PYTORCH 0 / 1: the
                                older names of onnx / pytorch (AZIMUTH_TORCH is read too)
        AZIMUTH_NO_SHORTCUTS    1: no desktop / Start menu shortcuts
#>

& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'  # Invoke-WebRequest is many times slower with its progress bar
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }

    $PublicRepo = 'Jason920092/Azimuth-releases'
    $PrivateRepo = 'Jason920092/Azimuth'
    $Api = 'https://api.github.com'
    $SlicerInstaller = 'https://download.slicer.org/install.ps1'
    $Root = Join-Path $env:LOCALAPPDATA 'Azimuth'
    $SlicerRoot = Join-Path $env:LOCALAPPDATA 'slicer.org'
    $Settings = Join-Path $env:USERPROFILE '.azimuth\update.json'

    function Say([string]$msg) { Write-Host "==> $msg" -ForegroundColor Cyan }
    function Note([string]$msg) { Write-Host "    $msg" -ForegroundColor DarkGray }
    function Done([string]$msg) { Write-Host $msg -ForegroundColor Green }

    # ------------------------------------------------------------------ versions (azimuth/base/version.py)
    function Get-VersionKey([string]$v) {
        $m = [regex]::Match($v, '^(\d+)\.(\d+)\.(\d+)(?:(a|b|rc)(\d+))?$')
        if (-not $m.Success) { return $null }
        $stage = @{ 'a' = 0; 'b' = 1; 'rc' = 2 }
        $s = 3; $n = 0
        if ($m.Groups[4].Success) { $s = $stage[$m.Groups[4].Value]; $n = [int]$m.Groups[5].Value }
        return '{0:D6}.{1:D6}.{2:D6}.{3}.{4:D6}' -f [int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value, $s, $n
    }

    # ------------------------------------------------------------------ token (Windows DPAPI, as update.py)
    function Initialize-Dpapi { try { Add-Type -AssemblyName System.Security } catch { } }

    function Read-SavedToken {
        if (-not (Test-Path -LiteralPath $Settings)) { return $null }
        try {
            $entry = Get-Content -LiteralPath $Settings -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($entry.PSObject.Properties['token_dpapi']) {
                Initialize-Dpapi
                $bytes = [Security.Cryptography.ProtectedData]::Unprotect(
                    [Convert]::FromBase64String($entry.token_dpapi), $null, 'CurrentUser')
                return [Text.Encoding]::UTF8.GetString($bytes)
            }
            if ($entry.PSObject.Properties['token']) { return [string]$entry.token }
        } catch { Note '之前存的 token 讀不出來，請重新貼一次。' }
        return $null
    }

    function Save-Token([string]$token) {
        Initialize-Dpapi
        $enc = [Security.Cryptography.ProtectedData]::Protect(
            [Text.Encoding]::UTF8.GetBytes($token.Trim()), $null, 'CurrentUser')
        New-Item -ItemType Directory -Force -Path (Split-Path $Settings) | Out-Null
        $json = '{"token_dpapi": "' + [Convert]::ToBase64String($enc) + '"}'
        [IO.File]::WriteAllText($Settings, $json, (New-Object Text.UTF8Encoding $false))
    }

    function Read-TokenFromUser {
        Write-Host ''
        Write-Host '第一次安裝要貼一組 Azimuth 的 token（之後開啟 Azimuth 檢查更新也用它）。' -ForegroundColor Yellow
        Write-Host '  token 請向提供 Azimuth 給你的人索取。'
        Write-Host "  （repo 擁有者自己產生：GitHub → Settings → Developer settings → Fine-grained tokens，只選 ${PrivateRepo}，Contents 選 Read-only）"
        Write-Host ''
        $secure = Read-Host '貼上 token（畫面不會顯示）' -AsSecureString
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try { return ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)).Trim() }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
    }

    # ------------------------------------------------------------------ GitHub
    function Get-Status($err) {
        try { return [int]$err.Exception.Response.StatusCode } catch { return 0 }
    }

    function Get-Releases([string]$repo, [string]$token) {
        $h = @{ 'Accept' = 'application/vnd.github+json'; 'User-Agent' = 'azimuth-installer'; 'X-GitHub-Api-Version' = '2022-11-28' }
        if ($token) { $h['Authorization'] = "Bearer $token" }
        # Windows PowerShell 5.1 writes a JSON array as one object: assign, then return enumerates it
        $list = Invoke-RestMethod -Uri "$Api/repos/$repo/releases?per_page=30" -Headers $h -UseBasicParsing
        return $list
    }

    # The newest installable release: has its JSON and zip; stable before pre-release unless asked.
    function Select-Release($releases) {
        $ok = @()
        foreach ($r in $releases) {
            if ($r.draft) { continue }
            $v = ([string]$r.tag_name).TrimStart('v')
            $key = Get-VersionKey $v
            if (-not $key) { continue }
            $names = @($r.assets | ForEach-Object { $_.name })
            if ($names -notcontains "Azimuth-$v.json") { continue }
            $ok += [pscustomobject]@{ Version = $v; Key = $key; Pre = [bool]$r.prerelease; Release = $r }
        }
        if ($ok.Count -eq 0) { return $null }
        $stable = @($ok | Where-Object { -not $_.Pre })
        $pool = if ($stable.Count -gt 0 -and $env:AZIMUTH_PRERELEASE -ne '1') { $stable } else { $ok }
        return ($pool | Sort-Object Key -Descending | Select-Object -First 1)
    }

    # Download one release asset. With a token: the API URL, whose redirect to GitHub's file storage
    # is followed without the token (the storage rejects it), as update.py does.
    function Save-Asset($asset, [string]$out, [string]$token) {
        if (-not $token) {
            Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $out -UseBasicParsing -Headers @{ 'User-Agent' = 'azimuth-installer' }
            return
        }
        $req = [Net.HttpWebRequest]::Create([string]$asset.url)
        $req.AllowAutoRedirect = $false
        $req.Accept = 'application/octet-stream'
        $req.UserAgent = 'azimuth-installer'
        $req.Headers['Authorization'] = "Bearer $token"
        $resp = $req.GetResponse()
        try {
            $code = [int]$resp.StatusCode
            if ($code -ge 300 -and $code -lt 400) {
                $location = [string]$resp.Headers['Location']
            } else {
                $location = $null
                $fs = [IO.File]::Create($out)
                try { $resp.GetResponseStream().CopyTo($fs) } finally { $fs.Dispose() }
            }
        } finally { $resp.Dispose() }
        if ($location) {
            Invoke-WebRequest -Uri $location -OutFile $out -UseBasicParsing -Headers @{ 'User-Agent' = 'azimuth-installer' }
        }
    }

    function Get-Sha256([string]$path) { return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower() }

    # ------------------------------------------------------------------ install the package (update.py install)
    # 0.8.0b4 and earlier kept the cases in versions\<v>\cases: moved out before that folder is replaced
    # (azimuth/model/caselocation.py); an error here stops the installation with nothing deleted
    function Move-CasesOut([string]$folder) {
        $cases = Join-Path $folder 'cases'
        if (-not (Test-Path -LiteralPath $cases)) { return }
        $dest = Join-Path $env:USERPROFILE 'Azimuth Cases'
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        foreach ($item in @(Get-ChildItem -LiteralPath $cases -Force)) {
            $to = Join-Path $dest $item.Name; $k = 2
            while (Test-Path -LiteralPath $to) { $to = Join-Path $dest "$($item.Name)-$k"; $k++ }
            Move-Item -LiteralPath $item.FullName -Destination $to -ErrorAction Stop
            Note "病例已搬到 $to"
        }
    }

    function Install-Package([string]$zip, $info) {
        $v = [string]$info.version
        $versions = Join-Path $Root 'versions'
        $final = Join-Path $versions $v
        $partial = Join-Path $versions "$v.partial"
        $unpack = Join-Path $env:TEMP ('azimuth-unpack-' + [guid]::NewGuid().ToString('N'))
        if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $versions | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            foreach ($e in $z.Entries) {
                $name = $e.FullName.Replace('\', '/')
                if (-not $name.StartsWith('Azimuth/') -or ($name.Split('/') -contains '..') -or $name.Contains(':')) {
                    throw "安裝包結構不正確：$name"
                }
            }
        } finally { $z.Dispose() }
        try {
            [IO.Compression.ZipFile]::ExtractToDirectory($zip, $unpack)
            Move-Item -LiteralPath (Join-Path $unpack 'Azimuth') -Destination $partial
            Say '驗證每個檔案'
            foreach ($line in [IO.File]::ReadAllLines((Join-Path $partial 'MANIFEST.sha256'), [Text.Encoding]::UTF8)) {
                if (-not $line) { continue }
                $i = $line.IndexOf('  ')
                $digest = $line.Substring(0, $i); $rel = $line.Substring($i + 2)
                $p = Join-Path $partial ($rel.Replace('/', '\'))
                if (-not (Test-Path -LiteralPath $p -PathType Leaf) -or (Get-Sha256 $p) -ne $digest) {
                    throw "安裝包檔案驗證失敗：$rel"
                }
            }
            $built = (([IO.File]::ReadAllLines((Join-Path $partial 'VERSION')))[0] -split '\+')[0]
            if ($built -ne $v) { throw "安裝包內的版本 $built 與發行資訊 $v 不符" }
        } catch {
            if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Recurse -Force -ErrorAction SilentlyContinue }
            throw
        } finally {
            if (Test-Path -LiteralPath $unpack) { Remove-Item -LiteralPath $unpack -Recurse -Force -ErrorAction SilentlyContinue }
        }
        if (Test-Path -LiteralPath $final) {
            Move-CasesOut $final
            Remove-Item -LiteralPath $final -Recurse -Force
        }
        Move-Item -LiteralPath $partial -Destination $final
        $exe = Join-Path $final 'Azimuth.exe'
        if (Test-Path -LiteralPath $exe) {
            try { Copy-Item -LiteralPath $exe -Destination (Join-Path $Root 'Azimuth.exe') -Force }
            catch { Note 'Azimuth.exe 正在使用中，沿用舊的啟動程式（它也會開新版）。' }
        }
        Set-Current $v
    }

    function Set-Current([string]$v) {
        $cur = Join-Path $Root 'current.txt'
        $utf8 = New-Object Text.UTF8Encoding $false
        if (Test-Path -LiteralPath $cur) {
            $old = ([IO.File]::ReadAllText($cur)).Trim()
            if ($old -and $old -ne $v) { [IO.File]::WriteAllText((Join-Path $Root 'previous.txt'), "$old`n", $utf8) }
        }
        $tmp = "$cur.tmp"
        [IO.File]::WriteAllText($tmp, "$v`n", $utf8)
        Move-Item -LiteralPath $tmp -Destination $cur -Force
    }

    # ------------------------------------------------------------------ 3D Slicer (official installer)
    function Install-Slicer([string]$version) {
        $dir = Join-Path $SlicerRoot "3D Slicer $version"
        $exe = Join-Path $dir 'Slicer.exe'
        if (Test-Path -LiteralPath $exe) { Say "3D Slicer $version 已安裝"; return $exe }
        if ($dir -match '[^\x20-\x7E]') {
            throw ("Slicer 的安裝路徑只能有英文字元，這台電腦的使用者資料夾含中文：$dir`n" +
                   '請用英文名稱的 Windows 帳號安裝，或手動把 3D Slicer ' + $version + ' 裝到 ' + $dir)
        }
        Say "下載並安裝 3D Slicer ${version}（官方安裝程式，約 250 MB，會核對 SHA-512）"
        $script = Join-Path $env:TEMP ('slicer-install-' + [guid]::NewGuid().ToString('N') + '.ps1')
        Invoke-WebRequest -Uri $SlicerInstaller -OutFile $script -UseBasicParsing
        $saved = @{}
        $vars = @{ SLICER_VERSION = $version; SLICER_INSTALL_DIR = $dir; SLICER_NONINTERACTIVE = '1'; SLICER_IF_EXISTING = 'reinstall' }
        foreach ($k in $vars.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $vars[$k]) }
        try {
            $hostExe = (Get-Process -Id $PID).Path
            $p = Start-Process -FilePath $hostExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"") -Wait -PassThru -NoNewWindow
            if ($p.ExitCode -ne 0) { throw "3D Slicer 官方安裝程式失敗（代碼 $($p.ExitCode)）" }
        } finally {
            foreach ($k in $vars.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
            Remove-Item -LiteralPath $script -Force -ErrorAction SilentlyContinue
        }
        if (-not (Test-Path -LiteralPath $exe)) { throw "安裝後找不到 $exe" }
        return $exe
    }

    # ------------------------------------------------------------------ Azimuth's packages and DentalSegmentator
    # BEGIN slicer-setup (the same Python in install.sh; tests/test_installer.py checks they match)
    $SetupPy = @'
"""Run by the Azimuth installer inside 3D Slicer (--no-main-window --exit-after-startup)."""
import json
import os
import sys

import slicer

app = os.environ["AZIMUTH_SETUP_APP"]
out = {}
try:
    sys.path.insert(0, os.path.join(app, "slicer", "Azimuth"))
    from AzimuthLib import deps

    out["deps"] = "ok" if deps.ensure_dependencies(prompt=False) else "failed"
except Exception as e:  # noqa: BLE001 - reported to the installer, which tells the clinician
    out["deps"] = f"failed: {e}"
if os.environ.get("AZIMUTH_SETUP_SEGMENTATOR", "1") == "1":
    try:
        em = slicer.app.extensionsManagerModel()
        em.interactive = False
        if em.isExtensionInstalled("DentalSegmentator"):
            out["segmentator"] = "already"
        else:
            em.updateExtensionsMetadataFromServer(True, True)
            ok = em.downloadAndInstallExtensionByName("DentalSegmentator", True, True)
            out["segmentator"] = "installed" if ok else "failed"
    except Exception as e:  # noqa: BLE001
        out["segmentator"] = f"failed: {e}"
with open(os.environ["AZIMUTH_SETUP_RESULT"], "w", encoding="utf-8") as f:
    json.dump(out, f)
'@
    # END slicer-setup

    function Invoke-SlicerSetup([string]$slicerExe, [string]$app) {
        $what = if ($env:AZIMUTH_NO_SEGMENTATOR -eq '1') { '' } else { '與 DentalSegmentator 擴充' }
        Say ('安裝 Azimuth 需要的 Python 套件' + $what)
        Note '第一次約需幾分鐘，畫面上不會有視窗。'
        $py = Join-Path $env:TEMP ('azimuth-setup-' + [guid]::NewGuid().ToString('N') + '.py')
        $result = "$py.json"
        [IO.File]::WriteAllText($py, $SetupPy, (New-Object Text.UTF8Encoding $false))
        $env:AZIMUTH_SETUP_APP = $app
        $env:AZIMUTH_SETUP_RESULT = $result
        $env:AZIMUTH_SETUP_SEGMENTATOR = $(if ($env:AZIMUTH_NO_SEGMENTATOR -eq '1') { '0' } else { '1' })
        try {
            Start-Process -FilePath $slicerExe -ArgumentList @('--no-splash', '--no-main-window', '--exit-after-startup', '--python-script', "`"$py`"") -Wait | Out-Null
            if (-not (Test-Path -LiteralPath $result)) {
                Write-Warning '沒有完成套件安裝；第一次開 Azimuth 時會再問一次。'
                return
            }
            $r = Get-Content -LiteralPath $result -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($r.deps -ne 'ok') { Write-Warning "Python 套件沒裝好（$($r.deps)）；第一次開 Azimuth 時會再問一次。" }
            if ($r.PSObject.Properties['segmentator']) {
                switch -Wildcard ($r.segmentator) {
                    'installed' { Note 'DentalSegmentator 已安裝。' }
                    'already' { Note 'DentalSegmentator 已安裝過。' }
                    default { Write-Warning "DentalSegmentator 沒裝好（$($r.segmentator)）；可之後在 Slicer 的 Extensions Manager 安裝。" }
                }
            }
        } finally {
            Remove-Item -LiteralPath $py, $result -Force -ErrorAction SilentlyContinue
            Remove-Item Env:AZIMUTH_SETUP_APP, Env:AZIMUTH_SETUP_RESULT, Env:AZIMUTH_SETUP_SEGMENTATOR -ErrorAction SilentlyContinue
        }
    }

    # ------------------------------------------------------------------ the three ways to segment
    # BEGIN seg-options (run by tests/test_installer.py). Shown before Azimuth is there, so the texts are a
    # copy of AzimuthLib/segoptions.py, and the detection a short form of segruntime.py's: it only marks the
    # suggestion and greys PyTorch out. The installed segruntime.py decides how the choice runs.
    $SegOptions = @(
        @{ choice = 'threshold'; title = '閾值（不用 AI）'
           hardware = '任何電腦都可以'
           download = '不必另外下載'
           pros = '很快，舊電腦也能用'
           cons = '下顎神經管要自己描；牙根會算在骨頭裡；金屬多的時候輪廓容易不準' }
        @{ choice = 'onnx'; title = 'ONNX（一般 AI）'
           hardware = '記憶體 16 GB 以上；RTX 顯示卡最快，沒有獨立顯示卡時用處理器'
           download = 'RTX、GTX 16 系列約 1.5 GB，其他電腦約 280 MB'
           pros = '自動分出牙齒、骨頭與下顎神經管；大多數電腦都能用'
           cons = '沒有獨立顯示卡時較慢，估計一次約 10 分鐘或更久；記憶體不夠時可能跑不完' }
        @{ choice = 'pytorch'; title = 'PyTorch（舊 NVIDIA 顯示卡加速）'
           hardware = 'GTX 10 系列等較舊的 NVIDIA 顯示卡；記憶體 16 GB 以上'
           download = '約 2.8 GB，安裝後約占 5 GB'
           pros = '自動分出的部位和 ONNX 相同；在舊 NVIDIA 顯示卡上快約 3 倍（GTX 1050 Ti 約 1 分鐘，ONNX 約 4 分鐘）'
           cons = '下載和占用的空間最大；只適合較舊的 NVIDIA 顯示卡' }
    )

    # The newest NVIDIA card nvidia-smi reports (name, driver, compute capability), or $null
    function Get-NvidiaCard {
        $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
        if (-not $smi) { return $null }
        try {
            $lines = @(& $smi.Source '--query-gpu=name,driver_version,compute_cap' '--format=csv,noheader' 2>$null)
        } catch { return $null }
        $cards = @(foreach ($line in $lines) {
            $f = @("$line" -split ',' | ForEach-Object { $_.Trim() })
            if ($f.Count -ge 3 -and $f[1] -match '^\d+(\.\d+)+$') {
                $cap = $(if ($f[2] -match '^\d+\.\d+$') { [version]$f[2] } else { [version]'99.0' })  # unknown: a current card
                [pscustomobject]@{ name = $f[0]; driver = [version]$f[1]; cap = $cap }
            }
        })
        return $cards | Sort-Object cap -Descending | Select-Object -First 1
    }

    # Why PyTorch cannot be picked with this card; '' when it can (segoptions.pytorch_reason)
    function Get-PyTorchReason($card) {
        if (-not $card) { return '沒有偵測到 NVIDIA 顯示卡（或驅動程式沒有裝好）' }
        if ($card.cap -lt [version]'5.0') { return "$($card.name) 太舊，PyTorch 不再支援" }
        if ($card.cap -ge [version]'7.5') { return "$($card.name) 用 ONNX 就有 NVIDIA 加速，不需要 PyTorch" }
        if ($card.driver -lt [version]'528.33') { return "$($card.name) 的驅動程式太舊，要先更新" }
        return ''
    }

    function Get-RamGb { try { return (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB } catch { return $null } }

    # The options for this computer: the texts above, with caption, off (the reason) and note
    function Get-SegOptions($card, $ramGb) {
        $low = $null -ne $ramGb -and $ramGb -lt 15  # "16 GB": Windows reports a little less
        $suggested = $(if ($low) { 'threshold' } else { 'onnx' })
        foreach ($o in $SegOptions) {
            $off = $(if ($o.choice -eq 'pytorch') { Get-PyTorchReason $card } else { '' })
            $marks = @(if ($o.choice -eq $suggested) { '建議' }; if ($off) { '不能選' })
            $caption = $o.title + $(if ($marks) { "（$($marks -join '、')）" })
            $lines = @("建議硬體：$($o.hardware)", "下載：$($o.download)", "優點：$($o.pros)", "缺點：$($o.cons)")
            if ($off) { $lines += "不能選的原因：$off" }
            elseif ($low -and $o.choice -ne 'threshold') {
                $lines += "注意：這台電腦的記憶體約 $([math]::Round($ramGb)) GB，可能很慢或跑不完"
            }
            [pscustomobject]@{ choice = $o.choice; caption = $caption; off = $off; lines = $lines; suggested = $o.choice -eq $suggested }
        }
    }
    # END seg-options

    # The way chosen before on this computer ('' when never asked): an update does not ask again
    function Get-SavedSegChoice {
        $file = Join-Path $env:USERPROFILE '.azimuth\segmentation.json'
        if (-not (Test-Path -LiteralPath $file)) { return '' }
        try {
            $s = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($s.PSObject.Properties['choice']) { return [string]$s.choice }
            if ($s.runtime -and $s.runtime -ne 'none') { return 'keep' }  # from 0.8.0b7: AI installed already
        } catch { }
        return ''
    }

    # For the wizard (azimuth-setup.iss): one "key=value" per line, read before anything is installed
    function Write-SegOptions([string]$file) {
        $out = @("saved=$(Get-SavedSegChoice)")
        foreach ($o in Get-SegOptions (Get-NvidiaCard) (Get-RamGb)) {
            $out += "option=$($o.caption)"
            $out += "off=$(if ($o.off) { 1 } else { 0 })"
            $out += "suggested=$(if ($o.suggested) { 1 } else { 0 })"
            foreach ($line in $o.lines) { $out += "line=$line" }
        }
        [IO.File]::WriteAllLines($file, [string[]]$out, (New-Object Text.UTF8Encoding $true))
    }

    function Read-SegChoice {
        $options = @(Get-SegOptions (Get-NvidiaCard) (Get-RamGb))
        Write-Host '這台電腦要怎麼從 CBCT 分出牙齒與骨頭？（之後可以在 Azimuth 的「設定 → 分割方式」更改）'
        for ($i = 0; $i -lt $options.Count; $i++) {
            Write-Host "  $($i + 1). $($options[$i].caption)" -ForegroundColor White
            foreach ($line in $options[$i].lines) { Write-Host "       $line" }
        }
        $default = @($options | Where-Object { $_.suggested })[0].choice
        while ($true) {
            $answer = (Read-Host '輸入 1、2 或 3；直接按 Enter＝建議的那一項').Trim()
            if (-not $answer) { return $default }
            if ($answer -match '^[1-3]$' -and -not $options[[int]$answer - 1].off) { return $options[[int]$answer - 1].choice }
            Write-Host '這一項不能選，請再輸入一次。' -ForegroundColor Yellow
        }
    }

    # threshold, onnx, pytorch, keep (as before) or '' (nothing now)
    function Get-SegChoice {
        if ($env:AZIMUTH_NO_SEGMENTATOR -eq '1') { return '' }
        if ($env:AZIMUTH_SEG_CHOICE -in @('threshold', 'onnx', 'pytorch', 'keep')) { return $env:AZIMUTH_SEG_CHOICE }
        $old = $(if ($env:AZIMUTH_SEG -in @('0', '1')) { $env:AZIMUTH_SEG } else { $env:AZIMUTH_TORCH })
        if ($old -eq '0') { return '' }
        if ($old -eq '1') { return $(if ($env:AZIMUTH_SEG_PYTORCH -eq '1') { 'pytorch' } else { 'onnx' }) }
        if (Get-SavedSegChoice) { return 'keep' }
        return Read-SegChoice
    }

    # ------------------------------------------------------------------ segmentation runtime, model
    # How the choice runs is decided by the installed Azimuth (AzimuthLib/segruntime.py), as in
    # 「分割方式」. Never stops the installation: Azimuth works without it.
    function Install-Segmentation([string]$slicerExe, [string]$app, [string]$choice) {
        $lib = Join-Path $app 'slicer\Azimuth\AzimuthLib'
        $runtime = Join-Path $lib 'segruntime.py'
        $python = Join-Path (Split-Path $slicerExe) 'bin\PythonSlicer.exe'
        $pyArgs = @("`"$runtime`"", 'install')
        $what = $(if ($choice -eq 'threshold') { '設定用閾值分割' } else { '安裝分割套件（大小看選的方式與顯示卡；已經有的不重複下載）' })
        # a release from before the three choices does not know --choice, nor a computer set to thresholds
        $knows = (Test-Path -LiteralPath $runtime) -and (Select-String -LiteralPath $runtime -Pattern '--choice' -SimpleMatch -Quiet)
        if ($choice -eq 'threshold' -and -not $knows) {
            Note '沒有安裝 AI 分割套件。這個版本的 Azimuth 還沒有「分割方式」設定，按自動分割時仍會下載。'
            return
        }
        if (-not (Test-Path -LiteralPath $runtime)) {  # a release from before segruntime.py
            $runtime = Join-Path $lib 'gpusetup.py'
            $pyArgs = @("`"$runtime`"", 'install')
            $what = '檢查顯示卡，安裝對應的 PyTorch（約 2–3 GB，請耐心等；沒有 NVIDIA 顯示卡時不下載）'
            if (-not (Test-Path -LiteralPath $runtime)) {
                Note '這個版本的 Azimuth 會在第一次自動分割時下載分割套件與模型（較久）。'
                return
            }
        } elseif ($choice -ne 'keep') {
            if ($knows) { $pyArgs += @('--choice', $choice) }
            elseif ($choice -eq 'pytorch') { $pyArgs += '--pytorch' } else { $pyArgs += '--no-pytorch' }
        }
        $result = Join-Path $env:TEMP ('azimuth-seg-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            Say $what
            # Start-Process, not &: the console stays pip's, so its download progress shows
            Start-Process -FilePath $python -ArgumentList ($pyArgs + @('--json', "`"$result`"")) -Wait -NoNewWindow
            if (-not (Test-Path -LiteralPath $result)) { throw '顯示卡檢查沒有完成' }
            $r = Get-Content -LiteralPath $result -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($r.gpu) { Note "顯示卡：$($r.gpu)$(if ($r.driver) { "（驅動程式 $($r.driver)）" })" }
            if ($r.status -eq 'none') { Note $r.message; return }  # thresholds: nothing more to install
            if ($r.status -eq 'ok') { Note $r.message }
            else {
                Write-Warning $r.message
                Note '處理好後，在 Azimuth 的「影像確認 → 牙齒、骨與神經管分割」按「檢查並修復分割」，或再執行一次安裝程式。'
                return
            }
            Remove-Item -LiteralPath $result -Force

            Say '下載分割模型並轉成這台電腦用的格式'
            Note '約需幾分鐘，畫面上不會有視窗。'
            $env:AZIMUTH_SETUP_RESULT = $result
            Start-Process -FilePath $slicerExe -ArgumentList @('--no-splash', '--no-main-window', '--exit-after-startup',
                '--python-script', "`"$(Join-Path $lib 'segsetup.py')`"") -Wait | Out-Null
            if (-not (Test-Path -LiteralPath $result)) { throw '分割模型安裝沒有完成' }
            $r = Get-Content -LiteralPath $result -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($r.segmentation -ne 'ok') { throw $r.segmentation }
            Note '自動分割已準備好。'
        } catch {
            Write-Warning "自動分割的套件沒有裝完（$($_.Exception.Message)）；第一次自動分割時會再安裝。"
        } finally {
            Remove-Item -LiteralPath $result -Force -ErrorAction SilentlyContinue
            Remove-Item Env:AZIMUTH_SETUP_RESULT -ErrorAction SilentlyContinue
        }
    }

    # BEGIN shortcut-id (run by tests/test_taskbar.py on Windows)
    # The taskbar groups the shortcut with the Azimuth window, and shows its icon, when both have the
    # same application ID (AzimuthLib/ui/taskbar.py APP_ID). WScript.Shell cannot set it.
    function Set-ShortcutAppId([string]$path, [string]$appId) {
        if (-not ('AzimuthInstall.ShortcutId' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
namespace AzimuthInstall {
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    public struct PropertyKey { public Guid fmtid; public uint pid; }
    [StructLayout(LayoutKind.Sequential)]
    public struct PropVariant { public ushort vt; public ushort r1, r2, r3; public IntPtr p; public IntPtr p2; }
    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        void GetCount(out uint n);
        void GetAt(uint i, out PropertyKey key);
        void GetValue(ref PropertyKey key, out PropVariant value);
        void SetValue(ref PropertyKey key, ref PropVariant value);
        void Commit();
    }
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class ShellLink { }
    public static class ShortcutId {
        static PropertyKey Key() {
            var k = new PropertyKey();
            k.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"); k.pid = 5;
            return k;
        }
        public static void Set(string path, string id) {
            object link = new ShellLink();
            ((IPersistFile)link).Load(path, 2);  // STGM_READWRITE
            var key = Key();
            var v = new PropVariant();
            v.vt = 31; v.p = Marshal.StringToCoTaskMemUni(id);  // VT_LPWSTR
            try {
                ((IPropertyStore)link).SetValue(ref key, ref v);
                ((IPropertyStore)link).Commit();
            } finally { Marshal.FreeCoTaskMem(v.p); }
            ((IPersistFile)link).Save(path, true);
            Marshal.ReleaseComObject(link);
        }
        public static string Get(string path) {
            object link = new ShellLink();
            ((IPersistFile)link).Load(path, 0);
            var key = Key();
            PropVariant v;
            ((IPropertyStore)link).GetValue(ref key, out v);
            string id = v.vt == 31 ? Marshal.PtrToStringUni(v.p) : null;
            if (v.vt == 31) Marshal.FreeCoTaskMem(v.p);
            Marshal.ReleaseComObject(link);
            return id;
        }
    }
}
'@
        }
        [AzimuthInstall.ShortcutId]::Set($path, $appId)
    }
    # END shortcut-id

    function New-Shortcut([string]$path, [string]$target) {
        $sh = New-Object -ComObject WScript.Shell
        $lnk = $sh.CreateShortcut($path)
        $lnk.TargetPath = $target
        $lnk.WorkingDirectory = Split-Path $target
        $lnk.IconLocation = "$target,0"
        $lnk.Description = 'Azimuth — Implant Planning'
        $lnk.Save()
        try { Set-ShortcutAppId $path 'JiaYouWu.Azimuth' }
        catch { Note "捷徑已建立，但工作列可能會把它和 Slicer 分開顯示（$($_.Exception.Message)）" }
    }

    # ------------------------------------------------------------------ main
    try {
        if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitOperatingSystem) { throw '這個安裝程式只支援 64 位元 Windows；Mac 請用 install.sh。' }
        if ($env:AZIMUTH_SEG_OPTIONS) { Write-SegOptions $env:AZIMUTH_SEG_OPTIONS; return }
        Write-Host ''
        Write-Host 'Azimuth — Implant Planning 安裝程式' -ForegroundColor White
        Write-Host ''

        # how to segment: asked first, so the rest runs without anyone watching
        $segChoice = Get-SegChoice

        # 1. find the release
        Say '尋找最新版 Azimuth'
        $repos = if ($env:AZIMUTH_REPO) { @($env:AZIMUTH_REPO) } else { @($PublicRepo, $PrivateRepo) }
        $pick = $null; $token = $null; $newToken = $false
        foreach ($repo in $repos) {
            try {
                $pick = Select-Release (Get-Releases $repo $env:AZIMUTH_TOKEN)
                if ($pick) { $token = $env:AZIMUTH_TOKEN; break }
            } catch {
                $code = Get-Status $_
                if ($code -notin @(401, 403, 404)) { throw "連不到 GitHub（$($_.Exception.Message)）：請確認網路" }
                if ($repo -eq $PublicRepo -and -not $env:AZIMUTH_REPO) { continue }  # public repo not there (yet)
                $token = $env:AZIMUTH_TOKEN
                if (-not $token) { $token = Read-SavedToken }
                if (-not $token) { $token = Read-TokenFromUser; $newToken = $true }
                try { $pick = Select-Release (Get-Releases $repo $token) }
                catch {
                    if ($env:AZIMUTH_TOKEN -or $newToken) { throw 'GitHub 拒絕存取：token 無效、過期，或沒有這個 repo 的讀取權限。' }
                    Note '之前存的 token 已失效（過期或被撤銷），請貼一組新的。'  # one try with a new token
                    $token = Read-TokenFromUser; $newToken = $true
                    try { $pick = Select-Release (Get-Releases $repo $token) }
                    catch { throw 'GitHub 拒絕存取：token 無效、過期，或沒有這個 repo 的讀取權限。' }
                }
                if ($pick) { break }
            }
        }
        if (-not $pick) { throw '還沒有可安裝的 Azimuth 發行版本（GitHub Releases 是空的）。' }
        $v = $pick.Version
        $beta = if ($pick.Pre) { '（beta）' } else { '' }
        Note "Azimuth $v${beta}，來自 $repo"

        $assets = @{}
        foreach ($a in $pick.Release.assets) { $assets[$a.name] = $a }
        $tmp = Join-Path $env:TEMP ('azimuth-dl-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        try {
            $jsonPath = Join-Path $tmp "Azimuth-$v.json"
            Save-Asset $assets["Azimuth-$v.json"] $jsonPath $token
            $info = Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([string]$info.version -ne $v) { throw "版本資訊檔與版號不符（$($info.version) ≠ ${v}）" }

            # 2. 3D Slicer
            $slicerExe = Install-Slicer ([string]$info.slicer)

            # 3. Azimuth (kept when this version is already installed and intact)
            $final = Join-Path $Root "versions\$v"
            $cur = Join-Path $Root 'current.txt'
            $have = (Test-Path -LiteralPath (Join-Path $final 'MANIFEST.sha256')) -and (Test-Path -LiteralPath $cur) -and
                    (([IO.File]::ReadAllText($cur)).Trim() -eq $v) -and (Test-Path -LiteralPath (Join-Path $Root 'Azimuth.exe'))
            if ($have) {
                Say "Azimuth $v 已安裝"
            } else {
                if (-not $assets.ContainsKey([string]$info.zip)) { throw "發行版本缺少安裝包 $($info.zip)" }
                Say ("下載 Azimuth ${v}（{0:N0} MB）" -f ([double]$info.size / 1MB))
                $zip = Join-Path $tmp ([string]$info.zip)
                Save-Asset $assets[[string]$info.zip] $zip $token
                Say '驗證下載檔'
                if ((Get-Sha256 $zip) -ne ([string]$info.sha256).ToLower()) { throw '下載檔的 SHA-256 與發行資訊不符：檔案損毀或被更改，未安裝' }
                Say "安裝到 $Root"
                Install-Package $zip $info
            }
        } finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }

        # 4. Python packages, DentalSegmentator
        Invoke-SlicerSetup $slicerExe (Join-Path $Root "versions\$v")

        if ($segChoice) { Install-Segmentation $slicerExe (Join-Path $Root "versions\$v") $segChoice }
        elseif ($env:AZIMUTH_NO_SEGMENTATOR -ne '1') { Note '還沒有設定分割方式：可在 Azimuth 的「設定 → 分割方式」選擇。' }

        # 5. shortcuts, token
        $launcher = Join-Path $Root 'Azimuth.exe'
        if ($env:AZIMUTH_NO_SHORTCUTS -ne '1') {
            New-Shortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Azimuth.lnk') $launcher
            New-Shortcut (Join-Path ([Environment]::GetFolderPath('Programs')) 'Azimuth.lnk') $launcher
            Note '已在桌面與開始功能表建立 Azimuth 捷徑。'
        }
        if ($token -and ($newToken -or $env:AZIMUTH_SAVE_TOKEN -eq '1')) { Save-Token $token; Note '已把 token 加密存好，之後開啟時的更新檢查會用它。' }

        Write-Host ''
        Done "完成：Azimuth $v 與 3D Slicer $($info.slicer) 已安裝。雙擊桌面的 Azimuth 開啟。"
    } catch {
        Write-Host ''
        Write-Host "安裝沒有完成：$($_.Exception.Message)" -ForegroundColor Red
        Write-Host '已安裝的部分會保留；問題排除後再執行一次即可。' -ForegroundColor Red
        if ($env:AZIMUTH_PAUSE_ON_ERROR -eq '1') { Read-Host '按 Enter 關閉這個視窗' | Out-Null }
        exit 1
    }
}
