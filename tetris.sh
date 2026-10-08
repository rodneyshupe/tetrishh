#!/usr/bin/env bash

declare -r TITLE="TETRISH"
declare -r VERSION="1.2.3"
declare -r AUTHOR="Rodney Shupe <rodney@shupe.ca>"
declare -r ABOUT="A clone of the original text-based Tetris for standard terminals, written in Bash."

#
# TETRISH - A text-mode Tetris clone
#
# A recreation of the original text-based Tetris as it appeared on the Soviet
# Elektronika 60 terminal (Alexey Pajitnov, 1985). The classic screen drew the
# well between "<!" and "!>" borders over a dotted background, with a "\/\/\/"
# floor, a statistics panel on the left, and a help panel on the right. This
# port reproduces that layout in English and runs in any modern terminal
# (Terminal.app, iTerm2, xterm, over ssh, etc.) using standard ANSI/VT100
# escape sequences.
#
# Functional reference: tint by Abraham vd Merwe / David Griffith
#   https://github.com/DavidGriffith/tint
# The tetrimino table, "fake" (Tetris-style) rotation, 7-bag randomizer, line
# clearing and scoring all follow tint's engine.
#
# Design notes:
#   * All game logic is pure Bash arithmetic -- no external programs.
#   * The playfield is a flat indexed array addressed by (row*COLS + col), so no
#     associative arrays are needed and it runs on the stock macOS bash 3.2.
#   * Gravity timing uses a non-blocking single-key read with a timeout, so the
#     falling piece drops on its own while still responding immediately to keys.
#   * Randomness comes from Bash's $RANDOM.
#
# Requires: bash 3.2+

set -u

# Boolean constants. Bash's own convention is that 0 == success/true, so TRUE=0
# and FALSE=1 lets the (( flag == TRUE )) idiom read naturally.
declare -r TRUE=0
declare -r FALSE=1

# ---------------------------------------------------------------------------
#  Default constants
# ---------------------------------------------------------------------------

# Playfield dimensions (the classic well is 10 wide by 20 tall).
declare -r COLS=10
declare -r ROWS=20

# Each cell is drawn two terminal columns wide, matching the original's square
# look (a block is two characters, the background is two characters).
declare -r CELL_W=2

# Level bounds and how many completed lines advance a level.
declare -r MIN_LEVEL=1
declare -r MAX_LEVEL=9
declare -r LINES_PER_LEVEL=10

# Minimum terminal size the fixed layout needs. The well plus both side panels
# fit comfortably inside 72 columns; the tallest column is the well at 24 rows.
declare -r DEFAULT_MIN_COLS=72
declare -r DEFAULT_MIN_ROWS=25

# Logical screen used for centring the splash: the classic 80x25 text console,
# regardless of the actual (possibly larger) terminal, so the title sits where
# it would on an 80x25 display rather than drifting to the middle of a big window.
declare -r SCREEN_COLS=80
declare -r SCREEN_ROWS=25

# Colour is off by default so the original monochrome look is preserved.
declare -r DEFAULT_USE_COLOUR=${FALSE}

# Sound level: 0 = off, 1 = bell on line clears only, 2 = also bell on every
# move/rotate; 3 = loop the Korobeiniki theme in the background while playing
# (the bell is silent at level 3, since the music replaces it). Off by default.
# Each -s / --sound raises the level by one (so -ss selects level 2); --sound=N
# / -sN sets it explicitly.
declare -r SOUND_OFF=0
declare -r SOUND_CLEARS=1
declare -r SOUND_MOVES=2
declare -r SOUND_MUSIC=3
declare -r SOUND_MAX=${SOUND_MUSIC}
declare -r DEFAULT_SOUND_LEVEL=${SOUND_OFF}

# Arguments (initialized from the defaults; set by parse_arguments).
declare arg_use_colour=${DEFAULT_USE_COLOUR}
declare arg_sound_level=${DEFAULT_SOUND_LEVEL}
declare arg_music_volume=50          # music volume as a percentage (0-100), default 50%
declare arg_start_level=${MIN_LEVEL}

MIN_COLS=${DEFAULT_MIN_COLS}
MIN_ROWS=${DEFAULT_MIN_ROWS}

# ---------------------------------------------------------------------------
#  Global state
# ---------------------------------------------------------------------------

# The playfield is a flat array of COLS*ROWS cells addressed by (row*COLS + col).
# 0 == empty; 1..7 == a locked mino of that Tetrimino's colour id. (The playfield
# is the grid pieces fall into; older Tetris games called it the "well", which is
# the look this port draws with its <! !> borders.)
declare -a playfield

# Current falling piece: Tetrimino id, rotation state, and top-left origin
# (px,py). The four occupied cells are computed from the Tetrimino table +
# rotation.
cur_tetrimino=0 cur_rot=0 cur_px=0 cur_py=0
next_tetrimino=0

# 7-bag randomizer: a shuffled list of the Tetrimino ids 1..7, consumed in order
# and reshuffled when exhausted, so every seven pieces contain one of each
# Tetrimino.
declare -a bag
bag_pos=7        # force a reshuffle on first draw

# Score / progress.
score=0
lines_cleared=0
level=${MIN_LEVEL}
show_next=${FALSE}   # piece preview: off by default, toggled by the "show next" command
show_help=${TRUE}    # the help panel; the original lets you erase it

# Up-time clock: SECONDS is reset at the start of each game; the top-of-screen
# "up time" counter shows elapsed play time as MM:SS.
start_seconds=0
last_uptime=-1       # last MM:SS drawn, so we only repaint when it changes

exit_game=${FALSE}

# ---------------------------------------------------------------------------
#  ANSI escape sequences
# ---------------------------------------------------------------------------
ESC=$'\033'
clear_screen="${ESC}[H${ESC}[2J"
clear_line="${ESC}[K"

# ---------------------------------------------------------------------------
#  Colour support (enabled with -c / --colour)
# ---------------------------------------------------------------------------
# Off by default so the original monochrome look is preserved. When enabled,
# cwrap wraps text in an SGR colour and a reset. The colour codes have zero
# display width, so screen alignment is unaffected either way. USE_COLOUR is a
# boolean (TRUE/FALSE); parse_arguments sets it from arg_use_colour.
USE_COLOUR=${DEFAULT_USE_COLOUR}

# Sound support (enabled with -s / --sound). Off by default. SOUND_LEVEL is one
# of SOUND_OFF / SOUND_CLEARS / SOUND_MOVES / SOUND_MUSIC: at SOUND_CLEARS the
# bell rings on a line clear, at SOUND_MOVES it also rings on every move/rotate,
# and at SOUND_MUSIC the Korobeiniki theme loops in the background instead (the
# bell is silent). ring_bell takes the minimum level at which it should sound.
# parse_arguments sets SOUND_LEVEL from arg_sound_level (via main).
SOUND_LEVEL=${DEFAULT_SOUND_LEVEL}
C_RESET="${ESC}[0m"
C_GREEN="${ESC}[32m"
C_YELLOW="${ESC}[33m"
C_RED="${ESC}[31m"
C_CYAN="${ESC}[96m"
C_MSG="${ESC}[93m"

# Per-Tetrimino colours (index 1..7), following the official Tetris Guideline
# palette (standardized since 2001): I=cyan, O=yellow, T=purple, S=green,
# Z=red, J=blue, L=orange. The index is the shape id; see the tetrimino table
# below for which id is which Tetrimino. These use 256-colour SGR codes (every
# modern terminal supports them) so the seven colours stay vivid and clearly
# distinct even when drawn as thin "[]" outlines rather than solid blocks --
# in particular Z (red) and J (blue) no longer read alike.
declare -a TETRIMINO_COLOUR
TETRIMINO_COLOUR[1]="${ESC}[38;5;196m" # Z-Tetrimino : red
TETRIMINO_COLOUR[2]="${ESC}[38;5;40m"  # S-Tetrimino : green
TETRIMINO_COLOUR[3]="${ESC}[38;5;129m" # T-Tetrimino : purple
TETRIMINO_COLOUR[4]="${ESC}[38;5;226m" # O-Tetrimino : yellow
TETRIMINO_COLOUR[5]="${ESC}[38;5;33m"  # J-Tetrimino : blue
TETRIMINO_COLOUR[6]="${ESC}[38;5;214m" # L-Tetrimino : orange
TETRIMINO_COLOUR[7]="${ESC}[38;5;51m"  # I-Tetrimino : cyan

# A mino is drawn as the two-character pair "[]" in both monochrome and colour
# mode -- in colour mode it is simply tinted in the Tetrimino's foreground
# colour (rather than a reverse-video solid block). mino_tile centralizes this.
BLOCK_MONO='[]'
BLOCK_COLOUR='[]'

# mino_tile CID : print a single mino ("[]") for Tetrimino colour id CID. In
# colour mode it is the "[]" glyphs in that colour; in monochrome it is plain
# "[]". Emits no cursor movement -- the caller positions the cursor first.
function mino_tile() {
    if (( USE_COLOUR == TRUE )); then
        printf '%s%s%s' "${TETRIMINO_COLOUR[$1]}" "$BLOCK_COLOUR" "$C_RESET"
    else
        printf '%s' "$BLOCK_MONO"
    fi
}

