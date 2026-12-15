#!/usr/bin/env python3
"""Make a karaoke version of one song for Roomtone.

Writes instrumental.wav and vocals.wav into --out. The files appear only
when both are complete, so Roomtone can treat the folder as ready.
"""

import argparse
import json
import logging
import os
import shutil
import subprocess
import sys
import tempfile


def add_ffmpeg_to_path():
    """Apps opened from Finder get a bare PATH, but the separator needs ffmpeg.

    Looks in this folder's bin (setup links ffmpeg there when Homebrew has none), then Homebrew.
    """
    here = os.path.dirname(os.path.abspath(__file__))
    extra = [os.path.join(here, "bin"), "/opt/homebrew/bin", "/usr/local/bin"]
    os.environ["PATH"] = os.pathsep.join(extra + [os.environ.get("PATH", "/usr/bin:/bin")])


def say(phase):
    print(f"PHASE {phase}", flush=True)


def stem_kind(path):
    name = os.path.basename(path).lower()
    if "(vocals)" in name:
        return "vocals"
    if "(instrumental)" in name:
        return "instrumental"
    return "other"


def mix(paths, destination):
    import soundfile as sf

    total = None
    rate = None
    for path in paths:
        data, rate = sf.read(path, always_2d=True, dtype="float32")
        if total is None:
            total = data
        else:
            frames = min(len(total), len(data))
            total = total[:frames] + data[:frames]
    sf.write(destination, total, rate, subtype="PCM_16")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input")
    parser.add_argument("--model", required=True)
    parser.add_argument("--models-dir", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    out = os.path.abspath(args.out)
    parent = os.path.dirname(out)
    os.makedirs(parent, exist_ok=True)
    os.makedirs(args.models_dir, exist_ok=True)
    work = tempfile.mkdtemp(prefix=".partial-", dir=parent)

    try:
        say("loading")
        add_ffmpeg_to_path()
        from audio_separator.separator import Separator

        separator = Separator(
            output_dir=work,
            model_file_dir=args.models_dir,
            output_format="WAV",
            use_soundfile=True,  # writes WAV without ffmpeg, which apps opened from Finder can't find
            log_level=logging.WARNING,
        )
        separator.load_model(model_filename=args.model)

        # The separator reads WAV, FLAC and MP3 itself but not M4A/AAC, so hand it a WAV made by macOS.
        source = os.path.join(work, "source.wav")
        subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEF32", args.input, source],
                       check=True, capture_output=True)

        say("separating")
        outputs = separator.separate(source)
        paths = [p if os.path.isabs(p) else os.path.join(work, p) for p in outputs]
        vocals = [p for p in paths if stem_kind(p) == "vocals"]
        instrumental = [p for p in paths if stem_kind(p) == "instrumental"]
        others = [p for p in paths if stem_kind(p) == "other"]
        if not vocals or not (instrumental or others):
            raise RuntimeError(f"Unexpected stems: {[os.path.basename(p) for p in paths]}")

        say("saving")
        result = os.path.join(work, "result")
        os.makedirs(result)
        shutil.move(vocals[0], os.path.join(result, "vocals.wav"))
        if instrumental:
            shutil.move(instrumental[0], os.path.join(result, "instrumental.wav"))
        else:
            mix(others, os.path.join(result, "instrumental.wav"))

        if os.path.isdir(out):
            shutil.rmtree(out)
        os.replace(result, out)
        print(json.dumps({"instrumental": os.path.join(out, "instrumental.wav"),
                          "vocals": os.path.join(out, "vocals.wav")}), flush=True)
        return 0
    except Exception as error:  # Roomtone shows this message.
        print(f"ERROR {error}", file=sys.stderr, flush=True)
        return 1
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
