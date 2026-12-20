function New-PushpinDraftSession {
    param($Context, [string]$File, [bool]$Exists)

    @{
        Context   = $Context
        File      = $File
        Directory = [IO.Path]::GetTempPath()
        Original  = if ($Exists) {
            Get-PushpinFileDigest $File
        } else {
            $null
        }

        Source    = $null
        Package   = $null
        Images    = @{}
    }
}

function Get-PushpinFileDigest {
    param([string]$Path)

    $handle = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
    try {
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($handle))
    } finally {
        $handle.Dispose()
    }
}

function Clear-PushpinDraftImages {
    param($Session)

    $Session.Source = $Session.Package = $null

    foreach ($item in $Session.Images.Values) {
        if (![IO.File]::Exists($item.Path)) {
            continue
        }

        try {
            if ((Get-PushpinFileDigest $item.Path) -cne $item.Hash) {
                throw 'The file changed.'
            }

            [IO.File]::Delete($item.Path)
        } catch {
            [Console]::Error.WriteLine("Pushpin could not remove $($item.Path). $($_.Exception.Message)")
        }
    }

    $Session.Images.Clear()
}

function Get-PushpinDraftImage {
    param($Session, $Policy)

    $key = "$($Policy.Mode)/$($Policy.Keep)"
    if (!$Session.Images.ContainsKey($key)) {
        $path = [IO.Path]::Combine($Session.Directory, '.pushpin-trial-' + [guid]::NewGuid().ToString('N') + '.exe')
        $digest = $null
        $null = Write-PushpinPackage $Session.Package $path $Policy -Digest ([ref]$digest)
        $Session.Images[$key] = @{
            Path = $path
            Hash = $digest
        }
    }

    $Session.Images[$key]
}

function Get-PushpinTrialImage {
    param($Session, [string]$Action, [string]$Source)

    if ($Action -eq 'Refresh' -or ![string]::Equals($Session.Source, $Source, [StringComparison]::Ordinal)) {
        # Invalidate before capture so a failed refresh cannot publish an old snapshot.
        Clear-PushpinDraftImages $Session
        $Session.Package = New-PushpinTaskPackage $Session.Context $Source
        $null = Get-PushpinDraftImage $Session $Session.Context.Policy
        $Session.Source = $Source
    }

    $policy = switch ($Action) {
        'Debug' {
            Resolve-PushpinPolicy @{
                WindowMode = 'NewConsole'
                KeepOpen   = $true
            }
        }

        'Preview' {
            $Session.Context.Policy
        }

        default {
            Resolve-PushpinPolicy @{WindowMode = 'Current' }
        }
    }

    Get-PushpinDraftImage $Session $policy
}

function Invoke-PushpinDraftTrial {
    param($Session, [string]$Action, [string]$Source)

    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        if ($Action -eq 'InSession') {
            [Console]::Write('Apply saved state and run in this pwsh? Changes persist. [y/N] ')
            $reply = [Console]::ReadKey($true)
            [Console]::WriteLine()
            if ($reply.KeyChar -notin 'Y', 'y') {
                [Console]::WriteLine('InSession canceled.')
                return
            }
        }

        if ($Session.Context.RunAsAdministrator) {
            $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
            try {
                $principal = [Security.Principal.WindowsPrincipal]::new($identity)
                if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
                    throw 'Administrator trials require an elevated shell.'
                }
            } finally {
                $identity.Dispose()
            }
        }

        $reused = $Action -ne 'Refresh' -and [string]::Equals($Session.Source, $Source, [StringComparison]::Ordinal)
        $image = Get-PushpinTrialImage $Session $Action $Source
        $label = if ($reused) {
            'cached'
        } else {
            'captured'
        }

        $ready = $timer.ElapsedMilliseconds
        [Console]::WriteLine("[Pushpin] $Action | $label | ready in $ready ms")
        # Lock out writes from the integrity check through process creation.
        $lock = [IO.File]::Open($image.Path, 'Open', 'Read', 'Read')
        try {
            if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($lock)) -cne $image.Hash) {
                throw 'The trial file changed. Press Ctrl+F5 to capture again.'
            }

            if ($Action -eq 'InSession') {
                & "$script:PushpinRoot\Private\Core\Receive-Result.ps1" -Path $image.Path -InSession -Confirm:$false | Out-Host
                $status = 'InSession complete'
            } else {
                $info = [Diagnostics.ProcessStartInfo]::new($image.Path)
                $info.UseShellExecute = $false
                $info.WorkingDirectory = $Session.Package.Data.DirectoryName
                $child = [Diagnostics.Process]::Start($info)
                try {
                    $child.WaitForExit()
                    $status = "Exit $($child.ExitCode)"
                } finally {
                    $child.Dispose()
                }
            }
        } finally {
            $lock.Dispose()
        }

        if ([Console]::CursorLeft) {
            [Console]::WriteLine()
        }

        [Console]::WriteLine("[Pushpin] $status | $($timer.ElapsedMilliseconds) ms total")
    } catch {
        [Console]::Error.WriteLine("[Pushpin] $Action failed | $($_.Exception.Message)")
    }
}

function Complete-PushpinDraft {
    param($Session, [string]$Source)

    $file = $Session.File
    $replace = $null -ne $Session.Original
    if ($replace -and (![IO.File]::Exists($file) -or (Get-PushpinFileDigest $file) -cne $Session.Original)) {
        throw 'The destination changed while editing. No changes were saved.'
    }

    if (![string]::Equals($Session.Source, $Source, [StringComparison]::Ordinal)) {
        $package = New-PushpinTaskPackage $Session.Context $Source
        Write-PushpinPackage $package $file $Session.Context.Policy -Replace:$replace
        return
    }

    $image = Get-PushpinDraftImage $Session $Session.Context.Policy
    $stage = $image.Path
    $copy = [IO.Path]::GetPathRoot($file) -ne [IO.Path]::GetPathRoot($stage)
    $created = $false
    try {
        # For a different volume, stage a byte-for-byte copy beside the
        # destination first. The last rename is local on either path.
        if ($copy) {
            $stage = [IO.Path]::Combine([IO.Path]::GetDirectoryName($file), '.pushpin-' + [guid]::NewGuid().ToString('N') + '.tmp')
            [IO.File]::Copy($image.Path, $stage, $false)
            $created = $true
        }

        if ((Get-PushpinFileDigest $stage) -cne $image.Hash) {
            throw 'The trial file changed. No changes were saved.'
        }

        if ($replace) {
            [IO.File]::Replace($stage, $file, [NullString]::Value)
        } else {
            [IO.File]::Move($stage, $file)
        }

        $created = $false
    } finally {
        if ($created -and [IO.File]::Exists($stage)) {
            [IO.File]::Delete($stage)
        }
    }

    [IO.FileInfo]::new($file)
}
