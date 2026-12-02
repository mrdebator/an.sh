package main

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestZeroNetworkImports(t *testing.T) {
	out, err := exec.Command("go", "list", "-f", "{{join .Imports \"\\n\"}}", ".").Output()
	if err != nil {
		t.Fatalf("go list failed: %v", err)
	}
	for _, imp := range strings.Split(strings.TrimSpace(string(out)), "\n") {
		if imp == "net" || strings.HasPrefix(imp, "net/") {
			t.Fatalf("forbidden network import detected: %s", imp)
		}
	}
}

func TestHookNoOpOutsideTmux(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("SPIDEY_STATE_DIR", tmp)
	t.Setenv("TMUX_PANE", "")

	var out bytes.Buffer
	in := strings.NewReader(`{"conversationId":"conv-1","cwd":"/tmp","lastUserInput":"hello"}`)
	if err := cmdHook("session-start", in, &out); err != nil {
		t.Fatalf("cmdHook failed: %v", err)
	}
	if strings.TrimSpace(out.String()) != "{}" {
		t.Fatalf("expected '{}' stdout, got %q", out.String())
	}
	if _, err := os.Stat(filepath.Join(tmp, "web.json")); !os.IsNotExist(err) {
		t.Fatalf("expected no web.json created when outside Tmux")
	}
}

func TestConcurrentFlockWrites(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("SPIDEY_STATE_DIR", tmp)

	const workers = 20
	var wg sync.WaitGroup
	errCh := make(chan error, workers)

	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			err := withStateLock(func(s *WebState) error {
				id := fmt.Sprintf("conv-%02d", idx)
				upsertWindow(s, "proj-alpha", fmt.Sprintf("ws-%02d", idx), tmp, id, true)
				s.Conversations[id] = &ConversationInfo{
					ID:            id,
					Project:       "proj-alpha",
					Workstream:    fmt.Sprintf("ws-%02d", idx),
					CWD:           tmp,
					LastUserInput: fmt.Sprintf("prompt %d with \"quotes\" & utf8 ⚡", idx),
					UpdatedAt:     time.Now().UTC().Format(time.RFC3339),
				}
				return nil
			})
			if err != nil {
				errCh <- err
			}
		}(i)
	}
	wg.Wait()
	close(errCh)

	for err := range errCh {
		t.Fatalf("concurrent write failed: %v", err)
	}

	state := loadStateReadOnly()
	if len(state.Conversations) != workers {
		t.Fatalf("expected %d conversations, got %d", workers, len(state.Conversations))
	}
	if state.Sessions["proj-alpha"] == nil || len(state.Sessions["proj-alpha"].Windows) != workers {
		t.Fatalf("expected %d windows persisted in proj-alpha", workers)
	}
}

