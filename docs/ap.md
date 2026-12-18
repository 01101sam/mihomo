# mihomo ap 子命令

affordable-proxy 用这组子命令替代 `sing-box tools fetch`、`sing-box check` 等工具。
它们只解析配置、读本地文件，不启动任何监听器（端口、tun、DNS 服务）。

通用约定：

- `-d` / `-f` 的含义与 `mihomo -d -f` 相同：`-d` 是配置目录（provider 的相对路径相对它解析），`-f` 是配置文件；相对路径相对当前目录。
- 结果写 stdout，日志和错误写 stderr（日志级别固定为 warning）。
- 退出码：0 成功；1 执行失败（网络、文件、配置内容）；2 参数或输入不合法。
- 参数可以和位置参数交错，例如 URL 写在最前面也可以。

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
