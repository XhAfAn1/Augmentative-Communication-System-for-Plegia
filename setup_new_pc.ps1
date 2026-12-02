# =============================================================================
#  One-time setup of the AAC system on a new PC (run via setup_new_pc.bat).
#    setup_new_pc.bat          check everything and do all work that is needed (one run)
#    setup_new_pc.bat check    only report what is missing / what would be done; changes NOTHING
#  Safe to run again: steps that are already done are skipped.
#  Each Python program has its OWN venv inside this folder (nothing is installed into the global Python):
#    backend\venv               AI backend (prediction + speech)
#    Eye Tracking Module\venv   eye tracker (+ EMG sensor)
#  A venv cannot be copied to another PC: a copied one is renamed and built again here.
#  Log: logs\setup_<date>.log
# =============================================================================
param([string]$Mode = "install")
$ErrorActionPreference = "Continue"
$Check = ($Mode -eq "check")
$Root = $PSScriptRoot
$Backend = Join-Path $Root "backend"
$Tracker = Join-Path $Root "Eye Tracking Module"
$VenvPy = Join-Path $Backend "venv\Scripts\python.exe"
$TrackerPy = Join-Path $Tracker "venv\Scripts\python.exe"
$PyVersion = "3.13.8"                 # the Python the system was built and tested with
$LlamaVersion = "0.3.28"
$Problems = New-Object System.Collections.ArrayList
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

New-Item -ItemType Directory -Force (Join-Path $Root "logs") | Out-Null
try { Start-Transcript -Path (Join-Path $Root ("logs\setup_" + (Get-Date -Format "yyyyMMdd_HHmmss") + ".log")) | Out-Null } catch {}

function Step($t) { Write-Host ""; Write-Host "=== $t ===" -ForegroundColor Cyan }
function Ok($t)   { Write-Host "  [OK]   $t" -ForegroundColor Green }
function Todo($t) { Write-Host "  [TODO] $t" -ForegroundColor Yellow }
function Bad($t)  { Write-Host "  [!]    $t" -ForegroundColor Red; [void]$Problems.Add($t) }
function Info($t) { Write-Host "         $t" }

# a REQUIRED step: done without asking (check mode: only reported)
function Need($t) {
    if ($Check) { Info "(check only - would do: $t)"; return $false }
    Info "-> $t"
    return $true
}

# an OPTIONAL step: asks first
function Ask($q) {
    if ($Check) { Info "(check only - would ask: $q)"; return $false }
    $a = Read-Host "  $q [Y/n]"
    return ($a -eq "" -or $a -match "^[yY]")
}

# runs a program; in check mode only prints it. Returns $true on exit code 0.
function Run($exe, [string[]]$argv) {
    if ($Check) { Info "(check only - would run: $exe $($argv -join ' '))"; return $true }
    Info "> $exe $($argv -join ' ')"
    # Out-Host: the program's text goes to the screen. Without it PowerShell returns that text together with the
    # result, and any text counts as "true", so a FAILED install looked like a success.
    & $exe @argv | Out-Host
    return ($LASTEXITCODE -eq 0)
}

# true if the program runs and exits with 0 (output hidden)
function Works($exe, [string[]]$argv) {
    try { & $exe @argv *> $null; return ($LASTEXITCODE -eq 0) } catch { return $false }
}

function Has-Winget { return [bool](Get-Command winget -ErrorAction SilentlyContinue) }

# downloads a file to %TEMP%; $null on failure
function Download($url, $name) {
    $f = Join-Path $env:TEMP $name
    Info "Downloading $url ..."
    try { Invoke-WebRequest -Uri $url -OutFile $f -UseBasicParsing; return $f }
    catch { Info "download failed: $($_.Exception.Message)"; return $null }
}

# runs an installer as administrator (Windows asks for permission) and waits
function Run-Admin($exe, [string]$argline) {
    Info "> $exe $argline  (as administrator)"
    try { $p = Start-Process -FilePath $exe -ArgumentList $argline -Verb RunAs -Wait -PassThru; return ($p.ExitCode -eq 0 -or $p.ExitCode -eq 3010) }
    catch { Info "not started: $($_.Exception.Message)"; return $false }
}

