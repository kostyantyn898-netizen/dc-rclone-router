# dc-rclone-router

> **Type:** Double Commander Lua + Bash integration for `rclone mount` (Linux)  
> **Purpose:** Intercept `F5` (Copy) and `F6` (Move) in Double Commander whenever either panel is inside a mounted `fuse.rclone` cloud, and run native `rclone copy` / `rclone move` directly in a visible terminal window with parallel transfers (`--transfers 4`), `--update`, and live `--progress`.  
> **Install:** Close Double Commander and run `python3 install.py`.

## Why?

Copying or moving large files through a FUSE `rclone mount` via a file manager goes through single-stream VFS caching, hides real transfer speed/progress, and misses server-side cloud-to-cloud moves.

With **dc-rclone-router**, you browse your mounted clouds in Double Commander as usual, press **`F5`** or **`F6`**, and the transfer opens right in front of you in a terminal running native `rclone`:

- **Auto-detects every `fuse.rclone` mount** directly from `/proc/self/mounts` (no hardcoded remote paths).
- **Works in all directions:**
  - Local ➔ Cloud
  - Cloud ➔ Local
  - Cloud A ↔ Cloud B (and instant **server-side** copy/move within the same remote)
- **Zero overhead on local files:** when neither panel is on an `rclone` mount (or when pressing `F5`/`F6` inside the same directory to duplicate/rename, or inside virtual archives), Double Commander's native `cm_Copy` / `cm_Rename` runs immediately with no terminal spawned.
- **Real parallel streams:** selected files from the same directory are batched via `--files-from-raw` so all `--transfers 4` streams run concurrently in a single progress view.
- **Safe defaults:** `--transfers 4 --checkers 8 --update --progress --stats 1s`, `--delete-empty-src-dirs` for moved directories, instant start & auto-close on success (pauses only on error), and automatic `rclone rc vfs/refresh` if an `rc.sock` socket exists for the mount.

## Requirements

- Linux with **Double Commander** (1.0+ / 1.1+)
- **Lua shared library** for Double Commander (e.g., `liblua5.4-0` on Debian/Ubuntu/Mint or `lua` on Arch/Fedora)
- **`rclone`** configured in `~/.config/rclone/rclone.conf` and mounted via `rclone mount`
- **`bash`** (4.0+) and **Python 3** (for `install.py` only)
- Any supported terminal emulator (`gnome-terminal`, `xfce4-terminal`, `konsole`, `kitty`, `alacritty`, `foot`, `tilix`, `mate-terminal`, or `xterm`)

## Files

| File | Role |
| :--- | :--- |
| `dc_rclone_router.lua` | Double Commander `cm_ExecuteScript` hook for `F5` and `F6`; inspects `/proc/self/mounts` and routes to `rclone` or native DC commands. |
| `dc_rclone_transfer.sh` | Maps mount paths to `rclone` remotes (stripping FUSE `{hash}` tags), opens a terminal window, runs `rclone copy`/`move` with live progress, and refreshes VFS cache via `rc.sock`. |
| `install.py` | Safe config patcher for `~/.config/doublecmd/shortcuts.scf` and `doublecmd.xml` (including `28px` high-contrast `F5+ COPY` & `F6➔ MOVE` middle-toolbar badge icons) with automatic backups, `--dry-run`, and `--uninstall`. |
| `icons/rclone_copy.png`, `icons/rclone_move.png` | High-contrast blue (`F5+ COPY`) and orange (`F6➔ MOVE`) toolbar badge icons so Copy vs Move is unmistakable at a glance without mouse-hovering. |

## Installation

1. Clone this repository to a permanent location (Double Commander invokes the Lua script from this directory):
   ```bash
   git clone https://github.com/kostyantyn898-netizen/dc-rclone-router.git
   cd dc-rclone-router
   ```
2. **Close Double Commander** (otherwise it overwrites its config files when exiting).
3. Preview or apply the configuration patch:
   ```bash
   python3 install.py --dry-run
   python3 install.py
   ```
4. Launch Double Commander and use **`F5` / `F6`** on the keyboard or the **Copy / Move buttons on the toolbar** (including the middle bar between panels) on any file/folder involving an `rclone` mount.
   > **Note:** Double Commander's bottom text bar (`F5 Copy` / `F6 Move`) and mouse drag-and-drop are hardcoded to native `cm_Copy`/`cm_Rename` in Double Commander itself and bypass Lua hooks; use keyboard `F5`/`F6` or the toolbar Copy/Move icons.

To restore Double Commander's default `F5`/`F6` hotkeys at any time:
```bash
python3 install.py --uninstall
```

## Configuration (Environment Variables)

You can customize behavior without editing the scripts:

| Variable | Default | Description |
| :--- | :--- | :--- |
| `DC_RCLONE_TRANSFERS` | `4` | Number of parallel file transfers (`--transfers`). |
| `DC_RCLONE_CHECKERS` | `8` | Number of parallel checkers (`--checkers`). |
| `DC_RCLONE_STATS` | `1s` | Progress update interval (`--stats`). |
| `DC_RCLONE_CONFIRM` | `0` | Set to `1` to ask for `Enter` confirmation before starting. |
| `DC_RCLONE_WAIT_ON_OK` | `0` | Set to `1` to keep the terminal open after a successful transfer (errors always pause). |
| `DC_RCLONE_REFRESH_UI` | `1` | Auto-refresh both Double Commander panels after closing via `xdotool` (X11, only if DC is focused). Set `0` to disable. |
| `DC_RCLONE_EXTRA_FLAGS` | *(empty)* | Additional space-separated flags passed to `rclone`. |
| `DC_RCLONE_TERMINAL` | *(auto)* | Force a specific terminal emulator binary. |
| `DC_RCLONE_RC_SOCK_DIR` | *(auto)* | Custom directory to look for `rclone-<MountName>/rc.sock` for instant `vfs/refresh`. |

## Optional: Instant VFS & Panel Refresh

- **VFS cache (`rclone mount`):** If your `rclone mount` runs with `--rc --rc-addr unix:///run/rclone-<MountName>/rc.sock --rc-no-auth` (or under `/run/user/$UID/rclone-<MountName>/rc.sock`), `dc_rclone_transfer.sh` automatically calls `vfs/forget` and `vfs/refresh` over the Unix socket via `curl` as soon as `rclone` finishes.
- **Double Commander panels:** On X11 with `xdotool` installed, once the terminal closes and focus returns to Double Commander, both panels automatically refresh (`Ctrl+R`) so moved/copied items update immediately.

## License

[MIT](LICENSE)
