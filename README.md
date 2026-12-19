# 达梦 DM8 单机开发环境安装

**仅适用于开发环境，禁止用于生产环境。** 在目标 Linux 开发机上直接运行脚本。省略介质路径时，脚本根据发行版、版本和 CPU 读取 GitHub 上每日同步的目录，再从达梦官方文件地址下载安装。

在目标 Linux 开发机的 Bash 或 Zsh 中执行一次安装命令即可。脚本先检查平台、介质和资源，再取得安装锁，核对目录、实例名、服务和端口。通过后自动安装，冲突则在创建账户和实例之前退出。

```bash
set -o pipefail
curl -fsSL https://raw.githubusercontent.com/guangl/dm-database-installation/main/install-dameng-dm8-standalone-linux.sh | sudo bash
```

只想查看预检结果时，可单独运行 `--check`：

```bash
curl -fsSL https://raw.githubusercontent.com/guangl/dm-database-installation/main/install-dameng-dm8-standalone-linux.sh | bash -s -- --check
```

在线安装及预检读取 GitHub 上的安装包目录，使用 curl 获取制表符分隔的 Linux 介质索引，用系统 awk 匹配 CPU 和发行版。需要到 GitHub 和 download.dameng.com 的 HTTPS 连接（目录优先从 raw.githubusercontent.com 读取，超时或访问失败时改从 api.github.com 读取同一份文件）。每次运行只查询 GitHub 快照，并向所选文件地址核对大小。本地介质模式跳过在线选包。

安装包目录已迁至 `main` 分支。旧脚本若无法获取目录，请重新下载最新安装脚本。

