"""Prepare private Hsin geometry, calibrated motions and interaction resources reproducibly."""
from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
from pathlib import Path


def prepare(model: Path, transitions: Path, workspace: Path, destination: Path,
            shared_textures: Path | None, reference_apose: Path | None = None,
            reference_tpose: Path | None = None, motion_library: Path | None = None) -> None:
    root = Path(__file__).resolve().parents[1]
    workspace = workspace.resolve()
    destination = destination.resolve()
    # All generated files live outside the original model/calibration directories.
    for original in (model.resolve(), transitions.resolve()):
        if workspace.is_relative_to(original.parent) or destination.is_relative_to(original.parent):
            raise ValueError('Generated resources must be separate from original assets')
    workspace.mkdir(parents=True, exist_ok=True)
    geometry = workspace / 'geometry.json'
    posture = workspace / 'posture.json'
    interactions = workspace / 'interactions.json'
    for tool, inputs in (
        ('bake_hsin_spatial.mjs', [model.resolve(), geometry]),
        ('bake_hsin_postures.mjs', [geometry, transitions.resolve(), posture]),
        ('bake_hsin_interactions.mjs', [posture, interactions]),
    ):
        subprocess.run(['node', '--loader', './tools/node_three_loader.mjs',
                        'tools/' + tool, *map(str, inputs)], cwd=root, check=True)
    exported = workspace / 'export'
    command = [sys.executable, '-m', 'tools.export_hsin_usdz', str(interactions), str(exported)]
    if shared_textures is not None:
        command.extend(['--shared-textures', str(shared_textures.resolve())])
    subprocess.run(command, cwd=root, check=True)
    destination.mkdir(parents=True, exist_ok=True)
    shutil.copy2(exported / 'Hsin.usdz', destination / 'Hsin.usdz')
    motions = destination / 'Motions'
    motions.mkdir(exist_ok=True)
    for reference, pose_name in ((reference_apose, 'a_pose'), (reference_tpose, 't_pose')):
        if reference is not None:
            pose_file = workspace / (pose_name + '.json')
            subprocess.run(['node', '--loader', './tools/node_three_loader.mjs',
                            'tools/bake_ue4_reference_pose.mjs', str(reference.resolve()),
                            str(model.resolve()), str(pose_file), pose_name], cwd=root, check=True)
            shutil.copy2(pose_file, motions / pose_file.name)
    # Do not bundle conversion intermediates or private source paths in provenance reports.
    for source in (exported / 'Motions').iterdir():
        if source.suffix in ('.usdz', '.json'):
            shutil.copy2(source, motions / source.name)
    if motion_library is not None:
        # 动作库是 build_vision_motion_library 的派生产物；整体替换，避免旧动作残留。
        library = motions / 'Library'
        if library.exists():
            shutil.rmtree(library)
        shutil.copytree(motion_library.resolve(), library)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--model', type=Path, required=True)
    parser.add_argument('--transitions', type=Path, required=True)
    parser.add_argument('--workspace', type=Path, required=True)
    parser.add_argument('--destination', type=Path, required=True)
    parser.add_argument('--shared-textures', type=Path)
    parser.add_argument('--reference-apose', type=Path)
    parser.add_argument('--reference-tpose', type=Path)
    parser.add_argument('--motion-library', type=Path,
                        help='build_vision_motion_library 输出目录，复制为 Motions/Library')
    options = parser.parse_args()
    prepare(options.model, options.transitions, options.workspace, options.destination,
            options.shared_textures, options.reference_apose, options.reference_tpose,
            options.motion_library)


if __name__ == '__main__':
    main()