function Find-Python313 {
    $c = @()
    try { $p = & py -3.13 -c "import sys;print(sys.executable)" 2>$null; if ($LASTEXITCODE -eq 0 -and $p) { $c += "$p".Trim() } } catch {}
    foreach ($x in @("$env:ProgramFiles\Python313\python.exe", "C:\Python313\python.exe",
                     "$env:LOCALAPPDATA\Programs\Python\Python313\python.exe")) { if (Test-Path $x) { $c += $x } }
    try {
        foreach ($w in (Get-Command python -All -ErrorAction Stop | ForEach-Object { $_.Source })) {
            if ($w -match "WindowsApps") { continue }          # the Microsoft Store stub, not a real Python
            $v = & $w -c "import sys;print('%d.%d'%sys.version_info[:2])" 2>$null
            if ("$v".Trim() -eq "3.13") { $c += $w }
        }
    } catch {}
    # a venv's python.exe is not a base Python: skip ours
    return ($c | Where-Object { $_ -and ($_ -notmatch "\\venv\\") } | Select-Object -First 1)
}

function Install-Python {
    if (Has-Winget) {
        [void](Run "winget" @("install", "-e", "--id", "Python.Python.3.13", "--scope", "machine", "--accept-package-agreements",
                              "--accept-source-agreements", "--override",
                              "/quiet InstallAllUsers=1 PrependPath=1 Include_launcher=1 Include_tcltk=1 Include_pip=1"))
        if (Find-Python313) { return }
    }
    $f = Download "https://www.python.org/ftp/python/$PyVersion/python-$PyVersion-amd64.exe" "python-$PyVersion-amd64.exe"
    if ($f) { [void](Run-Admin $f "/quiet InstallAllUsers=1 PrependPath=1 Include_launcher=1 Include_tcltk=1 Include_pip=1") }
}

function Find-VS([string]$range) {
    # installation path of a Visual Studio with the C++ tools; $range e.g. "[17.0,18.0)" = VS 2022
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path $vswhere)) { return $null }
    $a = @("-products", "*", "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64", "-property", "installationPath")
    if ($range) { $a += @("-version", $range) }
    $p = & $vswhere @a 2>$null | Select-Object -First 1
    if ($p) { return "$p".Trim() } else { return $null }
}

function Install-VSBuildTools {
    if (-not (Need "install Visual Studio 2022 Build Tools with C++ (free, several GB, 10-30 min)")) { return $false }
    $args2 = "--passive --wait --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
    if (Has-Winget) {
        if (Run "winget" @("install", "--id", "Microsoft.VisualStudio.2022.BuildTools", "--accept-package-agreements",
                           "--accept-source-agreements", "--override", $args2)) { return $true }
    }
    $f = Download "https://aka.ms/vs/17/release/vs_BuildTools.exe" "vs_BuildTools.exe"
    if ($f) { return (Run-Admin $f $args2) }
    return $false
}

