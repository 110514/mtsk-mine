#!/usr/bin/env python3
"""Convert an ArtCNN ONNX luma model into a fixed-shape Core ML package.

coremltools 8 removed its ONNX frontend, so this script rebuilds the graph as a
MIL program (Conv / Relu / Add / Mul / Sub / Clip / DepthToSpace) and converts
that. ONNX Runtime supplies the reference, and the converted model is compared
against it before anything is published.

Run on macOS, or through the `Convert ArtCNN to Core ML` GitHub Actions
workflow. This never builds the app: it emits a .mlpackage, metadata.json,
checksums and synthetic sample inputs/outputs.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import platform
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

import numpy as np

SUPPORTED_OPS = {"Conv", "Relu", "Add", "Mul", "Sub", "Clip", "DepthToSpace", "Identity"}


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
        return __import__(module, fromlist=["_"])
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


def fixed_nchw(dims: list[int | None], tile: int) -> tuple[list[int], bool]:
    dims = list(dims)
    if len(dims) == 2:
        dims = [1, 1] + dims
    elif len(dims) == 3:
        dims = [1] + dims
    if len(dims) != 4:
        raise SystemExit(f"unsupported input rank {len(dims)}; expected 4D NCHW")
    dynamic = dims[2] is None or dims[3] is None
    return [dims[0] or 1, dims[1] or 1, dims[2] or tile, dims[3] or tile], dynamic


def set_dims(value_info, dims: list[int]) -> None:
    tensor_type = value_info.type.tensor_type
    while len(tensor_type.shape.dim):
        tensor_type.shape.dim.pop()
    for size in dims:
        dim = tensor_type.shape.dim.add()
        dim.dim_value = int(size)


def collect_shapes(graph) -> dict[str, list[int]]:
    shapes: dict[str, list[int]] = {}
    for value_info in list(graph.input) + list(graph.output) + list(graph.value_info):
        dims = tensor_dims(value_info)
        if dims and all(axis is not None for axis in dims):
            shapes[value_info.name] = [int(axis) for axis in dims]
    for initializer in graph.initializer:
        shapes[initializer.name] = [int(axis) for axis in initializer.dims]
    return shapes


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


def safe_name(text: str) -> str:
    cleaned = "".join(ch if ch.isalnum() else "_" for ch in text)
    return cleaned.strip("_")[:60] or "tensor"


def build_program(model_proto, *, tile: int, channels: int, input_name: str, output_name: str,
                  ct, mb, nh):
    """Rebuild the ONNX graph as a MIL program with fixed input shape."""
    graph = model_proto.graph
    weights = {item.name: nh.to_array(item).astype(np.float32) for item in graph.initializer}
    shapes = collect_shapes(graph)

    def attribute(node, name):
        for item in node.attribute:
            if item.name == name:
                return item
        return None

    def ints(node, name, default):
        item = attribute(node, name)
        if item is None:
            return list(default)
        return [int(value) for value in item.ints]

    def text(node, name, default):
        item = attribute(node, name)
        return default if item is None else item.s.decode()

    def padding(node, weight_shape):
        rank = len(shapes.get(node.input[1], weight_shape))
        explicit = attribute(node, "pads")
        if explicit is not None:
            pads = [int(value) for value in explicit.ints]
            begins, ends = pads[:rank], pads[rank:]
        else:
            auto_pad = text(node, "auto_pad", "NOTSET")
            if auto_pad in ("NOTSET", "VALID"):
                begins, ends = [0] * rank, [0] * rank
            elif auto_pad in ("SAME_UPPER", "SAME_LOWER"):
                source = shapes.get(node.input[0])
                if source is None or len(source) != rank:
                    raise SystemExit(f"{node.name}: missing input shape for {auto_pad} padding")
                strides = ints(node, "strides", [1] * (rank - 2))
                dilations = ints(node, "dilations", [1] * (rank - 2))
                begins, ends = [], []
                for axis in range(2, rank):
                    kernel = weight_shape[axis]
                    stride = strides[axis - 2]
                    dilation = dilations[axis - 2]
                    size = source[axis]
                    output = -(-size // stride)
                    total = max(0, (output - 1) * stride + (kernel - 1) * dilation + 1 - size)
                    begin = total - total // 2 if auto_pad == "SAME_LOWER" else total // 2
                    begins.append(begin)
                    ends.append(total - begin)
            else:
                raise SystemExit(f"{node.name}: unsupported auto_pad {auto_pad}")
        flat: list[int] = []
        for begin, end in zip(begins, ends):
            flat.extend([int(begin), int(end)])
        return flat

    @mb.program(input_specs=[mb.TensorSpec(shape=(1, channels, tile, tile))],
                opset_version=ct.target.iOS15)
    def program(x):
        env = {input_name: x}
        consts: dict[str, object] = {}

        def get(name):
            if name in env:
                return env[name]
            if name not in consts:
                if name not in weights:
                    raise SystemExit(f"tensor '{name}' is neither a graph value nor an initializer")
                consts[name] = mb.const(val=weights[name], name="w_" + safe_name(name))
            return consts[name]

        for node in graph.node:
            op_type = node.op_type
            label = node.name or node.output[0]
            inputs = [name for name in node.input if name]

            if op_type == "Conv":
                kernel = weights[node.input[1]]
                bias = get(node.input[2]) if len(node.input) > 2 and node.input[2] else None
                source = get(node.input[0])
                pads = padding(node, list(kernel.shape))
                if any(pads):
                    source = mb.pad(x=source, pad=pads, mode="constant", constant_val=0.0)
                group = attribute(node, "group")
                env[node.output[0]] = mb.conv(
                    x=source,
                    weight=get(node.input[1]),
                    bias=bias,
                    strides=ints(node, "strides", [1, 1]),
                    dilations=ints(node, "dilations", [1, 1]),
                    groups=int(group.i) if group is not None else 1,
                    pad_type="valid",
                    name=safe_name(label),
                )
            elif op_type == "Relu":
                env[node.output[0]] = mb.relu(x=get(node.input[0]), name=safe_name(label))
            elif op_type in ("Add", "Mul", "Sub"):
                combine = {"Add": mb.add, "Mul": mb.mul, "Sub": mb.sub}[op_type]
                env[node.output[0]] = combine(
                    x=get(node.input[0]), y=get(node.input[1]), name=safe_name(label)
                )
            elif op_type == "Clip":
                low, high = -np.inf, np.inf
                if len(node.input) > 1 and node.input[1]:
                    low = float(weights[node.input[1]].reshape(-1)[0])
                if len(node.input) > 2 and node.input[2]:
                    high = float(weights[node.input[2]].reshape(-1)[0])
                options = {"x": get(node.input[0]), "name": safe_name(label)}
                if np.isfinite(low):
                    options["alpha"] = low
                if np.isfinite(high):
                    options["beta"] = high
                env[node.output[0]] = (
                    mb.clip(**options) if len(options) > 2 else get(node.input[0])
                )
            elif op_type == "DepthToSpace":
                block = attribute(node, "blocksize")
                if block is None:
                    raise SystemExit(f"{label}: DepthToSpace without blocksize")
                size = int(block.i)
                mode = text(node, "mode", "DCR")
                if mode != "DCR":
                    raise SystemExit(f"{label}: only DCR DepthToSpace is supported, got {mode}")
                source = shapes.get(node.input[0])
                if source is None or len(source) != 4:
                    raise SystemExit(f"{label}: missing input shape for DepthToSpace")
                _, channels_in, height, width = source
                channels_out = channels_in // (size * size)
                expanded = mb.reshape(
                    x=get(node.input[0]), shape=[1, channels_out, size, size, height, width]
                )
                interleaved = mb.transpose(x=expanded, perm=[0, 1, 4, 2, 5, 3])
                env[node.output[0]] = mb.reshape(
                    x=interleaved,
                    shape=[1, channels_out, height * size, width * size],
                    name=safe_name(label),
                )
            elif op_type == "Identity":
                env[node.output[0]] = get(node.input[0])
            else:
                raise SystemExit(
                    f"unsupported op '{op_type}' in node '{label}'. "
                    f"Supported: {', '.join(sorted(SUPPORTED_OPS))}"
                )

        return env[output_name]

    return program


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
    parser.add_argument("--dry-run", action="store_true",
                        help="build and type-check the MIL program without exporting")
    args = parser.parse_args(argv)

    if args.tile < 32 or args.tile % 16:
        raise SystemExit("--tile must be a multiple of 16 and at least 32")

    onnx_module = import_or_exit("onnx")
    import onnx.numpy_helper as nh
    ct = import_or_exit("coremltools")
    from coremltools.converters.mil import Builder as mb

    onnx_path = Path(args.onnx).resolve()
    if not onnx_path.is_file():
        raise SystemExit(f"ONNX file not found: {onnx_path}")

    model_proto = onnx_module.load(str(onnx_path))
    initializer_names = {item.name for item in model_proto.graph.initializer}
    graph_inputs = [item for item in model_proto.graph.input if item.name not in initializer_names]
    if len(graph_inputs) != 1:
        raise SystemExit(f"expected one ONNX input, found {len(graph_inputs)}")
    if not model_proto.graph.output:
        raise SystemExit("ONNX model has no outputs")
    op_types = {node.op_type for node in model_proto.graph.node}
    unsupported = op_types - SUPPORTED_OPS
    if unsupported:
        raise SystemExit(f"unsupported ops: {', '.join(sorted(unsupported))}")

    input_info = graph_inputs[0]
    output_info = model_proto.graph.output[0]
    input_name = input_info.name
    output_name = output_info.name
    shape, dynamic_spatial = fixed_nchw(tensor_dims(input_info), args.tile)
    if shape[1] not in (1, 3):
        raise SystemExit(f"only 1- or 3-channel models are supported, got {shape[1]}")
    if shape[2] != shape[3]:
        raise SystemExit(f"only square tiles are supported, got {shape[2]}x{shape[3]}")
    tile = shape[2]
    if tile != args.tile:
        raise SystemExit(
            f"ONNX input is fixed at {tile}x{tile}; rerun with --tile {tile}"
        )
    channels = shape[1]
    output_shape = [shape[0], channels, tile * 2, tile * 2]

    static = onnx_module.ModelProto()
    static.CopyFrom(model_proto)
    set_dims(static.graph.input[0], shape)
    set_dims(static.graph.output[0], output_shape)
    try:
        static = onnx_module.shape_inference.infer_shapes(static, strict_mode=False)
    except Exception as exc:  # shape inference is best effort; missing shapes fail below
        print(f"warning: shape inference failed: {exc}", file=sys.stderr)

    print(f"model: {onnx_path.name} ({onnx_path.stat().st_size} bytes)")
    print(f"input: {input_name} {shape} (dynamic spatial: {dynamic_spatial})")
    print(f"output: {output_name} -> {output_shape}")
    print(f"ops: {', '.join(sorted({n.op_type for n in static.graph.node}))}")

    program = build_program(static, tile=tile, channels=channels, input_name=input_name,
                            output_name=output_name, ct=ct, mb=mb, nh=nh)
    main_function = program.functions["main"]
    print(f"MIL ops: {len(main_function.operations)}")
    for var in main_function.outputs:
        print(f"MIL output {var.name}: {var.shape}")

    if args.dry_run:
        print("dry run: MIL program built and type-checked; nothing exported")
        return 0

    if platform.system() != "Darwin":
        print(
            "warning: exporting needs the macOS Core ML runtime; "
            "run the conversion in the GitHub Actions workflow or on a Mac",
            file=sys.stderr,
        )

    precision = ct.precision.FLOAT16 if args.precision == "fp16" else ct.precision.FLOAT32
    target = getattr(ct.target, f"iOS{args.minimum_ios}", None)
    if target is None:
        raise SystemExit(f"coremltools has no deployment target iOS{args.minimum_ios}")

    print(f"converting to mlprogram, {args.precision}, iOS {args.minimum_ios}+")
    mlmodel = ct.convert(
        program,
        convert_to="mlprogram",
        minimum_deployment_target=target,
        compute_precision=precision,
    )
    spec = mlmodel.get_spec()
    coreml_input = spec.description.input[0].name if spec.description.input else input_name
    coreml_output = spec.description.output[0].name if spec.description.output else output_name
    spec_output_shape = list(spec.description.output[0].type.multiArrayType.shape)

    out_dir = Path(args.output_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = onnx_path.stem
    package = out_dir / f"{stem}_{args.precision}_tile{tile}.mlpackage"
    if package.exists():
        if not args.overwrite:
            raise SystemExit(f"{package} exists; pass --overwrite to replace it")
        shutil.rmtree(package)
    mlmodel.save(str(package))

    session = import_or_exit("onnxruntime").InferenceSession(
        str(onnx_path), providers=["CPUExecutionProvider"]
    )
    sample = make_sample(tile, channels)
    batch = sample[None, ...]
    reference = np.asarray(session.run(None, {input_name: batch})[0], dtype=np.float32)
    coreml_result = run_coreml(mlmodel, coreml_input, coreml_output, batch)
    if coreml_result.size != reference.size:
        raise SystemExit(f"Core ML output {coreml_result.shape} does not match ONNX {reference.shape}")
    coreml_result = coreml_result.reshape(reference.shape)
    diff = np.abs(coreml_result - reference)
    max_diff, mean_diff = float(diff.max()), float(diff.mean())
    print(f"self-test max |ONNX - Core ML| = {max_diff:.6f}, mean = {mean_diff:.6f}")
    if max_diff > args.max_abs_diff:
        raise SystemExit(
            f"self-test failed: max diff {max_diff:.6f} > {args.max_abs_diff}; "
            "check padding, DepthToSpace layout, Clip bounds and precision"
        )

    save_png(out_dir / "sample_input.png", sample)
    save_png(out_dir / "sample_onnx_x2.png", reference)
    save_png(out_dir / "sample_coreml_x2.png", coreml_result)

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
            "onnx_output_shape": output_shape,
            "channels": channels,
            "scale": 2,
            "dynamic_spatial_input": dynamic_spatial,
            "tile": tile,
            "bridge": "MIL program rebuilt from the ONNX graph",
        },
        "coreml": {
            "package": package.name,
            "input_name": coreml_input,
            "output_name": coreml_output,
            "output_shape": spec_output_shape,
            "minimum_ios": args.minimum_ios,
            "convert_to": "mlprogram",
            "precision": args.precision,
        },
        "versions": {
            "coremltools": getattr(ct, "__version__", "unknown"),
            "onnx": getattr(onnx_module, "__version__", "unknown"),
            "onnxruntime": getattr(import_or_exit("onnxruntime"), "__version__", "unknown"),
            "numpy": np.__version__,
        },
        "self_test": {
            "max_abs_diff": max_diff,
            "mean_abs_diff": mean_diff,
            "tolerance": args.max_abs_diff,
            "sample": "synthetic gradient + checker tile",
        },
        "package_sha256": sha256_tree(package),
    }
    (out_dir / "metadata.json").write_text(
        json.dumps(metadata, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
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
