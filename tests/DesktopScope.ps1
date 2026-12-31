param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

$env:SCOPE_DIRECTORY = $PWD.Path
$env:SCOPE_ORIGIN = 'saved'
$env:WT_SESSION = 'recorded-tab'
$images = @{}
foreach ($target in 'pwsh', 'powershell') {
    $task = New-Starter -Prewarm {
        $place = if ($PWD.Path -eq $env:SCOPE_DIRECTORY) { 'saved-dir' } else { 'wrong-dir' }
        "$env:SCOPE_ORIGIN/$env:WT_SESSION/$env:TERM_PROGRAM/$env:FOREIGN_CLIENT/$($PSVersionTable.PSEdition)/$place"
        exit 37
    } -OutputMode Result -Snapshot Light -Engine $target -OutputFile ".\$target-before.exe"

    $images[$target] = "$Root\移动后\$target extra space.exe"
    Copy-Item -LiteralPath $task.FullName -Destination $images[$target]
}

$env:SCOPE_ORIGIN = 'controller'
$env:WT_SESSION = 'standby-tab'
try {
    Start-DesktopPool
    foreach ($exe in $script:coreExe, $script:desktopExe) {
        foreach ($target in 'pwsh', 'powershell') {
            $before = Wait-DesktopReady $target
            $name = [IO.Path]::GetFileNameWithoutExtension($exe)
            $mark = "caller-$name-$target"
            $psi = [Diagnostics.ProcessStartInfo]::new($exe)
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
            $psi.WorkingDirectory = "$Root\user"
            $psi.Environment['Path'] = "$env:SystemRoot\System32"
            $psi.Environment['PSModulePath'] = "$Root\user"
            foreach ($key in 'TERM_PROGRAM', 'WT_SESSION', 'SCOPE_ORIGIN', 'FOREIGN_CLIENT') {
                $psi.Environment[$key] = $mark
            }

            foreach ($word in '-NoProfile', '-NoLogo', '-NonInteractive', '-File', "$PSScriptRoot\DesktopScopeClient.ps1", $images[$target]) {
                $psi.ArgumentList.Add($word)
            }

            $child = [Diagnostics.Process]::Start($psi)
            try {
                $out = $child.StandardOutput.ReadToEndAsync()
                $err = $child.StandardError.ReadToEndAsync()
                Assert-Warm ($child.WaitForExit(15000) -and $out.Wait(2000) -and $err.Wait(2000)) 'unrelated caller completed'
                Assert-Warm ($child.ExitCode -eq 37 -and !$err.Result) "unrelated caller code $($child.ExitCode) $($err.Result)"
                $value = $out.Result.Trim()
                $edition = if ($target -eq 'pwsh') { 'Core' } else { 'Desktop' }
                $expected = "$($child.Id)/$($before.Worker)/saved/recorded-tab///$edition/saved-dir/37/user"
                Assert-Warm ($value -ceq $expected) "unrelated caller receipt $value expected $expected"
                $next = Assert-DesktopHit $before $before.Worker 37 'Result' $name
                Assert-Warm ($next.Parent -eq $child.Id) 'unrelated client identity'
                [pscustomobject]@{
                    Source = $name; Target = $target; Parent = $child.Id; Controller = $before.Controller
                    Expected = $before.Worker; Received = $value.Split('/')[1]; Replacement = $next.Worker
                    Value = $value
                } | Export-Csv "$Root\desktop-scope.csv" -NoTypeInformation -Append
            } finally {
                $child.Dispose()
            }
        }
    }
} finally {
    Stop-DesktopPool
}

"PASS moved files and unrelated caller environments $script:checks"
