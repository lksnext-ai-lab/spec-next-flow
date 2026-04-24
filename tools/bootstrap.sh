#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  SPEC Next Flow — Workspace Bootstrap & Update (Unix)
#
#  First run  : wizard that creates the spec project from the
#               GitHub template, links (or creates) a codebase
#               project, generates the VS Code .code-workspace
#               file, and optionally installs Python/mkdocs deps.
#  Subsequent : detects the existing SPEC Next Flow installation
#               via tools/.speckit, checks for upstream updates,
#               and offers an interactive update flow.
#
#  Requirements: bash 4+, git.
#  Optional: gh (GitHub CLI), python3, code (VS Code CLI).
# ═══════════════════════════════════════════════════════════════
set -euo pipefail

TEMPLATE_REPO="lksnext-ai-lab/spec-next-flow"
TEMPLATE_URL="https://github.com/$TEMPLATE_REPO.git"
SCRIPT_VERSION="3.1.0" # x-release-please-version

SPECKIT_FILE="tools/.speckit"

MANAGED_PATHS=(
    ".github/agents"
    ".github/instructions"
    ".github/prompts"
    ".github/skills"
    ".github/workflows"
    ".github/copilot-instructions.md"
    ".github/CODEOWNERS"
    ".github/PULL_REQUEST_TEMPLATE.md"
    "docs/kit"
    "tools"
    "VERSION"
    "mkdocs.yml"
    "CONTRIBUTING.md"
    "DCO.txt"
    "LICENSE"
    "NOTICE"
    "TRADEMARKS.md"
)

# ── Flags ──────────────────────────────────────────────────
WORKSPACE_ONLY=false
NO_VENV=false
NO_OPEN=false
YES=false
DRY_RUN=false
CHECK=false
UPDATE=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --workspace-only) WORKSPACE_ONLY=true ;;
        --no-venv)        NO_VENV=true ;;
        --no-open)        NO_OPEN=true ;;
        --yes)            YES=true ;;
        --dry-run)        DRY_RUN=true ;;
        --check)          CHECK=true ;;
        --update)         UPDATE=true ;;
        -h|--help)
            echo "Usage: bootstrap.sh [--workspace-only] [--no-venv] [--no-open] [--yes] [--dry-run] [--check] [--update]"
            exit 0
            ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
    shift
done

# ── TUI geometry ──────────────────────────────────────────
HEADER_HEIGHT=11
STEP_AREA_HEIGHT=14
PROGRESS_HEIGHT=0
STEP_AREA_TOP=$HEADER_HEIGHT
PROGRESS_TOP=$(( HEADER_HEIGHT + STEP_AREA_HEIGHT ))

# ── Colors ────────────────────────────────────────────────
C_RESET='\033[0m'
C_BOLD='\033[1m'
C_DIM='\033[2m'
C_GREEN='\033[32m'
C_YELLOW='\033[33m'
C_CYAN='\033[38;5;208m'  # LKS brand orange
C_RED='\033[31m'
C_BLUE='\033[34m'
C_WHITE='\033[97m'
C_HIDE='\033[?25l'
C_SHOW='\033[?25h'

# ── State ─────────────────────────────────────────────────
USE_TUI=false
UI_BACKEND="stream"
UI_CAPTURE_SAFE=false
CURRENT_STEP=0
TOTAL_STEPS=6

HAS_GIT="" ; HAS_CODE="" ; HAS_GH="" ; HAS_PYTHON=""

PROJECT_NAME="" ; SPEC_NAME="" ; BASE_DIR=""
SPEC_MODE="" ; SPEC_ORG="" ; SPEC_VIS="" ; SPEC_PATH=""
CB_MODE="" ; CB_NAME="" ; CB_PATH="" ; CB_URL=""
INSTALL_VENV=false ; INSTALL_EXT=false ; OPEN_VSCODE=false
CREATE_BASE_DIR=false
STEP_RESULT=""
RUN_MODE="install"
HEADER_ANIMATED=false
UPDATE_TMP_DIR=""

# Update stats (global for summary)
UPDATED_COUNT=0
ADDED_COUNT=0
UPDATED_FOLDERS=()
CHOICE_CONTEXT_LINES=()

STEP_LABELS=("Prerequisites" "Project" "Spec repo" "Codebase" "Extras" "Confirm")

# ═══════════════════════════════════════════════════════════════
# TUI HELPERS
# ═══════════════════════════════════════════════════════════════

ui_detect_backend() {
    if [[ "${TERM_PROGRAM:-}" == "vscode" && -n "${MSYSTEM:-}" ]]; then
        if ui_probe_anchored_body; then
            echo "anchored_body"
        else
            echo "fullscreen_redraw"
        fi
        return
    fi
    [[ -t 0 ]] && [[ -t 1 ]] || { echo "stream"; return; }
    local rows
    rows=$(tput lines 2>/dev/null || echo 0)
    local min=$(( HEADER_HEIGHT + STEP_AREA_HEIGHT + PROGRESS_HEIGHT + 2 ))
    [[ $rows -ge $min ]] && echo "full_tui" || echo "stream"
}

ui_is_full_tui() {
    [[ "$UI_BACKEND" == "full_tui" ]]
}

ui_is_fullscreen_redraw() {
    [[ "$UI_BACKEND" == "fullscreen_redraw" ]]
}

ui_is_anchored_body() {
    [[ "$UI_BACKEND" == "anchored_body" ]]
}

ui_is_stream() {
    [[ "$UI_BACKEND" == "stream" ]]
}

ui_supports_prompt_screen() {
    ui_is_full_tui || ui_is_fullscreen_redraw || ui_is_anchored_body
}

ui_uses_line_input() {
    ui_is_fullscreen_redraw || ui_is_anchored_body
}

