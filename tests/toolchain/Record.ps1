param(
    [string]$Root,
    [string]$Case,
    [string]$Tier,
    [string]$PythonPrefix,
    [string]$VS
)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp" -or $env:USERPROFILE -ne "$Root\user" -or $PWD.Path -ne "$Root\任务 dir") {
    throw 'An isolated worker is required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$env:PATH += ";$env:WINDIR\System32\Wbem;$env:WINDIR\System32\WindowsPowerShell\v1.0"
$env:HOME = $env:USERPROFILE
$env:VSCMD_SKIP_SENDTELEMETRY = '1'
$env:CONDA_OFFLINE = 'true'
$env:CONDA_AUTO_ACTIVATE_BASE = 'false'
$env:LAB_PREFIX = $PythonPrefix
$base = [IO.Directory]::GetParent($PythonPrefix).Parent.FullName
$timer = [Diagnostics.Stopwatch]::StartNew()
if ($Case -in 'VS', 'Pair') {
    & "$VS\Common7\Tools\Launch-VsDevShell.ps1" -NoLogo -Arch amd64 -HostArch amd64 -SkipAutomaticLocation
}

if ($Case -in 'Conda', 'Pair') {
    if ($Case -eq 'Conda') {
        $hook = & "$base\Scripts\conda.exe" shell.powershell hook
        if ($LASTEXITCODE) {
            throw 'Conda hook failed.'
        }

        $hook | Out-String | Invoke-Expression
    } else {
        . "$base\shell\condabin\conda-hook.ps1"
    }

    conda activate $PythonPrefix
    if ($env:CONDA_PREFIX -ne $PythonPrefix) {
        throw 'Conda did not activate the test prefix.'
    }
}

$elapsed = $timer.ElapsedMilliseconds
$body = switch ($Case) {
    'VS' {
        {
            if (!$env:INCLUDE -or !$env:LIB -or !$env:WindowsSdkDir -or !$env:VCToolsInstallDir) {
                throw 'Incomplete VS development environment.'
            }

            cl.exe /nologo /Zs headers.c
            if ($LASTEXITCODE) {
                throw 'Header check failed.'
            }

            'PASS-VS'
        }
    }
    'Conda' {
        {
            python.exe -I -B -S -c 'import os,sys; assert os.path.samefile(sys.prefix,os.environ["LAB_PREFIX"]) and os.path.samefile(sys.prefix,os.environ["CONDA_PREFIX"]) and os.environ["CONDA_SHLVL"]=="1" and os.environ.get("SSL_CERT_FILE"); print("PASS-CONDA")'
        }
    }
    'Pair' {
        { python.exe -I -B -S .\probe.py }
    }
}

if ($Tier -eq 'Direct') {
    & $body
    if ($LASTEXITCODE) {
        exit $LASTEXITCODE
    }

    return
}

# DevShell may replace PSModulePath. Use only this experiment's build.
Import-Module -Name "$Root\模块\PwshPushpin\PwshPushpin.psd1"
$app = New-Starter -ScriptBlock $body -Snapshot $Tier -OutputFile ".\$Case-$Tier.exe" -WarningAction SilentlyContinue
$meta = Get-Starter $app
"Recorded $Case $Tier, initialization=$elapsed ms, modules=$($meta.RequiredModules.Count), notes=$($meta.Diagnostics.Count)"
