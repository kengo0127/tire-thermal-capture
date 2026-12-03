"""CI 成果物（パスワード付き TireThermal.7z）を展開する。パスワードは入力時に画面に表示されない。

7-Zip が Windows のスマートアプリコントロールで動かない環境向けの代替。
使い方:
    pip install py7zr
    python tools/unzip_ipa_7z.py <TireThermal.7z> [展開先フォルダ名（既定: SDK入り）]
"""
import getpass
import sys
from pathlib import Path

import py7zr

src = Path(sys.argv[1])
out = src.parent / (sys.argv[2] if len(sys.argv) > 2 else "SDK入り")
out.mkdir(exist_ok=True)

for attempt in range(3):
    pw = getpass.getpass("IPA_PASSWORD を入力して Enter（入力文字は表示されません）: ")
    try:
        with py7zr.SevenZipFile(src, mode="r", password=pw) as z:
            z.extractall(path=out)
        print("\n展開しました:", out)
        for f in out.rglob("*.ipa"):
            print(" ", f, f.stat().st_size, "bytes")
        break
    except Exception as e:
        print("失敗しました（パスワード違いの可能性）:", type(e).__name__)
else:
    print("3回失敗したので終了します")

input("\nEnter でこのウィンドウを閉じます")
