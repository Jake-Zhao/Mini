# 独立艺术母版归档

原始照片及批准图随仓库保留，也曾经随 `JAKE_DRIVE_CINEMATIC_FINAL.zip` 交付。可用以下命令核对三张母版，或从含有同样原件的 ZIP 或目录恢复缺失文件。

```sh
python3 -m pip install Pillow==12.2.0
python3 tools/check_assets.py --sources-only
python3 tools/import_art_masters.py /path/to/JAKE_DRIVE_CINEMATIC_FINAL.zip
```

导入先核对全部原件的 SHA-256，再写入三条固定路径。当前应用使用已检入的 `BundledAssets`，导入无需生成 AppIcon、应用工程或旧运行纹理。

归档中 PNG/JTX 及生成记录的清单留在 [ART_FILES.json](ART_FILES.json)。历史同镜头素材和 JTX 可以按需在临时目录复现。见 [Source/Vehicle/README.md](Source/Vehicle/README.md)。检查原始哈希证明文件身份，使用与发布权限见 [SOURCE_RIGHTS.md](SOURCE_RIGHTS.md)。