# builds llama-cpp-python from source inside the VS C++ environment (CPU or CUDA)
function Build-Llama([string]$vsPath, [bool]$cuda) {
    $bat = Join-Path $env:TEMP "aac_build_llama.bat"
    $lines = @("@echo off", "call `"$vsPath\VC\Auxiliary\Build\vcvars64.bat`" >nul", "set CMAKE_GENERATOR=Ninja", "set FORCE_CMAKE=1")
    if ($cuda) { $lines += "set `"CMAKE_ARGS=-DGGML_CUDA=on -DCMAKE_CUDA_ARCHITECTURES=native`"" }
    $lines += "`"$VenvPy`" -m pip install `"llama-cpp-python==$LlamaVersion`" --force-reinstall --no-deps --no-cache-dir --no-binary llama-cpp-python"
    $lines += "exit /b %ERRORLEVEL%"
    if ($Check) { Info "(check only - would build llama-cpp-python $LlamaVersion from source, CUDA=$cuda, with $vsPath)"; return $true }
    Set-Content -Path $bat -Value $lines -Encoding ASCII
    Info "Building llama-cpp-python (CUDA=$cuda). This takes a while (GPU build: 20-40 min)..."
    & cmd /c "`"$bat`"" | Out-Host                  # see Run: the text must not become part of the result
    return ($LASTEXITCODE -eq 0)
}

# makes <dir>\venv work on THIS PC and installs <req> into it when an import of <imports> fails
function Ensure-Venv([string]$dir, [string]$label, [string]$req, [string]$imports) {
    $venv = Join-Path $dir "venv"
    $vpy = Join-Path $venv "Scripts\python.exe"
    $works = (Test-Path $vpy) -and (Works $vpy @("-c", "import sys; assert sys.version_info[:2] == (3, 13)"))
    if ($works) { Ok "$label venv works" }
    else {
        if (Test-Path $venv) {
            $old = "venv_from_other_pc_" + (Get-Date -Format "yyyyMMdd_HHmmss")
            Todo "$label venv was copied from another PC and does not work here: renamed to $old (you can delete it)"
            if (-not $Check) { Rename-Item $venv $old }
        } else { Todo "$label venv does not exist yet" }
        if (Run $Py @("-m", "venv", $venv)) { if (-not $Check) { Ok "$label venv created" } }
        else { Bad "creating the $label venv failed"; return }
    }
    if (-not (Test-Path $vpy)) { if ($Check) { Info "(check only - would install $req)" }; return }
    if (Works $vpy @("-c", "import $imports")) { Ok "$label packages installed"; return }
    Todo "$label packages missing"
    if (-not $Online) { Bad "$label packages cannot be installed without internet: connect and run this setup again"; return }
    Info "Installing $label packages from $(Split-Path $req -Leaf) (first time: can take a while)..."
    [void](Run $vpy @("-m", "pip", "install", "--upgrade", "pip"))
    if (-not (Run $vpy @("-m", "pip", "install", "-r", $req))) { Bad "installing the $label packages failed (see above)" }
    elseif (Works $vpy @("-c", "import $imports")) { Ok "$label packages installed" }
    else { Bad "$label packages installed, but 'import $imports' still fails (see above)" }
}

Write-Host "AAC system - setup for this PC   (mode: $Mode)" -ForegroundColor Cyan
Write-Host "Folder: $Root"
if ($Check) { Write-Host "CHECK ONLY: nothing will be installed or changed." -ForegroundColor Yellow }
else { Write-Host "Everything required is done automatically. Windows may ask for administrator permission a few times." }

# -----------------------------------------------------------------------------
Step "1. Files that must be copied with the folder"
foreach ($f in @("backend\qwen2.5-0.5b-instruct-q8_0.gguf", "backend\Llama-3.2-3B-Instruct-Q4_K_M.gguf", "backend\vocab.json",
                 "backend\trigrams.json", "backend\main.py", "backend\requirements-lock.txt",
                 "Eye Tracking Module\tracker_service.py", "Eye Tracking Module\requirements.txt", "frontend\pubspec.yaml")) {
    $p = Join-Path $Root $f
    if ((Test-Path $p) -and ((Get-Item $p).Length -gt 0)) { Ok $f } else { Bad "missing: $f (copy the whole Combined System folder again)" }
}

# -----------------------------------------------------------------------------
Step "2. This PC: internet, long file paths, camera access, Arduino"
$Online = $false
try { [void](Invoke-WebRequest -Uri "https://pypi.org/simple/pip/" -Method Head -UseBasicParsing -TimeoutSec 10); $Online = $true } catch {}
if ($Online) { Ok "internet works (needed the first time: Python packages, Pocket TTS voices; Edge voices always)" }
else { Todo "no internet: installs that are still needed will fail. The Windows voice works offline." }

$lpKey = "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem"
$lp = (Get-ItemProperty $lpKey -Name LongPathsEnabled -ErrorAction SilentlyContinue).LongPathsEnabled
if ($lp -eq 1) { Ok "long file paths enabled" }
else {
    Todo "long file paths are off (PyTorch has very long file paths; pip can fail with a 'No such file' error)"
    if (Need "enable long file paths") {
        [void](Run-Admin "reg.exe" "add `"HKLM\SYSTEM\CurrentControlSet\Control\FileSystem`" /v LongPathsEnabled /t REG_DWORD /d 1 /f")
        $lp = (Get-ItemProperty $lpKey -Name LongPathsEnabled -ErrorAction SilentlyContinue).LongPathsEnabled
        if ($lp -eq 1) { Ok "long file paths enabled" }
        else { Todo "could not enable them: if pip fails, move this folder to a short path such as C:\AAC and run the setup again" }
    }
}

