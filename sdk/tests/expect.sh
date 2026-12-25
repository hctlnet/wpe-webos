# SPDX-License-Identifier: GPL-3.0-or-later
# The checks include this file (". tests/expect.sh"), so that they fail by themselves when
# something is missing in the log of a run:
#   expect LOG TEXT...
expect() {
    log=$1 missing=0
    shift
    for text in "$@"; do
        grep -qF -- "$text" "$log" || { echo "WRONG: the log lacks \"$text\""; missing=1; }
    done
    [ $missing = 0 ] || exit 1
    echo "everything expected is there"
}
