"""Resolve every database installer offered by the official download page."""
import json
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

API = "https://eco.dameng.com/eco-download-server/cpu/os/table"


def request(endpoint):
    result = subprocess.check_output([
        "curl", "--fail", "--silent", "--show-error", "--retry", "3",
        "--connect-timeout", "15", "--max-time", "60", f"{API}/{endpoint}",
    ])
    response = json.loads(result)
    if response.get("success") is not True:
        raise ValueError(f"Official API rejected {endpoint}: {response.get('message')}")
    return response["result"]


def packages():
    index = request("page/data")
    entries = []
    for key, versions in index.items():
        if not re.fullmatch(r"dm\d+Data", key, re.IGNORECASE):
            continue
        for group in versions if isinstance(versions, list) else [versions]:
            if not group["dataSelectInfos"]:
                raise ValueError(f"Empty CPU list: {key}")
            for cpu in group["dataSelectInfos"]:
                systems = cpu.get("osInfos")
                if not systems:
                    if group.get("type") != "DOCKER":
                        raise ValueError(f"Missing OS list: {cpu['cpuName']}")
                    # The Docker selector sends the CPU id in both fields.
                    systems = [{"id": cpu["cpuId"], "name": "Docker"}]
                for system in systems:
                    ids = [str(x) for x in (group["dbVersion"], cpu["cpuId"], system["id"])]
                    if not all(x.isdecimal() for x in ids):
                        raise ValueError(f"Invalid catalog ids: {ids}")
                    item = request("download/" + "/".join(ids))
                    if [str(item[k]) for k in ("dmVersion", "cpu", "os")] != ids:
                        raise ValueError(f"Unexpected package for {ids}")
                    path = item["url"]
                    if not path.startswith("/eco/") or ".." in path.split("/") or urlsplit(path).netloc:
                        raise ValueError(f"Unexpected download path: {path}")
                    entries.append(dict(version=group["dbVersionName"], platform=group.get("type", ""),
                                        cpu=cpu["cpuName"].strip(), os=system["name"].strip(),
                                        url="https://download.dameng.com" + path))
    if not {"DM7", "DM8"}.issubset({row["version"] for row in entries}):
        raise ValueError("Incomplete DM7/DM8 catalog")
    return sorted(entries, key=lambda row: (row["version"], row["platform"], row["cpu"], row["os"]))


if __name__ == "__main__":
    rows = packages()
    Path(sys.argv[1]).write_text(json.dumps(rows, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Resolved {len(rows)} official database package links")
