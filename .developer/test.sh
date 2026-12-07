#!/bin/zsh
# Regression checks that need no trackpad or screen access:
#  1. the circle detector against synthetic finger paths
#  2. element names, the --active syntax and which hovers tick
#  3. question + answer detection on rendered quiz pages (Tests/fixtures/*.html, rendered with Quick Look)
#  4. the same pages through the Accessibility API, in a WebKit view (needs Accessibility permission)
# Tests/chrome.sh runs the Accessibility checks against real Google Chrome.
set -uo pipefail
cd "${0:A:h}"
./build.sh >/dev/null || exit 1
vfs=(); [[ -f .build/vfs.yaml ]] && vfs=(-vfsoverlay .build/vfs.yaml)

echo "== question reading from the gesture anchor"
swiftc -O -swift-version 5 $vfs -module-cache-path .build/module-cache \
  Tests/circle-reading/main.swift Sources/Automaton/{Accessibility,AccessibilityScanner,CircleQuestionReader,CircleCursorAnchor,AnchoredQuestionState,ClaudeQuestionSession,ClaudeCode,Elements,LayoutDetector,PixelBuffer,HoverTracker}.swift \
  -o .build/reading-test || exit 1
.build/reading-test || exit 1

echo "== circle detector"
swiftc -O -swift-version 5 $vfs -module-cache-path .build/module-cache \
  Tests/circle/main.swift Sources/Automaton/CircleDetector.swift -o .build/circle-test || exit 1
.build/circle-test
circle_ok=$?; [[ $(.build/circle-test | tail -1) == "ALL PASS" ]] && circle_ok=0 || circle_ok=1

echo "== elements and haptic selection"
swiftc -O -swift-version 5 $vfs -module-cache-path .build/module-cache \
  Tests/elements/main.swift Sources/Automaton/{Elements,HoverTracker,ClaudeCode}.swift -o .build/elements-test || exit 1
.build/elements-test; elements_ok=$?