func TestEndToEndTmuxLifecycle(t *testing.T) {
	if _, err := exec.LookPath("tmux"); err != nil {
		t.Skip("tmux not installed")
	}

	tmp := t.TempDir()
	sockDir := filepath.Join(tmp, "tmuxsock")
	if err := os.MkdirAll(sockDir, 0o700); err != nil {
		t.Fatal(err)
	}
	sock := filepath.Join(sockDir, "sock")
	stateDir := filepath.Join(tmp, "state")

	t.Setenv("SPIDEY_TMUX_SOCKET", sock)
	t.Setenv("SPIDEY_STATE_DIR", stateDir)
	t.Setenv("SPIDEY_AGENT_CMD", "echo-agent")

	defer func() { _ = tmuxRun("kill-server") }()

	// 1. Start isolated Tmux session with two windows (active = manual, inactive = rop-chain)
	if err := tmuxRun("new-session", "-d", "-s", "proj-sec", "-n", "rop-chain", "-c", tmp, "cat"); err != nil {
		t.Fatalf("new-session failed: %v", err)
	}
	ropPane, err := tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{pane_id}")
	if err != nil || ropPane == "" {
		t.Fatalf("failed to get ropPane: %v", err)
	}
	// Open a second active window so rop-chain becomes unfocused for the Stop hook test
	if err := tmuxRun("new-window", "-t", "proj-sec", "-n", "manual", "-c", tmp, "cat"); err != nil {
		t.Fatalf("new-window failed: %v", err)
	}

	// 2. Simulate agent lifecycle hooks on rop-chain pane
	t.Setenv("TMUX_PANE", ropPane)
	var buf bytes.Buffer
	if err := cmdHook("session-start", strings.NewReader(`{"conversationId":"conv-e2e-123","cwd":"`+tmp+`"}`), &buf); err != nil {
		t.Fatalf("session-start hook failed: %v", err)
	}
	if err := cmdHook("pre-invocation", strings.NewReader(`{"conversationId":"conv-e2e-123","cwd":"`+tmp+`","lastUserInput":"Check kmalloc-128 spray"}`), &buf); err != nil {
		t.Fatalf("pre-invocation hook failed: %v", err)
	}
	st, _ := tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{@spidey_state}")
	if st != "running" {
		t.Fatalf("expected running state, got %q", st)
	}
	icon, _ := tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{@spidey_icon}")
	if icon != "⚡ " {
		t.Fatalf("expected running icon %q, got %q", "⚡ ", icon)
	}

	if err := cmdHook("stop", strings.NewReader(`{"conversationId":"conv-e2e-123","cwd":"`+tmp+`","terminationReason":"NO_TOOL_CALL"}`), &buf); err != nil {
		t.Fatalf("stop hook failed: %v", err)
	}
	st, _ = tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{@spidey_state}")
	if st != "waiting" {
		t.Fatalf("expected waiting state on unfocused window, got %q", st)
	}
	icon, _ = tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{@spidey_icon}")
	if icon != "🔔 " {
		t.Fatalf("expected waiting icon %q, got %q", "🔔 ", icon)
	}

	// 3. Simulate reboot by killing the Tmux server completely
	if err := tmuxRun("kill-server"); err != nil {
		t.Fatalf("kill-server failed: %v", err)
	}

	// 4. Restore topology on fresh Tmux server (must NOT eagerly launch agent)
	if err := cmdRestore(); err != nil {
		t.Fatalf("cmdRestore failed: %v", err)
	}
	pending, err := tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{@spidey_pending_resume}")
	if err != nil || pending != "conv-e2e-123" {
		t.Fatalf("expected pending resume conv-e2e-123, got %q (err=%v)", pending, err)
	}
	icon, _ = tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{@spidey_icon}")
	if icon != "💤 " {
		t.Fatalf("expected sleeping icon %q after restore, got %q", "💤 ", icon)
	}

	// 5. Select restored window and run focus hook -> lazily sends `echo-agent --resume conv-e2e-123`
	_ = tmuxRun("select-window", "-t", "proj-sec:rop-chain")
	if err := cmdFocus(); err != nil {
		t.Fatalf("cmdFocus failed: %v", err)
	}
	pendingAfter, _ := tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{@spidey_pending_resume}")
	if pendingAfter != "" {
		t.Fatalf("expected @spidey_pending_resume cleared after focus, got %q", pendingAfter)
	}
	iconAfter, _ := tmuxOut("display-message", "-p", "-t", "proj-sec:rop-chain", "#{@spidey_icon}")
	if iconAfter != "" {
		t.Fatalf("expected @spidey_icon cleared after focus, got %q", iconAfter)
	}

	time.Sleep(150 * time.Millisecond)
	captured, err := tmuxOut("capture-pane", "-t", "proj-sec:rop-chain", "-p", "-J")
	if err != nil {
		t.Fatalf("capture-pane failed: %v", err)
	}
	flat := strings.ReplaceAll(captured, "\n", "")
	if !strings.Contains(flat, "echo-agent --resume conv-e2e-123") {
		t.Fatalf("expected lazy resume command in pane output, got:\n%s", captured)
	}
}

func TestParseResumeArgv(t *testing.T) {
	t.Setenv("SPIDEY_AGENT_CMD", "custom-cli")

	cases := []struct {
		args string
		want string
	}{
		{"agy --resume 9284c7cf-c1cd-4084-aa32-4d97a857efbb", "9284c7cf-c1cd-4084-aa32-4d97a857efbb"},
		{"/usr/bin/agy --resume=conv-abc-123", "conv-abc-123"},
		{"agy -r conv-short-42", "conv-short-42"},
		{"custom-cli -r conv-custom-7", "conv-custom-7"},
		{"node /opt/agent/cli.js -r 9284c7cf-c1cd-4084-aa32-4d97a857efbb", "9284c7cf-c1cd-4084-aa32-4d97a857efbb"},
		{"agy --conversation conv-long-9", "conv-long-9"},
		{"agy --conversation=conv-eq-10", "conv-eq-10"},
		{"grep -r needle /tmp", ""},
		{"agy -c", ""},
		{"", ""},
	}
	for _, tc := range cases {
		if got := parseResumeArgv(tc.args); got != tc.want {
			t.Errorf("parseResumeArgv(%q) = %q, want %q", tc.args, got, tc.want)
		}
	}
}

