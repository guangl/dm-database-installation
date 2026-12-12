# 安装与卸载源码

从 [install/main.sh](install/main.sh) 和 [uninstall/main.sh](uninstall/main.sh) 查看执行顺序。两个入口都在文件末尾的命令组中调用 `main`。把调用保留在组内，避免管道传输中断、脚本还没读完就开始安装或停服。

## 修改位置

| 要调整的行为 | 源码 |
| --- | --- |
| 默认值、参数、终端输出和安装日志 | [install/options.sh](install/options.sh)、[uninstall/options.sh](uninstall/options.sh) |
| 发行版、系统依赖、CPU、内存和磁盘预算 | [install/platform.sh](install/platform.sh)、[install/resources.sh](install/resources.sh) |
| 生成目录快照、匹配下载地址 | [sync_catalog.rb](../scripts/sync_catalog.rb)、[install/selection.sh](install/selection.sh) |
| 核对本地或在线介质、下载、解包和挂载 | [install/media.sh](install/media.sh)、[install/selection.sh](install/selection.sh) |
| 解析目录、检查实例冲突、创建目录 | [install/account.sh](install/account.sh)、[install/target.sh](install/target.sh) |
| 账户与登录环境 | [install/account.sh](install/account.sh)、[uninstall/account.sh](uninstall/account.sh) |
| 静默安装、建库、注册服务、认证、停服 | [install/database.sh](install/database.sh)、[install/services.sh](install/services.sh)、[uninstall/services.sh](uninstall/services.sh) |
| 记录安装资源、核对归属、按记录清理 | [install/record.sh](install/record.sh)、[uninstall/record.sh](uninstall/record.sh)、[uninstall/objects.sh](uninstall/objects.sh) |
| 临时文件、信号和失败回退 | [install/rollback.sh](install/rollback.sh)、[install/transaction.sh](install/transaction.sh) |

## 安装记录与回退

[shared/](shared/) 提供两端共用的服务状态查询、文件标识、记录读取和登录配置恢复函数。实际安装取得锁后才核对目标冲突。卸载预览和执行也会取得同一把锁。

- `layout` 依次写入实例名、库名、软件目录、数据目录、账户主目录。每个字段以 NUL 结尾。
- `objects` 按清理顺序写入对象类型、设备号与 inode、绝对路径。每个字段也以 NUL 结尾。卸载器停服前检查路径，停服后复查，删除时从固定的父目录核对对象标识。
- `complete` 保存 `layout`、`objects`、`account`、`gid` 以及版本、登录配置备份和归属标记的 SHA256 校验值。卸载开始清理前创建 `removing`，以便中断后继续。
- 安装失败时记录可能尚未写完。回退按本次创建资源的标记和目录列表进行，先尝试注销服务。临时资源清理或服务注销失败时保留安装文件与账户。退出码保留触发回退的错误。

## 生成与验证

[构建脚本](../scripts/build.rb) 按 `SOURCES` 列出的顺序拼入各自的模块。新增模块时把它加入对应列表，并让 `main` 留在最后。模块共享同一个 Shell 进程，函数内的临时变量用 `local` 声明。

在仓库根目录运行 `make build` 和 `make test`。测试使用 [模拟主机](../tests/host.sh) 隔离系统路径和工具，运行生成的单文件脚本。若修改了系统路径，同时核对测试中的路径映射。单独运行某个场景可用 `ruby tests/test_installer.rb -n /coexisting_installs/`。
