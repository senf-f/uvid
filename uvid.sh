#!/bin/bash

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/uvid.sh"

export LC_ALL="${LC_ALL:-en_US.UTF-8}"

UVID_DIR="${UVID_DIR:-$HOME/.uvid}"
mkdir -p "$UVID_DIR"

get_device() {
    local device=""
    if [ -n "$UVID_DEVICE" ]; then
        device="$UVID_DEVICE"
    elif [ -f "$UVID_DIR/.uvid-device" ]; then
        device=$(cat "$UVID_DIR/.uvid-device")
    else
        device=$(hostname 2>/dev/null | tr '[:upper:]' '[:lower:]')
    fi
    if [ -n "$device" ] && [[ ! "$device" =~ ^[a-z0-9-]+$ ]]; then
        device=""
    fi
    echo "$device"
}

show_help() {
    echo "uvid - log timestamped entries to a monthly log file"
    echo ""
    echo "Usage:"
    echo "  uvid \"text entry\" [-s \"source\"] [-a \"author\"]"
    echo "  uvid              (interactive mode)"
    echo "  uvid -i \"idea\"    (write to the Ideje log, like the bot's Ideje book)"
    echo ""
    echo "Arguments:"
    echo "  \"text entry\"      The text to log (required)"
    echo "  -s \"source\"       Source of the entry (optional)"
    echo "  -a \"author\"       Author of the entry (optional)"
    echo "  -i, --ideja       Log to ideje_MM-YYYY_uvid.log as [ja] (Ideje); -a/-s override"
    echo ""
    echo "Flags:"
    echo "  --list [n]        Show last n entries from this month's log (default: 10)"
    echo "  --search \"term\"   Search all log files for a term"
    echo "  --edit            Edit an existing entry"
    echo "  --delete          Delete an existing entry"
    echo "  --export          Export entries to Markdown"
    echo "    --search \"term\"   Filter by text"
    echo "    --author \"name\"   Filter by author"
    echo "    --year YYYY       Filter by year"
    echo "    --from/--to       Filter by date range (DD.MM.YYYY)"
    echo "  --sync            Sync logs with VPS"
    echo "  --set-device name Set device name for this machine"
    echo "  --verbose         Show device tags in list/search output"
    echo "  --install         Install uvid to /usr/local/bin"
    echo "  --help, -h        Show this help message"
    echo ""
    echo "Log file: ~/.uvid/MM-YYYY_uvid.log"
    echo ""
    echo "Example:"
    echo "  uvid \"some insight\" -s \"book title\" -a \"John Doe\""
}

do_install() {
    local target="/usr/local/bin/uvid"
    if cp "$SCRIPT_PATH" "$target" && chmod +x "$target" 2>/dev/null; then
        echo "Installed to $target"
    else
        echo "Permission denied. Try:"
        echo "  sudo cp \"$SCRIPT_PATH\" $target && sudo chmod +x $target"
    fi
}

# ---- Log store: owns file naming, ordering, and rewrites ----
# Log file = [stream_]MM-YYYY_uvid.log; the main Stream has no prefix. See CONTEXT.md.

# $1 = optional Stream name, e.g. "ideje"
current_log() { echo "$UVID_DIR/${1:+${1}_}$(date +'%m-%Y')_uvid.log"; }

