# TETRISH

A pure-Bash recreation of the **original text-based Tetris** — the version that
ran on the Soviet **Elektronika 60** terminal, where Alexey Pajitnov wrote the
game in 1985. That first build had no graphics at all; the whole game was drawn
out of ordinary text characters. This port reproduces that look and layout in
English, and runs in any modern terminal — Terminal.app, iTerm2, xterm, or over
SSH — using standard ANSI escape sequences and **pure Bash for the whole
engine**. No external tools are required beyond a shell.

```text
                           UP TIME 06:30
FULL LINES:   31      <!. . . . . . . . . . !>   7: LEFT       9: RIGHT
LEVEL:         4      <!. . . . . . . . . . !>         8: ROTATE
SCORE:      4195      <!. . . . . . . . . . !>   4: SPEED UP   5: DROP
X X X X               <!. . . [][][]. . . . !>   1: SHOW NEXT
                      <!. . . . []. . . . . !>   0: ERASE THIS TEXT
 NEXT:                <!. . . . . . . . . . !>      SPACE - DROP
                      <!. . . . . . . . . . !>
   [][]               <!. . . . . . . . . . !>
     [][]             <!. . . . . . . . . . !>
                      <!. . . . . . . . . . !>
                      <!. . . . . . . . . . !>
                      <!. . . . . . . . . . !>
                      <!. . . . . . . . . . !>
                      <!. . . . . . . . . . !>
                      <!. . . . . . . . . . !>
                      <!. . . . . . . . . . !>
                      <!. . []. . . . . . . !>
                      <![][][][]. . . . . . !>
                      <![][][][][][][]. []. !>
                      <![]. [][][][][][][][]!>
                      <!====================!>
                        \/\/\/\/\/\/\/\/\/\/
```

## A little history

Tetris was written by **Alexey Pajitnov** in 1985 at the Computing Centre of the
Soviet Academy of Sciences. The very first version ran on an **Elektronika 60**,
a Soviet clone of the DEC LSI-11, attached to a text-only terminal that couldn't
draw graphics. So the entire game — the pieces, the well, the score — was built
out of ordinary text characters, entirely monochrome, pale green phosphor on a
black screen. Somehow that spartan grid was completely mesmerising.

That original screen is the thing this project recreates: not a modern Tetris
with smooth graphics and drop shadows, but the plain text grid exactly as it
looked on that terminal. The one change is language — the original's Russian
labels (`ПОЛНЫХ СТРОК`, `УРОВЕНЬ`, `СЧЁТ`, and the key list on the right) are
rendered here in English.

Why Bash? Because it's the same reason I ported [TREK52](http://github.com/rodneyshupe/trek52sh/)
to the shell: I have a habit of writing things in Bash that have no business
being written in Bash, purely for the fun of it. A full-screen, cursor-addressed
game with real-time gravity, collision detection, piece rotation and line
clearing is squarely in that category. The whole engine — the seven-bag
randomizer, the rotation maths, the playfield, the scoring — is plain Bash
arithmetic, with nothing forked out to an external program.

## Credits

- **Alexey Pajitnov** created Tetris in 1985. Every version since, including
  this one, descends from his original. Tetris® is a registered trademark of
  the Tetris Holding, LLC; this is an affectionate, non-commercial homage to the
  original text-mode presentation, not an official product.
- **Vadim Gerasimov** helped bring early Tetris to the IBM PC, which is how most
  of the world first saw it.
