package notify

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
	"tingfeng/internal/domain"
	"tingfeng/internal/secure"
)

func TestServerChanMax(t *testing.T) {
	key := "scx-123-" + strings.Repeat("Ab9", 8)
	ch := domain.Channel{Type: "serverchan", Secret: key, URL: "https://untrusted.example", Headers: map[string]string{"Authorization": "unused", "Content-Type": "text/plain"}}
	msg := domain.Payload{Title: "黄金提醒", Text: "**买入价**\n\n|商品|价格|\n|---|---|\n|黄金|904.41|"}
	for _, test := range []struct {
		status       int
		ack, problem string
	}{
		{200, `{"pushid":"401","message_id":"401"}`, ""},
		{200, `{"code":0}`, "消息编号"},
		{200, `{"pushid":"101"}`, "消息编号"},
		{200, `{"pushid":"1","message_id":"2"}`, "消息编号"},
		{200, `{"pushid":"abc","message_id":"abc"}`, "消息编号"},
		{200, `{"message_id":"5","pushid":"5","error":"forbidden"}`, "消息编号"},
		{200, "{", "消息编号"},
		{200, strings.Repeat(" ", 65537), "消息编号"},
		{307, "", "307"},
		{400, `{"code":"invalid_body"}`, "正文"},
		{401, `{"code":"invalid_key","message":"` + key + `"}`, "无效"},
		{403, `{"code":"host_mismatch"}`, "域名"},
		{403, `{"code":"key_disabled"}`, "停用"},
		{403, `{"error":"forbidden"}`, "拒绝访问"},
		{429, "", "频率"},
		{502, "unavailable", "502"},
	} {
		calls := 0
		sender := New(secure.Network{Timeout: time.Second})
		sender.Client.Transport = roundTrip(func(r *http.Request) (*http.Response, error) {
			calls++
			if r.URL.String() != "https://123.max.ft07.com/v1/send" || r.Method != http.MethodPost ||
				r.Header.Get("Authorization") != "Bearer "+key || r.Header.Get("Content-Type") != "application/json" ||
				r.Header.Get("X-Tingfeng-Delivery-ID") != "test-id" {
				t.Fatal("incorrect Max request")
			}
			var body map[string]string
			if err := json.NewDecoder(r.Body).Decode(&body); err != nil || len(body) != 2 || body["title"] != msg.Title || body["desp"] != msg.Text {
				t.Fatal("Max payload changed")
			}
			header := make(http.Header)
			if test.status == 307 {
				header.Set("Location", "https://untrusted.example/")
			}
			return &http.Response{StatusCode: test.status, Header: header, Body: io.NopCloser(strings.NewReader(test.ack))}, nil
		})
		err := sender.Send(context.Background(), ch, "", msg, "test-id")
		if calls != 1 || (test.problem == "") != (err == nil) || err != nil && (!strings.Contains(err.Error(), test.problem) || strings.Contains(err.Error(), key)) {
			t.Fatalf("unexpected outcome for HTTP %d, wanted %q", test.status, test.problem)
		}
	}
}
