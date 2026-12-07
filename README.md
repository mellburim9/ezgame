# EZGame Preview

**[Download EZGame Preview for Apple Silicon](https://raw.githubusercontent.com/mellburim9/ezgame/main/EZGame-Preview-Multiple-Choice-macOS-arm64.zip)** · Multiple Choice · macOS 14 or later

EZGame Preview reads a multiple-choice question when you draw a circle on your trackpad. It sends the question and its choices to Claude Code using your signed-in account. When the answer is ready, the trackpad pulses. Move the pointer across the choices to feel a short tick on each answer Claude selected, or read the answer in the session log.

## First launch

1. On an Apple Silicon Mac running macOS 14 or later, download the app archive linked above. Unzip the download and open **EZGame Preview.app** in Finder. Haptic feedback requires a compatible trackpad.
2. Install Claude Code and run `claude` in Terminal to sign in. This preview opens without an EZGame access key.
3. In the **Scan** tab, check **Mac permissions**. Allow **Accessibility** for EZGame in System Settings. Screenshot modes also require screen recording permission. Reopen EZGame if macOS asks you to.

## Try a question

1. Open a page with the whole question and all its choices visible. For a first test, download the [sample question](https://raw.githubusercontent.com/mellburim9/ezgame/main/.developer/Tests/fixtures/forms.html) as an HTML file and open it in your browser.
2. Click **Start** in EZGame, turn on **Caps Lock**, then return to the question. Position the pointer just above the first line and draw a one-finger circle on the trackpad.
3. Wait for the pulse, then move the pointer over the choices. To see the text that EZGame read, turn on **Scan inspector** in **Session log** before drawing the circle.

If the log says *No complete question found*, check that the last choice is visible and draw the circle above the question in the same column. For a question embedded in an image, choose a screenshot source in **Scan**. If the question appears in the log but no answer arrives, open `claude` in Terminal and check that your account is signed in.

## Written answers

EZGame chooses the answer type when you draw the circle. For multiple choice, point just above the question. For written answers, start the circle just above the center of the blank or essay box, or inside it. The **Written Answers** window lets you edit the instruction sent with the scan.

The first pulse confirms the screen read. After the second pulse, click the same field and press a typing key for each character. For a worksheet with several blanks, scan each blank separately. EZGame sends its position with the surrounding text so Claude can return just the words for that blank. For a multiline box, the assignment determines whether the response should be an essay. Written answers require Accessibility and Screen Recording permission, and the target must expose an editable field to macOS.

## Session controls

| Action | Result |
| --- | --- |
| Turn Caps Lock off | Pauses scanning. Turn it on to resume the active session. |
| Click the red close button | Closes the window and keeps the current session running. |
| Open EZGame Preview again in Finder | Returns to the current session. The app has no Dock or menu bar icon of its own. |
| Click **Stop** | Ends scanning. |
| Press **⌘Q** with the EZGame window active | Quits the app and its scanner. |

## Build and test

The repository includes the ready-to-run app. To rebuild it, install the Xcode Command Line Tools and run these commands from the repository root.

```sh
cd .developer
./test.sh
./build-gui.sh
open "../EZGame Preview.app"
```

The tests cover gestures, question and choice detection, answer handling, and sample pages. The live Accessibility checks require Accessibility permission for the process running the tests. See the [developer guide](.developer/README.md) for CLI commands and scanner details.
