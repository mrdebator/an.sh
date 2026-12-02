// spidey — Zero-dependency, zero-network Tmux/Agent session orchestrator.
// Tracks Antigravity CLI conversation IDs via lifecycle hooks, provides semantic
// fzf switching, and performs lazy focus-triggered `--resume` after reboots.
package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
)

var (
	uuidPattern      = regexp.MustCompile(`[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}`)
	convTitlePattern = regexp.MustCompile(`\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}\s+\S+\s+(.+)$`)
)

type WebState struct {
	Version       int                          `json:"version"`
	UpdatedAt     string                       `json:"updatedAt"`
	Sessions      map[string]*SessionState     `json:"sessions"`
	Conversations map[string]*ConversationInfo `json:"conversations"`
}

type SessionState struct {
	RootCWD string         `json:"rootCwd"`
	Windows []*WindowState `json:"windows"`
}

type WindowState struct {
	Name           string `json:"name"`
	Locked         bool   `json:"locked"`
	CWD            string `json:"cwd"`
	ConversationID string `json:"conversationId,omitempty"`
}

type ConversationInfo struct {
	ID            string `json:"id"`
	Project       string `json:"project"`
	Workstream    string `json:"workstream"`
	CWD           string `json:"cwd"`
	LastUserInput string `json:"lastUserInput,omitempty"`
	UpdatedAt     string `json:"updatedAt"`
}

type HookPayload struct {
	ConversationID    string `json:"conversationId"`
	CWD               string `json:"cwd"`
	LastUserInput     string `json:"lastUserInput"`
	TerminationReason string `json:"terminationReason"`
}

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(1)
	}

	var err error
	switch os.Args[1] {
	case "hook":
		event := ""
		if len(os.Args) >= 3 {
			event = os.Args[2]
		}
		err = cmdHook(event, os.Stdin, os.Stdout)
	case "snapshot":
		err = cmdSnapshot()
	case "focus":
		err = cmdFocus()
	case "restore":
		err = runRestoreArgs(os.Args[2:])
	case "switch":
		err = cmdSwitch()
	case "attach":
		err = cmdAttach()
	case "bind":
		err = runBindArgs(os.Args[2:])
	case "toast":
		err = cmdToast()
	case "-h", "--help", "help":
		usage()
		return
	default:
		fmt.Fprintf(os.Stderr, "spidey: unknown subcommand %q\n", os.Args[1])
		usage()
		os.Exit(1)
	}

	if err != nil {
		fmt.Fprintf(os.Stderr, "spidey: %v\n", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "Usage: spidey <hook|snapshot|focus|restore|switch|attach|bind|toast>")
}

// --- Paths & Config ---

func stateDir() string {
	if v := os.Getenv("SPIDEY_STATE_DIR"); v != "" {
		return v
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".local", "state", "spidey")
}

func configFile() string {
	if v := os.Getenv("SPIDEY_CONFIG_FILE"); v != "" {
		return v
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".config", "spidey", "config.env")
}

func resolveAgentCmd() string {
	if v := strings.TrimSpace(os.Getenv("SPIDEY_AGENT_CMD")); v != "" {
		return v
	}
	if out, err := tmuxOut("show-environment", "-g", "SPIDEY_AGENT_CMD"); err == nil {
		if val, ok := strings.CutPrefix(strings.TrimSpace(out), "SPIDEY_AGENT_CMD="); ok {
			val = strings.TrimSpace(val)
			if val != "" {
				return val
			}
		}
	}
	if data, err := os.ReadFile(configFile()); err == nil {
		sc := bufio.NewScanner(bytes.NewReader(data))
		for sc.Scan() {
			line := strings.TrimSpace(sc.Text())
			line = strings.TrimPrefix(line, "export ")
			if strings.HasPrefix(line, "SPIDEY_AGENT_CMD=") {
				val := strings.TrimPrefix(line, "SPIDEY_AGENT_CMD=")
				val = strings.Trim(val, `"' `)
				if val != "" {
					return val
				}
			}
		}
	}
	return "agy"
}

// --- Atomic State Persistence (Flock + os.Rename) ---

func newEmptyState() *WebState {
	return &WebState{
		Version:       1,
		UpdatedAt:     time.Now().UTC().Format(time.RFC3339),
		Sessions:      make(map[string]*SessionState),
		Conversations: make(map[string]*ConversationInfo),
	}
}

func withStateLock(fn func(*WebState) error) error {
	dir := stateDir()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}

	lockPath := filepath.Join(dir, "web.lock")
	lockFile, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	defer lockFile.Close()

	if err := syscall.Flock(int(lockFile.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	defer syscall.Flock(int(lockFile.Fd()), syscall.LOCK_UN)

	statePath := filepath.Join(dir, "web.json")
	state := newEmptyState()
	if raw, err := os.ReadFile(statePath); err == nil && len(bytes.TrimSpace(raw)) > 0 {
		_ = json.Unmarshal(raw, state)
		if state.Sessions == nil {
			state.Sessions = make(map[string]*SessionState)
		}
		if state.Conversations == nil {
			state.Conversations = make(map[string]*ConversationInfo)
		}
		sanitizeWebState(state)
	}

	if err := fn(state); err != nil {
		return err
	}

	sanitizeWebState(state)
	state.Version = 1
	state.UpdatedAt = time.Now().UTC().Format(time.RFC3339)

	encoded, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return err
	}
	encoded = append(encoded, '\n')

	tmp, err := os.CreateTemp(dir, "web.json.tmp.*")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	if _, err := tmp.Write(encoded); err != nil {
		tmp.Close()
		os.Remove(tmpPath)
		return err
	}
	if err := tmp.Chmod(0o600); err != nil {
		tmp.Close()
		os.Remove(tmpPath)
		return err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmpPath)
		return err
	}
	return os.Rename(tmpPath, statePath)
}

