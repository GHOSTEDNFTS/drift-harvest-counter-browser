$chestFeed = 'https://api.oswiki.xyz/otherside/crates'
$chestMap = 'https://oswiki.xyz/otherside/map'

function New-ChestTracker([string]$path) {
    $state = @{
        Path = $path; Opened = @{}; Detected = @{}; Visited = @{}; Active = @{}; Closed = @{}
        VisitsDirty = $false; VisitSaveAt = [DateTime]::MinValue
        Synced = ''; Error = ''; NextSync = [DateTime]::MinValue; Task = $null; Form = $null
    }
    if ([IO.File]::Exists($path)) {
        try {
            $saved = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            foreach ($id in $saved.opened) { if ($id -match '^[1-9][0-9]{0,5}$') { $state.Opened[[string]$id] = $true } }
            foreach ($id in $saved.detected) { if ($id -match '^[1-9][0-9]{0,5}$') { $state.Detected[[string]$id] = $true } }
            foreach ($visit in $saved.visited) {
                $id = [string]$visit.deed_id
                if ($id -match '^[1-9][0-9]{0,5}$' -and $visit.last -match '^\d{4}\.\d{2}\.\d{2}-\d{2}\.\d{2}\.\d{2}$' -and $visit.count -gt 0) {
                    $state.Visited[$id] = @{ deed_id = $id; last = [string]$visit.last; count = [int]$visit.count }
                }
            }
            Set-ChestReports $state $saved.reports
            $syncedAt = [DateTimeOffset]::MinValue
            if ([DateTimeOffset]::TryParse([string]$saved.synced, [ref]$syncedAt)) { $state.Synced = $syncedAt.ToString('o') }
        } catch { $state.Error = 'Could not read saved chest history.' }
    }
    return $state
}

function Set-ChestReports($state, $reports, [switch]$Closed) {
    foreach ($report in $reports) {
        $id = [string]$report.deed_id
        if ($id -notmatch '^[1-9][0-9]{0,5}$') { continue }
        if ($Closed -or $report.status -eq 'closed') {
            $state.Closed[$id] = [pscustomobject]@{ deed_id = $id; status = 'closed'; gone_votes = 0 }
        } elseif ($report.status -eq 'active') {
            $state.Active[$id] = [pscustomobject]@{ deed_id = $id; status = 'active'; gone_votes = [int]$report.gone_votes }
        }
    }
}

function Save-ChestTracker($state) {
    $folder = Split-Path -Parent $state.Path
    [void][IO.Directory]::CreateDirectory($folder)
    $temp = "$($state.Path).tmp"
    $document = [ordered]@{
        opened = @($state.Opened.Keys | Sort-Object)
        detected = @($state.Detected.Keys | Sort-Object)
        visited = @($state.Visited.Values | Sort-Object deed_id)
        reports = @($state.Active.Values) + @($state.Closed.Values)
        synced = $state.Synced
    } | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText($temp, $document)
    if ([IO.File]::Exists($state.Path)) { [IO.File]::Replace($temp, $state.Path, [NullString]::Value) }
    else { [IO.File]::Move($temp, $state.Path) }
}

function Add-ChestVisits($visits) {
    $changed = $false
    foreach ($stamp in ($visits.Keys | Sort-Object)) {
        $event = $visits[$stamp]
        $id = $event.DeedId
        $previous = $chests.Visited[$id]
        if (!$previous -or [string]::CompareOrdinal($stamp, $previous.last) -gt 0) {
            $chests.Visited[$id] = @{ deed_id = $id; last = $stamp; count = 1 + [int]$previous.count }
            $changed = $true
        }
        if ($event.ChestDetected -and !$chests.Detected.ContainsKey($id)) {
            $chests.Detected[$id] = $true
            $changed = $true
        }
    }
    if ($changed) { $chests.VisitsDirty = $true }
    if ($chests.VisitsDirty -and [DateTime]::UtcNow -ge $chests.VisitSaveAt) {
        try {
            Save-ChestTracker $chests
            $chests.VisitsDirty = $false
        } catch { $chests.VisitSaveAt = [DateTime]::UtcNow.AddSeconds(5) }
        Refresh-ChestTracker
    } elseif ($changed) { Refresh-ChestTracker }
}

function Set-ChestsOpened([string[]]$ids, [bool]$opened) {
    $previous = $chests.Opened.Clone()
    foreach ($id in $ids) {
        if ($id -notmatch '^[1-9][0-9]{0,5}$') { continue }
        if ($opened) { $chests.Opened[$id] = $true }
        else { $chests.Opened.Remove($id) }
    }
    try { Save-ChestTracker $chests }
    catch {
        $chests.Opened = $previous
        [void][Windows.Forms.MessageBox]::Show('Could not save your opened chests. Check access to the local DriftHarvestCounter folder.', 'Chest Tracker')
        return $false
    }
    Refresh-ChestTracker
    return $true
}

