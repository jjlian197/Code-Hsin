"""Package private retargeted walking frames with model-specific contact calibration."""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path
from typing import Any, Sequence

from src.core.motion_link import encode_clip_command, load_baked_motion


def locomotion_bone_paths(physics: dict[str, Any]) -> dict[str, str]:
    paths = {joint['bone']: joint['name'] for joint in physics['joints']}
    if physics['sourceSHA256'] == '9fad847916728e0b293c78998173fb96ad3fd00ed66ea923a3886acd032420ed':
        # These are the GLB's deforming legs, not its similarly named controls.
        for prefix, suffix in [('左', '.L'), ('右', '.R')]:
            for source, target in [('足', '足D'), ('ひざ', 'ひざD'), ('足首', '足首D'), ('つま先', '足先EX')]:
                paths[prefix + source] = paths[target + suffix]
    return paths


def quaternion_product(left: Sequence[float], right: Sequence[float]) -> list[float]:
    lx, ly, lz, lw = left
    rx, ry, rz, rw = right
    return [lw * rx + lx * rw + ly * rz - lz * ry,
            lw * ry + ly * rw + lz * rx - lx * rz,
            lw * rz + lz * rw + lx * ry - ly * rx,
            lw * rw - lx * rx - ly * ry - lz * rz]


def rotated_position(rotation: Sequence[float], position: Sequence[float]) -> list[float]:
    conjugate = [-rotation[0], -rotation[1], -rotation[2], rotation[3]]
    return quaternion_product(quaternion_product(rotation, [*position, 0]), conjugate)[:3]


def contact_positions(motion: dict[str, object], contact_paths: list[str]) -> list[list[list[float]]]:
    """Reconstruct target feet once; both cycle and one-shot calibration use the same FK."""
    foot_frames: list[list[list[float]]] = []
    for frame in motion['transforms']:
        world_transforms: dict[str, tuple[list[float], list[float]]] = {}
        for path, channel in zip(motion['jointNames'], frame):
            position, rotation = channel[:3], channel[3:]
            parent = path.rsplit('/', 1)[0] if '/' in path else None
            if parent:
                parent_position, parent_rotation = world_transforms[parent]
                position = [base + offset for base, offset in zip(parent_position, rotated_position(parent_rotation, position))]
                rotation = quaternion_product(parent_rotation, rotation)
            world_transforms[path] = (position, rotation)
        foot_frames.append([world_transforms[path][0] for path in contact_paths])
    return foot_frames


def package_phase(frames_directory: Path, physics_path: Path, name: str, loops: bool) -> dict[str, object]:
    motion = load_baked_motion(frames_directory)
    physics = json.loads(physics_path.read_text(encoding='utf-8'))
    if physics['sourceSHA256'] != motion['sourceSHA256']:
        raise ValueError('Physics and gait model hashes differ')
    paths_by_bone = locomotion_bone_paths(physics)
    command = encode_clip_command(motion)
    command.update(name=name, loops=loops, contactJointNames=[paths_by_bone['左足首'], paths_by_bone['右足首']])
    command['gaitJointNames'] = [paths_by_bone[bone] for bone in ['左足', '左ひざ', '左足首', '右足', '右ひざ', '右足首']]
    if not loops:
        feet = contact_positions(motion, command['contactJointNames'])
        selected = 0 if feet[0][0][1] < feet[0][1][1] else 1
        distances = [0.0]
        for previous, current in zip(feet, feet[1:]):
            alternative = 1 - selected
            if current[alternative][1] < current[selected][1] - 0.012:
                selected = alternative
            # Match world travel to the backwards motion of the supporting foot.
            distances.append(distances[-1] + max(0.0, previous[selected][2] - current[selected][2]))
        command['travelDistances'] = distances
    return command