# ---------------------------------------------------------------------------
#  Tetriminos (Shape) table
# ---------------------------------------------------------------------------
# The seven Tetriminos, each described by four (x,y) block offsets from the
# piece origin, following tint's TETRIMINO table. Rotation is done mathematically
# on these offsets (see fake_rotate) with tint's "fake" rules so each Tetrimino
# spins the way Tetris players expect rather than the mathematically pure way.
#
# Two parallel arrays, indexed by Tetrimino id 1..7:
#   TETRIMINO_OFFS - the four cell offsets, as "x0 y0 x1 y1 x2 y2 x3 y3".
#   TETRIMINO_ROT  - the rotation class, naming how that Tetrimino spins:
#       two_ccw  two rotation states, CCW from spawn (Z)
#       two_cw   two rotation states, CW  from spawn (S, I)
#       four     full four-way rotation                (T, J, L)
#       none     never rotates                         (O, the square)
# (Earlier this was a numeric 'type' inherited from tint that happened to equal
# id-1; the named class is clearer and doesn't depend on table ordering.)
declare -a TETRIMINO_OFFS TETRIMINO_ROT
#                x0 y0  x1 y1  x2 y2  x3 y3
TETRIMINO_OFFS[1]="1 0  0 0  0 -1  -1 -1"; TETRIMINO_ROT[1]=two_ccw # Z-Tetrimino : red
TETRIMINO_OFFS[2]="1 -1  0 -1  0 0  -1 0"; TETRIMINO_ROT[2]=two_cw  # S-Tetrimino : green
TETRIMINO_OFFS[3]="-1 0  0 0  1 0  0 1";   TETRIMINO_ROT[3]=four    # T-Tetrimino : purple
TETRIMINO_OFFS[4]="-1 -1  0 -1  -1 0  0 0"; TETRIMINO_ROT[4]=none   # O-Tetrimino : yellow
TETRIMINO_OFFS[5]="-1 1  -1 0  0 0  1 0";  TETRIMINO_ROT[5]=four    # J-Tetrimino : blue
TETRIMINO_OFFS[6]="1 1  1 0  0 0  -1 0";   TETRIMINO_ROT[6]=four    # L-Tetrimino : orange
TETRIMINO_OFFS[7]="-1 0  0 0  1 0  2 0";   TETRIMINO_ROT[7]=two_cw  # I-Tetrimino : cyan

# Live offsets for the current piece (mutated by rotation), and a scratch copy
# used to test whether a rotation is allowed before committing to it.
declare -a live_x live_y test_x test_y
# Whether each Tetrimino is currently in its "flipped" state (for the two-state
# pieces), indexed by Tetrimino id. Reset when a new piece spawns.
declare -a tetrimino_flipped

# ---------------------------------------------------------------------------
#  Usage / argument parsing
# ---------------------------------------------------------------------------

function usage() {
  echo "${TITLE} ${VERSION}
${AUTHOR}
${ABOUT}

USAGE:
    tetris.sh [FLAGS] [OPTIONS]

FLAGS:
    -c, --colour        Enable coloured blocks and status
    -n, --next          Show the next piece from the start
    -s, --sound         Enable sound. Repeat (-s -s -s) or use --sound=N for a
                        level. Level 1: bell on line clears; level 2: also bell
                        on every move/rotate; level 3: loop the Tetris theme
                        (Korobeiniki) during play (bell off)
    -m, --music         Play the Tetris theme during play (same as --sound=3)
    -h, --help          Prints help information
    -V, --version       Prints version information

OPTIONS:
    -l, --level <N>     Start at level N (${MIN_LEVEL}-${MAX_LEVEL})
    -v, --musicvolume <N>  Music volume as a percentage (0-100, default 50)

CONTROLS:
    7 / j / Left        Move left
    9 / l / Right       Move right
    8 / k / Up          Rotate
    4 / Down            Speed up (soft drop one row)
    5 / Space           Drop
    1                   Toggle show-next
    0                   Erase the help text
    p                   Pause
    q                   Quit

ARGS:
    Requires a terminal of at least ${MIN_COLS}x${MIN_ROWS}.
"
}

# Parse command-line options into the arg_* globals. Mirrors the reference's
# while/case pattern. --color is kept as an undocumented alias for --colour.
function parse_arguments() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      -h|--help)
        usage
        exit 0
        ;;
      -V|--version)
        echo "${TITLE} ${VERSION}"
        exit 0
        ;;
      -c|--color|--colour)
        arg_use_colour=${TRUE}
        shift
        ;;
      -n|--next)
        show_next=${TRUE}
        shift
        ;;
      -s|--sound)
        # Bare flag raises the sound level by one, capped at SOUND_MAX, so a
        # single -s is level 1 (line clears), -s -s is level 2 (also move/
        # rotate), and -s -s -s is level 3 (background music).
        arg_sound_level=$(( arg_sound_level + 1 ))
        (( arg_sound_level > SOUND_MAX )) && arg_sound_level=${SOUND_MAX}
        shift
        ;;
      -ss)
        # Bundled shorthand for level 2 (move/rotate bells).
        arg_sound_level=${SOUND_MOVES}
        shift
        ;;
      -sss)
        # Bundled shorthand for level 3 (background music).
        arg_sound_level=${SOUND_MUSIC}
        shift
        ;;
      -m|--music)
        # Convenience alias: jump straight to level 3 (background music),
        # equivalent to -s -s -s.
        arg_sound_level=${SOUND_MUSIC}
        shift
        ;;
      -s[0-9]|--sound=[0-9])
        # Explicit level: -sN or --sound=N (N is the trailing digit).
        arg_sound_level=${1: -1}
        if (( arg_sound_level > SOUND_MAX )); then
          printf 'Sound level must be %d-%d\n\n' "${SOUND_OFF}" "${SOUND_MAX}" >&2
          usage >&2
          exit 2
        fi
        shift
        ;;
      -v|--musicvolume)
        shift
        if [[ $# -eq 0 || ! "$1" =~ ^[0-9]+$ ]]; then
          printf 'Option --musicvolume requires a number 0-100\n\n' >&2
          usage >&2
          exit 2
        fi
        arg_music_volume=$(( 10#$1 ))
        if (( arg_music_volume < 0 || arg_music_volume > 100 )); then
          printf 'Music volume must be between 0 and 100\n\n' >&2
          exit 2
        fi
        shift
        ;;
      -l|--level)
        shift
        if [[ $# -eq 0 || ! "$1" =~ ^[0-9]+$ ]]; then
          printf 'Option --level requires a number %d-%d\n\n' "${MIN_LEVEL}" "${MAX_LEVEL}" >&2
          usage >&2
          exit 2
        fi
        arg_start_level=$(( 10#$1 ))
        if (( arg_start_level < MIN_LEVEL || arg_start_level > MAX_LEVEL )); then
          printf 'Level must be between %d and %d\n\n' "${MIN_LEVEL}" "${MAX_LEVEL}" >&2
          exit 2
        fi
        shift
        ;;
      --)
        shift
        break
        ;;
      -*)
        printf 'Unknown option: %s\n\n' "$1" >&2
        usage >&2
        exit 2
        ;;
      *)
        printf 'Unexpected argument: %s\n\n' "$1" >&2
        usage >&2
        exit 2
        ;;
    esac
  done
}

# cwrap COLOUR TEXT -> echo TEXT wrapped in COLOUR..reset when colour is on,
# otherwise just TEXT. COLOUR is one of the C_* / TETRIMINO_COLOUR variables.
function cwrap() {
    if (( USE_COLOUR == TRUE )); then printf '%s%s%s' "$1" "$2" "$C_RESET"
    else printf '%s' "$2"
    fi
}

# ring_bell MIN_LEVEL -> sound the terminal bell, but only when the active
# SOUND_LEVEL is at least MIN_LEVEL (so line-clear bells pass MIN=SOUND_CLEARS
# and move/rotate bells pass MIN=SOUND_MOVES). Silent at SOUND_MUSIC: the
# background theme replaces the bell there, so bells are suppressed above
# SOUND_MOVES. Run in the background (`tput bel &`) and disowned so the bell
# never blocks the gravity/input loop; stderr is silenced in case the terminfo
# entry lacks a bell capability. A no-op when sound is off or below MIN_LEVEL.
function ring_bell() {
    (( SOUND_LEVEL >= $1 && SOUND_LEVEL <= SOUND_MOVES )) || return 0
    tput bel 2>/dev/null &
    disown 2>/dev/null
}

# ---------------------------------------------------------------------------
#  Background music (sound level 3): Korobeiniki, the Tetris theme
# ---------------------------------------------------------------------------
# At SOUND_MUSIC the theme loops in the background while a game is in progress.
# The tune is synthesized once to a temp WAV (pure Bash -- a square-wave voice
# built from integer sample math, no awk/bc), then a background loop replays it
# with the platform's WAV player until the game ends. It is kept inline (rather
# than shelling out to a helper script) so the game stays a single
# self-contained script, which matters when it is run via `curl | bash`.

# Music synthesis parameters. 44100 Hz gives the integer square-wave period
# enough resolution to stay in tune; amplitude stays well under the 16-bit peak.
# The melody is repeated MUSIC_REPEATS times in the WAV so the file plays longer
# before the player loops it, minimizing the audible gap between loop passes.
declare -r MUSIC_SR=44100
declare -r MUSIC_AMP_MAX=1000      # peak amplitude at 100% volume
declare -r MUSIC_TEMPO_BPM=150
declare -r MUSIC_REPEATS=2         # A+B is played this many times per WAV

# Playback state: PID of the background replay loop, the temp WAV path, and the
# temp directory that holds it (removed on cleanup).
MUSIC_PID=""
MUSIC_WAV=""
MUSIC_WAV_DIR=""

# music_freq_chz NAME -> echo the note frequency in centihertz (Hz*100), 0 for a
# rest/unknown. Centihertz preserves two decimals of the equal-tempered pitch so
# the rounded integer period lands in tune. (bash 3.2 has no associative arrays.)
function music_freq_chz() {
    case "$1" in
        A4)   echo 44000 ;; B4)   echo 49388 ;; C5) echo 52325 ;; D5) echo 58733 ;;
        E5)   echo 65925 ;; F5)   echo 69846 ;; G5) echo 78399 ;; A5) echo 88000 ;;
        GS4)  echo 41530 ;; GS5)  echo 83061 ;;   # G#4 / G#5 (B-section)
        *)    echo 0 ;;
    esac
}