echo "== answer detection"
mkdir -p .build/fixtures
for f in Tests/fixtures/*.html; do qlmanage -t -s 1400 -o .build/fixtures $f >/dev/null 2>&1; done
failures=0
# Compares element lines ("question ..." then "answer_a ...") with the expected question text and answers.
compare() {  # label, output, expected question (part of it), expected answers (|-separated, in order)
  local question=$(print -r -- $2 | grep -E 'question +(on|off)' | sed -E 's/.*"(.*)"$/\1/')
  local got=(${(f)"$(print -r -- $2 | grep -E 'answer_[a-z] +(on|off)' | sed -E 's/.*"(.*)"$/\1/')"})
  local expected=(${(s:|:)4}) ok=1
  [[ -n $question && $question == *$3* ]] || ok=0
  (( ${#got} == ${#expected} )) || ok=0
  for i in {1..${#expected}}; do [[ ${got[i]:-} == *${expected[i]}* ]] || ok=0; done
  if (( ok )); then echo "PASS  $1"; else echo "FAIL  $1: question \"$question\" answers [${(j:, :)got}]"; failures=$((failures + 1)); fi
}
check() {  # fixture, focus, expected question, expected answers
  local focus=(); [[ -n $2 ]] && focus=(--focus $2)
  compare "$1 ${2:-}" "$(.build/automaton analyze .build/fixtures/$1.html.png $focus \
    --out .build/fixtures/$1.${2:-nofocus}.annotated.png 2>&1)" $3 $4
}
osi="Data link layer|Network layer|Transport layer|Session layer"
check forms "" "Red Planet" "Venus|Mars|Jupiter|Saturn"
check boxes "" "binary search" "O(n)|O(log n)|O(n log n)|O(1)"
check plain "" "industrial revolu" "France|Britain|North America|Germany"
check tiles "" "plants absorb" "Oxygen|Carbon dioxide|Nitrogen|Helium"
check separators "" "photosynthesis" "glucose|light energy|water|carbon dioxide"
check two 300,150 "boiling point" "90|100|110"
check two 300,450 "pumps blood" "Liver|Lungs|Heart|Kidney"
for v in visible hidden none; do check labels-$v "" "OSI model" $osi; done
echo "annotated images: .build/fixtures/*.annotated.png"

echo "== accessibility version"
swiftc -O -swift-version 5 $vfs -module-cache-path .build/module-cache Tests/axhost/main.swift \
  Sources/Automaton/{Accessibility,CircleQuestionReader,AccessibilityScanner,Elements,LayoutDetector,PixelBuffer,WrittenField}.swift \
  -framework AppKit -framework WebKit -framework Vision -o .build/axhost || exit 1
if [[ $(python3 -c "import ctypes;print(ctypes.CDLL('/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices').AXIsProcessTrusted())") == 0 ]]; then
  echo "SKIP  needs Accessibility permission for the app running this shell"
else
  axcheck() {  # fixture, focus (window points) or "", expected kind, expected question, expected answers
    local out; out=$(.build/axhost Tests/fixtures/$1.html $2 ${6:-})
    local kind=$(print -r -- $out | head -1)
    # axhost prints QUESTION / ROW lines; reuse the element comparison.
    out=$(print -r -- $out | sed -E 's/^QUESTION /question on /; s/^ROW /answer_x on /')
    if [[ $kind != *"$3"* ]]; then echo "FAIL  ax $1 ${2:-}: found via $kind"; failures=$((failures + 1)); return; fi
    compare "ax $1 ${2:-} ($kind)" $out $4 $5
  }
  axcheck forms "" "radio" "Red Planet" "Venus|Mars|Jupiter|Saturn"
  axcheck boxes "" "text" "binary search" "O(n)|O(log n)|O(n log n)|O(1)"
  axcheck plain "" "text" "industrial revolu" "France|Britain|North America|Germany"
  axcheck tiles "" "text" "plants absorb" "Oxygen|Carbon dioxide|Nitrogen|Helium"
  axcheck separators "" "text" "photosynthesis" "glucose|light energy|water|carbon dioxide"
  axcheck two 200,100 "text" "boiling point" "90|100|110"
  axcheck two 200,330 "text" "pumps blood" "Liver|Lungs|Heart|Kidney"
  axcheck labels-visible "" "radio" "OSI model" $osi   # <label> wrapping a visible <input type=radio>
  axcheck labels-hidden "" "radio" "OSI model" $osi    # input hidden with opacity:0, custom dot drawn instead
  axcheck labels-none "" "text" "OSI model" $osi       # input display:none, so no radio in the tree at all
  axcheck forms 350,54 "radio" "Red Planet" "Venus|Mars|Jupiter|Saturn" --circle
  axcheck two 130,210 "text" "pumps blood" "Liver|Lungs|Heart|Kidney" --circle
  for testcase in '130,126 First' '310,85 Second' '220,105 AMBIGUOUS' '115,23 NONE' '160,285 Essay' '160,195 Essay'; do
    point=${testcase%% *}
    expected=${testcase#* }
    actual=$(.build/axhost Tests/fixtures/written-fields.html "$point" --field)
    if [[ $actual == *"$expected"* ]]; then echo "PASS  written field $point ($expected)"
    else echo "FAIL  written field $point: $actual"; failures=$((failures + 1)); fi
  done
  live=$(.build/axhost Tests/fixtures/forms.html --live)
  if [[ $live == *"SCROLLED 45,87,129,171"* && $live == *"NEW radio buttons: 4,6,7,9"* ]]; then
    echo "PASS  ax rows follow a scroll and a new question"
  else
    echo "FAIL  ax live update: ${(f)live}"; failures=$((failures + 1))
  fi
fi
(( failures == 0 && circle_ok == 0 && elements_ok == 0 )) && echo "ALL TESTS PASS" || { echo "SOME TESTS FAILED"; exit 1; }
