#!/bin/zsh
# Sets up Roomtone's vocal remover on this Mac.
# Needs uv (https://docs.astral.sh/uv/). Downloads about 1 GB of Python packages.
# The Demucs and RoFormer models download the first time each one is used.
set -euo pipefail

here="${0:A:h}"
home_dir="$HOME/Library/Application Support/Roomtone/VocalRemover"
mkdir -p "$home_dir/models"

if [[ ! -x "$home_dir/venv/bin/python" ]]; then
  uv venv --python 3.12 "$home_dir/venv"
fi
uv pip install --python "$home_dir/venv/bin/python" "audio-separator[cpu]" audioread
cp "$here/roomtone_separate.py" "$home_dir/roomtone_separate.py"

# The separator needs ffmpeg. Use Homebrew's if it's there; otherwise install a private copy.
if ! PATH="$home_dir/bin:/opt/homebrew/bin:/usr/local/bin:$PATH" command -v ffmpeg >/dev/null; then
  uv pip install --python "$home_dir/venv/bin/python" imageio-ffmpeg
  mkdir -p "$home_dir/bin"
  ln -sf "$("$home_dir/venv/bin/python" -I -c 'import imageio_ffmpeg; print(imageio_ffmpeg.get_ffmpeg_exe())')" "$home_dir/bin/ffmpeg"
fi

echo "Vocal remover is ready in $home_dir"
