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

当前阶段：SSH 认证安全基线与项目骨架。防火墙管理、Fail2ban、密钥管理、备份恢复和完整测试套件会分阶段加入。

## 安装
    git clone https://github.com/zhgddm/anq.git
    cd anq
    sudo bash install.sh

目前安装器只部署 ANQ 文件，不会修改 sshd、防火墙或隧道服务。

## 安全边界
ANQ 不会修改 TDZ-11 仓库，也不会主动更改现有隧道账号、端口、服务或配置。任何 SSH 策略应用动作都必须经过预检查、备份、配置验证和显式确认。

## License
MIT