func sanitizeWebState(s *WebState) {
	if s == nil {
		return
	}
	for k := range s.Conversations {
		if k == "" || strings.HasPrefix(k, "-") {
			delete(s.Conversations, k)
		}
	}
	for _, sess := range s.Sessions {
		if sess == nil {
			continue
		}
		for _, w := range sess.Windows {
			if w != nil && strings.HasPrefix(w.ConversationID, "-") {
				w.ConversationID = ""
			}
		}
	}
}

func loadStateReadOnly() *WebState {
	state := newEmptyState()
	raw, err := os.ReadFile(filepath.Join(stateDir(), "web.json"))
	if err != nil || len(bytes.TrimSpace(raw)) == 0 {
		return state
	}
	_ = json.Unmarshal(raw, state)
	if state.Sessions == nil {
		state.Sessions = make(map[string]*SessionState)
	}
	if state.Conversations == nil {
		state.Conversations = make(map[string]*ConversationInfo)
	}
	sanitizeWebState(state)
	return state
}

// --- Tmux Helpers ---

func tmuxCmd(args ...string) *exec.Cmd {
	if sock := os.Getenv("SPIDEY_TMUX_SOCKET"); sock != "" {
		full := append([]string{"-S", sock}, args...)
		return exec.Command("tmux", full...)
	}
	return exec.Command("tmux", args...)
}

func tmuxOut(args ...string) (string, error) {
	out, err := tmuxCmd(args...).Output()
	return strings.TrimRight(string(out), "\r\n"), err
}

func tmuxRun(args ...string) error {
	return tmuxCmd(args...).Run()
}

func setWindowState(winTarget, state, pending string) {
	if state != "" {
		_ = tmuxRun("set-option", "-w", "-t", winTarget, "@spidey_state", state)
	}
	icon := ""
	switch {
	case state == "running":
		icon = "⚡ "
	case state == "waiting":
		icon = "🔔 "
	case pending != "":
		icon = "💤 "
	}
	if icon != "" {
		_ = tmuxRun("set-option", "-w", "-t", winTarget, "@spidey_icon", icon)
	} else {
		_ = tmuxRun("set-option", "-w", "-u", "-t", winTarget, "@spidey_icon")
	}
}

// --- Subcommand: hook ---

func cmdHook(event string, stdin io.Reader, stdout io.Writer) error {
	// Always honor the Antigravity CLI JSON stdout hook contract.
	defer fmt.Fprintln(stdout, "{}")

	paneID := os.Getenv("TMUX_PANE")
	if paneID == "" {
		// Clean no-op inside Herdr or plain shells outside Tmux.
		return nil
	}

	raw, _ := io.ReadAll(stdin)
	var payload HookPayload
	if len(bytes.TrimSpace(raw)) > 0 {
		_ = json.Unmarshal(raw, &payload)
	}

	info, err := tmuxOut("display-message", "-p", "-t", paneID,
		"#{session_name}\t#{window_id}\t#{window_name}\t#{window_active}\t#{pane_current_path}")
	if err != nil || info == "" {
		return nil
	}
	parts := strings.Split(info, "\t")
	if len(parts) < 5 {
		return nil
	}
	sessName, winID, winName, winActive, panePath := parts[0], parts[1], parts[2], parts[3], parts[4]
	if payload.CWD == "" {
		payload.CWD = panePath
	}

	_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_role", "agent")
	if payload.ConversationID != "" {
		_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_conv_id", payload.ConversationID)
		_ = tmuxRun("set-option", "-w", "-t", winID, "@spidey_conv_id", payload.ConversationID)
	}

	switch event {
	case "session-start":
		setWindowState(winID, "idle", "")
	case "pre-invocation":
		setWindowState(winID, "running", "")
	case "stop":
		if winActive == "1" {
			setWindowState(winID, "idle", "")
		} else {
			setWindowState(winID, "waiting", "")
		}
	}

	return withStateLock(func(s *WebState) error {
		upsertWindow(s, sessName, winName, payload.CWD, payload.ConversationID, true)
		if payload.ConversationID != "" {
			prev := s.Conversations[payload.ConversationID]
			summary := sanitizeOneLine(payload.LastUserInput)
			if summary == "" && prev != nil {
				summary = prev.LastUserInput
			}
			s.Conversations[payload.ConversationID] = &ConversationInfo{
				ID:            payload.ConversationID,
				Project:       sessName,
				Workstream:    winName,
				CWD:           payload.CWD,
				LastUserInput: summary,
				UpdatedAt:     time.Now().UTC().Format(time.RFC3339),
			}
		}
		return nil
	})
}

