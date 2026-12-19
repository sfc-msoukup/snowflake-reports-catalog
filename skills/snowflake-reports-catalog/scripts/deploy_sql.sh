#!/bin/zsh
# Deploy rendered catalog SQL files in order and stop on the first failure.
#   deploy_sql.sh <build dir> <connection> 01_setup 02_refresh ...
# Uses `snow sql -f`, one file per call, so a failing file is reported by name.
set -u -o pipefail
BUILD="$1"; CONN="$2"; shift 2
SNOW=${SNOW_BIN:-snow}
for f in "$@"; do
  echo "== $f"
  out=$("$SNOW" sql -c "$CONN" -f "$BUILD/sql/$f.sql" 2>&1); rc=$?
  print -r -- "$out" | grep -E "^\| .*(successfully|Statement executed)" | tail -40
  if [[ $rc -ne 0 ]] || print -r -- "$out" | grep -qE "^[0-9]{6} \([0-9A-Z]{5}\)|SQL compilation error|Error:"; then
    echo "FAILED in $f (exit $rc)"; print -r -- "$out" | tail -25; exit 1
  fi
done
echo DEPLOY_SQL_DONE
