"""Run from the project root with Node.js, NumPy and CPU PyTorch."""

import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import torch
from torch import nn


def load_samples():
    with tempfile.TemporaryDirectory() as folder:
        data = Path(folder) / "samples.f32"
        subprocess.run(["node", Path(__file__).with_name("sample.mjs"), data], check=True)
        rows = torch.from_numpy(np.fromfile(data, dtype=np.float32).reshape(-1, 39))
    return rows[:, :-1], rows[:, [-1]]


def fit(x, y):
    torch.manual_seed(111)
    torch.set_num_threads(3)
    mean, scale = x.mean(0), x.std(0) + .1
    x = (x - mean) / scale
    model = nn.Sequential(nn.Linear(38, 32), nn.ReLU(), nn.Linear(32, 16),
                          nn.ReLU(), nn.Linear(16, 1))
    optimizer = torch.optim.Adam(model.parameters(), lr=.011)
    for epoch in range(42):
        if epoch == 32:
            optimizer.param_groups[0]["lr"] = .002
        for batch in torch.randperm(len(x)).split(2048):
            loss = (model(x[batch]) - y[batch]).square().mean()
            optimizer.zero_grad()
            loss.backward()
            optimizer.step()
    w, b, z, u, out, bias = [v.detach().numpy() for v in model.parameters()]
    w = w / scale.numpy()
    b = b - w @ mean.numpy()
    return np.column_stack((w, b)).round(6), np.column_stack((z, u)), out[0], bias.item()


def vector(values):
    return json.dumps(values.astype(float).round(6).tolist(), separators=(",", ":"))


def layer(matrix):
    return "[\n" + ",\n".join("    " + vector(row) for row in matrix) + "\n]"


if __name__ == "__main__":
    first, second, output, bias = fit(*load_samples())
    source = (
        "// Geometry-only regression. Normalization is folded into the first layer.\n"
        "// Rebuild with tool/pressure/train.py.\n"
        f"export const first={layer(first)};\n"
        f"export const second={layer(second)};\n"
        f"export const output={vector(output)};\n"
        f"export const bias={bias};\n"
    )
    Path("policy/pressure_weights.mjs").write_text(source, encoding="utf-8")