# The melody as "PITCH MILLIBEATS" (1000 = a quarter-note beat), so all timing
# is integer. This is the full Korobeiniki tune: the well-known "A" theme (two
# phrases) followed by the calmer, lower "B" theme (two phrases), so the loop
# plays the whole song before repeating rather than just the opening phrase.
declare -a MUSIC_MELODY
MUSIC_MELODY=(
    # --- A section (the famous opening), phrase 1 + variation ---
    "E5 1000" "B4 500"  "C5 500"  "D5 1000" "C5 500"  "B4 500"
    "A4 1000" "A4 500"  "C5 500"  "E5 1000" "D5 500"  "C5 500"
    "B4 1500" "C5 500"  "D5 1000" "E5 1000"
    "C5 1000" "A4 1000" "A4 1000" "REST 1000"
    "D5 1000" "F5 500"  "A5 500"  "G5 500"  "F5 500"
    "E5 1500" "C5 500"  "E5 1000" "D5 500"  "C5 500"
    "B4 1000" "B4 500"  "C5 500"  "D5 1000" "E5 1000"
    "C5 1000" "A4 1000" "A4 1000" "REST 1000"
    # --- B section (lower, sustained), phrase 1 + phrase 2 ---
    "E5 2000" "C5 2000" "D5 2000" "B4 2000"
    "C5 2000" "A4 2000" "GS4 2000" "REST 1000"
    "E5 2000" "C5 2000" "D5 2000" "B4 2000"
    "C5 1000" "E5 1000" "A5 2000" "GS5 2000"
)

# Little-endian octal-escape helpers (expanded later with printf %b so any byte,
# including NUL, round-trips). Each sets MREP/ESC-style output via a global.
MUSIC_ESC=""
function music_le16_esc() {
    local n=$1; (( n < 0 )) && n=$(( n + 65536 ))
    printf -v MUSIC_ESC '\\%03o\\%03o' "$(( n & 255 ))" "$(( (n >> 8) & 255 ))"
}
function music_le32_esc() {
    local n=$1
    printf -v MUSIC_ESC '\\%03o\\%03o\\%03o\\%03o' \
        "$(( n & 255 ))" "$(( (n >> 8) & 255 ))" \
        "$(( (n >> 16) & 255 ))" "$(( (n >> 24) & 255 ))"
}

# music_repeat UNIT COUNT -> set MUSIC_REP to COUNT copies of UNIT via binary
# doubling (O(log COUNT) concatenations), so long sample runs are cheap.
MUSIC_REP=""
function music_repeat() {
    local cur=$1 count=$2 acc=""
    while (( count > 0 )); do
        (( count & 1 )) && acc="$acc$cur"
        cur="$cur$cur"; count=$(( count >> 1 ))
    done
    MUSIC_REP="$acc"
}

# music_period FREQ_CHZ -> echo the square-wave period in whole samples, rounding
# the FULL period to nearest (odd allowed). round(sr/freq) with freq=chz/100 is,
# in integer math, (2*sr*100 + chz) / (2*chz).
function music_period() {
    local chz=$1 p=$(( (2 * MUSIC_SR * 100 + chz) / (2 * chz) ))
    (( p < 2 )) && p=2
    echo "$p"
}

# music_note_samples MILLIBEATS -> whole sample count for a note length.
# samples = millibeats * 60 * sr / (bpm * 1000).
function music_note_samples() {
    echo $(( $1 * 60 * MUSIC_SR / (MUSIC_TEMPO_BPM * 1000) ))
}

# music_emitted_samples FREQ_CHZ NSAMPLES -> how many samples the note actually
# emits: pitched notes are snapped to whole periods (mirrors music_note_pcm), a
# rest is verbatim. Used to size the WAV header so it matches the PCM exactly.
function music_emitted_samples() {
    local chz=$1 ns=$2 period nper
    (( chz <= 0 )) && { echo "$ns"; return; }
    period=$(music_period "$chz"); nper=$(( ns / period )); (( nper < 1 )) && nper=1
    echo $(( nper * period ))
}

# music_note_pcm FREQ_CHZ NSAMPLES -> print raw PCM for one note (square wave, or
# silence when FREQ_CHZ<=0). Emitted as whole periods so edges land on a level
# boundary (no clicks) without per-sample envelope work; an odd period puts the
# extra sample in the high half.
function music_note_pcm() {
    local chz=$1 ns=$2
    if (( chz <= 0 )); then
        music_repeat "$MUSIC_ZERO_ESC" "$ns"; printf '%b' "$MUSIC_REP"; return
    fi
    local period hi lo nper
    period=$(music_period "$chz")
    hi=$(( (period + 1) / 2 )); lo=$(( period - hi ))
    nper=$(( ns / period )); (( nper < 1 )) && nper=1
    music_repeat "$MUSIC_HI_ESC" "$hi"; local hi_block="$MUSIC_REP"
    music_repeat "$MUSIC_LO_ESC" "$lo"; local lo_block="$MUSIC_REP"
    music_repeat "$hi_block$lo_block" "$nper"
    printf '%b' "$MUSIC_REP"
}

# music_write_wav PATH -> synthesize the whole melody to a 16-bit mono WAV file.
function music_write_wav() {
    local path=$1 entry pitch mb chz ns total=0 data_bytes

    # Compute the actual amplitude from the volume percentage (0-100).
    local MUSIC_AMP=$(( MUSIC_AMP_MAX * arg_music_volume / 100 ))

    # Precompute the two square-wave levels and silence as escape strings.
    music_le16_esc "$MUSIC_AMP";        MUSIC_HI_ESC="$MUSIC_ESC"
    music_le16_esc "$(( -MUSIC_AMP ))"; MUSIC_LO_ESC="$MUSIC_ESC"
    music_le16_esc 0;                   MUSIC_ZERO_ESC="$MUSIC_ESC"

    # Total emitted samples (header must state the data size up front).
    # The melody is repeated MUSIC_REPEATS times so the WAV plays longer before
    # the player loops it, minimizing the audible gap between passes.
    local rep
    for (( rep=0; rep<MUSIC_REPEATS; rep++ )); do
        for entry in "${MUSIC_MELODY[@]}"; do
            read -r pitch mb <<<"$entry"
            chz=$(music_freq_chz "$pitch")
            ns=$(music_note_samples "$mb")
            total=$(( total + $(music_emitted_samples "$chz" "$ns") ))
        done
    done
    data_bytes=$(( total * 2 ))

    {
        # WAV header (44 bytes, PCM).
        printf 'RIFF'
        music_le32_esc $(( 36 + data_bytes )); printf '%b' "$MUSIC_ESC"
        printf 'WAVE'; printf 'fmt '
        music_le32_esc 16;                     printf '%b' "$MUSIC_ESC"
        music_le16_esc 1;                      printf '%b' "$MUSIC_ESC"   # PCM
        music_le16_esc 1;                      printf '%b' "$MUSIC_ESC"   # mono
        music_le32_esc "$MUSIC_SR";            printf '%b' "$MUSIC_ESC"
        music_le32_esc $(( MUSIC_SR * 2 ));    printf '%b' "$MUSIC_ESC"
        music_le16_esc 2;                      printf '%b' "$MUSIC_ESC"
        music_le16_esc 16;                     printf '%b' "$MUSIC_ESC"
        printf 'data'
        music_le32_esc "$data_bytes";          printf '%b' "$MUSIC_ESC"
        # PCM samples (melody repeated MUSIC_REPEATS times to match header).
        for (( rep=0; rep<MUSIC_REPEATS; rep++ )); do
            for entry in "${MUSIC_MELODY[@]}"; do
                read -r pitch mb <<<"$entry"
                chz=$(music_freq_chz "$pitch")
                ns=$(music_note_samples "$mb")
                music_note_pcm "$chz" "$ns"
            done
        done
    } >"$path"
}

