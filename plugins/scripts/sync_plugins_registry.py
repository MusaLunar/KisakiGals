#!/usr/bin/env python3
"""
Packages self-contained Locale Emulator v2.0.0 plugin zip from upstream official release
and synchronizes plugins/index.json + per-plugin registry JSONs.
"""
import argparse
import datetime
import hashlib
import json
import os
import shutil
import urllib.request
import zipfile
from pathlib import Path

LE_UPSTREAM_URL = (
    "https://github.com/xupefei/Locale-Emulator/releases/download/"
    "v2.5.0.1/Locale.Emulator.2.5.0.1.zip"
)
LE_KEEP_RUNTIME = {
    "LEProc.exe",
    "LoaderDll.dll",
    "LocaleEmulator.dll",
    "LEVersion.xml",
}


def pack_locale_emulator(repo_root: Path, out_zip: Path, upstream_zip: Path | None = None):
    out_zip.parent.mkdir(parents=True, exist_ok=True)
    if upstream_zip is None or not upstream_zip.exists():
        tmp = out_zip.parent / "le_upstream.zip"
        req = urllib.request.Request(
            LE_UPSTREAM_URL, headers={"User-Agent": "KisakiGals-PluginBuilder/1.0"}
        )
        with urllib.request.urlopen(req, timeout=30) as resp:
            tmp.write_bytes(resp.read())
        upstream_zip = tmp

    plugin_dir = repo_root / "plugins" / "locale-emulator"
    with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as out:
        for rel in ["manifest.json", "main.js", "README.md", "runtime/LEConfig.xml"]:
            out.write(plugin_dir / rel, arcname=rel)
        with zipfile.ZipFile(upstream_zip, "r") as up:
            for name in sorted(LE_KEEP_RUNTIME):
                out.writestr(f"runtime/{name}", up.read(name))

    raw = out_zip.read_bytes()
    sha = hashlib.sha256(raw).hexdigest()
    meta = {"sizeBytes": len(raw), "sha256": sha}
    out_zip.with_suffix(".meta.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    print(f"Packed {out_zip} ({len(raw)} bytes, sha256={sha})", flush=True)
    return len(raw), sha


def sync_registry(
    repo_root: Path,
    repo_slug: str,
    release_tag: str,
    le_meta_path: Path,
    mp_meta_path: Path | None,
    sums_out: Path | None,
):
    today = datetime.date.today().isoformat()
    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    le_meta = json.loads(le_meta_path.read_text(encoding="utf-8"))
    mp_meta = (
        json.loads(mp_meta_path.read_text(encoding="utf-8"))
        if mp_meta_path and mp_meta_path.exists()
        else {"sizeBytes": 0, "sha256": ""}
    )

    if sums_out is not None:
        lines = [f"{le_meta['sha256']}  locale-emulator-2.0.0.zip"]
        if mp_meta.get("sha256"):
            lines.append(f"{mp_meta['sha256']}  magpie-upscaler-1.0.0.zip")
        sums_out.write_text("\n".join(lines) + "\n", encoding="utf-8")

    le_manifest = json.loads(
        (repo_root / "plugins" / "locale-emulator" / "manifest.json").read_text(encoding="utf-8")
    )
    le_entry = {
        **le_manifest,
        "downloadUrl": f"https://raw.githubusercontent.com/{repo_slug}/main/plugins/dist/locale-emulator-2.0.0.zip",
        "sha256": le_meta["sha256"],
        "sizeBytes": le_meta["sizeBytes"],
        "verified": True,
        "updatedAt": today,
        "changelog": "内置 Locale Emulator v2.5.0.1 精简核心与日/繁/韩三套区域配置，下载即用无需外部安装",
    }

    mp_manifest = json.loads(
        (repo_root / "plugins" / "magpie-upscaler" / "manifest.json").read_text(encoding="utf-8")
    )
    mp_entry = {
        **mp_manifest,
        "downloadUrl": f"https://github.com/{repo_slug}/releases/download/{release_tag}/magpie-upscaler-1.0.0.zip",
        **({"sha256": mp_meta["sha256"]} if mp_meta.get("sha256") else {}),
        **({"sizeBytes": mp_meta["sizeBytes"]} if mp_meta.get("sizeBytes") else {}),
        "verified": True,
        "updatedAt": today,
        "changelog": "首发基于 Blinue/Magpie Magpie.Core v0.13.0 的纯无头超分引擎，内置 19 套 Galgame 分档超分预设与全套官方着色器",
    }

    (repo_root / "plugins" / "locale-emulator.json").write_text(
        json.dumps(le_entry, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (repo_root / "plugins" / "magpie-upscaler.json").write_text(
        json.dumps(mp_entry, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    index_obj = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "plugins": [le_entry, mp_entry],
    }
    (repo_root / "plugins" / "index.json").write_text(
        json.dumps(index_obj, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print("Synced plugins/index.json, locale-emulator.json, magpie-upscaler.json", flush=True)


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_le = sub.add_parser("pack-le")
    p_le.add_argument("--repo-root", default=".")
    p_le.add_argument("--out-zip", required=True)
    p_le.add_argument("--upstream-zip", default="")

    p_sync = sub.add_parser("sync")
    p_sync.add_argument("--repo-root", default=".")
    p_sync.add_argument("--repo", default="MusaLunar/KisakiGals")
    p_sync.add_argument("--release-tag", default="plugins-v1")
    p_sync.add_argument("--le-meta", required=True)
    p_sync.add_argument("--mp-meta", default="")
    p_sync.add_argument("--sums-out", default="")
    p_sync.add_argument("--copy-le-zip", default="")

    args = ap.parse_args()
    repo_root = Path(args.repo_root).resolve()

    if args.cmd == "pack-le":
        up = Path(args.upstream_zip) if args.upstream_zip else None
        pack_locale_emulator(repo_root, Path(args.out_zip).resolve(), up)
    elif args.cmd == "sync":
        if args.copy_le_zip:
            dst = repo_root / "plugins" / "dist" / "locale-emulator-2.0.0.zip"
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(args.copy_le_zip, dst)
        sync_registry(
            repo_root=repo_root,
            repo_slug=args.repo,
            release_tag=args.release_tag,
            le_meta_path=Path(args.le_meta).resolve(),
            mp_meta_path=Path(args.mp_meta).resolve() if args.mp_meta else None,
            sums_out=Path(args.sums_out).resolve() if args.sums_out else None,
        )


if __name__ == "__main__":
    main()
