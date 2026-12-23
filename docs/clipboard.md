# Clipboard history

<p align="center"><img src="images/tab-clipboard.png" width="720" alt="The Clipboard tab: a searchable list of copied items and a preview with tools"></p>

Everything you copy, searchable. Pin what you use often. Passwords that password managers mark
as secret are skipped automatically.
Developers also get one-click tools for JSON, tokens, timestamps and colors.

**Why you'll love it**
- You never lose something you copied, even an hour or a day later.
- Snippets, links and addresses you reuse are always one click away.
- It's private by design: marked passwords are skipped, and your history stays on your Mac.

**When to use it**: pasting a link from earlier, collecting several bits of text, finding a
code snippet, or decoding a token someone sent you.

## Open it

Press <kbd>⌃⌥V</kbd> from any app, or click the **Clipboard** tab. You can change the shortcut
in **Settings → Shortcuts**.

## Use it

- **Click an item** to copy it, then paste with <kbd>⌘V</kbd>.
  - Want it pasted for you? Turn on **Paste when selecting an item** in **Settings →
    Features → Clipboard History**. It needs [Accessibility](permissions.md).
- **Search**: type in **Search clipboard**. It matches loosely, so typing *json* or *link* also
  finds items of that kind.
- **Right-click** an item to **Copy, Pin/Unpin** or **Delete** it. Pinned items stay at the top
  and are never removed automatically. You can pin up to 50 items (change it in **Settings →
  Features → Clipboard History**).
- **Pause** with the **⏸** button before copying something you don't want kept. Recording stays
  paused, even after a restart, until you click it again.
- **Clear** from the **…** menu, with **Clear History (Keep Pinned)…** or **Clear Everything…**.
  A bar says how many items will go; confirm there.
- **Find it from anywhere**: in the [Command Bar](command-bar.md) (<kbd>⌃⌥K</kbd>), type a few
  letters of something you copied and press <kbd>↩</kbd> to copy it again.

### Paste as plain text

Copied text from a web page or a document often brings its fonts and colors with it. Press
<kbd>⌃⌥⇧V</kbd> instead of <kbd>⌘V</kbd> to paste just the text. Your clipboard keeps the
original, formatting included.

Turn the shortcut on in **Settings → Shortcuts → Paste as plain text**. It needs
[Accessibility](permissions.md).

SkyDock keeps text, links, images, files and colors.

## Smart tools

Hover over an item to preview it. You'll also see tools that fit what you copied:

| You copied | One-click tools |
|---|---|
| JSON | Format, Minify, Escape string, Base64 encode |
| A JWT (sign-in token) | Decode header and claims, with a clear "expired" / "not expired" |
| A timestamp or number | Convert to a date, in your time zone and UTC |
| A color | Hex, rgb() and hsl() values; click one to copy it |
| A link | Remove Tracking, URL decode, URL encode, Base64 encode |
| Base64 text | Decode, SHA-256 |
| A UUID | UPPERCASE, lowercase |
| A line of text | Base64, URL encode, camelCase, snake_case, SHA-256, date to timestamp |
| Several lines or code | Trim, Sort lines, Unique lines, Join lines, Escape, Count |

Click a tool to see the result. Then click **Copy Result** to copy it, or **Back** to return.

## Privacy

- **Skip passwords marked as secret** is on by default. It ignores anything that password
  managers mark as secret or temporary, including 1Password, Bitwarden, KeePassXC and Apple
  Passwords.
- **What it can't catch:** a password copied from an app that doesn't mark it (a note, a
  terminal, a chat or a web page) looks like any other text, so it is kept. Pause recording
  with **⏸**, or add the app to **Never record from these apps**, when you handle secrets
  there.
- **Never record from these apps** lists apps whose copies are never kept. Password managers are
  already on it. Add any app with **Choose App…**.
- **Remove tracking from copied links**: as you copy a link, SkyDock strips tracking tags such
  as `utm_source`, `fbclid` and `gclid`, so the link stops reporting where you found it. Most
  pages open the same; if one doesn't, paste the original from your history.
- **Clear the clipboard after** 1, 5 or 15 minutes, or an hour: handy after copying a password
  or a one-time code. Only the system clipboard is emptied; your history stays.
- **Clear the clipboard when the screen locks**, so nobody can paste what you copied while
  you're away. SkyDock also stops watching the clipboard while the screen is locked.
- History is stored **only on this Mac**, where other accounts can't read it. Nothing is uploaded.

## Storage

History keeps to three limits, all in **Settings → Features → Clipboard History → Storage**:

- **Storage limit**: 500 MB for everything together, pinned items included.
- **Pinned items**: up to 50.
- **Delete items after 30 days**: on for new installs. If you updated from 2.0, it starts off
  so nothing you already have is deleted; turn it on when you want it. Pinned items are kept.

**When history is full** decides what happens at a limit: **Delete the oldest** makes room by
deleting the least recently used items (or, for pins, unpinning the oldest pin), and **Don't
save, and tell me** keeps everything and shows a message instead. Pinned items are never
deleted to make room.

## Settings

<p align="center"><img src="images/settings-clipboard.png" width="680" alt="SkyDock Settings, Clipboard page"></p>

In **Settings → Features → Clipboard History**:

| Setting | Default |
|---|---|
| Record clipboard history | On |
| Keep up to | 200 items (20–1,000). Pinned items don't count |
| Skip passwords marked as secret | On |
| Storage limit | 500 MB (100–10,000), pinned items included |
| Pinned items | 50 (10–500) |
| When history is full | Delete the oldest |
| Delete items after 30 days | On (off if you updated from 2.0) |
| Paste when selecting an item | Off (needs Accessibility) |
| Never record from these apps | Common password managers |
| Remove tracking from copied links | Off |
| Clear the clipboard after | Never |
| Clear the clipboard when the screen locks | Off |

## Permissions

None. Accessibility is needed only if you want items pasted for you, or plain-text paste.

---

← [Shelf](shelf.md) · [User Guide](README.md) · [Timers](timers.md) →