# music_player_cmd -> echo the available WAV player command, or empty if none.
function music_player_cmd() {
    if   command -v afplay >/dev/null 2>&1; then echo afplay
    elif command -v aplay  >/dev/null 2>&1; then echo "aplay -q"
    elif command -v paplay >/dev/null 2>&1; then echo paplay
    elif command -v ffplay >/dev/null 2>&1; then echo "ffplay -nodisp -autoexit -loglevel quiet"
    fi
}

# music_start -> begin looping the theme in the background (level 3 only). Synth
# the WAV once (lazily, on first start), then launch a background replay loop and
# record its PID. No-op unless SOUND_LEVEL is SOUND_MUSIC, if a player is
# unavailable, or if music is already playing.
function music_start() {
    (( SOUND_LEVEL == SOUND_MUSIC )) || return 0
    [[ -n "$MUSIC_PID" ]] && return 0            # already playing
    local player; player=$(music_player_cmd)
    [[ -z "$player" ]] && return 0               # no player available; stay silent

    if [[ -z "$MUSIC_WAV" ]]; then
        # macOS mktemp only substitutes X's at the very END of the template, so
        # the ".wav" cannot follow them. Make a temp dir (X's last) and put a
        # fixed-named WAV inside it; MUSIC_WAV_DIR is removed in music_cleanup.
        MUSIC_WAV_DIR=$(mktemp -d "${TMPDIR:-/tmp}/tetrish-music.XXXXXX" 2>/dev/null) || { MUSIC_WAV=""; return 0; }
        MUSIC_WAV="$MUSIC_WAV_DIR/korobeiniki.wav"
        music_write_wav "$MUSIC_WAV"
    fi

    # Background loop: replay the clip forever. Player output is silenced so it
    # can't corrupt the game screen. Record the loop's PID for music_stop.
    ( while :; do $player "$MUSIC_WAV" >/dev/null 2>&1 || break; done ) &
    MUSIC_PID=$!
    disown 2>/dev/null
}

# music_stop -> stop background music if playing. Killing the loop subshell
# alone is not enough: its player child (afplay) gets reparented to init and
# keeps playing, and once the loop is gone `pkill -P` can no longer find that
# child. So capture the current player child FIRST (while the loop still owns
# it), then kill the loop so it stops respawning, then kill the captured child.
# A short retry catches the rare case where the loop had just spawned a new
# child in the gap.
function music_stop() {
    [[ -z "$MUSIC_PID" ]] && return 0
    local child tries
    child=$(pgrep -P "$MUSIC_PID" 2>/dev/null)   # the player it is running now
    kill "$MUSIC_PID" 2>/dev/null                # stop the respawning loop
    [[ -n "$child" ]] && kill $child 2>/dev/null # stop the (now-orphaned) player
    wait "$MUSIC_PID" 2>/dev/null
    # Safety net: if a player slipped through, kill any still pointing at our WAV.
    for tries in 1 2 3; do
        pgrep -f "$MUSIC_WAV" >/dev/null 2>&1 || break
        pkill -f "$MUSIC_WAV" 2>/dev/null
        sleep 0.05
    done
    MUSIC_PID=""
}

# music_cleanup -> stop music and remove the temp WAV + its dir (called from the
# exit trap).
function music_cleanup() {
    music_stop
    [[ -n "$MUSIC_WAV_DIR" ]] && rm -rf "$MUSIC_WAV_DIR" 2>/dev/null
    MUSIC_WAV=""; MUSIC_WAV_DIR=""
}

# cursor X Y -> move the cursor to (x,y), 0-indexed (column x, row y).
function cursor() {
    printf '%s[%d;%dH' "$ESC" "$(( $2 + 1 ))" "$(( $1 + 1 ))"
}

# Right-justify integer N in WIDTH columns.
function rnum() { printf '%*d' "$2" "$1"; }

# ---------------------------------------------------------------------------
#  Screen geometry
# ---------------------------------------------------------------------------
# The well is drawn with a "<!" left border and "!>" right border, a dotted
# interior, and a "<!==...==!>" base with a "\/\/" floor beneath it. The left
# stats panel and right help panel flank it, mirroring the original screen. Row
# 0 is reserved for the "up time" counter, so the well/panels start at row 1.

# Column (0-indexed) where the left border "<!" begins.
well_x=22
# Row (0-indexed) where the top interior row of the well is drawn. Row 0 holds
# the up-time counter, so the playfield begins on row 1.
well_y=1
# Left stats panel origin (Lines / Level / Score).
stats_x=0
stats_y=1
# Piece preview origin, in the LEFT panel below the score (matching the original
# layout). Set by compute_layout.
preview_x=0
preview_y=0
# Up-time counter origin (top row, above the well). Set by compute_layout.
uptime_x=0
uptime_y=0
# Right help panel origin (computed from the well position + width).
help_x=0
help_y=0

function compute_layout() {
    # Interior width in terminal columns.
    local interior=$(( COLS * CELL_W ))
    # Right panel sits a few columns to the right of the "!>" border.
    help_x=$(( well_x + 2 + interior + 2 + 3 ))
    help_y=1
    # Piece preview lives in the left panel, a few rows below the score.
    preview_x=1
    preview_y=$(( stats_y + 5 ))
    # Up-time counter sits on row 0, centred over the well interior. The
    # interior is COLS*CELL_W columns wide and starts at well_x+2 (just past the
    # "<!" border); the label "UP TIME MM:SS" is a fixed 13 chars (MM:SS is
    # zero-padded), so centre it by insetting (interior - 13) / 2 columns.
    uptime_y=0
    local uptime_label_w=13
    local uptime_inset=$(( (interior - uptime_label_w) / 2 ))
    (( uptime_inset < 0 )) && uptime_inset=0
    uptime_x=$(( well_x + 2 + uptime_inset ))
}

# ---------------------------------------------------------------------------
#  Playfield helpers
# ---------------------------------------------------------------------------

function playfield_get() { echo "${playfield[(($1)*COLS+($2))]}"; }   # row col
function playfield_set() { playfield[(($1)*COLS+($2))]=$3; }          # row col val

function clear_playfield() {
    local i
    for (( i=0; i<ROWS*COLS; i++ )); do playfield[$i]=0; done
}

# ---------------------------------------------------------------------------
#  7-bag randomizer
# ---------------------------------------------------------------------------
# Produces each of the seven Tetriminos once before repeating, matching modern
# Tetris (and tint's) behaviour. Fisher-Yates shuffle using $RANDOM.

function shuffle_bag() {
    local i j tmp
    bag=(1 2 3 4 5 6 7)
    for (( i=6; i>0; i-- )); do
        j=$(( RANDOM % (i + 1) ))
        tmp=${bag[$i]}; bag[$i]=${bag[$j]}; bag[$j]=$tmp
    done
    bag_pos=0
}

# Draw the next Tetrimino id from the bag. Returns via the global NEXT_PIECE
# rather than stdout: it mutates bag / bag_pos, and calling it in $(...) would
# run it in a subshell where those mutations (and the reshuffle) would be lost.
NEXT_PIECE=0
function next_from_bag() {
    if (( bag_pos >= 7 )); then shuffle_bag; fi
    NEXT_PIECE=${bag[$bag_pos]}
    bag_pos=$(( bag_pos + 1 ))
}

# ---------------------------------------------------------------------------
#  Piece geometry & rotation
# ---------------------------------------------------------------------------

# Load the base offsets for Tetrimino id $1 into the live_x / live_y arrays.
function load_tetrimino() {
    local sid=$1
    local -a parts
    parts=(${TETRIMINO_OFFS[$sid]})
    local i
    for (( i=0; i<4; i++ )); do
        live_x[$i]=${parts[$(( i*2 ))]}
        live_y[$i]=${parts[$(( i*2+1 ))]}
    done
    tetrimino_flipped[$sid]=${FALSE}
}

# real_rotate ARRAYSET CLOCKWISE: rotate the four offsets in the test_* arrays
# 90 degrees. CLOCKWISE is TRUE/FALSE. Mirrors tint's real_rotate:
#   clockwise:      x' = -y, y' =  x
#   anticlockwise:  x' =  y, y' = -x
function real_rotate() {
    local clockwise=$1 i tmp
    for (( i=0; i<4; i++ )); do
        tmp=${test_x[$i]}
        if (( clockwise == TRUE )); then
            test_x[$i]=$(( -${test_y[$i]} )); test_y[$i]=$tmp
        else
            test_x[$i]=${test_y[$i]}; test_y[$i]=$(( -tmp ))
        fi
    done
}

