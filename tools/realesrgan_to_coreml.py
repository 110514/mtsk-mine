#!/usr/bin/env python3
"""Convert a Real-ESRGAN SRVGGNetCompact checkpoint to a Core ML mlprogram.

The published realesr-animevideov3.pth is a PyTorch zip checkpoint, so the
weights are read without torch: archive/data.pkl is a pickle stream of
torch._utils._rebuild_tensor_v2 calls that reference raw little-endian storage
blobs under archive/data/. A restricted unpickler rebuilds those into numpy
arrays (torch is used when it happens to be installed).

The MIL graph is written by hand: a 3x3 input convolution, num_conv 3x3
convolutions with per-channel PReLU, and a depth-to-space shuffle, all fixed to
a square tile. The layer count is read from the checkpoint rather than assumed:
the published checkpoints differ there (animevideov3 has 16, general-x4v3 and
general-wdn-x4v3 have 32). Because the same weights and the same arithmetic are
available in numpy, the converted model is diffed against a numpy reference
right after the export. fp16 error grows with depth (about 0.012 for the 16
layer animevideov3, 0.05-0.15 for the 32 layer general checkpoints), so the
verdict comes from rmse divided by the reference signal's standard deviation:
rounding drift lands under 0.05 there, while a wrong PixelShuffle order or a
one pixel shift lands above 0.85.

Exporting an mlprogram needs the macOS Core ML runtime, so this script is meant
for macOS or the convert-realesrgan-coreml workflow. --check-weights only needs
numpy and runs anywhere.
"""

from __future__ import annotations

import argparse
import collections
import hashlib
import json
import math
import os
import pickle
import platform
import shutil
import sys
import traceback
import zipfile
from datetime import datetime, timezone
from pathlib import Path

import numpy as np

# SRVGGNetCompact 的形状来自上游推理代码：1 个输入卷积、num_conv 组「卷积 + PReLU」、
# 1 个输出卷积，最后按 upscale 做 PixelShuffle。公开的几个权重只有 num_conv 不同
# （animevideov3 16 组，general-x4v3 与 general-wdn-x4v3 32 组），所以结构由权重推断，
# 命令行的 --num-feat / --num-conv / --upscale 只作显式覆盖。
CHANNEL_COUNT = 3

STORAGE_DTYPES = {
    "FloatStorage": np.dtype("<f4"),
    "FloatTensor": np.dtype("<f4"),
    "HalfStorage": np.dtype("<f2"),
    "HalfTensor": np.dtype("<f2"),
    "DoubleStorage": np.dtype("<f8"),
    "DoubleTensor": np.dtype("<f8"),
}


# --------------------------------------------------------------------------
# 读取 .pth（不依赖 torch）
# --------------------------------------------------------------------------


class _StorageHandle:
    """一个 storage 的惰性句柄：真正读字节推迟到 _rebuild_tensor_v2。"""

    __slots__ = ("archive", "key", "dtype")

    def __init__(self, archive: zipfile.ZipFile, key: str, dtype: np.dtype) -> None:
        self.archive = archive
        self.key = key
        self.dtype = dtype

    def read(self) -> np.ndarray:
        with self.archive.open(f"archive/data/{self.key}") as handle:
            return np.frombuffer(handle.read(), dtype=self.dtype)


def _rebuild_tensor_v2(storage, storage_offset, size, stride, requires_grad=False,
                       backward_hooks=None, metadata=None, *_rest):
    flat = storage.read()[int(storage_offset):]
    shape = tuple(int(value) for value in size)
    if not shape:
        return np.array(flat[0] if flat.size else 0.0, dtype=np.float32)
    itemsize = flat.itemsize
    strides = tuple(int(value) * itemsize for value in stride)
    view = np.lib.stride_tricks.as_strided(flat, shape=shape, strides=strides, writeable=False)
    return np.array(view, dtype=np.float32, copy=True)


