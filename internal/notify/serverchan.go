package notify

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"regexp"
)

var serverChanMessageID = regexp.MustCompile(`^[0-9]+$`)

func checkServerChanMax(resp *http.Response) error {
	// Max confirms delivery with two matching decimal strings, not the legacy code=0.
	var ack struct {
		PushID    string `json:"pushid"`
		MessageID string `json:"message_id"`
		Code      string `json:"code"`
		Error     string `json:"error"`
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 65537))
	valid := err == nil && len(data) <= 65536 && json.Unmarshal(data, &ack) == nil
	switch resp.StatusCode {
	case http.StatusOK:
		if !valid || ack.Code != "" || ack.Error != "" || ack.PushID != ack.MessageID || !serverChanMessageID.MatchString(ack.PushID) {
			return fmt.Errorf("Server 酱 Max 未返回有效的消息编号，无法确认已受理")
		}
		return nil
	case http.StatusBadRequest:
		return fmt.Errorf("Server 酱 Max 拒绝了消息，请检查标题和正文长度（正文最多 32 KB）")
	case http.StatusUnauthorized:
		return fmt.Errorf("Server 酱 Max 的 SendKey 无效或已删除，请重新复制完整的 Key")
	case http.StatusForbidden:
		if valid && ack.Code == "host_mismatch" {
			return fmt.Errorf("Server 酱 Max 专属域名与 SendKey 不匹配，请核对 Key 所属账号")
		}
		if valid && ack.Code == "key_disabled" {
			return fmt.Errorf("Server 酱 Max 的 SendKey 已停用，请在控制台启用")
		}
		return fmt.Errorf("Server 酱 Max 拒绝访问，请检查账号状态和 IP 限制")
	case http.StatusTooManyRequests:
		return fmt.Errorf("Server 酱 Max 发送频率受限，请稍后再试")
	default:
		return fmt.Errorf("Server 酱 Max 返回 HTTP %d", resp.StatusCode)
	}
}
