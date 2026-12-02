"""project.yml に Vendor/*.xcframework（FLIR SDK）の依存を差し込んで project.generated.yml を作る。

SDK が無い場合は依存なし（FLIR 部分はスタブでビルドされ、iPhone カメラのみで動作確認できる）。
"""
from pathlib import Path

root = Path(__file__).resolve().parent.parent
src = (root / "project.yml").read_text(encoding="utf-8")

frameworks = sorted(p.name for p in (root / "Vendor").glob("*.xcframework"))
marker = "dependencies: [] # SDK_DEPENDENCIES"
if frameworks:
    lines = ["dependencies:"]
    for fw in frameworks:
        lines.append(f"      - framework: Vendor/{fw}")
        lines.append("        embed: true")
    replacement = "\n".join(lines)
else:
    replacement = "dependencies: []"

assert marker in src, "marker not found in project.yml"
out = src.replace(marker, replacement)
(root / "project.generated.yml").write_text(out, encoding="utf-8")
print("frameworks:", frameworks or "(none - FLIR stub build)")