# fake_rotate TETRIMINO_ID DIRECTION: fill test_* from live_* then apply tint's
# "fake" rotation rules so each Tetrimino spins the Tetris way. DIRECTION is the
# requested clockwise flag (TRUE/FALSE); only the four-way pieces honour it.
# Returns (via the test_* arrays) the rotated candidate. It also reports back,
# through ROTATE_TOGGLED, whether a two-state piece's flipped flag should flip.
ROTATE_TOGGLED=${FALSE}
function fake_rotate() {
    local sid=$1 clockwise=$2 i
    for (( i=0; i<4; i++ )); do test_x[$i]=${live_x[$i]}; test_y[$i]=${live_y[$i]}; done
    ROTATE_TOGGLED=${FALSE}
    case "${TETRIMINO_ROT[$sid]}" in
        two_ccw)  # Z: CCW when not flipped, CW when flipped (two states).
            if (( ${tetrimino_flipped[$sid]} == TRUE )); then real_rotate "$TRUE"; else real_rotate "$FALSE"; fi
            ROTATE_TOGGLED=${TRUE}
            ;;
        two_cw)   # S and I: CW when not flipped, CCW when flipped (two states).
            if (( ${tetrimino_flipped[$sid]} == TRUE )); then real_rotate "$FALSE"; else real_rotate "$TRUE"; fi
            ROTATE_TOGGLED=${TRUE}
            ;;
        four)     # T, J, L: honour the requested direction (full four-way).
            real_rotate "$clockwise"
            ;;
        none)     # O (square): no rotation.
            ;;
    esac
}

# ---------------------------------------------------------------------------
#  Collision detection
# ---------------------------------------------------------------------------

# allowed OFFX_ARRAY... : test whether the four cells of the candidate piece,
# given as offset arrays $1_x/$1_y at origin (px,py), fit on the playfield (in
# bounds and not overlapping a locked mino). Reads px/py from the two extra
# args. Returns TRUE/FALSE via exit-style echo.
#
# Usage: allowed_at USE_TEST px py  (USE_TEST=1 reads test_*, else live_*)
function allowed_at() {
    local use_test=$1 px=$2 py=$3 i x y
    for (( i=0; i<4; i++ )); do
        if (( use_test == 1 )); then
            x=$(( px + ${test_x[$i]} )); y=$(( py + ${test_y[$i]} ))
        else
            x=$(( px + ${live_x[$i]} )); y=$(( py + ${live_y[$i]} ))
        fi
        # Out of bounds (left/right/bottom). The top is allowed to be off-screen
        # so pieces can spawn and rotate near the ceiling.
        (( x < 0 || x >= COLS || y >= ROWS )) && { echo "$FALSE"; return; }
        if (( y >= 0 )); then
            (( ${playfield[(($y)*COLS+($x))]} != 0 )) && { echo "$FALSE"; return; }
        fi
    done
    echo "$TRUE"
}

# ---------------------------------------------------------------------------
#  Drawing the piece on / off the playfield
# ---------------------------------------------------------------------------

# Stamp or erase the current falling Tetrimino into the playfield array. VAL is
# the colour id to write (the Tetrimino id) or 0 to erase.
function stamp_piece() {
    local val=$1 i x y
    for (( i=0; i<4; i++ )); do
        x=$(( cur_px + ${live_x[$i]} )); y=$(( cur_py + ${live_y[$i]} ))
        (( y >= 0 && y < ROWS && x >= 0 && x < COLS )) && playfield[(($y)*COLS+($x))]=$val
    done
}

# ---------------------------------------------------------------------------
#  Rendering
# ---------------------------------------------------------------------------

# Draw a single playfield cell at (row,col) reading its current value.
# Empty cells show the dotted background (". "); a mino shows as "[]" (tinted in
# the Tetrimino's colour when colour is on).
function draw_cell() {
    local row=$1 col=$2 v
    v=${playfield[(($row)*COLS+($col))]}
    cursor $(( well_x + 2 + col * CELL_W )) $(( well_y + row ))
    if (( v == 0 )); then
        cwrap "$C_GREEN" '. '
    else
        mino_tile "$v"
    fi
}

# Draw the whole well interior plus its borders and floor.
function draw_well() {
    local row col
    for (( row=0; row<ROWS; row++ )); do
        cursor "$well_x" $(( well_y + row )); printf '<!'
        for (( col=0; col<COLS; col++ )); do draw_cell "$row" "$col"; done
        cursor $(( well_x + 2 + COLS * CELL_W )) $(( well_y + row )); printf '!>'
    done
    # Base line: "<!====...====!>"
    cursor "$well_x" $(( well_y + ROWS ))
    printf '<!'
    local i
    for (( i=0; i<COLS*CELL_W; i++ )); do printf '='; done
    printf '!>'
    # Floor: a row of "\/" beneath the base.
    cursor $(( well_x + 2 )) $(( well_y + ROWS + 1 ))
    for (( i=0; i<COLS; i++ )); do printf '\\/'; done
}

# The left statistics panel: full lines, level, the full score, and a "score
# 1000s" marker row. The original rolled the score display over at 1000 and
# showed a marker under it per 1000 points; here the field shows the full score
# (so it never looks like it reset) and the markers are kept as a nod to that
# under-score thousands indicator.
function draw_stats() {
    cursor "$stats_x" $(( stats_y + 0 )); printf 'FULL LINES: %s' "$(rnum "$lines_cleared" 4)"
    cursor "$stats_x" $(( stats_y + 1 )); printf 'LEVEL:      %s' "$(rnum "$level" 4)"
    # Full score, right-justified in a fixed-width field so it never shrinks
    # back (the old "% 1000" display made a 4-5 digit score look like it reset)
    # and always stays left of the well border. The thousands are also shown as
    # markers on the row below, matching the original's under-score indicator.
    cursor "$stats_x" $(( stats_y + 2 )); printf 'SCORE:   %s' "$(cwrap "$C_YELLOW" "$(rnum "$score" 7)")"
    draw_score_1000s
}

# The "score 1000s" marker row, just below the score: one marker per 1000 points
# (matching the original's roll-over-at-1000 indicator). Cleared and redrawn in
# place; stays left of the well border.
function draw_score_1000s() {
    local thousands=$(( score / 1000 )) i
    # Cap markers to the space available left of the well border (each marker is
    # "X " = 2 columns). Any excess is summed into a trailing "+N" so a huge
    # score still fits without spilling into the playfield.
    local field_w=$(( well_x - stats_x - 1 ))
    (( field_w < 0 )) && field_w=0
    local max_markers=$(( field_w / 2 ))
    local markers=""
    if (( thousands <= max_markers )); then
        for (( i=0; i<thousands; i++ )); do markers+="X "; done
    else
        # Show as many markers as fit minus room for a count, then "+N".
        local shown=$(( max_markers - 3 )); (( shown < 0 )) && shown=0
        for (( i=0; i<shown; i++ )); do markers+="X "; done
        markers+="+$(( thousands - shown ))"
    fi
    cursor "$stats_x" $(( stats_y + 3 ))
    # Pad to the full field width so a shrinking count (new game) is erased.
    printf '%-*s' "$field_w" "$markers"
}

# The "up time" counter along the top row: elapsed play time as MM:SS, over the
# well. Only repaints when the second changes (tracked via last_uptime) so it
# doesn't flicker or cost work every loop.
function draw_uptime() {
    local elapsed=$(( SECONDS - start_seconds ))
    (( elapsed < 0 )) && elapsed=0
    (( elapsed == last_uptime )) && return
    last_uptime=$elapsed
    local mm=$(( elapsed / 60 )) ss=$(( elapsed % 60 ))
    cursor "$uptime_x" "$uptime_y"
    printf 'UP TIME %02d:%02d' "$mm" "$ss"
}

# The right help panel, echoing the original's key list (in English). The
# original lets you erase this text with "0"; show_help tracks that toggle.
function draw_help() {
    local x=$help_x y=$help_y
    # Always clear the panel region first so toggling off leaves no residue.
    local ln
    for (( ln=0; ln<7; ln++ )); do
        cursor "$x" $(( y + ln )); printf '%s' "$clear_line"
    done
    (( show_help == FALSE )) && return
    cursor "$x" $(( y + 0 )); printf '7: LEFT       9: RIGHT'
    cursor "$x" $(( y + 1 )); printf '      8: ROTATE'
    cursor "$x" $(( y + 2 )); printf '4: SPEED UP   5: DROP'
    cursor "$x" $(( y + 3 )); printf '1: SHOW NEXT'
    cursor "$x" $(( y + 4 )); printf '0: ERASE THIS TEXT'
    cursor "$x" $(( y + 5 )); printf '   SPACE - DROP'
}

# The piece preview: shows the next Tetrimino in the LEFT panel, below the score
# (matching the original layout). The preview area is a small region wholly left
# of the well border, so it never overlaps the playfield.
function draw_next() {
    local x=$preview_x y=$preview_y i r c
    # Clear the preview region: a label row plus a 3-row-tall area (piece cell
    # offsets span y = -1..1). Stay strictly left of the well border (well_x) so
    # we never wipe the playfield.
    local clearw=$(( well_x - preview_x - 1 ))
    (( clearw < 0 )) && clearw=0
    for (( r=0; r<4; r++ )); do
        cursor "$x" $(( y + r )); printf '%*s' "$clearw" ''
    done
    (( show_next == FALSE )) && return
    cursor "$x" "$y"; printf 'NEXT:'
    local -a parts; parts=(${TETRIMINO_OFFS[$next_tetrimino]})
    # Draw the four minos below the label. Cell offsets span x = -1..2 and
    # y = -1..1, so origin (ox,oy) is chosen to keep every cell inside the
    # cleared region and below the label row.
    local ox=$(( x + 2 )) oy=$(( y + 2 ))
    for (( i=0; i<4; i++ )); do
        c=${parts[$(( i*2 ))]}; r=${parts[$(( i*2+1 ))]}
        cursor $(( ox + c * CELL_W )) $(( oy + r ))
        mino_tile "$next_tetrimino"
    done
}

