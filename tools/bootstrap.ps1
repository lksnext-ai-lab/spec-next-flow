# SPEC Next Flow - Workspace Bootstrap and Update (Windows)
# First run:
#   - Creates the spec project from the GitHub template.
#   - Links (or creates) a codebase project.
#   - Generates the VS Code .code-workspace file.
#   - Optionally installs Python/mkdocs dependencies.
# Subsequent runs:
#   - Detect existing SPEC Next Flow installation via tools/.speckit.
#   - Check for upstream updates against the template repo.
#   - Offer an interactive update flow.
# Requirements: PowerShell 5.1+, git.
# Optional: gh (GitHub CLI), python 3.8+, code (VS Code CLI).
# Link: https://github.com/lksnext-ai-lab/spec-next-flow
& {
[CmdletBinding()]
param(
    [switch]$WorkspaceOnly,
    [switch]$NoVenv,
    [switch]$NoOpen,
    [switch]$Yes,
    [switch]$DryRun,
    [switch]$Check,
    [switch]$Update
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ===================================================================
# CONSTANTS
# ===================================================================

$TEMPLATE_REPO  = 'lksnext-ai-lab/spec-next-flow'
$TEMPLATE_URL   = "https://github.com/${TEMPLATE_REPO}.git"
$SCRIPT_VERSION = '3.1.0' # x-release-please-version

$SPECKIT_FILE   = 'tools/.speckit'

$MANAGED_PATHS = @(
    '.github/agents',
    '.github/instructions',
    '.github/prompts',
    '.github/skills',
    '.github/workflows',
    '.github/copilot-instructions.md',
    '.github/CODEOWNERS',
    '.github/PULL_REQUEST_TEMPLATE.md',
    'docs/kit',
    'tools',
    'VERSION',
    'mkdocs.yml',
    'CONTRIBUTING.md',
    'DCO.txt',
    'LICENSE',
    'NOTICE',
    'TRADEMARKS.md'
)

# ESC character for ANSI â€” works in PowerShell 5.1+
$ESC = [char]0x1b

# TUI geometry
$HEADER_HEIGHT = 11
$STEP_AREA_HEIGHT = 14
$PROGRESS_HEIGHT = 0
$STEP_AREA_TOP = $HEADER_HEIGHT
$PROGRESS_TOP = $HEADER_HEIGHT + $STEP_AREA_HEIGHT

# Colors
$C_RESET  = $ESC + '[0m'
$C_BOLD   = $ESC + '[1m'
$C_DIM    = $ESC + '[2m'
$C_GREEN  = $ESC + '[32m'
$C_YELLOW = $ESC + '[33m'
$C_CYAN   = $ESC + '[38;5;208m'  # LKS brand orange
$C_RED    = $ESC + '[31m'
$C_BLUE   = $ESC + '[34m'
$C_WHITE  = $ESC + '[97m'
$C_CLR_LN = $ESC + '[K'
$C_HIDE   = $ESC + '[?25l'
$C_SHOW   = $ESC + '[?25h'

# State
$script:useTui = $false
$script:stepResults = @{}
$script:totalSteps = 6
$script:currentStep = 0
$script:projectName = ''
$script:specName = ''
$script:baseDir = ''
$script:specMode = ''
$script:specOrg = ''
$script:specVisibility = ''
$script:specPath = ''
$script:codebaseMode = ''
$script:codebasePath = ''
$script:codebaseUrl = ''
$script:codebaseName = ''
$script:installVenv = $false
$script:installExtensions = $false
$script:openVsCode = $false
$script:createBaseDir = $false
$script:runMode = 'install' # 'install' or 'update'
$script:headerAnimated = $false

$script:stepLabels = @('Prerequisites', 'Project', 'Spec repo', 'Codebase', 'Extras', 'Confirm')

# ===================================================================
# TUI HELPERS
# ===================================================================

function Test-TuiSupport {
    if ([Console]::IsOutputRedirected) { return $false }
    try {
        $h = [Console]::WindowHeight
        return ($h -ge ($HEADER_HEIGHT + $STEP_AREA_HEIGHT + $PROGRESS_HEIGHT + 2))
    } catch {
        return $false
    }
}

function Set-CursorAt([int]$row, [int]$col) {
    if ($script:useTui) {
        [Console]::SetCursorPosition($col, $row)
    }
}

function Clear-StepArea {
    if ($script:useTui) {
        Set-CursorAt $STEP_AREA_TOP 0
        for ($i = 0; $i -lt $STEP_AREA_HEIGHT; $i++) {
            Write-Host "${C_CLR_LN}"
        }
        Set-CursorAt $STEP_AREA_TOP 0
    } elseif ($script:headerAnimated -and -not [Console]::IsOutputRedirected) {
        # Animation already drew the header in place — just clear the step area below it
        [Console]::SetCursorPosition(0, $STEP_AREA_TOP)
        for ($i = 0; $i -lt $STEP_AREA_HEIGHT; $i++) {
            Write-Host "${C_CLR_LN}"
        }
        [Console]::SetCursorPosition(0, $STEP_AREA_TOP)
    } else {
        if (-not $Yes) {
            Clear-Host
        }
        Show-Header
    }
}

function Write-C([string]$text) {
    Write-Host $text
}

function Write-Pad([string]$text, [int]$indent) {
    if ($indent -le 0) { $indent = 2 }
    Write-Host ((' ' * $indent) + $text)
}

# ===================================================================
# HEADER
# ===================================================================

function Get-HeaderLines {
    $contentWidth = 76
    $frameWidth = 78
    $versionText = "v${SCRIPT_VERSION}"
    $bylineText = 'by LKS Next'

    $topLine = '   ▄▀▀▀▀ █▀▀▀▄ █▀▀▀▀ ▄▀▀▀▀     █▄  █ █▀▀▀▀ ▀▄ ▄▀ ▀▀█▀▀'
    $midTop = ' ▀▀▀▄═█▀▀▀══█▀▀▀══█═════════█═▀▄█═█▀▀▀════█═════█'
    $midBottom = ' ▄▄▄▄▀ █     █▄▄▄▄ ▀▄▄▄▄     █   █ █▄▄▄▄ ▄▀ ▀▄   █'
    $flow1 = '                    ███████╗██╗      ██████╗ ██╗    ██╗'
    $flow2 = '                    ██╔════╝██║     ██╔═══██╗██║    ██║'
    $flow3 = '                    █████╗  ██║     ██║   ██║██║ █╗ ██║'
    $flow4Base = '                    ██╔══╝  ██║     ██║   ██║██║███╗██║'
    $flow5Base = '                    ██║     ███████╗╚██████╔╝╚███╔███╔╝'

    return @(
        $topLine,
        ('╔══' + $midTop.PadRight($frameWidth - 4, '═') + '╗'),
        ('║' + $midBottom.PadRight($contentWidth) + '║'),
        ('║' + (' ' * $contentWidth) + '║'),
        ('║' + $flow1.PadRight($contentWidth) + '║'),
        ('║' + $flow2.PadRight($contentWidth) + '║'),
        ('║' + $flow3.PadRight($contentWidth) + '║'),
        ('║' + $flow4Base.PadRight($contentWidth - $versionText.Length) + $versionText + '║'),
        ('║' + $flow5Base.PadRight($contentWidth - $bylineText.Length) + $bylineText + '║'),
        ('╚' + ('═' * $contentWidth) + '╝')
    )
}

function Get-FlowInner([string]$inner) {
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($char in $inner.ToCharArray()) {
        switch ($char) {
            ' ' { $parts.Add(' ') }
            '█' { $parts.Add("${C_BOLD}${C_WHITE}${char}${C_RESET}") }
            '╔' { $parts.Add("${C_BOLD}${C_CYAN}${char}${C_RESET}") }
            '╗' { $parts.Add("${C_BOLD}${C_CYAN}${char}${C_RESET}") }
            '╚' { $parts.Add("${C_BOLD}${C_CYAN}${char}${C_RESET}") }
            '╝' { $parts.Add("${C_BOLD}${C_CYAN}${char}${C_RESET}") }
            '║' { $parts.Add("${C_BOLD}${C_CYAN}${char}${C_RESET}") }
            '═' { $parts.Add("${C_BOLD}${C_CYAN}${char}${C_RESET}") }
            default { $parts.Add("${C_BOLD}${C_WHITE}${char}${C_RESET}") }
        }
    }
    return ($parts -join '')
}

function Get-FlowShadowInner([string]$inner) {
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($char in $inner.ToCharArray()) {
        if ($char -eq ' ') {
            $parts.Add(' ')
        } else {
            $parts.Add("${C_BOLD}${C_CYAN}${char}${C_RESET}")
        }
    }
    return ($parts -join '')
}

function Get-RenderedHeaderLine([string]$line, [int]$index) {
    if ($index -eq 0) {
        return "${C_BOLD}${C_CYAN}${line}${C_RESET}"
    }
    if ($index -eq 9) {
        return "${C_BOLD}${C_CYAN}${line}${C_RESET}"
    }

    $left = $line.Substring(0, 1)
    $inner = $line.Substring(1, $line.Length - 2)
    $right = $line.Substring($line.Length - 1, 1)

    if ($index -eq 1 -or $index -eq 2) {
        return "${C_CYAN}${left}${C_RESET}${C_BOLD}${C_CYAN}${inner}${C_RESET}${C_CYAN}${right}${C_RESET}"
    }
    if ($index -ge 4 -and $index -le 8) {
        return "${C_CYAN}${left}${C_RESET}$(Get-FlowInner $inner)${C_CYAN}${right}${C_RESET}"
    }

    return "${C_CYAN}${left}${C_RESET}${C_BOLD}${C_WHITE}${inner}${C_RESET}${C_CYAN}${right}${C_RESET}"
}

function Get-ShadowHeaderLine([string]$line, [int]$index) {
    if ($index -eq 0 -or $index -eq 9) {
        return "${C_BOLD}${C_CYAN}${line}${C_RESET}"
    }

    $left = $line.Substring(0, 1)
    $inner = $line.Substring(1, $line.Length - 2)
    $right = $line.Substring($line.Length - 1, 1)

    if ($index -eq 1 -or $index -eq 2) {
        return "${C_CYAN}${left}${C_RESET}${C_BOLD}${C_CYAN}${inner}${C_RESET}${C_CYAN}${right}${C_RESET}"
    }
    if ($index -ge 4 -and $index -le 8) {
        return "${C_CYAN}${left}${C_RESET}$(Get-FlowShadowInner $inner)${C_CYAN}${right}${C_RESET}"
    }

    return "${C_CYAN}${left}${C_RESET}${inner}${C_CYAN}${right}${C_RESET}"
}

function Get-AnimatedHeaderChar([string]$line, [int]$index, [int]$position, [switch]$ShadowOnly, [switch]$BlankOnly) {
    $char = $line[$position]
    if ($char -eq ' ') { return ' ' }
    if ($BlankOnly) { return ' ' }

    if ($index -eq 0 -or $index -eq 9) {
        return "${C_BOLD}${C_CYAN}${char}${C_RESET}"
    }

    if ($index -eq 1 -or $index -eq 2) {
        return "${C_BOLD}${C_CYAN}${char}${C_RESET}"
    }

    $isBorder = ($position -eq 0 -or $position -eq ($line.Length - 1))
    if ($isBorder) {
        return "${C_CYAN}${char}${C_RESET}"
    }

    if ($index -ge 4 -and $index -le 8) {
        if ($ShadowOnly) {
            return "${C_BOLD}${C_CYAN}${char}${C_RESET}"
        }
        switch ($char) {
            '╔' { return "${C_BOLD}${C_CYAN}${char}${C_RESET}" }
            '╗' { return "${C_BOLD}${C_CYAN}${char}${C_RESET}" }
            '╚' { return "${C_BOLD}${C_CYAN}${char}${C_RESET}" }
            '╝' { return "${C_BOLD}${C_CYAN}${char}${C_RESET}" }
            '║' { return "${C_BOLD}${C_CYAN}${char}${C_RESET}" }
            '═' { return "${C_BOLD}${C_CYAN}${char}${C_RESET}" }
            default { return "${C_BOLD}${C_WHITE}${char}${C_RESET}" }
        }
    }

    return "${C_BOLD}${C_WHITE}${char}${C_RESET}"
}

function Get-WipeHeaderLine([string]$line, [int]$index, [int]$visibleWidth, [switch]$ShadowOnly) {
    $parts = New-Object System.Collections.Generic.List[string]
    for ($position = 0; $position -lt $line.Length; $position++) {
        if ($position -lt $visibleWidth) {
            $parts.Add((Get-AnimatedHeaderChar $line $index $position -ShadowOnly:$ShadowOnly))
        } else {
            $parts.Add((Get-AnimatedHeaderChar $line $index $position -ShadowOnly:$ShadowOnly -BlankOnly))
        }
    }
    return ($parts -join '')
}

function Set-FlowHeaderState([string[]]$lines, [bool]$lit) {
    foreach ($r in 4..8) {
        [Console]::SetCursorPosition(0, $r)
        if ($lit) {
            Write-Host (Get-RenderedHeaderLine $lines[$r] $r) -NoNewline
        } else {
            Write-Host (Get-ShadowHeaderLine $lines[$r] $r) -NoNewline
        }
    }
}

function Show-BootAnimation {
    Write-Host $C_HIDE -NoNewline
    Clear-Host

    $lines = Get-HeaderLines

    foreach ($r in 0..($lines.Count - 1)) {
        [Console]::SetCursorPosition(0, $r)
        Write-Host (' ' * $lines[$r].Length) -NoNewline
    }

    $maxWidth = ($lines | Measure-Object -Property Length -Maximum).Maximum
    for ($sweep = -16; $sweep -le ($maxWidth + 18); $sweep += 4) {
        for ($r = 0; $r -lt $lines.Count; $r++) {
            $visibleWidth = $sweep - ($r * 2)
            if ($visibleWidth -lt 0) { $visibleWidth = 0 }
            if ($visibleWidth -gt $lines[$r].Length) { $visibleWidth = $lines[$r].Length }
            $shadowOnly = ($r -ge 4 -and $r -le 8)

            [Console]::SetCursorPosition(0, $r)
            Write-Host (Get-WipeHeaderLine $lines[$r] $r $visibleWidth -ShadowOnly:$shadowOnly) -NoNewline
        }
        Start-Sleep -Milliseconds 18
    }

    Set-FlowHeaderState $lines $false
    Start-Sleep -Milliseconds 55
    Set-FlowHeaderState $lines $true
    Start-Sleep -Milliseconds 65
    Set-FlowHeaderState $lines $false
    Start-Sleep -Milliseconds 35
    Set-FlowHeaderState $lines $true
    Start-Sleep -Milliseconds 90
    Set-FlowHeaderState $lines $false
    Start-Sleep -Milliseconds 28
    Set-FlowHeaderState $lines $true
    Start-Sleep -Milliseconds 70
    Set-FlowHeaderState $lines $false
    Start-Sleep -Milliseconds 22
    Set-FlowHeaderState $lines $true

    foreach ($r in 0..($lines.Count - 1)) {
        [Console]::SetCursorPosition(0, $r)
        Write-Host (Get-RenderedHeaderLine $lines[$r] $r) -NoNewline
    }

    Start-Sleep -Milliseconds 160

    # Move cursor past the frame
    [Console]::SetCursorPosition(0, $lines.Count)
    Write-Host $C_SHOW -NoNewline
}

function Show-Header {
    # Animated intro only when full TUI is available.
    if ($script:useTui -and (-not $script:headerAnimated)) {
        $script:headerAnimated = $true
        Show-BootAnimation
        # Animation already drew the full header — pad to fixed height
        $headerLines = (Get-HeaderLines).Count
        for ($i = $headerLines; $i -lt $HEADER_HEIGHT; $i++) { Write-C '' }
        return
    }
    if ($script:useTui) { Clear-Host }

    $lines = Get-HeaderLines
    for ($r = 0; $r -lt $lines.Count; $r++) {
        Write-C (Get-RenderedHeaderLine $lines[$r] $r)
    }

    # Pad header to fixed height
    $headerLines = $lines.Count
    for ($i = $headerLines; $i -lt $HEADER_HEIGHT; $i++) { Write-C '' }
}

# ===================================================================
# PROGRESS BAR (rendered as the step divider line)
# ===================================================================

function Get-ProgressDivider {
    $pct = if ($script:totalSteps -gt 0) { [math]::Floor(($script:currentStep / $script:totalSteps) * 100) } else { 0 }
    $left  = "Step $($script:currentStep)/$($script:totalSteps) "
    $right = " ${pct}%"
    $barWidth = 62 - $left.Length - $right.Length
    if ($barWidth -lt 4) { $barWidth = 4 }
    $f   = if ($script:totalSteps -gt 0) { [math]::Floor(($script:currentStep / $script:totalSteps) * $barWidth) } else { 0 }
    $bar = ('=' * $f) + ('-' * ($barWidth - $f))
    return "${C_DIM}${left}${C_RESET}${C_CYAN}${bar}${C_RESET}${C_DIM}${right}${C_RESET}"
}

function Show-ProgressBar { }

# ===================================================================
# STEP DISPLAY
# ===================================================================

function Show-StepHeader([string]$title) {
    Clear-StepArea
    Write-Pad "${C_BOLD}${C_WHITE}${title}${C_RESET}" 2
    Write-Pad (Get-ProgressDivider) 2
    Write-C ''
}

# ===================================================================
# INPUT HELPERS
# ===================================================================

# Atomically paints the entire step area for a text/yesno question.
# Clears the region, renders header + summaries + label + input prompt +
# footer, then positions cursor on the input line.
function Show-StepContent {
    param(
        [string]$StepTitle,
        [string[]]$SummaryLines = @(),
        [string]$Label = '',
        [string]$InputLine = '',
        [string]$Hint = '',
        [string]$Footer = '',
        [string]$ErrorMsg = ''
    )

    Clear-StepArea

    # Row 0-1: step header + divider
    Write-Pad "${C_BOLD}${C_WHITE}${StepTitle}${C_RESET}" 2
    Write-Pad (Get-ProgressDivider) 2
    Write-C ''
    # Summary lines (previous answers)
    foreach ($line in $SummaryLines) {
        Write-Pad $line 2
    }
    # Label + input on the same line
    $inputRow = 0; $inputCol = 0
    if ($Label -and $InputLine) {
        Write-Host "  ${C_BOLD}${C_WHITE}${Label}${C_RESET}  ${InputLine}" -NoNewline
        $inputRow = [Console]::CursorTop
        $inputCol = [Console]::CursorLeft
        Write-Host ''
    } elseif ($Label) {
        Write-Pad "${C_BOLD}${C_WHITE}${Label}${C_RESET}" 2
    } elseif ($InputLine) {
        Write-Host "  ${InputLine}" -NoNewline
        $inputRow = [Console]::CursorTop
        $inputCol = [Console]::CursorLeft
        Write-Host ''
    }
    # Error or blank
    if ($ErrorMsg) {
        Write-Pad "${C_RED}${ErrorMsg}${C_RESET}" 2
    } else {
        Write-C ''
    }
    # Footer
    if ($Footer) {
        Write-Pad "${C_DIM}${Footer}${C_RESET}" 2
    }

    # Refresh progress bar (jumps to progress area, draws, returns)
    Show-ProgressBar

    # Position cursor on the input line
    if ($InputLine -and -not [Console]::IsOutputRedirected) {
        [Console]::SetCursorPosition($inputCol, $inputRow)
    }
}

# Shared ReadKey loop for text input. Returns the typed string,
# or $null if the user pressed Escape (when AllowBack).
function Read-TextKey([switch]$AllowBack) {
    $buf = [System.Text.StringBuilder]::new()
    while ($true) {
        $k = [Console]::ReadKey($true)
        switch ($k.Key) {
            'Escape'    { if ($AllowBack) { return $null } }
            'Enter'     { return $buf.ToString() }
            'Backspace' {
                if ($buf.Length -gt 0) {
                    $buf.Remove($buf.Length - 1, 1) | Out-Null
                    Write-Host "`b `b" -NoNewline
                }
            }
            default {
                $ch = $k.KeyChar
                if ([int][char]$ch -ge 32) {
                    $buf.Append($ch) | Out-Null
                    Write-Host $ch -NoNewline
                }
            }
        }
    }
}

function Read-Value {
    param(
        [string]$Prompt, [string]$Default, [switch]$Required, [switch]$AllowBack,
        [string]$Hint = '', [string]$Footer = '',
        [string]$StepTitle = '', [string[]]$SummaryLines = @()
    )

    if ($Yes -and $Default) { return $Default }

    $dd = if ($Default) { " ${C_DIM}[${Default}]${C_RESET}" } else { '' }
    if ($StepTitle -and -not [Console]::IsOutputRedirected) {
        # === Anchored layout: full step-area repaint ===
        $inputPrefix = "${C_CYAN}>${C_RESET}${dd}: "
        $errorMsg = ''
        while ($true) {
            Show-StepContent -StepTitle $StepTitle -SummaryLines $SummaryLines `
                -Label $Prompt -InputLine $inputPrefix `
                -Hint $Hint -Footer $Footer -ErrorMsg $errorMsg

            $raw = Read-TextKey -AllowBack:$AllowBack
            if ($null -eq $raw) { return $null }

            $val = $raw.Trim()
            if ([string]::IsNullOrWhiteSpace($val)) {
                if ($Default) { return $Default }
                if ($Required) { $errorMsg = 'Value required.'; continue }
                return ''
            }
            return $val
        }
    } elseif ($AllowBack -and -not [Console]::IsOutputRedirected) {
        # === Simple inline with ESC support ===
        Write-Host "  ${C_CYAN}>${C_RESET} ${Prompt}${dd}: " -NoNewline
        $raw = Read-TextKey -AllowBack
        if ($null -eq $raw) { return $null }
        $val = $raw.Trim()
        if ([string]::IsNullOrWhiteSpace($val)) {
            if ($Default) { return $Default }
            if ($Required) {
                Write-Pad "${C_RED}Value required.${C_RESET}" 2
                return (Read-Value -Prompt $Prompt -Default $Default -Required:$Required -AllowBack)
            }
            return ''
        }
        return $val
    } else {
        # === Simplest: Read-Host ===
        Write-Host "  ${C_CYAN}>${C_RESET} ${Prompt}${dd}: " -NoNewline
        $val = Read-Host
        if ([string]::IsNullOrWhiteSpace($val)) {
            if ($Default) { return $Default }
            if ($Required) {
                Write-Pad "${C_RED}Value required.${C_RESET}" 2
                return (Read-Value -Prompt $Prompt -Default $Default -Required:$Required)
            }
            return ''
        }
        return $val.Trim()
    }
}

function Read-YesNo {
    param(
        [string]$Prompt, [bool]$Default, [switch]$AllowBack,
        [string]$Hint = '', [string]$Footer = '',
        [string]$StepTitle = '', [string[]]$SummaryLines = @()
    )

    if ($Yes) { return $Default }

    $ynHint = if ($Default) { 'Y/n' } else { 'y/N' }
    if ($StepTitle -and -not [Console]::IsOutputRedirected) {
        # === Anchored layout: full step-area repaint ===
        $inputPrefix = "${C_CYAN}>${C_RESET} ${C_DIM}[${ynHint}]${C_RESET}: "
        Show-StepContent -StepTitle $StepTitle -SummaryLines $SummaryLines `
            -Label $Prompt -InputLine $inputPrefix `
            -Hint $Hint -Footer $Footer
    } elseif ($AllowBack) {
        Write-Host "  ${C_CYAN}>${C_RESET} ${Prompt} ${C_DIM}[${ynHint}]${C_RESET}: " -NoNewline
    } else {
        Write-Host "  ${C_CYAN}>${C_RESET} ${Prompt} ${C_DIM}[${ynHint}]${C_RESET}: " -NoNewline
    }

    if ($AllowBack -and -not [Console]::IsOutputRedirected) {
        while ($true) {
            $k = [Console]::ReadKey($true)
            switch ($k.Key) {
                'Escape' { return $null }
                'Enter'  { return $Default }
                default {
                    $ch = $k.KeyChar
                    if ($ch -match '[yYsS]') { Write-Host $ch; return $true }
                    if ($ch -match '[nN]') { Write-Host $ch; return $false }
                }
            }
        }
    } else {
        $val = Read-Host
        if ([string]::IsNullOrWhiteSpace($val)) { return $Default }
        return ($val -match '^[yYsS]')
    }
}

function Read-Continue {
    if ($Yes) { return }

    Write-C ''
    Write-Pad "${C_DIM}Enter  Continue${C_RESET}" 2
    Read-Host | Out-Null
}

# ===================================================================
# INTERACTIVE SELECTOR (arrow keys + context hints)
# ===================================================================

function Read-InteractiveChoice {
    param(
        [string]$Title,
        [string[]]$Options,
        [string[]]$Hints,
        [int]$Default = 0,
        [switch]$AllowBack
    )

    if ($Yes) { return $Default }

    # Fallback if output is redirected (no interactive TUI)
    if ([Console]::IsOutputRedirected) {
        for ($i = 0; $i -lt $Options.Count; $i++) {
            $num = $i + 1
            $marker = ''
            if ($i -eq $Default) { $marker = " ${C_GREEN}<- default${C_RESET}" }
            Write-Pad "${C_BOLD}[${num}]${C_RESET} $($Options[$i])${marker}" 4
        }
        Write-C ''
        $defNum = $Default + 1
        Write-Host "  ${C_CYAN}>${C_RESET} Choose ${C_DIM}[${defNum}]${C_RESET}: " -NoNewline
        $val = Read-Host
        if ([string]::IsNullOrWhiteSpace($val)) { return $Default }
        $num = 0
        if ([int]::TryParse($val, [ref]$num) -and $num -ge 1 -and $num -le $Options.Count) {
            return ($num - 1)
        }
        return $Default
    }

    $selected = $Default
    $optCount = $Options.Count
    # Title(1) + options(n) + blank(1) + footer(1) = n + 3
    $totalLines = 1 + $optCount + 1 + 1

    # Hide cursor during selection
    Write-Host $C_HIDE -NoNewline

    try {
        # Reserve vertical space to prevent scroll-induced rendering artifacts.
        # Writing blank lines first pushes the viewport down if needed;
        # CursorTop after the writes gives the correct post-scroll anchor.
        for ($i = 0; $i -lt $totalLines; $i++) { Write-Host '' }
        $startRow = [Console]::CursorTop - $totalLines
        if ($startRow -lt 0) { $startRow = 0 }

        while ($true) {
            # Clear and reposition at the fixed anchor
            [Console]::SetCursorPosition(0, $startRow)
            for ($i = 0; $i -lt $totalLines; $i++) { Write-Host "${C_CLR_LN}" }
            [Console]::SetCursorPosition(0, $startRow)

            # Title
            Write-Pad "${C_BOLD}${C_WHITE}${Title}${C_RESET}" 2

            # Options
            for ($i = 0; $i -lt $optCount; $i++) {
                if ($i -eq $selected) {
                    Write-Pad "${C_CYAN}${C_BOLD}--> * $($Options[$i])${C_RESET}" 4
                } else {
                    Write-Pad "${C_DIM}    o $($Options[$i])${C_RESET}" 4
                }
            }

            Write-C ''

            # Footer
            $backText = ''
            if ($AllowBack) { $backText = '   Esc Back' }
            $navText = "Up/Down Navigate   Enter Select${backText}"
            Write-Pad "${C_DIM}${navText}${C_RESET}" 2

            # Read key
            $key = [Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow'   { $selected = [Math]::Max(0, $selected - 1) }
                'DownArrow' { $selected = [Math]::Min($optCount - 1, $selected + 1) }
                'Escape'    {
                    if ($AllowBack) {
                        Write-Host $C_SHOW -NoNewline
                        [Console]::SetCursorPosition(0, $startRow)
                        for ($i = 0; $i -lt $totalLines; $i++) { Write-Host "${C_CLR_LN}" }
                        [Console]::SetCursorPosition(0, $startRow)
                        return -1
                    }
                }
                'Enter'     {
                    Write-Host $C_SHOW -NoNewline
                    [Console]::SetCursorPosition(0, $startRow)
                    for ($i = 0; $i -lt $totalLines; $i++) { Write-Host "${C_CLR_LN}" }
                    [Console]::SetCursorPosition(0, $startRow)
                    Write-Pad "${C_GREEN}[ok]${C_RESET} $($Options[$selected])" 4
                    return $selected
                }
            }
        }
    } finally {
        Write-Host $C_SHOW -NoNewline
    }
}

# ===================================================================
# PREREQUISITE CHECKS
# ===================================================================

function Get-ToolVersion([string]$cmd, [string[]]$vargs) {
    try {
        $output = & $cmd @vargs 2>&1 | Select-Object -First 1
        if ($output -match '(\d+\.\d+[\.\d]*)') { return $Matches[1] }
        return '?'
    } catch {
        return $null
    }
}

function Test-ToolAvailable([string]$cmd) {
    return ($null -ne (Get-Command $cmd -ErrorAction SilentlyContinue))
}

function Test-TemplateRepoReady {
    try {
        & git ls-remote --exit-code $TEMPLATE_URL 2>&1 | Out-Null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Test-Prerequisites {
    $script:currentStep = 0
    Show-StepHeader 'Checking prerequisites'
    Show-ProgressBar

    $tools = @(
        @{ Name = 'git';    Cmd = 'git';    Args = @('--version');    Required = $true;  Label = 'Git' },
        @{ Name = 'gh';     Cmd = 'gh';     Args = @('--version');    Required = $false; Label = 'GitHub CLI' },
        @{ Name = 'python'; Cmd = 'python'; Args = @('--version');    Required = $false; Label = 'Python' }
    )

    $allGood = $true
    foreach ($tool in $tools) {
        $ver = Get-ToolVersion $tool.Cmd $tool.Args
        if ($ver) {
            Write-Pad "${C_GREEN}[ok]${C_RESET} $($tool.Label) ${C_DIM}${ver}${C_RESET}" 4
            $script:stepResults[$tool.Name] = $ver
        } elseif ($tool.Required) {
            Write-Pad "${C_RED}[!!] $($tool.Label) -- REQUIRED (install and retry)${C_RESET}" 4
            $allGood = $false
        } else {
            Write-Pad "${C_YELLOW}[  ] $($tool.Label) -- not found (optional)${C_RESET}" 4
            $script:stepResults[$tool.Name] = $null
        }
    }

    if (Test-ToolAvailable 'code') {
        Write-Pad "${C_GREEN}[ok]${C_RESET} VS Code CLI ${C_DIM}available${C_RESET}" 4
        $script:stepResults['code'] = 'available'
    } else {
        Write-Pad "${C_YELLOW}[  ] VS Code -- not found (optional)${C_RESET}" 4
        $script:stepResults['code'] = $null
    }

    Write-C ''
    if (-not $allGood) {
        Write-Pad "${C_RED}Aborting: missing required tools.${C_RESET}" 2
        exit 1
    }

    Write-Pad "${C_GREEN}All required tools found.${C_RESET}" 4
    Read-Continue

    $script:currentStep = 1
    Show-ProgressBar
}

# ===================================================================
# STEP 1 -- PROJECT NAME & LOCATION
# ===================================================================

function Get-ProjectConfig {
    $nameDefault = ''
    $bdDefault = (Get-Location).Path
    $subStep = 0

    if ($Yes) {
        $autoName = Split-Path $bdDefault -Leaf
        if ([string]::IsNullOrWhiteSpace($autoName)) { $autoName = 'my-project' }
        $nameDefault = ($autoName -replace '[^a-zA-Z0-9_-]', '-').Trim('-').ToLower()
        if ([string]::IsNullOrWhiteSpace($nameDefault)) { $nameDefault = 'my-project' }
    }

    while ($true) {
        $slug = ''

        if ($subStep -le 0) {
            # Q1: project name (no back — first question)
            $name = Read-Value 'Project name (e.g. mi-app)' $nameDefault -Required `
                -StepTitle 'Project name and location' `
                -Hint 'Choose a short identifier for your project. It will be used as the spec repo name prefix (e.g. "mi-app" -> spec-mi-app) and as the VS Code workspace name. Only letters, numbers, hyphens and underscores are allowed.' `
                -Footer 'Type to enter   Enter Confirm'
            $slug = ($name -replace '[^a-zA-Z0-9_-]', '-').Trim('-').ToLower()
            $nameDefault = $slug
        }
        $slug = $nameDefault

        # Q2: base directory
        $bd = Read-Value 'Base directory' $bdDefault -AllowBack `
            -StepTitle 'Project name and location' `
            -SummaryLines @("${C_DIM}> Project name: ${C_RESET}${C_BOLD}${slug}${C_RESET}") `
            -Hint "Parent folder where the spec repo will be created. The wizard will clone or create a sub-folder named 'spec-${slug}' inside this directory. Defaults to the current working directory." `
            -Footer 'Type to enter   Enter Confirm   Esc Back'
        if ($null -eq $bd) {
            $subStep = 0
            continue
        }
        $bdDefault = $bd
        $script:createBaseDir = $false

        # Q3: create dir?
        if (-not (Test-Path $bd)) {
            $result = Read-YesNo "Directory '${bd}' does not exist. Create it?" $true -AllowBack `
                -StepTitle 'Project name and location' `
                -SummaryLines @(
                    "${C_DIM}> Project name: ${C_RESET}${C_BOLD}${slug}${C_RESET}",
                    "${C_DIM}> Base directory: ${C_RESET}${C_BOLD}${bd}${C_RESET}"
                ) `
                -Hint "The directory '${bd}' does not exist yet. Answer Yes to have the bootstrap create it automatically when the wizard is confirmed. Answer No to go back and enter a different path." `
                -Footer 'Y/N Confirm   Esc Back'
            if ($null -eq $result) {
                $subStep = 1
                continue
            }
            if (-not $result) {
                Write-Pad "${C_RED}Aborting.${C_RESET}" 2
                exit 1
            }
            $script:createBaseDir = $true
        }

        $script:projectName = $slug
        $script:specName    = "spec-${slug}"
        if (-not $script:createBaseDir) {
            $resolvedBd = Resolve-Path $bd -ErrorAction SilentlyContinue
            if ($resolvedBd) { $bd = $resolvedBd.Path }
        }
        $script:baseDir = $bd

        $script:currentStep = 2
        Show-ProgressBar
        Start-Sleep -Milliseconds 300
        return 'ok'
    }
}

# ===================================================================
# STEP 2 -- SPEC REPOSITORY
# ===================================================================

function Get-SpecConfig {
    :stepLoop while ($true) {
        Show-StepHeader 'Spec repository'
        Show-ProgressBar

        $hasGh = ($null -ne $script:stepResults['gh'])

        $options = @()
        $hints   = @()
        if ($hasGh) {
            $options += 'Create from GitHub template'
            $hints   += 'Creates a new private/public repo in your GitHub org using the spec-next-flow. Requires the GitHub CLI (gh) to be installed and authenticated.'
        } else {
            $options += 'Create from GitHub template (gh not found)'
            $hints   += 'Requires the GitHub CLI (gh) which was not found. Install gh and authenticate first, then re-run the bootstrap.'
        }
        $options += 'Clone template locally'
        $hints   += 'Clones the spec-next-flow repo and reinitializes git history. You get a fresh local repo that you can push to any remote later. Best for GitLab, Bitbucket, or Azure DevOps.'
        $options += 'Use existing spec repo'
        $hints   += 'Point to a spec repo already cloned on your machine. The bootstrap will link it to the workspace without modifying it.'

        $defaultChoice = 1
        if (-not $hasGh) { $defaultChoice = 1 }
        $choice = Read-InteractiveChoice -Title 'How do you want to set up the spec repository?' -Options $options -Hints $hints -Default $defaultChoice -AllowBack

        if ($choice -eq -1) { return 'back' }

        $needRestart = $false
        switch ($choice) {
            0 {
                if (-not $hasGh) {
                    Write-Pad "${C_YELLOW}gh CLI not found. Falling back to clone.${C_RESET}" 4
                    $script:specMode = 'clone'
                } else {
                    Write-C ''
                    $org = Read-Value 'GitHub org/user for the new repo' 'lksnext-ai-lab' -AllowBack
                    if ($null -eq $org) { $needRestart = $true; break }
                    $visChoice = Read-InteractiveChoice -Title 'Repository visibility' -Options @('Private', 'Public') -Hints @(
                        'The repository will only be visible to you and collaborators you explicitly grant access to.',
                        'The repository will be visible to everyone on the internet. Choose this for open-source projects.'
                    ) -Default 0 -AllowBack
                    if ($visChoice -eq -1) { $needRestart = $true; break }
                    $script:specMode  = 'template'
                    $script:specOrg   = $org
                    $script:specVisibility = if ($visChoice -eq 0) { 'private' } else { 'public' }
                }
            }
            1 { $script:specMode = 'clone' }
            2 {
                Write-C ''
                $p = Read-Value 'Path to existing spec repo' '' -Required -AllowBack
                if ($null -eq $p) { $needRestart = $true; break }
                if (-not (Test-Path (Join-Path $p 'docs/spec'))) {
                    Write-Pad "${C_YELLOW}Warning: docs/spec/ not found in path. Continuing anyway.${C_RESET}" 4
                }
                $script:specMode = 'existing'
                $script:specPath = $p
            }
        }

        if ($needRestart) { continue }

        $script:currentStep = 3
        Show-ProgressBar
        Start-Sleep -Milliseconds 300
        return 'ok'
    }
}

# ===================================================================
# STEP 3 -- CODEBASE
# ===================================================================

function Get-CodebaseConfig {
    :stepLoop while ($true) {
        Show-StepHeader 'Codebase project'
        Show-ProgressBar

        $options = @(
            'Existing local repo',
            'Clone from URL',
            'Create empty (git init)',
            'Skip (no codebase for now)'
        )
        $hints = @(
            'Link an existing codebase project already on your machine. The bootstrap adds it to the VS Code workspace as a second root folder (read-only from spec perspective).',
            'Clone a remote Git repository as the codebase folder. It will be added as a second root in the VS Code workspace.',
            'Creates a new empty folder with git initialized. Perfect for greenfield projects where the codebase does not exist yet.',
            'Do not add a codebase folder now. You can add one later by editing the .code-workspace file manually.'
        )
        $defaultChoice = if ($Yes) { 3 } else { 0 }
        $choice = Read-InteractiveChoice -Title 'How do you want to set up the codebase project?' -Options $options -Hints $hints -Default $defaultChoice -AllowBack

        if ($choice -eq -1) { return 'back' }

        $needRestart = $false
        switch ($choice) {
            0 {
                Write-C ''
                $p = Read-Value 'Path to codebase repo' '' -Required -AllowBack
                if ($null -eq $p) { $needRestart = $true; break }
                if (-not (Test-Path $p)) {
                    Write-Pad "${C_RED}Path not found: ${p}${C_RESET}" 4
                    $needRestart = $true
                    break
                }
                $script:codebaseMode = 'existing'
                $script:codebasePath = (Resolve-Path $p).Path
                $script:codebaseName = Split-Path $p -Leaf
            }
            1 {
                Write-C ''
                $url = Read-Value 'Git clone URL' '' -Required -AllowBack
                if ($null -eq $url) { $needRestart = $true; break }
                $dirName = Read-Value 'Local folder name' $script:projectName -AllowBack
                if ($null -eq $dirName) { $needRestart = $true; break }
                $script:codebaseMode = 'clone'
                $script:codebaseUrl  = $url
                $script:codebaseName = $dirName
            }
            2 {
                $script:codebaseMode = 'empty'
                $script:codebaseName = $script:projectName
            }
            3 {
                $script:codebaseMode = 'skip'
                $script:codebaseName = $null
            }
        }

        if ($needRestart) { continue }

        $script:currentStep = 4
        Show-ProgressBar
        Start-Sleep -Milliseconds 300
        return 'ok'
    }
}

# ===================================================================
# STEP 4 -- OPTIONAL SETUP
# ===================================================================

function Get-ExtrasConfig {
    Show-StepHeader 'Optional setup'
    Show-ProgressBar

    $hasPython = ($null -ne $script:stepResults['python'])
    $hasCode   = ($null -ne $script:stepResults['code'])

    $script:installVenv = $false
    $script:installExtensions = $false
    $script:openVsCode  = $false

    if ($hasPython -and (-not $NoVenv)) {
        $result = Read-YesNo 'Create Python venv and install mkdocs + tools?' $true -AllowBack `
            -StepTitle 'Optional setup' -Footer 'Y/N Confirm   Esc Back'
        if ($null -eq $result) { return 'back' }
        $script:installVenv = $result
    } elseif (-not $hasPython) {
        Write-Pad "${C_DIM}[  ] Python venv -- skipped (python not found)${C_RESET}" 4
    }

    if ($hasCode) {
        $result = Read-YesNo 'Install recommended VS Code extensions?' $false -AllowBack `
            -StepTitle 'Optional setup' -Footer 'Y/N Confirm   Esc Back'
        if ($null -eq $result) { return 'back' }
        $script:installExtensions = $result
        if (-not $NoOpen) {
            $result = Read-YesNo 'Open VS Code when done?' $false -AllowBack `
                -StepTitle 'Optional setup' -Footer 'Y/N Confirm   Esc Back'
            if ($null -eq $result) { return 'back' }
            $script:openVsCode = $result
        }
    } else {
        Write-Pad "${C_DIM}[  ] VS Code extensions -- skipped (code not found)${C_RESET}" 4
    }

    $script:currentStep = 5
    Show-ProgressBar
    Start-Sleep -Milliseconds 300
    return 'ok'
}

# ===================================================================
# STEP 5 -- CONFIRMATION
# ===================================================================

function Show-ConfirmationSummary {
    Show-StepHeader 'Review and confirm'
    Show-ProgressBar

    Write-Pad "${C_BOLD}Project${C_RESET}      ${C_WHITE}${script:projectName}${C_RESET}" 4
    $locExtra = if ($script:createBaseDir) { "  ${C_YELLOW}(will be created)${C_RESET}" } else { '' }
    Write-Pad "${C_BOLD}Location${C_RESET}     ${script:baseDir}${locExtra}" 4

    $specDesc = switch ($script:specMode) {
        'template' { "GitHub template -> $($script:specOrg)/$($script:specName) ($($script:specVisibility))" }
        'clone'    { "Clone template -> $($script:specName)" }
        'existing' { "Existing repo -> $($script:specPath)" }
    }
    Write-Pad "${C_BOLD}Spec repo${C_RESET}    ${specDesc}" 4

    $cbDesc = switch ($script:codebaseMode) {
        'existing' { "Existing -> $($script:codebasePath)" }
        'clone'    { "Clone -> $($script:codebaseUrl) as $($script:codebaseName)" }
        'empty'    { "New empty -> $($script:codebaseName)" }
        'skip'     { "${C_DIM}Skipped${C_RESET}" }
    }
    Write-Pad "${C_BOLD}Codebase${C_RESET}     ${cbDesc}" 4

    $venvTxt = if ($script:installVenv) { "${C_GREEN}Yes${C_RESET}" } else { "${C_DIM}No${C_RESET}" }
    $extTxt  = if ($script:installExtensions) { "${C_GREEN}Yes${C_RESET}" } else { "${C_DIM}No${C_RESET}" }
    $openTxt = if ($script:openVsCode) { "${C_GREEN}Yes${C_RESET}" } else { "${C_DIM}No${C_RESET}" }
    Write-Pad "${C_BOLD}Venv${C_RESET} ${venvTxt}  ${C_BOLD}Extensions${C_RESET} ${extTxt}  ${C_BOLD}Open VS Code${C_RESET} ${openTxt}" 4

    Write-C ''

    $choice = Read-InteractiveChoice `
        -Title 'Ready to proceed?' `
        -Options @('Confirm and execute', 'Go back', 'Exit without changes') `
        -Hints @(
            'Apply all settings now: create repos, generate workspace and .speckit files, and configure extras.',
            'Return to the previous step and review or modify your choices.',
            'Quit the bootstrap wizard without making any changes.'
        ) -Default 0 -AllowBack

    if ($choice -eq -1 -or $choice -eq 1) { return 'back' }
    if ($choice -eq 2) { return 'exit' }
    return 'proceed'
}

# ===================================================================
# EXECUTION HELPERS
# ===================================================================

function Get-RelPath([string]$from, [string]$to) {
    try {
        return [System.IO.Path]::GetRelativePath($from, $to) -replace '\\', '/'
    } catch {
        $fromUri = New-Object System.Uri("$from\")
        $toUri   = New-Object System.Uri($to)
        $rel     = $fromUri.MakeRelativeUri($toUri).ToString()
        return [Uri]::UnescapeDataString($rel) -replace '\\', '/'
    }
}

# ===================================================================
# TASK SPINNER
# ===================================================================

$script:spinnerTimer = $null
$script:spinnerState = $null
$script:taskSpinnerRow = 0

function Start-TaskSpinner([int]$row) {
    if (-not $script:useTui) { return }
    $state = [hashtable]::Synchronized(@{ Active = $true; Idx = 0; Row = $row; Col = 5 })
    $script:spinnerState = $state
    $t = New-Object System.Timers.Timer
    $t.Interval = 100
    $t.AutoReset = $true
    $t | Add-Member -NotePropertyName SpState -NotePropertyValue $state
    $t.add_Elapsed({
        param($src, $ev)
        $s = $src.SpState
        if (-not $s.Active) { return }
        $chars = @('/ ', '- ', '\ ', '| ')
        try {
            [Console]::SetCursorPosition($s.Col, $s.Row)
            [Console]::Write($chars[$s.Idx % 4])
            $s.Idx++
        } catch {}
    })
    $t.Start()
    $script:spinnerTimer = $t
}

function Stop-TaskSpinner {
    if ($script:spinnerState) { $script:spinnerState.Active = $false }
    if ($script:spinnerTimer) {
        $script:spinnerTimer.Stop()
        $script:spinnerTimer.Dispose()
        $script:spinnerTimer = $null
    }
    $script:spinnerState = $null
}

function Write-Task([string]$label, [string]$status) {
    switch ($status) {
        'running' {
            $script:taskSpinnerRow = if ($script:useTui) { [Console]::CursorTop } else { 0 }
            Write-Pad "${C_CYAN}[..]${C_RESET} ${label}${C_DIM}...${C_RESET}" 4
            Start-TaskSpinner $script:taskSpinnerRow
        }
        'done' {
            Stop-TaskSpinner
            if ($script:useTui) {
                [Console]::SetCursorPosition(0, $script:taskSpinnerRow)
                Write-Host "${C_CLR_LN}" -NoNewline
                [Console]::SetCursorPosition(0, $script:taskSpinnerRow)
            }
            Write-Pad "${C_GREEN}[ok]${C_RESET} ${label}" 4
        }
        'skip'    { Write-Pad "${C_DIM}[  ] ${label} -- skipped${C_RESET}" 4 }
        'fail'    {
            Stop-TaskSpinner
            Write-Pad "${C_RED}[!!]${C_RESET} ${label}" 4
        }
    }
}

function Write-TaskDetail([string]$detail) {
    Write-Pad "${C_DIM}    ${detail}${C_RESET}" 6
}

function Show-ExecProgress([int]$done, [int]$total, [string]$label) {
    if (-not $script:useTui) { return }
    $pct = [math]::Floor(($done / $total) * 100)
    $filled = [math]::Floor(($done / $total) * 40)
    $empty = 40 - $filled
    $bar = ('=' * $filled) + ('-' * $empty)
    # When PROGRESS_HEIGHT is 0 there is no reserved area; render inline
    # to avoid overwriting task output at the same cursor row.
    if ($PROGRESS_HEIGHT -le 0) {
        Write-C "  ${C_DIM}Applying${C_RESET} ${C_CYAN}${bar}${C_RESET}  ${C_BOLD}${pct}%${C_RESET}  ${C_DIM}(${done}/${total})${C_RESET}"
        return
    }
    $savedRow = [Console]::CursorTop
    $savedCol = [Console]::CursorLeft
    Set-CursorAt $PROGRESS_TOP 0
    for ($i = 0; $i -lt $PROGRESS_HEIGHT; $i++) { Write-Host "${C_CLR_LN}" }
    Set-CursorAt $PROGRESS_TOP 0
    Write-C "  ${C_DIM}Applying${C_RESET} ${C_CYAN}${bar}${C_RESET}  ${C_BOLD}${pct}%${C_RESET}  ${C_DIM}(${done}/${total})${C_RESET}"
    Write-C "  ${C_DIM}${label}${C_RESET}"
    [Console]::SetCursorPosition($savedCol, $savedRow)
}

# ===================================================================
# .speckit FILE MANAGEMENT
# ===================================================================

function Write-SnfFile([string]$specDir, [string]$mode) {
    $filePath = Join-Path $specDir $SPECKIT_FILE
    $now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $content = @"
{
  "version": "${SCRIPT_VERSION}",
  "installed": "${now}",
  "updated": null,
  "template": "${TEMPLATE_REPO}",
  "mode": "${mode}",
  "managed": [
    ".github/agents",
    ".github/instructions",
    ".github/prompts",
    ".github/skills",
    ".github/workflows",
    ".github/copilot-instructions.md",
    ".github/CODEOWNERS",
    ".github/PULL_REQUEST_TEMPLATE.md",
    "docs/kit",
    "tools",
    "VERSION",
    "mkdocs.yml",
    "CONTRIBUTING.md",
    "DCO.txt",
    "LICENSE",
    "NOTICE",
    "TRADEMARKS.md"
  ]
}
"@
    if (-not $DryRun) {
        $parentDir = Split-Path $filePath -Parent
        if (-not (Test-Path $parentDir)) {
            New-Item -Path $parentDir -ItemType Directory -Force | Out-Null
        }
        $content | Set-Content $filePath -Encoding UTF8
    }
}

function Read-SnfFile([string]$specDir) {
    $filePath = Join-Path $specDir $SPECKIT_FILE
    if (-not (Test-Path $filePath)) { return $null }
    try {
        $raw = Get-Content $filePath -Raw -Encoding UTF8
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Update-SnfFile([string]$specDir, [string]$newVersion) {
    $filePath = Join-Path $specDir $SPECKIT_FILE
    $data = Read-SnfFile $specDir
    if (-not $data) { return }
    $now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $data.version = $newVersion
    $data.updated = $now
    if (-not $DryRun) {
        $data | ConvertTo-Json -Depth 10 | Set-Content $filePath -Encoding UTF8
    }
}

function Compare-SemVer([string]$leftVersion, [string]$rightVersion) {
    if ([string]::IsNullOrWhiteSpace($leftVersion) -or [string]::IsNullOrWhiteSpace($rightVersion)) {
        return $null
    }

    $leftMatch = [regex]::Match($leftVersion.Trim(), '^v?(\d+)\.(\d+)\.(\d+)(?:[-+][0-9A-Za-z.-]+)?$')
    $rightMatch = [regex]::Match($rightVersion.Trim(), '^v?(\d+)\.(\d+)\.(\d+)(?:[-+][0-9A-Za-z.-]+)?$')

    if (-not $leftMatch.Success -or -not $rightMatch.Success) {
        return $null
    }

    for ($index = 1; $index -le 3; $index++) {
        $leftPart = [int]$leftMatch.Groups[$index].Value
        $rightPart = [int]$rightMatch.Groups[$index].Value

        if ($leftPart -lt $rightPart) { return -1 }
        if ($leftPart -gt $rightPart) { return 1 }
    }

    return 0
}

# ===================================================================
# INSTALL EXECUTION
# ===================================================================

function Invoke-Setup {
    Clear-StepArea
    Write-C ''
    Write-Pad "${C_BOLD}${C_WHITE}Applying configuration...${C_RESET}" 2
    Write-Pad "${C_DIM}$('_' * 56)${C_RESET}" 2
    Write-C ''

    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    # -- Base directory (deferred from wizard) -------------------------
    if ($script:createBaseDir) {
        Write-Task 'Creating base directory' 'running'
        if (-not $DryRun) { New-Item -Path $script:baseDir -ItemType Directory -Force | Out-Null }
        Write-Task 'Creating base directory' 'done'
        Write-TaskDetail $script:baseDir
        $resolvedBd = Resolve-Path $script:baseDir -ErrorAction SilentlyContinue
        if ($resolvedBd) { $script:baseDir = $resolvedBd.Path }
    }

    $specDir       = Join-Path $script:baseDir $script:specName
    $workspaceFile = Join-Path $script:baseDir "$($script:projectName).code-workspace"

    # -- Task progress -------------------------------------------------
    $tasksTotal = 6
    $tasksDone  = 0

    # -- Spec repo -----------------------------------------------------
    switch ($script:specMode) {
        'template' {
            Write-Task 'Creating spec repo from GitHub template' 'running'
            $fullName = "$($script:specOrg)/$($script:specName)"
            if (-not $DryRun) {
                if (-not (Test-TemplateRepoReady)) {
                    throw "Template repo '$TEMPLATE_REPO' has no refs or is unreachable. Push initial content before using template mode, or use an existing spec repo."
                }
                $visFlag = "--$($script:specVisibility)"
                & gh repo create $fullName --template $TEMPLATE_REPO $visFlag --clone 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed to create spec repo from template '$TEMPLATE_REPO'."
                }
                $clonedDir = Join-Path (Get-Location) $script:specName
                if ((Test-Path $clonedDir) -and ($clonedDir -ne $specDir)) {
                    Move-Item $clonedDir $specDir -Force
                }
            }
            Write-Task 'Creating spec repo from GitHub template' 'done'
            Write-TaskDetail "${fullName} ($($script:specVisibility))"
        }
        'clone' {
            Write-Task 'Cloning spec template' 'running'
            if (-not $DryRun) {
                if (-not (Test-TemplateRepoReady)) {
                    throw "Template repo '$TEMPLATE_REPO' has no refs or is unreachable. Push initial content before using clone mode, or use an existing spec repo."
                }
                Push-Location $script:baseDir
                try {
                    & git clone $TEMPLATE_URL $script:specName 2>&1 | Out-Null
                    if ($LASTEXITCODE -ne 0) {
                        throw "Failed to clone template repo '$TEMPLATE_REPO'."
                    }

                    $clonedEntries = @(Get-ChildItem $specDir -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne '.git' })
                    if ($clonedEntries.Count -eq 0) {
                        throw "Template repo '$TEMPLATE_REPO' cloned without files. Push initial content before using clone mode, or use an existing spec repo."
                    }

                    $gitDir = Join-Path $specDir '.git'
                    Remove-Item $gitDir -Recurse -Force
                    Push-Location $specDir
                    try {
                        & git init 2>&1 | Out-Null
                        if ($LASTEXITCODE -ne 0) {
                            throw 'Failed to initialize the local spec repository.'
                        }
                        & git add -A 2>&1 | Out-Null
                        if ($LASTEXITCODE -ne 0) {
                            throw 'Failed to stage the local spec repository files.'
                        }
                        & git commit -m 'chore: init from spec-next-flow' --quiet 2>&1 | Out-Null
                        if ($LASTEXITCODE -ne 0) {
                            throw 'Failed to create the initial local spec repository commit.'
                        }
                    } finally {
                        Pop-Location
                    }
                } finally {
                    Pop-Location
                }
            }
            Write-Task 'Cloning spec template' 'done'
            Write-TaskDetail $specDir
        }
        'existing' {
            $specDir = $script:specPath
            $script:specName = Split-Path $specDir -Leaf
            Write-Task 'Using existing spec repo' 'done'
            Write-TaskDetail $specDir
        }
    }
    $tasksDone++
    Show-ExecProgress $tasksDone $tasksTotal 'Spec repo'

    # -- Codebase ------------------------------------------------------
    $codebaseDir = $null
    switch ($script:codebaseMode) {
        'existing' {
            $codebaseDir = $script:codebasePath
            Write-Task 'Linking existing codebase' 'done'
            Write-TaskDetail $codebaseDir
        }
        'clone' {
            $codebaseDir = Join-Path $script:baseDir $script:codebaseName
            Write-Task 'Cloning codebase' 'running'
            if (-not $DryRun) {
                Push-Location $script:baseDir
                & git clone $script:codebaseUrl $script:codebaseName 2>&1 | Out-Null
                Pop-Location
            }
            Write-Task 'Cloning codebase' 'done'
            Write-TaskDetail $codebaseDir
        }
        'empty' {
            $codebaseDir = Join-Path $script:baseDir $script:codebaseName
            Write-Task 'Creating empty codebase' 'running'
            if (-not $DryRun) {
                New-Item -Path $codebaseDir -ItemType Directory -Force | Out-Null
                Push-Location $codebaseDir
                & git init 2>&1 | Out-Null
                Pop-Location
            }
            Write-Task 'Creating empty codebase' 'done'
            Write-TaskDetail $codebaseDir
        }
        'skip' {
            Write-Task 'Codebase' 'skip'
        }
    }
    $tasksDone++
    Show-ExecProgress $tasksDone $tasksTotal 'Codebase'

    # -- Workspace file ------------------------------------------------
    Write-Task 'Generating workspace file' 'running'

    $wsParent = Split-Path $workspaceFile -Parent
    $specRel  = Get-RelPath $wsParent $specDir

    $foldersJson = "    { `"name`": `"spec`", `"path`": `"${specRel}`" }"
    $settingsExtra = ''
    if ($codebaseDir) {
        $cbRel = Get-RelPath $wsParent $codebaseDir
        $foldersJson += ",`n    { `"name`": `"codebase`", `"path`": `"${cbRel}`" }"
        $settingsExtra = "`n    `"powershell.cwd`": `"codebase`","
    }

    $wsContent = @"
{
  "folders": [
${foldersJson}
  ],
  "settings": {${settingsExtra}
    "chat.useAgentSkills": true
  },
  "extensions": {
    "recommendations": [
      "GitHub.copilot",
      "GitHub.copilot-chat"
    ]
  }
}
"@

    if (-not $DryRun) {
        $wsContent | Set-Content $workspaceFile -Encoding UTF8
    }
    Write-Task 'Generating workspace file' 'done'
    Write-TaskDetail (Split-Path $workspaceFile -Leaf)
    $tasksDone++
    Show-ExecProgress $tasksDone $tasksTotal 'Workspace file'

    # -- .speckit control file -----------------------------------------
    Write-Task 'Generating version control file' 'running'
    Write-SnfFile $specDir $script:specMode
    Write-Task 'Generating version control file' 'done'
    Write-TaskDetail $SPECKIT_FILE
    $tasksDone++
    Show-ExecProgress $tasksDone $tasksTotal 'Version control'

    # -- Python venv ---------------------------------------------------
    if ($script:installVenv) {
        Write-Task 'Creating Python venv + dependencies' 'running'
        if (-not $DryRun) {
            Push-Location $specDir
            & python -m venv .venv 2>&1 | Out-Null
            $pipExe = Join-Path $specDir '.venv\Scripts\pip.exe'
            if (-not (Test-Path $pipExe)) {
                $pipExe = Join-Path $specDir '.venv/bin/pip'
            }
            & $pipExe install --quiet mkdocs mkdocs-material pyyaml 2>&1 | Out-Null
            $reqFile = Join-Path $specDir 'tools\requirements.txt'
            if (Test-Path $reqFile) {
                & $pipExe install --quiet -r $reqFile 2>&1 | Out-Null
            }
            Pop-Location
        }
        Write-Task 'Creating Python venv + dependencies' 'done'
        Write-TaskDetail 'mkdocs, mkdocs-material, pyyaml'
    } else {
        Write-Task 'Python venv' 'skip'
    }
    $tasksDone++
    Show-ExecProgress $tasksDone $tasksTotal 'Python environment'

    # -- VS Code extensions --------------------------------------------
    if ($script:installExtensions) {
        Write-Task 'Installing VS Code extensions' 'running'
        if (-not $DryRun) {
            & code --install-extension GitHub.copilot      --force 2>&1 | Out-Null
            & code --install-extension GitHub.copilot-chat --force 2>&1 | Out-Null
        }
        Write-Task 'Installing VS Code extensions' 'done'
        Write-TaskDetail 'GitHub.copilot, GitHub.copilot-chat'
    } else {
        Write-Task 'VS Code extensions' 'skip'
    }
    $tasksDone++
    Show-ExecProgress $tasksDone $tasksTotal 'Extensions'

    # -- Summary -------------------------------------------------------
    Show-InstallSummary $workspaceFile $specDir $codebaseDir

    # -- Open VS Code --------------------------------------------------
    if ($script:openVsCode -and (-not $DryRun)) {
        & code $workspaceFile 2>&1 | Out-Null
    }

    $ErrorActionPreference = $prevEAP
}

# ===================================================================
# INSTALL SUMMARY
# ===================================================================

function Show-InstallSummary([string]$workspaceFile, [string]$specDir, [string]$codebaseDir) {
    if ($script:useTui) {
        Set-CursorAt ($PROGRESS_TOP + $PROGRESS_HEIGHT + 1) 0
    }

    $wsBase   = Split-Path $workspaceFile -Parent
    $wsName   = Split-Path $workspaceFile -Leaf
    $specLeaf = Split-Path $specDir -Leaf

    # Inner width between the two vertical borders (62 chars)
    $iw = 62
    # Helper: pad a visible-text line to exactly $iw chars (ANSI codes excluded from count)
    function Fmt([string]$visibleText, [int]$width) {
        if ($visibleText.Length -ge $width) { return $visibleText }
        return $visibleText + (' ' * ($width - $visibleText.Length))
    }

    # Build tree lines with aligned labels
    $treePad = 22  # column where the label (spec/codebase/workspace) starts
    $baseLine   = "${wsBase}\"
    $specEntry  = "  +-- ${specLeaf}\"
    $specLabel  = 'spec'
    $wsEntry    = "  +-- ${wsName}"
    $wsLabel    = 'workspace'

    Write-C ''
    Write-C "  ${C_GREEN}${C_BOLD}+$('=' * $iw)+${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}$(Fmt "  ${C_BOLD}${C_GREEN}DONE!${C_RESET}" $iw)${C_GREEN}|${C_RESET}"
    Write-C "  ${C_GREEN}+$('=' * $iw)+${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}$(' ' * $iw)${C_GREEN}|${C_RESET}"

    # Path & tree (these lines can exceed inner width with long names, so no right border)
    Write-C "  ${C_GREEN}|${C_RESET}  ${C_DIM}${baseLine}${C_RESET}"
    # Spec
    $gap1 = [Math]::Max(1, $treePad - $specEntry.Length)
    Write-C "  ${C_GREEN}|${C_RESET}  ${C_CYAN}${specEntry}${C_RESET}$(' ' * $gap1)${C_DIM}${specLabel}${C_RESET}"
    # Codebase
    if ($codebaseDir) {
        $cbLeaf  = Split-Path $codebaseDir -Leaf
        $cbEntry = "  +-- ${cbLeaf}\"
        $cbLabel = 'codebase'
        $gap2 = [Math]::Max(1, $treePad - $cbEntry.Length)
        Write-C "  ${C_GREEN}|${C_RESET}  ${C_BLUE}${cbEntry}${C_RESET}$(' ' * $gap2)${C_DIM}${cbLabel}${C_RESET}"
    }
    # Workspace file
    $gap3 = [Math]::Max(1, $treePad - $wsEntry.Length)
    Write-C "  ${C_GREEN}|${C_RESET}  ${C_WHITE}${wsEntry}${C_RESET}$(' ' * $gap3)${C_DIM}${wsLabel}${C_RESET}"

    Write-C "  ${C_GREEN}|${C_RESET}$(' ' * $iw)${C_GREEN}|${C_RESET}"
    Write-C "  ${C_GREEN}+$('-' * $iw)+${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}$(' ' * $iw)${C_GREEN}|${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}  ${C_BOLD}Next steps:${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}    1. Open the workspace in VS Code"
    Write-C "  ${C_GREEN}|${C_RESET}    2. In Copilot Chat: ${C_CYAN}@spc-spec-director${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}    3. Or run ${C_CYAN}/new-spec${C_RESET} to start the specification"
    Write-C "  ${C_GREEN}|${C_RESET}$(' ' * $iw)${C_GREEN}|${C_RESET}"
    Write-C "  ${C_GREEN}+$('-' * $iw)+${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}$(' ' * $iw)${C_GREEN}|${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}  ${C_BOLD}SPEC Next Flow${C_RESET} by ${C_CYAN}LKS Next${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}  ${C_DIM}Thank you for using SPEC Next Flow!${C_RESET}"
    Write-C "  ${C_GREEN}|${C_RESET}$(' ' * $iw)${C_GREEN}|${C_RESET}"
    Write-C "  ${C_GREEN}${C_BOLD}+$('=' * $iw)+${C_RESET}"
    Write-C ''
}

# ===================================================================
# UPDATE: REMOTE VERSION CHECK
# ===================================================================

function Get-RemoteVersion {
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $remoteVersion = $null

    # Strategy 1: gh api (fast, no clone)
    $hasGh = $null -ne $script:stepResults['gh']
    if ($hasGh) {
        try {
            $raw = & gh api "repos/${TEMPLATE_REPO}/contents/VERSION" --jq '.content' 2>$null
            if ($raw) {
                $decoded = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($raw.Trim()))
                $remoteVersion = $decoded.Trim()
            }
        } catch { }
    }

    # Strategy 2: git archive (no full clone)
    if (-not $remoteVersion) {
        try {
            $tmpFile = [System.IO.Path]::GetTempFileName()
            & git archive --remote=$TEMPLATE_URL HEAD VERSION 2>$null | Set-Content $tmpFile -Encoding Byte
            # git archive might not work with GitHub HTTPS, fallback below
        } catch { }
    }

    # Strategy 3: shallow clone (universal fallback)
    if (-not $remoteVersion) {
        try {
            $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "snf-update-$([guid]::NewGuid().ToString('N').Substring(0,8))"
            & git clone --depth 1 --filter=blob:none --sparse $TEMPLATE_URL $tmpDir 2>$null
            Push-Location $tmpDir
            & git sparse-checkout set VERSION CHANGELOG.md 2>$null
            Pop-Location
            $versionFile = Join-Path $tmpDir 'VERSION'
            if (Test-Path $versionFile) {
                $remoteVersion = (Get-Content $versionFile -Raw).Trim()
            }
            # Keep tmpDir for potential update use
            $script:updateTmpDir = $tmpDir
        } catch { }
    }

    $ErrorActionPreference = $prevEAP
    return $remoteVersion
}

function Get-RemoteChangelog {
    param([string]$fromVersion, [string]$toVersion)
    $changelog = ''

    # Try to read from the clone tmp dir
    if ($script:updateTmpDir) {
        $clFile = Join-Path $script:updateTmpDir 'CHANGELOG.md'
        if (Test-Path $clFile) {
            $changelog = Get-Content $clFile -Raw -Encoding UTF8
        }
    }

    # Try gh api as fallback
    if (-not $changelog -and ($null -ne $script:stepResults['gh'])) {
        try {
            $raw = & gh api "repos/${TEMPLATE_REPO}/contents/CHANGELOG.md" --jq '.content' 2>$null
            if ($raw) {
                $changelog = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($raw.Trim()))
            }
        } catch { }
    }

    if (-not $changelog) { return $null }

    # Extract entries between versions
    $lines = $changelog -split "`n"
    $capture = $false
    $result = @()
    foreach ($line in $lines) {
        if ($line -match '^\#\#\s+\[') {
            if ($capture) { break }
            if ($line -notmatch [regex]::Escape($fromVersion)) {
                $capture = $true
            }
        }
        if ($capture) { $result += $line }
    }
    if ($result.Count -eq 0) { return $null }
    return ($result -join "`n")
}

# ===================================================================
# UPDATE: FULL CLONE FOR FILE COPY
# ===================================================================

function Get-UpdateSource {
    # If we already have a sparse clone, convert it to full for managed paths
    if ($script:updateTmpDir -and (Test-Path $script:updateTmpDir)) {
        $prevEAP = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        Push-Location $script:updateTmpDir
        # Strategy 2 leaves a sparse (cone-mode) clone with only VERSION+CHANGELOG.
        # 'sparse-checkout set' in cone mode silently ignores subdirectory paths like
        # .github/agents or docs/kit. Use 'disable' instead: exits sparse mode and
        # fetches all missing blobs on-demand (works with --filter=blob:none clones).
        & git sparse-checkout disable 2>$null
        Pop-Location
        $ErrorActionPreference = $prevEAP
        return $script:updateTmpDir
    }

    # Full shallow clone
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "snf-update-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    & git clone --depth 1 $TEMPLATE_URL $tmpDir 2>$null
    $script:updateTmpDir = $tmpDir
    $ErrorActionPreference = $prevEAP
    return $tmpDir
}

# ===================================================================
# UPDATE: GIT STATUS CHECK
# ===================================================================

function Test-GitClean([string]$specDir) {
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    Push-Location $specDir

    $dirtyFiles = @()
    foreach ($managedPath in $MANAGED_PATHS) {
        $fullPath = Join-Path $specDir $managedPath
        if (Test-Path $fullPath) {
            # Exclude untracked files (??): they are not overwritten by the update
            # (only tracked modified/deleted files will be clobbered)
            $status = & git status --porcelain -- $managedPath 2>$null |
                Where-Object { $_ -notmatch '^\?\?' }
            if ($status) {
                $dirtyFiles += ($status | ForEach-Object { $_.Trim() })
            }
        }
    }

    Pop-Location
    $ErrorActionPreference = $prevEAP
    return $dirtyFiles
}

# ===================================================================
# UPDATE: APPLY
# ===================================================================

function Invoke-Update([string]$specDir, [string]$sourceDir) {
    Write-C ''
    Write-Pad "${C_BOLD}${C_WHITE}Updating SPEC Next Flow...${C_RESET}" 2
    Write-Pad "${C_DIM}$('_' * 56)${C_RESET}" 2
    Write-C ''

    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    $stats = @{ updated = 0; added = 0; errors = @(); folders = @() }

    foreach ($managedPath in $MANAGED_PATHS) {
        $src = Join-Path $sourceDir $managedPath
        $dst = Join-Path $specDir $managedPath

        if (-not (Test-Path $src)) { continue }

        $isDir = (Test-Path $src -PathType Container)

        if ($isDir) {
            $stats.folders += $managedPath
            # Copy each file individually: avoids Remove-Item -Recurse on tools/ (which
            # contains the running script and can be locked on Windows) and enables
            # per-file live output and error trapping.
            $srcFiles = Get-ChildItem $src -Recurse -File
            foreach ($srcFile in $srcFiles) {
                $relFile = $srcFile.FullName.Substring($src.Length).TrimStart('\', '/')
                $dstFile = Join-Path $dst $relFile
                $existed = Test-Path $dstFile
                $tag = if ($existed) { 'upd' } else { 'new' }
                $fileLabel = $managedPath + '/' + ($relFile -replace '\\', '/')
                Write-Pad "${C_DIM}${tag}  ${fileLabel}${C_RESET}" 4
                if (-not $DryRun) {
                    try {
                        $dstParent = Split-Path $dstFile -Parent
                        if (-not (Test-Path $dstParent)) {
                            New-Item -Path $dstParent -ItemType Directory -Force | Out-Null
                        }
                        Copy-Item $srcFile.FullName $dstFile -Force
                        if ($existed) { $stats.updated++ } else { $stats.added++ }
                    } catch {
                        Write-Pad "${C_RED}ERR  ${fileLabel}: $_${C_RESET}" 4
                        $stats.errors += $fileLabel
                    }
                }
            }
        } else {
            $existed = Test-Path $dst
            $tag = if ($existed) { 'upd' } else { 'new' }
            Write-Pad "${C_DIM}${tag}  ${managedPath}${C_RESET}" 4
            if (-not $DryRun) {
                try {
                    $parentDir = Split-Path $dst -Parent
                    if (-not (Test-Path $parentDir)) {
                        New-Item -Path $parentDir -ItemType Directory -Force | Out-Null
                    }
                    Copy-Item $src $dst -Force
                    if ($existed) { $stats.updated++ } else { $stats.added++ }
                } catch {
                    Write-Pad "${C_RED}ERR  ${managedPath}: $_${C_RESET}" 4
                    $stats.errors += $managedPath
                }
            }
        }
    }

    $ErrorActionPreference = $prevEAP
    return $stats
}

# ===================================================================
# UPDATE: CLEANUP
# ===================================================================

function Remove-UpdateTemp {
    if ($script:updateTmpDir -and (Test-Path $script:updateTmpDir)) {
        Remove-Item $script:updateTmpDir -Recurse -Force -ErrorAction SilentlyContinue
        $script:updateTmpDir = $null
    }
}

# ===================================================================
# UPDATE SUMMARY
# ===================================================================

function Show-UpdateSummary([string]$fromVersion, [string]$toVersion, $stats) {
    $hasErrors = $stats.errors.Count -gt 0
    $tc = if ($hasErrors) { $C_YELLOW } else { $C_GREEN }
    Write-C ''
    Write-C "  ${tc}${C_BOLD}+==============================================================+${C_RESET}"
    Write-C "  ${tc}|${C_RESET}  ${C_BOLD}${tc}Updated: v${fromVersion} -> v${toVersion}${C_RESET}"
    Write-C "  ${tc}+==============================================================+${C_RESET}"
    Write-C "  ${tc}|${C_RESET}                                                              ${tc}|${C_RESET}"
    Write-C "  ${tc}|${C_RESET}  ${C_BOLD}Updated areas:${C_RESET}"

    foreach ($folder in $stats.folders) {
        Write-C "  ${tc}|${C_RESET}    ${C_CYAN}*${C_RESET} ${folder}"
    }

    Write-C "  ${tc}|${C_RESET}                                                              ${tc}|${C_RESET}"
    $totLine = "  ${tc}|${C_RESET}  ${C_DIM}Total: $($stats.updated) updated, $($stats.added) added"
    if ($hasErrors) { $totLine += ", ${C_RED}$($stats.errors.Count) errors${C_RESET}" } else { $totLine += $C_RESET }
    Write-C $totLine
    if ($hasErrors) {
        Write-C "  ${tc}|${C_RESET}                                                              ${tc}|${C_RESET}"
        Write-C "  ${tc}|${C_RESET}  ${C_RED}${C_BOLD}Files that could not be updated:${C_RESET}"
        foreach ($e in $stats.errors) {
            Write-C "  ${tc}|${C_RESET}    ${C_RED}x${C_RESET} ${e}"
        }
        Write-C "  ${tc}|${C_RESET}  ${C_DIM}Run the bootstrap again or copy them manually.${C_RESET}"
    }
    Write-C "  ${tc}|${C_RESET}                                                              ${tc}|${C_RESET}"
    Write-C "  ${tc}+--------------------------------------------------------------+${C_RESET}"
    Write-C "  ${tc}|${C_RESET}                                                              ${tc}|${C_RESET}"
    Write-C "  ${tc}|${C_RESET}  ${C_YELLOW}!!${C_RESET}  ${C_BOLD}Reload VS Code to apply changes${C_RESET}"
    Write-C "  ${tc}|${C_RESET}     Ctrl+Shift+P -> ${C_CYAN}Reload Window${C_RESET}"
    Write-C "  ${tc}|${C_RESET}                                                              ${tc}|${C_RESET}"
    Write-C "  ${tc}+--------------------------------------------------------------+${C_RESET}"
    Write-C "  ${tc}|${C_RESET}                                                              ${tc}|${C_RESET}"
    Write-C "  ${tc}|${C_RESET}  ${C_BOLD}SPEC Next Flow${C_RESET} by ${C_CYAN}LKS Next${C_RESET}                                  ${tc}|${C_RESET}"
    Write-C "  ${tc}|${C_RESET}  ${C_DIM}Thank you for using SPEC Next Flow!${C_RESET}                      ${tc}|${C_RESET}"
    Write-C "  ${tc}|${C_RESET}                                                              ${tc}|${C_RESET}"
    Write-C "  ${tc}${C_BOLD}+==============================================================+${C_RESET}"
    Write-C ''
}

# ===================================================================
# UPDATE FLOW
# ===================================================================

function Invoke-UpdateFlow([string]$specDir) {
    $snfData = Read-SnfFile $specDir
    $localVersion = $snfData.version

    Write-C ''
    Write-Pad "${C_BOLD}Existing SPEC Next Flow project detected${C_RESET}" 2
    Write-Pad "${C_DIM}Installed: v${localVersion}${C_RESET}" 2
    Write-C ''
    Write-Pad "${C_DIM}Checking for updates...${C_RESET}" 2

    # Check prerequisites (minimal: just git)
    $script:stepResults = @{}
    $gitVer = Get-ToolVersion 'git' @('--version')
    if (-not $gitVer) {
        Write-Pad "${C_RED}Git is required. Aborting.${C_RESET}" 2
        exit 1
    }
    $script:stepResults['git'] = $gitVer
    $ghVer = Get-ToolVersion 'gh' @('--version')
    if ($ghVer) { $script:stepResults['gh'] = $ghVer }
    if (Test-ToolAvailable 'code') { $script:stepResults['code'] = 'available' }

    $remoteVersion = Get-RemoteVersion
    if (-not $remoteVersion) {
        Write-C ''
        Write-Pad "${C_RED}Could not check remote version. Verify internet connection and try again.${C_RESET}" 2
        exit 1
    }

    $versionComparison = Compare-SemVer $localVersion $remoteVersion
    if ($null -eq $versionComparison) {
        Write-C ''
        Write-Pad "${C_RED}Could not compare installed and remote versions. Check tools/.speckit and VERSION format.${C_RESET}" 2
        Remove-UpdateTemp
        exit 1
    }

    # --check flag: just report and exit
    if ($Check) {
        if ($versionComparison -eq 0) {
            Write-Pad "${C_GREEN}[ok] SPEC Next Flow is up to date (v${localVersion})${C_RESET}" 2
            Remove-UpdateTemp
            exit 0
        } elseif ($versionComparison -lt 0) {
            Write-Pad "${C_YELLOW}Installed version is newer than upstream: v${localVersion} -> v${remoteVersion}${C_RESET}" 2
            Remove-UpdateTemp
            exit 0
        } else {
            Write-Pad "${C_YELLOW}Update available: v${localVersion} -> v${remoteVersion}${C_RESET}" 2
            Remove-UpdateTemp
            exit 1
        }
    }

    if ($versionComparison -eq 0) {
        Write-C ''
        Write-Pad "${C_GREEN}[ok] SPEC Next Flow is up to date (v${localVersion})${C_RESET}" 2
        Write-C ''
        Write-Pad "${C_BOLD}SPEC Next Flow${C_RESET} by ${C_CYAN}LKS Next${C_RESET}" 2
        Write-Pad "${C_DIM}Thank you for using SPEC Next Flow!${C_RESET}" 2
        Write-C ''
        if (-not $Update) {
            Remove-UpdateTemp
            return
        }
        Write-Pad "${C_YELLOW}--Update flag set. Forcing re-application of v${localVersion}.${C_RESET}" 2
    } elseif ($versionComparison -lt 0) {
        Write-C ''
        Write-Pad "${C_YELLOW}Installed version is newer than upstream (v${localVersion} > v${remoteVersion}). Skipping update to avoid downgrade.${C_RESET}" 2
        Write-C ''
        Remove-UpdateTemp
        return
    } else {
        Write-C ''
        Write-Pad "${C_CYAN}New version available: v${localVersion} -> v${remoteVersion}${C_RESET}" 2
    }

    Write-C ''

    # Capture anchor row so the menu always renders at the same position
    # (prevents sub-content like changelog/file list from pushing the menu down on re-render)
    $menuAnchorRow = if ([Console]::IsOutputRedirected) { 0 } else { [Console]::CursorTop }

    # Interactive update menu
    $updateDone = $false
    while (-not $updateDone) {
        # Reset cursor to anchor: wipe any sub-content printed in the previous iteration
        if (-not [Console]::IsOutputRedirected) {
            $clearEnd = [Math]::Min([Console]::CursorTop + 2, [Console]::WindowHeight - 2)
            [Console]::SetCursorPosition(0, $menuAnchorRow)
            for ($r = $menuAnchorRow; $r -le $clearEnd; $r++) { Write-Host "${C_CLR_LN}" }
            [Console]::SetCursorPosition(0, $menuAnchorRow)
        }

        $targetLabel = if ($versionComparison -eq 0) { "Re-apply v${remoteVersion}" } else { "Update to v${remoteVersion}" }

        $menuOptions = @(
            $targetLabel,
            'View changelog',
            'View files that will change',
            'Skip update'
        )
        $menuHints = @(
            "Updates all managed files: agents, skills, prompts, instructions, docs/kit, tools, and config files. Your spec documents (docs/spec/**) and codebase will NOT be modified.",
            "Shows the changelog entries between your installed version (v${localVersion}) and the available version (v${remoteVersion}).",
            "Shows which files in your project will be overwritten by the update. Only managed SPEC Next Flow files are affected.",
            "Exit without making any changes. You can run the bootstrap again later to update."
        )

        $menuChoice = Read-InteractiveChoice -Title 'What would you like to do?' -Options $menuOptions -Hints $menuHints -Default 0

        switch ($menuChoice) {
            0 {
                # UPDATE
                # Check git status
                $dirtyFiles = Test-GitClean $specDir
                if ($dirtyFiles.Count -gt 0) {
                    Write-C ''
                    Write-Pad "${C_YELLOW}!!  You have uncommitted changes in managed files:${C_RESET}" 2
                    foreach ($f in $dirtyFiles | Select-Object -First 10) {
                        Write-Pad "${C_DIM}    ${f}${C_RESET}" 4
                    }
                    if ($dirtyFiles.Count -gt 10) {
                        Write-Pad "${C_DIM}    ... and $($dirtyFiles.Count - 10) more${C_RESET}" 4
                    }
                    Write-C ''
                    Write-Pad "The update will overwrite these files. Make sure your" 2
                    Write-Pad "Git repository is up to date so you can recover if needed." 2
                    Write-C ''

                    $confirmChoice = Read-InteractiveChoice -Title 'How do you want to proceed?' -Options @(
                        'Continue anyway (I can recover with git)',
                        'Abort (I will commit first)'
                    ) -Hints @(
                        'The update will proceed and overwrite the changed files. You can always use git checkout or git stash to recover them later.',
                        'Stops the update so you can commit or stash your changes first. Run the bootstrap again when ready.'
                    ) -Default 1

                    if ($confirmChoice -eq 1) {
                        Write-C ''
                        Write-Pad "${C_DIM}Update cancelled. Commit your changes and try again.${C_RESET}" 2
                        Remove-UpdateTemp
                        return
                    }
                } else {
                    Write-C ''
                    Write-Pad "${C_GREEN}[ok] Working tree is clean -- safe to update.${C_RESET}" 2
                }

                # Get full source
                Write-C ''
                Write-Pad "${C_DIM}Downloading update files...${C_RESET}" 2
                $sourceDir = Get-UpdateSource

                if (-not $sourceDir -or -not (Test-Path $sourceDir)) {
                    Write-Pad "${C_RED}Failed to download update source. Try again.${C_RESET}" 2
                    Remove-UpdateTemp
                    return
                }

                # Apply update
                $stats = Invoke-Update $specDir $sourceDir

                # Update .speckit
                Update-SnfFile $specDir $remoteVersion

                # Cleanup
                Remove-UpdateTemp

                # Summary
                Show-UpdateSummary $localVersion $remoteVersion $stats

                # Offer VS Code reload
                if ($null -ne $script:stepResults['code']) {
                    $reloadChoice = Read-InteractiveChoice -Title 'VS Code needs to reload to apply agent/skill changes.' -Options @(
                        'Reload VS Code now (reopens workspace)',
                        'I will reload manually (Ctrl+Shift+P -> Reload Window)'
                    ) -Hints @(
                        'Opens the workspace file which will trigger VS Code to reload and pick up the updated agents, skills, and instructions.',
                        'You will need to manually reload VS Code by pressing Ctrl+Shift+P and typing "Reload Window" to apply the changes.'
                    ) -Default 0

                    if ($reloadChoice -eq 0 -and -not $DryRun) {
                        # Find the workspace file
                        $wsFiles = Get-ChildItem (Split-Path $specDir -Parent) -Filter '*.code-workspace' -File 2>$null
                        if ($wsFiles) {
                            & code $wsFiles[0].FullName --reuse-window 2>&1 | Out-Null
                        }
                    }
                }

                $updateDone = $true
            }
            1 {
                # VIEW CHANGELOG
                Write-C ''
                $clContent = Get-RemoteChangelog $localVersion $remoteVersion
                if ($clContent) {
                    Write-C "  ${C_CYAN}+--- Changelog: v${localVersion} -> v${remoteVersion} ---+${C_RESET}"
                    foreach ($line in ($clContent -split "`n")) {
                        Write-C "  ${C_DIM}|${C_RESET}  ${line}"
                    }
                    Write-C "  ${C_CYAN}+$('-' * 50)+${C_RESET}"
                } else {
                    Write-Pad "${C_DIM}No changelog available. Check the GitHub releases page for details.${C_RESET}" 2
                }
                Read-Continue
                Write-C ''
            }
            2 {
                # VIEW FILES THAT WILL CHANGE
                Write-C ''
                Write-C "  ${C_CYAN}+--- Files managed by SPEC Next Flow ---+${C_RESET}"
                foreach ($mp in $MANAGED_PATHS) {
                    $fullPath = Join-Path $specDir $mp
                    if (Test-Path $fullPath -PathType Container) {
                        $fileCount = (Get-ChildItem $fullPath -Recurse -File -ErrorAction SilentlyContinue).Count
                        Write-C "  ${C_DIM}|${C_RESET}  ${C_CYAN}${mp}/${C_RESET}  ${C_DIM}(${fileCount} files)${C_RESET}"
                    } elseif (Test-Path $fullPath) {
                        Write-C "  ${C_DIM}|${C_RESET}  ${mp}"
                    } else {
                        Write-C "  ${C_DIM}|${C_RESET}  ${C_GREEN}+ ${mp}${C_RESET}  ${C_DIM}(new)${C_RESET}"
                    }
                }
                Write-C "  ${C_CYAN}+$('-' * 35)+${C_RESET}"
                Write-C ''
                Write-Pad "${C_DIM}These paths will be overwritten. docs/spec/** is NOT affected.${C_RESET}" 2
                Read-Continue
                Write-C ''
            }
            3 {
                # SKIP
                Write-C ''
                Write-Pad "${C_DIM}Update skipped. Run bootstrap again when ready.${C_RESET}" 2
                Write-C ''
                Remove-UpdateTemp
                $updateDone = $true
            }
        }
    }
}

# ===================================================================
# MODE DETECTION
# ===================================================================

function Find-RunMode {
    # Check if tools/.speckit exists relative to the script location.
    # $PSCommandPath is empty when running via iex; fall back to cwd.
    if ($PSCommandPath) {
        $scriptDir = Split-Path $PSCommandPath -Parent
        $specDir   = Split-Path $scriptDir -Parent
    } else {
        $specDir = (Get-Location).Path
    }
    $snfPath = Join-Path $specDir $SPECKIT_FILE

    if (Test-Path $snfPath) {
        $script:runMode = 'update'
        return $specDir
    }

    # No .speckit found -> install mode
    $script:runMode = 'install'
    return $null
}

# ===================================================================
# MAIN
# ===================================================================

function Main {
    $script:useTui = Test-TuiSupport
    $script:updateTmpDir = $null

    if ($DryRun) {
        Write-C "${C_YELLOW}[DRY RUN] No files will be created or modified.${C_RESET}"
        Write-C ''
    }

    Show-Header

    $specDir = Find-RunMode

    if ($script:runMode -eq 'update') {
        Invoke-UpdateFlow $specDir
    } else {
        Test-Prerequisites
        $wizardStep = 1
        while ($wizardStep -le 5) {
            switch ($wizardStep) {
                1 {
                    $script:currentStep = 1
                    $r = Get-ProjectConfig
                    if ($r -eq 'back') { $wizardStep = 1 } else { $wizardStep = 2 }
                }
                2 {
                    $script:currentStep = 2
                    $r = Get-SpecConfig
                    if ($r -eq 'back') { $wizardStep = 1 } else { $wizardStep = 3 }
                }
                3 {
                    $script:currentStep = 3
                    $r = Get-CodebaseConfig
                    if ($r -eq 'back') { $wizardStep = 2 } else { $wizardStep = 4 }
                }
                4 {
                    $script:currentStep = 4
                    $r = Get-ExtrasConfig
                    if ($r -eq 'back') { $wizardStep = 3 } else { $wizardStep = 5 }
                }
                5 {
                    $script:currentStep = 5
                    $r = Show-ConfirmationSummary
                    if ($r -eq 'back') { $wizardStep = 4 }
                    elseif ($r -eq 'exit') {
                        Write-C ''
                        Write-Pad "${C_DIM}Exited without changes.${C_RESET}" 2
                        Write-C ''
                        return
                    }
                    else { $wizardStep = 6 }
                }
            }
        }
        Invoke-Setup
    }
}

try {
    Main
} catch {
    Write-C ''
    Write-Pad "${C_RED}Bootstrap failed: $($_.Exception.Message)${C_RESET}" 2
    Write-C ''
    exit 1
}
} @args
