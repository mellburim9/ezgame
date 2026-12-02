# EZGame Preview

EZGame Preview reads a multiple-choice question when you draw a circle on your trackpad. It sends the question and its choices to Claude Code using your signed-in account. When the answer is ready, the trackpad pulses. Move the pointer across the choices to feel a short tick on each answer Claude selected, or read the answer in the session log.

## First launch

1. On an Apple Silicon Mac running macOS 14 or later, choose **Code → Download ZIP** on GitHub. Unzip the download and open **EZGame Preview.app** in Finder. Haptic feedback requires a compatible trackpad.
2. Install Claude Code and run `claude` in Terminal to sign in. This preview opens without an EZGame access key.
3. In the **Scan** tab, check **Mac permissions**. Allow **Accessibility** for EZGame in System Settings. Screenshot modes also require screen recording permission. Reopen EZGame if macOS asks you to.

## Try a question

1. Open a page with the whole question and all its choices visible. For a first test, open the included [sample question](.developer/Tests/fixtures/forms.html) in your browser. To find the file in Finder, press **⌘⇧G** inside the extracted project folder and enter `.developer/Tests/fixtures`.
2. Click **Start** in EZGame, turn on **Caps Lock**, then return to the question. Position the pointer just above the first line and draw a one-finger circle on the trackpad.
3. Wait for the pulse, then move the pointer over the choices. To see the text that EZGame read, turn on **Scan inspector** in **Session log** before drawing the circle.

If the log says *No complete question found*, check that the last choice is visible and draw the circle above the question in the same column. For a question embedded in an image, choose a screenshot source in **Scan**. If the question appears in the log but no answer arrives, open `claude` in Terminal and check that your account is signed in.

## Written answers

In **Scan → Answer mode**, select **Written answers** before starting. Use **Edit prompt** to set the instruction for Claude, such as “Answer in Spanish with one word” or “Write two paragraphs using the passage.” The prompt is saved on this Mac.

Click **Start**, enable Caps Lock and draw a circle just above the question in the foreground window. EZGame reads that window using screen text recognition and sends the recognized text, the pointer location marker and your prompt to Claude. The first pulse confirms the scan. The second means the answer is ready to type.

Click an editable answer field in the same window. Each ordinary typing key enters one character of the response, including spaces and punctuation. Typing ends at the last character. Escape, switching apps, turning Caps Lock off or stopping the session ends writing. Secure password fields are excluded. Both Accessibility and Screen Recording permissions are required.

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