# Redraw the entire screen from scratch.
function refresh_screen() {
    printf '%s' "$clear_screen"
    last_uptime=-1     # force the up-time counter to repaint
    draw_uptime
    draw_well
    draw_stats
    draw_help
    draw_next
}

# ---------------------------------------------------------------------------
#  Scoring
# ---------------------------------------------------------------------------
# Classic line-clear scoring scaled by level: more lines cleared at once is
# worth disproportionately more. Values follow the familiar 40/100/300/1200
# progression (times the current level).

function score_lines() {
    local n=$1 base
    case "$n" in
        1) base=40 ;;
        2) base=100 ;;
        3) base=300 ;;
        4) base=1200 ;;
        *) base=0 ;;
    esac
    score=$(( score + base * level ))
}

# ---------------------------------------------------------------------------
#  Line clearing
# ---------------------------------------------------------------------------

# Line clear: remove any completely filled rows (no holes) and move the rows
# above them down. Returns the number of lines cleared via CLEARED_LINES.
CLEARED_LINES=0
function clear_full_lines() {
    local row col full write_row
    write_row=$(( ROWS - 1 ))
    CLEARED_LINES=0
    # Compact non-full rows downward into a fresh playfield.
    local -a new_playfield
    local i
    for (( i=0; i<ROWS*COLS; i++ )); do new_playfield[$i]=0; done
    for (( row=ROWS-1; row>=0; row-- )); do
        full=${TRUE}
        for (( col=0; col<COLS; col++ )); do
            if (( ${playfield[(($row)*COLS+($col))]} == 0 )); then full=${FALSE}; break; fi
        done
        if (( full == TRUE )); then
            CLEARED_LINES=$(( CLEARED_LINES + 1 ))
        else
            for (( col=0; col<COLS; col++ )); do
                new_playfield[(($write_row)*COLS+($col))]=${playfield[(($row)*COLS+($col))]}
            done
            write_row=$(( write_row - 1 ))
        fi
    done
    for (( i=0; i<ROWS*COLS; i++ )); do playfield[$i]=${new_playfield[$i]}; done
}

# ---------------------------------------------------------------------------
#  Piece spawning & movement
# ---------------------------------------------------------------------------

# Spawn the next Tetrimino at the top-centre of the playfield. Sets SPAWN_OK to
# TRUE if it fits (game continues) or FALSE if it collides immediately -- i.e.
# the stack has reached the top and the player has "topped out" (game over).
#
# NOTE: this mutates many globals (cur_tetrimino, cur_px/py, the live_* arrays
# via load_tetrimino, and the bag via next_from_bag), so it MUST be called
# directly, not in $(...), or those mutations would be lost in the subshell.
# The result comes back via SPAWN_OK.
# IMPORTANT invariant: the `playfield` array holds ONLY locked minos. The
# falling piece is never stored in `playfield`; it is drawn on top of it for
# display and its four cells are computed live from cur_px/cur_py + live_*. This
# keeps collision tests (allowed_at) free of self-collision, so a piece can
# always move into the cells it currently occupies. The piece is written into
# `playfield` exactly once, when it locks (lock_and_next -> stamp_piece).

SPAWN_OK=${TRUE}
function spawn_piece() {
    cur_tetrimino=$next_tetrimino
    next_from_bag; next_tetrimino=$NEXT_PIECE
    load_tetrimino "$cur_tetrimino"
    cur_rot=0
    cur_px=$(( COLS / 2 ))
    cur_py=1
    draw_next
    if [[ "$(allowed_at 0 "$cur_px" "$cur_py")" == "$TRUE" ]]; then
        SPAWN_OK=${TRUE}
    else
        SPAWN_OK=${FALSE}
    fi
}

# Redraw the playfield cells the piece currently occupies from the LOCKED
# playfield (i.e. erase the piece visually, revealing background/minos beneath).
function erase_piece_cells() {
    local i x y
    for (( i=0; i<4; i++ )); do
        x=$(( cur_px + ${live_x[$i]} )); y=$(( cur_py + ${live_y[$i]} ))
        (( y >= 0 && y < ROWS && x >= 0 && x < COLS )) && draw_cell "$y" "$x"
    done
}

# Draw the piece on top of the playfield (in its Tetrimino colour) without
# storing it in the playfield array. Used after every move so the piece appears
# in its new spot.
function draw_piece_overlay() {
    local i x y
    for (( i=0; i<4; i++ )); do
        x=$(( cur_px + ${live_x[$i]} )); y=$(( cur_py + ${live_y[$i]} ))
        (( y >= 0 && y < ROWS && x >= 0 && x < COLS )) || continue
        cursor $(( well_x + 2 + x * CELL_W )) $(( well_y + y ))
        mino_tile "$cur_tetrimino"
    done
}

# Try to move the piece by (dx,dy). Sets MOVED to TRUE if it moved, else FALSE.
# The playfield isn't touched (piece isn't stored there); only cur_px/cur_py
# change and the affected cells are repainted. Must run in the current shell.
MOVED=${FALSE}
function try_move() {
    local dx=$1 dy=$2 nx=$(( cur_px + $1 )) ny=$(( cur_py + $2 ))
    if [[ "$(allowed_at 0 "$nx" "$ny")" == "$TRUE" ]]; then
        erase_piece_cells
        cur_px=$nx; cur_py=$ny
        draw_piece_overlay
        MOVED=${TRUE}
    else
        MOVED=${FALSE}
    fi
}

# Try to rotate the piece (clockwise TRUE/FALSE). Sets MOVED to TRUE if rotated.
# Mutates the live_* arrays; must not run in a subshell.
function try_rotate() {
    local clockwise=$1
    fake_rotate "$cur_tetrimino" "$clockwise"
    if [[ "$(allowed_at 1 "$cur_px" "$cur_py")" == "$TRUE" ]]; then
        erase_piece_cells
        # Commit the rotation: copy test_* into live_*, flip the state if needed.
        local i
        for (( i=0; i<4; i++ )); do live_x[$i]=${test_x[$i]}; live_y[$i]=${test_y[$i]}; done
        if (( ROTATE_TOGGLED == TRUE )); then
            if (( ${tetrimino_flipped[$cur_tetrimino]} == TRUE )); then tetrimino_flipped[$cur_tetrimino]=${FALSE}
            else tetrimino_flipped[$cur_tetrimino]=${TRUE}; fi
        fi
        draw_piece_overlay
        MOVED=${TRUE}
    else
        MOVED=${FALSE}
    fi
}

# Hard-drop the piece to the bottom. Sets DROPPED to the number of rows fallen.
# Mutates cur_py; must not run in a subshell.
DROPPED=0
function hard_drop() {
    DROPPED=0
    erase_piece_cells
    while [[ "$(allowed_at 0 "$cur_px" $(( cur_py + 1 )))" == "$TRUE" ]]; do
        cur_py=$(( cur_py + 1 ))
        DROPPED=$(( DROPPED + 1 ))
    done
    draw_piece_overlay
}

# ---------------------------------------------------------------------------
#  Level / speed
# ---------------------------------------------------------------------------

# Number of pieces that have locked this game. Used to speed gravity up
# gradually over time, on top of the coarser level-based speed. Reset per game.
pieces_locked=0

# Gravity delay in milliseconds. Two effects combine:
#   * Level: each level shaves 80ms off the base (~820ms at level 1).
#   * Time:  every few locked pieces shaves a little more off, so the fall
#            speeds up slowly as the game goes on even within a single level.
# The result is clamped to a floor of 80ms so it never becomes unplayable.
# Returned via GRAVITY_MS so the caller can slice it into poll intervals without
# relying on fractional `read -t` (unsupported on the stock macOS bash 3.2 --
# see read_key_timeout).
GRAVITY_MS=800
declare -r GRAVITY_FLOOR_MS=80
function gravity_delay() {
    local base=$(( 900 - level * 80 ))
    # Time-based creep: 10ms faster per 4 pieces locked, capped so it can't run
    # away (at most ~300ms of extra speed-up from time alone).
    local creep=$(( (pieces_locked / 4) * 10 ))
    (( creep > 300 )) && creep=300
    GRAVITY_MS=$(( base - creep ))
    (( GRAVITY_MS < GRAVITY_FLOOR_MS )) && GRAVITY_MS=$GRAVITY_FLOOR_MS
}

# Advance the level when enough lines have been cleared.
function maybe_level_up() {
    local want=$(( MIN_LEVEL + lines_cleared / LINES_PER_LEVEL ))
    (( want > MAX_LEVEL )) && want=$MAX_LEVEL
    if (( want > level )); then level=$want; draw_stats; fi
}