- The gameplay engine here — the Tetrimino table, the "fake" (Tetris-style)
  rotation rules, the seven-bag randomizer, line clearing and scoring — follows
  **tint**, Abraham vd Merwe's curses Tetris, as maintained by David Griffith:
  [github.com/DavidGriffith/tint](https://github.com/DavidGriffith/tint). Where
  tint used ncurses and C, this port reimplements the same logic in Bash.

## What this port is

- **Text, the way it started.** The playfield, pieces, score and help are all
  drawn out of plain text characters, mirroring the Elektronika 60 screen, with
  the labels in English.
- **Pure Bash.** The playfield is a flat indexed array; rotation, collision and
  line clearing are all Bash integer arithmetic. Randomness comes from `$RANDOM`.
- **Minimal dependencies.** No associative arrays are used, so it runs on the
  stock `/bin/bash` (version 3.2) that macOS still ships, as well as on older
  systems you might reach over SSH. It needs only `bash`, `stty` and `tput`.
- **Optional colour.** A `-c` / `--colour` flag paints each Tetrimino in its
  official Guideline colour. Off by default, so the original monochrome look is
  preserved. The colour codes have zero display width, so alignment is identical
  either way.
- **Optional sound.** A `-s` / `--sound` flag adds sound, off by default, with
  three levels: level 1 bells on a line clear, level 2 also bells on every move
  and rotate, and level 3 loops the Tetris theme (Korobeiniki) in the background
  while you play (with the bell off). Everything is synthesized in pure Bash —
  no audio files ship with the game.

## Requirements

- `bash` 3.2 or newer (the macOS system shell works)
- A terminal at least **72 columns × 24 rows** (the game checks and will ask you
  to enlarge the window if it's too small)

## Running it

```bash
chmod +x tetris.sh
./tetris.sh              # play in classic monochrome
./tetris.sh --colour     # play with coloured Tetriminos
./tetris.sh --sound      # bell on line clears (sound level 1)
./tetris.sh --sound=2    # also bell on every move/rotate (level 2; or -s -s)
./tetris.sh --music      # loop the Tetris theme while playing (same as --sound=3)
./tetris.sh --music -v 80  # theme at 80% volume (default 50)
./tetris.sh --next       # show the piece preview from the start
./tetris.sh --level 5    # start at level 5 (1-9)
./tetris.sh --help       # usage
```

You can also run it explicitly with bash: `bash tetris.sh`.

## Run it straight from the web

You can play without cloning the repo by piping the script straight into bash:

```bash
curl -fsSL https://raw.githubusercontent.com/rodneyshupe/tetrish/main/tetris.sh | bash
```

### Passing flags

In a plain `curl ... | bash` pipe, anything you append after `bash` is passed to
**bash itself, not to the game**. To pass flags to the game, use one of these:

```bash
# Process substitution: bash runs the downloaded file as $0, so flags after it
# go to the script.
bash <(curl -fsSL https://raw.githubusercontent.com/rodneyshupe/tetrish/main/tetris.sh) --colour

# Plain pipe with `-s --`: `-s` tells bash to read the script from stdin, and
# everything after `--` becomes the script's positional arguments.
curl -fsSL https://raw.githubusercontent.com/rodneyshupe/tetrish/main/tetris.sh | bash -s -- --colour
```

Either form accepts any of the game's flags, e.g. `--sound=2`, `--next`,
`--level 5`. (In the plain-pipe form the `-s` right after `bash` is bash's own
"read from stdin" flag, not the game's sound flag — the game's flags all go
after the `--`.)

> **Caution:** piping a remote script straight into a shell runs whatever that
> URL currently serves, sight unseen. Read the source first if you don't trust
> it.

## How to play

Tetriminos fall from the top of the playfield one at a time. Shift and rotate
them so each row fills completely; a full row is a line clear and everything
above it drops down. You **top out** — the game ends — when a newly spawned
Tetrimino can no longer fit at the top.

### The display

- **The playfield** (centre): 10 cells wide and 20 tall (the classic **well**).
  Empty cells show as dots; locked and falling minos show as `[]` pairs — plain
  in monochrome, tinted in the Tetrimino's colour in colour mode.
- **Statistics** (left): up time, full lines cleared, current level, and score.
- **Piece preview** (left, below the score): the next Tetrimino, shown when
  enabled with `1` or the `--next` flag.
- **Help** (right): the key list, exactly where the original printed it. You can
  erase it with `0`, just like the original.

### Controls

The keys follow the original's numeric-pad layout, with common alternatives
added for convenience. Press a single key — no Enter needed.

| Key(s)            | Action                         |
|-------------------|--------------------------------|
| `7` / `j` / Left  | Shift left                     |
| `9` / `l` / Right | Shift right                    |
| `8` / `k` / Up    | Rotate                         |
| `4` / Down        | Soft drop (one row)            |
| `5` / Space       | Hard drop (straight down, lock)|
| `1`               | Toggle the piece preview       |
| `0`               | Erase the help text            |
| `p`               | Pause                          |
| `q`               | Quit                           |

A **soft drop** moves the falling Tetrimino down one row while you keep control
of it; a **hard drop** sends it straight to the bottom and locks it immediately.

### Scoring and levels

- Each line clear scores on the familiar progression, multiplied by the current
  level: **40** for a single, **100** for a double, **300** for a triple, and
  **1200** for a four-line "Tetris".
- Every **10** lines cleared advances the level (up to level **9**), and each
  level increases the gravity so Tetriminos fall faster. The fall also speeds up
  gradually over time within a level.

## Colour mode

Running with `-c` / `--colour` draws each mino as a `[]` pair tinted in its
Tetrimino's official Tetris Guideline colour, and tints the score.

## Sound mode

Running with `-s` / `--sound` adds sound. It's off by default and has three
levels:

- **Level 1** — bell on each line clear. Select with a single `-s` / `--sound`.
- **Level 2** — also bell on every move and rotate. Select by repeating the flag
  (`-s -s`) or explicitly with `--sound=2` (or `-s2`).
- **Level 3** — loop the Tetris theme (Korobeiniki) in the background while a
  game is in progress; the bell is off at this level. Select with `-m` /
  `--music`, or with `-s -s -s` / `--sound=3` (or `-s3`). The music starts when a
  game begins, stops at game over, and is cleaned up on quit or Ctrl-C. It needs
  a WAV player (`afplay` on macOS; `aplay`/`paplay`/`ffplay` on Linux); without
  one, level 3 is silent.

The theme is synthesized in pure Bash — a square-wave voice built from integer
sample math — and written to a temporary WAV once per session. No audio files
are shipped or downloaded.

The music volume defaults to **50%** and can be adjusted with
`-v N` / `--musicvolume N` (0–100). For example, `--music -v 80` plays the
theme at 80% volume.

The bell is sounded in the background so it never delays the falling piece or
your keypresses. Whether you hear a tone, see a visual flash, or nothing at all
depends on your terminal's bell settings.

## Implementation notes

- **Playfield model.** The playfield is a flat, index-addressed Bash array
  (`row * COLS + col`) rather than an associative array, which is what lets the
  script run on bash 3.2. The array holds only **locked minos**; the falling
  Tetrimino is drawn on top as an overlay and is written into the playfield
  exactly once, at the moment it locks. Keeping the piece out of the playfield
  array means collision tests never trip over the piece's own cells.
- **Tetriminos and rotation.** The seven Tetriminos and their rotation behaviour
  follow tint's table: T, J and L rotate through four orientations; S, Z and I
  flip between two; and O never rotates — so each Tetrimino spins the way Tetris
  players expect rather than the mathematically pure way.
- **Seven-bag randomizer.** Tetriminos are drawn from a shuffled bag of all
  seven, refilled when empty, so you always get one of each before any repeats —
  the Guideline's Random Generator, the same scheme modern Tetris and tint use.
- **Real-time gravity.** The main loop reads a single keypress with a timeout
  derived from the level; when the timeout expires with no key, gravity moves the
  falling Tetrimino down one row. That keeps it falling on its own while still
  responding immediately to input, with no background processes.
- **State via globals.** Bash command substitution `$(...)` runs in a subshell,
  so any function that has to mutate game state (draw from the bag, shift,
  rotate, drop, clear lines) returns its result through a global variable and is
  called directly, never captured in `$(...)`.
- **Terminal handling.** The terminal is switched to no-echo single-key mode for
  play and always restored on exit (including on Ctrl-C), and the cursor is
  hidden while the playfield is on screen.

## See also

- [Tetris glossary](https://tetris.fandom.com/wiki/Glossary) — definitions of
  the terms used here (playfield, Tetrimino, mino, lock, line clear, top out).
- [tint](https://github.com/DavidGriffith/tint) — the curses Tetris whose engine
  this port follows.

## Licence

Tetris® is a registered trademark of Tetris Holding, LLC. This project is a
non-commercial, educational homage to the original 1985 text-mode presentation
and is not affiliated with or endorsed by the Tetris Company. The Bash code
itself is offered in the public domain, no rights reserved — have fun, and give
Alexey Pajitnov the credit for the game.
