package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/Shougo/goda.vim/host"
	"github.com/Shougo/goda.vim/sdk"
)

type adapter struct {
	ctx    context.Context
	cancel context.CancelFunc
	slots  chan struct{}
}

func (*adapter) Name() string       { return "glyph" }
func (*adapter) ScriptVersion() int { return 1 }
func (a *adapter) Close(context.Context) error {
	a.cancel()
	return nil
}

func (a *adapter) Handlers() map[string]sdk.Handler {
	return map[string]sdk.Handler{
		"read_status": a.dispatch(statusRequest), "read_log": a.dispatch(logRequest),
		"read_graph": a.dispatch(graphRequest), "stash_pop": a.dispatch(stashPopRequest),
		"exec": a.dispatch(execRequest), "exec_remote": a.dispatchFor(remoteRequest, 120*time.Second),
	}
}

type operation func(context.Context, []any) (any, error)

func (a *adapter) dispatch(op operation) sdk.Handler {
	return a.dispatchFor(op, 8*time.Second)
}

func (a *adapter) dispatchFor(op operation, budget time.Duration) sdk.Handler {
	return func(_ context.Context, h sdk.Host, args []any) (any, error) {
		if len(args) == 0 {
			return nil, errors.New("missing request ID")
		}
		id, ok := sdk.Int(args[0])
		if !ok {
			return nil, errors.New("invalid request ID")
		}
		go func() {
			ctx, cancel := context.WithTimeout(a.ctx, budget)
			defer cancel()
			var value any
			var err error
			select {
			case a.slots <- struct{}{}:
				defer func() { <-a.slots }()
				value, err = op(ctx, args[1:])
			case <-ctx.Done():
				err = ctx.Err()
			}
			if a.ctx.Err() != nil {
				return
			}
			if err != nil {
				_ = h.Notify(a.ctx, "glyph#event", id, false, err.Error())
				return
			}
			_ = h.Notify(a.ctx, "glyph#event", id, true, value)
		}()
		return nil, nil
	}
}

type capped struct {
	buf      bytes.Buffer
	max      int
	exceeded bool
}

func (c *capped) Write(p []byte) (int, error) {
	if c.buf.Len()+len(p) > c.max {
		c.exceeded = true
		return 0, errors.New("Git output exceeds the display limit")
	}
	return c.buf.Write(p)
}

type gitResult struct {
	out, diagnostic string
	code            int
}

func scopedEnv() []string {
	var result []string
	for _, entry := range os.Environ() {
		name, _, _ := strings.Cut(entry, "=")
		switch name {
		case "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_PREFIX",
			"GIT_NAMESPACE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
			"GIT_QUARANTINE_PATH", "GIT_SHALLOW_FILE", "GIT_OPTIONAL_LOCKS",
			"GIT_LITERAL_PATHSPECS", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS":
			continue
		}
		result = append(result, entry)
	}
	return append(result, "GIT_OPTIONAL_LOCKS=0")
}

// Keep Git and the hooks/filters it starts in one process group. Give Git time
// to run its lockfile cleanup handlers before forcibly stopping that group.
func gracefulGitCancel(cmd *exec.Cmd) func() {
	const grace = 750 * time.Millisecond
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	// The group gets SIGKILL first; this is also a bound on inherited pipes.
	cmd.WaitDelay = grace + 200*time.Millisecond
	var escalation *time.Timer
	done := make(chan struct{})
	cmd.Cancel = func() error {
		pgid := -cmd.Process.Pid
		err := syscall.Kill(pgid, syscall.SIGTERM)
		if errors.Is(err, syscall.ESRCH) {
			return os.ErrProcessDone
		}
		escalation = time.AfterFunc(grace, func() {
			_ = syscall.Kill(pgid, syscall.SIGKILL)
			close(done)
		})
		return err
	}
	return func() {
		// Cmd.Run waits for Cancel to return. If descendants are still in the
		// group after Git exits, allow them their grace period too.
		if escalation == nil {
			return
		}
		if errors.Is(syscall.Kill(-cmd.Process.Pid, 0), syscall.ESRCH) && escalation.Stop() {
			return
		}
		<-done
	}
}