$camRel = "Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam"
$camSys = (Get-ItemProperty "HKLM:\$camRel" -Name Value -ErrorAction SilentlyContinue).Value
$camUsr = (Get-ItemProperty "HKCU:\$camRel" -Name Value -ErrorAction SilentlyContinue).Value
$camApp = (Get-ItemProperty "HKCU:\$camRel\NonPackaged" -Name Value -ErrorAction SilentlyContinue).Value
if ($camSys -eq "Deny") { Bad "camera access is switched off for the whole PC: Settings > Privacy > Camera (needs an administrator)" }
elseif ($camUsr -eq "Deny" -or $camApp -eq "Deny") {
    Todo "camera access for desktop apps is switched off (the eye cameras would not open)"
    if (Need "switch on camera access for desktop apps (Settings > Privacy > Camera)") {
        foreach ($k in @("HKCU:\$camRel", "HKCU:\$camRel\NonPackaged")) {
            if (-not (Test-Path $k)) { New-Item -Path $k | Out-Null }
            Set-ItemProperty -Path $k -Name Value -Value "Allow"
        }
        Ok "camera access switched on"
    }
} else { Ok "camera access for desktop apps allowed" }

$ports = @()
try { $ports = [System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object } catch {}
Info ("COM ports now: " + $(if ($ports) { $ports -join ", " } else { "none (plug in the EMG Arduino to see it here)" }) +
      "  - the tracker finds the Arduino's port by itself")
try {
    $noDriver = Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object {
        $_.Status -eq "Error" -and $_.FriendlyName -match "CH34|USB2.0-Ser|USB-SERIAL|Arduino|CP210|FTDI|Serial" }
    foreach ($d in $noDriver) { Todo "no driver for '$($d.FriendlyName)': install its driver (cheap Arduino clones: CH340 driver)" }
} catch {}

# -----------------------------------------------------------------------------
Step "3. Python $PyVersion (base for both venvs)"
$Py = Find-Python313
if ($Py) { Ok "Python 3.13: $Py" }
else {
    Todo "Python 3.13 not found"
    if (Need "install Python $PyVersion (for all users)") { Install-Python; $Py = Find-Python313 }
    if ($Py) { Ok "Python 3.13: $Py" } elseif (-not $Check) { Bad "Python 3.13 could not be installed: https://www.python.org/downloads/ (tick 'tcl/tk' and 'Add python.exe to PATH'), then run this setup again" }
}
if ($Py -and -not (Works $Py @("-c", "import tkinter"))) {
    Bad "this Python has no tkinter (installed without 'tcl/tk'): Windows Settings > Apps > Python 3.13 > Modify > tick 'tcl/tk and IDLE', then run this setup again"
}

# -----------------------------------------------------------------------------
Step "4. Eye tracker environment (Eye Tracking Module\venv)"
if ($Py) { Ensure-Venv $Tracker "eye tracker" (Join-Path $Tracker "requirements.txt") "numpy, cv2, PIL, matplotlib, serial, tkinter" }

# -----------------------------------------------------------------------------
Step "5. AI backend environment (backend\venv)"
if ($Py) { Ensure-Venv $Backend "AI backend" (Join-Path $Backend "requirements-lock.txt") "fastapi, uvicorn, pydantic, numpy, scipy, edge_tts, pygame, pocket_tts" }

# -----------------------------------------------------------------------------
Step "6. Prediction engine (llama-cpp-python ${LlamaVersion}, GPU or CPU)"
if ($Py -and ((Test-Path $VenvPy) -or $Check)) {
    $have = $null
    if (Test-Path $VenvPy) {
        try { $have = & $VenvPy -c "import llama_cpp;print(llama_cpp.__version__, 'GPU' if llama_cpp.llama_supports_gpu_offload() else 'CPU')" 2>$null } catch {}
        if ($LASTEXITCODE -ne 0) { $have = $null }
    }
    $gpuName = $null
    try { $gpuName = (& nvidia-smi --query-gpu=name --format=csv,noheader 2>$null | Select-Object -First 1) } catch {}
    $nvcc = $null
    if ($env:CUDA_PATH -and (Test-Path (Join-Path $env:CUDA_PATH "bin\nvcc.exe"))) { $nvcc = Join-Path $env:CUDA_PATH "bin\nvcc.exe" }
    $vs2022 = Find-VS "[17.0,18.0)"
    $vsAny = Find-VS $null
    Info ("NVIDIA GPU: " + $(if ($gpuName) { $gpuName } else { "none" }) + " | CUDA Toolkit: " + $(if ($nvcc) { $nvcc } else { "not installed" }) +
          " | VS 2022 C++: " + $(if ($vs2022) { "yes" } else { "no" }))
    if ($have) {
        Ok "installed and working: $have"
        if ("$have" -match "CPU" -and $gpuName) { Info "Running on the CPU. For the GPU version: install the CUDA Toolkit + VS 2022 Build Tools, delete nothing, run this setup again and answer Y to the GPU build." }
    } elseif (-not $Online -and -not $Check) {
        Bad "llama-cpp-python is not installed and there is no internet: word/sentence predictions will not work (speech still works)"
    } else {
        Todo "llama-cpp-python is not installed (or does not load on this PC)"
        $done = $false
        if ($gpuName -and $nvcc -and $vs2022) {
            if (Ask "Build the GPU version for '$gpuName' (much faster sentence suggestions, build takes 20-40 min)?") { $done = Build-Llama $vs2022 $true }
        } elseif ($gpuName) {
            Info "An NVIDIA GPU is present. For the GPU version this PC needs the CUDA Toolkit (https://developer.nvidia.com/cuda-downloads)"
            Info "and Visual Studio 2022 Build Tools (CUDA 13.0 does not accept VS 2026). Installing the CPU version now; it works everywhere."
        }
        if (-not $done) {
            Info "Trying a ready-made CPU version first..."
            $done = Run $VenvPy @("-m", "pip", "install", "llama-cpp-python==$LlamaVersion", "--only-binary=llama-cpp-python",
                                  "--extra-index-url", "https://abetlen.github.io/llama-cpp-python/whl/cpu")
            if (-not $done) {
                Info "No ready-made version for this Python: building the CPU version (needs Visual Studio C++ tools)."
                if (-not $vsAny) { if (Install-VSBuildTools) { $vsAny = Find-VS $null } }
                if ($vsAny) { $done = Build-Llama $vsAny $false }
            }
        }
        if ($Check) { }
        elseif ($done -and (Works $VenvPy @("-c", "import llama_cpp"))) { Ok ("installed: " + (& $VenvPy -c "import llama_cpp;print(llama_cpp.__version__, 'GPU' if llama_cpp.llama_supports_gpu_offload() else 'CPU')")) }
        else { Bad "llama-cpp-python could not be installed: word/sentence predictions will not work (speech still works)" }
    }
}

# -----------------------------------------------------------------------------
Step "7. Pocket TTS voices (downloaded once, then they work offline)"
$hfHub = if ($env:HF_HOME) { Join-Path $env:HF_HOME "hub" } else { Join-Path $env:USERPROFILE ".cache\huggingface\hub" }
if (Test-Path (Join-Path $hfHub "models--kyutai--pocket-tts*")) { Ok "Pocket TTS model already downloaded" }
elseif (-not (Test-Path $VenvPy) -and -not $Check) { Todo "skipped: the AI backend venv is not ready" }
elseif (-not $Online -and -not $Check) { Todo "no internet: Pocket TTS downloads its voices on first use (Windows voice works offline)" }
elseif (Need "download the Pocket TTS model and its 7 voices (about 1 GB, a few minutes)") {
    $script = Join-Path $env:TEMP "aac_pocket_download.py"
    @(
        "import re, sys",
        "src = open(sys.argv[1], encoding='utf-8').read().split('POCKET_VOICES = [')[1].split(']')[0]",
        "from pocket_tts import TTSModel",
        "m = TTSModel.load_model()",
        "for v in re.findall(r'`"id`": `"(\w+)`"', src):",
        "    print('voice', v, flush=True); m.get_state_for_audio_prompt(v)",
        "print('done')"
    ) | Set-Content -Path $script -Encoding UTF8
    if (Run $VenvPy @($script, (Join-Path $Backend "tts_manager.py"))) { Ok "Pocket TTS ready" }
    else { Todo "Pocket TTS download failed: it tries again on first use (Edge and Windows voices are not affected)" }
}

# -----------------------------------------------------------------------------
Step "8. system_config.json (which Python the app starts each program with)"
$cfgPath = Join-Path $Root "system_config.json"
$want = [ordered]@{
    "_comment"       = "Read by the AAC app (frontend) at start. Paths may be absolute or relative to this folder. Each program has its own venv (made by setup_new_pc.bat)."
    "backend_python" = "backend/venv/Scripts/python.exe"
    "tracker_python" = "Eye Tracking Module/venv/Scripts/python.exe"
    "start_tracker"  = $true
    "start_backend"  = $true
}
$cfg = $null
try { $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json } catch {}
if ($cfg) { foreach ($k in @("start_tracker", "start_backend")) { if ($null -ne $cfg.$k) { $want[$k] = [bool]$cfg.$k } } }
if ($cfg -and $cfg.backend_python -eq $want.backend_python -and $cfg.tracker_python -eq $want.tracker_python) { Ok "both programs use their own venv" }
else {
    Todo ("tracker_python: '" + $(if ($cfg) { $cfg.tracker_python }) + "' -> '$($want.tracker_python)'; backend_python -> '$($want.backend_python)'")
    if (-not $Check) { (New-Object PSObject -Property $want | ConvertTo-Json) | Set-Content -Path $cfgPath -Encoding UTF8; Ok "saved" }
}

# -----------------------------------------------------------------------------
Step "9. The AAC app (Flutter, Windows)"
$exe = Join-Path $Root "frontend\build\windows\x64\runner\Release\synaptalk.exe"
$front = Join-Path $Root "frontend"
$needBuild = $true
if (Test-Path $exe) {
    $t = (Get-Item $exe).LastWriteTime
    $n = (Get-ChildItem -LiteralPath (Join-Path $front "lib"), (Join-Path $front "pubspec.yaml") -Recurse -File |
          Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime
    $needBuild = ($n -gt $t)
}
$vcrt = @("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll") | Where-Object { -not (Test-Path (Join-Path $env:WINDIR "System32\$_")) }
if ($vcrt) {
    Todo "Microsoft Visual C++ runtime missing ($($vcrt -join ', ')) - the app needs it"
    if (Need "install the Microsoft Visual C++ runtime") {
        $ok = $false
        if (Has-Winget) { $ok = Run "winget" @("install", "-e", "--id", "Microsoft.VCRedist.2015+.x64", "--accept-package-agreements", "--accept-source-agreements") }
        if (-not $ok) { $f = Download "https://aka.ms/vs/17/release/vc_redist.x64.exe" "vc_redist.x64.exe"; if ($f) { $ok = Run-Admin $f "/install /quiet /norestart" } }
        if (-not $ok) { Bad "Visual C++ runtime could not be installed: https://aka.ms/vs/17/release/vc_redist.x64.exe" }
    }
} else { Ok "Visual C++ runtime present" }
if (-not $needBuild) { Ok "app already built and up to date: start_aac.bat starts it without building" }
else {
    Todo "the app has to be built (start_aac.bat does it automatically). Tip: copy frontend\build from a PC where it is built, then no build is needed here."
    if (Get-Command flutter -ErrorAction SilentlyContinue) { Ok "Flutter found" }
    else { Bad "Flutter SDK not found: install it (https://docs.flutter.dev/get-started/install/windows/desktop), add flutter\bin to PATH, run this setup again" }
    if (-not (Find-VS $null)) {
        Todo "building the app needs Visual Studio C++ tools"
        [void](Install-VSBuildTools)
    } else { Ok "Visual Studio C++ tools found" }
}

# -----------------------------------------------------------------------------
Step "Summary"
if ($Check) { Write-Host "  Check only - nothing was changed. Run setup_new_pc.bat without 'check' to do the work." -ForegroundColor Yellow }
if ($Problems.Count -eq 0) { Write-Host "  Everything needed is in place." -ForegroundColor Green }
else { Write-Host "  Still to fix:" -ForegroundColor Red; foreach ($p in $Problems) { Write-Host "   - $p" -ForegroundColor Red } }
Write-Host ""
Write-Host "  On a new PC, after the first start:"
Write-Host "   1. Eye Tracking > Sensors: check which camera is the left / right eye (numbers differ between PCs; a laptop webcam is often camera 0)."
Write-Host "   2. Eye Tracking > Calibration: run a Full Calibration (new screen = new calibration)."
Write-Host "   3. Settings > Prediction Profile: choose Patient (or Test), and switch GPU Acceleration on/off as wanted."
try { Stop-Transcript | Out-Null } catch {}
if (-not $Check -and $Problems.Count -eq 0) {
    if (Ask "Start the AAC system now (start_aac.bat)?") { Start-Process -FilePath (Join-Path $Root "start_aac.bat") -WorkingDirectory $Root }
}
