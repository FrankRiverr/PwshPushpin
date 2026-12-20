# Skip FileInfo.VersionInfo. Reading it opens each listed file.
$fields = @(
    'Name', 'FullName', 'DirectoryName', 'Directory', 'BaseName', 'Extension', 'Length',
    'Attributes', 'Exists', 'IsReadOnly', 'CreationTime', 'CreationTimeUtc', 'LastWriteTime',
    'LastWriteTimeUtc', 'LastAccessTime', 'LastAccessTimeUtc', 'LinkType', 'LinkTarget', 'Target',
    'ResolvedTarget', 'Mode', 'ModeWithoutHardLink', 'NameString', 'LengthString', 'LastWriteTimeString'
)
$view = @{
    TypeName                 = 'System.IO.FileInfo'
    SerializationMethod      = 'SpecificProperties'
    PropertySerializationSet = $fields
    Force                    = $true
}

Microsoft.PowerShell.Utility\Update-TypeData @view
