"""YOLOE に "tire" / "wheel" のテキストプロンプトを焼き込んで Core ML に書き出す。

学習・アノテーション不要。クラスを変えたい場合は --classes を変更する。
使い方: python scripts/export_yoloe.py --classes tire,wheel
出力:   models/yoloe_tire.mlpackage
"""
import argparse
import shutil
from pathlib import Path

from ultralytics import YOLOE

p = argparse.ArgumentParser()
p.add_argument("--weights", default="yoloe-11s-seg.pt")
p.add_argument("--classes", default="tire,wheel")
p.add_argument("--imgsz", type=int, default=640)
args = p.parse_args()

names = [c.strip() for c in args.classes.split(",") if c.strip()]
model = YOLOE(args.weights)
model.set_classes(names, model.get_text_pe(names))  # プロンプトを重みに焼き込む

exported = Path(model.export(format="coreml", imgsz=args.imgsz, half=True, nms=False))

out = Path(__file__).resolve().parent.parent / "models" / "yoloe_tire.mlpackage"
out.parent.mkdir(exist_ok=True)
if out.exists():
    shutil.rmtree(out)
shutil.move(str(exported), out)
print("exported:", out, "classes:", names)
