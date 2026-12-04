"""Resolve the native DM8 installers offered by the official download page."""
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


def os_release_target(path, os_name):
    # Use the package build tag, including service packs omitted by some UI labels.
    match = re.search(r"_(rh|centos|ubuntu|kylin|uos|debian|openeuler)([0-9.]+)(?:_(sp[0-9]+))?_64\.(?:zip|iso)$",
                      path, re.IGNORECASE)
    if not match:
        label = os_name.casefold().replace("统信 ", "").replace("麒麟", "kylin").replace(" ", "")
        match = re.fullmatch(r"(rhel|centos|ubuntu|kylin|uos|debian|openeuler)([0-9.]+)(sp[0-9]+)?", label)
        if not match:
            return None
    distro, version, sp = match.groups()
    distro = distro.lower()
    return dict(id="rhel" if distro == "rh" else distro, version_id=version,
                service_pack=sp.lower() if sp else "")


def packages():
    index = request("page/data")
    entries = []
    groups = index["dm8Data"]
    for group in groups if isinstance(groups, list) else [groups]:
        if group["type"].strip().upper() == "DOCKER":
            continue
        if group["dbVersionName"] != "DM8":
            raise ValueError(f"Unexpected DM8 version: {group['dbVersionName']}")
        if not group["dataSelectInfos"]:
            raise ValueError(f"Empty CPU list: {group['type']}")
        for cpu in group["dataSelectInfos"]:
            systems = cpu.get("osInfos")
            if not systems:
                raise ValueError(f"Missing OS list: {cpu['cpuName']}")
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
                                    os_release=os_release_target(path, system["name"]),
                                    url="https://download.dameng.com" + path))
    if not entries:
        raise ValueError("Empty native DM8 catalog")
    return sorted(entries, key=lambda row: (row["version"], row["platform"], row["cpu"], row["os"]))


if __name__ == "__main__":
    rows = packages()
    Path(sys.argv[1]).write_text(json.dumps(rows, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Resolved {len(rows)} official database package links")
