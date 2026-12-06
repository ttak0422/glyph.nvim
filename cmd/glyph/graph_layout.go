package main

const (
	maxGraphLanes = 32
	maxGraphRows  = 800
)

type historyCommit struct {
	record  map[string]any
	id      string
	parents []string // Git's rewritten parent list in the selected history scope.
}

type graphLane struct {
	id    string
	color int
}

type graphCell struct {
	text  string
	color int
}

func placeLane(lanes []graphLane, wanted graphLane, excluded int) ([]graphLane, int) {
	for i, lane := range lanes {
		if lane.id == "" && i != excluded {
			lanes[i] = wanted
			return lanes, i
		}
	}
	return append(lanes, wanted), len(lanes)
}

func laneOf(lanes []graphLane, id string) int {
	for i, lane := range lanes {
		if lane.id == id {
			return i
		}
	}
	return -1
}

func blankGraph(lanes []graphLane) []graphCell {
	cells := make([]graphCell, 2*len(lanes)-1)
	for i, lane := range lanes {
		if lane.id != "" {
			cells[2*i] = graphCell{"│", lane.color}
		}
	}
	return cells
}

func wireGraph(cells []graphCell) []any {
	end := len(cells)
	for end > 0 && cells[end-1].text == "" {
		end--
	}
	result := make([]any, 0, end)
	for _, cell := range cells[:end] {
		if cell.text == "" {
			cell.text = " "
		}
		result = append(result, []any{cell.text, cell.color})
	}
	return result
}

// One connector row per off-lane parent. Unrelated vertical lanes pass through
// the crossing; only the endpoints are junctions.
func graphConnector(lanes []graphLane, from, to int, source, dest graphLane, sourceContinues bool) []any {
	cells := blankGraph(lanes)
	left, right := from, to
	start, end := "╰", "╮"
	if to < from {
		left, right = to, from
		start, end = "╯", "╭"
	}
	if sourceContinues {
		if to > from {
			start = "├"
		} else {
			start = "┤"
		}
	}
	if lanes[to].id != "" {
		if to > from {
			end = "┤"
		} else {
			end = "├"
		}
	}
	for i := 2*left + 1; i < 2*right; i++ {
		if cells[i].text == "│" {
			cells[i].text = "╪"
		} else {
			cells[i] = graphCell{"─", dest.color}
		}
	}
	cells[2*from] = graphCell{start, source.color}
	cells[2*to] = graphCell{end, dest.color}
	return wireGraph(cells)
}

func withoutGraph(commits []historyCommit) []any {
	rows := []any{map[string]any{"note": "Graph too wide; showing the commit list"}}
	for _, commit := range commits {
		commit.record["graph_cells"] = []any{}
		rows = append(rows, commit.record)
	}
	return rows
}

func layoutGraph(commits []historyCommit) []any {
	rows := make([]any, 0, len(commits))
	active := []graphLane{}
	nextColor := 0
	newLane := func(id string) graphLane {
		nextColor = nextColor%6 + 1
		return graphLane{id, nextColor}
	}
	for _, commit := range commits {
		from := laneOf(active, commit.id)
		if from == -1 {
			active, from = placeLane(active, newLane(commit.id), -1)
		}
		source := active[from]
		cells := blankGraph(active)
		symbol := "*"
		if len(commit.parents) > 1 {
			symbol = "◆"
		}
		cells[2*from] = graphCell{symbol, source.color}
		commit.record["graph_cells"] = wireGraph(cells)
		rows = append(rows, commit.record)

		next := append([]graphLane(nil), active...)
		next[from] = graphLane{}
		targets := make([]int, 0, len(commit.parents))
		for i, parent := range commit.parents {
			to := laneOf(next, parent)
			if to == -1 {
				if i == 0 {
					to = from
					next[to] = graphLane{parent, source.color}
				} else {
					next, to = placeLane(next, newLane(parent), from)
				}
			}
			if to != from {
				targets = append(targets, to)
			}
			if len(next) > maxGraphLanes || len(rows)+len(targets) > maxGraphRows {
				return withoutGraph(commits)
			}
		}
		visible := append(make([]graphLane, 0, len(next)), active...)
		for len(visible) < len(next) {
			visible = append(visible, graphLane{})
		}
		for i, to := range targets {
			rows = append(rows, map[string]any{
				"graph_cells": graphConnector(visible, from, to, source, next[to], i+1 < len(targets) || next[from].id != ""),
			})
			visible[to] = next[to]
		}
		for len(next) > 0 && next[len(next)-1].id == "" {
			next = next[:len(next)-1]
		}
		active = next
	}
	if len(active) > 0 {
		cells := blankGraph(active)
		for i := range cells {
			if cells[i].text != "" {
				cells[i].text = "╎"
			}
		}
		rows = append(rows, map[string]any{"graph_cells": wireGraph(cells)})
	}
	return rows
}
