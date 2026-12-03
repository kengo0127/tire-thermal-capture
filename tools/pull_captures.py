"""iPhone の TireThermal アプリの撮影データ（Documents/captures）を PC にコピーする。

USB 接続・ローカルのみ（ネットには送らない）。Windows では iTunes（Apple Mobile Device Support）が必要。
PC 専用の補助ツールで、アプリ本体には含まれない（pymobiledevice3 は GPL-3.0 のため、アプリや FLIR SDK とは組み合わせないこと）。

使い方:
    pip install pymobiledevice3
    python tools/pull_captures.py <コピー先フォルダ>
"""
import asyncio
import sys
from pathlib import Path

from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService
from pymobiledevice3.services.installation_proxy import InstallationProxyService

DEST = Path(sys.argv[1])


async def main():
    ld = await create_using_usbmux()
    apps = await InstallationProxyService(lockdown=ld).get_apps(application_type="User")
    bids = [b for b, i in apps.items() if i.get("CFBundleExecutable") == "TireThermal"]
    print("apps:", bids)
    if not bids:
        return
    ha = await HouseArrestService.create(lockdown=ld, bundle_id=bids[0], documents_only=True) \
        if hasattr(HouseArrestService, "create") else HouseArrestService(lockdown=ld, bundle_id=bids[0], documents_only=True)
    DEST.mkdir(parents=True, exist_ok=True)
    res = ha.pull("/Documents/captures", str(DEST))
    if asyncio.iscoroutine(res):
        await res
    print("pulled to", DEST)


asyncio.run(main())