# ---------------------------------------------------------------------------
#  Input
# ---------------------------------------------------------------------------

# Wait for a keypress OR up to REMAIN_MS milliseconds (whichever comes first).
# Sets KEYS to the list of keys that arrived (each a character, or "UP"/"DOWN"/
# "LEFT"/"RIGHT" for arrow keys) -- empty on timeout -- and sets WAITED_MS to how
# long we actually waited. The caller uses WAITED_MS to keep a running gravity
# clock, so handling a key does NOT reset the fall timer -- the piece keeps
# dropping on schedule while you move/rotate it.
#
# Portability: the stock macOS bash is 3.2, whose `read -t` rejects a fractional
# timeout ("0.8" -> "invalid timeout specification"), so it can't wait a
# sub-second interval by itself. Instead the terminal driver does the waiting:
# main puts the tty in non-canonical mode with VMIN=0 / VTIME=1 (stty min 0
# time 1), so a bare `read` returns after ~0.1s if no key is pressed, or
# immediately with the byte when one is. We loop these 0.1s slices until a key
# arrives or REMAIN_MS is used up. (A key that arrives mid-slice is counted as a
# full POLL_MS; close enough for a ~0.1s granularity clock.)
#
# A bare `read` keeps collecting bytes until ~0.1s passes with no new input, so
# keys pressed close together arrive as ONE chunk (e.g. "jjl", or two arrow
# sequences back to back). decode_keys splits that chunk into separate keys so
# none are lost.
KEY=""
KEYS=()
WAITED_MS=0
POLL_MS=100   # driver slice length in ms (matches VTIME=1 tenth-of-a-second)
function read_key_timeout() {
    local remain=$1 ch
    KEYS=(); WAITED_MS=0
    while (( WAITED_MS < remain )); do
        ch=""
        IFS= read -rs ch </dev/tty    # returns after ~POLL_MS (empty) or on a keypress
        WAITED_MS=$(( WAITED_MS + POLL_MS ))
        if [[ -n "$ch" ]]; then
            decode_keys "$ch"
            return
        fi
    done
}

# decode_keys CHUNK : split a just-read chunk into KEYS, one entry per key.
# Plain characters become one key each. Arrow keys arrive as escape sequences
# -- ESC [ X, or the SS3 form ESC O X that some terminals send -- and become
# "UP"/"DOWN"/"LEFT"/"RIGHT" from their final letter, so we don't depend on the
# middle byte. CSI sequences may carry parameters (e.g. ESC [ 1 ; 5 D), so a
# CSI runs past its digits/';' to its final byte. Any other escape is "ESC".
#
# A run of back-to-back drop keys (Space / 5) collapses to a single drop:
# holding Space auto-repeats, and those repeats arrive together in one chunk,
# so without this one long press would drop piece after piece.
function decode_keys() {
    local chunk=$1 len=${#1} i=0 c seq key last=""
    KEYS=()
    while (( i < len )); do
        c=${chunk:i:1}
        if [[ "$c" == "$ESC" ]]; then
            seq=$c; i=$(( i + 1 ))
            if [[ "${chunk:i:1}" == "[" ]]; then
                # CSI: ESC [ then parameters (digits and ';') up to a final byte.
                seq+="["; i=$(( i + 1 ))
                while (( i < len )); do
                    c=${chunk:i:1}; seq+=$c; i=$(( i + 1 ))
                    [[ "$c" == [0-9\;] ]] || break
                done
            elif [[ "${chunk:i:1}" == "O" ]] && (( i + 1 < len )); then
                # SS3: ESC O X.
                seq+=${chunk:i:2}; i=$(( i + 2 ))
            fi
            case "$seq" in
                *A) key="UP" ;;
                *B) key="DOWN" ;;
                *C) key="RIGHT" ;;
                *D) key="LEFT" ;;
                *)  key="ESC" ;;
            esac
            (( ${#seq} == 1 )) && key="ESC"   # a lone ESC, not a sequence
        else
            key=$c; i=$(( i + 1 ))
        fi
        if [[ ( "$key" == ' ' || "$key" == 5 ) && ( "$last" == ' ' || "$last" == 5 ) ]]; then
            continue
        fi
        KEYS+=("$key"); last=$key
    done
}

# Blocking single key (for "press any key" prompts / pause). Under VMIN=0/
# VTIME=1 a bare `read` returns every ~0.1s, so loop until a key is actually
# pressed. `read` succeeds (status 0) when a key was pressed -- including Enter,
# which yields an empty string because the newline is the line delimiter -- and
# fails (nonzero) on a pure timeout with no input. Use that to accept Enter and
# Space as "any key" while still waiting through idle timeouts. Returns via KEY
# (the first key, if several arrived together in one chunk).
function read_key() {
    local ch status
    while :; do
        ch=""
        IFS= read -rs ch </dev/tty; status=$?
        # A non-empty read is a normal key. A status-0 read with empty content
        # means Enter was pressed (the newline delimiter was consumed). Either
        # counts as "a key"; a nonzero status with empty content is just the
        # ~0.1s VTIME timeout, so keep waiting.
        if [[ -n "$ch" ]]; then decode_keys "$ch"; KEY=${KEYS[0]:-}; return; fi
        (( status == 0 )) && { KEY=""; return; }
    done
}

# Put the terminal into the non-canonical, no-echo, VMIN=0/VTIME=1 mode the poll
# loop relies on (a bare `read` returns after ~0.1s or on a keypress).
function set_play_tty() {
    stty -echo -icanon min 0 time 1 2>/dev/null </dev/tty
}

# ---------------------------------------------------------------------------
#  Piece lock + evaluate
# ---------------------------------------------------------------------------

# Lock the current piece, perform any line clears, score, level up, and spawn
# the next Tetrimino. Sets SPAWN_OK (via spawn_piece) to TRUE if the game
# continues, FALSE on a top out. Like spawn_piece it must be called directly,
# not in $(...).
function lock_and_next() {
    stamp_piece "$cur_tetrimino"   # lock the piece into the playfield (once)
    pieces_locked=$(( pieces_locked + 1 ))   # drives the time-based speed-up
    clear_full_lines
    if (( CLEARED_LINES > 0 )); then
        ring_bell "$SOUND_CLEARS"   # audible cue on a line clear (level 1+)
        lines_cleared=$(( lines_cleared + CLEARED_LINES ))
        score_lines "$CLEARED_LINES"
        maybe_level_up
        draw_stats
        draw_well          # a clear reshapes the whole well, so repaint it
    fi
    spawn_piece
}

# ---------------------------------------------------------------------------
#  Pause
# ---------------------------------------------------------------------------

function pause_game() {
    local msg='PAUSED - press any key'
    cursor "$stats_x" $(( stats_y + 10 ))
    printf '%s' "$(cwrap "$C_MSG" "$msg")"
    read_key
    # Erase only the message cells, not the whole line -- ESC[K would wipe this
    # row's slice of the playfield (which begins at well_x, to the right).
    cursor "$stats_x" $(( stats_y + 10 ))
    printf '%*s' "${#msg}" ''
}

# ---------------------------------------------------------------------------
#  Main game loop
# ---------------------------------------------------------------------------

function play_game() {
    clear_playfield
    score=0; lines_cleared=0; level=$arg_start_level; pieces_locked=0
    start_seconds=$SECONDS        # reset the up-time clock for this game
    bag_pos=7                     # force reshuffle
    next_from_bag; next_tetrimino=$NEXT_PIECE   # prime the "next" piece
    refresh_screen

    spawn_piece
    draw_piece_overlay
    (( SPAWN_OK != TRUE )) && return

    # Gravity clock: time accumulated toward the next automatic drop. It is NOT
    # reset when a key is pressed -- only when the piece actually falls a row --
    # so moving/rotating no longer stalls the fall.
    local topped_out=${FALSE} gravity_accum=0 remain k
    while (( topped_out == FALSE )); do
        gravity_delay              # sets GRAVITY_MS from the current level
        # Wait only until the next scheduled drop, so a keypress can't push the
        # drop past its deadline.
        remain=$(( GRAVITY_MS - gravity_accum ))
        (( remain < POLL_MS )) && remain=$POLL_MS
        read_key_timeout "$remain"
        gravity_accum=$(( gravity_accum + WAITED_MS ))
        draw_uptime                # refresh the top-of-screen up-time counter

        # Handle every key that arrived (keys pressed close together come in
        # as one burst). This does not touch the gravity clock. Stop early if a
        # hard drop tops out -- the rest of the burst has no piece to act on.
        for (( k=0; k<${#KEYS[@]} && topped_out == FALSE; k++ )); do
            case "${KEYS[k]}" in
                7|j|LEFT)   try_move -1 0                    # shift left
                    (( MOVED == TRUE )) && ring_bell "$SOUND_MOVES" ;;
                9|l|RIGHT)  try_move 1 0                     # shift right
                    (( MOVED == TRUE )) && ring_bell "$SOUND_MOVES" ;;
                8|k|UP)     try_rotate "$TRUE"               # rotate
                    (( MOVED == TRUE )) && ring_bell "$SOUND_MOVES" ;;
                4|DOWN)                               # soft drop (one row): 4 or Down arrow
                    try_move 0 1
                    if (( MOVED == TRUE )); then
                        gravity_accum=0                # a manual step resets gravity
                        ring_bell "$SOUND_MOVES"       # move/rotate bell (level 2)
                    fi
                    ;;
                5|' ')                                # hard drop: Space
                    # Drop to the bottom but don't lock yet: like a gravity
                    # landing, the piece locks on the next gravity tick, so a
                    # quick move/rotate can still slide it (and if slid over a
                    # gap it falls on with gravity). Dropping a piece that is
                    # already resting on the stack locks it immediately.
                    hard_drop
                    ring_bell "$SOUND_MOVES"           # a drop is a move too (level 2)
                    if (( DROPPED == 0 )); then
                        lock_and_next
                        draw_piece_overlay
                        (( SPAWN_OK != TRUE )) && topped_out=${TRUE}
                    fi
                    gravity_accum=0
                    ;;
                1)  if (( show_next == TRUE )); then show_next=${FALSE}; else show_next=${TRUE}; fi; draw_next ;;
                0)  show_help=${FALSE}; draw_help ;;
                p|P) pause_game ;;
                q|Q) exit_game=${TRUE}; return ;;
            esac
        done

        # Fire gravity whenever the accumulated time reaches the drop interval,
        # regardless of how many keys were handled in the meantime.
        if (( gravity_accum >= GRAVITY_MS )); then
            gravity_accum=0
            try_move 0 1
            if (( MOVED != TRUE )); then
                lock_and_next
                draw_piece_overlay
                (( SPAWN_OK != TRUE )) && topped_out=${TRUE}
            fi
        fi
    done

    # Top out: the stack reached the ceiling. Show the game-over banner in the
    # left panel, below the piece preview.
    cursor "$stats_x" $(( stats_y + 10 ))
    printf '%s' "$(cwrap "$C_RED" 'GAME OVER')"
}

