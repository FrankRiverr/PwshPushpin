function New-PushpinTaskPackage {
    param($Context, [string]$Source)

    $tokens = $parseErrors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count) {
        $issue = $parseErrors[0]
        throw "Invalid task $($issue.ErrorId) at line $($issue.Extent.StartLineNumber), column $($issue.Extent.StartColumnNumber)."
    }

    if (!$ast.EndBlock.Statements.Count -and !$ast.BeginBlock -and !$ast.ProcessBlock -and !$ast.CleanBlock) {
        throw 'Invalid task EmptyDraft at line 1, column 1.'
    }

    $task = Get-PushpinSession -Engine $Context.Engine
    $task.Script = $source
    $task.RecordLastStatement = [bool]($ast.EndBlock -and $ast.EndBlock.Unnamed -and !$ast.ParamBlock -and
        !$ast.UsingStatements.Count -and !$ast.Attributes.Count -and !$ast.EndBlock.Traps.Count)
    $task.LoadProfile = [bool]$Context.LoadProfile
    $task.Administrator = [bool]$Context.RunAsAdministrator
    $task.OutputMode = switch ($Context.OutputMode) {
        'Command' {
            'Command'
        }

        'Result' {
            'Result'
        }

        'Object' {
            'Object'
        }
    }

    $references = [Collections.Generic.List[object]]::new()
    $references.Add(@{
            Ast    = $ast
            Module = $Context.BoundModule
            Path   = $null
        })
    Save-CommandBindings $task $ast $references -Full:($Context.Snapshot -eq 'Full')
    $task.Variables = Get-PushpinVariableData $task $Context.Caller $references $Context.Snapshot

    if ($Context.LoadProfile) {
        Add-PushpinDiagnostic $task 'Profiles run at launch and may change the recorded session.'
    }

    if ($task.Diagnostics.Count) {
        if ($Context.StrictSnapshot) {
            throw ($task.Diagnostics -join ' ')
        }

        foreach ($note in $task.Diagnostics) {
            Write-Warning $note
        }
    }

    $template = Get-PushpinTemplate $task.Administrator
    $base = [PwshPushpin.Runtime.Package]::Create($template, $task, $Context.Policy.Mode, $Context.Policy.Keep)
    $base.WithPrewarmGroup("$script:PushpinRoot\Private\Launcher", $Context.Group)
}