class _CheckpointUnpickler(pickle.Unpickler):
    """只认 torch 保存张量时用到的那几个全局对象。"""

    def __init__(self, handle, archive: zipfile.ZipFile) -> None:
        super().__init__(handle, encoding="latin1")
        self._archive = archive

    def find_class(self, module, name):
        if module == "torch._utils" and name in ("_rebuild_tensor_v2", "_rebuild_tensor"):
            return _rebuild_tensor_v2
        if module == "collections" and name == "OrderedDict":
            return collections.OrderedDict
        if module == "torch" and name in STORAGE_DTYPES:
            return name
        raise pickle.UnpicklingError(
            f"unsupported pickle global {module}.{name}; install torch to read this checkpoint"
        )

    def persistent_load(self, pid):
        if not isinstance(pid, tuple) or not pid or pid[0] != "storage":
            raise pickle.UnpicklingError(f"unsupported persistent id {pid!r}")
        _, storage_type, key, _location, _numel = pid[:5]
        dtype = STORAGE_DTYPES.get(storage_type)
        if dtype is None:
            raise pickle.UnpicklingError(f"unsupported storage type {storage_type!r}")
        return _StorageHandle(self._archive, str(key), dtype)


def _read_zip_checkpoint(path: Path) -> dict:
    with zipfile.ZipFile(path) as archive:
        pickles = [name for name in archive.namelist() if name.endswith("data.pkl")]
        if not pickles:
            raise SystemExit(f"{path.name} is not a zip checkpoint (no data.pkl inside)")
        with archive.open(pickles[0]) as handle:
            return _CheckpointUnpickler(handle, archive).load()


def _unwrap(state) -> dict:
    if isinstance(state, dict):
        for key in ("params_ema", "params", "state_dict"):
            nested = state.get(key)
            if isinstance(nested, dict):
                state = nested
                break
    if not isinstance(state, dict):
        raise SystemExit("checkpoint does not hold a state dict")
    tensors: dict[str, np.ndarray] = {}
    for name, value in state.items():
        if not isinstance(value, np.ndarray):
            continue
        tensors[str(name).removeprefix("module.")] = np.asarray(value, dtype=np.float32)
    if not tensors:
        raise SystemExit("checkpoint holds no float tensors")
    return tensors


def load_checkpoint(path: Path) -> dict[str, np.ndarray]:
    """读权重：装了 torch 就用 torch，否则用内置的 zip + pickle 解析。"""
    try:
        import torch
    except ModuleNotFoundError:
        torch = None
    if torch is not None:
        try:
            return _unwrap(torch.load(str(path), map_location="cpu", weights_only=True))
        except Exception as exc:  # 版本差异时用自带的解析器兜底
            print(f"warning: torch could not read {path.name} ({exc}); using the zip reader",
                  file=sys.stderr)
    return _unwrap(_read_zip_checkpoint(path))


# --------------------------------------------------------------------------
# 网络结构
# --------------------------------------------------------------------------


def infer_structure(state: dict[str, np.ndarray]) -> tuple[int, int, int]:
    """从 body 的键与形状推断 num_feat / num_conv / upscale。

    上游权重的层数并不一致：animevideov3 是 16 组卷积，general-x4v3 与
    general-wdn-x4v3 是 32 组。写死默认值会把后两者判成形状不符，所以按
    「body 里有 2*num_conv+3 个带权层」这个恒定关系反推。
    """
    body = sorted(name for name in state
                  if name.startswith("body.") and name.endswith(".weight"))
    if not body:
        raise SystemExit("no body.*.weight tensors in the checkpoint")
    head = state["body.0.weight"]
    if head.ndim != 4 or head.shape[1:] != (CHANNEL_COUNT, 3, 3):
        raise SystemExit(
            f"body.0.weight is {head.shape}, expected (N, {CHANNEL_COUNT}, 3, 3)")
    num_feat = int(head.shape[0])
    # 输入卷积 + 尾部卷积之外，每个 group 贡献一个 PReLU 与一个卷积的权重。
    if (len(body) - 3) % 2:
        raise SystemExit(f"unexpected body layout: {len(body)} weighted layers")
    num_conv = (len(body) - 3) // 2
    tail = state.get(f"body.{2 * num_conv + 2}.weight")
    if tail is None or tail.ndim != 4 or tail.shape[1] != num_feat:
        raise SystemExit(f"body.{2 * num_conv + 2}.weight is missing or malformed")
    ratio = int(tail.shape[0]) // CHANNEL_COUNT
    upscale = math.isqrt(ratio)
    if upscale * upscale != ratio:
        raise SystemExit(
            f"body.{2 * num_conv + 2}.weight outputs {tail.shape[0]} channels, "
            f"which is not {CHANNEL_COUNT} * square(scale)")
    return num_feat, num_conv, upscale


