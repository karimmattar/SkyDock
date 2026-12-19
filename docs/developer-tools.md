# Developer tools: ports, SSH and Keep Awake

<p align="center"><img src="images/tab-dev.png" width="720" alt="The Dev tab: listening ports with project names, SSH hosts and Keep Awake"></p>

The **Dev** tab shows every dev server you're running, your SSH hosts, and a switch to keep
your Mac awake.

**Why you'll love it**
- No more `lsof` hunting to find what's on port 3000.
- Spot a server you exposed to the network by accident.
- Your Mac stays awake through long builds and downloads.

## Listening ports

Every server listening on your Mac, with the project it belongs to, for example
*:3000 · web-dashboard · Node.js*.

- **Open** it in your browser: click the Safari icon, or double-click the row.
- **Copy URL** copies `http://localhost:<port>`.
- **Stop** a process: click the **octagon**, then **Kill** to confirm. SkyDock asks the
  process to quit, and forces it after 2 seconds if it doesn't.
- **The colored dot:**
  - **Green**: reachable only from this Mac.
  - **Yellow**: reachable from your network. Hover over it to see the address. Handy for
    catching a dev server you didn't mean to share.
- **Dev / All**: Dev shows your servers; All adds macOS's own services.

SkyDock shows only your own processes.

### New dev server announcements

<p align="center"><img src="images/banner-dev-server.png" width="520" alt="Node.js on :5173 banner with an Open button"></p>

Start a dev server and a banner offers to **Open** it. Turn this off with **Announce new dev
servers** in **Settings → Features → Developer Tools**.

## SSH hosts

Your hosts from `~/.ssh/config`, including any files it includes.

- **Click a host** to connect in Terminal (or your default SSH app).
- **Copy** gives you `ssh <host>`.
- Edited your config? Click **↻** to reload it.

## Keep Awake

Stop your Mac from going to sleep **indefinitely**, or **for 30 minutes, 1, 2 or 4 hours**.

**When to use it**: long downloads, builds, renders, backups, or presenting without the screen
going dark.

- **Turn it on** from the **Keep Awake** card in the Dev tab, from the menu bar icon →
  **Keep Awake**, or with `skydock awake 2h` in Terminal.
- **While it's on**, the menu bar icon turns into a cup, and a countdown shows beside the notch
  if you picked a time.

  <p align="center"><img src="images/activity-keep-awake.png" width="520" alt="Keeping awake, with a countdown"></p>

- **Keep the display on too** is on by default. Turn it off in **Settings → Features → Developer Tools** to let
  the screen sleep while your Mac keeps working. The change applies the next time you turn
  Keep Awake on.
- Keep Awake ends when you quit SkyDock.

## Settings

In **Settings → Features → Developer Tools**:

| Setting | Default |
|---|---|
| Announce new dev servers | On |
| Include system services in the port list | Off |
| Keep the display on too | On |

## Permissions

None.

---

← [System monitor](system.md) · [User Guide](README.md) · [AI coding agents](ai-agents.md) →
