"""把训练好的模型导出为 CoreML。

运行: python export_coreml.py --weights xq_board.pt --out XQBoard.mlpackage
"""
import argparse

import coremltools as ct
import torch

from train_grid import build_model


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--weights", default="xq_board.pt")
    ap.add_argument("--out", default="XQBoard.mlpackage")
    args = ap.parse_args()

    model = build_model()
    model.load_state_dict(torch.load(args.weights, map_location="cpu"))
    model.eval()

    example = torch.rand(1, 3, 540, 480)
    traced = torch.jit.trace(model, example)

    mlmodel = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=example.shape, scale=1 / 255.0)],
        outputs=[ct.TensorType(name="grid")],
        minimum_deployment_target=ct.target.iOS16,
        convert_to="mlprogram",
    )
    mlmodel.save(args.out)
    print("saved", args.out)


if __name__ == "__main__":
    main()
