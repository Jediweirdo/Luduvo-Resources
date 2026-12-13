"""Retarget Roblox Motor6D pose tracks onto Luduvo’s seven-joint rig."""

from bisect import bisect_right
import json
import math
import struct

import numpy as np


ROBLOX_NAMES = {
    "Root": "HumanoidRootPart",
    "Torso": "Torso",
    "Head": "Head",
    "LeftArm": "Left Arm",
    "RightArm": "Right Arm",
    "LeftLeg": "Left Leg",
    "RightLeg": "Right Leg",
}
SOURCE_PARENT = {bone: "Torso" for bone in tuple(ROBLOX_NAMES)[2:]}
SOURCE_PARENT["Torso"] = "Root"


def quaternion(matrix):
    # The dominant eigenvector expresses a rotation as an x, y, z, w quaternion.
    x, y, z = matrix[:3, :3]
    symmetric = np.array([
        [x[0] - y[1] - z[2], y[0] + x[1], z[0] + x[2], z[1] - y[2]],
        [y[0] + x[1], y[1] - x[0] - z[2], z[1] + y[2], x[2] - z[0]],
        [z[0] + x[2], z[1] + y[2], z[2] - x[0] - y[1], y[0] - x[1]],
        [z[1] - y[2], x[2] - z[0], y[0] - x[1], x[0] + y[1] + z[2]],
    ])
    return np.linalg.eigh(symmetric)[1][:, -1]


def rotation_matrix(q):
    x, y, z, w = q
    return np.array([
        [1 - 2 * (y*y + z*z), 2 * (x*y - z*w), 2 * (x*z + y*w)],
        [2 * (x*y + z*w), 1 - 2 * (x*x + z*z), 2 * (y*z - x*w)],
        [2 * (x*z - y*w), 2 * (y*z + x*w), 1 - 2 * (x*x + y*y)],
    ])


def slerp(a, b, alpha):
    dot = float(a @ b)
    if dot < 0:
        b, dot = -b, -dot
    if dot > 0.9995:
        q = a + (b - a) * alpha
        return q / np.linalg.norm(q)
    angle = math.acos(dot)
    return (a * math.sin((1 - alpha)*angle) + b * math.sin(alpha*angle)) / math.sin(angle)


def sample_track(track, time):
    if not track:
        return np.eye(4)
    end = bisect_right(track, time, key=lambda key: key[0])
    at, (a_pos, a_rot, easing) = track[max(0, end - 1)]
    bt, (b_pos, b_rot, _) = track[min(end, len(track) - 1)]
    alpha = (time - at) / (bt - at) if at != bt and easing != 1 else 0
    pose = np.eye(4)
    pose[:3, :3] = rotation_matrix(slerp(a_rot, b_rot, alpha))
    pose[:3, 3] = a_pos + (b_pos - a_pos) * alpha
    return pose


