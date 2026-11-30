<p align="center"><img src="docs/logo.jpeg" alt="automaton logo" width="480"></p>

# EZGame

On an Apple Silicon Mac running macOS 14 or later, extract the entire folder and open EZGame.app. Sign in with your access key, grant Accessibility access and click Start. Move the pointer over a question and draw a circle on the trackpad. A pulse signals that the answer is ready. Hovering over a selected answer produces a short tick. Requests require an installed and signed-in Claude Code CLI.

Development files live in the hidden .developer folder. The Getting started guide opens after the first sign-in and is available from Guide. Closing the window keeps the active session running. Reopen it from the Dock to stop, or quit with Command-Q. Use `./build-gui.sh --local` to rebuild the current local-key edition. Remote builds use device-bound licenses. See [Remote access setup](Tools/licensing/README.md) before building. The previously packaged local build uses its original local registry.

Draw a circle on the trackpad over a multiple-choice question. The Mac finds the question and its
answer options, and from then on the trackpad gives a short haptic tick each time the cursor moves into
a different answer. Each question also goes to Claude Code in the background, and once it answers only
its pick ticks. It runs as a plain background process: no window, no Dock icon, no menu-bar icon.

There are two ways of finding the answers, and both are kept:

- **Accessibility version** (`--source ax`, the default): asks the app under the cursor for its accessibility
  tree, which lists its radio buttons, checkboxes, buttons and text with exact positions. The
  positions are re-read 4 times a second, so the rows follow the page when it scrolls.
- **Screenshot version** (`--source screen`): the original. Takes a screenshot, reads it with OCR and
  finds the boxes with edge detection. It works on anything visible, including canvases, images and
  screen shares.
- **Both** (`--source auto`): tries Accessibility first and takes a screenshot only when that
  finds no answer controls near the cursor.

| Event                                          | Feel                    |
|------------------------------------------------|-------------------------|
| Circle recognised, answers read                | one firm click          |
| Cursor enters an element that is switched on   | one short tick          |
| Cursor enters an element that is switched off  | nothing                 |
| Circle drawn but no answers found              | two quick ticks         |

## Elements: the question and each answer

The standalone `analyze` and `ax-scan` diagnostics list the detected elements:

```
  question  off  x 226 y 211  934x30 pt  "Which layer of the OSI model is responsible for routing packets?"
  answer_a  on   x 251 y 254  620x52 pt  "Data link layer"
  answer_b  on   x 251 y 316  620x52 pt  "Network layer"
  answer_c  on   x 251 y 378  620x52 pt  "Transport layer"
  answer_d  on   x 251 y 440  620x52 pt  "Session layer"
```

Answers are lettered by position, top to bottom (left to right in a grid), whatever the page itself
calls them. `question` is the question's text, widened to the answers and reaching down to the first one.
If no question text is found above the answers, there is no `question` element.

