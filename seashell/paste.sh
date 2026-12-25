#!/bin/bash
# Runs when you press Cmd+V with a picture or copied files in SeaShell.
# Edit it any time: the next paste uses the new version, no rebuild needed.
#
#   "$@"                  the files (a picture is already saved as a PNG)
#   $GHOSTTY_PASTE_PID    the program running in this window
#
#   exit 0     paste what this script prints
#   exit 10    not ours, paste as usual
#   other      paste nothing and show what this script wrote to stderr
hc="$HOME/.local/bin/hc"

# Only `hc attach [options] <terminal>` is ours.
read -r -a cmd <<< "$(ps -o command= -p "${GHOSTTY_PASTE_PID:-0}" 2>/dev/null)"
[ "$(basename -- "${cmd[0]:-none}")" = hc ] || exit 10
if [ "${#cmd[@]}" -eq 1 ]; then
  echo "This terminal was opened from the hc list, so I can't tell which machine it's on. Open it with: hc attach machine/name" >&2
  exit 1
fi
[ "${cmd[1]}" = attach ] || exit 10
terminal=
for ((i = 2; i < ${#cmd[@]}; i++)); do
  case "${cmd[i]}" in
    --history) ((i++)) ;;
    -*) ;;
    *) terminal="${cmd[i]}" ;;
  esac
done
if [ -z "$terminal" ]; then
  echo "I can't tell which terminal this is. Open it with: hc attach machine/name" >&2
  exit 1
fi

out=
for file in "$@"; do
  case "$terminal" in
    */*) # on another machine: send the file there and paste its path there
      if [ -d "$file" ]; then
        echo "Folders can't be sent, only files: $file" >&2
        exit 1
      fi
      reply=$("$hc" put --json "$terminal" "$file") || {
        echo "Couldn't send $(basename -- "$file") to $terminal. $reply" >&2
        exit 1
      }
      path=$(printf '%s' "$reply" | /usr/bin/plutil -extract path raw -o - -) || {
        echo "hc put gave an answer I don't understand: $reply" >&2
        exit 1
      } ;;
    *) path="$file" ;; # on this Mac: the file is already here
  esac
  # Escape spaces and shell characters, like dropping a file on the window does.
  path=$(printf '%s' "$path" | sed 's/[][\\ (){}<>"'"'"'`!#$&;|*?]/\\&/g')
  out="${out:+$out }$path"
done
printf '%s' "$out"