class RigFile:
    def __init__(self, path):
        raw = path.read_bytes()
        magic, version, length, size, kind = struct.unpack_from("<4sIIII", raw)
        if (magic, version, length, kind) != (b"glTF", 2, len(raw), 0x4E4F534A):
            raise ValueError("The bundled Luduvo rig template is missing or invalid")
        self.doc = json.loads(raw[20:20 + size])
        used = [skin["inverseBindMatrices"] for skin in self.doc["skins"]]
        for mesh in self.doc["meshes"]:
            for primitive in mesh["primitives"]:
                used.extend(primitive["attributes"].values())
                used.append(primitive["indices"])
        self.accessors = self.doc["accessors"][:max(used) + 1]
        self.views = self.doc["bufferViews"][:max(a["bufferView"] for a in self.accessors) + 1]
        end = max(v.get("byteOffset", 0) + v["byteLength"] for v in self.views)
        self.data = bytearray(raw[28 + size:28 + size + end])

    def append(self, value, kind, bounds=False):
        array = np.asarray(value, dtype="<f4").reshape(-1, {"SCALAR": 1, "VEC3": 3, "VEC4": 4}[kind])
        self.data.extend(b"\0" * ((-len(self.data)) % 4))
        accessor = {"componentType": 5126, "type": kind, "count": len(array), "bufferView": len(self.views)}
        if bounds:
            accessor.update(min=array.min(axis=0).tolist(), max=array.max(axis=0).tolist())
        self.views.append({"buffer": 0, "byteOffset": len(self.data), "byteLength": array.nbytes})
        self.data.extend(array.tobytes())
        self.accessors.append(accessor)
        return len(self.accessors) - 1

    def encode(self, animation):
        self.data.extend(b"\0" * ((-len(self.data)) % 4))
        self.doc.update(accessors=self.accessors, bufferViews=self.views, buffers=[{"byteLength": len(self.data)}])
        self.doc["animations"] = [animation]
        content = json.dumps(self.doc, allow_nan=False, separators=(",", ":")).encode()
        content += b" " * ((-len(content)) % 4)
        header = struct.pack("<4sIIII", b"glTF", 2, 28 + len(content) + len(self.data), len(content), 0x4E4F534A)
        return header + content + struct.pack("<II", len(self.data), 0x004E4942) + self.data


def retarget(rig, motors, tracks, timestamps, markers, name, fps):
    duration = max(timestamps)
    samples = np.unique(np.array(timestamps + [i / fps for i in range(math.ceil(duration * fps))], dtype="<f4"))
    nodes = rig.doc["nodes"]
    joints = rig.doc["skins"][0]["joints"]
    names = {nodes[node]["name"]: node for node in joints}
    if set(names) != ROBLOX_NAMES.keys():
        raise ValueError("The template must have Luduvo's seven stock joints")
    target_parent = {nodes[child]["name"]: nodes[parent]["name"] for parent in joints for child in nodes[parent].get("children", [])}
    input_index = rig.append(samples, "SCALAR", bounds=True)
    animation = {"name": name, "samplers": [], "channels": []}
    if markers:
        animation["extras"] = {"markers": markers}

    def add_channel(joint, path, values, kind):
        animation["channels"].append({"sampler": len(animation["samplers"]), "target": {"node": names[joint], "path": path}})
        animation["samplers"].append({"input": input_index, "output": rig.append(values, kind), "interpolation": "LINEAR"})

    # Roblox poses are motor offsets. C0 * pose * inverse(C1) produces the
    # source joint frame. Convert model-space rotation deltas back to local
    # rotations for Luduvo, where the legs are parented to Root instead of Torso.
    source_rest = {"Root": np.eye(4)}
    source_order = tuple(ROBLOX_NAMES)[1:]
    for bone in source_order:
        c0, c1_inverse = motors[bone]
        source_rest[bone] = source_rest[SOURCE_PARENT[bone]] @ c0 @ c1_inverse
    rotations = {bone: [] for bone in source_order}
    torso_translations = []
    torso_rest = np.array(nodes[names["Torso"]]["translation"])
    for time in samples:
        model_space = {"Root": np.eye(4)}
        deltas = {"Root": np.eye(3)}
        for bone in source_order:
            c0, c1_inverse = motors[bone]
            local = c0 @ sample_track(tracks[bone], float(time)) @ c1_inverse
            if bone == "Torso":
                torso_translations.append(torso_rest + local[:3, 3] - source_rest[bone][:3, 3])
            model_space[bone] = model_space[SOURCE_PARENT[bone]] @ local
            deltas[bone] = model_space[bone][:3, :3] @ source_rest[bone][:3, :3].T

        for bone, frames in rotations.items():
            local_delta = deltas[target_parent[bone]].T @ deltas[bone]
            q = quaternion(local_delta)
            if frames and frames[-1] @ q < 0:
                q = -q
            frames.append(q)

    for bone, frames in rotations.items():
        add_channel(bone, "rotation", frames, "VEC4")
    add_channel("Torso", "translation", torso_translations, "VEC3")
    return animation, len(samples)
