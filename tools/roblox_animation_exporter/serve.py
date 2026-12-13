"""Receive a selected Roblox R6 animation from Studio and export a Luduvo GLB."""

import argparse
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import json
import math
from pathlib import Path
import re
import secrets
import sys

import numpy as np

from retarget import ROBLOX_NAMES, SOURCE_PARENT, RigFile, quaternion, retarget


HOST = "127.0.0.1"
PORT = 43761
MAX_REQUEST_BYTES = 8 * 1024 * 1024
MAX_DURATION_SECONDS = 600
SAMPLE_RATE = 60
TEMPLATE = Path(__file__).with_name("LuduvoRigTemplate.glb")


@dataclass
class AnimationExport:
    name: str
    loop: bool
    motors: dict
    tracks: dict
    timestamps: list
    markers: list
    warnings: list


def cframe(values):
    if not isinstance(values, list) or len(values) != 12:
        raise ValueError("A CFrame must contain three position and nine rotation values.")
    if any(type(value) not in (int, float) or not math.isfinite(value) for value in values):
        raise ValueError("A CFrame contains an invalid number.")
    result = np.eye(4)
    result[:3, 3] = values[:3]
    result[:3, :3] = np.array(values[3:]).reshape(3, 3)
    return result


def read_export(payload, linearize):
    if not isinstance(payload, dict) or payload.get("version") != 1:
        raise ValueError("The Studio plugin uses an unsupported export version.")

    name = re.sub(r"[^A-Za-z0-9_-]+", "_", payload["name"]).strip("_-")[:31] or "Animation"
    motors = {}
    for bone in SOURCE_PARENT:
        source = payload["motors"].get(ROBLOX_NAMES[bone])
        if not source:
            raise ValueError(f"The selected rig is missing the {ROBLOX_NAMES[bone]} Motor6D.")
        motors[bone] = cframe(source["c0"]), np.linalg.inv(cframe(source["c1"]))

    source_names = {source: target for target, source in ROBLOX_NAMES.items()}
    tracks = {bone: {} for bone in SOURCE_PARENT}
    timestamps = []
    markers = []
    warnings = []
    nonlinear = False
    omitted = False
    for frame in payload["keyframes"]:
        time = frame["time"]
        if type(time) not in (int, float) or not 0 <= time <= MAX_DURATION_SECONDS:
            raise ValueError(f"Keyframe times must be between 0 and {MAX_DURATION_SECONDS} seconds.")
        timestamps.append(time)
        for marker in frame["markers"]:
            markers.append({"name": marker, "time": time})
        for pose in frame["poses"]:
            bone = source_names.get(pose["name"])
            if bone is None:
                raise ValueError(f"Pose {pose['name']!r} is outside the supported R6 skeleton.")
            if pose["weight"] == 0:
                continue
            transform = cframe(pose["cframe"])
            if bone == "Root":
                omitted |= not np.allclose(transform, np.eye(4), atol=1e-5)
                continue
            translation = transform[:3, 3]
            omitted |= pose["weight"] != 1 or (bone != "Torso" and not np.allclose(translation, 0, atol=1e-5))
            easing = pose["easing"]
            if easing not in (0, 1):
                nonlinear = True
                easing = 0
            tracks[bone][time] = (translation, quaternion(transform), easing)

    if not timestamps or max(timestamps) == 0 or not any(tracks.values()):
        raise ValueError("The sequence needs a nonzero duration and at least one keyed R6 joint.")
    if nonlinear and not linearize:
        raise ValueError("This clip uses nonlinear easing. Restart the helper with --linearize to approximate it.")
    if nonlinear:
        warnings.append("Nonlinear Roblox easing was approximated with linear interpolation.")
    if omitted:
        warnings.append("Root motion, limb translations and partial pose weights were omitted.")
    if len(markers) > 16:
        warnings.append("Only the earliest 16 markers were exported.")

    markers.sort(key=lambda marker: marker["time"])
    return AnimationExport(
        name=name,
        loop=bool(payload["loop"]),
        motors=motors,
        tracks={bone: sorted(track.items()) for bone, track in tracks.items()},
        timestamps=timestamps,
        markers=markers[:16],
        warnings=warnings,
    )


