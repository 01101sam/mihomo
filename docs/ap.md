# mihomo ap 子命令

affordable-proxy 用这组子命令替代 `sing-box tools fetch`、`sing-box check` 等工具。
它们只解析配置、读本地文件，不启动任何监听器（端口、tun、DNS 服务）。

通用约定：

- `-d` / `-f` 的含义与 `mihomo -d -f` 相同：`-d` 是配置目录（provider 的相对路径相对它解析），`-f` 是配置文件；相对路径相对当前目录。
- 结果写 stdout，日志和错误写 stderr（日志级别固定为 warning）。
- 退出码：0 成功；1 执行失败（网络、文件、配置内容）；2 参数或输入不合法。
- 参数可以和位置参数交错，例如 URL 写在最前面也可以。

## 相对上游的行为补丁

这些补丁改的是 mihomo 主程序的行为，不需要子命令：

- **CONNECT 拨号后才回 200**（http 监听器、mixed 监听器的 HTTP 分支，包括 `listeners[]` 里的 http / mixed）：路由并拨号成功后才写 `HTTP/1.x 200 Connection established`；拨号失败回 `502 Bad Gateway`，规则命中 REJECT / REJECT-DROP（或自定义的 reject 型出站）回 `403 Forbidden`，正文为空，随后关闭连接。拨号失败前上游的重试逻辑不变，本地端口拒绝连接时大约 3 秒后才回 502。例外：开启了 sniffer 时仍在嗅探前先回 200（嗅探要读客户端首包，客户端收到 200 才会发）。对需要握手的出站（vmess、vless 等 early conn），"拨号成功"只代表连上了节点服务器。
- **监听失败退出**：设置环境变量 `AP_EXIT_ON_LISTEN_ERROR=1` 时，任何监听器（`port`、`socks-port`、`mixed-port`、`listeners[]`、tun 等）绑定失败，都会把原始错误写到 stderr（例如 `Start Mixed(http+socks) server error: listen tcp 127.0.0.1:7890: bind: address already in use`）并以退出码 1 退出。只在启动时（第一次应用配置）生效：热重载时退出会断开所有连接，而且新旧监听器交接时进程自己占着端口也会被误判，所以重载时和上游一样只记日志，调用方要自己确认新端口已在监听。`external-controller` 和 `dns.listen` 绑定失败不在此列。不设置时和上游一样只记日志、继续运行。
- **HTTP 入站认证一律 407**：凭据缺失、用户名不存在、密码错误、格式错误都回 `407 Proxy Authentication Required` 并带 `Proxy-Authenticate: Basic`（上游对错误凭据回 403）。

## fetch

```
mihomo ap fetch -d <dir> -f <config> -p <proxy|group> [--timeout 15s] <url>
```

经配置里的某个代理或代理组 GET `url`，把响应正文写到 stdout。用来测试一个还没保存的节点。

- 只解析 `proxies`、`proxy-providers`、`proxy-groups`，其余段（rules、dns、listeners、tun 等）忽略。
- `-p` 可以是 `proxies` 里的代理、代理组、内置的 `DIRECT`，也可以是某个 proxy-provider 里的节点名。
- proxy-provider 会初始化一遍：`file` 型直接读文件，`http` 型和 mihomo 启动时一样先用本地缓存、没有缓存才下载。provider 的 `health-check` 被关掉，不会发探测请求。任何 provider 加载失败都算失败。
- 节点服务器的域名用系统 DNS 解析，不使用配置里的 `dns` 段。
- `--timeout` 覆盖整次请求（拨号、握手、读完正文），默认 15s。
- 和 `sing-box tools fetch` 一样不按 HTTP 状态码判失败：非 2xx 时正文照常写 stdout，并在 stderr 写一行 `HTTP <状态>`。
- 拨号、TLS、读取失败时退出码 1，stderr 写原因，例如 `fetch https://example.com via node: ...`。

示例：

```sh
mihomo ap fetch -d /tmp/probe -f /tmp/probe/config.yaml -p node-1 https://www.cloudflare.com/cdn-cgi/trace
```

## match

```
mihomo ap match --regex <pattern> [host...]
mihomo ap match --rule-provider <path> --behavior domain|ipcidr|classical [--format yaml|text|mrs] [host...]
```

判断主机是否命中一条 DOMAIN-REGEX 规则或一个规则集文件，匹配逻辑与路由时相同（同一个解析器、同一个匹配函数）。

- `--regex` 和 `--rule-provider` 必须二选一。`--format` 默认 `yaml`，与 rule-providers 的默认值一致。
- 主机写在参数里；没有参数时从 stdin 读，每行一个，空行忽略。主机可以带端口（`host:443`），不带时端口按 0 处理。
- 每个主机输出一行 JSON：`{"host":"a.example.com","matched":true}`，顺序与输入相同。
- 不做 DNS 解析、不查进程：IP 类规则（IP-CIDR 等）只对写成 IP 的主机生效，PROCESS-NAME 等规则不会命中。
- 非法正则、规则集里有无法解析的条目（路由时会告警后丢弃）、参数错误：退出码 2，stdout 为空，stderr 写原因；规则集错误逐条输出并带行号，例如 `rules.txt: line 2: invalid domain "bad/domain": slash is not allowed`。保存前可以用它校验用户输入的正则。

示例：

```sh
mihomo ap match --regex '^(.+\.)?example\.com$' example.com a.example.com
printf 'a.example.com\nother.test\n' | mihomo ap match --rule-provider ./rules/ads.txt --behavior domain --format text
```

## check

```
mihomo ap check -d <dir> -f <config>
```

校验配置，用来替代 `sing-box check`。成功时退出码 0、没有输出；有任何错误时退出码 1，stderr 每行一条错误。

1. 和 `mihomo -t` 一样完整解析配置（代理、代理组、规则、DNS、listeners 等），失败时输出 `parse config: ...` 并停止。
2. 所有 `file` 型 proxy-provider 从本地文件加载一遍；节点写错时输出 `proxy provider <名字>: ...`。
3. 所有 `file` 型和 `inline` 型 rule-provider 严格解析：路由时会告警后丢弃的坏条目，这里逐条报错，带文件路径和行号（inline 是 `payload[下标]`），例如：

   ```
   rule provider ads: ./rules/ads.txt: line 2: invalid domain "bad/one": slash is not allowed
   rule provider ads: ./rules/ads.txt: line 4: invalid domain "bad/two": slash is not allowed
   ```

- 不联网、不监听：`http` 型 provider 跳过，provider 的 `health-check` 被关掉；`mixed-port`、`listeners` 等端口不会绑定，端口被占用也不影响结果。例外：规则用到 GEOIP / GEOSITE 而本地没有 geo 数据文件时，解析配置会像 `mihomo -t` 一样去下载。
- proxy-provider 初始化时会打开配置目录里的 `cache.db`；如果另一个 mihomo 正在用同一个目录，会等 1 秒后告警并继续，不影响结果。
