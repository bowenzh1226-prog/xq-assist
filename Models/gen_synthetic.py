"""生成中国象棋棋盘合成数据：图片 + 90 格标签。

用法:
    python gen_synthetic.py --count 50000 --out dataset

输出:
    dataset/images/*.jpg      480x540 RGB
    dataset/labels.bin        每张图 90 个 uint8 标签

标签编码: 0=空, 1..7=红方(帅仕相马车炮兵), 8..14=黑方(将士象马车炮卒)
"""
import argparse
import os
import random

import numpy as np
from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont

W, H = 480, 540
MARGIN = 40
DX = (W - 2 * MARGIN) / 8.0
DY = (H - 2 * MARGIN) / 9.0

NAMES = {
    "red": ["帅", "仕", "相", "马", "车", "炮", "兵"],
    "black": ["将", "士", "象", "马", "车", "炮", "卒"],
}

FONT_CANDIDATES = [
    "/System/Library/Fonts/STHeiti Medium.ttc",
    "/System/Library/Fonts/PingFang.ttc",
    "C:/Windows/Fonts/simhei.ttf",
    "C:/Windows/Fonts/simsun.ttc",
    "C:/Windows/Fonts/kaiti.ttf",
    "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
]


def pick_font(size):
    for path in FONT_CANDIDATES:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size)
            except OSError:
                continue
    return ImageFont.load_default()


def random_board():
    board = [[None] * 9 for _ in range(10)]
    board[9][4] = ("red", 0)
    board[0][4] = ("black", 0)

    plan = [
        ("red", list(range(4, 10))),
        ("black", list(range(0, 6))),
    ]
    for side, rows in plan:
        for kind, count in [(1, 2), (2, 2), (3, 2), (4, 2), (5, 2), (6, 5)]:
            placed = 0
            guard = 0
            while placed < count and guard < 200:
                guard += 1
                r = random.choice(rows)
                c = random.randint(0, 8)
                if board[r][c] is not None:
                    continue
                board[r][c] = (side, kind)
                placed += 1
    return board


def draw_base(font):
    img = Image.new("RGB", (W, H), (222, 184, 135))
    d = ImageDraw.Draw(img)
    line = (60, 40, 20)

    for i in range(9):
        x = MARGIN + i * DX
        d.line([(x, MARGIN), (x, H - MARGIN)], fill=line, width=2)

    d.rectangle([MARGIN - 2, MARGIN + 4 * DY, W - MARGIN + 2, MARGIN + 5 * DY],
                fill=(222, 184, 135))

    for j in range(10):
        y = MARGIN + j * DY
        d.line([(MARGIN, y), (W - MARGIN, y)], fill=line, width=2)

    d.line([(MARGIN + 3 * DX, MARGIN), (MARGIN + 5 * DX, MARGIN + 2 * DY)], fill=line, width=2)
    d.line([(MARGIN + 5 * DX, MARGIN), (MARGIN + 3 * DX, MARGIN + 2 * DY)], fill=line, width=2)
    d.line([(MARGIN + 3 * DX, MARGIN + 7 * DY), (MARGIN + 5 * DX, MARGIN + 9 * DY)], fill=line, width=2)
    d.line([(MARGIN + 5 * DX, MARGIN + 7 * DY), (MARGIN + 3 * DX, MARGIN + 9 * DY)], fill=line, width=2)

    return img


def draw_pieces(img, board, font):
    d = ImageDraw.Draw(img)
    for r in range(10):
        for c in range(9):
            cell = board[r][c]
            if cell is None:
                continue
            side, kind = cell
            x = MARGIN + c * DX
            y = MARGIN + r * DY
            radius = DX * 0.42
            ink = (175, 30, 30) if side == "red" else (25, 25, 25)
            d.ellipse([x - radius, y - radius, x + radius, y + radius],
                      fill=(238, 210, 165), outline=ink, width=3)
            text = NAMES[side][kind]
            box = d.textbbox((0, 0), text, font=font)
            tw = box[2] - box[0]
            th = box[3] - box[1]
            d.text((x - tw / 2 - box[0], y - th / 2 - box[1]), text, font=font, fill=ink)
    return img


def find_coeffs(dst, src):
    matrix = []
    for (x, y), (u, v) in zip(dst, src):
        matrix.append([x, y, 1, 0, 0, 0, -u * x, -u * y])
        matrix.append([0, 0, 0, x, y, 1, -v * x, -v * y])
    a = np.matrix(matrix, dtype=float)
    b = np.array(src).reshape(8)
    res = np.dot(np.linalg.inv(a.T * a) * a.T, b)
    return np.array(res).reshape(8)


def random_perspective(img):
    jitter = 7
    src = [(0, 0), (W, 0), (0, H), (W, H)]
    dst = [
        (random.randint(0, jitter), random.randint(0, jitter)),
        (W - random.randint(0, jitter), random.randint(0, jitter)),
        (random.randint(0, jitter), H - random.randint(0, jitter)),
        (W - random.randint(0, jitter), H - random.randint(0, jitter)),
    ]
    coeffs = find_coeffs(dst, src)
    return img.transform((W, H), Image.PERSPECTIVE, coeffs, Image.BICUBIC,
                         fillcolor=(222, 184, 135))


def degrade(img):
    img = ImageEnhance.Brightness(img).enhance(random.uniform(0.72, 1.18))
    img = ImageEnhance.Contrast(img).enhance(random.uniform(0.85, 1.25))
    if random.random() < 0.6:
        img = img.filter(ImageFilter.GaussianBlur(random.uniform(0.2, 1.4)))
    arr = np.asarray(img).astype(np.int16)
    arr += np.random.randint(-9, 9, arr.shape, dtype=np.int16)
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))


def label_grid(board):
    labels = np.zeros(90, dtype=np.uint8)
    for r in range(10):
        for c in range(9):
            cell = board[r][c]
            if cell is None:
                continue
            side, kind = cell
            idx = kind + (0 if side == "red" else 7)
            labels[r * 9 + c] = idx + 1
    return labels


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--count", type=int, default=20000)
    ap.add_argument("--out", default="dataset")
    ap.add_argument("--seed", type=int, default=7)
    args = ap.parse_args()

    random.seed(args.seed)
    np.random.seed(args.seed)

    os.makedirs(os.path.join(args.out, "images"), exist_ok=True)
    label_path = os.path.join(args.out, "labels.bin")
    with open(label_path, "wb") as f:
        f.truncate(0)

    font = pick_font(28)
    for i in range(args.count):
        board = random_board()
        img = draw_base(font)
        img = draw_pieces(img, board, font)
        img = random_perspective(img)
        img = degrade(img)
        img.save(os.path.join(args.out, "images", f"{i:06d}.jpg"), quality=88)
        with open(label_path, "ab") as f:
            label_grid(board).tofile(f)

        if (i + 1) % 500 == 0:
            print(f"{i + 1}/{args.count}")


if __name__ == "__main__":
    main()
