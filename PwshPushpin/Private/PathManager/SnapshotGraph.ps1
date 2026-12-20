function New-PushpinGraph {
    @{
        Index = [Collections.Generic.Dictionary[object, int]]::new(
            [Collections.Generic.ReferenceEqualityComparer]::Instance
        )
        Nodes = [Collections.Generic.List[object]]::new()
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
    $node = @{}

    if ($type.IsArray -and $Value.Rank -eq 1) {
        $itemType = $type.GetElementType()
        if ($itemType.FullName -notmatch '^System\.(?:Object|String|Boolean|S?Byte|Char|U?Int(?:16|32|64)|Decimal|Double|Single|DateTime|TimeSpan|Guid|Version|Collections.Hashtable)(?:\[\])*$') {
            throw "Unsupported array element type $itemType."
        }

        $node.Kind = 'Array'
        $node.Type = $itemType.FullName
    } elseif ($type -in [hashtable], [Collections.Specialized.OrderedDictionary]) {
        $node.Kind = $type.Name
    } elseif ($type -eq [Management.Automation.PSCustomObject]) {
        $node.Kind = 'Object'
    } else {
        throw "Unsupported session type $type. Create it inside New-Starter { ... } or pass plain data."
    }

    $Graph.Index.Add($Value, $id)
    $Graph.Nodes.Add($node)
    $items = [Collections.Generic.List[object]]::new()
    try {
        if ($node.Kind -eq 'Array') {
            foreach ($entry in $Value) {
                $items.Add((ConvertTo-PushpinValue $entry $Graph ($Depth + 1)))
            }
        } elseif ($node.Kind -eq 'Object') {
            foreach ($prop in $Value.PSObject.Properties) {
                if ($prop.MemberType -ne 'NoteProperty') {
                    throw 'Only data properties can be captured.'
                }

                $items.Add(@{
                        Key   = $prop.Name
                        Value = (ConvertTo-PushpinValue $prop.Value $Graph ($Depth + 1))
                    })
            }
        } else {
            $keys = $Value.psbase.Keys
            if ($type -eq [hashtable] -and $Graph.ContainsKey('Canonical') -and $Graph.Canonical) {
                # Stable traversal gives identical IDs to equivalent object graphs.
                foreach ($name in $keys) {
                    if ($name -isnot [string]) {
                        throw 'Only string dictionary keys are supported.'
                    }
                }

                $keys = [string[]]@($keys)
                [Array]::Sort($keys, [StringComparer]::Ordinal)
            }

            foreach ($key in $keys) {
                if ($key -isnot [string]) {
                    throw 'Only string dictionary keys are supported.'
                }

                $items.Add(@{
                        Key   = $key
                        Value = (ConvertTo-PushpinValue $Value[$key] $Graph ($Depth + 1))
                    })
            }
        }

        $node.Items = $items.ToArray()
    } catch {
        # An unsupported optional value must not leave incomplete entries.
        if (!$Depth) {
            $Graph.Nodes.RemoveRange($id, $Graph.Nodes.Count - $id)
            # Index syntax expands array keys. Remove the original object by identity.
            foreach ($pair in @($Graph.Index.GetEnumerator())) {
                if ($pair.Value -ge $id) {
                    $null = $Graph.Index.Remove($pair.Key)
                }
            }
        }

        throw
    }

    @{
        Kind = 'Ref'
        Id   = $id
    }
}