def collect_layers(state: dict[str, np.ndarray], num_feat: int, num_conv: int,
                   upscale: int):
    """按 SRVGGNetCompact 的 body 顺序取出卷积权重与 PReLU 斜率。

    上游是卷积与激活逐个 append 的：body.0 是输入卷积，body.1 是它的激活，
    接着 num_conv 组「卷积 + 激活」占满 body.2 … body.2*num_conv+1，尾部卷积
    落在 body.2*num_conv+2。最容易漏的是 body.2*num_conv+1：它是最后一组卷积
    的激活，就压在上采样卷积前面。漏掉它，导出图少一层非线性，而 numpy 参考
    和 MIL 图共用同一份 layers，自检比的是两边自己，看不出这个差异。所以最后
    会核对 body 里的键一个不剩。
    """

    used = []

    def take(name: str) -> np.ndarray:
        tensor = state.get(name)
        if tensor is None:
            raise SystemExit(f"missing tensor '{name}'")
        used.append(name)
        return tensor

    layers = []
    weight, bias = take("body.0.weight"), take("body.0.bias")
    expected = (num_feat, CHANNEL_COUNT, 3, 3)
    if weight.shape != expected:
        raise SystemExit(f"body.0.weight is {weight.shape}, expected {expected}")
    layers.append(("conv", weight, bias))

    for index in range(num_conv):
        slope = take(f"body.{2 * index + 1}.weight")
        if slope.shape != (num_feat,):
            raise SystemExit(
                f"body.{2 * index + 1}.weight is {slope.shape}, expected ({num_feat},)")
        layers.append(("prelu", slope, None))
        weight, bias = take(f"body.{2 * index + 2}.weight"), take(f"body.{2 * index + 2}.bias")
        expected = (num_feat, num_feat, 3, 3)
        if weight.shape != expected:
            raise SystemExit(
                f"body.{2 * index + 2}.weight is {weight.shape}, expected {expected}")
        layers.append(("conv", weight, bias))

    last_slope = 2 * num_conv + 1
    slope = take(f"body.{last_slope}.weight")
    if slope.shape != (num_feat,):
        raise SystemExit(
            f"body.{last_slope}.weight is {slope.shape}, expected ({num_feat},)")
    layers.append(("prelu", slope, None))

    tail = 2 * num_conv + 2
    weight, bias = take(f"body.{tail}.weight"), take(f"body.{tail}.bias")
    expected = (CHANNEL_COUNT * upscale * upscale, num_feat, 3, 3)
    if weight.shape != expected:
        raise SystemExit(f"body.{tail}.weight is {weight.shape}, expected {expected}")
    layers.append(("conv", weight, bias))

    leftover = sorted(name for name in state
                      if name.startswith("body.") and name not in used)
    if leftover:
        raise SystemExit(f"unused body tensors: {', '.join(leftover)}")
    return layers


def conv3x3(source: np.ndarray, weight: np.ndarray, bias: np.ndarray,
            band: int = 64) -> np.ndarray:
    """3x3、步长 1、零填充 1 的卷积；按行分块，免得 im2col 撑爆内存。"""
    channels, height, width = source.shape
    out_channels = weight.shape[0]
    padded = np.pad(source, ((0, 0), (1, 1), (1, 1)))
    matrix = weight.reshape(out_channels, -1).T
    output = np.empty((out_channels, height, width), dtype=np.float32)
    for start in range(0, height, band):
        stop = min(start + band, height)
        rows = stop - start
        windows = np.lib.stride_tricks.sliding_window_view(
            padded[:, start:stop + 2, :], (3, 3), axis=(1, 2))
        columns = windows.transpose(1, 2, 0, 3, 4).reshape(rows * width, -1)
        output[:, start:stop, :] = (
            (columns @ matrix + bias).reshape(rows, width, out_channels).transpose(2, 0, 1)
        )
    return output


