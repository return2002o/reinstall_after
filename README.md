# reinstall_after

配合 [bin456789/reinstall](https://github.com/bin456789/reinstall) 重装纯净 Linux 系统后的**通用交互式安全加固脚本**，适用于各类 VPS 与轻量云服务器。

- **适用系统**：Ubuntu 最新 LTS（22.04 / 24.04 / 26.04+，兼容 `--minimal`）/ Debian 12+
- **支持架构**：`x86_64` / `ARM64`

---

## 一、重装纯净系统

1. 下载并执行 `reinstall.sh`（过程中按提示设置临时 `root` 密码，用于重装后首次登录）：

```bash
curl -O [https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh](https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh) || wget -O ${_##*/} $_
bash reinstall.sh ubuntu --minimal
```

2. 重启后重新连接 SSH，查看 DD 重装实时日志：

```bash
tail -fn+1 /reinstall.log
```

---

## 二、执行安全加固脚本

> **注意**：脚本包含交互式菜单与输入校验，请先下载再执行，**切勿使用 `curl ... | bash` 管道运行**。

### 推荐方式（保留脚本，方便后期收口临时端口或安全体检）

```bash
curl -sSO [https://raw.githubusercontent.com/return2002o/reinstall_after/main/nopassword.sh](https://raw.githubusercontent.com/return2002o/reinstall_after/main/nopassword.sh) && bash nopassword.sh
```

### 一次性方式（执行完自动删除脚本）

```bash
curl -sSO [https://raw.githubusercontent.com/return2002o/reinstall_after/main/nopassword.sh](https://raw.githubusercontent.com/return2002o/reinstall_after/main/nopassword.sh) && bash nopassword.sh && rm -f nopassword.sh
```

---

## 三、核心功能（V6.0）

- **SSH 深度加固**：支持手动粘贴、从 GitHub 账号拉取（`github.com/<user>.keys`）或沿用已有公钥；递归清洗 `/etc/ssh/sshd_config` 与 `sshd_config.d/`（含子目录）下的所有密码登录残留配置，写入 `cloud-init` 防重启回弹规则；修改前自动备份至 `/var/backups/`，重启前执行 `sshd -t` 校验（失败自动回滚），重启后通过 `sshd -T` 做终态断言。
- **UFW 防火墙白名单**：默认拒绝全部入站，按需放行 SSH、`80/443` 及自定义/临时端口（如 1Panel 安装端口 `9527`），支持后续一键关闭收口。
- **Fail2ban 主动防护**：自动适配 `systemd` 日志源（兼容 Ubuntu `--minimal` 无 `auth.log` 环境），联动 UFW 封禁并开启递增封禁时长（最长 7 天）。
- **轻量机增强项（均可选）**：按物理内存自动推荐并创建 Swap（兼容 Ext4 / XFS / Btrfs）、`journald` 日志体积限额（150MB / 14天）、BBR 拥塞控制与防 SYN Flood 内核参数、`Asia/Shanghai` 时区以及 `unattended-upgrades` 自动安全补丁更新。

---

## 四、交互菜单说明

运行 `bash nopassword.sh` 后按需选择对应模块：

| 选项 | 功能 | 典型场景 |
| :--- | :--- | :--- |
| **1** | 完整初始化安全加固 | 新机或刚重装完系统时一键加固 |
| **2** | UFW 端口管理与收口 | 临时放行端口，或 1Panel 配好域名反代后关闭 `9527` |
| **3** | 仅加固 SSH 与追加公钥 | 已有环境的机器追加备用公钥或排查密码登录残留 |
| **4** | 服务器安全状态体检 | 一键查看 `sshd -T` 生效策略、密码配置残留扫描、UFW / Fail2ban / Swap / BBR 状态 |

---

## 五、加固后必查事项

1. **双窗口验证 SSH（切勿直接关闭当前终端）**
   - 测试密钥正常登录：
```bash
ssh -p <端口> root@<服务器IP>
```
   - 测试密码已被彻底封死（预期返回 `Permission denied (publickey).`）：
```bash
ssh -p <端口> -o PubkeyAuthentication=no root@<服务器IP>
```
2. **云端防火墙同步**：确保云厂商控制台外层安全组/防火墙仅放行与 UFW 一致的端口。
3. **面板端口收口流程**（如 1Panel）：初始化时临时放行 `9527` → 部署面板并配好域名反代（开启 WebSocket 与域名绑定）→ 再次运行 `bash nopassword.sh` 选 **`2`** 删除 `9527` → 同步在云厂商控制台删除 `9527` → 删除本地脚本 `rm -f nopassword.sh`。
4. **Docker 端口规范**：后续部署容器应用时，宿主机映射请仅绑定 `127.0.0.1` 或走 Docker 内网并统一由反代出口，防止 Docker 改写 `iptables` 绕过 UFW。
