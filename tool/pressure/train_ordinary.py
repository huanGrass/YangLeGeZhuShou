"""Fit the ordinary first-board geometry regressor with Node.js and PyTorch."""

import argparse
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import torch
from torch import nn

from train import layer, vector


def fit(rows):
    seed = 17132
    torch.manual_seed(seed)
    torch.set_num_threads(1)
    torch.set_float32_matmul_precision("highest")
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    x = torch.tensor(rows[:, :62], device=device)
    y = torch.tensor(rows[:, 62:63], device=device)
    weights = np.where(rows[:, 63:] > 0, .68, 1.32).astype("f")
    w = torch.tensor(weights, device=device)
    model = nn.Sequential(nn.Linear(62, 48), nn.ReLU(), nn.Linear(48, 24),
                          nn.ReLU(), nn.Linear(24, 1)).to(device)
    optimizer = torch.optim.AdamW(model.parameters(), lr=.005, weight_decay=.002,
                                  fused=device.type == "cuda")
    mean, scale = x.mean(0), x.std(0) + .15
    x = (x - mean) / scale
    y = (y - 9) / 8
    print(f"{len(x)} samples on {device}", flush=True)
    for epoch in range(50):
        if epoch in (34, 44):
            optimizer.param_groups[0]["lr"] *= .25
        for batch in torch.randperm(len(x), device=device).split(8192):
            error = model(x[batch]) - y[batch]
            loss = torch.mean(w[batch] * torch.sqrt(.08 + error.square()))
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            optimizer.step()
    a, b, c, d, e, f = [v.detach().cpu().numpy().astype(float) for v in model.parameters()]
    a /= scale.cpu().numpy()
    b -= a @ mean.cpu().numpy()
    return np.column_stack((a, b)), np.column_stack((c, d)), 8 * e[0], 8 * f[0].item() + 9


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("layouts", nargs="+", type=Path)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    if args.out.exists():
        parser.error("Output already exists")
    with tempfile.TemporaryDirectory() as folder:
        samples = Path(folder) / "ordinary.f32"
        subprocess.run(["node", Path(__file__).with_name("sample.mjs"),
                        samples, *args.layouts], check=True)
        rows = np.fromfile(samples, dtype="f").reshape(-1, 64)
    if len(rows) < 2 or not np.isfinite(rows).all():
        parser.error("Insufficient or invalid geometry samples")
    first, second, output, bias = fit(rows)
    source = (
        "// Ordinary first-board geometry only. Normalization is folded into the first layer.\n"
        "// Rebuild with tool/pressure/train_ordinary.py.\n"
        f"export const first={layer(first)};\n"
        f"export const second={layer(second)};\n"
        f"export const output={vector(output)};\n"
        f"export const bias={bias};\n"
    )
    with args.out.open("x", encoding="utf-8", newline="\n") as out:
        out.write(source)
