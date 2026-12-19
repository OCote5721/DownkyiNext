"""Generate one mixed FreeFileSync job for this checkout. Requires Python 3.9+."""
import argparse
from copy import deepcopy
import os
from pathlib import Path
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = ROOT / ".git-backup.bundle"
JOB = ROOT / "DownkyiNext.ffs_batch"
SHARED = ["/release/", "/archive/wails-build*/", "/archive/wails-build*.7z",
          "/archive/previous-macos/", "/archive/release-before-wails-build1/",
          "/archive/upstream-1.6.1/", "/archive/windows-native/"]
EXCLUDE = ["*/.git/", "*/.DS_Store", "*/._*", "*/Thumbs.db", "*.ffs_*", "/tmp/",
           "*/node_modules/", "*/.task/", "*/.build/", "*/xcuserdata/",
           "*/.env", "*/.env.*", "*/queue.json", "*/session.dat",
           "*.pfx", "*.p12", "*.key", "*.pem", "/tests/ui-reference/macos-build-48/"]


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT).decode("utf-8").rstrip("\n")


def source_files():
    # Include deleted source paths so the mirror can retire obsolete files, never whole folders.
    files = set(git("ls-tree", "-rz", "--name-only", "HEAD").split("\0"))
    deleted = git("log", "--format=", "--name-only", "-z", "--no-renames",
                  "--diff-filter=D", "HEAD", "--", "src", "docs", "待办.md")
    files.update(p for p in deleted.split("\0") if p and not (ROOT / p).exists())
    files.discard("")
    for name in files:
        if any(c in name for c in "*?|:\r\n\\") or name.startswith(("release/", "tmp/")):
            raise SystemExit(f"FFS 过滤规则不适用于 {name}")
        if name.startswith("archive/") and not name.startswith("archive/DownKyi.Windows/") and name != "archive/README.md":
            raise SystemExit(f"请先检查归档目录中的 Git 文件 {name}")
    return ["/" + name + ":" for name in sorted(files)] + ["/.git-backup.bundle:"]


def bundle():
    tmp = BUNDLE.with_suffix(".bundle.tmp")
    git("bundle", "create", str(tmp), "--branches", "--tags")
    git("bundle", "verify", str(tmp))
    tmp.replace(BUNDLE)


def job(cloud, batch, sources):
    root = ET.Element("FreeFileSync", XmlType="BATCH" if batch else "GUI", XmlFormat="23")
    add = ET.SubElement
    add(root, "Notes").text = "源码镜像与资料双向同步。请用 scripts/sync_cloud.py 启动以检查 Git 并刷新备份。"
    compare = add(root, "Compare")
    add(compare, "Variant").text = "TimeAndSize"
    add(compare, "Symlinks").text = "Exclude"
    add(compare, "IgnoreTimeShift")

    def sync(parent, mirror):
        s = add(parent, "Synchronize")
        if mirror:
            add(s, "Differences", LeftOnly="right", LeftNewer="right", RightNewer="right", RightOnly="right", Different="right")
        else:
            changes = add(s, "Changes")
            for side, dest in [("Left", "right"), ("Right", "left")]:
                add(changes, side, Create=dest, Update=dest, Delete=dest)
        add(s, "DeletionPolicy").text = "Versioning"
        versions = ROOT.parent / ".DownkyiNext-ffs-versions"
        add(s, "VersioningFolder", Style="TimeStamp-Folder", MaxAge="30", MinCount="0", MaxCount="0").text = str(versions)

    def filters(parent, include, exclude):
        f = add(parent, "Filter")
        for tag, items in [("Include", include), ("Exclude", exclude)]:
            group = add(f, tag)
            for item in items:
                add(group, "Item").text = item.replace("/", os.sep)
        for tag in ("SizeMin", "SizeMax"):
            add(f, tag, Unit="None").text = "0"
        add(f, "TimeSpan", Type="None").text = "0"

    sync(root, False)
    filters(root, ["*"], EXCLUDE)
    pairs = add(root, "FolderPairs")
    for items in (sources, SHARED):
        if not items:
            continue
        pair = add(pairs, "Pair")
        add(pair, "Left").text = str(ROOT)
        add(pair, "Right").text = str(cloud)
        if items is sources:
            content = deepcopy(compare)
            content.find("Variant").text = "Content"
            pair.append(content)
            sync(pair, True)
        filters(pair, items, [])
    add(root, "Errors", Ignore="false", Retry="0", Delay="5")
    add(root, "PostSyncCommand", Condition="Completion")
    add(root, "LogFolder")
    add(root, "EmailNotification", Condition="Always")
    add(root, "GridViewType").text = "Action"
    if batch:
        b = add(root, "Batch")
        add(b, "ProgressDialog", Minimized="false", AutoClose="false")
        add(b, "ErrorDialog").text = "Show"
        add(b, "PostSyncAction").text = "None"
    ET.indent(root, space="    ")
    return ET.ElementTree(root)


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--configure", type=Path, metavar="CLOUD", help="只生成本地配置和 Bundle")
    mode.add_argument("--preview", action="store_true", help="检查后打开 GUI 供比较")
    mode.add_argument("--run", action="store_true", help="检查后运行批处理")
    args = parser.parse_args()
    cloud = (args.configure or Path(ET.parse(JOB).findtext("FolderPairs/Pair/Right"))).expanduser().resolve()
    if not cloud.is_dir() or cloud.name.lower() != "downkyinext" or cloud == ROOT or ROOT in cloud.parents or cloud in ROOT.parents:
        raise SystemExit("请指定独立且已在本机可用的云盘 DownkyiNext 目录")
    if not args.configure and not (cloud / "src/DownKyi.Wails/build/version.json").is_file():
        raise SystemExit("云盘项目尚未就绪，请先检查 OneDrive 路径和下载状态。")
    sources = source_files()
    if not args.configure:
        try:
            remote = git("ls-remote", "--exit-code", "origin", "refs/heads/dev").split()[0]
            ready = (git("branch", "--show-current") == "dev" and git("rev-parse", "HEAD") == remote
                     and not git("status", "--porcelain"))
        except subprocess.CalledProcessError:
            ready = False
        if not ready:
            print("工作区未清理、分支未对齐或无法验证远端。本次仅同步双向资料。", flush=True)
            sources = []
    if sources:
        bundle()
        if not args.configure:
            print("本次同步包含源码镜像、Git Bundle 和双向资料。", flush=True)
    if args.configure:
        for batch in (False, True):
            path = JOB if batch else JOB.with_suffix(".ffs_gui")
            job(cloud, batch, sources).write(path, encoding="utf-8", xml_declaration=True)
        return
    exe = shutil.which("FreeFileSync") or ("/Applications/FreeFileSync.app/Contents/MacOS/FreeFileSync"
          if sys.platform == "darwin" else r"C:\Program Files\FreeFileSync\FreeFileSync.exe")
    folder = ROOT / "tmp" / "ffs"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / ("sync.ffs_batch" if args.run else "preview.ffs_gui")
    job(cloud, args.run, sources).write(path, encoding="utf-8", xml_declaration=True)
    sys.exit(subprocess.call([exe, str(path)], cwd=ROOT))


if __name__ == "__main__":
    main()
