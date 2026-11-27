# source me:  rec <name> '<command>'   -> runs it, saves "$ command" + output to evidence/raw/<name>.txt
rec() { local n=$1; shift; { printf '$ %s\n' "$*"; eval "$*" 2>&1; printf '[exit %s]\n' "$?"; } | tee "evidence/raw/$n.txt"; }