ui_probe_anchored_body() {
    [[ -t 0 ]] && [[ -t 1 ]] || return 1
    ui_can_write_tty || return 1
    tput cup 0 0 >/dev/null 2>&1 || return 1

    local old_settings response="" ch=""
    old_settings=$(stty -g </dev/tty 2>/dev/null) || return 1
    stty raw -echo min 0 </dev/tty
    printf '\033[6n' >/dev/tty

    local _
    for _ in 1 2 3 4 5; do
        if IFS= read -rsn1 -t 0.1 ch </dev/tty; then
            response+="$ch"
            [[ "$ch" == "R" ]] && break
        fi
    done
    stty "$old_settings" </dev/tty

    [[ "$response" =~ $'\e'\[[0-9]+\;[0-9]+R ]]
}

cursor_at() {
    if ui_is_full_tui || ui_is_anchored_body; then
        if [[ "${UI_CAPTURE_SAFE}" == true ]] && ui_can_write_tty; then
            tput cup "$1" "${2:-0}" >/dev/tty 2>/dev/null || ui_printf '\033[%d;%dH' "$(( $1 + 1 ))" "$(( ${2:-0} + 1 ))"
        else
            tput cup "$1" "${2:-0}" 2>/dev/null || printf '\033[%d;%dH' "$(( $1 + 1 ))" "$(( ${2:-0} + 1 ))"
        fi
    fi
}

clear_step_area() {
    if ui_is_fullscreen_redraw; then
        if [[ "${UI_CAPTURE_SAFE}" == true ]] && ui_can_write_tty; then
            clear >/dev/tty
            show_header >/dev/tty
        else
            clear
            show_header
        fi
        return
    fi
    if ui_is_stream; then
        return
    fi
    if $HEADER_ANIMATED || ui_is_anchored_body; then
        cursor_at "$STEP_AREA_TOP" 0
        for (( i=0; i<STEP_AREA_HEIGHT; i++ )); do
            ui_printf '\033[K\n'
        done
        cursor_at "$STEP_AREA_TOP" 0
        return
    fi
    cursor_at "$STEP_AREA_TOP" 0
    for (( i=0; i<STEP_AREA_HEIGHT; i++ )); do
        ui_printf '\033[K\n'
    done
    cursor_at "$STEP_AREA_TOP" 0
}

w_line() {
    local text="$1" color="${2:-}"
    if [[ -n "$color" ]]; then
        printf "${color}%s${C_RESET}\n" "$text"
    else
        echo "$text"
    fi
}

w_pad() {
    local text="$1" indent="${2:-2}" color="${3:-}"
    local pad
    pad=$(printf '%*s' "$indent" '')
    w_line "${pad}${text}" "$color"
}

ui_can_write_tty() {
    [[ -e /dev/tty ]] && [[ -w /dev/tty ]]
}

ui_printf() {
    if [[ "${UI_CAPTURE_SAFE}" == true ]] && ui_can_write_tty; then
        printf "$@" >/dev/tty
    else
        printf "$@"
    fi
}

ui_newline() {
    ui_printf '\n'
}

ui_line() {
    local text="$1" color="${2:-}"
    if [[ -n "$color" ]]; then
        ui_printf "${color}%s${C_RESET}\n" "$text"
    else
        ui_printf '%s\n' "$text"
    fi
}

ui_pad() {
    local text="$1" indent="${2:-2}" color="${3:-}"
    local pad
    pad=$(printf '%*s' "$indent" '')
    ui_line "${pad}${text}" "$color"
}

# ═══════════════════════════════════════════════════════════════
# HEADER
# ═══════════════════════════════════════════════════════════════

pad_right_chars() {
    local text="$1" width="$2"
    local pad_count=$(( width - ${#text} ))
    (( pad_count < 0 )) && pad_count=0
    printf '%s%*s' "$text" "$pad_count" ''
}

get_header_lines() {
    local content_width=76
    local version_text="v${SCRIPT_VERSION}"
    local byline_text='by LKS Next'
    local top_line='   ▄▀▀▀▀ █▀▀▀▄ █▀▀▀▀ ▄▀▀▀▀     █▄  █ █▀▀▀▀ ▀▄ ▄▀ ▀▀█▀▀'
    local mid_top=' ▀▀▀▄═█▀▀▀══█▀▀▀══█═════════█═▀▄█═█▀▀▀════█═════█'
    local mid_bottom=' ▄▄▄▄▀ █     █▄▄▄▄ ▀▄▄▄▄     █   █ █▄▄▄▄ ▄▀ ▀▄   █'
    local flow1='                    ███████╗██╗      ██████╗ ██╗    ██╗'
    local flow2='                    ██╔════╝██║     ██╔═══██╗██║    ██║'
    local flow3='                    █████╗  ██║     ██║   ██║██║ █╗ ██║'
    local flow4_base='                    ██╔══╝  ██║     ██║   ██║██║███╗██║'
    local flow5_base='                    ██║     ███████╗╚██████╔╝╚███╔███╔╝'

    local fill version_gap byline_gap mid_bottom_gap bottom_fill
    local fill_count=$(( 74 - ${#mid_top} ))
    local mid_bottom_gap_count=$(( content_width - ${#mid_bottom} ))
    local version_gap_count=$(( content_width - ${#flow4_base} - ${#version_text} ))
    local byline_gap_count=$(( content_width - ${#flow5_base} - ${#byline_text} ))
    (( fill_count < 0 )) && fill_count=0
    (( mid_bottom_gap_count < 0 )) && mid_bottom_gap_count=0
    (( version_gap_count < 0 )) && version_gap_count=0
    (( byline_gap_count < 0 )) && byline_gap_count=0

    printf -v fill '%*s' "$fill_count" ''
    fill=${fill// /═}
    printf -v mid_bottom_gap '%*s' "$mid_bottom_gap_count" ''
    printf -v version_gap '%*s' "$version_gap_count" ''
    printf -v byline_gap '%*s' "$byline_gap_count" ''
    printf -v bottom_fill '%*s' "$content_width" ''
    bottom_fill=${bottom_fill// /═}

    printf '%s\n' \
        "$top_line" \
        "╔══${mid_top}${fill}╗" \
        "║${mid_bottom}${mid_bottom_gap}║" \
        "║$(pad_right_chars '' "$content_width")║" \
        "║$(pad_right_chars "$flow1" "$content_width")║" \
        "║$(pad_right_chars "$flow2" "$content_width")║" \
        "║$(pad_right_chars "$flow3" "$content_width")║" \
        "║${flow4_base}${version_gap}${version_text}║" \
        "║${flow5_base}${byline_gap}${byline_text}║" \
        "╚${bottom_fill}╝"
}

render_flow_inner() {
    local inner="$1"
    local out="" char=""

    for (( i=0; i<${#inner}; i++ )); do
        char="${inner:i:1}"
        case "$char" in
            ' ')
                out+=" "
                ;;
            '█')
                out+="${C_BOLD}${C_WHITE}${char}${C_RESET}"
                ;;
            '╔'|'╗'|'╚'|'╝'|'║'|'═')
                out+="${C_BOLD}${C_CYAN}${char}${C_RESET}"
                ;;
            *)
                out+="${C_BOLD}${C_WHITE}${char}${C_RESET}"
                ;;
        esac
    done

    printf '%b' "$out"
}

render_flow_shadow_inner() {
    local inner="$1"
    local out="" char=""

    for (( i=0; i<${#inner}; i++ )); do
        char="${inner:i:1}"
        if [[ "$char" == ' ' ]]; then
            out+=" "
        else
            out+="${C_BOLD}${C_CYAN}${char}${C_RESET}"
        fi
    done

    printf '%b' "$out"
}

render_header_line() {
    local idx="$1" line="$2"
    if (( idx == 0 )); then
        printf "${C_BOLD}${C_CYAN}%s${C_RESET}" "$line"
        return
    fi
    if (( idx == 9 )); then
        printf "${C_BOLD}${C_CYAN}%s${C_RESET}" "$line"
        return
    fi

    local inner="${line:1:${#line}-2}"
    if (( idx == 1 || idx == 2 )); then
        printf "${C_CYAN}%s${C_RESET}${C_BOLD}${C_CYAN}%s${C_RESET}${C_CYAN}%s${C_RESET}" "${line:0:1}" "$inner" "${line: -1}"
        return
    fi
    if (( idx >= 4 && idx <= 8 )); then
        printf "${C_CYAN}%s${C_RESET}%s${C_CYAN}%s${C_RESET}" "${line:0:1}" "$(render_flow_inner "$inner")" "${line: -1}"
        return
    fi

    printf "${C_CYAN}%s${C_RESET}${C_BOLD}${C_WHITE}%s${C_RESET}${C_CYAN}%s${C_RESET}" "${line:0:1}" "$inner" "${line: -1}"
}

render_shadow_header_line() {
    local idx="$1" line="$2"
    if (( idx == 0 || idx == 9 )); then
        printf "${C_BOLD}${C_CYAN}%s${C_RESET}" "$line"
        return
    fi

    local inner="${line:1:${#line}-2}"
    if (( idx == 1 || idx == 2 )); then
        printf "${C_CYAN}%s${C_RESET}${C_BOLD}${C_CYAN}%s${C_RESET}${C_CYAN}%s${C_RESET}" "${line:0:1}" "$inner" "${line: -1}"
        return
    fi
    if (( idx >= 4 && idx <= 8 )); then
        printf "${C_CYAN}%s${C_RESET}%s${C_CYAN}%s${C_RESET}" "${line:0:1}" "$(render_flow_shadow_inner "$inner")" "${line: -1}"
        return
    fi

    printf "${C_CYAN}%s${C_RESET}%s${C_CYAN}%s${C_RESET}" "${line:0:1}" "$inner" "${line: -1}"
}

render_animated_header_char() {
    local line="$1" idx="$2" position="$3" shadow_only="$4" blank_only="$5"
    local char="${line:position:1}"

    if [[ "$char" == ' ' ]]; then
        printf ' '
        return
    fi
    if [[ "$blank_only" == true ]]; then
        printf ' '
        return
    fi

    if (( idx == 0 || idx == 9 )); then
        printf "${C_BOLD}${C_CYAN}%s${C_RESET}" "$char"
        return
    fi
    if (( idx == 1 || idx == 2 )); then
        printf "${C_BOLD}${C_CYAN}%s${C_RESET}" "$char"
        return
    fi

    if (( position == 0 || position == ${#line} - 1 )); then
        printf "${C_CYAN}%s${C_RESET}" "$char"
        return
    fi

    if (( idx >= 4 && idx <= 8 )); then
        if [[ "$shadow_only" == true ]]; then
            printf "${C_BOLD}${C_CYAN}%s${C_RESET}" "$char"
            return
        fi
        case "$char" in
            '╔'|'╗'|'╚'|'╝'|'║'|'═')
                printf "${C_BOLD}${C_CYAN}%s${C_RESET}" "$char"
                ;;
            *)
                printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$char"
                ;;
        esac
        return
    fi

    printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$char"
}

render_wipe_header_line() {
    local line="$1" idx="$2" visible_width="$3" shadow_only="$4"
    local out=""

    for (( position=0; position<${#line}; position++ )); do
        if (( position < visible_width )); then
            out+="$(render_animated_header_char "$line" "$idx" "$position" "$shadow_only" false)"
        else
            out+="$(render_animated_header_char "$line" "$idx" "$position" "$shadow_only" true)"
        fi
    done

    printf '%s' "$out"
}

set_flow_header_state() {
    local lit="$1"

    for r in 4 5 6 7 8; do
        tput cup "$r" 0
        if [[ "$lit" == true ]]; then
            render_header_line "$r" "${lines[$r]}"
        else
            render_shadow_header_line "$r" "${lines[$r]}"
        fi
    done
}

show_boot_animation() {
    printf "${C_HIDE}"
    clear

    local -a lines=()
    while IFS= read -r line; do
        lines+=("$line")
    done < <(get_header_lines)

    local max_width=0
    for (( r=0; r<${#lines[@]}; r++ )); do
        tput cup "$r" 0
        printf '%*s' "${#lines[$r]}" ''
        (( ${#lines[$r]} > max_width )) && max_width=${#lines[$r]}
    done

    local visible_width=0 shadow_only=false
    for (( sweep=-16; sweep<=max_width+18; sweep+=4 )); do
        for (( r=0; r<${#lines[@]}; r++ )); do
            visible_width=$(( sweep - (r * 2) ))
            (( visible_width < 0 )) && visible_width=0
            (( visible_width > ${#lines[$r]} )) && visible_width=${#lines[$r]}
            if (( r >= 4 && r <= 8 )); then shadow_only=true; else shadow_only=false; fi

            tput cup "$r" 0
            render_wipe_header_line "${lines[$r]}" "$r" "$visible_width" "$shadow_only"
        done
        sleep 0.018
    done

    set_flow_header_state false
    sleep 0.055
    set_flow_header_state true
    sleep 0.065
    set_flow_header_state false
    sleep 0.035
    set_flow_header_state true
    sleep 0.09
    set_flow_header_state false
    sleep 0.028
    set_flow_header_state true
    sleep 0.07
    set_flow_header_state false
    sleep 0.022
    set_flow_header_state true

    for (( r=0; r<${#lines[@]}; r++ )); do
        tput cup "$r" 0
        render_header_line "$r" "${lines[$r]}"
    done

    sleep 0.16

    # Move cursor past the frame
    tput cup "${#lines[@]}" 0
    printf "${C_SHOW}"
}

show_header() {
    # Animated intro only on first display when TUI is active
    if ! $HEADER_ANIMATED && ui_is_full_tui; then
        HEADER_ANIMATED=true
        show_boot_animation
        # Animation already drew the full header — pad to fixed height
        local header_lines=10
        for (( i=header_lines; i<HEADER_HEIGHT; i++ )); do echo ''; done
        return
    fi
    ui_is_full_tui && clear

    local -a lines=()
    while IFS= read -r line; do
        lines+=("$line")
    done < <(get_header_lines)

    for (( r=0; r<${#lines[@]}; r++ )); do
        render_header_line "$r" "${lines[$r]}"
        printf '\n'
    done

    # Pad header to fixed height
    local header_lines=${#lines[@]}
    for (( i=header_lines; i<HEADER_HEIGHT; i++ )); do echo ''; done
    HEADER_ANIMATED=true
}

# ═══════════════════════════════════════════════════════════════
# PROGRESS BAR
# ═══════════════════════════════════════════════════════════════

get_progress_divider() {
    local pct=$(( CURRENT_STEP * 100 / TOTAL_STEPS ))
    local left="Step ${CURRENT_STEP}/${TOTAL_STEPS} "
    local right=" ${pct}%"
    local bar_width=$(( 62 - ${#left} - ${#right} ))
    (( bar_width < 4 )) && bar_width=4
    local filled=$(( CURRENT_STEP * bar_width / TOTAL_STEPS ))
    local bar=""
    for (( i=0; i<filled; i++ )); do bar+="━"; done
    for (( i=0; i<bar_width - filled; i++ )); do bar+="○"; done
    printf "${C_DIM}%s${C_RESET}${C_CYAN}%s${C_RESET}${C_DIM}%s${C_RESET}" "$left" "$bar" "$right"
}

show_progress_bar() { :; }

# ═══════════════════════════════════════════════════════════════
# STEP DISPLAY
# ═══════════════════════════════════════════════════════════════

show_step_header() {
    local title="$1"
    clear_step_area
    ui_newline
    ui_pad "$(printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$title")"
    ui_pad "$(get_progress_divider)"
    ui_newline
}

render_choice_screen() {
    local title="$1"

    if [[ "$RUN_MODE" == "install" ]]; then
        show_step_header "$title"
        return
    fi

    clear_step_area
    ui_newline
    ui_pad "$(printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$title")"
    for line in "${CHOICE_CONTEXT_LINES[@]}"; do
        [[ -n "$line" ]] && ui_pad "$line"
    done
    ui_newline
}

render_log_screen() {
    local title="$1"
    shift

    clear_step_area
    ui_newline
    ui_pad "$(printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$title")"
    ui_newline
    for line in "$@"; do
        [[ -n "$line" ]] && ui_pad "$line"
    done
}

# ═══════════════════════════════════════════════════════════════
# INPUT HELPERS
# ═══════════════════════════════════════════════════════════════

# Atomically paints the entire step area for a text/yesno question.
# Clears the region, renders header + summaries + label + input prompt +
# footer, then positions cursor on the input line.
# Usage: render_step_content step_title label input_prefix hint footer error_msg summary1 summary2 ...
render_step_content() {
    local step_title="$1" label="$2" input_prefix="$3" hint="$4" footer="$5" error_msg="$6"
    shift 6
    local summaries=("$@")

    clear_step_area

    # Row 0-1: step header + divider
    ui_pad "$(printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$step_title")"
    ui_pad "$(get_progress_divider)"
    ui_newline
    # Summary lines
    for line in "${summaries[@]}"; do
        [[ -n "$line" ]] && ui_pad "$line"
    done

    if ui_is_fullscreen_redraw || ui_is_anchored_body; then
        if [[ -n "$error_msg" ]]; then
            ui_pad "$(printf "${C_RED}%s${C_RESET}" "$error_msg")"
        else
            ui_newline
        fi
        [[ -n "$footer" ]] && ui_pad "$(printf "${C_DIM}%s${C_RESET}" "$footer")"
        if [[ -n "$label" ]] && [[ -n "$input_prefix" ]]; then
            ui_printf "  ${C_BOLD}${C_WHITE}%s${C_RESET}  %b" "$label" "$input_prefix"
        elif [[ -n "$label" ]]; then
            ui_pad "$(printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$label")"
        elif [[ -n "$input_prefix" ]]; then
            ui_printf '  %b' "$input_prefix"
        fi
        return
    fi

    # Label + input on the same line
    if [[ -n "$label" ]] && [[ -n "$input_prefix" ]]; then
        ui_printf "  ${C_BOLD}${C_WHITE}%s${C_RESET}  %b" "$label" "$input_prefix"
        ui_printf '\033[s'
        ui_newline
    elif [[ -n "$label" ]]; then
        ui_pad "$(printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$label")"
    elif [[ -n "$input_prefix" ]]; then
        ui_printf '  %b' "$input_prefix"
        ui_printf '\033[s'
        ui_newline
    fi

    # Error or blank
    if [[ -n "$error_msg" ]]; then
        ui_pad "$(printf "${C_RED}%s${C_RESET}" "$error_msg")"
    else
        ui_newline
    fi

    # Footer
    [[ -n "$footer" ]] && ui_pad "$(printf "${C_DIM}%s${C_RESET}" "$footer")"

    # Progress bar
    show_progress_bar

    # Restore cursor to input line
    ui_printf '\033[u'
}

# Shared ReadKey loop for text input. Returns the typed string on stdout.
# Exit code 2 = ESC pressed (when allow_back=true).
# Usage: result=$(read_text_key [allow_back])
read_text_key() {
    local allow_back="${1:-false}"
    local buffer="" old_settings
    old_settings=$(stty -g </dev/tty)
    stty raw -echo </dev/tty
    while true; do
        local ch
        IFS= read -rsn1 ch </dev/tty
        case "$ch" in
            $'\x1b')
                local seq=""
                IFS= read -rsn4 -t 0.05 seq </dev/tty || true
                if [[ -z "$seq" ]] && [[ "$allow_back" == "true" ]]; then
                    stty "$old_settings" </dev/tty
                    printf '\n' >/dev/tty
                    return 2
                fi
                ;;
            $'\x7f'|$'\b')
                if [[ ${#buffer} -gt 0 ]]; then
                    buffer="${buffer%?}"
                    printf '\b \b' >/dev/tty
                fi
                ;;
            $'\r'|$'\n')
                stty "$old_settings" </dev/tty
                printf '\n' >/dev/tty
                local trimmed="${buffer## }"
                trimmed="${trimmed%% }"
                printf '%s\n' "$trimmed"
                return 0
                ;;
            $'\x03')
                stty "$old_settings" </dev/tty
                printf '\n' >/dev/tty
                exit 130
                ;;
            *)
                [[ -n "$ch" ]] && buffer+="$ch" && printf '%s' "$ch" >/dev/tty
                ;;
        esac
    done
}

read_text_line() {
    local allow_back="${1:-false}"
    local value=""

    IFS= read -r value </dev/tty
    if [[ "$allow_back" == "true" ]] && [[ "$value" == $'\x1b' ]]; then
        return 2
    fi

    value="${value## }"
    value="${value%% }"
    printf '%s\n' "$value"
    return 0
}

# read_value prompt [default] [required] [allow_back] [step_title] [hint] [footer] [summaries...]
read_value() {
    local prompt="$1" default="${2:-}" required="${3:-false}" allow_back="${4:-false}"
    local step_title="${5:-}" hint="${6:-}" footer="${7:-}"
    shift 7 2>/dev/null || true
    local summaries=("$@")

    if $YES && [[ -n "$default" ]]; then
        printf '%s\n' "$default"
        return 0
    fi

    local display_default=""
    [[ -n "$default" ]] && display_default=" $(printf "${C_DIM}[%s]${C_RESET}" "$default")"
    if [[ -n "$step_title" ]] && [[ -t 0 ]] && ui_supports_prompt_screen; then
        # === Anchored layout: full step-area repaint ===
        local input_prefix
        input_prefix="$(printf "${C_CYAN}▸${C_RESET}%b: " "$display_default")"
        local error_msg=""
        while true; do
            UI_CAPTURE_SAFE=true render_step_content "$step_title" "$prompt" "$input_prefix" "$hint" "$footer" "$error_msg" "${summaries[@]}"

            local _rc=0
            local raw
            if ui_uses_line_input; then
                raw=$(read_text_line "$allow_back") || _rc=$?
            else
                raw=$(read_text_key "$allow_back") || _rc=$?
            fi
            if [[ $_rc -eq 2 ]]; then return 2; fi

            if [[ -z "$raw" ]]; then
                if [[ -n "$default" ]]; then printf '%s\n' "$default"; return 0; fi
                if [[ "$required" == "true" ]]; then error_msg="Value required."; continue; fi
                return 0
            fi
            printf '%s\n' "$raw"
            return 0
        done
    elif [[ "$allow_back" == "true" ]] && [[ -t 0 ]]; then
        # === Simple inline with ESC support ===
        printf "  ${C_CYAN}▸${C_RESET} %b%b: " "$prompt" "$display_default" >/dev/tty
        local _rc=0
        local raw
        raw=$(read_text_key true) || _rc=$?
        if [[ $_rc -eq 2 ]]; then return 2; fi
        if [[ -z "$raw" ]]; then
            if [[ -n "$default" ]]; then printf '%s\n' "$default"; return 0; fi
            if [[ "$required" == "true" ]]; then
                UI_CAPTURE_SAFE=true ui_pad "Value required." 2 "$C_RED"
                read_value "$prompt" "$default" "$required" "$allow_back" "$step_title" "$hint" "$footer" "${summaries[@]}"
                return $?
            fi
            return 0
        fi
        printf '%s\n' "$raw"
        return 0
    else
        # === Simplest: read from stdin ===
        printf "  ${C_CYAN}▸${C_RESET} %b%b: " "$prompt" "$display_default" >/dev/tty
        local val
        read -r val </dev/tty
        val="${val## }" ; val="${val%% }"
        if [[ -z "$val" ]]; then
            if [[ -n "$default" ]]; then echo "$default"; return; fi
            if [[ "$required" == "true" ]]; then
                UI_CAPTURE_SAFE=true ui_pad "Value required." 2 "$C_RED"
                read_value "$prompt" "$default" "$required" "$allow_back" "$step_title" "$hint" "$footer" "${summaries[@]}"
                return
            fi
            echo ''
        else
            echo "$val"
        fi
    fi
}

# read_yesno prompt [default] [allow_back] [step_title] [hint] [footer] [summaries...]
read_yesno() {
    local prompt="$1" default="${2:-true}" allow_back="${3:-false}"
    local step_title="${4:-}" hint="${5:-}" footer="${6:-}"
    shift 6 2>/dev/null || true
    local summaries=("$@")

    if $YES; then
        [[ "$default" == "true" ]] && return 0 || return 1
    fi

    local yn_hint
    [[ "$default" == "true" ]] && yn_hint="Y/n" || yn_hint="y/N"
    if [[ -n "$step_title" ]] && [[ -t 0 ]] && [[ -t 1 ]] && ui_supports_prompt_screen; then
        # === Anchored layout: full step-area repaint ===
        local input_prefix
        input_prefix="$(printf "${C_CYAN}▸${C_RESET} ${C_DIM}[%s]${C_RESET}: " "$yn_hint")"
        UI_CAPTURE_SAFE=true render_step_content "$step_title" "$prompt" "$input_prefix" "$hint" "$footer" "" "${summaries[@]}"
    elif [[ "$allow_back" == "true" ]]; then
        printf "  ${C_CYAN}▸${C_RESET} %s ${C_DIM}[%s]${C_RESET}: " "$prompt" "$yn_hint"
    else
        printf "  ${C_CYAN}▸${C_RESET} %s ${C_DIM}[%s]${C_RESET}: " "$prompt" "$yn_hint"
    fi

    if [[ "$allow_back" == "true" ]] && [[ -t 0 ]] && [[ -t 1 ]]; then
        while true; do
            local char
            IFS= read -rsn1 char </dev/tty
            case "$char" in
                $'\x1b')
                    local seq
                    read -rsn2 -t 0.1 seq </dev/tty || true
                    if [[ -z "$seq" ]]; then
                        echo ''
                        return 2
                    fi
                    ;;
                [yYsS])
                    printf "%s\n" "$char"
                    return 0
                    ;;
                [nN])
                    printf "%s\n" "$char"
                    return 1
                    ;;
                '')
                    echo ''
                    [[ "$default" == "true" ]] && return 0 || return 1
                    ;;
            esac
        done
    else
        local val
        read -r val </dev/tty
        if [[ -z "$val" ]]; then
            [[ "$default" == "true" ]] && return 0 || return 1
        fi
        [[ "$val" =~ ^[yYsS] ]] && return 0 || return 1
    fi
}

read_continue() {
    $YES && return 0

    echo ''
    printf "  ${C_DIM}%s${C_RESET}\n" "Enter  Continue" >/dev/tty
    read -r _ </dev/tty
}

# ═══════════════════════════════════════════════════════════════
# INTERACTIVE SELECTOR (arrow keys + context hints)
# ═══════════════════════════════════════════════════════════════

# Usage: read_interactive_choice "Title" default_idx [--allow-back] opt1 opt2 ... -- hint1 hint2 ...
# Returns 0-based index via stdout, or -1 on Escape (when --allow-back)
read_interactive_choice() {
    local title="$1"
    local default_idx="${2:-0}"
    shift 2

    local allow_back=false
    if [[ "${1:-}" == "--allow-back" ]]; then
        allow_back=true
        shift
    fi

    local options=()
    local hints=()
    local reading_hints=false

    while [[ $# -gt 0 ]]; do
        if [[ "$1" == "--" ]]; then
            reading_hints=true
            shift
            continue
        fi
        if $reading_hints; then
            hints+=("$1")
        else
            options+=("$1")
        fi
        shift
    done

    local opt_count=${#options[@]}
    local selected=$default_idx

    $YES && { echo "$default_idx"; return; }

    render_numeric_choice_fallback() {
        local title_already_rendered=false
        if ui_uses_line_input; then
            UI_CAPTURE_SAFE=true render_choice_screen "$title"
            title_already_rendered=true
        fi
        if ! $title_already_rendered; then
            UI_CAPTURE_SAFE=true ui_pad "$(printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$title")"
        fi
        for (( i=0; i<opt_count; i++ )); do
            local num=$(( i + 1 ))
            local marker=""
            (( i == default_idx )) && marker=" $(printf "${C_GREEN}<- default${C_RESET}")"
            UI_CAPTURE_SAFE=true ui_pad "$(printf "${C_BOLD}[%d]${C_RESET} %s%b" "$num" "${options[$i]}" "$marker")" 4
            if [[ -n "${hints[$i]:-}" ]]; then
                UI_CAPTURE_SAFE=true ui_pad "$(printf "${C_DIM}%s${C_RESET}" "${hints[$i]}")" 6
            fi
        done
        UI_CAPTURE_SAFE=true ui_newline
        local def_num=$(( default_idx + 1 ))
        printf "  ${C_CYAN}▸${C_RESET} Choose ${C_DIM}[%d]${C_RESET}: " "$def_num" >/dev/tty
        local val
        read -r val </dev/tty
        if [[ -z "$val" ]]; then echo "$default_idx"; return; fi
        if [[ "$val" =~ ^[0-9]+$ ]] && (( val >= 1 && val <= opt_count )); then
            echo $(( val - 1 ))
            return
        fi
        echo "$default_idx"
        return
    }

    if ui_uses_line_input; then
        render_numeric_choice_fallback
        return
    fi

    # Fallback if not a terminal
    if [[ ! -t 0 ]] || [[ ! -t 1 ]]; then
        render_numeric_choice_fallback
        return
    fi

    local total_lines=$(( 1 + opt_count + 1 + 1 ))

    # Hide cursor
    UI_CAPTURE_SAFE=true ui_printf "${C_HIDE}"
    trap 'UI_CAPTURE_SAFE=true ui_printf "${C_SHOW}"' RETURN

    # Reserve space to prevent scroll-induced corruption
    for (( i=0; i<total_lines; i++ )); do echo ''; done
    # Calculate stable start_row AFTER reservation
    local cur_row
    cur_row=$(tput lines 2>/dev/null || echo 24)
    # Use device status report for actual cursor position
    local actual_row
    local old_settings
    old_settings=$(stty -g </dev/tty)
    stty raw -echo min 0 </dev/tty
    printf '\033[6n' >/dev/tty
    local response=""
    while true; do
        local ch
        read -rsn1 -t 1 ch </dev/tty || break
        response+="$ch"
        [[ "$ch" == "R" ]] && break
    done
    stty "$old_settings" </dev/tty
    response="${response#*[}"
    actual_row="${response%;*}"
    if [[ ! "$actual_row" =~ ^[0-9]+$ ]]; then
        UI_CAPTURE_SAFE=true ui_printf "${C_SHOW}"
        render_numeric_choice_fallback
        return
    fi
    local start_row=$(( actual_row - total_lines ))

    while true; do
        # Move to start and clear
        UI_CAPTURE_SAFE=true cursor_at $(( start_row - 1 )) 0
        for (( i=0; i<total_lines; i++ )); do UI_CAPTURE_SAFE=true ui_printf '\033[K\n'; done
        UI_CAPTURE_SAFE=true cursor_at $(( start_row - 1 )) 0

        # Title
        UI_CAPTURE_SAFE=true ui_pad "$(printf "${C_BOLD}${C_WHITE}%s${C_RESET}" "$title")"

        # Options
        for (( i=0; i<opt_count; i++ )); do
            if (( i == selected )); then
                UI_CAPTURE_SAFE=true ui_pad "$(printf "${C_CYAN}${C_BOLD}--> * %s${C_RESET}" "${options[$i]}")" 4
            else
                UI_CAPTURE_SAFE=true ui_pad "$(printf "${C_DIM}    o %s${C_RESET}" "${options[$i]}")" 4
            fi
        done

        UI_CAPTURE_SAFE=true ui_newline

        local footer_hint="Up/Down Navigate   Enter Select"
        $allow_back && footer_hint="Esc Back   Up/Down Navigate   Enter Select"
        UI_CAPTURE_SAFE=true ui_printf "  ${C_DIM}%s${C_RESET}\n" "$footer_hint"

        # Read key
        local key
        read -rsn1 key </dev/tty
        case "$key" in
            $'\x1b')
                local seq
            read -rsn2 -t 0.1 seq </dev/tty || true
                case "$seq" in
                    '[A') (( selected > 0 )) && (( selected-- )) || true ;;
                    '[B') (( selected < opt_count - 1 )) && (( selected++ )) || true ;;
                    '')
                        # Pure Escape (no arrow sequence)
                        if $allow_back; then
                            UI_CAPTURE_SAFE=true ui_printf "${C_SHOW}"
                            UI_CAPTURE_SAFE=true cursor_at $(( start_row - 1 )) 0
                            for (( i=0; i<total_lines; i++ )); do UI_CAPTURE_SAFE=true ui_printf '\033[K\n'; done
                            UI_CAPTURE_SAFE=true cursor_at $(( start_row - 1 )) 0
                            echo "-1"
                            return
                        fi
                        ;;
                esac
                ;;
            '') # Enter
                UI_CAPTURE_SAFE=true ui_printf "${C_SHOW}"
                UI_CAPTURE_SAFE=true cursor_at $(( start_row - 1 )) 0
                for (( i=0; i<total_lines; i++ )); do UI_CAPTURE_SAFE=true ui_printf '\033[K\n'; done
                UI_CAPTURE_SAFE=true cursor_at $(( start_row - 1 )) 0
                UI_CAPTURE_SAFE=true ui_pad "$(printf "${C_GREEN}✓${C_RESET} %s" "${options[$selected]}")" 4
                echo "$selected"
                return
                ;;
        esac
    done
}

# ═══════════════════════════════════════════════════════════════
# PREREQUISITE CHECKS
# ═══════════════════════════════════════════════════════════════

get_tool_version() {
    local cmd="$1"; shift
    if command -v "$cmd" &>/dev/null; then
        local out
        out=$("$cmd" "$@" 2>&1 | head -1 || true)
        echo "$out" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true
    else
        echo ''
    fi
}

has_tool() {
    command -v "$1" >/dev/null 2>&1
}

template_repo_ready() {
    git ls-remote --exit-code "$TEMPLATE_URL" >/dev/null 2>&1
}

test_prerequisites() {
    CURRENT_STEP=0
    show_step_header 'Checking prerequisites'
    show_progress_bar

    local all_good=true

    HAS_GIT=$(get_tool_version git --version)
    if [[ -n "$HAS_GIT" ]]; then
        w_pad "$(printf "${C_GREEN}✓${C_RESET} Git ${C_DIM}%s${C_RESET}" "$HAS_GIT")" 4
    else
        w_pad "$(printf "${C_RED}✗ Git — REQUIRED (install and retry)${C_RESET}")" 4
        all_good=false
    fi

    if has_tool code; then
        HAS_CODE='available'
        w_pad "$(printf "${C_GREEN}✓${C_RESET} VS Code CLI ${C_DIM}available${C_RESET}")" 4
    else
        HAS_CODE=''
        w_pad "$(printf "${C_YELLOW}○ VS Code — not found (optional)${C_RESET}")" 4
    fi

    HAS_GH=$(get_tool_version gh --version)
    if [[ -n "$HAS_GH" ]]; then
        w_pad "$(printf "${C_GREEN}✓${C_RESET} GitHub CLI ${C_DIM}%s${C_RESET}" "$HAS_GH")" 4
    else
        w_pad "$(printf "${C_YELLOW}○ GitHub CLI — not found (optional)${C_RESET}")" 4
    fi

    HAS_PYTHON=$(get_tool_version python3 --version)
    [[ -z "$HAS_PYTHON" ]] && HAS_PYTHON=$(get_tool_version python --version)
    if [[ -n "$HAS_PYTHON" ]]; then
        w_pad "$(printf "${C_GREEN}✓${C_RESET} Python ${C_DIM}%s${C_RESET}" "$HAS_PYTHON")" 4
    else
        w_pad "$(printf "${C_YELLOW}○ Python — not found (optional)${C_RESET}")" 4
    fi

    echo ''
    if ! $all_good; then
        w_pad "$(printf "${C_RED}Aborting: missing required tools.${C_RESET}")"
        exit 1
    fi

    w_pad "$(printf "${C_GREEN}All required tools found.${C_RESET}")" 4
    read_continue

    CURRENT_STEP=1
    show_progress_bar
}

# ═══════════════════════════════════════════════════════════════
# STEP 1 — PROJECT NAME & LOCATION
# ═══════════════════════════════════════════════════════════════

get_project_config() {
    local name_default=''
    local bd_default
    bd_default="$(pwd)"
    local sub_step=0

    if $YES; then
        name_default="$(basename "$bd_default" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_-]/-/g; s/^-//; s/-$//')"
        [[ -z "$name_default" ]] && name_default='my-project'
    fi

    while true; do
        local slug=''

        if [[ $sub_step -le 0 ]]; then
            # Q1: project name (no back — first question)
            local _raw_name
            _raw_name=$(read_value 'Project name (e.g. mi-app)' "$name_default" true false \
                'Project name & location' \
                'Choose a short identifier for your project. It will be used as the spec repo name prefix (e.g. mi-app -> spec-mi-app) and as the VS Code workspace name. Only letters, numbers, hyphens and underscores are allowed.' \
                'Type to enter   Enter Confirm')
            slug=$(echo "$_raw_name" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_-]/-/g; s/^-//; s/-$//')
            name_default="$slug"
        fi
        slug="$name_default"

        # Q2: base directory
        local _rc_bd=0
        local _sum1
        _sum1="$(printf "${C_DIM}▸ Project name:${C_RESET} ${C_BOLD}%s${C_RESET}" "$slug")"
        BASE_DIR=$(read_value 'Base directory' "$bd_default" false true \
            'Project name & location' \
            "Parent folder where the spec repo will be created. The wizard will clone or create a sub-folder named 'spec-${slug}' inside this directory. Defaults to the current working directory." \
            'Type to enter   Enter Confirm   Esc Back' \
            "$_sum1") || _rc_bd=$?
        if [[ $_rc_bd -eq 2 ]]; then
            sub_step=0
            continue
        fi
        bd_default="$BASE_DIR"
        CREATE_BASE_DIR=false

        # Q3: create dir?
        if [[ ! -d "$BASE_DIR" ]]; then
            local _sum2
            _sum2="$(printf "${C_DIM}▸ Base directory:${C_RESET} ${C_BOLD}%s${C_RESET}" "$BASE_DIR")"
            local _rc_create=0
            read_yesno "Directory '$BASE_DIR' does not exist. Create it?" true true \
                'Project name & location' \
                "The directory '$BASE_DIR' does not exist yet. Answer Yes to have the bootstrap create it automatically when the wizard is confirmed. Answer No to go back and enter a different path." \
                'Y/N Confirm   Esc Back' \
                "$_sum1" "$_sum2" || _rc_create=$?
            if [[ $_rc_create -eq 2 ]]; then
                sub_step=1
                continue
            fi
            if [[ $_rc_create -ne 0 ]]; then
                w_pad "$(printf "${C_RED}Aborting.${C_RESET}")"
                exit 1
            fi
            CREATE_BASE_DIR=true
        else
            BASE_DIR=$(cd "$BASE_DIR" && pwd)
        fi

        PROJECT_NAME="$slug"
        SPEC_NAME="spec-$slug"
        CURRENT_STEP=2
        show_progress_bar
        sleep 0.3
        STEP_RESULT='ok'
        return
    done
}

# ═══════════════════════════════════════════════════════════════
# STEP 2 — SPEC REPOSITORY
# ═══════════════════════════════════════════════════════════════

get_spec_config() {
    while true; do
        if ! ui_uses_line_input; then
            show_step_header 'Spec repository'
            show_progress_bar
        fi

        local gh_label gh_hint default_choice
        if [[ -n "$HAS_GH" ]]; then
            gh_label="Create from GitHub template"
            gh_hint="Creates a new private/public repo in your GitHub org using the spec-next-flow. Requires the GitHub CLI (gh) to be installed and authenticated."
            default_choice=1
        else
            gh_label="Create from GitHub template (gh not found)"
            gh_hint="Requires the GitHub CLI (gh) which was not found. Install gh and authenticate first, then re-run the bootstrap."
            default_choice=1
        fi

        local choice
        choice=$(read_interactive_choice \
            "How do you want to set up the spec repository?" \
            "$default_choice" \
            --allow-back \
            "$gh_label" \
            "Clone template locally" \
            "Use existing spec repo" \
            -- \
            "$gh_hint" \
            "Clones the spec-next-flow repo and reinitializes git history. You get a fresh local repo that you can push to any remote later. Best for GitLab, Bitbucket, or Azure DevOps." \
            "Point to a spec repo already cloned on your machine. The bootstrap will link it to the workspace without modifying it.")

        if [[ "$choice" == "-1" ]]; then STEP_RESULT='back'; return; fi

        local need_restart=false
        case "$choice" in
            0)
                if [[ -z "$HAS_GH" ]]; then
                    w_pad "$(printf "${C_YELLOW}gh CLI not found. Falling back to clone.${C_RESET}")"
                    SPEC_MODE='clone'
                else
                    echo ''
                    local _rc_org=0
                    SPEC_ORG=$(read_value 'GitHub org/user for the new repo' 'lksnext-ai-lab' false true) || _rc_org=$?
                    if [[ $_rc_org -eq 2 ]]; then
                        need_restart=true
                    else
                        local vis
                        vis=$(read_interactive_choice \
                            "Repository visibility" \
                            0 \
                            --allow-back \
                            "Private" "Public" \
                            -- \
                            "The repository will only be visible to you and collaborators you explicitly grant access to." \
                            "The repository will be visible to everyone on the internet. Choose this for open-source projects.")
                        if [[ "$vis" == "-1" ]]; then need_restart=true;
                        else
                            SPEC_MODE='template'
                            [[ "$vis" == "0" ]] && SPEC_VIS='private' || SPEC_VIS='public'
                        fi
                    fi
                fi
                ;;
            1) SPEC_MODE='clone' ;;
            2)
                echo ''
                local _rc_sp=0
                SPEC_PATH=$(read_value 'Path to existing spec repo' '' true true) || _rc_sp=$?
                if [[ $_rc_sp -eq 2 ]]; then
                    need_restart=true
                else
                    if [[ ! -d "$SPEC_PATH/docs/spec" ]]; then
                        w_pad "$(printf "${C_YELLOW}Warning: docs/spec/ not found in '%s'. Continuing anyway.${C_RESET}" "$SPEC_PATH")"
                    fi
                    SPEC_MODE='existing'
                fi
                ;;
        esac

        $need_restart && continue

        CURRENT_STEP=3
        show_progress_bar
        sleep 0.3
        STEP_RESULT='ok'
        return
    done
}

# ═══════════════════════════════════════════════════════════════
# STEP 3 — CODEBASE
# ═══════════════════════════════════════════════════════════════

get_codebase_config() {
    while true; do
        if ! ui_uses_line_input; then
            show_step_header 'Codebase project'
            show_progress_bar
        fi

        local choice
        local default_choice=0
        $YES && default_choice=3
        choice=$(read_interactive_choice \
            "How do you want to set up the codebase project?" \
            "$default_choice" \
            --allow-back \
            "Existing local repo" \
            "Clone from URL" \
            "Create empty (git init)" \
            "Skip (no codebase for now)" \
            -- \
            "Link an existing codebase project already on your machine. The bootstrap adds it to the VS Code workspace as a second root folder (read-only from spec perspective)." \
            "Clone a remote Git repository as the codebase folder. It will be added as a second root in the VS Code workspace." \
            "Creates a new empty folder with git initialized. Perfect for greenfield projects where the codebase does not exist yet." \
            "Do not add a codebase folder now. You can add one later by editing the .code-workspace file manually.")

        if [[ "$choice" == "-1" ]]; then STEP_RESULT='back'; return; fi

        local need_restart=false
        case "$choice" in
            0)
                echo ''
                local _rc_cb=0
                CB_PATH=$(read_value 'Path to codebase repo' '' true true) || _rc_cb=$?
                if [[ $_rc_cb -eq 2 ]]; then
                    need_restart=true
                elif [[ ! -d "$CB_PATH" ]]; then
                    w_pad "$(printf "${C_RED}Path not found: %s${C_RESET}" "$CB_PATH")"
                    need_restart=true
                else
                    CB_MODE='existing'
                    CB_PATH=$(cd "$CB_PATH" && pwd)
                    CB_NAME=$(basename "$CB_PATH")
                fi
                ;;
            1)
                echo ''
                local _rc_url=0
                CB_URL=$(read_value 'Git clone URL' '' true true) || _rc_url=$?
                if [[ $_rc_url -eq 2 ]]; then
                    need_restart=true
                else
                    local _rc_nm=0
                    CB_NAME=$(read_value 'Local folder name' "$PROJECT_NAME" false true) || _rc_nm=$?
                    if [[ $_rc_nm -eq 2 ]]; then
                        need_restart=true
                    else
                        CB_MODE='clone'
                    fi
                fi
                ;;
            2)
                CB_MODE='empty'
                CB_NAME="$PROJECT_NAME"
                ;;
            3)
                CB_MODE='skip'
                CB_NAME=''
                ;;
        esac

        $need_restart && continue

        CURRENT_STEP=4
        show_progress_bar
        sleep 0.3
        STEP_RESULT='ok'
        return
    done
}

# ═══════════════════════════════════════════════════════════════
# STEP 4 — OPTIONAL SETUP
# ═══════════════════════════════════════════════════════════════

get_extras_config() {
    if ! ui_uses_line_input; then
        show_step_header 'Optional setup'
        show_progress_bar
    fi

    INSTALL_VENV=false
    INSTALL_EXT=false
    OPEN_VSCODE=false

    if [[ -n "$HAS_PYTHON" ]] && ! $NO_VENV; then
        local rc=0
        read_yesno 'Create Python venv & install mkdocs + tools?' true true 'Optional setup' '' 'Y/N Confirm   Esc Back' || rc=$?
        if [[ $rc -eq 2 ]]; then STEP_RESULT='back'; return; fi
        [[ $rc -eq 0 ]] && INSTALL_VENV=true
    elif [[ -z "$HAS_PYTHON" ]]; then
        w_pad "$(printf "${C_DIM}○ Python venv — skipped (python not found)${C_RESET}")" 4
    fi

    if [[ -n "$HAS_CODE" ]]; then
        local rc=0
        read_yesno 'Install recommended VS Code extensions?' false true 'Optional setup' '' 'Y/N Confirm   Esc Back' || rc=$?
        if [[ $rc -eq 2 ]]; then STEP_RESULT='back'; return; fi
        [[ $rc -eq 0 ]] && INSTALL_EXT=true
        if ! $NO_OPEN; then
            rc=0
            read_yesno 'Open VS Code when done?' false true 'Optional setup' '' 'Y/N Confirm   Esc Back' || rc=$?
            if [[ $rc -eq 2 ]]; then STEP_RESULT='back'; return; fi
            [[ $rc -eq 0 ]] && OPEN_VSCODE=true
        fi
    else
        w_pad "$(printf "${C_DIM}○ VS Code — skipped (code not found)${C_RESET}")" 4
    fi

    CURRENT_STEP=5
    show_progress_bar
    sleep 0.3
    STEP_RESULT='ok'
}

# ═══════════════════════════════════════════════════════════════
# STEP 5 — CONFIRMATION
# ═══════════════════════════════════════════════════════════════

show_confirmation_summary() {
    local loc_extra=""
    $CREATE_BASE_DIR && loc_extra="  $(printf "${C_YELLOW}(will be created)${C_RESET}")"

    local spec_desc
    case "$SPEC_MODE" in
        template) spec_desc="GitHub template -> ${SPEC_ORG}/${SPEC_NAME} (${SPEC_VIS})" ;;
        clone)    spec_desc="Clone template -> ${SPEC_NAME}" ;;
        existing) spec_desc="Existing repo -> ${SPEC_PATH}" ;;
    esac

    local cb_desc
    case "$CB_MODE" in
        existing) cb_desc="Existing -> ${CB_PATH}" ;;
        clone)    cb_desc="Clone -> ${CB_URL} as ${CB_NAME}" ;;
        empty)    cb_desc="New empty -> ${CB_NAME}" ;;
        skip)     cb_desc="$(printf "${C_DIM}Skipped${C_RESET}")" ;;
    esac

    local venv_txt ext_txt open_txt
    $INSTALL_VENV && venv_txt="$(printf "${C_GREEN}Yes${C_RESET}")" || venv_txt="$(printf "${C_DIM}No${C_RESET}")"
    $INSTALL_EXT  && ext_txt="$(printf "${C_GREEN}Yes${C_RESET}")"  || ext_txt="$(printf "${C_DIM}No${C_RESET}")"
    $OPEN_VSCODE  && open_txt="$(printf "${C_GREEN}Yes${C_RESET}")" || open_txt="$(printf "${C_DIM}No${C_RESET}")"

    local -a review_lines=()
    review_lines+=("$(printf "${C_BOLD}Project${C_RESET}      ${C_WHITE}%s${C_RESET}" "$PROJECT_NAME")")
    review_lines+=("$(printf "${C_BOLD}Location${C_RESET}     %s%b" "$BASE_DIR" "$loc_extra")")
    review_lines+=("$(printf "${C_BOLD}Spec repo${C_RESET}    %s" "$spec_desc")")
    review_lines+=("$(printf "${C_BOLD}Codebase${C_RESET}     %s" "$cb_desc")")
    review_lines+=("$(printf "${C_BOLD}Venv${C_RESET} %b  ${C_BOLD}Extensions${C_RESET} %b  ${C_BOLD}Open VS Code${C_RESET} %b" "$venv_txt" "$ext_txt" "$open_txt")")

    if ui_uses_line_input; then
        CHOICE_CONTEXT_LINES=("${review_lines[@]}" "")
    else
        show_step_header 'Review and confirm'
        show_progress_bar
        local review_line
        for review_line in "${review_lines[@]}"; do
            w_pad "$review_line" 4
        done
        echo ''
    fi

    local choice
    choice=$(read_interactive_choice \
        "Ready to proceed?" \
        0 \
        --allow-back \
        "Confirm and execute" \
        "Go back" \
        "Exit without changes" \
        -- \
        "Apply all settings now: create repos, generate workspace and .speckit files, and configure extras." \
        "Return to the previous step and review or modify your choices." \
        "Quit the bootstrap wizard without making any changes.")
    CHOICE_CONTEXT_LINES=()

    if [[ "$choice" == "-1" ]] || [[ "$choice" == "1" ]]; then STEP_RESULT='back'; return; fi
    if [[ "$choice" == "2" ]]; then STEP_RESULT='exit'; return; fi
    STEP_RESULT='proceed'
}

# ═══════════════════════════════════════════════════════════════
# EXECUTION HELPERS
# ═══════════════════════════════════════════════════════════════

write_task() {
    local label="$1" status="${2:-running}"
    case "$status" in
        running) w_pad "$(printf "${C_CYAN}⟳${C_RESET} %s${C_DIM}...${C_RESET}" "$label")" 4 ;;
        done)    w_pad "$(printf "${C_GREEN}✓${C_RESET} %s" "$label")" 4 ;;
        skip)    w_pad "$(printf "${C_DIM}○ %s — skipped${C_RESET}" "$label")" 4 ;;
        fail)    w_pad "$(printf "${C_RED}✗${C_RESET} %s" "$label")" 4 ;;
    esac
}

write_task_detail() {
    w_pad "$(printf "${C_DIM}└─ %s${C_RESET}" "$1")" 6
}

show_exec_progress() {
    local done_count="$1" total="$2" label="$3"
    if ! $USE_TUI; then
        return 0
    fi
    local pct=$(( done_count * 100 / total ))
    local filled=$(( done_count * 40 / total ))
    local empty=$(( 40 - filled ))
    local bar=""
    for (( i=0; i<filled; i++ )); do bar+="━"; done
    for (( i=0; i<empty; i++ )); do bar+="○"; done
    printf '\033[s'
    cursor_at "$PROGRESS_TOP" 0
    for (( i=0; i<PROGRESS_HEIGHT; i++ )); do printf '\033[K\n'; done
    cursor_at "$PROGRESS_TOP" 0
    printf "  ${C_DIM}Applying${C_RESET} ${C_CYAN}%s${C_RESET}  ${C_BOLD}%d%%${C_RESET}  ${C_DIM}(%d/%d)${C_RESET}\n" "$bar" "$pct" "$done_count" "$total"
    printf "  ${C_DIM}%s${C_RESET}\n" "$label"
    printf '\033[u'
}

python_cmd() {
    command -v python3 &>/dev/null && echo python3 || echo python
}

# ═══════════════════════════════════════════════════════════════
# .speckit FILE MANAGEMENT
# ═══════════════════════════════════════════════════════════════

write_snf_file() {
    local spec_dir="$1" mode="$2"
    local file_path="${spec_dir}/${SPECKIT_FILE}"
    local now
    now=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    local managed_json=""
    for (( i=0; i<${#MANAGED_PATHS[@]}; i++ )); do
        [[ -n "$managed_json" ]] && managed_json+=","
        managed_json+="
    \"${MANAGED_PATHS[$i]}\""
    done

    local content
    content=$(cat <<EOF
{
  "version": "${SCRIPT_VERSION}",
  "installed": "${now}",
  "updated": null,
  "template": "${TEMPLATE_REPO}",
  "mode": "${mode}",
  "managed": [${managed_json}
  ]
}
EOF
)
    if ! $DRY_RUN; then
        mkdir -p "$(dirname "$file_path")"
        echo "$content" > "$file_path"
    fi
}

get_snf_version() {
    local spec_dir="$1"
    local file_path="${spec_dir}/${SPECKIT_FILE}"
    if [[ ! -f "$file_path" ]]; then echo ""; return; fi
    grep '"version"' "$file_path" | head -1 | sed 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/'
}

update_snf_file() {
    local spec_dir="$1" new_version="$2"
    local file_path="${spec_dir}/${SPECKIT_FILE}"
    if [[ ! -f "$file_path" ]]; then return; fi
    local now
    now=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    if ! $DRY_RUN; then
        sed -i.bak "s/\"version\":.*$/\"version\": \"${new_version}\",/" "$file_path"
        sed -i.bak "s/\"updated\":.*$/\"updated\": \"${now}\",/" "$file_path"
        rm -f "${file_path}.bak"
    fi
}

compare_semver() {
    local left_version="$1" right_version="$2"
    local semver_pattern='^v?([0-9]+)\.([0-9]+)\.([0-9]+)([-+][0-9A-Za-z.-]+)?$'
    local left_match=() right_match=()

    if [[ ! "$left_version" =~ $semver_pattern ]] || [[ ! "$right_version" =~ $semver_pattern ]]; then
        return 2
    fi
    left_match=("${BASH_REMATCH[@]}")
    [[ "$right_version" =~ $semver_pattern ]]
    right_match=("${BASH_REMATCH[@]}")

    local index
    for index in 1 2 3; do
        local left_part="${left_match[$index]}"
        local right_part="${right_match[$index]}"

        if (( left_part < right_part )); then
            return 0
        fi
        if (( left_part > right_part )); then
            return 1
        fi
    done

    return 3
}

# ═══════════════════════════════════════════════════════════════
# INSTALL EXECUTION
# ═══════════════════════════════════════════════════════════════

invoke_setup() {
    clear_step_area
    echo ''
    w_pad "$(printf "${C_BOLD}${C_WHITE}Applying configuration...${C_RESET}")"
    w_pad "$(printf "${C_DIM}%s${C_RESET}" "$(printf '─%.0s' {1..56})")"
    echo ''

    # ── Base directory (deferred from wizard) ───────────
    if $CREATE_BASE_DIR; then
        write_task 'Creating base directory'
        $DRY_RUN || mkdir -p "$BASE_DIR"
        write_task 'Creating base directory' 'done'
        write_task_detail "$BASE_DIR"
        BASE_DIR=$(cd "$BASE_DIR" && pwd)
    fi

    local spec_dir="$BASE_DIR/$SPEC_NAME"
    local workspace_file="$BASE_DIR/${PROJECT_NAME}.code-workspace"

    local tasks_total=6
    local tasks_done=0

    # ── Spec repo ──────────────────────────────────────
    case "$SPEC_MODE" in
        template)
            write_task 'Creating spec repo from GitHub template'
            local full_name="${SPEC_ORG}/${SPEC_NAME}"
            if ! $DRY_RUN; then
                if ! template_repo_ready; then
                    w_pad "$(printf "${C_RED}Template repo '%s' has no refs or is unreachable. Push initial content before using template mode, or use an existing spec repo.${C_RESET}" "$TEMPLATE_REPO")"
                    exit 1
                fi
                pushd "$BASE_DIR" >/dev/null
                gh repo create "$full_name" \
                    --template "$TEMPLATE_REPO" \
                    --"$SPEC_VIS" \
                    --clone 2>&1 >/dev/null
                popd >/dev/null
            fi
            write_task 'Creating spec repo from GitHub template' 'done'
            write_task_detail "$full_name ($SPEC_VIS)"
            ;;
        clone)
            write_task 'Cloning spec template'
            if ! $DRY_RUN; then
                if ! template_repo_ready; then
                    w_pad "$(printf "${C_RED}Template repo '%s' has no refs or is unreachable. Push initial content before using clone mode, or use an existing spec repo.${C_RESET}" "$TEMPLATE_REPO")"
                    exit 1
                fi
                pushd "$BASE_DIR" >/dev/null
                git clone "$TEMPLATE_URL" "$SPEC_NAME" 2>&1 >/dev/null
                if [[ -z "$(find "$spec_dir" -mindepth 1 -maxdepth 1 ! -name '.git' -print -quit 2>/dev/null)" ]]; then
                    w_pad "$(printf "${C_RED}Template repo '%s' cloned without files. Push initial content before using clone mode, or use an existing spec repo.${C_RESET}" "$TEMPLATE_REPO")"
                    exit 1
                fi
                rm -rf "$spec_dir/.git"
                pushd "$spec_dir" >/dev/null
                git init -q
                git add -A
                git commit -m 'chore: init from spec-next-flow' -q
                popd >/dev/null
                popd >/dev/null
            fi
            write_task 'Cloning spec template' 'done'
            write_task_detail "$spec_dir"
            ;;
        existing)
            spec_dir="$SPEC_PATH"
            SPEC_NAME=$(basename "$spec_dir")
            write_task 'Using existing spec repo' 'done'
            write_task_detail "$spec_dir"
            ;;
    esac
    (( tasks_done++ )) || true
    show_exec_progress $tasks_done $tasks_total 'Spec repo'

    # ── Codebase ───────────────────────────────────────
    local codebase_dir=""
    case "$CB_MODE" in
        existing)
            codebase_dir="$CB_PATH"
            write_task 'Linking existing codebase' 'done'
            write_task_detail "$codebase_dir"
            ;;
        clone)
            codebase_dir="$BASE_DIR/$CB_NAME"
            write_task 'Cloning codebase'
            if ! $DRY_RUN; then
                pushd "$BASE_DIR" >/dev/null
                git clone "$CB_URL" "$CB_NAME" 2>&1 >/dev/null
                popd >/dev/null
            fi
            write_task 'Cloning codebase' 'done'
            write_task_detail "$codebase_dir"
            ;;
        empty)
            codebase_dir="$BASE_DIR/$CB_NAME"
            write_task 'Creating empty codebase'
            if ! $DRY_RUN; then
                mkdir -p "$codebase_dir"
                pushd "$codebase_dir" >/dev/null
                git init -q
                popd >/dev/null
            fi
            write_task 'Creating empty codebase' 'done'
            write_task_detail "$codebase_dir"
            ;;
        skip)
            write_task 'Codebase' 'skip'
            ;;
    esac
    (( tasks_done++ )) || true
    show_exec_progress $tasks_done $tasks_total 'Codebase'

    # ── Workspace file ─────────────────────────────────
    write_task 'Generating workspace file'

    local spec_rel
    spec_rel=$(python3 -c "import os.path; print(os.path.relpath('$spec_dir','$(dirname "$workspace_file")'))" 2>/dev/null \
        || echo "./$SPEC_NAME")

    local cb_rel=""
    [[ -n "$codebase_dir" ]] && cb_rel=$(python3 -c "import os.path; print(os.path.relpath('$codebase_dir','$(dirname "$workspace_file")'))" 2>/dev/null \
        || echo "./$CB_NAME")

    local ws_json
    if [[ -n "$codebase_dir" ]]; then
        ws_json=$(cat <<WSJSON
{
  "folders": [
    { "name": "spec",     "path": "$spec_rel" },
    { "name": "codebase", "path": "$cb_rel" }
  ],
  "settings": {
    "powershell.cwd": "codebase",
    "chat.useAgentSkills": true
  },
  "extensions": {
    "recommendations": [
      "GitHub.copilot",
      "GitHub.copilot-chat"
    ]
  }
}
WSJSON
)
    else
        ws_json=$(cat <<WSJSON
{
  "folders": [
    { "name": "spec", "path": "$spec_rel" }
  ],
  "settings": {
    "chat.useAgentSkills": true
  },
  "extensions": {
    "recommendations": [
      "GitHub.copilot",
      "GitHub.copilot-chat"
    ]
  }
}
WSJSON
)
    fi

    if ! $DRY_RUN; then
        echo "$ws_json" > "$workspace_file"
    fi
    write_task 'Generating workspace file' 'done'
    write_task_detail "$(basename "$workspace_file")"
    (( tasks_done++ )) || true
    show_exec_progress $tasks_done $tasks_total 'Workspace file'

    # ── .speckit control file ──────────────────────────
    write_task 'Generating version control file'
    write_snf_file "$spec_dir" "$SPEC_MODE"
    write_task 'Generating version control file' 'done'
    write_task_detail "$SPECKIT_FILE"
    (( tasks_done++ )) || true
    show_exec_progress $tasks_done $tasks_total 'Version control'

    # ── Python venv ────────────────────────────────────
    if $INSTALL_VENV; then
        write_task 'Creating Python venv + dependencies'
        if ! $DRY_RUN; then
            local py
            py=$(python_cmd)
            pushd "$spec_dir" >/dev/null
            $py -m venv .venv
            local pip_exe=".venv/bin/pip"
            [[ -f ".venv/Scripts/pip.exe" ]] && pip_exe=".venv/Scripts/pip.exe"
            $pip_exe install --quiet mkdocs mkdocs-material pyyaml 2>&1 >/dev/null
            [[ -f "tools/requirements.txt" ]] && $pip_exe install --quiet -r tools/requirements.txt 2>&1 >/dev/null
            popd >/dev/null
        fi
        write_task 'Creating Python venv + dependencies' 'done'
        write_task_detail 'mkdocs, mkdocs-material, pyyaml'
    else
        write_task 'Python venv' 'skip'
    fi
    (( tasks_done++ )) || true
    show_exec_progress $tasks_done $tasks_total 'Python environment'

    # ── VS Code extensions ─────────────────────────────
    if $INSTALL_EXT; then
        write_task 'Installing VS Code extensions'
        if ! $DRY_RUN; then
            code --install-extension GitHub.copilot      --force 2>&1 >/dev/null
            code --install-extension GitHub.copilot-chat --force 2>&1 >/dev/null
        fi
        write_task 'Installing VS Code extensions' 'done'
        write_task_detail 'GitHub.copilot, GitHub.copilot-chat'
    else
        write_task 'VS Code extensions' 'skip'
    fi
    (( tasks_done++ )) || true
    show_exec_progress $tasks_done $tasks_total 'Extensions'

    # ── Summary ────────────────────────────────────────
    show_install_summary "$workspace_file" "$spec_dir" "$codebase_dir"

    # ── Open VS Code ───────────────────────────────────
    if $OPEN_VSCODE && ! $DRY_RUN; then
        code "$workspace_file" 2>/dev/null &
    fi
}

# ═══════════════════════════════════════════════════════════════
# INSTALL SUMMARY
# ═══════════════════════════════════════════════════════════════

show_install_summary() {
    local workspace_file="$1" spec_dir="$2" codebase_dir="$3"
    local box_inner_width=60

    summary_box_line() {
        printf "  ${C_GREEN}║${C_RESET} %-${box_inner_width}.${box_inner_width}s ${C_GREEN}║${C_RESET}\n" "$1"
    }

    summary_box_blank() {
        summary_box_line ""
    }

    if $USE_TUI; then
        cursor_at $(( PROGRESS_TOP + PROGRESS_HEIGHT + 1 )) 0
    fi

    local ws_base ws_name spec_leaf
    ws_base=$(dirname "$workspace_file")
    ws_name=$(basename "$workspace_file")
    spec_leaf=$(basename "$spec_dir")

    echo ''
    printf "  ${C_GREEN}${C_BOLD}╔══════════════════════════════════════════════════════════════╗${C_RESET}\n"
    summary_box_line "✓ DONE!"
    printf "  ${C_GREEN}╠══════════════════════════════════════════════════════════════╣${C_RESET}\n"
    summary_box_blank
    summary_box_line "  ${ws_base}/"
    summary_box_line "    ├── ${spec_leaf}/              spec"

    if [[ -n "$codebase_dir" ]]; then
        local cb_leaf
        cb_leaf=$(basename "$codebase_dir")
        summary_box_line "    ├── ${cb_leaf}/                  codebase"
    fi

    summary_box_line "    └── ${ws_name}     workspace"
    summary_box_blank
    printf "  ${C_GREEN}╠══════════════════════════════════════════════════════════════╣${C_RESET}\n"
    summary_box_blank
    summary_box_line "  Next steps:"
    summary_box_line "    1. Open the workspace in VS Code"
    summary_box_line "    2. In Copilot Chat: @spc-spec-director"
    summary_box_line "    3. Or run /new-spec to start the specification"
    summary_box_blank
    printf "  ${C_GREEN}╠══════════════════════════════════════════════════════════════╣${C_RESET}\n"
    summary_box_blank
    summary_box_line "  SPEC Next Flow by LKS Next"
    summary_box_line "  Thank you for using SPEC Next Flow!"
    summary_box_blank
    printf "  ${C_GREEN}${C_BOLD}╚══════════════════════════════════════════════════════════════╝${C_RESET}\n"
    echo ''
}

# ═══════════════════════════════════════════════════════════════
# UPDATE: REMOTE VERSION CHECK
# ═══════════════════════════════════════════════════════════════

get_remote_version() {
    local remote_version=""

    # Strategy 1: gh api (fast, no clone)
    if [[ -n "$HAS_GH" ]]; then
        remote_version=$(gh api "repos/${TEMPLATE_REPO}/contents/VERSION" --jq '.content' 2>/dev/null \
            | base64 -d 2>/dev/null \
            | tr -d '[:space:]') || true
    fi

    # Strategy 2: shallow clone (universal fallback)
    if [[ -z "$remote_version" ]]; then
        UPDATE_TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/snf-update-XXXXXXXX")
        git clone --depth 1 --filter=blob:none --sparse "$TEMPLATE_URL" "$UPDATE_TMP_DIR" 2>/dev/null || true
        if [[ -d "$UPDATE_TMP_DIR" ]]; then
            pushd "$UPDATE_TMP_DIR" >/dev/null 2>&1
            git sparse-checkout set VERSION CHANGELOG.md 2>/dev/null || true
            popd >/dev/null 2>&1
            local version_file="$UPDATE_TMP_DIR/VERSION"
            if [[ -f "$version_file" ]]; then
                remote_version=$(cat "$version_file" | tr -d '[:space:]')
            fi
        fi
    fi

    echo "$remote_version"
}

get_remote_changelog() {
    local from_version="$1" to_version="$2"
    local changelog=""

    if [[ -n "$UPDATE_TMP_DIR" ]] && [[ -f "$UPDATE_TMP_DIR/CHANGELOG.md" ]]; then
        changelog=$(cat "$UPDATE_TMP_DIR/CHANGELOG.md")
    fi

    if [[ -z "$changelog" ]] && [[ -n "$HAS_GH" ]]; then
        changelog=$(gh api "repos/${TEMPLATE_REPO}/contents/CHANGELOG.md" --jq '.content' 2>/dev/null \
            | base64 -d 2>/dev/null) || true
    fi

    if [[ -z "$changelog" ]]; then return; fi

    local capture=false
    local result=""
    while IFS= read -r line; do
        if [[ "$line" =~ ^##[[:space:]]+\[ ]]; then
            if $capture; then break; fi
            if [[ "$line" != *"$from_version"* ]]; then
                capture=true
            fi
        fi
        if $capture; then
            result+="$line"$'\n'
        fi
    done <<< "$changelog"

    echo "$result"
}

# ═══════════════════════════════════════════════════════════════
# UPDATE: FULL CLONE FOR FILE COPY
# ═══════════════════════════════════════════════════════════════

get_update_source() {
    if [[ -n "$UPDATE_TMP_DIR" ]] && [[ -d "$UPDATE_TMP_DIR" ]]; then
        pushd "$UPDATE_TMP_DIR" >/dev/null 2>&1
        # Strategy 2 leaves a sparse (cone-mode) clone with only VERSION+CHANGELOG.
        # Expanding it with 'sparse-checkout set' in cone mode silently drops
        # subdirectory paths like .github/agents or docs/kit. Use 'disable' instead:
        # it exits sparse mode and fetches all missing blobs on-demand (--filter=blob:none).
        git sparse-checkout disable 2>/dev/null || true
        popd >/dev/null 2>&1
        echo "$UPDATE_TMP_DIR"
        return
    fi

    UPDATE_TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/snf-update-XXXXXXXX")
    git clone --depth 1 "$TEMPLATE_URL" "$UPDATE_TMP_DIR" 2>/dev/null || true
    echo "$UPDATE_TMP_DIR"
}

# ═══════════════════════════════════════════════════════════════
# UPDATE: GIT STATUS CHECK
# ═══════════════════════════════════════════════════════════════

test_git_clean() {
    local spec_dir="$1"
    local dirty_files=""

    pushd "$spec_dir" >/dev/null 2>&1
    for managed_path in "${MANAGED_PATHS[@]}"; do
        if [[ -e "$managed_path" ]]; then
            local status
            # Exclude untracked files (??): they are not overwritten by the update
            # (only tracked modified/deleted files will be clobbered)
            status=$(git status --porcelain -- "$managed_path" 2>/dev/null | grep -v '^??' || true)
            if [[ -n "$status" ]]; then
                dirty_files+="$status"$'\n'
            fi
        fi
    done
    popd >/dev/null 2>&1

    echo "$dirty_files"
}

# ═══════════════════════════════════════════════════════════════
# UPDATE: APPLY
# ═══════════════════════════════════════════════════════════════

invoke_update() {
    local spec_dir="$1" source_dir="$2"

    echo ''
    w_pad "$(printf "${C_BOLD}${C_WHITE}Updating SPEC Next Flow...${C_RESET}")"
    w_pad "$(printf "${C_DIM}%s${C_RESET}" "$(printf '─%.0s' {1..56})")"
    echo ''

    UPDATED_COUNT=0
    ADDED_COUNT=0
    ERROR_COUNT=0
    UPDATED_FOLDERS=()
    UPDATE_ERRORS=()

    for managed_path in "${MANAGED_PATHS[@]}"; do
        local src="${source_dir}/${managed_path}"
        local dst="${spec_dir}/${managed_path}"

        [[ ! -e "$src" ]] && continue

        if [[ -d "$src" ]]; then
            UPDATED_FOLDERS+=("$managed_path")
            # Copy each file individually: avoids bulk rm -rf (which breaks self-update
            # when tools/ contains the running script) and enables per-file live output
            # and error trapping.
            while IFS= read -r -d '' src_file; do
                local rel_file="${src_file#${src}/}"
                local dst_file="${dst}/${rel_file}"
                local existed=false
                [[ -e "$dst_file" ]] && existed=true
                local tag; $existed && tag='upd' || tag='new'
                w_pad "$(printf "${C_DIM}%s  %s/%s${C_RESET}" "$tag" "$managed_path" "$rel_file")" 4
                if ! $DRY_RUN; then
                    mkdir -p "$(dirname "$dst_file")" 2>/dev/null || true
                    if cp "$src_file" "$dst_file" 2>/dev/null; then
                        $existed && UPDATED_COUNT=$(( UPDATED_COUNT + 1 )) || ADDED_COUNT=$(( ADDED_COUNT + 1 ))
                    else
                        w_pad "$(printf "${C_RED}ERR  %s/%s: copy failed${C_RESET}" "$managed_path" "$rel_file")" 4
                        UPDATE_ERRORS+=("${managed_path}/${rel_file}")
                        ERROR_COUNT=$(( ERROR_COUNT + 1 ))
                    fi
                fi
            done < <(find "$src" -type f -print0 | sort -z)
        else
            local existed=false
            [[ -e "$dst" ]] && existed=true
            local tag; $existed && tag='upd' || tag='new'
            w_pad "$(printf "${C_DIM}%s  %s${C_RESET}" "$tag" "$managed_path")" 4
            if ! $DRY_RUN; then
                mkdir -p "$(dirname "$dst")" 2>/dev/null || true
                if cp "$src" "$dst" 2>/dev/null; then
                    $existed && UPDATED_COUNT=$(( UPDATED_COUNT + 1 )) || ADDED_COUNT=$(( ADDED_COUNT + 1 ))
                else
                    w_pad "$(printf "${C_RED}ERR  %s: copy failed${C_RESET}" "$managed_path")" 4
                    UPDATE_ERRORS+=("$managed_path")
                    ERROR_COUNT=$(( ERROR_COUNT + 1 ))
                fi
            fi
        fi
    done
}

# ═══════════════════════════════════════════════════════════════
# UPDATE: CLEANUP
# ═══════════════════════════════════════════════════════════════

remove_update_temp() {
    if [[ -n "$UPDATE_TMP_DIR" ]] && [[ -d "$UPDATE_TMP_DIR" ]]; then
        rm -rf "$UPDATE_TMP_DIR"
        UPDATE_TMP_DIR=""
    fi
}

# ═══════════════════════════════════════════════════════════════
# UPDATE SUMMARY
# ═══════════════════════════════════════════════════════════════

show_update_summary() {
    local from_version="$1" to_version="$2"
    local tc=$C_GREEN
    (( ERROR_COUNT > 0 )) && tc=$C_YELLOW

    echo ''
    printf "  ${tc}${C_BOLD}╔══════════════════════════════════════════════════════════════╗${C_RESET}\n"
    printf "  ${tc}║${C_RESET}  ${C_BOLD}${tc}Updated: v%s -> v%s${C_RESET}\n" "$from_version" "$to_version"
    printf "  ${tc}╠══════════════════════════════════════════════════════════════╣${C_RESET}\n"
    printf "  ${tc}║${C_RESET}                                                              ${tc}║${C_RESET}\n"
    printf "  ${tc}║${C_RESET}  ${C_BOLD}Updated areas:${C_RESET}\n"

    for folder in "${UPDATED_FOLDERS[@]}"; do
        printf "  ${tc}║${C_RESET}    ${C_CYAN}*${C_RESET} %s\n" "$folder"
    done

    printf "  ${tc}║${C_RESET}                                                              ${tc}║${C_RESET}\n"
    printf "  ${tc}║${C_RESET}  ${C_DIM}Total: %d updated, %d added" "$UPDATED_COUNT" "$ADDED_COUNT"
    if (( ERROR_COUNT > 0 )); then
        printf ", ${C_RED}%d errors${C_RESET}" "$ERROR_COUNT"
    fi
    printf "${C_RESET}\n"
    if (( ERROR_COUNT > 0 )); then
        printf "  ${tc}║${C_RESET}                                                              ${tc}║${C_RESET}\n"
        printf "  ${tc}║${C_RESET}  ${C_RED}${C_BOLD}Files that could not be updated:${C_RESET}\n"
        for err_file in "${UPDATE_ERRORS[@]}"; do
            printf "  ${tc}║${C_RESET}    ${C_RED}x${C_RESET} %s\n" "$err_file"
        done
        printf "  ${tc}║${C_RESET}  ${C_DIM}Run the bootstrap again or copy them manually.${C_RESET}\n"
    fi
    printf "  ${tc}║${C_RESET}                                                              ${tc}║${C_RESET}\n"
    printf "  ${tc}╠══════════════════════════════════════════════════════════════╣${C_RESET}\n"
    printf "  ${tc}║${C_RESET}                                                              ${tc}║${C_RESET}\n"
    printf "  ${tc}║${C_RESET}  ${C_YELLOW}!!${C_RESET}  ${C_BOLD}Reload VS Code to apply changes${C_RESET}\n"
    printf "  ${tc}║${C_RESET}     Ctrl+Shift+P -> ${C_CYAN}Reload Window${C_RESET}\n"
    printf "  ${tc}║${C_RESET}                                                              ${tc}║${C_RESET}\n"
    printf "  ${tc}╠══════════════════════════════════════════════════════════════╣${C_RESET}\n"
    printf "  ${tc}║${C_RESET}                                                              ${tc}║${C_RESET}\n"
    printf "  ${tc}║${C_RESET}  ${C_BOLD}SPEC Next Flow${C_RESET} by ${C_CYAN}LKS Next${C_RESET}                                  ${tc}║${C_RESET}\n"
    printf "  ${tc}║${C_RESET}  ${C_DIM}Thank you for using SPEC Next Flow!${C_RESET}                      ${tc}║${C_RESET}\n"
    printf "  ${tc}║${C_RESET}                                                              ${tc}║${C_RESET}\n"
    printf "  ${tc}${C_BOLD}╚══════════════════════════════════════════════════════════════╝${C_RESET}\n"
    echo ''
}

# ═══════════════════════════════════════════════════════════════
# UPDATE FLOW
# ═══════════════════════════════════════════════════════════════

invoke_update_flow() {
    local spec_dir="$1"
    local local_version
    local_version=$(get_snf_version "$spec_dir")

    echo ''
    w_pad "$(printf "${C_BOLD}Existing SPEC Next Flow project detected${C_RESET}")"
    w_pad "$(printf "${C_DIM}Installed: v%s${C_RESET}" "$local_version")"
    echo ''
    w_pad "$(printf "${C_DIM}Checking for updates...${C_RESET}")"

    # Minimal prerequisite check
    HAS_GIT=$(get_tool_version git --version)
    if [[ -z "$HAS_GIT" ]]; then
        w_pad "$(printf "${C_RED}Git is required. Aborting.${C_RESET}")"
        exit 1
    fi
    HAS_GH=$(get_tool_version gh --version)
    if has_tool code; then HAS_CODE='available'; else HAS_CODE=''; fi

    local remote_version
    remote_version=$(get_remote_version)

    if [[ -z "$remote_version" ]]; then
        echo ''
        w_pad "$(printf "${C_RED}Could not check remote version. Verify internet connection and try again.${C_RESET}")"
        exit 1
    fi

    local version_comparison
    if compare_semver "$local_version" "$remote_version"; then
        version_comparison=0
    else
        version_comparison=$?
    fi
    if (( version_comparison == 2 )); then
        echo ''
        w_pad "$(printf "${C_RED}Could not compare installed and remote versions. Check tools/.speckit and VERSION format.${C_RESET}")"
        remove_update_temp
        exit 1
    fi

    # --check flag: just report and exit
    if $CHECK; then
        if (( version_comparison == 3 )); then
            w_pad "$(printf "${C_GREEN}✓ SPEC Next Flow is up to date (v%s)${C_RESET}" "$local_version")"
            remove_update_temp
            exit 0
        elif (( version_comparison == 1 )); then
            w_pad "$(printf "${C_YELLOW}Installed version is newer than upstream: v%s -> v%s${C_RESET}" "$local_version" "$remote_version")"
            remove_update_temp
            exit 0
        else
            w_pad "$(printf "${C_YELLOW}Update available: v%s -> v%s${C_RESET}" "$local_version" "$remote_version")"
            remove_update_temp
            exit 1
        fi
    fi

    if (( version_comparison == 3 )); then
        echo ''
        w_pad "$(printf "${C_GREEN}✓ SPEC Next Flow is up to date (v%s)${C_RESET}" "$local_version")"
        echo ''
        w_pad "$(printf "${C_BOLD}SPEC Next Flow${C_RESET} by ${C_CYAN}LKS Next${C_RESET}")"
        w_pad "$(printf "${C_DIM}Thank you for using SPEC Next Flow!${C_RESET}")"
        echo ''
        if ! $UPDATE; then
            remove_update_temp
            return
        fi
        w_pad "$(printf "${C_YELLOW}--update flag set. Forcing re-application of v%s.${C_RESET}" "$local_version")"
    elif (( version_comparison == 1 )); then
        echo ''
        w_pad "$(printf "${C_YELLOW}Installed version is newer than upstream (v%s > v%s). Skipping update to avoid downgrade.${C_RESET}" "$local_version" "$remote_version")"
        echo ''
        remove_update_temp
        return
    else
        echo ''
        w_pad "$(printf "${C_CYAN}New version available: v%s -> v%s${C_RESET}" "$local_version" "$remote_version")"
    fi

    echo ''

    # Capture anchor row so the menu always renders at the same position
    # (prevents sub-content like changelog/file list from pushing the menu down on re-render)
    local _menu_anchor_0=0
    if ui_is_full_tui && [[ -t 1 ]]; then
        local _ma_s _ma_r _ma_c
        _ma_s=$(stty -g </dev/tty)
        stty raw -echo min 0 </dev/tty
        printf '\033[6n' >/dev/tty; _ma_r=""
        while true; do
            read -rsn1 -t 0.5 _ma_c </dev/tty || break
            _ma_r+="$_ma_c"
            [[ "$_ma_c" == "R" ]] && break
        done
        stty "$_ma_s" </dev/tty
        _ma_r="${_ma_r#*[}"
        _menu_anchor_0=$(( ${_ma_r%;*} - 1 ))
    fi

    local -a update_menu_context=()
    update_menu_context+=("$(printf "${C_DIM}Installed:${C_RESET} v%s" "$local_version")")
    if (( version_comparison == 3 )); then
        update_menu_context+=("$(printf "${C_DIM}Latest available:${C_RESET} v%s ${C_GREEN}(already installed)${C_RESET}" "$remote_version")")
    else
        update_menu_context+=("$(printf "${C_DIM}Latest available:${C_RESET} v%s" "$remote_version")")
    fi

    local update_done=false
    while ! $update_done; do
        # Reset cursor to anchor: wipe any sub-content printed in the previous iteration
        if ui_is_full_tui && [[ -t 1 ]]; then
            local _term_h; _term_h=$(tput lines 2>/dev/null || echo 24)
            local _cl=$(( _term_h - _menu_anchor_0 - 2 ))
            (( _cl < 5 )) && _cl=5
            tput cup "$_menu_anchor_0" 0
            for (( _i=0; _i<_cl; _i++ )); do printf '\033[K\n'; done
            tput cup "$_menu_anchor_0" 0
        fi

        local target_label
        if (( version_comparison == 3 )); then
            target_label="Re-apply v${remote_version}"
        else
            target_label="Update to v${remote_version}"
        fi

        local menu_choice
        CHOICE_CONTEXT_LINES=("${update_menu_context[@]}")
        menu_choice=$(read_interactive_choice \
            "What would you like to do?" \
            0 \
            "$target_label" \
            "View changelog" \
            "View files that will change" \
            "Skip update" \
            -- \
            "Updates all managed files: agents, skills, prompts, instructions, docs/kit, tools, and config files. Your spec documents (docs/spec/**) and codebase will NOT be modified." \
            "Shows the changelog entries between your installed version (v${local_version}) and the available version (v${remote_version})." \
            "Shows which files in your project will be overwritten by the update. Only managed SPEC Next Flow files are affected." \
            "Exit without making any changes. You can run the bootstrap again later to update.")
        CHOICE_CONTEXT_LINES=()

        case "$menu_choice" in
            0)
                # UPDATE
                local dirty_files
                dirty_files=$(test_git_clean "$spec_dir")
                if [[ -n "$dirty_files" ]]; then
                    echo ''
                    w_pad "$(printf "${C_YELLOW}!!  You have uncommitted changes in managed files:${C_RESET}")"
                    echo "$dirty_files" | head -10 | while IFS= read -r f; do
                        [[ -n "$f" ]] && w_pad "$(printf "${C_DIM}    %s${C_RESET}" "$f")" 4
                    done
                    local dirty_count
                    dirty_count=$(echo "$dirty_files" | grep -c . || true)
                    if (( dirty_count > 10 )); then
                        w_pad "$(printf "${C_DIM}    ... and %d more${C_RESET}" "$(( dirty_count - 10 ))")" 4
                    fi
                    echo ''
                    w_pad "The update will overwrite these files. Make sure your"
                    w_pad "Git repository is up to date so you can recover if needed."
                    echo ''

                    local confirm_choice
                    local -a dirty_choice_context=()
                    dirty_choice_context+=("$(printf "${C_YELLOW}!! You have uncommitted changes in managed files.${C_RESET}")")
                    local dirty_preview_count=0
                    while IFS= read -r dirty_path; do
                        [[ -n "$dirty_path" ]] || continue
                        dirty_choice_context+=("$(printf "${C_DIM}%s${C_RESET}" "$dirty_path")")
                        (( dirty_preview_count++ >= 4 )) && break
                    done <<< "$dirty_files"
                    if (( dirty_count > dirty_preview_count )); then
                        dirty_choice_context+=("$(printf "${C_DIM}... and %d more${C_RESET}" "$(( dirty_count - dirty_preview_count ))")")
                    fi
                    dirty_choice_context+=("The update will overwrite these files.")
                    dirty_choice_context+=("Make sure your Git repository is up to date so you can recover if needed.")
                    CHOICE_CONTEXT_LINES=("${dirty_choice_context[@]}")
                    confirm_choice=$(read_interactive_choice \
                        "How do you want to proceed?" \
                        1 \
                        "Continue anyway (I can recover with git)" \
                        "Abort (I will commit first)" \
                        -- \
                        "The update will proceed and overwrite the changed files. You can always use git checkout or git stash to recover them later." \
                        "Stops the update so you can commit or stash your changes first. Run the bootstrap again when ready.")
                    CHOICE_CONTEXT_LINES=()

                    if [[ "$confirm_choice" == "1" ]]; then
                        echo ''
                        w_pad "$(printf "${C_DIM}Update cancelled. Commit your changes and try again.${C_RESET}")"
                        remove_update_temp
                        return
                    fi
                else
                    echo ''
                    w_pad "$(printf "${C_GREEN}✓ Working tree is clean — safe to update.${C_RESET}")"
                fi

                echo ''
                w_pad "$(printf "${C_DIM}Downloading update files...${C_RESET}")"
                local source_dir
                source_dir=$(get_update_source)

                if [[ -z "$source_dir" ]] || [[ ! -d "$source_dir" ]]; then
                    w_pad "$(printf "${C_RED}Failed to download update source. Try again.${C_RESET}")"
                    remove_update_temp
                    return
                fi

                invoke_update "$spec_dir" "$source_dir"
                update_snf_file "$spec_dir" "$remote_version"
                remove_update_temp
                show_update_summary "$local_version" "$remote_version"

                # Offer VS Code reload
                if [[ -n "$HAS_CODE" ]]; then
                    local reload_choice
                    reload_choice=$(read_interactive_choice \
                        "VS Code needs to reload to apply agent/skill changes." \
                        0 \
                        "Reload VS Code now (reopens workspace)" \
                        "I will reload manually (Ctrl+Shift+P -> Reload Window)" \
                        -- \
                        "Opens the workspace file which will trigger VS Code to reload and pick up the updated agents, skills, and instructions." \
                        "You will need to manually reload VS Code by pressing Ctrl+Shift+P and typing Reload Window to apply the changes.")

                    if [[ "$reload_choice" == "0" ]] && ! $DRY_RUN; then
                        local ws_files
                        ws_files=$(find "$(dirname "$spec_dir")" -maxdepth 1 -name "*.code-workspace" -type f 2>/dev/null | head -1)
                        if [[ -n "$ws_files" ]]; then
                            code "$ws_files" --reuse-window 2>/dev/null &
                        fi
                    fi
                fi

                update_done=true
                ;;
            1)
                # VIEW CHANGELOG
                echo ''
                local cl_content
                cl_content=$(get_remote_changelog "$local_version" "$remote_version")
                if ui_is_fullscreen_redraw; then
                    local -a changelog_lines=()
                    if [[ -n "$cl_content" ]]; then
                        while IFS= read -r line; do
                            changelog_lines+=("$line")
                        done <<< "$cl_content"
                    else
                        changelog_lines+=("$(printf "${C_DIM}No changelog available. Check the GitHub releases page for details.${C_RESET}")")
                    fi
                    render_log_screen "Changelog: v${local_version} -> v${remote_version}" "${changelog_lines[@]}"
                elif [[ -n "$cl_content" ]]; then
                    printf "  ${C_CYAN}+--- Changelog: v%s -> v%s ---+${C_RESET}\n" "$local_version" "$remote_version"
                    while IFS= read -r line; do
                        printf "  ${C_DIM}|${C_RESET}  %s\n" "$line"
                    done <<< "$cl_content"
                    printf "  ${C_CYAN}+%s+${C_RESET}\n" "$(printf '%.0s-' {1..50})"
                else
                    w_pad "$(printf "${C_DIM}No changelog available. Check the GitHub releases page for details.${C_RESET}")"
                fi
                read_continue
                echo ''
                ;;
            2)
                # VIEW FILES THAT WILL CHANGE
                echo ''
                if ui_is_fullscreen_redraw; then
                    local -a file_lines=()
                    for mp in "${MANAGED_PATHS[@]}"; do
                        local full_path="${spec_dir}/${mp}"
                        if [[ -d "$full_path" ]]; then
                            local file_count
                            file_count=$(find "$full_path" -type f 2>/dev/null | wc -l | tr -d ' ')
                            file_lines+=("$(printf "%s/ ${C_DIM}(%s files)${C_RESET}" "$mp" "$file_count")")
                        elif [[ -f "$full_path" ]]; then
                            file_lines+=("$mp")
                        else
                            file_lines+=("$(printf "${C_GREEN}+ %s${C_RESET} ${C_DIM}(new)${C_RESET}" "$mp")")
                        fi
                    done
                    file_lines+=("")
                    file_lines+=("$(printf "${C_DIM}These paths will be overwritten. docs/spec/** is NOT affected.${C_RESET}")")
                    render_log_screen "Files managed by SPEC Next Flow" "${file_lines[@]}"
                else
                    printf "  ${C_CYAN}+--- Files managed by SPEC Next Flow ---+${C_RESET}\n"
                    for mp in "${MANAGED_PATHS[@]}"; do
                        local full_path="${spec_dir}/${mp}"
                        if [[ -d "$full_path" ]]; then
                            local file_count
                            file_count=$(find "$full_path" -type f 2>/dev/null | wc -l | tr -d ' ')
                            printf "  ${C_DIM}|${C_RESET}  ${C_CYAN}%s/${C_RESET}  ${C_DIM}(%s files)${C_RESET}\n" "$mp" "$file_count"
                        elif [[ -f "$full_path" ]]; then
                            printf "  ${C_DIM}|${C_RESET}  %s\n" "$mp"
                        else
                            printf "  ${C_DIM}|${C_RESET}  ${C_GREEN}+ %s${C_RESET}  ${C_DIM}(new)${C_RESET}\n" "$mp"
                        fi
                    done
                    printf "  ${C_CYAN}+%s+${C_RESET}\n" "$(printf '%.0s-' {1..35})"
                    echo ''
                    w_pad "$(printf "${C_DIM}These paths will be overwritten. docs/spec/** is NOT affected.${C_RESET}")"
                fi
                read_continue
                echo ''
                ;;
            3)
                # SKIP
                echo ''
                w_pad "$(printf "${C_DIM}Update skipped. Run bootstrap again when ready.${C_RESET}")"
                echo ''
                remove_update_temp
                update_done=true
                ;;
        esac
    done
}

# ═══════════════════════════════════════════════════════════════
# MODE DETECTION
# ═══════════════════════════════════════════════════════════════

detect_mode() {
    local script_dir
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    local spec_dir
    spec_dir="$(dirname "$script_dir")"
    local snf_path="${spec_dir}/${SPECKIT_FILE}"

    if [[ -f "$snf_path" ]]; then
        RUN_MODE="update"
        echo "$spec_dir"
    else
        RUN_MODE="install"
        echo ""
    fi
}

# ═══════════════════════════════════════════════════════════════
# MAIN
# ═══════════════════════════════════════════════════════════════

main() {
    UI_BACKEND=$(ui_detect_backend)
    if ui_is_full_tui; then
        USE_TUI=true
    else
        USE_TUI=false
    fi
    UPDATE_TMP_DIR=""

    if $DRY_RUN; then
        printf "${C_YELLOW}[DRY RUN] No files will be created or modified.${C_RESET}\n\n"
    fi

    if ! ui_is_fullscreen_redraw; then
        show_header
    fi

    local spec_dir
    spec_dir=$(detect_mode)

    if [[ "$RUN_MODE" == "update" ]]; then
        invoke_update_flow "$spec_dir"
    else
        test_prerequisites
        local wizard_step=1
        while (( wizard_step <= 5 )); do
            case $wizard_step in
                1)
                    CURRENT_STEP=1
                    get_project_config
                    [[ "$STEP_RESULT" == "back" ]] && wizard_step=1 || wizard_step=2
                    ;;
                2)
                    CURRENT_STEP=2
                    get_spec_config
                    [[ "$STEP_RESULT" == "back" ]] && wizard_step=1 || wizard_step=3
                    ;;
                3)
                    CURRENT_STEP=3
                    get_codebase_config
                    [[ "$STEP_RESULT" == "back" ]] && wizard_step=2 || wizard_step=4
                    ;;
                4)
                    CURRENT_STEP=4
                    get_extras_config
                    [[ "$STEP_RESULT" == "back" ]] && wizard_step=3 || wizard_step=5
                    ;;
                5)
                    CURRENT_STEP=5
                    show_confirmation_summary
                    if [[ "$STEP_RESULT" == "back" ]]; then
                        wizard_step=4
                    elif [[ "$STEP_RESULT" == "exit" ]]; then
                        echo ''
                        w_pad "$(printf "${C_DIM}Exited without changes.${C_RESET}")"
                        echo ''
                        return
                    else
                        wizard_step=6
                    fi
                    ;;
            esac
        done
        invoke_setup
    fi
}

main