func upsertWindow(s *WebState, sessName, winName, cwd, convID string, lock bool) {
	sess := s.Sessions[sessName]
	if sess == nil {
		sess = &SessionState{RootCWD: cwd}
		s.Sessions[sessName] = sess
	}
	if sess.RootCWD == "" {
		sess.RootCWD = cwd
	}
	for _, w := range sess.Windows {
		if w.Name == winName {
			if cwd != "" {
				w.CWD = cwd
			}
			if convID != "" {
				w.ConversationID = convID
			}
			if lock {
				w.Locked = true
			}
			return
		}
	}
	sess.Windows = append(sess.Windows, &WindowState{
		Name:           winName,
		Locked:         lock,
		CWD:            cwd,
		ConversationID: convID,
	})
}

func sanitizeOneLine(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) > 220 {
		return s[:217] + "..."
	}
	return s
}

func detectFzfWrapArgs() []string {
	out, err := exec.Command("fzf", "--help").Output()
	if err != nil {
		return nil
	}
	if bytes.Contains(out, []byte("--wrap[=MODE]")) {
		return []string{"--wrap=word", "--wrap-sign=   ↳ "}
	}
	if bytes.Contains(out, []byte("--wrap")) {
		return []string{"--wrap", "--wrap-sign=   ↳ "}
	}
	return nil
}

// --- Subcommand: snapshot ---

type detectedConv struct {
	paneID string
	convID string
}

func parseResumeArgv(args string) string {
	fields := strings.Fields(args)
	if len(fields) == 0 {
		return ""
	}
	for i := 0; i < len(fields); i++ {
		tok := fields[i]
		switch {
		case tok == "--resume" || tok == "--conversation":
			if i+1 < len(fields) {
				cand := strings.Trim(fields[i+1], `"'`)
				if cand != "" && !strings.HasPrefix(cand, "-") {
					return cand
				}
			}
		case strings.HasPrefix(tok, "--resume="):
			cand := strings.Trim(strings.TrimPrefix(tok, "--resume="), `"'`)
			if cand != "" {
				return cand
			}
		case strings.HasPrefix(tok, "--conversation="):
			cand := strings.Trim(strings.TrimPrefix(tok, "--conversation="), `"'`)
			if cand != "" {
				return cand
			}
		case tok == "-r":
			if i+1 < len(fields) {
				cand := strings.Trim(fields[i+1], `"'`)
				if cand != "" && !strings.HasPrefix(cand, "-") {
					if uuidPattern.MatchString(cand) || isAgentProcessArgv(fields) {
						return cand
					}
				}
			}
		}
	}
	return ""
}

func isAgentProcessArgv(fields []string) bool {
	agentBase := filepath.Base(strings.Fields(resolveAgentCmd())[0])
	limit := 2
	if len(fields) < limit {
		limit = len(fields)
	}
	for _, f := range fields[:limit] {
		base := filepath.Base(f)
		if base == "agy" || base == "antigravity" || (agentBase != "" && base == agentBase) {
			return true
		}
	}
	return false
}

func detectResumeConvIDs() map[string]detectedConv {
	result := make(map[string]detectedConv)

	panesOut, err := tmuxOut("list-panes", "-a", "-F", "#{window_id}\t#{pane_id}\t#{pane_pid}")
	if err != nil || panesOut == "" {
		return result
	}

	psOut, err := exec.Command("ps", "-eo", "pid=,ppid=,args=").Output()
	if err != nil || len(psOut) == 0 {
		return result
	}

	children := make(map[int][]int)
	argsByPID := make(map[int]string)
	sc := bufio.NewScanner(bytes.NewReader(psOut))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		f1 := strings.IndexAny(line, " \t")
		if f1 <= 0 {
			continue
		}
		pid, err := strconv.Atoi(line[:f1])
		if err != nil {
			continue
		}
		rest := strings.TrimSpace(line[f1:])
		f2 := strings.IndexAny(rest, " \t")
		if f2 <= 0 {
			continue
		}
		ppid, err := strconv.Atoi(rest[:f2])
		if err != nil {
			continue
		}
		args := strings.TrimSpace(rest[f2:])
		argsByPID[pid] = args
		children[ppid] = append(children[ppid], pid)
	}

	for _, line := range strings.Split(panesOut, "\n") {
		p := strings.Split(line, "\t")
		if len(p) < 3 {
			continue
		}
		winID, paneID := p[0], p[1]
		if _, already := result[winID]; already {
			continue
		}
		rootPID, err := strconv.Atoi(p[2])
		if err != nil {
			continue
		}
		queue := []int{rootPID}
		visited := map[int]bool{rootPID: true}
		for len(queue) > 0 {
			curr := queue[0]
			queue = queue[1:]
			if conv := parseResumeArgv(argsByPID[curr]); conv != "" {
				result[winID] = detectedConv{paneID: paneID, convID: conv}
				break
			}
			for _, ch := range children[curr] {
				if !visited[ch] {
					visited[ch] = true
					queue = append(queue, ch)
				}
			}
		}
	}
	return result
}

