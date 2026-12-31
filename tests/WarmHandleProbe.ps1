$compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$source = "$PSScriptRoot\WarmHandles.cs"
Add-Type -Path $source
$manifest = "$PSScriptRoot\..\src\Pushpin.Launcher.manifest"
& $compiler /nologo /target:exe "/win32manifest:$manifest" "/out:$Root\probe.exe" $source
if ($LASTEXITCODE) {
    throw 'Unable to build the standard handle probe.'
}

$plain = & "$Root\probe.exe"
$pipe = 'hello' | & "$Root\probe.exe"
[IO.File]::WriteAllLines("$Root\handles.txt", [string[]]@("parent $([WarmHandles]::Describe())", "assignment $plain", "pipeline $pipe"))