func runGit(ctx context.Context, root string, stdin []byte, args ...string) (gitResult, error) {
	if root == "" {
		return gitResult{}, errors.New("missing Git working directory")
	}
	flags := []string{"--no-pager"}
	// Only commands taking selected file paths need literal mode. Git can
	// export the flag to hooks, which may rely on normal glob expansion.
	switch args[0] {
	case "diff", "show", "add", "reset", "rm", "log":
		if i := slices.Index(args, "--"); i >= 0 && i+1 < len(args) {
			flags = append(flags, "--literal-pathspecs")
		}
	}
	cmd := exec.CommandContext(ctx, "git", append(flags, args...)...)
	cmd.Dir, cmd.Env = root, scopedEnv()
	switch args[0] {
	case "fetch", "pull", "push":
		cmd.Env = append(cmd.Env, "GIT_TERMINAL_PROMPT=0")
	}
	cmd.Stdin = bytes.NewReader(stdin)
	finishCancel := gracefulGitCancel(cmd)
	out, diagnostic := &capped{max: 4 << 20}, &capped{max: 64 << 10}
	cmd.Stdout, cmd.Stderr = out, diagnostic
	err := cmd.Run()
	finishCancel()
	if ctx.Err() != nil {
		return gitResult{}, fmt.Errorf("Git %s: %w", args[0], ctx.Err())
	}
	if out.exceeded || diagnostic.exceeded {
		return gitResult{}, fmt.Errorf("Git %s output exceeds the display limit", args[0])
	}
	result := gitResult{out: out.buf.String(), diagnostic: diagnostic.buf.String()}
	if err == nil {
		return result, nil
	}
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.ExitCode() >= 0 {
		result.code = exit.ExitCode()
		return result, nil
	}
	return gitResult{}, fmt.Errorf("Git %s: %w", args[0], err)
}

func (r gitResult) failure() error {
	if s := strings.TrimSpace(r.diagnostic); s != "" {
		return errors.New(s)
	}
	return fmt.Errorf("Git exited with status %d", r.code)
}

func binaryField(record map[string]any, key, value string) {
	if utf8.ValidString(value) {
		record[key] = value
	} else {
		record[key+"_b64"] = base64.StdEncoding.EncodeToString([]byte(value))
	}
}

func execRequest(ctx context.Context, raw []any) (any, error) {
	return gitRequest(ctx, raw, false)
}

func remoteRequest(ctx context.Context, raw []any) (any, error) {
	return gitRequest(ctx, raw, true)
}

func gitRequest(ctx context.Context, raw []any, remote bool) (any, error) {
	var root, encodedInput string
	var encoded []string
	if err := sdk.DecodeArgs(raw, &root, &encoded, &encodedInput); err != nil {
		return nil, err
	}
	args := make([]string, len(encoded))
	for i, s := range encoded {
		b, err := base64.StdEncoding.DecodeString(s)
		if err != nil {
			return nil, err
		}
		args[i] = string(b)
	}
	if len(args) == 0 {
		return nil, errors.New("missing Git operation")
	}
	switch args[0] {
	case "fetch", "pull", "push":
		if !remote {
			return nil, errors.New("network Git operation requires the remote handler")
		}
	case "rev-parse", "symbolic-ref", "write-tree", "diff", "show", "add", "reset", "rm", "apply",
		"for-each-ref", "check-ref-format", "switch", "remote", "config", "stash":
		if remote {
			return nil, errors.New("unsupported remote Git operation")
		}
	default:
		return nil, errors.New("unsupported Git operation")
	}
	input, err := base64.StdEncoding.DecodeString(encodedInput)
	if err != nil {
		return nil, err
	}
	var result gitResult
	if args[0] == "stash" {
		if len(args) < 2 {
			return nil, errors.New("missing Git stash operation")
		}
		switch args[1] {
		case "push":
			err = withStashLock(ctx, root, func() error {
				result, err = runGit(ctx, root, input, args...)
				return err
			})
		case "list", "apply":
			result, err = runGit(ctx, root, input, args...)
		default:
			return nil, errors.New("unsupported Git stash operation")
		}
	} else {
		result, err = runGit(ctx, root, input, args...)
	}
	if err != nil {
		return nil, err
	}
	response := map[string]any{"code": result.code}
	binaryField(response, "stdout", result.out)
	binaryField(response, "stderr", result.diagnostic)
	return response, nil
}