func cmdSnapshot() error {
	if restoring, err := tmuxOut("show-options", "-gqv", "@spidey_restoring"); err == nil && strings.TrimSpace(restoring) == "1" {
		return nil
	}

	out, err := tmuxOut("list-windows", "-a", "-F",
		"#{session_name}\t#{window_id}\t#{window_name}\t#{@spidey_locked}\t#{pane_current_path}\t#{@spidey_conv_id}\t#{@spidey_pending_resume}")
	if err != nil || out == "" {
		return nil
	}

	lines := strings.Split(out, "\n")
	var detected map[string]detectedConv
	for _, line := range lines {
		parts := strings.Split(line, "\t")
		if len(parts) >= 7 {
			cid, pending := parts[5], parts[6]
			if (cid == "" || strings.HasPrefix(cid, "-")) && (pending == "" || strings.HasPrefix(pending, "-")) {
				detected = detectResumeConvIDs()
				break
			}
		}
	}

	return withStateLock(func(s *WebState) error {
		seenSessions := make(map[string]*SessionState)
		for _, line := range lines {
			parts := strings.Split(line, "\t")
			if len(parts) < 7 {
				continue
			}
			sessName, winID, winName, lockedStr, cwd, convID, pendingResume := parts[0], parts[1], parts[2], parts[3], parts[4], parts[5], parts[6]
			if strings.HasPrefix(convID, "-") {
				_ = tmuxRun("set-option", "-w", "-u", "-t", winID, "@spidey_conv_id")
				convID = ""
			}
			if convID == "" && pendingResume != "" && !strings.HasPrefix(pendingResume, "-") {
				convID = pendingResume
			}
			if convID == "" && detected != nil {
				if hit, ok := detected[winID]; ok && hit.convID != "" {
					convID = hit.convID
					_ = tmuxRun("set-option", "-p", "-t", hit.paneID, "@spidey_role", "agent")
					_ = tmuxRun("set-option", "-p", "-t", hit.paneID, "@spidey_conv_id", convID)
					_ = tmuxRun("set-option", "-w", "-t", winID, "@spidey_conv_id", convID)
				}
			}
			sess := seenSessions[sessName]
			if sess == nil {
				sess = &SessionState{RootCWD: cwd}
				seenSessions[sessName] = sess
			}
			// Preserve existing convID if window wasn't explicitly re-tagged yet
			if convID == "" && s.Sessions[sessName] != nil {
				for _, old := range s.Sessions[sessName].Windows {
					if old.Name == winName && old.ConversationID != "" {
						convID = old.ConversationID
						break
					}
				}
			}
			sess.Windows = append(sess.Windows, &WindowState{
				Name:           winName,
				Locked:         lockedStr == "1",
				CWD:            cwd,
				ConversationID: convID,
			})
		}
		if len(seenSessions) > 0 {
			s.Sessions = seenSessions
		}
		return nil
	})
}

// --- Subcommand: focus ---

func cmdFocus() error {
	// Clear unread waiting badge on the currently focused window
	winInfo, err := tmuxOut("display-message", "-p", "#{window_id}\t#{@spidey_state}")
	if err != nil || winInfo == "" {
		return nil
	}
	wp := strings.Split(winInfo, "\t")
	if len(wp) >= 2 && wp[1] == "waiting" {
		setWindowState(wp[0], "idle", "")
	}

	// Lazily resume any pending agent pane inside the newly focused window
	panesOut, err := tmuxOut("list-panes", "-t", wp[0], "-F", "#{pane_id}\t#{@spidey_pending_resume}")
	if err != nil || panesOut == "" {
		return nil
	}
	agentCmd := resolveAgentCmd()
	resumedAny := false
	for _, line := range strings.Split(panesOut, "\n") {
		parts := strings.Split(line, "\t")
		if len(parts) < 2 || parts[1] == "" {
			continue
		}
		paneID, convID := parts[0], parts[1]
		_ = tmuxRun("set-option", "-p", "-u", "-t", paneID, "@spidey_pending_resume")
		_ = tmuxRun("set-option", "-w", "-u", "-t", wp[0], "@spidey_pending_resume")
		_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_role", "agent")
		_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_conv_id", convID)
		_ = tmuxRun("set-option", "-w", "-t", wp[0], "@spidey_conv_id", convID)
		_ = tmuxRun("send-keys", "-t", paneID, fmt.Sprintf("%s --resume %s", agentCmd, convID), "C-m")
		resumedAny = true
	}
	if resumedAny {
		setWindowState(wp[0], "idle", "")
	}
	return nil
}

// --- Subcommand: restore ---

func isInteractiveTTY(f *os.File) bool {
	fi, err := f.Stat()
	return err == nil && (fi.Mode()&os.ModeCharDevice) != 0
}

