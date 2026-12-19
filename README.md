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

当前阶段：交互菜单与 SSH 安全基线重建中。

已实现：
- 一级菜单动态显示 SSH 认证、root 公钥条目、Fail2ban 与防火墙检测状态。
- SSH、防爆破、防火墙二级菜单及返回逻辑。
- 手机 SSH 公钥导入（格式校验、重复指纹检测、权限设置和原文件备份）。
- root 仅密钥登录策略应用流程：先验证指定隧道账号的密码认证有效值，备份 /etc/ssh，设置 180 秒 systemd 自动回滚，验证 sshd 配置后重载；必须由用户另开会话实测三项登录并明确确认，才取消回滚。
- 防火墙与 Fail2ban 菜单目前只读，不会自动启停或改规则。

限制：
- 以上变更流程尚未在真实 Debian/Ubuntu VPS 上完成端到端测试。
- 公钥条目存在不等于密钥登录已验证成功。
- root 策略应用前必须指定真实隧道账号；若该账号密码认证不是 yes，程序会拒绝修改。
- 自动回滚依赖 systemd/systemd-run；不支持时拒绝应用。
- 目前尚未实现完整防火墙规则编辑、Fail2ban 配置管理和完整跨版本 CI。

## 隔离集成测试

在**可销毁的 Debian 12/13 或 Ubuntu 22.04/24.04 测试虚拟机**中，以 root 执行：

    bash tests/integration_debian_ubuntu.sh

该脚本会只读检查当前 sshd 配置，并在 /tmp 创建测试文件、归档及一个约 5 秒后执行的临时 systemd timer。它不会编辑 /etc/ssh、重载/重启 SSH，也不会更改防火墙或隧道服务。脚本结束会清理临时文件和测试 unit。

注意：该脚本只是 systemd/归档集成冒烟测试，不等于完整 SSH 远程认证测试，也不证明 ANQ 正式策略应用函数的全部回滚分支正确。不要在生产 VPS 上运行；应先在快照可恢复的独立测试 VM 中执行。

## 安装
    git clone https://github.com/zhgddm/anq.git
    cd anq
    sudo bash install.sh

安装器只部署 ANQ 文件，不会修改 sshd、防火墙或隧道服务。SSH 配置仅在用户进入菜单并明确确认后才会尝试修改。

## 安全边界
ANQ 不会修改 TDZ-11 仓库，也不会主动更改现有隧道账号、端口、服务或配置。任何 SSH 策略应用动作都必须经过预检查、备份、配置验证和显式确认。

## License
MIT
