# Kindle 重复推送本地书籍锁死一键修复脚本（`cc.db` 解锁工具）

[English](README.md) | [简体中文](README_zh.md)

一个运行在已越狱 Kindle 本机上的轻量级 `.sh` 脚本：用于解救在亚马逊网页端批量推送/重推后，**本地正文明明完好却卡在“队列中 / 下载失败”无法打开**的电子书。

## 故障成因

当你在亚马逊网页端「管理我的内容和设备」中全选收藏夹或批量重新推送已经下载在 Kindle 上的书籍时，系统会踩中一个状态回滚漏洞：

1. Kindle 收到亚马逊下发的 `legacy.GET.PDOC` 推送指令后，下载队列管理器（`ManifestToDoHandler` / `CDMQ`）会在校验正文是否需要覆盖之前，先把内部数据库 `/var/local/cc.db`（`Entries` 表）中的 **`p_isDownloading` 设为 `1`**。
2. 传输器 `tmd` 请求正文（`KINDLE_MAIN_BASE`）时，因为 `.sdr/AssetDownloadMetadata.meta` 里的 `ETag` 与本地一致，服务器直接返回 **`HTTP 304 Not Modified`**（`len=0, saved=0`，未写入新文件）。
3. 与此同时，没有在云端同步过批注的个人文档，在拉取云端批注 sidecar（`KINDLE_USER_ANOT`，`FionaCDEServiceEngine/sidecar`）时会返回 **`HTTP 404`**。
4. 在 `HTTP 304` + `HTTP 404`（尤其伴随批量并发冲突）下，`KindleContentDownloadManagerApplication` 报错 `FormatTypeHelper:ERROR Required assets were not present into the file transfer response map`、`ReadNowDownloadListener:Error`、`TMDDownloadController:Error` 与 `CDMQ - Removing Error`，未能把 `p_isDownloading = 1` 回滚清回 `NULL`。
5. 尽管 `/mnt/us/documents/` 里的 `.kfx` 文件完全完好，但前端 `KPPMainApp` 看到 `p_isDownloading = 1` 后会把封面点击绑定为 `download_book`（联网下载）而不是打开本地阅读器；开飞行模式点就弹窗要求关飞行模式，连 Wi-Fi 又继续 `304 + 404` 死循环，菜单里也没有「删除下载」，重启也无法清除持久化在 `/var/local/cc.db` 中的锁死状态。

## 脚本原理（`FixStuckBooks.sh`）

脚本完全在 Kindle 本机运行（放入书库后**不依赖电脑和网络**即可直接点开修复），且**只解锁本地确认完整且未修改的书，其余新推或更新的书保持正常推送**：

1. **基础校验与空间保护**：确认 `/var/local/cc.db` 中 `DBOK = 1`，且 `/mnt/us` 剩余空间至少有 `10 MB` 用于备份。
2. **逐本 4 重校验**（针对 `p_isDownloading = 1 AND p_isArchived = 0 AND length(p_location) > 0`）：
   - 本地没有路径或处于归档状态的新书/未下载书直接不纳入筛选；
   - 确认 `p_location` 指向的本地文件真实存在且非空（`test -f` 与 `test -s`）；
   - 计算实际文件字节数（`wc -c`），若与 `cc.db` 中的 `p_diskUsage` 不一致则跳过；
   - 若存在近期推送拉取的 `.sdr/<p_cdeKey>.mf` 清单，进一步比对其中 `KINDLE_MAIN_BASE` 的云端 `"size"`：若云端大小已发生变化，说明属于新版更新，**跳过不解锁**，交由系统正常下载。
3. **无卡死不重启**：若未检测到符合解锁条件的本地书，记录日志后直接退出，**不停止任何服务也不重启**。
4. **安全备份、精准解锁并重启**：
   - 自动将 `/var/local/cc.db` 在线备份到 `/mnt/us/cc_db_backup_latest.db`。
   - 通过 `nohup` 脱离前端进程树（忽略 `HUP`/`TERM`/`INT`），停止 `kppmainapp`、`framework`、`scanner`、`tmd`、`todo`，防止内存缓存反写数据库。
   - 仅将通过校验的精确 `p_uuid` 列表的 `p_isDownloading` 置为 `NULL`，复查 `DBOK = 1`，输出日志到根目录 `/mnt/us/fix_stuck_log.txt`（避免放进 `documents/` 被 Kindle 扫描成假书），`sync` 后自动重启生效。

> **能力边界说明**：如果某本书在同一 `p_cdeKey` 下于云端发生了替换，但本机尚未联网拉到新的 `.mf` 清单（或新旧两版字节数恰好完全相同），纯离线脚本无法感知云端变化；而通过 Send-to-Kindle 重新上传的新修改版文档会被亚马逊分配全新 `p_cdeKey`，天然不会撞车，可正常走推送下载。

## 使用前提

- **已越狱的 Kindle**，支持在书库 `/mnt/us/documents/` 中直接点击运行 `.sh` 脚本（在固件版本 `4097470002` / Linux `3.0.35` Muscat KPP 架构、内置 `sqlite3` 环境下开发并验证通过）。
- `FixStuckBooks.sh` **必须保持 Unix `LF`（`\n`）换行格式**（本仓库已通过 `.gitattributes` 强制约束）。

## 使用方法

1. 将 Kindle 用 USB 连接电脑，把 `FixStuckBooks.sh` 复制到 Kindle 的 `documents/` 目录（如 Windows 下的 `E:\documents\FixStuckBooks.sh`）。
2. 在电脑端**安全弹出** Kindle 后再拔掉数据线。
3. 建议先在 Kindle 上开启**飞行模式**（避免刚解完锁立刻又被未完成的云端批量任务重新挂上下载锁）。
4. 在 Kindle 书库找到并点击 **`Fix Stuck Local Books`**（若不在顶部，可按「最新 / Recent」排序）。
5. 等待约 `5–10` 秒，脚本会在后台安全停服、改库并**自动重启**。
6. 重启回主页后，保持飞行模式即可直接试开原本打不开的本地书籍。
7. *（可选）* 修复完成后，如不想在书库中看到该脚本条目，可从 `documents/` 删除（或移至 `koreader/` 等非书库目录备用）。运行日志与最新数据库备份分别保存在 USB 根目录：`/mnt/us/fix_stuck_log.txt` 与 `/mnt/us/cc_db_backup_latest.db`。

## 预防建议

- **避免在亚马逊网页端全选收藏夹批量重推**：仅勾选设备里确实还没有的书，每次推送建议 `1–3` 本。
- **保持充足可用空间**（建议长期保留 `>= 300–500 MB`），避免触发 `FAT panic` 只读保护与 `.bad_file` 损坏。
- **每次拔线前务必先「安全弹出」**，等待系统退出 USB 模式后再拔出数据线。

## 免责声明

本脚本会修改设备内部的 `/var/local/cc.db` 数据库（修改前会自动在 `/mnt/us/cc_db_backup_latest.db` 生成备份）。由于 Kindle 的 `Entries` 表使用了系统专有的 `icu` 排序规则（`COLLATE icu`），命令行 `sqlite3` 无法直接运行 `PRAGMA integrity_check`，因此脚本采用 `DBOK` 与记录数校验来确保安全。请在理解原理的前提下自愿使用，作者不对设备数据或越狱环境异常承担责任。
