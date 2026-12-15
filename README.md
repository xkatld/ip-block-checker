# ip-block-checker

轻量级 IP 连通性检测服务。部署在国内 Linux 服务器上，通过 API 检测目标 IP 和端口的 TCP 或 SSH 连通性，返回检测结果和耗时。

## 一键安装

以 root 身份运行以下命令，选择 `1` 安装：

```bash
( f=$(mktemp) || exit 1; trap 'rm -f "$f"' EXIT; curl -fsSL https://raw.githubusercontent.com/xkatld/ip-block-checker/main/install.sh -o "$f" && bash "$f" )
```
