# Computer Use

[简体中文](../computer-use.md) · English

Menu bar → **Computer Use**. Off by default, no shortcut.

When you don't know your way around an app, let an AI **circle what to click** right on your screen. It can read which
buttons a window has, draws a ring and writes one line; you do the clicking, then it points at the next step.
To let it act for you, there is a separate switch; see “Let AI act for you”.

Any AI that supports MCP over HTTP can use it: Claude Code, Codex and Cursor connect with one button, others with a
copied config.

## How to use it

1. Settings → Computer Use: press **Connect** next to the AI you use (this also turns the feature on)
2. Restart that AI's session
3. Ask it: “How do I export a PDF in Notes? Show me on screen.”
4. The first time it looks at an app you are asked: **Don't Allow / Allow for 1 Hour / Always Allow**
5. Click where the ring is. To stop, press the ✕ in the bubble or **esc**

If the app isn't open yet, or is on another desktop, it circles the app's Dock icon first. If the window is covered, no ring is drawn and the bubble asks you to switch to it; if the target is scrolled out of
view, it asks you to scroll back.

## Let AI act for you

In Settings → Computer Use, or in the menu, turn on **Let AI click and type** (off by default) and restart the AI's session. It can then
click, long-press, drag, type, press keys, scroll and open apps for you.

- It can do several steps in one go, such as filling in a form, and stops at the first one that does not work
- The first time for each app you are asked: **Don't Allow / Allow for 1 Hour / Always Allow**; you can remove it in settings
- Anything hard to undo (delete, send, pay, publish) is asked every time. This goes by the button's name, so it can miss some. Pressing Return in a web form that submits is asked too, but not for searching or signing in. When something is deleted from a list, as in Finder, the prompt says which files are selected
- When a page wants proof that you are human (slider puzzle, press and hold), it points at it and you do it
- It circles the target before each action, and a bar at the top of that screen shows that it is working
- **esc** or **Stop** ends it at once; it has to ask you again afterwards
- It waits while you are using the mouse or keyboard
- It can sign in to websites with your password manager, but never reads password fields or types passwords
- **esc** has no effect while the cursor is in a password field; press **Stop** instead
- Letting it operate a terminal means letting it run commands
- It never touches the Privacy & Security and Touch ID & Password pages of System Settings
- It can operate Baobox itself, but never the permission prompts
- Settings lists the recent actions

## Permissions

- **Accessibility** (called “Device Control and Data Access” on newer systems): needed to read the buttons in a window
- **Screen Recording**: only used when an AI asks for a screenshot or needs the text inside pictures, games and
  charts; optional. That text is recognized on this Mac, and the picture stays here

## Privacy

- The text in the window goes to the AI, usually to its cloud service. That is why each AI needs your consent for each
  app; you can remove it in Settings at any time
- Password fields are never read, and no screenshot is given while a window has one
- Only AIs on this Mac that you connected can use it; **Disconnect** makes their token invalid at once

## If it doesn't connect

- Restart the session after connecting
- If Settings says the port is in use, quit the program using it, then turn the switch on again
