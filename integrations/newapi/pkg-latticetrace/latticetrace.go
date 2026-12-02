// Package latticetrace 把 new-api 的每一次真实转发，变成一条 OTLP span 送给 Lattice shuttle。
//
// 设计约束（openspec/changes/007-newapi-lattice-trace）：
//
//	不影响网关  → 全异步，入队用 select/default，队列满就丢，不阻塞请求路径
//	可关断      → LATTICE_TRACE_ENDPOINT 为空时整个包 no-op
//	不含正文    → 只发元数据，不发 prompt、不发回答
//
// 传输用 OTLP/JSON：不引入 protobuf 依赖，shuttle 侧 protojson 可直接解。
package latticetrace

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

// RelaySpan 是一次转发结束后可以对外说的事实。
type RelaySpan struct {
	RequestID    string
	Model        string
	Group        string
	TokenID      int
	UserID       int
	ChannelID    int
	IsStream     bool
	SessionID    string
	PromptTokens int
	OutputTokens int
	Start        time.Time
	End          time.Time
	StatusCode   int
	ErrorCode    string
	ErrorMessage string
}

var (
	endpoint  string
	enabled   bool
	queue     chan []byte
	timeout   time.Duration
	svcName   = "new-api"
	client    *http.Client
	dropped   atomic.Int64
	sent      atomic.Int64
	failed    atomic.Int64
	lastError atomic.Value // string
)

func init() {
	endpoint = strings.TrimSpace(os.Getenv("LATTICE_TRACE_ENDPOINT"))
	if endpoint == "" {
		return
	}
	enabled = true

	queueSize := 1024
	if v, err := strconv.Atoi(strings.TrimSpace(os.Getenv("LATTICE_TRACE_QUEUE"))); err == nil && v > 0 {
		queueSize = v
	}
	timeout = 3 * time.Second
	if v, err := strconv.Atoi(strings.TrimSpace(os.Getenv("LATTICE_TRACE_TIMEOUT_MS"))); err == nil && v > 0 {
		timeout = time.Duration(v) * time.Millisecond
	}
	if v := strings.TrimSpace(os.Getenv("LATTICE_TRACE_SERVICE")); v != "" {
		svcName = v
	}

	queue = make(chan []byte, queueSize)
	client = &http.Client{Timeout: timeout}
	go loop()
}

// Enabled 报告埋点是否打开，供调用方跳过无用字段组装。
func Enabled() bool { return enabled }

type counters struct {
	Enabled bool   `json:"enabled"`
	Sent    int64  `json:"sent"`
	Failed  int64  `json:"failed"`
	Dropped int64  `json:"dropped"`
	Queued  int    `json:"queued"`
	LastErr string `json:"last_error,omitempty"`
}

// Stats 返回进程内计数，不落盘。
func Stats() counters {
	c := counters{Enabled: enabled, Sent: sent.Load(), Failed: failed.Load(), Dropped: dropped.Load()}
	if enabled {
		c.Queued = len(queue)
	}
	if v, ok := lastError.Load().(string); ok {
		c.LastErr = v
	}
	return c
}

// RecordRelay 记录一次转发。此函数绝不阻塞，绝不影响请求结果。
func RecordRelay(s RelaySpan) {
	if !enabled {
		return
	}
	if s.RequestID == "" && s.Model == "" {
		return
	}
	payload, err := buildPayload(s)
	if err != nil {
		failed.Add(1)
		lastError.Store(err.Error())
		return
	}
	select {
	case queue <- payload:
	default:
		// 队列满：计数后丢弃。丢数据是设计内的，反压才是事故。
		dropped.Add(1)
	}
}

func loop() {
	for payload := range queue {
		send(payload)
	}
}

