#Requires -Version 7.3
using namespace System.Reflection.Metadata
using namespace System.Reflection.PortableExecutable
using namespace System.Security.Cryptography

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Templates,
    [Parameter(Mandatory)][System.Collections.IDictionary]$Resources
)

$ErrorActionPreference = 'Stop'

function Get-RunnerAssets {
    param([IO.Stream]$Stream)

    $pe = [PEReader]::new($Stream, [PEStreamOptions]::LeaveOpen)
    try {
        $metadata = [PEReaderExtensions]::GetMetadataReader($pe)
        $directory = $pe.PEHeaders.CorHeader.ResourcesDirectory
        $start = 0
        if (!$pe.PEHeaders.TryGetDirectoryOffset($directory, [ref]$start) -or
            $start -lt 0 -or $directory.Size -gt $Stream.Length - $start) {
            throw 'Missing or invalid managed resources.'
        }

        $content = $pe.GetSectionData($directory.RelativeVirtualAddress).GetContent(0, $directory.Size)
        $bytes = [Linq.Enumerable]::ToArray[byte]($content)
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($handle in $metadata.ManifestResources) {
            $resource = $metadata.GetManifestResource($handle)
            $name = $metadata.GetString($resource.Name)
            if (!$resource.Implementation.IsNil -or !$Resources.Contains($name) -or
                $name -cnotmatch '^[A-Za-z0-9_.]+$' -or !$seen.Add($name)) {
                throw "Unexpected embedded resource $name."
            }

            $offset = [int]$resource.Offset
            if ($offset -lt 0 -or $offset -gt $bytes.Length - 4) {
                throw "Invalid resource offset for $name."
            }

            $size = [BitConverter]::ToInt32($bytes, $offset)
            $offset += 4
            if ($size -le 0 -or $size -gt $bytes.Length - $offset) {
                throw "Invalid resource size for $name."
            }

            $sha = [SHA256]::Create()
            try {
                $digest = [Convert]::ToHexString($sha.ComputeHash($bytes, $offset, $size))
            } finally {
                $sha.Dispose()
            }

            if ($digest -cne (Get-FileHash -LiteralPath $Resources[$name]).Hash) {
                throw "Resource mismatch for $name."
            }

            '                    new RunnerAsset("' + $name + '", ' + ($start + $offset) + ', ' + $size + '),'
        }

        if ($seen.Count -ne $Resources.Count) {
            throw 'Missing embedded runner files.'
        }
    } finally {
        $pe.Dispose()
    }
}

# Only the build reads managed metadata. The launcher receives exact ranges for a pinned base.
'namespace PwshPushpin.Runtime {'
'    internal static class RunnerCatalog {'
'        internal static RunnerAsset[] For(string runtimeId) {'
foreach ($path in $Templates) {
    $inputFile = [IO.File]::OpenRead($path)
    try {
        $id = [Convert]::ToHexString([SHA256]::HashData($inputFile))
        $inputFile.Position = 0
        '            if (runtimeId == "' + $id + '") {'
        '                return new RunnerAsset[] {'
        Get-RunnerAssets $inputFile
        '                };'
        '            }'
        ''
    } finally {
        $inputFile.Dispose()
    }
}

'            throw new System.IO.InvalidDataException("Unsupported shared runner template.");'
'        }'
'    }'
'}'
