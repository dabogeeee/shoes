# shoes

`shoes` 是一款使用 Rust 编写的高性能多协议代理服务端。本仓库在原项目基础上内置了面向 **Debian / Alpine VPS** 的全自动交互式部署与管理脚本，可一站式完成安装、证书配置、多协议开放与 **v2rayN** 订阅生成。

## VPS 一键自动部署脚本

在 **Debian** 或 **Alpine Linux** VPS 上以 `root` 执行：

```sh
curl -fsSL https://raw.githubusercontent.com/dabogeeee/shoes/master/install.sh -o install.sh && sh install.sh
```

> 首次安装完成后会自动注册全局管理指令 **`shoes-ctl`**（即使通过 `curl ... | sh` 安装也会自动落地）。

### 日常管理指令（`shoes-ctl`）

部署完成后，在 VPS 上直接输入 `shoes-ctl` 即可打开交互式管理面板：

```sh
shoes-ctl
```

菜单包含以下核心功能（修改配置后均会自动通过 `shoes check` 校验、重启服务并刷新订阅链接）：

1. **配置其他协议**：随时新增或停用 `VLESS+WS(CF)`、`AnyTLS`、`Hysteria2`、`VLESS+Reality`，完整保留已有协议的端口、UUID、密码与密钥；若新增协议需要证书而当前尚无证书，会自动引导完成证书配置。
2. **修改已配置参数**：支持单独修改**证书类型/路径/ACME 配置**、**任意协议的监听端口**（随机或手动）、**各协议详细参数**（CF 域名、优选 IP、WS 路径、密码、UUID、Reality 伪装目标与密钥等）、**节点名称前缀**，或完整重新配置。
3. **查看订阅链接**：直接展示所有已启用协议的 v2rayN 分享链接、Base64 合并订阅及需放行端口清单。
4. **检查脚本的更新**：对比远端最新版本与校验和，通过 `sh -n` 语法验证后一键更新本地 `shoes-ctl` 脚本（同时检查 `shoes` 核心二进制是否有新 Release）。
5. **运维操作**：支持查看服务状态与最近日志、重启 `shoes` 服务、更新 `shoes` 核心二进制以及彻底卸载。

也支持免菜单快捷子命令：

```sh
shoes-ctl sub      # 直接输出 v2rayN 节点链接与 Base64 订阅
shoes-ctl update   # 直接检查并更新脚本与核心
shoes-ctl status   # 查看服务状态与最近日志
shoes-ctl restart  # 校验配置并重启服务
```

### 脚本核心能力

- **系统与架构自动识别**：纯 POSIX `sh`（无需预装 bash），自动适配 Debian（`apt` + `systemd`）与 Alpine（`apk` + `OpenRC`），支持 `x86_64`、`arm64 (aarch64)`、`armv7`、`mips` / `mipsel`，下载官方 Release 并自动核验 `SHA256SUMS`。
- **灵活证书配置（基于 `shoes` 原生 `certificate_source`）**：
  - **内置 ACME 自动申请**：支持 Let's Encrypt `HTTP-01` / `TLS-ALPN-01`，实时拉取 CA 条款并自动续期热更新。
  - **自定义域名证书**：支持填写 `acme.sh` / `certbot` 路径（文件变动自动热重载）或终端粘贴 PEM（如 Cloudflare Origin CA）。
  - **自签名证书**：无需域名，自动生成 ECDSA P-256 证书；若仅启用 Reality 则自动跳过证书步骤。
- **多协议自选与端口分配**：支持单选/多选以下协议，每个协议均支持**随机可用端口**或**手动指定端口**（含占用检测与 CF 端口池适配）：
  - **VLESS + WebSocket（Cloudflare CDN）**：支持 WSS / WS 回源及 CF 优选 IP/域名。
  - **AnyTLS**：TLS 多路复用混淆（v2rayN 需配合 sing-box 内核）。
  - **Hysteria2（QUIC/UDP）**：自动配置 8 MiB QUIC UDP 缓冲区与可选 sysctl/BBR 优化。
  - **VLESS + Reality（XTLS-Vision）**：无需域名和证书，自动生成 X25519 密钥对与 ShortID。