func send(payload []byte) {
	req, err := http.NewRequest(http.MethodPost, endpoint, bytes.NewReader(payload))
	if err != nil {
		failed.Add(1)
		lastError.Store(err.Error())
		return
	}
	req.Header.Set("Content-Type", "application/json")

	resp, err := client.Do(req)
	if err != nil {
		failed.Add(1)
		lastError.Store(err.Error())
		return
	}
	defer func() {
		_, _ = io.Copy(io.Discard, resp.Body)
		_ = resp.Body.Close()
	}()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		failed.Add(1)
		lastError.Store("upstream status " + strconv.Itoa(resp.StatusCode))
		return
	}
	sent.Add(1)
}

func buildPayload(s RelaySpan) ([]byte, error) {
	traceID := randomHex(16)
	spanID := randomHex(8)

	start := s.Start
	if start.IsZero() {
		start = time.Now()
	}
	end := s.End
	if end.IsZero() {
		end = time.Now()
	}
	if end.Before(start) {
		end = start
	}

	attrs := make([]map[string]any, 0, 16)
	addStr := func(k, v string) {
		if v == "" {
			return
		}
		attrs = append(attrs, attr(k, map[string]any{"stringValue": v}))
	}
	addInt := func(k string, v int) {
		if v == 0 {
			return
		}
		attrs = append(attrs, attr(k, map[string]any{"intValue": strconv.Itoa(v)}))
	}
	addBool := func(k string, v bool) {
		attrs = append(attrs, attr(k, map[string]any{"boolValue": v}))
	}

	addStr("gen_ai.system", svcName)
	addStr("gen_ai.request.model", s.Model)
	if s.OutputTokens > 0 {
		addInt("gen_ai.usage.output_tokens", s.OutputTokens)
	}
	if s.PromptTokens > 0 {
		addInt("gen_ai.usage.input_tokens", s.PromptTokens)
	}
	addStr("lattice.request_id", s.RequestID)
	addStr("lattice.group", s.Group)
	addInt("lattice.token_id", s.TokenID)
	addInt("lattice.user_id", s.UserID)
	addInt("lattice.channel_id", s.ChannelID)
	addBool("lattice.stream", s.IsStream)
	addInt("lattice.status_code", s.StatusCode)
	addInt("lattice.latency_ms", int(end.Sub(start).Milliseconds()))
	addStr("lattice.error_code", s.ErrorCode)
	addStr("lattice.error_message", s.ErrorMessage)
	addStr("session.id", s.SessionID)

	name := "chat"
	if s.Model != "" {
		name = "chat " + s.Model
	}

	span := map[string]any{
		"traceId":           traceID,
		"spanId":            spanID,
		"name":              name,
		"kind":              "SPAN_KIND_CLIENT",
		"startTimeUnixNano": strconv.FormatInt(start.UnixNano(), 10),
		"endTimeUnixNano":   strconv.FormatInt(end.UnixNano(), 10),
		"attributes":        attrs,
		"status":            status(s.StatusCode, s.ErrorMessage),
	}

	payload := map[string]any{
		"resourceSpans": []map[string]any{{
			"resource": map[string]any{
				"attributes": []map[string]any{
					attr("service.name", map[string]any{"stringValue": svcName}),
					attr("service.version", map[string]any{"stringValue": "new-api"}),
				},
			},
			"scopeSpans": []map[string]any{{
				"scope": map[string]any{"name": "github.com/adrianandroid/lattice/latticetrace", "version": "1"},
				"spans": []map[string]any{span},
			}},
		}},
	}
	return json.Marshal(payload)
}

func status(code int, errMsg string) map[string]any {
	if code >= 400 || errMsg != "" {
		return map[string]any{"code": "STATUS_CODE_ERROR", "message": errMsg}
	}
	return map[string]any{"code": "STATUS_CODE_OK"}
}

func attr(k string, v map[string]any) map[string]any {
	return map[string]any{"key": k, "value": v}
}

func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		// 退化为时间派生，宁可 ID 不完美也不要让埋点失败影响主流程。
		ts := strconv.FormatInt(time.Now().UnixNano(), 16)
		for i := range b {
			b[i] = ts[i%len(ts)]
		}
		return hex.EncodeToString(b)[:n*2]
	}
	return hex.EncodeToString(b)
}
