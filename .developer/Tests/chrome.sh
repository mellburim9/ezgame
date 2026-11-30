#!/bin/zsh
# Checks the Accessibility version against real Google Chrome. Opens each test page in a separate
# Chrome instance with a throwaway profile (your own Chrome, its tabs and profile are untouched),
# scans that window with `automaton ax-scan`, then quits it.
#   Tests/chrome.sh [fixture ...]      default: every page in Tests/fixtures
# Needs Accessibility permission for the terminal running it. A Chrome window shows up while it runs.
set -u
cd "${0:A:h}/.."
chrome="/Applications/Google Chrome.app"
[[ -d $chrome ]] || { echo "SKIP  Google Chrome is not installed"; exit 0; }
fixtures=($@)
(( $# )) || fixtures=(labels-visible labels-hidden labels-none forms boxes plain tiles separators two)
profile=$(mktemp -d -t automaton-chrome)
url() { print -r -- "file://${PWD// /%20}/Tests/fixtures/$1.html" }

open -na $chrome --args --user-data-dir=$profile --no-first-run --no-default-browser-check \
  --window-position=60,60 --window-size=1100,950 $(url $fixtures[1])
pid=
for _ in {1..50}; do
  pid=$(ps -axo pid=,command= | grep -F -- "MacOS/Google Chrome --user-data-dir=$profile" | grep -v grep | awk 'NR==1{print $1}')
  [[ -n $pid ]] && break
  sleep 0.2
done
[[ -n $pid ]] || { echo "FAIL  Chrome did not start"; exit 1; }
trap 'kill $pid 2>/dev/null; sleep 1; rm -rf $profile' EXIT
sleep 3   # first launch: let the page load
echo "Chrome pid $pid: $(ps -o command= -p $pid | cut -c1-90)"

typeset -A expect=(
  labels-visible "OSI model|Data link layer|Network layer|Transport layer|Session layer"
  labels-hidden  "OSI model|Data link layer|Network layer|Transport layer|Session layer"
  labels-none    "OSI model|Data link layer|Network layer|Transport layer|Session layer"
  forms          "Red Planet|Venus|Mars|Jupiter|Saturn"
  boxes          "binary search|O(n)|O(log n)|O(n log n)|O(1)"
  plain          "industrial revolu|France|Britain|North America|Germany"
  tiles          "plants absorb|Oxygen|Carbon dioxide|Nitrogen|Helium"
  separators     "photosynthesis|glucose|light energy|water|carbon dioxide"
  two            "pumps blood|Liver|Lungs|Heart|Kidney"
)
failures=0
first=1
for f in $fixtures; do
  if (( ! first )); then
    open -na $chrome --args --user-data-dir=$profile $(url $f)   # a new tab in that same instance
    sleep 2
  fi
  first=0
  out=$(.build/automaton ${CHROME_COMMAND:-ax-scan} --pid $pid 2>&1 | sed -E 's/^\[[0-9:.]+\] //')
  print -r -- $out > .build/chrome-$f.txt
  if [[ -n ${CHROME_COMMAND:-} ]]; then echo "=== $f"; print -r -- $out; continue; fi
  want=(${(s:|:)expect[$f]})
  question=$(print -r -- $out | grep -E '^  question ' | sed -E 's/.*"(.*)"$/\1/')
  got=(${(f)"$(print -r -- $out | grep -E '^  answer_[a-z] ' | sed -E 's/.*"(.*)"$/\1/')"})
  ok=1
  [[ -n $question && $question == *$want[1]* ]] || ok=0
  (( ${#got} == ${#want} - 1 )) || ok=0
  for i in {2..${#want}}; do [[ ${got[i-1]:-} == *${want[i]}* ]] || ok=0; done
  via=$(print -r -- $out | grep -E '^Elements via' | sed 's/Elements via //; s/:$//')
  if (( ok )); then
    echo "PASS  chrome $f (via $via)"
  else
    echo "FAIL  chrome $f: question \"$question\" answers [${(j:, :)got}] (via ${via:-nothing}); see .build/chrome-$f.txt"
    failures=$((failures + 1))
  fi
done
(( failures == 0 )) && echo "CHROME TESTS PASS" || { echo "CHROME TESTS FAILED"; exit 1; }