func parseStatus(output string) (map[string]any, error) {
	if !strings.HasSuffix(output, "\x00") {
		return nil, errors.New("incomplete Git status")
	}
	header, data, _ := strings.Cut(output, "\x00")
	if !strings.HasPrefix(header, "## ") {
		return nil, errors.New("missing Git status branch")
	}
	sections := map[string][]any{"untracked": {}, "staged": {}, "worktree": {}, "conflicts": {}}
	for data != "" {
		record, rest, _ := strings.Cut(data, "\x00")
		data = rest
		if len(record) < 4 || record[2] != ' ' {
			return nil, errors.New("invalid Git status record")
		}
		x, y := record[0], record[1]
		entry := map[string]any{"x": string(x), "y": string(y)}
		binaryField(entry, "path", record[3:])
		if x == 'R' || x == 'C' || y == 'R' || y == 'C' {
			old, rest, ok := strings.Cut(data, "\x00")
			if !ok || old == "" {
				return nil, errors.New("missing Git rename source")
			}
			data = rest
			binaryField(entry, "old", old)
		}
		switch {
		case x == '?':
			sections["untracked"] = append(sections["untracked"], entry)
		case x == 'U' || y == 'U' || (x == y && (x == 'A' || x == 'D')):
			sections["conflicts"] = append(sections["conflicts"], entry)
		default:
			if x != ' ' {
				sections["staged"] = append(sections["staged"], entry)
			}
			if y != ' ' {
				sections["worktree"] = append(sections["worktree"], entry)
			}
		}
	}
	result := map[string]any{}
	binaryField(result, "branch", header[3:])
	for key, rows := range sections {
		result[key] = rows
	}
	return result, nil
}

func statusRequest(ctx context.Context, raw []any) (any, error) {
	var root string
	var recent bool
	if err := sdk.DecodeArgs(raw, &root, &recent); err != nil {
		return nil, err
	}
	type outcome struct {
		log []any
		err error
	}
	var history chan outcome
	if recent {
		history = make(chan outcome, 1)
		go func() {
			log, err := readLog(ctx, root, 10)
			history <- outcome{log, err}
		}()
	}
	res, err := runGit(ctx, root, nil, "status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all")
	if err != nil {
		return nil, err
	}
	if res.code != 0 {
		return nil, res.failure()
	}
	snapshot, err := parseStatus(res.out)
	if err != nil {
		return nil, err
	}
	if history != nil {
		result := <-history
		if result.err != nil {
			snapshot["history_error"] = result.err.Error()
		} else {
			snapshot["history"] = result.log
		}
	}
	return snapshot, nil
}

const commitFormat = "%H%x00%h%x00%at%x00%aN%x00%D%x00%s"

func historyRecord(fields []string) (map[string]any, error) {
	if len(fields) != 6 || !oid(fields[0]) {
		return nil, errors.New("invalid Git history record")
	}
	row := map[string]any{"id": fields[0], "hash": fields[1], "date": fields[2]}
	binaryField(row, "author", fields[3])
	binaryField(row, "refs", fields[4])
	binaryField(row, "subject", fields[5])
	return row, nil
}

// A symbolic HEAD whose target does not exist is an ordinary empty branch.
func unbornHEAD(ctx context.Context, root string) bool {
	branch, err := runGit(ctx, root, nil, "symbolic-ref", "-q", "HEAD")
	if err != nil || branch.code != 0 {
		return false
	}
	ref := strings.TrimSuffix(branch.out, "\n")
	if !strings.HasPrefix(ref, "refs/heads/") {
		return false
	}
	valid, err := runGit(ctx, root, nil, "check-ref-format", ref)
	if err != nil || valid.code != 0 {
		return false
	}
	// show-ref --exists requires Git 2.43. for-each-ref works on older
	// versions and reads packed refs too. A warning can indicate broken refs.
	probe, err := runGit(ctx, root, nil, "for-each-ref", "--format=%(refname)", "--", ref)
	if err != nil || probe.code != 0 || probe.diagnostic != "" {
		return false
	}
	for name := range strings.SplitSeq(probe.out, "\n") {
		if name == ref {
			return false
		}
	}
	return true
}

func readLog(ctx context.Context, root string, limit int) ([]any, error) {
	if limit < 1 || limit > 100 {
		return nil, errors.New("history limit must be 1–100")
	}
	result, err := runGit(ctx, root, nil, "log", "--no-show-signature", "--no-notes", "--decorate=short", "--no-patch", "-n", strconv.Itoa(limit), "--format="+commitFormat)
	if err != nil {
		return nil, err
	}
	rows := []any{}
	if result.code != 0 {
		if result.code == 128 && unbornHEAD(ctx, root) {
			return rows, nil
		}
		return nil, result.failure()
	}
	for line := range strings.SplitSeq(strings.TrimSuffix(result.out, "\n"), "\n") {
		row, err := historyRecord(strings.SplitN(line, "\x00", 6))
		if err != nil {
			return nil, err
		}
		rows = append(rows, row)
	}
	return rows, nil
}

func logRequest(ctx context.Context, raw []any) (any, error) {
	var root string
	var limit int
	if err := sdk.DecodeArgs(raw, &root, &limit); err != nil {
		return nil, err
	}
	return readLog(ctx, root, limit)
}

func main() {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	host.Main(&adapter{ctx: ctx, cancel: cancel, slots: make(chan struct{}, 4)})
}
