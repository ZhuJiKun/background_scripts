#!/bin/bash
# Kimi Code Web 背景设置脚本
#
# 用法:
#   ~/kimi-bg.sh 60                        只调深度（0~100，越大越暗）
#   ~/kimi-bg.sh ~/Desktop/新图.jpg         只换背景图（深度默认 50）
#   ~/kimi-bg.sh 60 ~/Desktop/新图.jpg      换图 + 调深度（顺序随意）
#
# 背景图会被保存到 ~/.kimi-web-bg.<扩展名>，以后即使 kimi-code 升级
# 把补丁冲掉，重跑一次本命令即可自动恢复。

set -e

DEPTH=""
NEWIMG=""

# 解析参数：数字是深度，存在的文件是图片
for arg in "$@"; do
  if [[ "$arg" =~ ^[0-9]+$ ]]; then
    DEPTH="$arg"
  elif [ -f "$arg" ]; then
    NEWIMG="$arg"
  else
    echo "无法识别的参数: $arg（既不是 0~100 的数字，也不是存在的文件）"
    exit 1
  fi
done

exec python3 - "$NEWIMG" "${DEPTH:-50}" <<'PYEOF'
import fcntl
import os
import re
import sys
from contextlib import closing
from http.client import HTTPConnection, HTTPException
from pathlib import Path
from stat import S_IMODE
from tempfile import TemporaryDirectory

IMAGE_SUFFIXES = (".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif")
NO_CACHE = "没找到 Kimi Web 资源目录，请先打开一次 http://127.0.0.1:58627/"


def web_file(path, size):
    try:
        with closing(HTTPConnection("127.0.0.1", 58627, timeout=2)) as connection:
            connection.request("GET", path, headers={"Cache-Control": "no-cache"})
            response = connection.getresponse()
            if response.status == 200:
                return response.read(size + 1)
    except (OSError, HTTPException):
        return None


def replace_file(path, data):
    with TemporaryDirectory(dir=path.parent) as directory:
        staged = Path(directory) / path.name
        staged.write_bytes(data)
        if path.exists():
            staged.chmod(S_IMODE(path.stat().st_mode))
        staged.replace(path)


def background_html(index, depth, image_name):
    alpha = f"{depth / 100:.2f}"
    block = (
        '    <style>\n'
        '      /* custom background image */\n'
        f'      body::before{{content:"";position:fixed;inset:0;z-index:-1;background:linear-gradient(rgba(0,0,0,{alpha}),rgba(0,0,0,{alpha})),url("/{image_name}") center/cover no-repeat}}\n'
        '      html[data-color-scheme=dark],html[data-color-scheme=system]{--bg:transparent;--panel:rgba(31,31,31,.7);--panel2:rgba(18,18,18,.7);--canvas:transparent;--bluebg:rgba(41,41,41,.72);--color-bg:transparent;--color-surface:rgba(31,31,31,.7);--color-surface-raised:rgba(41,41,41,.78);--color-surface-sunken:rgba(18,18,18,.55);--color-well:rgba(31,31,31,.7);--color-surface-deep:rgba(13,13,13,.7);--color-sidebar-bg:rgba(13,13,13,.65);--color-user-bubble-bg:rgba(41,41,41,.88)}\n'
        '      /* custom tooltip colors */\n'
        '      html[data-color-scheme=dark] .ui-tip__bubble,html[data-color-scheme=system] .ui-tip__bubble{background:rgba(31,31,31,.96);color:#f5f5f5}\n'
        '    </style>\n'
    )
    html = index.read_bytes().decode("utf-8")
    previous_block = r"[ \t]*<style>\s*/\* custom background image \*/.*?</style>\r?\n?"
    html, replaced = re.subn(previous_block, block, html, count=1, flags=re.DOTALL)
    if not replaced:
        html, replaced = re.subn(
            r"[ \t]*</head\s*>", lambda match: block + match[0],
            html, count=1, flags=re.IGNORECASE,
        )
    if not replaced:
        sys.exit(f"无法注入背景样式，入口文件缺少 </head>（{index}）")
    return html.encode("utf-8")


def apply_background(home, cache, new_image, depth):
    indexes = [
        index
        for name in ("web-dist", "dist-web")
        for index in cache.glob(f"*/darwin-arm64/*/{name}/index.html")
        if index.is_file()
    ]
    if not indexes:
        sys.exit(NO_CACHE)

    # 离线时按解包目录排序，写入网页资源不会刷新其父目录的时间。
    indexes.sort(key=lambda index: index.parent.parent.stat().st_mtime_ns, reverse=True)
    served = web_file("/", max(index.stat().st_size for index in indexes))
    active = next(
        (index for index in indexes if served is not None and index.read_bytes() == served),
        None,
    )
    index = active or indexes[0]

    stored = sorted(
        path for path in home.glob(".kimi-web-bg.*")
        if path.is_file() and path.suffix.lower() in IMAGE_SUFFIXES
    )
    if new_image:
        source = Path(new_image)
    elif stored:
        source = stored[0]
    else:
        source = home / "Library/Application Support/CodexDreamSkinStudio/theme/background.jpg"
    suffix = source.suffix.lower()
    if suffix not in IMAGE_SUFFIXES:
        sys.exit(f"不支持的图片格式（{suffix or '无扩展名'}），支持 jpg、png、webp、gif、avif")
    if suffix == ".jpeg":
        suffix = ".jpg"
    store = source if not new_image and stored else home / f".kimi-web-bg{suffix}"
    image = index.with_name(f"bg{suffix}")
    html = background_html(index, depth, image.name)
    picture = source.read_bytes()

    if source != store:
        replace_file(store, picture)
    if new_image:
        for old in stored:
            if old != store:
                old.unlink()
        print(f"已保存新背景图: {source}")

    # 先发布图片，再替换入口，确保新入口引用的图片已就绪。
    replace_file(image, picture)
    replace_file(index, html)
    for old_suffix in IMAGE_SUFFIXES:
        old = index.with_name(f"bg{old_suffix}")
        if old != image and old.is_file():
            old.unlink()

    print(f"资源目录: {index.parent}")
    if active:
        if web_file("/", len(html)) != html or web_file(f"/{image.name}", len(picture)) != picture:
            sys.exit("背景已写入缓存，但本地 Web 服务未返回更新后的页面或图片")
        print(f"完成！背景深度: {depth}，图片: {store}")
    else:
        print(f"已写入最近解包的缓存。背景深度: {depth}，图片: {store}")
    print("在 Kimi Web 页面按 Cmd+Shift+R 强制刷新。")


new_image, depth_arg = sys.argv[1:]
depth_arg = depth_arg.lstrip("0") or "0"
if len(depth_arg) > 3 or int(depth_arg) > 100:
    sys.exit("深度范围是 0~100")

home = Path.home()
cache = home / "Library/Caches/kimi-code/web"
if not cache.is_dir():
    sys.exit(NO_CACHE)

try:
    cache_fd = os.open(cache, os.O_RDONLY)
    try:
        fcntl.flock(cache_fd, fcntl.LOCK_EX)
        apply_background(home, cache, new_image, int(depth_arg))
    finally:
        os.close(cache_fd)
except (OSError, UnicodeError) as exc:
    sys.exit(f"设置 Kimi Web 背景失败（{exc}）")
PYEOF
