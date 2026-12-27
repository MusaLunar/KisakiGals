#!/usr/bin/env python3
"""
Builds KisakiGals headless MagpieCoreHost.exe against upstream Blinue/Magpie v0.13.0
and packages magpie-upscaler-1.0.0.zip cleanly (zero WinUI UI / zero tray icon).
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path


def run(cmd, cwd=None):
    print(f">>> {cmd}", flush=True)
    res = subprocess.run(cmd, cwd=cwd, shell=isinstance(cmd, str))
    if res.returncode != 0:
        raise RuntimeError(f"Command failed ({res.returncode}): {cmd}")


def find_msbuild() -> str:
    pf86 = os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")
    vswhere = os.path.join(pf86, "Microsoft Visual Studio", "Installer", "vswhere.exe")
    if not os.path.exists(vswhere):
        raise RuntimeError(f"vswhere.exe not found at {vswhere}")
    out = subprocess.check_output(
        f'"{vswhere}" -latest -requires Microsoft.Component.MSBuild -find MSBuild\\**\\Bin\\MSBuild.exe',
        text=True,
    )
    lines = [l.strip() for l in out.splitlines() if l.strip()]
    if not lines:
        raise RuntimeError("MSBuild.exe not found via vswhere")
    return lines[0]


def patch_localization_service(magpie_root: Path):
    """Ensure Magpie.Core never crashes without WinUI resources.pri in headless mode."""
    target = magpie_root / "src" / "Magpie.Core" / "LocalizationService.cpp"
    text = target.read_text(encoding="utf-8")
    old = """winrt::hstring LocalizationService::GetLocalizedString(std::wstring_view resName) const noexcept {
\tassert(_language);

\tstatic const wchar_t* APP_RESOURCE_MAP_ID = L"Magpie/Resources";
\t// 不确定 ResourceLoader 是否线程安全，为每个线程创建独立的实例
\tthread_local static winrt::ResourceLoader resourceLoader =
\t\t// NOLINTNEXTLINE(clang-analyzer-core.CallAndMessage)
\t\twinrt::ResourceLoader::GetForViewIndependentUse(APP_RESOURCE_MAP_ID);
\treturn resourceLoader.GetString(resName);
}"""
    new = """winrt::hstring LocalizationService::GetLocalizedString(std::wstring_view resName) const noexcept {
\ttry {
\t\tif (!_language) {
\t\t\treturn winrt::hstring(resName);
\t\t}
\t\tstatic const wchar_t* APP_RESOURCE_MAP_ID = L"Magpie/Resources";
\t\tthread_local static winrt::ResourceLoader resourceLoader = []() noexcept -> winrt::ResourceLoader {
\t\t\ttry {
\t\t\t\treturn winrt::ResourceLoader::GetForViewIndependentUse(APP_RESOURCE_MAP_ID);
\t\t\t} catch (...) {
\t\t\t\treturn nullptr;
\t\t\t}
\t\t}();
\t\tif (!resourceLoader) {
\t\t\treturn winrt::hstring(resName);
\t\t}
\t\twinrt::hstring val = resourceLoader.GetString(resName);
\t\treturn val.empty() ? winrt::hstring(resName) : val;
\t} catch (...) {
\t\treturn winrt::hstring(resName);
\t}
}"""
    if old in text:
        target.write_text(text.replace(old, new), encoding="utf-8")
        print("Patched LocalizationService.cpp for headless safety.", flush=True)
    else:
        # Fallback regex-free replacement on GetLocalizedString body
        start = text.find("winrt::hstring LocalizationService::GetLocalizedString")
        end = text.find("\nvoid LocalizationService::_SetLanguage", start)
        if start == -1 or end == -1:
            raise RuntimeError("Could not locate LocalizationService::GetLocalizedString to patch")
        target.write_text(text[:start] + new + "\n" + text[end:], encoding="utf-8")
        print("Patched LocalizationService.cpp (fallback span).", flush=True)


def inject_host_project(magpie_root: Path, native_src: Path):
    host_dir = magpie_root / "src" / "MagpieCoreHost"
    if host_dir.exists():
        shutil.rmtree(host_dir)
    host_dir.mkdir(parents=True, exist_ok=True)

    for fname in [
        "MagpieCoreHost.vcxproj",
        "pch.h",
        "pch.cpp",
        "main.cpp",
        "app.manifest",
        "packages.config",
    ]:
        shutil.copy2(native_src / fname, host_dir / fname)

    slnx = magpie_root / "Magpie.slnx"
    slnx_text = slnx.read_text(encoding="utf-8")
    if "MagpieCoreHost.vcxproj" not in slnx_text:
        insertion = """  <Project Path="src/MagpieCoreHost/MagpieCoreHost.vcxproj" Id="7a4f2b81-9c33-4d6e-b25a-1180c5e9d401">
    <BuildDependency Project="src/Effects/Effects.vcxproj" />
    <BuildDependency Project="src/_ConanDeps/_ConanDeps.vcxproj" />
  </Project>