# This month's Entries from every Stream, by timestamp. Returns 1 if the month has no Log file.
current_entries() {
    local f found=()
    for f in "$UVID_DIR"/{,*_}"$(date +'%m-%Y')"_uvid.log; do [ -f "$f" ] && found+=("$f"); done
    [ ${#found[@]} -eq 0 ] && return 1
    awk 'NF' "${found[@]}" | LC_ALL=C sort -s -t ' ' -k1.2,1.3 -k2,2
}

# Log files oldest first (year, month, stream), optionally one year only. Ignores legacy yearly files.
all_logs() {
    local f name
    for f in "$UVID_DIR"/*_uvid.log; do
        name="${f##*/}"
        [[ "$name" =~ ^([a-z]+_)?([0-9]{2})-([0-9]{4})_uvid\.log$ ]] || continue
        [ -n "$1" ] && [ "${BASH_REMATCH[3]}" != "$1" ] && continue
        printf '%s%s\t%s\t%s\n' "${BASH_REMATCH[3]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]:-0}" "$f"
    done | LC_ALL=C sort | cut -f3-
}

# Replace the first Entry equal to $1 with $2, or delete it when $2 is omitted. Returns 1 if not found.
replace_line() {
    local f tmp
    while IFS= read -r f; do
        grep -qFx -- "$1" "$f" || continue
        tmp=$(mktemp) && cp -p "$f" "$tmp"
        OLD="$1" NEW="$2" DEL="$#" awk '
            !done && $0 == ENVIRON["OLD"] { done = 1; if (ENVIRON["DEL"] == 1) next; $0 = ENVIRON["NEW"] }
            { print }' "$f" > "$tmp" && mv "$tmp" "$f"
        return 0
    done < <(all_logs)
    return 1
}

# ---- Commands ----

show_list() {
    local n="${1:-10}"
    local verbose="$2"
    local entries
    if ! entries=$(current_entries); then
        echo "No log file found for this month."
        exit 0
    fi
    echo "Last $n entries from $(date +'%m-%Y'):"
    echo ""
    if [ "$verbose" = "true" ]; then
        tail -n "$n" <<< "$entries"
    else
        tail -n "$n" <<< "$entries" | strip_display_tags
    fi
}

do_search() {
    local term="$1"
    local verbose="$2"
    if [ -z "$term" ]; then
        echo "Usage: uvid --search \"term\""
        exit 1
    fi
    local logs
    mapfile -t logs < <(all_logs)
    if [ ${#logs[@]} -eq 0 ]; then
        echo "No log files found."
        exit 0
    fi
    if [ "$verbose" = "true" ]; then
        grep -Hi --color=always -- "$term" "${logs[@]}"
    else
        grep -Hi --color=always -- "$term" "${logs[@]}" | strip_display_tags
    fi
}

log_entry() {
    local entry="$1"
    local log_file=$(current_log "$2")
    echo "$entry" >> "$log_file"
    echo ""
    echo "Logged: $entry"
    echo "File:   $log_file"
}

collapse_ws() {
    local words
    read -rd '' -a words <<< "$1"
    local IFS=' '
    echo "${words[*]}"
}

# Always writes both fields (placeholders when empty) so a trailing (...) in text can't be mistaken for the source.
format_entry() {
    local ts="$1" text author source device="$5"
    text=$(collapse_ws "$2")
    author=$(collapse_ws "${3//]/}")
    source=$(collapse_ws "${4//)/}")
    local entry="[$ts] $text [${author:-.}] (${source:--})"
    [ -n "$device" ] && entry="$entry {$device}"
    echo "$entry"
}

parse_entry() {
    local line="$1"
    p_timestamp=""
    p_source=""
    p_author=""
    p_device=""
    local ts_re='^\[([0-9.]+[[:space:]][0-9:]+)\]'
    if [[ "$line" =~ $ts_re ]]; then
        p_timestamp="${BASH_REMATCH[1]}"
    fi

    # Strip timestamp using substring arithmetic (avoids glob [...] interpretation)
    local rest="$line"
    if [ -n "$p_timestamp" ]; then
        rest="${rest:${#p_timestamp}+3}"
    fi

    # Extract device tag (trailing {name})
    local dev_re='[{]([^}]+)[}]$'
    if [[ "$rest" =~ $dev_re ]]; then
        p_device="${BASH_REMATCH[1]}"
        local dev_suffix=" {$p_device}"
        rest="${rest:0:${#rest}-${#dev_suffix}}"
    fi

    local src_re='[(]([^)]+)[)]$'
    if [[ "$rest" =~ $src_re ]]; then
        p_source="${BASH_REMATCH[1]}"
        local src_suffix=" ($p_source)"
        rest="${rest:0:${#rest}-${#src_suffix}}"
    fi

    local auth_re='[[]([^]]+)[]]$'
    if [[ "$rest" =~ $auth_re ]]; then
        p_author="${BASH_REMATCH[1]}"
        local auth_suffix=" [$p_author]"
        rest="${rest:0:${#rest}-${#auth_suffix}}"
    fi

    p_text="${rest%"${rest##*[![:space:]]}"}"
    [ "$p_author" = "." ] && p_author=""
    [ "$p_source" = "-" ] && p_source=""
}

strip_display_tags() {
    sed -E 's/ \{[a-z0-9-]+\}$//; s/ \(-\)$//; s/ \[\.\]( \([^)]*\))?$/\1/'
}

pick_entry() {
    echo "Browse recent or search? (B/s)"
    read -p "> " mode
    [ -z "$mode" ] && mode="b"

    local entries=() recent logs

    if [[ "$mode" == "s" ]]; then
        read -p "Search term: " term
        mapfile -t logs < <(all_logs)
        if [ ${#logs[@]} -eq 0 ]; then
            echo "No log files found."
            exit 0
        fi
        mapfile -t entries < <(grep -ih -- "$term" "${logs[@]}")
        if [ ${#entries[@]} -eq 0 ]; then
            echo "No matches found."
            exit 0
        fi
    else
        if ! recent=$(current_entries); then
            echo "No log file found for this month."
            exit 0
        fi
        [ -n "$recent" ] && mapfile -t entries < <(tail -n 10 <<< "$recent")
        if [ ${#entries[@]} -eq 0 ]; then
            echo "No entries found."
            exit 0
        fi
    fi

    echo ""
    for i in "${!entries[@]}"; do
        echo "  $((i + 1)). ${entries[$i]}"
    done
    echo ""
    read -p "Select entry number: " selection

    if ! [[ "$selection" =~ ^[0-9]+$ ]] || [ "$selection" -lt 1 ] || [ "$selection" -gt ${#entries[@]} ]; then
        echo "Invalid selection."
        exit 1
    fi

    picked_line="${entries[$((selection - 1))]}"
}

do_edit() {
    pick_entry
    parse_entry "$picked_line"

    echo ""
    echo "Editing entry. Press Enter to keep current value."
    echo ""

    local display_author="${p_author:-(none)}"
    local display_source="${p_source:-(none)}"

    IFS= read -rp "Text [$p_text]: " new_text
    IFS= read -rp "Author [$display_author]: " new_author
    IFS= read -rp "Source [$display_source]: " new_source

    # Enter=keep; space-only clears (format_entry collapses it to empty)
    local new_entry=$(format_entry "$p_timestamp" "${new_text:-$p_text}" \
        "${new_author:-$p_author}" "${new_source:-$p_source}" "$p_device")

    replace_line "$picked_line" "$new_entry"

    echo ""
    echo "Updated: $new_entry"
}

do_delete() {
    pick_entry

    echo ""
    echo "  $picked_line"
    echo ""
    read -p "Delete this entry? (Y/n) " confirm

    if [[ -n "$confirm" && "$confirm" != "y" ]]; then
        echo "Cancelled."
        exit 0
    fi

    replace_line "$picked_line"

    echo "Deleted."
}

do_export() {
    shift # consume --export
    local filter_search="" filter_author="" filter_year="" filter_from="" filter_to=""

    while [[ "$#" -gt 0 ]]; do
        case $1 in
            --search) shift; filter_search="$1" ;;
            --author) shift; filter_author="$1" ;;
            --year)   shift; filter_year="$1" ;;
            --from)   shift; filter_from="$1" ;;
            --to)     shift; filter_to="$1" ;;
            *) echo "Unknown export option: $1"; exit 1 ;;
        esac
        shift
    done

    # Validate: --year and --from/--to are mutually exclusive
    if [ -n "$filter_year" ] && { [ -n "$filter_from" ] || [ -n "$filter_to" ]; }; then
        echo "Error: --year and --from/--to cannot be combined."
        exit 1
    fi

    # Validate: --from and --to must come together
    if { [ -n "$filter_from" ] && [ -z "$filter_to" ]; } || { [ -z "$filter_from" ] && [ -n "$filter_to" ]; }; then
        echo "Error: --from and --to must both be provided."
        exit 1
    fi

    # Collect log files
    local log_files
    mapfile -t log_files < <(all_logs "$filter_year")

    if [ ${#log_files[@]} -eq 0 ]; then
        echo "No entries found matching the given filters."
        return
    fi

    # Convert DD.MM.YYYY to YYYYMMDD integer
    date_to_int() {
        local d="$1"
        echo "${d:6:4}${d:3:2}${d:0:2}"
    }

    local from_int="" to_int=""
    if [ -n "$filter_from" ]; then
        from_int=$(date_to_int "$filter_from")
        to_int=$(date_to_int "$filter_to")
    fi

    # Collect matching entries
    local matched=()
    for file in "${log_files[@]}"; do
        while IFS= read -r line; do
            [ -z "$line" ] && continue

            # Search filter
            if [ -n "$filter_search" ]; then
                echo "$line" | grep -qi "$filter_search" || continue
            fi

            parse_entry "$line"

            # Author filter
            if [ -n "$filter_author" ]; then
                local lower_author=$(echo "$p_author" | tr '[:upper:]' '[:lower:]')
                local lower_filter=$(echo "$filter_author" | tr '[:upper:]' '[:lower:]')
                [ "$lower_author" != "$lower_filter" ] && continue
            fi

            # Date range filter
            if [ -n "$from_int" ]; then
                local ts_date="${p_timestamp:0:10}"
                local entry_int=$(date_to_int "$ts_date")
                [ "$entry_int" -lt "$from_int" ] && continue
                [ "$entry_int" -gt "$to_int" ] && continue
            fi

            matched+=("$line")
        done < "$file"
    done

    if [ ${#matched[@]} -eq 0 ]; then
        echo "No entries found matching the given filters."
        return
    fi

    # Build header title
    local title="# Uvid Export"
    local parts=()
    if [ -n "$filter_year" ]; then
        parts+=("$filter_year")
    elif [ -n "$filter_from" ]; then
        parts+=("$filter_from – $filter_to")
    fi
    [ -n "$filter_author" ] && parts+=("$filter_author")
    [ -n "$filter_search" ] && parts+=("\"$filter_search\"")
    if [ ${#parts[@]} -gt 0 ]; then
        local joined=$(IFS=', '; echo "${parts[*]}")
        title="$title — $joined"
    fi

    local export_date=$(date +'%d.%m.%Y')
    local export_file="uvid_export_$(date +'%Y-%m-%d').md"

    {
        echo "$title"
        echo "> ${#matched[@]} entries | Exported $export_date"
        echo ""
        echo "---"

        for line in "${matched[@]}"; do
            parse_entry "$line"
            echo ""
            echo "**[${p_timestamp}]** $p_text"

            if [ -n "$p_author" ] && [ -n "$p_source" ]; then
                echo "- Author: $p_author | Source: $p_source"
            elif [ -n "$p_author" ]; then
                echo "- Author: $p_author"
            elif [ -n "$p_source" ]; then
                echo "- Source: $p_source"
            fi
            if [ -n "$p_device" ]; then
                echo "- Device: $p_device"
            fi
        done
    } > "$export_file"

    echo "Exported ${#matched[@]} entries to $export_file"
}

# Sourced (e.g. by tests): expose functions only
[[ "${BASH_SOURCE[0]}" != "$0" ]] && return 0

# Set by uvid.ps1: each arg terminated by \x1f (Git Bash would strip quotes from argv).
if [ -n "${UVID_ARGS+x}" ]; then
    mapfile -d $'\x1f' -t _args < <(printf '%s' "$UVID_ARGS")
    unset UVID_ARGS
    set -- "${_args[@]}"
fi

timestamp=$(date +'%d.%m.%Y %H:%M:%S')

# Handle special flags
case $1 in
    --help|-h)
        show_help; exit 0 ;;
    --install)
        do_install; exit 0 ;;
    --list)
        n=10
        verbose=false
        shift
        [[ "$1" =~ ^[0-9]+$ ]] && { n="$1"; shift; }
        [[ "$1" == "--verbose" ]] && verbose=true
        show_list "$n" "$verbose"; exit 0 ;;
    --search)
        shift; term="$1"; shift
        verbose=false
        [[ "$1" == "--verbose" ]] && verbose=true
        do_search "$term" "$verbose"; exit 0 ;;
    --edit)
        do_edit; exit 0 ;;
    --delete)
        do_delete; exit 0 ;;
    --export)
        do_export "$@"; exit 0 ;;
    --sync)
        SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        bash "$SCRIPT_DIR/uvid-sync.sh"; exit $? ;;
    --set-device)
        device_name="$2"
        if [ -z "$device_name" ] || [[ ! "$device_name" =~ ^[a-z0-9-]+$ ]]; then
            echo "Invalid device name. Use lowercase letters, numbers, and hyphens only."
            exit 1
        fi
        echo "$device_name" > "$UVID_DIR/.uvid-device"
        echo "Device set to: $device_name"
        exit 0 ;;
esac

# -i/--ideja: the Ideje Stream, same author/source as the bot's built-in Ideje book.
stream=""
rest=()
for arg in "$@"; do
    case $arg in
        -i|--ideja) stream="ideje" ;;
        *) rest+=("$arg") ;;
    esac
done
set -- "${rest[@]}"

if [[ "$#" -eq 0 ]]; then
    read -p "Text: " text_entry
    if [ -z "$text_entry" ]; then
        echo "Text entry is required."
        exit 1
    fi
    if [ -z "$stream" ]; then
        read -p "Source [-]: " source_text
        read -p "Author [.]: " author
    fi
else
    while [[ "$#" -gt 0 ]]; do
        case $1 in
            -s) shift; source_text="$1" ;;
            -a) shift; author="$1" ;;
            -*) echo "Unknown flag: $1"; echo "Run 'uvid --help' for usage."; exit 1 ;;
            *)  text_entry="$1" ;;
        esac
        shift
    done

    if [ -z "$text_entry" ]; then
        echo "Usage: uvid \"some text entry\" -s \"source\" -a \"author\""
        exit 1
    fi
fi

if [ "$stream" = "ideje" ]; then
    author="${author-ja}"
    source_text="${source_text-Ideje}"
fi

log_entry "$(format_entry "$timestamp" "$text_entry" "$author" "$source_text" "$(get_device)")" "$stream"
