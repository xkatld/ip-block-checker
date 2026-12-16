# ip-block-checker

轻量级 IP 连通性检测服务。部署在国内 Linux 服务器上，通过 API 检测目标 IP 和端口的 TCP 或 SSH 连通性，返回检测结果和耗时。

## 一键安装

以 root 身份运行以下命令，选择 `1` 安装：

```bash
( f=$(mktemp) || exit 1; trap 'rm -f "$f"' EXIT; curl -fsSL https://raw.githubusercontent.com/xkatld/ip-block-checker/main/install.sh -o "$f" && bash "$f" )
```

## API 使用规则

向服务的 `POST /check` 发送单个 JSON 对象。请求体最多 4096 字节，不接受未知字段。请求头使用 `Content-Type: application/json` 和 `Authorization: Bearer <密钥>`，密钥须与服务端 `api_key` 一致，`Bearer` 后留一个空格。

### 请求参数

| 必填字段 | 类型 | 规则 |
| --- | --- | --- |
| `ip` | 字符串 | 公网 IPv4，不接受域名、IPv6、私网、回环或文档示例地址 |
| `port` | 整数 | 1 至 65535，不能加引号 |
| `mode` | 字符串 | 小写 `tcp` 或 `ssh`，`ssh` 仅支持 22 端口 |

`allowed_targets` 非空时，目标必须精确匹配其中一项 `IPv4:端口`。列表为空时仍会校验地址、端口和模式。

`tcp` 只检查能否建立连接。`ssh` 还需读到有效的 SSH 2.0 或 1.99 标识，不验证登录。建立连接和读取标识共用服务端 `timeout_seconds` 设置的时限，范围为 1 至 60 秒。

### 请求示例

将示例服务地址、密钥和目标地址替换为实际值。仅使用自有测试目标。检测 TCP 时，将 `mode` 改为 `tcp`，并填写对应端口。

```bash
curl -i 'http://127.0.0.1:8080/check' \
  -H 'Authorization: Bearer example-key' \
  -H 'Content-Type: application/json' \
  -d '{"ip":"<自有公网IPv4>","port":22,"mode":"ssh"}'
```

### 响应与状态码

**HTTP 200 表示检测已完成，是否可达要看 `ok`。** `latency_ms` 是探针耗时，单位为毫秒，可能为 0。`detail` 说明检测结果。单次失败不能证明 IP 被封锁。

SSH 可达时返回 HTTP 200：

```json
{"ok":true,"latency_ms":36,"detail":"SSH可达"}
```

TCP 已连通但未读到有效 SSH 标识时也返回 HTTP 200：

```json
{"ok":false,"latency_ms":84,"detail":"TCP 已连通，未读到有效 SSH 标识"}
```

接口错误使用 `error` 字段，例如 HTTP 401：

```json
{"error":"密钥无效"}
```

| 状态码 | 含义 |
| --- | --- |
| 200 | 检测完成，包括连接超时、被拒绝或重置 |
| 400 | 请求体格式、大小、字段类型或参数值不符合要求 |
| 401 | 缺少认证信息或密钥无效，响应头包含 `WWW-Authenticate: Bearer` |
| 403 | 目标不在已配置的允许范围内 |
| 503 | 探针异常，无法得出连通性结论 |

## 回归测试

以示例请求为基准，准备允许访问的自有测试目标。每次只修改表中指定的条件，客户端超时应长于服务端检测时限。

| 场景 | 测试条件 | 预期结果 |
| --- | --- | --- |
| TCP 可达 | `tcp` 请求正常监听的端口 | 200，`ok=true`，`TCP可达` |
| SSH 可达 | `ssh` 请求返回有效 SSH 标识的 22 端口 | 200，`ok=true`，`SSH可达` |
| 认证失败 | 分别省略认证头、使用错误密钥 | 401，`密钥无效` |
| 请求体异常 | 分别添加未知字段、拼接两个对象、发送超过 4096 字节的请求体 | 400，`请求体应为单个 JSON 对象` |
| 参数异常 | 分别遗漏必填字段、使用 `127.0.0.1`、端口 0 或 65536、模式 `TCP`、`ssh` 配端口 443 | 400，返回 `error` |
| 允许范围 | 允许列表非空，使用同一公网 IPv4 下未列出的合法 TCP 端口 | 403，`目标不在已配置的允许范围内` |
| 连接被拒绝 | 目标明确拒绝 TCP 连接 | 200，`ok=false`，`目标端口未接受连接` |
| 连接超时 | 目标在检测时限内不响应建连请求 | 200，`ok=false`，`TCP 连接超时` |
| SSH 读取超时 | 22 端口接受连接后保持静默直至超时 | 200，`ok=false`，`TCP 已连通，未读到有效 SSH 标识` |

重复请求时，检查每次 200 响应的 `ok` 为布尔值、`latency_ms` 为非负整数、`detail` 与检测结果一致。耗时可随网络状况变化，不要求每次相同。
