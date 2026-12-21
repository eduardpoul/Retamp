<p align="center">
  <img src="docs/images/icon.png" alt="" width="128">
</p>

<h1 align="center">Retamp</h1>

<p align="center">
  A macOS menu bar app that keeps the folders you choose compressed on disk.<br>
  Files stay where they are and open as usual. They just take less space.
</p>

<p align="center">
  <a href="https://github.com/eduardpoul/Retamp/releases/latest">Download</a> ·
  <a href="#install">Install</a> ·
  <a href="#how-much-it-saves">How much it saves</a> ·
  <a href="#is-it-safe">Is it safe</a> ·
  <a href="#command-line">Command line</a> ·
  <a href="docs/ARCHITECTURE.md">How it works inside</a>
</p>

<p align="center">
  <img src="docs/images/overview.png" alt="The Retamp overview: 40.8 GB saved in one folder, a grid where each square is one gigabyte, the folder card, and Retamp waiting while a game is running" width="900">
</p>

macOS can compress files transparently: the name, the location and the size in Finder stay the
same, any app reads the file as usual, and the system unpacks it on the fly. Apple ships many of
its own files this way. The catch is that a file goes back to full size as soon as something
writes to it, so a folder you compress once slowly grows back.

Retamp watches the folder and compresses changed files again once they have been quiet for a
while. *To tamp* is to press down firmly; Retamp does it again and again.

## What it does

- **Compresses again after changes.** By default 10 minutes after the last write, plus a full
  pass once a week for anything the watching missed.
- **Estimates first.** A new folder is only measured: files are compressed in memory and thrown
  away. Nothing on disk changes until you press the button.
- **Stays out of the way.** It waits on battery power and while a Windows game is running under
  Wine, and it can be paused by hand.
- **Leaves files in use alone.** Open and memory-mapped files are skipped and picked up later.
- **Knows what not to touch.** Photos, video and archives are already compressed. Build folders
  (`bin`, `obj`, `build`, `.build`, `DerivedData`), SQLite databases and lock files are excluded
  by default, and you can add your own rules for all folders or for one.
- **Handles APFS clones.** Compressing one of several clones would take more space, not less, so
  a clone family is compressed together or left alone.
- **Is light.** With the window closed it takes about 10–16 MB of memory, whatever the folder size.

<p align="center">
  <img src="docs/images/folder.png" alt="A folder page: size before and after, the folder's rules, and the list of what was not compressed and why" width="900">
</p>

Each folder has its own page: how much it took and takes now, its rules, and what was left
uncompressed and why.

## How much it saves

It depends on the files. The folder in the screenshots, full of code and data, went
from 86.1 GB to 45.3 GB. Code, JSON and libraries shrink several times over, game archives a
little, and video not at all.

There are two algorithms to choose from, per folder:

| | Space left: code, JSON, libraries | Space left: game archives | Read | Compress |
|---|---|---|---|---|
| **LZBITMAP** (default) | 31% | 83% | 4.0 GB/s | ~500 MB/s |
| **LZFSE** | 27% | 78% | 1.8 GB/s | ~230 MB/s |

<sub>One thread, M5 Pro, macOS 27.3, compressed data already in the file cache.</sub>

The cost is processor time on reading. It does not show on code and small files. The first read
of a file of several gigabytes is noticeably slower than without compression.

## Is it safe

Retamp rewrites your files in place, so this part gets the most care:

1. The file is hashed, and an instant APFS clone of it is kept next to a journal entry.
2. The compressed data is written. The inode, hard links, dates, permissions and extended
   attributes stay as they were.
3. The file is read back through the system and compared with the hash. If it does not match, the
   original comes back from the clone.
4. If the Mac loses power halfway, the next launch finishes or rolls back what the journal lists.

A self-test of the engine runs on every build, and an end-to-end test drives the whole service on
a temporary folder. It is still a young project tested on one Mac, so keep a backup, as you would
anyway.

Compressed files do not depend on Retamp. macOS reads them by itself, even after you delete the app.

## Install

You need macOS 26 or later on Apple silicon.

1. Download the `.dmg` from the [latest release](https://github.com/eduardpoul/Retamp/releases/latest).
2. Open it and drag Retamp to Applications.
3. Open Retamp. The first time, macOS says it could not verify the app, because the release is not
   signed with a paid Apple Developer certificate. Click **Done**, go to **System Settings → Privacy &
   Security**, scroll down to the message about Retamp and click **Open Anyway**. You do this once.

Then add a folder, look at the estimate, and start compressing if you like the number. To have
Retamp start with your Mac, turn that on in its settings.

The interface is in English and Russian. Choose the language in Settings, under General.

## Command line

The app's executable is also a command line tool:

```bash
alias retamp=/Applications/Retamp.app/Contents/MacOS/Retamp

retamp status              # folders, compressed files, space saved
retamp estimate FILE…      # how small would it get; writes nothing
retamp compress FILE…      # --lzbitmap (default) or --lzfse
retamp decompress FILE…
retamp info FILE…          # is it compressed, and with what
```

`retamp help` lists the rest.

## Good to know

- Works on APFS volumes only.
- A file larger than 4 GB is compressed if the result fits in 4 GB.
- A file that keeps changing gets a longer and longer pause, so Retamp does not chase it.
- Removing a folder from Retamp leaves its files compressed. To undo the compression, decompress
  the folder from the menu on its page first.

## Development

To build Retamp yourself you need Xcode with Swift 6.2 or later:

```bash
git clone https://github.com/eduardpoul/Retamp.git
cd Retamp
./build.sh                 # build into build/, with the self-test
./build.sh install         # build, copy to Applications and open
./build.sh release 1.2.3   # make the disk image for a release
tests/e2e.sh               # end-to-end test on a temporary folder
```

Retamp is written in Swift with no third-party dependencies. The engine is in `Sources/RetampCore`,
the app in `Sources/Retamp`. The notes on the on-disk format, the measurements and the recovery
journal are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), in Russian.

## License

[MIT](LICENSE)
