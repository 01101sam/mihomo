package constant

// ConnectResult 是隧道对一条等待回复的入站连接给出的路由与拨号结果
type ConnectResult uint8

const (
	// ConnectEstablished 表示上游连接已经建立
	ConnectEstablished ConnectResult = iota
	// ConnectRejected 表示规则把连接交给了 REJECT / REJECT-DROP 等拒绝型出站
	ConnectRejected
	// ConnectFailed 表示路由或拨号失败
	ConnectFailed
)

// ConnectResponder 由需要等拨号结果才回复客户端的入站连接实现（HTTP CONNECT）。
// 隧道在一条连接上最多调用一次 RespondConnect；返回错误表示回复没能写给客户端。
type ConnectResponder interface {
	RespondConnect(result ConnectResult) error
}
