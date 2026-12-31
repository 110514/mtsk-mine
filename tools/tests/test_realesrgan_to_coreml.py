"""Exercise the Real-ESRGAN converter's numpy side; no Core ML needed."""
from pathlib import Path
import os
import sys
import tempfile
import unittest

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

try:
    import numpy as np
except ModuleNotFoundError:  # numpy 只在转换环境里必装，协作检查不强求
    np = None

if np is not None:
    import realesrgan_to_coreml as converter
else:
    converter = None


def make_state(num_feat: int = 4, num_conv: int = 2, upscale: int = 2):
    """按 SRVGGNetCompact 的 body 编号造一组形状合法的最小权重。

    上游是卷积、激活逐个 append：body.0 是输入卷积，body.1 是它的激活，
    之后每组「卷积 + 激活」占两个连续编号，最后再补一个尾部卷积。所以带权键
    总数是 2*num_conv+3，且 PReLU 只有 .weight、没有 .bias。
    """
    state = {
        "body.0.weight": np.zeros((num_feat, 3, 3, 3), dtype=np.float32),
        "body.0.bias": np.zeros(num_feat, dtype=np.float32),
    }
    for index in range(num_conv):
        state[f"body.{2 * index + 1}.weight"] = np.zeros(num_feat, dtype=np.float32)
        state[f"body.{2 * index + 2}.weight"] = np.zeros(
            (num_feat, num_feat, 3, 3), dtype=np.float32)
        state[f"body.{2 * index + 2}.bias"] = np.zeros(num_feat, dtype=np.float32)
    state[f"body.{2 * num_conv + 1}.weight"] = np.zeros(num_feat, dtype=np.float32)
    tail = 2 * num_conv + 2
    out_channels = 3 * upscale * upscale
    state[f"body.{tail}.weight"] = np.zeros((out_channels, num_feat, 3, 3), dtype=np.float32)
    state[f"body.{tail}.bias"] = np.zeros(out_channels, dtype=np.float32)
    return state


@unittest.skipIf(np is None, "需要 numpy")
class StructureTests(unittest.TestCase):
    def test_infers_layer_counts_from_the_weights(self):
        state = make_state(num_feat=8, num_conv=3, upscale=4)
        self.assertEqual(converter.infer_structure(state), (8, 3, 4))

    def test_rejects_a_scale_that_is_not_a_square(self):
        state = make_state(num_feat=8, num_conv=3, upscale=2)
        # 18 个输出通道 = 3 * 6，6 不是平方数。
        state["body.8.weight"] = np.zeros((18, 8, 3, 3), dtype=np.float32)
        with self.assertRaises(SystemExit):
            converter.infer_structure(state)

    def test_collects_layers_in_body_order(self):
        state = make_state(num_conv=2)
        layers = converter.collect_layers(state, 4, 2, 2)
        self.assertEqual([kind for kind, _, _ in layers],
                         ["conv", "prelu", "conv", "prelu", "conv", "prelu", "conv"])
        self.assertIsNone(layers[1][2], "PReLU 没有 bias")
        self.assertEqual(layers[-1][1].shape[0], 12, "尾部卷积输出 3 * 2² 个通道")

    def test_keeps_the_activation_before_the_upsampling_conv(self):
        # 漏掉 body.5（最后一组卷积的激活）时，numpy 参考与 MIL 图一起少一层
        # 非线性，自检发现不了，只能靠层序断言。
        state = make_state(num_conv=2)
        layers = converter.collect_layers(state, 4, 2, 2)
        self.assertEqual(layers[-2][0], "prelu")
        self.assertIs(layers[-2][1], state["body.5.weight"])

    def test_rejects_tensors_the_layer_order_would_skip(self):
        state = make_state(num_conv=2)
        state["body.7.weight"] = np.zeros((4, 4, 3, 3), dtype=np.float32)
        with self.assertRaises(SystemExit) as caught:
            converter.collect_layers(state, 4, 2, 2)
        self.assertIn("body.7.weight", str(caught.exception))

    def test_a_missing_tensor_names_itself(self):
        state = make_state()
        del state["body.2.bias"]
        with self.assertRaises(SystemExit) as caught:
            converter.collect_layers(state, 4, 2, 2)
        self.assertIn("body.2.bias", str(caught.exception))


