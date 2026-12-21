# 精选壁纸源

App 从 `main` 分支读取 `wallpaper-source/catalog.json`，按标签展示。原图、视频和浏览用预览图只放 GitHub Release 附件，不提交到 Git，也不占用 App 更新用的 `v*` 和 `latest` 标签。只发布你有权分发的素材。

## 发布一批壁纸

在仓库外建一个素材目录，准备原文件，再编写 `batch.json`。路径相对该文件；宽、高为原文件的尺寸，标签用 `catalog.json` 里已有的 ID。单个原文件最大 256 MiB。

发布脚本会用 Pillow 为图片原文件自动生成最长边 2048 像素的高质量 WebP 浏览图（视频壁纸需要在条目中用 `preview` 指定一张封面图）。App 浏览列表只加载这张预览图，点击下载时才获取完整原文件。

```json
[
  {
    "id": "sakura-evening",
    "title": "樱花黄昏",
    "file": "sakura-evening.jpg",
    "width": 3840,
    "height": 2160,
    "tags": ["sakura", "nature"]
  }
]
```

从仓库根目录运行（每批用新标签，输出目录不能已存在）：

```sh
python3 wallpaper-source/prepare-release.py ~/wallpapers/batch.json wallpapers-2026.12.18 ~/wallpapers/staged-2026.12.18
```

脚本只在本地整理附件、生成浏览预览图、计算原文件 SHA-256 并生成合并后的目录，不会修改仓库或上传文件。需确保本机 Python 已安装 Pillow（`python3 -m pip install pillow`）。原有壁纸继续引用它们原来的 Release；同一个 ID 会更新为新批次版本。

确认文件及尺寸正确后，在这个仓库中手动发布附件：

```sh
gh release create wallpapers-2026.12.18 ~/wallpapers/staged-2026.12.18/assets/* \
  --target main --prerelease --latest=false --title "Wallpapers 2026.12.18"
```

使用预发行版是为了让壁纸批次不进入 App 的「检查更新」。**先确认附件能公开下载，再把生成的 `catalog.json` 合并到 `main`**，避免 App 先显示尚未上传的条目。不要覆盖已发布的附件；修改时用新批次。下架时从目录移除条目，不会删除用户已下载的文件。添加标签时提供 `en` 和 `zh-Hans` 显示名。