func TestBindDirect(t *testing.T) {
	if _, err := exec.LookPath("tmux"); err != nil {
		t.Skip("tmux not installed")
	}

	tmp := t.TempDir()
	sockDir := filepath.Join(tmp, "tmuxsock")
	if err := os.MkdirAll(sockDir, 0o700); err != nil {
		t.Fatal(err)
	}
	sock := filepath.Join(sockDir, "sock")
	stateDir := filepath.Join(tmp, "state")

	t.Setenv("SPIDEY_TMUX_SOCKET", sock)
	t.Setenv("SPIDEY_STATE_DIR", stateDir)
	t.Setenv("TMUX_PANE", "")

	defer func() { _ = tmuxRun("kill-server") }()

	if err := tmuxRun("new-session", "-d", "-s", "lab", "-n", "homelab", "-c", tmp, "cat"); err != nil {
		t.Fatalf("new-session failed: %v", err)
	}

	if err := cmdBind("conv-manual-999"); err != nil {
		t.Fatalf("cmdBind failed: %v", err)
	}

	winConv, _ := tmuxOut("display-message", "-p", "-t", "lab:homelab", "#{@spidey_conv_id}")
	if winConv != "conv-manual-999" {
		t.Fatalf("expected window @spidey_conv_id=conv-manual-999, got %q", winConv)
	}
	paneRole, _ := tmuxOut("display-message", "-p", "-t", "lab:homelab", "#{@spidey_role}")
	if paneRole != "agent" {
		t.Fatalf("expected pane @spidey_role=agent, got %q", paneRole)
	}

	state := loadStateReadOnly()
	if state.Conversations["conv-manual-999"] == nil {
		t.Fatalf("expected conv-manual-999 persisted in state.Conversations")
	}
	sess := state.Sessions["lab"]
	if sess == nil || len(sess.Windows) != 1 || sess.Windows[0].ConversationID != "conv-manual-999" {
		t.Fatalf("expected lab:homelab window bound to conv-manual-999 in web.json, got %+v", sess)
	}
}

func TestPrepareConversationPicker(t *testing.T) {
	sample := strings.Join([]string{
		"Saved conversations: 69 (total 219.8 MB)",
		"",
		"ID                                    SIZE      MODIFIED          STATUS  TITLE",
		"217cb59e-e477-4f50-a030-fae1df5e3fae  456.0 KB  2026-09-23 23:38  idle    Oldest Research Thread",
		"b67818d7-733e-4146-bc15-bb1c62c070b9  556.0 KB  2026-11-10 14:20  idle    Middle Homelab Thread",
		"9284c7cf-c1cd-4084-aa32-4d97a857efbb  20.4 MB   2026-12-03 01:58  active  Newest Agentic Workflow",
		"Showing 3 of 69 conversations (use --limit 0 to show all).",
	}, "\n")

	header, rows := prepareConversationPicker(sample, 0)
	if !strings.HasPrefix(header, "ID ") {
		t.Fatalf("expected ID column header, got %q", header)
	}
	if len(rows) != 3 {
		t.Fatalf("expected 3 UUID rows (headers/footers filtered), got %d: %v", len(rows), rows)
	}
	if !strings.HasPrefix(rows[0], "9284c7cf-c1cd-4084-aa32-4d97a857efbb") {
		t.Fatalf("expected newest conversation first, got %q", rows[0])
	}
	if !strings.HasPrefix(rows[2], "217cb59e-e477-4f50-a030-fae1df5e3fae") {
		t.Fatalf("expected oldest conversation last, got %q", rows[2])
	}
	if got := extractConversationTitle(rows[0]); got != "Newest Agentic Workflow" {
		t.Fatalf("expected extracted title %q, got %q", "Newest Agentic Workflow", got)
	}

	_, limited := prepareConversationPicker(sample, 2)
	if len(limited) != 2 {
		t.Fatalf("expected 2 rows with limit=2, got %d", len(limited))
	}
	if !strings.HasPrefix(limited[0], "9284c7cf-c1cd-4084-aa32-4d97a857efbb") ||
		!strings.HasPrefix(limited[1], "b67818d7-733e-4146-bc15-bb1c62c070b9") {
		t.Fatalf("expected limit=2 to keep 2 newest conversations, got %v", limited)
	}
}