def package_motion(frames_directory: Path, physics_path: Path) -> dict[str, object]:
    motion = load_baked_motion(frames_directory)
    physics = json.loads(physics_path.read_text(encoding='utf-8'))
    if physics['sourceSHA256'] != motion['sourceSHA256']:
        raise ValueError('Physics and walking model hashes differ')
    contact_names = ['左足首', '右足首']
    paths_by_bone = locomotion_bone_paths(physics)
    contact_paths = [paths_by_bone[name] for name in contact_names]
    feet = contact_positions(motion, contact_paths)
    # A full gait cycle covers two steps. Measure the target leg excursion instead
    # of applying the source character's stride to a character with different legs.
    cycle_distance = sum(max(frame[index][2] for frame in feet) - min(frame[index][2] for frame in feet)
                         for index in range(len(contact_paths)))
    if not 0.1 < cycle_distance < 3:
        raise ValueError('Walking stride calibration is outside supported bounds')
    command = package_phase(frames_directory, physics_path, "locomotion_walk", True)
    command.update(cycleDistanceMeters=cycle_distance)
    return command


def package_turn(frames_directory: Path, physics_path: Path, name: str) -> dict[str, Any]:
    motion = load_baked_motion(frames_directory)
    physics = json.loads(physics_path.read_text(encoding='utf-8'))
    if physics['sourceSHA256'] != motion['sourceSHA256']:
        raise ValueError('Physics and turn model hashes differ')
    paths_by_bone = locomotion_bone_paths(physics)
    root_path = paths_by_bone['全ての親']
    root_index = motion['jointNames'].index(root_path)
    angles: list[float] = []
    for frame in motion['transforms']:
        channel = frame[root_index]
        x, y, z, w = channel[3:]
        angle = math.atan2(2 * (w * y + x * z), 1 - 2 * (y * y + z * z))
        angles.append(angle)
        inverse_yaw = [0, -math.sin(angle / 2), 0, math.cos(angle / 2)]
        # The world parent owns yaw once; retain only source pitch/roll and vertical bob.
        channel[3:] = quaternion_product(inverse_yaw, channel[3:])
    excursion = angles[-1] - angles[0]
    if not 1.4 < abs(excursion) < 1.75:
        raise ValueError('Turn template is not a quarter turn')
    progress = [(angle - angles[0]) / excursion for angle in angles]
    if any(after < before for before, after in zip(progress, progress[1:])):
        raise ValueError('Turn yaw must progress monotonically')
    command = encode_clip_command(motion)
    command.update(name=name, loops=False, turnProgress=progress, contactJointNames=[paths_by_bone['左足首'], paths_by_bone['右足首']])
    return command


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--frames', type=Path, required=True)
    parser.add_argument('--physics', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--start-frames', type=Path)
    parser.add_argument('--stop-frames', type=Path)
    parser.add_argument('--left-turn-frames', type=Path)
    parser.add_argument('--right-turn-frames', type=Path)
    arguments = parser.parse_args()
    payload = package_motion(arguments.frames, arguments.physics)
    arguments.output.parent.mkdir(parents=True, exist_ok=True)
    arguments.output.write_text(json.dumps(payload, separators=(',', ':')), encoding='utf-8')
    for phase, frames in [('start', arguments.start_frames), ('stop', arguments.stop_frames)]:
        if frames is not None:
            phase_payload = package_phase(frames, arguments.physics, 'locomotion_' + phase, False)
            arguments.output.with_name('locomotion_' + phase + '.json').write_text(json.dumps(phase_payload, separators=(',', ':')), encoding='utf-8')
    for side, frames in [('left', arguments.left_turn_frames), ('right', arguments.right_turn_frames)]:
        if frames is not None:
            turn_payload = package_turn(frames, arguments.physics, 'locomotion_turn_' + side)
            arguments.output.with_name('locomotion_turn_' + side + '.json').write_text(json.dumps(turn_payload, separators=(',', ':')), encoding='utf-8')
    print(f"Packaged walking cycle: {payload['cycleDistanceMeters']:.3f} metres; original frames unchanged")


if __name__ == '__main__':
    main()