- **直接生成 v2rayN 订阅**：自动输出各协议分享链接与合并后的 Base64 订阅内容，持久化保存在 `/etc/shoes/nodes.txt`、`/etc/shoes/subscription_base64.txt` 与 `/etc/shoes/summary.txt`。

### 可选环境变量

```sh
# 从指定仓库或指定版本安装（默认使用 cfal/shoes 最新版本 + musl 静态二进制）
SHOES_REPO=cfal/shoes SHOES_VERSION=v0.4.0 SHOES_LIBC=musl sh install.sh
```

完整使用说明、Cloudflare 配置与防火墙/安全组注意事项请阅读 [VPS_SETUP.md](VPS_SETUP.md)。

---

## 官方文档与手动快速开始

完整配置参考与协议文档请访问官方文档站：[简体中文](https://shoes-rs.github.io/zh-cn/) | [English](https://shoes-rs.github.io/)。  
仓库内的 [examples/](examples/) 目录包含各类协议的完整示例 YAML。

已安装 `shoes` 后，可直接校验并运行配置：

```sh
shoes check examples/quickstart_socks.yaml
shoes examples/quickstart_socks.yaml
```

## 支持的协议与特性

### 代理协议

- **VLESS**（支持原生 VLESS Encryption、XTLS Vision 与回落）、**VMess AEAD**
- **Hysteria2**、**TUIC v5**、**AnyTLS**、**NaiveProxy**
- **Shadowsocks**（含 2022 BLAKE3 系列）、**Trojan**、**Snell v3**
- **HTTP/HTTPS**、**SOCKS5**（含 UDP ASSOCIATE）、**Mixed**（自动识别 HTTP/SOCKS5）
- **H2MUX** 多路复用、**WireGuard**（基于 GotaTun 的用户态 TCP/UDP）与 **TUN** 透明代理

### 传输层与核心特性

- **传输与伪装**：TCP / QUIC、TLS（SNI 分流）、WebSocket（含 Early Data）、XHTTP / SplitHTTP、XTLS Reality（支持 X25519MLKEM768 混合密钥交换与可选 ML-DSA-65）、ShadowTLS v3、Sudoku TCP mask。
- **证书与运维**：命名 PEM 与共享证书源（文件热更新 + 内置 ACME HTTP-01 / TLS-ALPN-01）、配置热重载（`SIGHUP` / 文件监听）、规则分流与多跳代理链、上游分组与可选 Clash API 控制器。

## 其他安装方式

### 1. 预编译二进制

从 [GitHub Releases](https://github.com/cfal/shoes/releases) 下载对应平台归档（支持 Linux `x86_64`/`aarch64`/`armv7`/`mips`/`mipsel`、macOS Intel/Apple Silicon、Windows `x86_64`），并可使用附带的 `SHA256SUMS` 校验：

```sh
sha256sum --check --ignore-missing SHA256SUMS
```

### 2. 从源码编译

需 Rust `1.99.1` 或更高版本，在仓库根目录执行：

```sh
cargo install --path . --locked
```

> 本仓库通过 `Cargo.toml` 中的 `[patch.crates-io]` 固定了若干上游依赖补丁；依赖维护、移动端嵌入（Android/iOS FFI）及第三方许可声明见 [DEPENDENCIES.md](DEPENDENCIES.md) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

### 3. Docker

官方镜像发布于 `ghcr.io/cfal/shoes`（支持 `linux/amd64` 与 `linux/arm64`），默认读取 `/etc/shoes/config.yaml`：

```sh
docker pull ghcr.io/cfal/shoes:latest
docker run --rm --name shoes \
  --publish 127.0.0.1:1080:1080 \
  --mount type=bind,src="$(pwd)/config",dst=/etc/shoes,readonly \
  ghcr.io/cfal/shoes:latest
```

## 同类项目参考

- [apernet/hysteria](https://github.com/apernet/hysteria)
- [ihciah/shadow-tls](https://github.com/ihciah/shadow-tls)
- [SagerNet/sing-box](https://github.com/SagerNet/sing-box)
- [shadowsocks/shadowsocks-rust](https://github.com/shadowsocks/shadowsocks-rust)
- [EAimTY/tuic](https://github.com/EAimTY/tuic)
- [v2fly/v2ray-core](https://github.com/v2fly/v2ray-core)
- [XTLS/Xray-core](https://github.com/XTLS/Xray-core)
