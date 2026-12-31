#Requires -Version 7.3

# Record ownership once for all source-installed versions sharing a module root.
class PushpinSourceTree {
    hidden [IO.DirectoryInfo[]] $levels
    hidden [string] $receipt
    hidden [Collections.Generic.List[IO.DirectoryInfo]] $created = [Collections.Generic.List[IO.DirectoryInfo]]::new()
    hidden [bool] $wroteReceipt

    PushpinSourceTree([string]$directory) {
        $root = [IO.DirectoryInfo]::new($directory)
        $this.levels = @($root, $root.Parent, $root.Parent.Parent)
        $this.receipt = [IO.Path]::Combine($directory, '.source-directories')
    }

    hidden [string] Identity([int]$depth) {
        $tokens = @('PwshPushpin.SourceDirectories/1')
        for ($i = 0; $i -lt $depth; $i++) {
            $folder = $this.levels[$i]
            $folder.Refresh()
            if (!$folder.Exists -or $folder.LinkTarget) {
                return ''
            }

            $tokens += $folder.CreationTimeUtc.Ticks.ToString([Globalization.CultureInfo]::InvariantCulture)
        }

        return $tokens -join '/'
    }

    [void] Prepare() {
        for ($i = $this.levels.Count - 1; $i -ge 0; $i--) {
            $folder = $this.levels[$i]
            if ($folder.Exists) {
                continue
            }

            $null = New-Item -ItemType Directory -Path $folder.FullName -ErrorAction Stop
            $this.created.Insert(0, $folder)
        }

        if (!$this.created.Count) {
            return
        }

        $identity = $this.Identity($this.created.Count)
        if (!$identity) {
            throw 'The source directory tree changed while installing.'
        }

        $bytes = [Text.Encoding]::ASCII.GetBytes($identity)
        $file = [IO.File]::Open($this.receipt, 'CreateNew', 'Write', 'None')
        $this.wroteReceipt = $true
        try {
            $file.Write($bytes, 0, $bytes.Length)
        } finally {
            $file.Dispose()
        }
    }

    hidden [void] RemoveEmpty([IO.DirectoryInfo[]]$folders) {
        foreach ($folder in $folders) {
            $folder.Refresh()
            if (!$folder.Exists -or $folder.LinkTarget -or $folder.GetFileSystemInfos().Length) {
                break
            }

            $folder.Delete($false)
        }
    }

    [void] Rollback() {
        if ($this.wroteReceipt) {
            [IO.File]::Delete($this.receipt)
        }

        $this.RemoveEmpty($this.created.ToArray())
    }

    [void] Release() {
        $file = [IO.FileInfo]::new($this.receipt)
        if (!$file.Exists -or $file.LinkTarget -or $file.Length -gt 256) {
            return
        }

        $identity = [IO.File]::ReadAllText($file.FullName)
        if (!$identity) {
            return
        }

        for ($depth = 1; $depth -le $this.levels.Count; $depth++) {
            if ($identity -ceq $this.Identity($depth)) {
                break
            }
        }

        if ($depth -gt $this.levels.Count) {
            return
        }

        $root = $this.levels[0]
        foreach ($child in $root.EnumerateDirectories()) {
            if (!$child.LinkTarget -and [IO.File]::Exists([IO.Path]::Combine($child.FullName, $root.Name + '.psd1'))) {
                return
            }
        }

        $file.Delete()
        $this.RemoveEmpty($this.levels[0..($depth - 1)])
    }
}
