# Wails 测试样本

[成品恢复和同名冲突](media-publication.json)覆盖三种中断状态与两类文件冲突，由 [Go 下载测试](../../src/DownKyi.Wails/download/download_test.go)读取。样本中的文本用于模拟文件内容。历史原生版测试保留在参考工程和归档中。

样本使用 UTF-8、固定时间、示例账号和示例 URL。新增样本时说明覆盖场景和读取它的测试。生成的媒体、日志和临时检查点放在仓库根目录的 `tmp/`。
