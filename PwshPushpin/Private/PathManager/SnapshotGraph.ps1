function New-PushpinGraph {
    @{
        Index = [Collections.Generic.Dictionary[object, int]]::new(
            [Collections.Generic.ReferenceEqualityComparer]::Instance
        )
        Nodes = [Collections.Generic.List[object]]::new()
    }
}

function New-PushpinGraphNode {
    param($Value, [type]$Type)

    $node = @{}

    if ($Type.IsArray -and $Value.Rank -eq 1) {
        $itemType = $Type.GetElementType()
        if ($itemType.FullName -notmatch '^System\.(?:Object|String|Boolean|S?Byte|Char|U?Int(?:16|32|64)|Decimal|Double|Single|DateTime|TimeSpan|Guid|Version|Collections.Hashtable)(?:\[\])*$') {
            throw "Unsupported array element type $itemType."
        }

        $node.Kind = 'Array'
        $node.Type = $itemType.FullName
    } elseif ($Type -in [hashtable], [Collections.Specialized.OrderedDictionary]) {
        $node.Kind = $Type.Name
    } elseif ($Type -eq [Management.Automation.PSCustomObject]) {
        $node.Kind = 'Object'
    } else {
        throw "Unsupported session type $Type. Create it inside New-Starter { ... } or pass plain data."
    }

    $node
}

function Get-PushpinDictionaryKeys {
    param($Value, $Graph)

    $keys = $Value.psbase.Keys
    foreach ($name in $keys) {
        if ($name -isnot [string]) {
            throw 'Only string dictionary keys are supported.'
        }
    }

    if ($Value -is [hashtable] -and $Graph.ContainsKey('Canonical') -and $Graph.Canonical) {
        $ordered = [string[]]@($keys)
        [Array]::Sort($ordered, [StringComparer]::Ordinal)
        return , $ordered
    }

    return , $keys
}

function Set-PushpinGraphItems {
    param($Node, $Value, $Graph, [int]$ChildDepth)

    $items = [Collections.Generic.List[object]]::new()
    if ($Node.Kind -eq 'Array') {
        foreach ($entry in $Value) {
            $items.Add((ConvertTo-PushpinValue $entry $Graph $ChildDepth))
        }
    } elseif ($Node.Kind -eq 'Object') {
        foreach ($property in $Value.PSObject.Properties) {
            if ($property.MemberType -ne 'NoteProperty') {
                throw 'Only data properties can be captured.'
            }

            $child = ConvertTo-PushpinValue $property.Value $Graph $ChildDepth
            $items.Add(@{ Key = $property.Name; Value = $child })
        }
    } else {
        $keys = Get-PushpinDictionaryKeys $Value $Graph
        foreach ($key in $keys) {
            $child = ConvertTo-PushpinValue $Value[$key] $Graph $ChildDepth
            $items.Add(@{ Key = $key; Value = $child })
        }
    }

    $Node.Items = $items.ToArray()
}

function Undo-PushpinGraphNodes {
    param($Graph, [int]$First)

    $Graph.Nodes.RemoveRange($First, $Graph.Nodes.Count - $First)
    # Index syntax expands array keys. Remove the original object by identity.
    foreach ($pair in @($Graph.Index.GetEnumerator())) {
        if ($pair.Value -ge $First) {
            $null = $Graph.Index.Remove($pair.Key)
        }
    }
}

function ConvertTo-PushpinValue {
    param([AllowNull()]$Value, $Graph, [int]$Depth = 0)

    if ($null -eq $Value) {
        return $null
    }

    $type = $Value.GetType()
    if (($type.IsPrimitive -and $type -notin [intptr], [uintptr]) -or
        $type -in [string], [decimal], [datetime], [timespan], [guid], [version]) {
        return $Value
    }

    # Reserve the identity before traversing children so a cycle can refer to itself.
    $id = 0
    if ($Graph.Index.TryGetValue($Value, [ref]$id)) {
        return @{
            Kind = 'Ref'
            Id   = $id
        }
    }

    if ($Depth -gt 8) {
        throw 'Data exceeds the snapshot depth limit (8).'
    }

    $id = $Graph.Nodes.Count
    $node = New-PushpinGraphNode $Value $type
    $Graph.Index.Add($Value, $id)
    $Graph.Nodes.Add($node)
    try {
        Set-PushpinGraphItems $node $Value $Graph ($Depth + 1)
    } catch {
        # An unsupported optional value must not leave incomplete entries.
        if (!$Depth) {
            Undo-PushpinGraphNodes $Graph $id
        }

        throw
    }

    @{
        Kind = 'Ref'
        Id   = $id
    }
}
