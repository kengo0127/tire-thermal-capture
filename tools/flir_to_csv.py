"""FLIR 放射 JPEG（アプリが保存する *_thermal.jpg）から画素ごとの温度(℃)を取り出す PC 用ツール。

FLIR SDK は使わず、JPEG の APP1 "FLIR" セグメントに埋め込まれた FFF データ
（RawData と CameraInfo の Planck 定数・放射率など）から温度を計算する。
形式は ExifTool の FLIR タグ解説などで公開されている情報に基づく。

使い方:
    pip install numpy pillow
    python tools/flir_to_csv.py <*_thermal.jpg またはフォルダ> [--png]

出力（入力と同じフォルダ）:
    <名前>_temp.csv  … 画素ごとの温度(℃)。行=画像の縦、列=横
    <名前>_temp.png  … --png 指定時、温度を色付けした画像（確認用）
"""
import argparse
import io
import math
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image


def extract_fff(jpeg: bytes) -> bytes:
    """JPEG の APP1 'FLIR\\0' セグメントを連結して FFF データを取り出す"""
    i, chunks = 2, []
    while i + 4 <= len(jpeg) and jpeg[i] == 0xFF:
        marker = jpeg[i + 1]
        if marker == 0xDA:  # 画像データ開始
            break
        length = struct.unpack(">H", jpeg[i + 2:i + 4])[0]
        seg = jpeg[i + 4:i + 2 + length]
        if marker == 0xE1 and seg.startswith(b"FLIR\x00"):
            chunks.append(seg[8:])  # 'FLIR\0' + 3バイトのヘッダを除く
        i += 2 + length
    if not chunks:
        raise ValueError("FLIR の温度データ(APP1)が見つかりません")
    return b"".join(chunks)


def read_records(fff: bytes) -> dict:
    if fff[:4] != b"FFF\x00":
        raise ValueError("FFF ヘッダではありません")
    dir_off, count = struct.unpack(">II", fff[24:32])
    recs = {}
    for k in range(count):
        e = fff[dir_off + k * 32: dir_off + k * 32 + 32]
        typ, _sub, _ver, _idx, off, length = struct.unpack(">HHIIII", e[:20])
        if typ:
            recs[typ] = fff[off:off + length]
    return recs


def byte_order(rec: bytes) -> str:
    # 先頭 2 バイトが 0x0002 のビッグ/リトルで判定
    return "<" if rec[0:2] == b"\x02\x00" else ">"


def parse_raw(rec: bytes) -> np.ndarray:
    bo = byte_order(rec)
    w, h = struct.unpack(bo + "HH", rec[2:6])
    data = rec[32:]
    if data[:4] == b"\x89PNG":
        arr = np.array(Image.open(io.BytesIO(data)), dtype=np.uint16)
        arr = arr.byteswap()  # FLIR の PNG は上位/下位バイトが入れ替わっている
    else:
        arr = np.frombuffer(data[: w * h * 2], dtype=bo + "u2").reshape(h, w)
    return arr.astype(np.float64)


def parse_camera_info(rec: bytes) -> dict:
    bo = byte_order(rec)
    f = lambda o: struct.unpack(bo + "f", rec[o:o + 4])[0]
    i32 = lambda o: struct.unpack(bo + "i", rec[o:o + 4])[0]
    return {
        "E": f(0x20), "dist": f(0x24), "refl_K": f(0x28), "atm_K": f(0x2C),
        "win_K": f(0x30), "win_tau": f(0x34), "RH": f(0x3C),
        "R1": f(0x58), "B": f(0x5C), "F": f(0x60),
        "A1": f(0x70), "A2": f(0x74), "B1": f(0x78), "B2": f(0x7C), "X": f(0x80),
        "O": i32(0x308), "R2": f(0x30C),
    }


def raw_to_celsius(raw: np.ndarray, c: dict) -> np.ndarray:
    R1, R2, B, F, O = c["R1"], c["R2"], c["B"], c["F"], c["O"]
    E = c["E"] if 0 < c["E"] <= 1 else 0.95
    planck = lambda tK: R1 / (R2 * (math.exp(B / tK) - F)) - O

    # 大気透過率（距離・湿度・気温から）
    t_atm_c = c["atm_K"] - 273.15
    h2o = c["RH"] * math.exp(1.5587 + 0.06939 * t_atm_c - 0.00027816 * t_atm_c ** 2
                              + 0.00000068455 * t_atm_c ** 3)
    d = max(c["dist"], 0.0)
    tau = (c["X"] * math.exp(-math.sqrt(d) * (c["A1"] + c["B1"] * math.sqrt(h2o)))
           + (1 - c["X"]) * math.exp(-math.sqrt(d) * (c["A2"] + c["B2"] * math.sqrt(h2o))))
    tau = min(max(tau, 1e-6), 1.0)

    raw_refl = planck(c["refl_K"])
    raw_atm = planck(c["atm_K"])
    raw_obj = raw / E / tau - (1 - E) / E * raw_refl - (1 - tau) / E / tau * raw_atm
    with np.errstate(invalid="ignore", divide="ignore"):
        t = B / np.log(R1 / (R2 * (raw_obj + O)) + F) - 273.15
    return t


def colorize(t: np.ndarray) -> Image.Image:
    """簡易アイアン配色（黒→紫→赤→黄→白）"""
    lo, hi = np.nanpercentile(t, 1), np.nanpercentile(t, 99)
    x = np.clip((t - lo) / max(hi - lo, 1e-6), 0, 1)
    stops = np.array([[0, 0, 0], [80, 0, 140], [200, 30, 60], [250, 130, 0], [255, 230, 80], [255, 255, 255]], float)
    pos = x * (len(stops) - 1)
    i0 = np.floor(pos).astype(int).clip(0, len(stops) - 2)
    frac = (pos - i0)[..., None]
    rgb = stops[i0] * (1 - frac) + stops[i0 + 1] * frac
    return Image.fromarray(rgb.astype(np.uint8))


def convert(path: Path, png: bool) -> None:
    recs = read_records(extract_fff(path.read_bytes()))
    if 1 not in recs or 32 not in recs:
        raise ValueError("RawData または CameraInfo がありません")
    cam = parse_camera_info(recs[32])
    t = raw_to_celsius(parse_raw(recs[1]), cam)

    out_csv = path.with_name(path.stem + "_temp.csv")
    np.savetxt(out_csv, t, fmt="%.2f", delimiter=",")
    print(f"{path.name}: {t.shape[1]}x{t.shape[0]}  最高 {np.nanmax(t):.2f}℃  最低 {np.nanmin(t):.2f}℃"
          f"  平均 {np.nanmean(t):.2f}℃  (放射率 {cam['E']:.2f}) → {out_csv.name}")
    if png:
        colorize(t).save(path.with_name(path.stem + "_temp.png"))


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("target", type=Path)
    ap.add_argument("--png", action="store_true", help="確認用の色付き PNG も出力")
    a = ap.parse_args()
    files = sorted(a.target.rglob("*_thermal.jpg")) if a.target.is_dir() else [a.target]
    if not files:
        sys.exit("*_thermal.jpg が見つかりません")
    for f in files:
        try:
            convert(f, a.png)
        except Exception as e:  # 1 枚失敗しても続ける
            print(f"{f.name}: 失敗 ({e})")


if __name__ == "__main__":
    main()
