#!/usr/bin/env python3
"""Convert an ArtCNN ONNX luma model into a fixed-shape Core ML package.

Run this on macOS, or through the `Convert ArtCNN to Core ML` GitHub Actions
workflow. It does not build the app; it produces a .mlpackage, a metadata file,
a numerical ONNX-vs-Core ML self-test, and synthetic sample outputs.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib
import json
import platform
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

import numpy as np


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_tree(root: Path) -> str:
    digest = hashlib.sha256()
    for path in sorted(item for item in root.rglob("*") if item.is_file()):
        digest.update(path.relative_to(root).as_posix().encode("utf-8"))
        digest.update(b"\0")
        digest.update(path.read_bytes())
        digest.update(b"\0")
    return digest.hexdigest()


def import_or_exit(module: str):
    try:
        return importlib.import_module(module)
    except ImportError as exc:
        raise SystemExit(
            f"missing dependency '{module}': {exc}. "
            "Install coremltools, onnx, onnxruntime, numpy and Pillow first."
        ) from exc


def tensor_dims(value_info) -> list[int | None]:
    dims: list[int | None] = []
    for dim in value_info.type.tensor_type.shape.dim:
        if dim.HasField("dim_value") and dim.dim_value > 0:
            dims.append(int(dim.dim_value))
        else:
            dims.append(None)
    return dims


def to_nchw(dims: list[int | None], tile: int) -> tuple[list[int], bool]:
    dims = list(dims)
    if len(dims) == 2:
        dims = [1, 1] + dims
    elif len(dims) == 3:
        dims = [1] + dims
    if len(dims) != 4:
        raise SystemExit(f"unsupported input rank {len(dims)}; expected 4D NCHW")
    dynamic_spatial = dims[2] is None or dims[3] is None
    fixed = [
        dims[0] or 1,
        dims[1] or 1,
        dims[2] or tile,
        dims[3] or tile,
    ]
    return fixed, dynamic_spatial


def make_sample(tile: int, channels: int) -> np.ndarray:
    yy, xx = np.mgrid[0:tile, 0:tile].astype(np.float32)
    xx /= max(tile - 1, 1)
    yy /= max(tile - 1, 1)
    base = 0.08 + 0.84 * xx + 0.10 * np.sin(yy * 18.0 * np.pi)
    checker = (((xx * 8).astype(np.int32) + (yy * 8).astype(np.int32)) % 2).astype(np.float32)
    base = np.where(checker > 0, np.clip(base * 0.55 + 0.25, 0.0, 1.0), base)
    base = np.clip(base, 0.0, 1.0).astype(np.float32)
    if channels == 1:
        return base[None, ...]
    tints = (0.95, 0.85, 0.75)
    return np.stack([np.clip(base * tint, 0.0, 1.0) for tint in tints], axis=0).astype(np.float32)


def save_png(path: Path, array: np.ndarray) -> None:
    image_module = import_or_exit("PIL.Image")
    arr = np.squeeze(np.asarray(array, dtype=np.float32))
    if arr.ndim == 3 and arr.shape[0] in (1, 3) and arr.shape[-1] not in (1, 3):
        arr = np.transpose(arr, (1, 2, 0))
    if arr.ndim == 3 and arr.shape[-1] == 1:
        arr = arr[..., 0]
    if arr.ndim == 2:
        mode = "L"
    elif arr.ndim == 3 and arr.shape[-1] == 3:
        mode = "RGB"
    else:
        raise SystemExit(f"cannot save sample with shape {arr.shape}")
    pixels = (np.clip(arr, 0.0, 1.0) * 255.0).round().astype(np.uint8)
    image_module.fromarray(pixels, mode=mode).save(path)


def run_coreml(model, input_name: str, output_name: str, array: np.ndarray) -> np.ndarray:
    result = model.predict({input_name: np.asarray(array, dtype=np.float32)})
    if not result:
        raise SystemExit("Core ML returned no outputs")
    value = result.get(output_name, next(iter(result.values())))
    if hasattr(value, "numpy"):
        value = value.numpy()
    return np.asarray(value, dtype=np.float32)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--onnx", required=True, help="ArtCNN .onnx file")
    parser.add_argument("--output-dir", default="build/artcnn-coreml", help="artifact directory")
    parser.add_argument("--tile", type=int, default=256, help="fixed square input tile (default: 256)")
    parser.add_argument("--precision", choices=("fp16", "fp32"), default="fp16")
    parser.add_argument("--minimum-ios", type=int, default=15)
    parser.add_argument("--source-url", default="", help="upstream URL recorded in metadata")
    parser.add_argument("--max-abs-diff", type=float, default=0.05, help="self-test tolerance")
    parser.add_argument("--overwrite", action="store_true")
    args = parser.parse_args(argv)

    if platform.system() != "Darwin":
        print("warning: coremltools officially supports macOS; conversion may fail here", file=sys.stderr)
    if args.tile < 32 or args.tile % 16:
        raise SystemExit("--tile must be a multiple of 16 and at least 32")

    onnx_module = import_or_exit("onnx")
    ort = import_or_exit("onnxruntime")
    ct = import_or_exit("coremltools")
    import_or_exit("PIL.Image")

    onnx_path = Path(args.onnx).resolve()
    if not onnx_path.is_file():
        raise SystemExit(f"ONNX file not found: {onnx_path}")
    out_dir = Path(args.output_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    model_proto = onnx_module.load(str(onnx_path))
    initializer_names = {item.name for item in model_proto.graph.initializer}
    graph_inputs = [item for item in model_proto.graph.input if item.name not in initializer_names]
    if len(graph_inputs) != 1:
        raise SystemExit(f"expected one ONNX input, found {len(graph_inputs)}")
    if not model_proto.graph.output:
        raise SystemExit("ONNX model has no outputs")
    input_info = graph_inputs[0]
    output_info = model_proto.graph.output[0]
    input_name = input_info.name
    output_name = output_info.name
    shape, dynamic_spatial = to_nchw(tensor_dims(input_info), args.tile)
    channels = shape[1]
    if channels not in (1, 3):
        raise SystemExit(f"only 1- or 3-channel models are supported, got {channels}")
    tile = shape[2]
    if shape[2] != shape[3]:
        raise SystemExit(f"only square tiles are supported, got {shape[2]}x{shape[3]}")
    if tile != args.tile:
        raise SystemExit(
            f"ONNX input is fixed at {tile}x{tile}; rerun with --tile {tile} "
            "or convert a dynamic-shape model"
        )

    session = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    rng = np.random.default_rng(20261230)
    probe = rng.random(shape, dtype=np.float32)
    reference = np.asarray(session.run(None, {input_name: probe})[0], dtype=np.float32)
    if reference.ndim != 4 or reference.shape[1] != channels:
        raise SystemExit(f"unexpected ONNX output shape {reference.shape}")
    if reference.shape[2] % tile or reference.shape[3] % tile:
        raise SystemExit(f"output {reference.shape} is not an integer multiple of {tile}")
    scale_y = reference.shape[2] // tile
    scale_x = reference.shape[3] // tile
    if scale_x != scale_y:
        raise SystemExit(f"non-uniform scale {scale_x}x{scale_y} is not supported")

    precision = ct.precision.FLOAT16 if args.precision == "fp16" else ct.precision.FLOAT32
    target = getattr(ct.target, f"iOS{args.minimum_ios}", None)
    if target is None:
        raise SystemExit(f"coremltools has no deployment target iOS{args.minimum_ios}")
    print(f"converting {onnx_path.name}: {input_name} {shape} -> {output_name} {list(reference.shape)} ({scale_x}x)")
    mlmodel = ct.convert(
        str(onnx_path),
        inputs=[ct.TensorType(name=input_name, shape=tuple(shape), dtype=np.float32)],
        minimum_deployment_target=target,
        convert_to="mlprogram",
        compute_precision=precision,
    )

    spec = mlmodel.get_spec()
    coreml_input = spec.description.input[0].name if spec.description.input else input_name
    coreml_output = spec.description.output[0].name if spec.description.output else output_name

    stem = onnx_path.stem
    package = out_dir / f"{stem}_{args.precision}_tile{tile}.mlpackage"
    if package.exists():
        if not args.overwrite:
            raise SystemExit(f"{package} exists; pass --overwrite to replace it")
        shutil.rmtree(package)
    mlmodel.save(str(package))

    ml_output = run_coreml(mlmodel, coreml_input, coreml_output, probe)
    if ml_output.size != reference.size:
        raise SystemExit(f"Core ML output {ml_output.shape} does not match ONNX {reference.shape}")
    diff = np.abs(ml_output.reshape(reference.shape) - reference)
    max_diff = float(diff.max())
    mean_diff = float(diff.mean())
    print(f"self-test max |ONNX - Core ML| = {max_diff:.6f}, mean = {mean_diff:.6f}")
    if max_diff > args.max_abs_diff:
        raise SystemExit(
            f"self-test failed: max diff {max_diff:.6f} > {args.max_abs_diff}; "
            "check precision, input layout and normalization"
        )

    sample = make_sample(tile, channels)
    sample_batch = sample[None, ...]
    onnx_sample = np.asarray(session.run(None, {input_name: sample_batch})[0], dtype=np.float32)
    ml_sample = run_coreml(mlmodel, coreml_input, coreml_output, sample_batch).reshape(onnx_sample.shape)
    save_png(out_dir / "sample_input.png", sample)
    save_png(out_dir / f"sample_onnx_x{scale_x}.png", onnx_sample)
    save_png(out_dir / f"sample_coreml_x{scale_x}.png", ml_sample)

    source_copy = out_dir / onnx_path.name
    if source_copy.resolve() != onnx_path.resolve():
        shutil.copy2(onnx_path, source_copy)

    metadata = {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "host": {
            "system": platform.system(),
            "release": platform.release(),
            "machine": platform.machine(),
            "python": platform.python_version(),
        },
        "source": {
            "url": args.source_url,
            "file": onnx_path.name,
            "bytes": onnx_path.stat().st_size,
            "sha256": sha256_file(onnx_path),
        },
        "model": {
            "name": stem,
            "input_name": input_name,
            "input_shape": shape,
            "output_name": output_name,
            "output_shape": list(reference.shape),
            "channels": channels,
            "scale": scale_x,
            "dynamic_spatial_input": dynamic_spatial,
            "tile": tile,
        },
        "coreml": {
            "package": package.name,
            "input_name": coreml_input,
            "output_name": coreml_output,
            "minimum_ios": args.minimum_ios,
            "convert_to": "mlprogram",
            "precision": args.precision,
        },
        "versions": {
            "coremltools": getattr(ct, "__version__", "unknown"),
            "onnx": getattr(onnx_module, "__version__", "unknown"),
            "onnxruntime": getattr(ort, "__version__", "unknown"),
            "numpy": np.__version__,
        },
        "self_test": {
            "max_abs_diff": max_diff,
            "mean_abs_diff": mean_diff,
            "tolerance": args.max_abs_diff,
        },
        "package_sha256": sha256_tree(package),
    }
    (out_dir / "metadata.json").write_text(
        json.dumps(metadata, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    checksum_lines = []
    for path in sorted(item for item in out_dir.rglob("*") if item.is_file()):
        if path.name == "checksums.sha256":
            continue
        checksum_lines.append(f"{sha256_file(path)}  {path.relative_to(out_dir).as_posix()}")
    (out_dir / "checksums.sha256").write_text("\n".join(checksum_lines) + "\n", encoding="utf-8")

    print(f"package: {package}")
    print(f"metadata: {out_dir / 'metadata.json'}")
    print(f"checksums: {out_dir / 'checksums.sha256'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
