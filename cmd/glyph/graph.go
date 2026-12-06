package main

import (
	"context"
	"encoding/base64"
	"errors"
	"path"
	"strconv"
	"strings"

	"github.com/Shougo/goda.vim/sdk"
)

func graphRequest(ctx context.Context, raw []any) (any, error) {
	var root, ref, encodedPath string
	var limit int
	if err := sdk.DecodeArgs(raw, &root, &ref, &encodedPath, &limit); err != nil {
		return nil, err
	}
	file, err := base64.StdEncoding.DecodeString(encodedPath)
	if err != nil {
		return nil, err
	}
	return readGraph(ctx, root, ref, string(file), limit)
}

func readGraph(ctx context.Context, root, ref, file string, limit int) ([]any, error) {
	if limit < 1 || limit > 100 {
		return nil, errors.New("history limit must be 1–100")
	}
	if ref == "" {
		ref = "HEAD"
	}
	if ref != "HEAD" {
		if !strings.HasPrefix(ref, "refs/heads/") && !strings.HasPrefix(ref, "refs/remotes/") {
			return nil, errors.New("history requires a branch ref")
		}
		check, err := runGit(ctx, root, nil, "check-ref-format", ref)
		if err != nil {
			return nil, err
		}
		if check.code != 0 {
			return nil, errors.New("invalid history branch ref")
		}
		shown, err := runGit(ctx, root, nil, "show-ref", "--verify", "--hash", "--", ref)
		if err != nil {
			return nil, err
		}
		if shown.code != 0 {
			return nil, shown.failure()
		}
		// Pass the full, verified ref only; no revision expressions or option prefixes.
	}
	if file != "" && (path.IsAbs(file) || path.Clean(file) != file || file == "." ||
		file == ".." || strings.HasPrefix(file, "../") || strings.ContainsRune(file, 0)) {
		return nil, errors.New("file history requires a literal path inside the worktree")
	}
	args := []string{"log", "--parents", "--topo-order", "--no-color", "--no-show-signature", "--no-notes",
		"--decorate=short", "--no-patch", "--format=%P%x00" + commitFormat, "-n", strconv.Itoa(limit),
		"--end-of-options", ref, "--"}
	if file != "" {
		args = append(args, file)
	}
	result, err := runGit(ctx, root, nil, args...)
	if err != nil {
		return nil, err
	}
	if result.code != 0 {
		if ref == "HEAD" && result.code == 128 && unbornHEAD(ctx, root) {
			return []any{}, nil
		}
		return nil, result.failure()
	}
	return parseGraph(result.out)
}

func oid(s string) bool {
	if len(s) != 40 && len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !strings.ContainsRune("0123456789abcdef", c) {
			return false
		}
	}
	return true
}

func parseGraph(output string) ([]any, error) {
	if output == "" {
		return []any{}, nil
	}
	var commits []historyCommit
	for line := range strings.SplitSeq(strings.TrimSuffix(output, "\n"), "\n") {
		fields := strings.SplitN(line, "\x00", 7)
		row, err := historyRecord(fields[1:])
		if err != nil {
			return nil, err
		}
		id := row["id"].(string)
		var parents []string
		seen := map[string]bool{}
		for _, parent := range strings.Fields(fields[0]) {
			if !oid(parent) || parent == id {
				return nil, errors.New("invalid Git parent in history")
			}
			if !seen[parent] {
				parents = append(parents, parent)
				seen[parent] = true
			}
		}
		commits = append(commits, historyCommit{row, id, parents})
	}
	return layoutGraph(commits), nil
}
