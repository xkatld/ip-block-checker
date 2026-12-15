# ip-block-checker

在国内 Linux 服务器上运行的 TCP 和 SSH 连通性检测后端。`POST /check` 返回当前出口到指定端口的检测结果。一次连接失败不足以判定 IP 被墙，建议结合境外直连结果判断。

## 一键部署

在服务器上以 root 身份运行以下命令，选择 **1 安装、2 更新、3 卸载**：

```bash
( f=$(mktemp) || exit 1; trap 'rm -f "$f"' EXIT; curl -fsSL https://raw.githubusercontent.com/xkatld/ip-block-checker/main/install.sh -o "$f" && bash "$f" )
```

适用环境：Linux AMD64 或 ARM64、systemd 247 及以上、Bash、curl、Python 3、ss、flock 和 GNU coreutils。服务器需能访问 GitHub，仓库需已有[正式发布版本](https://github.com/xkatld/ip-block-checker/releases/latest)。

- **安装**：输入监听端口，默认 `8080`，被占用时重新询问。再输入允许检测的自有公网 `IPv4:端口`，多个目标用空格分隔。安装完成后显示自动生成的 API Key，请妥善保存。
- **更新**：立即检查最新版本。已安装时再次选择安装也会直接检查更新，保留端口、密钥和目标清单。后台每小时自动检查并更新，下载后校验 SHA-256，新程序启动失败时回滚。
- **卸载**：输入 `y` 确认后，停止后台服务及定时器，删除程序、配置和密钥。

服务由 systemd 托管，开机自启，监听 `0.0.0.0`。后端原生接口为 HTTP。公网使用时请通过 HTTPS 反向代理接入，限制后端端口只允许代理访问，避免明文传输密钥。脚本不会修改防火墙和云安全组。

## 管理服务

配置文件为 `/opt/ip-block-checker/config.yaml`，修改后重启服务。安装后可直接运行本地管理脚本：

```bash
bash /opt/ip-block-checker/install.sh
```

| 操作 | 命令 |
| --- | --- |
| 查看状态 | `systemctl status ip-block-checker` |
| 重启服务 | `systemctl restart ip-block-checker` |
| 查看日志 | `journalctl -u ip-block-checker -n 50` |
| 查看下次更新检查时间 | `systemctl list-timers ip-block-checker-update.timer` |

## 调用接口

将示例中的域名、密钥和文档占位地址替换为实际值。目标必须在 `allowed_targets` 中，`tcp` 可检测登记的端口，`ssh` 仅支持 22 端口。

```bash
curl -sS https://checker.example.com/check \
  -H 'Authorization: Bearer YOUR_API_KEY' \
  -H 'Content-Type: application/json' \
  -d '{"ip":"203.0.113.10","port":22,"mode":"ssh"}'
```

```json
{"ok":true,"latency_ms":138,"detail":"SSH可达"}
```

HTTP 200 表示检测完成，是否可达看 `ok`。401 表示密钥错误，403 表示目标未登记，503 表示探针异常。

## 自动发布

GitHub Actions 从首次加入发布工作流的 `main` 主线提交开始计数。每个主线提交分配一个版本，一次推送多个提交时按顺序构建。合并提交计为一个版本。

版本示例：`v1.0.0` → `v1.0.1` → … → `v1.0.9` → `v1.1.0`。每个版本包含 Linux AMD64、ARM64 二进制和 `SHA256SUMS`。仓库需启用 Actions 并允许工作流写入仓库内容。
