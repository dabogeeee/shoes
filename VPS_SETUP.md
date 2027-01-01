# shoes VPS 自动化部署脚本说明

[install.sh](install.sh) 是面向 **Debian** 与 **Alpine Linux** VPS 的零 bash 依赖（纯 POSIX `sh`）一键交互式部署与管理脚本，依据本仓库 `docs/` 与源码配置结构自动完成安装、证书配置、多协议生成、服务托管与 **v2rayN** 订阅链接输出。

## 快速开始

在 Debian 或 Alpine VPS 上以 `root` 运行：

```sh
curl -fsSL https://raw.githubusercontent.com/dabogeeee/shoes/master/install.sh -o install.sh
sh install.sh
```

> 首次部署完成后，脚本会自动将自身持久化至 `/etc/shoes/install.sh`（状态保存在 `/etc/shoes/state.env`），并注册全局管理命令 **`shoes-ctl`**。

### 日常管理指令 (`shoes-ctl`)

随时在 VPS 上执行 `shoes-ctl` 打开交互式菜单：

| 菜单编号 | 功能 | 说明 |
| --- | --- | --- |
| `1` | **配置其他协议** | 新增或停用 `VLESS+WS(CF)`、`AnyTLS`、`Hysteria2`、`VLESS+Reality`，保留现有协议参数不变；新增需证书协议时自动补充证书配置 |
| `2` | **修改已配置参数** | 精准修改证书配置、单个协议端口（随机/手动）、协议详细参数（域名/优选IP/路径/密码/UUID/Reality 伪装与密钥）、节点前缀，或完整重配 |
| `3` | **查看订阅链接** | 输出所有 v2rayN 节点分享链接、Base64 合并订阅文本与端口放行清单 |
| `4` | **检查脚本的更新** | 拉取远端脚本并校验语法与 SHA-256，一键更新 `shoes-ctl`（并顺带检查 `shoes` 核心版本） |
| `5`–`8` | **运维管理** | 查看服务状态与最近日志、重启服务、更新 `shoes` 核心二进制、彻底卸载 |

快捷子命令（无需进入菜单）：

```sh
shoes-ctl sub      # 查看订阅链接与 Base64 订阅
shoes-ctl update   # 检查脚本与核心更新
shoes-ctl status   # 查看服务运行状态与日志
shoes-ctl restart  # 校验配置并重启 shoes 服务
```

### 可选环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `SHOES_REPO` | `cfal/shoes` | 下载预编译 Release 的 GitHub 仓库（若本 fork 发布 Release，可改为 `dabogeeee/shoes`） |
| `SHOES_VERSION` | `latest` | 指定版本（如 `v0.4.0`） |
| `SHOES_LIBC` | `musl` | Linux 目标 libc；默认 `musl` 静态链接以兼容所有 Debian 10/11/12/13 与 Alpine，Debian 也可设为 `gnu` |
| `SHOES_SCRIPT_URL` | `https://raw.githubusercontent.com/dabogeeee/shoes/master/install.sh` | `shoes-ctl` 检查更新与更新自身使用的脚本源 URL |

## 功能一览

1. **系统与架构检测**
   - 系统：自动识别 **Debian**（`apt` + `systemd`）与 **Alpine**（`apk` + `OpenRC`）。
   - 架构：支持 `x86_64`、`aarch64`/`arm64`、`armv7l`、`mips` / `mipsel`。
   - 完整性校验：下载官方 Release 后自动核对 `SHA256SUMS`。
   - 双栈监听适配：自动检测内核 IPv6 与 `bindv6only`，避免在纯 IPv4 或 `bindv6only=1` VPS 上启动失败。

2. **证书配置（基于 `shoes` 原生 `certificate_source`）**
   - **内置 ACME 自动申请（Let's Encrypt）**：实时拉取 CA 的 `meta.termsOfService` 供确认，支持 `HTTP-01`（全协议可用）与 `TLS-ALPN-01`（需外层 TCP 443 直达），自动管理 `0700` 权限状态目录并自动续期热更新。
   - **已有 / 粘贴域名证书**：支持填写 `acme.sh` / `certbot` 路径（`shoes` 自动监控文件变化热更新）或终端直接粘贴 PEM（适合 Cloudflare Origin CA 证书），并内置 OpenSSL 匹配与有效期校验。
   - **自动生成自签名证书**：无需域名，自动签发符合 `shoes` 严格解析要求的 ECDSA P-256 + SHA-256（含 SAN）证书，直连节点自动附加 `insecure=1`。
   - 若仅启用 **Reality**（或明文 WS），自动跳过证书配置。

3. **支持多选的代理协议与端口策略**
   - **VLESS + WebSocket（走 Cloudflare CDN）**：支持 WSS（TLS 回源）与 WS（明文 HTTP 回源），支持填写 **CF 优选 IP / 优选域名**；随机端口自动从 Cloudflare 官方支持端口池（HTTPS：`443/2053/2083/2087/2096/8443`；HTTP：`80/8080/8880/2052/2082/2086/2095`）抽取，手动填非标端口会提醒配置 CF Origin Rule。
   - **AnyTLS**：外层 TLS + `anytls` 多路复用混淆，支持随机或自定义 TCP 端口。
   - **Hysteria2**：QUIC/UDP 传输 + `alpn: ["h3"]`，支持随机或自定义 UDP 端口（可与 TCP 端口同号），自动配置 8 MiB `quic_socket_buffer` 与 sysctl UDP 缓冲区。
   - **VLESS + Reality（默认开启 XTLS-Vision）**：调用 `shoes generate-reality-keypair` 自动生成 X25519 密钥对、随机 `short_id` 与 UUID，可自定义伪装目标 SNI（默认 `www.microsoft.com`）。

4. **v2rayN 订阅输出与持久化**
   - `/etc/shoes/nodes.txt`：所有启用协议的分享链接（`vless://`、`anytls://`、`hysteria2://`），全选复制后在 v2rayN 按 `Ctrl+V` 即可批量导入。
   - `/etc/shoes/subscription_base64.txt`：标准单行 Base64 合并订阅内容。
   - `/etc/shoes/summary.txt`：完整部署摘要、需放行端口清单与使用说明。

## 重要注意事项

- **云厂商安全组**：脚本可协助放行本机 UFW / iptables，但 AWS / Oracle / GCP / 阿里云等云控制台安全组仍需手动放行对应 TCP/UDP 端口。
- **Cloudflare 橙云与直连协议共存**：AnyTLS、Hysteria2 和 Reality 无法通过 Cloudflare 橙云代理；如果主域名开启了橙云，直连协议在订阅链接中的「连接地址」应填写 VPS 公网 IP 或单独的灰云直连域名（SNI 保留证书域名，依旧可以通过严格证书校验）。
- **v2rayN 内核选择**：VLESS+WS 与 VLESS+Reality 支持 Xray-core 与 sing-box；**AnyTLS 需在 v2rayN 中使用 sing-box 核心**（推荐 v2rayN 7.x + sing-box >= 1.12）；**Hysteria2** 使用 sing-box 或 Hysteria2 核心。
- **系统时间同步**：`shoes` 对证书有效期严格校验，且 Reality 默认允许最大 60 秒时钟偏差，请确保 VPS 的 NTP 时间同步正常。