function Update-ChestReports {
    if ($chests.Task) {
        if (!$chests.Task.IsCompleted) { return }
        try {
            $result = $chests.Task.GetAwaiter().GetResult() | ConvertFrom-Json
            if ($null -eq $result.data.crates -or $null -eq $result.data.closed) { throw 'Invalid crate list' }
            $reports = @{ Active = @{}; Closed = @{} }
            Set-ChestReports $reports $result.data.crates
            Set-ChestReports $reports $result.data.closed -Closed
            $chests.Active = $reports.Active
            $chests.Closed = $reports.Closed
            $chests.Synced = [DateTimeOffset]::Now.ToString('o')
            $chests.Error = ''
            try { Save-ChestTracker $chests } catch { $chests.Error = 'Could not save the OSWiki report cache.' }
            $chests.NextSync = [DateTime]::UtcNow.AddMinutes(15)
        } catch {
            $chests.Error = if ($chests.Synced) { 'OSWiki unreachable. Showing saved reports.' } else { 'OSWiki reports unavailable. Use Refresh to retry.' }
            $chests.NextSync = [DateTime]::UtcNow.AddMinutes(2)
        } finally { $chests.Task = $null }
        Refresh-ChestTracker
    }
    if ([DateTime]::UtcNow -lt $chests.NextSync) { return }
    $chests.Task = $chestClient.GetStringAsync($chestFeed)
    Refresh-ChestTracker
}

function Get-ChestLandingText($state) {
    $id = $state.DeedId
    if (!$id) {
        if ($state.ChestDetected) { return 'Chest detected' }
        return ''
    }
    $opened = $chests.Opened.ContainsKey($id)
    if ($state.ChestDetected) {
        if ($opened) { return 'Chest detected  |  Opened by you' }
        return 'Chest detected'
    }
    if ($opened) { return 'Chest opened by you' }
    if ($chests.Active.ContainsKey($id)) {
        if ($chests.Active[$id].gone_votes -gt 0) { return 'OSWiki chest report  |  Reported missing' }
        return 'Chest reported by OSWiki players'
    }
    if ($chests.Detected.ContainsKey($id)) { return 'Chest detected on a previous visit' }
    return ''
}

function Refresh-ChestTracker {
    if (!$chests.Form -or $chests.Form.IsDisposed) { return }
    $grid = $chests.Grid
    $selection = @($grid.SelectedRows | ForEach-Object { $_.Tag })
    $grid.Rows.Clear()
    $remaining = 0
    foreach ($id in $chests.Active.Keys) {
        if (!$chests.Visited.ContainsKey($id) -and !$chests.Opened.ContainsKey($id)) { $remaining++ }
    }
    $ids = @($chests.Active.Keys) + @($chests.Closed.Keys) + @($chests.Opened.Keys) + @($chests.Detected.Keys) + @($chests.Visited.Keys)
    foreach ($id in ($ids | Sort-Object -Unique { [int]$_ })) {
        $opened = $chests.Opened.ContainsKey($id)
        $active = $chests.Active.ContainsKey($id)
        $detected = $chests.Detected.ContainsKey($id)
        $visited = $chests.Visited.ContainsKey($id)
        if ($chests.Filter.SelectedIndex -eq 0 -and (!$active -or $opened -or $visited)) { continue }
        if ($chests.Filter.SelectedIndex -eq 1 -and !$active -and !$chests.Closed.ContainsKey($id)) { continue }
        $wiki = if ($active) {
            $gone = $chests.Active[$id].gone_votes
            if ($gone) { "Reported missing ($gone)" } else { 'Reported' }
        } elseif ($chests.Closed.ContainsKey($id)) { 'Closed' } else { '' }
        $sighting = if ($detected) { 'Detected' } else { '' }
        $visits = if ($visited) { [int]$chests.Visited[$id].count } else { '' }
        $personal = if ($opened) { 'Opened' } else { 'Unrecorded' }
        $row = $grid.Rows[$grid.Rows.Add([object[]]@("#$id", $wiki, $visits, $sighting, $personal))]
        $row.Tag = $id
    }
    $grid.ClearSelection()
    foreach ($row in $grid.Rows) { $row.Selected = $row.Tag -in $selection }
    $status = if ($chests.VisitsDirty) { 'Could not save the latest visits. Retrying...' }
        elseif ($chests.Task) { 'Refreshing OSWiki...' } elseif ($chests.Error) { $chests.Error }
        elseif ($chests.Synced) { 'OSWiki refreshed ' + ([DateTimeOffset]::Parse($chests.Synced).ToLocalTime().ToString('g')) }
    $chests.Summary.Text = "$remaining OSWiki deeds to check  |  $($chests.Visited.Count) deeds visited  |  $($chests.Opened.Count) marked opened`r`n$status"
    $chests.Refresh.Enabled = !$chests.Task
}