GitHub Action 每天北京时间 **03:17** 同步达梦下载页当前列出的 DM8 原生安装包，覆盖各 CPU 和操作系统组合。目录中的 `platform` 和 `os` 保留官网展示名。安装脚本根据 CPU 与 `os_release` 选包：其中 `id` 对应系统 ID，`version_id` 是介质针对的版本，`service_pack` 是补丁标识。Windows 和无法从包名或官网系统名确认 Linux 目标的条目为 `null`。脚本从主机的 `/etc/os-release` 读取 ID 和版本，再按下文的发行版规则匹配。供本脚本安装的条目限于匹配的 DM8 Linux 版本。同步任务在发布前检查 Linux 索引。索引为空、同一 CPU 与系统组合重复或下载地址不符合规则时，保留原目录。可手动运行工作流刷新。[安装包目录 JSON](https://github.com/guangl/dm-database-installation/blob/main/catalog.json) · [同步记录](https://github.com/guangl/dm-database-installation/actions/workflows/media-catalog.yml)

安装前检查所需的系统命令。缺少命令时，Debian 和 Ubuntu 使用 `apt`，CentOS 优先使用 `yum`，RHEL 和 openEuler 优先使用 `dnf`，Arch 使用 `pacman`，统信 UOS 和银河麒麟按系统上可用的包管理器安装。已有命令直接复用，缺少的同一软件包只安装一次。使用 `--check` 时，脚本仅报告缺少的命令和对应软件包。目标机器须已运行 systemd。

在线模式需要 `curl`，在线 ZIP 介质需要 `unzip`，挂载 ISO 需要 `mount`、`umount` 和 `mountpoint`。在线 ZIP 的预检可以检查 `unzip`，包内介质类型在实际下载后确定。如果解出 ISO，脚本还会检查挂载命令。脚本从官方 ZIP 解出唯一的 ISO 或 DMInstall.bin，有随包 SHA256 时会校验。`DM_INSTALL_TMPDIR` 指向的绝对路径及其上级目录需允许 `dmdba` 穿过。脚本在其中为达梦安装程序创建归 `dmdba` 所有的私有临时目录，并在退出时清理。下载使用 DM_INSTALL_TMPDIR，下载前按包大小检查空间，解包前按包内载荷大小复查。[达梦开发版下载](https://eco.dameng.com/download/)

**已有本地介质时**，在项目目录中可直接向脚本传入 ISO 或 DMInstall.bin。ISO 会被只读挂载，安装结束或可处理的失败退出时自动卸载；通过 loop 设备挂载 ISO 后，可直接传入其中的 BIN，脚本会从原始 ISO 路径中提取文件名。两种形式均支持 Bash、Zsh 和 `--check`。

```bash
sudo zsh install-dameng-dm8-standalone-linux.sh /opt/media/dm8_20240116_x86_rh7_64.iso
sudo bash install-dameng-dm8-standalone-linux.sh /mnt/dm/DMInstall.bin
```

对于单独复制出来的 BIN，或已改名而无法识别的 ISO，用 DM_MEDIA_NAME 传入真实原始发行包名称。示例：

```bash
sudo env DM_MEDIA_NAME=dm8_20240116_x86_rh7_64.iso \
  DB_NAME=APPDB INSTANCE_NAME=APP01 PORT_NUM=5528 \
  zsh install-dameng-dm8-standalone-linux.sh /opt/media/DMInstall.bin
```

## 开发环境与生产环境

本脚本部署单机数据库，用于内部开发和联调。服务可以随系统启动；主机发生故障时，业务连接会中断。达到安装所需的 CPU、内存和磁盘阈值，仅表明开发机具备安装条件。

**禁止将本脚本用于生产部署，也禁止将该实例接入生产业务。** 生产环境应按实际负载规划容量，限制网络和账户访问，配置监控告警，并通过演练验证备份可恢复、故障可切换。安装成功后，脚本会在终端再次提醒。

### 兼容性检查

**Debian x86_64** 在线安装优先选择官网的 RHEL 7 开发版介质（文件名含 `x86_rh7_64`）。达梦官方 FAQ 说明 Debian 可使用 REDHAT 系列版本；这里的 RHEL 7 是脚本选取的构建版本。已在 Debian 13.8 x86_64 上实测 RH7 开发版介质：安装、建库和 systemd 服务启动成功。目录缺少 RHEL 7 条目时自动选择 CentOS 7。Debian 的其他 CPU 架构仍须匹配对应介质。[达梦产品 FAQ](https://eco.dameng.com/document/dm/zh-cn/faq/faq-dm-product#Debian%20用什么版本数据库？)

**Arch Linux x86_64** 使用同一条在线安装命令，优先选 CentOS 7，缺少该条目时选 RHEL 7。滚动发行版无需设置 `VERSION_ID`。Debian 和 Arch x86_64 也可直接传入这两种本地 ISO。Arch 属于开发环境兼容路径，目前已通过模拟安装，尚未验证真实 Arch 上的数据库启动。

按官方命名中的 CPU、系统版本、补丁标识和位数核对。当前脚本识别 RHEL/CentOS 的 rh 主版本、银河麒麟的 kylin 主版本，以及以 debian、ubuntu、uos、openeuler 加发行版版本号命名的介质。架构识别范围为 x86_64、aarch64 和 loongarch64。专用介质还须匹配可识别的 CPU 型号。无法识别的组合会在创建账户前退出。对于 ELF 入口还会核对实际二进制的架构；对于自解压脚本，平台判断依赖原始发行包名称。预检通过表示上述信息匹配，具体版本依赖仍由安装程序检查。[达梦官方介质命名说明](https://eco.dameng.com/document/dm/zh-cn/start/dm-version-acquisition.html)

### 安装参数

| 变量 | 默认值或含义 |
| --- | --- |
| DM_INSTALL_DIR | dmdba 实际主目录下的 dmdbms |
| DM_DATA_DIR | 软件目录下的 data |
| DB_NAME / INSTANCE_NAME | DAMENG / DMSERVER |
| PORT_NUM | 5236 |
| CHARSET | 1（UTF-8），也可设为 0（GB18030） |
| AUTO_ADJ_PARA | 0（建库时关闭 INI 参数自动调优），可设为 1 开启 |
| CASE_SENSITIVE | Y |
| LOG_SIZE | 每个重做日志文件的大小，单位 MB，留空使用介质默认值 |
| PAGE_SIZE / EXTENT_SIZE | 固定为 32 KB / 每簇 32 页 |

首次安装自动创建 dinstall 组和 dmdba 用户。若账户已存在，脚本检查其主组并使用账户登记的主目录。默认实例配置为 dmdba 主目录下的 dmdbms/data/DAMENG/dm.ini。安装成功后服务随系统启动。

管理员可在数据库主机上执行 `sudo -H -u dmdba /bin/bash -l`，以操作系统用户 dmdba 进入 Bash 登录会话。首次安装会在该账户的 `.bash_profile` 中加载主实例的环境，设置 `DM_HOME`，并将其 `bin` 目录放在 `PATH` 和 `LD_LIBRARY_PATH` 首位。登录后用 `command -v disql` 可查看当前使用的客户端。

每个实例的软件目录中都有 `dm8-env.sh`。附加实例安装完成时会打印该实例的 `source` 命令，在当前 Bash 会话中执行即可切换工具和动态库。新登录会话仍默认使用主实例。

**操作系统认证登录数据库**：安装器将 Linux 用户 dmdba 加入同名认证组，保留其主组 dinstall 和已有附加组。安装器设置静态参数 `ENABLE_LOCAL_OSAUTH=1`，重启本次实例，并以 dmdba 身份验证当前数据库用户为 SYSDBA。启用后，本机 dmdba 组的成员可以免数据库密码登录为 SYSDBA，已有该组时请核对成员。使用默认端口时执行：

```bash
sudo -H -u dmdba /bin/bash -l
disql /@localhost:5236 as sysdba
```

自定义端口使用安装结果中打印的命令。卸载主实例时，脚本会撤销安装时添加的认证组成员关系。[达梦本机身份验证说明](https://eco.dameng.com/document/dm/zh-cn/pm/identification-authentication.html)

### 同机安装多个实例或版本

每次安装使用一个全新的软件目录和实例数据目录，已存在的目录（包括空目录）会导致安装退出。省略 `DM_DATA_DIR` 时使用 `$DM_INSTALL_DIR/data`。同机实例须使用不同的实例名、端口和互不重叠的安装布局；不同版本可分别传入对应版本的本地介质。

```bash
sudo env DM_INSTALL_DIR=/opt/dm8_v2 INSTANCE_NAME=APP02 PORT_NUM=5528 \
  bash install-dameng-dm8-standalone-linux.sh /mnt/second-version/DMInstall.bin
```

单独的 BIN 如无法识别发行包，请同时设置 `DM_MEDIA_NAME`。附加实例各自使用独立的软件、数据、systemd 实例服务和凭据文件，例如 `/root/dm8-initial-passwords-APP02`。账户、共享配置和 `DmAPService` 由首个安装管理，请保留它的完整安装记录。

附加实例安装前，脚本核对主实例登记的账户、组和每个实例的 `dm.ini`。每份配置中的 `INSTANCE_NAME` 和 `PORT_NUM` 都必须唯一，实例名须与记录一致，端口须在 1–65535 内。停用的实例仍会占用已配置的端口。建库后也会复核新实例名和端口，匹配后再注册实例服务。

### 初始密码和回退

每次以 root 实际安装都会生成独立日志 `/var/log/dm8-install-YYYYMMDD-XXXXXXXX.log`，终端会打印确切路径。实际安装时，终端只显示关键阶段、结果和故障提示。完整预检、安装程序和回退输出写入日志；服务就绪并完成初始密码设置后，还会写入 `SYSDBA=...` 和 `SYSAUDITOR=...` 两行明文初始密码。日志由 root 持有，权限为 `0600`，改密后仍保留安装时的值。排障时请只分享已脱敏的片段。`--check` 仅向终端输出。

SYSDBA 和 SYSAUDITOR 分别使用独立随机密码。安装时设置初始密码过期，首次登录请按提示改密。查看初始凭据和默认服务状态：

```bash
sudo cat /root/dm8-initial-passwords
systemctl status DmServiceDMSERVER.service
```

命令失败或收到 HUP、INT、TERM 时，脚本尝试先注销本次注册的服务，再清理本次创建的目录、账户、组和凭据。同名实例、冲突端口或已存在的目标路径会在预检时报告。回退时只移除空的父目录和新建账户主目录。如果目录中还有文件，脚本会保留它们，删除本次创建的账户后请核对文件归属。若服务无法注销或目录标识改变，脚本保留相关资源并报告错误。断电及 SIGKILL 不能触发退出回退。

### 开发机资源预检

`--check` 还会检查安装记录、初始凭据路径、达梦系统配置、同名服务和 TCP 监听端口。普通用户无法核对的项目会显示“未检查”，可用 root 身份重新预检。正式安装会在取得安装锁后复查冲突。

安装和 `--check` 均在写入前检查资源，并输出实测值和所需值。开发机 CPU 核数、可用内存或磁盘预算低于门槛时，可用 `--force` 将这些不足降为警告并继续安装。平台与介质匹配、已有实例保护以及失败回退仍然生效。实际空间耗尽或数据库启动失败仍会导致安装失败。

```bash
curl -fsSL https://raw.githubusercontent.com/guangl/dm-database-installation/main/install-dameng-dm8-standalone-linux.sh | sudo bash -s -- --force
```

只想查看强制模式下的预检结果，可将 `sudo bash -s -- --force` 换成 `bash -s -- --check --force`。

| 项目 | 脚本默认预算 |
| --- | --- |
| CPU | nproc 可用逻辑处理器至少 2 个，可通过 DM_MIN_CPU 调整 |
| 内存 | /proc/meminfo 的 MemAvailable 至少 1024 MiB，可通过 DM_MIN_AVAILABLE_MEMORY_MIB 调整 |
| 软件目录 | 5120 MiB |
| 数据目录 | 2048 MiB 加两份重做日志，未指定 LOG_SIZE 时每份按 4096 MiB 估算 |
| 安装临时目录 | 2048 MiB，默认 /tmp，可用 DM_INSTALL_TMPDIR 指定已存在的目录 |

这些数值是本脚本为开发机选择的预算。同一文件系统上的三项需求相加，分盘部署分别计算；尚未创建的目录按最近的现有父目录检查。使用默认参数且全部位于同一文件系统时，本地安装需有 **17 GiB** 可用空间。在线安装还需临时容纳官方发行包和解出的载荷。[达梦硬件环境需求](https://eco.dameng.com/document/dm/zh-cn/pm/installation-introduction.html) · [达梦安装临时空间说明](https://eco.dameng.com/document/dm/zh-cn/faq/faq-dm-install.html)

## 卸载单个实例或清空开发机

**只删除附加实例**时，在仓库目录中指定它的 `INSTANCE_NAME`。例如，确认 APP02 的数据已有可恢复的备份后，执行：

```bash
sudo env INSTANCE_NAME=APP02 bash uninstall-dameng-dm8-standalone-linux.sh --yes
```

卸载器先核对安装记录、目录和服务归属，再停止 APP02，清理其软件、数据、服务及凭据。**数据目录中的表也会永久删除。** 其他独立实例可继续运行。只想预览目标时，用 `--check` 替换 `--yes`。

**要清空整台开发机**，先按实例名逐个卸载附加实例，最后运行以下命令卸载首个安装及其拥有的共享资源：

```bash
sudo bash uninstall-dameng-dm8-standalone-linux.sh --yes
```

只有一个实例时，直接执行这条命令即可。还有附加实例时，脚本会在停服前退出并提示实例名。省略 `--yes` 时只预览。

**卸载前请备份软件和数据目录中的所有文件。** 这两个目录会连同内容一起删除。安装时创建的父目录和 `dmdba` 主目录仅在清空后移除，其他文件会保留。脚本仍会删除本次安装创建的账户和组，请核对保留文件的所有权。卸载中断后可重新执行原命令。只要 `dm.ini` 仍存在，就必须且只能有一项与安装记录匹配的 `INSTANCE_NAME`，重复配置也会导致卸载中止。

停服后，脚本会复核实例、安装记录、账户、组、文件和登录配置，再确认服务已停止、启动路径和单元文件未变，且没有其他服务依赖本次安装。这一步失败时保留服务注册和数据库文件，服务可能已停止。恢复 `.bash_profile` 前，脚本先在主目录内解包备份，成功后再原子替换。若重试时发现手动修改的配置，脚本会停止并保留该文件。

新版安装记录会校验账户、组和登录配置的归属标记。卸载器仍可读取原有的校验记录。请使用配套或更新版本的卸载脚本，并保留安装记录直到卸载完成。

安装器将本次创建的目录、初始凭据、安装日志、系统配置和账户归属记录在仅 root 可访问的 `/var/lib/dm8-standalone-install`。自定义软件目录、外置数据目录和实例名会从该记录读取。

卸载器核对实例、共享服务和目录身份，注销 systemd 服务，然后直接清理记录中的资源。仅本次创建的 dmdba 和 dinstall 会被删除。已有主目录的 `.bash_profile` 会恢复，用户在安装后又修改过该文件时，预检会报告冲突。下载到临时目录的介质由安装器清理，用户提供的原始介质继续保留。

**旧版安装没有归属记录**，脚本会在停服前退出。请先备份需要的数据，核对并注销该实例服务，在软件目录以 dmdba 身份交互运行厂商的 `./uninstall.sh -i`，逐个回答提示。根据厂商提示检查并运行 root 清理脚本，再根据原安装日志核对数据目录、凭据及账户的归属。[达梦命令行卸载说明](https://eco.dameng.com/document/dm/zh-cn/pm/install-uninstall.html)

## 退出码与排查

`0` 表示当前模式成功，`1` 表示通用失败。安装阶段的 `129`、`130`、`143` 分别对应挂断、中断和终止信号；外部工具还可能返回自身的退出码。查看第一条具体报错，再核对回退结果。[退出码、Description 和排查示例](docs/exit-codes.md)

## 修改和验证脚本

[源文件](src/README.md)按职责放在 `src/install/`、`src/uninstall/` 和 `src/shared/`。两条执行流程分别从各自的 `main.sh` 开始。共享模块负责安装记录、目录身份、服务归属和登录配置恢复。

修改源文件后执行下列命令，并将根目录中重新生成的脚本一起提交。目标机只需要对应的单文件脚本，无需 Ruby 或源码目录。

```bash
make build
make check
make test
```

测试使用临时目录和模拟的系统命令，无需 root。开发机需有 Make、tar、Bash、Zsh、GNU coreutils、zip、unzip 和可加载 Minitest、REXML 的 Ruby。测试覆盖管道输入、选包、安装、回退、多实例共存及卸载重试。真实介质建库和 systemd 服务仍需在独立的 Linux 开发机上验收。

## 运行测试和检查覆盖率

在 Linux 开发机准备 Bash、Zsh、GNU coreutils、zip、unzip、Ruby（含 minitest 和 rexml）、Python 3.11 以上及 Node.js 24 以上。以下命令使用临时虚拟环境安装测试依赖。

```bash
(
  set -e
  env_dir=$(mktemp -d)
  trap 'rm -rf -- "$env_dir"' EXIT
  python3 -m venv "$env_dir"
  source "$env_dir/bin/activate"
  python3 -m pip install -r tests/requirements.txt
  bash tests/coverage.sh
)
```

每个文件的行覆盖率均须达到 **95%**。缺少覆盖数据、测试失败或任一文件低于门槛时，命令返回非零退出码。PR 和触发目录同步工作流的 main 推送会执行同一检查。

- 安装和卸载脚本用 Tree-sitter 识别命令、赋值、条件测试及循环等语句的起始行，用 Bash DEBUG 记录实际执行的行号。同一行的多个命令只计一次。多行命令的解释器行号与起始行不一致时，可能计为未覆盖。内嵌 SQL、AWK 和子脚本不单独计行。Zsh 另跑功能测试。
- 目录同步脚本用 Ruby Coverage 检查 CLI，使用本地模拟的下载目录。手册脚本用 Node.js 的测试覆盖率检查，通过模拟 DOM 验证交互。
- 行覆盖率不表示所有分支都已验证。测试模拟 Linux 主机、systemd 和安装介质，真实系统的安装卸载仍需单独验证。

## 使用许可与第三方软件

许可方为 guangl。脚本、测试和文档仅授权内部开发和联调使用，禁止生产使用及对外再分发。DM8 安装介质从达梦官方获取，其使用遵循达梦随产品提供的许可条款。[查看完整许可证](LICENSE)

[仓库部署指南](docs/index.md) · [GitHub Pages 使用手册](https://guangl.github.io/dm-database-installation/)

[查看变更记录](CHANGELOG.md)
