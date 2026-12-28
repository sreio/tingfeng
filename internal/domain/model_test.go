package domain_test

import (
	"encoding/json"
	"strings"
	"testing"
	"tingfeng/internal/domain"
	"tingfeng/internal/testutil"
)

func TestSecretsAreRedactedPreservedAndNotForwardedToNewHosts(t *testing.T) {
	original := testutil.Config("https://a.example/price?key=fixture-value", "https://notify.example/send?key=fixture-value")
	original.Monitors[0].Source.Headers = map[string]string{"Authorization": "fixture-value"}
	original.Channels[0].Secret = "fixture-value"
	original.Channels[0].Password = "fixture-value"
	original.Channels[0].Headers = map[string]string{"X-Api-Key": "fixture-value"}
	sanitized := domain.Redacted(original)
	raw, _ := json.Marshal(sanitized)
	if strings.Contains(string(raw), "fixture-value") {
		t.Fatal("secret exposed")
	}
	domain.MergeSecrets(&sanitized, original)
	if sanitized.Monitors[0].Source.URL != original.Monitors[0].Source.URL || sanitized.Channels[0].URL != original.Channels[0].URL {
		t.Fatal("editing non-secret metadata erased secrets")
	}
	next := domain.Redacted(original)
	next.Monitors[0].Source.URL = "https://different.example/price"
	domain.MergeSecrets(&next, original)
	if len(next.Monitors[0].Source.Headers) != 0 {
		t.Fatal("old authorization forwarded to a new origin")
	}
	copied := domain.Redacted(original)
	copied.Monitors[0].CopyFrom = "mon"
	copied.Monitors[0].ID = "copy"
	domain.MergeSecrets(&copied, original)
	if copied.Monitors[0].Source.Headers["Authorization"] != "fixture-value" || copied.Monitors[0].CopyFrom != "" {
		t.Fatal("copy could not retain stored request credentials")
	}
}
func TestTargetsDeduplicateAndUnavailableChannelsDoNotBlockConfig(t *testing.T) {
	c := testutil.Config("https://example.com", "https://example.com/hook")
	targets := c.Targets([]string{"me:method", "me:method"})
	if len(targets) != 1 {
		t.Fatal(targets)
	}
	c.Channels[0].Enabled = false
	if len(c.Targets([]string{"me:method"})) != 0 {
		t.Fatal("disabled target available")
	}
	if e := domain.Validate(c); e != nil {
		t.Fatal("could not disable an in-use channel", e)
	}
	c.Recipients = nil
	if domain.Validate(c) == nil {
		t.Fatal("dangling recipient reference accepted")
	}
}

func TestBarkKeyStaysWithItsServer(t *testing.T) {
	const key = "fixture-device-key"
	for _, server := range []string{"", "https://push.example:8443/"} {
		c := testutil.Config("https://example.com", "")
		c.Channels[0] = domain.Channel{ID: "ch", Name: "iPhone", Type: "bark", BarkServer: server, Secret: key, Enabled: true}
		if err := domain.Validate(c); err != nil {
			t.Fatal(err)
		}
		view := domain.Redacted(c)
		raw, _ := json.Marshal(view)
		if strings.Contains(string(raw), key) || view.Channels[0].BarkServer != server {
			t.Fatal("device key exposed or public server lost")
		}
		same := domain.Clone(view)
		domain.MergeSecrets(&same, c)
		if same.Channels[0].Secret != key {
			t.Fatal("unchanged server lost its device key")
		}
		switched := domain.Clone(view)
		if server == "" {
			switched.Channels[0].BarkServer = "https://push.example:8443"
		} else {
			switched.Channels[0].BarkServer = ""
		}
		domain.MergeSecrets(&switched, c)
		if switched.Channels[0].Secret != "" || domain.Validate(switched) == nil {
			t.Fatal("key reused after switching servers")
		}
		switched.Channels[0].Secret = "replacement-fixture"
		if err := domain.Validate(switched); err != nil {
			t.Fatal(err)
		}
		view.Channels[0].Enabled = false
		if err := domain.Validate(view); err != nil {
			t.Fatal("cannot restore a disabled channel without its key", err)
		}
	}
	ch := domain.Channel{Type: "bark", Secret: key}
	for _, invalid := range []string{"file:///tmp/example", "https://x.example/key", "https://user@x.example", "https://x.example/?key=s", "https://x.example/#fragment", "https://:1234"} {
		ch.BarkServer = invalid
		if domain.ValidateChannel(ch, true) == nil {
			t.Fatal("non-origin Bark address accepted")
		}
	}
	ch.BarkServer = ""
	ch.Secret = "https://example.com/fixture"
	if domain.ValidateChannel(ch, true) == nil {
		t.Fatal("full push link accepted as a key")
	}
}

