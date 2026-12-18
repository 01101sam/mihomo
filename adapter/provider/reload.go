package provider

import (
	"sync"

	"github.com/metacubex/mihomo/common/utils"
	P "github.com/metacubex/mihomo/constant/provider"
)

// initialState 是一个 proxy provider 正在生效的配置哈希和内容哈希。
type initialState struct {
	config  utils.HashType
	content utils.HashType
}

func (s initialState) valid() bool {
	return s.config.IsValid() && s.content.IsValid()
}

// equal 在任一方的哈希无效时为 false，无效按“变了”处理。
func (s initialState) equal(other initialState) bool {
	return s.valid() && other.valid() && s.config.Equal(other.config) && s.content.Equal(other.content)
}

type trackedState struct {
	state initialState
	// owner 是最近一次开始 Initial 的 provider。重载后旧 provider 的文件监听和拉取可能还没停，
	// 它们的更新不能改写新 provider 的状态。
	owner any
	// gen 在每次开始 Initial 和每次更新时加 1，Initial 结束时据此判断期间有没有更新已经记下了更新的内容。
	gen uint64
}

// 重载配置时每个 provider 都会重新 Initial。按名字记住正在生效的状态（Initial 和之后的更新都算），
// 配置和内容都没变时不关闭经过它的连接，所以重载不会断开没改动的 provider 上的连接。
var initialStates = struct {
	sync.Mutex
	byName map[string]*trackedState
}{byName: map[string]*trackedState{}}

// beginInitial 在 Fetcher.Initial 之前调用：把这个名字交给 owner，返回之前正在生效的状态（没有时无效）和这次的 gen。
// 从这一刻起 owner 的更新都会记下，包括 Fetcher.Initial 自己读到内容时的那一次。
func beginInitial(name string, owner any) (previous initialState, gen uint64) {
	initialStates.Lock()
	defer initialStates.Unlock()
	tracked, ok := initialStates.byName[name]
	if !ok {
		tracked = &trackedState{}
		initialStates.byName[name] = tracked
	}
	tracked.owner = owner
	tracked.gen++
	return tracked.state, tracked.gen
}

// finishInitial 在 Fetcher.Initial 之后调用：期间没有更新时记下 state，返回现在生效的状态。
func finishInitial(name string, owner any, gen uint64, state initialState) (current initialState) {
	initialStates.Lock()
	defer initialStates.Unlock()
	tracked, ok := initialStates.byName[name]
	if !ok || tracked.owner != owner {
		return initialState{}
	}
	if tracked.gen == gen {
		tracked.state = state
	}
	return tracked.state
}

// rememberUpdate 在内容更新（Initial 读到内容、文件变化、定时拉取、API 刷新）时记下新内容。
// 只有最近一次开始 Initial 的 provider 能更新状态。
func rememberUpdate(name string, owner any, state initialState) {
	initialStates.Lock()
	defer initialStates.Unlock()
	if tracked, ok := initialStates.byName[name]; ok && tracked.owner == owner {
		tracked.state = state
		tracked.gen++
	}
}

// CloseRemovedProviders 关闭经过已经不在 current 里的 proxy provider 的连接，并忘掉它们的状态。
// 重载配置、所有 provider 都 Initial 之后调用。
func CloseRemovedProviders(current map[string]P.ProxyProvider) {
	initialStates.Lock()
	var removed []string
	for name := range initialStates.byName {
		if _, ok := current[name]; !ok {
			removed = append(removed, name)
			delete(initialStates.byName, name)
		}
	}
	initialStates.Unlock()
	for _, name := range removed {
		closeConnectionsOf(name)
	}
}
