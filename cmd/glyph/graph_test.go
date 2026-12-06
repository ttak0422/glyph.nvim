package main

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestGraphHistory(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	git := func(args ...string) string {
		t.Helper()
		result, err := runGit(ctx, root, nil, args...)
		if err != nil || result.code != 0 {
			t.Fatalf("%v: %+v %v", args, result, err)
		}
		return strings.TrimSuffix(result.out, "\n")
	}
	write := func(name string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, name), []byte(name+"\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	git("init", "-b", "main")
	git("config", "user.name", "Fixture")
	git("config", "user.email", "fixture@example.invalid")
	git("config", "commit.gpgsign", "false")
	rows, err := readGraph(ctx, root, "", "", 100)
	if err != nil || len(rows) != 0 {
		t.Fatalf("unborn graph: %v %v", rows, err)
	}
	git("commit", "--allow-empty", "-m", "Base")
	base := git("rev-parse", "HEAD")
	git("switch", "-c", "topic")
	write(":(glob) tést[?].txt")
	git("add", "--", ":(glob) tést[?].txt")
	git("commit", "-m", "Same subject")
	topic := git("rev-parse", "HEAD")
	git("switch", "main")
	write("main.txt")
	git("add", "--", "main.txt")
	git("commit", "-m", "Same subject")
	main := git("rev-parse", "HEAD")
	git("merge", "--no-ff", "-m", "Merge", "topic")
	merge := git("rev-parse", "HEAD")
	rows, err = readGraph(ctx, root, "HEAD", "", 100)
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	var connectors int
	var colored bool
	for _, raw := range rows {
		row := raw.(map[string]any)
		for _, cell := range row["graph_cells"].([]any) {
			if cell.([]any)[1].(int) > 0 {
				colored = true
			}
		}
		if id, ok := row["id"].(string); ok {
			ids = append(ids, id)
		} else {
			connectors++
		}
	}
	if !reflect.DeepEqual(ids, strings.Split(git("log", "--topo-order", "--format=%H"), "\n")) ||
		ids[0] != merge || ids[len(ids)-1] != base || connectors == 0 || !colored {
		t.Fatalf("missing topology, coloring, or stable identity: %v", rows)
	}
	rows, err = readGraph(ctx, root, "refs/heads/topic", "", 100)
	if err != nil || len(rows) != 2 || rows[0].(map[string]any)["id"] != topic || rows[1].(map[string]any)["id"] != base {
		t.Fatalf("other branch graph: %v %v", rows, err)
	}
	rows, err = readGraph(ctx, root, "HEAD", ":(glob) tést[?].txt", 100)
	if err != nil || len(rows) != 1 || rows[0].(map[string]any)["id"] != topic || rows[0].(map[string]any)["id"] == main {
		t.Fatalf("literal file history: %v %v", rows, err)
	}
	rows, err = readGraph(ctx, root, "HEAD", "", 1)
	if err != nil || len(rows) < 2 || !strings.Contains(graphText(rows[len(rows)-1]), "╎") {
		t.Fatalf("truncated history needs a visible boundary: %v %v", rows, err)
	}
	rows, err = readGraph(ctx, root, "HEAD", "missing.txt", 100)
	if err != nil || len(rows) != 0 {
		t.Fatalf("missing file: %v %v", rows, err)
	}
	for _, option := range [][2]string{{"refs/heads/topic..main", ""}, {"refs/heads/missing", ""}, {"HEAD", "../other"}, {"--all", ""}} {
		if _, err := readGraph(ctx, root, option[0], option[1], 100); err == nil {
			t.Fatalf("accepted invalid scope %v", option)
		}
	}
}

func graphText(raw any) string {
	var text strings.Builder
	for _, cell := range raw.(map[string]any)["graph_cells"].([]any) {
		text.WriteString(cell.([]any)[0].(string))
	}
	return text.String()
}

func TestThreeParentLayoutAndIndependentCrossing(t *testing.T) {
	makeCommit := func(id string, parents ...string) historyCommit {
		return historyCommit{map[string]any{"id": id}, id, parents}
	}
	// Three merge parents already need two different branches to the right.
	// Routing to the second sibling crosses the first without attaching to it.
	rows := layoutGraph([]historyCommit{
		makeCommit("m", "a", "b", "c"),
		makeCommit("c", "b"),
		makeCommit("b", "a"),
		makeCommit("a"),
	})
	want := []string{"◆", "├─╮", "├─╪─╮", "│ │ *", "│ ├─╯", "│ *", "├─╯", "*"}
	var got []string
	for _, row := range rows {
		got = append(got, graphText(row))
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("layout: got %q; want %q", got, want)
	}
	cross := rows[2].(map[string]any)["graph_cells"].([]any)
	firstSibling := rows[3].(map[string]any)["graph_cells"].([]any)[2].([]any)[1]
	if cross[2].([]any)[1] != firstSibling || cross[2].([]any)[1] == cross[3].([]any)[1] {
		t.Fatal("crossing must preserve the unrelated lane color")
	}
}

func TestGraphBoundsPreserveCommitSelection(t *testing.T) {
	var parents []string
	for i := 0; i < maxGraphLanes+1; i++ {
		parents = append(parents, string(rune('A'+i)))
	}
	rows := layoutGraph([]historyCommit{{map[string]any{"id": "tip"}, "tip", parents}})
	if len(rows) != 2 || rows[0].(map[string]any)["note"] == nil ||
		rows[1].(map[string]any)["id"] != "tip" {
		t.Fatalf("wide graph should fall back to a selectable flat log: %v", rows)
	}
}