@unittest.skipIf(np is None, "需要 numpy")
class PixelShuffleTests(unittest.TestCase):
    def test_matches_the_depth_to_space_order(self):
        source = np.arange(16, dtype=np.float32).reshape(4, 2, 2)
        out = converter.pixel_shuffle(source, 2)
        self.assertEqual(out.shape, (1, 4, 4))
        self.assertEqual(float(out[0, 0, 0]), float(source[0, 0, 0]))
        self.assertEqual(float(out[0, 0, 1]), float(source[1, 0, 0]))
        self.assertEqual(float(out[0, 1, 0]), float(source[2, 0, 0]))
        self.assertEqual(float(out[0, 1, 1]), float(source[3, 0, 0]))

    def test_keeps_channel_planes_apart(self):
        source = np.zeros((12, 2, 2), dtype=np.float32)
        source[:4] = 1.0
        source[4:8] = 2.0
        source[8:] = 3.0
        out = converter.pixel_shuffle(source, 2)
        self.assertEqual(out.shape, (3, 4, 4))
        for channel, value in enumerate((1.0, 2.0, 3.0)):
            self.assertTrue(bool(np.all(out[channel] == value)))


@unittest.skipIf(np is None, "需要 numpy")
class SelfTestTests(unittest.TestCase):
    def setUp(self):
        self.reference = np.random.default_rng(20240101).random(
            (1, 3, 32, 32), dtype=np.float32)

    def test_fp16_rounding_passes(self):
        drifted = np.asarray(self.reference, dtype=np.float16).astype(np.float32)
        stats = converter.compare_outputs(self.reference, drifted)
        self.assertEqual(converter.self_test_failures(
            stats, max_rmse_ratio=0.15, max_abs_diff=0.0), [])

    def test_a_one_pixel_shift_fails(self):
        shifted = np.roll(self.reference, 1, axis=3)
        stats = converter.compare_outputs(self.reference, shifted)
        self.assertGreater(stats["rmse_ratio"], 0.5)
        self.assertEqual(len(converter.self_test_failures(
            stats, max_rmse_ratio=0.15, max_abs_diff=0.0)), 1)

    def test_the_measured_drift_of_a_deep_checkpoint_passes(self):
        # 32 层的 general 系列在 fp16 下 max |diff| 能到 0.15 量级，旧脚本用固定
        # 0.05 上限，把权重和结构都正确的模型判成失败。这里把这个量级钉住：
        # 相对判据放行，固定绝对上限拦下。
        deep = np.asarray(self.reference, dtype=np.float16).astype(np.float32)
        deep[0, :, 0, :] += np.float32(0.145)
        stats = converter.compare_outputs(self.reference, deep)
        self.assertGreater(stats["max_abs_diff"], 0.05)
        self.assertLess(stats["rmse_ratio"], 0.15)
        self.assertEqual(converter.self_test_failures(
            stats, max_rmse_ratio=0.15, max_abs_diff=0.0), [])
        self.assertTrue(converter.self_test_failures(
            stats, max_rmse_ratio=0.15, max_abs_diff=0.05))

    def test_a_swapped_channel_plane_fails(self):
        swapped = self.reference[:, [1, 0, 2], :, :]
        stats = converter.compare_outputs(self.reference, swapped)
        self.assertTrue(converter.self_test_failures(
            stats, max_rmse_ratio=0.15, max_abs_diff=0.0))

    def test_a_shape_change_is_rejected(self):
        with self.assertRaises(SystemExit):
            converter.compare_outputs(self.reference, self.reference[:, :, :16, :])

    def test_the_absolute_limit_is_opt_in(self):
        biased = self.reference + np.float32(0.001)
        stats = converter.compare_outputs(self.reference, biased)
        self.assertEqual(converter.self_test_failures(
            stats, max_rmse_ratio=0.15, max_abs_diff=0.0), [])
        self.assertTrue(converter.self_test_failures(
            stats, max_rmse_ratio=0.15, max_abs_diff=0.0005))


@unittest.skipIf(np is None, "需要 numpy")
class ReportingTests(unittest.TestCase):
    def test_escapes_the_characters_github_treats_as_commands(self):
        text = "a" + chr(10) + "b%c" + chr(13) + "d"
        self.assertEqual(converter.escape_annotation(text), "a%0Ab%25c%0Dd")

    def test_appends_to_the_step_summary_when_asked(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "summary.md"
            previous = os.environ.get("GITHUB_STEP_SUMMARY")
            os.environ["GITHUB_STEP_SUMMARY"] = str(path)
            try:
                converter.write_step_summary(["### a"])
            finally:
                if previous is None:
                    os.environ.pop("GITHUB_STEP_SUMMARY", None)
                else:
                    os.environ["GITHUB_STEP_SUMMARY"] = previous
            self.assertEqual(path.read_text(encoding="utf-8"), "### a" + chr(10))


if __name__ == "__main__":
    unittest.main()