function Show-ChestTracker {
    if ($chests.Form -and !$chests.Form.IsDisposed) { $chests.Form.Activate(); return }
    $form = [Windows.Forms.Form]::new()
    $form.Text = 'Drift Chest Tracker'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = [Drawing.Size]::new(720, 460)
    $form.MinimumSize = [Drawing.Size]::new(736, 435)
    $form.Font = [Drawing.Font]::new('Segoe UI', 9)
    $form.AutoScaleMode = 'Font'

    $layout = [Windows.Forms.TableLayoutPanel]::new()
    $layout.Dock = 'Fill'
    $layout.Padding = [Windows.Forms.Padding]::new(12)
    $layout.ColumnCount = 1
    $layout.RowCount = 4
    foreach ($height in 48, 36) { [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute', $height)) }
    [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent', 100))
    [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute', 37))

    $summary = [Windows.Forms.Label]::new()
    $summary.Dock = 'Fill'
    $commands = [Windows.Forms.FlowLayoutPanel]::new()
    $commands.Dock = 'Fill'
    $filter = [Windows.Forms.ComboBox]::new()
    $filter.DropDownStyle = 'DropDownList'
    $filter.Width = 160
    $filter.Margin = [Windows.Forms.Padding]::new(3, 4, 8, 0)
    $filter.Items.AddRange(@('OSWiki deeds to check', 'All OSWiki reports', 'All tracked deeds'))
    $filter.SelectedIndex = 0
    $filter.Add_SelectedIndexChanged({ Refresh-ChestTracker })
    $commands.Controls.Add($filter)

    $grid = [Windows.Forms.DataGridView]::new()
    $grid.Dock = 'Fill'
    $grid.ReadOnly = $true
    $grid.MultiSelect = $true
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.RowHeadersVisible = $false
    $grid.SelectionMode = 'FullRowSelect'
    $grid.AutoSizeColumnsMode = 'Fill'
    foreach ($title in 'Deed', 'OSWiki report', 'Visits', 'Chest in game log', 'Your history') { [void]$grid.Columns.Add($title, $title) }

    $entry = [Windows.Forms.FlowLayoutPanel]::new()
    $entry.Dock = 'Fill'
    $label = [Windows.Forms.Label]::new()
    $label.Text = 'Opened deed IDs'
    $label.AutoSize = $true
    $label.Margin = [Windows.Forms.Padding]::new(3, 7, 5, 0)
    $inputBox = [Windows.Forms.TextBox]::new()
    $inputBox.Width = 270
    $tip = [Windows.Forms.ToolTip]::new()
    $tip.SetToolTip($inputBox, 'Paste deed IDs separated by spaces, commas or new lines.')
    $entry.Controls.AddRange(@($label, $inputBox))

    $refresh = Add-ChestButton $commands 'Refresh OSWiki' { $chests.NextSync = [DateTime]::MinValue; Update-ChestReports }
    [void](Add-ChestButton $commands 'OSWiki map' { Start-Process $chestMap })
    [void](Add-ChestButton $commands 'Copy deed IDs' {
        $ids = @($chests.Grid.SelectedRows | ForEach-Object { $_.Tag } | Sort-Object)
        if ($ids.Count) { [Windows.Forms.Clipboard]::SetText(($ids -join ', ')) }
    })
    [void](Add-ChestButton $commands 'Undo opened' {
        $ids = @($chests.Grid.SelectedRows | ForEach-Object { $_.Tag })
        if ($ids.Count) { [void](Set-ChestsOpened $ids $false) }
    })
    $mark = Add-ChestButton $entry 'Mark opened' {
        $raw = $chests.Entry.Text.Trim()
        $ids = if ($raw) { @($raw -split '[\s,;]+' | ForEach-Object { $_.TrimStart('#') }) }
            else { @($chests.Grid.SelectedRows | ForEach-Object { $_.Tag }) }
        if (!$ids.Count -or @($ids | Where-Object { $_ -notmatch '^[1-9][0-9]{0,5}$' }).Count) {
            [void][Windows.Forms.MessageBox]::Show('Enter valid deed IDs separated by spaces or commas, or select deeds in the list.', 'Chest Tracker')
            return
        }
        if (Set-ChestsOpened $ids $true) { $chests.Entry.Clear() }
    }

    $layout.Controls.Add($summary, 0, 0)
    $layout.Controls.Add($commands, 0, 1)
    $layout.Controls.Add($grid, 0, 2)
    $layout.Controls.Add($entry, 0, 3)
    $form.Controls.Add($layout)
    $form.AcceptButton = $mark
    $chests.Form = $form
    $chests.Grid = $grid
    $chests.Filter = $filter
    $chests.Summary = $summary
    $chests.Entry = $inputBox
    $chests.Refresh = $refresh
    $chests.ToolTip = $tip
    Refresh-ChestTracker
    $form.Show()
}

function Add-ChestButton($container, [string]$label, [scriptblock]$action) {
    $button = [Windows.Forms.Button]::new()
    $button.Text = $label
    $button.AutoSize = $true
    $button.Add_Click($action)
    $container.Controls.Add($button)
    return $button
}