</Solution>"""
        slnx_text = slnx_text.replace("</Solution>", insertion)
        slnx.write_text(slnx_text, encoding="utf-8")
        print("Injected MagpieCoreHost.vcxproj into Magpie.slnx.", flush=True)


def package_plugin(repo_root: Path, out_bin_dir: Path, out_zip: Path):
    plugin_dir = repo_root / "plugins" / "magpie-upscaler"
    host_exe = out_bin_dir / "MagpieCoreHost.exe"
    effects_dir = out_bin_dir / "effects"

    if not host_exe.exists():
        raise RuntimeError(f"Expected {host_exe} not found after build")
    if not effects_dir.exists():
        raise RuntimeError(f"Expected {effects_dir} not found after build")

    out_zip.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for rel in ["manifest.json", "main.js", "README.md", "presets/scaling_modes.json"]:
            zf.write(plugin_dir / rel, arcname=rel)
        zf.write(host_exe, arcname="runtime/MagpieCoreHost.exe")

        effect_count = 0
        for fp in sorted(effects_dir.rglob("*")):
            if fp.is_file():
                rel = fp.relative_to(effects_dir).as_posix()
                zf.write(fp, arcname=f"runtime/effects/{rel}")
                effect_count += 1

    raw = out_zip.read_bytes()
    sha = hashlib.sha256(raw).hexdigest()
    print(f"Packaged {out_zip} ({len(raw)} bytes, {effect_count} effect files, sha256={sha})", flush=True)
    return len(raw), sha


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--magpie-dir", required=True)
    ap.add_argument("--repo-root", required=True)
    ap.add_argument("--out-zip", required=True)
    ap.add_argument("--platform", default="x64")
    args = ap.parse_args()

    magpie_root = Path(args.magpie_dir).resolve()
    repo_root = Path(args.repo_root).resolve()
    out_zip = Path(args.out_zip).resolve()
    native_src = repo_root / "plugins" / "magpie-upscaler" / "native"

    patch_localization_service(magpie_root)
    inject_host_project(magpie_root, native_src)

    msbuild = find_msbuild()
    out_bin_dir = magpie_root / "publish_headless" / args.platform
    out_bin_dir.mkdir(parents=True, exist_ok=True)
    out_base_prop = f"{out_bin_dir}\\"

    # Phase 1: restore NuGet packages + build _ConanDeps first so conandeps.props
    # already exists on disk before MSBuild evaluates MagpieCoreHost.vcxproj.
    run(
        [
            msbuild,
            "Magpie.slnx",
            "-m",
            "-t:_ConanDeps",
            "-restore",
            "-p:RestorePackagesConfig=true",
            "-p:Configuration=Release",
            f"-p:Platform={args.platform}",
            "-p:UseClangCL=False",
            "-p:DisablePDB=true",
            "-p:DisableUserBuildOptions=true",
        ],
        cwd=str(magpie_root),
    )

    # Phase 2: compile official HLSL Effects + headless MagpieCoreHost.exe.
    run(
        [
            msbuild,
            "Magpie.slnx",
            "-m",
            "-t:Effects;MagpieCoreHost",
            "-p:Configuration=Release",
            f"-p:Platform={args.platform}",
            "-p:UseClangCL=False",
            "-p:DisablePDB=true",
            "-p:DisableUserBuildOptions=true",
            f"-p:OutBaseDir={out_base_prop}",
        ],
        cwd=str(magpie_root),
    )

    size_bytes, sha = package_plugin(repo_root, out_bin_dir, out_zip)
    meta_out = out_zip.with_suffix(".meta.json")
    meta_out.write_text(json.dumps({"sizeBytes": size_bytes, "sha256": sha}, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
