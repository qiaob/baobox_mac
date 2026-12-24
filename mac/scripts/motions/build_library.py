"""把 3d-resources 素材库里宠物用得到的人形动作和道具打成 App 资源（docs/desktop-pet/MOTIONS.md）。

用法（需要 numpy）：
    python3 mac/scripts/motions/build_library.py <3d-resources 的本地目录>

输出 mac/Sources/Resources/PetMotions/：
    anime.bin / chibi.bin   两种体型各一份动作（格式见 `pack`）
    props/<道具>.glb         动作里手上拿的东西
    LICENSE                 素材库的许可（MIT）

只读 glTF 里的数字，不执行素材里的任何东西。
"""
import json
import math
import os
import shutil
import struct
import sys

import numpy as np

FPS = 30
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../Sources/Resources/PetMotions")

# 用到的动作（清单与怎么用见 Swift 的 PetActs / VRMLibraryMotion）。
CLIPS = {
    "human-motion/model/HumanMotion": ["Idle", "Walk", "Run", "Wave"],
    "human-daily/model/HumanDaily": [
        "Bow", "Dance", "Cheer", "Nod", "Clap", "Think", "Shrug", "Salute", "BaoQuan",
        "ReadBook", "PhoneText", "DrinkCup", "EatBurger", "UmbrellaIdle",
    ],
    "human-work/model/HumanWork": ["PlayGuitar", "Sing"],
    "human-combat/model/HumanCombat": [
        "SwordIdle", "SwordSlash1", "SwordSlash2", "SwordStab", "SwordDraw", "SwordBlock",
        "SwordShieldIdle", "ShieldBlock", "ShieldBash", "KatanaIdle", "KatanaSlash", "IaiSlash",
        "GreatswordIdle", "GreatswordSlam", "GreatswordSwing", "AxeIdle", "AxeSlam", "AxeSwing",
        "HammerIdle", "HammerSlam", "HammerSwing", "SpearIdle", "SpearThrust", "SpearSweep",
        "StaffIdle", "StaffStrike", "StaffSpin", "DaggerIdle", "DaggerCombo", "BowIdle", "BowShoot",
        "RifleIdle", "RifleAim", "RifleShoot", "RifleReload", "ShotgunIdle", "ShotgunShoot", "ShotgunPump",
        "CrossbowIdle", "CrossbowShoot", "PistolAim", "PistolShoot", "PistolReload", "GrenadeThrow",
        "StaffMageIdle", "StaffCast", "CastBlast", "CastBuff", "FistIdle", "Punch", "Uppercut", "Kick",
        "BlockArms", "DodgeBack", "HitReact", "HitStomach", "FallBack", "GetUp", "Jump", "Victory", "Taunt",
    ],
}
BODIES = {"anime": "", "chibi": "_Chibi"}
# 走、跑每秒前进多少米：踩地那段时间脚尖往后滑的速度（实测；README 里写的略快，按它走脚会打滑）。
SPEED = {"anime": {"Walk": 0.99, "Run": 2.62}, "chibi": {"Walk": 0.89, "Run": 2.35}}

# 取景用的相机（PetModelView：距离 3，人形身高缩放到 1.26 场景单位），待机时身子左右侧 0.45 弧度。
CAMERA = 3.0
YAW = 0.45

COMPONENT = {5126: "<f4", 5123: "<u2", 5125: "<u4", 5121: "u1"}
WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}


class GLB:
    def __init__(self, path):
        with open(path, "rb") as f:
            raw = f.read()
        assert raw[:4] == b"glTF", path
        size = struct.unpack("<I", raw[12:16])[0]
        self.doc = json.loads(raw[20:20 + size])
        self.blob = raw[28 + size:]
        self.nodes = self.doc["nodes"]

    def accessor(self, index):
        a = self.doc["accessors"][index]
        view = self.doc["bufferViews"][a["bufferView"]]
        dtype = np.dtype(COMPONENT[a["componentType"]])
        width = WIDTH[a["type"]]
        start = view.get("byteOffset", 0) + a.get("byteOffset", 0)
        stride = view.get("byteStride", dtype.itemsize * width)
        if stride == dtype.itemsize * width:
            return np.frombuffer(self.blob, dtype, a["count"] * width, start).reshape(-1, width).astype(np.float64)
        rows = [np.frombuffer(self.blob, dtype, width, start + i * stride) for i in range(a["count"])]
        return np.array(rows, dtype=np.float64)

    def rest_points(self):
        """静止时全部顶点（道具取景用）。"""
        out = []

        def walk(index, parent):
            node = self.nodes[index]
            m = parent @ local_matrix(node)
            if "mesh" in node:
                for prim in self.doc["meshes"][node["mesh"]]["primitives"]:
                    p = self.accessor(prim["attributes"]["POSITION"])
                    out.append(p @ m[:3, :3].T + m[:3, 3])
            for child in node.get("children", []):
                walk(child, m)

        for root in self.doc["scenes"][self.doc.get("scene", 0)]["nodes"]:
            walk(root, np.eye(4))
        return np.concatenate(out)