function offer_replay() {
    # NOTE: no clear_line here -- this row overlaps the playfield (which starts
    # at well_x), and ESC[K would erase that row's slice of the well. The prompt
    # text is fixed-width and stays left of the well border, so nothing to clear.
    cursor "$stats_x" $(( stats_y + 11 ))
    printf 'Play again? (Y/N) '
    while :; do
        read_key
        case "$KEY" in
            y|Y) return 0 ;;
            n|N|q|Q) return 1 ;;
        esac
    done
}

# ---------------------------------------------------------------------------
#  Terminal size check
# ---------------------------------------------------------------------------

function term_size() {
    TERM_ROWS=0; TERM_COLS=0
    local sz
    if sz=$(stty size 2>/dev/null </dev/tty); then
        TERM_ROWS=${sz%% *}; TERM_COLS=${sz##* }
    fi
    if ! [[ "$TERM_ROWS" =~ ^[0-9]+$ && "$TERM_COLS" =~ ^[0-9]+$ ]] \
       || (( TERM_ROWS == 0 || TERM_COLS == 0 )); then
        TERM_ROWS=$(tput lines 2>/dev/null </dev/tty || echo 0)
        TERM_COLS=$(tput cols  2>/dev/null </dev/tty || echo 0)
    fi
    [[ "$TERM_ROWS" =~ ^[0-9]+$ ]] || TERM_ROWS=${LINES:-0}
    [[ "$TERM_COLS" =~ ^[0-9]+$ ]] || TERM_COLS=${COLUMNS:-0}
    (( TERM_ROWS > 0 && TERM_COLS > 0 ))
}

function check_screen_size() {
    if ! term_size; then
        printf 'Warning: could not detect terminal size; assuming at least %dx%d.\n' \
            "$MIN_COLS" "$MIN_ROWS" >&2
        return 0
    fi
    if (( TERM_COLS < MIN_COLS || TERM_ROWS < MIN_ROWS )); then
        printf '\n%s needs a terminal of at least %d columns x %d rows.\n' \
            "$TITLE" "$MIN_COLS" "$MIN_ROWS" >&2
        printf 'Your terminal is currently %d columns x %d rows.\n' \
            "$TERM_COLS" "$TERM_ROWS" >&2
        printf 'Please enlarge the window and try again.\n\n' >&2
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------------------
#  Splash / title screen
# ---------------------------------------------------------------------------
# The title spells "TETRIS" in large block letters built from mino tiles, as on
# the classic splash screen, with "PRESS ANY KEY TO START" beneath it. Each
# letter is a 5-row bitmap; a '#' is drawn as a mino tile (a reverse-video
# coloured pair in colour mode, "[]" in monochrome), a '.' as two blank columns.

# The six letters T E T R I S as a 5-row bitmap. Each letter is 3 bitmap columns
# wide, separated by one gap column, so every row is exactly 23 columns. '#' is
# a mino, '.' is empty. Columns MUST stay aligned across all five rows for the
# letters to render correctly, so the letter/gap layout is fixed:
#      T   E   T   R   I   S
#     ### ### ### ##. ### ###
#     .#. #.. .#. #.# .#. #..
#     .#. ### .#. ##. .#. ###
#     .#. #.. .#. #.# .#. ..#
#     .#. ### .#. #.# ### ###
declare -a TITLE_ROWS
#              T . E . T . R . I . S   (each letter 3 wide, 1-column gaps)
TITLE_ROWS[0]="###.###.###.##..###.###"
TITLE_ROWS[1]=".#..#....#..#.#..#..#.."
TITLE_ROWS[2]=".#..###..#..##...#..###"
TITLE_ROWS[3]=".#..#....#..#.#..#....#"
TITLE_ROWS[4]=".#..###..#..#.#.###.###"

# Draw one mino tile at screen (col,row) for Tetrimino colour id CID.
function draw_title_tile() {
    cursor "$1" "$2"
    mino_tile "$3"
}

# Render the big TETRIS title, centred within an 80x25 logical screen (not the
# full terminal) so it sits in the classic upper-middle position.
function draw_title() {
    # Bitmap width in cells is the length of the longest row; each cell renders
    # CELL_W (2) screen columns wide.
    local r c ncols width startx
    ncols=0
    for r in 0 1 2 3 4; do
        (( ${#TITLE_ROWS[$r]} > ncols )) && ncols=${#TITLE_ROWS[$r]}
    done
    width=$(( ncols * CELL_W ))
    startx=$(( (SCREEN_COLS - width) / 2 )); (( startx < 0 )) && startx=0
    # Place the title in the upper-middle of the 80x25 screen, matching the
    # splash: title top around row 8, prompt a couple of rows below it.
    local starty=$(( SCREEN_ROWS / 2 - 5 )); (( starty < 1 )) && starty=1

    # Colour each letter of TETRIS in a Tetrimino colour so the title is
    # multi-coloured in colour mode (ids cycle 1..7 across the six letters).
    # Letter boundaries in bitmap columns: letters are 3 wide with a 1-col gap,
    # so letter index = column / 4.
    local line ch cid
    for r in 0 1 2 3 4; do
        line=${TITLE_ROWS[$r]}
        for (( c=0; c<${#line}; c++ )); do
            ch=${line:$c:1}
            [[ "$ch" == "#" ]] || continue
            cid=$(( (c / 4) % 7 + 1 ))
            draw_title_tile $(( startx + c * CELL_W )) $(( starty + r )) "$cid"
        done
    done

    # "PRESS ANY KEY TO START" centred (within the 80x25 screen) a couple of
    # rows below the title.
    local msg='PRESS ANY KEY TO START'
    cursor $(( (SCREEN_COLS - ${#msg}) / 2 )) $(( starty + 7 ))
    printf '%s' "$(cwrap "$C_MSG" "$msg")"
}

function welcome() {
    printf '%s' "$clear_screen"
    draw_title              # centred within the fixed 80x25 logical screen
    read_key
    printf '%s' "$clear_screen"
}

# ---------------------------------------------------------------------------
#  Bootstrap
# ---------------------------------------------------------------------------

function main() {
    USE_COLOUR=${arg_use_colour}
    SOUND_LEVEL=${arg_sound_level}
    compute_layout

    check_screen_size || exit 1

    SANE_TTY=$(stty -g </dev/tty)
    set_play_tty              # non-canonical, no-echo, VMIN=0/VTIME=1 for timed input
    printf '%s[?25l' "$ESC"   # hide cursor

    # Cleanup on exit: stop background music (and remove its temp file), restore
    # the terminal mode and cursor, and clear the screen. music_cleanup is a
    # no-op unless level-3 music was playing.
    trap 'music_cleanup; stty "$SANE_TTY" </dev/tty; printf "%s[?25h" "$ESC"; printf "%s" "$clear_screen"; exit 0' EXIT INT TERM

    welcome
    while (( exit_game == FALSE )); do
        music_start               # loop the theme during play (level 3 only)
        play_game
        music_stop                # silence between games / at game over
        (( exit_game == TRUE )) && break
        offer_replay || break
    done
    printf '%s' "$clear_screen"
}

# Only run automatically when executed directly (allows sourcing for tests).
if [[ "${TETRISH_NO_MAIN:-}" != "1" ]]; then
    parse_arguments "$@"
    main
fi