func TestTelegramRecipientValidationAndSecretRoundTrip(t *testing.T) {
	c := testutil.Config("https://example.com", "")
	ch := &c.Channels[0]
	ch.Type = "telegram"
	ch.Secret = "42:fixture_only"
	method := &c.Recipients[0].Methods[0]
	for _, address := range []string{"1234567890", "-1001234567890", "@example_channel"} {
		method.Address = address
		if err := domain.Validate(c); err != nil {
			t.Fatal("valid Telegram recipient rejected", err)
		}
	}
	for _, address := range []string{"", "0", "12.34", "99999999999999999999", "@", "https://t.me/example", "user@example.com"} {
		method.Address = address
		if domain.Validate(c) == nil {
			t.Fatal("invalid Telegram recipient accepted")
		}
	}
	method.Address = "-1001234567890"
	public := domain.Redacted(c)
	raw, _ := json.Marshal(public)
	if strings.Contains(string(raw), ch.Secret) || public.Channels[0].Secret != "" {
		t.Fatal("bot token exposed in config or backup")
	}
	domain.MergeSecrets(&public, c)
	if public.Channels[0].Secret != ch.Secret {
		t.Fatal("metadata edit discarded the saved token")
	}
	converted := domain.Redacted(c)
	converted.Channels[0].Type = "webhook"
	converted.Channels[0].URL = "https://other.example/send"
	domain.MergeSecrets(&converted, c)
	if converted.Channels[0].Secret != "" {
		t.Fatal("channel type change inherited a Telegram token")
	}
	for _, invalid := range []string{"", "invalid", "42:bad/path", "42:bad?key=x"} {
		ch.Secret = invalid
		if domain.ValidateChannel(*ch, true) == nil {
			t.Fatal("invalid token accepted")
		}
	}
	ch.Enabled = false
	ch.Secret = ""
	if err := domain.Validate(c); err != nil {
		t.Fatal("restored disabled channel requires a token", err)
	}
}

func TestServerChanSendKey(t *testing.T) {
	key := "scx-123-" + strings.Repeat("Ab9", 8)
	ch := domain.Channel{ID: "ch", Name: "Max", Type: "serverchan", Enabled: true, Secret: key}
	if e := domain.ValidateChannel(ch, true); e != nil {
		t.Fatal(e)
	}
	original := domain.Config{Channels: []domain.Channel{ch}}
	view := domain.Redacted(original)
	b, _ := json.Marshal(view)
	if strings.Contains(string(b), key) || view.Channels[0].URL != "" {
		t.Fatal("leaked channel configuration")
	}
	domain.MergeSecrets(&view, original)
	if view.Channels[0].Secret != key {
		t.Fatal("blank edit lost the saved key")
	}
	for _, k := range []string{"", "scx-123-abc", key + "X", strings.Replace(key, "123", "1.2", 1), strings.Replace(key, "Ab", "a_", 1), "https://123.max.ft07.com/v1/send", "SCTbad/uri", "sctp3t?"} {
		ch.Secret = k
		if err := domain.ValidateChannel(ch, true); err == nil || k != "" && strings.Contains(err.Error(), k) {
			t.Fatal("bad key accepted or disclosed")
		}
	}
	for _, k := range []string{"", "legacy-invalid"} {
		ch.Secret = k
		if err := domain.ValidateChannel(ch, false); err != nil {
			t.Fatal("cannot import a disabled channel", err)
		}
	}
}