def quaternion_matrix(q):
    x, y, z, w = np.asarray(q, dtype=np.float64) / np.linalg.norm(q)
    return np.array([
        [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
    ])


def transform(position, rotation, scale=1.0):
    m = np.eye(4)
    m[:3, :3] = quaternion_matrix(rotation) * scale
    m[:3, 3] = position
    return m


def local_matrix(node):
    if "matrix" in node:
        return np.array(node["matrix"], dtype=np.float64).reshape(4, 4).T
    m = transform(node.get("translation", [0, 0, 0]), node.get("rotation", [0, 0, 0, 1]))
    m[:3, :3] = m[:3, :3] * np.array(node.get("scale", [1, 1, 1]), dtype=np.float64)
    return m


def resample(times, values, grid, quaternions=False):
    if quaternions:
        values = values.copy()
        for i in range(1, len(values)):
            if np.dot(values[i - 1], values[i]) < 0:
                values[i] = -values[i]
    out = np.stack([np.interp(grid, times, values[:, k]) for k in range(values.shape[1])], axis=1)
    return out / np.linalg.norm(out, axis=1, keepdims=True) if quaternions else out


def convert(source, body):
    clips, blob, used, hip = [], bytearray(), {}, None
    outlines = {}

    def put(array, dtype):
        while len(blob) % 4:
            blob.append(0)
        offset = len(blob)
        blob.extend(array.astype(dtype).tobytes())
        return offset

    for path, names in CLIPS.items():
        base = os.path.join(source, "game/animations", path + BODIES[body])
        glb = GLB(base + ".glb")
        by_name = {a["name"]: a for a in glb.doc["animations"]}
        props = {}
        if os.path.exists(base + ".props.json"):
            with open(base + ".props.json", encoding="utf-8") as f:
                props = {x["name"]: x for x in json.load(f)}
        parent = {c: i for i, n in enumerate(glb.nodes) for c in n.get("children", [])}
        index = {n.get("name"): i for i, n in enumerate(glb.nodes)}
        rest_hip = glb.nodes[index["hips"]]["translation"][1]
        assert hip is None or abs(hip - rest_hip) < 1e-3, "all sets share one body"
        hip = rest_hip
        for name in names:
            animation = by_name[name]
            tracks = {}
            duration = 0
            for channel in animation["channels"]:
                sampler = animation["samplers"][channel["sampler"]]
                times = glb.accessor(sampler["input"])[:, 0]
                duration = max(duration, times[-1])
                tracks[glb.nodes[channel["target"]["node"]]["name"], channel["target"]["path"]] = (
                    times, glb.accessor(sampler["output"]))
            count = max(round(duration * FPS), 2) + 1
            grid = np.linspace(0, duration, count)
            bones, sampled = {}, {}
            hips = np.zeros((count, 3))
            for (bone, kind), (times, values) in sorted(tracks.items()):
                if kind == "translation":
                    if bone == "hips":
                        hips = resample(times, values, grid) - np.array(glb.nodes[index["hips"]]["translation"])
                    continue
                assert kind == "rotation", (name, bone, kind)
                q = resample(times, values, grid, quaternions=True)
                sampled[bone] = q
                packed = np.round(q * 32767)
                constant = np.abs(packed - packed[0]).max() <= 6
                if constant and abs(q[0][3]) > 0.999999:
                    continue
                bones[bone] = [put(packed[:1] if constant else packed, "<i2"), 1 if constant else count]
            entry = {"name": name, "duration": round(float(duration), 4), "frames": count,
                     "hips": put(hips, "<f4"), "bones": bones}
            held = []
            for p in props.get(name, {}).get("props", []):
                identifier = os.path.splitext(os.path.basename(p["file"]))[0]
                used[identifier] = os.path.join(source, p["file"])
                item = {"id": identifier}
                if p.get("scale", 1) != 1:
                    item["scale"] = p["scale"]
                if "show" in p:
                    item["show"] = p["show"]
                if "bone" in p:
                    item.update(bone=p["bone"], position=p["position"], rotation=p.get("rotation", [0, 0, 0, 1]))
                elif "path" in p:
                    values = np.array(p["path"]["v"], dtype=np.float64)
                    t = np.array(p["path"]["t"], dtype=np.float64)
                    track = np.concatenate([resample(t, values[:, :3], grid),
                                            resample(t, values[:, 3:7], grid, quaternions=True)], axis=1)
                    item["path"] = put(track, "<f4")
                    item["_track"] = track
                else:
                    raise SystemExit(f"{name}: {identifier} stands on the floor, not supported")
                held.append(item)
                if identifier not in outlines:
                    points = GLB(used[identifier]).rest_points()
                    outlines[identifier] = points[::max(1, len(points) // 400)]
            entry["reach"], entry["top"] = reach(glb, parent, index, sampled, hips, held, outlines, count, duration)
            if name in SPEED[body]:
                entry["speed"] = SPEED[body][name]
            if held:
                entry["props"] = [{k: v for k, v in p.items() if not k.startswith("_")} for p in held]
            clips.append(entry)
    return {"version": 1, "hip": hip, "clips": clips}, bytes(blob), used


def reach(glb, parent, index, sampled, hips, held, outlines, count, duration):
    """播这一段时离身体中线最远多远、最高多高（动作库的米）：人的关节加一圈肉，加上手里的东西。
    身子往左、往右侧各算一次取大的；离镜头近的按透视放大。"""
    joints = [n for n in index if n in sampled or n == "hips"]
    wide = top = 0.0
    scale = 1.26 / 1.7
    for f in range(0, count, 2):
        world = {}

        def matrix(i):
            if i in world:
                return world[i]
            node = glb.nodes[i]
            m = local_matrix(node)
            name = node.get("name")
            if name in sampled:
                m[:3, :3] = quaternion_matrix(sampled[name][f])
            if name == "hips":
                m[:3, 3] = m[:3, 3] + hips[f]
            world[i] = matrix(parent[i]) @ m if i in parent else m
            return world[i]

        points = np.array([matrix(index[n])[:3, 3] for n in joints])
        clouds = [(points, 0.05)]
        t = duration * f / (count - 1)
        for p in held:
            if "show" in p and not any(a <= t <= b for a, b in show_ranges(p["show"], duration)):
                continue
            if "bone" in p:
                m = matrix(index[p["bone"]]) @ transform(p["position"], p["rotation"], p.get("scale", 1))
            else:
                m = transform(p["_track"][f][:3], p["_track"][f][3:], p.get("scale", 1))
            clouds.append((outlines[p["id"]] @ m[:3, :3].T + m[:3, 3], 0))
        for cloud, padding in clouds:
            for yaw in (YAW, -YAW):
                c, s = math.cos(yaw), math.sin(yaw)
                x = cloud[:, 0] * c + cloud[:, 2] * s
                z = -cloud[:, 0] * s + cloud[:, 2] * c
                near = 1 / np.maximum(1 - z * scale / CAMERA, 0.3)
                wide = max(wide, float(((np.abs(x) + padding) * near).max()))
                top = max(top, float(((cloud[:, 1] + padding) * near).max()))
    return round(wide, 3), round(top, 3)


def show_ranges(show, duration):
    """`show` 是 [开始, 结束] 或它的列表；结束可以省略。"""
    ranges = show if show and isinstance(show[0], (list, tuple)) else [show]
    return [(r[0], r[1] if len(r) > 1 and r[1] is not None else duration) for r in ranges]


def pack(header, blob):
    """「BXMO」+ uint32 头长度 + JSON 头（补空格到 4 字节对齐）+ 数据。头里的偏移从数据开头算；
    骨骼旋转 = int16 × 4（xyzw / 32767），只有一帧 = 整段不变；hips = float32 × 3（相对静止位置，米）；
    道具轨迹 = float32 × 7（位置 + 四元数）。"""
    text = json.dumps(header, separators=(",", ":"), ensure_ascii=False).encode()
    text += b" " * (-len(text) % 4)
    return b"BXMO" + struct.pack("<I", len(text)) + text + blob


def main():
    source = sys.argv[1]
    os.makedirs(os.path.join(OUT, "props"), exist_ok=True)
    used = {}
    for body in BODIES:
        header, blob, props = convert(source, body)
        used.update(props)
        for clip in header["clips"]:
            for p in clip.get("props", []):
                if "show" in p:
                    p["show"] = [list(r) for r in show_ranges(p["show"], clip["duration"])]
        data = pack(header, blob)
        with open(os.path.join(OUT, body + ".bin"), "wb") as f:
            f.write(data)
        print(body, len(header["clips"]), "clips", len(data) // 1024, "KB")
        if "-v" in sys.argv:
            for clip in header["clips"]:
                print(f"  {clip['name']:16} {clip['duration']:5.2f}s reach {clip['reach']:.2f} top {clip['top']:.2f}")
    for name in os.listdir(os.path.join(OUT, "props")):
        if os.path.splitext(name)[0] not in used:
            os.remove(os.path.join(OUT, "props", name))
    for identifier, path in used.items():
        shutil.copyfile(path, os.path.join(OUT, "props", identifier + ".glb"))
    shutil.copyfile(os.path.join(source, "LICENSE"), os.path.join(OUT, "LICENSE"))
    print(len(used), "props", sum(os.path.getsize(p) for p in used.values()) // 1024, "KB")


if __name__ == "__main__":
    main()