def save_new_file(directory, clip, data):
    # Exclusive creation keeps simultaneous exports from replacing one another.
    suffix = 1
    while True:
        stem = f"Luduvo_{clip}" if suffix == 1 else f"Luduvo_{clip}_{suffix}"
        path = directory / f"{stem}.glb"
        try:
            stream = path.open("xb")
        except FileExistsError:
            suffix += 1
            continue
        try:
            with stream:
                stream.write(data)
        except OSError:
            path.unlink(missing_ok=True)
            raise
        return path


class ExportServer(ThreadingHTTPServer):
    def __init__(self, output, linearize):
        self.output = output
        self.linearize = linearize
        self.key = secrets.token_hex(12)
        super().__init__((HOST, PORT), ExportHandler)


class ExportHandler(BaseHTTPRequestHandler):
    def setup(self):
        self.request.settimeout(20)
        super().setup()

    def log_message(self, _format, *_args):
        # Export results are logged without request headers or keys.
        pass

    def reply(self, status, payload):
        body = json.dumps(payload, ensure_ascii=True).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.path != "/export":
            self.reply(404, {"error": "Unknown endpoint."})
            return
        key = self.headers.get("X-Luduvo-Export-Key", "")
        if not hmac.compare_digest(key.encode(), self.server.key.encode()):
            self.reply(403, {"error": "Pairing code did not match. Use the code from the running helper."})
            return
        if self.headers.get_content_type() != "application/json":
            self.reply(415, {"error": "Expected JSON from the Roblox Studio plugin."})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if not 0 < length <= MAX_REQUEST_BYTES:
            self.reply(413, {"error": "The animation upload is empty or exceeds 8 MiB."})
            return

        try:
            body = self.rfile.read(length)
            if len(body) != length:
                raise ValueError("Studio sent an incomplete animation export.")
            source = read_export(json.loads(body), self.server.linearize)
            template = RigFile(TEMPLATE)
            animation, frames = retarget(
                template, source.motors, source.tracks, source.timestamps, source.markers, source.name, SAMPLE_RATE
            )
            data = template.encode(animation)
        except (ValueError, TypeError, AttributeError, KeyError, OverflowError, RecursionError, np.linalg.LinAlgError) as error:
            self.reply(422, {"error": f"Could not convert the selected clip. {error}"})
            return
        except OSError as error:
            print(f"Could not read an export request or load the template. {error}", file=sys.stderr)
            self.reply(500, {"error": "Could not read the export request or load the rig template. Check the helper console."})
            return

        try:
            path = save_new_file(self.server.output, source.name, data)
        except OSError as error:
            print(f"Could not write GLB. {error}", file=sys.stderr)
            self.reply(500, {"error": "Could not write the GLB. Check the output directory in the helper console."})
            return

        duration = max(source.timestamps)
        print(f"Exported {path} ({duration:.3f} s, {frames} samples)", flush=True)
        self.reply(201, {
            "file": path.name,
            "clip": source.name,
            "loop": source.loop,
            "ozz": f"rigs/{path.stem}/{source.name}.ozz",
            "warnings": source.warnings,
        })


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="Existing folder for generated GLBs, such as a Luduvo project")
    parser.add_argument("--linearize", action="store_true", help="Allow linear approximation of nonlinear Roblox easing")
    args = parser.parse_args()
    output = args.output.resolve()
    if not output.is_dir():
        parser.error("The output directory must already exist.")
    try:
        with ExportServer(output, args.linearize) as server:
            print(f"Export folder: {output}", flush=True)
            print(f"Pairing code: {server.key}", flush=True)
            print("Keep this helper open while exporting. Press Ctrl+C to stop.", flush=True)
            server.serve_forever()
    except KeyboardInterrupt:
        print("\nExport helper stopped.")
    except OSError as error:
        parser.exit(1, f"Could not start the helper on {HOST}:{PORT}. {error}\n")


if __name__ == "__main__":
    main()