def pixel_shuffle(source: np.ndarray, factor: int) -> np.ndarray:
    """PyTorch PixelShuffle，等价于 depth-to-space 的 DCR 顺序。"""
    channels, height, width = source.shape
    out_channels = channels // (factor * factor)
    blocks = source.reshape(out_channels, factor, factor, height, width)
    return blocks.transpose(0, 3, 1, 4, 2).reshape(
        out_channels, height * factor, width * factor)


def reference_forward(layers, image: np.ndarray) -> np.ndarray:
    """numpy 参考实现；自检以它为准。"""
    value = np.asarray(image, dtype=np.float32)
    for kind, weight, bias in layers:
        if kind == "conv":
            value = conv3x3(value, weight, bias)
        else:
            slope = weight.reshape(-1, 1, 1)
            value = np.maximum(value, 0) + slope * np.minimum(value, 0)
    return value


# --------------------------------------------------------------------------
# MIL
# --------------------------------------------------------------------------


def build_program(layers, *, tile: int, channels: int, upscale: int, ct, mb):
    """把同一组权重写成固定尺寸输入的 MIL program。"""

    @mb.program(input_specs=[mb.TensorSpec(shape=(1, channels, tile, tile))],
                opset_version=ct.target.iOS15)
    def program(image):
        value = image
        for index, (kind, weight, bias) in enumerate(layers):
            label = f"layer{index}"
            if kind == "conv":
                padded = mb.pad(x=value, pad=[0, 0, 0, 0, 1, 1, 1, 1],
                                mode="constant", constant_val=0.0)
                value = mb.conv(x=padded,
                                weight=mb.const(val=weight.astype(np.float32), name=label + "_w"),
                                bias=mb.const(val=bias.astype(np.float32), name=label + "_b"),
                                strides=[1, 1], pad_type="valid")
            else:
                # MIL 没有逐通道 PReLU：relu(x) - slope * relu(-x)。
                slope = mb.const(val=weight.reshape(1, -1, 1, 1).astype(np.float32),
                                 name=label + "_slope")
                negative = mb.relu(x=mb.mul(x=value, y=-1.0))
                value = mb.sub(x=mb.relu(x=value), y=mb.mul(x=negative, y=slope))
        value = mb.reshape(x=value, shape=[1, channels, upscale, upscale, tile, tile])
        value = mb.transpose(x=value, perm=[0, 1, 4, 2, 5, 3])
        return mb.reshape(x=value, shape=[1, channels, tile * upscale, tile * upscale],
                          name="upscaled")

    return program


# --------------------------------------------------------------------------
# 杂项
# --------------------------------------------------------------------------


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def sha256_tree(root: Path) -> str:
    digest = hashlib.sha256()
    for path in sorted(item for item in root.rglob("*") if item.is_file()):
        digest.update(path.relative_to(root).as_posix().encode())
        digest.update(sha256_file(path).encode())
    return digest.hexdigest()


def import_or_exit(module: str):
    try:
        return __import__(module)
    except ModuleNotFoundError:
        raise SystemExit(f"missing dependency '{module}'; pip install coremltools numpy Pillow")


