"""训练 90 格 x 15 类 的棋盘识别模型。

前置: python gen_synthetic.py --count 50000 --out dataset
运行: python train_grid.py --data dataset --epochs 15 --out xq_board.pt
"""
import argparse
import os

import numpy as np
import torch
import torch.nn as nn
from PIL import Image
from torch.utils.data import DataLoader, Dataset
from torchvision import models, transforms


class GridDataset(Dataset):
    def __init__(self, root):
        self.root = root
        self.files = sorted(os.listdir(os.path.join(root, "images")))
        raw = np.fromfile(os.path.join(root, "labels.bin"), dtype=np.uint8)
        self.labels = raw.reshape(-1, 90)
        if len(self.labels) != len(self.files):
            raise RuntimeError("labels.bin 与图片数量不一致")

    def __len__(self):
        return len(self.files)

    def __getitem__(self, idx):
        img = Image.open(os.path.join(self.root, "images", self.files[idx])).convert("RGB")
        x = transforms.ToTensor()(img)
        y = torch.from_numpy(self.labels[idx].astype(np.int64))
        return x, y


def build_model():
    model = models.mobilenet_v2(weights=None)
    model.classifier[1] = nn.Linear(model.classifier[1].in_features, 90 * 15)
    return model


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="dataset")
    ap.add_argument("--epochs", type=int, default=15)
    ap.add_argument("--batch", type=int, default=32)
    ap.add_argument("--lr", type=float, default=2e-4)
    ap.add_argument("--out", default="xq_board.pt")
    args = ap.parse_args()

    device = "cuda" if torch.cuda.is_available() else "mps" if torch.backends.mps.is_available() else "cpu"
    ds = GridDataset(args.data)
    dl = DataLoader(ds, batch_size=args.batch, shuffle=True, num_workers=4, drop_last=True)

    model = build_model().to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs)

    for epoch in range(args.epochs):
        model.train()
        total = 0.0
        correct = 0
        seen = 0
        for x, y in dl:
            x = x.to(device)
            y = y.to(device)
            logits = model(x).view(-1, 90, 15)
            loss = nn.functional.cross_entropy(logits.reshape(-1, 15), y.reshape(-1))
            opt.zero_grad()
            loss.backward()
            opt.step()

            total += loss.item()
            pred = logits.argmax(dim=2)
            correct += (pred == y).sum().item()
            seen += y.numel()
        sched.step()
        print(f"epoch {epoch + 1:02d}  loss {total / len(dl):.4f}  cell_acc {correct / seen:.4f}")

    torch.save(model.state_dict(), args.out)
    print("saved", args.out)


if __name__ == "__main__":
    main()