func runRestoreArgs(args []string) error {
	fs := flag.NewFlagSet("restore", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	detached := fs.Bool("d", false, "restore detached without attaching")
	detachedLong := fs.Bool("detached", false, "restore detached without attaching")
	if err := fs.Parse(args); err != nil {
		return fmt.Errorf("restore flags: %w (usage: spidey restore [-d|--detached])", err)
	}
	if _, err := restoreTopology(os.Stderr); err != nil {
		return err
	}
	if !*detached && !*detachedLong && os.Getenv("TMUX") == "" && isInteractiveTTY(os.Stdin) {
		return attachOrNewTmuxSession()
	}
	if os.Getenv("TMUX") != "" {
		fmt.Fprintln(os.Stderr, "spidey: press Ctrl+a Space (or Alt+Shift+H/L) to jump to restored windows")
	}
	return nil
}

func cmdRestore() error {
	_, err := restoreTopology(io.Discard)
	return err
}

func restoreTopology(logw io.Writer) (int, error) {
	state := loadStateReadOnly()
	if len(state.Sessions) == 0 {
		fmt.Fprintln(logw, "spidey: no saved sessions to restore")
		return 0, nil
	}

	home, _ := os.UserHomeDir()
	existingSessions := make(map[string]bool)
	if out, err := tmuxOut("list-sessions", "-F", "#{session_name}"); err == nil && out != "" {
		for _, name := range strings.Split(out, "\n") {
			if name != "" {
				existingSessions[name] = true
			}
		}
	}
	existingWindows := make(map[string]map[string]bool)
	if out, err := tmuxOut("list-windows", "-a", "-F", "#{session_name}\t#{window_name}"); err == nil && out != "" {
		for _, line := range strings.Split(out, "\n") {
			p := strings.SplitN(line, "\t", 2)
			if len(p) == 2 {
				if existingWindows[p[0]] == nil {
					existingWindows[p[0]] = make(map[string]bool)
				}
				existingWindows[p[0]][p[1]] = true
			}
		}
	}

	restoringFlagSet := false
	if len(existingSessions) > 0 {
		_ = tmuxRun("set-option", "-g", "@spidey_restoring", "1")
		restoringFlagSet = true
	}
	defer func() {
		if restoringFlagSet {
			_ = tmuxRun("set-option", "-g", "-u", "@spidey_restoring")
		}
	}()

	var sessionNames []string
	for name := range state.Sessions {
		sessionNames = append(sessionNames, name)
	}
	sort.Strings(sessionNames)

	totalRestored := 0
	for _, sessName := range sessionNames {
		sess := state.Sessions[sessName]
		if sess == nil || len(sess.Windows) == 0 {
			continue
		}
		var restoredNames []string
		sessTarget := sessName + ":"

		for _, w := range sess.Windows {
			if existingWindows[sessName] != nil && existingWindows[sessName][w.Name] {
				continue
			}

			cwd := w.CWD
			if cwd == "" {
				cwd = sess.RootCWD
			}
			if info, err := os.Stat(cwd); err != nil || !info.IsDir() {
				cwd = home
			}

			if !existingSessions[sessName] {
				if err := tmuxRun("new-session", "-d", "-s", sessName, "-n", w.Name, "-c", cwd); err != nil {
					return totalRestored, err
				}
				existingSessions[sessName] = true
				if !restoringFlagSet {
					_ = tmuxRun("set-option", "-g", "@spidey_restoring", "1")
					restoringFlagSet = true
				}
			} else {
				if err := tmuxRun("new-window", "-d", "-t", sessTarget, "-n", w.Name, "-c", cwd); err != nil {
					continue
				}
			}
			if existingWindows[sessName] == nil {
				existingWindows[sessName] = make(map[string]bool)
			}
			existingWindows[sessName][w.Name] = true

			target := sessName + ":" + w.Name
			_ = tmuxRun("set-option", "-w", "-t", target, "automatic-rename", "off")
			_ = tmuxRun("set-option", "-w", "-t", target, "@spidey_locked", "1")
			if w.ConversationID != "" {
				_ = tmuxRun("set-option", "-w", "-t", target, "@spidey_pending_resume", w.ConversationID)
				_ = tmuxRun("set-option", "-w", "-t", target, "@spidey_conv_id", w.ConversationID)
				setWindowState(target, "idle", w.ConversationID)
				if paneID, err := tmuxOut("display-message", "-p", "-t", target, "#{pane_id}"); err == nil && paneID != "" {
					_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_role", "agent")
					_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_pending_resume", w.ConversationID)
					_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_conv_id", w.ConversationID)
				}
			}
			restoredNames = append(restoredNames, w.Name)
		}

		if len(restoredNames) > 0 {
			totalRestored += len(restoredNames)
			fmt.Fprintf(logw, "spidey: restored session %q (%s)\n", sessName, strings.Join(restoredNames, ", "))
		}
	}
	if totalRestored == 0 {
		fmt.Fprintln(logw, "spidey: all saved sessions are already running")
	}
	return totalRestored, nil
}

// --- Subcommand: attach & switch ---

func attachOrNewTmuxSession() error {
	cmd := tmuxCmd("attach-session")
	cmd.Stdin = os.Stdin
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if err := cmd.Run(); err != nil {
		// No sessions exist yet: start a fresh session
		fresh := tmuxCmd("new-session")
		fresh.Stdin = os.Stdin
		fresh.Stdout = os.Stdout
		fresh.Stderr = os.Stderr
		return fresh.Run()
	}
	return nil
}

func cmdAttach() error {
	if _, err := tmuxOut("list-sessions"); err != nil {
		_, _ = restoreTopology(os.Stderr)
	}
	return attachOrNewTmuxSession()
}

func cmdSwitch() error {
	if _, err := exec.LookPath("fzf"); err != nil {
		return errors.New("fzf is required for spidey switch")
	}

	var rows []string
	state := loadStateReadOnly()

	// 1. Active Tmux windows
	if out, err := tmuxOut("list-windows", "-a", "-F",
		"#{session_name}:#{window_index}\t#{session_name}\t#{window_name}\t#{@spidey_state}\t#{@spidey_pending_resume}\t#{@spidey_conv_id}"); err == nil && out != "" {
		for _, line := range strings.Split(out, "\n") {
			p := strings.Split(line, "\t")
			if len(p) < 6 {
				continue
			}
			target, sess, win, st, pending, convID := p[0], p[1], p[2], p[3], p[4], p[5]
			badge := "○"
			switch {
			case st == "running":
				badge = "⚡"
			case st == "waiting":
				badge = "🔔"
			case pending != "":
				badge = "💤"
			}
			summary := ""
			if conv := state.Conversations[convID]; conv != nil && conv.LastUserInput != "" {
				summary = " — " + conv.LastUserInput
			}
			rows = append(rows, fmt.Sprintf("WIN|%s\t%s %s :: %s%s", target, badge, sess, win, summary))
		}
	}

	// 2. Historical conversations from web.json (sorted newest first)
	var convs []*ConversationInfo
	for _, c := range state.Conversations {
		convs = append(convs, c)
	}
	sort.Slice(convs, func(i, j int) bool { return convs[i].UpdatedAt > convs[j].UpdatedAt })
	for _, c := range convs {
		rows = append(rows, fmt.Sprintf("HIST|%s\t🕘 [history] %s :: %s — %s", c.ID, c.Project, c.Workstream, c.LastUserInput))
	}

	// 3. Zoxide project directories (optional)
	if _, err := exec.LookPath("zoxide"); err == nil {
		if zout, err := exec.Command("zoxide", "query", "-l").Output(); err == nil {
			for _, dir := range strings.Split(strings.TrimSpace(string(zout)), "\n") {
				if dir != "" {
					rows = append(rows, fmt.Sprintf("DIR|%s\t📁 [project] %s", dir, dir))
				}
			}
		}
	}

	if len(rows) == 0 {
		return nil
	}

	previewCmd := `id={1}; kind=${id%%|*}; val=${id#*|}; case "$kind" in WIN) tmux capture-pane -ep -t "$val" 2>/dev/null ;; DIR) ls -la "$val" 2>/dev/null | head -n 30 ;; HIST) echo "Conversation ID: $val" ;; esac`
	fzfArgs := []string{
		"--ansi",
		"--reverse",
		"--delimiter=\t",
		"--with-nth=2",
	}
	fzfArgs = append(fzfArgs, detectFzfWrapArgs()...)
	fzfArgs = append(fzfArgs,
		"--expect=ctrl-r,ctrl-n,ctrl-b",
		"--header=Enter: jump/resume | Ctrl-r: rename | Ctrl-n: new | Ctrl-b: bind conv",
		"--preview="+previewCmd,
		"--preview-window=right:40%:wrap",
	)
	fzf := exec.Command("fzf", fzfArgs...)
	fzf.Stdin = strings.NewReader(strings.Join(rows, "\n") + "\n")
	fzf.Stderr = os.Stderr
	outBytes, err := fzf.Output()
	if err != nil {
		// User pressed Esc / Ctrl-c
		return nil
	}

	lines := strings.Split(strings.TrimRight(string(outBytes), "\n"), "\n")
	if len(lines) == 0 {
		return nil
	}
	key := lines[0]
	selection := ""
	if len(lines) > 1 {
		selection = lines[1]
	}

	if key == "ctrl-r" {
		return promptRenameCurrentWindow()
	}
	if key == "ctrl-n" {
		return promptNewWorkstream()
	}
	if key == "ctrl-b" {
		return cmdBind("")
	}
	if selection == "" {
		return nil
	}

	idField := strings.SplitN(selection, "\t", 2)[0]
	kind, val, ok := strings.Cut(idField, "|")
	if !ok {
		return nil
	}

	switch kind {
	case "WIN":
		return tmuxRun("switch-client", "-t", val)
	case "DIR":
		sessName := sanitizeSessionName(filepath.Base(val))
		if tmuxRun("has-session", "-t", sessName+":") != nil {
			if err := tmuxRun("new-session", "-d", "-s", sessName, "-c", val); err != nil {
				return err
			}
		}
		return tmuxRun("switch-client", "-t", sessName+":")
	case "HIST":
		c := state.Conversations[val]
		if c == nil {
			return nil
		}
		sessName := sanitizeSessionName(c.Project)
		if sessName == "" {
			sessName = "spidey"
		}
		cwd := c.CWD
		if info, err := os.Stat(cwd); err != nil || !info.IsDir() {
			cwd, _ = os.UserHomeDir()
		}
		winName := c.Workstream
		if winName == "" {
			winName = "resume"
		}
		if tmuxRun("has-session", "-t", sessName+":") != nil {
			_ = tmuxRun("new-session", "-d", "-s", sessName, "-n", winName, "-c", cwd)
		} else {
			_ = tmuxRun("new-window", "-d", "-t", sessName+":", "-n", winName, "-c", cwd)
		}
		target := sessName + ":" + winName
		_ = tmuxRun("set-option", "-w", "-t", target, "automatic-rename", "off")
		_ = tmuxRun("set-option", "-w", "-t", target, "@spidey_locked", "1")
		_ = tmuxRun("send-keys", "-t", target, fmt.Sprintf("%s --resume %s", resolveAgentCmd(), c.ID), "C-m")
		return tmuxRun("switch-client", "-t", target)
	}
	return nil
}

func promptRenameCurrentWindow() error {
	fmt.Fprint(os.Stderr, "New workstream name: ")
	sc := bufio.NewScanner(os.Stdin)
	if !sc.Scan() {
		return nil
	}
	name := strings.TrimSpace(sc.Text())
	if name == "" {
		return nil
	}
	if err := tmuxRun("rename-window", name); err != nil {
		return err
	}
	_ = tmuxRun("set-option", "-w", "automatic-rename", "off")
	_ = tmuxRun("set-option", "-w", "@spidey_locked", "1")
	return cmdSnapshot()
}

func promptNewWorkstream() error {
	fmt.Fprint(os.Stderr, "New workstream window name: ")
	sc := bufio.NewScanner(os.Stdin)
	if !sc.Scan() {
		return nil
	}
	name := strings.TrimSpace(sc.Text())
	if name == "" {
		return nil
	}
	cwd, _ := tmuxOut("display-message", "-p", "#{pane_current_path}")
	if cwd == "" {
		cwd, _ = os.UserHomeDir()
	}
	if err := tmuxRun("new-window", "-n", name, "-c", cwd); err != nil {
		return err
	}
	_ = tmuxRun("set-option", "-w", "automatic-rename", "off")
	_ = tmuxRun("set-option", "-w", "@spidey_locked", "1")
	_ = tmuxRun("send-keys", resolveAgentCmd(), "C-m")
	return cmdSnapshot()
}

// --- Subcommand: bind ---

func runBindArgs(args []string) error {
	fs := flag.NewFlagSet("bind", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	limit := fs.Int("limit", 0, "maximum recent conversations to show (0 for all)")
	if err := fs.Parse(args); err != nil {
		return fmt.Errorf("bind flags: %w (usage: spidey bind [--limit N] [conversation-id])", err)
	}
	if fs.NArg() > 1 {
		return errors.New("usage: spidey bind [--limit N] [conversation-id]")
	}
	convID := ""
	if fs.NArg() == 1 {
		convID = fs.Arg(0)
	}
	return cmdBindWithLimit(convID, *limit)
}

func prepareConversationPicker(raw string, limit int) (string, []string) {
	var colHeader string
	var rows []string
	for _, line := range strings.Split(raw, "\n") {
		clean := strings.TrimRight(line, "\r")
		trimmed := strings.TrimSpace(clean)
		if trimmed == "" {
			continue
		}
		if colHeader == "" && strings.HasPrefix(trimmed, "ID ") {
			colHeader = clean
			continue
		}
		if uuidPattern.MatchString(clean) {
			rows = append(rows, clean)
		}
	}
	// Reverse chronological (oldest-first) output to newest-first (recency descending)
	for i, j := 0, len(rows)-1; i < j; i, j = i+1, j-1 {
		rows[i], rows[j] = rows[j], rows[i]
	}
	if limit > 0 && len(rows) > limit {
		rows = rows[:limit]
	}
	return colHeader, rows
}

func extractConversationTitle(line string) string {
	m := convTitlePattern.FindStringSubmatch(strings.TrimSpace(line))
	if len(m) >= 2 {
		return sanitizeOneLine(m[1])
	}
	return ""
}

func cmdBind(convID string) error {
	return cmdBindWithLimit(convID, 0)
}

func cmdBindWithLimit(convID string, limit int) error {
	convID = strings.TrimSpace(convID)
	if strings.HasPrefix(convID, "-") {
		return fmt.Errorf("invalid conversation ID %q", convID)
	}
	if os.Getenv("TMUX") == "" && os.Getenv("SPIDEY_TMUX_SOCKET") == "" {
		return errors.New("spidey bind must be run inside a Tmux session")
	}

	args := []string{"display-message", "-p"}
	if pane := os.Getenv("TMUX_PANE"); pane != "" {
		args = append(args, "-t", pane)
	}
	args = append(args, "#{session_name}\t#{window_id}\t#{window_name}\t#{pane_id}\t#{pane_current_path}")

	info, err := tmuxOut(args...)
	if err != nil || info == "" {
		return fmt.Errorf("failed to inspect current Tmux window: %w", err)
	}
	parts := strings.Split(info, "\t")
	if len(parts) < 5 {
		return errors.New("unexpected Tmux display-message output")
	}
	sessName, winID, winName, paneID, panePath := parts[0], parts[1], parts[2], parts[3], parts[4]

	pickedTitle := ""
	if convID == "" {
		if _, err := exec.LookPath("fzf"); err != nil {
			return errors.New("fzf is required for interactive spidey bind (or pass a conversation ID)")
		}
		cmdFields := strings.Fields(resolveAgentCmd())
		if len(cmdFields) == 0 {
			return errors.New("unable to resolve agent CLI command")
		}
		listArgs := append(cmdFields[1:], "conversations", "list", "--sort", "age", "--limit", "0")
		listOut, err := exec.Command(cmdFields[0], listArgs...).Output()
		if err != nil {
			return fmt.Errorf("failed to list conversations via %q: %w", cmdFields[0], err)
		}
		colHeader, rows := prepareConversationPicker(string(listOut), limit)
		if len(rows) == 0 {
			return errors.New("no saved conversations found")
		}

		fzfHeader := "Select conversation to bind to " + sessName + ":" + winName + " (newest first)"
		if colHeader != "" {
			fzfHeader += "\n" + colHeader
		}
		fzf := exec.Command("fzf",
			"--ansi",
			"--reverse",
			"--no-sort",
			"--header="+fzfHeader,
		)
		fzf.Stdin = strings.NewReader(strings.Join(rows, "\n") + "\n")
		fzf.Stderr = os.Stderr
		selBytes, err := fzf.Output()
		if err != nil {
			return nil
		}
		selected := strings.TrimSpace(string(selBytes))
		convID = uuidPattern.FindString(selected)
		if convID == "" {
			return fmt.Errorf("could not extract conversation UUID from selected line: %q", selected)
		}
		pickedTitle = extractConversationTitle(selected)
	}

	_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_role", "agent")
	_ = tmuxRun("set-option", "-p", "-t", paneID, "@spidey_conv_id", convID)
	_ = tmuxRun("set-option", "-w", "-t", winID, "@spidey_conv_id", convID)
	_ = tmuxRun("set-option", "-w", "-t", winID, "@spidey_locked", "1")
	_ = tmuxRun("set-option", "-w", "-t", winID, "automatic-rename", "off")

	if err := withStateLock(func(s *WebState) error {
		upsertWindow(s, sessName, winName, panePath, convID, true)
		prev := s.Conversations[convID]
		summary := ""
		if prev != nil {
			summary = prev.LastUserInput
		}
		if summary == "" {
			summary = pickedTitle
		}
		s.Conversations[convID] = &ConversationInfo{
			ID:            convID,
			Project:       sessName,
			Workstream:    winName,
			CWD:           panePath,
			LastUserInput: summary,
			UpdatedAt:     time.Now().UTC().Format(time.RFC3339),
		}
		return nil
	}); err != nil {
		return err
	}

	fmt.Fprintf(os.Stdout, "Bound %s:%s -> %s\n", sessName, winName, convID)
	return nil
}

// --- Subcommand: toast ---

func lerpChannel(a, b int, t float64) int {
	if t <= 0 {
		return a
	}
	if t >= 1 {
		return b
	}
	s := t * t * (3 - 2*t)
	return a + int(float64(b-a)*s+0.5)
}

func renderToastFrame(w io.Writer, t float64) {
	// Interpolate Catppuccin Mocha Base (#1e1e2e) -> Green icon (#a6e3a1) + Text (#cdd6f4)
	const bgR, bgG, bgB = 30, 30, 46
	ir := lerpChannel(bgR, 166, t)
	ig := lerpChannel(bgG, 227, t)
	ib := lerpChannel(bgB, 161, t)
	tr := lerpChannel(bgR, 205, t)
	tg := lerpChannel(bgG, 214, t)
	tb := lerpChannel(bgB, 244, t)
	fmt.Fprintf(w, "\r   \033[38;2;%d;%d;%dm󰅍 \033[1;38;2;%d;%d;%dmCopied\033[0m   ", ir, ig, ib, tr, tg, tb)
}

func cmdToast() error {
	fmt.Fprint(os.Stdout, "\033[?25l")
	defer fmt.Fprint(os.Stdout, "\033[0m\033[?25h")

	if os.Getenv("SPIDEY_TOAST_FAST") == "1" {
		renderToastFrame(os.Stdout, 1.0)
		time.Sleep(time.Millisecond)
		return nil
	}

	dismiss := make(chan struct{}, 1)
	go func() {
		var buf [1]byte
		if n, err := os.Stdin.Read(buf[:]); err == nil && n > 0 {
			select {
			case dismiss <- struct{}{}:
			default:
			}
		}
	}()

	const (
		fadeInSteps  = 9
		fadeOutSteps = 11
		frameDur     = 20 * time.Millisecond
		holdDur      = 650 * time.Millisecond
	)

	waitOrDismiss := func(d time.Duration) bool {
		timer := time.NewTimer(d)
		defer timer.Stop()
		select {
		case <-dismiss:
			return true
		case <-timer.C:
			return false
		}
	}

	for i := 1; i <= fadeInSteps; i++ {
		renderToastFrame(os.Stdout, float64(i)/float64(fadeInSteps))
		if waitOrDismiss(frameDur) {
			return nil
		}
	}
	if waitOrDismiss(holdDur) {
		return nil
	}
	for i := fadeOutSteps - 1; i >= 0; i-- {
		renderToastFrame(os.Stdout, float64(i)/float64(fadeOutSteps))
		if waitOrDismiss(frameDur) {
			return nil
		}
	}
	return nil
}

func sanitizeSessionName(name string) string {
	r := strings.NewReplacer(".", "_", ":", "_", " ", "-")
	return r.Replace(strings.TrimSpace(name))
}
