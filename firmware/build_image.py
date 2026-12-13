"""Build an ESP32 application image only. This helper never opens a serial port."""
from argparse import ArgumentParser
import hashlib
import os
from pathlib import Path
import subprocess

fw = Path(__file__).resolve().parent
cli = ArgumentParser(description=__doc__)
cli.parse_args()
env = os.environ.copy()
cache = fw.parent / ".cache" / "cargo"
if cache.exists():
    env["CARGO_HOME"] = str(cache)
tools = Path(env.get("RUSTUP_HOME", Path.home()/".rustup")) / "toolchains/esp/xtensa-esp-elf/bin"
if tools.exists():
    env["PATH"] = str(tools) + os.pathsep + env["PATH"]
# Keep local user and workspace paths out of embedded panic messages.
flags = ["-C", "link-arg=-Wl,-Tlinkall.x", "-C", "link-arg=-nostartfiles"]
for root, label in [(fw.parent, "/airdesk"), (Path.home(), "/builder")]:
    flags.append(f"--remap-path-prefix={root}={label}")
env["CARGO_ENCODED_RUSTFLAGS"] = "\x1f".join(flags)
image = fw / "air-node.app.bin"
cmd = ["cargo", "+esp", "espflash", "save-image", "--release", "--locked",
       "--chip", "esp32", "--flash-mode", "dio", "--flash-size", "4mb", "--flash-freq", "40mhz"]
subprocess.run(cmd+[image.name], cwd=fw, env=env, check=True)
if image.stat().st_size > 0xf0000:
    raise SystemExit("Image would overlap the second factory image, do not flash")
print(image.name, hashlib.sha256(image.read_bytes()).hexdigest())
print("Application only. Verify the original partition layout before any write.")
