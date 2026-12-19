# ANQ — SSH 安全与主机管理

ANQ 是独立的 Debian / Ubuntu 主机安全管理工具，不依赖 TDZ、SSS、SUI 或任何隧道面板。

## 设计原则
- **不破坏现有 SSH 隧道账号**：保留普通用户密码认证；root 仅允许密钥认证通过 PermitRootLogin prohibit-password 实现，不全局关闭 PasswordAuthentication。
- **先检查、后变更**：变更前备份；语法检查失败不重载；提供回滚路径。
- **不擅自接管防火墙**：识别 UFW、firewalld、nftables、iptables；未确认规则前不清空、不重置。
- **可审计**：模块化 shell 代码、测试与操作日志。
- **目标兼容**：Debian 12/13、Ubuntu 22.04/24.04，需以实际测试结果为准。

## 当前状态
这是 ANQ 的重建起始版本，不是旧仓库代码恢复。旧代码已删除；本仓库中的实现将逐步重新编写并测试。

当前阶段：安装器事务、文件归属清单、Debian/Ubuntu 容器测试矩阵建设中；真实 VPS 端到端测试尚未开始。

已实现：
- 一级菜单动态显示 SSH 认证、root 公钥条目、Fail2ban 与防火墙检测状态；新增系统环境与依赖只读检查入口，以及主机安全基线只读检查入口。
- SSH、防爆破、防火墙二级菜单及返回逻辑。
- 手机 SSH 公钥导入（格式校验、重复指纹检测、权限设置和原文件备份）。
- root 仅密钥登录策略应用流程：通过事务协调器执行备份、180 秒自动回滚、候选配置检查、原子安装、有效配置验证、SSH 重载和二次会话确认；回滚服务与确认共用状态文件和 flock 锁；回滚失败时进入 rollback_failed 并尝试每 60 秒重试。
- SSH 配置布局检查：从 `sshd_config` 开始递归检查实际引用的 Include/drop-in（包括 Debian/Ubuntu 常见的 `sshd_config.d`）；不扫描 SSH 客户端 `ssh_config`。发现 sshd 配置中的 Match、被 Include 引用的符号链接、引号形式 Include 或指向 `/etc/ssh` 之外的 Include 时 fail closed；与配置无关的主机密钥链接不会单独阻止检查。部分 OpenSSH 版本会将 `prohibit-password` 在 `sshd -T` 输出中规范化为旧别名 `without-password`；ANQ 将两者视为相同的 root 密码禁用策略。
- 公钥导入会拒绝 authorized_keys 符号链接/非普通文件，使用同目录临时文件与原子替换，避免覆盖硬链接指向的其他文件；原文件先备份。
- 防火墙只读审计：查看 IPv4/IPv6 iptables 过滤链策略与端口/NAT 规则、nftables base chain/hook/policy 与 NAT 规则、本机 TCP/UDP 监听套接字；提供同协议同端口多监听提示，但不把多条记录直接判定为冲突；命令设有超时保护，不执行规则变更。
- Fail2ban 审计与受控操作：检测服务与客户端响应，读取已加载 jail、各 jail 失败/封禁统计及封禁 IP，并执行 fail2ban-client -t 配置语法检查；新增运行时只读读取 jail 的 bantime、findtime、maxretry、ignoreip 参数，并预览 jail.local、fail2ban.local 与 jail.d/fail2ban.d 覆盖文件（跳过符号链接、非普通文件及超过 256 KiB 的文件；单文件最多显示 300 行）；支持对 /etc/fail2ban 下 fail2ban.local、jail.local、fail2ban.d/*.conf、jail.d/*.conf 普通覆盖文件创建 gzip 归档备份（不递归打包默认配置和其他目录；跳过符号链接/非普通覆盖文件；需输入 BACKUP FAIL2BAN，备份目录 0700、归档文件 0600、临时文件验证后原子发布）及只读列出备份、检查 gzip tar 目录完整性并显示 SHA-256；可选择备份并预览归档条目，拒绝绝对路径、路径穿越、目录外条目、重复路径、符号链接/硬链接/特殊文件成员及符号链接备份；预览仅列出 fail2ban.local、jail.local、fail2ban.d/*.conf、jail.d/*.conf 作为恢复候选，不覆盖默认配置和其他目录；新增受控恢复入口：仅替换归档中列出的普通覆盖文件，不删除归档中不存在的现有配置；恢复前暂存当前文件、逐文件同目录原子替换、执行 fail2ban-client -t，失败时回滚已替换文件并再次验证；使用 flock 防止 ANQ 恢复并发；每次原子替换前将 EXIST/NEW 意图写入权限为 0600 的日志并同步落盘；新增中断事务恢复入口，可在脚本被中断或 VPS 重启后按日志逆序恢复原配置；若回滚无法完成或验证仍失败，会保留权限为 0700 的事务目录及原配置快照供人工恢复；需要 root 和完整确认语句，不会自动重启 Fail2ban；新增受控 reload：要求 systemd 服务 active、客户端 ping 正常、读取当前 jail 列表成功、磁盘配置 `fail2ban-client -t` 通过，并输入 `RELOAD FAIL2BAN`；重载前展示当前运行 jail 与磁盘覆盖文件 SHA-256 指纹，明确这不是完整内存配置 diff；reload 后复查 ping 与 jail 状态，失败不自动 restart；与配置恢复共用 flock 锁；进程被强制终止或主机断电时仍不能保证自动回滚，因此应先确保有 VPS 快照/控制台；手动封禁/解封要求 jail 已加载、IP 格式有效、状态符合预期，并输入包含 jail 与 IP 的完整确认语句；封禁时会阻止封禁 SSH_CONNECTION 中识别到的当前 SSH 来源 IP，操作后复查 jail 状态。不会启停服务或修改 Fail2ban 配置。
- 主机安全基线检查（只读）：列出 UID 0 账号并提示额外 UID 0 账号；仅显示空密码字段账号名称、不读取或输出密码哈希；检查 passwd/shadow/group/gshadow 文件权限；读取 sshd `-T` 有效参数并提示 root 密码登录、空密码认证等明显风险；统计最近 24 小时 SSH 认证失败事件数量，不输出来源 IP。全程不修改账号、文件、服务或防火墙；全局 `PasswordAuthentication yes` 会作为提示而非直接判定风险，以保留普通 SSH 隧道账号密码登录。\n- 系统环境检查读取 `/etc/os-release`，识别 Debian 12/13、Ubuntu 22.04/24.04，显示 PID 1/systemd、systemd-run、SSH 服务状态及 SSH、Python、flock 等核心命令和防火墙/Fail2ban 可选命令是否存在；缺少命令时提示 Debian/Ubuntu 对应软件包名称，但不执行 apt 安装、不启停服务、不修改系统配置。\n- 防火墙菜单目前提供只读审计，不编辑或清空规则。Fail2ban 菜单包含只读检查，以及必须逐项完整确认的手动封禁/解封、覆盖配置备份/恢复和受控 reload；不会自动执行这些变更，也不会自动 restart。

限制：
- 以上变更流程尚未在真实 Debian/Ubuntu VPS 上完成端到端测试。GitHub Actions 已执行 shell 语法检查、安装/卸载隔离测试、SSH 事务测试、防火墙审计测试、Fail2ban 审计测试，以及安装器故障注入测试；另增加 Debian 12/13、Ubuntu 22.04/24.04 容器矩阵，对系统识别、安装器和审计测试进行跨发行版验证。容器测试不等于真实 systemd timer 或远程 SSH 登录已验证；发行版矩阵使用真实 `sshd -t` / `sshd -T -C` 检查 ANQ 候选配置，验证 root 策略覆盖和普通用户密码认证配置保持不变。另增加 Ubuntu 22.04/24.04 一次性 GitHub VM 集成任务，尝试验证真实 systemd transient timer、隔离 loopback sshd、临时 UID 0 测试账号的公钥登录/密码拒绝及普通测试账号密码登录；该任务不改 VM 的 `/etc/ssh`、root 密码或主 SSH 服务。
- 公钥条目存在不等于密钥登录已验证成功。
- root 策略应用前必须指定真实隧道账号；若该账号密码认证不是 yes，程序会拒绝修改。
- 自动回滚依赖 systemd/systemd-run；不支持时拒绝应用。
- 目前尚未实现防火墙规则编辑、端口/转发冲突的自动判定、Fail2ban jail/动作配置编辑。Fail2ban 已支持创建、列出、预览及受控恢复覆盖配置；恢复失败会尝试自动回滚，但进程被强制终止或主机断电时不能保证事务回滚，因此应先确保有 VPS 快照/控制台；Fail2ban 配置检查仅调用 fail2ban-client -t，不会自动修复配置；本地覆盖配置预览只显示常见 local/drop-in 文件，不解析配置优先级、不推断最终生效值；jail 参数查看通过 fail2ban-client get 读取运行时值，个别版本或 jail 不支持的项目会显示读取失败/不可用，不推断配置文件优先级。手动封禁/解封依赖 SSH_CONNECTION 环境变量识别当前连接来源；若该变量不可用，无法提供当前 SSH 来源 IP 的防误封保护，操作前必须自行核对管理 IP。当前防火墙审计只展示本机可见规则与监听，不会判断云厂商安全组或上游 NAT。

## 隔离集成测试

仅在**可销毁且有快照的 Debian 12/13 或 Ubuntu 22.04/24.04 测试虚拟机**中，以 root 执行：

    ANQ_DISPOSABLE_VM=YES bash tests/integration_debian_ubuntu.sh

需要预先安装 `openssh-server`、`openssh-client`、`sshpass`、`python3`、`systemd` 等依赖。脚本会：
- 只读检查宿主机 sshd 配置，不重载宿主机 SSH；
- 在 /run 下建立测试归档，并通过真实 systemd transient timer 执行测试恢复；
- 创建临时测试用户和独立 loopback sshd（随机高端口，只监听 127.0.0.1），用临时密钥验证 root 公钥登录；
- 通过独立 sshd 的有效配置确认 root 使用 prohibit-password 策略，并实际验证普通测试用户密码登录；
- 退出时删除临时测试用户、停止测试 sshd 和 systemd unit、清理临时文件。

**重要：** 当前脚本不读取、不修改或恢复宿主机 root 密码，也不修改宿主机 /etc/ssh 或重载宿主机 SSH 服务。它仍会创建临时系统用户、启动 loopback 测试 sshd 和 systemd transient timer，因此仍只允许在可销毁测试 VM 执行，绝不能在生产 VPS 执行。root 等价权限通过临时 UID 0 测试别名账号验证，不修改宿主机 root 密码。它也不证明 ANQ 正式策略应用函数的全部失败/回滚分支正确。
## 安装
    git clone https://github.com/zhgddm/anq.git
    cd anq
    sudo bash install.sh

安装器会先校验源文件和目标路径，准备完整的新文件载荷并备份将被覆盖或清理的 ANQ 文件，再逐文件原子发布；若发布阶段命令失败，会尝试逆序恢复旧文件。回滚失败时保留事务快照并提示人工处理。安装器在安装目录写入 `.anq-manifest`，仅登记菜单和 lib 下由 ANQ 安装的相对文件路径。升级时只会清理旧清单登记、且新版本已不再提供的文件；未登记文件、logs/、backups/ 和其他用户数据不会被清理。旧版本没有清单时采取保守兼容策略：首次升级不猜测旧模块归属，只创建新清单。清单存在符号链接、非法路径、重复路径或目标对象不安全时，升级直接拒绝。卸载器优先依据清单识别 ANQ 程序文件；没有清单的旧安装才使用固定旧文件白名单。此机制可处理常规命令失败，但不能保证断电、内核崩溃或强制终止时跨多个文件的全局原子性；升级前仍建议先做 VPS 快照。安装器只部署 ANQ 文件，不会修改 sshd、防火墙或隧道服务。SSH 配置仅在用户进入菜单并明确确认后才会尝试修改。

### 卸载

在仓库目录执行：

    sudo bash uninstall.sh

卸载器会先列出将删除的 ANQ 程序文件，必须输入 `UNINSTALL ANQ` 才会执行。它优先读取 `.anq-manifest`，仅删除清单登记的菜单和模块、启动命令及清单本身；没有清单的旧安装才使用固定旧文件白名单。删除前会把所有现存目标复制到权限为 0700 的临时事务目录；若删除过程中命令失败，会尝试恢复已删除文件，恢复失败时保留快照供人工处理。它会保留 `logs/`、`backups/`、未登记文件及其目录，不会删除 SSH、Fail2ban、防火墙、系统服务或隧道配置。若安装目录、模块目录或目标文件存在符号链接/非普通文件，会在删除前拒绝操作。卸载后可人工检查并决定是否清理保留的数据目录。

## 安全边界
ANQ 不会修改 TDZ-11 仓库，也不会主动更改现有隧道账号、端口、服务或配置。任何 SSH 策略应用动作都必须经过预检查、备份、配置验证和显式确认。

## License
MIT

### SSH 配置故障注入测试（无需独立 VPS）

在当前仓库目录执行：

    bash tests/test_ssh_faults.sh

该测试只在临时目录中创建测试配置，并通过 PATH 下的命令替身模拟 `cp` 元数据复制失败、候选内容写入失败和原子重命名失败。每种失败都检查原始目标文件保持不变，并检查临时文件被清理。它不会读取或修改宿主机 SSH 配置，也不会调用 systemd 或重载 SSH。

主测试 `bash tests/test_ssh_auth.sh` 也会自动运行这组故障注入测试。注意：这些测试覆盖的是原子替换辅助函数，不等同于对正式策略应用器的备份、计时器、回滚脚本全流程进行动态测试。


### SSH 策略事务故障注入测试（无需独立 VPS）

运行：

    bash tests/test_ssh_transaction.sh

或运行完整主测试：

    bash tests/test_ssh_auth.sh

该测试通过回调替身验证事务阶段顺序及失败处理：备份失败、计时器启动失败、候选配置准备失败、配置安装失败、有效配置验证失败、SSH 重载失败、立即回滚失败和确认失败。它只记录临时测试事件，不调用真实 systemd、sshd 或主机配置。

**重要限制：** 事务协调器已接入 ssh_apply_root_key_policy() 的生产执行路径；回滚 timer、即时回滚和用户确认共用事务状态与 flock 锁。现有测试仍是回调替身、静态检查和临时目录测试，尚未在真实 systemd 环境验证 timer/service 的完整生命周期，也未实测远程认证，因此菜单策略应用仍禁止在生产 VPS 上使用。


### 回滚与确认互斥锁测试

`tests/test_ssh_lock.sh` 使用临时目录、并发子进程和 `flock` 实际制造两种锁竞争顺序：回滚先取得锁时确认必须失败；确认先取得锁时排队的回滚必须读取 `confirmed` 状态并退出。测试还覆盖回滚失败状态和安装前 `aborted` 状态。主测试 `tests/test_ssh_auth.sh` 会自动运行该测试。

注意：事务状态与锁现已用于正式回滚脚本、即时回滚和确认流程。缺失状态文件会 fail closed。测试覆盖回滚先取得锁、确认先取得锁及回滚失败；但真实 systemd timer/service 和 SSH 远程登录尚未完成端到端验证，菜单策略应用仍不可用于生产。


### Fail2ban 运行诊断

新增菜单第 14 项，只读检查 systemd 服务状态、客户端连接、已加载 jail 数量、各 jail 的失败/封禁计数，并从最近日志中筛选 warning/error/failed/traceback/exception（最多 20 行）。无法读取的字段会明确提示，不会把缺失字段当作零封禁；不自动修复、不修改配置、不封禁/解封、不 reload/restart。日志与状态可能包含 IP、路径等敏感信息，分享前应先检查并脱敏。
