param([Management.Automation.CommandInfo]$Entry, [string]$DisplayName)

$info = $Entry.ScriptBlock.Ast.GetHelpContent()
if (!$info -or !$info.Synopsis) {
    throw "Missing embedded help for $DisplayName."
}

$doc = [Text.StringBuilder]::new()
$null = $doc.AppendLine($DisplayName).AppendLine('  ' + $info.Synopsis.Trim()).AppendLine()
$null = $doc.AppendLine('Usage')

foreach ($line in $info.Description.Trim() -split '\r?\n') {
    $null = $doc.AppendLine('  ' + $line.TrimEnd())
}

$null = $doc.AppendLine().AppendLine('Parameters')

foreach ($key in $info.Parameters.Keys) {
    $paramInfo = $Entry.Parameters[$key]
    if (!$paramInfo) {
        throw "Unknown help entry $key on $DisplayName."
    }

    $name = '-' + $paramInfo.Name
    $prefix = $name.PadRight(21)

    foreach ($line in $info.Parameters[$key].Trim() -split '\r?\n') {
        $null = $doc.AppendLine('  ' + $prefix + $line.TrimEnd())
        $prefix = ' ' * 21
    }
}

if ($info.Examples.Count) {
    $null = $doc.AppendLine().AppendLine('Examples')

    foreach ($example in $info.Examples) {
        foreach ($line in $example.Trim() -split '\r?\n') {
            $null = $doc.AppendLine('  ' + $line.TrimEnd())
        }
    }
}

if ($info.Notes) {
    $null = $doc.AppendLine().AppendLine($info.Notes.Trim())
}

$doc.ToString().TrimEnd()