def make_sample(tile: int, channels: int) -> np.ndarray:
    """合成一张渐变 + 棋盘格，既有平场也有高频边缘。"""
    ys = np.linspace(0.0, 1.0, tile, dtype=np.float32)[:, None]
    xs = np.linspace(0.0, 1.0, tile, dtype=np.float32)[None, :]
    checker = ((np.arange(tile)[:, None] // 8) + (np.arange(tile)[None, :] // 8)) % 2
    sample = np.empty((channels, tile, tile), dtype=np.float32)
    for channel in range(channels):
        gradient = (0.15 + 0.7 * (0.5 * ys + 0.5 * xs)) * (1.0 - 0.05 * channel)
        sample[channel] = np.clip(gradient + 0.25 * checker.astype(np.float32), 0.0, 1.0)
    return sample


def save_png(path: Path, array: np.ndarray) -> None:
    from PIL import Image

    pixels = np.clip(np.asarray(array, dtype=np.float32), 0.0, 1.0)
    if pixels.ndim == 3:
        pixels = pixels.transpose(1, 2, 0)
    else:
        pixels = np.stack([pixels] * 3, axis=-1)
    Image.fromarray((pixels * 255 + 0.5).astype(np.uint8), mode="RGB").save(path)


def run_coreml(model, input_name: str, output_name: str, batch: np.ndarray) -> np.ndarray:
    prediction = model.predict({input_name: np.ascontiguousarray(batch, dtype=np.float32)})
    return np.asarray(prediction[output_name], dtype=np.float32)


# --------------------------------------------------------------------------
# 自检与 CI 报告
# --------------------------------------------------------------------------


def compare_outputs(reference: np.ndarray, candidate: np.ndarray) -> dict[str, float]:
    """逐像素比较 Core ML 输出与 numpy 参考。

    绝对误差只能当报告项：fp16 的舍入随层数累积，同样是「权重与激活都量化到
    fp16」，16 层的 animevideov3 最大偏差约 0.012，32 层的 general 系列到 0.05
    甚至 0.15，用固定上限判断会把正确的模型判死。判据改用 rmse 除以参考信号
    自身的标准差，与图像对比度无关：精度漂移在 0.05 以下，PixelShuffle 顺序写错
    或整体错位都在 0.85 以上。
    """
    if reference.shape != candidate.shape:
        raise SystemExit(
            f"Core ML output {candidate.shape} does not match reference {reference.shape}")
    reference64 = reference.astype(np.float64)
    error = candidate.astype(np.float64) - reference64
    diff = np.abs(error)
    rmse = float(np.sqrt(np.mean(error ** 2)))
    scale = float(reference64.std())
    return {
        "max_abs_diff": float(diff.max()),
        "mean_abs_diff": float(diff.mean()),
        "p999_abs_diff": float(np.percentile(diff, 99.9)),
        "rmse": rmse,
        "signal_std": scale,
        "rmse_ratio": rmse / scale if scale > 0 else math.inf,
    }


def self_test_failures(stats: dict[str, float], *, max_rmse_ratio: float,
                       max_abs_diff: float) -> list[str]:
    """相对判据是主判据；绝对上限默认关闭，需要时用 --max-abs-diff 打开。"""
    problems = []
    if stats["rmse_ratio"] > max_rmse_ratio:
        problems.append(
            f"rmse/signal_std = {stats['rmse_ratio']:.4f} > {max_rmse_ratio}"
            "（像是图错了：检查零填充、PReLU 斜率符号、PixelShuffle 顺序与整体错位）")
    if max_abs_diff > 0 and stats["max_abs_diff"] > max_abs_diff:
        problems.append(f"max |diff| = {stats['max_abs_diff']:.4f} > {max_abs_diff}")
    return problems


def escape_annotation(text: str) -> str:
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def annotate_error(message: str) -> None:
    """把失败原因写成 GitHub Actions annotation。

    私有仓库的 job 日志要 admin 权限才能下载，annotation 在运行页面上直接可见。
    """
    if not os.environ.get("GITHUB_ACTIONS"):
        return
    print(f"::error title=Real-ESRGAN → Core ML::{escape_annotation(message)}", flush=True)


def write_step_summary(lines: list[str]) -> None:
    """自检统计写进运行页面的 job summary；不是 Actions 时静默跳过。"""
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not path:
        return
    try:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write("\n".join(lines) + "\n")
    except OSError:
        pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pth", required=True, help="Real-ESRGAN SRVGGNetCompact checkpoint")
    parser.add_argument("--output-dir", default="build/realesrgan-coreml",
                        help="artifact directory")
    parser.add_argument("--name", default="", help="package name (default: the checkpoint stem)")
    parser.add_argument("--tile", type=int, default=256,
                        help="fixed square input tile (default: 256)")
    parser.add_argument("--precision", choices=("fp16", "fp32"), default="fp16")
    parser.add_argument("--minimum-ios", type=int, default=15)
    parser.add_argument("--num-feat", type=int, default=0,
                        help="override the inferred feature channels")
    parser.add_argument("--num-conv", type=int, default=0,
                        help="override the inferred convolution groups")
    parser.add_argument("--upscale", type=int, default=0,
                        help="override the inferred scale factor")
    parser.add_argument("--source-url", default="", help="upstream URL recorded in metadata")
    parser.add_argument("--max-rmse-ratio", type=float, default=0.15,
                        help="自检主判据：rmse 与参考信号标准差的比值上限（默认 0.15）")
    parser.add_argument("--max-abs-diff", type=float, default=0.0,
                        help="额外的逐像素绝对误差上限，0 表示只报告不判定")
    parser.add_argument("--check-weights", action="store_true",
                        help="only read the checkpoint and run the numpy reference; no Core ML")
    parser.add_argument("--overwrite", action="store_true")
    parser.add_argument("--dry-run", action="store_true",
                        help="build and type-check the MIL program without exporting")
    args = parser.parse_args(argv)

    if args.tile < 32 or args.tile % 16:
        raise SystemExit("--tile must be a multiple of 16 and at least 32")
    if args.max_rmse_ratio <= 0 and args.max_abs_diff <= 0:
        raise SystemExit("自检至少要留一个判据：--max-rmse-ratio 或 --max-abs-diff 需大于 0")

    pth_path = Path(args.pth).resolve()
    if not pth_path.is_file():
        raise SystemExit(f"checkpoint not found: {pth_path}")

    state = load_checkpoint(pth_path)
    num_feat, num_conv, upscale = infer_structure(state)
    num_feat = args.num_feat or num_feat
    num_conv = args.num_conv or num_conv
    upscale = args.upscale or upscale
    layers = collect_layers(state, num_feat, num_conv, upscale)
    name = args.name or pth_path.stem
    convs = sum(1 for item in layers if item[0] == "conv")
    slopes = len(layers) - convs
    parameters = sum(item[1].size + (0 if item[2] is None else item[2].size) for item in layers)
    print(f"checkpoint: {pth_path.name} ({pth_path.stat().st_size} bytes)")
    print(f"layers: {len(layers)} ({convs} conv, {slopes} prelu)")
    print(f"parameters: {parameters}")

    if args.check_weights:
        size = 32
        sample = make_sample(size, CHANNEL_COUNT)
        output = reference_forward(layers, sample)
        shuffled = pixel_shuffle(output, upscale)
        print(f"reference: {sample.shape} -> {output.shape} -> {shuffled.shape}")
        print(f"output range: {float(shuffled.min()):.6f} .. {float(shuffled.max()):.6f}")
        return 0

    ct = import_or_exit("coremltools")
    from coremltools.converters.mil import Builder as mb

    program = build_program(layers, tile=args.tile, channels=CHANNEL_COUNT,
                            upscale=upscale, ct=ct, mb=mb)
    main_function = program.functions["main"]
    print(f"MIL ops: {len(main_function.operations)}")
    for var in main_function.outputs:
        print(f"MIL output {var.name}: {var.shape}")

    if args.dry_run:
        print("dry run: MIL program built and type-checked; nothing exported")
        return 0

    if platform.system() != "Darwin":
        print("warning: exporting needs the macOS Core ML runtime; "
              "run the conversion in the convert-realesrgan-coreml workflow or on a Mac",
              file=sys.stderr)

    precision = ct.precision.FLOAT16 if args.precision == "fp16" else ct.precision.FLOAT32
    target = getattr(ct.target, f"iOS{args.minimum_ios}", None)
    if target is None:
        raise SystemExit(f"coremltools has no deployment target iOS{args.minimum_ios}")

    print(f"converting to mlprogram, {args.precision}, iOS {args.minimum_ios}+")
    mlmodel = ct.convert(program, convert_to="mlprogram", minimum_deployment_target=target,
                         compute_precision=precision)
    spec = mlmodel.get_spec()
    coreml_input = spec.description.input[0].name if spec.description.input else "image"
    coreml_output = spec.description.output[0].name if spec.description.output else "upscaled"

    out_dir = Path(args.output_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    package = out_dir / f"{name}_{args.precision}_tile{args.tile}.mlpackage"
    if package.exists():
        if not args.overwrite:
            raise SystemExit(f"{package} exists; pass --overwrite to replace it")
        shutil.rmtree(package)
    mlmodel.save(str(package))

    sample = make_sample(args.tile, CHANNEL_COUNT)
    batch = sample[None, ...]
    reference = pixel_shuffle(reference_forward(layers, sample), upscale)[None, ...]
    coreml_result = run_coreml(mlmodel, coreml_input, coreml_output, batch)
    if coreml_result.size != reference.size:
        raise SystemExit(
            f"Core ML output {coreml_result.shape} does not match reference {reference.shape}")
    coreml_result = coreml_result.reshape(reference.shape)
    stats = compare_outputs(reference, coreml_result)
    print("self-test |numpy - Core ML|: "
          f"rmse/std = {stats['rmse_ratio']:.4f}, mean = {stats['mean_abs_diff']:.6f}, "
          f"p99.9 = {stats['p999_abs_diff']:.6f}, max = {stats['max_abs_diff']:.6f}")

    # 比对图先落盘：自检不过时，这几张图是唯一能定位问题的东西。
    save_png(out_dir / "sample_input.png", sample)
    save_png(out_dir / "sample_reference_x4.png", reference[0])
    save_png(out_dir / "sample_coreml_x4.png", coreml_result[0])

    problems = self_test_failures(stats, max_rmse_ratio=args.max_rmse_ratio,
                                  max_abs_diff=args.max_abs_diff)
    write_step_summary([
        f"### {name} · {args.precision} · tile {args.tile}",
        "",
        "| 项 | 值 |",
        "|---|---|",
        f"| 结构 | {len(layers)} 层（{convs} conv / {slopes} PReLU），{parameters} 个参数 |",
        f"| rmse / 信号标准差 | {stats['rmse_ratio']:.4f}（上限 {args.max_rmse_ratio}） |",
        f"| 平均 / p99.9 / 最大绝对误差 | {stats['mean_abs_diff']:.6f} / "
        f"{stats['p999_abs_diff']:.6f} / {stats['max_abs_diff']:.6f} |",
        f"| 自检 | {'通过' if not problems else '失败'} |",
    ])
    if problems:
        raise SystemExit("self-test failed: " + "; ".join(problems))

    shutil.copy2(pth_path, out_dir / pth_path.name)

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
            "file": pth_path.name,
            "bytes": pth_path.stat().st_size,
            "sha256": sha256_file(pth_path),
            "license": "BSD-3-Clause (Real-ESRGAN)",
        },
        "model": {
            "name": name,
            "architecture": "SRVGGNetCompact",
            "num_feat": num_feat,
            "num_conv": num_conv,
            "channels": CHANNEL_COUNT,
            "scale": upscale,
            "input_shape": [1, CHANNEL_COUNT, args.tile, args.tile],
            "output_shape": [1, CHANNEL_COUNT, args.tile * upscale, args.tile * upscale],
            "tile": args.tile,
            "bridge": "MIL program rebuilt from the checkpoint weights",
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
            "numpy": np.__version__,
        },
        "self_test": {
            "rmse": stats["rmse"],
            "rmse_ratio": stats["rmse_ratio"],
            "signal_std": stats["signal_std"],
            "tolerance_rmse_ratio": args.max_rmse_ratio,
            "max_abs_diff": stats["max_abs_diff"],
            "mean_abs_diff": stats["mean_abs_diff"],
            "p999_abs_diff": stats["p999_abs_diff"],
            "tolerance_max_abs_diff": args.max_abs_diff,
            "reference": "numpy forward with the same weights",
            "sample": "synthetic gradient + checker tile",
        },
        "package_sha256": sha256_tree(package),
    }
    (out_dir / "metadata.json").write_text(
        json.dumps(metadata, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    checksum_lines = []
    for path in sorted(item for item in out_dir.rglob("*") if item.is_file()):
        if path.name == "checksums.sha256":
            continue
        checksum_lines.append(f"{sha256_file(path)}  {path.relative_to(out_dir).as_posix()}")
    (out_dir / "checksums.sha256").write_text(
        "\n".join(checksum_lines) + "\n", encoding="utf-8")

    print(f"package: {package}")
    print(f"metadata: {out_dir / 'metadata.json'}")
    print(f"checksums: {out_dir / 'checksums.sha256'}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit as error:
        if error.code not in (0, None):
            annotate_error(str(error.code))
        raise
    except BaseException as error:
        annotate_error("".join(traceback.format_exception_only(type(error), error)).strip())
        raise