func TestBindRejectsFlagsAndSanitizesState(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("SPIDEY_STATE_DIR", tmp)

	if err := runBindArgs([]string{"--bogus"}); err == nil {
		t.Fatalf("expected error for unknown flag --bogus")
	}
	if err := cmdBind("--limit"); err == nil {
		t.Fatalf("expected error when binding flag-like ID --limit")
	}
	if _, err := os.Stat(filepath.Join(tmp, "web.json")); !os.IsNotExist(err) {
		t.Fatalf("expected no web.json created on rejected bind")
	}

	// Seed polluted state with flag-like conversation IDs and verify sanitizer scrubs them
	polluted := `{
  "version": 1,
  "sessions": {
    "0": {
      "rootCwd": "/tmp",
      "windows": [
        {"name": "homelab", "locked": true, "cwd": "/tmp", "conversationId": "--limit"},
        {"name": "dotfiles", "locked": true, "cwd": "/tmp", "conversationId": "9284c7cf-c1cd-4084-aa32-4d97a857efbb"}
      ]
    }
  },
  "conversations": {
    "--limit": {"id": "--limit", "project": "0", "workstream": "homelab"},
    "--limit=0": {"id": "--limit=0", "project": "0", "workstream": "homelab"},
    "9284c7cf-c1cd-4084-aa32-4d97a857efbb": {"id": "9284c7cf-c1cd-4084-aa32-4d97a857efbb", "project": "0", "workstream": "dotfiles"}
  }
}`
	if err := os.WriteFile(filepath.Join(tmp, "web.json"), []byte(polluted), 0o600); err != nil {
		t.Fatal(err)
	}

	if err := withStateLock(func(s *WebState) error { return nil }); err != nil {
		t.Fatalf("withStateLock failed: %v", err)
	}

	clean := loadStateReadOnly()
	if clean.Conversations["--limit"] != nil || clean.Conversations["--limit=0"] != nil {
		t.Fatalf("expected bogus flag conversations scrubbed, got %+v", clean.Conversations)
	}
	if clean.Conversations["9284c7cf-c1cd-4084-aa32-4d97a857efbb"] == nil {
		t.Fatalf("expected valid conversation preserved")
	}
	if clean.Sessions["0"].Windows[0].ConversationID != "" {
		t.Fatalf("expected bogus window conversationId cleared, got %q", clean.Sessions["0"].Windows[0].ConversationID)
	}
	if clean.Sessions["0"].Windows[1].ConversationID != "9284c7cf-c1cd-4084-aa32-4d97a857efbb" {
		t.Fatalf("expected valid window conversationId preserved")
	}
}

func TestToastFast(t *testing.T) {
	t.Setenv("SPIDEY_TOAST_FAST", "1")
	if err := cmdToast(); err != nil {
		t.Fatalf("cmdToast failed: %v", err)
	}
}

func TestNumericSessionZeroThreeWindowsRestore(t *testing.T) {
	if _, err := exec.LookPath("tmux"); err != nil {
		t.Skip("tmux not installed")
	}

	tmp := t.TempDir()
	sockDir := filepath.Join(tmp, "tmuxsock")
	if err := os.MkdirAll(sockDir, 0o700); err != nil {
		t.Fatal(err)
	}
	sock := filepath.Join(sockDir, "sock")
	stateDir := filepath.Join(tmp, "state")

	t.Setenv("SPIDEY_TMUX_SOCKET", sock)
	t.Setenv("SPIDEY_STATE_DIR", stateDir)
	t.Setenv("TMUX", "")

	defer func() { _ = tmuxRun("kill-server") }()

	if err := withStateLock(func(s *WebState) error {
		s.Sessions["0"] = &SessionState{
			RootCWD: tmp,
			Windows: []*WindowState{
				{Name: "homelab", Locked: true, CWD: tmp, ConversationID: "conv-1"},
				{Name: "dotfiles", Locked: true, CWD: tmp, ConversationID: "conv-2"},
				{Name: "portfolio", Locked: true, CWD: tmp, ConversationID: "conv-3"},
			},
		}
		return nil
	}); err != nil {
		t.Fatalf("seed state failed: %v", err)
	}

	if err := cmdRestore(); err != nil {
		t.Fatalf("cmdRestore failed: %v", err)
	}

	out, err := tmuxOut("list-windows", "-t", "0:", "-F", "#{window_name}\t#{@spidey_pending_resume}\t#{@spidey_icon}")
	if err != nil {
		t.Fatalf("list-windows failed: %v", err)
	}
	lines := strings.Split(out, "\n")
	if len(lines) != 3 {
		t.Fatalf("expected 3 restored windows in numeric session 0, got %d:\n%s", len(lines), out)
	}
	want := [][3]string{
		{"homelab", "conv-1", "💤 "},
		{"dotfiles", "conv-2", "💤 "},
		{"portfolio", "conv-3", "💤 "},
	}
	for i, w := range want {
		parts := strings.Split(lines[i], "\t")
		if len(parts) < 3 || parts[0] != w[0] || parts[1] != w[1] || parts[2] != w[2] {
			t.Fatalf("window %d mismatch: got %q, want %v", i, lines[i], w)
		}
	}

	// Ensure cmdSnapshot preserves all 3 sleeping windows & their conversation IDs
	if err := cmdSnapshot(); err != nil {
		t.Fatalf("cmdSnapshot failed: %v", err)
	}
	after := loadStateReadOnly()
	if after.Sessions["0"] == nil || len(after.Sessions["0"].Windows) != 3 {
		t.Fatalf("expected 3 windows in web.json after snapshot, got %+v", after.Sessions["0"])
	}
	for i, w := range want {
		got := after.Sessions["0"].Windows[i]
		if got.Name != w[0] || got.ConversationID != w[1] {
			t.Fatalf("snapshot window %d mismatch: got %+v, want %s/%s", i, got, w[0], w[1])
		}
	}
}
