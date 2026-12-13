#!/usr/bin/env bash
# ==============================================================
#  Personal Expense Tracker - console based, menu driven (Linux)
#
#  Group members
#    Muhammad Asim Khan (Leader)   
#    Hafiz Abdullah                
#    Umar Farooq                   
#    Zain Ahmed                    
#    Hassan Ahmed Siddiqui         
#
#  Run:  bash expense_tracker.sh
#  Data is kept in ~/expense_tracker (override with EXPENSE_DIR).
#  Record format:  id|date|category|amount|description
# ==============================================================

set -u

DATA_DIR="${EXPENSE_DIR:-$HOME/expense_tracker}"
[[ "$DATA_DIR" == /* ]] || DATA_DIR="./$DATA_DIR"   # awk must not read "a=b" as a variable
DATA_FILE="$DATA_DIR/expenses.db"
BUDGET_FILE="$DATA_DIR/budget.txt"
TMP_FILE=""
ANSWER=""

# awk rule shared by all readers: is the current line a usable record?
MAX_ID_DIGITS=15                 # 15 digits are still exact numbers in awk
# shellcheck disable=SC2016  # $1, $2... belong to awk, not to the shell
AWK_VALID='
function id_fits(s) { return length(s) <= digits }
function valid(    y, m, d, last) {
    if (NF != 5 || $1 !~ /^[1-9][0-9]*$/ || !id_fits($1)) return 0
    if ($2 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) return 0
    y = substr($2, 1, 4) + 0; m = substr($2, 6, 2) + 0; d = substr($2, 9, 2) + 0
    if (m < 1 || m > 12 || d < 1) return 0
    last = (m == 4 || m == 6 || m == 9 || m == 11) ? 30 : 31
    if (m == 2) last = ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0) ? 29 : 28
    if (d > last || $3 == "" || $5 == "") return 0
    return ($4 ~ /^[0-9]+(\.[0-9][0-9]?)?$/ && length($4) <= 15 && $4 + 0 > 0)
}
'

# ---------------------------- Setup ---------------------------

die() {
    printf 'Error: %s\n' "$1" >&2
    exit 1
}

cleanup() {
    [ -n "$TMP_FILE" ] && rm -f -- "$TMP_FILE"
}

discard_tmp() {
    [ -n "$TMP_FILE" ] && rm -f -- "$TMP_FILE"
    TMP_FILE=""
}

new_tmp() {
    TMP_FILE="$(mktemp "$DATA_DIR/.expense-tmp.XXXXXX")" || { TMP_FILE=""; return 1; }
}

# Atomically replaces file $1 with the temporary file
commit_tmp() {
    mv -- "$TMP_FILE" "$1" || { discard_tmp; return 1; }
    TMP_FILE=""
}

init_storage() {
    umask 077                       # data is private to this user
    mkdir -p -- "$DATA_DIR" || die "cannot create $DATA_DIR"
    # Never change the permissions of a shared or someone else's directory
    if [ ! -O "$DATA_DIR" ] || [ -k "$DATA_DIR" ]; then
        die "$DATA_DIR is shared or not owned by you; choose a private directory"
    fi
    chmod 700 -- "$DATA_DIR" || die "cannot secure $DATA_DIR"

    local file
    for file in "$DATA_FILE" "$BUDGET_FILE"; do
        [ ! -e "$file" ] || [ -f "$file" ] || die "$file is not a regular file"
    done
    touch -- "$DATA_FILE" || die "cannot write $DATA_FILE"
    chmod 600 -- "$DATA_FILE" || die "cannot secure $DATA_FILE"
    if [ -e "$BUDGET_FILE" ]; then
        chmod 600 -- "$BUDGET_FILE" || die "cannot secure $BUDGET_FILE"
    fi

    # Only one copy of the program may change the data at a time
    if command -v flock >/dev/null 2>&1; then
        exec 9>"$DATA_DIR/.lock" || die "cannot create lock file"
        flock -n 9 || die "the tracker is already running in another terminal"
        rm -f -- "$DATA_DIR"/.expense-tmp.*    # left over after a crash
    else
        echo "Warning: 'flock' not found. Do not run two copies at once." >&2
    fi
}

# ------------------------ Input helpers -----------------------

# Reads one line into ANSWER, trimmed and without control characters
ask() {
    if [ -t 0 ]; then
        IFS= read -r -e -p "$1" ANSWER || { echo; echo "Input closed. Goodbye."; exit 0; }
    else
        printf '%s' "$1"
        IFS= read -r ANSWER || { echo; echo "Input closed. Goodbye."; exit 0; }
    fi
    ANSWER="${ANSWER//$'\t'/ }"
    ANSWER="${ANSWER//[[:cntrl:]]/}"
    ANSWER="${ANSWER#"${ANSWER%%[![:space:]]*}"}"
    ANSWER="${ANSWER%"${ANSWER##*[![:space:]]}"}"
}

valid_amount() {
    [[ "$1" =~ ^[0-9]{1,9}(\.[0-9]{1,2})?$ ]] || return 1
    [[ "$1" =~ [1-9] ]]             # must be greater than zero
}

valid_date() {
    [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
    [ "$(date -u -d "$1" +%F 2>/dev/null)" = "$1" ]
}

valid_month() {
    [[ "$1" =~ ^[0-9]{4}-(0[1-9]|1[0-2])$ ]]
}

format_amount() {
    LC_ALL=C awk -v a="$1" 'BEGIN { printf "%.2f", a }'
}

# In the get_* functions, $1 is the current value (empty when adding).
# Pressing Enter keeps the current value during an update.

get_amount() {
    while true; do
        ask "Amount${1:+ [$1]}: "
        [ -z "$ANSWER" ] && ANSWER="$1"
        if valid_amount "$ANSWER"; then
            ANSWER="$(format_amount "$ANSWER")"
            return
        fi
        echo "  Enter a number above 0 (up to 2 decimals), e.g. 250 or 99.50"
    done
}

get_category() {
    while true; do
        ask "Category (Food, Travel, Bills...)${1:+ [$1]}: "
        [ -z "$ANSWER" ] && ANSWER="$1"
        if [ -z "$ANSWER" ]; then
            echo "  Category cannot be empty."
        elif [[ "$ANSWER" == *"|"* ]]; then
            echo "  The character | is not allowed."
        elif [ "${#ANSWER}" -gt 20 ]; then
            echo "  Keep the category to 20 characters or fewer."
        else
            return
        fi
    done
}

get_date() {
    local def="${1:-$(date +%F)}"
    while true; do
        ask "Date YYYY-MM-DD [$def]: "
        [ -z "$ANSWER" ] && ANSWER="$def"
        valid_date "$ANSWER" && return
        echo "  Invalid date. Example: 2026-12-31"
    done
}

get_description() {
    while true; do
        ask "Description${1:+ [$1]}: "
        [ -z "$ANSWER" ] && ANSWER="$1"
        if [ -z "$ANSWER" ]; then
            echo "  Description cannot be empty."
        elif [[ "$ANSWER" == *"|"* ]]; then
            echo "  The character | is not allowed."
        else
            return
        fi
    done
}

# ------------------------ Data helpers ------------------------

# Prints only the usable records (Windows line endings are stripped)
valid_records() {
    LC_ALL=C awk -F'|' -v digits="$MAX_ID_DIGITS" "$AWK_VALID"'{ sub(/\r$/, "") } valid()' "$DATA_FILE"
}

# Warns about lines that are ignored and about repeated IDs
report_problems() {
    LC_ALL=C awk -F'|' -v digits="$MAX_ID_DIGITS" "$AWK_VALID"'
        { sub(/\r$/, "") }
        /^[ \t]*$/ { next }
        !valid() { bad = bad " " NR; next }
        seen[$1]++ == 1 { dup = dup " " $1 }
        END {
            if (bad != "") print "Warning: ignoring invalid line(s) in the data file:" bad
            if (dup != "") print "Warning: duplicate ID(s) in the data file:" dup
        }' "$DATA_FILE"
}

has_records() {
    [ -n "$(valid_records)" ]
}

# Looks at every numbered line, even damaged ones, so IDs are not reused.
# Fails instead of creating an ID longer than the limit.
next_id() {
    LC_ALL=C awk -F'|' -v digits="$MAX_ID_DIGITS" "$AWK_VALID"'
        $1 ~ /^[0-9]+$/ {
            n = $1; sub(/^0+/, "", n)
            if (id_fits(n) && n+0 > max) max = n+0
        }
        END {
            id = sprintf("%.0f", max+1)
            if (!id_fits(id)) exit 1
            print id
        }' "$DATA_FILE"
}

# Prints the first record with the given id; fails if it does not exist
find_record() {
    valid_records | LC_ALL=C awk -F'|' -v id="$1" \
        '!found && $1 "" == id "" { print; found = 1 } END { exit !found }'
}

# Appends one line through a temporary file, so a failure cannot leave
# half a record. Also repairs a missing newline at the end of the file.
append_record() {
    new_tmp || return 1
    { cp -- "$DATA_FILE" "$TMP_FILE" &&
      { [ -z "$(tail -c 1 -- "$TMP_FILE")" ] || echo >> "$TMP_FILE"; } &&
      printf '%s\n' "$1" >> "$TMP_FILE"; } || { discard_tmp; return 1; }
    commit_tmp "$DATA_FILE"
}

# Formats records from standard input as a table
print_table() {
    LC_ALL=C awk -F'|' '
        BEGIN {
            printf "%-5s %-11s %-20s %14s  %s\n", "ID", "Date", "Category", "Amount", "Description"
            print "--------------------------------------------------------------------------"
        }
        {
            printf "%-5s %-11s %-20s %14.2f  %s\n", $1, $2, $3, $4, $5
            total += $4; count++
        }
        END {
            print "--------------------------------------------------------------------------"
            printf "Records: %d    Total: %.2f\n", count, total
        }'
}

# Replaces the first record with id $1 by line $2 (deletes it if $2 is empty).
# Writes to a temporary file first so the data is never left half written.
rewrite_record() {
    new_tmp || return 1
    NEW_LINE="$2" LC_ALL=C awk -F'|' -v id="$1" -v digits="$MAX_ID_DIGITS" "$AWK_VALID"'
        {
            raw = $0; sub(/\r$/, "")
            if (!done && valid() && $1 "" == id "") {
                done = 1
                if (ENVIRON["NEW_LINE"] != "") print ENVIRON["NEW_LINE"]
                next
            }
            print raw
        }' "$DATA_FILE" > "$TMP_FILE" || { discard_tmp; return 1; }
    commit_tmp "$DATA_FILE"
}

# Asks for an existing id; sets RECORD. Returns 1 if cancelled or not found.
select_record() {
    if ! has_records; then
        echo "No expenses recorded yet."
        return 1
    fi
    ask "Enter expense ID (Enter to cancel): "
    [ -z "$ANSWER" ] && return 1
    if ! [[ "$ANSWER" =~ ^[0-9]+$ && ${#ANSWER} -le $MAX_ID_DIGITS && "$ANSWER" =~ [1-9] ]]; then
        echo "Invalid ID. Enter a whole number, 1 or higher."
        return 1
    fi
    ANSWER=$((10#$ANSWER))
    if ! RECORD="$(find_record "$ANSWER")"; then
        echo "No expense found with ID $ANSWER."
        return 1
    fi
    echo
    printf '%s\n' "$RECORD" | print_table
}

# Total of all expenses, or of one month if $1 is YYYY-MM
sum_expenses() {
    valid_records | LC_ALL=C awk -F'|' -v m="$1" \
        'm == "" || substr($2, 1, 7) == m { t += $4 } END { printf "%.2f", t }'
}

# ------------------------- Functions --------------------------

category_totals() {
    echo "--- Expenses by Category ---"

    if ! has_records; then
        echo "No expenses recorded yet."
        return
    fi

    valid_records | LC_ALL=C awk -F'|' '
        {
            category = tolower($3)
            total[category] += $4

            if (!(category in original))
                original[category] = $3
        }

        END {
            printf "\n%-20s %12s\n", "Category", "Total"
            print "------------------------------------"

            for (category in total) {
                printf "%-20s %12.2f\n", original[category], total[category]
            }

            print "------------------------------------"
        }
    '
}

add_expense() {                                     
    local amount category day description id
    echo "--- Add New Expense ---"
    get_amount "";      amount="$ANSWER"
    get_category "";    category="$ANSWER"
    get_date "";        day="$ANSWER"
    get_description ""; description="$ANSWER"
    if ! id="$(next_id)"; then
        echo "Could not save the expense: no new ID available (limit is $MAX_ID_DIGITS digits)."
    elif append_record "$id|$day|$category|$amount|$description"; then
        echo "Expense saved with ID $id."
    else
        echo "Could not save the expense."
    fi
}

view_expenses() {                                   
    echo "--- All Expenses ---"
    report_problems
    if ! has_records; then
        echo "No expenses recorded yet."
        return
    fi
    valid_records | LC_ALL=C sort -t'|' -k2,2 -k1,1n | print_table
}

search_expense() {                                  
    local mode term result
    echo "--- Search Expense ---"
    if ! has_records; then
        echo "No expenses recorded yet."
        return
    fi
    echo "1) By keyword   2) By category   3) By date"
    ask "Choose (1-3): "
    mode="$ANSWER"
    case "$mode" in
        1) ask "Keyword: " ;;
        2) ask "Category: " ;;
        3) ask "Date (YYYY-MM-DD) or month (YYYY-MM): " ;;
        *) echo "Invalid choice."; return ;;
    esac
    term="$ANSWER"
    if [ -z "$term" ]; then
        echo "Search text cannot be empty."
        return
    fi
    if [ "$mode" = 3 ] && ! valid_date "$term" && ! valid_month "$term"; then
        echo "Invalid date or month."
        return
    fi
    # Plain text matching (no regex), so symbols like . or * are safe
    result="$(valid_records | TERM_Q="$term" awk -F'|' -v mode="$mode" '
        BEGIN { q = tolower(ENVIRON["TERM_Q"]) }
        mode == 1 && (index(tolower($3), q) || index(tolower($5), q))
        mode == 2 && tolower($3) == q
        mode == 3 && index($2, q) == 1
    ')"
    if [ -z "$result" ]; then
        echo "No matching expenses found."
    else
        printf '%s\n' "$result" | print_table
    fi
}

update_expense() {                                  
    local id day category amount description
    echo "--- Update Expense ---"
    select_record || return 0
    IFS='|' read -r id day category amount description <<< "$RECORD"
    echo "Press Enter to keep the current value."
    get_amount "$amount";           amount="$ANSWER"
    get_category "$category";       category="$ANSWER"
    get_date "$day";                day="$ANSWER"
    get_description "$description"; description="$ANSWER"
    if rewrite_record "$id" "$id|$day|$category|$amount|$description"; then
        echo "Expense $id updated."
    else
        echo "Update failed. Your data was not changed."
    fi
}

delete_expense() {                                  
    local id
    echo "--- Delete Expense ---"
    select_record || return 0
    id="${RECORD%%|*}"
    ask "Delete this expense? (y/N): "
    if [[ "$ANSWER" != [yY] ]]; then
        echo "Cancelled."
    elif rewrite_record "$id" ""; then
        echo "Expense $id deleted."
    else
        echo "Delete failed. Your data was not changed."
    fi
}

total_expenses() {                                  
    while true; do
        echo
        echo "--- Calculate Total Expenses ---"
        echo "1) Total by Category"
        echo "2) Final Total"
        echo "3) Back to Main Menu"

        ask "Choose an option (1-3): "

        case "$ANSWER" in
            1)
                category_totals
                ;;
            2)
                echo
                echo "--- Final Total ---"
                report_problems
                echo "Overall Expenses: $(sum_expenses "")"
                ;;
            3)
                return
                ;;
            *)
                echo "Invalid choice."
                ;;
        esac
    done
}

set_budget() {                                      
    echo "--- Set Monthly Budget ---"
    ask "Monthly budget (Enter to cancel): "
    if [ -z "$ANSWER" ]; then
        echo "Cancelled."
    elif ! valid_amount "$ANSWER"; then
        echo "Invalid amount. Budget not changed."
    else
        ANSWER="$(format_amount "$ANSWER")"
        if new_tmp && printf '%s\n' "$ANSWER" > "$TMP_FILE" && commit_tmp "$BUDGET_FILE"; then
            echo "Monthly budget set to $ANSWER."
        else
            discard_tmp
            echo "Could not save the budget."
        fi
    fi
}

remaining_budget() {                                
    local budget="" month spent
    echo "--- Remaining Budget ---"
    if [ ! -e "$BUDGET_FILE" ]; then
        echo "No budget set. Use option 7 first."
        return
    fi
    IFS= read -r budget < "$BUDGET_FILE"
    budget="${budget%$'\r'}"
    if ! valid_amount "$budget"; then
        echo "The budget file is invalid. Use option 7 to set the budget again."
        return
    fi
    report_problems
    month="$(date +%Y-%m)"
    ask "Month YYYY-MM [$month]: "
    [ -n "$ANSWER" ] && month="$ANSWER"
    if ! valid_month "$month"; then
        echo "Invalid month."
        return
    fi
    spent="$(sum_expenses "$month")"
    LC_ALL=C awk -v b="$budget" -v s="$spent" 'BEGIN {
        r = sprintf("%.2f", b - s) + 0
        printf "Budget    : %.2f\nSpent     : %.2f\n", b, s
        if (r > 0)       printf "Remaining : %.2f\n", r
        else if (r == 0) print  "Remaining : 0.00 (budget fully used)"
        else             printf "WARNING: budget exceeded by %.2f\n", -r
    }'
}

# ------------------------- Main menu --------------------------

show_menu() {
    cat <<'MENU'

========================================
       PERSONAL EXPENSE TRACKER
========================================
  1. Add New Expense
  2. View All Expenses
  3. Search Expense
  4. Update Expense
  5. Delete Expense
  6. Calculate Total Expenses
  7. Set Monthly Budget
  8. Check Remaining Budget
  9. Exit
========================================
MENU
}

main() {
    trap cleanup EXIT
    trap 'echo; echo "Interrupted. Goodbye."; exit 130' INT
    trap 'exit 143' TERM
    init_storage
    report_problems
    while true; do
        show_menu
        ask "Enter your choice (1-9): "
        echo
        case "$ANSWER" in
            1) add_expense ;;
            2) view_expenses ;;
            3) search_expense ;;
            4) update_expense ;;
            5) delete_expense ;;
            6) total_expenses ;;
            7) set_budget ;;
            8) remaining_budget ;;
            9) echo "Thank you for using Personal Expense Tracker. Goodbye!"; exit 0 ;;
            *) echo "Invalid choice. Please enter a number from 1 to 9." ;;
        esac
    done
}

main