**Choosing which elements tick** by hand (Claude's answer replaces it for each new question), in either of two ways. The choice is by letter, so "only A and B" also
applies to the next question.

- **At start:** `--active a,b` (only answer_a and answer_b), `--active q,a` (the question and answer_a),
  `--active all` (every answer and the question), `--active none`. The default is every answer.
- **Terminal:** type into the terminal it runs in, then Return. `a b` sets exactly those; `+c` / `-a`
  switch one on or off and keep the rest; `answers`, `all`, `none`; `help` lists them.

Names can be written `a`, `A`, `answer_a`, and `q` or `question`.

## Sending the question to Claude Code

Each time a scan finds a new question (a circle, or the page moving on to the next question), the
question and its answers are sent to Claude Code (`claude -p`) in the background. Until the reply
arrives no answer ticks; then only the answers Claude picked tick, with one click to say the answer is
in. Claude is asked to end its reply with a line such as `ANSWER: B` or `ANSWER: A, C`; without one the
haptics stay as they were. Scanning the same question again
doesn't send it again, and a reply that arrives after the page has moved on is ignored.

To ask again, type `claude` + Return in the terminal; `claude TEXT` asks with TEXT as the instruction instead of "Which answer is correct?".
`--no-claude` turns off the automatic sending. It uses the account Claude Code is already signed in
with (run `claude` once to sign in).

## Trackpad feedback

Choose a pulse separately for hovering and for a completed scan or answer. The defaults are **Light · short tap** for hovering and **Firm · strong click** for completion. With the session stopped, rest a finger on the trackpad and click **Try** beside either choice. More waveforms includes all previously available settings. On hardware using the macOS fallback, each event uses its system feedback pattern.

## Caps lock: haptics on and off

Caps lock is the on/off switch. Starting the app turns caps lock on, and while it's on the haptics are on.
Press caps lock to turn it off and every haptic (ticks and clicks) is muted. Press it again to turn them back on. Quitting puts caps lock back the way it was.

Needs a Mac with a Force Touch trackpad (any MacBook since 2015, or a Magic Trackpad 2). macOS 14 or later.

## Build and run

```bash
./build.sh            # → .build/automaton
./test.sh             # circle-detector, element and answer-detection checks, no trackpad or screen needed
Tests/chrome.sh       # the Accessibility checks in real Google Chrome (a throwaway Chrome window opens)
.build/automaton
```

`build.sh` calls `swiftc`/`clang` directly. A `Package.swift` is included too, but SwiftPM fails on this
Mac because its Command Line Tools install is out of sync. `build.sh` also works around the stale
`usr/include/swift/module.modulemap` that breaks every `import`. Reinstalling the Command Line Tools
fixes both problems.

**Permissions**, granted to the terminal app you launch it from (System Settings → Privacy & Security):

- **Accessibility**, for the Accessibility version (`auto` and `ax`). This lets the terminal, and
  anything you run in it, read and control other apps. If you'd rather not grant that,
  use `--source screen`.
- **Screen & System Audio Recording**, for the screenshot version (`auto` and `screen`).

On first run it asks for each one it needs; quit and reopen the terminal after allowing it. Reading the
trackpad and driving its haptics needs no permission.

## Commands

```
automaton [run]             the full loop: circle → find the question and answers → ticks on hover
automaton capture           same, but scans once after --delay seconds without a gesture
automaton analyze IMG.png   run answer detection on an image and write IMG.annotated.png
automaton haptics [--id N]  play the click + ticks (or one raw waveform) to feel them
automaton touches           print raw finger positions (mm) and detected circles
automaton ax-scan           find the elements through Accessibility (window under the cursor after --delay)
automaton ax-dump           print the visible accessibility tree of that window
```

Useful options: `--source auto|ax|screen` (see above), `--active a,b` (see above), `--no-claude`, `--fingers 2` (two-finger circle), `--full-screen` (scan the whole display rather than
the window under the cursor), `--debug DIR` (save every capture plus an annotated copy showing OCR lines,
detected borders and the chosen rows), `--click-id N` / `--tick-id N` (actuator waveforms, default 6 and
3; try 1–6, 15, 16 with `haptics --id N`), `--rescan-on-scroll`, `--ttl SECONDS`, `--fast-ocr`,
`--verbose`. Run `automaton --help` for all of them.

Rows found through Accessibility follow the page as it scrolls. If the answers disappear, for example when
the quiz moves on to the next question, the same spot is scanned again, with a click when new answers are
found. Rows from a screenshot are dropped when the page scrolls (or rescanned with `--rescan-on-scroll`).
Either kind is also dropped after `--ttl` seconds (default 180) or when you draw a new circle.

## How it works

| Stage | File | What it does |
|---|---|---|
| Gesture input | `CMultitouch/`, `Multitouch.swift` | `dlopen`s the private `MultitouchSupport.framework` and registers a frame callback on every trackpad. Each contact's normalised position is converted to millimetres using the sensor's physical size. |
| Circle detection | `CircleDetector.swift` | Resamples the finger path every 0.8 mm and walks back from the newest point, adding up heading changes. Once they reach about 330°, that stretch must also be round (radius varies by under 30%), go one way round its centre, close on itself, measure 6–45 mm in radius, and take 0.2–2.5 s. |
| Screen capture | `ScreenCapture.swift` | ScreenCaptureKit screenshot of the display under the cursor at full pixel resolution, without the cursor. Only the frontmost window under the cursor is analysed. |
| Layout detection | `LayoutDetector.swift`, `PixelBuffer.swift` | Vision text recognition (accurate mode, language correction off so "A." stays "A.") reads every line. Lines are grouped into blocks, and edge probes look outward from each block for straight borders: lines above and below spanning past the text, then sides. Candidate answer groups come from lettered or numbered markers, radio glyphs, sets of same-width boxes, and evenly spaced aligned lists. Candidates are scored, and closeness to the cursor (over the answers or their question) weighs heavily. |
| Coordinates | `ScreenCapture.swift` | Screenshot pixels → global points: `point = displayOrigin + pixel / scale`, where scale is image width ÷ display width in points (2.0 on Retina). Rows are converted once, then hit-tested against `CGEvent` cursor positions, which use the same space. |
| Accessibility version | `Accessibility.swift`, `AccessibilityScanner.swift` | Reads the visible part of the window's tree, one round trip per element, skipping branches scrolled out of view. Chrome, Edge, Brave and other Chromium browsers only build a web page's tree for assistive tools, so the app asks them to (`AXEnhancedUserInterface`, what VoiceOver sets; Electron apps get `AXManualAccessibility`). Browser tab strips and toolbars are skipped: Chrome's tabs are radio buttons too. Where each radio button sits in its own box (a `<label>`, an option card), the box is the answer's area. Each radio button, checkbox or (in web pages) button joins the lowest ancestor that holds at least two of its kind. A group is split where a question line sits between two controls. A vertical list becomes bands spanning its container, so the label next to a small radio circle counts too. The group nearest the cursor wins. With no controls at all, the visible text goes through the screenshot version's layout heuristics, using exact text and each text's own element frame instead of OCR and edge detection. |
| Elements | `Elements.swift` | Names the question and answers (`question`, `answer_a` ...) and keeps the set that ticks. The question is the nearest text above the answers ending in "?" or ":", or else the text right above them. |
| Cursor tracking | `HoverTracker.swift` | Polls the cursor at 125 Hz and reports every element it enters; the app ticks only for those switched on. A 3 pt hysteresis band stops a cursor resting on a shared border from ticking back and forth. |
| Haptics | `Haptics.swift` | Opens the Taptic Engine with `MTActuatorCreateFromDeviceID`/`MTActuatorOpen` and fires waveforms with `MTActuatorActuate`. Falls back to the public `NSHapticFeedbackManager` if that fails. |

## Limits

- The Accessibility version only sees what apps report. Canvas-drawn quizzes, images, scanned PDFs,
  video and screen sharing report nothing useful, and `auto` falls back to a screenshot for those.
- **Chrome and other Chromium browsers:** while the app runs, it asks every running Chromium browser to
  expose its web pages to accessibility, the way VoiceOver does. That makes Chrome use somewhat more
  CPU and memory, and it is switched off again when the app quits (Ctrl-C). If the app
  is killed instead, restarting Chrome switches it off. Chrome needs 2–3 seconds the first time, so a
  circle drawn right after starting the app may take that long.

- `MultitouchSupport` and `MTActuator` are private Apple APIs. They work on macOS 26.3, but a future
  macOS update could change or remove them. The app checks every symbol at startup and says which one is missing.
- You only feel the haptics while a finger is on the trackpad. That's normal when you move the
  cursor with it, but you won't feel them if you're using a mouse.
- Layout detection is heuristic. It handles lettered and numbered lists, radio lists, bordered option
  boxes, list rows with separators and tile grids. If it picks the wrong group, run with `--debug` and
  look at the annotated image. On a screen with no question it will still find some list-like rows.
