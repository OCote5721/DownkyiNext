# 维护者的 OneDrive 备份

源码通过 Git 交换。每台设备使用独立的本地仓库和 FreeFileSync 配置。左侧选仓库根目录，右侧选 OneDrive 中的同名项目目录。一个任务使用两个文件夹对，分别设置局部包含过滤器。

| 范围 | 方向 |
| --- | --- |
| 仅根目录的 `DownkyiNext.bundle` | 按时间和大小比较。仅左侧独有或左侧较新时向右复制，右侧独有或较新时跳过。 |
| `release/`、`archive/` | 双向同步，删除也会传播。 |

两组都排除 Git 内部目录、凭据、缓存、符号链接和 FFS 配置。旧版云盘源码退出同步范围，待验证备份后再单独整理。切换设备前先等 OneDrive 同步完成。重新打开本机 `DownkyiNext.ffs_gui` 并点击「比较」，核对两端 Build 号、覆盖及删除方向，确认后同步。双击 `DownkyiNext.ffs_batch` 会直接同步。首次迁移时，另一台设备应先备份旧工程并更新 Git，再按新规则从已备份的归档补齐本机文件。确认预览没有反向删除归档后再双向同步。

FFS 只复制备份文件，无法判断提交先后。每轮开发收尾时统一刷新一次 Bundle。更新前先确认本机 `dev` 包含远端最新提交。可用 `git bundle create DownkyiNext.bundle.tmp --branches --tags` 生成临时文件，用 `git bundle verify DownkyiNext.bundle.tmp` 验证，成功后替换仓库根目录的 `DownkyiNext.bundle`。备份包含本地分支、标签及可达提交，不含未提交的修改和成品。恢复到新目录可用 `git clone -b dev DownkyiNext.bundle DownkyiNext-restored`。恢复后若要重新连接 GitHub，需另行设置远端地址。
